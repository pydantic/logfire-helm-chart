import json
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

import yaml


REPO = pathlib.Path(__file__).resolve().parent.parent
CHART_DIR = REPO / 'charts/logfire'
VALUES_PATH = CHART_DIR / 'values.yaml'
SCHEMA_PATH = CHART_DIR / 'values.schema.json'


class ValuesSchemaTests(unittest.TestCase):
    def setUp(self):
        self.values = yaml.safe_load(VALUES_PATH.read_text())
        self.schema = json.loads(SCHEMA_PATH.read_text())

    def test_schema_uses_draft_07_and_forbids_unknown_root_keys(self):
        self.assertEqual(self.schema['$schema'], 'https://json-schema.org/draft-07/schema#')
        self.assertEqual(self.schema['type'], 'object')
        self.assertIs(self.schema['additionalProperties'], False)

    def test_every_values_yaml_top_level_key_is_covered_by_schema(self):
        props = set(self.schema.get('properties', {}).keys())
        patterns = [re.compile(p) for p in self.schema.get('patternProperties', {}).keys()]
        missing = [
            key
            for key in self.values
            if key not in props and not any(pat.search(key) for pat in patterns)
        ]
        self.assertEqual(missing, [], f'Top-level values.yaml keys missing from values.schema.json: {missing}')

    def test_every_nested_strict_object_covers_values_yaml_keys(self):
        props = self.schema.get('properties', {})
        for key, value in self.values.items():
            if not isinstance(value, dict) or key not in props:
                continue
            subschema = props[key]
            if subschema.get('additionalProperties') is False and 'properties' in subschema:
                missing = [k for k in value if k not in subschema['properties']]
                self.assertEqual(
                    missing,
                    [],
                    f'Nested keys under {key!r} in values.yaml missing from values.schema.json: {missing}',
                )

    @unittest.skipUnless(shutil.which('helm'), 'helm CLI required')
    def test_helm_schema_rejects_typos_and_invalid_types(self):
        cases = [
            (['--set', 'fllet.enabled=true'], "additional properties 'fllet' not allowed"),
            (['--set', 'secrets.unknownKey=true'], "additional properties 'unknownKey' not allowed"),
            (['--set', 'inClusterTls.certs.mode=mystery'], "value must be one of 'existingSecrets', 'certManager'"),
            (
                ['--set-json', 'integrations.slack.clientSecret={"secretKeyRef":{"name":"s","key":"k"}}'],
                "missing property 'valueFrom'",
            ),
            (
                ['--set-json', 'integrations.notion.clientSecret={"secretKeyRef":{"name":"s","key":"k"}}'],
                "missing property 'valueFrom'",
            ),
            (
                ['--set-json', 'egressProxy.url={"secretKeyRef":{"name":"s","key":"k"}}'],
                "missing property 'valueFrom'",
            ),
            (
                ['--set-json', 'logfire-dex.config.connectors={"github":{"type":"github","id":"github"}}'],
                'got object, want array',
            ),
            (['--set-json', 'public.intake=[123]'], 'got number, want string'),
            (['--set-json', 'imagePullSecrets=[{"name":"regcred"}]'], 'got object, want string'),
        ]
        for extra_args, expected_error in cases:
            with self.subTest(args=extra_args):
                res = subprocess.run(
                    ['helm', 'lint', str(CHART_DIR), '-f', str(CHART_DIR / 'values.dev.yaml'), *extra_args],
                    capture_output=True,
                    text=True,
                )
                combined = res.stdout + res.stderr
                self.assertNotEqual(res.returncode, 0, f'Expected schema rejection for {extra_args}')
                self.assertIn(expected_error, combined)

        # ai.anthropic.baseUrl supports valueFrom just like ai.openAi.baseUrl
        res = subprocess.run(
            [
                'helm',
                'lint',
                str(CHART_DIR),
                '-f',
                str(CHART_DIR / 'values.dev.yaml'),
                '--set-json',
                'ai.anthropic.baseUrl={"valueFrom":{"configMapKeyRef":{"name":"ai-cfg","key":"base-url"}}}',
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

    @unittest.skipUnless(shutil.which('helm'), 'helm CLI required')
    def test_notes_render_break_glass_and_secrets_summaries(self):
        # Render against a temporary chart copy without `dependencies` so this test works
        # both before and after `helm dependency build` in CI.
        with tempfile.TemporaryDirectory() as tmp:
            chart_copy = pathlib.Path(tmp) / 'logfire'
            shutil.copytree(CHART_DIR, chart_copy, ignore=shutil.ignore_patterns('charts'))
            chart_yaml_path = chart_copy / 'Chart.yaml'
            chart_meta = yaml.safe_load(chart_yaml_path.read_text())
            chart_meta.pop('dependencies', None)
            chart_yaml_path.write_text(yaml.safe_dump(chart_meta, sort_keys=False))
            lock_path = chart_copy / 'Chart.lock'
            if lock_path.exists():
                lock_path.unlink()

            base = [
                'helm',
                'install',
                '--dry-run=client',
                'lf',
                str(chart_copy),
                '--set',
                'objectStore.uri=s3://example-bucket',
                '--set',
                'dev.postgres.enabled=true',
                '--set',
                'secrets.existingSecret.name=my-app-sec',
            ]
            res_on = subprocess.run(
                [
                    *base,
                    '--set-json',
                    'logfire-dex.config.connectors=[{"type":"oidc","id":"okta","name":"Okta","config":{"clientID":"c","clientSecret":"inline-sec"}}]',
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            notes_on = res_on.stdout.split('\nNOTES:\n', 1)[1]
            self.assertIn('admin.breakGlassToken: true', notes_on)
            self.assertIn('kubectl get secret my-app-sec', notes_on)
            self.assertIn('logfire-meta-frontend-token', notes_on)
            self.assertIn('lf-logfire-dex-inline-secrets', notes_on)

            res_off = subprocess.run(
                [*base, '--set', 'admin.breakGlassToken=false'],
                capture_output=True,
                text=True,
                check=True,
            )
            notes_off = res_off.stdout.split('\nNOTES:\n', 1)[1]
            self.assertIn('admin.breakGlassToken: false', notes_off)
            self.assertNotIn('kubectl get secret my-app-sec', notes_off)
            external_secrets_section = notes_off.split('External Secrets configured', 1)[1]
            self.assertNotIn('logfire-meta-frontend-token', external_secrets_section)
            self.assertNotIn('Chart-managed inline Secrets rendered', notes_off)


if __name__ == '__main__':
    unittest.main()
