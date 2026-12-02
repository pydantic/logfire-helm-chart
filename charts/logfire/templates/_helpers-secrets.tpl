{{/*
Database, Redis, object store, inline credentials, and Secret checksum helpers.
*/}}
{{- define "logfire.redisPrefixFor" -}}
{{- $role := eq .valuesKey "tokenRedis" | ternary "token" "usage" -}}
{{- $cfg := include "logfire.redis.role" (dict "root" .root "role" $role) | fromJson -}}
{{- get $cfg "prefix" | default "" -}}
{{- end -}}

{{/*
The user's Secret when `redis.existingSecret.enabled` (or legacy `redisSecret.enabled`) is true,
otherwise the Secret the chart creates from `redis.dsn`, `redis.token.dsn` and `redis.usage.dsn`.
*/}}
{{- define "logfire.redisSecretName" -}}
{{- $redisSecret := include "logfire.redis.existingSecret" . | fromJson -}}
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
{{- $baseDsn := include "logfire.redis.dsn" .root -}}
{{- $role := get (dict "tokenDsn" "token" "usageDsn" "usage") .key -}}
{{- if $role -}}
{{- $cfg := include "logfire.redis.role" (dict "root" .root "role" $role) | fromJson -}}
{{- get $cfg "dsn" | default $baseDsn -}}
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
{{- $collectorRes := include "logfire.telemetry.collector" . | fromJson -}}
{{- $collector := get $collectorRes "config" | default dict -}}
{{- $collectorKey := get $collectorRes "key" -}}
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
{{- with and (has "chat" $roles) (get $ai "sqlEditorModel") }}
- name: AI_MODEL_SQL_EDITOR
  value: {{ . }}
{{- end }}
{{- with and (has "chat" $roles) (get $ai "insightModel") }}
- name: AI_MODEL_INSIGHT
  value: {{ . }}
{{- end }}
{{- with and (has "reasoning" $roles) ((get $ai "reasoningModel") | default (get $ai "model")) }}
- name: AI_MODEL_REASONING
  value: {{ . }}
{{- end }}
{{- with and (has "reasoning" $roles) (get $ai "fastModel") }}
- name: AI_MODEL_FAST
  value: {{ . }}
{{- end }}
{{- with and (has "reasoning" $roles) (get $ai "thoroughModel") }}
- name: AI_MODEL_THOROUGH
  value: {{ . }}
{{- end }}
{{- with (get $ai "llmJudgeModel") }}
- name: AI_MODEL_LLM_JUDGE
  value: {{ . }}
{{- end }}
{{- with (get $ai "linkifyModel") }}
- name: AI_MODEL_LINKIFY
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
{{- $integrations := .Values.integrations | default dict -}}
{{- $objectStore := .Values.objectStore | default dict -}}
{{- $candidates := dict "smtp.password" (get (.Values.smtp | default dict) "password") -}}
{{- range $key, $value := dict
    "ai.openAi.apiKey" (get (get $ai "openAi" | default dict) "apiKey")
    "ai.anthropic.apiKey" (get (get $ai "anthropic" | default dict) "apiKey")
    "ai.google.apiKey" (get (get $ai "google" | default dict) "apiKey")
    "ai.vertexAi.serviceAccountKey" (get (get $ai "vertexAi" | default dict) "serviceAccountKey")
    "ai.azureOpenAi.apiKey" (get (get $ai "azureOpenAi" | default dict) "apiKey")
    "ai.bedrock.apiKey" (get (get $ai "bedrock" | default dict) "apiKey")
    "integrations.github.privateKey" (get (get $integrations "github" | default dict) "privateKey")
    "integrations.github.clientSecret" (get (get $integrations "github" | default dict) "clientSecret")
    "integrations.github.webhookSecret" (get (get $integrations "github" | default dict) "webhookSecret")
    "integrations.githubWrite.privateKey" (get (get $integrations "githubWrite" | default dict) "privateKey")
    "integrations.githubWrite.clientSecret" (get (get $integrations "githubWrite" | default dict) "clientSecret")
    "integrations.githubWrite.webhookSecret" (get (get $integrations "githubWrite" | default dict) "webhookSecret")
    "integrations.visualTestsGithub.privateKey" (get (get $integrations "visualTestsGithub" | default dict) "privateKey")
    "integrations.visualTestsGithub.clientSecret" (get (get $integrations "visualTestsGithub" | default dict) "clientSecret")
    "integrations.visualTestsGithub.webhookSecret" (get (get $integrations "visualTestsGithub" | default dict) "webhookSecret")
    "integrations.notion.clientSecret" (get (get $integrations "notion" | default dict) "clientSecret")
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
{{- $anthropic := get $ai "anthropic" | default dict -}}
{{- $google := get $ai "google" | default dict -}}
{{- $vertexAi := get $ai "vertexAi" | default dict -}}
{{- $azureOpenAi := get $ai "azureOpenAi" | default dict -}}
{{- $bedrock := get $ai "bedrock" | default dict -}}
{{- with (get $openAi "apiKey") }}
- name: OPENAI_API_KEY
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.openAi.apiKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $openAi "baseUrl") }}
- name: OPENAI_BASE_URL
{{ include "logfire.envValue" (dict "value" .) | indent 2 }}
{{- end }}
{{- with (get $anthropic "apiKey") }}
- name: ANTHROPIC_API_KEY
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.anthropic.apiKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $anthropic "baseUrl") }}
- name: ANTHROPIC_BASE_URL
{{ include "logfire.envValue" (dict "value" .) | indent 2 }}
{{- end }}
{{- with (get $google "apiKey") }}
- name: GOOGLE_API_KEY
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.google.apiKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $vertexAi "projectId") }}
- name: GOOGLE_CLOUD_PROJECT
  value: {{ . | quote }}
{{- end }}
{{- with (get $vertexAi "serviceAccountKey") }}
- name: GOOGLE_VERTEX_SERVICE_ACCOUNT_KEY
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.vertexAi.serviceAccountKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $vertexAi "region") }}
- name: GOOGLE_CLOUD_LOCATION
  value: {{ . }}
{{- end }}
{{- $cloudMlRegion := (get $vertexAi "anthropicRegion") | default "" -}}
{{- if and (not $cloudMlRegion) (get $vertexAi "anthropicProjectId") -}}
  {{- $cloudMlRegion = (get $vertexAi "region") | default "" -}}
{{- end -}}
{{- with $cloudMlRegion }}
- name: CLOUD_ML_REGION
  value: {{ . }}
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
{{- with (get $bedrock "apiKey") }}
- name: AWS_BEARER_TOKEN_BEDROCK
{{ include "logfire.credentialEnvValue" (dict "ctx" $ "key" "ai.bedrock.apiKey" "value" .) | indent 2 }}
{{- end }}
{{- with (get $bedrock "region") }}
- name: AWS_BEDROCK_REGION
  value: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
Create dex config secret name
*/}}
{{- define "logfire.dexSecretName" -}}
{{- printf "%s-dex-config" (include "logfire.fullname" .) }}
{{- end -}}

{{- define "logfire.postgresSecretName" -}}
{{- $pgSecret := include "logfire.postgres.existingSecret" . | fromJson -}}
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
The chart cannot read an existing Secret, so with `postgres.existingSecret` (or legacy `postgresSecret`) a flag declares the key.
*/}}
{{- define "logfire.postgresHasSessionDsn" -}}
{{- $ctx := .ctx -}}
{{- $key := .key -}}
{{- $secret := include "logfire.postgres.existingSecret" $ctx | fromJson -}}
{{- if get $secret "enabled" -}}
{{- if get $secret (eq $key "postgresFFDsn" | ternary "ffSessionDsn"
    "sessionDsn") -}}true{{- end -}}
{{- else if include "logfire.postgres.dsnByKey" (dict "ctx" $ctx "key" (include "logfire.postgresSessionDsnKey" $key)) -}}true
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
{{- $pgSecret := include "logfire.postgres.existingSecret" $ctx | fromJson -}}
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
{{- /* Each Secret key has a value of the same name. */ -}}
{{- printf "%s: %s" $annotationKey (include "logfire.postgres.dsnByKey" (dict "ctx" $ctx "key" $key) | b64enc | sha256sum) -}}
{{- end -}}
{{- end -}}

{{/*
Roll the Redis consumers when a DSN changes. Emits nothing when an external
Secret has reload annotations, because those roll the workloads instead. The
roles are read together by the workloads that consume them, and a DSN change is
deliberate and rare, so one annotation covers the whole Secret instead of one
per role.

An upgrade from a release whose values predate `redis.existingSecret` / `redisSecret`
leaves the value unset, so every read here tolerates a missing key.
*/}}
{{- define "logfire.redisSecretChecksumAnnotation" -}}
{{- $ctx := .ctx -}}
{{- $redisSecret := include "logfire.redis.existingSecret" $ctx | fromJson -}}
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
       reports the missing redis.existingSecret.name / redisSecret.name. */ -}}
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

{{/* `.external` defaults to `existingSecret`. */}}
{{- define "logfire.logfireSecretChecksumAnnotations" -}}
{{- $ctx := .ctx -}}
{{- $external := hasKey . "external" | ternary .external $ctx.Values.existingSecret -}}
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
{{- $gwSecret := include "logfire.aiGateway.existingSecret" $ctx | fromJson -}}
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
- name: WEB_PUSH_VAPID_SUBJECT
  value: {{ .Values.webPush.subject | default (printf "mailto:%s" (include "logfire.admin.email" .)) | quote }}
- name: WEB_PUSH_VAPID_PRIVATE_KEY
{{- with include "logfire.credentialValueFrom" (dict "value" .Values.webPush.privateKey
    "path" "webPush.privateKey") }}
  valueFrom:
    {{- fromJson . | toYaml | nindent 4 }}
{{- else }}
  valueFrom:
    secretKeyRef:
      name: {{ include "logfire.externalSecretName" (dict "external" .Values.existingSecret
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
{{- if include "logfire.credentialValueFrom" (dict "value" .Values.webPush.privateKey
    "path" "webPush.privateKey") -}}
{{- else if and .Values.webPush.privateKey (not .Values.existingSecret.enabled) -}}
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
  value: {{ include "logfire.smtp.useTls" . | quote }}
{{- end }}
{{- include "logfire.emailSenderEnv" . | nindent 0 }}
{{- with (include "logfire.smtp.tlsEnv" . | trim) }}
{{ . }}
{{- end }}
{{- end -}}
