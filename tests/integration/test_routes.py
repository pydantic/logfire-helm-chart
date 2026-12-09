"""Probes for every HAProxy route class: the response must come from the
backend that owns the path, not the frontend SPA catch-all.

A mis-routed path usually still answers 200 (the SPA shell), so these assert on
response signatures rather than status alone.
"""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import httpx
import pytest
import yaml

pytestmark = pytest.mark.anyio

# Must match the deployment's public URL (ci-values: public.hostname with public.tls: true).
PUBLIC_URL = os.environ.get("LOGFIRE_PUBLIC_URL", "https://logfire.example.com")


async def test_oauth_protected_resource_metadata(client: httpx.AsyncClient) -> None:
    response = await client.get("/.well-known/oauth-protected-resource")
    assert response.is_success, response.text
    body = response.json()
    assert body["resource"], body
    assert body["authorization_servers"], body
    assert body["bearer_methods_supported"] == ["header"], body


async def test_intake_oauth_protected_resource_metadata(client: httpx.AsyncClient) -> None:
    response = await client.get("/.well-known/oauth-protected-resource/v1")
    assert response.is_success, response.text
    assert "json" in response.headers.get("content-type", ""), response.headers
    body = response.json()
    assert body["resource"], body
    assert body["authorization_servers"], body
    assert body["bearer_methods_supported"] == ["header"], body


async def test_logfire_version_header_matches_chart_release_version(client: httpx.AsyncClient) -> None:
    chart = yaml.safe_load((Path(__file__).resolve().parents[2] / "charts" / "logfire" / "Chart.yaml").read_text())
    expected_chart_release = (chart.get("annotations") or {}).get("logfire.pydantic.dev/releaseVersion") or chart[
        "appVersion"
    ]

    response = await client.get("/ui-api/platform-config/")
    assert response.is_success, response.text
    version = response.headers.get("logfire-version", "")
    assert version == expected_chart_release, (version, expected_chart_release)
    assert re.fullmatch(r"v\d{4}-\d{2}-\d{2}\.\d+", version), response.headers

    context = os.environ.get("LOGFIRE_TEST_KUBE_CONTEXT")
    namespace = os.environ.get("LOGFIRE_TEST_NAMESPACE")
    if context and namespace:
        expected = subprocess.run(
            [
                "kubectl",
                "--context",
                context,
                "-n",
                namespace,
                "get",
                "deployment/logfire-backend",
                "-o",
                'jsonpath={.spec.template.spec.containers[0].env[?(@.name=="APP_VERSION")].value}',
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        ).stdout.strip()
        assert version == expected, (version, expected)


async def test_oauth_authorization_server_metadata(client: httpx.AsyncClient) -> None:
    response = await client.get("/.well-known/oauth-authorization-server")
    assert response.is_success, response.text
    body = response.json()
    assert body["token_endpoint"], body
    assert body["device_authorization_endpoint"], body


async def test_health_endpoint(client: httpx.AsyncClient) -> None:
    response = await client.get("/v1/health")
    assert response.status_code == 200, response.text
    assert not response.text, "health must stay unauthenticated and empty"


async def test_info_requires_a_token(client: httpx.AsyncClient) -> None:
    response = await client.get("/v1/info")
    assert response.status_code == 401, response.text
    assert "token" in response.text.lower(), response.text


async def test_integrations_route_reaches_the_backend(client: httpx.AsyncClient) -> None:
    """The webhook receiver must not fall through to the SPA."""
    response = await client.get("/integrations/")
    assert "json" in response.headers.get("content-type", ""), (
        f"expected a backend JSON response, got SPA or proxy fallback: {response.status_code}"
    )
    assert response.status_code >= 400, "no handler is mounted at the bare prefix"


async def test_frontend_shell_serves_the_spa(client: httpx.AsyncClient) -> None:
    response = await client.get("/")
    assert response.is_success, response.text
    assert "text/html" in response.headers.get("content-type", ""), response.headers


async def test_opamp_route_reaches_the_opamp_server(client: httpx.AsyncClient) -> None:
    """`/v1/opamp` must reach logfire-opamp, not the backend's `/v1/` catch-all."""
    response = await client.get("/v1/opamp")
    assert response.status_code == 400, response.text
    assert "websocket" in response.text.lower(), response.text


async def test_opamp_upgrade_requires_a_credential(client: httpx.AsyncClient) -> None:
    response = await client.get(
        "/v1/opamp",
        headers={
            "Connection": "Upgrade",
            "Upgrade": "websocket",
            "Sec-WebSocket-Version": "13",
            "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
        },
    )
    assert response.status_code == 401, response.text
    assert response.headers.get("www-authenticate", "").lower().startswith("bearer"), response.headers


@pytest.mark.parametrize("path", ["/.well-known/passkey-endpoints", "/.well-known/oauth-client/logfire-cli"])
async def test_backend_well_known_documents_are_routed_to_the_backend(client: httpx.AsyncClient, path: str) -> None:
    """Without a route the frontend answers with its HTML shell and status 200."""
    response = await client.get(path)
    assert response.status_code == 200, response.text
    assert "json" in response.headers.get("content-type", ""), response.headers


async def test_public_origin_is_granted_with_one_vary_origin(client: httpx.AsyncClient) -> None:
    response = await client.get("/ui-api/platform-config/", headers={"Origin": PUBLIC_URL})
    assert response.is_success, response.text
    assert response.headers["access-control-allow-origin"] == PUBLIC_URL
    varied = [v.strip().lower() for line in response.headers.get_list("vary") for v in line.split(",")]
    assert varied.count("origin") == 1, response.headers


async def test_redirect_stays_on_the_requested_host(client: httpx.AsyncClient) -> None:
    """A redirect that the backend builds from its Host must not name the in-cluster service."""
    path = "/ui-api/platform-config"
    response = await client.get(path, follow_redirects=False)
    assert response.status_code in (301, 302, 307, 308), f"{path} no longer redirects; pick a route that does"
    assert response.headers["location"] == path + "/", response.headers["location"]
