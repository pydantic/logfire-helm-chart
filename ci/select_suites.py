"""Select which Kind integration suites CI should run for a diff.

Pull requests that only touch documentation, Helm unit tests, or non-cluster
tooling skip the 16-core Kind suites entirely (while still running the fast
`lint-and-unit` job). Version-only `Chart.yaml` bumps still run
`stable-upgrade`, while `istio` only runs when files affecting in-cluster
workloads, mesh/networking, images, or Kind tests change (and always on `main`).
"""

from __future__ import annotations

import json
import subprocess
import sys

import yaml

from chart_docs_only import DOCS, VALUES, docs_only, values_tokens

CHART_YAML = 'charts/logfire/Chart.yaml'
NON_CLUSTER_EXACT = {
    'README.md',
    'AGENTS.md',
    'CLAUDE.md',
    'LICENSE',
    'tests/integration/README.md',
    'tests/integration/test_haproxy_edge.py',
    'tests/integration/test_otel_collector_scrubbing.py',
    'ci/check-release-notes.cjs',
    'ci/chart_docs_only.py',
    'ci/test_chart_docs_only.py',
    'ci/test_prepare_kind.py',
    'ci/test_select_suites.py',
    'ci/test_values_schema.py',
}
NON_CLUSTER_PREFIXES = (
    'charts/logfire/tests/',
    'docs/',
    '.cursor/',
    '.github/ISSUE_TEMPLATE/',
)
ISTIO_EXACT = {
    'charts/logfire/Chart.lock',
    '.github/workflows/pr.yaml',
    'ci/run-kind-tests.sh',
    'ci/kind.yaml',
    'ci/containerd/docker.io/hosts.toml',
}
ISTIO_PREFIXES = (
    'charts/logfire/templates/',
    'charts/logfire/ci/',
    'tests/integration/',
)


def _is_non_cluster_path(path: str) -> bool:
    return path in NON_CLUSTER_EXACT or path.startswith(NON_CLUSTER_PREFIXES)


def _chart_yaml_runtime_changed(before: str, after: str) -> bool:
    """Return True if anything in Chart.yaml other than `version` or metadata prose changed."""
    try:
        old = yaml.safe_load(before) or {}
        new = yaml.safe_load(after) or {}
    except yaml.YAMLError:
        return True
    if not isinstance(old, dict) or not isinstance(new, dict):
        return True
    runtime_keys = ('appVersion', 'annotations', 'dependencies', 'kubeVersion', 'apiVersion')
    return any(old.get(k) != new.get(k) for k in runtime_keys)


def _values_runtime_changed(path: str, values: dict[str, tuple[str, str]]) -> bool:
    if path not in values:
        return True
    try:
        return values_tokens(values[path][0]) != values_tokens(values[path][1])
    except (yaml.YAMLError, TypeError, ValueError):
        return True


def select_suites(
    changes: list[tuple[str, str]],
    *,
    is_pr: bool,
    values: dict[str, tuple[str, str]] | None = None,
    chart_yaml: tuple[str, str] | None = None,
) -> list[str]:
    if not is_pr:
        return ['stable-upgrade', 'istio']

    values = values or {}
    if not changes:
        return []

    chart_changes = [(s, p) for s, p in changes if p.startswith('charts/')]
    other_changes = [(s, p) for s, p in changes if not p.startswith('charts/')]

    # Separate Helm unit tests under charts/logfire/tests/ from runtime chart files.
    non_test_chart_changes = [(s, p) for s, p in chart_changes if not p.startswith('charts/logfire/tests/')]
    chart_is_docs_only = (not non_test_chart_changes) or docs_only(non_test_chart_changes, values)
    other_is_non_cluster = all(_is_non_cluster_path(p) for _, p in other_changes)

    if chart_is_docs_only and other_is_non_cluster:
        return []

    suites = ['stable-upgrade']

    needs_istio = False
    for status, path in changes:
        if _is_non_cluster_path(path) or path in DOCS:
            continue
        if path in ISTIO_EXACT or path.startswith(ISTIO_PREFIXES):
            needs_istio = True
            break
        if path in VALUES:
            if status != 'M' or _values_runtime_changed(path, values):
                needs_istio = True
                break
        elif path == CHART_YAML:
            if status != 'M' or chart_yaml is None or _chart_yaml_runtime_changed(*chart_yaml):
                needs_istio = True
                break

    if needs_istio:
        suites.append('istio')
    return suites


def main() -> int:
    base_ref = sys.argv[1] if len(sys.argv) > 1 else ''
    if not base_ref:
        print(json.dumps(['stable-upgrade', 'istio']))
        return 0

    def git(*args: str) -> str:
        return subprocess.check_output(['git', *args], text=True)

    base = git('merge-base', f'origin/{base_ref}', 'HEAD').strip()
    raw = git('diff', '--name-status', '--no-renames', '-z', base, 'HEAD')
    fields = [f for f in raw.split('\0') if f != '']
    changes = list(zip(fields[::2], fields[1::2], strict=True))

    values: dict[str, tuple[str, str]] = {}
    chart_yaml: tuple[str, str] | None = None
    for status, path in changes:
        if status == 'M' and path in VALUES:
            values[path] = (git('show', f'{base}:{path}'), git('show', f'HEAD:{path}'))
        elif status == 'M' and path == CHART_YAML:
            chart_yaml = (git('show', f'{base}:{path}'), git('show', f'HEAD:{path}'))

    print(json.dumps(select_suites(changes, is_pr=True, values=values, chart_yaml=chart_yaml)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
