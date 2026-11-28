"""What the rendered HAProxy does with hostnames, origins and redirects. No cluster needed.

The chart's HAProxy runs in front of a stub upstream, and the tests send chosen headers and raw paths.
"""

from __future__ import annotations

import re
from collections.abc import Iterator

import pytest
from helpers.haproxy import Proxy, Reply, render_config, running_proxy

APP = "app.example.com"
ORIGIN = f"https://{APP}"
HOSTS = {"ingress": {"hostnames": [APP]}}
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


def test_prefix_keeps_the_old_match_and_grants_a_look_alike_origin() -> None:
    with running_proxy({**HOSTS, "haproxy": {"corsOriginMatch": "prefix"}}) as proxy:
        look_alike = f"{ORIGIN}.evil.example"
        answer = preflight(proxy, look_alike)
        assert answer.headers["access-control-allow-origin"] == look_alike
        assert answer.headers["access-control-allow-methods"] == "*"
        assert "access-control-allow-credentials" not in answer.headers  # the old preflight answer
        reply = proxy.send("/ui-api/x", APP, [("Origin", look_alike)])
        assert reply.headers["access-control-allow-origin"] == look_alike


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
    values = {**HOSTS, "logfire-ai-gateway": {"enabled": True}}
    named = set(re.findall(r"(?m)^\s*http-request set-header Host (logfire-[^.]+)\.default\.svc", render_config(values)))
    assert len(named) == 7
    with running_proxy(values) as proxy:
        for service in sorted(named):
            reply = proxy.send("/", APP, [("X-Stub-Location", f"http://{service}.default.svc.cluster.local:8000/p")])
            assert reply.headers["location"] == "/p", service


def test_x_forwarded_host_is_kept_unless_overwrite_sets_it_from_the_host(default: Proxy) -> None:
    sent = [("X-Forwarded-Host", "chosen-by-client.example")]
    default.send("/", APP, sent)
    assert default.upstream_requests[-1]["x-forwarded-host"] == "chosen-by-client.example"
    with running_proxy({**HOSTS, "haproxy": {"overwriteForwardedHost": True}}) as proxy:
        proxy.send("/", APP, sent)
        assert proxy.upstream_requests[-1]["x-forwarded-host"] == APP
