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

const readChartAnnotation = (content, key) => {
  const blockMatch = content.match(/^annotations:\s*(?:#.*)?\n((?:[ \t]+.*\n?|[ \t]*#.*\n?|[ \t]*\n)*)/m);
  if (!blockMatch) return '';
  const escaped = key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const pattern = new RegExp(
    `^[ \\t]+(?:"${escaped}"|'${escaped}'|${escaped}):\\s*(?:"([^"]*)"|'([^']*)'|([^\\s#]+(?:[ \\t]+[^\\s#]+)*))\\s*(?:#.*)?$`,
    'm',
  );
  const match = blockMatch[1].match(pattern);
  if (!match) return '';
  return (match[1] ?? match[2] ?? match[3] ?? '').trim();
};

const chartYaml = fs.readFileSync(path.join(repo, 'charts/logfire/Chart.yaml'), 'utf8');
const chartVersion = readYamlScalar(chartYaml, 'version');
const appVersion = readYamlScalar(chartYaml, 'appVersion');
const chartDescription = readYamlScalar(chartYaml, 'description');
const valuesYaml = fs.readFileSync(path.join(repo, 'charts/logfire/values.yaml'), 'utf8');
assert.equal(
  readYamlScalar(valuesYaml, 'releaseVersion'),
  '',
  'charts/logfire/values.yaml must keep releaseVersion empty so helm upgrade --reuse-values does not pin older tags; set Chart.yaml annotations["logfire.pydantic.dev/releaseVersion"] instead',
);
const releaseVersion = readChartAnnotation(chartYaml, 'logfire.pydantic.dev/releaseVersion');

const expectedMetadata = [
  `**Chart:** \`${chartVersion}\``,
  ...(appVersion ? [`**App version:** \`${appVersion}\``] : []),
  ...(releaseVersion ? [`**Platform release:** \`${releaseVersion}\``] : []),
].join(' | ');

async function runUpdate({
  prBody,
  initialBody = '### Automatic changelog\n- Previous generated notes',
  releases = [],
  generateReleaseNotes,
}) {
  const unrelatedSummary = 'Only change the CI configuration.';
  let body = initialBody;
  const repos = {
    getReleaseByTag: async () => ({ data: { id: 1, body } }),
    getCommit: async () => ({ data: { sha: 'release-commit' } }),
    listPullRequestsAssociatedWithCommit: async ({ commit_sha }) => ({ data: [{
      number: commit_sha === 'release-commit' ? 1 : 2,
      merged_at: '2026-01-01',
      base: { ref: 'main' },
    }] }),
    listReleases: async () => ({ data: releases }),
    updateRelease: async args => { body = args.body; },
  };
  if (generateReleaseNotes) {
    repos.generateReleaseNotes = generateReleaseNotes;
  }
  const github = { rest: {
    repos,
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

async function checkAutoGeneratedPrRollup() {
  const tag = `logfire-${chartVersion}`;
  const isPrerelease = chartVersion.includes('-');
  const releases = [
    { tag_name: tag, draft: false, prerelease: isPrerelease },
    { tag_name: 'logfire-0.15.99-rc.1', draft: false, prerelease: true },
    { tag_name: 'logfire-0.15.4', draft: false, prerelease: false },
  ];
  const expectedPrev = isPrerelease ? 'logfire-0.15.99-rc.1' : 'logfire-0.15.4';
  const calls = [];
  const generatedPrList = [
    "## What's Changed",
    '* feat(chart): add feature A by @alice in https://example.com/pull/10',
    '* fix(chart): fix bug B by @bob in https://example.com/pull/11',
  ].join('\n');
  const body = await runUpdate({
    prBody: '## Summary\nCut release with accumulated PRs.',
    initialBody: chartDescription,
    releases,
    generateReleaseNotes: async params => {
      calls.push(params);
      return {
        data: {
          body: `${generatedPrList}\n\n**Full Changelog**: https://github.com/example/chart/compare/${expectedPrev}...${tag}\n`,
        },
      };
    },
  });
  assert.equal(calls.length, 1, 'generateReleaseNotes must run once and stay idempotent on repeat runs');
  assert.deepEqual(calls[0], {
    owner: 'example',
    repo: 'chart',
    tag_name: tag,
    previous_tag_name: expectedPrev,
  });
  const expected = [
    '<!-- BEGIN PR NOTES -->',
    expectedMetadata,
    '',
    '## Summary',
    '',
    'Cut release with accumulated PRs.',
    '',
    `PR: https://example.com/pull/1\nFull changelog: https://github.com/example/chart/compare/${expectedPrev}...${tag}`,
    '<!-- END PR NOTES -->',
    '',
    '---',
    '',
    generatedPrList,
  ].join('\n');
  assert.equal(body, expected, 'Auto-generated PR rollup must append under divider without duplicate Full Changelog');
  console.log('PASS auto-generated PR rollup, deduped Full Changelog, and idempotency');
}

async function checkMinimalReleasePrAndFallbacks() {
  const tag = `logfire-${chartVersion}`;
  const isPrerelease = chartVersion.includes('-');
  const releases = [
    { tag_name: tag, draft: false, prerelease: isPrerelease },
    { tag_name: 'logfire-0.15.4', draft: false, prerelease: false },
  ];
  const expectedPrev = 'logfire-0.15.4';

  const minimalBody = await runUpdate({
    prBody: '',
    initialBody: chartDescription,
    releases,
    generateReleaseNotes: async () => ({
      data: {
        body: "## What's Changed\n* feat: unbumped PR in https://example.com/pull/42\n\n**Full Changelog**: https://github.com/example/chart/compare/logfire-0.15.4...tag",
      },
    }),
  });
  assert.ok(minimalBody.includes(expectedMetadata), 'Minimal release PR with rollup must include chart metadata');
  assert.ok(minimalBody.includes("* feat: unbumped PR in https://example.com/pull/42"), 'Minimal release PR must include generated PR list');
  assert.ok(!minimalBody.includes('**Full Changelog**'), 'Duplicate Full Changelog line must be stripped');

  const fallbackBody = await runUpdate({
    prBody: '## Summary\nStill works on API failure.',
    initialBody: chartDescription,
    releases,
    generateReleaseNotes: async () => { throw new Error('Transient 502'); },
  });
  assert.ok(fallbackBody.includes('Still works on API failure.'), 'API error in generateReleaseNotes must not block release notes');
  assert.ok(!fallbackBody.includes('\n---\n'), 'Failed generateReleaseNotes must not leave dangling divider');

  const changelogOnlyBody = await runUpdate({
    prBody: '## Summary\nDirect commits only.',
    initialBody: chartDescription,
    releases,
    generateReleaseNotes: async () => ({
      data: { body: `**Full Changelog**: https://github.com/example/chart/compare/${expectedPrev}...${tag}` },
    }),
  });
  assert.ok(!changelogOnlyBody.includes('\n---\n'), 'Changelog-only generated body must not leave dangling divider');

  let calledWithExisting = 0;
  const preservedBody = await runUpdate({
    prBody: '## Summary\nCurated summary.',
    initialBody: '### Existing custom notes\n- Keep me',
    releases,
    generateReleaseNotes: async () => {
      calledWithExisting += 1;
      return { data: { body: "## What's Changed\n* should not appear" } };
    },
  });
  assert.equal(calledWithExisting, 0, 'Existing release body must not be replaced by generated notes');
  assert.ok(preservedBody.includes('### Existing custom notes\n- Keep me'));

  // Empty PR body with failing or changelog-only generateReleaseNotes leaves initialBody untouched.
  const untouchedOnError = await runUpdate({
    prBody: '',
    initialBody: chartDescription,
    releases,
    generateReleaseNotes: async () => { throw new Error('Transient 502'); },
  });
  assert.equal(untouchedOnError, chartDescription, 'Empty PR with failed rollup must leave release body untouched');

  const untouchedOnChangelogOnly = await runUpdate({
    prBody: '',
    initialBody: chartDescription,
    releases,
    generateReleaseNotes: async () => ({
      data: { body: `**Full Changelog**: https://github.com/example/chart/compare/${expectedPrev}...${tag}` },
    }),
  });
  assert.equal(untouchedOnChangelogOnly, chartDescription, 'Empty PR with changelog-only rollup must leave release body untouched');

  // Re-running after editing an initially empty PR to add ## Summary preserves generated PR list;
  // and a transient generateReleaseNotes failure on Run 1 heals on Run 2.
  let retryBody = chartDescription;
  let retryPrBody = '## Summary\nInitial summary.';
  let attempts = 0;
  const retryGithub = { rest: {
    repos: {
      getReleaseByTag: async () => ({ data: { id: 1, body: retryBody } }),
      getCommit: async () => ({ data: { sha: 'release-commit' } }),
      listPullRequestsAssociatedWithCommit: async () => ({ data: [{ number: 1, merged_at: '2026-01-01', base: { ref: 'main' } }] }),
      listReleases: async () => ({ data: releases }),
      generateReleaseNotes: async () => {
        attempts += 1;
        if (attempts === 1) throw new Error('Transient 502');
        return { data: { body: "## What's Changed\n* feat: recovered PR in https://example.com/pull/99\n\n**Full Changelog**: https://github.com/example/chart/compare/a...b" } };
      },
      updateRelease: async args => { retryBody = args.body; },
    },
    pulls: { get: async () => ({ data: { body: retryPrBody, html_url: 'https://example.com/pull/1' } }) },
  } };
  const retryArgs = [require, { info() {} }, retryGithub, { repo: { owner: 'example', repo: 'chart' }, sha: 'sha' }];
  await updateNotes(...retryArgs);
  assert.ok(!retryBody.includes('---'), 'Run 1 after transient error must write curated block without divider');
  await updateNotes(...retryArgs);
  assert.ok(retryBody.includes("* feat: recovered PR in https://example.com/pull/99"), 'Run 2 must heal missing generated notes');
  retryPrBody = '## Summary\nUpdated summary after edit.';
  await updateNotes(...retryArgs);
  assert.equal(attempts, 2, 'Run 3 must not re-call generateReleaseNotes once trailing notes exist');
  assert.ok(retryBody.includes('Updated summary after edit.'), 'Run 3 must refresh curated summary');
  assert.ok(retryBody.includes("* feat: recovered PR in https://example.com/pull/99"), 'Run 3 must preserve generated PR list');

  console.log('PASS minimal release PR rollup, error fallback, retry healing, and existing body preservation');
}

function checkChartAnnotationParser() {
  const cases = [
    ['annotations:\n  logfire.pydantic.dev/releaseVersion: "v2026-12-01.01"\n', 'v2026-12-01.01'],
    ['annotations:\n# column-0 comment\n  "logfire.pydantic.dev/releaseVersion": \'v2026-12-02.01\' # trailing\n', 'v2026-12-02.01'],
    ['annotations:\n  other: foo\ndependencies:\n  - name: cert-manager\n', ''],
    ['apiVersion: v2\nversion: 0.16.4\n', ''],
  ];
  for (const [sample, expected] of cases) {
    assert.equal(readChartAnnotation(sample, 'logfire.pydantic.dev/releaseVersion'), expected);
  }
  console.log('PASS Chart.yaml annotation parser cases');
}

(async () => {
  process.chdir(repo);
  checkChartAnnotationParser();
  for (const summary of [
    'Normal release prose.',
    'Keep the literal replacement examples $& and $$ in the docs.',
    "Keep the literal replacement examples $` and $' in the docs.",
  ]) {
    await check(summary);
  }
  await checkEmptySubheadingsAndDescription();
  await checkNonEmptySubheadingsAndCodeFences();
  await checkAutoGeneratedPrRollup();
  await checkMinimalReleasePrAndFallbacks();
})().catch(error => { console.error(error); process.exitCode = 1; });
