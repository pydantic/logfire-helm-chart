"""End-to-end Dex OIDC connector SSO, group mapping, password-login toggle, and instance scopes.

Deploys a lightweight in-cluster OIDC IdP using the already-present `logfire-backend` image
(no external pulls, restricted-PSS and Istio STRICT mTLS compatible), upgrades the release with:
- `logfire-dex.config.connectors` (`type: oidc`, auto-rendered `redirectURI`)
- `logfire-dex.env` `$VAR` secret expansion (`$MOCK_OIDC_CLIENT_SECRET`)
- `auth.groupOrganizationMapping`
- `auth.passwordLogin: false`
- additional `adminApiKeys` for `instance:scim` and `instance:billing`

Runs sequentially (like `test_replays.py`) because it upgrades and restores the Helm release.
"""

from __future__ import annotations

import base64
import json
import os
import re
import secrets
import subprocess
import tempfile
import time
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

import httpx
import pytest
import yaml
from helpers.poll import wait_for

pytestmark = pytest.mark.anyio

REPO_ROOT = Path(__file__).resolve().parents[2]
CHART_DIR = REPO_ROOT / "charts" / "logfire"

_MOCK_OIDC_NAME = "helm-it-mock-oidc"
_SSO_SECRET_NAME = "helm-it-sso-secrets"
_OIDC_CLIENT_ID = "logfire-dex-client"
_CONNECTOR_ID = "mock-oidc"
_SSO_GROUP = "helm-sso-members"

_MOCK_OIDC_SCRIPT = r'''
import base64
import json
import os
import secrets
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding, rsa

ISSUER = os.environ["ISSUER"]
EXPECTED_CLIENT_ID = os.environ["EXPECTED_CLIENT_ID"]
EXPECTED_CLIENT_SECRET = os.environ["EXPECTED_CLIENT_SECRET"]
USER_SUB = os.environ["USER_SUB"]
USER_EMAIL = os.environ["USER_EMAIL"]
USER_NAME = os.environ["USER_NAME"]

PRIVATE_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
PUBLIC_NUMBERS = PRIVATE_KEY.public_key().public_numbers()
KID = "helm-it-mock-oidc-key-1"


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _int_b64url(val: int) -> str:
    length = (val.bit_length() + 7) // 8
    return _b64url(val.to_bytes(length, "big"))


JWKS = {
    "keys": [
        {
            "kty": "RSA",
            "kid": KID,
            "use": "sig",
            "alg": "RS256",
            "n": _int_b64url(PUBLIC_NUMBERS.n),
            "e": _int_b64url(PUBLIC_NUMBERS.e),
        }
    ]
}

STATE = {"groups": json.loads(os.environ.get("INITIAL_GROUPS", "[]"))}
CODES: dict[str, dict[str, object]] = {}


def _sign_jwt(claims: dict[str, object]) -> str:
    header = {"alg": "RS256", "typ": "JWT", "kid": KID}
    signing_input = (
        f"{_b64url(json.dumps(header, separators=(',', ':')).encode())}"
        f".{_b64url(json.dumps(claims, separators=(',', ':')).encode())}"
    ).encode("ascii")
    sig = PRIVATE_KEY.sign(signing_input, padding.PKCS1v15(), hashes.SHA256())
    return f"{signing_input.decode('ascii')}.{_b64url(sig)}"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        pass

    def _send_json(self, status: int, payload: object) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path == "/healthz":
            self._send_json(200, {"status": "ok"})
            return
        if parsed.path == "/.well-known/openid-configuration":
            self._send_json(
                200,
                {
                    "issuer": ISSUER,
                    "authorization_endpoint": f"{ISSUER}/authorize",
                    "token_endpoint": f"{ISSUER}/token",
                    "jwks_uri": f"{ISSUER}/jwks",
                    "response_types_supported": ["code"],
                    "subject_types_supported": ["public"],
                    "id_token_signing_alg_values_supported": ["RS256"],
                    "scopes_supported": ["openid", "email", "profile", "groups"],
                    "token_endpoint_auth_methods_supported": ["client_secret_basic", "client_secret_post"],
                    "claims_supported": ["sub", "email", "email_verified", "name", "groups"],
                },
            )
            return
        if parsed.path == "/jwks":
            self._send_json(200, JWKS)
            return
        if parsed.path == "/authorize":
            qs = parse_qs(parsed.query)
            redirect_uri = qs["redirect_uri"][0]
            state = qs.get("state", [""])[0]
            nonce = qs.get("nonce", [None])[0]
            code = secrets.token_urlsafe(24)
            CODES[code] = {"nonce": nonce, "groups": list(STATE["groups"])}
            sep = "&" if "?" in redirect_uri else "?"
            location = f"{redirect_uri}{sep}{urlencode({'code': code, 'state': state})}"
            self.send_response(302)
            self.send_header("Location", location)
            self.end_headers()
            return
        self._send_json(404, {"error": "not_found"})

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length).decode("utf-8") if length else ""

        if parsed.path == "/_control":
            payload = json.loads(raw)
            STATE["groups"] = list(payload["groups"])
            self._send_json(200, {"groups": STATE["groups"]})
            return

        if parsed.path == "/token":
            form = parse_qs(raw)
            client_id = form.get("client_id", [None])[0]
            client_secret = form.get("client_secret", [None])[0]
            auth = self.headers.get("Authorization", "")
            if auth.startswith("Basic "):
                decoded = base64.b64decode(auth.split(" ", 1)[1]).decode("utf-8")
                basic_id, _, basic_secret = decoded.partition(":")
                client_id = client_id or basic_id
                client_secret = client_secret or basic_secret

            if client_id != EXPECTED_CLIENT_ID or client_secret != EXPECTED_CLIENT_SECRET:
                self._send_json(401, {"error": "invalid_client"})
                return

            code = form.get("code", [None])[0]
            entry = CODES.pop(code, None) if code else None
            if entry is None:
                self._send_json(400, {"error": "invalid_grant"})
                return

            now = int(time.time())
            claims: dict[str, object] = {
                "iss": ISSUER,
                "sub": USER_SUB,
                "aud": EXPECTED_CLIENT_ID,
                "iat": now,
                "exp": now + 3600,
                "email": USER_EMAIL,
                "email_verified": True,
                "name": USER_NAME,
                "groups": entry["groups"],
            }
            if entry["nonce"]:
                claims["nonce"] = entry["nonce"]

            self._send_json(
                200,
                {
                    "access_token": secrets.token_urlsafe(24),
                    "token_type": "Bearer",
                    "expires_in": 3600,
                    "id_token": _sign_jwt(claims),
                },
            )
            return

        self._send_json(404, {"error": "not_found"})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("0.0.0.0", 5556), Handler)
    server.serve_forever()
'''


def _cluster_target() -> tuple[str, str]:
    context = os.environ.get("LOGFIRE_TEST_KUBE_CONTEXT")
    namespace = os.environ.get("LOGFIRE_TEST_NAMESPACE")
    if not context or not namespace:
        pytest.skip("SSO integration test needs the Kind runner's explicit context and namespace")
    return context, namespace


def _kubectl(context: str, namespace: str, *args: str, stdin_text: str | None = None, check: bool = True) -> str:
    result = subprocess.run(
        ["kubectl", "--context", context, "-n", namespace, *args],
        input=stdin_text,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    if check and result.returncode != 0:
        raise AssertionError(f"kubectl {' '.join(args)} failed:\n{result.stdout}\n{result.stderr}")
    return result.stdout


def _helm_release_info(context: str, namespace: str) -> tuple[str, str]:
    raw = subprocess.run(
        ["helm", "list", "--kube-context", context, "-n", namespace, "-o", "json"],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    ).stdout
    releases = json.loads(raw)
    for rel in releases:
        if str(rel.get("chart", "")).startswith("logfire-"):
            return str(rel["name"]), str(rel["revision"])
    raise AssertionError(f"No logfire Helm release found in {context}/{namespace}: {releases}")


def _secret_value(context: str, namespace: str, name: str, key: str) -> str:
    encoded = _kubectl(context, namespace, "get", f"secret/{name}", "-o", f"jsonpath={{.data.{key}}}")
    return base64.b64decode(encoded).decode()


async def _wait_no_terminating_pods(
    context: str,
    namespace: str,
    components: tuple[str, ...],
    *,
    timeout: float = 60.0,
) -> None:
    """Wait until pre-upgrade pods finish their `preStop` drain so HAProxy cannot route to them."""

    async def drained() -> bool | None:
        for component in components:
            raw = _kubectl(
                context,
                namespace,
                "get",
                "pods",
                "-l",
                f"app.kubernetes.io/component={component}",
                "-o",
                "json",
            )
            items = json.loads(raw).get("items", [])
            if not items or any(p.get("metadata", {}).get("deletionTimestamp") for p in items):
                return None
        return True

    await wait_for(drained, timeout=timeout, interval=1.0)


@contextmanager
def _port_forward(context: str, namespace: str, service: str, remote_port: int) -> Iterator[str]:
    with tempfile.NamedTemporaryFile(mode="w+", prefix=f"pf-{service}-", suffix=".log", delete=True) as log_file:
        proc = subprocess.Popen(
            [
                "kubectl",
                "--context",
                context,
                "-n",
                namespace,
                "port-forward",
                "--address",
                "127.0.0.1",
                f"svc/{service}",
                f":{remote_port}",
            ],
            stdout=log_file,
            stderr=subprocess.STDOUT,
            text=True,
        )
        try:
            deadline = time.monotonic() + 60.0
            local_port: str | None = None
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    log_file.seek(0)
                    raise AssertionError(f"port-forward for {service} exited early:\n{log_file.read()}")
                log_file.seek(0)
                match = re.search(r"Forwarding from 127\.0\.0\.1:(\d+)", log_file.read())
                if match:
                    local_port = match.group(1)
                    break
                time.sleep(0.5)
            assert local_port, f"Timed out waiting for port-forward on {service}"
            yield f"http://127.0.0.1:{local_port}"
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)


def _deploy_mock_oidc(
    context: str,
    namespace: str,
    *,
    user_sub: str,
    user_email: str,
    initial_groups: list[str],
) -> None:
    backend = json.loads(_kubectl(context, namespace, "get", "deployment/logfire-backend", "-o", "json"))
    backend_pod_spec = backend["spec"]["template"]["spec"]
    backend_container = backend_pod_spec["containers"][0]
    image = backend_container["image"]
    image_pull_secrets = backend_pod_spec.get("imagePullSecrets", [])
    pod_security_context = backend_pod_spec.get("securityContext", {})
    container_security_context = backend_container.get("securityContext", {})

    # Bare Pod specs have immutable env vars, so clear any stale Pod left by an interrupted run first.
    _kubectl(context, namespace, "delete", f"pod/{_MOCK_OIDC_NAME}", "--ignore-not-found", "--wait=true", check=False)

    manifests = [
        {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {"name": _MOCK_OIDC_NAME},
            "data": {"mock_oidc.py": _MOCK_OIDC_SCRIPT},
        },
        {
            "apiVersion": "v1",
            "kind": "Service",
            "metadata": {"name": _MOCK_OIDC_NAME},
            "spec": {
                "selector": {"app": _MOCK_OIDC_NAME},
                "ports": [{"name": "http", "port": 5556, "targetPort": "http", "protocol": "TCP"}],
            },
        },
        {
            "apiVersion": "v1",
            "kind": "Pod",
            "metadata": {"name": _MOCK_OIDC_NAME, "labels": {"app": _MOCK_OIDC_NAME}},
            "spec": {
                **({"imagePullSecrets": image_pull_secrets} if image_pull_secrets else {}),
                "securityContext": pod_security_context,
                "containers": [
                    {
                        "name": "mock-oidc",
                        "image": image,
                        "imagePullPolicy": "IfNotPresent",
                        "command": ["python", "/script/mock_oidc.py"],
                        "securityContext": container_security_context,
                        "env": [
                            {"name": "ISSUER", "value": f"http://{_MOCK_OIDC_NAME}:5556"},
                            {"name": "EXPECTED_CLIENT_ID", "value": _OIDC_CLIENT_ID},
                            {
                                "name": "EXPECTED_CLIENT_SECRET",
                                "valueFrom": {
                                    "secretKeyRef": {"name": _SSO_SECRET_NAME, "key": "oidc-client-secret"}
                                },
                            },
                            {"name": "USER_SUB", "value": user_sub},
                            {"name": "USER_EMAIL", "value": user_email},
                            {"name": "USER_NAME", "value": "Helm SSO User"},
                            {"name": "INITIAL_GROUPS", "value": json.dumps(initial_groups)},
                        ],
                        "ports": [{"name": "http", "containerPort": 5556, "protocol": "TCP"}],
                        "readinessProbe": {
                            "httpGet": {"path": "/healthz", "port": "http"},
                            "initialDelaySeconds": 1,
                            "periodSeconds": 2,
                        },
                        "resources": {
                            "requests": {"cpu": "10m", "memory": "64Mi"},
                            "limits": {"memory": "128Mi"},
                        },
                        "volumeMounts": [{"name": "script", "mountPath": "/script", "readOnly": True}],
                    }
                ],
                "volumes": [{"name": "script", "configMap": {"name": _MOCK_OIDC_NAME}}],
            },
        },
    ]
    _kubectl(context, namespace, "apply", "-f", "-", stdin_text=yaml.safe_dump_all(manifests))
    _kubectl(context, namespace, "wait", "--for=condition=Ready", f"pod/{_MOCK_OIDC_NAME}", "--timeout=120s")


async def _run_oidc_authorization_code_flow(
    client: httpx.AsyncClient,
    mock_oidc_client: httpx.AsyncClient,
    *,
    public_url: str,
) -> tuple[str, str]:
    """Drive the real Dex -> Mock OIDC -> Dex authorization-code flow and return `(dex_code, redirect_uri)`."""
    redirect_uri = f"{public_url}/auth/code-callback"
    state = secrets.token_urlsafe(12)
    auth_start = await client.get(
        f"/auth-api/auth/{_CONNECTOR_ID}",
        params={
            "client_id": "logfire-backend",
            "redirect_uri": redirect_uri,
            "response_type": "code",
            "scope": "openid email profile federated:id groups",
            "state": state,
        },
        follow_redirects=False,
    )
    assert auth_start.status_code in (302, 303), f"{auth_start.status_code}: {auth_start.text}"
    idp_url = urlparse(auth_start.headers["location"])
    assert idp_url.hostname == _MOCK_OIDC_NAME, auth_start.headers["location"]

    idp_resp = await mock_oidc_client.get(
        f"{idp_url.path}?{idp_url.query}",
        follow_redirects=False,
    )
    assert idp_resp.status_code == 302, f"{idp_resp.status_code}: {idp_resp.text}"
    dex_callback_url = urlparse(idp_resp.headers["location"])
    assert dex_callback_url.path == "/auth-api/callback", idp_resp.headers["location"]

    # Dex calls http://helm-it-mock-oidc:5556/token inside the cluster using the expanded
    # $MOCK_OIDC_CLIENT_SECRET and verifies the signed RS256 ID token against /jwks.
    # Follow Dex's internal /auth-api/* approval/finalization redirects until it hands off
    # to the application's /auth/code-callback redirect URI.
    next_path = f"{dex_callback_url.path}?{dex_callback_url.query}"
    app_redirect = None
    for _ in range(5):
        dex_hop = await client.get(next_path, follow_redirects=False)
        assert dex_hop.status_code in (302, 303), f"{dex_hop.status_code}: {dex_hop.text}"
        target = urlparse(dex_hop.headers["location"])
        if target.path == "/auth/code-callback":
            app_redirect = target
            break
        assert target.path.startswith("/auth-api/"), dex_hop.headers["location"]
        next_path = f"{target.path}?{target.query}" if target.query else target.path
    assert app_redirect is not None, f"Dex never redirected to /auth/code-callback; last hop: {next_path}"
    qs = parse_qs(app_redirect.query)
    assert qs.get("state") == [state], qs
    dex_code = qs["code"][0]
    return dex_code, redirect_uri


async def test_dex_oidc_connector_sso_group_mapping_password_toggle_and_instance_scopes() -> None:
    """Verify OIDC connector SSO, `$VAR` secret expansion, group mapping sync/revoke,
    `auth.passwordLogin: false`, and `instance:scim`/`instance:billing` admin API keys.
    """
    context, namespace = _cluster_target()
    release, prev_revision = _helm_release_info(context, namespace)

    suffix = secrets.token_hex(4)
    oidc_client_secret = f"oidc-secret-{secrets.token_hex(16)}"
    scim_api_key = f"pylf_v1_local_scim_{secrets.token_hex(16)}"
    billing_api_key = f"pylf_v1_local_billing_{secrets.token_hex(16)}"
    sso_user_sub = f"sso-user-{suffix}"
    sso_user_email = f"sso-user-{suffix}@example.dev"
    sso_username = f"sso-it-{suffix}"

    # Read existing user values only so we append to any existing lists (env, connectors, admin keys)
    # when applying the temporary overlay with `--reuse-values`. Using `--reuse-values` + `helm rollback`
    # preserves unrelated workloads (such as `logfire-service` after a 0.14.0 -> HEAD `--reuse-values`
    # upgrade) instead of rolling them and breaking outer port-forwards.
    prev_values_raw = subprocess.run(
        ["helm", "get", "values", release, "--kube-context", context, "-n", namespace, "-o", "json"],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    ).stdout
    prev_values = json.loads(prev_values_raw) or {}

    prev_dex = prev_values.get("logfire-dex") if isinstance(prev_values.get("logfire-dex"), dict) else {}
    prev_dex_env = list(prev_dex.get("env") or [])
    prev_dex_config = prev_dex.get("config") if isinstance(prev_dex.get("config"), dict) else {}
    prev_dex_connectors = list(prev_dex_config.get("connectors") or [])

    sso_overlay: dict[str, object] = {
        "groupOrganizationMapping": [],
        "auth": {
            "passwordLogin": False,
            "groupOrganizationMapping": [
                {
                    "group_id": _SSO_GROUP,
                    "organization_roles": [
                        {
                            "organization_name": "logfire-meta",
                            "role": "member",
                            "project_roles": [{"project_name": "logfire-meta", "role": "read"}],
                        }
                    ],
                }
            ],
        },
        "logfire-dex": {
            "env": [
                *prev_dex_env,
                {
                    "name": "MOCK_OIDC_CLIENT_SECRET",
                    "valueFrom": {"secretKeyRef": {"name": _SSO_SECRET_NAME, "key": "oidc-client-secret"}},
                },
            ],
            "config": {
                "connectors": [
                    *prev_dex_connectors,
                    {
                        "type": "oidc",
                        "id": _CONNECTOR_ID,
                        "name": "Mock OIDC",
                        "config": {
                            "issuer": f"http://{_MOCK_OIDC_NAME}:5556",
                            "clientID": _OIDC_CLIENT_ID,
                            "clientSecret": "$MOCK_OIDC_CLIENT_SECRET",
                            "insecureSkipEmailVerified": False,
                            "insecureEnableGroups": True,
                            "scopes": ["openid", "email", "profile", "groups"],
                        },
                    },
                ],
            },
        },
    }

    extra_admin_keys = [
        {
            "name": "helm-it-scim",
            "scopes": ["instance:scim"],
            "secretName": _SSO_SECRET_NAME,
            "secretKey": "scim-api-key",
        },
        {
            "name": "helm-it-billing",
            "scopes": ["instance:billing"],
            "secretName": _SSO_SECRET_NAME,
            "secretKey": "billing-api-key",
        },
    ]
    admin_section = prev_values.get("admin")
    if isinstance(admin_section, dict) and admin_section.get("apiKeys") is not None:
        sso_overlay["admin"] = {"apiKeys": [*list(admin_section["apiKeys"]), *extra_admin_keys]}
    else:
        sso_overlay["adminApiKeys"] = [*list(prev_values.get("adminApiKeys") or []), *extra_admin_keys]

    with tempfile.TemporaryDirectory(prefix="helm-it-sso-") as tmp:
        sso_file = Path(tmp) / "sso-overlay.yaml"
        sso_file.write_text(yaml.safe_dump(sso_overlay))

        upgrade_attempted = False
        test_exc: BaseException | None = None
        try:
            secret_manifest = {
                "apiVersion": "v1",
                "kind": "Secret",
                "metadata": {"name": _SSO_SECRET_NAME},
                "type": "Opaque",
                "stringData": {
                    "oidc-client-secret": oidc_client_secret,
                    "scim-api-key": scim_api_key,
                    "billing-api-key": billing_api_key,
                },
            }
            _kubectl(context, namespace, "apply", "-f", "-", stdin_text=yaml.safe_dump(secret_manifest))
            _deploy_mock_oidc(
                context,
                namespace,
                user_sub=sso_user_sub,
                user_email=sso_user_email,
                initial_groups=[_SSO_GROUP],
            )

            upgrade_attempted = True
            upgrade_res = subprocess.run(
                [
                    "helm",
                    "upgrade",
                    release,
                    str(CHART_DIR),
                    "--kube-context",
                    context,
                    "-n",
                    namespace,
                    "--reuse-values",
                    "-f",
                    str(sso_file),
                    "--wait",
                    "--wait-for-jobs",
                    "--timeout",
                    "5m",
                ],
                capture_output=True,
                text=True,
                timeout=360,
                check=False,
            )
            assert upgrade_res.returncode == 0, f"{upgrade_res.stdout}\n{upgrade_res.stderr}"

            # `helm upgrade --wait` returns as soon as the new pods are Ready, while old pods may
            # still answer requests during their `preStop: 5s` sleep and HAProxy's 1s DNS hold.
            await _wait_no_terminating_pods(context, namespace, ("logfire-backend", "logfire-dex"))

            # Open a fresh port-forward to `logfire-service` after the upgrade so the test is immune
            # to any HAProxy pod restart during `helm upgrade`.
            with _port_forward(context, namespace, "logfire-service", 8080) as logfire_url:
                async with httpx.AsyncClient(base_url=logfire_url, timeout=30.0) as client:
                    # 1. Wait for HAProxy to drain terminating pre-upgrade backend/dex pods (`preStop: 5s`),
                    #    confirming `auth.passwordLogin: false` hides `local` and exposes `mock-oidc`.
                    last_providers_state: str = "no response yet"

                    async def upgraded_providers() -> list[str] | None:
                        nonlocal last_providers_state
                        try:
                            res = await client.get("/ui-api/auth/providers")
                        except httpx.HTTPError as exc:
                            last_providers_state = f"HTTPError: {exc!r}"
                            return None
                        if not res.is_success:
                            last_providers_state = f"HTTP {res.status_code}: {res.text[:200]}"
                            return None
                        ids = [p["id"] for p in res.json()]
                        last_providers_state = f"HTTP 200 ids={ids!r}"
                        if _CONNECTOR_ID in ids and "local" not in ids:
                            return ids
                        return None

                    try:
                        provider_ids = await wait_for(upgraded_providers, timeout=30.0, interval=1.0)
                    except TimeoutError as exc:
                        raise AssertionError(
                            f"Timed out waiting for upgraded auth providers (last: {last_providers_state})"
                        ) from exc
                    assert _CONNECTOR_ID in provider_ids, provider_ids
                    assert "local" not in provider_ids, provider_ids

                    async def oidc_public_url() -> str | None:
                        try:
                            res = await client.get("/auth-api/.well-known/openid-configuration")
                        except httpx.HTTPError:
                            return None
                        if not res.is_success:
                            return None
                        issuer = res.json().get("issuer")
                        return issuer.removesuffix("/auth-api") if isinstance(issuer, str) else None

                    public_url = await wait_for(oidc_public_url, timeout=30.0, interval=1.0)

                    # 2. `auth.groupOrganizationMapping` overrides the Group Mappings API (PUT -> 409).
                    admin_token = _secret_value(context, namespace, "logfire-tokens", "logfire-admin-api-key")
                    admin_headers = {"Authorization": f"Bearer {admin_token}"}
                    gm_get = await client.get("/api/v1/instance/group-mappings/", headers=admin_headers)
                    assert gm_get.status_code == 200, gm_get.text
                    assert gm_get.json()["api_mapping_status"] == "overridden_by_environment", gm_get.json()

                    gm_put = await client.put(
                        "/api/v1/instance/group-mappings/",
                        headers=admin_headers,
                        json={"group_organization_mapping": []},
                    )
                    assert gm_put.status_code == 409, gm_put.text

                    # 3. `instance:scim` and `instance:billing` chart-declared admin API keys work
                    #    and cannot cross into other instance scopes.
                    scim_headers = {"Authorization": f"Bearer {scim_api_key}"}
                    scim_res = await client.get("/api/scim/Users", headers=scim_headers)
                    assert scim_res.status_code == 200, scim_res.text
                    assert "Resources" in scim_res.json(), scim_res.json()
                    assert (await client.get("/api/v1/instance/organizations/", headers=scim_headers)).status_code == 403
                    assert (await client.get("/api/v1/instance/usage-report/", headers=scim_headers)).status_code == 403

                    billing_headers = {"Authorization": f"Bearer {billing_api_key}"}
                    billing_res = await client.get("/api/v1/instance/usage-report/", headers=billing_headers)
                    assert billing_res.status_code == 200, billing_res.text
                    assert isinstance(billing_res.json(), list), billing_res.text
                    assert (
                        await client.get("/api/v1/instance/organizations/", headers=billing_headers)
                    ).status_code == 403
                    assert (await client.get("/api/scim/Users", headers=billing_headers)).status_code == 403

                    with _port_forward(context, namespace, _MOCK_OIDC_NAME, 5556) as mock_url:
                        async with httpx.AsyncClient(base_url=mock_url, timeout=30.0) as mock_client:
                            # 4. Full OIDC Authorization Code sign-up with group membership.
                            dex_code, redirect_uri = await _run_oidc_authorization_code_flow(
                                client, mock_client, public_url=public_url
                            )
                            cb_signup = await client.post(
                                "/ui-api/auth/callback",
                                json={
                                    "code": dex_code,
                                    "provider": _CONNECTOR_ID,
                                    "redirect_uri": redirect_uri,
                                },
                            )
                            assert cb_signup.status_code == 200, cb_signup.text
                            id_token = cb_signup.json()
                            assert isinstance(id_token, str) and id_token.count(".") == 2, id_token

                            created_user = await client.post(
                                "/ui-api/auth/users",
                                json={
                                    "username": sso_username,
                                    "company_name": None,
                                    "company_role": None,
                                    "referral_source": None,
                                    "gclid": None,
                                    "flarelytics_cookie": None,
                                    "user_info_jwt": id_token,
                                },
                            )
                            assert created_user.status_code == 200, created_user.text
                            sso_headers = {"Authorization": f"Bearer {created_user.json()['access_token']}"}

                            # Group mapping granted access to `logfire-meta`, and the SSO session is accepted.
                            meta_projects = await client.get(
                                "/ui-api/organizations/logfire-meta/projects/",
                                headers=sso_headers,
                            )
                            assert meta_projects.status_code == 200, meta_projects.text
                            assert "logfire-meta" in [p["project_name"] for p in meta_projects.json()], meta_projects.text

                            # SSO user can also create and access a new organization without session lockout.
                            sso_org_name = f"helm-sso-org-{suffix}"
                            created_org = await client.post(
                                "/ui-api/organizations/",
                                headers=sso_headers,
                                json={"organization_name": sso_org_name},
                            )
                            assert created_org.status_code == 200, created_org.text
                            sso_org_projects = await client.get(
                                f"/ui-api/organizations/{sso_org_name}/projects/",
                                headers=sso_headers,
                            )
                            assert sso_org_projects.status_code == 200, sso_org_projects.text

                            # 5. Remove the user from the mapped group and re-login: access to `logfire-meta` is revoked.
                            ctrl = await mock_client.post("/_control", json={"groups": []})
                            assert ctrl.status_code == 200, ctrl.text

                            dex_code_2, redirect_uri_2 = await _run_oidc_authorization_code_flow(
                                client, mock_client, public_url=public_url
                            )
                            cb_login = await client.post(
                                "/ui-api/auth/callback",
                                json={
                                    "code": dex_code_2,
                                    "provider": _CONNECTOR_ID,
                                    "redirect_uri": redirect_uri_2,
                                },
                            )
                            assert cb_login.status_code == 200, cb_login.text
                            login_body = cb_login.json()
                            assert isinstance(login_body, dict) and login_body.get("access_token"), login_body
                            sso_headers_2 = {"Authorization": f"Bearer {login_body['access_token']}"}

                            meta_revoked = await client.get(
                                "/ui-api/organizations/logfire-meta/projects/",
                                headers=sso_headers_2,
                            )
                            assert meta_revoked.status_code in (403, 404), meta_revoked.text

                            # Access to the user's own non-mapped organization stays intact.
                            own_org_still_ok = await client.get(
                                f"/ui-api/organizations/{sso_org_name}/projects/",
                                headers=sso_headers_2,
                            )
                            assert own_org_still_ok.status_code == 200, own_org_still_ok.text
        except BaseException as exc:
            test_exc = exc
            raise
        finally:
            restore_error: Exception | None = None
            try:
                if upgrade_attempted and _helm_release_info(context, namespace)[1] != prev_revision:
                    restore = subprocess.run(
                        [
                            "helm",
                            "rollback",
                            release,
                            prev_revision,
                            "--kube-context",
                            context,
                            "-n",
                            namespace,
                            "--wait",
                            "--wait-for-jobs",
                            "--timeout",
                            "5m",
                        ],
                        capture_output=True,
                        text=True,
                        timeout=360,
                        check=False,
                    )
                    if restore.returncode != 0:
                        restore_error = AssertionError(
                            f"Failed to roll back Helm release after SSO test:\n{restore.stdout}\n{restore.stderr}"
                        )
            except Exception as exc:
                restore_error = exc
            finally:
                _kubectl(context, namespace, "delete", f"pod/{_MOCK_OIDC_NAME}", "--ignore-not-found", check=False)
                _kubectl(context, namespace, "delete", f"svc/{_MOCK_OIDC_NAME}", "--ignore-not-found", check=False)
                _kubectl(context, namespace, "delete", f"configmap/{_MOCK_OIDC_NAME}", "--ignore-not-found", check=False)
                _kubectl(context, namespace, "delete", f"secret/{_SSO_SECRET_NAME}", "--ignore-not-found", check=False)
            if restore_error is not None:
                if test_exc is not None:
                    raise ExceptionGroup("SSO test and Helm restore both failed", [test_exc, restore_error])
                raise restore_error
