"""Verify the chart's rendered `transform/egress_scrub` processor with the real OTEL Collector.

No cluster is needed: the test renders `templates/logfire-otel-collector-cfg.yaml` with
`telemetry.collector.egressScrubbing.enabled=true`, runs the chart's pinned
`opentelemetry-collector-contrib` image against a local mock OTLP/HTTP receiver, sends
synthetic OTLP traces, metrics, and logs containing canary strings, and asserts that:

1. Zero canary strings appear anywhere in the exported OTLP payloads.
2. Required debugging and alerting fields (query time-window timestamps, HTTP route/status,
   opaque UUIDs, error categories, `/v1/info` target, and K8s Warning event metadata) survive.
"""

from __future__ import annotations

import gzip
import json
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import urllib.request
import uuid
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import pytest
import yaml

CHART = Path(__file__).resolve().parents[2] / "charts" / "logfire"

CRITICAL_CANARIES = [
    "alice.canary@secretcorp.example",
    "CANARY_LLM_PROMPT_TEXT",
    "CANARY_LLM_RESPONSE_TEXT",
    "CANARY_SYSTEM_INSTRUCTION",
    "CANARY_TOOL_DEFINITION",
    "CANARY_FINAL_RESULT",
    "CANARY_SELECT_CUSTOMER_RECORDS",
    "CANARY_QUERY_AST_LITERAL",
    "CANARY_PREDICATE_SECRET",
    "CANARY_WHERE_CLAUSE_LITERAL",
    "CANARY_MCP_USER_JANE_DOE",
    "CANARY_MCP_NATURAL_LANGUAGE_INTENT",
    "CANARY_BEARER_TOKEN_99999",
    "pylf_v1_us_canary_secret_token_888",
    "canary_db_password_777",
    "CANARY_QUERY_STRING_PARAM",
    "CANARY_FASTAPI_MSG_SQL",
    "CANARY_COOKIE_SESSION_666",
    "203.0.113.42",
    "CANARY_POISONED_NOT_A_TIMESTAMP",
    "CANARY_TRAILING_TIMESTAMP_BYPASS",
    "CANARY_MIXED_CASE_AUTH_HEADER",
    "CANARY_SLICE_HEADER_VALUE",
    "CANARY_MULTILINE_QUERY_LINE2",
    "CANARY_CTE_SQL_SECRET",
    "CANARY_NESTED_SLICE_SECRET",
    "CANARY_NESTED_MAP_PASS",
    "CANARY_NESTED_TOKEN_999",
    "CANARY_POISONED_TAG_TOKEN",
    "CANARY_SELECT_NO_FROM_LITERAL",
    "CANARY_K8S_ANNOTATION_SECRET",
    "CANARY_K8S_MANAGED_FIELD",
]

ENTITY_NAME_CANARIES = [
    "CANARY_SECRET_ORG_SLUG",
    "CANARY_SECRET_PROJECT_SLUG",
    "CANARY_IDP_GROUP_EXECS",
    "CANARY_MAPPING_GROUP_ADMIN",
    "CANARY_MATCHED_GROUP_DEV",
    "CANARY_MAPPED_GROUP_FINANCE",
    "CANARY_PROVIDER_GROUP_UNMAPPED",
    "CANARY_EVIDENCE_GROUP_LEGACY",
    "CANARY_DASHBOARD_SLUG",
    "CANARY_X_LOGFIRE_CONTEXT_ORG",
]


@dataclass
class CollectorHarness:
    otlp_http_url: str
    received: dict[str, list[dict[str, Any]]] = field(
        default_factory=lambda: {"traces": [], "metrics": [], "logs": []}
    )
    lock: threading.Lock = field(default_factory=threading.Lock)

    def post_otlp(self, signal: str, payload: dict[str, Any]) -> None:
        body = json.dumps(payload).encode()
        req = urllib.request.Request(
            f"{self.otlp_http_url}/v1/{signal}",
            data=body,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=10) as resp:
            assert resp.status == 200, (signal, resp.status)

    def wait_for(self, signal: str, min_count: int = 1, timeout: float = 15.0) -> list[dict[str, Any]]:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            with self.lock:
                if len(self.received[signal]) >= min_count:
                    return list(self.received[signal])
            time.sleep(0.1)
        with self.lock:
            raise AssertionError(
                f"Timed out waiting for {min_count} {signal} batch(es); got {len(self.received[signal])}"
            )


def _free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def _render_collector_config(*, scrub_entity_names: bool = False) -> dict[str, Any]:
    cmd = [
        "helm",
        "template",
        "lf",
        str(CHART),
        "--show-only",
        "templates/logfire-otel-collector-cfg.yaml",
        "--set",
        "adminEmail=test@example.com",
        "--set",
        "objectStore.uri=s3://test-bucket",
        "--set",
        "telemetry.collector.egressScrubbing.enabled=true",
        "--set",
        f"telemetry.collector.egressScrubbing.scrubEntityNames={'true' if scrub_entity_names else 'false'}",
        "--set",
        "telemetry.collector.queueStorage.enabled=false",
        "--set",
        "telemetry.collector.selfMetrics.enabled=false",
    ]
    rendered = subprocess.run(cmd, check=True, capture_output=True, text=True, timeout=60).stdout
    cm = yaml.safe_load(rendered)
    return yaml.safe_load(cm["data"]["otel-collector-config.yaml"])


def _standalone_config(
    rendered_cfg: dict[str, Any], *, otlp_http_port: int, otlp_grpc_port: int, health_port: int, mock_port: int
) -> dict[str, Any]:
    """Adapt the rendered ConfigMap for standalone container testing while keeping transform/egress_scrub verbatim."""
    cfg = yaml.safe_load(yaml.safe_dump(rendered_cfg))
    cfg["receivers"]["otlp"]["protocols"]["grpc"]["endpoint"] = f"127.0.0.1:{otlp_grpc_port}"
    cfg["receivers"]["otlp"]["protocols"]["http"]["endpoint"] = f"127.0.0.1:{otlp_http_port}"
    cfg["extensions"]["health_check"]["endpoint"] = f"127.0.0.1:{health_port}"
    cfg["service"]["telemetry"]["metrics"]["readers"][0]["pull"]["exporter"]["prometheus"]["host"] = "127.0.0.1"
    cfg["service"]["telemetry"]["metrics"]["readers"][0]["pull"]["exporter"]["prometheus"]["port"] = _free_port()

    # Remove k8s_attributes (requires in-cluster K8s API) while keeping memory_limiter and transform/egress_scrub intact.
    cfg["processors"].pop("k8s_attributes", None)
    for pipeline in cfg["service"]["pipelines"].values():
        pipeline["processors"] = [p for p in pipeline["processors"] if p != "k8s_attributes"]

    # Point otlp_http at the local mock receiver with JSON encoding and fast batch flush.
    cfg["exporters"]["otlp_http"] = {
        "endpoint": f"http://127.0.0.1:{mock_port}",
        "encoding": "json",
        "tls": {"insecure": True},
        "sending_queue": {
            "enabled": True,
            "batch": {"flush_timeout": "200ms", "min_size": 1, "max_size": 1048576},
        },
    }
    return cfg


@contextmanager
def running_collector(*, scrub_entity_names: bool = False) -> Iterator[CollectorHarness]:
    assert shutil.which("docker"), "These tests run otelcol-contrib in a container and need docker"
    received: dict[str, list[dict[str, Any]]] = {"traces": [], "metrics": [], "logs": []}
    lock = threading.Lock()

    class MockOtlpHandler(BaseHTTPRequestHandler):
        def do_POST(self) -> None:  # noqa: N802
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            if self.headers.get("Content-Encoding", "").lower() == "gzip":
                raw = gzip.decompress(raw)
            body = json.loads(raw.decode("utf-8"))
            signal = self.path.rstrip("/").rsplit("/", 1)[-1]
            with lock:
                if signal in received:
                    received[signal].append(body)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")

        def log_message(self, *args: object) -> None:
            pass

    mock_server = ThreadingHTTPServer(("127.0.0.1", 0), MockOtlpHandler)
    threading.Thread(target=mock_server.serve_forever, daemon=True).start()
    mock_port = mock_server.server_address[1]

    otlp_http_port = _free_port()
    otlp_grpc_port = _free_port()
    health_port = _free_port()
    rendered = _render_collector_config(scrub_entity_names=scrub_entity_names)
    cfg = _standalone_config(
        rendered,
        otlp_http_port=otlp_http_port,
        otlp_grpc_port=otlp_grpc_port,
        health_port=health_port,
        mock_port=mock_port,
    )

    values = yaml.safe_load((CHART / "values.yaml").read_text())
    image_cfg = values["telemetry"]["collector"]["image"]
    image = f"{image_cfg['repository']}:{image_cfg['tag']}"
    name = f"logfire-chart-test-otelcol-{uuid.uuid4().hex[:8]}"

    with tempfile.TemporaryDirectory() as directory:
        Path(directory).chmod(0o755)
        cfg_path = Path(directory) / "otel-collector-config.yaml"
        cfg_path.write_text(yaml.safe_dump(cfg, sort_keys=False))
        cfg_path.chmod(0o644)
        subprocess.run(
            [
                "docker",
                "run",
                "-d",
                "--name",
                name,
                "--network",
                "host",
                "-v",
                f"{directory}:/etc/otelcol:ro,z",
                image,
                "--config=/etc/otelcol/otel-collector-config.yaml",
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=300,
        )
        try:
            deadline = time.monotonic() + 30
            while True:
                try:
                    with urllib.request.urlopen(f"http://127.0.0.1:{health_port}/", timeout=1) as resp:
                        if resp.status == 200:
                            break
                except OSError:
                    logs = subprocess.run(["docker", "logs", name], capture_output=True, text=True)
                    assert time.monotonic() < deadline, logs.stdout + logs.stderr
                    time.sleep(0.2)
            yield CollectorHarness(f"http://127.0.0.1:{otlp_http_port}", received, lock)
        finally:
            subprocess.run(["docker", "rm", "-f", name], capture_output=True, timeout=60)
            mock_server.shutdown()


def _kv(key: str, value: Any) -> dict[str, Any]:
    if isinstance(value, bool):
        return {"key": key, "value": {"boolValue": value}}
    if isinstance(value, int):
        return {"key": key, "value": {"intValue": str(value)}}
    return {"key": key, "value": {"stringValue": str(value)}}


def _str_array(key: str, values: list[str]) -> dict[str, Any]:
    return {
        "key": key,
        "value": {"arrayValue": {"values": [{"stringValue": v} for v in values]}},
    }


def _attrs_to_dict(attrs: list[dict[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for item in attrs:
        v = item["value"]
        if "stringValue" in v:
            out[item["key"]] = v["stringValue"]
        elif "intValue" in v:
            out[item["key"]] = int(v["intValue"])
        elif "boolValue" in v:
            out[item["key"]] = v["boolValue"]
        else:
            out[item["key"]] = v
    return out


def _assert_zero_canaries(
    payloads: list[dict[str, Any]], label: str, *, include_entity_names: bool = False
) -> None:
    serialized = json.dumps(payloads)
    targets = CRITICAL_CANARIES + (ENTITY_NAME_CANARIES if include_entity_names else [])
    leaked = [c for c in targets if c in serialized]
    assert not leaked, f"Canaries leaked in exported {label}: {leaked}\nPayload: {serialized}"


@pytest.fixture(scope="module")
def collector() -> Iterator[CollectorHarness]:
    with running_collector(scrub_entity_names=False) as harness:
        yield harness


@pytest.fixture(scope="module")
def strict_collector() -> Iterator[CollectorHarness]:
    with running_collector(scrub_entity_names=True) as harness:
        yield harness


def test_traces_scrub_all_canaries_and_preserve_query_window_and_debugging_fields(
    collector: CollectorHarness,
) -> None:
    fastapi_args = json.dumps(
        {
            "spans_since": "2026-12-08T10:00:00Z",
            "spans_until": "2026-12-08T10:15:00Z",
            "min_timestamp": "2026-12-08T09:00:00Z",
            "max_timestamp": "2026-12-08T09:30:00Z",
            "request": {
                "min_start_timestamp": "2026-12-08T08:00:00Z",
                "max_start_timestamp": "2026-12-08T08:45:00Z",
                "sql": "SELECT * FROM records WHERE email = 'alice.canary@secretcorp.example' -- CANARY_SELECT_CUSTOMER_RECORDS",
            },
            "org_user": {"email": "alice.canary@secretcorp.example", "organization": {"organization_name": "CANARY_SECRET_ORG_SLUG"}},
        }
    )
    poisoned_args = json.dumps(
        {
            "spans_since": "CANARY_POISONED_NOT_A_TIMESTAMP",
            "spans_until": "2026-12-08T10:00:00Z; CANARY_TRAILING_TIMESTAMP_BYPASS",
            "min_timestamp": "2026-12-08T10:00:00.123456+00:00",
        }
    )
    now_ns = str(time.time_ns())
    payload = {
        "resourceSpans": [
            {
                "resource": {
                    "attributes": [
                        _kv("service.name", "logfire-backend"),
                        _kv("deployment.environment.name", "staging"),
                    ]
                },
                "scopeSpans": [
                    {
                        "scope": {"name": "opentelemetry.instrumentation.fastapi"},
                        "spans": [
                            {
                                "traceId": "0102030405060708090a0b0c0d0e0f10",
                                "spanId": "0102030405060708",
                                "name": "POST /ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/?q=CANARY_QUERY_STRING_PARAM",
                                "kind": 2,
                                "startTimeUnixNano": now_ns,
                                "endTimeUnixNano": now_ns,
                                "status": {
                                    "code": 2,
                                    "message": (
                                        "Failed for alice.canary@secretcorp.example on "
                                        "/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/?state=(ok)&q=CANARY_QUERY_STRING_PARAM "
                                        "with Bearer CANARY_BEARER_TOKEN_99999"
                                    ),
                                },
                                "attributes": [
                                    _kv("fastapi.arguments.values", fastapi_args),
                                    _kv("fastapi.arguments.errors", "bad email alice.canary@secretcorp.example"),
                                    _kv("http.route", "/ui-api/organizations/{organization}/projects/{project}/query/"),
                                    _kv("http.method", "POST"),
                                    _kv("http.response.status_code", 500),
                                    _kv("url.path", "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"),
                                    _kv("url.full", "https://tenant.example.com/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/?token=CANARY_QUERY_STRING_PARAM\nCANARY_MULTILINE_QUERY_LINE2"),
                                    _kv("http.target", "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/?q=CANARY_QUERY_STRING_PARAM"),
                                    _kv("http.url", "https://tenant.example.com/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/?q=CANARY_QUERY_STRING_PARAM"),
                                    _kv("url.query", "q=CANARY_QUERY_STRING_PARAM"),
                                    _kv("logfire.organization.id", "11111111-2222-3333-4444-555555555555"),
                                    _kv("logfire.project.id", "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
                                    _kv("logfire.organization.name", "CANARY_SECRET_ORG_SLUG"),
                                    _kv("organization_name", "CANARY_SECRET_ORG_SLUG"),
                                    _kv("project_name", "CANARY_SECRET_PROJECT_SLUG"),
                                    _kv("logfire.fusionfire_query", True),
                                    _kv("logfire.dashboard.slug", "CANARY_DASHBOARD_SLUG"),
                                    _kv("user_provider_groups", "CANARY_IDP_GROUP_EXECS"),
                                    _str_array("mapping_group_ids", ["CANARY_MAPPING_GROUP_ADMIN", "CANARY_MATCHED_GROUP_DEV"]),
                                    _str_array("matched_group_ids", ["CANARY_MATCHED_GROUP_DEV"]),
                                    _kv("mapped_group", "CANARY_MAPPED_GROUP_FINANCE"),
                                    _kv("provider_group", "CANARY_PROVIDER_GROUP_UNMAPPED"),
                                    _str_array("evidence_groups", ["CANARY_EVIDENCE_GROUP_LEGACY"]),
                                    _kv("http.request.headers", '{"cookie": "CANARY_COOKIE_SESSION_666"}'),
                                    _kv("http.response.headers", '{"set-cookie": "CANARY_COOKIE_SESSION_666"}'),
                                    _kv("http.request.header.Authorization", "Bearer CANARY_MIXED_CASE_AUTH_HEADER"),
                                    _kv("http.response.header.x-logfire-context", "CANARY_X_LOGFIRE_CONTEXT_ORG/CANARY_SECRET_PROJECT_SLUG"),
                                    _kv("http.response.header.x-ff-worker-pool", "interactive-pool-1"),
                                    _kv("http.response.header.x_api_version", "2026-12-01"),
                                    _kv("http.request.header.cf_ray", "8f1234567890abcd-IAD"),
                                    _kv("http.request.header.content_type", "application/json"),
                                    {
                                        "key": "http.request.header.x_custom_slice",
                                        "value": {"arrayValue": {"values": [{"stringValue": "CANARY_SLICE_HEADER_VALUE"}]}},
                                    },
                                    _kv("http.request.header.cookie", "session=CANARY_COOKIE_SESSION_666"),
                                    _kv("http.request.header.cf_connecting_ip", "203.0.113.42"),
                                    _kv("http.request.header.x_forwarded_for", "203.0.113.42"),
                                    _kv("client.address", "203.0.113.42"),
                                    _kv("http.client_ip", "203.0.113.42"),
                                    _kv("net.peer.ip", "203.0.113.42"),
                                    {
                                        "key": "logfire.tags",
                                        "value": {
                                            "arrayValue": {
                                                "values": [
                                                    {"stringValue": "alerts"},
                                                    {"stringValue": "alert-runner"},
                                                ]
                                            }
                                        },
                                    },
                                    {
                                        "key": "credentials",
                                        "value": {
                                            "arrayValue": {
                                                "values": [
                                                    {"stringValue": "Bearer CANARY_NESTED_SLICE_SECRET"},
                                                    {"stringValue": "ok"},
                                                ]
                                            }
                                        },
                                    },
                                    {
                                        "key": "details",
                                        "value": {
                                            "kvlistValue": {
                                                "values": [
                                                    {
                                                        "key": "dsn",
                                                        "value": {
                                                            "stringValue": "postgres://user:CANARY_NESTED_MAP_PASS@db:5432/app"
                                                        },
                                                    },
                                                    {
                                                        "key": "nested",
                                                        "value": {
                                                            "arrayValue": {
                                                                "values": [
                                                                    {"stringValue": "pylf_v1_us_CANARY_NESTED_TOKEN_999"}
                                                                ]
                                                            }
                                                        },
                                                    },
                                                ]
                                            }
                                        },
                                    },
                                    _kv(
                                        "logfire.msg",
                                        "POST /ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/ "
                                        "? json_rows='true' & sql='select de…CANARY_FASTAPI_MSG_SQL'",
                                    ),
                                ],
                                "events": [
                                    {
                                        "timeUnixNano": now_ns,
                                        "name": "exception",
                                        "attributes": [
                                            _kv("exception.type", "FusionfireResponseError"),
                                            _kv(
                                                "exception.message",
                                                "Query exceeded memory limits for alice.canary@secretcorp.example "
                                                "on /organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG "
                                                "with Bearer CANARY_BEARER_TOKEN_99999 and pylf_v1_us_canary_secret_token_888",
                                            ),
                                            _kv(
                                                "exception.stacktrace",
                                                "postgres://user:canary_db_password_777@db.internal:5432/crud "
                                                "at /organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/?q=CANARY_QUERY_STRING_PARAM "
                                                "in query_runner.py:42: OutOfMemory",
                                            ),
                                        ],
                                    }
                                ],
                            },
                            {
                                "traceId": "0102030405060708090a0b0c0d0e0f10",
                                "spanId": "1112131415161718",
                                "name": "gen_ai_and_sql_and_mcp",
                                "kind": 1,
                                "startTimeUnixNano": now_ns,
                                "endTimeUnixNano": now_ns,
                                "attributes": [
                                    _kv("fastapi.arguments.values", poisoned_args),
                                    _kv("gen_ai.input.messages", "CANARY_LLM_PROMPT_TEXT"),
                                    _kv("gen_ai.output.messages", "CANARY_LLM_RESPONSE_TEXT"),
                                    _kv("gen_ai.system_instructions", "CANARY_SYSTEM_INSTRUCTION"),
                                    _kv("gen_ai.tool.definitions", "CANARY_TOOL_DEFINITION"),
                                    _kv("pydantic_ai.all_messages", "CANARY_LLM_PROMPT_TEXT"),
                                    _kv("final_result", "CANARY_FINAL_RESULT"),
                                    _kv("gen_ai.request.model", "claude-sonnet-4"),
                                    _kv("gen_ai.usage.input_tokens", 123),
                                    _kv("sql", "SELECT * FROM records -- CANARY_SELECT_CUSTOMER_RECORDS"),
                                    _kv("query", "SELECT * FROM records -- CANARY_SELECT_CUSTOMER_RECORDS"),
                                    _kv("query_ast", "CANARY_QUERY_AST_LITERAL"),
                                    _kv("predicate", "CANARY_PREDICATE_SECRET"),
                                    _kv("where", "CANARY_WHERE_CLAUSE_LITERAL"),
                                    _kv("db.statement", "SELECT id FROM organizations WHERE id = $1 -- alice.canary@secretcorp.example"),
                                    _kv("db.query.text", "SELECT id FROM organizations WHERE id = $1"),
                                    _kv("db.operation.name", "SELECT"),
                                    _kv("db.namespace", "crud"),
                                    _kv("db.response.returned_rows", 7),
                                    _kv("mcp.user_name", "CANARY_MCP_USER_JANE_DOE"),
                                    _kv("mcp.intent", "CANARY_MCP_NATURAL_LANGUAGE_INTENT"),
                                    _kv("mcp.organization", "CANARY_SECRET_ORG_SLUG"),
                                    _kv("mcp.project", "CANARY_SECRET_PROJECT_SLUG"),
                                    _kv("enduser.id", "CANARY_MCP_USER_JANE_DOE"),
                                    _kv("mcp.tool_name", "arbitrary_query"),
                                    _kv("logfire.msg", "SELECT 'CANARY_SELECT_NO_FROM_LITERAL'"),
                                    {
                                        "key": "logfire.tags",
                                        "value": {
                                            "arrayValue": {
                                                "values": [
                                                    {"stringValue": "Bearer CANARY_POISONED_TAG_TOKEN"},
                                                ]
                                            }
                                        },
                                    },
                                    _kv("timerange", "15m"),
                                ],
                            },
                        ],
                    }
                ],
            }
        ]
    }

    collector.post_otlp("traces", payload)
    batches = collector.wait_for("traces", min_count=1)
    _assert_zero_canaries(batches, "traces")

    spans = [
        s
        for b in batches
        for rs in b.get("resourceSpans", [])
        for ss in rs.get("scopeSpans", [])
        for s in ss.get("spans", [])
    ]
    assert len(spans) == 2

    fastapi_span = next(s for s in spans if s["spanId"] == "0102030405060708")
    fa_attrs = _attrs_to_dict(fastapi_span["attributes"])
    assert fa_attrs["logfire.query.spans_since"] == "2026-12-08T10:00:00Z"
    assert fa_attrs["logfire.query.spans_until"] == "2026-12-08T10:15:00Z"
    assert fa_attrs["logfire.query.min_timestamp"] == "2026-12-08T09:00:00Z"
    assert fa_attrs["logfire.query.max_timestamp"] == "2026-12-08T09:30:00Z"
    assert fa_attrs["logfire.query.min_start_timestamp"] == "2026-12-08T08:00:00Z"
    assert fa_attrs["logfire.query.max_start_timestamp"] == "2026-12-08T08:45:00Z"
    assert "fastapi.arguments.values" not in fa_attrs
    assert "fastapi.arguments.errors" not in fa_attrs
    assert fa_attrs["http.route"] == "/ui-api/organizations/{organization}/projects/{project}/query/"
    assert fa_attrs["url.path"] == "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"
    assert fa_attrs["http.target"] == "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"
    assert fa_attrs["logfire.msg"] == "POST /ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"
    assert fa_attrs["http.response.header.x-ff-worker-pool"] == "interactive-pool-1"
    assert fa_attrs["http.response.header.x_api_version"] == "2026-12-01"
    assert fa_attrs["http.response.header.x-logfire-context"] == "CANARY_X_LOGFIRE_CONTEXT_ORG/CANARY_SECRET_PROJECT_SLUG"
    assert fa_attrs["http.request.header.cf_ray"] == "8f1234567890abcd-IAD"
    assert fa_attrs["http.request.header.content_type"] == "application/json"
    assert "http.request.header.Authorization" not in fa_attrs
    assert "http.request.header.x_custom_slice" not in fa_attrs
    assert fa_attrs["logfire.organization.id"] == "11111111-2222-3333-4444-555555555555"
    assert fa_attrs["logfire.organization.name"] == "CANARY_SECRET_ORG_SLUG"
    assert fa_attrs["organization_name"] == "CANARY_SECRET_ORG_SLUG"
    assert fa_attrs["project_name"] == "CANARY_SECRET_PROJECT_SLUG"
    assert fa_attrs["user_provider_groups"] == "CANARY_IDP_GROUP_EXECS"
    assert fa_attrs["mapping_group_ids.0"] == "CANARY_MAPPING_GROUP_ADMIN"
    assert fa_attrs["matched_group_ids.0"] == "CANARY_MATCHED_GROUP_DEV"
    assert fa_attrs["mapped_group"] == "CANARY_MAPPED_GROUP_FINANCE"
    assert fa_attrs["provider_group"] == "CANARY_PROVIDER_GROUP_UNMAPPED"
    assert fa_attrs["evidence_groups.0"] == "CANARY_EVIDENCE_GROUP_LEGACY"
    assert fa_attrs["logfire.fusionfire_query"] is True
    assert fa_attrs["logfire.tags"] == {
        "arrayValue": {"values": [{"stringValue": "alerts"}, {"stringValue": "alert-runner"}]}
    }
    assert fa_attrs["credentials.0"] == "Bearer [REDACTED]"
    assert fa_attrs["details.dsn"] == "postgres://[REDACTED]@db:5432/app"
    assert fa_attrs["details.nested.0"] == "[REDACTED_TOKEN]"
    assert fastapi_span["name"] == "POST /ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"

    exc_attrs = _attrs_to_dict(fastapi_span["events"][0]["attributes"])
    assert exc_attrs["exception.type"] == "FusionfireResponseError"
    assert "Query exceeded memory limits" in exc_attrs["exception.message"]
    assert "[REDACTED_EMAIL]" in exc_attrs["exception.message"]
    assert "Bearer [REDACTED]" in exc_attrs["exception.message"]
    assert "[REDACTED_TOKEN]" in exc_attrs["exception.message"]
    assert "://[REDACTED]@" in exc_attrs["exception.stacktrace"]
    assert "/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/" in exc_attrs["exception.stacktrace"]
    assert "in query_runner.py:42: OutOfMemory" in exc_attrs["exception.stacktrace"]

    second_span = next(s for s in spans if s["spanId"] == "1112131415161718")
    s2_attrs = _attrs_to_dict(second_span["attributes"])
    assert "logfire.query.spans_since" not in s2_attrs  # poisoned non-ISO timestamp rejected
    assert "logfire.query.spans_until" not in s2_attrs  # timestamp with trailing payload rejected
    assert s2_attrs["logfire.query.min_timestamp"] == "2026-12-08T10:00:00.123456+00:00"
    assert s2_attrs["db.statement"] == "SELECT id FROM organizations WHERE id = $1 -- [REDACTED_EMAIL]"
    assert s2_attrs["db.query.text"] == "SELECT id FROM organizations WHERE id = $1"
    assert s2_attrs["db.operation.name"] == "SELECT"
    assert s2_attrs["db.namespace"] == "crud"
    assert s2_attrs["db.response.returned_rows"] == 7
    assert s2_attrs["gen_ai.request.model"] == "claude-sonnet-4"
    assert s2_attrs["gen_ai.usage.input_tokens"] == 123
    assert s2_attrs["mcp.tool_name"] == "arbitrary_query"
    assert s2_attrs["timerange"] == "15m"
    assert s2_attrs["logfire.msg"] == "[REDACTED_SQL]"


def test_metrics_scrub_query_strings_while_preserving_routes_and_org_names(collector: CollectorHarness) -> None:
    now_ns = str(time.time_ns())
    payload = {
        "resourceMetrics": [
            {
                "resource": {
                    "attributes": [
                        _kv("service.name", "logfire-ff-ingest"),
                        _kv("deployment.environment.name", "staging"),
                    ]
                },
                "scopeMetrics": [
                    {
                        "scope": {"name": "logfire"},
                        "metrics": [
                            {
                                "name": "http.server.duration",
                                "sum": {
                                    "aggregationTemporality": 1,
                                    "isMonotonic": True,
                                    "dataPoints": [
                                        {
                                            "timeUnixNano": now_ns,
                                            "asInt": "5",
                                            "attributes": [
                                                _kv("organization_id", "11111111-2222-3333-4444-555555555555"),
                                                _kv("organization_name", "CANARY_SECRET_ORG_SLUG"),
                                                _kv("project_name", "CANARY_SECRET_PROJECT_SLUG"),
                                                _kv("http.target", "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/?q=CANARY_QUERY_STRING_PARAM"),
                                                _kv("http.status_code", 200),
                                            ],
                                        },
                                        {
                                            "timeUnixNano": now_ns,
                                            "asInt": "2",
                                            "attributes": [
                                                _kv("http.method", "GET"),
                                                _kv("http.target", "/v1/info"),
                                                _kv("http.status_code", 200),
                                            ],
                                        },
                                    ],
                                },
                            }
                        ],
                    }
                ],
            }
        ]
    }

    collector.post_otlp("metrics", payload)
    batches = collector.wait_for("metrics", min_count=1)
    _assert_zero_canaries(batches, "metrics")

    dps = [
        dp
        for b in batches
        for rm in b.get("resourceMetrics", [])
        for sm in rm.get("scopeMetrics", [])
        for m in sm.get("metrics", [])
        for dp in m.get("sum", {}).get("dataPoints", [])
    ]
    assert len(dps) == 2
    first = _attrs_to_dict(dps[0]["attributes"])
    assert first["organization_id"] == "11111111-2222-3333-4444-555555555555"
    assert first["http.target"] == "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"
    assert first["organization_name"] == "CANARY_SECRET_ORG_SLUG"
    assert first["project_name"] == "CANARY_SECRET_PROJECT_SLUG"

    second = _attrs_to_dict(dps[1]["attributes"])
    assert second["http.target"] == "/v1/info"


def test_logs_scrub_app_logs_and_k8s_events_while_preserving_warning_metadata(
    collector: CollectorHarness,
) -> None:
    now_ns = str(time.time_ns())
    payload = {
        "resourceLogs": [
            {
                "resource": {
                    "attributes": [
                        _kv("service.name", "logfire-ff-query-api"),
                        _kv("deployment.environment.name", "staging"),
                    ]
                },
                "scopeLogs": [
                    {
                        "scope": {"name": "logfire"},
                        "logRecords": [
                            {
                                "timeUnixNano": now_ns,
                                "body": {
                                    "stringValue": (
                                        "User alice.canary@secretcorp.example ran "
                                        "WITH secret_cte AS (SELECT 'CANARY_CTE_SQL_SECRET') "
                                        "SELECT * FROM records WHERE x = 'CANARY_SELECT_CUSTOMER_RECORDS' "
                                        "on /organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG "
                                        "with Bearer CANARY_BEARER_TOKEN_99999 and pylf_v1_us_canary_secret_token_888"
                                    )
                                },
                                "attributes": [
                                    _kv("sql", "SELECT * FROM records -- CANARY_SELECT_CUSTOMER_RECORDS"),
                                    _kv("query_ast", "CANARY_QUERY_AST_LITERAL"),
                                    _kv("http.request.headers", '{"cookie": "CANARY_COOKIE_SESSION_666"}'),
                                    _kv("organization_id", "11111111-2222-3333-4444-555555555555"),
                                ],
                            },
                            {
                                "timeUnixNano": now_ns,
                                "body": {
                                    "stringValue": "Request failed with timeout from upstream worker; please select a project (retrying in {dur:?})"
                                },
                                "attributes": [
                                    _kv("organization_id", "11111111-2222-3333-4444-555555555555"),
                                ],
                            },
                            {
                                "timeUnixNano": now_ns,
                                "body": {
                                    "stringValue": (
                                        "Removing user from organization during sign-in sync: org is mapped to group "
                                        "CANARY_MAPPED_GROUP_FINANCE (EMEA Team) which is not in the user provider groups"
                                    )
                                },
                                "attributes": [
                                    _kv("organization_id", "11111111-2222-3333-4444-555555555555"),
                                    _str_array("user_provider_groups", ["CANARY_IDP_GROUP_EXECS"]),
                                    _str_array("mapping_group_ids", ["CANARY_MAPPING_GROUP_ADMIN"]),
                                    _str_array("matched_group_ids", ["CANARY_MATCHED_GROUP_DEV"]),
                                    _kv("mapped_group", "CANARY_MAPPED_GROUP_FINANCE (EMEA Team)"),
                                    _kv("provider_group", "CANARY_PROVIDER_GROUP_UNMAPPED"),
                                    _str_array("evidence_groups", ["CANARY_EVIDENCE_GROUP_LEGACY"]),
                                ],
                            },
                            {
                                "timeUnixNano": now_ns,
                                "body": {
                                    "kvlistValue": {
                                        "values": [
                                            {"key": "type", "value": {"stringValue": "ADDED"}},
                                            {
                                                "key": "object",
                                                "value": {
                                                    "kvlistValue": {
                                                        "values": [
                                                            {"key": "type", "value": {"stringValue": "Warning"}},
                                                            {"key": "reason", "value": {"stringValue": "BackOff"}},
                                                            {
                                                                "key": "note",
                                                                "value": {
                                                                    "stringValue": (
                                                                        'Back-off pulling image "ghcr.io/pydantic/logfire:latest" '
                                                                        "for alice.canary@secretcorp.example "
                                                                        "https://hook.example.com/cb?secret=CANARY_QUERY_STRING_PARAM"
                                                                    )
                                                                },
                                                            },
                                                            {
                                                                "key": "regarding",
                                                                "value": {
                                                                    "kvlistValue": {
                                                                        "values": [
                                                                            {"key": "kind", "value": {"stringValue": "Pod"}},
                                                                            {"key": "namespace", "value": {"stringValue": "default"}},
                                                                            {"key": "name", "value": {"stringValue": "logfire-backend-0"}},
                                                                        ]
                                                                    }
                                                                },
                                                            },
                                                            {
                                                                "key": "metadata",
                                                                "value": {
                                                                    "kvlistValue": {
                                                                        "values": [
                                                                            {"key": "name", "value": {"stringValue": "logfire-backend-0.1234"}},
                                                                            {
                                                                                "key": "annotations",
                                                                                "value": {
                                                                                    "kvlistValue": {
                                                                                        "values": [
                                                                                            {"key": "custom", "value": {"stringValue": "CANARY_K8S_ANNOTATION_SECRET"}}
                                                                                        ]
                                                                                    }
                                                                                },
                                                                            },
                                                                            {
                                                                                "key": "managedFields",
                                                                                "value": {"stringValue": "CANARY_K8S_MANAGED_FIELD"},
                                                                            },
                                                                        ]
                                                                    }
                                                                },
                                                            },
                                                        ]
                                                    }
                                                },
                                            },
                                        ]
                                    }
                                },
                                "attributes": [_kv("k8s.resource.name", "events")],
                            },
                        ],
                    }
                ],
            }
        ]
    }

    collector.post_otlp("logs", payload)
    batches = collector.wait_for("logs", min_count=1)
    _assert_zero_canaries(batches, "logs")

    records = [
        lr
        for b in batches
        for rl in b.get("resourceLogs", [])
        for sl in rl.get("scopeLogs", [])
        for lr in sl.get("logRecords", [])
    ]
    assert len(records) == 4
    app_log = records[0]
    app_attrs = _attrs_to_dict(app_log["attributes"])
    assert app_attrs["organization_id"] == "11111111-2222-3333-4444-555555555555"
    assert "sql" not in app_attrs
    assert "query_ast" not in app_attrs
    assert "[REDACTED_EMAIL]" in app_log["body"]["stringValue"]
    assert "[REDACTED_SQL]" in app_log["body"]["stringValue"]

    # Normal English prose containing "with ... from", "select a project", and Rust "{dur:?}" must NOT be falsely redacted.
    english_log = records[1]
    assert english_log["body"]["stringValue"] == "Request failed with timeout from upstream worker; please select a project (retrying in {dur:?})"

    sso_log = records[2]
    sso_log_attrs = _attrs_to_dict(sso_log["attributes"])
    assert "CANARY_MAPPED_GROUP_FINANCE (EMEA Team)" in sso_log["body"]["stringValue"]
    assert sso_log_attrs["user_provider_groups.0"] == "CANARY_IDP_GROUP_EXECS"
    assert sso_log_attrs["mapping_group_ids.0"] == "CANARY_MAPPING_GROUP_ADMIN"
    assert sso_log_attrs["matched_group_ids.0"] == "CANARY_MATCHED_GROUP_DEV"
    assert sso_log_attrs["mapped_group"] == "CANARY_MAPPED_GROUP_FINANCE (EMEA Team)"
    assert sso_log_attrs["provider_group"] == "CANARY_PROVIDER_GROUP_UNMAPPED"
    assert sso_log_attrs["evidence_groups.0"] == "CANARY_EVIDENCE_GROUP_LEGACY"

    k8s_log = records[3]
    k8s_obj = _attrs_to_dict(
        _attrs_to_dict(k8s_log["body"]["kvlistValue"]["values"])["object"]["kvlistValue"]["values"]
    )
    assert k8s_obj["type"] == "Warning"
    assert k8s_obj["reason"] == "BackOff"
    assert 'Back-off pulling image "ghcr.io/pydantic/logfire:latest"' in k8s_obj["note"]
    assert "[REDACTED_EMAIL]" in k8s_obj["note"]
    meta = _attrs_to_dict(k8s_obj["metadata"]["kvlistValue"]["values"])
    assert "annotations" not in meta
    assert "managedFields" not in meta


def test_strict_scrub_entity_names_redacts_org_project_slugs_and_context_header(
    strict_collector: CollectorHarness,
) -> None:
    now_ns = str(time.time_ns())
    trace_payload = {
        "resourceSpans": [
            {
                "resource": {"attributes": [_kv("service.name", "logfire-backend")]},
                "scopeSpans": [
                    {
                        "scope": {"name": "opentelemetry.instrumentation.fastapi"},
                        "spans": [
                            {
                                "traceId": "2102030405060708090a0b0c0d0e0f10",
                                "spanId": "2102030405060708",
                                "name": "GET /ui-api/ai/tab_name_generator/CANARY_SECRET_ORG_SLUG/CANARY_SECRET_PROJECT_SLUG/ ? query='CANARY_FASTAPI_MSG_SQL'",
                                "kind": 2,
                                "startTimeUnixNano": now_ns,
                                "endTimeUnixNano": now_ns,
                                "attributes": [
                                    _kv("url.path", "/ui-api/organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG/query/"),
                                    _kv("http.target", "/ui-api/ai/tab_name_generator/CANARY_SECRET_ORG_SLUG/CANARY_SECRET_PROJECT_SLUG/?query=CANARY_QUERY_STRING_PARAM"),
                                    _kv("logfire.organization.name", "CANARY_SECRET_ORG_SLUG"),
                                    _kv("organization_name", "CANARY_SECRET_ORG_SLUG"),
                                    _kv("project_name", "CANARY_SECRET_PROJECT_SLUG"),
                                    _kv("mcp.organization", "CANARY_SECRET_ORG_SLUG"),
                                    _kv("mcp.project", "CANARY_SECRET_PROJECT_SLUG"),
                                    _kv("logfire.dashboard.slug", "CANARY_DASHBOARD_SLUG"),
                                    _str_array("user_provider_groups", ["CANARY_IDP_GROUP_EXECS"]),
                                    _str_array("mapping_group_ids", ["CANARY_MAPPING_GROUP_ADMIN", "CANARY_MATCHED_GROUP_DEV"]),
                                    _str_array("matched_group_ids", ["CANARY_MATCHED_GROUP_DEV"]),
                                    _kv("mapped_group", "CANARY_MAPPED_GROUP_FINANCE"),
                                    _kv("provider_group", "CANARY_PROVIDER_GROUP_UNMAPPED"),
                                    _str_array("evidence_groups", ["CANARY_EVIDENCE_GROUP_LEGACY"]),
                                    _kv("http.response.header.x-logfire-context", "CANARY_X_LOGFIRE_CONTEXT_ORG/CANARY_SECRET_PROJECT_SLUG"),
                                    _kv("http.response.header.x-ff-worker-pool", "interactive-pool-1"),
                                    _kv("logfire.msg", "GET /ui-api/ai/tab_name_generator/CANARY_SECRET_ORG_SLUG/CANARY_SECRET_PROJECT_SLUG/ ? query='CANARY_FASTAPI_MSG_SQL'"),
                                    _kv("logfire.organization.id", "11111111-2222-3333-4444-555555555555"),
                                ],
                                "events": [
                                    {
                                        "timeUnixNano": now_ns,
                                        "name": "exception",
                                        "attributes": [
                                            _kv("exception.type", "RuntimeError"),
                                            _kv("exception.message", "Failed on /organizations/CANARY_SECRET_ORG_SLUG/projects/CANARY_SECRET_PROJECT_SLUG"),
                                        ],
                                    }
                                ],
                            },
                            {
                                "traceId": "2102030405060708090a0b0c0d0e0f10",
                                "spanId": "3102030405060708",
                                "name": (
                                    "Removing user from organization during sign-in sync: org is mapped to group "
                                    "CANARY_MAPPED_GROUP_FINANCE (EMEA Team) which is not in the user provider groups"
                                ),
                                "kind": 1,
                                "startTimeUnixNano": now_ns,
                                "endTimeUnixNano": now_ns,
                                "attributes": [
                                    _kv("job_name", "sign-in sync"),
                                    _kv("user_id", "22222222-3333-4444-5555-666666666666"),
                                    _kv("organization_id", "11111111-2222-3333-4444-555555555555"),
                                    _str_array("valid_org_ids", ["11111111-2222-3333-4444-555555555555"]),
                                    _str_array("user_provider_groups", ["CANARY_IDP_GROUP_EXECS"]),
                                    _str_array("mapping_group_ids", ["CANARY_MAPPING_GROUP_ADMIN", "CANARY_MATCHED_GROUP_DEV"]),
                                    _str_array("matched_group_ids", ["CANARY_MATCHED_GROUP_DEV"]),
                                    _kv("mapped_group", "CANARY_MAPPED_GROUP_FINANCE (EMEA Team)"),
                                    _kv("provider_group", "CANARY_PROVIDER_GROUP_UNMAPPED"),
                                    _str_array("evidence_groups", ["CANARY_EVIDENCE_GROUP_LEGACY"]),
                                    _kv(
                                        "logfire.msg",
                                        "Removing user from organization during sign-in sync: org is mapped to group "
                                        "CANARY_MAPPED_GROUP_FINANCE (EMEA Team) which is not in the user provider groups",
                                    ),
                                ],
                            },
                        ],
                    }
                ],
            }
        ]
    }
    strict_collector.post_otlp("traces", trace_payload)
    batches = strict_collector.wait_for("traces", min_count=1)
    _assert_zero_canaries(batches, "strict traces", include_entity_names=True)

    spans = [
        s
        for b in batches
        for rs in b.get("resourceSpans", [])
        for ss in rs.get("scopeSpans", [])
        for s in ss.get("spans", [])
    ]
    assert len(spans) == 2

    span = next(s for s in spans if s["spanId"] == "2102030405060708")
    attrs = _attrs_to_dict(span["attributes"])
    assert span["name"] == "GET /ui-api/ai/tab_name_generator/{organization}/{project}/"
    assert attrs["url.path"] == "/ui-api/organizations/{organization}/projects/{project}/query/"
    assert attrs["http.target"] == "/ui-api/ai/tab_name_generator/{organization}/{project}/"
    assert attrs["logfire.msg"] == "GET /ui-api/ai/tab_name_generator/{organization}/{project}/"
    assert attrs["http.response.header.x-ff-worker-pool"] == "interactive-pool-1"
    assert "http.response.header.x-logfire-context" not in attrs
    assert "logfire.organization.name" not in attrs
    for group_key in (
        "user_provider_groups",
        "mapping_group_ids",
        "matched_group_ids",
        "mapped_group",
        "provider_group",
        "evidence_groups",
    ):
        assert not any(k == group_key or k.startswith(f"{group_key}.") for k in attrs)
    assert attrs["logfire.organization.id"] == "11111111-2222-3333-4444-555555555555"

    sso_span = next(s for s in spans if s["spanId"] == "3102030405060708")
    sso_attrs = _attrs_to_dict(sso_span["attributes"])
    expected_msg = (
        "Removing user from organization during sign-in sync: org is mapped to group "
        "{mapped_group} which is not in the user provider groups"
    )
    assert sso_span["name"] == expected_msg
    assert sso_attrs["logfire.msg"] == expected_msg
    assert sso_attrs["user_id"] == "22222222-3333-4444-5555-666666666666"
    assert sso_attrs["organization_id"] == "11111111-2222-3333-4444-555555555555"
    assert sso_attrs["valid_org_ids.0"] == "11111111-2222-3333-4444-555555555555"
    for group_key in (
        "user_provider_groups",
        "mapping_group_ids",
        "matched_group_ids",
        "mapped_group",
        "provider_group",
        "evidence_groups",
    ):
        assert not any(k == group_key or k.startswith(f"{group_key}.") for k in sso_attrs)

    log_payload = {
        "resourceLogs": [
            {
                "resource": {"attributes": [_kv("service.name", "logfire-backend")]},
                "scopeLogs": [
                    {
                        "scope": {"name": "logfire"},
                        "logRecords": [
                            {
                                "timeUnixNano": now_ns,
                                "body": {
                                    "stringValue": (
                                        "Removing user from organization during sign-in sync: org is mapped to group "
                                        "CANARY_MAPPED_GROUP_FINANCE (EMEA Team) which is not in the user provider groups"
                                    )
                                },
                                "attributes": [
                                    _kv("user_id", "22222222-3333-4444-5555-666666666666"),
                                    _kv("organization_id", "11111111-2222-3333-4444-555555555555"),
                                    _str_array("user_provider_groups", ["CANARY_IDP_GROUP_EXECS"]),
                                    _str_array("mapping_group_ids", ["CANARY_MAPPING_GROUP_ADMIN", "CANARY_MATCHED_GROUP_DEV"]),
                                    _str_array("matched_group_ids", ["CANARY_MATCHED_GROUP_DEV"]),
                                    _kv("mapped_group", "CANARY_MAPPED_GROUP_FINANCE (EMEA Team)"),
                                    _kv("provider_group", "CANARY_PROVIDER_GROUP_UNMAPPED"),
                                    _str_array("evidence_groups", ["CANARY_EVIDENCE_GROUP_LEGACY"]),
                                    _kv(
                                        "logfire.msg",
                                        "Removing user from organization during sign-in sync: org is mapped to group "
                                        "CANARY_MAPPED_GROUP_FINANCE (EMEA Team) which is not in the user provider groups",
                                    ),
                                ],
                            }
                        ],
                    }
                ],
            }
        ]
    }
    strict_collector.post_otlp("logs", log_payload)
    log_batches = strict_collector.wait_for("logs", min_count=1)
    _assert_zero_canaries(log_batches, "strict logs", include_entity_names=True)

    log_record = log_batches[0]["resourceLogs"][0]["scopeLogs"][0]["logRecords"][0]
    log_attrs = _attrs_to_dict(log_record["attributes"])
    assert log_record["body"]["stringValue"] == expected_msg
    assert log_attrs["logfire.msg"] == expected_msg
    assert log_attrs["user_id"] == "22222222-3333-4444-5555-666666666666"
    assert log_attrs["organization_id"] == "11111111-2222-3333-4444-555555555555"
    for group_key in (
        "user_provider_groups",
        "mapping_group_ids",
        "matched_group_ids",
        "mapped_group",
        "provider_group",
        "evidence_groups",
    ):
        assert not any(k == group_key or k.startswith(f"{group_key}.") for k in log_attrs)
