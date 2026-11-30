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
{{- $new := get $pg "dsn" | default "" | toString -}}
{{- if ne $new $def -}}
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
{{- $new := get $pg "ffDsn" | default "" | toString -}}
{{- if ne $new $def -}}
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
{{- $new := get $r "dsn" | default "" | toString -}}
{{- if ne $new $def -}}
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

{{- define "logfire.redis.bundledValues" -}}
{{- $r := .Values.redis | default dict -}}
{{- $bundled := get $r "bundled" | default dict | deepCopy -}}
{{- $legacy := index .Values "logfire-redis" | default dict | deepCopy -}}
{{- /* Preserve redis.bundled.enabled: false over a carried-over 0.15 default logfire-redis.enabled: true. */ -}}
{{- if and (hasKey $bundled "enabled") (not (get $bundled "enabled")) (hasKey $legacy "enabled") (get $legacy "enabled") -}}
  {{- $_ := unset $legacy "enabled" -}}
{{- end -}}
{{- mergeOverwrite $bundled $legacy | toJson -}}
{{- end -}}

{{- define "logfire.redis.bundledEnabled" -}}
{{- $vals := include "logfire.redis.bundledValues" . | fromJson -}}
{{- if get $vals "enabled" -}}true{{- end -}}
{{- end -}}

{{/* ==================== Admin ==================== */}}

{{- define "logfire.admin.defaultEmail" -}}hello@example.dev{{- end -}}

{{- define "logfire.admin.email" -}}
{{- $admin := .Values.admin | default dict -}}
{{- $def := include "logfire.admin.defaultEmail" . -}}
{{- $new := get $admin "email" | default "" | toString -}}
{{- if ne $new $def -}}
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
{{- $new := get $gw "proxyTimeout" | default $def | toString -}}
{{- $old := index $legacy "proxyTimeout" -}}
{{- if ne $new $def -}}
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

{{/* ==================== Conflict validation ==================== */}}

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
{{- if and (not (kindIs "invalid" $values.postgresDsn)) (ne ($values.postgresDsn | toString) $pgDefDsn) (ne $pgNewDsn $pgDefDsn) (ne ($values.postgresDsn | toString) $pgNewDsn) -}}
  {{- fail "Set postgres.dsn or legacy postgresDsn, not both." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.postgresFFDsn)) (ne ($values.postgresFFDsn | toString) $pgDefFF) (ne $pgNewFF $pgDefFF) (ne ($values.postgresFFDsn | toString) $pgNewFF) -}}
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
{{- if and (not (kindIs "invalid" $values.redisDsn)) (ne ($values.redisDsn | toString) $rDefDsn) (ne $rNewDsn $rDefDsn) (ne ($values.redisDsn | toString) $rNewDsn) -}}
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

{{- /* Admin conflicts */ -}}
{{- $admin := $values.admin | default dict -}}
{{- $adminDefEmail := include "logfire.admin.defaultEmail" . -}}
{{- $adminNewEmail := get $admin "email" | default "" | toString -}}
{{- if and (not (kindIs "invalid" $values.adminEmail)) (ne ($values.adminEmail | toString) $adminDefEmail) (ne $adminNewEmail $adminDefEmail) (ne ($values.adminEmail | toString) $adminNewEmail) -}}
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
{{- $gwNewTimeout := get $gw "proxyTimeout" | default $gwDefTimeout | toString -}}
{{- $gwOldTimeout := index $gwLegacy "proxyTimeout" -}}
{{- if and (not (kindIs "invalid" $gwOldTimeout)) (ne ($gwOldTimeout | toString) $gwDefTimeout) (ne $gwNewTimeout $gwDefTimeout) (ne ($gwOldTimeout | toString) $gwNewTimeout) -}}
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
{{- end -}}
