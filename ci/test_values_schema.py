import json
import pathlib
import re
import shutil
import subprocess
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
            (['--set-json', 'public.intake=[123]'], 'got number, want string'),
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


if __name__ == '__main__':
    unittest.main()
