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


INTAKE = "ingest.example.com"
INTAKE_HOSTS = {**HOSTS, "intake": {"hostnames": [INTAKE]}}
INTAKE_PATHS = {
    "/v1/traces": "logfire-ff-ingest",
    "/v1/firehose/logs": "logfire-ff-ingest",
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


@pytest.mark.parametrize(
    "forwarded",
    [
        (INTAKE,),
        (f"{APP}, {INTAKE}",),
        (APP, INTAKE),
        (INTAKE.upper(),),
        (f"{INTAKE}:abc",),
        (f"{INTAKE}.",),
        (f"   {INTAKE}  ",),
        (*[APP] * 12, INTAKE),
        (",".join([APP] * 20 + [INTAKE]),),
    ],
    ids=["alone", "in-a-list", "second-line", "upper-case", "malformed-port", "trailing-dot", "padded", "13th-line", "21st-entry"],
)
def test_an_intake_host_named_in_x_forwarded_host_is_guarded(guarded: Proxy, forwarded: tuple[str, ...]) -> None:
    headers = [("X-Forwarded-Host", value) for value in forwarded]
    assert guarded.served_by("/v1/traces", APP, headers) == "logfire-ff-ingest"
    assert guarded.served_by("/ui-api/x", APP, headers) is None


def test_many_x_forwarded_host_lines_that_name_no_intake_host_are_not_guarded(guarded: Proxy) -> None:
    lines = [("X-Forwarded-Host", APP)] * 12
    assert guarded.served_by("/ui-api/x", APP, lines) == "logfire-backend"


def test_the_guard_reads_the_host_of_an_absolute_form_request_line(guarded: Proxy) -> None:
    assert guarded.served_by(f"http://{INTAKE}/auth-api/../v1/traces", None) is None


def test_a_ui_host_is_not_guarded_and_with_overwrite_only_the_host_counts(guarded: Proxy) -> None:
    for path in OTHER_PATHS.values():
        assert guarded.send(path, APP, [("X-Forwarded-Host", f"{APP}:8443")]).status == 200, path
    with running_proxy({**INTAKE_HOSTS, "haproxy": {"overwriteForwardedHost": True}}) as proxy:
        assert proxy.served_by("/ui-api/x", APP, [("X-Forwarded-Host", INTAKE)]) == "logfire-backend"
        assert proxy.served_by("/ui-api/x", INTAKE) is None


def test_without_intake_hostnames_no_host_is_guarded(default: Proxy) -> None:
    assert default.send("/ui-api/x", INTAKE).status == 200


@pytest.fixture(scope="module")
def validating() -> Iterator[Proxy]:
    with running_proxy({**HOSTS, "hostValidation": {"enabled": True}}) as proxy:
        yield proxy


def test_the_ui_answers_421_on_an_unlisted_host_and_other_backends_stay_open(validating: Proxy) -> None:
    for path in ("/", "/ui-api/platform-config/", "/auth-api/callback"):
        assert validating.send(path, APP.upper()).status == 200, path
        for host in ("other.example.com", f"{APP}.evil.example", f"{APP}:8443"):
            assert validating.send(path, host).status == 421, (path, host)
    for path in ("/v1/traces", "/v2/query", "/mcp", "/proxy", "/health"):
        assert validating.send(path, "other.example.com").status == 200, path
    assert preflight(validating, ORIGIN, host="other.example.com").status == 421, "a preflight gets the same answer"
    assert preflight(validating, ORIGIN).status == 204
    for host in ("10.1.2.3:8080", "logfire-service.default.svc.cluster.local:8080", None):  # internal callers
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


def test_every_x_forwarded_host_entry_on_every_line_must_be_listed(validating: Proxy) -> None:
    other = "other.example.com"
    assert validating.send("/", other, [("X-Forwarded-Host", APP)]).status == 421
    assert validating.send("/", APP, [("X-Forwarded-Host", other)]).status == 421
    assert validating.send("/", APP, [("X-Forwarded-Host", f"{APP}, {other}")]).status == 421
    assert validating.send("/", APP, [("X-Forwarded-Host", f"{APP}, {APP}")]).status == 200
    assert validating.send("/", APP, [("X-Forwarded-Host", f"  {APP.upper()}  ")]).status == 200
    assert validating.send("/", APP, [("X-Forwarded-Host", APP)] * 12).status == 200
    assert validating.send("/", APP, [("X-Forwarded-Host", APP)] * 12 + [("X-Forwarded-Host", other)]).status == 421
    assert validating.send("/", APP, [("X-Forwarded-Host", ",".join([APP] * 20 + [other]))]).status == 421
    assert validating.send("/", APP, [("X-Forwarded-Host", f"{APP},,{APP}")]).status == 421


def test_with_overwrite_host_validation_checks_only_the_host() -> None:
    values = {**HOSTS, "hostValidation": {"enabled": True}, "haproxy": {"overwriteForwardedHost": True}}
    with running_proxy(values) as proxy:
        assert proxy.send("/", APP, [("X-Forwarded-Host", "other.example.com")]).status == 200
        assert proxy.send("/", "other.example.com", [("X-Forwarded-Host", APP)]).status == 421


def test_the_intake_guard_runs_before_host_validation() -> None:
    with running_proxy({**INTAKE_HOSTS, "hostValidation": {"enabled": True}}) as proxy:
        assert [proxy.send(path, INTAKE).status for path in ("/", "/v1/traces")] == [404, 200]


def test_host_validation_lists_the_hostnames_that_the_ingress_serves_even_when_gateway_hostnames_is_set() -> None:
    values = {**HOSTS, "gateway": {"hostnames": ["leftover.example.com"]}, "hostValidation": {"enabled": True}}
    with running_proxy(values) as proxy:
        assert [proxy.send("/", host).status for host in (APP, "leftover.example.com", "other.example.com")] == [200, 200, 421]
