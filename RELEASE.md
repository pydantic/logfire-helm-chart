# Releasing the chart

Normal PRs merge to `main` **without** bumping `charts/logfire/Chart.yaml` `version:` (and publish nothing): `ci/ct.yaml` sets `check-version-increment: false`, and `.github/workflows/release.yml` skips publishing, release-note updates, and `gh-pages` README updates whenever tag `logfire-X.Y.Z` already points to an earlier commit.

Releases are cut explicitly by bumping `version:` in `charts/logfire/Chart.yaml` (PR CI enforces a strict SemVer increment whenever `version:` changes). On merge to `main`, `.github/workflows/release.yml` invokes [`helm/chart-releaser-action`](https://github.com/helm/chart-releaser-action), which packages the chart, creates a GitHub Release with tag `logfire-X.Y.Z`, uploads the `.tgz` as a release asset, and updates `index.yaml` on the `gh-pages` branch.

The workflow inspects `Chart.yaml`'s `version:` string to decide whether the release is a pre-release: a SemVer suffix with a hyphen (e.g. `0.13.24-rc.1`, `0.13.24-beta.0`) is treated as a pre-release; a plain `X.Y.Z` is treated as stable.

## Stable release

1. Open a PR against `main` that bumps `charts/logfire/Chart.yaml` `version:` (and, where relevant, `appVersion:`), and sets `charts/logfire/values.yaml` `releaseVersion:` to the platform release the images were built from (e.g. `v2026-09-15.01`). `releaseVersion` is what API clients see in the `Logfire-Version` response header, so they can tell which platform release an instance runs; leave it empty only for builds with no platform release.
2. Fill out the PR template (`## Summary`, `## Upgrade notes`, `### Deprecations`, `### Breaking changes`). The workflow scrapes these sections from the release PR into the GitHub Release body, prepends chart/app/platform metadata, strips empty subheadings, and appends a `Full changelog` compare link.
   - **Rolling up changes:** the workflow only reads the release PR's body, so roll up all customer-facing changes, upgrade notes, deprecations, and breaking changes merged since the previous stable tag (`git log logfire-<prev-stable>..HEAD`).
   - Cover operator essentials where applicable: private image mirror changes, minimum Kubernetes/Postgres/Redis/Istio requirements, DB migrations and rollback/downgrade safety, and values or Secret changes.
3. Merge to `main`. The workflow creates tag `logfire-X.Y.Z`, a GitHub Release, publishes the chart to the Pages index, copies `charts/logfire/README.md` to `gh-pages`, and rewrites the release notes from the PR body.

## Pre-release (RC)

Pre-releases let you cut a chart version for testing on single-tenant clusters without committing to a stable version. Normal feature and fix PRs accumulate on `main` without publishing; bump to `-rc.1` / `-rc.2` only when you want to cut an RC. Pre-releases land in the same `index.yaml` as stable releases; Helm hides them from default installs unless the consumer pins `--version` or passes `--devel` (see the install section in the chart README).

1. Open a PR against `main` that bumps `charts/logfire/Chart.yaml` `version:` to a SemVer pre-release, e.g.:
   ```yaml
   version: 0.13.24-rc.1
   ```
   Summarize the unbumped PRs accumulated on `main` since the previous tag in the RC PR body so its GitHub Release notes capture everything in the RC.
2. Merge to `main`. The workflow:
   - publishes `logfire-0.13.24-rc.1.tgz` to the Pages index;
   - creates a GitHub Release for tag `logfire-0.13.24-rc.1` with `prerelease=true` and not marked as "latest";
   - rewrites that release's notes from the PR body;
   - skips the `gh-pages` README overwrite, so the public docs site keeps tracking the last stable release.
3. Testers install with the version pinned:
   ```sh
   helm install logfire pydantic/logfire --version 0.13.24-rc.1
   ```

Iterate by merging more PRs to `main` and bumping the suffix (`-rc.2`, `-rc.3`, …) whenever you want to cut another RC. When ready to ship, open a final PR setting `version:` to the stable value (e.g. `0.13.24`); the normal stable-release flow takes over from there.

### Notes

- Any SemVer pre-release identifier works (`-rc.1`, `-beta.0`, `-alpha.2`, …); the workflow keys on the hyphen.
- The `gh-pages` README intentionally updates only when a new stable release is published from `main`, so unbumped feature PRs, RCs, and off-main hotfix tags never overwrite the published docs for default (non-`--devel`) installs.
- `chart-releaser-action@v1.9.0+` publishes the package to a draft release and marks pre-releases natively via `CR_PRE_RELEASE` and `mark_as_latest` (required for immutable GitHub releases).
