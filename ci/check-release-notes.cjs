#!/usr/bin/env node
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const repo = path.resolve(__dirname, '..');
const workflow = fs.readFileSync(path.join(repo, '.github/workflows/release.yml'), 'utf8');
const step = workflow.split('      - name: Update release notes from PR body\n')[1]?.split('\n      - name:')[0];
if (!step) throw new Error('Release notes workflow step not found');
const script = step.split('          script: |\n')[1].split('\n').map(line => line.slice(12)).join('\n');
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const updateNotes = new AsyncFunction('require', 'core', 'github', 'context', script);

const readYamlScalar = (content, key) => {
  const pattern = new RegExp(
    `^${key}:\\s*(?:"([^"]*)"|'([^']*)'|([^\\s#]+(?:[ \\t]+[^\\s#]+)*))\\s*(?:#.*)?$`,
    'm',
  );
  const match = content.match(pattern);
  if (!match) return '';
  return (match[1] ?? match[2] ?? match[3] ?? '').trim();
};

const chartYaml = fs.readFileSync(path.join(repo, 'charts/logfire/Chart.yaml'), 'utf8');
const chartVersion = readYamlScalar(chartYaml, 'version');
const appVersion = readYamlScalar(chartYaml, 'appVersion');
const chartDescription = readYamlScalar(chartYaml, 'description');
const valuesYaml = fs.readFileSync(path.join(repo, 'charts/logfire/values.yaml'), 'utf8');
const releaseVersion = readYamlScalar(valuesYaml, 'releaseVersion');

const expectedMetadata = [
  `**Chart:** \`${chartVersion}\``,
  ...(appVersion ? [`**App version:** \`${appVersion}\``] : []),
  ...(releaseVersion ? [`**Platform release:** \`${releaseVersion}\``] : []),
].join(' | ');

async function runUpdate({
  prBody,
  initialBody = '### Automatic changelog\n- Previous generated notes',
  releases = [],
}) {
  const unrelatedSummary = 'Only change the CI configuration.';
  let body = initialBody;
  const github = { rest: {
    repos: {
      getReleaseByTag: async () => ({ data: { id: 1, body } }),
      getCommit: async () => ({ data: { sha: 'release-commit' } }),
      listPullRequestsAssociatedWithCommit: async ({ commit_sha }) => ({ data: [{
        number: commit_sha === 'release-commit' ? 1 : 2,
        merged_at: '2026-01-01',
        base: { ref: 'main' },
      }] }),
      listReleases: async () => ({ data: releases }),
      updateRelease: async args => { body = args.body; },
    },
    pulls: { get: async ({ pull_number }) => ({ data: {
      body: pull_number === 1 ? prBody : `## Summary\n${unrelatedSummary}`,
      html_url: `https://example.com/pull/${pull_number}`,
    } }) },
  } };
  const args = [require, { info() {} }, github, {
    repo: { owner: 'example', repo: 'chart' },
    sha: 'later-ci-only-commit',
  }];
  await updateNotes(...args);
  const first = body;
  await updateNotes(...args);
  assert.equal(body, first, 'Repeating the update must preserve the complete release notes');
  return body;
}

async function check(summary) {
  const automaticNotes = '### Automatic changelog\n- Previous generated notes';
  const body = await runUpdate({ prBody: `## Summary\n${summary}`, initialBody: automaticNotes });
  const expected = `<!-- BEGIN PR NOTES -->\n${expectedMetadata}\n\n## Summary\n\n`
    + summary + '\n\nPR: https://example.com/pull/1\n<!-- END PR NOTES -->'
    + '\n\n---\n\n' + automaticNotes;
  assert.equal(body, expected, 'Release notes must use the release PR and preserve literal prose');
  console.log(`PASS literal release prose and repeat updates: ${summary}`);
}

async function checkEmptySubheadingsAndDescription() {
  const prBody = [
    '## Summary',
    '<!-- comment -->',
    'Clean summary.',
    '',
    '## Upgrade notes',
    '<!-- operator checklist -->',
    '',
    '### Deprecations',
    '<!-- none -->',
    '',
    '### Breaking changes',
    '<!-- none -->',
  ].join('\n');
  const tag = `logfire-${chartVersion}`;
  const isPrerelease = chartVersion.includes('-');
  const releases = [
    { tag_name: 'logfire-99.0.0', draft: false, prerelease: false },
    { tag_name: tag, draft: false, prerelease: isPrerelease },
    { tag_name: 'logfire-0.15.99-rc.1', draft: false, prerelease: true },
    { tag_name: 'logfire-0.15.4', draft: false, prerelease: false },
    { tag_name: 'logfire-0.15.3', draft: false, prerelease: false },
  ];
  const expectedPrev = isPrerelease ? 'logfire-0.15.99-rc.1' : 'logfire-0.15.4';
  const body = await runUpdate({ prBody, initialBody: chartDescription, releases });
  const expected = [
    '<!-- BEGIN PR NOTES -->',
    expectedMetadata,
    '',
    '## Summary',
    '',
    'Clean summary.',
    '',
    `PR: https://example.com/pull/1\nFull changelog: https://github.com/example/chart/compare/${expectedPrev}...${tag}`,
    '<!-- END PR NOTES -->',
  ].join('\n');
  assert.equal(body, expected, 'Empty subheadings and redundant chart description must be stripped');
  console.log('PASS strip empty subheadings, redundant chart description, and compare link');
}

async function checkNonEmptySubheadingsAndCodeFences() {
  const prBody = [
    '## Summary',
    'Adds new features.',
    '',
    '## Upgrade notes',
    '````markdown',
    '~~~',
    '```',
    '### inside-nested-fence',
    '````',
    '',
    '```python',
    's = """line1',
    '',
    '',
    'line2"""',
    '```',
    '',
    '',
    '',
    '### Deprecations',
    '<!-- empty -->',
    '',
    '### Breaking changes',
    '- Old key removed.',
  ].join('\n');
  const body = await runUpdate({ prBody, initialBody: '' });
  assert.ok(!body.includes('### Deprecations'), 'Empty Deprecations heading should be stripped');
  assert.ok(body.includes('### inside-nested-fence'), 'Headings inside mismatched/nested fences must be preserved');
  assert.ok(body.includes('line1\n\n\nline2'), 'Multiple blank lines inside fenced code blocks must be preserved');
  assert.ok(!body.includes('```\n\n\n### Breaking changes'), 'Multiple blank lines outside fences should still collapse');
  assert.ok(body.includes('### Breaking changes\n- Old key removed.'), 'Non-empty Breaking changes must be preserved');
  console.log('PASS preserve nested code fences, fenced newlines, and non-empty subheadings');
}

(async () => {
  process.chdir(repo);
  for (const summary of [
    'Normal release prose.',
    'Keep the literal replacement examples $& and $$ in the docs.',
    "Keep the literal replacement examples $` and $' in the docs.",
  ]) {
    await check(summary);
  }
  await checkEmptySubheadingsAndDescription();
  await checkNonEmptySubheadingsAndCodeFences();
})().catch(error => { console.error(error); process.exitCode = 1; });
