from __future__ import annotations

import base64
import hashlib
import re

import httpx
import pytest

pytestmark = pytest.mark.anyio


def _policy(response: httpx.Response) -> dict[str, list[str]]:
    return {
        parts[0]: parts[1:]
        for directive in response.headers["content-security-policy"].split(";")
        if (parts := directive.split())
    }


async def test_frontend_version_identifies_the_served_bundle(client: httpx.AsyncClient) -> None:
    response = await client.get("/version.json?poll=1")
    assert response.status_code == 200, response.text
    assert response.headers["content-type"].startswith("application/json")
    assert response.headers["cache-control"] == "no-store"
    version = response.json()
    bundle = await client.get("/bundle-id.txt")
    assert bundle.status_code == 200, bundle.text
    assert version["bundleId"] == bundle.text.strip()
    assert re.fullmatch(r"[a-f0-9]{64}", version["bundleId"])
    assert version["commit"] != "local"
    assert version["builtAt"] > 0


@pytest.mark.parametrize(
    "path", ["/", "/synthetic-org/synthetic-project", "/auth/oauth-consent", "/public-trace/synthetic"]
)
async def test_app_documents_allow_the_pinned_editor_policies(client: httpx.AsyncClient, path: str) -> None:
    response = await client.get(path)
    assert response.status_code == 200, response.text
    policy = _policy(response)
    assert "richScreenReaderContent" in policy["trusted-types"]
    assert "'allow-duplicates'" in policy["trusted-types"]
    assert "allow-duplicates" not in policy["trusted-types"]


@pytest.mark.parametrize(
    "path", ["/", "/index.html", "/synthetic-org/synthetic-project", "/auth/oauth-consent", "/public-trace/synthetic"]
)
async def test_app_documents_carry_the_runtime_config(client: httpx.AsyncClient, path: str) -> None:
    config = await client.get("/config.1.js")
    assert config.status_code == 200, config.text
    response = await client.get(path)
    assert response.status_code == 200, response.text
    assert response.headers["cache-control"] == "no-store"
    inline = re.search(r'<script id="runtime-config">(.*?)</script>', response.text, re.DOTALL)
    assert inline is not None
    assert inline[1].strip() == config.text.replace("<", r"\u003c").strip()


async def test_built_enhanced_view_worker_receives_its_network_restrictions(client: httpx.AsyncClient) -> None:
    manifest = await client.get("/frontend-assets.txt")
    assert manifest.status_code == 200, manifest.text
    workers = [asset for asset in manifest.text.splitlines() if re.fullmatch(r"/?assets/safe-render-[^/]+\.js", asset)]
    assert len(workers) == 1, workers
    response = await client.get(f"/{workers[0].lstrip('/')}")
    assert response.status_code == 200, response.text
    policy = _policy(response)
    assert policy["script-src"] == ["data:"]
    assert policy["connect-src"] == ["'none'"]
    assert policy["worker-src"] == ["data:"]



@pytest.mark.parametrize(
    ("path", "media_directive", "sandbox"),
    [
        ("/image-iframe.html", "img-src", ["allow-scripts"]),
        ("/audio-iframe.html", "media-src", ["allow-scripts", "allow-downloads"]),
    ],
)
async def test_media_frames_run_only_their_own_inline_scripts_in_a_sandbox(
    client: httpx.AsyncClient, path: str, media_directive: str, sandbox: list[str]
) -> None:
    """The chart pins the hashes of the inline scripts that the frontend image serves.

    A hash that differs from the served page blocks the script, and image previews and audio
    playback stop working. The `sandbox` directive isolates a direct visit to the page.
    """
    response = await client.get(path)
    assert response.status_code == 200, response.text
    policy = _policy(response)
    inline_scripts = re.findall(r"<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>", response.text, re.S)
    assert inline_scripts
    hashes = [
        "'sha256-" + base64.b64encode(hashlib.sha256(script.encode()).digest()).decode() + "'"
        for script in inline_scripts
    ]
    assert sorted(policy["script-src"]) == sorted(hashes), policy
    assert policy["default-src"] == ["'none'"]
    assert policy[media_directive] == ["*"]
    assert policy["sandbox"] == sandbox

async def test_custom_panel_frame_enforces_its_nested_document_boundary(client: httpx.AsyncClient) -> None:
    response = await client.get("/custom-components-iframe.html")
    assert response.status_code == 200, response.text
    policy = _policy(response)
    assert policy["require-trusted-types-for"] == ["'script'"]
    assert policy["trusted-types"] == ["default"]
    assert policy["frame-src"] == ["'none'"]
    assert policy["object-src"] == ["'none'"]
    assert response.headers["x-dns-prefetch-control"] == "off"


@pytest.mark.parametrize("suffix", [".md", ".md."])
async def test_project_setup_handoff_returns_markdown(client: httpx.AsyncClient, suffix: str) -> None:
    response = await client.get(f"/synthetic-org/synthetic-project/agent-setup{suffix}")
    assert response.status_code == 200, response.text
    assert response.headers["content-type"].startswith("text/markdown")
    assert response.headers["cache-control"] == "no-store"
    assert "`synthetic-org/synthetic-project`" in response.text
    assert "uvx logfire-cli" in response.text


@pytest.mark.parametrize(
    "path",
    [
        "/synthetic%0d%0aX-Injected:%20yes%0d%0aX-Pad:%20z/synthetic-project/agent-setup.md",
        "/synthetic-org/synthetic%0d%0aX-Injected:%20yes%0d%0aX-Pad:%20z/agent-setup.md",
    ],
)
async def test_project_setup_routes_encoded_request_line_breaks_to_app(client: httpx.AsyncClient, path: str) -> None:
    response = await client.get(path)
    assert response.status_code == 200, response.text
    assert response.headers["content-type"].startswith("text/html")
    assert "<html" in response.text.lower()
