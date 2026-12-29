# Upgrading Self-Hosted Logfire

This guide covers supported upgrade paths, required intermediate stops, rollback boundaries, and external Secret additions across chart series `0.12.x` through `0.16.8`.

Always **back up the `crud` and `ff` PostgreSQL databases** before crossing a non-rollbackable boundary or jumping across minor versions.

## Recommended upgrade ladder

Follow these stops in order starting from your current chart version. **Bold** stops are mandatory database/storage gates; other stops are strongly recommended checkpoints that isolate large runtime changes or give you a safe rollback point before a one-way migration.

```text
0.12.x ─► 0.13.47 (REQUIRED) ─► 0.14.5 ─► 0.15.4 (REQUIRED) ─► 0.16.7
```

- **From `0.12.x` or `< 0.13.47`:** upgrade to **`0.13.47`**, wait for the `ff.files` backfill and spool drain gates to finish, then continue.
- **From `0.13.47`:** upgrade to `0.14.5` (you can skip `0.14.0`–`0.14.4`).
- **From `0.14.x` (`0.14.0`–`0.14.3`):** stopping at `0.14.5` first is recommended (especially with Istio or clusters without `MaxUnavailableStatefulSet`); `0.14.3+` can also go straight to **`0.15.4`**.
- **From `0.14.5` or `<= 0.15.3`:** you **must** upgrade to **`0.15.4`** before any `0.16.x` release.
- **From `0.15.4` or `0.16.0`–`0.16.5`:** back up `crud` Postgres and upgrade directly to `0.16.7` (if you are on `0.15.4` and want a reversible `0.16.x` checkpoint before crossing the `0.16.6+` one-way `crud` boundary, you can optionally stop at `0.16.5` first).
- **From `0.16.6`:** upgrade directly to `0.16.7` (same platform release `f500c58a`, zero DB migrations, reversible back to `0.16.6`).
- **To `0.16.8` (release candidate):** back up `crud` Postgres and upgrade directly from `0.15.4` or any `0.16.x`. See [Hop 5](#hop-5-0166--0167--0168-release-candidate).

## Compatibility & rollback matrix

| Chart version | Platform release (`appVersion`) | Direct upgrade from | Required stop? | `helm rollback` supported? | Summary of upgrade gate / breaking change |
| --- | --- | --- | --- | --- | --- |
| **`0.16.8`** (release candidate) | `v2026-12-29.01` (`1c878617`) | `0.15.4`, `0.16.x` | — | **Yes to `0.16.6`–`0.16.7`**, with [an exception](#roll-back-from-0168) if you use the AI Gateway End users tab (**No** to `<= 0.16.5`; restore `crud` DB backup) | Pre-upgrade migrations store AI Gateway end-user budgets under the end-user ID instead of a hash. All SQL queries run in UTC. Lowers query API memory and worker scratch space on `tiny`, `small`, and `standard`. |
| **`0.16.7`** | `v2026-12-16.02` (`f500c58a`) | `0.15.4`, `0.16.x` | — | **Yes to `0.16.6`** (**No** to `<= 0.16.5`; restore `crud` DB backup) | Chart-only release on the same platform release as `0.16.6` (no new DB migrations). Right-sizes `tiny`/`small`/`standard` presets, adds HPA `scaleUp` stabilization across production presets and soft host spreading on `tiny`, optimizes HAProxy (`haproxy:3.4.9`, `1:1000` `2xx`/`3xx` access-log sampling) & nginx ingress, provisions a `1Gi` ephemeral scratch PVC on `logfire-ff-crud-api` under production presets, and adds opt-in external PostgreSQL private CA (`postgres.caBundle`) and 3-port HAProxy listener isolation (`haproxy.listeners`). |
| **`0.16.6`** | `v2026-12-16.02` (`f500c58a`) | `0.15.4`, `0.16.x` | — | **No** to `<= 0.16.5` (restore `crud` DB backup) | Pre-upgrade migrations drop `crud` columns/plan values read by `<= 0.16.5` (~1–3m quiet window on multi-replica clusters); `logfire-admin-totp-secret` must be ≥ 16 base32 chars; frontend requires matching image (`render-app-config.sh`). Includes `0.16` domain values API (`0.15` keys still work), distroless Python images, tightened HAProxy edge rules, and HAProxy/Dex ConfigMaps. |
| **`0.16.5`** | `v2026-11-27.03` (`ccb9c5cf`) | `0.15.4`, `0.16.x` | Optional | Yes (to `0.15.4` or `0.16.x`) | Optional last reversible `0.16.x` checkpoint before `0.16.6`. |
| **`0.15.4`** | `v2026-11-20.01` (`9f15587a`) | `0.14.3+`, `0.15.x` | **Yes** (from `<= 0.15.3`) | **No** to `<= 0.14.x`; `helm rollback` only to `0.15.3` | Retires `python-prod` (moves to per-service Python images + `logfire-alert-runner-prod`); removes `serviceAccountName`, `ingress.hostname`, `rateLimits`, `istio.disableSidecarOnKnownWorkloads`; adds post-deploy migration Job. Required before `0.16.x` drops a FusionFire column read by `<= 0.15.3`. |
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

### Hop 4: `0.15.4` (or `0.16.x`) → `0.16.6` / `0.16.7` (One-way `crud` DB boundary from `<= 0.16.5`)

*(If you are on `0.15.4` and want a reversible `0.16.x` checkpoint first, you can optionally stop at `0.16.5` — which still rolls back to `0.15.4`, never `<= 0.15.3` — before continuing to `0.16.7`. Upgrading from `0.16.6` to `0.16.7` requires no DB migrations and supports direct `helm rollback` to `0.16.6`.)*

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
6. **Images:** Mirror `f500c58a` images (and `haproxy:3.4.9` for `0.16.7`, pinned from floating `3.4`). Do not pin an older `logfire-frontend-service` image tag (container startup now runs `sh /docker-entrypoint.d/render-app-config.sh`).
7. **Storage, logging, & rollout notes (`0.16.7`):**
   - **Scratch PVC (`logfire-ff-crud-api`):** `tiny`, `small`, `standard`, and `large` provision a `1Gi` generic ephemeral PVC per `logfire-ff-crud-api` pod using `defaultStorageClassName` (or the cluster default `StorageClass`). Set `logfire-ff-crud-api.scratchVolume: null` to keep `emptyDir`.
   - **HAProxy access-log sampling:** `2xx`/`3xx` access logs now default to `1:1000` sampling (`4xx`/`5xx` and connection errors stay unsampled). Set `haproxy.accessLogSampling: ""` if you require unsampled `2xx`/`3xx` access logs.
   - **Graceful worker drain & `large` Postgres pool:** Production presets set `terminationGracePeriodSeconds: 600` on `logfire-ff-maintenance-worker` (`300` on `logfire-ff-compaction-worker`); pass `--timeout 10m` (or higher) to `helm upgrade --wait` on `0.16.7+` so active maintenance drains do not hit Helm's 5-minute default timeout. On `large`, `logfire-ff-ingest-processor` raises `FF_PG_POOL_MAX_CONNECTIONS` from `32` to `64` per pod.

### Hop 5: `0.16.6` / `0.16.7` → `0.16.8` (Release candidate)

1. **Back up the `crud` PostgreSQL database first.**
2. **Images:** Mirror the `1c878617` images. The image names are the same as in `0.16.7`.
3. **SQL that depends on a local time zone:** every query now runs in UTC, including the SQL of scheduled reports. Use `AT TIME ZONE` in the SQL where you need local days or hours.
4. **AI Gateway spending policies:** while backend pods roll, spending policy pages can return HTTP 500. If you limit spend per end user, some AI Gateway requests can also return HTTP 503 in that window.
5. **Migration lock:** a migration briefly locks two AI Gateway tables before the new pods start. If the `logfire-backend-migrations` Job fails with a lock timeout, run the upgrade again.
6. **Query memory on `tiny`, `small`, and `standard`:** the query API requests 25% less memory, and the memory limit of a single query drops with it (`tiny` from 2 GB to 1.5 GB, `small` and `standard` from 4 GB to 3 GB). To keep the old limit, set `logfire-ff-query-api.resources.requests.memory` to `4Gi` on `tiny`, or `8Gi` on `small` and `standard`.
7. **Older end-user budget rules:** if you set `aiGateway.endUserBudgetsEnabled` to `true` and turned on **Enforce end-user budgets** for an API key, you can no longer add or edit those rules in the app. Rules you already have stay in force while the value is `true`. To replace them, see [AI Gateway](./features.md#ai-gateway).

#### Roll back from `0.16.8`

`helm rollback` to `0.16.6` or `0.16.7` needs no extra step unless you use the **AI Gateway End users tab**, an Experimental feature that `0.16.7` calls **AI Gateway budgets for each app user**. Earlier versions cannot read the custom limits that `0.16.8` stores for an end user.

- **Before you roll back:** in **AI Gateway → End users**, remove the custom limits. Also delete the budgets that cover only selected API keys, because earlier versions apply them to every credential.
- **If you already rolled back with custom limits in place:** AI Gateway requests that the budget covers return HTTP 503. Upgrade to `0.16.8` again. The gateway recovers, and your limits and spend are kept. An API key that was in use before the rollback can keep working for a while, because the gateway remembers it. It then fails at the next change to your AI Gateway settings, so do not take a working key as proof that the rollback is safe.
- **Until you upgrade again:** the spend pages of these budgets, and the spend of one member or API key in any policy, return HTTP 500.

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
- `admin.existingSecret` (`adminSecret`): `logfire-admin-password`, `logfire-admin-totp-secret` (≥ 16 base32 chars in `0.16.6+`), `logfire-admin-totp-recovery-codes`.
- `aiGateway.existingSecret` (`existingGatewaySecret`, `0.13.0+`): `key`, `internalSecret` (only when `aiGateway.enabled: true`).
- `postgres.existingSecret` (`postgresSecret`): `postgresDsn`, `postgresFFDsn` (plus optional `postgresSessionDsn`, `postgresFFSessionDsn` in `0.14.4+`).
- `redis.existingSecret` (`redisSecret`, `0.14.2+`): `sharedDsn`, `tailDsn`, `tokenDsn`, `usageDsn`.
