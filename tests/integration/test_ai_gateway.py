"""End-to-end checks for the AI Gateway `/proxy/*` routing and auth wiring.

`GET /proxy/models` exercises HAProxy `/proxy/*` -> `logfire-ai-gateway` ->
`GATEWAY_AUTH_SERVICE_URL` (`logfire-backend-auth` `/internal/gateway/get-state`)
-> Postgres/Redis without calling any external LLM provider.
"""

from __future__ import annotations

import httpx
import pytest

from conftest import META_ORG
from helpers.tokens import create_api_key

pytestmark = pytest.mark.anyio


async def test_ai_gateway_proxy_auth_and_models(
    client: httpx.AsyncClient,
    meta_frontend_token: str,
    project: str,
) -> None:
    unauth = await client.get("/proxy/models")
    assert unauth.status_code == 401, unauth.text

    # Enable AI Gateway for the test org (also exercises backend -> gateway
    # internal cache invalidation using GATEWAY_INTERNAL_SECRET).
    enabled = await client.patch(
        f"/ui-api/organizations/{META_ORG}/gateway/settings/",
        headers={"Authorization": f"Bearer {meta_frontend_token}"},
        json={"gateway_enabled": True},
    )
    assert enabled.status_code == 200, enabled.text
    assert enabled.json()["gateway_enabled"] is True, enabled.text

    wrong_scope_token = await create_api_key(
        client,
        meta_frontend_token,
        META_ORG,
        project,
        name_prefix="helm-it-gw-ro",
        scopes=["project:read"],
    )
    rejected = await client.get(
        "/proxy/models",
        headers={"Authorization": f"Bearer {wrong_scope_token}"},
    )
    assert rejected.status_code in (401, 403), rejected.text

    gateway_token = await create_api_key(
        client,
        meta_frontend_token,
        META_ORG,
        project,
        name_prefix="helm-it-gw",
        scopes=["project:gateway_proxy"],
    )
    models = await client.get(
        "/proxy/models",
        headers={"Authorization": f"Bearer {gateway_token}"},
    )
    assert models.status_code == 200, models.text
    assert isinstance(models.json(), list), models.text
