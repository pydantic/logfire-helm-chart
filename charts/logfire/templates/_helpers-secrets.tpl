{{/*
Database, Redis, object store, inline credentials, and Secret checksum helpers.
*/}}

{{/*
Resolve the effective existingSecret config for a subsystem:
  source: "app" | "postgres" | "redis" | "aiGateway"

Rules:
1. Setting `name` activates an existingSecret automatically unless `enabled` is explicitly `false`.
2. Setting `enabled: true` with an empty `name` preserves `enabled: true, name: ""` so validation
   fails with an actionable error instead of silently generating Secrets.
3. When `secrets.shareExistingSecret` is true and the subsystem did not configure its own Secret
   (and did not explicitly set `enabled: false`), eligible subsystems inherit `secrets.existingSecret`
   (`name` + `annotations`), preserving subsystem flags (`postgres.existingSecret.sessionDsn`/`ffSessionDsn`):
   - `aiGateway`: eligible when `aiGateway.enabled` is true
   - `postgres`: eligible when `dev.postgres.enabled` is false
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
{{- else if eq $source "aiGateway" -}}
  {{- $raw = dig "existingSecret" dict ($values.aiGateway | default dict) -}}
{{- end -}}
{{- $explicitEnabled := and (hasKey $raw "enabled") (not (kindIs "invalid" (index $raw "enabled"))) -}}
{{- $enabledVal := ternary (index $raw "enabled") false $explicitEnabled -}}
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
{{- $appExplicitEnabled := and (hasKey $appRaw "enabled") (not (kindIs "invalid" (index $appRaw "enabled"))) -}}
{{- $appEnabledVal := ternary (index $appRaw "enabled") false $appExplicitEnabled -}}
{{- $appName := get $appRaw "name" | default "" | trim -}}
{{- $appActive := false -}}
{{- if $appExplicitEnabled -}}
  {{- if $appEnabledVal -}}
    {{- $appActive = true -}}
  {{- end -}}
{{- else if $appName -}}
  {{- $appActive = true -}}
{{- end -}}
{{- if and (ne $source "app") (not $active) (not (and $explicitEnabled (not $enabledVal))) $share $appActive -}}
  {{- $eligible := false -}}
  {{- if eq $source "aiGateway" -}}
    {{- $eligible = (include "logfire.aiGatewayEnabled" $ctx | eq "true") -}}
  {{- else if eq $source "postgres" -}}
    {{- $eligible = not (include "logfire.dev.postgresEnabled" $ctx | eq "true") -}}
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
  {{- $_ := set $res "dexPassword" (get $raw "dexPassword" | default false) -}}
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
Create dex config ConfigMap name.
*/}}
{{- define "logfire.dexConfigMapName" -}}
{{- printf "%s-dex-config" (include "logfire.fullname" .) }}
{{- end -}}

{{- define "logfire.dex.inlineSecretsName" -}}
{{- printf "%s-dex-inline-secrets" (include "logfire.fullname" .) }}
{{- end -}}

{{/*
Recursively walk a Dex connector config map/list:
1. Replace any `{ valueFrom: ... }` map (in map values OR list elements) with `$DEX_CONN_...` and
   record its `valueFrom` in `.envValueFrom` (injected into `logfire-dex` Deployment env with zero
   chart-managed Secrets). Rejects malformed credential maps missing the `valueFrom:` wrapper.
2. Extract literal credential strings into `.secrets` and replace them in-place with
   `$DEX_INLINE_CONN_...` references.
*/}}
{{- define "logfire.dex.extractConnectorSecrets" -}}
{{- $node := .node -}}
{{- $idx := .idx -}}
{{- $path := .path -}}
{{- $secrets := .secrets -}}
{{- $envValueFrom := .envValueFrom -}}
{{- $userEnv := .userEnv -}}
{{- $state := .state -}}
{{- $envRef := .envRef -}}
{{- $gomplateRef := .gomplateRef -}}
{{- $secretKeys := .secretKeys -}}
{{- if kindIs "map" $node -}}
  {{- range $k := keys $node | sortAlpha -}}
    {{- $v := get $node $k -}}
    {{- $childPath := ternary (printf "%s.%s" $path $k) $k (ne $path "") -}}
    {{- $lk := lower $k -}}
    {{- if kindIs "map" $v -}}
      {{- if or (hasKey $v "valueFrom") (hasKey $v "secretKeyRef") (hasKey $v "configMapKeyRef") (has $lk $secretKeys) -}}
        {{- $vfJson := include "logfire.credentialValueFrom" (dict "value" $v "path" (printf "connectors[%d].config.%s" $idx $childPath)) | trim -}}
        {{- $sanitized := regexReplaceAll "[^A-Z0-9]" (upper $k) "_" | trimAll "_" | trunc 40 -}}
        {{- $pathHash := sha256sum (printf "%d:%s" $idx $childPath) | trunc 8 | upper -}}
        {{- $envVar := printf "DEX_CONN_%d_%s_%s" $idx $sanitized $pathHash -}}
        {{- if has $envVar $userEnv -}}
          {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for connector valueFrom credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
        {{- end -}}
        {{- $_ := set $envValueFrom $envVar ($vfJson | fromJson) -}}
        {{- $_ := set $node $k (printf "$%s" $envVar) -}}
        {{- $_ := set $state "hasExpandEnvSensitive" true -}}
      {{- else -}}
        {{- include "logfire.dex.extractConnectorSecrets" (dict "node" $v "idx" $idx "path" $childPath "secrets" $secrets "envValueFrom" $envValueFrom "userEnv" $userEnv "state" $state "envRef" $envRef "gomplateRef" $gomplateRef "secretKeys" $secretKeys) -}}
      {{- end -}}
    {{- else if kindIs "slice" $v -}}
      {{- $newSlice := list -}}
      {{- range $i, $elem := $v -}}
        {{- $elemPath := printf "%s[%d]" $childPath $i -}}
        {{- if and (kindIs "map" $elem) (or (hasKey $elem "valueFrom") (hasKey $elem "secretKeyRef") (hasKey $elem "configMapKeyRef")) -}}
          {{- $vfJson := include "logfire.credentialValueFrom" (dict "value" $elem "path" (printf "connectors[%d].config.%s" $idx $elemPath)) | trim -}}
          {{- $sanitized := regexReplaceAll "[^A-Z0-9]" (upper $k) "_" | trimAll "_" | trunc 40 -}}
          {{- $pathHash := sha256sum (printf "%d:%s" $idx $elemPath) | trunc 8 | upper -}}
          {{- $envVar := printf "DEX_CONN_%d_%s_%s" $idx $sanitized $pathHash -}}
          {{- if has $envVar $userEnv -}}
            {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for connector valueFrom credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
          {{- end -}}
          {{- $_ := set $envValueFrom $envVar ($vfJson | fromJson) -}}
          {{- $newSlice = append $newSlice (printf "$%s" $envVar) -}}
          {{- $_ := set $state "hasExpandEnvSensitive" true -}}
        {{- else -}}
          {{- if or (kindIs "map" $elem) (kindIs "slice" $elem) -}}
            {{- include "logfire.dex.extractConnectorSecrets" (dict "node" $elem "idx" $idx "path" $elemPath "secrets" $secrets "envValueFrom" $envValueFrom "userEnv" $userEnv "state" $state "envRef" $envRef "gomplateRef" $gomplateRef "secretKeys" $secretKeys) -}}
          {{- end -}}
          {{- $newSlice = append $newSlice $elem -}}
        {{- end -}}
      {{- end -}}
      {{- $_ := set $node $k $newSlice -}}
    {{- else if and (not (kindIs "invalid" $v)) (not (kindIs "bool" $v)) -}}
      {{- $strVal := $v | toString -}}
      {{- if and (has $lk $secretKeys) $strVal -}}
        {{- if not (regexMatch $gomplateRef $strVal) -}}
          {{- $_ := set $state "hasExpandEnvSensitive" true -}}
          {{- if not (regexMatch $envRef $strVal) -}}
            {{- $sanitized := regexReplaceAll "[^A-Z0-9]" (upper $k) "_" | trimAll "_" | trunc 40 -}}
            {{- $pathHash := sha256sum (printf "%d:%s" $idx $childPath) | trunc 8 | upper -}}
            {{- $envVar := printf "DEX_INLINE_CONN_%d_%s_%s" $idx $sanitized $pathHash -}}
            {{- if has $envVar $userEnv -}}
              {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for extracted Dex connector credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
            {{- end -}}
            {{- $_ := set $secrets $envVar $strVal -}}
            {{- $_ := set $node $k (printf "$%s" $envVar) -}}
          {{- end -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- else if kindIs "slice" $node -}}
  {{- range $i, $elem := $node -}}
    {{- if or (kindIs "map" $elem) (kindIs "slice" $elem) -}}
      {{- $childPath := printf "%s[%d]" $path $i -}}
      {{- include "logfire.dex.extractConnectorSecrets" (dict "node" $elem "idx" $idx "path" $childPath "secrets" $secrets "envValueFrom" $envValueFrom "userEnv" $userEnv "state" $state "envRef" $envRef "gomplateRef" $gomplateRef "secretKeys" $secretKeys) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Build the complete Dex config map and extract any literal inline credentials into an optional
Secret (`<release>-dex-inline-secrets`), so `<release>-dex-config` is always a ConfigMap and
deployments using `$VAR` + `logfire-dex.env` emit zero Secret resources.
Returns JSON: {"config": {...}, "inlineSecrets": {...}, "useDevPostgresPassword": bool,
"expandEnvDisabled": bool, "hasExpandEnvSensitive": bool}.
*/}}
{{- define "logfire.dex.configAndSecrets" -}}
{{- $dexConfig := dig "config" dict (index .Values "logfire-dex" | default dict) | deepCopy -}}
{{- $envRef := "^\\$(\\{[A-Za-z_][A-Za-z0-9_]*\\}|[A-Za-z_][A-Za-z0-9_]*)$" -}}
{{- $gomplateRef := "^\\{\\{[^\\n]+\\}\\}$" -}}
{{- $inlineSecrets := dict -}}
{{- $state := dict "useDevPostgresPassword" false "expandEnvDisabled" false "hasExpandEnvSensitive" false -}}
{{- $userEnvNames := list -}}
{{- range (include "logfire.serviceEnv" (dict "Values" .Values "serviceName" "logfire-dex") | fromYamlArray) -}}
  {{- if kindIs "map" . -}}
    {{- $ename := get . "name" | default "" | toString -}}
    {{- if $ename -}}
      {{- $userEnvNames = append $userEnvNames $ename -}}
      {{- if and (eq $ename "DEX_EXPAND_ENV") (hasKey . "value") -}}
        {{- $eval := lower (toString (get . "value" | default "")) -}}
        {{- if has $eval (list "false" "0" "f" "no") -}}
          {{- $_ := set $state "expandEnvDisabled" true -}}
        {{- else if has $eval (list "true" "1" "t" "yes") -}}
          {{- $_ := set $state "expandEnvDisabled" false -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* 1. Storage configuration: apply `postgres.dex` if configured, then handle password extraction. */ -}}
{{- $pgDex := dig "dex" dict (.Values.postgres | default dict) -}}
{{- $pgDexHost := get $pgDex "host" | default "" | toString | trim -}}
{{- $pgSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "postgres") | fromJson -}}
{{- $pgDexPwFromSecret := and (get $pgSecret "enabled") (get $pgSecret "dexPassword") -}}
{{- $dexDbPasswordValueFrom := dict -}}
{{- $pgDexPasswordHandled := false -}}
{{- if $pgDexHost -}}
  {{- $curStorage := get $dexConfig "storage" | default dict -}}
  {{- $curType := lower (toString (get $curStorage "type" | default "postgres")) -}}
  {{- if and $curType (ne $curType "postgres") -}}
    {{- fail (printf "postgres.dex.host cannot be combined with logfire-dex.config.storage.type=%q." $curType) -}}
  {{- end -}}
  {{- $curCfg := get $curStorage "config" | default dict -}}
  {{- $curHost := get $curCfg "host" | default "" | toString | trim -}}
  {{- if and $curHost (ne $curHost "logfire-postgres") (ne $curHost $pgDexHost) -}}
    {{- fail (printf "Conflicting Dex Postgres host: postgres.dex.host (%q) conflicts with logfire-dex.config.storage.config.host (%q). Configure only postgres.dex." $pgDexHost $curHost) -}}
  {{- end -}}
  {{- $mergedCfg := deepCopy $curCfg -}}
  {{- range $k := keys $mergedCfg | sortAlpha -}}
    {{- if eq (lower $k) "password" -}}
      {{- $legacyPw := get $mergedCfg $k | default "" | toString -}}
      {{- if $legacyPw -}}
        {{- fail "Conflicting Dex Postgres password: logfire-dex.config.storage.config sets `password` while postgres.dex.host is set. Configure Dex Postgres password via postgres.dex.password or postgres.existingSecret.dexPassword." -}}
      {{- end -}}
      {{- $_ := unset $mergedCfg $k -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $mergedCfg "host" $pgDexHost -}}
  {{- if hasKey $pgDex "port" -}}
    {{- $p := index $pgDex "port" -}}
    {{- if not (kindIs "invalid" $p) -}}
      {{- $_ := set $mergedCfg "port" (int $p) -}}
    {{- end -}}
  {{- end -}}
  {{- with (get $pgDex "database" | default "" | toString | trim) -}}
    {{- $_ := set $mergedCfg "database" . -}}
  {{- end -}}
  {{- with (get $pgDex "user" | default "" | toString | trim) -}}
    {{- $_ := set $mergedCfg "user" . -}}
  {{- end -}}
  {{- $sslCfg := deepCopy (get $mergedCfg "ssl" | default dict) -}}
  {{- with (get $pgDex "sslMode" | default "" | toString | trim) -}}
    {{- $_ := set $sslCfg "mode" . -}}
  {{- end -}}
  {{- with (get $pgDex "sslCaFile" | default "" | toString | trim) -}}
    {{- $_ := set $sslCfg "caFile" . -}}
  {{- end -}}
  {{- if not (empty $sslCfg) -}}
    {{- $_ := set $mergedCfg "ssl" $sslCfg -}}
  {{- end -}}
  {{- $rawPgDexPw := hasKey $pgDex "password" | ternary (index $pgDex "password") nil -}}
  {{- $pgDexPwVfJson := include "logfire.credentialValueFrom" (dict "value" $rawPgDexPw "path" "postgres.dex.password") | trim -}}
  {{- $pgDexPwStr := ternary "" (ternary "" (toString $rawPgDexPw) (kindIs "invalid" $rawPgDexPw)) (kindIs "map" $rawPgDexPw) -}}
  {{- if and $pgDexPwFromSecret (or $pgDexPwVfJson $pgDexPwStr) -}}
    {{- fail "Set either postgres.dex.password or postgres.existingSecret.dexPassword, not both." -}}
  {{- end -}}
  {{- $pgDexPasswordHandled = true -}}
  {{- if $pgDexPwVfJson -}}
    {{- if has "DEX_DB_PASSWORD" $userEnvNames -}}
      {{- fail "logfire-dex.env sets DEX_DB_PASSWORD, which conflicts with postgres.dex.password.valueFrom. Remove one of them." -}}
    {{- end -}}
    {{- $dexDbPasswordValueFrom = $pgDexPwVfJson | fromJson -}}
    {{- $_ := set $mergedCfg "password" "$DEX_DB_PASSWORD" -}}
    {{- $_ := set $state "hasExpandEnvSensitive" true -}}
  {{- else if $pgDexPwFromSecret -}}
    {{- if has "DEX_DB_PASSWORD" $userEnvNames -}}
      {{- fail "logfire-dex.env sets DEX_DB_PASSWORD, which conflicts with postgres.existingSecret.dexPassword. Remove one of them." -}}
    {{- end -}}
    {{- $dexDbPasswordValueFrom = dict "secretKeyRef" (dict "name" (get $pgSecret "name") "key" "dexPassword") -}}
    {{- $_ := set $mergedCfg "password" "$DEX_DB_PASSWORD" -}}
    {{- $_ := set $state "hasExpandEnvSensitive" true -}}
  {{- else if $pgDexPwStr -}}
    {{- $envVar := "DEX_INLINE_STORAGE_PASSWORD" -}}
    {{- if has $envVar $userEnvNames -}}
      {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for extracted Dex storage credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
    {{- end -}}
    {{- $_ := set $inlineSecrets $envVar $pgDexPwStr -}}
    {{- $_ := set $mergedCfg "password" (printf "$%s" $envVar) -}}
    {{- $_ := set $state "hasExpandEnvSensitive" true -}}
  {{- else -}}
    {{- $_ := set $mergedCfg "password" "" -}}
  {{- end -}}
  {{- $_ := set $dexConfig "storage" (dict "type" "postgres" "config" $mergedCfg) -}}
{{- end -}}
{{- $storage := get $dexConfig "storage" -}}
{{- if and (not $pgDexPasswordHandled) (kindIs "map" $storage) -}}
  {{- $storageType := lower (toString (get $storage "type" | default "")) -}}
  {{- $storageCfg := get $storage "config" -}}
  {{- if kindIs "map" $storageCfg -}}
    {{- $pwKeys := list -}}
    {{- $nonEmptyPwVals := list -}}
    {{- range $k := keys $storageCfg | sortAlpha -}}
      {{- if eq (lower $k) "password" -}}
        {{- $pwKeys = append $pwKeys $k -}}
        {{- $v := get $storageCfg $k | default "" | toString -}}
        {{- if $v -}}
          {{- $nonEmptyPwVals = append $nonEmptyPwVals $v -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- if gt (len ($nonEmptyPwVals | uniq)) 1 -}}
      {{- fail "logfire-dex.config.storage.config sets multiple conflicting case variants of `password`. Set only lowercase `password`." -}}
    {{- end -}}
    {{- $pwVal := ternary (first $nonEmptyPwVals) "" (gt (len $nonEmptyPwVals) 0) -}}
    {{- range $k := $pwKeys -}}
      {{- if ne $k "password" -}}
        {{- $_ := unset $storageCfg $k -}}
      {{- end -}}
    {{- end -}}
    {{- if and $pgDexPwFromSecret (eq $storageType "postgres") (not (include "logfire.dev.postgresEnabled" .)) -}}
      {{- if and $pwVal (ne $pwVal "$DEX_DB_PASSWORD") -}}
        {{- fail "Set either logfire-dex.config.storage.config.password or postgres.existingSecret.dexPassword, not both." -}}
      {{- end -}}
      {{- if has "DEX_DB_PASSWORD" $userEnvNames -}}
        {{- fail "logfire-dex.env sets DEX_DB_PASSWORD, which conflicts with postgres.existingSecret.dexPassword. Remove one of them." -}}
      {{- end -}}
      {{- $dexDbPasswordValueFrom = dict "secretKeyRef" (dict "name" (get $pgSecret "name") "key" "dexPassword") -}}
      {{- $_ := set $storageCfg "password" "$DEX_DB_PASSWORD" -}}
      {{- $_ := set $state "hasExpandEnvSensitive" true -}}
    {{- else if and (include "logfire.dev.postgresEnabled" .) (eq $storageType "postgres") (or (eq $pwVal "") (eq $pwVal "postgres")) -}}
      {{- $_ := set $storageCfg "password" "$DEX_DB_PASSWORD" -}}
      {{- $_ := set $state "hasExpandEnvSensitive" true -}}
      {{- if not (has "DEX_DB_PASSWORD" $userEnvNames) -}}
        {{- $_ := set $state "useDevPostgresPassword" true -}}
      {{- end -}}
    {{- else if $pwVal -}}
      {{- if regexMatch $gomplateRef $pwVal -}}
        {{- $_ := set $storageCfg "password" $pwVal -}}
      {{- else -}}
        {{- $_ := set $state "hasExpandEnvSensitive" true -}}
        {{- if regexMatch $envRef $pwVal -}}
          {{- $_ := set $storageCfg "password" $pwVal -}}
        {{- else -}}
          {{- $envVar := "DEX_INLINE_STORAGE_PASSWORD" -}}
          {{- if has $envVar $userEnvNames -}}
            {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for extracted Dex storage credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
          {{- end -}}
          {{- $_ := set $inlineSecrets $envVar $pwVal -}}
          {{- $_ := set $storageCfg "password" (printf "$%s" $envVar) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* 1b. Signer token (e.g. Vault signer `signer.config.token`), which Dex expands via expandEnvInMap. */ -}}
{{- $signer := get $dexConfig "signer" -}}
{{- if kindIs "map" $signer -}}
  {{- $signerCfg := get $signer "config" -}}
  {{- if kindIs "map" $signerCfg -}}
    {{- $tokKeys := list -}}
    {{- $nonEmptyTokVals := list -}}
    {{- range $k := keys $signerCfg | sortAlpha -}}
      {{- if eq (lower $k) "token" -}}
        {{- $tokKeys = append $tokKeys $k -}}
        {{- $v := get $signerCfg $k | default "" | toString -}}
        {{- if $v -}}
          {{- $nonEmptyTokVals = append $nonEmptyTokVals $v -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- if gt (len ($nonEmptyTokVals | uniq)) 1 -}}
      {{- fail "logfire-dex.config.signer.config sets multiple conflicting case variants of `token`. Set only lowercase `token`." -}}
    {{- end -}}
    {{- $tokVal := ternary (first $nonEmptyTokVals) "" (gt (len $nonEmptyTokVals) 0) -}}
    {{- range $k := $tokKeys -}}
      {{- if ne $k "token" -}}
        {{- $_ := unset $signerCfg $k -}}
      {{- end -}}
    {{- end -}}
    {{- if $tokVal -}}
      {{- if regexMatch $gomplateRef $tokVal -}}
        {{- $_ := set $signerCfg "token" $tokVal -}}
      {{- else -}}
        {{- $_ := set $state "hasExpandEnvSensitive" true -}}
        {{- if regexMatch $envRef $tokVal -}}
          {{- $_ := set $signerCfg "token" $tokVal -}}
        {{- else -}}
          {{- $envVar := "DEX_INLINE_SIGNER_TOKEN" -}}
          {{- if has $envVar $userEnvNames -}}
            {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for extracted Dex signer credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
          {{- end -}}
          {{- $_ := set $inlineSecrets $envVar $tokVal -}}
          {{- $_ := set $signerCfg "token" (printf "$%s" $envVar) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* 2. Build chart-injected Dex fields (issuer, staticClients, web, grpc, redirects). */ -}}
{{- $logfireFrontend := include "logfire.url" . -}}
{{- $web := dict "http" "0.0.0.0:5556" -}}
{{- $grpc := dict "addr" "0.0.0.0:5557" -}}
{{- if include "logfire.inClusterTls.enabled" . | eq "true" -}}
  {{- $_ := set $web "https" (printf "0.0.0.0:%v" .Values.inClusterTls.httpsPort) -}}
  {{- range list $web $grpc -}}
    {{- $_ := set . "tlsCert" "/etc/dex/tls/tls.crt" -}}
    {{- $_ := set . "tlsKey" "/etc/dex/tls/tls.key" -}}
  {{- end -}}
{{- end -}}
{{- $redirects := list -}}
{{- range $url := include "logfire.all_urls" . | splitList " " -}}
  {{- range list "code-callback" "link-provider-code-callback" "authorize-device-token-sso-callback" -}}
    {{- $redirects = append $redirects (printf "%s/auth/%s" $url .) -}}
  {{- end -}}
{{- end -}}
{{- $client := dict
    "id" "logfire-backend"
    "name" "Logfire Backend"
    "secretEnv" "LOGFIRE_CLIENT_SECRET"
    "redirectURIs" $redirects
    "public" false
    "scopes" (list "openid" "email" "profile") -}}

{{- /* 3. Process staticClients (list) and extract literal secret -> secretEnv. */ -}}
{{- $normStaticClients := list -}}
{{- if hasKey $dexConfig "staticClients" -}}
  {{- $rawStaticClients := index $dexConfig "staticClients" -}}
  {{- if kindIs "slice" $rawStaticClients -}}
    {{- $normStaticClients = $rawStaticClients -}}
  {{- else if and (not (kindIs "invalid" $rawStaticClients)) (not (and (kindIs "bool" $rawStaticClients) (not $rawStaticClients))) -}}
    {{- fail "logfire-dex.config.staticClients must be a list (map-keyed staticClients was removed in chart 0.17.0)." -}}
  {{- end -}}
{{- end -}}
{{- $staticClients := list $client -}}
{{- range $idx, $entry := $normStaticClients -}}
  {{- $item := deepCopy $entry -}}
  {{- if kindIs "map" $item -}}
    {{- $secKeys := list -}}
    {{- $nonEmptySecVals := list -}}
    {{- $hasSecretEnv := false -}}
    {{- range $k := keys $item | sortAlpha -}}
      {{- if eq (lower $k) "secretenv" -}}
        {{- if (get $item $k | default "" | toString) -}}
          {{- $hasSecretEnv = true -}}
        {{- end -}}
      {{- else if eq (lower $k) "secret" -}}
        {{- $secKeys = append $secKeys $k -}}
        {{- $v := get $item $k | default "" | toString -}}
        {{- if $v -}}
          {{- $nonEmptySecVals = append $nonEmptySecVals $v -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- if gt (len ($nonEmptySecVals | uniq)) 1 -}}
      {{- fail (printf "logfire-dex.config.staticClients[%d] sets multiple conflicting case variants of `secret`. Set only lowercase `secret` or `secretEnv`." $idx) -}}
    {{- end -}}
    {{- if and $hasSecretEnv (gt (len $nonEmptySecVals) 0) -}}
      {{- fail (printf "logfire-dex.config.staticClients[%d] sets both `secret` and `secretEnv`. Set only `secretEnv`." $idx) -}}
    {{- end -}}
    {{- if gt (len $nonEmptySecVals) 0 -}}
      {{- $secVal := first $nonEmptySecVals -}}
      {{- if regexMatch $envRef $secVal -}}
        {{- fail (printf "logfire-dex.config.staticClients[%d].secret looks like an environment variable reference (%q), which Dex does not expand. Use `secretEnv: %s` and define it in `logfire-dex.env` instead." $idx $secVal ($secVal | trimPrefix "$" | trimPrefix "{" | trimSuffix "}")) -}}
      {{- end -}}
      {{- if not (regexMatch $gomplateRef $secVal) -}}
        {{- $envVar := printf "DEX_INLINE_STATIC_CLIENT_%d_SECRET" $idx -}}
        {{- if has $envVar $userEnvNames -}}
          {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for extracted Dex staticClients credentials. Rename or remove it from logfire-dex.env." $envVar) -}}
        {{- end -}}
        {{- $_ := set $inlineSecrets $envVar $secVal -}}
        {{- range $k := $secKeys -}}
          {{- $_ := unset $item $k -}}
        {{- end -}}
        {{- $_ := set $item "secretEnv" $envVar -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $staticClients = append $staticClients $item -}}
{{- end -}}

{{- /* 4. Process staticPasswords (list, if present) and extract literal hash -> hashFromEnv. */ -}}
{{- if hasKey $dexConfig "staticPasswords" -}}
  {{- $rawStaticPasswords := index $dexConfig "staticPasswords" -}}
  {{- $normStaticPasswords := list -}}
  {{- if kindIs "slice" $rawStaticPasswords -}}
    {{- $normStaticPasswords = $rawStaticPasswords -}}
  {{- else if and (not (kindIs "invalid" $rawStaticPasswords)) (not (and (kindIs "bool" $rawStaticPasswords) (not $rawStaticPasswords))) -}}
    {{- fail "logfire-dex.config.staticPasswords must be a list (map-keyed staticPasswords was removed in chart 0.17.0)." -}}
  {{- end -}}
  {{- $staticPasswords := list -}}
  {{- range $idx, $entry := $normStaticPasswords -}}
    {{- $item := deepCopy $entry -}}
    {{- if kindIs "map" $item -}}
      {{- $hashKeys := list -}}
      {{- $nonEmptyHashVals := list -}}
      {{- $hasHashFromEnv := false -}}
      {{- range $k := keys $item | sortAlpha -}}
        {{- if eq (lower $k) "hashfromenv" -}}
          {{- if (get $item $k | default "" | toString) -}}
            {{- $hasHashFromEnv = true -}}
          {{- end -}}
        {{- else if eq (lower $k) "hash" -}}
          {{- $hashKeys = append $hashKeys $k -}}
          {{- $v := get $item $k | default "" | toString -}}
          {{- if $v -}}
            {{- $nonEmptyHashVals = append $nonEmptyHashVals $v -}}
          {{- end -}}
        {{- end -}}
      {{- end -}}
      {{- if gt (len ($nonEmptyHashVals | uniq)) 1 -}}
        {{- fail (printf "logfire-dex.config.staticPasswords[%d] sets multiple conflicting case variants of `hash`. Set only lowercase `hash` or `hashFromEnv`." $idx) -}}
      {{- end -}}
      {{- if and $hasHashFromEnv (gt (len $nonEmptyHashVals) 0) -}}
        {{- fail (printf "logfire-dex.config.staticPasswords[%d] sets both `hash` and `hashFromEnv`. Set only `hashFromEnv`." $idx) -}}
      {{- end -}}
      {{- if gt (len $nonEmptyHashVals) 0 -}}
        {{- $hashVal := first $nonEmptyHashVals -}}
        {{- if regexMatch $envRef $hashVal -}}
          {{- fail (printf "logfire-dex.config.staticPasswords[%d].hash looks like an environment variable reference (%q), which Dex does not expand. Use `hashFromEnv: %s` and define it in `logfire-dex.env` instead." $idx $hashVal ($hashVal | trimPrefix "$" | trimPrefix "{" | trimSuffix "}")) -}}
        {{- end -}}
        {{- if not (regexMatch $gomplateRef $hashVal) -}}
          {{- $envVar := printf "DEX_INLINE_STATIC_PASSWORD_%d_HASH" $idx -}}
          {{- if has $envVar $userEnvNames -}}
            {{- fail (printf "logfire-dex.env sets %s, which the chart reserves for extracted Dex staticPasswords hashes. Rename or remove it from logfire-dex.env." $envVar) -}}
          {{- end -}}
          {{- $_ := set $inlineSecrets $envVar $hashVal -}}
          {{- range $k := $hashKeys -}}
            {{- $_ := unset $item $k -}}
          {{- end -}}
          {{- $_ := set $item "hashFromEnv" $envVar -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- $staticPasswords = append $staticPasswords $item -}}
  {{- end -}}
  {{- $_ := set $dexConfig "staticPasswords" $staticPasswords -}}
{{- end -}}

{{- /* 5. Process connectors (`auth.connectors` or `logfire-dex.config.connectors`), set default redirectURI, and wire valueFrom/inline secrets. */ -}}
{{- $authConnectors := list -}}
{{- $authCfg := .Values.auth | default dict -}}
{{- if hasKey $authCfg "connectors" -}}
  {{- $rawAuthConnectors := index $authCfg "connectors" -}}
  {{- if kindIs "slice" $rawAuthConnectors -}}
    {{- $authConnectors = $rawAuthConnectors -}}
  {{- else if and (not (kindIs "invalid" $rawAuthConnectors)) (not (and (kindIs "bool" $rawAuthConnectors) (not $rawAuthConnectors))) -}}
    {{- fail "auth.connectors must be a list." -}}
  {{- end -}}
{{- end -}}
{{- $dexConnectors := list -}}
{{- if hasKey $dexConfig "connectors" -}}
  {{- $rawConnectors := index $dexConfig "connectors" -}}
  {{- if kindIs "slice" $rawConnectors -}}
    {{- $dexConnectors = $rawConnectors -}}
  {{- else if and (not (kindIs "invalid" $rawConnectors)) (not (and (kindIs "bool" $rawConnectors) (not $rawConnectors))) -}}
    {{- fail "logfire-dex.config.connectors must be a list (map-keyed connectors was removed in chart 0.17.0)." -}}
  {{- end -}}
{{- end -}}
{{- if and (gt (len $authConnectors) 0) (gt (len $dexConnectors) 0) -}}
  {{- fail "Set SSO connectors under auth.connectors or logfire-dex.config.connectors, not both." -}}
{{- end -}}
{{- $normConnectors := ternary $authConnectors $dexConnectors (gt (len $authConnectors) 0) -}}
{{- $connSecretKeys := list "clientsecret" "client_secret" "bindpw" "password" "secret" "keystonepassword" "privatekey" "private_key" -}}
{{- $connectorEnvValueFrom := dict -}}
{{- $connectors := list -}}
{{- range $idx, $entry := $normConnectors -}}
  {{- $conn := deepCopy $entry -}}
  {{- if and (kindIs "map" $conn) (kindIs "map" (get $conn "config")) -}}
    {{- $connCfg := get $conn "config" -}}
    {{- if not (hasKey $connCfg "redirectURI") -}}
      {{- $_ := set $connCfg "redirectURI" (printf "%s/auth-api/callback" $logfireFrontend) -}}
    {{- end -}}
    {{- include "logfire.dex.extractConnectorSecrets" (dict "node" $connCfg "idx" $idx "path" "" "secrets" $inlineSecrets "envValueFrom" $connectorEnvValueFrom "userEnv" $userEnvNames "state" $state "envRef" $envRef "gomplateRef" $gomplateRef "secretKeys" $connSecretKeys) -}}
  {{- end -}}
  {{- $connectors = append $connectors $conn -}}
{{- end -}}

{{- $_ := set $dexConfig "issuer" (printf "%s/auth-api" $logfireFrontend) -}}
{{- $_ := set $dexConfig "staticClients" $staticClients -}}
{{- $_ := set $dexConfig "frontend" (dict "extra" (dict "logfire_frontend_host" $logfireFrontend)) -}}
{{- $_ := set $dexConfig "oauth2" (dict "skipApprovalScreen" true "passwordConnector" "local") -}}
{{- $_ := set $dexConfig "web" $web -}}
{{- $_ := set $dexConfig "grpc" $grpc -}}
{{- /* Dex refuses to start without a connector, and its password database counts as one. So the
database stays on while password sign-in is on, for installs that have no other connector. */ -}}
{{- $_ := set $dexConfig "enablePasswordDB" (include "logfire.passwordLoginEnabled" . | eq "true") -}}
{{- $_ := set $dexConfig "connectors" $connectors -}}
{{- dict
    "config" $dexConfig
    "inlineSecrets" $inlineSecrets
    "useDevPostgresPassword" (get $state "useDevPostgresPassword")
    "dexDbPasswordValueFrom" $dexDbPasswordValueFrom
    "connectorEnvValueFrom" $connectorEnvValueFrom
    "expandEnvDisabled" (get $state "expandEnvDisabled")
    "hasExpandEnvSensitive" (get $state "hasExpandEnvSensitive")
    | toJson -}}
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
  {{- $bucket = dig "rustfs" "bucket" "" (.Values.dev | default dict) | trim -}}
{{- end -}}
{{- $bucket | default "logfire" -}}
{{- end -}}

{{/* Render objectStore.uri as configured, before in-cluster defaults. */}}
{{- define "logfire.objectStoreUriValue" -}}
{{- tpl (.Values.objectStore.uri | default "") . -}}
{{- end -}}

{{- define "logfire.objectStoreUri" -}}
{{- $uri := include "logfire.objectStoreUriValue" . -}}
{{- if and (not (trim $uri)) (include "logfire.dev.rustfsEnabled" .) -}}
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
{{- if include "logfire.dev.rustfsEnabled" . }}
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
{{- $rustfsAuth := dig "rustfs" "auth" dict (.Values.dev | default dict) -}}
{{- if and (include "logfire.dev.rustfsEnabled" .) (not (and (hasKey $env "AWS_ACCESS_KEY_ID")
    (hasKey $env "AWS_SECRET_ACCESS_KEY"))) -}}
checksum/rustfs-credentials: {{ printf "%s:%s" (get $rustfsAuth "accessKey" | default "")
    (get $rustfsAuth "secretKey" | default "") | sha256sum }}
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
  value: {{ .Values.webPush.subject | quote }}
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
{{- if or (include "logfire.dev.maildevEnabled" .) .Values.smtp.host -}}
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
    (include "logfire.dev.maildevEnabled" . | eq "true")) }}
- name: EMAIL_FROM_ADDRESS
  value: {{ . | quote }}
{{- end }}
{{- with get $smtp "fromName" }}
- name: EMAIL_FROM_NAME
  value: {{ . | quote }}
{{- end }}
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
{{- if include "logfire.dev.maildevEnabled" . }}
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
