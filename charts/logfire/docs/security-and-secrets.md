# Security, TLS & External Secrets

Back to [Chart README](../README.md) · [Networking & Istio](./networking.md) · [Databases & Storage](./databases-and-storage.md) · [Auth & Features](./features.md)

## External secrets and automatic reloads

For Argo CD deployments, use the chart's existing-Secret options with an external secret controller.
Updating a Secret does not restart pods that read it through environment variables, so also run a reload controller such as [Reloader](https://github.com/stakater/Reloader).
The chart does not install one.

Credentials outside those Secrets accept a Kubernetes `valueFrom` in place of a plain value:
`smtp.username`, `smtp.password`, `egressProxy.url`, `ai.openAi.apiKey`, `ai.anthropic.apiKey`, `ai.google.apiKey`, `ai.vertexAi.serviceAccountKey`, `ai.azureOpenAi.apiKey`, `ai.bedrock.apiKey`, `integrations.slack.clientSecret`, `integrations.slack.signingSecret`, `integrations.github.{privateKey,clientSecret,webhookSecret}`, `integrations.githubWrite.{privateKey,clientSecret,webhookSecret}`, `integrations.visualTestsGithub.{privateKey,clientSecret,webhookSecret}`, `integrations.notion.clientSecret`, `webPush.privateKey`, `objectStore.sseCKeyB64`, each entry of `objectStore.env`, and each value of `telemetry.collector.exporter.headers` (see the end of this section).
A plain value still works and stays out of the pod specs: the chart stores `smtp.password`, the AI API keys, the GitHub/Notion integration secrets, `objectStore.sseCKeyB64`, and each `objectStore.env` entry whose name contains `SECRET`, `PASSWORD`, `TOKEN`, `KEY`, `CREDENTIAL`, `SAS`, or `CONNECTION` in the Secret `logfire-inline-credentials`, and the workloads read them from it.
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

Dex renders `<release>-dex-config` as a `ConfigMap` (and `logfire-haproxy-config` is likewise a `ConfigMap`).
Any field inside `auth.connectors[].config` (or `logfire-dex.config.connectors[].config`) and `postgres.dex.password` accepts `{ valueFrom: { secretKeyRef: ... } }` directly, which the chart injects into `logfire-dex` environment variables with `$VAR` references in the ConfigMap. Power users can also reference `$VAR` / `secretEnv` / `hashFromEnv` from `logfire-dex.env`.
Any literal credentials left in `auth.connectors` / `logfire-dex.config` / `postgres.dex.password` are automatically extracted into a `<release>-dex-inline-secrets` `Secret` mounted via `envFrom`. Note that composite `$VAR` expressions (e.g. `prefix_${VAR}`) should be assembled in the env var value rather than inline.
When all Dex credentials use `valueFrom` (or `$VAR` / `secretEnv` / `hashFromEnv` + `logfire-dex.env`) alongside the chart's existing-Secret options (and `dev.postgres.enabled: false`, `dev.rustfs.enabled: false`, `redis.bundled.enabled: false`), the chart emits **0 `kind: Secret`** manifests—ready for least-privilege Argo CD deployments.
On upgrades from earlier releases under Argo CD with `Prune=false`, delete the superseded `Secret/logfire-haproxy-config` and `Secret/<release>-dex-config` after rollout (`helm upgrade` removes them automatically).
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

Add the reload controller's workload annotations globally (simplest for Stakater Reloader, covering every Deployment and StatefulSet including `logfire-dex`, `logfire-otel-collector`, `logfire-ai-gateway`, and any `valueFrom` Secret):

```yaml
annotations:
  reloader.stakater.com/auto: "true"
```

Or add them per Secret so the chart copies them only to workloads that consume that Secret and omits its own Helm `lookup` checksum annotations there. When multiple `existingSecret.annotations` or per-workload `annotations` set `secret.reloader.stakater.com/reload` or `configmap.reloader.stakater.com/reload`, the chart merges the comma-separated lists instead of overwriting earlier names:

```yaml
postgres:
  existingSecret:
    name: logfire-postgres
    annotations:
      reloader.stakater.com/auto: "true"
```

`secrets.existingSecret`, `redis.existingSecret`, and `aiGateway.existingSecret` accept the same `annotations`. Setting `secrets.shareExistingSecret: true` shares `secrets.existingSecret.name` (and its `annotations`) across every subsystem that does not define its own `existingSecret.name` (except bundled dev Postgres and bundled Redis). Setting `existingSecret.name` automatically activates it without needing `enabled: true`.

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

## In-cluster HTTPS

`inClusterTls.enabled` switches supported service-to-service traffic to HTTPS with certificate verification.
It is independent of `ingress.tls` and `gateway.tls`.

Set exactly one of `inClusterTls.caBundle.existingConfigMap` or `inClusterTls.caBundle.existingSecret`.
The exception is `inClusterTls.certs.mode=certManager` with an empty `issuerRef.name`, where the chart creates the CA and the bundle is optional.

FusionFire readers dial the headless `logfire-ff-bcache-internal` service directly and verify that hostname.
So the bcache certificate must include the bare `logfire-ff-bcache-internal` DNS name, plus the `logfire-ff-bcache` names and their namespace and cluster-domain variants.
bcache loads its certificate at startup. After you rotate the Secret, restart `statefulset/logfire-ff-bcache`, or use a reload controller as [External secrets and automatic reloads](#external-secrets-and-automatic-reloads) describes.

For Kind or local development, `dev.certManager.enabled: true` deploys cert-manager as a subchart.
From this repository, run `helm dependency build charts/logfire` first.

With bundled cert-manager on a fresh install, omit `--wait`, and omit `--atomic` on Helm 3 or `--rollback-on-failure` on Helm 4, because those flags also wait for readiness.
The chart creates its certificates in post-install hooks, which run after Helm waits for ordinary workloads.
Those workloads need the certificate Secrets to become ready, so the wait cannot finish.
Check workload readiness after the hooks finish.
If you need readiness waits or automatic rollback, install cert-manager separately and leave `dev.certManager.enabled=false`.

When combining `inClusterTls.enabled: true` with `aiGateway.enabled: true` against a PostgreSQL instance that does not enable TLS (such as `dev.postgres.enabled: true`), include `?sslmode=disable` in `postgres.dsn`: the AI Gateway enables PostgreSQL TLS whenever `IN_CLUSTER_CA_BUNDLE_PATH` is set and `sslmode` is omitted.

## Private CA certificates

Logfire verifies the certificate of each TLS server it connects to, such as a `rediss://` Redis or an SMTP relay.
By default, it trusts only the system trust store of its images.
If a private CA signs the server certificate, put the CA certificate (PEM) in a ConfigMap or Secret and set `trustedCaBundle`.
For example, after you download a Memorystore CA into `redis-ca.pem` as [Redis](./databases-and-storage.md#redis) describes:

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
The file can hold more than one CA, so one bundle can serve PostgreSQL, Redis, and SMTP (for private-CA PostgreSQL with `verify-ca` or `verify-full`, include `sslrootcert=/etc/logfire/trusted-ca/ca-bundle.crt` in `postgres.dsn` and `postgres.ffDsn`).
A bundle that cert-manager's trust-manager builds with `useDefaultCAs: true` also works as it is. The duplicate public CAs do no harm.

FusionFire and the AI gateway also check the host name, so the server certificate must name the host in the DSN.
The Python workloads verify certificates strictly, as RFC 5280 requires. For example, the CA certificate needs a key usage extension, and the server certificate needs an authority key identifier.
To check a CA that you made yourself, run `openssl verify -x509_strict -CAfile ca.crt server.crt`.
The pods read the certificates when they start. After you change them, restart the Logfire workloads.

`smtp.caBundle` still works and adds its CA to the same file in `logfire-task-runner` and `logfire-worker`.
Use `trustedCaBundle` for new installs.

## Restricted Pod Security

Containers default to a non-root identity, no privilege escalation, dropped capabilities, `RuntimeDefault` seccomp, and a read-only root with writable paths mounted.
Override `securityContext` or `<workload>.securityContext` when your cluster requires different settings.

The bundled Redis is the exception.
A `restricted` namespace rejects it unless you set `redis.bundled.securityContext`.
Setting it replaces the Redis pod, and FusionFire pods that start before the new Redis pod is ready restart until Redis is back.
