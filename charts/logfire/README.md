# logfire

![Version: 0.16.3-rc.2](https://img.shields.io/badge/Version-0.16.3--rc.2-informational?style=flat-square) ![AppVersion: ccb9c5cf](https://img.shields.io/badge/AppVersion-ccb9c5cf-informational?style=flat-square)

Helm chart for self-hosted Pydantic Logfire

**Self-hosted Logfire is an Enterprise offering that requires a contract and payment.** Contact [sales@pydantic.dev](mailto:sales@pydantic.dev) to discuss a contract and pricing.
The chart source in this repository uses the MIT License, but the Logfire container images are private and need commercial access.

## Install paths

This README is the reference for each chart version: the install flow, the requirements of external services, and the values.
The [self-hosted docs](https://pydantic.dev/docs/logfire/deploy/self-hosted-deployment/overview/) explain how to plan an install, and give procedures such as bucket and database migrations.

The chart needs Kubernetes 1.23 or later and Helm 3 or Helm 4. CI tests it with Helm 4.2.0.
On Kubernetes 1.30 or later, the shutdown delay hooks use the native `sleep` action. On older clusters, the Fusionfire ingest, ingest processor, query API and CRUD API pods run `container-probe sleep` from their image instead. The other services get no shutdown delay hook there, so a rollout can briefly send requests to one of their pods that is stopping.
Gateway API routing also needs the Gateway API v1 CRDs in the cluster.

Choose one path:

* **Local evaluation**: use `values.dev.yaml`. It deploys development-grade PostgreSQL, RustFS, and MailDev in the cluster.
* **Production**: start from [values.prod.yaml](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/values.prod.yaml), replace the placeholders for your external services and routing, and adjust the sizing preset if needed.

> **Warning**: `values.dev.yaml` is only for local evaluation and testing. Do not use it for production deployments.

## Install the chart

### 1. Add the Helm repository

```sh
helm repo add pydantic https://charts.pydantic.dev/
helm repo update
```

### 2. Create the image pull secret

Logfire images are private. Contact [sales@pydantic.dev](mailto:sales@pydantic.dev) to get the `key.json` file for your image pull credentials.

Create the namespace before creating the secret:

```sh
kubectl create namespace logfire
kubectl -n logfire create secret docker-registry logfire-image-key \
  --docker-server=us-docker.pkg.dev \
  --docker-username=_json_key \
  --docker-password="$(cat key.json)" \
  --docker-email=YOUR-EMAIL@example.com
```

Reference the secret from your values file:

```yaml
imagePullSecrets:
  - logfire-image-key
```

If you mirror Logfire images into your own registry, keep the chart version and mirrored image tags aligned.
By default, workload images use the chart `appVersion` tag unless you explicitly override tags in values.

### 3a. Local evaluation

From the chart repository package:

```sh
helm pull pydantic/logfire --untar
helm upgrade --install logfire ./logfire \
  -f ./logfire/values.dev.yaml \
  --namespace logfire
```

Or from this source repository:

```sh
helm dependency build charts/logfire
helm upgrade --install logfire charts/logfire \
  -f charts/logfire/values.dev.yaml \
  --namespace logfire
```

Then port-forward Logfire and MailDev in separate terminals:

```sh
kubectl -n logfire port-forward svc/logfire-service 8080:8080
kubectl -n logfire port-forward svc/logfire-maildev 1080:1080
```

Open Logfire at `http://localhost:8080` and MailDev at `http://localhost:1080`.
MailDev is available for testing local email flows.
Use the first-access step below to log in to the meta project.

### 3b. Production starter

Start from [values.prod.yaml](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/values.prod.yaml), a minimal production overlay, and replace its placeholder hostnames, credentials, and provider-specific settings.
The starter uses Gateway API. The chart also supports Ingress.

> **Important**: `values.prod.yaml` turns off password sign-in, so nobody can sign in after the first access step until you add a Dex connector or set `auth.passwordLogin: true`.
> See [Authentication](#authentication) before you install.

Before installing in production, confirm that you have:

* Image pull credentials configured through `imagePullSecrets`.
* Public hostname and TLS values set through `public.hostname` and `public.tls`, even if you expose the Service outside `ingress.*` or `gateway.*`.
* External PostgreSQL 16 or later, with the `crud`, `ff`, and `dex` databases created before you install. See [PostgreSQL](#postgresql).
* Object storage using `s3://`, `gs://`, or `az://`.
* A managed Redis endpoint configured through `redis.dsn`, or through `redis.existingSecret.name` when the DSNs live in an externally managed Secret.
* A Dex connector for your identity provider, or password login with `smtp.*` configured.
* HorizontalPodAutoscaler metrics available in the cluster when using a sizing preset.
* StorageClass behavior chosen for chart-managed PVCs: use the cluster default, or set `defaultStorageClassName` in [values.prod.yaml](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/values.prod.yaml).

Install with your production values file:

```sh
helm upgrade --install logfire pydantic/logfire \
  -f values.prod.yaml \
  --namespace logfire
```

### 4. First access

On first install, the chart creates the `logfire-meta` organization and stores a frontend access token in a Kubernetes Secret:

```sh
kubectl -n logfire get secret logfire-meta-frontend-token \
  -o "jsonpath={.data.logfire-meta-frontend-token}" | base64 -d
```

Open the meta project with your hostname and token:

```text
https://logfire.example.com/logfire-meta/logfire-meta#token=LOGFIRE_META_FRONTEND_TOKEN
```

For local evaluation with the port-forward above, use `http://localhost:8080/logfire-meta/logfire-meta#token=LOGFIRE_META_FRONTEND_TOKEN`.

After you have access, create an invite link from **Settings** > **Invite** and assign the **Admin** organization role.
The invited administrator signs in with the method you chose: a Dex connector, or email and password.
If you use a connector, make sure that it works and that its redirect URI matches your hostname before you send the invite.

## Configuration notes

### Hostnames and exposure

Configure public addressing under `public` — one canonical hostname, optional UI aliases, optional ingest-only hostnames, and the public URL scheme (`public.tls`). The chart uses `public` for app URLs, OAuth, Dex, CORS, CSP, HAProxy, and whichever exposure mechanism is enabled (`ingress`, `gateway`, or an external proxy/tunnel when both are disabled).

For Gateway API (with `ingress.enabled: false`):

```yaml
public:
  hostname: logfire.example.com
  tls: true

ingress:
  enabled: false

gateway:
  enabled: true
  gatewayClassName: nginx
```

For an Ingress:

```yaml
public:
  hostname: logfire.example.com
  tls: true

ingress:
  enabled: true
  ingressClassName: nginx
```

If you expose `logfire-service` with infrastructure outside this chart (for example a Cloudflare Tunnel or external load balancer), disable both `ingress` and `gateway` and set `public`:

```yaml
public:
  hostname: logfire.example.com
  tls: true

ingress:
  enabled: false

gateway:
  enabled: false
```

If TLS terminates upstream of an HTTP Ingress or Gateway, set `public.tls: true` and `ingress.tls: false` (or `gateway.tls: false`). Existing installs using `ingress.hostnames` / `ingress.tls` or `gateway.hostnames` / `gateway.tls` continue to upgrade unchanged while `public.hostname` and `public.tls` are left unset.

#### Gateway listeners and `sectionName`

The chart creates a Gateway by default. To attach the HTTPRoute to an existing Gateway instead, set `gateway.create: false`.

The Gateway that the chart creates has one listener per hostname (UI hostnames first, then `public.intake`, then `maildev.hostname`), named `<name>`, `<name>-1`, `<name>-2`, and so on, so that cert-manager can issue a certificate for each hostname. The name is `https` with TLS and `http` without, or each `gateway.listeners[].name`. With `dev.deployMaildev` and `maildev.hostname` (or legacy `gateway.maildevHostname`), the Gateway also gets a listener for the MailDev hostname unless a UI hostname is the same, and the MailDev HTTPRoute attaches to it.

Leave `gateway.sectionName` empty to attach the HTTPRoute to the whole Gateway. Set it to `<name>` to attach each route to the listeners of its own hostnames, or to the name of one listener (such as `<name>-1`, when `public.intake` is empty) to attach to that listener only. Any other name fails the render. For an existing Gateway (`gateway.create: false`), `gateway.sectionName` is used as given.

#### Aliases, CORS, redirects, and `X-Forwarded-Host`

List additional UI hostnames under `public.aliases`. The UI calls the host it was opened on (`window.location.host`), so aliases work same-origin across domains. Sign-in with an identity provider, emails, OAuth issuer URLs, MCP OAuth, CLI OAuth, and passkeys always use the canonical `public.hostname`.

Every listed UI hostname (`public.hostname` and `public.aliases`) is an allowed CORS origin. `logfire-service` grants CORS only to an exact `<scheme>://<hostname>` match, adds `Vary: Origin`, and answers preflights with `Access-Control-Allow-Credentials: true` and the methods and headers the UI sends cross-origin. Origins with another port or a look-alike suffix (such as `https://logfire.example.com.evil.example`) are never granted CORS.

When an internal service responds with a redirect pointing at its own in-cluster DNS name, `logfire-service` rewrites `Location` to its relative path and query so the browser stays on the public host (skipping paths starting with `//`, `/\`, or a control character).

`logfire-service` always derives `X-Forwarded-Host` from the `Host` header it received, discarding any client-supplied value.

#### Ingest-only hostnames (`public.intake`)

To receive telemetry on a hostname that serves no UI, list it in `public.intake`:

```yaml
public:
  hostname: logfire.example.com
  intake:
    - ingest.example.com
  tls: true
```

An ingest-only hostname gets its own `HTTPRoute` (or Ingress rules) for the OTLP paths, the intake OAuth metadata (`/.well-known/oauth-protected-resource/v1`), `/v1/info`, and `/health`. Every other path — including `/`, `/ui-api`, `/auth-api`, `/mcp`, and the public API (`/v1/variables/...`) — answers `404`. `logfire-service` enforces the same 404 guard on `Host` (ignoring case, trailing dot, and port) so differences in ingress path matching cannot expose UI routes.

- Ingest-only hostnames are allowed in the browser's `connect-src` CSP, and are excluded from CORS origins, Dex redirect URIs, and nginx `server_name`.
- The first entry is the default intake OAuth resource (`https://<first>/v1`, unless `intakeOauth.resourceUrl` is set) and the browser telemetry (`rumExport`) target, so browsers must be able to reach it.
- On an Ingress, `/.well-known/oauth-protected-resource/v1` uses `pathType: ImplementationSpecific` to stay compatible with ingress-nginx versions that reject a dot in `Exact` paths ([kubernetes/ingress-nginx#13798](https://github.com/kubernetes/ingress-nginx/pull/13798)); all other intake paths use `Exact`.
- With `dev.deployMaildev` and `public.intake`, the MailDev route renders only when `maildev.hostname` (or legacy `ingress.maildevHostname` / `gateway.maildevHostname`) is set to its own hostname.
- Render fails if an entry is not a bare lowercase DNS name, repeats an earlier entry, overlaps with a UI hostname, or exceeds 16 entries on a Gateway.

#### Strict host enforcement (`public.strictHost`)

Set `public.strictHost: true` to make `logfire-service` answer `421 Misdirected Request` for UI paths (`/`, `/ui-api`, `/auth-api`, plus encoded or dot-segment equivalents and their CORS preflights) unless `Host` matches a listed UI hostname (case-insensitive) or an internal caller (`logfire-service`, an IP address, `localhost`, or empty `Host`).

Non-UI backends (OTLP, `/v2/query`, `/mcp`, `/proxy`, `/integrations`, `/health`, and backend `/.well-known` documents) continue to answer on any host. Wildcard UI hostnames cannot match a literal `Host` header, so render fails if `public.strictHost: true` is combined with a wildcard hostname.

Logfire Live View needs WebSockets, so every proxy in front of `logfire-service` must keep the WebSocket upgrade and the `Sec-WebSocket-Protocol` header.
A successful handshake returns `101 Switching Protocols`.
Some controllers need extra configuration. For example, the [F5 NGINX Ingress Controller](https://docs.nginx.com/nginx-ingress-controller/configuration/ingress-resources/advanced-configuration-with-annotations/) needs this annotation:

```yaml
ingress:
  annotations:
    nginx.org/websocket-services: logfire-service
```

### PostgreSQL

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

[values.prod.yaml](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/values.prod.yaml) shows the connection values: `postgres.dsn`, `postgres.ffDsn`, and the Dex storage under `logfire-dex.config.storage`.

PostgreSQL stores metadata only. Telemetry data is in object storage.
Start with 2 vCPU and 16 GB of memory, and resize from the CPU and connection use that you see.

FusionFire migrations set autovacuum settings on the `ff` tables that change most often. Do not override them.

Connect each DSN directly to PostgreSQL, or through a connection pooler in transaction mode as [Connection poolers](#connection-poolers) describes.
The migration jobs, `logfire-ff-maintenance-scheduler`, and Dex then need a session-mode pool or a direct connection.
[Connection counts](#connection-counts) lists the default pool size and the variable for each workload.

#### Post-deploy migrations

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

### Object storage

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

#### Bucket settings

Logfire deletes the objects it no longer needs.
Compaction deletes replaced files a few minutes after it writes larger ones, and retention deletes data older than each project's retention period.
Configure the bucket so that it does not keep or move these objects:

* Turn off object versioning.
* Turn off soft delete. Google Cloud Storage turns on a 7-day soft delete for new buckets, and Azure Storage can keep deleted blobs. Soft-deleted compaction files can become a large part of the storage bill.
* On Amazon S3 and Google Cloud Storage, add a lifecycle rule that aborts incomplete multipart uploads after 1 day. A worker that stops during an upload leaves billed parts that object listings do not show.
* Do not add lifecycle rules that delete objects or change their storage class by age. Such a rule removes files that the `ff` database still references, and queries over those files fail.

On Google Cloud Storage, you can turn on Autoclass to lower the cost of data that is read less often.

### Redis

The bundled Redis is for evaluation. For production, set `redis.bundled.enabled: false` and connect a managed Redis or Valkey:

* Use one endpoint: a standalone instance, or a primary with replicas behind one write endpoint. Logfire does not support cluster mode.
* Use Redis 7.2, the version that we test.
* Use a `redis://` or `rediss://` DSN with the password, or the ACL user and password, in it. For example, `rediss://USER:PASSWORD@redis.example.com:6379`.
* With `rediss://`, Logfire verifies the server certificate. If a private CA signs it, set `trustedCaBundle` as [Private CA certificates](#private-ca-certificates) describes.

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

### Authentication

Users sign in through Dex, either with an email and password or with an SSO provider that you configure as a Dex connector.

Password sign-in is on by default. `values.prod.yaml` turns it off with `auth.passwordLogin: false`.
`auth.passwordLogin` controls both the Logfire sign-in page and Dex's password database.
Dex does not start without at least one connector, so an install with password sign-in off needs a connector under `logfire-dex.config.connectors`.
`logfire-dex.config.enablePasswordDB: false` from earlier chart versions also turns password sign-in off.

The `auth` values hold the other sign-in settings:

```yaml
auth:
  passwordLogin: true
  passkeys: true
  sessionMaxLifetime: PT8H
  passwordlessEmailSignup: false
```

* `passkeys` lets users sign in with a fingerprint, face unlock, or security key.
* `sessionMaxLifetime` limits how long a browser session lasts, as an ISO 8601 duration.
  It applies to sessions created after you set it.
  Without SCIM, a group-mapping change reaches a user only at their next sign-in through the identity provider, so this limit also bounds that delay.
* `passwordlessEmailSignup` lets a person with a verified email address create an account without a password.
  It needs email delivery through `smtp.*` or `dev.deployMaildev`.

A variable of the same name in `logfire-backend.env`, such as `PASSKEYS_ENABLED`, takes precedence over the `auth` value.

To add an SSO provider:

1. Create an OAuth app in the provider with the redirect URI `<logfire_url>/auth-api/callback`, for example `https://logfire.example.com/auth-api/callback`.
2. Add a connector for the provider under `logfire-dex.config.connectors`.
   The chart sets the connector's `redirectURI` to the same URL unless you set it yourself.

The [SSO provider examples](https://pydantic.dev/docs/logfire/deploy/self-hosted-deployment/examples/#sso-provider-examples) show connectors for GitHub, Azure AD, and Okta.
The chart passes connector settings to Dex as written, so any provider in the Dex [connector overview](https://dexidp.io/docs/connectors/) works.

This GitHub connector reads its credentials from a Kubernetes Secret:

```yaml
logfire-dex:
  env:
    GITHUB_CLIENT_ID:
      valueFrom:
        secretKeyRef:
          name: my-github-secret
          key: client-id
    GITHUB_CLIENT_SECRET:
      valueFrom:
        secretKeyRef:
          name: my-github-secret
          key: client-secret
  config:
    connectors:
      - type: github
        id: github
        name: GitHub
        config:
          clientID: $GITHUB_CLIENT_ID
          clientSecret: $GITHUB_CLIENT_SECRET
          getUserInfo: true
```

Every service's `env` accepts this map or a Kubernetes `EnvVar` list.
Use the map when you split values across files: Helm merges maps but replaces lists, and `NAME: null` removes an entry that an earlier file set.
The chart renders map entries in name order, so a `$(NAME)` reference works only to a name that sorts earlier.

### Sizing

Start with a sizing preset instead of hand-sizing every workload:

```yaml
sizingPreset: standard
```

Use `standard` for general production deployments, `large` for higher throughput, `small` for lower traffic, and `tiny` for the smallest production footprint without high availability.
Presets set resources, autoscaling, PodDisruptionBudgets, and best-effort topology spreading.
Configure the [production prerequisites](#3b-production-starter) separately.

Each preset gives the query API these resources:

| Preset | CPU request | Memory request | Scratch | Replicas |
| --- | ---: | ---: | ---: | ---: |
| `tiny` | 1 | 4 GiB | 1 GiB | 1–6 |
| `small` | 2 | 8 GiB | 2 GiB | 1–8 |
| `standard` | 4 | 8 GiB | 6 GiB | 3–8 |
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

#### Resize bcache storage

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

## Advanced configuration

### Organization creation

Set `auth.allowOrganizationCreation: false` to turn off **Allow Organization Creation** for the instance.
An explicit value takes precedence over the setting in Platform Admin.
Omit the value or set it to `null` to use the saved setting again.

### Organization group mappings

Use `auth.groupOrganizationMapping` to grant Logfire organization and project roles to members of identity-provider groups.
Each `group_id` must match a group that your connector returns to Dex.
Depending on the connector and its settings, that value is a group name or a group ID.

```yaml
auth:
  groupOrganizationMapping:
    - group_id: engineering
      organization_roles:
        - organization_name: logfire-meta
          role: member
          project_roles:
            - project_name: logfire-meta
              role: write
```

Logfire applies these mappings when a user signs in.
Mappings can change or remove access in the listed organizations and projects.
Logfire leaves unlisted organizations, unlisted projects, and personal organization membership unchanged.
When groups grant different roles in the same scope, Logfire grants the most permissive role.

`auth.groupOrganizationMapping` overrides mappings that you manage with the public Group Mappings API.
The API then reports `api_mapping_status: overridden_by_environment` and rejects update requests with HTTP 409.

### Admin API keys

`admin.apiKeys` creates API keys in the `logfire-meta` organization at startup, for automation that runs before anyone signs in.
Each key reads its token from a Secret in the release namespace:

```bash
kubectl create secret generic logfire-automation -n <namespace> \
  --from-literal=token="$(openssl rand -hex 32)"
```

```yaml
admin:
  apiKeys:
    - name: automation
      scopes: ["instance:admin", "instance:scim"]
      secretName: logfire-automation
      secretKey: token
```

The token must be at least 32 random characters from letters, digits, `-`, and `_`, with no trailing newline.
The chart embeds it in JSON, so other characters break startup or change the token.
Give each key a new token, never a revoked key's.

The instance APIs use `instance:admin` for organizations and group mappings, `instance:scim` for SCIM, and `instance:billing` for the usage report.
`https://<your-hostname>/api/docs` lists every scope and the scope each endpoint needs.
Each key belongs to the `logfire-meta` project, so `project:*` scopes reach only that project.

The backend reads tokens only at startup, so restart it after you change the Secret.
It creates a key only when no key has that token, so a changed token or a removed entry leaves the old key valid until you revoke it in the UI.
Change or remove the entry before you revoke its key.

### AI

To turn on Logfire AI features, set a model and the provider's API key under `ai`.
This example reads the OpenAI key from a Kubernetes Secret:

```yaml
ai:
  model: provider:model-name
  openAi:
    apiKey:
      valueFrom:
        secretKeyRef:
          name: logfire-ai
          key: openai-api-key
```

### Alert runner

`logfire-alert-runner` evaluates alert runs and hands the alerts that fire to `logfire-task-runner` for delivery.
It is the only evaluator of alert runs, so the chart always deploys it, with its own `logfire-alert-runner-prod` image.
If the runner is not available, alert runs wait and alerts do not fire.
If you mirror images to a private registry, mirror this image before you upgrade.

Set `replicas`, `resources`, and `autoscaling` under `logfire-alert-runner` as for any workload.

Webhook, email, Opsgenie, and direct PagerDuty channels need no extra configuration.
Slack App channels need the OAuth credentials of your own Slack App, and are skipped without them:

```yaml
integrations:
  slack:
    clientId: <client id>
    clientSecret: <client secret>
    signingSecret: <signing secret>
```

`clientSecret` and `signingSecret` also accept a `valueFrom` that reads your own Secret, as shown in [External secrets and automatic reloads](#external-secrets-and-automatic-reloads).

### Fleet

Fleet manages OpenTelemetry Collectors, the Logfire SDKs, and the Kubernetes Operator from Logfire over [OpAMP](https://opentelemetry.io/docs/specs/opamp/).
It is off by default. To turn it on:

```yaml
fleet:
  enabled: true
```

This deploys two workloads, each with its own image:

| Workload | Image | Role |
| --- | --- | --- |
| `logfire-opamp` | `logfire-opamp` | Holds each agent's WebSocket on `/v1/opamp`. |
| `logfire-fleet-control` | `logfire-fleet-control-prod` | Stores agent state in the `crud` database for `logfire-opamp`. It has no public route. |

If you mirror images to a private registry, mirror both before you enable Fleet.
Fleet's tables are part of the `crud` schema that `logfire-backend-migrations` already creates, so enabling Fleet needs no extra migration.

`logfire-service` routes the `/v1/opamp` WebSocket to `logfire-opamp`.
Agents connect to `wss://<primary hostname>/v1/opamp`, or `ws://` when `public.tls` (or legacy `ingress.tls` / `gateway.tls`) is off.
The Fleet setup pages show this URL in their install commands.
If agents reach Logfire through another hostname, set `fleet.opampUrl`. Its path must be `/v1/opamp`.

Each agent keeps its WebSocket open and sends a heartbeat every 30 seconds by default.
A proxy in front of `logfire-service` must allow WebSocket upgrades on `/v1/opamp` and keep an idle connection open for longer than that.
The `logfire-opamp` server closes each socket within an hour, so the proxy doesn't need a longer limit than one hour.
For example, ingress-nginx closes an idle WebSocket after 60 seconds, which works with the default heartbeat.

`logfire-opamp` and `logfire-fleet-control` share a generated `logfire-fleet-transport-token` Secret.
With `existingSecret.enabled`, add a `logfire-fleet-transport-token` key of at least 32 characters to that Secret.
With `inClusterTls.enabled` and `inClusterTls.certs.mode=existingSecrets`, also create the `<prefix>-logfire-opamp-tls` and `<prefix>-logfire-fleet-control-tls` certificate Secrets.

Set `replicas`, `resources`, `autoscaling`, and scheduling under `logfire-opamp` and `logfire-fleet-control` as for any workload.
One `logfire-opamp` pod holds up to 10,000 agents.
When a pod stops, it closes its sockets over 30 seconds, and its agents reconnect to the other pods.
Run at least two `logfire-opamp` pods so agents have somewhere to reconnect during an upgrade.
The `small`, `standard`, and `large` sizing presets run two `logfire-opamp` pods and autoscale `logfire-fleet-control` from two; `tiny` runs one of each.
`logfire-opamp` has a fixed replica count rather than an autoscaler, because a scale-down closes the stopped pod's sockets.

### External secrets and automatic reloads

For Argo CD deployments, use the chart's existing-Secret options with an external secret controller.
Updating a Secret does not restart pods that read it through environment variables, so also run a reload controller such as [Reloader](https://github.com/stakater/Reloader).
The chart does not install one.

Credentials outside those Secrets accept a Kubernetes `valueFrom` in place of a plain value:
`smtp.username`, `smtp.password`, `ai.openAi.apiKey`, `ai.azureOpenAi.apiKey`, `integrations.slack.clientSecret`, `integrations.slack.signingSecret`, `webPush.privateKey`, `objectStore.sseCKeyB64`, each entry of `objectStore.env`, and each value of `telemetry.collector.exporter.headers` (see the end of this section).
A plain value still works and stays out of the pod specs: the chart stores `smtp.password`, the AI API keys, `objectStore.sseCKeyB64`, and each `objectStore.env` entry whose name contains `SECRET`, `PASSWORD`, `TOKEN`, `KEY`, `CREDENTIAL`, `SAS`, or `CONNECTION` in the Secret `logfire-inline-credentials`, and the workloads read them from it.
An `objectStore.env` value that contains `$(` stays a plain env value, so Kubernetes can expand it.
For example:

```yaml
integrations:
  slack:
    clientId: <client id>
    clientSecret:
      valueFrom:
        secretKeyRef:
          name: slack-app
          key: client-secret
    signingSecret:
      valueFrom:
        secretKeyRef:
          name: slack-app
          key: signing-secret
```

Dex reads `$VAR` references in `logfire-dex.config` from `logfire-dex.env`, which also accepts `valueFrom`.
The collector works the same way for `telemetry.collector.extraExporters`, `extraProcessors`, and `extraPipelines`, which the chart writes into a ConfigMap as given.
Write `${env:VAR}` there and set `VAR` in `logfire-otel-collector.env`:

```yaml
telemetry:
  collector:
    extraExporters:
      otlp_http/vendor:
        endpoint: https://otlp.example.com
        headers:
          api-key: ${env:VENDOR_API_KEY}
    extraPipelines:
      traces/vendor:
        receivers: [otlp]
        exporters: [otlp_http/vendor]
logfire-otel-collector:
  env:
    VENDOR_API_KEY:
      valueFrom:
        secretKeyRef:
          name: vendor-credentials
          key: api-key
```

The chart does not hash a Secret that a `valueFrom` reads, so a workload restarts after a change to that Secret only through the reload controller.
Put its annotation on every workload that reads the Secret.
The Slack and web push credentials are read by `logfire-backend`, `logfire-worker`, and `logfire-task-runner`, so set `annotations` on all three.

Add the reload controller's workload annotations to the Secret values.
The chart copies them only to workloads that consume that Secret, and omits its own Helm checksum annotations there:

```yaml
postgres:
  existingSecret:
    enabled: true
    name: logfire-postgres
    annotations:
      reloader.stakater.com/auto: "true"
```

`existingSecret`, `redis.existingSecret`, `admin.existingSecret`, and `aiGateway.existingSecret` accept the same `annotations`.

To keep a collector exporter header out of the values, give it a `valueFrom` that reads your own Secret.
The chart then passes the value to the collector as an environment variable:

```yaml
telemetry:
  collector:
    exporter:
      headers:
        Authorization:
          valueFrom:
            secretKeyRef:
              name: logfire-exporter-headers
              key: authorization
logfire-otel-collector:
  annotations:
    reloader.stakater.com/auto: "true"
```

### Connection poolers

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

`logfire-backend-migrations` and `logfire-backend-post-deploy-migrations` use `postgres.sessionDsn`.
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

#### Connection counts

Each pod opens up to its pool size. The pooler must accept the sum over all pods.

| Workload | Database | Variable | Default per pod |
|----------|----------|----------|-----------------|
| FusionFire workloads except `logfire-ff-ingest` | `ff` | `FF_PG_POOL_MAX_CONNECTIONS` | 32, and 4 on `logfire-ff-query-worker` |
| `logfire-ff-query-api`, `logfire-ff-query-worker`, and `logfire-ff-crud-api` | `crud` | `FF_EXTERNAL_TABLES_PG_MAX_CONNECTIONS` | 32 |
| Python services | `crud` | `CRUD_PG_POOL_MAX_CONNECTIONS` | 32 |
| `logfire-ai-gateway` | `crud` | None | 10 |

Set the variable in the workload's `env`:

```yaml
logfire-ff-ingest-processor:
  env:
    - name: FF_PG_POOL_MAX_CONNECTIONS
      value: "16"
```

### In-cluster HTTPS

`inClusterTls.enabled` switches supported service-to-service traffic to HTTPS with certificate verification.
It is independent of `ingress.tls` and `gateway.tls`.

Set exactly one of `inClusterTls.caBundle.existingConfigMap` or `inClusterTls.caBundle.existingSecret`.
The exception is `inClusterTls.certs.mode=certManager` with an empty `issuerRef.name`, where the chart creates the CA and the bundle is optional.

FusionFire readers dial the headless `logfire-ff-bcache-internal` service directly and verify that hostname.
So the bcache certificate must include the bare `logfire-ff-bcache-internal` DNS name, plus the `logfire-ff-bcache` names and their namespace and cluster-domain variants.
bcache loads its certificate at startup. After you rotate the Secret, restart `statefulset/logfire-ff-bcache`, or use a reload controller as [External secrets and automatic reloads](#external-secrets-and-automatic-reloads) describes.

For Kind or local development, `dev.deployCertManager` deploys cert-manager as a subchart.
From this repository, run `helm dependency build charts/logfire` first.

With bundled cert-manager on a fresh install, omit `--wait`, and omit `--atomic` on Helm 3 or `--rollback-on-failure` on Helm 4, because those flags also wait for readiness.
The chart creates its certificates in post-install hooks, which run after Helm waits for ordinary workloads.
Those workloads need the certificate Secrets to become ready, so the wait cannot finish.
Check workload readiness after the hooks finish.
If you need readiness waits or automatic rollback, install cert-manager separately and leave `dev.deployCertManager=false`.

### Private CA certificates

Logfire verifies the certificate of each TLS server it connects to, such as a `rediss://` Redis or an SMTP relay.
By default, it trusts only the system trust store of its images.
If a private CA signs the server certificate, put the CA certificate (PEM) in a ConfigMap or Secret and set `trustedCaBundle`.
For example, after you download a Memorystore CA into `redis-ca.pem` as [Redis](#redis) describes:

```sh
kubectl create configmap logfire-private-ca --from-file=ca.crt=redis-ca.pem -n logfire
```

```yaml
trustedCaBundle:
  existingConfigMap:
    name: logfire-private-ca
    key: ca.crt
```

An init container in each Logfire workload that connects to Redis or sends email joins the system trust store and your certificates into one file.
Python and FusionFire workloads read that file through `SSL_CERT_FILE`, and `logfire-ai-gateway` reads it through `NODE_EXTRA_CA_CERTS`.
Public endpoints, such as object storage and model providers, stay trusted.
The file can hold more than one CA, so one bundle can serve Redis and SMTP.
A bundle that cert-manager's trust-manager builds with `useDefaultCAs: true` also works as it is. The duplicate public CAs do no harm.

FusionFire and the AI gateway also check the host name, so the server certificate must name the host in the DSN.
The Python workloads verify certificates strictly, as RFC 5280 requires. For example, the CA certificate needs a key usage extension, and the server certificate needs an authority key identifier.
To check a CA that you made yourself, run `openssl verify -x509_strict -CAfile ca.crt server.crt`.
The pods read the certificates when they start. After you change them, restart the Logfire workloads.

`smtp.caBundle` still works and adds its CA to the same file in `logfire-task-runner` and `logfire-worker`.
Use `trustedCaBundle` for new installs.

### Restricted Pod Security

Containers default to a non-root identity, no privilege escalation, dropped capabilities, `RuntimeDefault` seccomp, and a read-only root with writable paths mounted.
Override `securityContext` or `<workload>.securityContext` when your cluster requires different settings.

The bundled Redis is the exception.
A `restricted` namespace rejects it unless you set `redis.bundled.securityContext`.
Setting it replaces the Redis pod, and FusionFire pods that start before the new Redis pod is ready restart until Redis is back.

### Istio service mesh

The base Logfire workloads can run with an Istio sidecar, under STRICT or PERMISSIVE mTLS, including split query mode (`logfire-ff-query-worker.enabled: true`).
CI installs the chart into Istio with STRICT mTLS and runs the integration suite.
The optional [Agent Sandboxes extension](agent-sandboxes.md#service-meshes) does not yet support injected sidecars.

Istio must inject native sidecars.
Istio 1.27 and later do this by default on Kubernetes 1.29 and later.
With classic sidecars, migration Jobs never complete, and init containers that reach PostgreSQL start before the sidecar.
If your mesh still uses classic sidecars, request native sidecars on Logfire pods:

```yaml
hooksAnnotations:
  sidecar.istio.io/nativeSidecar: "true"
logfire-backend:
  podAnnotations:
    sidecar.istio.io/nativeSidecar: "true"
# Repeat podAnnotations for every other Logfire workload.
```

`hooksAnnotations` reaches the migration Job pods.
Each workload's `podAnnotations` reaches its own pods.

In a namespace that enforces the `baseline` or `restricted` Pod Security level, install Istio with its CNI plugin.
The default `istio-init` container needs the `NET_ADMIN` capability, which those levels reject.
Every chart pod sets a pod-level `RuntimeDefault` seccomp profile, which the injected sidecar needs to pass the `restricted` level.
The bundled Redis keeps its pod template unchanged across upgrades, so set the profile for it yourself, along with the overrides in [Restricted Pod Security](#restricted-pod-security):

```yaml
redis:
  bundled:
    podSecurityContext:
      seccompProfile:
        type: RuntimeDefault
```

Istio requests 100m CPU and 128Mi memory per sidecar by default.
Plan node capacity for about 30 sidecars, or lower `values.global.proxy.resources.requests` in your Istio installation.

HAProxy sends each backend its in-cluster service name as the `Host` header and passes the public host in `X-Forwarded-Host`.
Write mesh routes and authorization policies for traffic behind HAProxy against the service names.

With `outboundTrafficPolicy.mode: REGISTRY_ONLY`, add a `ServiceEntry` for each external dependency: PostgreSQL, Redis, object storage, SMTP, and any OTLP export target.

Inside the mesh, use Istio mTLS instead of `inClusterTls`.

## Configure SDKs

Create a write token for your project as described in [Create write tokens](https://pydantic.dev/docs/logfire/manage/create-write-tokens/).
Then point the SDK at your hostname:

```python
import logfire

logfire.configure(
    token='<your_logfire_token>',
    advanced=logfire.AdvancedOptions(base_url="https://logfire.example.com")
)
logfire.info('Hello, {place}!', place='World')
```

For other languages, see the [Logfire documentation](https://pydantic.dev/docs/logfire/get-started/).

## Migrating from 0.15 to 0.16

Chart `0.16` consolidates top-level configuration into domain blocks. Existing `0.15` values continue to work throughout `0.16.x` (with deprecation warnings printed in `NOTES.txt`), and the deprecated keys will be removed in `0.17.0`. Setting both a deprecated key and its `0.16` replacement to conflicting non-default values fails at render time.

| Deprecated `0.15` key | Replacement in `0.16` |
| --- | --- |
| `ingress.hostnames`, `gateway.hostnames` | `public.hostname`, `public.aliases` |
| `ingress.tls` / `gateway.tls` (when setting public scheme) | `public.tls` |
| `ingress.maildevHostname`, `gateway.maildevHostname` | `maildev.hostname` |
| `postgresDsn`, `postgresFFDsn`, `postgresSessionDsn`, `postgresFFSessionDsn` | `postgres.dsn`, `postgres.ffDsn`, `postgres.sessionDsn`, `postgres.ffSessionDsn` |
| `postgresSecret` | `postgres.existingSecret` |
| `redisDsn`, `tokenRedis`, `usageRedis` | `redis.dsn`, `redis.token`, `redis.usage` |
| `redisSecret` | `redis.existingSecret` |
| `logfire-redis` | `redis.bundled` |
| `adminEmail`, `adminSecret`, `adminApiKeys` | `admin.email`, `admin.existingSecret`, `admin.apiKeys` |
| `allowOrganizationCreation`, `groupOrganizationMapping` | `auth.allowOrganizationCreation`, `auth.groupOrganizationMapping` |
| `logfire-ai-gateway.enabled`, `logfire-ai-gateway.proxyTimeout` | `aiGateway.enabled`, `aiGateway.proxyTimeout` |
| `aiGatewayOauth`, `existingGatewaySecret` | `aiGateway.oauth`, `aiGateway.existingSecret` |
| `logfire-remote-mcp.enabled` | `mcp.enabled` |
| `otelResourceAttributes`, `otelTraceSampleRatio`, `otel_collector` | `telemetry.resourceAttributes`, `telemetry.traceSampleRatio`, `telemetry.collector` |
| `fusionfireForceConsoleLogging`, `fusionfireMaterializedViews` | `fusionfire.forceConsoleLogging`, `fusionfire.materializedViews` |
| `smtp.use_tls`, `smtp.validate_certs` | `smtp.useTls`, `smtp.validateCerts` |

Per-workload Kubernetes overrides (`replicas`, `resources`, `autoscaling`, `pdb`, `env`, etc.) remain under each workload key (`logfire-ai-gateway`, `logfire-remote-mcp`, `logfire-otel-collector`, etc.).

## Troubleshooting and support

### Quick checks

* Check that the Logfire identity has the bucket permissions listed in [Object storage](#object-storage).
* If you set `defaultStorageClassName` or a per-workload `storageClassName`, check that the StorageClass exists:

  ```sh
  kubectl get storageclass
  ```

  If you omit the StorageClass, Kubernetes uses the cluster's default.
* Check that the image pull Secret exists in the release namespace and appears in `imagePullSecrets`.

### Additional resources

See the [self-hosted troubleshooting guide](https://pydantic.dev/docs/logfire/deploy/self-hosted-deployment/troubleshooting/) for common issues and internal logs.
For GitHub issues, include the chart version, Kubernetes version, relevant redacted values, and redacted error logs.
For enterprise support, contact [sales@pydantic.dev](mailto:sales@pydantic.dev).

## Optional dev dependencies

The cert-manager subchart deploys only when you set `dev.deployCertManager`.
The bundled dev Postgres deploys only when you set `dev.deployPostgres`. It is a chart-owned template, not a dependency.
Production installs use external PostgreSQL, and a separately installed cert-manager when in-cluster TLS uses cert-manager.

| Repository | Name | Version |
|------------|------|---------|
| oci://quay.io/jetstack/charts | cert-manager | v1.19.2 |

## Agent Sandboxes

This optional feature requires Kubernetes 1.25 or later with CRD CEL validation enabled.
Kubernetes 1.29 or later is recommended. The base chart's minimum version stays at 1.23.
See [Agent Sandboxes](agent-sandboxes.md) for prerequisites, configuration and verification.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| admin | object | `{"apiKeys":[],"email":"hello@example.dev","existingSecret":{"annotations":{},"enabled":false,"name":""}}` | Initial admin account, credentials Secret, and bootstrap API keys. |
| admin.apiKeys | list | `[]` | API keys that the backend creates in the `logfire-meta` organization at startup, for automation that runs before anyone signs in. Each key reads its token from a Secret in the release namespace. See [Admin API keys](#admin-api-keys) for scopes, token rules, and rotation. |
| admin.email | string | `"hello@example.dev"` | Starter admin email address |
| admin.existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | Existing Secret with the following keys:  - logfire-admin-password  - logfire-admin-totp-secret  - logfire-admin-totp-recovery-codes (string containing a JSON list) |
| admin.existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| admin.existingSecret.enabled | bool | `false` | Use an existing Secret (recommended for Argo CD users). |
| admin.existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| adminApiKeys | list | `[]` | @deprecated Use `admin.apiKeys` instead (will be removed in 0.17.0). |
| adminEmail | string | nil (falls back to `admin.email`) | @deprecated Use `admin.email` instead (will be removed in 0.17.0). |
| adminSecret | object | `{"annotations":{},"enabled":false,"name":""}` | @deprecated Use `admin.existingSecret` instead (will be removed in 0.17.0). |
| affinity | object | `{}` | Node/Pod affinity applied to all workloads |
| agentSandboxes | object | `{"allowedOrganizations":[],"broker":{"resources":{"limits":{"memory":"1Gi"},"requests":{"cpu":"250m","memory":"512Mi"}},"serviceAccountAnnotations":{}},"capacityOwnerId":"","control":{"resources":{"limits":{"memory":"1Gi"},"requests":{"cpu":"250m","memory":"512Mi"}}},"createWorkerNamespace":true,"enabled":false,"existingSecret":"","imageRepository":"us-docker.pkg.dev/pydantic-public-registries/agent-sandboxes/","images":{"admission":"logfire-monty-admission","control":"logfire-monty-control-prod","relay":"logfire-monty-relay","worker":"monty-worker"},"pressureEnabled":false,"profilesEnabled":true,"relay":{"maxSessions":256,"replicas":2,"resources":{"limits":{"memory":"1Gi"},"requests":{"cpu":"250m","memory":"256Mi"}}},"snapshotQuota":{"bytes":1073741824,"objects":1000,"retentionSeconds":604800},"snapshotUri":"","stores":{"postgresSecret":{"authKey":"authDsn","migrationKey":"migrationDsn","name":"","runtimeKey":"runtimeDsn"},"postgresTopology":"direct","redisSecret":{"key":"dsn","name":""},"restrictRuntimeRoles":true},"volumesEnabled":false,"workerManagedSessions":{"bankTarget":1,"enabled":false,"issuerSecret":{"key":"seed","name":""},"publicKey":""},"workerNamespace":"","workers":{"ceiling":8,"cpuLimitMillicores":1000,"cpuRequestMillicores":500,"dnsEgress":[{"ports":[{"port":53,"protocol":"UDP"},{"port":53,"protocol":"TCP"}],"to":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"kube-system"}},"podSelector":{"matchLabels":{"k8s-app":"kube-dns"}}}]}],"extraEgress":[],"memoryMiB":1024,"nodeSelector":{},"runtimeClassName":"","tolerations":[],"updateStrategy":"Recreate","warmReplicas":1}}` | Optional project-scoped Agent Sandboxes. Requires the upstream Agent Sandbox operator with v1beta1 core and extension CRDs, plus an isolated worker runtime. |
| agentSandboxes.allowedOrganizations | list | `[]` | Explicit organization UUIDs permitted to use sandboxes. |
| agentSandboxes.broker.serviceAccountAnnotations | object | `{}` | Optional cloud identity annotations. Only the broker receives storage credentials. |
| agentSandboxes.capacityOwnerId | string | `""` | Stable installation UUID shared by admission replicas. Required when enabled. Keep this value across restarts, upgrades and rollbacks. |
| agentSandboxes.createWorkerNamespace | bool | `true` | Create and retain the worker namespace. Disable when an administrator supplies it. |
| agentSandboxes.existingSecret | string | `""` | Existing Secret with management, controller, state, relay, snapshot, snapshot-admin, volume, volume-admin and telemetry keys. Empty creates a Secret. |
| agentSandboxes.imageRepository | string | `"us-docker.pkg.dev/pydantic-public-registries/agent-sandboxes/"` | Registry prefix for the Monty images, with a trailing slash. Override it to use a mirror. |
| agentSandboxes.images | object | `{"admission":"logfire-monty-admission","control":"logfire-monty-control-prod","relay":"logfire-monty-relay","worker":"monty-worker"}` | Repository names under imageRepository. Each uses the chart's platform image tag. |
| agentSandboxes.pressureEnabled | bool | `false` | Read worker resource metrics for pressure sensing. Requires a metrics.k8s.io provider. Enables the controller's namespaced PodMetrics RBAC. Session capacity limits remain active when disabled. |
| agentSandboxes.profilesEnabled | bool | `true` | Workbench and saved execution profiles. |
| agentSandboxes.snapshotUri | string | `""` | Snapshot prefix. Empty uses <objectStore.uri>/monty-snapshots. |
| agentSandboxes.stores | object | `{"postgresSecret":{"authKey":"authDsn","migrationKey":"migrationDsn","name":"","runtimeKey":"runtimeDsn"},"postgresTopology":"direct","redisSecret":{"key":"dsn","name":""},"restrictRuntimeRoles":true}` | Independent runtime stores. The PostgreSQL database must differ from the canonical database. |
| agentSandboxes.stores.restrictRuntimeRoles | bool | `true` | Grant the runtime and auth logins only the access they need, through the pre-created `NOLOGIN` roles `monty_runtime` and `monty_auth`. When false, no roles are needed, and the three DSN keys may hold the same schema-owning login. |
| agentSandboxes.volumesEnabled | bool | `false` | Opt-in file volumes. Requires profiles. |
| agentSandboxes.workerManagedSessions.bankTarget | int | `1` | Initial delegated bank target per project, between 1 and 128. |
| agentSandboxes.workerManagedSessions.enabled | bool | `false` | Reserve session capacity in batches and let each worker enforce its grant. Keep the signing key stable across upgrades. Requires the matching public key below. |
| agentSandboxes.workerManagedSessions.issuerSecret.key | string | `"seed"` | Secret key with a 32-byte Ed25519 signing seed encoded as 64 hexadecimal characters. |
| agentSandboxes.workerManagedSessions.issuerSecret.name | string | `""` | Pre-created Secret in the chart namespace. Only admission reads this key. |
| agentSandboxes.workerManagedSessions.publicKey | string | `""` | Matching 32-byte Ed25519 public key, encoded as 64 hexadecimal characters. Workers receive only this value. |
| agentSandboxes.workerNamespace | string | `""` | Worker namespace. Empty derives <release namespace>-sandboxes. |
| agentSandboxes.workers.dnsEgress | list | `[{"ports":[{"port":53,"protocol":"UDP"},{"port":53,"protocol":"TCP"}],"to":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"kube-system"}},"podSelector":{"matchLabels":{"k8s-app":"kube-dns"}}}]}]` | DNS NetworkPolicy egress rules. Replace for custom DNS namespaces, ports or node-local IPs. An empty list removes the DNS exception. Other worker egress stays restricted. |
| agentSandboxes.workers.extraEgress | list | `[]` | Additional worker egress rules for administrator-approved destinations. |
| agentSandboxes.workers.runtimeClassName | string | `""` | Installed RuntimeClass for untrusted code, such as gvisor or kata. |
| agentSandboxes.workers.updateStrategy | string | `"Recreate"` | Recreate replaces unclaimed spares only. Claimed workers need an explicit drain. |
| ai.azureOpenAi.apiKey | string | `nil` | Azure OpenAI API key. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.azureOpenAi.apiVersion | string | `nil` | Azure OpenAI API version |
| ai.azureOpenAi.endpoint | string | `nil` | Azure OpenAI endpoint |
| ai.chatModel | string | `nil` | AI provider+model string for chat-oriented workloads. Falls back to `ai.model` in the application when unset. |
| ai.llmJudgeModel | string | `nil` | AI provider+model string for LLM-as-a-judge evaluation workloads. Falls back to `ai.model` in the application when unset. |
| ai.model | string | `nil` | AI provider+model string. Prefix the model with the provider (e.g., `azure:gpt-4o`). Use `openai-chat:<model>` to use the Chat Completions API for OpenAI-compatible endpoints. See https://ai.pydantic.dev/models/ for more information. |
| ai.openAi.apiKey | string | `nil` | OpenAI API key. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.openAi.baseUrl | string | `nil` | OpenAI base URL for custom endpoints (e.g., Azure OpenAI proxy, local models). |
| ai.reasoningModel | string | `nil` | AI provider+model string for reasoning-oriented worker workloads such as workflows. Falls back to `ai.model` in the chart when unset. |
| ai.vertexAi.anthropicBaseUrl | string | `nil` | Anthropic Vertex partner-models API base URL. |
| ai.vertexAi.anthropicProjectId | string | `nil` | GCP project ID for Anthropic Vertex models. |
| ai.vertexAi.multiRegionLocation | string | `nil` | Vertex AI multi-region location for models offered only through US/EU multi-regions. Allowed values are `us` and `eu`. This is optional unless a configured model or fallback is `google-cloud:gemini-3.5-flash`. Do not use `global` as a data-residency workaround. |
| ai.vertexAi.region | string | `nil` | Vertex AI region for regionally available models. Required when a configured model or fallback uses a regional `google-cloud:` model. |
| aiGateway | object | `{"enabled":false,"existingSecret":{"annotations":{},"enabled":false,"name":""},"oauth":{"issuer":"","resourceUrl":""},"proxyTimeout":"600s"}` | AI Gateway feature configuration. Use `logfire-ai-gateway` for per-workload Kubernetes overrides (replicas, resources, autoscaling, etc.). |
| aiGateway.enabled | bool | `false` | Enable the AI gateway service |
| aiGateway.existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | Existing Secret for the AI Gateway with the following keys:  - key (gateway encryption key)  - internalSecret (gateway internal secret) |
| aiGateway.existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| aiGateway.existingSecret.enabled | bool | `false` | Use an existing Secret (recommended for Argo CD users). |
| aiGateway.existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| aiGateway.oauth | object | `{"issuer":"","resourceUrl":""}` | AI gateway OAuth metadata configuration. If left empty, the chart derives self-hosted defaults from the primary Logfire URL:   resourceUrl = <logfire.url>/proxy   issuer      = <logfire.url> |
| aiGateway.oauth.issuer | string | `""` | OAuth authorization server issuer URL used by the AI gateway. |
| aiGateway.oauth.resourceUrl | string | `""` | Public AI gateway resource URL (RFC 8707 audience). |
| aiGateway.proxyTimeout | string | `"600s"` | HAProxy inactivity timeout for public `/proxy` requests to the AI gateway. |
| aiGatewayOauth | object | `{"issuer":"","resourceUrl":""}` | @deprecated Use `aiGateway.oauth` instead (will be removed in 0.17.0). |
| allowOrganizationCreation | string | nil (falls back to `auth.allowOrganizationCreation`) | @deprecated Use `auth.allowOrganizationCreation` instead (will be removed in 0.17.0). |
| auth.allowOrganizationCreation | bool | `nil` | Override Allow Organization Creation. Leave unset to use the setting in Platform Admin. |
| auth.groupOrganizationMapping | list | `[]` | Grant Logfire organization and project roles to members of identity-provider groups when they sign in |
| auth.passkeys | bool | `true` | Let users sign in with a passkey, such as a fingerprint, face unlock, or security key. Existing passkeys stay listed and removable when this is false. |
| auth.passwordLogin | bool | `true` | Let users sign in with an email address and a password. Set to false when users sign in only through a Dex connector, and configure at least one connector, because Dex does not start without one. `logfire-dex.config.enablePasswordDB: false` also turns password sign-in off. |
| auth.passwordlessEmailSignup | bool | `false` | Let a person with a verified email address that has no account create one without a password. It needs email delivery through `smtp.*` or `dev.deployMaildev`. |
| auth.sessionMaxLifetime | string | `""` | Longest time that a browser session lasts, as an ISO 8601 duration such as `PT8H`. A session ends after this time, or sooner if the user's own session setting is shorter. The limit applies to sessions created after you set it. Empty applies no limit. |
| cert-manager | object | `{"crds":{"enabled":true,"keep":true}}` | cert-manager chart values (only used when `dev.deployCertManager` is true) |
| clusterDomain | string | `"cluster.local"` | Kubernetes cluster domain for service discovery. |
| defaultStorageClassName | string | `""` | Default StorageClass for chart-managed PVCs. Set this when chart PVCs should use a specific class. Per-workload `storageClassName` values take precedence. Leave empty to let Kubernetes use the cluster default StorageClass. |
| dev.deployCertManager | bool | `false` | Deploy cert-manager (NOT for production; includes cluster-scoped resources). |
| dev.deployMaildev | bool | `false` | Deploy MailDev to test emails |
| dev.deployPostgres | bool | `false` | Deploy internal Postgres (NOT for production) |
| dev.deployRustfs | bool | `false` | Deploy a local RustFS instance as S3-compatible object storage (NOT for production) |
| devPostgres | object | `{"auth":{"postgresPassword":"postgres"},"fullnameOverride":"logfire-postgres","image":{"pullPolicy":"IfNotPresent","repository":"postgres","tag":"17"},"initdb":{"scripts":{"create_databases.sql":"CREATE DATABASE crud;\nCREATE DATABASE dex;\nCREATE DATABASE ff;\n"}},"persistence":{"enabled":true,"mountPath":"/var/lib/postgresql/data","size":"10Gi","storageClassName":""},"podSecurityContext":{},"resources":{"limits":{"memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}},"securityContext":{}}` | Dev Postgres configuration (only used when `dev.deployPostgres` is true) |
| devPostgres.auth.postgresPassword | string | `"postgres"` | Password for the `postgres` superuser. Update `postgres.dsn` and `postgres.ffDsn` when you change it. An existing volume keeps the old database password. |
| devPostgres.fullnameOverride | string | `"logfire-postgres"` | Name of the dev Postgres Service and Deployment. |
| devPostgres.image | object | `{"pullPolicy":"IfNotPresent","repository":"postgres","tag":"17"}` | Dev Postgres image configuration. The default uses the official PostgreSQL image. |
| devPostgres.initdb.scripts | object | `{"create_databases.sql":"CREATE DATABASE crud;\nCREATE DATABASE dex;\nCREATE DATABASE ff;\n"}` | SQL scripts run by the official Postgres entrypoint on first initialization. |
| devPostgres.persistence.enabled | bool | `true` | Store data on a PersistentVolumeClaim. Set false to use an emptyDir. |
| devPostgres.persistence.mountPath | string | `"/var/lib/postgresql/data"` | Mount path for the data volume. |
| devPostgres.persistence.size | string | `"10Gi"` | Size of the chart-managed claim. |
| devPostgres.persistence.storageClassName | string | `""` | Storage class for the chart-managed claim. Defaults to `defaultStorageClassName`. |
| devPostgres.podSecurityContext | object | `{}` | Pod SecurityContext for the dev Postgres pod. Merged over the chart-wide `podSecurityContext` and a default of `fsGroup: 999`. |
| devPostgres.resources | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}}` | Resources for the dev Postgres container. |
| devPostgres.securityContext | object | `{}` | Container SecurityContext for the dev Postgres container. Merged over the chart-wide `securityContext` and the image defaults: uid and gid 999, all capabilities dropped, no privilege escalation, the `RuntimeDefault` seccomp profile, and a read-only image root. |
| existingGatewaySecret | object | `{"annotations":{},"enabled":false,"name":""}` | @deprecated Use `aiGateway.existingSecret` instead (will be removed in 0.17.0). |
| existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | Existing Secret with the following keys:  - logfire-dex-client-secret  - logfire-encryption-key  - logfire-meta-write-token  - logfire-meta-frontend-token  - logfire-jwt-secret  - logfire-unsubscribe-secret  - logfire-mcp-oauth-client-secret  - logfire-web-push-vapid-key (only when webPush.enabled is true and webPush.privateKey does    not set valueFrom)  - logfire-slack-client-secret and logfire-slack-signing-secret (only when    integrations.slack.clientId is set, for each one that does not set valueFrom)  - logfire-fleet-transport-token (only when fleet.enabled is true; at least 32 characters) |
| existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| existingSecret.enabled | bool | `false` | Use an existing Secret (recommended for Argo CD users). |
| existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| extraObjects | list | `[]` | Additional Kubernetes objects to render with this release. Templating is supported. |
| fleet | object | `{"enabled":false,"opampUrl":""}` | Fleet: manage OpenTelemetry Collectors, Logfire SDKs and the Kubernetes Operator from Logfire over OpAMP. Enabling it deploys `logfire-opamp` and `logfire-fleet-control`, routes the `/v1/opamp` WebSocket to `logfire-opamp`, and turns on the Fleet pages and API. Set `replicas`, `resources`, `autoscaling` and scheduling under `logfire-opamp` and `logfire-fleet-control` as for any workload. |
| fleet.enabled | bool | `false` | Deploy Fleet. |
| fleet.opampUrl | string | `""` | The OpAMP URL agents connect to. Defaults to `wss://<primary hostname>/v1/opamp` (`ws://` when the hostname has no TLS). Set it when agents reach Logfire through another hostname. The path must be `/v1/opamp`. |
| frontendApplicationToken | string | `""` | Public write token (`pylf_v1_<region>_pub<random>`) for the chart's own browser telemetry. The chart serves this token in the frontend runtime configuration, so it must carry the public `pub` body marker and only the `project:write_otlp` scope. Leave empty to derive a stable token from the release. Set it to pin or rotate the value. Do not use a private token. |
| fusionfire | object | `{"forceConsoleLogging":false,"materializedViews":{"derivedBaseReads":false,"derivedMembers":false,"initialBackfillWindow":"1d","minSourceBytes":"5gb"}}` | Fusionfire engine settings shared across Fusionfire services. |
| fusionfire.forceConsoleLogging | bool | `false` | Also write Fusionfire telemetry to the container console in addition to sending it through OTLP. |
| fusionfire.materializedViews | object | `{"derivedBaseReads":false,"derivedMembers":false,"initialBackfillWindow":"1d","minSourceBytes":"5gb"}` | Materialized-view creation policy shared by all Fusionfire services. |
| fusionfire.materializedViews.derivedBaseReads | bool | `false` | Read whole hours and days from the derived views when the requested bucket width allows. Requires `derivedMembers`. |
| fusionfire.materializedViews.derivedMembers | bool | `false` | Create a 1 hour and a 1 day derived view for each eligible aggregating view. The derived views are refreshed by `derived_mv_refresh` jobs. |
| fusionfire.materializedViews.initialBackfillWindow | string | `"1d"` | Maximum source-history window to materialize when a new view is created. Set to `0s` to opt into a full-history initial backfill. Existing views retain the floor stamped when they were created. |
| fusionfire.materializedViews.minSourceBytes | string | `"5gb"` | Minimum source data written over the trailing seven days required to materialize a new view. Set to `0` to disable the source-volume floor. |
| fusionfireForceConsoleLogging | string | nil (falls back to `fusionfire.forceConsoleLogging`) | @deprecated Use `fusionfire.forceConsoleLogging` instead (will be removed in 0.17.0). |
| fusionfireMaterializedViews | object | `{}` | @deprecated Use `fusionfire.materializedViews` instead (will be removed in 0.17.0). |
| gateway.addresses | list | `[]` | Gateway addresses (optional, only used when create is true). Used to request specific addresses for the Gateway. |
| gateway.annotations | object | `{}` | HTTPRoute annotations |
| gateway.create | bool | `true` | Create a Gateway resource. Set to false to use an existing Gateway. |
| gateway.enabled | bool | `false` | Enable the Gateway API resources (Gateway and/or HTTPRoute). Use this as an alternative to Ingress for environments using Gateway API. |
| gateway.filters | list | `[]` | Additional HTTPRoute filters (e.g., request/response header modification). |
| gateway.gatewayAnnotations | object | `{}` | Gateway annotations (only used when create is true) |
| gateway.gatewayClassName | string | `""` | GatewayClass name to use (required when create is true). Common values: istio, cilium, nginx, envoy-gateway, gke-l7-rilb, gke-l7-global-external-managed |
| gateway.gatewayLabels | object | `{}` | Gateway labels (only used when create is true) |
| gateway.hostnames | list | `[]` | Legacy hostname(s) for the Gateway listener and HTTPRoute. Prefer `public.hostname` and `public.aliases` for new installs. When `public.hostname` is empty, overrides `ingress.hostnames` whenever set. |
| gateway.labels | object | `{}` | HTTPRoute labels (in addition to standard labels) |
| gateway.listeners | list | `[]` | Gateway listeners configuration. If not specified, a default HTTP/HTTPS listener will be auto-generated based on tls setting. |
| gateway.maildevHostname | string | `""` | Legacy hostname for the maildev HTTPRoute (only used when dev.deployMaildev is true). Prefer `maildev.hostname` for new installs. If neither is set, no hostname filter is applied to the maildev HTTPRoute. A Gateway that the chart creates gets a listener for it, after the UI and ingest listeners, unless another hostname is the same. |
| gateway.matches | list | `[]` | Path matches for the HTTPRoute rules. Defaults to a single prefix match on "/" if not specified. |
| gateway.name | string | `""` | Name of the Gateway. Used for both created Gateway and HTTPRoute parentRef. If not set, defaults to "logfire-gateway". |
| gateway.namespace | string | `""` | Namespace of an existing Gateway (only used when create is false). Leave empty to use the same namespace as the HTTPRoute. |
| gateway.sectionName | string | `""` | Section name within the Gateway to attach the HTTPRoute to (optional). Use this when the Gateway has multiple listeners. For a Gateway that the chart does not create (`create: false`), it is used as given. A Gateway that the chart creates has one listener per hostname, named `<name>`, `<name>-1`, `<name>-2`, ..., where `<name>` is `https` with TLS, `http` without, or each `gateway.listeners[].name`. Empty attaches the route to the whole Gateway, `<name>` attaches it to the listener of each of its hostnames, and the name of one listener, such as `https-1`, attaches it to that listener only, unless `public.intake` is set, which needs empty or `<name>`. Any other name fails the render. |
| gateway.timeouts | object | `{}` | Timeout settings for the HTTPRoute backend. |
| gateway.tls | string | nil (inherits public.tls, then ingress.tls, default false) | Enable TLS/HTTPS on the Gateway listener. Inherits `public.tls` when unset, falling back to `ingress.tls` (default `false`). Set explicitly to `false` with `public.tls: true` when TLS is terminated upstream. |
| gateway.tlsSecretName | string | nil (uses ingress.secretName) | TLS Secret name for the Gateway listener certificate. If not set, falls back to ingress.secretName for backward compatibility. |
| groupOrganizationMapping | list | `[]` | @deprecated Use `auth.groupOrganizationMapping` instead (will be removed in 0.17.0). |
| haproxy | object | `{"image":{"pullPolicy":"IfNotPresent","repository":"haproxy","tag":"3.4"},"podSecurityContext":{},"securityContext":{}}` | HAProxy image configuration (used by the service and feature-flag proxies) |
| haproxy.podSecurityContext | object | `{}` | Pod SecurityContext for the HAProxy pod. Defaults to the chart-wide `podSecurityContext`. |
| haproxy.securityContext | object | `{}` | Container SecurityContext for the HAProxy proxies. The chart default pins the numeric identity the image already uses, so the kubelet can verify `runAsNonRoot`, applies the portable controls (no privilege escalation, all capabilities dropped, `RuntimeDefault` seccomp), and makes the image root read-only. The chart-wide `securityContext` merges over that default and this value merges over both; set a field to `null` to clear it. HAProxy writes no file outside its mounts, so it needs no scratch volume. |
| hooksAnnotations | string | `nil` | Custom annotations for migration Jobs (uncomment as needed, e.g., with Argo CD hooks) |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| imagePullSecrets | list | `[]` | Image pull secrets used by all pods |
| inClusterTls | object | `{"caBundle":{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""}},"certs":{"certManager":{"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""}},"mode":"existingSecrets"},"enabled":false,"httpsPort":8443,"secretNamePrefix":"","waitImage":{"pullPolicy":"","repository":"curlimages/curl","tag":"8.12.1"}}` | Enable full in-cluster HTTPS with certificate verification. This is independent from `ingress.tls` / `gateway.tls`.  NOTE: Implementation is incremental; see the README's "In-cluster HTTPS" section for usage notes. |
| inClusterTls.caBundle | object | `{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""}}` | CA bundle used by clients (HAProxy and other workloads) to verify service certificates. Required when: - certs.mode=existingSecrets - certs.mode=certManager with a non-empty certs.certManager.issuerRef.name (custom issuer) Optional when: - certs.mode=certManager with an empty issuerRef.name (chart-managed namespaced Issuer + CA) Provide exactly one of existingConfigMap or existingSecret. The referenced resource must exist in the same namespace as this Helm release. |
| inClusterTls.certs | object | `{"certManager":{"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""}},"mode":"existingSecrets"}` | Certificate provisioning for in-cluster TLS. certs.mode=certManager requires cert-manager CRDs to be installed in the cluster. (Helm will fail fast if cert-manager.io/v1 is not available, unless dev.deployCertManager=true.) |
| inClusterTls.certs.certManager | object | `{"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""}}` | Settings only used when certs.mode=certManager |
| inClusterTls.certs.certManager.issuerRef | object | `{"group":"cert-manager.io","kind":"Issuer","name":""}` | IssuerRef used to issue service certificates. If name is empty, the chart will create a namespaced Issuer + CA (dev-friendly default). |
| inClusterTls.certs.mode | string | `"existingSecrets"` | Use existingSecrets for customer-provided certs, or certManager to have the chart create cert-manager Certificate resources. |
| inClusterTls.httpsPort | int | `8443` | Port used for in-cluster HTTPS on Services. Use a non-privileged port to avoid securityContext constraints. |
| inClusterTls.secretNamePrefix | string | `""` | Convention-based certificate secret naming. When enabled, the chart expects a kubernetes.io/tls Secret per service:   <release>-<service>-tls This also controls secret names used by chart-created cert-manager Certificates. If secretNamePrefix is empty, the prefix defaults to the Helm release name. |
| inClusterTls.waitImage | object | `{"pullPolicy":"","repository":"curlimages/curl","tag":"8.12.1"}` | Image for the in-cluster TLS wait Job. The Job only runs when certs.mode=certManager and dev.deployCertManager=true. Point this at a registry mirror for private-registry installs. The default container securityContext pins the uid/gid of `curlimages/curl`; override `tls-wait.securityContext` if you substitute an image that runs as a different user. |
| inClusterTls.waitImage.pullPolicy | string | `""` | Image pull policy. Defaults to `image.pullPolicy` when unset. |
| inClusterTls.waitImage.repository | string | `"curlimages/curl"` | Image repository |
| inClusterTls.waitImage.tag | string | `"8.12.1"` | Image tag |
| ingress.annotations | object | `{}` | Ingress annotations. Logfire Live View requires WebSocket support, and some controllers require an explicit annotation. For example, F5 NGINX Ingress Controller uses `nginx.org/websocket-services: logfire-service`. |
| ingress.enabled | bool | `true` | Enable the Ingress resource. |
| ingress.hostnames | list | `["logfire.example.com"]` | Legacy hostname(s) for Pydantic Logfire. Prefer `public.hostname` and `public.aliases` for new installs. Supports one or more hostnames; put the primary domain first. |
| ingress.ingressClassName | string | `"nginx"` | IngressClass to use (e.g., nginx) |
| ingress.secretName | string | `"logfire-frontend-cert"` | TLS Secret name if you want to do a custom one |
| ingress.tls | string | nil (inherits public.tls, default false) | Enable TLS on the Ingress resource (`spec.tls`). Inherits `public.tls` when unset (default `false`). Set explicitly to `false` with `public.tls: true` when TLS is terminated upstream of the Ingress. |
| intakeOauth | object | `{"resourceUrl":""}` | OTLP intake OAuth metadata configuration. When `resourceUrl` is empty, the chart derives the self-hosted resource URL from the first `public.intake` entry, or else from the primary Logfire URL:   resourceUrl = <first public.intake hostname or logfire.url>/v1 |
| intakeOauth.resourceUrl | string | `""` | Public OTLP intake resource URL (RFC 8707 audience). |
| integrations.pagerduty.appId | string | `""` | ID of a PagerDuty App with Events Integration enabled. Sets `INTEGRATION_PAGERDUTY_APP_ID` on `logfire-backend`. |
| integrations.slack.clientId | string | `""` | Client ID of your own Slack App. Setting it turns on Slack App channels. |
| integrations.slack.clientSecret | string | `nil` | Client secret of your Slack App. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). With `existingSecret`, you can instead put it in that Secret under the `logfire-slack-client-secret` key. |
| integrations.slack.signingSecret | string | `nil` | Signing secret of your Slack App. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). With `existingSecret`, you can instead put it in that Secret under the `logfire-slack-signing-secret` key. |
| keepAliveTimeout | string | `"120s"` | Idle keep-alive timeout for the HAProxy entry point. Keep it above the idle timeout of the ingress or tunnel in front of the release; if HAProxy closes an idle connection first, the client sees a 502/520 when it reuses it. |
| logfire-ai-gateway | object | disabled | Autoscaling & resources for the `logfire-ai-gateway` pod |
| logfire-ai-gateway.enabled | string | nil (falls back to `aiGateway.enabled`) | @deprecated Use `aiGateway.enabled` instead (will be removed in 0.17.0). |
| logfire-ai-gateway.proxyTimeout | string | nil (falls back to `aiGateway.proxyTimeout`) | @deprecated Use `aiGateway.proxyTimeout` instead (will be removed in 0.17.0). |
| logfire-dex | object | `{"annotations":{},"config":{"connectors":[],"storage":{"config":{"database":"dex","host":"logfire-postgres","password":"postgres","port":5432,"ssl":{"mode":"disable"},"user":"postgres"},"type":"postgres"}},"env":null,"labels":{},"podAnnotations":{},"podLabels":{},"service":{"annotations":{}}}` | Configuration, autoscaling & resources for `logfire-dex` deployment |
| logfire-dex.annotations | object | `{}` | Workload annotations |
| logfire-dex.config | object | `{"connectors":[],"storage":{"config":{"database":"dex","host":"logfire-postgres","password":"postgres","port":5432,"ssl":{"mode":"disable"},"user":"postgres"},"type":"postgres"}}` | Dex configuration (see https://dexidp.io/docs/) |
| logfire-dex.config.connectors | list | `[]` | Dex auth connectors (see https://dexidp.io/docs/connectors/) The redirectURI can be omitted—it will be generated automatically. If specified, the custom value will be honored. |
| logfire-dex.config.storage | object | `{"config":{"database":"dex","host":"logfire-postgres","password":"postgres","port":5432,"ssl":{"mode":"disable"},"user":"postgres"},"type":"postgres"}` | Dex storage configuration (see https://dexidp.io/docs/configuration/storage/) |
| logfire-dex.env | list or map | `nil` | Extra environment variables for the Dex pod. Accepts `valueFrom`, so a credential can come from a Secret. Dex expands `$VAR` from this environment in the storage and connector config, so `DEX_EXPAND_ENV=false` keeps a literal `$` in a password or DN. |
| logfire-dex.labels | object | `{}` | Workload labels |
| logfire-dex.podAnnotations | object | `{}` | Pod annotations |
| logfire-dex.podLabels | object | `{}` | Pod labels |
| logfire-dex.service.annotations | object | `{}` | Service annotations |
| logfire-ff-bcache | object | `{"disk":{},"pdb":{},"replicas":3,"topology":{"zone":"","zoneAware":false},"updateStrategy":{}}` | Replicas, resources and disk for bcache, the shared read cache that Fusionfire readers use |
| logfire-ff-bcache.disk | object | `{}` | Persistent disk tier of each bcache pod. storage accepts Kubernetes quantities (e.g. 32Gi, 10G) of at least 1Mi. bcache uses 80% of it. Unset `disk.storage` takes the sizing preset's size, or 32Gi without a preset. An installed bcache keeps its claim size when `sizingPreset` changes, because a StatefulSet cannot change its volumeClaimTemplates. To grow the disk, follow "Resize bcache storage" in the README. It keeps the pods and the cached data. |
| logfire-ff-bcache.replicas | int | `3` | Number of bcache replicas when autoscaling is not configured. |
| logfire-ff-bcache.topology | object | `{"zone":"","zoneAware":false}` | Topology routing for the readers that use this cache. Zone routing is off by default. |
| logfire-ff-bcache.topology.zone | string | `""` | Static topology zone, for tests and for single-zone clusters whose nodes carry no zone label. Every pod gets this zone, so it must match the zone the pods run in. It does not serve a multi-zone cluster that refuses node-read RBAC: leave `zoneAware` off there and take global routing instead. Takes precedence over `zoneAware`, and then no cluster role is created. |
| logfire-ff-bcache.topology.zoneAware | bool | `false` | Route reads to cache pods in this pod's topology zone. The reader resolves the zone from its own node label at startup, so this needs a cluster-wide `nodes` `get` role, and every zone must run a cache pod or reads in the other zones get no caching at all. |
| logfire-ff-bcache.updateStrategy | object | `{}` | StatefulSet update strategy, used as given. Empty means `RollingUpdate` with `maxUnavailable: 25%`, which needs the `MaxUnavailableStatefulSet` feature gate; set `type: RollingUpdate` alone to leave it out. |
| logfire-ff-ingest | object | `{"annotations":{},"env":[{"name":"RUST_LOG","value":"warn,otel::tracing=info"}],"labels":{},"podAnnotations":{},"podLabels":{},"service":{"annotations":{}},"volumeClaimTemplates":{"storage":"16Gi"}}` | Autoscaling & resources for the `logfire-ff-ingest` pod |
| logfire-ff-ingest-processor | object | `{"annotations":{},"env":[{"name":"RUST_LOG","value":"warn"}],"labels":{},"podAnnotations":{},"podLabels":{},"service":{"annotations":{}}}` | Autoscaling & resources for the `logfire-ff-ingest-processor` pod |
| logfire-ff-ingest-processor.annotations | object | `{}` | Workload annotations |
| logfire-ff-ingest-processor.env | list | `[{"name":"RUST_LOG","value":"warn"}]` | Extra env vars for the ingest processor pod |
| logfire-ff-ingest-processor.labels | object | `{}` | Workload labels |
| logfire-ff-ingest-processor.podAnnotations | object | `{}` | Pod annotations |
| logfire-ff-ingest-processor.podLabels | object | `{}` | Pod labels |
| logfire-ff-ingest-processor.service.annotations | object | `{}` | Service annotations |
| logfire-ff-ingest.annotations | object | `{}` | Workload annotations |
| logfire-ff-ingest.env | list | `[{"name":"RUST_LOG","value":"warn,otel::tracing=info"}]` | Extra env vars for the ingest pod |
| logfire-ff-ingest.labels | object | `{}` | Workload labels |
| logfire-ff-ingest.podAnnotations | object | `{}` | Pod annotations |
| logfire-ff-ingest.podLabels | object | `{}` | Pod labels |
| logfire-ff-ingest.service.annotations | object | `{}` | Service annotations |
| logfire-ff-ingest.volumeClaimTemplates | object | `{"storage":"16Gi"}` | Configuration for the StatefulSet PersistentVolumeClaim template |
| logfire-ff-ingest.volumeClaimTemplates.storage | string | `"16Gi"` | Storage provisioned for each pod |
| logfire-ff-maintenance-scheduler | object | `{"env":null}` | Environment overrides for the maintenance scheduler pod |
| logfire-ff-query-api | object | `{"env":null}` | Environment overrides for the query API pod |
| logfire-otel-collector | object | `{"livenessProbe":{"failureThreshold":3,"httpGet":{"path":"/","port":"health"},"periodSeconds":30,"timeoutSeconds":5},"readinessProbe":{"failureThreshold":3,"httpGet":{"path":"/","port":"health"},"periodSeconds":10,"timeoutSeconds":3},"startupProbe":{"failureThreshold":24,"httpGet":{"path":"/","port":"health"},"periodSeconds":5,"timeoutSeconds":3},"strategy":{"rollingUpdate":{"maxSurge":1,"maxUnavailable":0},"type":"RollingUpdate"},"terminationGracePeriodSeconds":60}` | Collector health checks and rollout settings. Override probes here, or set a probe to null to disable it. GOMEMLIMIT defaults to 60% of the rendered memory limit (409MiB with no limit); an explicit GOMEMLIMIT in env takes precedence. |
| logfire-redis | object | `{}` | @deprecated Use `redis.bundled` instead (will be removed in 0.17.0). |
| logfire-remote-mcp | object | `{"enabled":null}` | Autoscaling & resources for the `logfire-remote-mcp` pod |
| logfire-remote-mcp.enabled | string | nil (falls back to `mcp.enabled`) | @deprecated Use `mcp.enabled` instead (will be removed in 0.17.0). |
| maildev | object | `{"hostname":"","image":{"pullPolicy":"IfNotPresent","repository":"maildev/maildev","tag":"3.0.0"},"podSecurityContext":{},"securityContext":{}}` | MailDev configuration (only used when `dev.deployMaildev` is true) |
| maildev.hostname | string | `""` | Hostname for the MailDev Ingress or HTTPRoute (overrides legacy `ingress.maildevHostname` / `gateway.maildevHostname`). |
| maildev.podSecurityContext | object | `{}` | Pod SecurityContext for the MailDev pod. Defaults to the chart-wide `podSecurityContext` when unset. |
| maildev.securityContext | object | `{}` | Container SecurityContext for the MailDev container. Merged over the chart-wide `securityContext` and the image defaults: uid and gid 1000, all capabilities dropped, no privilege escalation, the `RuntimeDefault` seccomp profile, and a read-only image root with a writable `/tmp` emptyDir. Set a field here to override a default. |
| mcp | object | `{"enabled":true}` | Remote MCP feature configuration. Use `logfire-remote-mcp` for per-workload Kubernetes overrides (replicas, resources, autoscaling, etc.). |
| mcp.enabled | bool | `true` | Enable the remote MCP service. When disabled, the deployment is not rendered and the `/mcp` and `/.well-known/oauth-protected-resource/mcp` haproxy routes are removed. |
| migrations | object | `{"activeDeadlineSeconds":3600,"postDeploy":{"activeDeadlineSeconds":21600,"retrySchedule":"17 3 * * *","ttlSecondsAfterFinished":604800}}` | CRUD database migration Job settings. |
| migrations.activeDeadlineSeconds | int | `3600` | Maximum time the backend migration Job may run, in seconds. The deadline covers all retries. Raise it for large databases where a concurrent index build takes several minutes. |
| migrations.postDeploy | object | `{"activeDeadlineSeconds":21600,"retrySchedule":"17 3 * * *","ttlSecondsAfterFinished":604800}` | Settings of the `logfire-backend-post-deploy-migrations` Job. It runs the slow migrations that a release marks `post_deploy`, such as a concurrent index on a large table, with the new version. An upgrade does not wait for it. A failed migration runs again on the next upgrade or the daily retry. The `migrations.post_deploy_runs` table records each result. |
| migrations.postDeploy.activeDeadlineSeconds | int | `21600` | Maximum time the post-deploy migration Job may run, in seconds. |
| migrations.postDeploy.retrySchedule | string | `"17 3 * * *"` | Cron schedule of the `logfire-backend-post-deploy-migrations-retry` CronJob, which retries pending `post_deploy` migrations without an upgrade. Set it to `""` to not create the CronJob. A failed migration then runs again only on the next upgrade. |
| migrations.postDeploy.ttlSecondsAfterFinished | int | `604800` | Seconds that Kubernetes keeps a finished post-deploy migration Job. Set it to `null` to keep finished Jobs. With Argo CD self-heal, Argo CD creates the Job again after Kubernetes deletes it. The new Job finds nothing to apply and exits. |
| nodeSelector | object | `{}` | Node selector applied to all workloads |
| objectStore | object | `{"env":{},"sessionReplayUri":null,"sseCKeyB64":null,"uri":null,"visualTestsUri":null,"volumeMounts":[],"volumes":[]}` | Object storage details |
| objectStore.env | object | `{}` | Additional environment variables for the object store connection. String values support Helm templating. When the in-cluster RustFS store is enabled, missing `AWS_ENDPOINT`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_ALLOW_HTTP` values are filled in from the in-cluster store. The backend and the worker read the same names: `AWS_ENDPOINT` is the endpoint alias the Python S3 client accepts, and Azure clients read `AZURE_STORAGE_ACCOUNT_NAME` and `AZURE_STORAGE_ACCOUNT_KEY`, or `AZURE_STORAGE_CONNECTION_STRING`. The chart stores a plain value whose name contains SECRET, PASSWORD, TOKEN, KEY, CREDENTIAL, SAS, or CONNECTION in the Secret `logfire-inline-credentials`, unless the value contains `$(`. Any entry also accepts a map with valueFrom. |
| objectStore.sessionReplayUri | string | `nil` | Optional override for the session-replay blob store, e.g. `s3://logfire-replays`. Defaults to `<uri>/session-replays`. The bucket or container must exist, and it must be reachable with the same endpoint and credentials as `uri`: a different account or provider needs its own `env` and credential volumes, which the per-service `env` lists under `logfire-backend` and `logfire-worker` can carry. |
| objectStore.sseCKeyB64 | string | `nil` | Opt-in S3 Server-Side Encryption with Customer-provided Keys (SSE-C). Base64-encoded 256-bit key applied to all S3 PUT/GET/HEAD/multipart/copy requests. Only used when the object store is S3, and only for FusionFire: the session-replay and visual-test objects do not use SSE-C.  IMPORTANT: this MUST be set from day one on an empty bucket. Enabling it on a bucket that already contains FusionFire data will break all reads of the pre-existing objects. losing the key means losing the data — AWS does not store it. The chart stores a plain value in the Secret `logfire-inline-credentials`; a map with valueFrom reads your own Secret. |
| objectStore.uri | string | `nil` | URI for object storage (e.g., `s3://bucket`). Supports Helm templating, e.g. `s3://logfire-{{ .Release.Name }}` to derive a bucket per release. When `dev.deployRustfs` is enabled and this is empty, it defaults to `s3://<rustfs.bucket>`.  The backend and the worker keep session replay and visual-test blobs under the `session-replays/` and `visual-tests/` prefixes of the same bucket, and receive the `env` entries and `volumeMounts` below, so one object store serves FusionFire and both Python services. |
| objectStore.visualTestsUri | string | `nil` | Optional override for the visual-test blob store, e.g. `az://logfirefiles/visual-tests`. Defaults to `<uri>/visual-tests`, with the same requirements as `sessionReplayUri`. |
| objectStore.volumeMounts | list | `[]` | Volume mounts for object store credentials, on FusionFire, the backend and the worker. The chart reserves the mount paths `/tmp`, `/scratch`, `/fusionfire/ingest-data`, and `/var/lib/logfire` for its own volumes, adds `/etc/tls` and `/etc/logfire/incluster-ca` when in-cluster TLS is enabled, and `/etc/logfire/smtp-ca` while the SMTP CA bundle is configured. |
| objectStore.volumes | list | `[]` | Volumes for object store credentials, on FusionFire, the backend and the worker. The chart reserves the volume names `tmp`, `scratch-data`, `ingest-data`, and `logfire-data` for its own volumes, adds `logfire-incluster-tls` and `logfire-incluster-ca-bundle` when in-cluster TLS is enabled, and `logfire-smtp-ca-bundle` while the SMTP CA bundle is configured. |
| otelResourceAttributes | object | `{}` | @deprecated Use `telemetry.resourceAttributes` instead (will be removed in 0.17.0). |
| otelTraceSampleRatio | string | nil (falls back to `telemetry.traceSampleRatio`) | @deprecated Use `telemetry.traceSampleRatio` instead (will be removed in 0.17.0). |
| otel_collector | object | `{"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib","tag":"0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"}}` | @deprecated Use `telemetry.collector` instead (will be removed in 0.17.0). `image` stays populated with the default collector image in 0.16.x for downstream templates (such as extraObjects) that read `.Values.otel_collector.image`. Keep `image` in sync with `telemetry.collector.image` and `logfire.telemetry.collectorDefaults`. |
| podSecurityContext | object | `{}` | Pod SecurityContext (https://kubernetes.io/docs/tasks/configure-pod-container/security-context/#set-the-security-context-for-a-pod) See: https://kubernetes.io/docs/reference/kubernetes-api/workload-resources/pod-v1/#security-context for details Fusionfire and bcache pods merge this context over their default `fsGroup: 1000` and `fsGroupChangePolicy: OnRootMismatch`, which let their uid 1000 images write chart-managed scratch volumes. `logfire-ff-ingest` defaults to `fsGroupChangePolicy: Always` instead, because its spool is a retained volume that `OnRootMismatch` can leave unrepaired. A per-service `podSecurityContext` wins over both. Every chart-owned pod except the bundled Redis also defaults to the `RuntimeDefault` seccomp profile at pod level, which covers containers the chart does not render, such as injected service mesh sidecars. |
| postgres | object | `{"dsn":"postgresql://postgres:postgres@logfire-postgres:5432/crud","existingSecret":{"annotations":{},"enabled":false,"ffSessionDsn":false,"name":"","sessionDsn":false},"ffDsn":"postgresql://postgres:postgres@logfire-postgres:5432/ff","ffSessionDsn":"","sessionDsn":""}` | PostgreSQL database configuration. |
| postgres.dsn | string | `"postgresql://postgres:postgres@logfire-postgres:5432/crud"` | Postgres DSN used for the `crud` database. Ignored when `postgres.existingSecret.enabled` is true. |
| postgres.existingSecret | object | `{"annotations":{},"enabled":false,"ffSessionDsn":false,"name":"","sessionDsn":false}` | User-provided Secret containing the `postgresDsn` and `postgresFFDsn` keys (and optionally `postgresSessionDsn` / `postgresFFSessionDsn`). Recommended for GitOps / Argo CD users. |
| postgres.existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| postgres.existingSecret.enabled | bool | `false` | Set to true to use an existing Secret. |
| postgres.existingSecret.ffSessionDsn | bool | `false` | Set to true when the Secret also has a `postgresFFSessionDsn` key. See `postgres.ffSessionDsn`. |
| postgres.existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| postgres.existingSecret.sessionDsn | bool | `false` | Set to true when the Secret also has a `postgresSessionDsn` key. See `postgres.sessionDsn`. |
| postgres.ffDsn | string | `"postgresql://postgres:postgres@logfire-postgres:5432/ff"` | Postgres DSN used for the `ff` database. Ignored when `postgres.existingSecret.enabled` is true. |
| postgres.ffSessionDsn | string | `""` | Optional session DSN for the `ff` database: a session-mode pool or a direct connection to PostgreSQL. Set it when `postgres.ffDsn` points at a transaction-mode pool. `logfire-ff-migrations` and the index rebuilds of `logfire-ff-maintenance-scheduler` then use it, because they need session state: advisory locks, `SET`, and concurrent index DDL. See "Connection poolers" in the README. |
| postgres.sessionDsn | string | `""` | Optional session DSN for the `crud` database: a session-mode pool or a direct connection to PostgreSQL. Set it when `postgres.dsn` points at a transaction-mode pool. `logfire-backend-migrations` then uses it, because migrations need session state: advisory locks, `SET`, and concurrent index DDL. See "Connection poolers" in the README. |
| postgresDsn | string | nil (falls back to `postgres.dsn`) | @deprecated Use `postgres.dsn` instead (will be removed in 0.17.0). |
| postgresFFDsn | string | nil (falls back to `postgres.ffDsn`) | @deprecated Use `postgres.ffDsn` instead (will be removed in 0.17.0). |
| postgresFFSessionDsn | string | nil (falls back to `postgres.ffSessionDsn`) | @deprecated Use `postgres.ffSessionDsn` instead (will be removed in 0.17.0). |
| postgresSecret | object | `{"annotations":{},"enabled":false,"ffSessionDsn":false,"name":"","sessionDsn":false}` | @deprecated Use `postgres.existingSecret` instead (will be removed in 0.17.0). |
| postgresSessionDsn | string | nil (falls back to `postgres.sessionDsn`) | @deprecated Use `postgres.sessionDsn` instead (will be removed in 0.17.0). |
| priorityClassName | string | `""` | Pod priority class See: https://kubernetes.io/docs/concepts/scheduling-eviction/pod-priority-preemption/#pod-priority). |
| public | object | `{"aliases":[],"hostname":"","intake":[],"strictHost":false,"tls":null}` | Public addressing for Logfire: canonical hostname, UI aliases, ingest-only hostnames, URL scheme, and optional strict host enforcement. Used by the app (URLs, OAuth, Dex, CORS, CSP), HAProxy, and whichever Kubernetes exposure resource is enabled (`ingress`, `gateway`, or an external proxy/tunnel when both are disabled).  Existing installs that set `ingress.hostnames` / `ingress.tls` or `gateway.hostnames` / `gateway.tls` continue to work unchanged when `public.hostname` and `public.tls` are left unset. |
| public.aliases | list | `[]` | Additional UI/API hostnames (aliases). Routed alongside `public.hostname` and allowed in CORS, CSP, Dex redirect URIs, and MCP `ALLOWED_HOSTS`. Requires `public.hostname`. |
| public.hostname | string | `""` | Canonical public hostname for Logfire (bare lowercase DNS name without a scheme or wildcard, e.g. `logfire.example.com`). Owns the primary UI URL, OAuth issuer, Dex callback, emails, passkeys, and MCP/AI gateway audiences. When empty, falls back to legacy `gateway.hostnames` / `ingress.hostnames`. |
| public.intake | list | `[]` | Ingest-only hostnames: hosts that receive telemetry and serve no UI (e.g. `ingest.example.com`). Routed only for OTLP paths, intake OAuth metadata (`/.well-known/oauth-protected-resource/v1`), `/v1/info`, and `/health`; every other path returns `404`. Allowed in browser `connect-src`, excluded from CORS origins, Dex redirect URIs, and nginx server names. The first entry becomes the default intake OAuth resource (`https://<first>/v1`, unless `intakeOauth.resourceUrl` is set) and the browser telemetry target. |
| public.strictHost | bool | `false` | Refuse UI requests (`/`, `/ui-api`, `/auth-api`) on unlisted `Host` headers with `421 Misdirected Request`. Internal callers (`logfire-service`, IP addresses, `localhost`, or empty `Host`) and non-UI backends (OTLP, `/v2/query`, `/mcp`, `/proxy`, `/integrations`, `/health`, `/.well-known`) still answer. Requires literal (non-wildcard) UI hostnames. |
| public.tls | string | nil (falls back to legacy gateway.tls / ingress.tls, default false) | Public URL scheme (`true` for `https://`, `false` for `http://`). Also sets the default TLS state for `ingress` and `gateway` unless overridden by `ingress.tls` or `gateway.tls`. |
| redis | object | `{"bundled":{"affinity":{},"enabled":true,"image":{"pullPolicy":"IfNotPresent","repository":"redis","tag":"7.2"},"livenessProbe":{"initialDelaySeconds":30,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1},"nodeSelector":{},"pdb":{},"persistence":{"accessModes":["ReadWriteOnce"],"annotations":{},"enabled":false,"existingClaim":"","size":"1Gi","storageClassName":""},"podAnnotations":{},"podSecurityContext":{},"readinessProbe":{"initialDelaySeconds":5,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1},"resources":{},"securityContext":{},"startupProbe":{"failureThreshold":30,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1},"tolerations":[],"topologySpreadConstraints":[]},"dsn":"redis://logfire-redis:6379","existingSecret":{"annotations":{},"enabled":false,"name":""},"token":{"dsn":"","prefix":""},"usage":{"dsn":"","prefix":""}}` | Redis configuration (DSNs, external Secret, and optional bundled single-node Redis). |
| redis.bundled | object | `{"affinity":{},"enabled":true,"image":{"pullPolicy":"IfNotPresent","repository":"redis","tag":"7.2"},"livenessProbe":{"initialDelaySeconds":30,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1},"nodeSelector":{},"pdb":{},"persistence":{"accessModes":["ReadWriteOnce"],"annotations":{},"enabled":false,"existingClaim":"","size":"1Gi","storageClassName":""},"podAnnotations":{},"podSecurityContext":{},"readinessProbe":{"initialDelaySeconds":5,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1},"resources":{},"securityContext":{},"startupProbe":{"failureThreshold":30,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1},"tolerations":[],"topologySpreadConstraints":[]}` | Bundled single-node Redis instance (intended for development, evaluation, and simple self-contained installs; disable and set `redis.dsn` or `redis.existingSecret` for production). Keep defaults in sync with `logfire.redis.bundledDefaults` in `templates/_helpers-values.tpl`. |
| redis.bundled.affinity | object | `{}` | Affinity for the bundled Redis pod. |
| redis.bundled.enabled | bool | `true` | Deploy Redis as part of this chart. |
| redis.bundled.image | object | `{"pullPolicy":"IfNotPresent","repository":"redis","tag":"7.2"}` | Redis image configuration |
| redis.bundled.image.pullPolicy | string | `"IfNotPresent"` | Redis image pull policy |
| redis.bundled.image.repository | string | `"redis"` | Redis image repository |
| redis.bundled.image.tag | string | `"7.2"` | Redis image tag |
| redis.bundled.livenessProbe | object | `{"initialDelaySeconds":30,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1}` | Redis liveness probe. Override or set to null to disable. |
| redis.bundled.nodeSelector | object | `{}` | Node selector for the bundled Redis pod. |
| redis.bundled.pdb | object | `{}` | PodDisruptionBudget override for the bundled Redis pod. Defaults to minAvailable: 1 when empty. Example:   maxUnavailable: 0 |
| redis.bundled.persistence | object | `{"accessModes":["ReadWriteOnce"],"annotations":{},"enabled":false,"existingClaim":"","size":"1Gi","storageClassName":""}` | Persistence for the bundled Redis data directory. This improves recovery across pod restarts but does not make Redis highly available. |
| redis.bundled.podAnnotations | object | `{}` | Pod annotations for the bundled Redis pod. Example:   cluster-autoscaler.kubernetes.io/safe-to-evict: "false" |
| redis.bundled.podSecurityContext | object | `{}` | Pod SecurityContext for the bundled Redis pod. Merged over the chart-wide `podSecurityContext` and a default of `fsGroup: 999` with `fsGroupChangePolicy: OnRootMismatch`, so the non-root Redis user can write a fresh data volume. |
| redis.bundled.readinessProbe | object | `{"initialDelaySeconds":5,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1}` | Redis readiness probe. Override or set to null to disable. |
| redis.bundled.resources | object | `{}` | Resource requests/limits. Supports the chart shorthand, for example:   cpu: "100m"   memory: "128Mi" or native requests/limits. |
| redis.bundled.securityContext | object | `{}` | Container SecurityContext for the bundled Redis container. Merged over the chart-wide `securityContext` and the image defaults: uid and gid 999, all capabilities dropped, no privilege escalation, the `RuntimeDefault` seccomp profile, and a read-only image root. |
| redis.bundled.startupProbe | object | `{"failureThreshold":30,"periodSeconds":10,"tcpSocket":{"port":"redis"},"timeoutSeconds":1}` | Redis startup probe. Override or set to null to disable. |
| redis.bundled.tolerations | list | `[]` | Tolerations for the bundled Redis pod. |
| redis.bundled.topologySpreadConstraints | list | `[]` | Topology spread constraints for the bundled Redis pod. |
| redis.dsn | string | `"redis://logfire-redis:6379"` | Redis DSN for the shared role and live-tail DSN. Ignored when `redis.existingSecret.enabled` is true. Change if using an external Redis instance. |
| redis.existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | User-provided Secret containing the Redis DSNs, one key per role:   - `sharedDsn`  shared caches, the generic `REDIS_DSN` of every service, and                 the arq queues (`WORKER_REDIS_DSN`, `BACKEND_REDIS_DSN`)  - `tailDsn`    Fusionfire live-tail registration (`FF_REDIS_TAIL_DSN`)  - `tokenDsn`   auth token caches  - `usageDsn`   usage, autocomplete, and rate limiting data  The chart reads the DSNs only from a Secret, so a password never reaches a ConfigMap or a plain env value. When `enabled` is false the chart creates its own Secret from `redis.dsn`, `redis.token.dsn` and `redis.usage.dsn`. |
| redis.existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| redis.existingSecret.enabled | bool | `false` | Set to true to use an existing Secret (recommended for Argo CD users). |
| redis.existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| redis.token | object | `{"dsn":"","prefix":""}` | Redis settings for auth token caches. Empty DSN falls back to `redis.dsn`. Use a prefix only when sharing one Redis instance with other data. |
| redis.token.dsn | string | `""` | Redis DSN for auth token caches. |
| redis.token.prefix | string | `""` | Key prefix for auth token cache keys. |
| redis.usage | object | `{"dsn":"","prefix":""}` | Redis settings for usage, autocomplete, and rate limiting data. Empty DSN falls back to `redis.dsn`. Use a prefix only when sharing one Redis instance with other data. |
| redis.usage.dsn | string | `""` | Redis DSN for usage, autocomplete, and rate limiting data. |
| redis.usage.prefix | string | `""` | Key prefix for usage keys. |
| redisDsn | string | nil (falls back to `redis.dsn`) | @deprecated Use `redis.dsn` instead (will be removed in 0.17.0). |
| redisSecret | object | `{"annotations":{},"enabled":false,"name":""}` | @deprecated Use `redis.existingSecret` instead (will be removed in 0.17.0). |
| releaseVersion | string | `"v2026-11-27.03"` | Platform release tag reported to API clients in the `Logfire-Version` response header, for example `v2026-09-15.01`. Set this when releasing a chart built from a platform release so clients can tell which release an instance runs. When empty, workloads report their image identity, which clients treat as an unknown version. |
| revisionHistoryLimit | int | `2` | Number of deployment revisions to keep. See: https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#clean-up-policy) May be set to 0 when using a GitOps workflow. |
| rustfs | object | `{"auth":{"accessKey":"logfire-rustfs","secretKey":"logfire-rustfs"},"bucket":"logfire","image":{"pullPolicy":"","repository":"rustfs/rustfs","tag":"1.0.0"},"persistence":{"enabled":true,"existingClaim":"","size":"32Gi","storageClassName":""},"podSecurityContext":{},"resources":{"limits":{"memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}},"securityContext":{}}` | RustFS configuration (only used when `dev.deployRustfs` is true) |
| rustfs.auth | object | `{"accessKey":"logfire-rustfs","secretKey":"logfire-rustfs"}` | Root credentials. The chart stores them in the Secret `logfire-rustfs`, and the workloads read them from there unless `objectStore.env` sets `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY`. |
| rustfs.bucket | string | `"logfire"` | Bucket that RustFS creates at startup when `objectStore.uri` is not an `s3://` URI. With an `s3://` `objectStore.uri`, the bucket in the URI is used. |
| rustfs.image.pullPolicy | string | `""` | RustFS image pull policy. Defaults to `image.pullPolicy` when unset. |
| rustfs.image.repository | string | `"rustfs/rustfs"` | RustFS image repository |
| rustfs.image.tag | string | `"1.0.0"` | RustFS image tag |
| rustfs.persistence.enabled | bool | `true` | Store data on a PersistentVolumeClaim. Set false to use an emptyDir. |
| rustfs.persistence.existingClaim | string | `""` | Existing PersistentVolumeClaim to use in place of a chart-managed claim |
| rustfs.persistence.size | string | `"32Gi"` | Size of the chart-managed claim |
| rustfs.persistence.storageClassName | string | `""` | Storage class for the chart-managed claim. Defaults to `defaultStorageClassName`. |
| rustfs.podSecurityContext | object | `{}` | Pod SecurityContext for the RustFS pod. Merged over the chart-wide `podSecurityContext` and a default of `fsGroup: 10001`. |
| rustfs.resources | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}}` | Resource requests and limits for the RustFS container |
| rustfs.securityContext | object | `{}` | Container SecurityContext for the RustFS container. Merged over the chart-wide `securityContext` and the image defaults: uid and gid 10001, all capabilities dropped, no privilege escalation, the `RuntimeDefault` seccomp profile, and a read-only image root with the `/data` and `/logs` emptyDirs writable. |
| securityContext | object | `{}` | Container SecurityContext (https://kubernetes.io/docs/tasks/configure-pod-container/security-context/#set-the-security-context-for-a-container) See: https://kubernetes.io/docs/reference/kubernetes-api/workload-resources/pod-v1/#security-context-1 for details Chart-owned containers (the Python, Fusionfire, gateway, and frontend images) and HAProxy merge this context over chart defaults: the image's verified identity, `allowPrivilegeEscalation: false`, all capabilities dropped, the `RuntimeDefault` seccomp profile, and a read-only root. The bundled third-party containers (Redis, Dex, RustFS, MailDev, and the OTel collector) merge it over the same portable controls with their own verified identities. A per-workload `<workload>.securityContext` merges over both layers, for example `logfire-backend.securityContext` or `logfire-dex.securityContext`. Set a field to `null` to clear it, for example `runAsUser: null` for OpenShift, or set `readOnlyRootFilesystem: false` to restore a writable root. |
| serviceAccount | object | `{"annotations":{},"create":false,"name":""}` | ServiceAccount configuration |
| serviceAccount.annotations | object | `{}` | Annotations to add to the ServiceAccount (e.g., for IAM roles) Example for AWS IRSA:   annotations:     eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/my-role Example for GCP Workload Identity:   annotations:     iam.gke.io/gcp-service-account: my-sa@my-project.iam.gserviceaccount.com |
| serviceAccount.create | bool | `false` | Create a ServiceAccount |
| serviceAccount.name | string | `""` | Name of the ServiceAccount. If not set and create is true, a name is generated using the fullname template. If create is false and this is not set, the default ServiceAccount is used. |
| sizingPreset | string | `""` | Workload sizing preset. Leave empty to skip preset sizing, or set to `large`, `standard`, `small`, or `tiny` to apply built-in customer sizing defaults. |
| smtp.caBundle | object | `{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""}}` | CA bundle (PEM) that verifies the SMTP server certificate, for a relay signed by an internal CA. Provide exactly one of existingConfigMap or existingSecret, in the release namespace. `logfire-task-runner` and `logfire-worker` trust these certificates in addition to the system trust store. `trustedCaBundle` does the same for these and the other workloads that connect to Redis, so prefer it for new installs. |
| smtp.fromAddress | string | `nil` | Sender address of every email Logfire sends (`From` and SMTP envelope sender), such as `logfire@example.com`. Required when `smtp.host` is set. Use an address on a domain that your SMTP server may send for. Logfire does not send email as `pydantic.dev` from a self-hosted install. |
| smtp.fromName | string | `nil` | Sender display name of every email Logfire sends. If it is not set, the name is `Pydantic Logfire`. |
| smtp.host | string | `nil` | SMTP server hostname |
| smtp.password | string | `nil` | SMTP password. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| smtp.port | int | `25` | SMTP server port |
| smtp.useTls | bool | `false` | Use implicit TLS from the first byte, for SMTPS ports such as 465. If it is false, Logfire connects in plaintext and upgrades with STARTTLS whenever the server offers it, which is what a port 25 or 587 relay expects. |
| smtp.use_tls | string | nil (falls back to `smtp.useTls`) | @deprecated Use `smtp.useTls` instead (will be removed in 0.17.0). |
| smtp.username | string | `nil` | SMTP username. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). Leave both username and password unset for a relay that does not use authentication; set both or neither. |
| smtp.validateCerts | bool | `nil` | Verify the SMTP server certificate. If it is not set, Logfire verifies it. Setting it to false sends email, including password reset links, over a connection open to interception. Prefer `smtp.caBundle` for a relay signed by an internal CA. |
| smtp.validate_certs | string | nil (falls back to `smtp.validateCerts`) | @deprecated Use `smtp.validateCerts` instead (will be removed in 0.17.0). |
| sourceMaps | object | `{"enabled":false}` | Source maps feature configuration. Use `logfire-source-maps` for per-workload Kubernetes overrides (replicas, resources, autoscaling, etc.). Off by default. When enabled, `logfire-source-maps` is deployed and Fusionfire ingest receives `FF_SOURCE_MAPS_URL`. |
| sourceMaps.enabled | bool | `false` | Enable the source-maps service. |
| telemetry | object | `{"collector":{"debug":{"enabled":false},"exporter":{"endpoint":"http://logfire-ff-ingest:8012","headers":{},"sending_queue":{"batch":{"flush_timeout":"1s","max_size":4194304,"min_size":1048576,"sizer":"bytes"}},"tls":{"insecure":true}},"extraExporters":{},"extraPipelines":{},"extraProcessors":{},"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib","tag":"0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"},"prometheus":{"add_metric_suffixes":false,"delta_to_cumulative":true,"enable_open_metrics":true,"enabled":false,"endpoint":"0.0.0.0","max_stale":"5m","max_streams":10000,"metric_expiration":"180m","port":9090,"resource_to_telemetry_conversion":{"enabled":true},"send_timestamp":true,"translation_strategy":""},"queueStorage":{"enabled":true,"ephemeralStorageLimit":"5Gi","ephemeralStorageRequest":"512Mi","fsync":false,"maxSizeBytes":536870912,"sizeLimit":"4Gi"},"selfMetrics":{"enabled":true},"selfMetricsPort":8888,"sendingQueueBytes":67108864,"serviceAccount":{"annotations":{}}},"resourceAttributes":{},"traceSampleRatio":0.05}` | Internal telemetry configuration for Logfire workloads and the bundled OpenTelemetry Collector. Use `logfire-otel-collector` for per-workload Kubernetes overrides (replicas, resources, env, etc.). |
| telemetry.collector | object | `{"debug":{"enabled":false},"exporter":{"endpoint":"http://logfire-ff-ingest:8012","headers":{},"sending_queue":{"batch":{"flush_timeout":"1s","max_size":4194304,"min_size":1048576,"sizer":"bytes"}},"tls":{"insecure":true}},"extraExporters":{},"extraPipelines":{},"extraProcessors":{},"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib","tag":"0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"},"prometheus":{"add_metric_suffixes":false,"delta_to_cumulative":true,"enable_open_metrics":true,"enabled":false,"endpoint":"0.0.0.0","max_stale":"5m","max_streams":10000,"metric_expiration":"180m","port":9090,"resource_to_telemetry_conversion":{"enabled":true},"send_timestamp":true,"translation_strategy":""},"queueStorage":{"enabled":true,"ephemeralStorageLimit":"5Gi","ephemeralStorageRequest":"512Mi","fsync":false,"maxSizeBytes":536870912,"sizeLimit":"4Gi"},"selfMetrics":{"enabled":true},"selfMetricsPort":8888,"sendingQueueBytes":67108864,"serviceAccount":{"annotations":{}}}` | OpenTelemetry Collector configuration. Keep defaults in sync with `logfire.telemetry.collectorDefaults` in `templates/_helpers-values.tpl`. |
| telemetry.collector.debug.enabled | bool | `false` | Emit per-request summaries to collector logs. Enable for troubleshooting; disabled by default to avoid logging every incoming telemetry request. |
| telemetry.collector.exporter | object | `{"endpoint":"http://logfire-ff-ingest:8012","headers":{},"sending_queue":{"batch":{"flush_timeout":"1s","max_size":4194304,"min_size":1048576,"sizer":"bytes"}},"tls":{"insecure":true}}` | exporter configuration for the otlp_http exporter Override these to send telemetry data to a different OTLP-compatible destination. |
| telemetry.collector.exporter.headers | object | `{}` | Exporter headers. The chart moves each string value to the Secret `logfire-otel-collector-exporter-headers`, and the config reads it from an environment variable. These stay in the collector ConfigMap as written: a list of headers, values that are not strings, values that contain `$`, and integers too large for int64. Quote numeric credentials. To keep a value out of the chart values, give the header a Kubernetes `valueFrom`, for example `Authorization: {valueFrom: {secretKeyRef: {name: my-secret, key: authorization}}}`. |
| telemetry.collector.exporter.sending_queue | object | `{"batch":{"flush_timeout":"1s","max_size":4194304,"min_size":1048576,"sizer":"bytes"}}` | Exporter queue overrides. Batching here keeps queue rejection synchronous with OTLP ingestion, so senders can retry refused data. Queue limits measure serialized bytes. The queue capacity still comes from the sizing preset or sendingQueueBytes unless queue_size is explicitly overridden here. Each signal has its own queue and consumers. |
| telemetry.collector.extraExporters | object | `{}` | Additional collector exporters. Chart-owned component names are reserved. The chart writes them into the collector ConfigMap as given, so reference credentials as `${env:VAR}` and set `VAR` in `logfire-otel-collector.env` with a `valueFrom`. See "External secrets and automatic reloads" in the README. |
| telemetry.collector.extraPipelines | object | `{}` | Additional collector pipelines. The chart's existing telemetry pipelines stay unchanged. |
| telemetry.collector.extraProcessors | object | `{}` | Additional collector processors. These only run in pipelines that reference them. |
| telemetry.collector.prometheus.delta_to_cumulative | bool | `true` | Convert delta metrics to cumulative for Prometheus with the alpha `delta_to_cumulative` processor. Runs only when `telemetry.collector.prometheus.enabled` is true. The OTLP pipeline keeps delta metrics unchanged. Each stream must reach the same collector replica. Cumulative state resets when that replica is replaced. Set false to pass metrics through unchanged. |
| telemetry.collector.prometheus.max_stale | string | `"5m"` | Retention of inactive delta-to-cumulative streams. Independent of metric_expiration. |
| telemetry.collector.prometheus.max_streams | int | `10000` | Cap on the delta-to-cumulative stream map. The in-pipeline `memory_limiter` bounds ingress but cannot evict this processor's state, so an unbounded cap lets high-cardinality attributes grow until the collector refuses telemetry. Streams past the cap are dropped, so raise this for high-cardinality scrapes. |
| telemetry.collector.prometheus.resource_to_telemetry_conversion | object | `{"enabled":true}` | OpenTelemetry resource attributes exposed as Prometheus metric labels. Review this deprecated option when upgrading the collector to use resource_constant_labels instead. |
| telemetry.collector.prometheus.translation_strategy | string | `""` | Override the Prometheus exporter `translation_strategy`. When empty it is derived from `add_metric_suffixes`: `UnderscoreEscapingWithoutSuffixes` when false, and `UnderscoreEscapingWithSuffixes` when true. The exporter no longer emits `add_metric_suffixes` (deprecated and ignored by recent collectors); this value drives `translation_strategy`. |
| telemetry.collector.queueStorage | object | `{"enabled":true,"ephemeralStorageLimit":"5Gi","ephemeralStorageRequest":"512Mi","fsync":false,"maxSizeBytes":536870912,"sizeLimit":"4Gi"}` | Disk-backed OTLP queues on a per-pod emptyDir. Survives container restarts, but not pod replacement, rollouts, or eviction. Disable to use memory queues. Storage exhaustion can still lose already-acknowledged records. |
| telemetry.collector.queueStorage.ephemeralStorageLimit | string | `"5Gi"` | Container limit for node-local storage, including queues, compaction, and logs. |
| telemetry.collector.queueStorage.ephemeralStorageRequest | string | `"512Mi"` | Scheduling reservation for node-local storage, including logs. Explicit logfire-otel-collector.resources ephemeral-storage settings take precedence. |
| telemetry.collector.queueStorage.fsync | bool | `false` | Force each database write to stable storage. Off by default, like upstream: process-restart recovery uses the live node filesystem; unclean host failure can lose unsynced writes or corrupt the database. Enabling this adds substantial disk I/O cost. |
| telemetry.collector.queueStorage.maxSizeBytes | int | `536870912` | Per-database limit. There are three signal databases. Keep the volume large enough for all three plus their temporary compaction copies (at least 6x this value). Byte queues require at least 4x payload capacity per database for page/index overhead; this headroom minimum is not a guarantee for arbitrary request shapes or disk failure. |
| telemetry.collector.selfMetrics.enabled | bool | `true` | Forward collector queue, delivery, and receiver metrics to the configured OTLP exporter every 60 seconds. Each pod scrapes only itself. Independent external monitoring is still needed to detect a collector or destination outage. |
| telemetry.collector.selfMetricsPort | int | `8888` | Port for the collector's own Prometheus self-metrics. Must differ from `prometheus.port` (the application exporter), or the collector cannot bind both and fails to start. |
| telemetry.collector.sendingQueueBytes | int | `67108864` | Byte size of the OTLP/HTTP exporter sending queue. The sizing presets set this per profile; this value applies when no sizing preset is used. |
| telemetry.collector.serviceAccount.annotations | object | `{}` | Annotations for the collector's ServiceAccount, for example a Workload Identity binding. |
| telemetry.resourceAttributes | object | `{}` | Additional OTEL resource attributes to stamp onto internal telemetry emitted by Logfire workloads. These are merged on top of the chart defaults and can override them. Example:   deployment.environment.name: prod   service.namespace: logfire |
| telemetry.traceSampleRatio | float | `0.05` | Fraction of new traces that the high-volume workloads keep, from 0 to 1. Spans of a kept trace are all kept. Applies to `logfire-worker`, `logfire-alert-runner`, and the Fusionfire ingest and bcache workloads. |
| tokenRedis | object | `{"dsn":"","prefix":""}` | @deprecated Use `redis.token` instead (will be removed in 0.17.0). |
| tolerations | list | `[]` | Tolerations applied to all workloads |
| topologySpreadConstraints | list | `[]` | topologySpreadConstraints applied to all workloads |
| trustedCaBundle | object | `{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""}}` | CA certificates (PEM) that Logfire workloads trust for outbound TLS, in addition to the system trust store of each image. Use it for a `rediss://` Redis or an SMTP relay whose certificate is signed by a private CA, such as Memorystore with in-transit encryption. Provide exactly one of existingConfigMap or existingSecret, in the release namespace. It applies to every Logfire workload that connects to Redis or sends email. An init container joins the system trust store and these certificates into one file. Python and FusionFire workloads read that file through `SSL_CERT_FILE`, and `logfire-ai-gateway` reads it through `NODE_EXTRA_CA_CERTS`. Public endpoints stay trusted. The pods read the certificates when they start, so restart them after you change the certificates. In-cluster TLS is not affected. |
| usageRedis | object | `{"dsn":"","prefix":""}` | @deprecated Use `redis.usage` instead (will be removed in 0.17.0). |
| variablesApiKey | string | `""` | Client-safe API key used by the frontend to evaluate external managed variables through OFREP. The key is written to the public runtime configuration, so it must only have the `project:read_external_variables` scope. |
| webPush.enabled | bool | `false` | Let users turn on browser push notifications for alerts. Needs the deployment to be served over HTTPS, since browsers register a service worker only on a secure origin. While this is false the settings panel reports push as unavailable. |
| webPush.privateKey | string | `nil` | VAPID private key: 32 bytes of P-256 private scalar, unpadded base64url, as `npx web-push generate-vapid-keys` prints it. Leave empty to have the chart generate one and keep it across upgrades. Can also be a map with valueFrom (e.g., secretKeyRef) that reads your own Secret. Replacing it unregisters every device that had push on, which each browser recovers from by subscribing again on its next visit. |
| webPush.subject | string | `""` | Contact the push service operator can reach you on, a `mailto:` or `https:` URL (RFC 8292). Defaults to `mailto:` and `adminEmail`. |
