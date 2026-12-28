# Networking & Istio

Back to [Chart README](../README.md) · [Databases & Storage](./databases-and-storage.md) · [Security & Secrets](./security-and-secrets.md) · [Auth & Features](./features.md)

## Hostnames and exposure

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

### Gateway listeners and `sectionName`

The chart creates a Gateway by default. To attach the HTTPRoute to an existing Gateway instead, set `gateway.create: false`.

The Gateway that the chart creates has one listener per hostname (UI hostnames first, then `public.intake`, then `maildev.hostname`), named `<name>`, `<name>-1`, `<name>-2`, and so on, so that cert-manager can issue a certificate for each hostname. The name is `https` with TLS and `http` without, or each `gateway.listeners[].name`. With `dev.deployMaildev` and `maildev.hostname` (or legacy `gateway.maildevHostname`), the Gateway also gets a listener for the MailDev hostname unless a UI hostname is the same, and the MailDev HTTPRoute attaches to it.

Leave `gateway.sectionName` empty to attach the HTTPRoute to the whole Gateway. Set it to `<name>` to attach each route to the listeners of its own hostnames, or to the name of one listener (such as `<name>-1`, when `public.intake` is empty) to attach to that listener only. Any other name fails the render. For an existing Gateway (`gateway.create: false`), `gateway.sectionName` is used as given.

### Aliases, CORS, redirects, and `X-Forwarded-Host`

List additional UI hostnames under `public.aliases`. The UI calls the host it was opened on (`window.location.host`), so aliases work same-origin across domains. Sign-in with an identity provider, emails, OAuth issuer URLs, MCP OAuth, CLI OAuth, and passkeys always use the canonical `public.hostname`.

Every listed UI hostname (`public.hostname` and `public.aliases`) is an allowed CORS origin. `logfire-service` grants CORS only to an exact `<scheme>://<hostname>` match, adds `Vary: Origin`, and answers preflights with `Access-Control-Allow-Credentials: true` and the methods and headers the UI sends cross-origin. Origins with another port or a look-alike suffix (such as `https://logfire.example.com.evil.example`) are never granted CORS.

When an internal service responds with a redirect pointing at its own in-cluster DNS name, `logfire-service` rewrites `Location` to its relative path and query so the browser stays on the public host (skipping paths starting with `//`, `/\`, or a control character).

`logfire-service` always derives `X-Forwarded-Host` from the `Host` header it received, discarding any client-supplied value.

### Ingest-only hostnames (`public.intake`)

To receive telemetry on a hostname that serves no UI, list it in `public.intake`:

```yaml
public:
  hostname: logfire.example.com
  intake:
    - ingest.example.com
  tls: true
```

An ingest-only hostname gets its own `HTTPRoute` (or Ingress rules) for the OTLP paths, the intake OAuth metadata (`/.well-known/oauth-protected-resource/v1`), `/v1/info`, and `/health`. Every other path — including `/`, `/ui-api`, `/auth-api`, `/mcp`, and the public API (`/v1/variables/...`) — answers `404`. `logfire-service` enforces the same 404 guard on `Host` (ignoring case, trailing dot, and port) so differences in ingress path matching cannot expose UI routes.

* Ingest-only hostnames are allowed in the browser's `connect-src` CSP, and are excluded from CORS origins, Dex redirect URIs, and nginx `server_name`.
* The first entry is the default intake OAuth resource (`https://<first>/v1`, unless `intakeOauth.resourceUrl` is set), the UI telemetry setup snippet base URL (`window.appConfig.otlpBaseUrl`), and the browser telemetry (`rumExport`) target, so browsers must be able to reach it.
* On an Ingress, `/.well-known/oauth-protected-resource/v1` uses `pathType: ImplementationSpecific` to stay compatible with ingress-nginx versions that reject a dot in `Exact` paths ([kubernetes/ingress-nginx#13798](https://github.com/kubernetes/ingress-nginx/pull/13798)); all other intake paths use `Exact`.
* With `dev.deployMaildev` and `public.intake`, the MailDev route renders only when `maildev.hostname` (or legacy `ingress.maildevHostname` / `gateway.maildevHostname`) is set to its own hostname.
* Render fails if an entry is not a bare lowercase DNS name, repeats an earlier entry, overlaps with a UI hostname, or exceeds 16 entries on a Gateway.

### Strict host enforcement (`public.strictHost`)

Set `public.strictHost: true` to make `logfire-service` answer `421 Misdirected Request` for UI paths (`/`, `/ui-api`, `/auth-api`, plus encoded or dot-segment equivalents and their CORS preflights) unless `Host` matches a listed UI hostname (case-insensitive) or an internal caller (`logfire-service`, `logfire-service-public` when enabled, an IP address, `localhost`, or empty `Host`).

Non-UI backends (OTLP, `/v2/query`, `/mcp`, `/proxy`, `/integrations`, `/health`, and backend `/.well-known` documents) continue to answer on any host. Wildcard UI hostnames cannot match a literal `Host` header, so render fails if `public.strictHost: true` is combined with a wildcard hostname.

### 3-port HAProxy listener isolation (`haproxy.listeners`)

By default, `logfire-service` exposes a single HTTP listener on port `8080`. When fronting Logfire with both a public Layer-7 load balancer (such as an AWS ALB or GCP Regional External LB) and a private Layer-4 load balancer or PrivateLink NLB alongside in-cluster callers, enable `haproxy.listeners.enabled: true` to separate trust boundaries by port and normalize client IPs into `X-Logfire-Verified-Client-Ip`:

```yaml
haproxy:
  listeners:
    enabled: true
    public:
      port: 8081
      clientIpMode: xff   # xff | header | src
      xffHopIndex: -1     # negative integer (-10..-1): -1 single L7 LB, -2 two-hop L7 chain
    private:
      port: 8082
      clientIpMode: strip # strip (PrivateLink NLB) | src (TCP/PROXYv2 peer IP)
      acceptProxy: false
    internal:
      clientIpMode: strip # strip | header (trusted proxy or tunnel on :8080)
```

* **Public L7 listener (`:8081`, `frontend http-public`):** Exposed via a dedicated `Service/logfire-service-public` by default (so cloud LB/WAF backend policies stay isolated from internal and private traffic on `logfire-service`; chart-managed `Ingress` and `HTTPRoute` resources automatically target it when enabled). Extracts the verified client IP from `X-Forwarded-For` at `xffHopIndex` (`-10` to `-1`, negative only so attacker-controlled leftmost entries are never read), a single-IP proxy-overwritten header (`clientIpMode: header`), or `%[src]` (`clientIpMode: src`), strips `X-Logfire-Verified-Client-Ip`, `public.edgeToken.headerName`, and `haproxy.listeners.stripHeaders` (by default `CF-Connecting-IP`, `CF-IPCountry`, `Forwarded`, `True-Client-IP`, `X-Client-IP`, and `X-Logfire-Edge-Token`), and restamps `X-Logfire-Verified-Client-Ip` only when a valid IP address is parsed (omitting it otherwise). Optionally enforces a shared edge token by SHA-256 hex digest (`public.edgeToken.sha256Digests`) before stripping the token header.
* **Private L4 listener (`:8082`, `frontend http-private`):** Exposed on `Service/logfire-service` as `http-private`. With `clientIpMode: strip` (default), `option forwardfor` is disabled on this listener and `X-Forwarded-For`, `X-Real-IP`, `X-Logfire-Verified-Client-Ip`, and `haproxy.listeners.stripHeaders` are deleted so L4/PrivateLink callers cannot spoof client IPs or collapse onto load balancer ENI addresses. With `clientIpMode: src` (optionally with `acceptProxy: true` for PROXY protocol v1/v2), incoming `X-Forwarded-For` is stripped and `X-Logfire-Verified-Client-Ip` is stamped from `%[src]`.
* **Internal listener (`:8080`, `frontend http-in`):** Unconditionally strips `X-Logfire-Verified-Client-Ip` and `haproxy.listeners.stripHeaders` by default so in-cluster callers and `kubectl port-forward` cannot forge a verified client IP. Set `internal.clientIpMode: header` with `internal.headerName` (for example `CF-Connecting-IP`) when fronting `:8080` with a trusted proxy or tunnel.
* **NetworkPolicy requirement:** Pair `haproxy.listeners.enabled: true` with pod `NetworkPolicy` rules restricting `:8081` strictly to your L7 load balancer or managed proxy subnets and `:8082` strictly to your L4/PrivateLink load balancer subnets so in-cluster workloads cannot reach `:8081` with forged forwarding headers. When `internal.clientIpMode: header` is enabled, restrict `:8080` to that trusted proxy or tunnel as well.
* **HTTP-only scope for `edgeToken` and verified IP (`grpc-in`):** `public.edgeToken` enforcement and `X-Logfire-Verified-Client-Ip` stamping apply to HTTP listeners only. When `grpcIngest.enabled: true`, `frontend grpc-in` (`:8444`) strips `X-Logfire-Verified-Client-Ip`, `public.edgeToken.headerName`, and `haproxy.listeners.stripHeaders` without enforcing `edgeToken` so in-cluster gRPC callers keep working.
* **In-cluster TLS:** When `inClusterTls.enabled: true`, `:8081` and `:8082` bind TLS using `logfire-service`'s certificate and set `appProtocol: HTTPS`. With `inClusterTls.certs.mode: certManager`, `logfire-service-public` (and its namespace/cluster-domain variants) is added automatically to the `logfire-service` certificate SANs; with user-supplied certificates (`inClusterTls.certs.mode: existingSecrets`), include the `logfire-service-public` SANs in `logfire-service`'s certificate as well.

### WebSockets

Logfire Live View (and Fleet `/v1/opamp` when enabled) needs WebSockets, so every proxy in front of `logfire-service` must keep the WebSocket upgrade and the `Sec-WebSocket-Protocol` header.
A successful handshake returns `101 Switching Protocols`.
Some controllers need extra configuration. For example, the [F5 NGINX Ingress Controller](https://docs.nginx.com/nginx-ingress-controller/configuration/ingress-resources/advanced-configuration-with-annotations/) needs this annotation:

```yaml
ingress:
  annotations:
    nginx.org/websocket-services: logfire-service
```

## OTLP/gRPC ingest

OTLP over HTTP (`/v1/traces`, `/v1/metrics`, `/v1/logs`) is always routed. To also accept OTLP over gRPC, enable:

```yaml
grpcIngest:
  enabled: true
```

This gives `logfire-service` a dedicated HTTP/2 listener on port 8444 that proxies OTLP/gRPC traces, metrics, and logs to `logfire-ff-ingest:4317` (TLS on both legs when `inClusterTls.enabled` is true), and routes the OTLP collector gRPC methods to it from the chart-managed Ingress or HTTPRoute (covering both UI hostnames and `public.intake` hostnames).

gRPC needs HTTP/2 end to end, so whatever fronts `logfire-service` must forward HTTP/2 to the gRPC port:

* **ingress-nginx**: handled automatically; the chart renders a dedicated Ingress (`logfire-ingress-grpc`) with `nginx.ingress.kubernetes.io/backend-protocol` set to `GRPC` (or `GRPCS` with `inClusterTls.enabled`). ingress-nginx only serves gRPC on TLS listeners, so enable TLS (`public.tls: true` / `ingress.tls: true`).
* **Gateway API**: the chart adds an HTTPRoute rule targeting the gRPC Service port, whose `appProtocol` (`kubernetes.io/h2c` by default, `tls` when `inClusterTls.enabled` is true so service meshes like Istio do not misparse TLS as cleartext h2c; override with `grpcIngest.appProtocol: HTTP2` for controllers like GKE Gateway that map `HTTP2` to TLS) tells the controller how to speak to the backend. Controllers that need explicit backend TLS configuration (such as a `BackendTLSPolicy`) must be configured accordingly when `inClusterTls.enabled` is true.
* **Custom exposure**: route the OTLP collector gRPC method paths (`/opentelemetry.proto.collector.<trace|logs|metrics>.v1.*`) to `logfire-service` port 8444 over HTTP/2.

SDKs then need no special port or path; point the standard OTLP environment at your public (or `public.intake`) endpoint:

```sh
OTEL_EXPORTER_OTLP_ENDPOINT=https://logfire.example.com
OTEL_EXPORTER_OTLP_PROTOCOL=grpc
OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer <your write token>"
```

## Istio service mesh

Logfire supports Istio in both **sidecar mode** and **ambient mode** under STRICT or PERMISSIVE mTLS, including split query mode (`logfire-ff-query-worker.enabled: true`) and `restricted` Pod Security namespaces.
CI installs the chart into Istio sidecar mode with STRICT mTLS and runs the integration suite.

### Sidecar mode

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
If you run the bundled dev Redis (`redis.bundled.enabled: true`), set its pod and container security contexts yourself as shown in [Restricted Pod Security](./security-and-secrets.md#restricted-pod-security):

```yaml
redis:
  bundled:
    podSecurityContext:
      runAsNonRoot: true
      runAsUser: 999
      seccompProfile:
        type: RuntimeDefault
    securityContext:
      allowPrivilegeEscalation: false
      capabilities:
        drop:
          - ALL
```

Istio requests 100m CPU and 128Mi memory per sidecar by default.
Plan node capacity for about 30 sidecars, or lower `values.global.proxy.resources.requests` in your Istio installation.

### Ambient mode

Logfire runs in Istio ambient mode (`istio.io/dataplane-mode=ambient` with `ztunnel` HBONE mTLS, with or without an enrolled namespace waypoint proxy), including combined and split query-worker (`logfire-ff-query-worker.enabled: true`) topologies.
Because ambient mode injects no sidecars, the native-sidecar requirement, per-pod sidecar CPU/memory overhead, and sidecar seccomp requirements do not apply.

### Mesh policies and in-cluster TLS

HAProxy sends each backend its in-cluster service name as the `Host` header and passes the public host in `X-Forwarded-Host`.
Write mesh routes and authorization policies for traffic behind HAProxy against the service names.

With `outboundTrafficPolicy.mode: REGISTRY_ONLY`, add a `ServiceEntry` for each external dependency: PostgreSQL, Redis, object storage, SMTP, and any OTLP export target.

Inside the mesh, prefer Istio mTLS over `inClusterTls`. Running `inClusterTls.enabled: true` inside Istio STRICT mTLS also works (the chart declares `appProtocol: HTTPS` / `tls` on TLS ports so sidecars proxy application-level TLS inside Istio mTLS), though it double-encrypts in-cluster traffic.

## Zone-aware traffic distribution (`service.trafficDistribution`)

In multi-zone clusters, internal service-to-service traffic crosses availability zones by default. Set `service.trafficDistribution` to prefer local endpoints across all non-headless application Services (`logfire-service`, `logfire-service-public`, `logfire-frontend-service`, `logfire-backend`, `logfire-backend-auth`, `logfire-ai-gateway`, `logfire-remote-mcp`, `logfire-fleet-control`, `logfire-opamp`, `logfire-dex`, `logfire-ff-query-api`, `logfire-ff-ingest-processor`, `logfire-ff-crud-api`, and `logfire-otel-collector`):

```yaml
service:
  # PreferSameZone or PreferSameNode on Kubernetes >= 1.34 (PreferClose on Kubernetes 1.31–1.33)
  trafficDistribution: PreferSameZone
```

* **Pair with balanced multi-zone pod placement:** Kubernetes `PreferSameZone` routes callers to endpoints in the same zone whenever at least one ready endpoint exists there (falling back to other zones if none exist). The `small`, `standard`, and `large` sizing presets enable `spreadAcrossZones: true` (`topologyKey: topology.kubernetes.io/zone` with `maxSkew: 1`, `whenUnsatisfiable: ScheduleAnyway`) on all scalable application workloads. If you do not use a sizing preset, configure equivalent `topologySpreadConstraints` (or per-workload `spreadAcrossZones: true`) and size replicas to at least one pod per active zone for high-volume services so zone-local routing does not concentrate traffic onto a single under-provisioned zone.
* **Per-service override and opt-out:** Set `<service>.service.trafficDistribution` (for example `logfire-backend.service.trafficDistribution`) to override the global default for one Service, or set it to `""` to opt that Service out (omitting `spec.trafficDistribution`). Leaving a per-service key omitted or `null` inherits `service.trafficDistribution`.
* **Dedicated public Service precedence:** When `haproxy.listeners.enabled: true` and `haproxy.listeners.public.service.enabled: true`, `logfire-service-public` resolves `haproxy.listeners.public.service.trafficDistribution` first, then `logfire-service.service.trafficDistribution`, then `service.trafficDistribution`. Setting any layer to `""` explicitly opts out.
* **Headless Services are excluded:** `logfire-ff-ingest`, `logfire-ff-bcache-internal`, and `logfire-ff-query-worker` use `clusterIP: None` (bypassing kube-proxy ClusterIP routing) and never emit `spec.trafficDistribution`. For `logfire-ff-bcache`, use `logfire-ff-bcache.topology.zoneAware: true` for zone-aware client-side cache routing.

## Egress proxy

To route outbound HTTP(S) requests made by Logfire workloads (webhooks, integrations, MCP events, AI tools) through an SSRF-guarding or corporate proxy, set `egressProxy.url`:

```yaml
egressProxy:
  url: http://egress-proxy.corp.internal:3128
```

This sets `EGRESS_PROXY_URL` on `logfire-backend`, `logfire-worker`, `logfire-task-runner`, and `logfire-remote-mcp`. It also accepts a `valueFrom` map (for example `secretKeyRef`) when the proxy URL embeds credentials. Setting `EGRESS_PROXY_URL` in an individual workload's `env` overrides the global value for that workload.

### Requests that do not use the egress proxy

If you restrict outbound traffic, allow these HTTPS connections (usually port 443).

Some authentication requests from `logfire-backend` are always direct. They ignore `egressProxy.url`, `HTTP_PROXY`, and `HTTPS_PROXY`. Allow access to the hosts that serve these documents:

- **OAuth client metadata:** clients such as VS Code and Claude identify themselves with an HTTPS URL, and Logfire fetches it during sign-in.
- **OAuth protected resource metadata:** Logfire fetches this document from the resource that an OAuth client asks to access.
- **OIDC discovery and signing keys:** Logfire fetches these from the token issuer during OIDC token exchange.

Logfire also gets public model prices from `raw.githubusercontent.com`. These requests send no usage data, and they do not use `egressProxy.url`:

- **`logfire-backend`, `logfire-worker`, and `logfire-remote-mcp`** fetch prices at startup and every hour, even when you do not use AI features. They use `HTTPS_PROXY` if you set it in the workload's `env`. If you block the request, Logfire uses the prices bundled with the release.
- **`logfire-frontend`** fetches prices when a browser requests them. This request is always direct.
