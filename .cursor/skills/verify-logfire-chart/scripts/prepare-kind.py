#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["PyYAML>=6"]
# ///

from __future__ import annotations

import argparse
import base64
import copy
import hashlib
import json
import os
import re
import secrets
import shutil
import socket
import stat
import subprocess
from collections.abc import Sequence
from datetime import datetime, timezone
from pathlib import Path

import yaml

NAMESPACE = "logfire-restricted"
RELEASE = "lf"
PRIVATE_FILES = ("kubeconfig", "config.json", "kind.yaml", "values.yaml", "podman-pids.conf")
HAPROXY_NODE_PORT = 30080
MAILDEV_NODE_PORT = 30081
GRPC_NODE_PORT = 30084
PODMAN_CONTAINERD_PATCH = (
    '[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.runc.options]\n'
    "  NoNewKeyring = true\n"
)


def run(*args: str, env: dict[str, str], capture: bool = False, input_text: str | None = None) -> str:
    result = subprocess.run(args, env=env, check=True, text=True, input=input_text, capture_output=capture)
    return result.stdout if capture else ""


def detect_container_engine(info_output: str, env: dict[str, str]) -> str:
    if env.get("KIND_EXPERIMENTAL_PROVIDER") == "podman" or "podman" in info_output.lower():
        return "podman"
    return "docker"


def resolve_container_engine_and_cli(env: dict[str, str]) -> tuple[str, str]:
    if env.get("KIND_EXPERIMENTAL_PROVIDER") == "podman":
        cli = "podman" if shutil.which("podman") else "docker"
        if shutil.which(cli) is None:
            raise SystemExit("Required command is missing: podman (or docker)")
        return "podman", cli
    if shutil.which("docker") is not None:
        info = run("docker", "info", env=env, capture=True)
        if detect_container_engine(info, env) == "podman":
            return "podman", "podman" if shutil.which("podman") else "docker"
        return "docker", "docker"
    if shutil.which("podman") is not None:
        return "podman", "podman"
    raise SystemExit("Required command is missing: docker (or podman)")


def configure_container_env(env: dict[str, str], runtime: Path, *, write_podman_conf: bool = True) -> tuple[str, str]:
    engine, cli = resolve_container_engine_and_cli(env)
    if engine == "podman":
        env["KIND_EXPERIMENTAL_PROVIDER"] = "podman"
        if write_podman_conf:
            conf = runtime / "podman-pids.conf"
            conf.write_text('[containers]\npids_limit = 8192\nlog_driver = "k8s-file"\n')
            env["CONTAINERS_CONF_OVERRIDE"] = str(conf)
    return engine, cli


def allocate_distinct_ports(count: int) -> list[int]:
    sockets: list[socket.socket] = []
    ports: list[int] = []
    try:
        for _ in range(count):
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            sock.bind(("127.0.0.1", 0))
            sockets.append(sock)
            ports.append(int(sock.getsockname()[1]))
    finally:
        for sock in sockets:
            sock.close()
    return ports


def parse_ctr_import_digests(output: str) -> list[str]:
    return list(dict.fromkeys(re.findall(r"sha256:[0-9a-f]{64}", output)))


def load_registry_config(registry_config: str) -> dict[str, object]:
    registry = Path(registry_config).expanduser().resolve(strict=True)
    if stat.S_IMODE(registry.stat().st_mode) & 0o077:
        raise SystemExit("The registry config must be private. Set its mode to 0600.")
    registry_data = json.loads(registry.read_text())
    if not isinstance(registry_data, dict) or not isinstance(registry_data.get("auths"), dict):
        raise SystemExit("The registry config must be a Docker config with an auths object.")
    return registry_data


def nodeport_services_manifest(namespace: str = NAMESPACE, release: str = RELEASE) -> str:
    docs = [
        {
            "apiVersion": "v1",
            "kind": "Service",
            "metadata": {"name": "logfire-service-local-nodeport", "namespace": namespace},
            "spec": {
                "type": "NodePort",
                "selector": {
                    "app.kubernetes.io/instance": release,
                    "app.kubernetes.io/component": "logfire-service",
                },
                "ports": [
                    {"name": "http", "port": 8080, "targetPort": 8080, "nodePort": HAPROXY_NODE_PORT},
                    {"name": "grpc", "port": 8444, "targetPort": 8444, "nodePort": GRPC_NODE_PORT},
                ],
            },
        },
        {
            "apiVersion": "v1",
            "kind": "Service",
            "metadata": {"name": "logfire-maildev-local-nodeport", "namespace": namespace},
            "spec": {
                "type": "NodePort",
                "selector": {
                    "app.kubernetes.io/instance": release,
                    "app.kubernetes.io/component": "logfire-maildev",
                },
                "ports": [{"name": "http-web", "port": 1080, "targetPort": 1080, "nodePort": MAILDEV_NODE_PORT}],
            },
        },
    ]
    return yaml.safe_dump_all(docs, sort_keys=False)


def build_kind_config(
    config_json_path: Path,
    *,
    engine: str,
    imports_dir: Path | None = None,
    nodeports: tuple[int, int, int] | None = None,
) -> dict[str, object]:
    extra_mounts: list[dict[str, object]] = [
        {
            "containerPath": "/var/lib/kubelet/config.json",
            "hostPath": str(config_json_path),
            "readOnly": True,
        }
    ]
    if imports_dir is not None:
        extra_mounts.append(
            {
                "containerPath": "/lf-imports",
                "hostPath": str(imports_dir),
                "readOnly": True,
            }
        )
    node: dict[str, object] = {"role": "control-plane", "extraMounts": extra_mounts}
    if nodeports is not None:
        logfire_port, grpc_port, maildev_port = nodeports
        node["extraPortMappings"] = [
            {
                "containerPort": HAPROXY_NODE_PORT,
                "hostPort": logfire_port,
                "listenAddress": "127.0.0.1",
                "protocol": "TCP",
            },
            {
                "containerPort": GRPC_NODE_PORT,
                "hostPort": grpc_port,
                "listenAddress": "127.0.0.1",
                "protocol": "TCP",
            },
            {
                "containerPort": MAILDEV_NODE_PORT,
                "hostPort": maildev_port,
                "listenAddress": "127.0.0.1",
                "protocol": "TCP",
            },
        ]
    config: dict[str, object] = {
        "kind": "Cluster",
        "apiVersion": "kind.x-k8s.io/v1alpha4",
        "nodes": [node],
    }
    if engine == "podman":
        config["containerdConfigPatches"] = [PODMAN_CONTAINERD_PATCH]
    return config


def import_tar_files(
    cluster: str,
    imports_dir: Path,
    tar_names: Sequence[str],
    *,
    env: dict[str, str],
    container_cli: str = "docker",
) -> dict[str, list[str]]:
    node = f"{cluster}-control-plane"
    imported: dict[str, list[str]] = {}
    for name in tar_names:
        if Path(name).name != name or not name.endswith(".tar"):
            raise SystemExit(f"Invalid archive name for import: {name!r}")
        if not (imports_dir / name).is_file():
            raise SystemExit(f"Import archive does not exist in {imports_dir}: {name}")
        result = subprocess.run(
            [container_cli, "exec", node, "ctr", "-n", "k8s.io", "images", "import", f"/lf-imports/{name}"],
            env=env,
            text=True,
            capture_output=True,
            check=True,
        )
        imported[name] = parse_ctr_import_digests(f"{result.stdout}\n{result.stderr}")
    return imported


def private_directory(path: str) -> Path:
    directory = Path(path).expanduser().resolve(strict=True)
    info = directory.stat()
    if not directory.is_dir() or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
        raise SystemExit("The runtime directory must belong to you and have mode 0700.")
    return directory


def save_state(runtime: Path, state: dict[str, object]) -> None:
    (runtime / "ownership.json").write_text(json.dumps(state, indent=2) + "\n")


def load_validated_state(runtime: Path) -> dict[str, object]:
    state = json.loads((runtime / "ownership.json").read_text())
    cluster = state.get("cluster_name")
    if (
        state.get("runtime") != str(runtime)
        or state.get("owner_uid") != os.getuid()
        or not isinstance(cluster, str)
        or re.fullmatch(r"logfire-verify-[0-9a-f]{12}", cluster) is None
        or state.get("context") != f"kind-{cluster}"
        or state.get("namespace") != NAMESPACE
        or state.get("status") not in ("creating", "ready", "cleaned")
    ):
        raise SystemExit("The ownership receipt does not identify this verification runtime.")
    return state


def merge_values(left: dict[str, object], right: dict[str, object]) -> dict[str, object]:
    result = copy.deepcopy(left)
    for key, value in right.items():
        previous = result.get(key)
        result[key] = merge_values(previous, value) if isinstance(previous, dict) and isinstance(value, dict) else value
    return result


def create_secret(name: str, values: dict[str, str], env: dict[str, str], context: str) -> None:
    manifest = {
        "apiVersion": "v1",
        "kind": "Secret",
        "metadata": {"name": name, "namespace": NAMESPACE},
        "type": "Opaque",
        "data": {key: base64.b64encode(value.encode()).decode() for key, value in values.items()},
    }
    result = subprocess.run(
        ["kubectl", "--context", context, "create", "-f", "-"],
        env=env,
        input=json.dumps(manifest),
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode:
        raise SystemExit(f"Could not create verification Secret {name}. The secret manifest is withheld.")
    print(f"Created verification Secret {name}", flush=True)


def prepare(
    runtime: Path,
    registry_config: str,
    values_paths: Sequence[str] | None,
    *,
    imports_dir_arg: str | None = None,
    expose_nodeports: bool = False,
) -> None:
    for command in ("kind", "kubectl"):
        if shutil.which(command) is None:
            raise SystemExit(f"Required command is missing: {command}")
    if any((runtime / name).exists() for name in (*PRIVATE_FILES, "ownership.json")):
        raise SystemExit("The runtime directory contains preparation state. Use a new private directory.")

    registry_data = load_registry_config(registry_config)
    imports_dir = private_directory(imports_dir_arg) if imports_dir_arg else None
    overlays = [Path(__file__).resolve().parent.parent / "fixtures" / "values.kind.yaml"]
    for values_path in values_paths or ():
        overlays.append(Path(values_path).expanduser().resolve(strict=True))
    values: dict[str, object] = {"image": {"pullPolicy": "IfNotPresent"}}
    overlay_inputs = []
    for path in overlays:
        content = path.read_bytes()
        overlay = yaml.safe_load(content)
        if not isinstance(overlay, dict):
            raise SystemExit(f"The values file must contain a YAML mapping: {path}")
        values = merge_values(values, overlay)
        overlay_inputs.append({"path": str(path), "sha256": hashlib.sha256(content).hexdigest()})
    values = merge_values(values, {"logfire-ff-query-api": {"replicas": 2}})
    merged_values = yaml.safe_dump(values, sort_keys=False).encode()

    env = dict(os.environ, KUBECONFIG=str(runtime / "kubeconfig"))
    engine, container_cli = configure_container_env(env, runtime, write_podman_conf=False)
    cluster = f"logfire-verify-{secrets.token_hex(6)}"
    if cluster in run("kind", "get", "clusters", env=env, capture=True).splitlines():
        raise SystemExit("The generated cluster name already exists. Refusing to adopt it.")
    context = f"kind-{cluster}"
    nodeports = tuple(allocate_distinct_ports(3)) if expose_nodeports else None
    state: dict[str, object] = {
        "runtime": str(runtime),
        "owner_uid": os.getuid(),
        "cluster_name": cluster,
        "context": context,
        "namespace": NAMESPACE,
        "engine": engine,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "status": "creating",
        "overlay_inputs": overlay_inputs,
        "merged_values_sha256": hashlib.sha256(merged_values).hexdigest(),
    }
    if imports_dir is not None:
        state["imports_dir"] = str(imports_dir)
    if nodeports is not None:
        state["logfire_port"], state["grpc_port"], state["maildev_port"] = nodeports
    save_state(runtime, state)
    if engine == "podman":
        conf = runtime / "podman-pids.conf"
        conf.write_text('[containers]\npids_limit = 8192\nlog_driver = "k8s-file"\n')
        env["CONTAINERS_CONF_OVERRIDE"] = str(conf)
    config_json = runtime / "config.json"
    config_json.write_text(json.dumps(registry_data) + "\n")
    config_json.chmod(0o600)
    (runtime / "values.yaml").write_bytes(merged_values)
    kind_config = build_kind_config(config_json, engine=engine, imports_dir=imports_dir, nodeports=nodeports)
    (runtime / "kind.yaml").write_text(json.dumps(kind_config, indent=2) + "\n")
    print(f"Creating {cluster}. Cleanup receipt: {runtime / 'ownership.json'}", flush=True)
    run(
        "kind",
        "create",
        "cluster",
        "--name",
        cluster,
        "--config",
        str(runtime / "kind.yaml"),
        "--kubeconfig",
        env["KUBECONFIG"],
        "--wait",
        "5m",
        env=env,
    )
    if imports_dir is not None:
        tar_names = sorted(path.name for path in imports_dir.glob("*.tar") if path.is_file())
        if tar_names:
            state["imported_digests"] = import_tar_files(
                cluster, imports_dir, tar_names, env=env, container_cli=container_cli
            )
            save_state(runtime, state)
    if run("kubectl", "config", "current-context", env=env, capture=True).strip() != context:
        raise SystemExit("The isolated kubeconfig has an unexpected context.")
    run("kubectl", "--context", context, "wait", "--for=condition=Ready", "node", "--all", "--timeout=120s", env=env)
    run("kubectl", "--context", context, "create", "namespace", NAMESPACE, env=env)
    run(
        "kubectl",
        "--context",
        context,
        "label",
        "namespace",
        NAMESPACE,
        "pod-security.kubernetes.io/enforce=baseline",
        "pod-security.kubernetes.io/warn=restricted",
        env=env,
    )
    create_secret(
        "pg-dsns",
        {
            "postgresDsn": "postgres://postgres:postgres@logfire-postgres:5432/crud",
            "postgresFFDsn": "postgres://postgres:postgres@logfire-postgres:5432/ff",
        },
        env,
        context,
    )
    tokens = {
        key: secrets.token_hex(16)
        for key in (
            "logfire-dex-client-secret",
            "logfire-meta-write-token",
            "logfire-meta-frontend-token",
            "logfire-jwt-secret",
            "logfire-unsubscribe-secret",
            "logfire-mcp-oauth-client-secret",
            "logfire-admin-api-key",
        )
    }
    # Fleet transport bearer requires at least 32 characters (`_helpers-validation.tpl`).
    tokens["logfire-fleet-transport-token"] = secrets.token_hex(24)
    tokens["logfire-encryption-key"] = base64.b64encode(secrets.token_bytes(32)).decode()
    create_secret("logfire-tokens", tokens, env, context)
    create_secret(
        "logfire-admin",
        {
            "logfire-admin-password": secrets.token_hex(16),
            "logfire-admin-totp-secret": base64.b32encode(secrets.token_bytes(20)).decode().rstrip("="),
            "logfire-admin-totp-recovery-codes": json.dumps([secrets.token_hex(16)]),
            "logfire-jwt-secret": secrets.token_hex(16),
        },
        env,
        context,
    )
    create_secret(
        "logfire-gateway",
        {
            "key": base64.urlsafe_b64encode(secrets.token_bytes(32)).decode(),
            "internalSecret": secrets.token_hex(16),
        },
        env,
        context,
    )
    if nodeports is not None:
        run("kubectl", "--context", context, "apply", "-f", "-", env=env, input_text=nodeport_services_manifest())
    state["status"] = "ready"
    save_state(runtime, state)
    print(f"Prepared {context}/{NAMESPACE}. KUBECONFIG={env['KUBECONFIG']}", flush=True)


def import_images(runtime: Path, tar_names: Sequence[str]) -> None:
    state = load_validated_state(runtime)
    if state["status"] != "ready":
        raise SystemExit("The owned cluster is not ready for image import.")
    imports_dir_raw = state.get("imports_dir")
    if not isinstance(imports_dir_raw, str):
        raise SystemExit("This cluster was prepared without --imports-dir.")
    imports_dir = private_directory(imports_dir_raw)
    selected = list(tar_names) if tar_names else sorted(p.name for p in imports_dir.glob("*.tar") if p.is_file())
    env = dict(os.environ, KUBECONFIG=str(runtime / "kubeconfig"))
    if state.get("engine") == "podman":
        env["KIND_EXPERIMENTAL_PROVIDER"] = "podman"
    _engine, container_cli = configure_container_env(env, runtime, write_podman_conf=False)
    imported = import_tar_files(
        str(state["cluster_name"]), imports_dir, selected, env=env, container_cli=container_cli
    )
    existing = state.get("imported_digests")
    merged: dict[str, list[str]] = dict(existing) if isinstance(existing, dict) else {}
    merged.update(imported)
    state["imported_digests"] = merged
    save_state(runtime, state)
    print(json.dumps({"imported_digests": imported}, indent=2))


def refresh_auth(runtime: Path, registry_config: str) -> None:
    state = load_validated_state(runtime)
    if state["status"] != "ready":
        raise SystemExit("The owned cluster is not ready for auth refresh.")
    registry_data = load_registry_config(registry_config)
    config_json = runtime / "config.json"
    if not config_json.is_file():
        raise SystemExit("The runtime config.json file is missing.")
    # Overwrite in place so the existing single-file bind mount inside Kind sees the new token.
    with config_json.open("w") as handle:
        handle.write(json.dumps(registry_data) + "\n")
    config_json.chmod(0o600)


def cleanup(runtime: Path) -> None:
    state = load_validated_state(runtime)
    cluster = str(state["cluster_name"])
    if state["status"] == "cleaned":
        for name in PRIVATE_FILES:
            (runtime / name).unlink(missing_ok=True)
        print("The owned cluster and credential files are already cleaned.")
        return
    env = dict(os.environ, KUBECONFIG=str(runtime / "kubeconfig"))
    if state.get("engine") == "podman":
        env["KIND_EXPERIMENTAL_PROVIDER"] = "podman"
    else:
        engine, _cli = resolve_container_engine_and_cli(env)
        if engine == "podman":
            env["KIND_EXPERIMENTAL_PROVIDER"] = "podman"
    if (runtime / "kubeconfig").exists():
        result = subprocess.run(
            ["kubectl", "config", "current-context"],
            env=env,
            text=True,
            capture_output=True,
            check=False,
        )
        context = result.stdout.strip()
        if context != state["context"] and (context or state["status"] == "ready"):
            raise SystemExit("The runtime kubeconfig has an unexpected context. Refusing cleanup.")
    elif state["status"] == "ready":
        raise SystemExit("The prepared runtime has lost its kubeconfig. Refusing cleanup.")
    run("kind", "delete", "cluster", "--name", cluster, "--kubeconfig", env["KUBECONFIG"], env=env)
    state["status"] = "cleaned"
    state["cleaned_at"] = datetime.now(timezone.utc).isoformat()
    save_state(runtime, state)
    for name in PRIVATE_FILES:
        (runtime / name).unlink(missing_ok=True)
    print(f"Deleted {cluster}. Evidence and ownership receipt remain in {runtime}.", flush=True)


def main() -> None:
    os.umask(0o077)
    parser = argparse.ArgumentParser(description="Prepare or clean up one isolated chart verification Kind cluster.")
    commands = parser.add_subparsers(dest="command", required=True)
    prepare_parser = commands.add_parser("prepare")
    prepare_parser.add_argument("--runtime", required=True)
    prepare_parser.add_argument("--registry-config", required=True)
    prepare_parser.add_argument("--values", action="append", default=[])
    prepare_parser.add_argument("--imports-dir")
    prepare_parser.add_argument("--expose-nodeports", action="store_true")
    import_parser = commands.add_parser("import-images")
    import_parser.add_argument("--runtime", required=True)
    import_parser.add_argument("tar_names", nargs="*")
    refresh_parser = commands.add_parser("refresh-auth")
    refresh_parser.add_argument("--runtime", required=True)
    refresh_parser.add_argument("--registry-config", required=True)
    cleanup_parser = commands.add_parser("cleanup")
    cleanup_parser.add_argument("--runtime", required=True)
    args = parser.parse_args()
    runtime = private_directory(args.runtime)
    if args.command == "prepare":
        prepare(
            runtime,
            args.registry_config,
            args.values,
            imports_dir_arg=args.imports_dir,
            expose_nodeports=args.expose_nodeports,
        )
    elif args.command == "import-images":
        import_images(runtime, args.tar_names)
    elif args.command == "refresh-auth":
        refresh_auth(runtime, args.registry_config)
    else:
        cleanup(runtime)


if __name__ == "__main__":
    main()
