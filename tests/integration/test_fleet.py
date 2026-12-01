"""End-to-end Fleet (OpAMP) integration tests against a live cluster.

Exercises real OpAMP WebSocket sessions through `logfire-service` -> `logfire-opamp`
-> `logfire-backend-auth` + `logfire-fleet-control` for both Collector and SDK flavors:
enrollment, initial `RemoteConfig` delivery, `APPLIED` acknowledgment, live v2 rollout
delivery over an open WebSocket, and credential revocation (WS close 1008 + HTTP 401).
"""

from __future__ import annotations

import asyncio
import secrets
import time
import uuid
from typing import Any

import httpx
import pytest
import websockets

from conftest import META_ORG

pytestmark = pytest.mark.anyio

# OpAMP AgentCapabilities bit flags (per OpAMP 1.x protobuf specification)
CAP_REPORTS_STATUS = 1 << 0
CAP_ACCEPTS_REMOTE_CONFIG = 1 << 1
CAP_REPORTS_EFFECTIVE_CONFIG = 1 << 2
CAP_REPORTS_HEALTH = 1 << 11
CAP_REPORTS_REMOTE_CONFIG = 1 << 12
CAP_REPORTS_HEARTBEAT = 1 << 13

MANAGED_CAPS = (
    CAP_REPORTS_STATUS
    | CAP_ACCEPTS_REMOTE_CONFIG
    | CAP_REPORTS_EFFECTIVE_CONFIG
    | CAP_REPORTS_HEALTH
    | CAP_REPORTS_REMOTE_CONFIG
    | CAP_REPORTS_HEARTBEAT
)

COLLECTOR_V1 = """receivers:
  otlp:
    protocols:
      grpc: {}
processors:
  batch: {}
exporters:
  debug: {}
service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [batch]
      exporters: [debug]
"""

COLLECTOR_V2 = """receivers:
  otlp:
    protocols:
      grpc: {}
      http: {}
processors:
  batch:
    send_batch_size: 256
exporters:
  debug: {}
service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [batch]
      exporters: [debug]
"""

SDK_POLICY_V1 = {
    "schema": "logfire-sdk-policy/v1",
    "head_sampling": {"mode": "override", "ratio": 0.25},
    "signal_exports": {s: {"mode": "local"} for s in ("traces", "metrics", "logs")},
}

SDK_POLICY_V2 = {
    "schema": "logfire-sdk-policy/v1",
    "head_sampling": {"mode": "override", "ratio": 0.5},
    "signal_exports": {s: {"mode": "local"} for s in ("traces", "metrics", "logs")},
}


# ---------------------------------------------------------------------------
# Minimal OpAMP protobuf wire encoder / decoder (per OpAMP 1.x spec)
# ---------------------------------------------------------------------------
def _varint(n: int) -> bytes:
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def _field_varint(num: int, val: int) -> bytes:
    return b"" if val == 0 else _varint((num << 3) | 0) + _varint(val)


def _field_bytes(num: int, data: bytes) -> bytes:
    return b"" if not data else _varint((num << 3) | 2) + _varint(len(data)) + data


def _field_msg(num: int, data: bytes) -> bytes:
    return _varint((num << 3) | 2) + _varint(len(data)) + data


def _read_varint(buf: bytes, pos: int) -> tuple[int, int]:
    val = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7


def _parse_fields(buf: bytes) -> list[tuple[int, int, Any]]:
    pos = 0
    fields: list[tuple[int, int, Any]] = []
    while pos < len(buf):
        tag, pos = _read_varint(buf, pos)
        num = tag >> 3
        wt = tag & 7
        if wt == 0:
            val, pos = _read_varint(buf, pos)
            fields.append((num, wt, val))
        elif wt == 2:
            length, pos = _read_varint(buf, pos)
            fields.append((num, wt, buf[pos : pos + length]))
            pos += length
        elif wt == 1:
            fields.append((num, wt, buf[pos : pos + 8]))
            pos += 8
        elif wt == 5:
            fields.append((num, wt, buf[pos : pos + 4]))
            pos += 4
        else:
            raise ValueError(f"Unsupported protobuf wire type {wt}")
    return fields


def _kv_str(key: str, value: str) -> bytes:
    return _field_bytes(1, key.encode()) + _field_msg(2, _field_bytes(1, value.encode()))


def _kv_str_array(key: str, values: list[str]) -> bytes:
    arr = b"".join(_field_msg(1, _field_bytes(1, v.encode())) for v in values)
    return _field_bytes(1, key.encode()) + _field_msg(2, _field_msg(5, arr))


def _encode_agent_to_server(
    *,
    uid: bytes,
    seq: int,
    capabilities: int,
    service_name: str,
    remote_config_hash: bytes | None = None,
    remote_config_status: int | None = None,
    sdk_agent: bool = False,
) -> bytes:
    desc = _field_msg(1, _kv_str("service.name", service_name))
    if sdk_agent:
        desc += _field_msg(2, _kv_str("logfire.opamp.config_format", "logfire-sdk-policy/v1"))
        desc += _field_msg(
            2,
            _kv_str_array(
                "logfire.opamp.supported_controls",
                ["head_sampling", "signal_exports.traces", "signal_exports.metrics", "signal_exports.logs"],
            ),
        )
    parts = [
        _field_bytes(1, uid),
        _field_varint(2, seq),
        _field_msg(3, desc),
        _field_varint(4, capabilities),
        _field_msg(5, _field_varint(1, 1)),  # ComponentHealth { healthy: true }
    ]
    if remote_config_hash is not None and remote_config_status is not None:
        rcs = _field_bytes(1, remote_config_hash) + _field_varint(2, remote_config_status)
        parts.append(_field_msg(7, rcs))
    # OpAMP WebSocket frames begin with a 0x00 header byte (header varint = 0).
    return b"\x00" + b"".join(parts)


def _decode_server_to_agent(frame: bytes) -> dict[str, Any]:
    assert frame and frame[0] == 0, f"Expected 0x00 OpAMP header byte, got {frame[:4]!r}"
    out: dict[str, Any] = {"instance_uid": b"", "capabilities": 0, "remote_config": None, "error": None}
    for num, wt, val in _parse_fields(frame[1:]):
        if num == 1 and wt == 2:
            out["instance_uid"] = val
        elif num == 2 and wt == 2:
            out["error"] = val
        elif num == 3 and wt == 2:
            rc: dict[str, Any] = {"files": {}, "config_hash": b""}
            for rnum, rwt, rval in _parse_fields(val):
                if rnum == 2 and rwt == 2:
                    rc["config_hash"] = rval
                elif rnum == 1 and rwt == 2:
                    for mnum, mwt, mval in _parse_fields(rval):
                        if mnum == 1 and mwt == 2:
                            fname, fbody, fctype = "", b"", ""
                            for knum, kwt, kval in _parse_fields(mval):
                                if knum == 1 and kwt == 2:
                                    fname = kval.decode("utf-8", "replace")
                                elif knum == 2 and kwt == 2:
                                    for fnum, fwt, fval in _parse_fields(kval):
                                        if fnum == 1 and fwt == 2:
                                            fbody = fval
                                        elif fnum == 2 and fwt == 2:
                                            fctype = fval.decode("utf-8", "replace")
                            rc["files"][fname] = {"body": fbody.decode("utf-8", "replace"), "content_type": fctype}
            out["remote_config"] = rc
        elif num == 7 and wt == 0:
            out["capabilities"] = val
    return out


async def _recv_remote_config(
    ws: Any, expected_uid: bytes, prev_hash: bytes | None = None, timeout: float = 15.0
) -> dict[str, Any]:
    deadline = time.monotonic() + timeout
    while True:
        rem = deadline - time.monotonic()
        assert rem > 0, f"Timed out waiting for OpAMP remote_config (prev_hash={prev_hash!r})"
        raw = await asyncio.wait_for(ws.recv(), timeout=rem)
        msg = _decode_server_to_agent(raw)
        assert msg["instance_uid"] == expected_uid, f"UID mismatch: {msg['instance_uid']!r}"
        assert msg["error"] is None, f"Unexpected OpAMP ServerErrorResponse: {msg['error']!r}"
        rc = msg["remote_config"]
        if rc is not None and rc["config_hash"] and rc["config_hash"] != prev_hash:
            return msg


async def _expect_close_1008(ws: Any, timeout: float = 10.0) -> None:
    try:
        while True:
            await asyncio.wait_for(ws.recv(), timeout=timeout)
    except websockets.exceptions.ConnectionClosed as exc:
        assert exc.rcvd is not None and exc.rcvd.code == 1008, f"Expected WS close 1008, got {exc.rcvd}"
        return


async def _expect_ws_401(url: str, token: str) -> None:
    try:
        async with websockets.connect(url, additional_headers={"Authorization": f"Bearer {token}"}):
            raise AssertionError("Revoked Fleet credential unexpectedly connected")
    except websockets.exceptions.InvalidStatus as exc:
        assert exc.response.status_code == 401, f"Expected 401 for revoked token, got {exc.response.status_code}"


def _ws_opamp_url(base_url: str) -> str:
    if base_url.startswith("https://"):
        return "wss://" + base_url.removeprefix("https://").rstrip("/") + "/v1/opamp"
    return "ws://" + base_url.removeprefix("http://").rstrip("/") + "/v1/opamp"


async def _require_fleet(client: httpx.AsyncClient) -> None:
    resp = await client.get("/ui-api/platform-config/")
    assert resp.is_success, resp.text
    if not resp.json().get("fleet_management_enabled"):
        pytest.skip("Fleet is disabled on this release")


async def test_fleet_collector_enroll_rollout_and_revoke(
    client: httpx.AsyncClient,
    base_url: str,
    meta_frontend_token: str,
    project: str,
) -> None:
    """Collector enrollment, OpAMP RemoteConfig v1, live v2 rollout, and revocation."""
    await _require_fleet(client)
    auth = {"Authorization": f"Bearer {meta_frontend_token}"}
    fleet = f"/ui-api/organizations/{META_ORG}/projects/{project}/fleet"
    run_id = secrets.token_hex(4)

    settings = await client.put(f"{fleet}/settings/", headers=auth, json={"use_rollouts": True})
    assert settings.is_success, settings.text

    val = await client.post(
        f"{fleet}/collector-configurations/validate/", headers=auth, json={"content": COLLECTOR_V1}
    )
    assert val.is_success and val.json()["valid"] is True, val.text

    doc = (
        await client.post(
            f"{fleet}/collector-configurations/",
            headers=auth,
            json={
                "name": f"ci-col-{run_id}",
                "description": "CI integration collector",
                "content": COLLECTOR_V1,
                "target": {"platform": "linux"},
            },
        )
    )
    assert doc.is_success, doc.text
    doc_body = doc.json()

    v1 = (
        await client.post(
            f"{fleet}/collector-configurations/{doc_body['id']}/publish/",
            headers=auth,
            json={"expected_revision": doc_body["revision"], "idempotency_key": str(uuid.uuid4())},
        )
    )
    assert v1.is_success, v1.text

    assign = (
        await client.post(
            f"{fleet}/collector-configurations/assignments/",
            headers=auth,
            json={"name": f"ci-assign-{run_id}", "version_id": v1.json()["id"]},
        )
    )
    assert assign.is_success, assign.text
    assign_id = assign.json()["id"]

    etok = await client.post(
        f"{fleet}/enrollment-tokens/",
        headers=auth,
        json={
            "name": f"ci-tok-{run_id}",
            "assignment_id": assign_id,
            "environment": "ci",
            "expires_in": 1,
            "max_installations": 2,
        },
    )
    assert etok.is_success, etok.text
    etok_val = etok.json()["token"]

    ectx = await client.post(
        "/v1/fleet/enrollment-context/",
        headers={"Authorization": f"Bearer {etok_val}"},
        json={"organization": META_ORG, "project": project},
    )
    assert ectx.is_success, ectx.text
    assert ectx.json()["environment"] == "ci", ectx.json()
    assert ectx.json()["opamp_url"].endswith("/v1/opamp"), ectx.json()

    enrolled = await client.post(
        "/v1/fleet/enroll/",
        headers={"Authorization": f"Bearer {etok_val}"},
        json={"name": f"ci-host-{run_id}", "registration_key": str(uuid.uuid4())},
    )
    assert enrolled.status_code == 201, enrolled.text
    enrolled_body = enrolled.json()
    assert enrolled_body["opamp_url"].endswith("/v1/opamp"), enrolled_body

    ws_url = _ws_opamp_url(base_url)
    uid = uuid.uuid4().bytes
    async with websockets.connect(
        ws_url,
        additional_headers={"Authorization": f"Bearer {enrolled_body['token']}"},
    ) as ws:
        await ws.send(_encode_agent_to_server(uid=uid, seq=0, capabilities=MANAGED_CAPS, service_name="otelcol-ci"))
        msg1 = await _recv_remote_config(ws, uid)
        assert any("receivers:" in f["body"] and "grpc:" in f["body"] for f in msg1["remote_config"]["files"].values())
        h1 = msg1["remote_config"]["config_hash"]

        await ws.send(
            _encode_agent_to_server(
                uid=uid,
                seq=1,
                capabilities=MANAGED_CAPS,
                service_name="otelcol-ci",
                remote_config_hash=h1,
                remote_config_status=1,
            )
        )
        ack = _decode_server_to_agent(await asyncio.wait_for(ws.recv(), timeout=10.0))
        assert ack["instance_uid"] == uid

        # Publish v2 and roll it out live to the connected collector
        doc2 = await client.put(
            f"{fleet}/collector-configurations/{doc_body['id']}/draft/",
            headers=auth,
            json={"expected_revision": doc_body["revision"], "content": COLLECTOR_V2},
        )
        assert doc2.is_success, doc2.text
        v2 = await client.post(
            f"{fleet}/collector-configurations/{doc_body['id']}/publish/",
            headers=auth,
            json={"expected_revision": doc2.json()["revision"], "idempotency_key": str(uuid.uuid4())},
        )
        assert v2.is_success, v2.text
        preview = await client.post(
            f"{fleet}/collector-configurations/rollout-previews/",
            headers=auth,
            json={"assignment_id": assign_id, "version_id": v2.json()["id"]},
        )
        assert preview.is_success, preview.text
        rollout = await client.post(
            f"{fleet}/collector-configurations/rollouts/",
            headers=auth,
            json={"preview_id": preview.json()["id"], "pilot_count": 1, "idempotency_key": str(uuid.uuid4())},
        )
        assert rollout.is_success and rollout.json()["status"] == "running", rollout.text

        msg2 = await _recv_remote_config(ws, uid, prev_hash=h1, timeout=15.0)
        assert any("send_batch_size: 256" in f["body"] for f in msg2["remote_config"]["files"].values())
        await ws.send(
            _encode_agent_to_server(
                uid=uid,
                seq=2,
                capabilities=MANAGED_CAPS,
                service_name="otelcol-ci",
                remote_config_hash=msg2["remote_config"]["config_hash"],
                remote_config_status=1,
            )
        )
        _ = _decode_server_to_agent(await asyncio.wait_for(ws.recv(), timeout=10.0))

        # Revoking the runtime credential closes the live WebSocket (1008) and blocks reconnect (401).
        rev = await client.post(f"{fleet}/credentials/{enrolled_body['credential']['id']}/revoke/", headers=auth)
        assert rev.is_success, rev.text
        await _expect_close_1008(ws)

    await _expect_ws_401(ws_url, enrolled_body["token"])


async def test_fleet_sdk_policy_rollout_and_revoke(
    client: httpx.AsyncClient,
    base_url: str,
    meta_frontend_token: str,
    project: str,
) -> None:
    """SDK remote policy delivery, live v2 head-sampling rollout, and revocation."""
    await _require_fleet(client)
    auth = {"Authorization": f"Bearer {meta_frontend_token}"}
    fleet = f"/ui-api/organizations/{META_ORG}/projects/{project}/fleet"
    run_id = secrets.token_hex(4)

    settings = await client.put(f"{fleet}/settings/", headers=auth, json={"use_rollouts": True})
    assert settings.is_success, settings.text

    doc = await client.post(
        f"{fleet}/sdk-policies/",
        headers=auth,
        json={"name": f"ci-sdk-{run_id}", "description": "CI SDK policy", "settings": SDK_POLICY_V1},
    )
    assert doc.is_success, doc.text
    doc_body = doc.json()

    v1 = await client.post(
        f"{fleet}/sdk-policies/{doc_body['id']}/publish/",
        headers=auth,
        json={"expected_revision": doc_body["revision"], "idempotency_key": str(uuid.uuid4())},
    )
    assert v1.is_success, v1.text

    assign = await client.post(
        f"{fleet}/sdk-policies/assignments/",
        headers=auth,
        json={"name": f"ci-sdk-assign-{run_id}", "version_id": v1.json()["id"]},
    )
    assert assign.is_success, assign.text
    assign_id = assign.json()["id"]

    prof = await client.post(
        f"{fleet}/enrollment-profiles/",
        headers=auth,
        json={
            "name": f"ci-sdk-prof-{run_id}",
            "kind": "sdk",
            "placement": "application",
            "mode": "managed",
            "environment": "ci",
            "assignment_id": assign_id,
            "max_installations": 2,
        },
    )
    assert prof.is_success, prof.text

    boot = await client.post(
        f"{fleet}/credentials/",
        headers=auth,
        json={"profile_id": prof.json()["id"], "installation_id": None, "name": f"ci-sdk-boot-{run_id}", "expires_in_days": 1},
    )
    assert boot.is_success, boot.text

    enrolled = await client.post(
        "/v1/fleet/enroll/",
        headers={"Authorization": f"Bearer {boot.json()['token']}"},
        json={"name": f"ci-sdk-app-{run_id}", "registration_key": str(uuid.uuid4())},
    )
    assert enrolled.status_code == 201, enrolled.text
    enrolled_body = enrolled.json()

    ws_url = _ws_opamp_url(base_url)
    uid = uuid.uuid4().bytes
    async with websockets.connect(
        ws_url,
        additional_headers={"Authorization": f"Bearer {enrolled_body['token']}"},
    ) as ws:
        await ws.send(
            _encode_agent_to_server(
                uid=uid, seq=0, capabilities=MANAGED_CAPS, service_name="ci-python-app", sdk_agent=True
            )
        )
        msg1 = await _recv_remote_config(ws, uid)
        assert any("0.25" in f["body"] for f in msg1["remote_config"]["files"].values())
        h1 = msg1["remote_config"]["config_hash"]
        await ws.send(
            _encode_agent_to_server(
                uid=uid,
                seq=1,
                capabilities=MANAGED_CAPS,
                service_name="ci-python-app",
                remote_config_hash=h1,
                remote_config_status=1,
                sdk_agent=True,
            )
        )
        _ = _decode_server_to_agent(await asyncio.wait_for(ws.recv(), timeout=10.0))

        # Roll out SDK policy v2 (0.25 -> 0.5) live
        doc2 = await client.put(
            f"{fleet}/sdk-policies/{doc_body['id']}/draft/",
            headers=auth,
            json={"expected_revision": doc_body["revision"], "settings": SDK_POLICY_V2},
        )
        assert doc2.is_success, doc2.text
        v2 = await client.post(
            f"{fleet}/sdk-policies/{doc_body['id']}/publish/",
            headers=auth,
            json={"expected_revision": doc2.json()["revision"], "idempotency_key": str(uuid.uuid4())},
        )
        assert v2.is_success, v2.text
        preview = await client.post(
            f"{fleet}/sdk-policies/rollout-previews/",
            headers=auth,
            json={"assignment_id": assign_id, "version_id": v2.json()["id"]},
        )
        assert preview.is_success, preview.text
        rollout = await client.post(
            f"{fleet}/sdk-policies/rollouts/",
            headers=auth,
            json={"preview_id": preview.json()["id"], "pilot_count": 1, "idempotency_key": str(uuid.uuid4())},
        )
        assert rollout.is_success and rollout.json()["status"] == "running", rollout.text

        msg2 = await _recv_remote_config(ws, uid, prev_hash=h1, timeout=15.0)
        assert any("0.5" in f["body"] for f in msg2["remote_config"]["files"].values())
        await ws.send(
            _encode_agent_to_server(
                uid=uid,
                seq=2,
                capabilities=MANAGED_CAPS,
                service_name="ci-python-app",
                remote_config_hash=msg2["remote_config"]["config_hash"],
                remote_config_status=1,
                sdk_agent=True,
            )
        )
        _ = _decode_server_to_agent(await asyncio.wait_for(ws.recv(), timeout=10.0))

        rev = await client.post(f"{fleet}/credentials/{enrolled_body['credential']['id']}/revoke/", headers=auth)
        assert rev.is_success, rev.text
        await _expect_close_1008(ws)

    await _expect_ws_401(ws_url, enrolled_body["token"])
