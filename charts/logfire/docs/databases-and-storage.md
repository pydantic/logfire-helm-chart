# Databases, Storage & Sizing

Back to [Chart README](../README.md) · [Networking & Istio](./networking.md) · [Security & Secrets](./security-and-secrets.md) · [Auth & Features](./features.md)

## PostgreSQL

Logfire requires PostgreSQL 16 or later, with three separate databases: `crud`, `ff`, and `dex`.
They may run on the same PostgreSQL instance, but they must be separate databases to avoid schema collisions.

Create the three databases before you install the chart.
The chart does not create them, and neither do the migration jobs or Dex.
These create tables inside a database that already exists, and they fail if the database is missing.
The user in each DSN must own its database, so that the migrations can create schemas, tables, and extensions.
You can use one user for all three databases, or a different user for each.
The bundled development PostgreSQL (`dev.deployPostgres: true`) creates the databases on first start, so this step applies only to external PostgreSQL.

The migrations create the `btree_gist` extension in the `crud` database, and the `btree_gist` and `intarray` extensions in the `ff` database.
Both are trusted extensions, so the database owner can create them without superuser.
Some managed services allow only the extensions on a list.
For example, Azure Database for PostgreSQL requires both extensions in the `azure.extensions` server parameter.
On such a service, allow both extensions before you install.

[values.prod.yaml](../values.prod.yaml) shows the connection values: `postgres.dsn`, `postgres.ffDsn`, and the Dex storage under `logfire-dex.config.storage`.

PostgreSQL stores metadata only. Telemetry data is in object storage.
Start with 2 vCPU and 16 GB of memory, and resize from the CPU and connection use that you see.

FusionFire migrations set autovacuum settings on the `ff` tables that change most often. Do not override them.

Connect each DSN directly to PostgreSQL, or through a connection pooler in transaction mode as [Connection poolers](#connection-poolers) describes.
The migration jobs, `logfire-ff-maintenance-scheduler`, and Dex then need a session-mode pool or a direct connection.
[Connection counts](#connection-counts) lists the default pool size and the variable for each workload.

### TLS and private CA certificates

To verify the server certificate of an external PostgreSQL instance signed by a private CA (for example, AWS RDS, Cloud SQL, or an internal PKI), include `sslmode=verify-full` or `sslmode=verify-ca` in your DSNs (which verify the server certificate across all workloads; setting `postgres.caBundle` also causes libpq and FusionFire workloads to verify under `sslmode=require`), set `logfire-dex.config.storage.config.ssl.mode` to match, and configure `postgres.caBundle` with one of `existingConfigMap`, `existingSecret`, or inline `pem`:

```yaml
postgres:
  caBundle:
    existingConfigMap:
      name: postgres-ca-bundle
      key: ca.crt
```

When `postgres.caBundle` is configured (and `dev.deployPostgres` is `false`), the chart:

* Mounts the CA bundle at `/etc/logfire/postgres-ca/ca.crt` and sets `PGSSLROOTCERT=/etc/logfire/postgres-ca/ca.crt` on every PostgreSQL-connecting workload, including the pre-upgrade and post-deploy migration Jobs and the `logfire-task-runner` startup wait container.
* Sets `storage.config.ssl.caFile: /etc/logfire/postgres-ca/ca.crt` in `logfire-dex` when `logfire-dex.config.storage.type` is `postgres` (unless you set `ssl.caFile` explicitly).
* Includes the bundle in `logfire-ai-gateway`'s `NODE_EXTRA_CA_CERTS` file, and points `IN_CLUSTER_CA_BUNDLE_PATH` at the combined bundle when `inClusterTls.enabled` is `true`.

Prefer `existingConfigMap` or `existingSecret` for GitOps deployments. When using inline `postgres.caBundle.pem`, the chart creates `<release>-postgres-ca` as a `pre-install,pre-upgrade` hook ConfigMap (weight `-10`) so migration hooks can mount it on a fresh install, and rolls long-running workloads automatically when the PEM changes. Because that ConfigMap is a Helm hook (matching the chart-managed PostgreSQL DSN Secret), it is not rolled back by `helm rollback` and remains in the namespace after `helm uninstall`.

### Post-deploy migrations

The `logfire-backend-migrations` hook applies the schema changes of a release, and the upgrade waits for it.
A release can mark a slow migration `post_deploy`, such as a concurrent index on a large table.
The hook skips it, and the `logfire-backend-post-deploy-migrations` Job runs it with the new version.
The upgrade, including `helm upgrade --wait`, does not wait for that Job.
`helm upgrade --wait-for-jobs` waits for it, up to `migrations.postDeploy.activeDeadlineSeconds`.
The application works without a `post_deploy` migration, so the upgrade is complete before the Job finishes.

The Job exits with success when a migration fails, so that a failure does not fail the upgrade.
The `logfire-backend-post-deploy-migrations-retry` CronJob runs the same Job every day at 03:17, in the time zone of the Kubernetes controller manager, which is usually UTC.
It retries a failed migration without an upgrade. The next upgrade also runs it again.
Each run connects to the `crud` database even when nothing is pending, so a connection problem shows in the Job logs before a migration needs it.

To see each result, query the `crud` database:

```sql
SELECT name, status, started_at, finished_at, error
FROM migrations.post_deploy_runs
ORDER BY started_at DESC;
```

The Job logs `Post-deploy migration <name> failed` when a migration fails.
An upgrade that changes the image creates a new Job.
The Job of the previous upgrade keeps its build running. The new Job then exits, and the next daily retry runs what is left.
`migrations.postDeploy` sets the deadline, how long Kubernetes keeps a finished Job, and the retry schedule.

## Connection poolers

`postgres.dsn` and `postgres.ffDsn` can point at a connection pooler in transaction mode.
Migrations and the FusionFire maintenance scheduler need session state, such as advisory locks and `SET`.
So for each pooled database, set a session DSN that points at a session-mode pool or directly at PostgreSQL:

```yaml
postgres:
  dsn: postgresql://USER:PASSWORD@pooler:6432/crud
  ffDsn: postgresql://USER:PASSWORD@pooler:6432/ff
  sessionDsn: postgresql://USER:PASSWORD@postgres.example.com:5432/crud
  ffSessionDsn: postgresql://USER:PASSWORD@postgres.example.com:5432/ff
```

`logfire-backend-migrations`, `logfire-backend-post-deploy-migrations`, and `logfire-worker` (for concurrent index rebuilds) use `postgres.sessionDsn`.
`logfire-ff-migrations` and the maintenance scheduler use `postgres.ffSessionDsn`.
Each one is optional and applies only to its own database.
With `postgres.existingSecret`, add the `postgresSessionDsn` and `postgresFFSessionDsn` keys to the Secret, and set `postgres.existingSecret.sessionDsn: true` and `postgres.existingSecret.ffSessionDsn: true` for the keys that it has.
Dex also needs a session-mode pool or a direct connection.

Do not point a session DSN at a transaction-mode pool.
The session state then stays on server connections that other clients get.
For example, the scheduler sets `statement_timeout` to `0` for an index rebuild.

The pooler must:

* Support protocol-level named prepared statements in transaction mode. For PgBouncer, set `max_prepared_statements` above `0`.
* Accept the `options` startup parameter.
* Set `statement_timeout`, `lock_timeout`, and `idle_in_transaction_session_timeout` for each server connection, for example with PgBouncer's `connect_query` or with `ALTER ROLE ... SET`.

The chart is tested with PgBouncer 1.22 and later. Other poolers are not tested.
Behind a transaction-mode pool, two concurrent installs or uninstalls of the same integration in one project can overlap and leave it half configured.

### Connection counts

Each pod opens up to its pool size. The pooler must accept the sum over all pods.

| Workload | Database | Variable | Default per pod |
|----------|----------|----------|-----------------|
| FusionFire workloads except `logfire-ff-ingest` | `ff` | `FF_PG_POOL_MAX_CONNECTIONS` | 32, 16–64 scaled by CPU on `logfire-ff-ingest-processor`, 8 on `logfire-ff-maintenance-scheduler`, and 4 on `logfire-ff-query-worker` |
| `logfire-ff-query-api`, `logfire-ff-query-worker`, and `logfire-ff-crud-api` | `crud` | `FF_EXTERNAL_TABLES_PG_MAX_CONNECTIONS` | 8 |
| Python services | `crud` | `CRUD_PG_POOL_MAX_CONNECTIONS` | 32 |
| `logfire-ai-gateway` | `crud` | None | 10 |

Set the variable in the workload's `env`:

```yaml
logfire-ff-ingest-processor:
  env:
    - name: FF_PG_POOL_MAX_CONNECTIONS
      value: "16"
```

## Object storage

Logfire stores telemetry data in object storage. Supported URI schemes are `s3://`, `gs://`, and `az://`.
Provider credentials can come from `objectStore.env`, mounted secrets, or the Kubernetes ServiceAccount that Logfire runs as.

To use a cloud identity, let the chart create the ServiceAccount and annotate it for your provider.
This example uses AWS IAM roles for service accounts:

```yaml
serviceAccount:
  create: true
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/logfire
```

The identity needs read and write access to the bucket.
On AWS, grant `s3:GetObject`, `s3:PutObject`, `s3:DeleteObject`, and `s3:ListBucket`.
On GCP, grant the `Storage Object Admin` role on the bucket.

Without a cloud identity, set the provider's standard credential variables in `objectStore.env`, such as `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`, and read them from a Secret.

For local evaluation, `dev.deployRustfs` deploys RustFS and fills in any missing `objectStore.uri`, `AWS_ENDPOINT`, and AWS credentials.
An `s3://` `objectStore.uri` also sets the bucket that RustFS creates.

### Bucket settings

Logfire deletes the objects it no longer needs.
Compaction deletes replaced files a few minutes after it writes larger ones, and retention deletes data older than each project's retention period.
Configure the bucket so that it does not keep or move these objects:

* Turn off object versioning.
* Turn off soft delete. Google Cloud Storage turns on a 7-day soft delete for new buckets, and Azure Storage can keep deleted blobs. Soft-deleted compaction files can become a large part of the storage bill.
* On Amazon S3 and Google Cloud Storage, add a lifecycle rule that aborts incomplete multipart uploads after 1 day. A worker that stops during an upload leaves billed parts that object listings do not show.
* Do not add lifecycle rules that delete objects or change their storage class by age. Such a rule removes files that the `ff` database still references, and queries over those files fail.

On Google Cloud Storage, you can turn on Autoclass to lower the cost of data that is read less often.

## Redis

The bundled Redis is for evaluation. For production, set `redis.bundled.enabled: false` and connect a managed Redis or Valkey:

* Use one endpoint: a standalone instance, or a primary with replicas behind one write endpoint. Logfire does not support cluster mode.
* Use Redis 7.2, the version that we test.
* Use a `redis://` or `rediss://` DSN with the password, or the ACL user and password, in it. For example, `rediss://USER:PASSWORD@redis.example.com:6379`.
* With `rediss://`, Logfire verifies the server certificate. If a private CA signs it, set `trustedCaBundle` as [Private CA certificates](./security-and-secrets.md#private-ca-certificates) describes.

For Memorystore for Valkey:

* Create the instance with `--mode=cluster-disabled`. The gcloud default is cluster mode, and you cannot change the mode after creation.
* Use Token Auth, not IAM. Put the token of the `default` user in the DSN as the password, for example `rediss://:TOKEN@10.0.0.5:6379`.
* With in-transit encryption, set `trustedCaBundle` to the CA of the instance. The server certificate names the endpoint IP addresses, so the DSN can use an IP address. Download the CA into `redis-ca.pem`:

  ```sh
  gcloud memorystore instances get-certificate-authority INSTANCE --location=REGION \
    --flatten='managedServerCa.caCerts[].certificates[]' \
    --format='value(managedServerCa.caCerts.certificates)' > redis-ca.pem
  ```

To keep the DSNs out of your values file, put them in a Secret with the `sharedDsn`, `tailDsn`, `tokenDsn`, and `usageDsn` keys.
All four keys can hold the same DSN:

```yaml
redis:
  bundled:
    enabled: false
  existingSecret:
    enabled: true
    name: logfire-redis-dsn
```

## Sizing

Start with a sizing preset instead of hand-sizing every workload:

```yaml
sizingPreset: standard
```

Use `standard` for general production deployments, `large` for higher throughput, `small` for lower traffic, and `tiny` for the smallest production footprint without high availability.
Presets set resources, autoscaling, PodDisruptionBudgets, and best-effort topology spreading.
Configure the [production prerequisites](../README.md#3b-production-starter) separately.

Each preset gives the query API these resources:

| Preset | CPU request | Memory request | Scratch | Replicas |
| --- | ---: | ---: | ---: | ---: |
| `tiny` | 1 | 3 GiB | 1 GiB | 1–6 |
| `small` | 2 | 6 GiB | 2 GiB | 2–8 |
| `standard` | 4 | 6 GiB | 6 GiB | 3–16 |
| `large` | 4 | 8 GiB | 6 GiB | 3–16 |

Without a preset or per-workload resources, the chart sets no Kubernetes CPU or memory requests or limits.
FusionFire uses the `tiny` resource baseline for internal execution limits.
Select a preset or explicit workload resources for constrained clusters.

Override individual workloads only after selecting a preset:

```yaml
sizingPreset: standard

logfire-worker:
  resources:
    cpu: "500m"
    memory: "1Gi"
    ephemeralStorage: "1Gi"
```

Nested `resources.requests` set requests without mandatory limits.
The flat resource shorthand sets both requests and limits.

### Resize bcache storage

bcache uses one PersistentVolumeClaim per pod.
A StatefulSet cannot change its volume claim templates.
So when `sizingPreset` changes, an installed bcache keeps its claim size, and bcache uses 80% of that size.

To grow the disk, follow the procedure that Kubernetes providers document for StatefulSet volumes, such as [GKE volume expansion](https://cloud.google.com/kubernetes-engine/docs/how-to/volume-expansion).
The bcache pods keep running and keep their cached data.

1. Check that the storage class of the `bcache-data-*` claims sets `allowVolumeExpansion: true`.
1. Grow each existing claim, for example `kubectl patch pvc bcache-data-logfire-ff-bcache-0 -p '{"spec":{"resources":{"requests":{"storage":"64Gi"}}}}'`.
1. Run `kubectl delete statefulset logfire-ff-bcache --cascade=orphan`. This removes only the StatefulSet object. The pods and their claims keep running.
1. Set `logfire-ff-bcache.disk.storage` to the new size and upgrade. The new StatefulSet adopts the running pods. It then rolls them, so that bcache uses the larger disk.

A claim cannot shrink, so keep the installed size rather than move to a smaller disk.
An upgrade that sets a size different from the installed claims fails and points to these steps.

The chart reads the installed StatefulSet with `lookup`.
`helm template` and other renders without cluster access cannot read it, so they render the preset size.
