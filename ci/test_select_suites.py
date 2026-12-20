import unittest

from select_suites import select_suites


CHART_V1 = 'apiVersion: v2\nname: logfire\nversion: 0.16.2-rc.3\nappVersion: ccb9c5cf\n'
CHART_V2 = 'apiVersion: v2\nname: logfire\nversion: 0.16.2\nappVersion: ccb9c5cf\n'
CHART_APP_BUMP = 'apiVersion: v2\nname: logfire\nversion: 0.16.3\nappVersion: deadbeef\n'
CHART_ANNOTATION_BUMP = (
    'apiVersion: v2\nname: logfire\nversion: 0.16.2\nappVersion: ccb9c5cf\n'
    'annotations:\n  logfire.pydantic.dev/releaseVersion: v2026-12-01.01\n'
)


class SelectSuitesTests(unittest.TestCase):
    def test_main_push_runs_both_kind_suites(self):
        self.assertEqual(select_suites([], is_pr=False), ['stable-upgrade', 'istio'])

    def test_docs_and_unit_tests_skip_kind(self):
        cases = [
            [('M', 'README.md')],
            [('M', 'charts/logfire/README.md'), ('M', 'charts/logfire/README.md.gotmpl')],
            [('A', 'charts/logfire/docs/networking.md'), ('M', 'charts/logfire/README.md')],
            [('M', 'charts/logfire/tests/validation_test.yaml')],
            [('M', 'tests/integration/README.md'), ('M', 'tests/integration/test_haproxy_edge.py')],
            [('M', 'ci/check-release-notes.cjs'), ('M', 'ci/test_select_suites.py')],
            [('M', '.cursor/skills/verify-logfire-chart/scripts/prepare-kind.py'), ('A', 'ci/test_prepare_kind.py')],
            [('A', '.github/renovate.json')],
        ]
        for changes in cases:
            with self.subTest(changes=changes):
                self.assertEqual(select_suites(changes, is_pr=True), [])

    def test_values_comment_only_skips_kind(self):
        values = {'charts/logfire/values.yaml': ('enabled: true\n', '# Doc comment\nenabled: true\n')}
        self.assertEqual(
            select_suites(
                [('M', 'charts/logfire/values.yaml'), ('M', 'charts/logfire/README.md')],
                is_pr=True,
                values=values,
            ),
            [],
        )

    def test_version_only_chart_bump_skips_istio(self):
        self.assertEqual(
            select_suites(
                [('M', 'charts/logfire/Chart.yaml'), ('M', 'charts/logfire/README.md')],
                is_pr=True,
                chart_yaml=(CHART_V1, CHART_V2),
            ),
            ['stable-upgrade'],
        )

    def test_app_version_bump_runs_istio(self):
        self.assertEqual(
            select_suites(
                [('M', 'charts/logfire/Chart.yaml')],
                is_pr=True,
                chart_yaml=(CHART_V2, CHART_APP_BUMP),
            ),
            ['stable-upgrade', 'istio'],
        )

    def test_chart_annotation_bump_runs_istio(self):
        self.assertEqual(
            select_suites(
                [('M', 'charts/logfire/Chart.yaml')],
                is_pr=True,
                chart_yaml=(CHART_V2, CHART_ANNOTATION_BUMP),
            ),
            ['stable-upgrade', 'istio'],
        )

    def test_runtime_changes_run_both_suites(self):
        cases = [
            ([('M', 'charts/logfire/templates/logfire-backend.yaml')], {}, None),
            ([('M', 'charts/logfire/values.yaml')], {'charts/logfire/values.yaml': ('a: 1\n', 'a: 2\n')}, None),
            ([('M', 'charts/logfire/ci/ci-values.yaml')], {}, None),
            ([('M', 'tests/integration/test_fleet.py')], {}, None),
            ([('M', '.github/workflows/pr.yaml')], {}, None),
            ([('M', 'ci/run-kind-tests.sh')], {}, None),
        ]
        for changes, values, chart_yaml in cases:
            with self.subTest(changes=changes):
                self.assertEqual(
                    select_suites(changes, is_pr=True, values=values, chart_yaml=chart_yaml),
                    ['stable-upgrade', 'istio'],
                )


if __name__ == '__main__':
    unittest.main()
