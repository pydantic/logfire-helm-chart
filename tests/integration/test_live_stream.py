"""End-to-end checks for Live View WebSocket tail streaming.

Ingested spans travel `logfire-ff-ingest` -> Redis (`tailDsn`) ->
`logfire-ff-query-api` (`/query/tail/records/`) -> `logfire-backend`
(`/ui-api/.../ff/stream-live/`) -> HAProxy WebSocket -> client.
"""

from __future__ import annotations

import json
import secrets

import anyio
import httpx
import pytest
import websockets
from websockets.typing import Subprotocol

from conftest import META_ORG
from helpers.otlp import trace_payload

pytestmark = pytest.mark.anyio


def _stream_live_url(base_url: str, project: str) -> str:
    ws_base = base_url.replace("http://", "ws://", 1).replace("https://", "wss://", 1)
    return f"{ws_base}/ui-api/organizations/{META_ORG}/projects/{project}/ff/stream-live/"


async def test_live_stream_rejects_invalid_token(base_url: str, project: str) -> None:
    url = _stream_live_url(base_url, project)
    with pytest.raises(websockets.InvalidHandshake):
        async with websockets.connect(
            url,
            subprotocols=[Subprotocol("Authorization"), Subprotocol("invalid-token")],
        ):
            pass


async def test_live_stream_delivers_ingested_span_records(
    base_url: str,
    client: httpx.AsyncClient,
    meta_frontend_token: str,
    project: str,
    write_token: str,
) -> None:
    service_name = f"helm-it-live-{secrets.token_hex(4)}"
    url = _stream_live_url(base_url, project)

    async with websockets.connect(
        url,
        subprotocols=[Subprotocol("Authorization"), Subprotocol(meta_frontend_token)],
    ) as ws:
        await ws.send(
            json.dumps(
                {
                    "type": "query",
                    "columns": [],
                    "where": f"service_name = '{service_name}'",
                }
            )
        )

        # Live tailing has no readiness frame; emit matching spans until the
        # subscription is active and pushes the first Arrow IPC record batch.
        async def emit_spans() -> None:
            while True:
                response = await client.post(
                    "/v1/traces",
                    headers={"Authorization": write_token},
                    json=trace_payload(service_name),
                )
                assert response.status_code == 200, response.text
                await anyio.sleep(0.25)

        frame: bytes | str | None = None
        async with anyio.create_task_group() as group:
            group.start_soon(emit_spans)
            with anyio.fail_after(15):
                frame = await ws.recv()
            group.cancel_scope.cancel()

        assert isinstance(frame, bytes), f"expected Arrow IPC bytes frame, got: {frame!r}"
        assert frame.startswith(b"\xff\xff\xff\xff"), "expected Arrow IPC stream continuation header"
        await ws.close(1000)


async def test_live_stream_delivers_availability_watermark(
    base_url: str,
    client: httpx.AsyncClient,
    meta_frontend_token: str,
    project: str,
    write_token: str,
) -> None:
    service_name = f"helm-it-live-avail-{secrets.token_hex(4)}"
    url = _stream_live_url(base_url, project)

    async with websockets.connect(
        url,
        subprotocols=[Subprotocol("Authorization"), Subprotocol(meta_frontend_token)],
    ) as ws:
        await ws.send(
            json.dumps(
                {
                    "type": "query",
                    "columns": [],
                    "where": f"service_name = '{service_name}'",
                    "delivery": "availability",
                }
            )
        )

        async def emit_spans() -> None:
            while True:
                response = await client.post(
                    "/v1/traces",
                    headers={"Authorization": write_token},
                    json=trace_payload(service_name),
                )
                assert response.status_code == 200, response.text
                await anyio.sleep(0.25)

        frame: bytes | str | None = None
        async with anyio.create_task_group() as group:
            group.start_soon(emit_spans)
            with anyio.fail_after(15):
                frame = await ws.recv()
            group.cancel_scope.cancel()

        assert isinstance(frame, str), f"expected JSON availability frame, got {type(frame)}"
        message = json.loads(frame)
        assert message["type"] == "availability", message
        assert message.get("watermark"), message
        await ws.close(1000)
