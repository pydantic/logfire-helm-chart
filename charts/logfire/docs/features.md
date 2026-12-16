# Authentication & Optional Features

Back to [Chart README](../README.md) · [Networking & Istio](./networking.md) · [Databases & Storage](./databases-and-storage.md) · [Security & Secrets](./security-and-secrets.md)

## Authentication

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

## Admin API keys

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

## AI

To turn on Logfire AI features, set a model and the provider's credentials under `ai`.
This example reads an OpenAI key from a Kubernetes Secret:

```yaml
ai:
  model: openai:gpt-4o
  openAi:
    apiKey:
      valueFrom:
        secretKeyRef:
          name: logfire-ai
          key: openai-api-key
```

### Amazon Bedrock

For AWS deployments with EKS Pod Identity or IRSA, omit `ai.bedrock.apiKey` so Logfire uses the pod's IAM credentials. By default, Bedrock uses `objectStore.env.AWS_DEFAULT_REGION` when set, or the EKS cluster's injected region when `objectStore.env.AWS_DEFAULT_REGION` is unset. Set `ai.bedrock.region` whenever Bedrock runs in a different region (it sets `AWS_BEDROCK_REGION`, leaving S3's `AWS_DEFAULT_REGION` untouched):

```yaml
ai:
  model: bedrock:us.anthropic.claude-sonnet-4-5-20250929-v1:0
  bedrock:
    region: us-east-1
```

To authenticate with an Amazon Bedrock API key (`AWS_BEARER_TOKEN_BEDROCK`) instead of IAM (for example from a non-AWS cluster or alongside static S3 keys):

```yaml
ai:
  model: bedrock:us.anthropic.claude-sonnet-4-5-20250929-v1:0
  bedrock:
    region: us-east-1
    apiKey:
      valueFrom:
        secretKeyRef:
          name: logfire-bedrock
          key: api-key
```

> **Note:** If you configure a custom S3-compatible endpoint in `objectStore.env`, avoid setting `AWS_ENDPOINT_URL` globally when using Bedrock, because `botocore` applies `AWS_ENDPOINT_URL` to `bedrock-runtime` as well (dev RustFS uses `AWS_ENDPOINT` and is unaffected).

### Direct Anthropic and Google Gemini

Use `ai.anthropic` for `anthropic:` models (`ANTHROPIC_API_KEY` and optional `ANTHROPIC_BASE_URL`) and `ai.google` for `google-gla:` models (`GOOGLE_API_KEY`):

```yaml
ai:
  model: anthropic:claude-sonnet-4-5
  anthropic:
    apiKey:
      valueFrom:
        secretKeyRef:
          name: logfire-ai
          key: anthropic-api-key
```

```yaml
ai:
  model: google-gla:gemini-2.5-pro
  google:
    apiKey:
      valueFrom:
        secretKeyRef:
          name: logfire-ai
          key: google-api-key
```

### Vertex AI and per-workload model overrides

On GKE with Workload Identity, `ai.vertexAi.region` (and `ai.vertexAi.multiRegionLocation` for multi-region-only models such as `google-cloud:gemini-3.5-flash` / `google-cloud:gemini-3.8-flash`) are enough for Google Vertex models. Outside GKE, set `ai.vertexAi.projectId` (`GOOGLE_CLOUD_PROJECT`); `ai.vertexAi.serviceAccountKey` (`GOOGLE_VERTEX_SERVICE_ACCOUNT_KEY`, inline or via `valueFrom`) authenticates multi-region Gemini models and `google-vertex-openai-chat:` models, while regional `google-cloud:` and `anthropic-vertex:` models use Application Default Credentials (`GOOGLE_APPLICATION_CREDENTIALS`). Avoid setting `ai.google.apiKey` alongside regional `google-cloud:` models when ADC is unset, as `GoogleCloudProvider` falls back to Vertex AI Express Mode using `GOOGLE_API_KEY`. For `anthropic-vertex:` models, set `ai.vertexAi.anthropicProjectId` and optionally `ai.vertexAi.anthropicRegion` (`CLOUD_ML_REGION`) when Anthropic partner models run in a different location (such as `us`) from `ai.vertexAi.region`.

To split models by workload, override `ai.chatModel`, `ai.sqlEditorModel`, `ai.insightModel`, `ai.reasoningModel`, `ai.fastModel`, `ai.thoroughModel`, `ai.llmJudgeModel`, or `ai.linkifyModel`. See the `ai.*` entries in [Values](../README.md#values) for Azure OpenAI and all provider options.

## AI Gateway

Set `aiGateway.enabled: true` to deploy `logfire-ai-gateway` and expose `/proxy`. Additional self-hosted controls live under `aiGateway` (note: self-hosted deployments run with `ON_PREM=true`, which allows private/RFC1918 upstreams such as in-cluster vLLM or PrivateLink endpoints by default; use `blockedUpstreamCidrs` to block cloud metadata or restricted internal ranges):

```yaml
aiGateway:
  enabled: true
  awsEnvironmentCredentialsEnabled: true   # use Pod Identity / IRSA for AWS Bedrock
  blockedUpstreamCidrs:
    - 169.254.169.254/32                   # block cloud metadata IP
  allowCustomProviderBaseUrls: true        # set false to restrict to vendor base URLs
  routingMetricsEnabled: false             # buffer in gateway + flush in logfire-worker
  callOutcomeMetricsEnabled: false
  endUserBudgetsEnabled: false
  customProviders: []                      # extra Provider objects merged into genai-prices
```

Per-workload overrides (including extra `env` entries, `replicas`, `resources`, and `autoscaling`) go under `logfire-ai-gateway`.

## Alert runner

`logfire-alert-runner` evaluates alert runs and hands the alerts that fire to `logfire-task-runner` for delivery.
It is the only evaluator of alert runs, so the chart always deploys it, with its own `logfire-alert-runner-prod` image.
If the runner is not available, alert runs wait and alerts do not fire.
If you mirror images to a private registry, mirror this image before you upgrade.

Set `replicas`, `resources`, and `autoscaling` under `logfire-alert-runner` as for any workload.

Webhook, email, Opsgenie, and routing-key PagerDuty channels need no extra chart configuration (OAuth-connected PagerDuty apps require `integrations.pagerduty.appId`).
Slack App channels need the OAuth credentials of your own Slack App, and are skipped without them:

```yaml
integrations:
  slack:
    clientId: <client id>
    clientSecret: <client secret>
    signingSecret: <signing secret>
```

`clientSecret` and `signingSecret` also accept a `valueFrom` that reads your own Secret, as shown in [External secrets and automatic reloads](./security-and-secrets.md#external-secrets-and-automatic-reloads).

## External integrations

Configure optional third-party integrations under `integrations`:

* **GitHub Apps** (`integrations.github`, `integrations.githubWrite`, `integrations.visualTestsGithub`): configure `appId`, `appSlug`, `privateKey`, `clientId`, `clientSecret`, and `webhookSecret`. `logfire-backend` receives all configured fields; `logfire-worker` receives `appId`, `appSlug`, and `privateKey` for `github` and `visualTestsGithub`. Enabling `visualTestsGithub` requires its `appId`/`appSlug`/`privateKey` triplet alongside `integrations.github.{appId,appSlug,privateKey}`.
* **Notion** (`integrations.notion`): configure `clientId` and `clientSecret` on `logfire-backend`.
* **GCP** (`integrations.gcp`): configure `sourcePrincipal` and optional `delegatePrincipal` on `logfire-backend`.

Every secret field (`privateKey`, `clientSecret`, `webhookSecret`) stores plain strings in `logfire-inline-credentials` and also accepts a `valueFrom` map.

## Fleet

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
To rotate it without downtime, add the new token under the optional `logfire-fleet-transport-rotating-token` key in the same Secret, roll `logfire-fleet-control`, swap `logfire-fleet-transport-token` to the new value and roll `logfire-opamp`, then remove `logfire-fleet-transport-rotating-token` and roll `logfire-fleet-control` again.
With `inClusterTls.enabled` and `inClusterTls.certs.mode=existingSecrets`, also create the `<prefix>-logfire-opamp-tls` and `<prefix>-logfire-fleet-control-tls` certificate Secrets.

Set `replicas`, `resources`, `autoscaling`, and scheduling under `logfire-opamp` and `logfire-fleet-control` as for any workload.
One `logfire-opamp` pod holds up to 10,000 agents.
When a pod stops, it closes its sockets over `fleet.drainSeconds` (default 30 seconds), and its agents reconnect to the other pods. Increase `fleet.drainSeconds` (up to 600) for large fleets to spread reconnects further.
Run at least two `logfire-opamp` pods so agents have somewhere to reconnect during an upgrade.
The `small`, `standard`, and `large` sizing presets run two `logfire-opamp` pods and autoscale `logfire-fleet-control` from two; `tiny` runs one of each.
`logfire-opamp` has a fixed replica count rather than an autoscaler, because a scale-down closes the stopped pod's sockets.

## AI Gateway & Remote MCP

These optional services are off by default and deploy their own workloads when enabled (mirror their images if using a private registry):

* **AI Gateway (`aiGateway.enabled: true`):** deploys `logfire-ai-gateway` behind `/proxy`. Configure encryption/internal secrets via `aiGateway.existingSecret` and optional OAuth under `aiGateway.oauth.*`.
* **Remote MCP (`mcp.enabled: true`):** deploys `logfire-remote-mcp` behind `/mcp` using `public.hostname` for MCP OAuth.

See [Values](../README.md#values) for workload overrides (`logfire-ai-gateway`, `logfire-remote-mcp`).

## Source maps and native debug symbols (experimental)

`debugArtifacts.enabled` is off by default. With it off, the chart deploys nothing for this feature, and no workload points at it. Query pods then leave native profile frames unresolved, and the UI answers 404 for source map resolution.

With `debugArtifacts.enabled: true`, the chart:

| Object | What it does |
|---|---|
| `logfire-ff-debug-artifacts` Deployment and Service | Takes source map uploads on `/v1/sourcemaps/` and `/v1/debug-artifacts/sourcemap/`, compiles them, and serves the read routes. Port 8015 (or the in-cluster HTTPS port) is public. `debugArtifacts.internalPort` (8444) is internal. |
| `logfire-ff-debug-artifacts-migrations` Job | Applies the `debug_artifacts` schema in the crud database. It runs as a pre-install and pre-upgrade hook after the backend migrations. |
| `logfire-ff-debug-artifacts` NetworkPolicy | Admits only the ingest processor, the query pods and the debug-artifacts pods to the internal port. Your CNI must enforce NetworkPolicy. Otherwise, restrict the port in another way and set `debugArtifacts.networkPolicy.enabled: false`. |
| Ingest, query and backend env | The ingest processor compiles through the internal port. The query pods symbolize profile frames through it. The backend calls the public port. |

The service stores uploads under `objectStore.debugArtifactsUri`, which defaults to `<objectStore.uri>/debug-artifacts`. It uses the same credentials as `objectStore.uri`.

With `inClusterTls.enabled`, the internal listener requires a client certificate. The callers present their own service certificate, so a certificate that you supply must allow client authentication.

`debugArtifacts.nativeUploads.enabled` also routes native symbol uploads (`/v1/debug-artifacts/native/`). A native upload can be 4GiB. Before you turn it on, raise `logfire-ff-debug-artifacts.resources` memory by about 8GiB and `debugArtifacts.spool.storage` to at least twice `debugArtifacts.spool.uploadBudgetBytes` plus 8GiB.

The service runs the `debug-artifacts` image (`image.debugArtifactsImage`) at the chart's `appVersion`. Mirror it if you use a private registry.
