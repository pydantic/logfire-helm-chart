{{/*
Networking, hostname, URL, Ingress/Gateway routing, and Fleet endpoint helpers.
*/}}

{{/*
UI/API hostnames as {"hosts": [...]} (wrapped because fromJson cannot return a top-level array).
Uses `public.hostname` + `public.aliases` when `public.hostname` is set, otherwise falls back to
legacy `gateway.hostnames` then `ingress.hostnames`.
*/}}
{{- define "logfire.effective_hostnames" -}}
{{- $public := .Values.public | default dict -}}
{{- if $public.hostname -}}
  {{- dict "hosts" (concat (list $public.hostname) ($public.aliases | default list)) | toJson -}}
{{- else -}}
  {{- dict "hosts" (.Values.gateway.hostnames | default .Values.ingress.hostnames | default list) | toJson -}}
{{- end -}}
{{- end -}}

{{/*
UI hostnames rendered on the Ingress resource, as {"hosts": [...]}.
When `public.hostname` is set, the Ingress uses `public.hostname` + `public.aliases`.
Otherwise falls back to legacy `ingress.hostnames`.
*/}}
{{- define "logfire.ingress_hostnames" -}}
{{- $public := .Values.public | default dict -}}
{{- if $public.hostname -}}
  {{- include "logfire.effective_hostnames" . -}}
{{- else -}}
  {{- dict "hosts" (.Values.ingress.hostnames | default list) | toJson -}}
{{- end -}}
{{- end -}}

{{/*
Public URL scheme (`true` = https, `false` = http).
Precedence: `public.tls` > legacy `gateway.tls` > legacy `ingress.tls` > `false`.
*/}}
{{- define "logfire.effective_tls" -}}
{{- $public := .Values.public | default dict -}}
{{- if not (kindIs "invalid" $public.tls) -}}
  {{- $public.tls -}}
{{- else if not (kindIs "invalid" .Values.gateway.tls) -}}
  {{- .Values.gateway.tls -}}
{{- else if not (kindIs "invalid" .Values.ingress.tls) -}}
  {{- .Values.ingress.tls -}}
{{- else -}}
  {{- false -}}
{{- end -}}
{{- end -}}

{{/*
Whether the Ingress resource itself renders `spec.tls`.
Explicit `ingress.tls` wins (e.g. `public.tls: true` with `ingress.tls: false` for upstream TLS
termination); otherwise inherits `public.tls` (default `false`).
*/}}
{{- define "logfire.ingress_tls" -}}
{{- $public := .Values.public | default dict -}}
{{- if not (kindIs "invalid" .Values.ingress.tls) -}}
  {{- .Values.ingress.tls -}}
{{- else if not (kindIs "invalid" $public.tls) -}}
  {{- $public.tls -}}
{{- else -}}
  {{- false -}}
{{- end -}}
{{- end -}}

{{/*
Whether the chart-created Gateway uses HTTPS listeners.
Explicit `gateway.tls` wins; otherwise inherits `public.tls`, then legacy `ingress.tls` (default `false`).
*/}}
{{- define "logfire.gateway_tls" -}}
{{- $public := .Values.public | default dict -}}
{{- if not (kindIs "invalid" .Values.gateway.tls) -}}
  {{- .Values.gateway.tls -}}
{{- else if not (kindIs "invalid" $public.tls) -}}
  {{- $public.tls -}}
{{- else if not (kindIs "invalid" .Values.ingress.tls) -}}
  {{- .Values.ingress.tls -}}
{{- else -}}
  {{- false -}}
{{- end -}}
{{- end -}}

{{- define "logfire.primary_hostname" -}}
{{- with (include "logfire.effective_hostnames" . | fromJson).hosts -}}
{{- first . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.all_hostnames_string" -}}
{{- join " " (include "logfire.effective_hostnames" . | fromJson).hosts -}}
{{- end -}}

{{- define "logfire.url" -}}
{{- with include "logfire.primary_hostname" . | trim -}}
{{ include "logfire.effective_tls" $ | eq "true" | ternary "https" "http" }}://{{ . }}
{{- end -}}
{{- end -}}

{{/*
MailDev hostname: prefers `maildev.hostname`, falling back to legacy `gateway.maildevHostname`
or `ingress.maildevHostname` for the enabled exposure resource.
*/}}
{{- define "logfire.maildev_hostname" -}}
{{- $maildev := .Values.maildev | default dict -}}
{{- if $maildev.hostname -}}
  {{- $maildev.hostname -}}
{{- else if .Values.gateway.enabled -}}
  {{- .Values.gateway.maildevHostname | default "" -}}
{{- else if .Values.ingress.enabled -}}
  {{- .Values.ingress.maildevHostname | default "" -}}
{{- end -}}
{{- end -}}

{{/*
The hostnames of the listeners that the Gateway created by the chart has, as {"hosts": [...]}: the UI hostnames,
the ingest-only hostnames, then the maildev hostname with `dev.deployMaildev`, unless another hostname is the
same, because two listeners with one port and hostname conflict. The listener of the hostname at index `i` is named `<base>`, `<base>-<i>`.
*/}}
{{- define "logfire.gateway_listener_hostnames" -}}
{{- $hosts := concat (include "logfire.effective_hostnames" . | fromJson).hosts (include "logfire.intake_hostnames" . | fromJson).hosts -}}
{{- $maildev := include "logfire.maildev_hostname" . | trim -}}
{{- if and .Values.dev.deployMaildev $maildev (not (has $maildev $hosts)) -}}
  {{- $hosts = append $hosts $maildev -}}
{{- end -}}
{{- dict "hosts" $hosts | toJson -}}
{{- end -}}

{{/*
The parentRefs of an HTTPRoute, as YAML list items.
- `gateway.create: false`: the listeners are the customer's, so `gateway.sectionName` is used as given.
- `gateway.create: true` and no sectionName: one parentRef for the whole Gateway.
- `gateway.create: true` and a sectionName: the chart creates one listener per hostname, `<base>`, `<base>-1`, ...,
  where the base is `https` or `http`, or each `gateway.listeners[].name`. A sectionName that is a base gets a
  parentRef to the listener of each hostname of the route. The name of one listener, such as `<base>-1`, is used
  as given, unless `public.intake` is set, because the route of the ingest-only hostnames could not attach to
  the listener of a UI hostname. Any other name fails.
Input: dict "ctx" <root> "hosts" <the hostnames of the route>.
*/}}
{{- define "logfire.gateway_parent_refs" -}}
{{- $gateway := .ctx.Values.gateway -}}
{{- $sections := list ($gateway.sectionName | default "") -}}
{{- if and $gateway.create $gateway.sectionName -}}
  {{- $listenerHosts := (include "logfire.gateway_listener_hostnames" .ctx | fromJson).hosts -}}
  {{- $bases := list -}}
  {{- range $gateway.listeners -}}
    {{- $bases = append $bases .name -}}
  {{- end -}}
  {{- $bases = $bases | default (list (ternary "https" "http" (include "logfire.gateway_tls" .ctx | eq "true"))) -}}
  {{- $names := list -}}
  {{- range $base := $bases -}}
    {{- range $index := until (int (max 1 (len $listenerHosts))) -}}
      {{- $names = append $names (ternary $base (printf "%s-%d" $base $index) (eq $index 0)) -}}
    {{- end -}}
  {{- end -}}
  {{- if has $gateway.sectionName $bases -}}
    {{- $sections = list -}}
    {{- range $host := .hosts -}}
      {{- $index := 0 -}}
      {{- range $i, $listenerHost := $listenerHosts -}}
        {{- if eq (toString $listenerHost) (toString $host) -}}{{- $index = $i -}}{{- end -}}
      {{- end -}}
      {{- $sections = append $sections (ternary $gateway.sectionName (printf "%s-%d" $gateway.sectionName $index) (eq $index 0)) -}}
    {{- end -}}
  {{- else if and (has $gateway.sectionName $names) (include "logfire.intake_hostnames" .ctx | fromJson).hosts -}}
    {{- fail (printf "gateway.sectionName %q names one listener, but with public.intake the UI route and the ingest-only route attach to different listeners. Use one of: %s, or leave it empty." $gateway.sectionName (join ", " $bases)) -}}
  {{- else if not (has $gateway.sectionName $names) -}}
    {{- fail (printf "gateway.sectionName %q is not a listener of the Gateway that the chart creates. Use one of: %s, or leave it empty." $gateway.sectionName (join ", " $bases)) -}}
  {{- end -}}
{{- end -}}
{{- range $sections }}
- name: {{ $gateway.name | default "logfire-gateway" }}
  {{- if and (not $gateway.create) $gateway.namespace }}
  namespace: {{ $gateway.namespace }}
  {{- end }}
  {{- if . }}
  sectionName: {{ . }}
  {{- end }}
{{- end }}
{{- end -}}

{{/* The paths that an ingest-only hostname serves: the ones that `logfire-service` sends to the ingest
backend, the intake OAuth metadata, the SDK's token check and the health check. Space separated. */}}
{{- define "logfire.intake_paths" -}}
/v1/traces /v1/metrics /v1/logs /v1/firehose/logs /v1development/profiles /.well-known/oauth-protected-resource/v1 /v1/info /health
{{- end -}}

{{/* The ingest-only hostnames, as {"hosts": [...]}, empty when `public` or `public.intake` is null. */}}
{{- define "logfire.intake_hostnames" -}}
{{- dict "hosts" ((.Values.public | default dict).intake | default list) | toJson -}}
{{- end -}}

{{/* Every hostname that serves the UI, lowercase and deduplicated, as {"hosts": [...]}. */}}
{{- define "logfire.frontend_hostnames" -}}
{{- $hosts := list -}}
{{- range (include "logfire.effective_hostnames" . | fromJson).hosts -}}
  {{- $h := lower (toString .) -}}
  {{- if not (has $h $hosts) -}}
    {{- $hosts = append $hosts $h -}}
  {{- end -}}
{{- end -}}
{{- if .Values.ingress.enabled -}}
  {{- range (include "logfire.ingress_hostnames" . | fromJson).hosts -}}
    {{- $h := lower (toString .) -}}
    {{- if not (has $h $hosts) -}}
      {{- $hosts = append $hosts $h -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- dict "hosts" $hosts | toJson -}}
{{- end -}}

{{/* Where SDKs and browsers send telemetry: the first ingest-only hostname, else the Logfire URL. */}}
{{- define "logfire.intake_base_url" -}}
{{- with (include "logfire.intake_hostnames" . | fromJson).hosts -}}
{{ include "logfire.effective_tls" $ | eq "true" | ternary "https" "http" }}://{{ first . }}
{{- else -}}
{{ include "logfire.url" . | trim }}
{{- end -}}
{{- end -}}

{{/* Dedicated OTLP base URL written to frontend `window.appConfig.otlpBaseUrl`.
Set only when `public.intake` is configured, so single-host installs, UI aliases,
and `kubectl port-forward` keep using `window.location.host`. */}}
{{- define "logfire.frontend_otlp_base_url" -}}
{{- if (include "logfire.intake_hostnames" . | fromJson).hosts -}}
{{ include "logfire.intake_base_url" . | trim }}
{{- end -}}
{{- end -}}

{{/* A regex for HAProxy that matches any hostname in the list. Input: a list of hostnames. */}}
{{- define "logfire.host_regex" -}}
{{- $quoted := list -}}
{{- range . -}}
  {{- $quoted = append $quoted (regexQuoteMeta (lower (toString .))) -}}
{{- end -}}
({{ join "|" $quoted }})
{{- end -}}

{{/* Public OTLP intake resource URL (RFC 8707 audience). */}}
{{- define "logfire.intakeOauthResourceUrl" -}}
{{- dig "intakeOauthResourceUrl" "" (.Values.public | default dict) | default (printf "%s/v1" (include "logfire.intake_base_url" . | trim)) -}}
{{- end -}}

{{/* Public AI gateway resource URL (RFC 8707 audience). */}}
{{- define "logfire.gatewayOauthResourceUrl" -}}
{{- $gwOauth := dig "oauth" dict (.Values.aiGateway | default dict) -}}
{{- if get $gwOauth "resourceUrl" -}}
{{- get $gwOauth "resourceUrl" -}}
{{- else if (include "logfire.aiGatewayEnabled" .) -}}
{{- printf "%s/proxy" (include "logfire.url" . | trim) -}}
{{- end -}}
{{- end -}}

{{- define "logfire.all_urls" -}}
{{- $scheme := include "logfire.effective_tls" . | eq "true" | ternary "https" "http" -}}
{{- $urls := list -}}
{{- range (include "logfire.effective_hostnames" . | fromJson).hosts -}}
  {{- $urls = append $urls (printf "%s://%s" $scheme .) -}}
{{- end -}}
{{- join " " $urls -}}
{{- end -}}

{{- define "logfire.serviceHost" -}}
{{- printf "%s.%s.svc.%s" .serviceName .ctx.Release.Namespace
    (.ctx.Values.clusterDomain | default "cluster.local") -}}
{{- end -}}

{{/*
Fleet: "true" when `fleet.enabled` is set. The OpAMP server and Fleet control render, `/v1/opamp`
routes to the OpAMP server, and the backend and auth services turn their Fleet routes on.
*/}}
{{- define "logfire.fleet.enabled" -}}
{{- dig "enabled" false (.Values.fleet | default dict) -}}
{{- end -}}

{{/* The OpAMP server's public listener port: the in-cluster HTTPS port with in-cluster TLS. */}}
{{- define "logfire.fleet.opampPort" -}}
{{- include "logfire.port" (dict "port" 4320 "root" .) -}}
{{- end -}}

{{/* Fleet control's plain HTTP port. With in-cluster TLS it also serves `inClusterTls.httpsPort`. */}}
{{- define "logfire.fleet.controlPort" -}}
4322
{{- end -}}

{{/*
Where agents connect: `fleet.opampUrl`, or `/v1/opamp` on the primary hostname, `wss://` when the
public hostname serves TLS. The backend hands this URL out in setup commands and enrollment, and
the OpAMP server only accepts credentials issued for it.
*/}}
{{- define "logfire.fleet.opampUrl" -}}
{{- $fleet := .Values.fleet | default dict -}}
{{- if get $fleet "opampUrl" -}}
{{- get $fleet "opampUrl" -}}
{{- else -}}
{{- $host := include "logfire.primary_hostname" . | trim -}}
{{- if $host -}}
{{- printf "%s://%s/v1/opamp" (ternary "wss" "ws" (include "logfire.effective_tls" . | eq "true")) $host -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "logfire.scheme" -}}
{{- if .Values.inClusterTls.enabled -}}
https
{{- else -}}
http
{{- end -}}
{{- end -}}

{{/* `.port`, or the in-cluster HTTPS port when in-cluster TLS is enabled. */}}
{{- define "logfire.port" -}}
{{- if .root.Values.inClusterTls.enabled -}}
{{- .root.Values.inClusterTls.httpsPort -}}
{{- else -}}
{{- .port -}}
{{- end -}}
{{- end -}}

{{- define "logfire.grpcIngest.enabled" -}}
{{- dig "enabled" false (.Values.grpcIngest | default dict) -}}
{{- end -}}

{{/*
Port of the dedicated OTLP/gRPC listener on logfire-service (HAProxy).
gRPC needs HTTP/2 end to end and load balancers generally negotiate one protocol
per Service port, so gRPC gets a listener of its own instead of sharing the
HTTP frontend.
*/}}
{{- define "logfire.grpcIngest.haproxyPort" -}}8444{{- end -}}

{{/*
Port of the OTLP/gRPC listener on the ingest pods. This must stay at the server's
default OTLP/gRPC port: the ingest entrypoint is not passed an explicit gRPC port,
so it binds the default.
*/}}
{{- define "logfire.grpcIngest.backendPort" -}}4317{{- end -}}

{{/*
appProtocol for the gRPC Service port on logfire-service. Controllers use this to
select HTTP/2 towards the backend. `kubernetes.io/h2c` is the standard value for
cleartext HTTP/2; `tls` applies when the listener serves TLS via inClusterTls
so service meshes such as Istio do not misparse TLS as cleartext h2c (set
`grpcIngest.appProtocol: HTTP2` on controllers like GKE Gateway that map HTTP2 to TLS).
*/}}
{{- define "logfire.grpcIngest.appProtocol" -}}
{{- $explicit := dig "appProtocol" "" (.Values.grpcIngest | default dict) -}}
{{- if $explicit -}}
{{- $explicit -}}
{{- else if (include "logfire.inClusterTls.enabled" . | eq "true") -}}
tls
{{- else -}}
kubernetes.io/h2c
{{- end -}}
{{- end -}}

{{/*
OTLP collector gRPC service names, as a JSON array. A gRPC method path is
/<proto package>.<Service>/<Method>; the package and service form a single path
element, so route matches must name each service in full.
*/}}
{{- define "logfire.grpcIngest.collectorServices" -}}
{{- list
  "opentelemetry.proto.collector.trace.v1.TraceService"
  "opentelemetry.proto.collector.logs.v1.LogsService"
  "opentelemetry.proto.collector.metrics.v1.MetricsService"
| toJson -}}
{{- end -}}
