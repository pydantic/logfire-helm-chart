# Upgrading Self-Hosted Logfire

This guide covers supported upgrade paths, required intermediate stops, rollback boundaries, and external Secret additions across chart series `0.12.x` through `0.17.0`.

Always **back up the `crud` and `ff` PostgreSQL databases** before crossing a non-rollbackable boundary or jumping across minor versions.

## Recommended upgrade ladder

Follow these stops in order starting from your current chart version. **Bold** stops are mandatory database/storage gates; other stops are strongly recommended checkpoints that isolate large runtime changes or give you a safe rollback point before a one-way migration.

```text
0.12.x ─► 0.13.47 (REQUIRED) ─► 0.14.5 ─► 0.15.4 (REQUIRED) ─► 0.16.6 ─► 0.17.0
```

- **From `0.12.x` or `< 0.13.47`:** upgrade to **`0.13.47`**, wait for the `ff.files` backfill and spool drain gates to finish, then continue.
- **From `0.13.47`:** upgrade to `0.14.5` (you can skip `0.14.0`–`0.14.4`).
- **From `0.14.x` (`0.14.0`–`0.14.3`):** stopping at `0.14.5` first is recommended (especially with Istio or clusters without `MaxUnavailableStatefulSet`); `0.14.3+` can also go straight to **`0.15.4`**.
- **From `0.14.5` or `<= 0.15.3`:** for **in-place rolling upgrades**, you **must** upgrade to **`0.15.4`** before any `0.16.x` or `0.17.x` release (`0.16.0+` pre-upgrade migrations drop `ff.index_definitions.definition_version`, which `<= 0.15.3` pods still read while rolling). Skipping `0.15.4` is only safe during a **maintenance window** after scaling down FusionFire workloads and backing up `crud` and `ff`.
- **From `0.15.4` or `0.16.0`–`0.16.5`:** back up `crud` Postgres and upgrade to `0.16.6` (or directly to `0.17.0` after migrating removed `0.15.x` values keys).
- **From `0.16.6`:** back up `crud` Postgres, migrate any deprecated `0.15.x` / `0.16.x` values keys to the canonical `0.17` domain values, keep your existing `admin.email` set explicitly if upgrading an existing database in place, and upgrade to `0.17.0` (`--reset-values` or `--reset-then-reuse-values`).

## Compatibility & rollback matrix

| Chart version | Platform release (`appVersion`) | Direct upgrade from | Required stop? | `helm rollback` supported? | Summary of upgrade gate / breaking change |
| --- | --- | --- | --- | --- | --- |
| **`0.17.0`** | *next platform release* | `0.16.6` (or `0.15.4` / `0.16.x` after migrating values) | — | **No** (restore `crud` DB backup) | Pre-upgrade migrations include one-way `crud` schema changes; removes deprecated `0.15.x` values keys & adds strict `values.schema.json`; consolidates `secrets.existingSecret`, `dev.*`, `migrations.*`, `auth.connectors`, and `admin.*` (retiring `admin.existingSecret` and defaulting fresh installs to `system@logfire.internal`); adds `logfire-upgrade-check` pre-upgrade DB safety hook (`hook-weight: "-5"`) and Argo CD `sync-wave: "5"` on post-deploy migrations. |
| **`0.16.6`** | `v2026-12-16.02` (`f500c58a`) | `0.15.4`, `0.16.x` | — | **No** (restore `crud` DB backup) | Pre-upgrade migrations drop `crud` columns/plan values read by `<= 0.16.5` (~1–3m quiet window on multi-replica clusters); `logfire-admin-totp-secret` must be ≥ 16 base32 chars; frontend requires matching image (`render-app-config.sh`). Includes `0.16` domain values API (`0.15` keys still work), distroless Python images, tightened HAProxy edge rules, and HAProxy/Dex ConfigMaps. |
| **`0.16.5`** | `v2026-11-27.03` (`ccb9c5cf`) | `0.15.4`, `0.16.x` | Optional | Yes (to `0.15.4` or `0.16.x`) | Optional last reversible `0.16.x` checkpoint before `0.16.6`. |
| **`0.15.4`** | `v2026-11-20.01` (`9f15587a`) | `0.14.3+`, `0.15.x` | **Yes** for rolling upgrades (from `<= 0.15.3`) | **No** to `<= 0.14.x`; `helm rollback` only to `0.15.3` | Retires `python-prod` (moves to per-service Python images + `logfire-alert-runner-prod`); removes `serviceAccountName`, `ingress.hostname`, `rateLimits`, `istio.disableSidecarOnKnownWorkloads`; adds post-deploy migration Job. Required for online rolling upgrades before `0.16.x` drops `ff.index_definitions.definition_version` (still read by running `<= 0.15.3` pods). |
| **`0.14.5`** | `v2026-10-23.01` (`b8d349fa`) | `0.13.47`, `0.14.x` | Recommended | Within `0.14.4`–`0.14.5` | Replaces `logfire-ff-cache-byte` with `logfire-ff-bcache` (`bcache` image); switches containers to non-root & read-only rootfs; requires `smtp.fromAddress` when `smtp.host` is set; HAProxy sets upstream `Host` to internal service name; native Istio sidecars. |
| **`0.13.47`** | `v2026-09-23.01` (`72768be9`) | `0.12.x`, `0.13.x` | **Yes** (from `< 0.13.47`) | Within `0.13.x` | Backfills `ff.files.{min_created_at,max_created_at}` required by `0.14.0+` and drains pre-`2026-09-18` ingest spool files. Adds `logfire-backend-auth`, `logfire-task-runner`, `logfire-remote-mcp`, and EndpointSlice byte-cache routing. |

---

## Per-hop checklists

### Hop 1: `0.12.x` → `0.13.47` (Required stop)

1. **External Secrets (`existingSecret.enabled: true`):**
   - Add **`logfire-mcp-oauth-client-secret`** (required by `logfire-backend` on every HTTPS or `localhost` install, **even if `logfire-remote-mcp.enabled: false`**):
     ```sh
     head -c 32 /dev/urandom | base64 | head -c 32
     ```
   - *(Only if upgrading from `< 0.12.0`)* Ensure `logfire-encryption-key` (32-byte urlsafe base64 Fernet key) is present.
   - *(Only if enabling AI Gateway)* Create `existingGatewaySecret` with `key` and `internalSecret`.
2. **In-cluster TLS (`inClusterTls.certs.mode=existingSecrets`):**
   - Provision TLS Secrets for `logfire-remote-mcp`, `logfire-backend-auth` (and `logfire-ai-gateway` if enabled).
   - Reissue the `logfire-ff-cache-byte` certificate to include the bare DNS SAN **`logfire-ff-cache-byte-internal`** (`certManager` users: wait for the `Certificate` to become `Ready`, then restart `deployment/logfire-ff-cache-byte`).
3. **Images (private registries):** Mirror `72768be9` images, `haproxy:3.4`, `opentelemetry-collector-contrib:0.160.0` (and `gateway` if enabled). Filter/IPC caches and `logfire-ff-proxy-cache-byte` are removed.
4. **Mandatory gate before upgrading to `0.14.x`:**
   - Run against the `ff` PostgreSQL database and wait until it returns **`0`**:
     ```sql
     SELECT count(*) FROM ff.files
     WHERE min_created_at IS NULL OR max_created_at IS NULL;
     ```
   - Allow `logfire-ff-ingest` pods to finish draining any pre-`2026-09-18` spool files on their `ingest-data` PVCs.

### Hop 2: `0.13.47` → `0.14.5` (Recommended stop)

1. **Breaking values & DB checks (chart render or migration fails if missed):**
   - Ensure `intarray` is installed **only** on the `ff` database, not on `crud` (if present on `crud`, `add_scheduled_query_run_weekdays` fails with `operator is not unique: smallint[] <@ smallint[]`; run `DROP EXTENSION IF EXISTS intarray;` on `crud`).
   - Move any `logfire-ff-cache-byte.*` settings to **`logfire-ff-bcache.*`** (`scratchVolume` / `cacheDiskCapacity` → `logfire-ff-bcache.disk.storage`, default `32Gi`; `clientSideRouting.zoneAware` → `logfire-ff-bcache.topology.zoneAware`).
   - If `smtp.host` is configured, set **`smtp.fromAddress`** (cannot use `pydantic.dev`).
   - Do **not** override `logfire-ff-ingest.podSecurityContext.fsGroupChangePolicy` to `OnRootMismatch` during this hop: `0.14.0+` sets `Always` so kubelet repairs root-owned spool files from `0.13.x` as containers switch to non-root.
   - On clusters without the `MaxUnavailableStatefulSet` feature gate, set `logfire-ff-bcache.updateStrategy: { type: RollingUpdate }`.
2. **In-cluster TLS (`inClusterTls.certs.mode=existingSecrets`):** Create the TLS Secret for **`logfire-ff-bcache`** including **`logfire-ff-bcache-internal`** DNS names.
3. **Images (private registries):** Mirror the **new `bcache` image** (same tag as `fusionfire`), `b8d349fa` images, `opentelemetry-collector-contrib:0.163.1`, and `maildev:3.0.0` / `rustfs/rustfs:1.0.0` if using dev subcomponents.
4. **Runtime notes:**
   - Containers switch to non-root and read-only rootfs (OpenShift users: clear `runAsUser`/`runAsGroup`).
   - HAProxy now sends each backend its in-cluster service name in `Host` and passes the public host in `X-Forwarded-Host`.
   - Istio users should adopt native sidecars (`istio.disableSidecarOnKnownWorkloads` is deprecated and removed in `0.15.0`).
   - `logfire-ff-bcache` starts with a cold cache (temporarily higher object-storage reads while warming).

### Hop 3: `0.14.5` → `0.15.4` (Required stop — one-way from `0.14.x`)

1. **Images (private registries) — `python-prod` retired:**
   - `python-prod` is no longer published at `9f15587a`. Mirror all per-service Python images plus the new alert runner: `logfire-backend-prod`, `logfire-worker-prod`, `logfire-auth-prod`, `logfire-task-runner-prod`, `logfire-remote-mcp-prod`, **`logfire-alert-runner-prod`**, `frontend`, `fusionfire`, `bcache`, `dex` (and `gateway` if enabled).
   - `0.15.4` automatically remaps leftover `python-prod` values under `helm upgrade --reuse-values`.
2. **Breaking values removals:**
   - Move non-`default` `serviceAccountName` → `serviceAccount.name`.
   - Move `autoscaling.{cpuAverage,memAverage,extraMetrics}` → `autoscaling.hpa.*` with `hpa.enabled: true`.
   - Remove `ingress.hostname`, `rateLimits`, `istio.disableSidecarOnKnownWorkloads`, and `dev.deployMinio` (replaced by `dev.deployRustfs`).
   - Dev-only: `postgresql.*` → `devPostgres.*` (dev DB starts empty).
3. **Capacity & Argo CD notes:**
   - `logfire-ff-query-api` memory requests increase on `tiny` (`4Gi`) and `small` (`8Gi`), and `logfire-ff-crud-api` opens up to 32 additional connections to `crud` Postgres.
   - Under **Argo CD / `helm template`**, Helm `lookup` cannot inspect live `bcache` PVCs: if you change `sizingPreset`, pin `logfire-ff-bcache.disk.storage` to your existing PVC size (see [Databases, Storage & Sizing](databases-and-storage.md)).
4. **Rollback boundary:** You cannot downgrade from `0.15.x` back to `0.14.x` (alert evaluation moved to `logfire-alert-runner`).

### Hop 4: `0.15.4` (or `0.16.x`) → `0.16.6` (One-way `crud` DB boundary)

*(If you are on `0.15.4` and want a reversible `0.16.x` checkpoint first, you can optionally stop at `0.16.5` — which still rolls back to `0.15.4`, never `<= 0.15.3` — before continuing to `0.16.6`.)*

1. **Back up the `crud` PostgreSQL database first.** Pre-upgrade migrations remove columns and plan values read by `<= 0.16.5`. `helm rollback` reports success, but the organization list and read-token queries then return HTTP 500 unless you restore the `crud` DB backup (or upgrade forward again).
2. **Check `logfire-admin-totp-secret` length** (only if using `admin.existingSecret`; chart-generated secrets are already long enough). It must be at least 16 base32 characters excluding trailing `=`:
   ```sh
   kubectl get secret <name> -o jsonpath='{.data.logfire-admin-totp-secret}' | base64 -d | tr -d '=' | wc -c
   ```
3. **Zero required values changes from `0.15.4`:** All `0.15.x` values keys remain supported throughout `0.16.x` with deprecation warnings in `NOTES.txt` (removed in `0.17.0`). Do not mix conflicting old and new keys (`postgres.*`, `redis.*`, `admin.*`, `auth.*`, `public.*`, etc.).
4. **Upgrade during a quiet window:** While `logfire-backend` and `logfire-backend-auth` pods roll (~1–3 minutes on multi-replica clusters), organization list and read-token queries can return HTTP 500, uncached write-token ingest requests can briefly return HTTP 503 (retried automatically by OTel SDKs), and usage counters may briefly under-report. Avoid creating new organizations until the rollout completes.
5. **Runtime, edge & ConfigMap changes (if upgrading from `<= 0.16.4` / `0.15.4`):**
   - **Distroless Python images:** no shell in Python containers (`kubectl exec ... sh` no longer works; use `kubectl debug`). Clusters older than Kubernetes 1.30 lose shell `preStop` sleep hooks on non-FusionFire pods.
   - **HAProxy edge rules:** exact-origin CORS only, unconditional `X-Forwarded-Host` from `Host`, `:port` hostnames rejected when `ingress.enabled` or `gateway.enabled` is true.
   - **HAProxy & Dex ConfigMaps:** `logfire-haproxy-config` and `<fullname>-dex-config` (e.g. `<release>-logfire-dex-config`) move from `Secret` to `ConfigMap`. **Argo CD users with `Prune=false`** should delete the superseded `Secret/logfire-haproxy-config` and `Secret/<fullname>-dex-config` after rollout. Remove `DEX_EXPAND_ENV=false` and replace `$VAR` inside `staticClients[].secret` / `staticPasswords[].hash` with `secretEnv` / `hashFromEnv`.
   - **Optional Fleet (`fleet.enabled: true`):** add `logfire-fleet-transport-token` (≥ 32 chars) to `existingSecret`, mirror `logfire-opamp` and `logfire-fleet-control-prod`, and add their TLS Secrets if using `inClusterTls.certs.mode=existingSecrets`.
6. **Images:** Mirror `f500c58a` images. Do not pin an older `logfire-frontend-service` image tag (container startup now runs `sh /docker-entrypoint.d/render-app-config.sh`).

### Hop 5: `0.16.6` (or `0.15.4` / `0.16.x`) → `0.17.0` (Values consolidation & pre-upgrade DB check)

1. **Back up the `crud` PostgreSQL database first.** Pre-upgrade migrations include one-way `crud` schema updates (and direct upgrades from `<= 0.16.5` also cross `0.16.6`'s one-way `crud` column drops), so downgrading back to `<= 0.16.6` requires restoring the `crud` DB backup.
2. **Migrate removed `0.15.x` / `0.16.x` values keys & avoid `--reuse-values`:**
   - `0.17.0` enforces a strict `values.schema.json` (`additionalProperties: false` on chart-owned blocks) and fails fast with exact replacement paths if removed legacy keys remain. Upgrade with `--reset-values` (or `--reset-then-reuse-values`), passing your values files explicitly:
     - `ingress.hostnames` / `gateway.hostnames` → `public.{hostname,aliases,intake}` (`public.tls` sets the external URL scheme while `ingress.tls` / `gateway.tls` remain optional overrides when TLS terminates upstream; `intakeOauth.resourceUrl` → `public.intakeOauthResourceUrl`).
     - `postgresDsn` / `postgresFFDsn` / `postgresSessionDsn` / `postgresFFSessionDsn` / `postgresSecret` → `postgres.{dsn,ffDsn,sessionDsn,ffSessionDsn,existingSecret}`.
     - `redisDsn` / `tokenRedis` / `usageRedis` / `redisSecret` / `logfire-redis` → `redis.{dsn,token,usage,existingSecret,bundled}`.
     - `existingSecret.*` → `secrets.existingSecret.*` (`enabled: true` is optional once `name` is set; set `secrets.shareExistingSecret: true` to reuse one Secret across `postgres`, `redis`, and `aiGateway`).
     - `adminEmail` / `adminApiKeys` → `admin.{email,apiKeys}`; `admin.existingSecret` / `adminSecret` → removed (bootstrap password/TOTP Secrets are retired in favor of `admin.breakGlassToken`, `admin.groups`, and normal SSO/signup).
     - `allowOrganizationCreation` / `groupOrganizationMapping` / `logfire-dex.config.enablePasswordDB` → `auth.{allowOrganizationCreation,groupOrganizationMapping,passwordLogin}` (SSO connectors can also be configured under `auth.connectors`).
     - `logfire-ai-gateway.{enabled,proxyTimeout}` / `aiGatewayOauth` / `existingGatewaySecret` → `aiGateway.*` (workload overrides stay under `logfire-ai-gateway.*`); `logfire-remote-mcp.enabled` → `mcp.enabled`; `otel*` → `telemetry.*`; `fusionfire*` → `fusionfire.*`; `smtp.{use_tls,validate_certs}` → `smtp.{useTls,validateCerts}`.
     - `hooksAnnotations` / `hooks.annotations` → `migrations.annotations`.
     - `dev.deployPostgres` / `devPostgres.*` → `dev.postgres.*`; `dev.deployRustfs` / `rustfs.*` → `dev.rustfs.*`; `dev.deployMaildev` / `maildev.*` / `ingress.maildevHostname` → `dev.maildev.*`; `dev.deployCertManager` → `dev.certManager.enabled`.
     - `variablesApiKey` / `frontendApplicationToken` → `frontend.{variablesApiKey,applicationToken}`; `keepAliveTimeout` → `haproxy.keepAliveTimeout`.
     - If `webPush.enabled: true`, set `webPush.subject` explicitly (no longer falls back to `admin.email`).
3. **Preserve `admin.email` on in-place upgrades:**
   - Fresh `0.17.0` installs default `admin.email` to `system@logfire.internal` so human SSO emails never collide with the bootstrap owner. When upgrading an **existing** `<= 0.16.x` database in place, keep your previous `admin.email` set explicitly in `values.yaml` (e.g. `admin.email: admin@yourcompany.com`) so `logfire-backend` continues matching the existing `logfire-meta` owner record.
4. **Automatic pre-upgrade database check (`logfire-upgrade-check`) & Argo CD sync waves:**
   - On external PostgreSQL (`dev.postgres.enabled: false`), `0.17.0` runs `Job/logfire-upgrade-check` (`migrations.upgradeCheck.enabled: true`, `hook-weight: "-5"` / Argo CD `PreSync` wave `-5`) **before** `logfire-backend-migrations` and `logfire-ff-migrations` (`hook-weight: "0"`). Do not override `image.tag` or `logfire-backend.image.tag` to a `<= v2026-12-16.02` (`<= f500c58a`) image while `migrations.upgradeCheck.enabled: true`, because older backend images predate `logfire_db.migrations.upgrade_check`.
   - The check is read-only and blocks only **database-intrinsic migration and data-integrity blockers** — with zero schema mutations and zero disruption to running pods — if `crud` and `ff` DSNs share or cross-wire databases, if either target is a read-only replica or below PostgreSQL 16, if `intarray` is installed on `crud`, if required extensions (`btree_gist` and `uuid-ossp` on `crud`; `btree_gist` and `intarray` on `ff`) are unavailable/unallowlisted or lack database `CREATE` privilege, if FusionFire `_sqlx_migrations` contains a failed row (`success = false`) or a leftover index from an incomplete concurrent-index migration, if non-empty `ff.files` rows below `20260928000002` lack backfilled `min_created_at`/`max_created_at` bounds, or if a prerequisite `post_deploy` backfill has not completed before its contract migration. Rolling-pod compatibility stops such as `0.15.4` are **not** blocked at the database layer so maintenance-window jumps remain possible.
   - `Job/logfire-backend-post-deploy-migrations-<hash>` now carries `argocd.argoproj.io/sync-wave: "5"` alongside `Prune=false` and `IgnoreExtraneous`, ordering background post-deploy migrations after wave-`0` application rollouts under Argo CD.

---

## External Secret keys added by version (`existingSecret`)

If you manage secrets externally (`existingSecret.enabled: true` / `secrets.existingSecret`), verify that every key required for your target version and enabled features exists before running `helm upgrade`:

| Key | Added in | Required when |
| --- | --- | --- |
| `logfire-jwt-secret`, `logfire-meta-write-token`, `logfire-meta-frontend-token`, `logfire-dex-client-secret`, `logfire-unsubscribe-secret` | `<= 0.12.4` | Always |
| `logfire-encryption-key` | `0.12.0` | Always (32-byte urlsafe base64 Fernet key) |
| `logfire-mcp-oauth-client-secret` | `0.13.0` | Every HTTPS or `localhost` install (**even when `mcp.enabled: false`**) |
| `logfire-web-push-vapid-key` | `0.14.0` | `webPush.enabled: true` (unless using `webPush.privateKey.valueFrom` in `0.16+`) |
| `logfire-slack-client-secret`, `logfire-slack-signing-secret` | `0.15.0` | `integrations.slack.clientId` set (unless using `valueFrom` in `0.16+`) |
| `logfire-fleet-transport-token` | `0.16.2` | `fleet.enabled: true` (≥ 32 chars; optional `logfire-fleet-transport-rotating-token` in `0.16.3+`) |

Companion external Secrets:
- `admin.existingSecret` (`adminSecret`, `<= 0.16.6`; removed in `0.17.0`): `logfire-admin-password`, `logfire-admin-totp-secret` (≥ 16 base32 chars in `0.16.6`), `logfire-admin-totp-recovery-codes`.
- `aiGateway.existingSecret` (`existingGatewaySecret`, `0.13.0+`): `key`, `internalSecret` (only when `aiGateway.enabled: true`).
- `postgres.existingSecret` (`postgresSecret`): `postgresDsn`, `postgresFFDsn` (plus optional `postgresSessionDsn`, `postgresFFSessionDsn` in `0.14.4+`).
- `redis.existingSecret` (`redisSecret`, `0.14.2+`): `sharedDsn`, `tailDsn`, `tokenDsn`, `usageDsn`.
