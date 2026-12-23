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
/v1/traces /v1/metrics /v1/logs /v1/firehose/logs /v1/firehose/metrics /v1/csp/logs /v1development/profiles /.well-known/oauth-protected-resource/v1 /v1/info /health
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
{{- .Values.intakeOauth.resourceUrl | default (printf "%s/v1" (include "logfire.intake_base_url" . | trim)) -}}
{{- end -}}

{{/* Public AI gateway resource URL (RFC 8707 audience). */}}
{{- define "logfire.gatewayOauthResourceUrl" -}}
{{- $gwOauth := include "logfire.aiGateway.oauth" . | fromJson -}}
{{- if get $gwOauth "resourceUrl" -}}
{{- get $gwOauth "resourceUrl" -}}
{{- else if (include "logfire.aiGateway.enabled" .) -}}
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

{{/*
Opt-in 3-port HAProxy listener isolation (`haproxy.listeners.*`).
Default is disabled (`false`), keeping existing single-listener rendering identical.
*/}}
{{- define "logfire.haproxy.listeners.enabled" -}}
{{- dig "listeners" "enabled" false (.Values.haproxy | default dict) -}}
{{- end -}}

{{- define "logfire.haproxy.listeners.publicEnabled" -}}
{{- and (include "logfire.haproxy.listeners.enabled" . | eq "true") (dig "listeners" "public" "enabled" true (.Values.haproxy | default dict)) -}}
{{- end -}}

{{- define "logfire.haproxy.listeners.privateEnabled" -}}
{{- and (include "logfire.haproxy.listeners.enabled" . | eq "true") (dig "listeners" "private" "enabled" true (.Values.haproxy | default dict)) -}}
{{- end -}}

{{- define "logfire.haproxy.listeners.publicPort" -}}
{{- int (dig "listeners" "public" "port" 8081 (.Values.haproxy | default dict)) -}}
{{- end -}}

{{- define "logfire.haproxy.listeners.privatePort" -}}
{{- int (dig "listeners" "private" "port" 8082 (.Values.haproxy | default dict)) -}}
{{- end -}}

{{- define "logfire.haproxy.listeners.publicServiceEnabled" -}}
{{- and (include "logfire.haproxy.listeners.publicEnabled" . | eq "true") (dig "listeners" "public" "service" "enabled" true (.Values.haproxy | default dict)) -}}
{{- end -}}

{{- define "logfire.haproxy.listeners.publicServiceName" -}}
{{- dig "listeners" "public" "service" "name" "logfire-service-public" (.Values.haproxy | default dict) -}}
{{- end -}}

{{/*
Target Kubernetes Service name and port for chart-managed Ingress and Gateway HTTPRoutes
as JSON `{"serviceName": ..., "port": ...}`.
When 3-port listener isolation and its public listener are enabled, public Ingress/HTTPRoute
traffic targets the isolated public listener (and dedicated public Service when enabled);
otherwise it targets `logfire-service` on `8080` (or `inClusterTls.httpsPort`).
*/}}
{{- define "logfire.haproxy.httpBackend" -}}
{{- if (include "logfire.haproxy.listeners.publicEnabled" . | eq "true") -}}
  {{- $svcName := ternary (include "logfire.haproxy.listeners.publicServiceName" .) "logfire-service" (include "logfire.haproxy.listeners.publicServiceEnabled" . | eq "true") -}}
  {{- dict "serviceName" $svcName "port" (int (include "logfire.haproxy.listeners.publicPort" .)) | toJson -}}
{{- else -}}
  {{- $port := ternary (int .Values.inClusterTls.httpsPort) 8080 (include "logfire.inClusterTls.enabled" . | eq "true") -}}
  {{- dict "serviceName" "logfire-service" "port" $port | toJson -}}
{{- end -}}
{{- end -}}

{{/*
Emit deduplicated `http-request del-header <name>` lines (case-insensitive deduplication).
Input: list of header names.
*/}}
{{- define "logfire.haproxy.delHeaders" -}}
{{- $seen := dict -}}
{{- range . -}}
  {{- $hdr := toString . | trim -}}
  {{- $key := lower $hdr -}}
  {{- if and $hdr (not (hasKey $seen $key)) -}}
    {{- $_ := set $seen $key true }}
http-request del-header {{ $hdr }}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Emit per-listener HAProxy header stripping, optional edge-token verification, and
`X-Logfire-Verified-Client-Ip` normalization rules.
Input: dict "ctx" <root> "listener" ("internal" | "public" | "private").
*/}}
{{- define "logfire.haproxy.listenerRules" -}}
{{- $ctx := .ctx -}}
{{- $listener := .listener -}}
{{- $listeners := dig "listeners" (dict) ($ctx.Values.haproxy | default dict) -}}
{{- $verifiedHdr := get $listeners "verifiedClientIpHeader" | default "X-Logfire-Verified-Client-Ip" -}}
{{- $globalStrip := get $listeners "stripHeaders" | default list -}}
{{- $edgeTokenCfg := dig "public" "edgeToken" (dict) $listeners -}}
{{- $edgeTokenHdr := get $edgeTokenCfg "headerName" | default "" -}}
{{- $lcfg := get $listeners $listener | default dict -}}
{{- $mode := get $lcfg "clientIpMode" | default (ternary "xff" "strip" (eq $listener "public")) -}}
{{- $listenerStrip := get $lcfg "stripHeaders" | default list -}}
{{- $stripList := list -}}
{{- if eq $listener "public" -}}
  {{- $digests := get $edgeTokenCfg "sha256Digests" | default list -}}
  {{- if $digests -}}
    {{- $exemptPaths := get $edgeTokenCfg "exemptPaths" | default list -}}
    {{- $lowerDigests := list -}}
    {{- range $digests -}}
      {{- $lowerDigests = append $lowerDigests (lower (toString .)) -}}
    {{- end }}
# Verify shared edge token by SHA-256 digest before stripping the header.
{{- if $exemptPaths }}
acl edge_token_exempt path -m str {{ join " " $exemptPaths }}
{{- end }}
acl edge_token_single req.fhdr_cnt({{ $edgeTokenHdr }}) eq 1
acl edge_token_valid req.fhdr({{ $edgeTokenHdr }}),sha2(256),hex,lower -m str {{ join " " $lowerDigests }}
http-request set-var(txn.edge_token_ok) bool(true) if edge_token_single edge_token_valid
http-request return status 403 content-type text/plain hdr Cache-Control no-store string "Forbidden\n" if{{ if $exemptPaths }} !edge_token_exempt{{ end }} !{ var(txn.edge_token_ok) -m bool }
  {{- end -}}
  {{- if eq $mode "xff" -}}
    {{- $hopIdx := int (get $lcfg "xffHopIndex" | default -1) }}
# Derive verified client IP from trusted L7 hop, strip spoofable headers, and restamp if valid.
http-request set-var(txn.verified_client_ip) req.hdr_ip(X-Forwarded-For,{{ $hopIdx }})
  {{- else if eq $mode "header" -}}
    {{- $srcHdr := get $lcfg "headerName" | default "" }}
# Derive verified client IP from proxy-overwritten single-IP header, strip spoofable headers, and restamp if valid.
http-request set-var(txn.verified_client_ip) req.hdr_ip({{ $srcHdr }}) if { req.fhdr_cnt({{ $srcHdr }}) eq 1 } !{ req.fhdr({{ $srcHdr }}) -m sub , }
  {{- else if eq $mode "src" }}
# Derive verified client IP from TCP/PROXY peer address and strip spoofable forwarding headers.
http-request set-var(txn.verified_client_ip) src
    {{- $stripList = append $stripList "X-Forwarded-For" -}}
  {{- end -}}
  {{- $stripList = concat $stripList (list $verifiedHdr $edgeTokenHdr) $globalStrip $listenerStrip -}}
  {{- include "logfire.haproxy.delHeaders" $stripList }}
http-request set-header {{ $verifiedHdr }} %[var(txn.verified_client_ip)] if { var(txn.verified_client_ip) -m found }
{{- else if eq $listener "private" -}}
  {{- if eq $mode "src" }}
# Private L4 listener: derive verified client IP from TCP/PROXY peer address and strip spoofable headers.
http-request set-var(txn.verified_client_ip) src
    {{- $stripList = concat (list "X-Forwarded-For" $verifiedHdr $edgeTokenHdr) $globalStrip $listenerStrip -}}
    {{- include "logfire.haproxy.delHeaders" $stripList }}
http-request set-header {{ $verifiedHdr }} %[var(txn.verified_client_ip)] if { var(txn.verified_client_ip) -m found }
  {{- else }}
# Private L4 listener: strip all forwarding and verified-IP headers (no option forwardfor).
    {{- $stripList = concat (list "X-Forwarded-For" "X-Real-IP" $verifiedHdr $edgeTokenHdr) $globalStrip $listenerStrip -}}
    {{- include "logfire.haproxy.delHeaders" $stripList }}
  {{- end -}}
{{- else if eq $listener "internal" -}}
  {{- if eq $mode "header" -}}
    {{- $srcHdr := get $lcfg "headerName" | default "" }}
# Internal listener bridge: derive verified client IP from configured single-IP header before stripping.
http-request set-var(txn.verified_client_ip) req.hdr_ip({{ $srcHdr }}) if { req.fhdr_cnt({{ $srcHdr }}) eq 1 } !{ req.fhdr({{ $srcHdr }}) -m sub , }
    {{- $stripList = concat (list $verifiedHdr $edgeTokenHdr) $globalStrip $listenerStrip -}}
    {{- include "logfire.haproxy.delHeaders" $stripList }}
http-request set-header {{ $verifiedHdr }} %[var(txn.verified_client_ip)] if { var(txn.verified_client_ip) -m found }
  {{- else }}
# Internal listener: strip verified-IP and external edge headers so in-cluster callers cannot spoof them.
    {{- $stripList = concat (list $verifiedHdr $edgeTokenHdr) $globalStrip $listenerStrip -}}
    {{- include "logfire.haproxy.delHeaders" $stripList }}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Shared HAProxy HTTP frontend body (logging, redaction, intake guard, strictHost, WebSocket,
Location rewrite, CORS, and backend routing). Used by `http-in` and, when 3-port listener
isolation is enabled, by `http-public` and `http-private` with zero drift.
Input: dict "ctx" <root> "accessLogSampling" <str> "aiGatewayEnabled" <str>
       "aiGatewayProxyTimeout" <str> "remoteMcpEnabled" <str> "fleetEnabled" <bool>
       "intakeHosts" <list> "strictHost" <bool> "listedHosts" <list>
       "includeXRealIp" <bool> "listener" <"" | "internal" | "public" | "private">.
*/}}
{{- define "logfire.haproxy.httpFrontendBody" -}}
{{- $ctx := .ctx -}}
{{- $accessLogSampling := .accessLogSampling -}}
{{- $aiGatewayEnabled := .aiGatewayEnabled -}}
{{- $aiGatewayProxyTimeout := .aiGatewayProxyTimeout -}}
{{- $remoteMcpEnabled := .remoteMcpEnabled -}}
{{- $fleetEnabled := .fleetEnabled -}}
{{- $intakeHosts := .intakeHosts -}}
{{- $strictHost := .strictHost -}}
{{- $listedHosts := .listedHosts -}}
{{- $includeXRealIp := .includeXRealIp -}}
{{- $listener := .listener | default "" -}}
{{- if $accessLogSampling }}
log stdout sample {{ $accessLogSampling }} local0 info warning
log stdout local0 err
option log-separate-errors
{{- else }}
log stdout local0 info
{{- end }}
log-format "%ci:%cp [%tr] %ft %b/%s %TR/%Tw/%Tc/%Tr/%Ta %ST %B %CC %CS %tsc %ac/%fc/%bc/%sc/%rc %sq/%bq %hr %hs \"%HM %[var(txn.log_path)] %HV\""
option http-keep-alive
no option httpclose
timeout http-keep-alive {{ $ctx.Values.keepAliveTimeout }}
timeout client {{ ternary $aiGatewayProxyTimeout "120s" (not (empty $aiGatewayEnabled)) }}
# URLs can contain credentials, so the log has no query string and no long path segment. A
# capability token is at least 36 characters, except for the 10-character short link code.
# `%HPO` applies the HAProxy log escaping. A comma in the pattern splits the converter arguments.
http-request set-var-fmt(txn.log_path) "%HPO"
http-request set-var(txn.log_path) var(txn.log_path),regsub('/[^/]{20}[^/]*','/[redacted]','g') if { path_len ge 21 }
http-request set-var-fmt(txn.log_path) "/l/[redacted]" if { path_beg /l/ } or { path -m sub % } { path,url_dec -m beg /l/ }
http-request set-var-fmt(txn.log_path) "/ui-api/short-link/[redacted]" if { path_beg /ui-api/short-link/ } or { path -m sub % } { path,url_dec -m beg /ui-api/short-link/ }
# Always derive X-Forwarded-Host from the request Host so clients cannot spoof it.
http-request set-header X-Forwarded-Host %[req.hdr(Host)]
{{- if $listener }}
{{- include "logfire.haproxy.listenerRules" (dict "ctx" $ctx "listener" $listener) }}
{{- end }}
{{- $verifiedHdrLower := lower (dig "listeners" "verifiedClientIpHeader" "X-Logfire-Verified-Client-Ip" ($ctx.Values.haproxy | default dict)) -}}
{{- if and $includeXRealIp (not (and $listener (eq $verifiedHdrLower "x-real-ip"))) }}
http-request set-header X-Real-IP %[src]
{{- end }}
{{- if or $intakeHosts $strictHost }}
http-request set-var-fmt(txn.host) "%[req.hdr(Host),lower]"
{{- end }}
{{- if $intakeHosts }}

# Intake guard. A request for an ingest-only hostname gets 404 unless its raw path is exactly an
# intake path, because ingress controllers differ in how they match and normalize paths. The host
# is compared without case, a trailing dot, or a port.
acl intake_request var(txn.host) -m reg ^{{ include "logfire.host_regex" $intakeHosts }}\.?(:.*)?$
acl intake_path path -m str {{ include "logfire.intake_paths" $ctx }}
http-request return status 404 content-type text/plain hdr Cache-Control no-store string "Not Found: this host serves only telemetry intake.\n" if intake_request !intake_path
{{- end }}

# Backend paths. The path of each backend, for strict host checks and routing below.
acl path_ingest path -i /v1/traces /v1/metrics /v1/logs /v1/firehose/logs /v1/firehose/metrics /v1/csp/logs /v1development/profiles
acl path_query_v2 path /v2/query
acl path_dex path_beg /auth-api
acl path_backend path_beg -i /ui-api/ /v1/ /api/
acl path_backend path_beg /.well-known/oauth-authorization-server /.well-known/openid-configuration
acl path_backend path -i /.well-known/oauth-protected-resource /.well-known/oauth-protected-resource/ /.well-known/oauth-protected-resource/v1
acl path_backend path_beg /integrations/
acl path_backend path /.well-known/passkey-endpoints /.well-known/oauth-client/logfire-cli
{{- if $aiGatewayEnabled }}
acl path_ai_gateway path /proxy
acl path_ai_gateway path_beg /proxy/
acl path_ai_gateway path /.well-known/oauth-protected-resource/proxy
acl path_ai_gateway path_beg /.well-known/oauth-protected-resource/proxy/
{{- end }}
{{- if $fleetEnabled }}
acl path_opamp path /v1/opamp
{{- end }}
{{- if $remoteMcpEnabled }}
acl path_remote_mcp path /mcp
acl path_remote_mcp path_beg /mcp/
acl path_remote_mcp path /.well-known/oauth-protected-resource/mcp
acl path_remote_mcp path_beg /.well-known/oauth-protected-resource/mcp/
{{- end }}

{{- if $strictHost }}

# Strict host enforcement. The UI answers 421 unless Host is a listed UI hostname or internal
# (the service name, an IP address, localhost, or empty). Matching is exact and ignores case.
acl hv_host_ok var(txn.host) -m str {{ join " " $listedHosts }}
acl hv_host_ok var(txn.host) -m reg ^logfire-service(\.{{ regexQuoteMeta $ctx.Release.Namespace }}(\.svc(\.{{ regexQuoteMeta ($ctx.Values.clusterDomain | default "cluster.local") }})?)?)?\.?(:[0-9]+)?$
acl hv_host_ok var(txn.host) -m reg ^([0-9]{1,3}\.){3}[0-9]{1,3}(:[0-9]+)?$
acl hv_host_ok var(txn.host) -m reg ^\[[0-9a-f:.]+\](:[0-9]+)?$
acl hv_host_ok var(txn.host) -m reg ^localhost(:[0-9]+)?$
acl hv_host_ok var(txn.host) -m len 0

# The UI is the static frontend, `/ui-api` and `/auth-api`. A path that another backend owns, and
# `/health`, answer on any host. Other layers decode the path and resolve dot-segments, so a
# `/ui-api/` path in another case or encoded, and a path with a `.` or `..` segment or a `%00`,
# is checked as the UI.
acl hv_hidden_ui path,url_dec -i -m beg /ui-api/
acl hv_hidden_ui path,url_dec -m reg (^|/)\.\.?(/|$)
acl hv_hidden_ui path -m sub %00
http-request set-var(txn.hv_ui) bool(true) if path_dex or hv_hidden_ui
http-request set-var(txn.hv_ui) bool(true) if !path_ingest !path_query_v2 !path_backend{{ if $aiGatewayEnabled }} !path_ai_gateway{{ end }}{{ if $remoteMcpEnabled }} !path_remote_mcp{{ end }}{{ if $fleetEnabled }} !path_opamp{{ end }} !{ path /health }
acl hv_ui var(txn.hv_ui) -m bool
http-request return status 421 content-type text/plain hdr Cache-Control no-store string "Misdirected Request: this host does not serve the Logfire UI.\n" if !hv_host_ok hv_ui
{{- end }}

# Handle WebSocket upgrade headers
acl is_websocket hdr(Upgrade) -i WebSocket
http-request set-header Connection Upgrade if is_websocket

{{- /* The upstream names are the `serviceName` of each backend below. */}}
{{- $upstreamServices := list "logfire-backend" "logfire-frontend-service" "logfire-dex" "logfire-ff-ingest" "logfire-ff-query-api" "logfire-ai-gateway" "logfire-remote-mcp" }}
{{- if $fleetEnabled }}
{{- $upstreamServices = append $upstreamServices "logfire-opamp" }}
{{- end }}

# HAProxy sends each upstream `<service>.<namespace>.svc.<clusterDomain>` as Host, and a service
# may put that name in a redirect. Keep only the path and query, so the browser stays on the host
# it asked. Only Logfire's own services are rewritten. `fhdr` reads the whole line, because a
# comma in the query of another host's URL would otherwise split it. A path that starts with `//`
# or `/\`, or with a control character such as a tab, is left alone: a browser would read the
# rewritten value as another host.
acl has_location res.hdr(Location) -m found
acl location_in_cluster res.fhdr(Location) -i -m reg ^https?://({{ join "|" $upstreamServices }})\.{{ regexQuoteMeta $ctx.Release.Namespace }}\.svc(\.{{ regexQuoteMeta ($ctx.Values.clusterDomain | default "cluster.local") }})?(:[0-9]+)?(/([^/\\\\[:cntrl:]]|$)|\?|$)
http-response replace-header Location (?i)^https?://[^/?]*(/.*)$ \1 if has_location location_in_cluster
http-response replace-header Location (?i)^https?://[^/?]*(\?.*)?$ /\1 if has_location location_in_cluster

# CORS. Every public UI URL is an allowed origin (exact match only).
acl has_origin req.hdr(Origin) -m found
acl is_options method OPTIONS
acl cors_path path -i /v1/traces /v1/metrics /v1/logs /v1development/profiles
acl cors_path path_beg -i /ui-api/ /v1/ /api/
acl is_allowed_origin req.hdr(Origin) -i -m str {{ include "logfire.all_urls" $ctx }}
http-request set-var(txn.origin) req.hdr(Origin) if has_origin is_allowed_origin
http-request set-var(txn.is_origin_allowed) bool(true) if has_origin is_allowed_origin

# A browser reads `*` literally when a request has credentials, so the preflight lists the
# methods and request headers that clients send cross-origin and allows credentials. The
# preflight comes after strict host checks, so it gets the same answer as the request.
http-request return status 204 hdr "Access-Control-Allow-Origin" "%[req.hdr(Origin)]" hdr "Access-Control-Allow-Credentials" "true" hdr "Vary" "Origin" hdr "Access-Control-Allow-Methods" "GET,HEAD,POST,PUT,PATCH,DELETE" hdr "Access-Control-Allow-Headers" "Authorization,Content-type,X-Logfire-Context,If-None-Match,Content-Encoding,X-PostHog-Session-Id" hdr "Access-Control-Max-Age" "1728000" if has_origin is_options is_allowed_origin cors_path

http-response set-header Access-Control-Allow-Origin "%[var(txn.origin)]" if { var(txn.is_origin_allowed) -m bool }
http-response add-header Vary Origin unless { res.hdr(Vary) -i -m str Origin }
{{- if $accessLogSampling }}
# Elevate 4xx responses (including HAProxy-generated 404/421) to err so they bypass info sampling.
http-after-response set-log-level err if { status 400:499 }
{{- end }}

use_backend logfire-ingest if path_ingest
use_backend logfire-ff-query-api if path_query_v2
use_backend logfire-dex if path_dex
{{- if $fleetEnabled }}
use_backend logfire-opamp if path_opamp
{{- end }}
{{- if $aiGatewayEnabled }}
use_backend logfire-ai-gateway if path_ai_gateway
{{- end }}
{{- if $remoteMcpEnabled }}
use_backend logfire-remote-mcp if path_remote_mcp
{{- end }}
use_backend logfire-backend if path_backend

default_backend logfire-frontend
{{- end -}}
