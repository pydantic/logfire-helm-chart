{{/*
Database, Redis, object store, inline credentials, and Secret checksum helpers.
*/}}

{{/*
Resolve the effective existingSecret config for a subsystem:
  source: "app" | "postgres" | "redis" | "admin" | "aiGateway"

Rules:
1. Setting `name` activates an existingSecret automatically unless `enabled` is explicitly `false`.
2. Setting `enabled: true` with an empty `name` preserves `enabled: true, name: ""` so validation
   fails with an actionable error instead of silently generating Secrets.
3. When `secrets.shareExistingSecret` is true and the subsystem did not configure its own Secret
   (and did not explicitly set `enabled: false`), eligible subsystems inherit `secrets.existingSecret`
   (`name` + `annotations`), preserving subsystem flags (`postgres.existingSecret.sessionDsn`/`ffSessionDsn`):
   - `admin`: always eligible
   - `aiGateway`: eligible when `aiGateway.enabled` is true
   - `postgres`: eligible when `dev.deployPostgres` is false
   - `redis`: eligible when `redis.bundled.enabled` is false
*/}}
{{- define "logfire.existingSecretFor" -}}
{{- $ctx := .ctx -}}
{{- $source := .source | default "app" -}}
{{- $values := $ctx.Values | default dict -}}
{{- $secretsCfg := $values.secrets | default dict -}}
{{- $appRaw := get $secretsCfg "existingSecret" | default dict -}}
{{- $share := get $secretsCfg "shareExistingSecret" | default false -}}
{{- $raw := dict -}}
{{- if eq $source "app" -}}
  {{- $raw = $appRaw -}}
{{- else if eq $source "postgres" -}}
  {{- $raw = dig "existingSecret" dict ($values.postgres | default dict) -}}
{{- else if eq $source "redis" -}}
  {{- $raw = dig "existingSecret" dict ($values.redis | default dict) -}}
{{- else if eq $source "admin" -}}
  {{- $raw = dig "existingSecret" dict ($values.admin | default dict) -}}
{{- else if eq $source "aiGateway" -}}
  {{- $raw = dig "existingSecret" dict ($values.aiGateway | default dict) -}}
{{- end -}}
{{- $explicitEnabled := hasKey $raw "enabled" -}}
{{- $enabledVal := get $raw "enabled" -}}
{{- $name := get $raw "name" | default "" | trim -}}
{{- $annotations := get $raw "annotations" | default dict -}}
{{- $active := false -}}
{{- if $explicitEnabled -}}
  {{- if $enabledVal -}}
    {{- $active = true -}}
  {{- end -}}
{{- else if $name -}}
  {{- $active = true -}}
{{- end -}}
{{- $appExplicitEnabled := hasKey $appRaw "enabled" -}}
{{- $appName := get $appRaw "name" | default "" | trim -}}
{{- $appActive := false -}}
{{- if $appExplicitEnabled -}}
  {{- if get $appRaw "enabled" -}}
    {{- $appActive = true -}}
  {{- end -}}
{{- else if $appName -}}
  {{- $appActive = true -}}
{{- end -}}
{{- if and (ne $source "app") (not $active) (not (and $explicitEnabled (not $enabledVal))) $share $appActive -}}
  {{- $eligible := false -}}
  {{- if eq $source "admin" -}}
    {{- $eligible = true -}}
  {{- else if eq $source "aiGateway" -}}
    {{- $eligible = (include "logfire.aiGatewayEnabled" $ctx | eq "true") -}}
  {{- else if eq $source "postgres" -}}
    {{- $eligible = not (dig "deployPostgres" false ($values.dev | default dict)) -}}
  {{- else if eq $source "redis" -}}
    {{- $eligible = not (include "logfire.redisBundledEnabled" $ctx | eq "true") -}}
  {{- end -}}
  {{- if $eligible -}}
    {{- $active = true -}}
    {{- $name = $appName -}}
    {{- $annotations = mergeOverwrite (deepCopy (get $appRaw "annotations" | default dict)) (deepCopy $annotations) -}}
  {{- end -}}
{{- end -}}
{{- $res := dict "enabled" $active "name" $name "annotations" $annotations -}}
{{- if eq $source "postgres" -}}
  {{- $_ := set $res "sessionDsn" (get $raw "sessionDsn" | default false) -}}
  {{- $_ := set $res "ffSessionDsn" (get $raw "ffSessionDsn" | default false) -}}
{{- end -}}
{{- $res | toJson -}}
{{- end -}}

{{- define "logfire.redisPrefixFor" -}}
{{- $role := .role | default (eq (.valuesKey | default "") "tokenRedis" | ternary "token" "usage") -}}
{{- dig $role "prefix" "" (.root.Values.redis | default dict) -}}
{{- end -}}

{{/*
The user's Secret when `redis.existingSecret` is active,
otherwise the Secret the chart creates from `redis.dsn`, `redis.token.dsn` and `redis.usage.dsn`.
*/}}
{{- define "logfire.redisSecretName" -}}
{{- $redisSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "redis") | fromJson -}}
{{- if get $redisSecret "enabled" -}}
{{- get $redisSecret "name" -}}
{{- else -}}
{{- printf "%s-redis-dsns" (include "logfire.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
The live-tail role shares `redis.dsn` with the shared role, as it does everywhere
else in the values.
*/}}
{{- define "logfire.redisDsnValue" -}}
{{- $redis := .root.Values.redis | default dict -}}
{{- $baseDsn := get $redis "dsn" | default "redis://logfire-redis:6379" -}}
{{- $role := get (dict "tokenDsn" "token" "usageDsn" "usage") .key -}}
{{- if $role -}}
{{- dig $role "dsn" "" $redis | default $baseDsn -}}
{{- else -}}
{{- $baseDsn -}}
{{- end -}}
{{- end -}}

{{/* The Redis DSNs never appear in a ConfigMap or a plain env value. */}}
{{- define "logfire.redisDsnValueFrom" -}}
valueFrom:
  secretKeyRef:
    name: {{ include "logfire.redisSecretName" .root }}
    key: {{ .key }}
{{- end -}}

{{- define "logfire.ffRedisEnv" -}}
- name: FF_SHARED_REDIS_DSN
{{ include "logfire.redisDsnValueFrom" (dict "root" . "key" "sharedDsn") | indent 2 }}
- name: FF_TOKEN_REDIS_DSN
{{ include "logfire.redisDsnValueFrom" (dict "root" . "key" "tokenDsn") | indent 2 }}
- name: FF_USAGE_REDIS_DSN
{{ include "logfire.redisDsnValueFrom" (dict "root" . "key" "usageDsn") | indent 2 }}
{{- end -}}

{{- define "logfire.ffRedisTailEnv" -}}
- name: FF_REDIS_TAIL_DSN
{{ include "logfire.redisDsnValueFrom" (dict "root" . "key" "tailDsn") | indent 2 }}
{{- end -}}

{{/*
Collector exporter headers that move to the Secret logfire-otel-collector-exporter-headers, so the
ConfigMap holds no credential. The config reads each one from an environment variable named after
the header plus a hash of the exact name; the render fails if two names still share one. A value
stays in the config as written when it is not a non-empty string, contains `$` (the collector
expands it there), or reads as an integer that may not fit in int64, which the collector cannot
read from an environment variable. A list
of headers passes through unchanged. A header given as {valueFrom: ...} reads the user's own Secret
or ConfigMap, so its value is never in the chart values. Returns {"moved": header to variable,
"secret": variable to value, "valueFrom": variable to valueFrom}.
*/}}
{{- define "logfire.otelCollectorExporterHeaders" -}}
{{- $moved := dict -}}
{{- $secret := dict -}}
{{- $valueFrom := dict -}}
{{- $collector := dig "collector" dict (.Values.telemetry | default dict) -}}
{{- $collectorKey := "telemetry.collector" -}}
{{- $exporter := get $collector "exporter" | default dict -}}
{{- $headers := dict -}}
{{- if kindIs "map" $exporter }}{{ $headers = $exporter.headers }}{{ end -}}
{{- if kindIs "map" $headers -}}
  {{- $userEnv := list -}}
  {{- range include "logfire.serviceEnv" (dict "Values" .Values "serviceName" "logfire-otel-collector") | fromYamlArray -}}
    {{- $userEnv = append $userEnv .name -}}
  {{- end -}}
  {{- range $name, $value := $headers -}}
    {{- $literal := and (kindIs "string" $value) $value (not (contains "$" $value)) (not (regexMatch "^[-+]?([0-9]{19,}|0[xX][0-9a-fA-F]{16,}|0[oO][0-7]{21,}|0[bB][01]{63,})$" (replace "_" "" $value))) -}}
    {{- $reference := and (kindIs "map" $value) (hasKey $value "valueFrom") -}}
    {{- if and $reference (or (ne (len $value) 1) (not (kindIs "map" $value.valueFrom)) (ne (len $value.valueFrom) 1)) -}}
      {{- fail (printf "%s.exporter.headers %q: set only valueFrom, with exactly one source such as secretKeyRef." $collectorKey $name) -}}
    {{- end -}}
    {{- if $reference -}}
      {{- $source := $value.valueFrom.secretKeyRef | default $value.valueFrom.configMapKeyRef -}}
      {{- if not (and (kindIs "map" $source) $source.name $source.key) -}}
        {{- fail (printf "%s.exporter.headers %q: valueFrom must be a secretKeyRef or configMapKeyRef with a name and a key." $collectorKey $name) -}}
      {{- end -}}
    {{- end -}}
    {{- if or $literal $reference -}}
      {{- $env := printf "LOGFIRE_EXPORTER_HEADER_%s_%s" (regexReplaceAll "[^A-Z0-9]" (upper $name) "_" | trunc 64) (sha256sum $name | trunc 8) -}}
      {{- if has $env $userEnv -}}
        {{- fail (printf "logfire-otel-collector.env sets %s, which the chart sets for %s.exporter.headers %q. Remove it from logfire-otel-collector.env." $env $collectorKey $name) -}}
      {{- end -}}
      {{- if has $env (values $moved) -}}
        {{- fail (printf "%s.exporter.headers %q maps to the same environment variable as another header. Rename one of them." $collectorKey $name) -}}
      {{- end -}}
      {{- $_ := set $moved $name $env -}}
      {{- if $literal }}{{ $_ := set $secret $env $value }}{{ else }}{{ $_ := set $valueFrom $env $value.valueFrom }}{{ end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- dict "moved" $moved "secret" $secret "valueFrom" $valueFrom | toJson -}}
{{- end }}

{{- define "logfire.aiModelEnv" -}}
{{- $ai := .root.Values.ai | default dict -}}
{{- $roles := .roles | default list -}}
{{- with (get $ai "model") }}
- name: AI_MODEL_DEFAULT
  value: {{ . }}
{{- end }}
{{- with and (has "chat" $roles) (get $ai "chatModel") }}
- name: AI_MODEL_CHAT
  value: {{ . }}
{{- end }}
{{- with and (has "reasoning" $roles) ((get $ai "reasoningModel") | default (get $ai "model")) }}
- name: AI_MODEL_REASONING
  value: {{ . }}
{{- end }}
{{- with (get $ai "llmJudgeModel") }}
- name: AI_MODEL_LLM_JUDGE
  value: {{ . }}
{{- end }}
{{- end -}}

{{/*
The valueFrom of a credential set as {valueFrom: ...}, as JSON, or "" for a plain value. Any other
map fails, so a reference never ends up stored as the credential itself. Call with
(dict "value" $value "path" "integrations.slack.clientSecret").
*/}}
{{- define "logfire.credentialValueFrom" -}}
{{- $value := .value -}}
{{- if kindIs "map" $value -}}
  {{- if or (ne (len $value) 1) (not (kindIs "map" $value.valueFrom))
      (ne (len ($value.valueFrom | default dict)) 1) -}}
    {{- fail (printf "%s: set a string, or only valueFrom with exactly one source such as secretKeyRef."
        .path) -}}
  {{- end -}}
  {{- $source := $value.valueFrom.secretKeyRef | default $value.valueFrom.configMapKeyRef -}}
  {{- if not (and (kindIs "map" $source) $source.name $source.key) -}}
    {{- fail (printf "%s: valueFrom must be a secretKeyRef or configMapKeyRef with a name and a key."
        .path) -}}
  {{- end -}}
  {{- $value.valueFrom | toJson -}}
{{- end -}}
{{- end -}}

{{/*
Render a templated objectStore.env value with the chart context and one fixed template name, so
the result is the same in every workload and in the Secret logfire-inline-credentials.
Call with (dict "ctx" $ "value" $string).
*/}}
{{- define "logfire.objectStoreEnvTpl" -}}
{{- $context := dict -}}
{{- range $field, $object := .ctx -}}
  {{- $_ := set $context $field $object -}}
{{- end -}}
{{- $_ := set $context "Template" (dict "Name" (printf "%s/secrets.yaml" .ctx.Template.BasePath)
    "BasePath" .ctx.Template.BasePath) -}}
{{- tpl .value $context -}}
{{- end -}}

{{/*
Credentials given as plain values, which the chart stores in the Secret logfire-inline-credentials
so that no pod spec holds them, as JSON from Secret key (the value path) to value. Of
`objectStore.env`, only entries whose name looks like a credential move; endpoints, regions and
account names stay visible in the pod spec. A credential set with valueFrom stays a reference to
the user's Secret. An empty one stays as it is, and so does one that contains `$(`, because
Kubernetes expands such a reference only in a literal env value. Kubernetes also turns `$$` into
`$` in a literal value, so the stored value does the same.

Templated `objectStore.env` values render through logfire.objectStoreEnvTpl, so every workload
and the Secret agree on which keys the Secret holds.
*/}}
{{- define "logfire.inlineCredentials" -}}
{{- $out := dict -}}
{{- $ai := .Values.ai | default dict -}}
{{- $objectStore := .Values.objectStore | default dict -}}
{{- $candidates := dict "smtp.password" (get (.Values.smtp | default dict) "password") -}}
{{- range $key, $value := dict
    "ai.openAi.apiKey" (get (get $ai "openAi" | default dict) "apiKey")
    "ai.azureOpenAi.apiKey" (get (get $ai "azureOpenAi" | default dict) "apiKey")
    "objectStore.sseCKeyB64" (get $objectStore "sseCKeyB64") -}}
  {{- /* The chart renders these env entries only for a value that is set. */ -}}
  {{- if $value -}}
    {{- $_ := set $candidates $key $value -}}
  {{- end -}}
{{- end -}}
{{- $env := get $objectStore "env" -}}
{{- if kindIs "map" $env -}}
{{- range $name, $value := $env -}}
  {{- if regexMatch "(?i)(SECRET|PASSWORD|TOKEN|KEY|CREDENTIAL|SAS|CONNECTION)" $name -}}
    {{- if kindIs "string" $value -}}
      {{- $value = include "logfire.objectStoreEnvTpl" (dict "ctx" $ "value" $value) -}}
    {{- end -}}
    {{- $_ := set $candidates (printf "objectStore.env.%s" $name) $value -}}
  {{- end -}}
{{- end -}}
{{- end -}}
{{- range $key, $value := $candidates -}}
  {{- if and (kindIs "map" $value) (hasKey $value "value") (not (get $value "valueFrom")) -}}
    {{- $value = $value.value -}}
  {{- end -}}
  {{- if not (or (kindIs "map" $value) (kindIs "invalid" $value)) -}}
    {{- $string := $value | toString -}}
    {{- if and $string (not (contains "$(" $string)) -}}
      {{- if not (and (regexMatch "^[-._a-zA-Z0-9]+$" $key) (le (len $key) 253)) -}}
        {{- fail (printf "%s: the chart stores this credential in a Secret, and %q is not a valid Secret key. Rename it or set it with valueFrom." $key $key) -}}
      {{- end -}}
      {{- $_ := set $out $key (replace "$$" "$" $string) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The body of the env entry for a credential: a reference to logfire-inline-credentials when the
chart stores the value there, otherwise what logfire.envValue renders. Call with
(dict "ctx" $ "key" "smtp.password" "value" $value), plus any logfire.envValue options.
*/}}
{{- define "logfire.credentialEnvValue" -}}
{{- if hasKey (include "logfire.inlineCredentials" .ctx | fromJson) .key -}}
valueFrom:
  secretKeyRef:
    name: logfire-inline-credentials
    key: {{ .key }}
{{- else -}}
{{- include "logfire.envValue" (omit . "ctx" "key") -}}
{{- end -}}
{{- end -}}

{{/*
Rolls a workload when an inline credential it reads changes. `prefixes` names the value paths the
workload reads, such as (list "smtp." "objectStore."). Emits nothing when it reads none.
*/}}
{{- define "logfire.inlineCredentialsChecksumAnnotation" -}}
{{- $credentials := include "logfire.inlineCredentials" .ctx | fromJson -}}
{{- $parts := list -}}
{{- range $key := keys $credentials | sortAlpha -}}
  {{- range $prefix := $.prefixes -}}
    {{- if hasPrefix $prefix $key -}}
      {{- $parts = append $parts (printf "%s=%s" $key (get $credentials $key)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- with $parts -}}
checksum/logfire-inline-credentials: {{ join "\x00" . | sha256sum }}
{{- end -}}
{{- end -}}

{{/*
Render shared AI provider environment variables for workloads that construct AI clients.
*/}}
{{- define "logfire.aiProviderEnv" -}}
{{- $ai := .Values.ai | default dict -}}
{{- $openAi := get $ai "openAi" | default dict -}}
{{- $vertexAi := get $ai "vertexAi" | default dict -}}
{{- $azureOpenAi := get $ai "azureOpenAi" | default dict -}}
{{- with (get $openAi "apiKey") }}
- name: OPENAI_API_KEY
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.openAi.apiKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $openAi "baseUrl") }}
- name: OPENAI_BASE_URL
{{ include "logfire.envValue" (dict "value" .) | indent 2 }}
{{- end }}
{{- with (get $vertexAi "region") }}
- name: GOOGLE_CLOUD_LOCATION
  value: {{ . }}
{{- if (get $vertexAi "anthropicProjectId") }}
- name: CLOUD_ML_REGION
  value: {{ . }}
{{- end }}
{{- end }}
{{- with (get $vertexAi "multiRegionLocation") }}
- name: GOOGLE_CLOUD_MULTI_REGION_LOCATION
  value: {{ . }}
{{- end }}
{{- with (get $vertexAi "anthropicProjectId") }}
- name: ANTHROPIC_VERTEX_PROJECT_ID
  value: {{ . }}
{{- end }}
{{- with (get $vertexAi "anthropicBaseUrl") }}
- name: ANTHROPIC_VERTEX_BASE_URL
  value: {{ . }}
{{- end }}
{{- with (get $azureOpenAi "endpoint") }}
- name: AZURE_OPENAI_ENDPOINT
  value: {{ . }}
{{- end }}
{{- with (get $azureOpenAi "apiKey") }}
- name: AZURE_OPENAI_API_KEY
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.azureOpenAi.apiKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $azureOpenAi "apiVersion") }}
- name: OPENAI_API_VERSION
  value: {{ . }}
{{- end }}
{{- end -}}

{{/*
Create dex config secret name
*/}}
{{- define "logfire.dexSecretName" -}}
{{- printf "%s-dex-config" (include "logfire.fullname" .) }}
{{- end -}}

{{- define "logfire.postgresSecretName" -}}
{{- $pgSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "postgres") | fromJson -}}
{{- if get $pgSecret "enabled" }}
{{- get $pgSecret "name" }}
{{- else }}
{{- include "logfire.fullname" . }}-pg
{{- end }}
{{- end -}}

{{/*
The Secret key that holds the session DSN of a database, given its runtime key:
`postgresDsn` gives `postgresSessionDsn`, and `postgresFFDsn` gives `postgresFFSessionDsn`.
*/}}
{{- define "logfire.postgresSessionDsnKey" -}}
{{- printf "%sSessionDsn" (trimSuffix "Dsn" .) -}}
{{- end -}}

{{/*
Renders "true" when the database of the runtime key `.key` has a session DSN.
The chart cannot read an existing Secret, so with `postgres.existingSecret` a flag declares the key.
*/}}
{{- define "logfire.postgresHasSessionDsn" -}}
{{- $ctx := .ctx -}}
{{- $key := .key -}}
{{- $pg := $ctx.Values.postgres | default dict -}}
{{- $secret := include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "postgres") | fromJson -}}
{{- if get $secret "enabled" -}}
{{- if get $secret (eq $key "postgresFFDsn" | ternary "ffSessionDsn" "sessionDsn") -}}true{{- end -}}
{{- else if get $pg (eq $key "postgresFFDsn" | ternary "ffSessionDsn" "sessionDsn") -}}true
{{- end -}}
{{- end -}}

{{/*
The Secret key that a migration Job reads: the session DSN when the database has
one, otherwise the runtime DSN.
*/}}
{{- define "logfire.postgresMigrationKey" -}}
{{- if include "logfire.postgresHasSessionDsn" . -}}
{{- include "logfire.postgresSessionDsnKey" .key -}}
{{- else -}}
{{- .key -}}
{{- end -}}
{{- end -}}

{{/*
With a session DSN for `crud`, `CRUD_PG_DSN` is a transaction-mode pool.
The platform names that topology `pgbouncer`, whatever the pooler is.
*/}}
{{- define "logfire.crudPgTopologyEnv" -}}
{{- if include "logfire.postgresHasSessionDsn" (dict "ctx" . "key" "postgresDsn") -}}
- name: CRUD_PG_TOPOLOGY
  value: "pgbouncer"
{{- end -}}
{{- end -}}

{{/* Use an external Secret name when configured, otherwise the managed name. */}}
{{- define "logfire.externalSecretName" -}}
{{- $external := .external | default dict -}}
{{- if and (get $external "enabled") (get $external "name") -}}
{{- get $external "name" -}}
{{- else }}
{{- .secretName }}
{{- end }}
{{- end -}}

{{/*
Bucket the in-cluster object store creates at startup. When `objectStore.uri` is an `s3://`
URI its bucket is authoritative, so RustFS creates the bucket the workloads actually read.
*/}}
{{- define "logfire.inClusterObjectStoreBucket" -}}
{{- $uri := include "logfire.objectStoreUriValue" . | trim -}}
{{- $bucket := "" -}}
{{- if hasPrefix "s3://" $uri -}}
{{- $bucket = splitList "/" (trimPrefix "s3://" $uri) | first | trim -}}
{{- end -}}
{{- if not $bucket -}}
  {{- $bucket = .Values.rustfs.bucket | trim -}}
{{- end -}}
{{- $bucket | default "logfire" -}}
{{- end -}}

{{/* Render objectStore.uri as configured, before in-cluster defaults. */}}
{{- define "logfire.objectStoreUriValue" -}}
{{- tpl (.Values.objectStore.uri | default "") . -}}
{{- end -}}

{{- define "logfire.objectStoreUri" -}}
{{- $uri := include "logfire.objectStoreUriValue" . -}}
{{- if and (not (trim $uri)) .Values.dev.deployRustfs -}}
{{- $uri = printf "s3://%s" (include "logfire.inClusterObjectStoreBucket" .) -}}
{{- end -}}
{{- $uri -}}
{{- end -}}

{{- define "logfire.objectStoreEnv" -}}
- name: FF_OBJECT_STORE_URI
  value: {{ include "logfire.objectStoreUri" . | quote }}
{{- with .Values.objectStore.sseCKeyB64 }}
- name: FF_S3_SSE_C_KEY_B64
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "objectStore.sseCKeyB64" "value" .
    "quote" true) | indent 2 }}
{{- end }}
{{- include "logfire.objectStoreProviderEnv" . }}
{{- end -}}

{{/*
The provider environment for the configured object store: the endpoint, the credentials and the
entries the deployment added under `objectStore.env`. FusionFire and the Python services read the
same variable names, so one map configures both. FusionFire reads `AWS_ENDPOINT`; the Python S3
client reads it as the alias of `AWS_ENDPOINT_URL` (see `logfire_services/object_store.py`).
*/}}
{{- define "logfire.objectStoreProviderEnv" -}}
{{- $objectStoreEnv := .Values.objectStore.env | default dict -}}
{{- if .Values.dev.deployRustfs }}
{{- range list
    (dict "name" "AWS_ENDPOINT" "value" "http://logfire-rustfs:9000")
    (dict "name" "AWS_ACCESS_KEY_ID" "key" "accessKey")
    (dict "name" "AWS_SECRET_ACCESS_KEY" "key" "secretKey")
    (dict "name" "AWS_ALLOW_HTTP" "value" "true") }}
{{- if not (hasKey $objectStoreEnv .name) }}
- name: {{ .name }}
{{- if .key }}
  valueFrom:
    secretKeyRef:
      name: logfire-rustfs
      key: {{ .key }}
{{- else }}
  value: {{ .value | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- range $key, $value := $objectStoreEnv }}
{{- if kindIs "string" $value }}
{{- $value = include "logfire.objectStoreEnvTpl" (dict "ctx" $ "value" $value) }}
{{- end }}
- name: {{ $key }}
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" (printf "objectStore.env.%s" $key)
    "value" $value "quote" (not (kindIs "map" $value)) "allowValueKey" true) | indent 2 }}
{{- end }}
{{- end -}}

{{/*
Rolls a workload that reads the RustFS root credentials from the logfire-rustfs Secret when they
change, together with RustFS itself. Emits nothing when `objectStore.env` sets both credentials,
because the workloads then do not read the Secret.
*/}}
{{- define "logfire.rustfsChecksumAnnotation" -}}
{{- $env := .Values.objectStore.env | default dict -}}
{{- if and .Values.dev.deployRustfs (not (and (hasKey $env "AWS_ACCESS_KEY_ID")
    (hasKey $env "AWS_SECRET_ACCESS_KEY"))) -}}
checksum/rustfs-credentials: {{ printf "%s:%s" .Values.rustfs.auth.accessKey
    .Values.rustfs.auth.secretKey | sha256sum }}
{{- end -}}
{{- end -}}

{{/*
A feature's blob store inside the configured bucket, or "" when no object store is configured.

The Python services keep session replay and visual-test blobs under their own prefixes of the
bucket, so the two never share one path and the replay objects do not sit among the Fusionfire
parquet objects. `value` names the optional `objectStore` key that overrides the derived URI for a
deployment that keeps one feature in its own bucket or container. Call with
`(dict "root" . "value" "sessionReplayUri" "suffix" "session-replays")`.
*/}}
{{- define "logfire.featureObjectStoreUri" -}}
{{- $override := get (.root.Values.objectStore | default dict) .value | default "" | toString
    | trim -}}
{{- if $override -}}
{{- tpl $override .root -}}
{{- else -}}
{{- $base := include "logfire.objectStoreUri" .root | trim -}}
{{- if $base -}}
{{- printf "%s/%s" (trimSuffix "/" $base) .suffix -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The object-store environment for the Python services (backend, worker): the two feature URIs the
platform reads plus the provider settings. Emitted only when a store is configured, because the
platform falls back to its own local directory otherwise.
*/}}
{{- define "logfire.pythonObjectStoreEnv" -}}
{{- $replay := include "logfire.featureObjectStoreUri" (dict "root" . "value" "sessionReplayUri"
    "suffix" "session-replays") -}}
{{- $visual := include "logfire.featureObjectStoreUri" (dict "root" . "value" "visualTestsUri"
    "suffix" "visual-tests") -}}
{{- if or $replay $visual }}
- name: SESSION_REPLAY_OBJECT_STORE_URI
  value: {{ $replay | quote }}
- name: VISUAL_TESTS_OBJECT_STORE_URI
  value: {{ $visual | quote }}
{{- include "logfire.objectStoreProviderEnv" . }}
{{- end }}
{{- end -}}

{{- define "logfire.objectStoreVolumeMounts" -}}
{{- with .Values.objectStore.volumeMounts }}
{{- toYaml . }}
{{- end }}
{{- end -}}

{{- define "logfire.objectStoreVolumes" -}}
{{- with .Values.objectStore.volumes }}
{{- toYaml . }}
{{- end }}
{{- end -}}

{{/* The checksum of one key of a live Secret, or a placeholder before the Secret exists. */}}
{{- define "utils.secretChecksum" -}}
{{- $secret := lookup "v1" "Secret" .ctx.Release.Namespace .name -}}
{{- if and $secret (hasKey $secret.data .key) -}}
{{ index $secret.data .key | sha256sum }}
{{- else -}}
default-checksum
{{- end -}}
{{- end -}}

{{- define "logfire.secretChecksumAnnotation" -}}
{{- printf "%s: %s" (.annotationKey | default (printf "checksum/%s" .key))
    (include "utils.secretChecksum" . | trim) -}}
{{- end -}}

{{- define "logfire.postgresSecretChecksumAnnotation" -}}
{{- $ctx := .ctx -}}
{{- $key := .key | default "postgresDsn" -}}
{{- $annotationKey := .annotationKey | default (eq $key "postgresFFDsn"
    | ternary "checksum/logfire-postgres-ff-dsn" "checksum/logfire-postgres-dsn") -}}
{{- $pg := $ctx.Values.postgres | default dict -}}
{{- $pgSecret := include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "postgres") | fromJson -}}
{{- if get $pgSecret "enabled" -}}
{{- if empty (get $pgSecret "annotations") -}}
{{- /* Without a name there is no Secret to checksum. Stay silent so validation
       reports the missing secret name. */ -}}
{{- with include "logfire.postgresSecretName" $ctx | trim -}}
{{- include "logfire.secretChecksumAnnotation" (dict "ctx" $ctx "annotationKey" $annotationKey
    "name" . "key" $key) -}}
{{- end -}}
{{- end -}}
{{- else -}}
{{- $pgField := eq $key "postgresFFDsn" | ternary "ffDsn" (eq $key "postgresSessionDsn" | ternary "sessionDsn" (eq $key "postgresFFSessionDsn" | ternary "ffSessionDsn" "dsn")) -}}
{{- $dsnVal := get $pg $pgField | default "" -}}
{{- printf "%s: %s" $annotationKey ($dsnVal | b64enc | sha256sum) -}}
{{- end -}}
{{- end -}}

{{/*
Roll the Redis consumers when a DSN changes. Emits nothing when an external
Secret has reload annotations, because those roll the workloads instead. The
roles are read together by the workloads that consume them, and a DSN change is
deliberate and rare, so one annotation covers the whole Secret instead of one
per role.
*/}}
{{- define "logfire.redisSecretChecksumAnnotation" -}}
{{- $ctx := .ctx -}}
{{- $redisSecret := include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "redis") | fromJson -}}
{{- $external := get $redisSecret "enabled" -}}
{{- $keys := list "sharedDsn" "tailDsn" "tokenDsn" "usageDsn" -}}
{{- $parts := list -}}
{{- if not $external -}}
{{- range $key := $keys -}}
  {{- $parts = append $parts (include "logfire.redisDsnValue" (dict "root" $ctx "key" $key)
      | trim) -}}
{{- end -}}
{{- printf "checksum/logfire-redis-dsns: %s" (join "|" $parts | b64enc | sha256sum) -}}
{{- else if not (get $redisSecret "annotations") -}}
{{- /* Without a name there is no Secret to checksum. Stay silent so validation
       reports the missing redis.existingSecret.name. */ -}}
{{- with include "logfire.redisSecretName" $ctx | trim -}}
{{- $name := . -}}
{{- range $key := $keys -}}
  {{- $parts = append $parts (include "utils.secretChecksum"
      (dict "ctx" $ctx "name" $name "key" $key) | trim) -}}
{{- end -}}
{{- printf "checksum/logfire-redis-dsns: %s" (join "|" $parts | sha256sum) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* `.external` defaults to resolved `secrets.existingSecret`. */}}
{{- define "logfire.logfireSecretChecksumAnnotations" -}}
{{- $ctx := .ctx -}}
{{- $external := hasKey . "external" | ternary .external (include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "app") | fromJson) -}}
{{- $lines := list -}}
{{- range $secretName := .secrets }}
  {{- $name := include "logfire.externalSecretName" (dict "external" $external
      "secretName" $secretName) | trim -}}
  {{- $lines = append $lines (include "logfire.secretChecksumAnnotation"
      (dict "ctx" $ctx "name" $name "key" $secretName)) -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end -}}

{{- define "logfire.gatewaySecretChecksumAnnotations" -}}
{{- $ctx := .ctx -}}
{{- $gwSecret := include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "aiGateway") | fromJson -}}
{{- $lines := list -}}
{{- range $secretName, $key := dict "gateway-encryption" "key" "gateway-internal-secret"
    "internalSecret" -}}
  {{- $name := include "logfire.externalSecretName" (dict
      "external" $gwSecret "secretName" $secretName) | trim -}}
  {{- $lines = append $lines (include "logfire.secretChecksumAnnotation"
      (dict "ctx" $ctx "annotationKey" (printf "checksum/%s" $secretName) "name" $name
      "key" $key)) -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end -}}

{{/*
The VAPID application-server identity every Web Push request is signed with, for the
workloads that register a device or send to one. Emits nothing while webPush is disabled,
where the backend reports push unavailable and the settings panel says so.
*/}}
{{- define "logfire.webPushEnv" -}}
{{- if .Values.webPush.enabled -}}
{{- $appSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "app") | fromJson -}}
- name: WEB_PUSH_VAPID_SUBJECT
  value: {{ .Values.webPush.subject | default (printf "mailto:%s" (dig "email" "hello@example.dev" (.Values.admin | default dict))) | quote }}
- name: WEB_PUSH_VAPID_PRIVATE_KEY
{{- with include "logfire.credentialValueFrom" (dict "value" .Values.webPush.privateKey
    "path" "webPush.privateKey") }}
  valueFrom:
    {{- fromJson . | toYaml | nindent 4 }}
{{- else }}
  valueFrom:
    secretKeyRef:
      name: {{ include "logfire.externalSecretName" (dict "external" $appSecret
          "secretName" "logfire-web-push-vapid-key") }}
      key: logfire-web-push-vapid-key
{{- end }}
{{- end -}}
{{- end -}}

{{/*
Rolls the workloads that hold the VAPID key when it changes, so a rotation cannot leave one pod
signing with the old key while another signs with the new one. Emits nothing while webPush is
disabled.

A key supplied in the values is hashed from there rather than from the live Secret, which still
holds the pre-upgrade key while the templates render: hashing that would leave the pod template
unchanged on the very upgrade that rotates the key, so a pod would pick the new one up only at
some later unrelated restart. The hash is taken over the base64 value the Secret stores, which is
what the lookup path hashes once the new key is applied, so a subsequent no-op upgrade does not
roll the workloads a second time. The generated and existingSecret cases keep reading the
cluster, since that is where their key lives. A key read through `valueFrom` lives in a Secret the
chart does not manage, so a reload controller restarts the workloads, as for `existingSecret`.
*/}}
{{- define "logfire.webPushChecksumAnnotation" -}}
{{- if .Values.webPush.enabled -}}
{{- $appSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "app") | fromJson -}}
{{- if include "logfire.credentialValueFrom" (dict "value" .Values.webPush.privateKey
    "path" "webPush.privateKey") -}}
{{- else if and .Values.webPush.privateKey (not (get $appSecret "enabled")) -}}
{{- printf "checksum/logfire-web-push-vapid-key: %s" (.Values.webPush.privateKey | b64enc
    | sha256sum) -}}
{{- else -}}
{{- include "logfire.logfireSecretChecksumAnnotations" (dict "ctx" . "secrets"
    (list "logfire-web-push-vapid-key")) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Whether this deployment has an SMTP server behind it, which is what decides if the producers
queue transactional email at all. Derived from the SMTP configuration rather than a separate
switch, so the two cannot disagree: a configured server that no producer knows about sends
nothing, and `emails_enabled` without a reachable server queues mail that can only fail at
delivery. This gates the producers only. `logfire-task-runner` drains the Absurd queues and is
deployed unconditionally, so queued email always has something behind it.
*/}}
{{- define "logfire.emailsEnabled" -}}
{{- if or .Values.dev.deployMaildev .Values.smtp.host -}}
true
{{- else -}}
false
{{- end -}}
{{- end -}}

{{/*
A self-hosted install (`ON_PREM`) with an SMTP server refuses to start without
`EMAIL_FROM_ADDRESS`, because the platform does not send email as `pydantic.dev` from a
self-hosted install. The bundled maildev accepts any sender, so it gets a placeholder on the
reserved `.localhost` domain.
*/}}
{{- define "logfire.emailSenderEnv" -}}
{{- $smtp := .Values.smtp | default dict -}}
{{- with get $smtp "fromAddress" | default (ternary "no-reply@logfire.localhost" ""
    (.Values.dev.deployMaildev | default false)) }}
- name: EMAIL_FROM_ADDRESS
  value: {{ . | quote }}
{{- end }}
{{- with get $smtp "fromName" }}
- name: EMAIL_FROM_NAME
  value: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
The source-maps object store. When the source-maps service is enabled, the backend stores
uploads there, the worker deletes from it, and Fusionfire ingest reads from it. So it lives
under the shared object store, not on one pod's disk. Empty when the service is disabled.
*/}}
{{- define "logfire.sourceMapsObjectStoreUri" -}}
{{- if (include "logfire.sourceMaps.enabled" .) -}}
{{- printf "%s/_source_maps" (include "logfire.objectStoreUri" .) -}}
{{- end -}}
{{- end -}}

{{/*
Standard CRUD_PG_DSN Secret env entry plus optional CRUD_PG_TOPOLOGY env entry.
Pass root context `.`.
*/}}
{{- define "logfire.crudPgDsnEnv" -}}
- name: CRUD_PG_DSN
  valueFrom:
    secretKeyRef:
      name: {{ include "logfire.postgresSecretName" . }}
      key: postgresDsn
{{- with (include "logfire.crudPgTopologyEnv" . | trim) }}
{{ . }}
{{- end }}
{{- end -}}

{{/*
Standard SMTP server, sender, and TLS env vars shared by worker and task-runner.
Pass root context `.`.
*/}}
{{- define "logfire.smtpEnv" -}}
{{- if .Values.dev.deployMaildev }}
- name: SMTP_SERVER
  value: logfire-maildev
- name: SMTP_PORT
  value: "1025"
- name: SMTP_USERNAME
  value: maildev
- name: SMTP_PASSWORD
  value: maildev
- name: SMTP_USE_TLS
  value: "false"
{{- else }}
- name: SMTP_SERVER
  value: {{ .Values.smtp.host }}
- name: SMTP_PORT
  value: {{ .Values.smtp.port | quote }}
- name: SMTP_USERNAME
{{ include "logfire.envValue" (dict "value" .Values.smtp.username) | indent 2 }}
- name: SMTP_PASSWORD
{{ include "logfire.credentialEnvValue" (dict "ctx" . "key" "smtp.password" "value" .Values.smtp.password) | indent 2 }}
- name: SMTP_USE_TLS
  value: {{ dig "useTls" false (.Values.smtp | default dict) | toString | quote }}
{{- end }}
{{- include "logfire.emailSenderEnv" . | nindent 0 }}
{{- with (include "logfire.smtp.tlsEnv" . | trim) }}
{{ . }}
{{- end }}
{{- end -}}
