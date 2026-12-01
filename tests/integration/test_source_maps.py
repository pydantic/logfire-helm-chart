"""End-to-end checks for source-map upload, catalog recording, and object-store lookup.

When `sourceMaps.enabled` is true, `/v1/sourcemaps/` routes through HAProxy to
`logfire-ff-ingest`, which authenticates scoped keys via `logfire-backend-auth`,
records metadata in `logfire-source-maps` (Postgres), and stores compressed blobs
in the `_source_maps` object store (RustFS in CI).
"""

from __future__ import annotations

import json
import uuid

import httpx
import pytest

from conftest import META_ORG
from helpers.tokens import create_api_key

pytestmark = pytest.mark.anyio


def _minimal_source_map(debug_id: str) -> bytes:
    return json.dumps(
        {
            "version": 3,
            "sources": ["app.ts"],
            "mappings": "AAAA",
            "debugId": debug_id,
        }
    ).encode()


async def test_source_maps_upload_and_check_round_trip(
    client: httpx.AsyncClient,
    meta_frontend_token: str,
    project: str,
) -> None:
    debug_id = str(uuid.uuid4())
    check_payload = {"debug_ids": [debug_id]}

    unauth = await client.post("/v1/sourcemaps/check", json=check_payload)
    if unauth.status_code in (404, 405) or "text/html" in unauth.headers.get("content-type", ""):
        pytest.skip(
            "sourceMaps.enabled is false on this deployment "
            "(enable in ci-values.yaml once logfire-source-maps-prod is published to pydantic-public-registries)"
        )
    assert unauth.status_code == 401, unauth.text

    wrong_scope_token = await create_api_key(
        client,
        meta_frontend_token,
        META_ORG,
        project,
        name_prefix="helm-it-sm-ro",
        scopes=["project:read"],
    )
    forbidden = await client.post(
        "/v1/sourcemaps/check",
        headers={"Authorization": f"Bearer {wrong_scope_token}"},
        json=check_payload,
    )
    assert forbidden.status_code == 403, forbidden.text

    upload_token = await create_api_key(
        client,
        meta_frontend_token,
        META_ORG,
        project,
        name_prefix="helm-it-sm",
        scopes=["project:write_sourcemaps"],
    )
    auth_headers = {
        "Authorization": f"Bearer {upload_token}",
        "Accept": "application/problem+json",
    }

    before = await client.post(
        "/v1/sourcemaps/check",
        headers=auth_headers,
        json=check_payload,
    )
    assert before.status_code == 200, before.text
    assert before.json() == {
        "missing_maps": [debug_id],
        "missing_bundles": [debug_id],
    }, before.text

    upload_url = f"/v1/sourcemaps/{debug_id}/map/"
    upload_params = {"service_name": "helm-it-web", "service_version": "1.0.0"}
    map_bytes = _minimal_source_map(debug_id)

    created = await client.put(
        upload_url,
        params=upload_params,
        headers={**auth_headers, "Content-Type": "application/json"},
        content=map_bytes,
    )
    assert created.status_code == 201, created.text

    after = await client.post(
        "/v1/sourcemaps/check",
        headers=auth_headers,
        json=check_payload,
    )
    assert after.status_code == 200, after.text
    assert after.json() == {
        "missing_maps": [],
        "missing_bundles": [debug_id],
    }, after.text

    duplicate = await client.put(
        upload_url,
        params=upload_params,
        headers={**auth_headers, "Content-Type": "application/json"},
        content=map_bytes,
    )
    assert duplicate.status_code == 200, duplicate.text
