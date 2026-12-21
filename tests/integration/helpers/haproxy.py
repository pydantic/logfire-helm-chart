"""Run the chart's rendered HAProxy in front of a stub upstream, with no cluster.

`running_proxy(values)` renders the `logfire-haproxy-config` ConfigMap for the CI values plus `values`,
points every backend at one stub that records its requests, and runs the pinned HAProxy image with
`docker`. The stub answers 200, or a 307 whose `Location` is the request's `X-Stub-Location`.
"""

from __future__ import annotations

import json
import re
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import uuid
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import yaml

CHART = Path(__file__).resolve().parents[3] / "charts" / "logfire"


@dataclass
class Reply:
    status: int
    headers: dict[str, str]  # lower-case names, repeated headers joined with ", "


@dataclass
class Proxy:
    address: str
    upstream_requests: list[dict[str, str]]
    container_name: str = ""

    def logs(self) -> str:
        """Combined stdout and stderr from the running HAProxy container."""
        result = subprocess.run(
            ["docker", "logs", self.container_name], check=True, capture_output=True, text=True, timeout=30
        )
        return result.stdout + result.stderr

    def send(
        self, path: str = "/", host: str | None = None, headers: Sequence[tuple[str, str]] = (), method: str = "GET"
    ) -> Reply:
        """One HTTP/1.0 request sent byte for byte, so that no client normalises the path or the headers."""
        request = f"{method} {path} HTTP/1.0\r\n" + (f"Host: {host}\r\n" if host else "")
        request += "".join(f"{name}: {value}\r\n" for name, value in headers) + "\r\n"
        address, port = self.address.rsplit(":", 1)
        with socket.create_connection((address, int(port)), timeout=10) as sock:
            sock.sendall(request.encode())
            data = b""
            while chunk := sock.recv(4096):
                data += chunk
        status_line, *lines = data.split(b"\r\n\r\n", 1)[0].decode().split("\r\n")
        headers_by_name: dict[str, str] = {}
        for name, value in (line.split(": ", 1) for line in lines):
            headers_by_name[name.lower()] = f"{headers_by_name[name.lower()]}, {value}" if name.lower() in headers_by_name else value
        return Reply(int(status_line.split(" ", 2)[1]), headers_by_name)

    def served_by(self, path: str, host: str | None, headers: Sequence[tuple[str, str]] = ()) -> str | None:
        """The service that got the request, or None when HAProxy answered 404 itself."""
        before = len(self.upstream_requests)
        status = self.send(path, host, headers).status
        if status == 404:
            assert len(self.upstream_requests) == before, "a 404 from HAProxy must not reach an upstream"
            return None
        assert status == 200, (path, host, status)
        return self.upstream_requests[-1]["host"].split(".")[0]


def render_config(values: dict | None) -> str:
    """The haproxy.cfg that the chart renders for the CI values plus `values`."""
    command = ["helm", "template", "lf", str(CHART), "--show-only", "templates/logfire-service-config.yaml"]
    command += ["-f", str(CHART / "ci" / "ci-values.yaml"), "-f", "-"]
    rendered = subprocess.run(
        command, input=json.dumps(values or {}), check=True, capture_output=True, text=True, timeout=60
    ).stdout
    return yaml.safe_load(rendered)["data"]["haproxy.cfg"]


def _against_stub(config: str, proxy_port: int, upstream_port: int) -> str:
    """Bind the frontend to `proxy_port` and point every backend at the stub, keeping its Host rule."""
    config = re.sub(r"(?ms)^(listen stats|resolvers kubernetes)\n.*?(?=^\S)", "", config)
    config = re.sub(r"(?m)^(\s*)bind :8080(?: .*)?$", rf"\1bind 127.0.0.1:{proxy_port}", config)
    head, *backends = re.split(r"(?m)^(?=backend )", config)
    stubbed = []
    for backend in backends:
        lines = backend.split("\n")
        host_rules = [line for line in lines if "http-request set-header Host" in line]
        stubbed += [lines[0], "  mode http", *host_rules, f"  server stub 127.0.0.1:{upstream_port}", ""]
    return head + "\n".join(stubbed)


@contextmanager
def running_proxy(values: dict | None = None) -> Iterator[Proxy]:
    assert shutil.which("docker"), "These tests run HAProxy in a container and need docker"
    requests: list[dict[str, str]] = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:  # noqa: N802
            requests.append({key.lower(): value for key, value in self.headers.items()})
            location = self.headers.get("X-Stub-Location")
            self.send_response(307 if location else 200)
            if location:
                self.send_header("Location", location)
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"ok")

        do_POST = do_OPTIONS = do_GET

        def log_message(self, *args: object) -> None:
            pass

    stub = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=stub.serve_forever, daemon=True).start()
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    image = yaml.safe_load((CHART / "values.yaml").read_text())["haproxy"]["image"]
    repository = image["repository"] if "/" in image["repository"] else f"docker.io/library/{image['repository']}"
    name = f"logfire-chart-test-haproxy-{uuid.uuid4().hex[:8]}"
    with tempfile.TemporaryDirectory() as directory:
        Path(directory).chmod(0o755)
        config = Path(directory) / "haproxy.cfg"
        config.write_text(_against_stub(render_config(values), port, stub.server_address[1]))
        config.chmod(0o644)
        subprocess.run(
            ["docker", "run", "-d", "--name", name, "--network", "host",
             "-v", f"{directory}:/usr/local/etc/haproxy:ro,z", f"{repository}:{image['tag']}"],
            check=True, capture_output=True, text=True, timeout=300,
        )
        try:
            deadline = time.monotonic() + 30
            while True:
                try:
                    socket.create_connection(("127.0.0.1", port), timeout=1).close()
                    break
                except OSError:
                    output = subprocess.run(["docker", "logs", name], capture_output=True, text=True)
                    assert time.monotonic() < deadline, output.stdout + output.stderr
                    time.sleep(0.2)
            yield Proxy(f"127.0.0.1:{port}", requests, name)
        finally:
            subprocess.run(["docker", "rm", "-f", name], capture_output=True, timeout=60)
            stub.shutdown()
