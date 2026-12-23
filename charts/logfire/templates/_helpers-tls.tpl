{{/*
In-cluster TLS, trusted CA bundle, PostgreSQL CA bundle, and SMTP TLS helpers.
*/}}

{{/*
External PostgreSQL CA bundle helpers (`postgres.caBundle`).
Mounts the CA certificate at `/etc/logfire/postgres-ca/ca.crt` directly (no init container needed)
and sets `PGSSLROOTCERT` across PostgreSQL-connecting workloads (Python `psycopg`/libpq, Rust
FusionFire, migration jobs, and the task-runner `wait-for-absurd-schema` init container), wires
`storage.config.ssl.caFile` on `logfire-dex` when using PostgreSQL storage, and feeds the bundle
into `logfire-ai-gateway`'s `NODE_EXTRA_CA_CERTS` bundle. Ignored when `dev.deployPostgres` is true.
*/}}
{{- define "logfire.postgres.caBundle.configMapName" -}}
{{- printf "%s-postgres-ca" (include "logfire.fullname" . | trunc 51 | trimSuffix "-") -}}
{{- end -}}

{{- define "logfire.postgres.caBundle.mountPath" -}}
/etc/logfire/postgres-ca
{{- end -}}

{{- define "logfire.postgres.caBundle.filePath" -}}
/etc/logfire/postgres-ca/ca.crt
{{- end -}}

{{- define "logfire.postgres.caBundle.source" -}}
{{- $ca := (.Values.postgres | default dict).caBundle | default dict -}}
{{- $cmName := dig "existingConfigMap" "name" "" $ca | default "" | toString | trim -}}
{{- $secName := dig "existingSecret" "name" "" $ca | default "" | toString | trim -}}
{{- $pem := dig "pem" "" $ca | default "" | toString | replace "\r\n" "\n" | trim -}}
{{- if .Values.dev.deployPostgres -}}
{{- dict "enabled" false "kind" "" "name" "" "key" "" "inline" false | toJson -}}
{{- else if $cmName -}}
{{- $key := (dig "existingConfigMap" "key" "" $ca | default "" | toString | trim) | default "ca.crt" -}}
{{- dict "enabled" true "kind" "configMap" "name" $cmName "key" $key "inline" false | toJson -}}
{{- else if $secName -}}
{{- $key := (dig "existingSecret" "key" "" $ca | default "" | toString | trim) | default "ca.crt" -}}
{{- dict "enabled" true "kind" "secret" "name" $secName "key" $key "inline" false | toJson -}}
{{- else if $pem -}}
{{- dict "enabled" true "kind" "configMap" "name" (include "logfire.postgres.caBundle.configMapName" .) "key" "ca.crt" "inline" true | toJson -}}
{{- else -}}
{{- dict "enabled" false "kind" "" "name" "" "key" "" "inline" false | toJson -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.caBundle.enabled" -}}
{{- if (include "logfire.postgres.caBundle.source" . | fromJson).enabled -}}
true
{{- end -}}
{{- end -}}

{{/*
`PGSSLROOTCERT` env entry for PostgreSQL-connecting containers.
Pass `(dict "ctx" . "serviceName" $serviceName)` (plus `"skipOverrideCheck" true` for containers
that do not render `<service>.env`, such as init containers and migration jobs). Skips rendering
when `<service>.env` already defines `PGSSLROOTCERT`.
*/}}
{{- define "logfire.postgres.caBundle.env" -}}
{{- $ctx := .ctx -}}
{{- if include "logfire.postgres.caBundle.enabled" $ctx -}}
{{- $skip := false -}}
{{- if and (not .skipOverrideCheck) .serviceName -}}
  {{- $ownNames := include "logfire.serviceEnvNames" (dict "Values" $ctx.Values "serviceName" .serviceName) | fromJson -}}
  {{- if hasKey $ownNames "PGSSLROOTCERT" -}}
    {{- $skip = true -}}
  {{- end -}}
{{- end -}}
{{- if not $skip }}
- name: PGSSLROOTCERT
  value: {{ include "logfire.postgres.caBundle.filePath" $ctx }}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.caBundle.volumeMount" -}}
{{- if include "logfire.postgres.caBundle.enabled" . -}}
- name: logfire-postgres-ca
  mountPath: {{ include "logfire.postgres.caBundle.mountPath" . }}
  readOnly: true
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.caBundle.volume" -}}
{{- $src := include "logfire.postgres.caBundle.source" . | fromJson -}}
{{- if $src.enabled -}}
- name: logfire-postgres-ca
  {{- if eq $src.kind "configMap" }}
  configMap:
    name: {{ $src.name | quote }}
    items:
      - key: {{ $src.key | quote }}
        path: ca.crt
  {{- else }}
  secret:
    secretName: {{ $src.name | quote }}
    items:
      - key: {{ $src.key | quote }}
        path: ca.crt
  {{- end }}
{{- end -}}
{{- end -}}

{{/*
Roll long-running PostgreSQL workloads when inline `postgres.caBundle.pem` changes. Emits nothing
when `postgres.caBundle` is disabled or backed by an external ConfigMap/Secret.
*/}}
{{- define "logfire.postgres.caBundle.checksumAnnotation" -}}
{{- $src := include "logfire.postgres.caBundle.source" . | fromJson -}}
{{- if and $src.enabled $src.inline -}}
{{- $pem := (dig "caBundle" "pem" "" (.Values.postgres | default dict)) | default "" | toString | replace "\r\n" "\n" | trim -}}
checksum/postgres-ca: {{ $pem | sha256sum }}
{{- end -}}
{{- end -}}

{{/*
The CA bundle that verifies the SMTP server certificate, for relays signed by an internal CA.
Not used with the bundled maildev, which replaces smtp.host.
*/}}
{{- define "logfire.smtp.caBundle.source" -}}
{{- $caBundle := (.Values.smtp | default dict).caBundle | default dict -}}
{{- if and (not .Values.dev.deployMaildev)
    (or (dig "existingConfigMap" "name" "" $caBundle) (dig "existingSecret" "name"
    "" $caBundle)) -}}
true
{{- end -}}
{{- end -}}

{{/* The SMTP CA bundle reaches the client through `logfire.trustedCa.env`. */}}
{{- define "logfire.smtp.tlsEnv" -}}
{{- $validateCerts := index (include "logfire.smtp.validateCerts" . | fromJson) "value" -}}
{{- if and (not .Values.dev.deployMaildev) (not (kindIs "invalid" $validateCerts)) }}
- name: SMTP_VALIDATE_CERTS
  value: {{ $validateCerts | toString | quote }}
{{- end }}
{{- end -}}

{{/*
Trusted CA bundle: extra CA certificates for outbound TLS, such as a `rediss://` Redis or an
SMTP relay signed by a private CA. `trustedCaBundle` reaches every service in the list below.
`smtp.caBundle` reaches only the two services that send email.

The `trusted-ca-bundle` init container joins the certificates into one file in an emptyDir. It runs
Python in the backend image for every service, so no service image needs a shell for it.
Python (OpenSSL, httpx) and Rust (`rustls-native-certs`) read the file through `SSL_CERT_FILE`,
which replaces their default trust store. So the file starts with the system bundle of the backend
image, and public endpoints such as object storage and model providers stay trusted.

The AI gateway runs on Node, which ignores `SSL_CERT_FILE`. It reads the file through
`NODE_EXTRA_CA_CERTS`, which adds to the built-in roots of Node. That variable takes one file, so
the file also holds the in-cluster CA when in-cluster TLS is enabled.

The other in-cluster TLS clients are unaffected. They trust `LOGFIRE_CA_PATH` explicitly.
*/}}
{{- define "logfire.trustedCa.sources" -}}
{{- $ctx := .ctx -}}
{{- $sources := list -}}
{{- $trusted := $ctx.Values.trustedCaBundle | default dict -}}
{{- if and (has .serviceName (list
    "logfire-backend" "logfire-backend-auth" "logfire-worker" "logfire-task-runner"
    "logfire-alert-runner" "logfire-remote-mcp" "logfire-ai-gateway" "logfire-fleet-control"
    "logfire-ff-ingest"
    "logfire-ff-ingest-processor" "logfire-ff-query-api" "logfire-ff-query-worker"
    "logfire-ff-crud-api" "logfire-ff-maintenance-scheduler" "logfire-ff-maintenance-worker"
    "logfire-ff-compaction-worker"))
    (or (dig "existingConfigMap" "name" "" $trusted) (dig "existingSecret" "name" "" $trusted)) -}}
  {{- $sources = append $sources (dict "bundle" $trusted "path" "trusted-ca.crt") -}}
{{- end -}}
{{- if and (has .serviceName (list "logfire-task-runner" "logfire-worker"))
    (include "logfire.smtp.caBundle.source" $ctx) -}}
  {{- $sources = append $sources (dict "bundle" $ctx.Values.smtp.caBundle "path" "smtp-ca.crt") -}}
{{- end -}}
{{- if and (eq .serviceName "logfire-ai-gateway")
    (include "logfire.postgres.caBundle.enabled" $ctx) -}}
  {{- $pgCa := include "logfire.postgres.caBundle.source" $ctx | fromJson -}}
  {{- $pgBundle := ternary
      (dict "existingConfigMap" (dict "name" $pgCa.name "key" $pgCa.key))
      (dict "existingSecret" (dict "name" $pgCa.name "key" $pgCa.key))
      (eq $pgCa.kind "configMap") -}}
  {{- $sources = append $sources (dict "bundle" $pgBundle "path" "postgres-ca.crt") -}}
{{- end -}}
{{- dict "sources" $sources | toJson -}}
{{- end -}}

{{/* "true" when the service trusts extra CA certificates. Pass (dict "ctx" . "serviceName"
    $serviceName). */}}
{{- define "logfire.trustedCa.enabled" -}}
{{- if (include "logfire.trustedCa.sources" . | fromJson).sources -}}
true
{{- end -}}
{{- end -}}

{{- define "logfire.trustedCa.env" -}}
{{- if include "logfire.trustedCa.enabled" . -}}
- name: {{ ternary "NODE_EXTRA_CA_CERTS" "SSL_CERT_FILE" (eq .serviceName "logfire-ai-gateway") }}
  value: /etc/logfire/trusted-ca/ca-bundle.crt
{{- end -}}
{{- end -}}

{{- define "logfire.trustedCa.volumeMount" -}}
{{- if include "logfire.trustedCa.enabled" . -}}
- name: logfire-trusted-ca
  mountPath: /etc/logfire/trusted-ca
  readOnly: true
{{- end -}}
{{- end -}}

{{- define "logfire.trustedCa.volumes" -}}
{{- with (include "logfire.trustedCa.sources" . | fromJson).sources -}}
- name: logfire-trusted-ca-sources
  projected:
    sources:
      {{- range . }}
      {{- $fromConfigMap := dig "existingConfigMap" "name" "" .bundle | empty | not }}
      {{- $kind := ternary "configMap" "secret" $fromConfigMap }}
      {{- $source := get .bundle (ternary "existingConfigMap" "existingSecret" $fromConfigMap) }}
      - {{ $kind }}:
          name: {{ $source.name }}
          items:
            - key: {{ dig "key" "ca.crt" $source }}
              path: {{ .path }}
      {{- end }}
- name: logfire-trusted-ca
  emptyDir:
    sizeLimit: 16Mi
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.enabled" -}}
{{- .Values.inClusterTls.enabled | default false -}}
{{- end -}}

{{/* An HAProxy server line, with in-cluster TLS when enabled. */}}
{{- define "logfire.inClusterTls.haproxyUpstream" -}}
{{- $ctx := .ctx -}}
{{- $tls := include "logfire.inClusterTls.enabled" $ctx | eq "true" -}}
{{- $host := include "logfire.serviceHost" . -}}
{{- $certificateHost := include "logfire.serviceHost"
    (dict "ctx" $ctx "serviceName" (.certificateServiceName | default .serviceName)) -}}
{{- $isTemplate := not (empty .replicas) -}}
{{- $alpn := get . "alpn" | default "" -}}
{{- if $isTemplate -}}
server-template {{ .name }} 1-{{ .replicas }}
{{- else -}}
server {{ .name }}
{{- end }} {{ $host }}.:{{ ternary $ctx.Values.inClusterTls.httpsPort .cleartextPort $tls }}
{{- with .options }} {{ . }}{{ end }}
{{- if
    $tls }} ssl verify required ca-file /usr/local/etc/haproxy/ca/ca.crt sni str({{ $certificateHost }}) verifyhost {{ $certificateHost }}
{{- with $alpn }} alpn {{ . }}{{ end }}
{{- if hasKey . "checkSsl" | ternary .checkSsl true }} check-ssl{{ end }}
{{- end }}
{{- if not $isTemplate }} init-addr last,libc,none{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.secretName" -}}
{{- $prefix := .ctx.Values.inClusterTls.secretNamePrefix | default .ctx.Release.Name -}}
{{- printf "%s-%s-tls" $prefix .serviceName -}}
{{- end -}}

{{- define "logfire.inClusterTls.certs.mode" -}}
{{- dig "certs" "mode" "existingSecrets" .Values.inClusterTls -}}
{{- end -}}

{{- define "logfire.inClusterTls.certs.isCertManager" -}}
{{- eq (include "logfire.inClusterTls.certs.mode" .) "certManager" -}}
{{- end -}}

{{- define "logfire.inClusterTls.certs.certManager.issuerRef.kind" -}}
{{- dig "certs" "certManager" "issuerRef" "kind" "Issuer" .Values.inClusterTls -}}
{{- end -}}

{{- define "logfire.inClusterTls.certs.certManager.issuerRef.name" -}}
{{- dig "certs" "certManager" "issuerRef" "name" "" .Values.inClusterTls -}}
{{- end -}}

{{- define "logfire.inClusterTls.certs.certManager.autoIssuer" -}}
{{- and (include "logfire.inClusterTls.certs.isCertManager" . | eq "true")
    (not (include "logfire.inClusterTls.certs.certManager.issuerRef.name" .)) -}}
{{- end -}}

{{- define "logfire.inClusterTls.certs.certManager.autoCaSecretName" -}}
{{- printf "%s-incluster-ca" .Release.Name -}}
{{- end -}}

{{- define "logfire.inClusterTls.https.servicePort" -}}
{{- if include "logfire.inClusterTls.enabled" .ctx | eq "true" -}}
- name: {{ .name | default "https" }}
  port: {{ .ctx.Values.inClusterTls.httpsPort }}
  targetPort: {{ .targetPort | default "https" }}
  appProtocol: HTTPS
  protocol: TCP
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.https.containerPort" -}}
{{- if include "logfire.inClusterTls.enabled" .ctx | eq "true" -}}
- name: {{ .name | default "https" }}
  containerPort: {{ .ctx.Values.inClusterTls.httpsPort }}
  protocol: TCP
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.server.checksumAnnotation" -}}
{{- $ctx := .ctx -}}
{{- if include "logfire.inClusterTls.enabled" $ctx | eq "true" -}}
{{- $secretName := include "logfire.inClusterTls.secretName" . -}}
{{ .annotationKey | default "checksum/incluster-tls-cert" }}: {{ include "utils.secretChecksum"
    (dict "ctx" $ctx "name" $secretName "key" (.secretKey | default "tls.crt")) }}
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.server.volumeMount" -}}
{{- if include "logfire.inClusterTls.enabled" .ctx | eq "true" -}}
- name: {{ .volumeName | default "logfire-incluster-tls" }}
  mountPath: {{ .mountPath | default "/etc/tls" }}
  readOnly: true
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.server.volume" -}}
{{- if include "logfire.inClusterTls.enabled" .ctx | eq "true" -}}
- name: {{ .volumeName | default "logfire-incluster-tls" }}
  secret:
    secretName: {{ include "logfire.inClusterTls.secretName" . }}
    items:
      - key: tls.crt
        path: {{ .crtPath | default "tls.crt" }}
      - key: tls.key
        path: {{ .keyPath | default "tls.key" }}
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.caBundle.volumeMount" -}}
{{- if include "logfire.inClusterTls.enabled" .ctx | eq "true" -}}
- name: {{ .volumeName | default "logfire-incluster-ca-bundle" }}
  mountPath: {{ .mountPath }}
  readOnly: true
{{- end -}}
{{- end -}}

{{- define "logfire.inClusterTls.caBundle.volume" -}}
{{- $ctx := .ctx -}}
{{- if include "logfire.inClusterTls.enabled" $ctx | eq "true" -}}
{{- $caBundle := $ctx.Values.inClusterTls.caBundle -}}
{{- $caBundleSecretName := dig "existingSecret" "name" "" $caBundle -}}
- name: {{ .volumeName | default "logfire-incluster-ca-bundle" }}
  {{- if $caBundle.existingConfigMap.name }}
  configMap:
    name: {{ $caBundle.existingConfigMap.name }}
    items:
      - key: {{ $caBundle.existingConfigMap.key | default "ca.crt" }}
        path: ca.crt
  {{- else if $caBundleSecretName }}
  secret:
    secretName: {{ $caBundleSecretName }}
    items:
      - key: {{ dig "existingSecret" "key" "ca.crt" $caBundle }}
        path: ca.crt
  {{- else if include "logfire.inClusterTls.certs.certManager.autoIssuer" $ctx | eq "true" }}
  secret:
    secretName: {{ include "logfire.inClusterTls.certs.certManager.autoCaSecretName" $ctx }}
    items:
      - key: tls.crt
        path: ca.crt
  {{- end }}
{{- end -}}
{{- end -}}

{{/*
Standard in-cluster HTTPS server env vars for Python/HTTP services (`HTTPS_PORT`, `TLS_CERT_PATH`,
`TLS_KEY_PATH`, and optional `LOGFIRE_CA_PATH` when "includeCaPath" is true).
Pass (dict "ctx" .) or (dict "ctx" . "includeCaPath" true).
*/}}
{{- define "logfire.inClusterTls.serverEnv" -}}
{{- if (include "logfire.inClusterTls.enabled" .ctx | eq "true") -}}
{{- if .includeCaPath }}
- name: LOGFIRE_CA_PATH
  value: /etc/logfire/incluster-ca/ca.crt
{{- end }}
- name: HTTPS_PORT
  value: "{{ .ctx.Values.inClusterTls.httpsPort }}"
- name: TLS_CERT_PATH
  value: "/etc/tls/tls.crt"
- name: TLS_KEY_PATH
  value: "/etc/tls/tls.key"
{{- end -}}
{{- end -}}
