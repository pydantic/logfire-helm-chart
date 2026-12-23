"""What the rendered HAProxy does with hostnames, origins and redirects. No cluster needed.

The chart's HAProxy runs in front of a stub upstream, and the tests send chosen headers and raw paths.
"""

from __future__ import annotations

import hashlib
import re
import time
from collections.abc import Iterator

import pytest
from helpers.haproxy import Proxy, Reply, render_config, running_proxy

APP = "app.example.com"
ORIGIN = f"https://{APP}"
HOSTS = {"public": {"hostname": APP, "tls": True}}
SERVICE = "logfire-backend.default.svc.cluster.local"


def preflight(proxy: Proxy, origin: str, path: str = "/ui-api/x/", host: str = APP) -> Reply:
    headers = [("Origin", origin), ("Access-Control-Request-Method", "GET")]
    return proxy.send(path, host, headers, "OPTIONS")


@pytest.fixture(scope="module")
def default() -> Iterator[Proxy]:
    with running_proxy(HOSTS) as proxy:
        yield proxy


def test_exact_cors_grants_a_listed_origin_with_credentials_and_no_look_alike(default: Proxy) -> None:
    answer = preflight(default, ORIGIN)
    assert answer.status == 204 and answer.headers["access-control-allow-origin"] == ORIGIN
    assert answer.headers["access-control-allow-credentials"] == "true"
    assert answer.headers["access-control-allow-methods"] == "GET,HEAD,POST,PUT,PATCH,DELETE"
    assert "If-None-Match" in answer.headers["access-control-allow-headers"]
    reply = default.send("/ui-api/x", APP, [("Origin", ORIGIN)])
    assert reply.headers["access-control-allow-origin"] == ORIGIN and reply.headers["vary"] == "Origin"
    for origin in (f"{ORIGIN}.evil.example", f"{ORIGIN}:8443"):
        assert "access-control-allow-origin" not in preflight(default, origin).headers
        assert "access-control-allow-origin" not in default.send("/ui-api/x", APP, [("Origin", origin)]).headers


@pytest.mark.parametrize(
    ("location", "expected"),
    [
        (f"http://{SERVICE}/ui-api/x/", "/ui-api/x/"),
        (f"HTTP://{SERVICE}:8000/p?q=1", "/p?q=1"),
        (f"http://{SERVICE}?q=1", "/?q=1"),
        (f"http://{SERVICE}", "/"),
        (f"https://idp.example.org/auth?next=x,http://{SERVICE}/p", f"https://idp.example.org/auth?next=x,http://{SERVICE}/p"),
        ("http://keycloak.default.svc.cluster.local/realms/x/", "http://keycloak.default.svc.cluster.local/realms/x/"),
        (f"http://{SERVICE}.evil.example/p", f"http://{SERVICE}.evil.example/p"),
        (f"http://{SERVICE}/", "/"),
        (f"http://{SERVICE}//evil.example/p", f"http://{SERVICE}//evil.example/p"),
        (f"http://{SERVICE}/\\evil.example/p", f"http://{SERVICE}/\\evil.example/p"),
        (f"http://{SERVICE}/\t/evil.example/p", f"http://{SERVICE}/\t/evil.example/p"),
        (f"http://{SERVICE}/a//b", "/a//b"),
    ],
    ids=[
        "path", "upper-case-scheme-and-port", "query-only", "bare-host", "comma-in-another-hosts-query", "other-service",
        "name-suffix", "root", "double-slash-would-become-another-host", "backslash-would-become-another-host",
        "tab-would-become-another-host", "double-slash-inside-the-path",
    ],
)
def test_a_redirect_to_a_logfire_service_keeps_only_its_path(default: Proxy, location: str, expected: str) -> None:
    reply = default.send("/", APP, [("X-Stub-Location", location)])
    assert reply.status == 307 and reply.headers["location"] == expected


def test_every_upstream_service_that_haproxy_names_is_rewritten() -> None:
    values = {**HOSTS, "logfire-ai-gateway": {"enabled": True}, "fleet": {"enabled": True}}
    named = set(re.findall(r"(?m)^\s*http-request set-header Host (logfire-[^.]+)\.default\.svc", render_config(values)))
    assert len(named) == 8
    with running_proxy(values) as proxy:
        for service in sorted(named):
            reply = proxy.send("/", APP, [("X-Stub-Location", f"http://{service}.default.svc.cluster.local:8000/p")])
            assert reply.headers["location"] == "/p", service


def test_x_forwarded_host_is_always_derived_from_host(default: Proxy) -> None:
    sent = [("X-Forwarded-Host", "chosen-by-client.example")]
    default.send("/", APP, sent)
    assert default.upstream_requests[-1]["x-forwarded-host"] == APP


INTAKE = "ingest.example.com"
INTAKE_HOSTS = {"public": {"hostname": APP, "intake": [INTAKE], "tls": True}}
INTAKE_PATHS = {
    "/v1/traces": "logfire-ff-ingest",
    "/v1/firehose/logs": "logfire-ff-ingest",
    "/v1/firehose/metrics": "logfire-ff-ingest",
    "/v1/csp/logs": "logfire-ff-ingest",
    "/.well-known/oauth-protected-resource/v1": "logfire-backend",
    "/v1/info": "logfire-backend",
    "/health": "logfire-frontend-service",
}
# Paths that an ingress controller can route to an intake rule after it normalizes or prefix-matches them.
OTHER_PATHS = {
    "root": "/",
    "ui-api": "/ui-api/x",
    "dex-dot-segment": "/auth-api/../v1/traces",
    "encoded-slash-dot-segments": "/api/x/..%2F..%2Fv1/traces",
    "below-well-known": "/.well-known/oauth-protected-resource/v1/x",
    "trailing-slash": "/v1/traces/",
    "other-case": "/V1/traces",
}


@pytest.fixture(scope="module")
def guarded() -> Iterator[Proxy]:
    with running_proxy(INTAKE_HOSTS) as proxy:
        yield proxy


def test_an_intake_host_reaches_each_intake_path_at_its_backend_in_any_method(guarded: Proxy) -> None:
    for path, service in INTAKE_PATHS.items():
        assert guarded.served_by(path, INTAKE) == service, path
    assert guarded.served_by("/v1/traces?x=%2e%2e/y", INTAKE) == "logfire-ff-ingest"
    assert guarded.send("/v1/traces", INTAKE, method="POST").status == 200
    assert preflight(guarded, ORIGIN, "/v1/traces", INTAKE).headers["access-control-allow-origin"] == ORIGIN


@pytest.mark.parametrize("path", OTHER_PATHS.values(), ids=OTHER_PATHS.keys())
def test_an_intake_host_answers_404_for_any_other_path_before_any_upstream(guarded: Proxy, path: str) -> None:
    before = len(guarded.upstream_requests)
    reply = guarded.send(path, INTAKE)
    assert reply.status == 404 and reply.headers["cache-control"] == "no-store"
    assert guarded.send(path, INTAKE, method="OPTIONS").status == 404
    assert len(guarded.upstream_requests) == before


# Spellings that nginx and other proxies accept and forward as written.
@pytest.mark.parametrize(
    "host", [INTAKE.upper(), f"{INTAKE}:8443", f"{INTAKE}.", f"{INTAKE}:", f"{INTAKE}:abc", f"{INTAKE}:443.", f"{INTAKE}:8443:1"]
)
def test_an_intake_host_is_recognised_in_any_spelling(guarded: Proxy, host: str) -> None:
    assert guarded.served_by("/ui-api/x", host) is None


def test_the_guard_reads_the_host_of_an_absolute_form_request_line(guarded: Proxy) -> None:
    assert guarded.served_by(f"http://{INTAKE}/auth-api/../v1/traces", None) is None


def test_a_ui_host_is_not_guarded_even_with_spoofed_x_forwarded_host(guarded: Proxy) -> None:
    for path in OTHER_PATHS.values():
        assert guarded.send(path, APP, [("X-Forwarded-Host", INTAKE)]).status == 200, path
    assert guarded.served_by("/ui-api/x", INTAKE) is None


def test_without_intake_hostnames_no_host_is_guarded(default: Proxy) -> None:
    assert default.send("/ui-api/x", INTAKE).status == 200


@pytest.fixture(scope="module")
def validating() -> Iterator[Proxy]:
    with running_proxy({"public": {"hostname": APP, "aliases": ["alt.example.com"], "tls": True, "strictHost": True}}) as proxy:
        yield proxy


def test_strict_host_answers_421_on_unlisted_host_and_allows_aliases_and_internal_callers(validating: Proxy) -> None:
    for path in ("/", "/ui-api/platform-config/", "/auth-api/callback"):
        assert validating.send(path, APP.upper()).status == 200, path
        assert validating.send(path, "alt.example.com").status == 200, path
        for host in ("other.example.com", f"{APP}.evil.example", f"{APP}:8443"):
            assert validating.send(path, host).status == 421, (path, host)
    for path in ("/v1/traces", "/v2/query", "/mcp", "/proxy", "/v1/opamp", "/health"):
        assert validating.send(path, "other.example.com").status == 200, path
    assert preflight(validating, ORIGIN, host="other.example.com").status == 421, "a preflight gets the same answer"
    assert preflight(validating, ORIGIN).status == 204
    for host in ("10.1.2.3:8080", "localhost:8080", "localhost", "logfire-service.default.svc.cluster.local:8080", None):
        assert validating.send("/", host).status == 200, host


# Other layers decode these paths to a UI path, and HAProxy routes by the raw one.
@pytest.mark.parametrize(
    "path",
    ["/.well-known/%2e%2e/config.1.js", "/v1/x%00/../ui-api/platform-config/", "/%75i-api/platform-config/"],
    ids=["dot-segment", "nul-before-dot-segment", "encoded-ui-api"],
)
def test_a_path_that_a_backend_prefix_or_an_encoding_hides_is_still_checked(validating: Proxy, path: str) -> None:
    assert validating.send(path, "other.example.com").status == 421
    assert validating.send(path, APP).status == 200


def test_strict_host_ignores_spoofed_x_forwarded_host(validating: Proxy) -> None:
    assert validating.send("/", APP, [("X-Forwarded-Host", "other.example.com")]).status == 200
    assert validating.send("/", "other.example.com", [("X-Forwarded-Host", APP)]).status == 421


def test_the_intake_guard_runs_before_strict_host() -> None:
    with running_proxy({"public": {"hostname": APP, "intake": [INTAKE], "tls": True, "strictHost": True}}) as proxy:
        assert [proxy.send(path, INTAKE).status for path in ("/", "/v1/traces")] == [404, 200]


def test_legacy_ingress_and_gateway_hostnames_still_work_with_strict_host() -> None:
    values = {"ingress": {"hostnames": [APP]}, "gateway": {"hostnames": ["leftover.example.com"]}, "public": {"strictHost": True}}
    with running_proxy(values) as proxy:
        assert [proxy.send("/", host).status for host in (APP, "leftover.example.com", "other.example.com")] == [200, 200, 421]


def test_short_link_paths_are_redacted_in_access_logs_including_mid_path_percent_encoding() -> None:
    with running_proxy({**HOSTS, "haproxy": {"accessLogSampling": ""}}) as proxy:
        tokens = {
            "/l/shorttok01": "shorttok01",
            "/%6c/shorttok02": "shorttok02",
            "/l%2fshorttok03": "shorttok03",
            "/ui-api/short-link/0123456789": "0123456789",
            "/ui-api/%73hort-link/9876543210": "9876543210",
        }
        for path in tokens:
            assert proxy.send(path, APP).status == 200, path
        sentinel = "/ui-api/log-sentinel"
        assert proxy.send(sentinel, APP).status == 200

        deadline = time.monotonic() + 5
        logs = ""
        while time.monotonic() < deadline:
            logs = proxy.logs()
            if sentinel in logs:
                break
            time.sleep(0.1)
        assert sentinel in logs, logs
        for path, token in tokens.items():
            assert token not in logs, (path, logs)
        assert logs.count('"GET /l/[redacted] HTTP/1.0"') == 3, logs
        assert logs.count('"GET /ui-api/short-link/[redacted] HTTP/1.0"') == 2, logs


def test_three_port_listener_isolation_normalizes_verified_client_ip_and_strips_spoofed_headers() -> None:
    edge_token = "test-edge-token-256bit-value"
    edge_digest = hashlib.sha256(edge_token.encode()).hexdigest()
    values = {
        **HOSTS,
        "haproxy": {
            "listeners": {
                "enabled": True,
                "public": {
                    "edgeToken": {"sha256Digests": [edge_digest]},
                },
            }
        },
    }
    with running_proxy(values) as proxy:
        # 1. Public :8081 rejects missing, wrong, and duplicate edge tokens (except /health)
        assert proxy.send("/v1/traces", APP, listener="public").status == 403
        assert proxy.send("/v1/traces", APP, [("X-Logfire-Edge-Token", "wrong")], listener="public").status == 403
        assert (
            proxy.send(
                "/v1/traces",
                APP,
                [("X-Logfire-Edge-Token", edge_token), ("X-Logfire-Edge-Token", edge_token)],
                listener="public",
            ).status
            == 403
        )
        assert proxy.send("/health", APP, listener="public").status == 200

        # 2. Public :8081 derives X-Logfire-Verified-Client-Ip from rightmost XFF, overwrites forged
        #    values, and strips edge/geo/client-IP headers before reaching upstream.
        reply = proxy.send(
            "/v1/traces",
            APP,
            [
                ("X-Logfire-Edge-Token", edge_token),
                ("X-Forwarded-For", "1.2.3.4, 198.51.100.42"),
                ("X-Logfire-Verified-Client-Ip", "9.9.9.9"),
                ("CF-Connecting-IP", "8.8.8.8"),
                ("CF-IPCountry", "US"),
                ("True-Client-IP", "7.7.7.7"),
                ("X-Client-IP", "6.6.6.6"),
            ],
            listener="public",
        )
        assert reply.status == 200
        req = proxy.upstream_requests[-1]
        assert req["x-logfire-verified-client-ip"] == "198.51.100.42"
        for stripped in ("x-logfire-edge-token", "cf-connecting-ip", "cf-ipcountry", "true-client-ip", "x-client-ip"):
            assert stripped not in req

        # 3. Public :8081 fails closed (omits verified header) when XFF is missing or invalid
        for bad_xff in ([], [("X-Forwarded-For", "not-an-ip")]):
            assert (
                proxy.send(
                    "/v1/traces",
                    APP,
                    [("X-Logfire-Edge-Token", edge_token), ("X-Logfire-Verified-Client-Ip", "9.9.9.9"), *bad_xff],
                    listener="public",
                ).status
                == 200
            )
            assert "x-logfire-verified-client-ip" not in proxy.upstream_requests[-1]

        # 4. Private :8082 (default strip mode) deletes XFF, X-Real-IP, verified IP, and edge headers
        #    and does NOT re-inject X-Forwarded-For via option forwardfor.
        assert (
            proxy.send(
                "/v1/traces",
                APP,
                [
                    ("X-Forwarded-For", "198.51.100.99"),
                    ("X-Real-IP", "198.51.100.99"),
                    ("X-Logfire-Verified-Client-Ip", "198.51.100.99"),
                    ("X-Logfire-Edge-Token", edge_token),
                    ("CF-Connecting-IP", "198.51.100.99"),
                ],
                listener="private",
            ).status
            == 200
        )
        priv_req = proxy.upstream_requests[-1]
        for stripped in ("x-forwarded-for", "x-real-ip", "x-logfire-verified-client-ip", "x-logfire-edge-token", "cf-connecting-ip"):
            assert stripped not in priv_req

        # 5. Internal :8080 (default strip mode) strips forged verified IP and edge headers
        assert (
            proxy.send(
                "/v1/traces",
                APP,
                [
                    ("X-Logfire-Verified-Client-Ip", "203.0.113.5"),
                    ("X-Logfire-Edge-Token", edge_token),
                    ("CF-Connecting-IP", "203.0.113.5"),
                ],
                listener="internal",
            ).status
            == 200
        )
        int_req = proxy.upstream_requests[-1]
        assert "x-logfire-verified-client-ip" not in int_req
        assert "x-logfire-edge-token" not in int_req
        assert "cf-connecting-ip" not in int_req


def test_three_port_listeners_support_two_hop_xff_proxy_protocol_src_and_internal_header_bridge() -> None:
    values = {
        **HOSTS,
        "haproxy": {
            "listeners": {
                "enabled": True,
                "public": {"clientIpMode": "xff", "xffHopIndex": -2},
                "private": {"clientIpMode": "src", "acceptProxy": True},
                "internal": {"clientIpMode": "header", "headerName": "CF-Connecting-IP"},
            }
        },
    }
    with running_proxy(values) as proxy:
        # Two-hop XFF (-2) picks second from right and fails closed when fewer than 2 entries exist
        assert proxy.send("/", APP, [("X-Forwarded-For", "1.1.1.1, 198.51.100.7, 34.117.1.1")], listener="public").status == 200
        assert proxy.upstream_requests[-1]["x-logfire-verified-client-ip"] == "198.51.100.7"
        assert proxy.send("/", APP, [("X-Forwarded-For", "198.51.100.7")], listener="public").status == 200
        assert "x-logfire-verified-client-ip" not in proxy.upstream_requests[-1]

        # Private :8082 with acceptProxy + src stamps verified IP from PROXY protocol peer and drops spoofed XFF
        assert (
            proxy.send(
                "/v1/traces",
                APP,
                [("X-Forwarded-For", "1.2.3.4"), ("X-Logfire-Verified-Client-Ip", "9.9.9.9")],
                listener="private",
                proxy_header="PROXY TCP4 203.0.113.77 127.0.0.1 45678 443\r\n",
            ).status
            == 200
        )
        priv_req = proxy.upstream_requests[-1]
        assert priv_req["x-logfire-verified-client-ip"] == "203.0.113.77"
        assert priv_req["x-forwarded-for"] == "203.0.113.77"

        # Internal :8080 header bridge stamps single IP and fails closed on comma-separated or duplicate values
        assert proxy.send("/", APP, [("CF-Connecting-IP", "192.0.2.55")], listener="internal").status == 200
        assert proxy.upstream_requests[-1]["x-logfire-verified-client-ip"] == "192.0.2.55"
        assert "cf-connecting-ip" not in proxy.upstream_requests[-1]
        assert proxy.send("/", APP, [("CF-Connecting-IP", "192.0.2.55, 198.51.100.1")], listener="internal").status == 200
        assert "x-logfire-verified-client-ip" not in proxy.upstream_requests[-1]
        assert (
            proxy.send("/", APP, [("CF-Connecting-IP", "192.0.2.55"), ("CF-Connecting-IP", "198.51.100.1")], listener="internal").status
            == 200
        )
        assert "x-logfire-verified-client-ip" not in proxy.upstream_requests[-1]


def test_header_mode_reads_x_real_ip_before_overwriting_and_allows_root_exempt_path() -> None:
    edge_token = "root-exempt-token"
    edge_digest = hashlib.sha256(edge_token.encode()).hexdigest()
    values = {
        **HOSTS,
        "haproxy": {
            "listeners": {
                "enabled": True,
                "public": {
                    "clientIpMode": "header",
                    "headerName": "X-Real-IP",
                    "edgeToken": {"sha256Digests": [edge_digest], "exemptPaths": ["/"]},
                },
                "private": {"enabled": False},
            }
        },
    }
    with running_proxy(values) as proxy:
        # Root path "/" is exempt from edge-token enforcement, while /v1/traces still requires it
        assert proxy.send("/", APP, [("X-Real-IP", "198.51.100.88")], listener="public").status == 200
        req = proxy.upstream_requests[-1]
        assert req["x-logfire-verified-client-ip"] == "198.51.100.88"
        assert req["x-real-ip"] == "127.0.0.1"
        assert proxy.send("/v1/traces", APP, [("X-Real-IP", "198.51.100.88")], listener="public").status == 403
        assert (
            proxy.send(
                "/v1/traces",
                APP,
                [("X-Logfire-Edge-Token", edge_token), ("X-Real-IP", "198.51.100.88")],
                listener="public",
            ).status
            == 200
        )
        assert proxy.upstream_requests[-1]["x-logfire-verified-client-ip"] == "198.51.100.88"
