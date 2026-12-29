# logfire

![Version: 0.16.8-rc.1](https://img.shields.io/badge/Version-0.16.8--rc.1-informational?style=flat-square) ![AppVersion: 1c878617](https://img.shields.io/badge/AppVersion-1c878617-informational?style=flat-square)

Helm chart for self-hosted Pydantic Logfire

**Self-hosted Logfire is an Enterprise offering that requires a contract and payment.** Contact [sales@pydantic.dev](mailto:sales@pydantic.dev) to discuss a contract and pricing.
The chart source in this repository uses the MIT License, but the Logfire container images are private and need commercial access.

## Install paths

This README is the entry point for this chart version: install commands, core production requirements, `0.15 → 0.16` migration notes, and the full [Values](#values) reference.
Detailed topic guides live in `charts/logfire/docs/` (packaged inside the chart under `docs/` when you run `helm pull --untar`); planning, architecture, SSO examples, and migration runbooks live in the [Logfire self-hosted docs](https://pydantic.dev/docs/logfire/deploy/self-hosted-deployment/overview/).

* **Requirements:** Kubernetes 1.23+ (1.30+ recommended for native `sleep` preStop hooks; Gateway API v1 CRDs when using `gateway.enabled: true`), Helm 3 or Helm 4 (CI tests with Helm 4.2.0).
* **Local evaluation:** use `values.dev.yaml`. It deploys development-grade PostgreSQL, RustFS, and MailDev in-cluster (**not for production**).
* **Production:** start from [values.prod.yaml](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/values.prod.yaml), configure external PostgreSQL, object storage, Redis, DNS/TLS, and SSO, and pick a `sizingPreset`.

## Configuration guides

Shipped inside the chart under `docs/` and version-locked to each chart tag:

| Guide | Topics covered |
| --- | --- |
| [Networking & Istio](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/networking.md) | `public.hostname`, `public.aliases`, `public.intake`, `public.strictHost`, `haproxy.listeners` (3-port listener isolation & verified client IP), `service.trafficDistribution` (zone-aware routing), Gateway API listeners & `sectionName`, Ingress, WebSockets, Istio service mesh (mTLS, native sidecars, CNI, `ServiceEntry`) |
| [Databases, Storage & Sizing](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md) | PostgreSQL 16+ (extensions, owner, TLS/`postgres.caBundle`, post-deploy migrations), Connection poolers (PgBouncer & connection counts), Object storage & bucket settings, Redis / Memorystore for Valkey, Sizing presets & resizing bcache PVCs |
| [Security, TLS & External Secrets](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/security-and-secrets.md) | Argo CD / ExternalSecrets / Stakater Reloader, `valueFrom` credentials, In-cluster HTTPS (`inClusterTls`), Private CA certificates (`trustedCaBundle`), Restricted Pod Security |
| [Authentication & Optional Features](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/features.md) | Dex SSO & sign-in settings, Organization creation & group mappings, Admin bootstrap API keys, AI models, Alert runner (Slack/PagerDuty), Fleet (OpAMP), AI Gateway, Remote MCP |
| [Upgrading & Compatibility Matrix](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/upgrading.md) | Recommended upgrade ladder (`0.12.x` → `0.16.7`), required intermediate stops, rollback boundaries, per-hop checklists, and `existingSecret` key matrix |

## Install the chart

### 1. Add the Helm repository

```sh
helm repo add pydantic https://charts.pydantic.dev/
helm repo update
```

### 2. Create the image pull secret

Logfire images are private. Contact [sales@pydantic.dev](mailto:sales@pydantic.dev) for your `key.json` registry credentials, then create the namespace and pull secret:

```sh
kubectl create namespace logfire
kubectl -n logfire create secret docker-registry logfire-image-key \
  --docker-server=us-docker.pkg.dev \
  --docker-username=_json_key \
  --docker-password="$(cat key.json)" \
  --docker-email=YOUR-EMAIL@example.com
```

Reference it in your values file (`imagePullSecrets: [logfire-image-key]`). If mirroring images to a private registry, keep mirrored image tags aligned with the chart's `appVersion`.

### 3a. Local evaluation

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

Port-forward Logfire (`http://localhost:8080`) and MailDev (`http://localhost:1080`):

```sh
kubectl -n logfire port-forward svc/logfire-service 8080:8080
kubectl -n logfire port-forward svc/logfire-maildev 1080:1080
```

### 3b. Production starter

Start from [values.prod.yaml](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/values.prod.yaml) and confirm:

* `imagePullSecrets` references your registry pull secret.
* `public.hostname` and `public.tls` match your external URL (even when routing outside `ingress.*` or `gateway.*`).
* External PostgreSQL 16+ has `crud`, `ff`, and `dex` databases ready with owner permissions and `btree_gist` / `intarray` allowed.
* Object storage (`objectStore.uri`: `s3://`, `gs://`, or `az://`) has read/write access and versioning/soft-delete disabled.
* Managed Redis (non-cluster) is configured via `redis.bundled.enabled: false` + `redis.dsn` or `redis.existingSecret`.
* A Dex SSO connector is configured (`logfire-dex.config.connectors`), or `auth.passwordLogin: true` + `smtp.*` are set (`values.prod.yaml` disables password login).
* Cluster HPA metrics (`metrics-server`) and a default or explicit `defaultStorageClassName` are available.

```sh
helm upgrade --install logfire pydantic/logfire \
  -f values.prod.yaml \
  --namespace logfire
```

### 4. First access

Read the initial `logfire-meta` frontend access token:

```sh
kubectl -n logfire get secret logfire-meta-frontend-token \
  -o "jsonpath={.data.logfire-meta-frontend-token}" | base64 -d
```

Open `https://<your-hostname>/logfire-meta/logfire-meta#token=<TOKEN>` (or `http://localhost:8080/...` locally), then invite your admin user via **Settings > Invite** with the **Admin** role.

## Core configuration

### Hostnames and exposure

Configure public addressing under `public` (`public.hostname`, optional `public.aliases` / `public.intake`, `public.tls`, `public.strictHost`). The chart applies `public` across app URLs, OAuth, Dex, CORS, CSP, HAProxy, and whichever exposure layer is enabled (`gateway.enabled`, `ingress.enabled`, or an external proxy/tunnel when both are disabled). Every proxy in front of `logfire-service` must forward WebSocket upgrades (`101 Switching Protocols`).

See [Networking & Istio](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/networking.md) for Gateway listeners, `public.intake`, `public.strictHost`, WebSocket annotations, and Istio service mesh setup.

### PostgreSQL

Requires PostgreSQL 16+ with three pre-created databases (`crud`, `ff`, `dex`) owned by their DSN user(s) and extensions `btree_gist` (`crud`, `ff`) and `intarray` (`ff`). Configure `postgres.dsn`, `postgres.ffDsn`, and `logfire-dex.config.storage` (or `postgres.existingSecret`), plus optional `postgres.caBundle` for private PostgreSQL CAs (`PGSSLROOTCERT` and Dex `ssl.caFile`).

See [PostgreSQL](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#postgresql) and [Connection poolers](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#connection-poolers) for post-deploy migrations, PgBouncer transaction/session DSNs, and per-workload connection counts.

### Object storage

Set `objectStore.uri` to `s3://<bucket>`, `gs://<bucket>`, or `az://<container>`. Prefer workload identity (`serviceAccount.annotations`), or pass credentials via `objectStore.env` (using `valueFrom` for GitOps). Disable bucket versioning, soft delete, and age-based lifecycle deletion/tiering rules.

See [Object storage](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#object-storage) and [Bucket settings](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#bucket-settings).

### Redis

Disable the bundled dev Redis (`redis.bundled.enabled: false`) in production and connect a single-endpoint managed Redis 7.2 or Valkey (cluster mode is not supported) via `redis.dsn` or `redis.existingSecret` (keys `sharedDsn`, `tailDsn`, `tokenDsn`, `usageDsn`).

See [Redis](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#redis) (including Memorystore for Valkey and `rediss://` TLS).

### Authentication

Configure sign-in policy under `auth` (`passwordLogin`, `passkeys`, `sessionMaxLifetime`, `passwordlessEmailSignup`, `allowOrganizationCreation`, `groupOrganizationMapping`) and add OIDC/SAML/GitHub connectors under `logfire-dex.config.connectors` with redirect URI `https://<your-hostname>/auth-api/callback`.

See [Authentication & Optional Features](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/features.md#authentication) and the [SSO provider examples](https://pydantic.dev/docs/logfire/deploy/self-hosted-deployment/examples/#sso-provider-examples).

### Sizing

Set `sizingPreset: tiny | small | standard | large` to configure replicas, requests/limits, HPAs, PDBs, and bcache storage consistently; per-workload keys (`logfire-backend`, `logfire-ff-ingest`, `logfire-ff-bcache`, etc.) always override preset defaults.

See [Sizing](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#sizing) for the preset resource table and [Resize bcache storage](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/databases-and-storage.md#resize-bcache-storage) for expanding StatefulSet PVCs.

## Configure SDKs

Create a project write token ([creating write tokens](https://pydantic.dev/docs/logfire/manage/create-write-tokens/)) and point your SDK at your instance:

```python
import logfire

logfire.configure(
    token='<your_logfire_token>',
    advanced=logfire.AdvancedOptions(base_url="https://logfire.example.com"),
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

* See the [self-hosted troubleshooting guide](https://pydantic.dev/docs/logfire/deploy/self-hosted-deployment/troubleshooting/) for common issues and internal logs.
* Verify `imagePullSecrets`, `kubectl get storageclass`, and your object-store bucket permissions.
* For enterprise support, contact [sales@pydantic.dev](mailto:sales@pydantic.dev).

## Optional dev dependencies

The `cert-manager` subchart deploys only when `dev.deployCertManager: true`. The bundled dev Postgres deploys only when `dev.deployPostgres: true` (chart-owned template, not a dependency). Production installs use external PostgreSQL and a separately installed cert-manager when in-cluster TLS uses cert-manager.

| Repository | Name | Version |
|------------|------|---------|
| oci://quay.io/jetstack/charts | cert-manager | v1.19.2 |

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| admin | object | `{"apiKeys":[],"email":"hello@example.dev","existingSecret":{"annotations":{},"enabled":false,"name":""}}` | Initial admin account, credentials Secret, and bootstrap API keys. |
| admin.apiKeys | list | `[]` | Service API keys (not tied to a human user) that the backend creates in the `logfire-meta` organization at startup, for automation that runs before anyone signs in. Each key reads its token from a Secret in the release namespace. See [Admin API keys](https://github.com/pydantic/logfire-helm-chart/blob/main/charts/logfire/docs/features.md#admin-api-keys) for scopes, OIDC trust policy limits, token rules, and rotation. |
| admin.email | string | `"hello@example.dev"` | Starter admin email address |
| admin.existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | Existing Secret with the following keys:  - logfire-admin-password  - logfire-admin-totp-secret  - logfire-admin-totp-recovery-codes (string containing a JSON list) |
| admin.existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| admin.existingSecret.enabled | bool | `false` | Use an existing Secret (recommended for Argo CD users). |
| admin.existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| adminApiKeys | list | `[]` | @deprecated Use `admin.apiKeys` instead (will be removed in 0.17.0). |
| adminEmail | string | nil (falls back to `admin.email`) | @deprecated Use `admin.email` instead (will be removed in 0.17.0). |
| adminSecret | object | `{"annotations":{},"enabled":false,"name":""}` | @deprecated Use `admin.existingSecret` instead (will be removed in 0.17.0). |
| affinity | object | `{}` | Node/Pod affinity applied to all workloads |
| ai.anthropic.apiKey | string | `nil` | Direct Anthropic API key (`ANTHROPIC_API_KEY`). Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.anthropic.baseUrl | string | `nil` | Optional Anthropic API base URL (`ANTHROPIC_BASE_URL`) for custom proxies. |
| ai.azureOpenAi.apiKey | string | `nil` | Azure OpenAI API key. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.azureOpenAi.apiVersion | string | `nil` | Azure OpenAI API version |
| ai.azureOpenAi.endpoint | string | `nil` | Azure OpenAI endpoint |
| ai.bedrock.apiKey | string | `nil` | Amazon Bedrock API key (`AWS_BEARER_TOKEN_BEDROCK`). Optional; omit when using AWS IAM (EKS Pod Identity or IRSA). Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.bedrock.region | string | `nil` | AWS region override for Amazon Bedrock (`AWS_BEDROCK_REGION`), decoupled from S3's `AWS_DEFAULT_REGION`. Optional when `objectStore.env.AWS_DEFAULT_REGION` (or, if unset, the EKS cluster's injected region) already matches your Bedrock region. |
| ai.chatModel | string | `nil` | AI provider+model string for chat-oriented workloads. Falls back to `ai.model` in the application when unset. |
| ai.fastModel | string | `nil` | AI provider+model string for fast workflow model tier (`AI_MODEL_FAST`). Falls back to `ai.reasoningModel` when unset. |
| ai.google.apiKey | string | `nil` | Google Gemini API key (`GOOGLE_API_KEY`, for `google-gla:` models). Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.insightModel | string | `nil` | AI provider+model string for proactive insight scouting (`AI_MODEL_INSIGHT`). Falls back to `ai.chatModel` / `ai.model` when unset. |
| ai.linkifyModel | string | `nil` | AI provider+model string for trace linkification (`AI_MODEL_LINKIFY`). |
| ai.llmJudgeModel | string | `nil` | AI provider+model string for LLM-as-a-judge evaluation workloads. Falls back to `ai.model` in the application when unset. |
| ai.model | string | `nil` | AI provider+model string. Prefix the model with the provider (e.g., `azure:gpt-4o`, `anthropic:claude-sonnet-4-5`, `google-gla:gemini-2.5-pro`, `bedrock:us.anthropic.claude-sonnet-4-5-20250929-v1:0`). Use `openai-chat:<model>` to use the Chat Completions API for OpenAI-compatible endpoints. See https://ai.pydantic.dev/models/ for more information. |
| ai.openAi.apiKey | string | `nil` | OpenAI API key. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| ai.openAi.baseUrl | string | `nil` | OpenAI base URL for custom endpoints (e.g., Azure OpenAI proxy, local models). |
| ai.reasoningModel | string | `nil` | AI provider+model string for reasoning-oriented worker workloads such as workflows. Falls back to `ai.model` in the chart when unset. |
| ai.sqlEditorModel | string | `nil` | AI provider+model string for SQL editor assistance (`AI_MODEL_SQL_EDITOR`). Falls back to `ai.chatModel` / `ai.model` when unset. |
| ai.thoroughModel | string | `nil` | AI provider+model string for thorough workflow model tier (`AI_MODEL_THOROUGH`). Falls back to `ai.reasoningModel` when unset. |
| ai.vertexAi.anthropicBaseUrl | string | `nil` | Anthropic Vertex partner-models API base URL (`ANTHROPIC_VERTEX_BASE_URL`). |
| ai.vertexAi.anthropicProjectId | string | `nil` | GCP project ID for Anthropic Vertex models (`ANTHROPIC_VERTEX_PROJECT_ID`). |
| ai.vertexAi.anthropicRegion | string | `nil` | Optional region override for Anthropic Vertex models (`CLOUD_ML_REGION`, e.g., `us` separately from regional `ai.vertexAi.region`). Falls back to `ai.vertexAi.region` when `anthropicProjectId` is set. |
| ai.vertexAi.multiRegionLocation | string | `nil` | Vertex AI multi-region location (`GOOGLE_CLOUD_MULTI_REGION_LOCATION`) for models offered only through US/EU multi-regions. Allowed values are `us` and `eu`. Required for `google-cloud:gemini-3.5-flash` and `google-cloud:gemini-3.8-flash`. Do not use `global` as a data-residency workaround. |
| ai.vertexAi.projectId | string | `nil` | GCP project ID (`GOOGLE_CLOUD_PROJECT`) for Vertex AI models. Optional on GKE with Workload Identity when ADC supplies the project. |
| ai.vertexAi.region | string | `nil` | Vertex AI region (`GOOGLE_CLOUD_LOCATION`) for regionally available models. Required when a configured model or fallback uses a regional `google-cloud:` model. |
| ai.vertexAi.serviceAccountKey | string | `nil` | Service account JSON key (`GOOGLE_VERTEX_SERVICE_ACCOUNT_KEY`) for multi-region Gemini models (such as `google-cloud:gemini-3.5-flash` and `google-cloud:gemini-3.8-flash`) and `google-vertex-openai-chat:` models outside GKE. Regional `google-cloud:` and `anthropic-vertex:` models use Application Default Credentials (GKE Workload Identity or `GOOGLE_APPLICATION_CREDENTIALS`). Can be a plain string or a map with valueFrom (e.g., secretKeyRef). The chart stores a plain string in the Secret `logfire-inline-credentials`. |
| aiGateway | object | `{"allowCustomProviderBaseUrls":true,"awsEnvironmentCredentialsEnabled":false,"blockedUpstreamCidrs":[],"callOutcomeMetricsEnabled":false,"customProviders":[],"enabled":false,"endUserBudgetsEnabled":false,"existingSecret":{"annotations":{},"enabled":false,"name":""},"oauth":{"issuer":"","resourceUrl":""},"proxyTimeout":"600s","routingMetricsEnabled":false}` | AI Gateway feature configuration. Use `logfire-ai-gateway` for per-workload Kubernetes overrides (replicas, resources, autoscaling, etc.). |
| aiGateway.allowCustomProviderBaseUrls | bool | `true` | Allow organizations to configure arbitrary custom provider base URLs in the AI gateway UI/API (`GATEWAY_ALLOW_CUSTOM_PROVIDER_BASE_URLS`). Set to `false` to restrict providers to vendor base URLs. |
| aiGateway.awsEnvironmentCredentialsEnabled | bool | `false` | Allow the AI gateway to authenticate to AWS Bedrock using the pod's IAM / Pod Identity / IRSA credentials (`GATEWAY_AWS_ENVIRONMENT_CREDENTIALS_ENABLED`). |
| aiGateway.blockedUpstreamCidrs | list | `[]` | List of CIDR ranges (or comma-separated string) that AI gateway upstream provider traffic may never reach (`GATEWAY_BLOCKED_UPSTREAM_CIDRS`), e.g. `["169.254.169.254/32"]`. Self-hosted deployments (`ON_PREM=true`) allow private/RFC1918 upstreams by default (e.g. in-cluster vLLM or PrivateLink endpoints), so use this list to block cloud metadata or restricted internal networks. |
| aiGateway.callOutcomeMetricsEnabled | bool | `false` | Enable AI gateway call-outcome metrics (`GATEWAY_CALL_OUTCOME_METRICS_ENABLED`). |
| aiGateway.customProviders | list | `[]` | Optional list of custom `Provider` objects (or JSON array string) merged into genai-prices pricing data (`CUSTOM_PROVIDERS_JSON`). |
| aiGateway.enabled | bool | `false` | Enable the AI gateway service |
| aiGateway.endUserBudgetsEnabled | bool | `false` | Enforce the older end-user budget rules of `0.16.7` and earlier (`GATEWAY_END_USER_BUDGETS_ENABLED`). Budgets on the AI gateway End users tab do not need it. |
| aiGateway.existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | Existing Secret for the AI Gateway with the following keys:  - key (gateway encryption key)  - internalSecret (gateway internal secret) |
| aiGateway.existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| aiGateway.existingSecret.enabled | bool | `false` | Use an existing Secret (recommended for Argo CD users). |
| aiGateway.existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| aiGateway.oauth | object | `{"issuer":"","resourceUrl":""}` | AI gateway OAuth metadata configuration. If left empty, the chart derives self-hosted defaults from the primary Logfire URL:   resourceUrl = <logfire.url>/proxy   issuer      = <logfire.url> |
| aiGateway.oauth.issuer | string | `""` | OAuth authorization server issuer URL used by the AI gateway. |
| aiGateway.oauth.resourceUrl | string | `""` | Public AI gateway resource URL (RFC 8707 audience). |
| aiGateway.proxyTimeout | string | `"600s"` | HAProxy inactivity timeout for public `/proxy` requests to the AI gateway. |
| aiGateway.routingMetricsEnabled | bool | `false` | Enable adaptive-routing per-provider metrics buffering in `logfire-ai-gateway` and flushing in `logfire-worker` (`ROUTING_METRICS_ENABLED`). |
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
| egressProxy | object | `{"url":""}` | Outbound HTTP(S) egress proxy for SSRF-guarded external requests (webhooks, integrations, MCP events, AI tools). Wires `EGRESS_PROXY_URL` into `logfire-backend`, `logfire-worker`, `logfire-task-runner`, and `logfire-remote-mcp`. |
| egressProxy.url | string | `""` | Proxy URL (e.g. `http://egress-proxy:3128`). Accepts a plain string or a `valueFrom` map (for credentials stored in a Secret). |
| existingGatewaySecret | object | `{"annotations":{},"enabled":false,"name":""}` | @deprecated Use `aiGateway.existingSecret` instead (will be removed in 0.17.0). |
| existingSecret | object | `{"annotations":{},"enabled":false,"name":""}` | Existing Secret with the following keys:  - logfire-dex-client-secret  - logfire-encryption-key  - logfire-meta-write-token  - logfire-meta-frontend-token  - logfire-jwt-secret  - logfire-unsubscribe-secret  - logfire-mcp-oauth-client-secret  - logfire-web-push-vapid-key (only when webPush.enabled is true and webPush.privateKey does    not set valueFrom)  - logfire-slack-client-secret and logfire-slack-signing-secret (only when    integrations.slack.clientId is set, for each one that does not set valueFrom)  - logfire-fleet-transport-token (only when fleet.enabled is true; at least 32 characters)  - logfire-fleet-transport-rotating-token (optional, at least 32 characters; accepted alongside    logfire-fleet-transport-token by logfire-fleet-control during zero-downtime rotation) |
| existingSecret.annotations | object | `{}` | Optional workload annotations for external Secret reload controllers.    Rendered on workloads that consume this existing Secret; not applied to Secret metadata.    Per-workload `annotations` override duplicate keys. |
| existingSecret.enabled | bool | `false` | Use an existing Secret (recommended for Argo CD users). |
| existingSecret.name | string | `""` | Name of the Kubernetes Secret resource. |
| extraObjects | list | `[]` | Additional Kubernetes objects to render with this release. Templating is supported. |
| fleet | object | `{"drainSeconds":30,"enabled":false,"opampUrl":""}` | Fleet: manage OpenTelemetry Collectors, Logfire SDKs and the Kubernetes Operator from Logfire over OpAMP. Enabling it deploys `logfire-opamp` and `logfire-fleet-control`, routes the `/v1/opamp` WebSocket to `logfire-opamp`, and turns on the Fleet pages and API. Set `replicas`, `resources`, `autoscaling` and scheduling under `logfire-opamp` and `logfire-fleet-control` as for any workload. |
| fleet.drainSeconds | int | `30` | Seconds `logfire-opamp` spends draining connected agents on shutdown (`OPAMP_DRAIN_SECONDS`). Also derives `minReadySeconds`, `SHUTDOWN_GRACE_SECONDS`, and `terminationGracePeriodSeconds` so a rolling restart spreads reconnects across surviving pods. Increase (for example 120–300) for large fleets. Allowed range: 5 to 600. |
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
| grpcIngest | object | `{"appProtocol":"","enabled":false,"filters":null,"ingressAnnotations":{}}` | OTLP/gRPC ingest support. When enabled, `logfire-service` gets a dedicated HTTP/2 listener on port 8444 that proxies OTLP/gRPC (traces, metrics, logs) to the ingest pods, and the chart-managed Ingress / HTTPRoute (whichever is enabled) routes the OTLP collector gRPC methods to that port (for both UI hostnames and `public.intake` hostnames). gRPC needs HTTP/2 end to end: whatever fronts `logfire-service` must be able to forward HTTP/2 to the gRPC port. With ingress-nginx the chart sets the `backend-protocol` annotation automatically; other controllers may need extra configuration (e.g. a BackendTLSPolicy when `inClusterTls.enabled` is true). SDKs then only need `OTEL_EXPORTER_OTLP_PROTOCOL=grpc` pointed at the regular public endpoint; no extra port or path. |
| grpcIngest.appProtocol | string | "" (auto) | `appProtocol` set on the gRPC port of the `logfire-service` Service, used by Gateway/Ingress controllers and service meshes to select the backend protocol. Defaults to `kubernetes.io/h2c` (cleartext HTTP/2), or `tls` when `inClusterTls.enabled` is true (Istio-safe; set `HTTP2` on controllers such as GKE Gateway that map `HTTP2` to HTTP/2 over TLS). |
| grpcIngest.filters | string | nil (inherit the gRPC-safe subset of gateway.filters) | Filters for the gRPC HTTPRoute rule (only used when `gateway.enabled` is true). When unset, the main route inherits `gateway.filters` minus URLRewrite and RequestRedirect, which would rewrite or redirect the OTLP RPC method paths and break exports. An explicit list (even `[]`) takes full control and also applies to the gRPC rule on `logfire-intake-httproute`. |
| grpcIngest.ingressAnnotations | object | `{}` | Annotations for the dedicated gRPC Ingress resource (only rendered when `ingress.enabled` is true). The gRPC Ingress inherits `ingress.annotations` minus conflicting singleton/rewrite annotations (`cert-manager.io/*`, `kubernetes.io/tls-acme`, `nginx.ingress.kubernetes.io/rewrite-target`, `nginx.ingress.kubernetes.io/use-regex`). Keys set here take precedence over both inherited and automatic annotations; set a key to `null` to remove it. |
| haproxy | object | See below | HAProxy image and tuning configuration (used by `logfire-service`) |
| haproxy.accessLogSampling | string | `"1:1000"` | Sampling ratio for successful (2xx/3xx) HAProxy access logs, e.g. `"1:1000"`. HTTP 4xx and 5xx responses are always logged unsampled; gRPC application errors returning HTTP 200 with a `grpc-status` trailer remain sampled at `info`. Set to `""` to log every request unsampled. |
| haproxy.hardStopAfterSeconds | int | `60` | Maximum seconds HAProxy waits for in-flight requests to drain after receiving `SIGUSR1` (`global.hard-stop-after`). HAProxy exits immediately once active sessions reach zero. |
| haproxy.image | object | `{"pullPolicy":"IfNotPresent","repository":"haproxy","tag":"3.4.9"}` | HAProxy container image configuration. |
| haproxy.listeners | object | See below | Opt-in 3-port HAProxy listener isolation (`:8080` internal, `:8081` public L7 load balancer, `:8082` private L4/NLB/PrivateLink) with header stripping and `X-Logfire-Verified-Client-Ip` normalization on HTTP listeners. Disabled by default (zero diff on existing installs). |
| haproxy.listeners.enabled | bool | `false` | Enable 3-port listener isolation and `X-Logfire-Verified-Client-Ip` normalization. Lock access to the public (`:8081`) and private (`:8082`) ports (and `:8080` when `internal.clientIpMode: header` is enabled) with a `NetworkPolicy` so in-cluster pods cannot send forged forwarding headers to trusted listeners. |
| haproxy.listeners.internal | object | See below | Internal / in-cluster HTTP listener (`:8080`, default `logfire-service` port). |
| haproxy.listeners.internal.clientIpMode | string | `"strip"` | Client IP handling mode on the `:8080` internal listener: - `strip`: unconditionally delete `X-Logfire-Verified-Client-Ip` and external edge headers   so in-cluster callers and port-forwards cannot spoof a verified client IP. - `header`: copy a single IP from `internal.headerName` (for example when fronting `:8080`   with a trusted proxy or tunnel). Pair with a `NetworkPolicy` restricting `:8080` to that   trusted proxy or tunnel. |
| haproxy.listeners.internal.headerName | string | `""` | Request header name to read when `internal.clientIpMode: header`. |
| haproxy.listeners.private | object | See below | Private L4 load balancer / PrivateLink HTTP listener (`:8082`). |
| haproxy.listeners.private.acceptProxy | bool | `false` | Enable HAProxy `accept-proxy` (PROXY protocol v1/v2) on the private listener bind. |
| haproxy.listeners.private.clientIpMode | string | `"strip"` | Client IP handling mode on the private L4 listener: - `strip`: disable `option forwardfor` on this listener and unconditionally delete   `X-Forwarded-For`, `X-Real-IP`, and `X-Logfire-Verified-Client-Ip` (for L4 LBs such as   PrivateLink NLBs without client IP preservation). - `src`: strip incoming `X-Forwarded-For`, stamp `X-Logfire-Verified-Client-Ip` from   `%[src]` (the TCP peer or PROXY protocol v2 source address when `acceptProxy: true`),   and let `option forwardfor` append `%[src]`. |
| haproxy.listeners.private.enabled | bool | `true` | Enable the dedicated private L4 listener (exposed on `logfire-service` as `http-private`). |
| haproxy.listeners.private.port | int | `8082` | Container and Service port for the private L4 listener. |
| haproxy.listeners.public | object | See below | Public L7 load balancer HTTP listener (`:8081`). |
| haproxy.listeners.public.acceptProxy | bool | `false` | Enable HAProxy `accept-proxy` (PROXY protocol v1/v2) on the public listener bind. Warning: chart-managed `Ingress` and `HTTPRoute` resources target this port, and many controllers do not send PROXY headers by default; enable only when every caller on this port sends PROXY protocol headers. |
| haproxy.listeners.public.clientIpMode | string | `"xff"` | Client IP extraction mode on the public listener: - `xff`: extract from `X-Forwarded-For` at `xffHopIndex` (`-1` for a single L7 LB such as   AWS ALB; `-2` for a two-hop L7 proxy chain). - `header`: extract a single IP from a proxy-overwritten header named by `headerName`   (rejecting comma-separated or duplicate header values). - `src`: derive from the TCP peer (or PROXY protocol) address `%[src]` and strip incoming   `X-Forwarded-For`. |
| haproxy.listeners.public.edgeToken | object | See below | Optional shared-secret edge token gate on the public HTTP listener (`:8081`). When `sha256Digests` is non-empty, HTTP requests whose `headerName` header does not match one of the SHA-256 hex digests receive `403` (except on `exemptPaths`). Applies to HTTP listeners only; `grpc-in` (`:8444`) strips spoofable headers without enforcing `edgeToken` so in-cluster gRPC callers keep working. The header is always stripped before forwarding. |
| haproxy.listeners.public.edgeToken.exemptPaths | list | `["/health"]` | Exact request paths exempt from edge-token enforcement (e.g. LB target health checks). |
| haproxy.listeners.public.edgeToken.headerName | string | `"X-Logfire-Edge-Token"` | Header carrying the edge token (stripped unconditionally on all listeners when set). |
| haproxy.listeners.public.edgeToken.sha256Digests | list | `[]` | List of 64-character hex SHA-256 digests of accepted edge tokens. Leave empty to disable HAProxy-level enforcement while still stripping `headerName`. |
| haproxy.listeners.public.enabled | bool | `true` | Enable the dedicated public L7 listener. |
| haproxy.listeners.public.headerName | string | `""` | Request header name to read when `public.clientIpMode: header`. |
| haproxy.listeners.public.port | int | `8081` | Container and Service port for the public L7 listener. |
| haproxy.listeners.public.service | object | See below | Optional dedicated Kubernetes Service (`logfire-service-public`) targeting only the public listener port so external LB/WAF backend policies stay isolated from internal and private traffic on `logfire-service`. When `false`, the public port is added to `logfire-service` instead. |
| haproxy.listeners.public.service.annotations | object | `{}` | Extra annotations applied to the dedicated public Service. |
| haproxy.listeners.public.service.enabled | bool | `true` | Render the dedicated public Kubernetes Service. |
| haproxy.listeners.public.service.name | string | `"logfire-service-public"` | Name of the dedicated public Kubernetes Service (must differ from `logfire-service`). |
| haproxy.listeners.public.service.trafficDistribution | string | nil (inherits `logfire-service.service.trafficDistribution`, then `service.trafficDistribution`) | Optional `spec.trafficDistribution` override for the dedicated public Service. Inherits `logfire-service.service.trafficDistribution` (and then `service.trafficDistribution`) when unset (`null`); set to `""` to opt the dedicated public Service out of inherited defaults. |
| haproxy.listeners.public.xffHopIndex | int | `-1` | Negative 1-based occurrence index in `X-Forwarded-For` when `clientIpMode: xff` (integer between `-10` and `-1`: `-1` = rightmost entry, `-2` = second from right). Positive indices read attacker-controlled leftmost entries and values below `-10` are rejected by HAProxy. |
| haproxy.listeners.stripHeaders | list | `["CF-Connecting-IP","CF-IPCountry","Forwarded","True-Client-IP","X-Client-IP","X-Logfire-Edge-Token"]` | Spoofable client, geo, and edge headers stripped unconditionally on every HAProxy listener (HTTP and gRPC) before forwarding upstream. `X-Logfire-Verified-Client-Ip` and `public.edgeToken.headerName` are always stripped automatically as well. |
| haproxy.maxconn | int | `10000` | Maximum concurrent connections (`global.maxconn`). |
| haproxy.nbthread | string | `""` | Number of HAProxy worker threads (`global.nbthread`). Leave empty to auto-derive from the effective `logfire-service` CPU limit/request (rounded up, clamped to `2..8`, default `2`) so HAProxy never spawns one thread per host core on large nodes. |
| haproxy.podSecurityContext | object | `{}` | Pod SecurityContext for the HAProxy pod. Defaults to the chart-wide `podSecurityContext`. |
| haproxy.preStopSleepSeconds | int | `15` | Seconds the `logfire-service` container sleeps in its `preStop` hook before HAProxy receives `SIGUSR1` and closes listening sockets. Gives Kubernetes `EndpointSlice` consumers (GKE NEG, AWS ALB, `kube-proxy`) time to stop sending new connections. Set to `0` to disable the hook. Native `preStop.sleep` hooks require Kubernetes `1.30+`. |
| haproxy.securityContext | object | `{}` | Container SecurityContext for the HAProxy proxies. The chart default pins the numeric identity the image already uses, so the kubelet can verify `runAsNonRoot`, applies the portable controls (no privilege escalation, all capabilities dropped, `RuntimeDefault` seccomp), and makes the image root read-only. The chart-wide `securityContext` merges over that default and this value merges over both; set a field to `null` to clear it. HAProxy writes no file outside its mounts, so it needs no scratch volume. |
| haproxy.terminationGracePeriodSeconds | int | `90` | Seconds Kubernetes waits before forcefully killing a terminating `logfire-service` pod. Covers `preStopSleepSeconds` plus `hardStopAfterSeconds` with a safety margin, and is floored in the template to `preStopSleepSeconds + hardStopAfterSeconds + 5` so `--reuse-values` upgrades from older releases never get SIGKILLed mid-drain. |
| hooksAnnotations | string | `nil` | Custom annotations for migration Jobs (uncomment as needed, e.g., with Argo CD hooks) |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| imagePullSecrets | list | `[]` | Image pull secrets used by all pods |
| inClusterTls | object | `{"caBundle":{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""}},"certs":{"certManager":{"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""},"privateKey":{"algorithm":"RSA","size":2048}},"mode":"existingSecrets"},"enabled":false,"httpsPort":8443,"secretNamePrefix":"","waitImage":{"pullPolicy":"","repository":"curlimages/curl","tag":"8.12.1"}}` | Enable full in-cluster HTTPS with certificate verification. This is independent from `ingress.tls` / `gateway.tls`.  NOTE: Implementation is incremental; see the README's "In-cluster HTTPS" section for usage notes. |
| inClusterTls.caBundle | object | `{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""}}` | CA bundle used by clients (HAProxy and other workloads) to verify service certificates. Required when: - certs.mode=existingSecrets - certs.mode=certManager with a non-empty certs.certManager.issuerRef.name (custom issuer) Optional when: - certs.mode=certManager with an empty issuerRef.name (chart-managed namespaced Issuer + CA) Provide exactly one of existingConfigMap or existingSecret. The referenced resource must exist in the same namespace as this Helm release. |
| inClusterTls.certs | object | `{"certManager":{"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""},"privateKey":{"algorithm":"RSA","size":2048}},"mode":"existingSecrets"}` | Certificate provisioning for in-cluster TLS. certs.mode=certManager requires cert-manager CRDs to be installed in the cluster. (Helm will fail fast if cert-manager.io/v1 is not available, unless dev.deployCertManager=true.) |
| inClusterTls.certs.certManager | object | `{"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""},"privateKey":{"algorithm":"RSA","size":2048}}` | Settings only used when certs.mode=certManager |
| inClusterTls.certs.certManager.issuerRef | object | `{"group":"cert-manager.io","kind":"Issuer","name":""}` | IssuerRef used to issue service certificates. If name is empty, the chart will create a namespaced Issuer + CA (dev-friendly default). |
| inClusterTls.certs.certManager.privateKey | object | `{"algorithm":"RSA","size":2048}` | Private key configuration for cert-manager Certificates. Defaults to RSA 2048 for backwards compatibility with existing installs (`rotationPolicy: Never`), including Argo CD / `helm template` upgrades where Helm `lookup` is disabled. Fresh installs can opt into `algorithm: ECDSA, size: 256` for faster TLS handshakes. |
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
| integrations.gcp.delegatePrincipal | string | `""` | Optional first-hop delegate principal impersonated by `logfire-backend` (`INTEGRATION_GCP_DELEGATE_PRINCIPAL`). |
| integrations.gcp.sourcePrincipal | string | `""` | GCP service-account principal customers grant impersonation to (`INTEGRATION_GCP_SOURCE_PRINCIPAL`). |
| integrations.github.appId | string | `""` | Numeric ID of the GitHub App (`INTEGRATION_GITHUB_APP_ID`) on `logfire-backend` and `logfire-worker`. |
| integrations.github.appSlug | string | `""` | Slug of the GitHub App (`INTEGRATION_GITHUB_APP_SLUG`) used to build install URLs. |
| integrations.github.clientId | string | `""` | GitHub App OAuth client ID (`INTEGRATION_GITHUB_APP_CLIENT_ID`) on `logfire-backend`. |
| integrations.github.clientSecret | string | `nil` | GitHub App OAuth client secret (`INTEGRATION_GITHUB_APP_CLIENT_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.github.privateKey | string | `nil` | RSA PEM private key of the GitHub App (`INTEGRATION_GITHUB_APP_PRIVATE_KEY`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.github.webhookSecret | string | `nil` | GitHub App webhook signing secret (`INTEGRATION_GITHUB_APP_WEBHOOK_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.githubWrite.appId | string | `""` | Numeric ID of the write-capable GitHub App (`INTEGRATION_GITHUB_WRITE_APP_ID`) on `logfire-backend`. |
| integrations.githubWrite.appSlug | string | `""` | Slug of the write-capable GitHub App (`INTEGRATION_GITHUB_WRITE_APP_SLUG`). |
| integrations.githubWrite.clientId | string | `""` | OAuth client ID of the write-capable GitHub App (`INTEGRATION_GITHUB_WRITE_APP_CLIENT_ID`). |
| integrations.githubWrite.clientSecret | string | `nil` | OAuth client secret of the write-capable GitHub App (`INTEGRATION_GITHUB_WRITE_APP_CLIENT_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.githubWrite.privateKey | string | `nil` | RSA PEM private key of the write-capable GitHub App (`INTEGRATION_GITHUB_WRITE_APP_PRIVATE_KEY`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.githubWrite.webhookSecret | string | `nil` | Webhook signing secret of the write-capable GitHub App (`INTEGRATION_GITHUB_WRITE_APP_WEBHOOK_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.notion.clientId | string | `""` | Notion public integration OAuth client ID (`INTEGRATION_NOTION_CLIENT_ID`) on `logfire-backend`. |
| integrations.notion.clientSecret | string | `nil` | Notion public integration OAuth client secret (`INTEGRATION_NOTION_CLIENT_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.pagerduty.appId | string | `""` | ID of a PagerDuty App with Events Integration enabled. Sets `INTEGRATION_PAGERDUTY_APP_ID` on `logfire-backend`. |
| integrations.slack.clientId | string | `""` | Client ID of your own Slack App. Setting it turns on Slack App channels. |
| integrations.slack.clientSecret | string | `nil` | Client secret of your Slack App. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). With `existingSecret`, you can instead put it in that Secret under the `logfire-slack-client-secret` key. |
| integrations.slack.signingSecret | string | `nil` | Signing secret of your Slack App. Can be a plain string or a map with valueFrom (e.g., secretKeyRef). With `existingSecret`, you can instead put it in that Secret under the `logfire-slack-signing-secret` key. |
| integrations.visualTestsGithub.appId | string | `""` | Numeric ID of the visual tests GitHub App (`VISUAL_TESTS_GITHUB_APP_ID`) on `logfire-backend` and `logfire-worker`. |
| integrations.visualTestsGithub.appSlug | string | `""` | Slug of the visual tests GitHub App (`VISUAL_TESTS_GITHUB_APP_SLUG`). |
| integrations.visualTestsGithub.clientId | string | `""` | OAuth client ID of the visual tests GitHub App (`VISUAL_TESTS_GITHUB_APP_CLIENT_ID`) on `logfire-backend`. |
| integrations.visualTestsGithub.clientSecret | string | `nil` | OAuth client secret of the visual tests GitHub App (`VISUAL_TESTS_GITHUB_APP_CLIENT_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.visualTestsGithub.privateKey | string | `nil` | RSA PEM private key of the visual tests GitHub App (`VISUAL_TESTS_GITHUB_APP_PRIVATE_KEY`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| integrations.visualTestsGithub.webhookSecret | string | `nil` | Webhook signing secret of the visual tests GitHub App (`VISUAL_TESTS_GITHUB_APP_WEBHOOK_SECRET`). Plain strings are stored in `logfire-inline-credentials`; also accepts `valueFrom`. |
| keepAliveTimeout | string | `"120s"` | Idle keep-alive timeout for the HAProxy entry point. Keep it above the idle timeout of the ingress or tunnel in front of the release; if HAProxy closes an idle connection first, the client sees a 502/520 when it reuses it. |
| logfire-ai-gateway | object | disabled | Autoscaling & resources for the `logfire-ai-gateway` pod |
| logfire-ai-gateway.enabled | string | nil (falls back to `aiGateway.enabled`) | @deprecated Use `aiGateway.enabled` instead (will be removed in 0.17.0). |
| logfire-ai-gateway.proxyTimeout | string | nil (falls back to `aiGateway.proxyTimeout`) | @deprecated Use `aiGateway.proxyTimeout` instead (will be removed in 0.17.0). |
| logfire-dex | object | `{"annotations":{},"config":{"connectors":[],"storage":{"config":{"database":"dex","host":"logfire-postgres","password":"","port":5432,"ssl":{"mode":"disable"},"user":"postgres"},"type":"postgres"}},"env":null,"labels":{},"podAnnotations":{},"podLabels":{},"service":{"annotations":{}}}` | Configuration, autoscaling & resources for `logfire-dex` deployment |
| logfire-dex.annotations | object | `{}` | Workload annotations |
| logfire-dex.config | object | `{"connectors":[],"storage":{"config":{"database":"dex","host":"logfire-postgres","password":"","port":5432,"ssl":{"mode":"disable"},"user":"postgres"},"type":"postgres"}}` | Dex configuration (see https://dexidp.io/docs/) |
| logfire-dex.config.connectors | list | `[]` | Dex auth connectors (see https://dexidp.io/docs/connectors/) The redirectURI can be omitted—it will be generated automatically. If specified, the custom value will be honored. |
| logfire-dex.config.storage | object | `{"config":{"database":"dex","host":"logfire-postgres","password":"","port":5432,"ssl":{"mode":"disable"},"user":"postgres"},"type":"postgres"}` | Dex storage configuration (see https://dexidp.io/docs/configuration/storage/) |
| logfire-dex.env | list or map | `nil` | Extra environment variables for the Dex pod. Accepts `valueFrom`, so a credential can come from a Secret. Dex expands `$VAR` from this environment in a single pass (preserving literal `$` inside env values) in the storage and connector config. |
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
| logfire-ff-ingest-processor | object | `{"annotations":{},"env":[{"name":"RUST_LOG","value":"warn,otel::tracing=info"}],"labels":{},"podAnnotations":{},"podLabels":{},"service":{"annotations":{}}}` | Autoscaling & resources for the `logfire-ff-ingest-processor` pod |
| logfire-ff-ingest-processor.annotations | object | `{}` | Workload annotations |
| logfire-ff-ingest-processor.env | list | `[{"name":"RUST_LOG","value":"warn,otel::tracing=info"}]` | Extra env vars for the ingest processor pod |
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
| objectStore | object | `{"env":{},"sessionReplayUri":null,"sourceMapsUri":null,"sseCKeyB64":null,"uri":null,"visualTestsUri":null,"volumeMounts":[],"volumes":[]}` | Object storage details |
| objectStore.env | object | `{}` | Additional environment variables for the object store connection. String values support Helm templating. When the in-cluster RustFS store is enabled, missing `AWS_ENDPOINT`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_ALLOW_HTTP` values are filled in from the in-cluster store. The backend and the worker read the same names: `AWS_ENDPOINT` is the endpoint alias the Python S3 client accepts, and Azure clients read `AZURE_STORAGE_ACCOUNT_NAME` and `AZURE_STORAGE_ACCOUNT_KEY`, or `AZURE_STORAGE_CONNECTION_STRING`. The chart stores a plain value whose name contains SECRET, PASSWORD, TOKEN, KEY, CREDENTIAL, SAS, or CONNECTION in the Secret `logfire-inline-credentials`, unless the value contains `$(`. Any entry also accepts a map with valueFrom. |
| objectStore.sessionReplayUri | string | `nil` | Optional override for the session-replay blob store, e.g. `s3://logfire-replays`. Defaults to `<uri>/session-replays`. The bucket or container must exist, and it must be reachable with the same endpoint and credentials as `uri`: a different account or provider needs its own `env` and credential volumes, which the per-service `env` lists under `logfire-backend` and `logfire-worker` can carry. |
| objectStore.sourceMapsUri | string | `nil` | Optional override for the source-maps blob store, e.g. `s3://logfire-source-maps`. Defaults to `<uri>/source-maps`, with the same requirements as `sessionReplayUri`. |
| objectStore.sseCKeyB64 | string | `nil` | Opt-in S3 Server-Side Encryption with Customer-provided Keys (SSE-C). Base64-encoded 256-bit key applied to all S3 PUT/GET/HEAD/multipart/copy requests. Only used when the object store is S3, and only for FusionFire: the session-replay, visual-test, and source-map objects do not use SSE-C.  IMPORTANT: this MUST be set from day one on an empty bucket. Enabling it on a bucket that already contains FusionFire data will break all reads of the pre-existing objects. losing the key means losing the data — AWS does not store it. The chart stores a plain value in the Secret `logfire-inline-credentials`; a map with valueFrom reads your own Secret. |
| objectStore.uri | string | `nil` | URI for object storage (e.g., `s3://bucket`). Supports Helm templating, e.g. `s3://logfire-{{ .Release.Name }}` to derive a bucket per release. When `dev.deployRustfs` is enabled and this is empty, it defaults to `s3://<rustfs.bucket>`.  The backend and the worker keep session replay, visual-test, and source-map blobs under the `session-replays/`, `visual-tests/`, and `source-maps/` prefixes of the same bucket, and receive the `env` entries and `volumeMounts` below, so one object store serves FusionFire and the Python services. |
| objectStore.visualTestsUri | string | `nil` | Optional override for the visual-test blob store, e.g. `az://logfirefiles/visual-tests`. Defaults to `<uri>/visual-tests`, with the same requirements as `sessionReplayUri`. |
| objectStore.volumeMounts | list | `[]` | Volume mounts for object store credentials, on FusionFire, the backend and the worker. The chart reserves the mount paths `/tmp`, `/scratch`, `/fusionfire/ingest-data`, and `/var/lib/logfire` for its own volumes, adds `/etc/tls` and `/etc/logfire/incluster-ca` when in-cluster TLS is enabled, and `/etc/logfire/smtp-ca` while the SMTP CA bundle is configured. |
| objectStore.volumes | list | `[]` | Volumes for object store credentials, on FusionFire, the backend and the worker. The chart reserves the volume names `tmp`, `scratch-data`, `ingest-data`, and `logfire-data` for its own volumes, adds `logfire-incluster-tls` and `logfire-incluster-ca-bundle` when in-cluster TLS is enabled, and `logfire-smtp-ca-bundle` while the SMTP CA bundle is configured. |
| otelResourceAttributes | object | `{}` | @deprecated Use `telemetry.resourceAttributes` instead (will be removed in 0.17.0). |
| otelTraceSampleRatio | string | nil (falls back to `telemetry.traceSampleRatio`) | @deprecated Use `telemetry.traceSampleRatio` instead (will be removed in 0.17.0). |
| otel_collector | object | `{"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib","tag":"0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"}}` | @deprecated Use `telemetry.collector` instead (will be removed in 0.17.0). `image` stays populated with the default collector image in 0.16.x for downstream templates (such as extraObjects) that read `.Values.otel_collector.image`. Keep `image` in sync with `telemetry.collector.image` and `logfire.telemetry.collectorDefaults`. |
| podSecurityContext | object | `{}` | Pod SecurityContext (https://kubernetes.io/docs/tasks/configure-pod-container/security-context/#set-the-security-context-for-a-pod) See: https://kubernetes.io/docs/reference/kubernetes-api/workload-resources/pod-v1/#security-context for details Fusionfire and bcache pods merge this context over their default `fsGroup: 1000` and `fsGroupChangePolicy: OnRootMismatch`, which let their uid 1000 images write chart-managed scratch volumes. `logfire-ff-ingest` defaults to `fsGroupChangePolicy: Always` instead, because its spool is a retained volume that `OnRootMismatch` can leave unrepaired. A per-service `podSecurityContext` wins over both. Every chart-owned pod except the bundled Redis also defaults to the `RuntimeDefault` seccomp profile at pod level, which covers containers the chart does not render, such as injected service mesh sidecars. |
| postgres | object | `{"caBundle":{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""},"pem":""},"dsn":"postgresql://postgres:postgres@logfire-postgres:5432/crud","existingSecret":{"annotations":{},"enabled":false,"ffSessionDsn":false,"name":"","sessionDsn":false},"ffDsn":"postgresql://postgres:postgres@logfire-postgres:5432/ff","ffSessionDsn":"","sessionDsn":""}` | PostgreSQL database configuration. |
| postgres.caBundle | object | `{"existingConfigMap":{"key":"ca.crt","name":""},"existingSecret":{"key":"ca.crt","name":""},"pem":""}` | CA bundle (PEM) that verifies the PostgreSQL server certificate for external PostgreSQL instances signed by a private CA (for example, AWS RDS, Cloud SQL, or an internal PKI). `sslmode=verify-ca` and `sslmode=verify-full` verify the server certificate across all workloads; setting `postgres.caBundle` also causes libpq and FusionFire workloads to verify under `sslmode=require`. Ignored when `dev.deployPostgres` is true. Provide at most one of `existingConfigMap.name`, `existingSecret.name`, or inline `pem`. Mounts `/etc/logfire/postgres-ca/ca.crt` and sets `PGSSLROOTCERT` on every PostgreSQL-connecting workload (including migration jobs and the task-runner init container), wires `storage.config.ssl.caFile` on `logfire-dex` when using PostgreSQL storage, and adds the bundle to `NODE_EXTRA_CA_CERTS` (and `IN_CLUSTER_CA_BUNDLE_PATH` when in-cluster TLS is enabled) on `logfire-ai-gateway`. |
| postgres.caBundle.pem | string | `""` | Inline PEM-encoded CA certificate(s). When set, the chart renders a ConfigMap (`<release>-postgres-ca`) in the release namespace. Prefer `existingConfigMap` or `existingSecret` for externally managed or GitOps-managed bundles. |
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
| public.intake | list | `[]` | Ingest-only hostnames: hosts that receive telemetry and serve no UI (e.g. `ingest.example.com`). Routed only for OTLP paths, intake OAuth metadata (`/.well-known/oauth-protected-resource/v1`), `/v1/info`, and `/health`; every other path returns `404`. Allowed in browser `connect-src`, excluded from CORS origins, Dex redirect URIs, and nginx server names. The first entry becomes the default intake OAuth resource (`https://<first>/v1`, unless `intakeOauth.resourceUrl` is set), the UI telemetry setup snippet base URL (`window.appConfig.otlpBaseUrl`), and the browser telemetry target. |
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
| releaseVersion | string | `""` | Optional platform release tag override reported to API clients in the `Logfire-Version` response header, for example `v2026-09-15.01`. By default, workloads running the chart's bundled `appVersion` report the release tag from `Chart.yaml` (`annotations["logfire.pydantic.dev/releaseVersion"]`). Set this only when running custom image tags (`image.tag` or `<service>.image.tag`) or a chart with no release annotation; when empty in that case, workloads report their image identity, which clients treat as an unknown version. |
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
| service | object | `{"trafficDistribution":""}` | Default Kubernetes Service settings applied to non-headless application Services. |
| service.trafficDistribution | string | `""` | Default Kubernetes Service `spec.trafficDistribution` for non-headless application Services (`PreferSameZone` or `PreferSameNode` on Kubernetes >= 1.34; `PreferClose` on Kubernetes 1.31–1.33). Leave empty to omit `spec.trafficDistribution` and use cluster-default routing. Pair with balanced multi-zone pod placement (enabled via `spreadAcrossZones: true` in the `small`, `standard`, and `large` presets, or via `topologySpreadConstraints` on `topology.kubernetes.io/zone`) so traffic stays in-zone without overloading a single zone. Per-workload `<service>.service.trafficDistribution` overrides this default; set a workload's value to `""` to opt that Service out. Headless Services (`logfire-ff-ingest`, `logfire-ff-bcache-internal`, `logfire-ff-query-worker`) never emit `spec.trafficDistribution`. |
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
| telemetry | object | `{"collector":{"debug":{"enabled":false},"egressScrubbing":{"enabled":false,"scrubEntityNames":false},"exporter":{"endpoint":"http://logfire-ff-ingest:8012","headers":{},"sending_queue":{"batch":{"flush_timeout":"1s","max_size":4194304,"min_size":1048576,"sizer":"bytes"}},"tls":{"insecure":true}},"extraExporters":{},"extraPipelines":{},"extraProcessors":{},"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib","tag":"0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"},"prometheus":{"add_metric_suffixes":false,"delta_to_cumulative":true,"enable_open_metrics":true,"enabled":false,"endpoint":"0.0.0.0","max_stale":"5m","max_streams":10000,"metric_expiration":"180m","port":9090,"resource_to_telemetry_conversion":{"enabled":true},"send_timestamp":true,"translation_strategy":""},"queueStorage":{"enabled":true,"ephemeralStorageLimit":"5Gi","ephemeralStorageRequest":"512Mi","fsync":false,"maxSizeBytes":536870912,"sizeLimit":"4Gi"},"selfMetrics":{"enabled":true},"selfMetricsPort":8888,"sendingQueueBytes":67108864,"serviceAccount":{"annotations":{}}},"resourceAttributes":{},"traceSampleRatio":0.05}` | Internal telemetry configuration for Logfire workloads and the bundled OpenTelemetry Collector. Use `logfire-otel-collector` for per-workload Kubernetes overrides (replicas, resources, env, etc.). |
| telemetry.collector | object | `{"debug":{"enabled":false},"egressScrubbing":{"enabled":false,"scrubEntityNames":false},"exporter":{"endpoint":"http://logfire-ff-ingest:8012","headers":{},"sending_queue":{"batch":{"flush_timeout":"1s","max_size":4194304,"min_size":1048576,"sizer":"bytes"}},"tls":{"insecure":true}},"extraExporters":{},"extraPipelines":{},"extraProcessors":{},"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib","tag":"0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"},"prometheus":{"add_metric_suffixes":false,"delta_to_cumulative":true,"enable_open_metrics":true,"enabled":false,"endpoint":"0.0.0.0","max_stale":"5m","max_streams":10000,"metric_expiration":"180m","port":9090,"resource_to_telemetry_conversion":{"enabled":true},"send_timestamp":true,"translation_strategy":""},"queueStorage":{"enabled":true,"ephemeralStorageLimit":"5Gi","ephemeralStorageRequest":"512Mi","fsync":false,"maxSizeBytes":536870912,"sizeLimit":"4Gi"},"selfMetrics":{"enabled":true},"selfMetricsPort":8888,"sendingQueueBytes":67108864,"serviceAccount":{"annotations":{}}}` | OpenTelemetry Collector configuration. Keep defaults in sync with `logfire.telemetry.collectorDefaults` in `templates/_helpers-values.tpl`. |
| telemetry.collector.debug.enabled | bool | `false` | Emit per-request summaries to collector logs. Enable for troubleshooting; disabled by default to avoid logging every incoming telemetry request. |
| telemetry.collector.egressScrubbing | object | `{"enabled":false,"scrubEntityNames":false}` | Collector-boundary privacy scrubbing for external operational telemetry export. When enabled, inserts a `transform/egress_scrub` processor on the `traces`, `metrics`, and `logs` pipelines before export to strip LLM prompts/responses, raw customer SQL/AST/query plans, FastAPI request arguments (while preserving ISO-8601 query time-window bounds in `logfire.query.*`), user PII/prompts, raw HTTP headers (except a safe operational allowlist), query strings, and client IP addresses, plus regex redaction for emails, bearer/Logfire tokens, and DSN credentials. Internal parameterized DB SQL, exception stack frames, and org/project names/slugs are preserved by default for debugging; set `scrubEntityNames: true` to also redact organization/project/dashboard names, URL slugs, `x-logfire-context`, and SSO group-mapping attributes (`user_provider_groups`, `mapping_group_ids`, `matched_group_ids`, `mapped_group`, `provider_group`, `evidence_groups`). Disabled by default when telemetry stays in-cluster. |
| telemetry.collector.egressScrubbing.scrubEntityNames | bool | `false` | Also redact organization/project/dashboard names and URL slugs (and drop `x-logfire-context` and SSO group-mapping attributes such as `user_provider_groups`, `mapping_group_ids`, `matched_group_ids`, `mapped_group`, `provider_group`, and `evidence_groups`). Enable for strict BYOC environments where internal org/project names must not leave the cluster. |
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

----------------------------------------------
Autogenerated from chart metadata using [helm-docs v1.16.1](https://github.com/norwoodj/helm-docs/releases/v1.16.1)
