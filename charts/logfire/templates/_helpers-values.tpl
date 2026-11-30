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
{{- if not (kindIs "invalid" .Values.postgresDsn) -}}
{{- .Values.postgresDsn | toString -}}
{{- else -}}
{{- get $pg "dsn" | default "" | toString -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.ffDsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- if not (kindIs "invalid" .Values.postgresFFDsn) -}}
{{- .Values.postgresFFDsn | toString -}}
{{- else -}}
{{- get $pg "ffDsn" | default "" | toString -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.sessionDsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- if not (kindIs "invalid" .Values.postgresSessionDsn) -}}
{{- .Values.postgresSessionDsn | toString -}}
{{- else -}}
{{- get $pg "sessionDsn" | default "" | toString -}}
{{- end -}}
{{- end -}}

{{- define "logfire.postgres.ffSessionDsn" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- if not (kindIs "invalid" .Values.postgresFFSessionDsn) -}}
{{- .Values.postgresFFSessionDsn | toString -}}
{{- else -}}
{{- get $pg "ffSessionDsn" | default "" | toString -}}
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
{{- if not (kindIs "invalid" .Values.redisDsn) -}}
{{- .Values.redisDsn | toString -}}
{{- else -}}
{{- get $r "dsn" | default "" | toString -}}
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

{{- define "logfire.redis.bundledValues" -}}
{{- $r := .Values.redis | default dict -}}
{{- $bundled := get $r "bundled" | default dict | deepCopy -}}
{{- $legacy := index .Values "logfire-redis" | default dict | deepCopy -}}
{{- mergeOverwrite $bundled $legacy | toJson -}}
{{- end -}}

{{- define "logfire.redis.bundledEnabled" -}}
{{- $vals := include "logfire.redis.bundledValues" . | fromJson -}}
{{- if get $vals "enabled" -}}true{{- end -}}
{{- end -}}

{{/* ==================== Conflict validation (Postgres & Redis) ==================== */}}

{{- define "logfire.validateValuesConsolidation" -}}
{{- $values := .Values -}}

{{- /* Postgres conflicts */ -}}
{{- $pg := $values.postgres | default dict -}}
{{- $pgDefDsn := include "logfire.postgres.defaultDsn" . -}}
{{- $pgDefFF := include "logfire.postgres.defaultFFDsn" . -}}
{{- $pgNewDsn := get $pg "dsn" | default "" | toString -}}
{{- $pgNewFF := get $pg "ffDsn" | default "" | toString -}}
{{- $pgNewSess := get $pg "sessionDsn" | default "" | toString -}}
{{- $pgNewFFSess := get $pg "ffSessionDsn" | default "" | toString -}}
{{- if and (not (kindIs "invalid" $values.postgresDsn)) (ne $pgNewDsn $pgDefDsn) (ne ($values.postgresDsn | toString) $pgNewDsn) -}}
  {{- fail "Set postgres.dsn or legacy postgresDsn, not both." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.postgresFFDsn)) (ne $pgNewFF $pgDefFF) (ne ($values.postgresFFDsn | toString) $pgNewFF) -}}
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
{{- $rNewDsn := get $r "dsn" | default "" | toString -}}
{{- if and (not (kindIs "invalid" $values.redisDsn)) (ne $rNewDsn $rDefDsn) (ne ($values.redisDsn | toString) $rNewDsn) -}}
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
{{- $rBundled := get $r "bundled" | default dict -}}
{{- $rLegacy := index $values "logfire-redis" | default dict -}}
{{- if and (hasKey $rLegacy "enabled") (not (kindIs "invalid" (get $rLegacy "enabled"))) (hasKey $rBundled "enabled") (ne (get $rBundled "enabled") true) (ne (get $rLegacy "enabled") (get $rBundled "enabled")) -}}
  {{- fail "Set redis.bundled.enabled or legacy logfire-redis.enabled, not both." -}}
{{- end -}}
{{- end -}}
