{{/*
Unified 0.16 values resolvers and legacy conflict checks.

Each domain has a canonical 0.16 block (`postgres`, `redis`, `auth`, `admin`, `aiGateway`,
`mcp`, `telemetry`, `fusionfire`, `smtp`) plus backwards-compatible fallbacks to the legacy
0.15 keys so existing releases upgrade unchanged. Mixing a non-default legacy value with a
non-default 0.16 value for the same setting fails clearly at render.
*/}}

{{/* ==================== Postgres ==================== */}}

{{- define "logfire.postgres.defaultDsn" -}}postgresql://postgres:postgres@logfire-postgres:5432/crud{{- end -}}
{{- define "logfire.postgres.defaultFFDsn" -}}postgresql://postgres:postgres@logfire-postgres:5432/ff{{- end -}}

{{- define "logfire.postgres.existingSecret" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- $new := get $pg "existingSecret" | default dict -}}
{{- $old := .Values.postgresSecret | default dict -}}
{{- $newSet := or (get $new "enabled") (get $new "name") (not (empty (get $new "annotations"))) (get $new "sessionDsn") (get $new "ffSessionDsn") -}}
{{- $oldSet := or (get $old "enabled") (get $old "name") (not (empty (get $old "annotations"))) (get $old "sessionDsn") (get $old "ffSessionDsn") -}}
{{- if $newSet -}}
{{- $new | toJson -}}
{{- else if $oldSet -}}
{{- $old | toJson -}}
{{- else -}}
{{- $new | toJson -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.dsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- $def := include "logfire.postgres.defaultDsn" . -}}
{{- $hasNew := and (hasKey $pg "dsn") (not (kindIs "invalid" (index $pg "dsn"))) -}}
{{- $new := ternary (index $pg "dsn" | toString) $def $hasNew -}}
{{- if and $hasNew (ne $new $def) -}}
{{- $new -}}
{{- else if not (kindIs "invalid" .Values.postgresDsn) -}}
{{- .Values.postgresDsn | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.ffDsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- $def := include "logfire.postgres.defaultFFDsn" . -}}
{{- $hasNew := and (hasKey $pg "ffDsn") (not (kindIs "invalid" (index $pg "ffDsn"))) -}}
{{- $new := ternary (index $pg "ffDsn" | toString) $def $hasNew -}}
{{- if and $hasNew (ne $new $def) -}}
{{- $new -}}
{{- else if not (kindIs "invalid" .Values.postgresFFDsn) -}}
{{- .Values.postgresFFDsn | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.sessionDsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- $new := get $pg "sessionDsn" | default "" | toString -}}
{{- if $new -}}
{{- $new -}}
{{- else if not (kindIs "invalid" .Values.postgresSessionDsn) -}}
{{- .Values.postgresSessionDsn | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.ffSessionDsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- $new := get $pg "ffSessionDsn" | default "" | toString -}}
{{- if $new -}}
{{- $new -}}
{{- else if not (kindIs "invalid" .Values.postgresFFSessionDsn) -}}
{{- .Values.postgresFFSessionDsn | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.dsnByKey" -}}
{{- $ctx := .ctx -}}
{{- $key := .key -}}
{{- if eq $key "postgresDsn" -}}
{{- include "logfire.postgres.dsn" $ctx -}}
{{- else if eq $key "postgresFFDsn" -}}
{{- include "logfire.postgres.ffDsn" $ctx -}}
{{- else if eq $key "postgresSessionDsn" -}}
{{- include "logfire.postgres.sessionDsn" $ctx -}}
{{- else if eq $key "postgresFFSessionDsn" -}}
{{- include "logfire.postgres.ffSessionDsn" $ctx -}}
{{- end -}}
{{- end -}}

{{/* ==================== Redis ==================== */}}

{{- define "logfire.redis.defaultDsn" -}}redis://logfire-redis:6379{{- end -}}

{{- define "logfire.redis.existingSecret" -}}
{{- $r := .Values.redis | default dict -}}
{{- $new := get $r "existingSecret" | default dict -}}
{{- $old := .Values.redisSecret | default dict -}}
{{- $newSet := or (get $new "enabled") (get $new "name") (not (empty (get $new "annotations"))) -}}
{{- $oldSet := or (get $old "enabled") (get $old "name") (not (empty (get $old "annotations"))) -}}
{{- if $newSet -}}
{{- $new | toJson -}}
{{- else if $oldSet -}}
{{- $old | toJson -}}
{{- else -}}
{{- $new | toJson -}}
{{- end -}}
{{- end -}}

{{- define "logfire.redis.dsn" -}}
{{- $r := .Values.redis | default dict -}}
{{- $def := include "logfire.redis.defaultDsn" . -}}
{{- $hasNew := and (hasKey $r "dsn") (not (kindIs "invalid" (index $r "dsn"))) -}}
{{- $new := ternary (index $r "dsn" | toString) $def $hasNew -}}
{{- if and $hasNew (ne $new $def) -}}
{{- $new -}}
{{- else if not (kindIs "invalid" .Values.redisDsn) -}}
{{- .Values.redisDsn | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.redis.role" -}}
{{- $ctx := .root -}}
{{- $role := .role -}}
{{- $legacyKey := eq $role "token" | ternary "tokenRedis" "usageRedis" -}}
{{- $r := $ctx.Values.redis | default dict -}}
{{- $new := get $r $role | default dict -}}
{{- $old := get $ctx.Values $legacyKey | default dict -}}
{{- $dsn := get $new "dsn" | default (get $old "dsn" | default "") -}}
{{- $prefix := get $new "prefix" | default (get $old "prefix" | default "") -}}
{{- dict "dsn" $dsn "prefix" $prefix | toJson -}}
{{- end -}}

{{- define "logfire.redis.bundledDefaults" -}}
{{- dict
  "enabled" true
  "image" (dict
    "repository" "redis"
    "tag" "7.2"
    "pullPolicy" "IfNotPresent"
  )
  "resources" (dict)
  "podSecurityContext" (dict)
  "securityContext" (dict)
  "livenessProbe" (dict
    "tcpSocket" (dict "port" "redis")
    "initialDelaySeconds" 30
    "periodSeconds" 10
    "timeoutSeconds" 1
  )
  "readinessProbe" (dict
    "tcpSocket" (dict "port" "redis")
    "initialDelaySeconds" 5
    "periodSeconds" 10
    "timeoutSeconds" 1
  )
  "startupProbe" (dict
    "tcpSocket" (dict "port" "redis")
    "failureThreshold" 30
    "periodSeconds" 10
    "timeoutSeconds" 1
  )
  "persistence" (dict
    "enabled" false
    "existingClaim" ""
    "storageClassName" ""
    "accessModes" (list "ReadWriteOnce")
    "size" "1Gi"
    "annotations" (dict)
  )
  "nodeSelector" (dict)
  "affinity" (dict)
  "tolerations" (list)
  "topologySpreadConstraints" (list)
  "podAnnotations" (dict)
  "pdb" (dict)
  | toJson -}}
{{- end -}}

{{- define "logfire.redis.bundledValues" -}}
{{- $r := .Values.redis | default dict -}}
{{- $defaults := include "logfire.redis.bundledDefaults" . | fromJson -}}
{{- $hasNew := and (hasKey .Values "redis") (kindIs "map" .Values.redis) (hasKey .Values.redis "bundled") (kindIs "map" .Values.redis.bundled) -}}
{{- $bundled := get $r "bundled" | default dict | deepCopy -}}
{{- $legacy := index .Values "logfire-redis" | default dict | deepCopy -}}
{{- $merged := ternary (deepCopy $bundled) (deepCopy $defaults) $hasNew -}}
{{- if not (hasKey $merged "enabled") -}}
  {{- $_ := set $merged "enabled" true -}}
{{- end -}}
{{- range $k, $oldVal := $legacy -}}
  {{- $defVal := index $defaults $k -}}
  {{- $oldIsDefault := and (hasKey $defaults $k) (eq (toJson $oldVal) (toJson $defVal)) -}}
  {{- if not $oldIsDefault -}}
    {{- $newVal := index $bundled $k -}}
    {{- $newIsDefault := or (not $hasNew) (not (hasKey $bundled $k)) (and (hasKey $defaults $k) (eq (toJson $newVal) (toJson $defVal))) -}}
    {{- if $newIsDefault -}}
      {{- $baseVal := index $merged $k -}}
      {{- if and (kindIs "map" $oldVal) (kindIs "map" $baseVal) -}}
        {{- $_ := set $merged $k (mergeOverwrite (deepCopy $baseVal) (deepCopy $oldVal)) -}}
      {{- else -}}
        {{- $_ := set $merged $k $oldVal -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $merged | toJson -}}
{{- end -}}

{{- define "logfire.redis.bundledEnabled" -}}
{{- $vals := include "logfire.redis.bundledValues" . | fromJson -}}
{{- if dig "enabled" true $vals -}}true{{- end -}}
{{- end -}}

{{/* ==================== Admin ==================== */}}

{{- define "logfire.admin.defaultEmail" -}}hello@example.dev{{- end -}}

{{- define "logfire.admin.email" -}}
{{- $admin := .Values.admin | default dict -}}
{{- $def := include "logfire.admin.defaultEmail" . -}}
{{- $hasNew := and (hasKey $admin "email") (not (kindIs "invalid" (index $admin "email"))) -}}
{{- $new := ternary (index $admin "email" | toString) $def $hasNew -}}
{{- if and $hasNew (ne $new $def) -}}
{{- $new -}}
{{- else if not (kindIs "invalid" .Values.adminEmail) -}}
{{- .Values.adminEmail | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.admin.existingSecret" -}}
{{- $admin := .Values.admin | default dict -}}
{{- $new := get $admin "existingSecret" | default dict -}}
{{- $old := .Values.adminSecret | default dict -}}
{{- $newSet := or (get $new "enabled") (get $new "name") (not (empty (get $new "annotations"))) -}}
{{- $oldSet := or (get $old "enabled") (get $old "name") (not (empty (get $old "annotations"))) -}}
{{- if $newSet -}}
{{- $new | toJson -}}
{{- else if $oldSet -}}
{{- $old | toJson -}}
{{- else -}}
{{- $new | toJson -}}
{{- end -}}
{{- end -}}

{{- define "logfire.admin.apiKeys" -}}
{{- $admin := .Values.admin | default dict -}}
{{- $new := get $admin "apiKeys" | default list -}}
{{- $old := .Values.adminApiKeys | default list -}}
{{- if not (empty $new) -}}
{{- dict "items" $new "key" "admin.apiKeys" | toJson -}}
{{- else if not (empty $old) -}}
{{- dict "items" $old "key" "adminApiKeys" | toJson -}}
{{- else -}}
{{- dict "items" (list) "key" "admin.apiKeys" | toJson -}}
{{- end -}}
{{- end -}}

{{/* ==================== Auth ==================== */}}

{{- define "logfire.auth.allowOrganizationCreation" -}}
{{- $auth := .Values.auth | default dict -}}
{{- $new := index $auth "allowOrganizationCreation" -}}
{{- $old := .Values.allowOrganizationCreation -}}
{{- if not (kindIs "invalid" $new) -}}
{{- dict "value" $new "key" "auth.allowOrganizationCreation" | toJson -}}
{{- else -}}
{{- dict "value" $old "key" "allowOrganizationCreation" | toJson -}}
{{- end -}}
{{- end -}}

{{- define "logfire.auth.groupOrganizationMapping" -}}
{{- $auth := .Values.auth | default dict -}}
{{- $new := get $auth "groupOrganizationMapping" | default list -}}
{{- $old := .Values.groupOrganizationMapping | default list -}}
{{- if not (empty $new) -}}
{{- dict "items" $new "key" "auth.groupOrganizationMapping" | toJson -}}
{{- else if not (empty $old) -}}
{{- dict "items" $old "key" "groupOrganizationMapping" | toJson -}}
{{- else -}}
{{- dict "items" (list) "key" "auth.groupOrganizationMapping" | toJson -}}
{{- end -}}
{{- end -}}

{{/* ==================== AI Gateway ==================== */}}

{{- define "logfire.aiGateway.defaultProxyTimeout" -}}600s{{- end -}}

{{- define "logfire.aiGateway.enabled" -}}
{{- $gw := .Values.aiGateway | default dict -}}
{{- $legacy := index .Values "logfire-ai-gateway" | default dict -}}
{{- $new := dig "enabled" false $gw -}}
{{- $old := index $legacy "enabled" -}}
{{- if or $new (and (not (kindIs "invalid" $old)) $old) -}}true{{- end -}}
{{- end -}}

{{- define "logfire.aiGateway.proxyTimeout" -}}
{{- $gw := .Values.aiGateway | default dict -}}
{{- $legacy := index .Values "logfire-ai-gateway" | default dict -}}
{{- $def := include "logfire.aiGateway.defaultProxyTimeout" . -}}
{{- $hasNew := and (hasKey $gw "proxyTimeout") (not (kindIs "invalid" (index $gw "proxyTimeout"))) -}}
{{- $new := ternary (index $gw "proxyTimeout" | toString) $def $hasNew -}}
{{- $old := index $legacy "proxyTimeout" -}}
{{- if and $hasNew (ne $new $def) -}}
{{- $new -}}
{{- else if not (kindIs "invalid" $old) -}}
{{- $old | toString -}}
{{- else -}}
{{- $new -}}
{{- end -}}
{{- end -}}

{{- define "logfire.aiGateway.oauth" -}}
{{- $gw := .Values.aiGateway | default dict -}}
{{- $new := get $gw "oauth" | default dict -}}
{{- $old := .Values.aiGatewayOauth | default dict -}}
{{- $resourceUrl := get $new "resourceUrl" | default (get $old "resourceUrl" | default "") -}}
{{- $issuer := get $new "issuer" | default (get $old "issuer" | default "") -}}
{{- dict "resourceUrl" $resourceUrl "issuer" $issuer | toJson -}}
{{- end -}}

{{- define "logfire.aiGateway.existingSecret" -}}
{{- $gw := .Values.aiGateway | default dict -}}
{{- $new := get $gw "existingSecret" | default dict -}}
{{- $old := .Values.existingGatewaySecret | default dict -}}
{{- $newSet := or (get $new "enabled") (get $new "name") (not (empty (get $new "annotations"))) -}}
{{- $oldSet := or (get $old "enabled") (get $old "name") (not (empty (get $old "annotations"))) -}}
{{- if $newSet -}}
{{- $new | toJson -}}
{{- else if $oldSet -}}
{{- $old | toJson -}}
{{- else -}}
{{- $new | toJson -}}
{{- end -}}
{{- end -}}

{{/* ==================== Remote MCP ==================== */}}

{{- define "logfire.mcp.enabled" -}}
{{- $mcp := .Values.mcp | default dict -}}
{{- $legacy := index .Values "logfire-remote-mcp" | default dict -}}
{{- $new := dig "enabled" true $mcp -}}
{{- $old := index $legacy "enabled" -}}
{{- if not $new -}}
{{- else if and (not (kindIs "invalid" $old)) (not $old) -}}
{{- else -}}true{{- end -}}
{{- end -}}

{{/* ==================== Source Maps ==================== */}}

{{- define "logfire.sourceMaps.enabled" -}}
{{- if dig "enabled" false (.Values.sourceMaps | default dict) -}}true{{- end -}}
{{- end -}}

{{/* ==================== Telemetry ==================== */}}

{{- define "logfire.telemetry.defaultTraceSampleRatio" -}}0.05{{- end -}}

{{- define "logfire.telemetry.resourceAttributes" -}}
{{- $t := .Values.telemetry | default dict -}}
{{- $new := get $t "resourceAttributes" | default dict -}}
{{- $old := (get .Values "otelResourceAttributes") | default dict -}}
{{- if not (empty $new) -}}
{{- $new | toJson -}}
{{- else if not (empty $old) -}}
{{- $old | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{- define "logfire.telemetry.traceSampleRatio" -}}
{{- $t := .Values.telemetry | default dict -}}
{{- $new := index $t "traceSampleRatio" -}}
{{- $old := .Values.otelTraceSampleRatio -}}
{{- if and (not (kindIs "invalid" $new)) (ne (float64 $new) 0.05) -}}
{{- printf "%v" $new -}}
{{- else if not (kindIs "invalid" $old) -}}
{{- printf "%v" $old -}}
{{- else if not (kindIs "invalid" $new) -}}
{{- printf "%v" $new -}}
{{- else -}}
0.05
{{- end -}}
{{- end -}}

{{- define "logfire.telemetry.collectorDefaults" -}}
{{- dict
  "serviceAccount" (dict "annotations" (dict))
  "extraExporters" (dict)
  "extraProcessors" (dict)
  "extraPipelines" (dict)
  "queueStorage" (dict
    "enabled" true
    "sizeLimit" "4Gi"
    "ephemeralStorageRequest" "512Mi"
    "ephemeralStorageLimit" "5Gi"
    "fsync" false
    "maxSizeBytes" 536870912
  )
  "debug" (dict "enabled" false)
  "sendingQueueBytes" 67108864
  "selfMetricsPort" 8888
  "selfMetrics" (dict "enabled" true)
  "exporter" (dict
    "endpoint" "http://logfire-ff-ingest:8012"
    "tls" (dict "insecure" true)
    "headers" (dict)
    "sending_queue" (dict
      "batch" (dict
        "sizer" "bytes"
        "min_size" 1048576
        "max_size" 4194304
        "flush_timeout" "1s"
      )
    )
  )
  "image" (dict
    "repository" "ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib"
    "tag" "0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806"
    "pullPolicy" "IfNotPresent"
  )
  "prometheus" (dict
    "enabled" false
    "port" 9090
    "endpoint" "0.0.0.0"
    "send_timestamp" true
    "metric_expiration" "180m"
    "enable_open_metrics" true
    "add_metric_suffixes" false
    "translation_strategy" ""
    "delta_to_cumulative" true
    "max_stale" "5m"
    "max_streams" 10000
    "resource_to_telemetry_conversion" (dict "enabled" true)
  )
  | toJson -}}
{{- end -}}

{{- define "logfire.telemetry.collector" -}}
{{- $t := .Values.telemetry | default dict -}}
{{- $defaults := include "logfire.telemetry.collectorDefaults" . | fromJson -}}
{{- $hasNew := and (hasKey .Values "telemetry") (kindIs "map" .Values.telemetry) (hasKey .Values.telemetry "collector") (kindIs "map" .Values.telemetry.collector) -}}
{{- $new := get $t "collector" | default dict | deepCopy -}}
{{- $old := .Values.otel_collector | default dict | deepCopy -}}
{{- /* Start from $new when telemetry.collector is present so Helm null-deletions stay deleted; backfill $defaults only when telemetry.collector is absent (--reuse-values from 0.15). */ -}}
{{- $merged := ternary (deepCopy $new) (deepCopy $defaults) $hasNew -}}
{{- $usedLegacy := false -}}
{{- range $k, $oldVal := $old -}}
  {{- $defVal := index $defaults $k -}}
  {{- $oldIsDefault := and (hasKey $defaults $k) (eq (toJson $oldVal) (toJson $defVal)) -}}
  {{- if not $oldIsDefault -}}
    {{- $newVal := index $new $k -}}
    {{- $newIsDefault := or (not $hasNew) (not (hasKey $new $k)) (and (hasKey $defaults $k) (eq (toJson $newVal) (toJson $defVal))) -}}
    {{- if $newIsDefault -}}
      {{- $usedLegacy = true -}}
      {{- $baseVal := index $merged $k -}}
      {{- if and (kindIs "map" $oldVal) (kindIs "map" $baseVal) -}}
        {{- $_ := set $merged $k (mergeOverwrite (deepCopy $baseVal) (deepCopy $oldVal)) -}}
      {{- else -}}
        {{- $_ := set $merged $k $oldVal -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- dict "config" $merged "key" (ternary "otel_collector" "telemetry.collector" $usedLegacy) | toJson -}}
{{- end -}}

{{/* ==================== Fusionfire ==================== */}}

{{- define "logfire.fusionfire.forceConsoleLogging" -}}
{{- $ff := .Values.fusionfire | default dict -}}
{{- $new := dig "forceConsoleLogging" false $ff -}}
{{- $old := .Values.fusionfireForceConsoleLogging -}}
{{- if or $new (and (not (kindIs "invalid" $old)) $old) -}}true{{- else -}}false{{- end -}}
{{- end -}}

{{- define "logfire.fusionfire.materializedViewsDefaults" -}}
{{- dict "initialBackfillWindow" "1d" "minSourceBytes" "5gb" "derivedMembers" false "derivedBaseReads" false | toJson -}}
{{- end -}}

{{- define "logfire.fusionfire.materializedViews" -}}
{{- $ff := .Values.fusionfire | default dict -}}
{{- $defaults := include "logfire.fusionfire.materializedViewsDefaults" . | fromJson -}}
{{- $new := get $ff "materializedViews" | default dict -}}
{{- $old := .Values.fusionfireMaterializedViews | default dict -}}
{{- $res := deepCopy $defaults -}}
{{- range $k, $defVal := $defaults -}}
  {{- $hasNew := and (hasKey $new $k) (not (kindIs "invalid" (index $new $k))) -}}
  {{- $hasOld := and (hasKey $old $k) (not (kindIs "invalid" (index $old $k))) -}}
  {{- $newVal := ternary (index $new $k) $defVal $hasNew -}}
  {{- if ne (toJson $newVal) (toJson $defVal) -}}
    {{- $_ := set $res $k $newVal -}}
  {{- else if $hasOld -}}
    {{- $_ := set $res $k (index $old $k) -}}
  {{- else -}}
    {{- $_ := set $res $k $newVal -}}
  {{- end -}}
{{- end -}}
{{- $res | toJson -}}
{{- end -}}

{{/* ==================== SMTP ==================== */}}

{{- define "logfire.smtp.useTls" -}}
{{- $smtp := .Values.smtp | default dict -}}
{{- $new := dig "useTls" false $smtp -}}
{{- $old := index $smtp "use_tls" -}}
{{- if or $new (and (not (kindIs "invalid" $old)) $old) -}}true{{- else -}}false{{- end -}}
{{- end -}}

{{- define "logfire.smtp.validateCerts" -}}
{{- $smtp := .Values.smtp | default dict -}}
{{- $new := index $smtp "validateCerts" -}}
{{- $old := index $smtp "validate_certs" -}}
{{- if not (kindIs "invalid" $new) -}}
{{- dict "value" $new "key" "smtp.validateCerts" | toJson -}}
{{- else -}}
{{- dict "value" $old "key" "smtp.validate_certs" | toJson -}}
{{- end -}}
{{- end -}}

{{/* ==================== Conflict validation ==================== */}}
{{/*
Note: boolean switches with non-null defaults (`redis.bundled.enabled`, `aiGateway.enabled`,
`mcp.enabled`, `fusionfire.forceConsoleLogging`, `smtp.useTls`) intentionally omit strict
conflict errors because `--reuse-values` from 0.15 carries forward their old defaults.
*/}}

{{- define "logfire.validateValuesConsolidation" -}}
{{- $values := .Values -}}

{{- /* Postgres conflicts */ -}}
{{- $pg := $values.postgres | default dict -}}
{{- $pgDefDsn := include "logfire.postgres.defaultDsn" . -}}
{{- $pgDefFF := include "logfire.postgres.defaultFFDsn" . -}}
{{- $pgHasNewDsn := and (hasKey $pg "dsn") (not (kindIs "invalid" (index $pg "dsn"))) -}}
{{- $pgHasNewFF := and (hasKey $pg "ffDsn") (not (kindIs "invalid" (index $pg "ffDsn"))) -}}
{{- $pgNewDsn := ternary (index $pg "dsn" | toString) $pgDefDsn $pgHasNewDsn -}}
{{- $pgNewFF := ternary (index $pg "ffDsn" | toString) $pgDefFF $pgHasNewFF -}}
{{- $pgNewSess := get $pg "sessionDsn" | default "" | toString -}}
{{- $pgNewFFSess := get $pg "ffSessionDsn" | default "" | toString -}}
{{- if and $pgHasNewDsn (not (kindIs "invalid" $values.postgresDsn)) (ne ($values.postgresDsn | toString) $pgDefDsn) (ne $pgNewDsn $pgDefDsn) (ne ($values.postgresDsn | toString) $pgNewDsn) -}}
  {{- fail "Set postgres.dsn or legacy postgresDsn, not both." -}}
{{- end -}}
{{- if and $pgHasNewFF (not (kindIs "invalid" $values.postgresFFDsn)) (ne ($values.postgresFFDsn | toString) $pgDefFF) (ne $pgNewFF $pgDefFF) (ne ($values.postgresFFDsn | toString) $pgNewFF) -}}
  {{- fail "Set postgres.ffDsn or legacy postgresFFDsn, not both." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.postgresSessionDsn)) (ne ($values.postgresSessionDsn | toString) "") (ne $pgNewSess "") (ne ($values.postgresSessionDsn | toString) $pgNewSess) -}}
  {{- fail "Set postgres.sessionDsn or legacy postgresSessionDsn, not both." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.postgresFFSessionDsn)) (ne ($values.postgresFFSessionDsn | toString) "") (ne $pgNewFFSess "") (ne ($values.postgresFFSessionDsn | toString) $pgNewFFSess) -}}
  {{- fail "Set postgres.ffSessionDsn or legacy postgresFFSessionDsn, not both." -}}
{{- end -}}
{{- $pgSecNew := get $pg "existingSecret" | default dict -}}
{{- $pgSecOld := $values.postgresSecret | default dict -}}
{{- $pgSecNewSet := or (get $pgSecNew "enabled") (get $pgSecNew "name") (not (empty (get $pgSecNew "annotations"))) (get $pgSecNew "sessionDsn") (get $pgSecNew "ffSessionDsn") -}}
{{- $pgSecOldSet := or (get $pgSecOld "enabled") (get $pgSecOld "name") (not (empty (get $pgSecOld "annotations"))) (get $pgSecOld "sessionDsn") (get $pgSecOld "ffSessionDsn") -}}
{{- if and $pgSecNewSet $pgSecOldSet -}}
  {{- fail "Set postgres.existingSecret or legacy postgresSecret, not both." -}}
{{- end -}}

{{- /* Redis conflicts */ -}}
{{- $r := $values.redis | default dict -}}
{{- $rDefDsn := include "logfire.redis.defaultDsn" . -}}
{{- $rHasNewDsn := and (hasKey $r "dsn") (not (kindIs "invalid" (index $r "dsn"))) -}}
{{- $rNewDsn := ternary (index $r "dsn" | toString) $rDefDsn $rHasNewDsn -}}
{{- if and $rHasNewDsn (not (kindIs "invalid" $values.redisDsn)) (ne ($values.redisDsn | toString) $rDefDsn) (ne $rNewDsn $rDefDsn) (ne ($values.redisDsn | toString) $rNewDsn) -}}
  {{- fail "Set redis.dsn or legacy redisDsn, not both." -}}
{{- end -}}
{{- $rSecNew := get $r "existingSecret" | default dict -}}
{{- $rSecOld := $values.redisSecret | default dict -}}
{{- $rSecNewSet := or (get $rSecNew "enabled") (get $rSecNew "name") (not (empty (get $rSecNew "annotations"))) -}}
{{- $rSecOldSet := or (get $rSecOld "enabled") (get $rSecOld "name") (not (empty (get $rSecOld "annotations"))) -}}
{{- if and $rSecNewSet $rSecOldSet -}}
  {{- fail "Set redis.existingSecret or legacy redisSecret, not both." -}}
{{- end -}}
{{- range $role, $legacyKey := dict "token" "tokenRedis" "usage" "usageRedis" -}}
  {{- $newRole := get $r $role | default dict -}}
  {{- $oldRole := get $values $legacyKey | default dict -}}
  {{- if and (get $newRole "dsn") (get $oldRole "dsn") (ne (get $newRole "dsn") (get $oldRole "dsn")) -}}
    {{- fail (printf "Set redis.%s.dsn or legacy %s.dsn, not both." $role $legacyKey) -}}
  {{- end -}}
  {{- if and (get $newRole "prefix") (get $oldRole "prefix") (ne (get $newRole "prefix") (get $oldRole "prefix")) -}}
    {{- fail (printf "Set redis.%s.prefix or legacy %s.prefix, not both." $role $legacyKey) -}}
  {{- end -}}
{{- end -}}
{{- $rBundledDefaults := include "logfire.redis.bundledDefaults" . | fromJson -}}
{{- $rBundledNew := get $r "bundled" | default dict -}}
{{- $rBundledOld := index $values "logfire-redis" | default dict -}}
{{- range $k, $oldVal := $rBundledOld -}}
  {{- if ne $k "enabled" -}}
    {{- $defVal := index $rBundledDefaults $k -}}
    {{- $oldIsDefault := and (hasKey $rBundledDefaults $k) (eq (toJson $oldVal) (toJson $defVal)) -}}
    {{- if not $oldIsDefault -}}
      {{- $newVal := index $rBundledNew $k -}}
      {{- $newIsDefault := or (not (hasKey $rBundledNew $k)) (and (hasKey $rBundledDefaults $k) (eq (toJson $newVal) (toJson $defVal))) -}}
      {{- if and (not $newIsDefault) (ne (toJson $oldVal) (toJson $newVal)) -}}
        {{- fail (printf "Set redis.bundled.%s or legacy logfire-redis.%s, not both." $k $k) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* Admin conflicts */ -}}
{{- $admin := $values.admin | default dict -}}
{{- $adminDefEmail := include "logfire.admin.defaultEmail" . -}}
{{- $adminHasNewEmail := and (hasKey $admin "email") (not (kindIs "invalid" (index $admin "email"))) -}}
{{- $adminNewEmail := ternary (index $admin "email" | toString) $adminDefEmail $adminHasNewEmail -}}
{{- if and $adminHasNewEmail (not (kindIs "invalid" $values.adminEmail)) (ne ($values.adminEmail | toString) $adminDefEmail) (ne $adminNewEmail $adminDefEmail) (ne ($values.adminEmail | toString) $adminNewEmail) -}}
  {{- fail "Set admin.email or legacy adminEmail, not both." -}}
{{- end -}}
{{- $adminSecNew := get $admin "existingSecret" | default dict -}}
{{- $adminSecOld := $values.adminSecret | default dict -}}
{{- $adminSecNewSet := or (get $adminSecNew "enabled") (get $adminSecNew "name") (not (empty (get $adminSecNew "annotations"))) -}}
{{- $adminSecOldSet := or (get $adminSecOld "enabled") (get $adminSecOld "name") (not (empty (get $adminSecOld "annotations"))) -}}
{{- if and $adminSecNewSet $adminSecOldSet -}}
  {{- fail "Set admin.existingSecret or legacy adminSecret, not both." -}}
{{- end -}}
{{- $adminKeysNew := get $admin "apiKeys" | default list -}}
{{- $adminKeysOld := $values.adminApiKeys | default list -}}
{{- if and (not (empty $adminKeysNew)) (not (empty $adminKeysOld)) (ne ($adminKeysNew | toJson) ($adminKeysOld | toJson)) -}}
  {{- fail "Set admin.apiKeys or legacy adminApiKeys, not both." -}}
{{- end -}}

{{- /* Auth conflicts */ -}}
{{- $auth := $values.auth | default dict -}}
{{- $allowNew := index $auth "allowOrganizationCreation" -}}
{{- $allowOld := $values.allowOrganizationCreation -}}
{{- if and (not (kindIs "invalid" $allowNew)) (not (kindIs "invalid" $allowOld)) (ne ($allowNew | toJson) ($allowOld | toJson)) -}}
  {{- fail "Set auth.allowOrganizationCreation or legacy allowOrganizationCreation, not both." -}}
{{- end -}}
{{- $grpNew := get $auth "groupOrganizationMapping" | default list -}}
{{- $grpOld := $values.groupOrganizationMapping | default list -}}
{{- if and (not (empty $grpNew)) (not (empty $grpOld)) (ne ($grpNew | toJson) ($grpOld | toJson)) -}}
  {{- fail "Set auth.groupOrganizationMapping or legacy groupOrganizationMapping, not both." -}}
{{- end -}}

{{- /* AI Gateway conflicts */ -}}
{{- $gw := $values.aiGateway | default dict -}}
{{- $gwLegacy := index $values "logfire-ai-gateway" | default dict -}}
{{- $gwDefTimeout := include "logfire.aiGateway.defaultProxyTimeout" . -}}
{{- $gwHasNewTimeout := and (hasKey $gw "proxyTimeout") (not (kindIs "invalid" (index $gw "proxyTimeout"))) -}}
{{- $gwNewTimeout := ternary (index $gw "proxyTimeout" | toString) $gwDefTimeout $gwHasNewTimeout -}}
{{- $gwOldTimeout := index $gwLegacy "proxyTimeout" -}}
{{- if and $gwHasNewTimeout (not (kindIs "invalid" $gwOldTimeout)) (ne ($gwOldTimeout | toString) $gwDefTimeout) (ne $gwNewTimeout $gwDefTimeout) (ne ($gwOldTimeout | toString) $gwNewTimeout) -}}
  {{- fail "Set aiGateway.proxyTimeout or legacy logfire-ai-gateway.proxyTimeout, not both." -}}
{{- end -}}
{{- $gwOauthNew := get $gw "oauth" | default dict -}}
{{- $gwOauthOld := $values.aiGatewayOauth | default dict -}}
{{- range $field := list "resourceUrl" "issuer" -}}
  {{- if and (get $gwOauthNew $field) (get $gwOauthOld $field) (ne (get $gwOauthNew $field) (get $gwOauthOld $field)) -}}
    {{- fail (printf "Set aiGateway.oauth.%s or legacy aiGatewayOauth.%s, not both." $field $field) -}}
  {{- end -}}
{{- end -}}
{{- $gwSecNew := get $gw "existingSecret" | default dict -}}
{{- $gwSecOld := $values.existingGatewaySecret | default dict -}}
{{- $gwSecNewSet := or (get $gwSecNew "enabled") (get $gwSecNew "name") (not (empty (get $gwSecNew "annotations"))) -}}
{{- $gwSecOldSet := or (get $gwSecOld "enabled") (get $gwSecOld "name") (not (empty (get $gwSecOld "annotations"))) -}}
{{- if and $gwSecNewSet $gwSecOldSet -}}
  {{- fail "Set aiGateway.existingSecret or legacy existingGatewaySecret, not both." -}}
{{- end -}}

{{- /* Telemetry conflicts */ -}}
{{- $t := $values.telemetry | default dict -}}
{{- $resAttrNew := get $t "resourceAttributes" | default dict -}}
{{- $resAttrOld := (get $values "otelResourceAttributes") | default dict -}}
{{- if and (not (empty $resAttrNew)) (not (empty $resAttrOld)) (ne ($resAttrNew | toJson) ($resAttrOld | toJson)) -}}
  {{- fail "Set telemetry.resourceAttributes or legacy otelResourceAttributes, not both." -}}
{{- end -}}
{{- $ratioNew := index $t "traceSampleRatio" -}}
{{- $ratioOld := $values.otelTraceSampleRatio -}}
{{- if and (not (kindIs "invalid" $ratioNew)) (ne (float64 $ratioNew) 0.05) (not (kindIs "invalid" $ratioOld)) (ne (float64 $ratioOld) 0.05) (ne (float64 $ratioNew) (float64 $ratioOld)) -}}
  {{- fail "Set telemetry.traceSampleRatio or legacy otelTraceSampleRatio, not both." -}}
{{- end -}}
{{- $colDefaults := include "logfire.telemetry.collectorDefaults" . | fromJson -}}
{{- $colNew := get $t "collector" | default dict -}}
{{- $colOld := $values.otel_collector | default dict -}}
{{- range $k, $oldVal := $colOld -}}
  {{- $defVal := index $colDefaults $k -}}
  {{- $oldIsDefault := and (hasKey $colDefaults $k) (eq (toJson $oldVal) (toJson $defVal)) -}}
  {{- if not $oldIsDefault -}}
    {{- $newVal := index $colNew $k -}}
    {{- $newIsDefault := or (not (hasKey $colNew $k)) (and (hasKey $colDefaults $k) (eq (toJson $newVal) (toJson $defVal))) -}}
    {{- if and (not $newIsDefault) (ne (toJson $oldVal) (toJson $newVal)) -}}
      {{- fail (printf "Set telemetry.collector.%s or legacy otel_collector.%s, not both." $k $k) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* Fusionfire conflicts */ -}}
{{- $ff := $values.fusionfire | default dict -}}
{{- $mvDefaults := include "logfire.fusionfire.materializedViewsDefaults" . | fromJson -}}
{{- $mvNew := get $ff "materializedViews" | default dict -}}
{{- $mvOld := $values.fusionfireMaterializedViews | default dict -}}
{{- range $k, $defVal := $mvDefaults -}}
  {{- $hasNew := and (hasKey $mvNew $k) (not (kindIs "invalid" (index $mvNew $k))) -}}
  {{- $hasOld := and (hasKey $mvOld $k) (not (kindIs "invalid" (index $mvOld $k))) -}}
  {{- if and $hasNew $hasOld -}}
    {{- $newVal := index $mvNew $k -}}
    {{- $oldVal := index $mvOld $k -}}
    {{- if and (ne (toJson $newVal) (toJson $defVal)) (ne (toJson $oldVal) (toJson $defVal)) (ne (toJson $newVal) (toJson $oldVal)) -}}
      {{- fail (printf "Set fusionfire.materializedViews.%s or legacy fusionfireMaterializedViews.%s, not both." $k $k) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* SMTP conflicts */ -}}
{{- $smtp := $values.smtp | default dict -}}
{{- $vcNew := index $smtp "validateCerts" -}}
{{- $vcOld := index $smtp "validate_certs" -}}
{{- if and (not (kindIs "invalid" $vcNew)) (not (kindIs "invalid" $vcOld)) (ne (toString $vcNew) (toString $vcOld)) -}}
  {{- fail "Set smtp.validateCerts or legacy smtp.validate_certs, not both." -}}
{{- end -}}
{{- end -}}

{{/* ==================== Deprecation notices (NOTES.txt) ==================== */}}

{{- define "logfire.deprecatedKeys" -}}
{{- $v := .Values -}}
{{- $items := list -}}

{{- /* Public hostnames & exposure (deprecated in 0.16.0) */ -}}
{{- $pub := $v.public | default dict -}}
{{- $pubTls := index $pub "tls" -}}
{{- $ing := $v.ingress | default dict -}}
{{- $gwExp := $v.gateway | default dict -}}
{{- $ingHosts := get $ing "hostnames" | default list -}}
{{- if and (not (empty $ingHosts)) (not (and (eq (len $ingHosts) 1) (eq (toString (index $ingHosts 0)) "logfire.example.com"))) -}}
  {{- $items = append $items "`ingress.hostnames` -> use `public.hostname` and `public.aliases`" -}}
{{- end -}}
{{- if not (empty (get $gwExp "hostnames" | default list)) -}}
  {{- $items = append $items "`gateway.hostnames` -> use `public.hostname` and `public.aliases`" -}}
{{- end -}}
{{- if and (kindIs "invalid" $pubTls) (not (kindIs "invalid" (index $ing "tls"))) -}}
  {{- $items = append $items "`ingress.tls` (without `public.tls`) -> set `public.tls` for the public URL scheme" -}}
{{- end -}}
{{- if and (kindIs "invalid" $pubTls) (not (kindIs "invalid" (index $gwExp "tls"))) -}}
  {{- $items = append $items "`gateway.tls` (without `public.tls`) -> set `public.tls` for the public URL scheme" -}}
{{- end -}}
{{- if get $ing "maildevHostname" -}}
  {{- $items = append $items "`ingress.maildevHostname` -> use `maildev.hostname`" -}}
{{- end -}}
{{- if get $gwExp "maildevHostname" -}}
  {{- $items = append $items "`gateway.maildevHostname` -> use `maildev.hostname`" -}}
{{- end -}}

{{- /* Postgres */ -}}
{{- if not (kindIs "invalid" $v.postgresDsn) -}}
  {{- $items = append $items "`postgresDsn` -> use `postgres.dsn`" -}}
{{- end -}}
{{- if not (kindIs "invalid" $v.postgresFFDsn) -}}
  {{- $items = append $items "`postgresFFDsn` -> use `postgres.ffDsn`" -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $v.postgresSessionDsn)) (ne ($v.postgresSessionDsn | toString) "") -}}
  {{- $items = append $items "`postgresSessionDsn` -> use `postgres.sessionDsn`" -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $v.postgresFFSessionDsn)) (ne ($v.postgresFFSessionDsn | toString) "") -}}
  {{- $items = append $items "`postgresFFSessionDsn` -> use `postgres.ffSessionDsn`" -}}
{{- end -}}
{{- $pgSecOld := $v.postgresSecret | default dict -}}
{{- if or (get $pgSecOld "enabled") (get $pgSecOld "name") (not (empty (get $pgSecOld "annotations"))) (get $pgSecOld "sessionDsn") (get $pgSecOld "ffSessionDsn") -}}
  {{- $items = append $items "`postgresSecret` -> use `postgres.existingSecret`" -}}
{{- end -}}

{{- /* Redis */ -}}
{{- if not (kindIs "invalid" $v.redisDsn) -}}
  {{- $items = append $items "`redisDsn` -> use `redis.dsn`" -}}
{{- end -}}
{{- $tokOld := $v.tokenRedis | default dict -}}
{{- if or (get $tokOld "dsn") (get $tokOld "prefix") -}}
  {{- $items = append $items "`tokenRedis` -> use `redis.token`" -}}
{{- end -}}
{{- $useOld := $v.usageRedis | default dict -}}
{{- if or (get $useOld "dsn") (get $useOld "prefix") -}}
  {{- $items = append $items "`usageRedis` -> use `redis.usage`" -}}
{{- end -}}
{{- $rSecOld := $v.redisSecret | default dict -}}
{{- if or (get $rSecOld "enabled") (get $rSecOld "name") (not (empty (get $rSecOld "annotations"))) -}}
  {{- $items = append $items "`redisSecret` -> use `redis.existingSecret`" -}}
{{- end -}}
{{- if not (empty (index $v "logfire-redis" | default dict)) -}}
  {{- $items = append $items "`logfire-redis` -> use `redis.bundled`" -}}
{{- end -}}

{{- /* Admin */ -}}
{{- if not (kindIs "invalid" $v.adminEmail) -}}
  {{- $items = append $items "`adminEmail` -> use `admin.email`" -}}
{{- end -}}
{{- $adminSecOld := $v.adminSecret | default dict -}}
{{- if or (get $adminSecOld "enabled") (get $adminSecOld "name") (not (empty (get $adminSecOld "annotations"))) -}}
  {{- $items = append $items "`adminSecret` -> use `admin.existingSecret`" -}}
{{- end -}}
{{- if not (empty ($v.adminApiKeys | default list)) -}}
  {{- $items = append $items "`adminApiKeys` -> use `admin.apiKeys`" -}}
{{- end -}}

{{- /* Auth */ -}}
{{- if not (kindIs "invalid" $v.allowOrganizationCreation) -}}
  {{- $items = append $items "`allowOrganizationCreation` -> use `auth.allowOrganizationCreation`" -}}
{{- end -}}
{{- if not (empty ($v.groupOrganizationMapping | default list)) -}}
  {{- $items = append $items "`groupOrganizationMapping` -> use `auth.groupOrganizationMapping`" -}}
{{- end -}}

{{- /* AI Gateway & Remote MCP */ -}}
{{- $gwLegacy := index $v "logfire-ai-gateway" | default dict -}}
{{- if not (kindIs "invalid" (index $gwLegacy "enabled")) -}}
  {{- $items = append $items "`logfire-ai-gateway.enabled` -> use `aiGateway.enabled`" -}}
{{- end -}}
{{- if not (kindIs "invalid" (index $gwLegacy "proxyTimeout")) -}}
  {{- $items = append $items "`logfire-ai-gateway.proxyTimeout` -> use `aiGateway.proxyTimeout`" -}}
{{- end -}}
{{- $gwOauthOld := $v.aiGatewayOauth | default dict -}}
{{- if or (get $gwOauthOld "resourceUrl") (get $gwOauthOld "issuer") -}}
  {{- $items = append $items "`aiGatewayOauth` -> use `aiGateway.oauth`" -}}
{{- end -}}
{{- $gwSecOld := $v.existingGatewaySecret | default dict -}}
{{- if or (get $gwSecOld "enabled") (get $gwSecOld "name") (not (empty (get $gwSecOld "annotations"))) -}}
  {{- $items = append $items "`existingGatewaySecret` -> use `aiGateway.existingSecret`" -}}
{{- end -}}
{{- $mcpLegacy := index $v "logfire-remote-mcp" | default dict -}}
{{- if not (kindIs "invalid" (index $mcpLegacy "enabled")) -}}
  {{- $items = append $items "`logfire-remote-mcp.enabled` -> use `mcp.enabled`" -}}
{{- end -}}

{{- /* Telemetry */ -}}
{{- if not (empty ((get $v "otelResourceAttributes") | default dict)) -}}
  {{- $items = append $items "`otelResourceAttributes` -> use `telemetry.resourceAttributes`" -}}
{{- end -}}
{{- if not (kindIs "invalid" $v.otelTraceSampleRatio) -}}
  {{- $items = append $items "`otelTraceSampleRatio` -> use `telemetry.traceSampleRatio`" -}}
{{- end -}}
{{- $colDefaults := include "logfire.telemetry.collectorDefaults" . | fromJson -}}
{{- $colOld := $v.otel_collector | default dict -}}
{{- $colDeprecated := false -}}
{{- range $k, $oldVal := $colOld -}}
  {{- $defVal := index $colDefaults $k -}}
  {{- if not (and (hasKey $colDefaults $k) (eq (toJson $oldVal) (toJson $defVal))) -}}
    {{- $colDeprecated = true -}}
  {{- end -}}
{{- end -}}
{{- if $colDeprecated -}}
  {{- $items = append $items "`otel_collector` -> use `telemetry.collector`" -}}
{{- end -}}

{{- /* Fusionfire */ -}}
{{- if not (kindIs "invalid" $v.fusionfireForceConsoleLogging) -}}
  {{- $items = append $items "`fusionfireForceConsoleLogging` -> use `fusionfire.forceConsoleLogging`" -}}
{{- end -}}
{{- if not (empty ($v.fusionfireMaterializedViews | default dict)) -}}
  {{- $items = append $items "`fusionfireMaterializedViews` -> use `fusionfire.materializedViews`" -}}
{{- end -}}

{{- /* SMTP */ -}}
{{- $smtp := $v.smtp | default dict -}}
{{- if not (kindIs "invalid" (index $smtp "use_tls")) -}}
  {{- $items = append $items "`smtp.use_tls` -> use `smtp.useTls`" -}}
{{- end -}}
{{- if not (kindIs "invalid" (index $smtp "validate_certs")) -}}
  {{- $items = append $items "`smtp.validate_certs` -> use `smtp.validateCerts`" -}}
{{- end -}}

{{- dict "items" $items | toJson -}}
{{- end -}}
