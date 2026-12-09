from __future__ import annotations

import importlib.util
import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import yaml

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / '.cursor' / 'skills' / 'verify-logfire-chart' / 'scripts' / 'prepare-kind.py'


def _load_prepare_kind():
    spec = importlib.util.spec_from_file_location('prepare_kind', SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


prepare_kind = _load_prepare_kind()


class PrepareKindTests(unittest.TestCase):
    def test_detect_container_engine(self) -> None:
        self.assertEqual(prepare_kind.detect_container_engine('Server: Podman Engine', {}), 'podman')
        self.assertEqual(
            prepare_kind.detect_container_engine('Docker Engine', {'KIND_EXPERIMENTAL_PROVIDER': 'podman'}),
            'podman',
        )
        self.assertEqual(prepare_kind.detect_container_engine('Docker Engine 27.5', {}), 'docker')

    def test_allocate_distinct_ports(self) -> None:
        ports = prepare_kind.allocate_distinct_ports(3)
        self.assertEqual(len(ports), 3)
        self.assertEqual(len(set(ports)), 3)
        self.assertTrue(all(p > 0 for p in ports))

    def test_build_kind_config_podman_imports_and_nodeports(self) -> None:
        cfg = prepare_kind.build_kind_config(
            Path('/tmp/runtime/config.json'),
            engine='podman',
            imports_dir=Path('/tmp/runtime/imports'),
            nodeports=(31080, 31444, 31081),
        )
        self.assertIn('containerdConfigPatches', cfg)
        self.assertIn('NoNewKeyring = true', cfg['containerdConfigPatches'][0])
        node = cfg['nodes'][0]
        mounts = {(m['containerPath'], m['hostPath'], m['readOnly']) for m in node['extraMounts']}
        self.assertIn(('/var/lib/kubelet/config.json', '/tmp/runtime/config.json', True), mounts)
        self.assertIn(('/lf-imports', '/tmp/runtime/imports', True), mounts)
        ports = {(p['containerPort'], p['hostPort'], p['listenAddress']) for p in node['extraPortMappings']}
        self.assertEqual(
            ports,
            {
                (30080, 31080, '127.0.0.1'),
                (30084, 31444, '127.0.0.1'),
                (30081, 31081, '127.0.0.1'),
            },
        )

    def test_build_kind_config_docker_defaults(self) -> None:
        cfg = prepare_kind.build_kind_config(Path('/tmp/runtime/config.json'), engine='docker')
        self.assertNotIn('containerdConfigPatches', cfg)
        self.assertIn('serializeImagePulls: false', cfg['kubeadmConfigPatches'][0])
        node = cfg['nodes'][0]
        self.assertNotIn('extraPortMappings', node)
        self.assertEqual(len(node['extraMounts']), 1)

    def test_nodeport_services_manifest_exposes_http_grpc_and_maildev(self) -> None:
        docs = list(yaml.safe_load_all(prepare_kind.nodeport_services_manifest()))
        by_name = {doc['metadata']['name']: doc for doc in docs}
        self.assertEqual(set(by_name), {'logfire-service-local-nodeport', 'logfire-maildev-local-nodeport'})
        service_ports = {(p['port'], p['nodePort']) for p in by_name['logfire-service-local-nodeport']['spec']['ports']}
        self.assertEqual(service_ports, {(8080, 30080), (8444, 30084)})
        maildev_ports = {(p['port'], p['nodePort']) for p in by_name['logfire-maildev-local-nodeport']['spec']['ports']}
        self.assertEqual(maildev_ports, {(1080, 30081)})

    def test_import_tar_files_rejects_path_traversal(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            imports_dir = Path(tmp)
            with self.assertRaises(SystemExit):
                prepare_kind.import_tar_files('logfire-verify-0123456789ab', imports_dir, ['../escape.tar'], env={})
            with self.assertRaises(SystemExit):
                prepare_kind.import_tar_files('logfire-verify-0123456789ab', imports_dir, ['not-a-tar.txt'], env={})

    def test_import_tar_files_extracts_digests(self) -> None:
        digest = 'sha256:' + 'a' * 64
        with tempfile.TemporaryDirectory() as tmp:
            imports_dir = Path(tmp)
            (imports_dir / 'dex_local-1234.tar').write_bytes(b'tar')
            fake_proc = subprocess.CompletedProcess(
                args=[], returncode=0, stdout=f'unpacking example ({digest})...done\n', stderr=''
            )
            with mock.patch.object(subprocess, 'run', return_value=fake_proc) as run_mock:
                imported = prepare_kind.import_tar_files(
                    'logfire-verify-0123456789ab', imports_dir, ['dex_local-1234.tar'], env={}
                )
            self.assertEqual(imported, {'dex_local-1234.tar': [digest]})
            run_mock.assert_called_once()
            self.assertEqual(
                run_mock.call_args.args[0],
                [
                    'docker',
                    'exec',
                    'logfire-verify-0123456789ab-control-plane',
                    'ctr',
                    '-n',
                    'k8s.io',
                    'images',
                    'import',
                    '/lf-imports/dex_local-1234.tar',
                ],
            )

    def test_refresh_auth_overwrites_config_in_place(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'rt'
            runtime.mkdir(mode=0o700)
            config_json = runtime / 'config.json'
            config_json.write_text('{"auths": {"us-docker.pkg.dev": {"auth": "old"}}}\n')
            config_json.chmod(0o600)
            old_inode = config_json.stat().st_ino

            new_cfg = Path(tmp) / 'new-config.json'
            new_cfg.write_text('{"auths": {"us-docker.pkg.dev": {"auth": "new"}}}\n')
            new_cfg.chmod(0o600)

            state = {
                'runtime': str(runtime),
                'owner_uid': os.getuid(),
                'cluster_name': 'logfire-verify-0123456789ab',
                'context': 'kind-logfire-verify-0123456789ab',
                'namespace': 'logfire-restricted',
                'status': 'ready',
            }
            (runtime / 'ownership.json').write_text(json.dumps(state))

            prepare_kind.refresh_auth(runtime, str(new_cfg))
            self.assertEqual(config_json.stat().st_ino, old_inode)
            self.assertEqual(stat.S_IMODE(config_json.stat().st_mode), 0o600)
            self.assertEqual(json.loads(config_json.read_text())['auths']['us-docker.pkg.dev']['auth'], 'new')

    def test_resolve_container_cli_prefers_podman_when_provider_set(self) -> None:
        with mock.patch.object(prepare_kind.shutil, 'which', side_effect=lambda cmd: f'/usr/bin/{cmd}'):
            engine, cli = prepare_kind.resolve_container_engine_and_cli({'KIND_EXPERIMENTAL_PROVIDER': 'podman'})
        self.assertEqual((engine, cli), ('podman', 'podman'))

    def test_prepare_creates_fleet_token_and_does_not_wedge_on_preflight_failure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'rt'
            runtime.mkdir(mode=0o700)
            reg_cfg = Path(tmp) / 'auth.json'
            reg_cfg.write_text('{"auths": {"us-docker.pkg.dev": {"auth": "tok"}}}')
            reg_cfg.chmod(0o600)

            with (
                mock.patch.object(prepare_kind.shutil, 'which', side_effect=lambda cmd: f'/usr/bin/{cmd}'),
                mock.patch.object(
                    prepare_kind, 'configure_container_env', return_value=('podman', 'podman')
                ),
                mock.patch.object(
                    prepare_kind, 'run', side_effect=subprocess.CalledProcessError(1, ['kind', 'get', 'clusters'])
                ),
            ):
                with self.assertRaises(subprocess.CalledProcessError):
                    prepare_kind.prepare(runtime, str(reg_cfg), [])
            self.assertFalse((runtime / 'podman-pids.conf').exists())
            self.assertFalse((runtime / 'ownership.json').exists())

            created_secrets: dict[str, dict[str, str]] = {}

            def fake_create_secret(name: str, values: dict[str, str], _env: dict[str, str], _ctx: str) -> None:
                created_secrets[name] = dict(values)

            def fake_run(*args: str, **_kwargs: object) -> str:
                if args[:3] == ('kind', 'get', 'clusters'):
                    return ''
                if args[:3] == ('kubectl', 'config', 'current-context'):
                    state = json.loads((runtime / 'ownership.json').read_text())
                    return str(state['context'])
                return ''

            with (
                mock.patch.object(prepare_kind.shutil, 'which', side_effect=lambda cmd: f'/usr/bin/{cmd}'),
                mock.patch.object(prepare_kind, 'configure_container_env', return_value=('podman', 'podman')),
                mock.patch.object(prepare_kind, 'run', side_effect=fake_run),
                mock.patch.object(prepare_kind, 'create_secret', side_effect=fake_create_secret),
            ):
                prepare_kind.prepare(runtime, str(reg_cfg), [], expose_nodeports=True)
            self.assertIn('logfire-fleet-transport-token', created_secrets['logfire-tokens'])
            self.assertGreaterEqual(len(created_secrets['logfire-tokens']['logfire-fleet-transport-token']), 32)
            self.assertTrue((runtime / 'podman-pids.conf').exists())


if __name__ == '__main__':
    unittest.main()
