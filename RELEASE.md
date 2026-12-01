# Releasing the chart

Releases are driven by the `version:` field in `charts/logfire/Chart.yaml`. The `.github/workflows/release.yml` workflow runs on every push to `main` and invokes [`helm/chart-releaser-action`](https://github.com/helm/chart-releaser-action), which packages the chart, creates a GitHub Release with tag `logfire-X.Y.Z`, uploads the `.tgz` as a release asset, and updates `index.yaml` on the `gh-pages` branch. Because `skip_existing: true` is set, the action only publishes versions that are not already in the index — so a release is produced exactly when `Chart.yaml`'s `version:` is bumped to a value that has not been released before.

The workflow inspects `Chart.yaml`'s `version:` string to decide whether the release is a pre-release: a SemVer suffix with a hyphen (e.g. `0.13.24-rc.1`, `0.13.24-beta.0`) is treated as a pre-release; a plain `X.Y.Z` is treated as stable.

## Stable release

1. Open a PR against `main` that bumps `charts/logfire/Chart.yaml` `version:` (and, where relevant, `appVersion:`), and sets `charts/logfire/values.yaml` `releaseVersion:` to the platform release the images were built from (e.g. `v2026-09-15.01`). `releaseVersion` is what API clients see in the `Logfire-Version` response header, so they can tell which platform release an instance runs; leave it empty only for builds with no platform release.
2. Fill out the PR template (`## Summary`, `## Upgrade notes`, `### Deprecations`, `### Breaking changes`). The workflow scrapes these sections from the release PR into the GitHub Release body, prepends chart/app/platform metadata, strips empty subheadings, and appends a `Full changelog` compare link.
   - **Promoting after pre-releases (RCs):** the workflow only reads the final promotion PR's body, so roll up all customer-facing changes, upgrade notes, deprecations, and breaking changes since the previous stable tag (`git log logfire-<prev-stable>..HEAD`).
   - Cover operator essentials where applicable: private image mirror changes, minimum Kubernetes/Postgres/Redis/Istio requirements, DB migrations and rollback/downgrade safety, and values or Secret changes.
3. Merge to `main`. The workflow creates tag `logfire-X.Y.Z`, a GitHub Release, publishes the chart to the Pages index, copies `charts/logfire/README.md` to `gh-pages`, and rewrites the release notes from the PR body.

## Pre-release (RC)

Pre-releases let you publish a chart for internal testing without committing to a stable version. They land in the same `index.yaml` as stable releases; Helm hides them from default installs unless the consumer pins `--version` or passes `--devel` (see the install section in the chart README).

1. Open a PR against `main` that bumps `charts/logfire/Chart.yaml` `version:` to a SemVer pre-release, e.g.:
   ```yaml
   version: 0.13.24-rc.1
   ```
2. Merge to `main`. The workflow:
   - publishes `logfire-0.13.24-rc.1.tgz` to the Pages index;
   - creates a GitHub Release for tag `logfire-0.13.24-rc.1` with `prerelease=true` and not marked as "latest";
   - rewrites that release's notes from the PR body;
   - skips the `gh-pages` README overwrite, so the public docs site keeps tracking the last stable release.
3. Internal testers install with the version pinned:
   ```sh
   helm install logfire pydantic/logfire --version 0.13.24-rc.1
   ```

Iterate by opening another PR that bumps the suffix (`-rc.2`, `-rc.3`, …). When the change is ready to ship, open a final PR setting `version:` to the stable value (e.g. `0.13.24`); the normal stable-release flow takes over from there.

### Notes

- Any SemVer pre-release identifier works (`-rc.1`, `-beta.0`, `-alpha.2`, …); the workflow keys on the hyphen.
- Because RCs flow through `main` like any other change, no separate publishing path or branch is required. The `index.yaml` always reflects the latest merged state; the `gh-pages` README intentionally only updates on stable releases so the docs site matches what default (non-`--devel`) installs get.
- `chart-releaser-action@v1.9.0+` publishes the package to a draft release and marks pre-releases natively via `CR_PRE_RELEASE` and `mark_as_latest` (required for immutable GitHub releases).
