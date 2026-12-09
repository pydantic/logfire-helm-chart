{{- define "logfire.rejectRemovedLegacyKeys" -}}
{{- $values := .Values -}}
{{- $ing := $values.ingress | default dict -}}
{{- $ingHosts := get $ing "hostnames" | default list -}}
{{- if and (not (empty $ingHosts)) (not (and (kindIs "slice" $ingHosts) (eq (len $ingHosts) 1) (eq (toString (index $ingHosts 0)) "logfire.example.com"))) -}}
  {{- fail "ingress.hostnames was removed in chart 0.17.0. Set public.hostname and public.aliases instead." -}}
{{- end -}}
{{- if get $ing "maildevHostname" -}}
  {{- fail "ingress.maildevHostname was removed in chart 0.17.0. Set dev.maildev.hostname instead." -}}
{{- end -}}
{{- $gwExp := $values.gateway | default dict -}}
{{- if not (empty (get $gwExp "hostnames" | default list)) -}}
  {{- fail "gateway.hostnames was removed in chart 0.17.0. Set public.hostname and public.aliases instead." -}}
{{- end -}}
{{- if get $gwExp "maildevHostname" -}}
  {{- fail "gateway.maildevHostname was removed in chart 0.17.0. Set dev.maildev.hostname instead." -}}
{{- end -}}

{{- if not (kindIs "invalid" $values.postgresDsn) -}}
  {{- fail "postgresDsn was removed in chart 0.17.0. Set postgres.dsn instead." -}}
{{- end -}}
{{- if not (kindIs "invalid" $values.postgresFFDsn) -}}
  {{- fail "postgresFFDsn was removed in chart 0.17.0. Set postgres.ffDsn instead." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.postgresSessionDsn)) (ne ($values.postgresSessionDsn | toString) "") -}}
  {{- fail "postgresSessionDsn was removed in chart 0.17.0. Set postgres.sessionDsn instead." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.postgresFFSessionDsn)) (ne ($values.postgresFFSessionDsn | toString) "") -}}
  {{- fail "postgresFFSessionDsn was removed in chart 0.17.0. Set postgres.ffSessionDsn instead." -}}
{{- end -}}
{{- $pgSecOld := $values.postgresSecret | default dict -}}
{{- if or (get $pgSecOld "enabled") (get $pgSecOld "name") (not (empty (get $pgSecOld "annotations"))) (get $pgSecOld "sessionDsn") (get $pgSecOld "ffSessionDsn") -}}
  {{- fail "postgresSecret was removed in chart 0.17.0. Set postgres.existingSecret instead." -}}
{{- end -}}

{{- if not (kindIs "invalid" $values.redisDsn) -}}
  {{- fail "redisDsn was removed in chart 0.17.0. Set redis.dsn instead." -}}
{{- end -}}
{{- $tokOld := $values.tokenRedis | default dict -}}
{{- if or (get $tokOld "dsn") (get $tokOld "prefix") -}}
  {{- fail "tokenRedis was removed in chart 0.17.0. Set redis.token instead." -}}
{{- end -}}
{{- $useOld := $values.usageRedis | default dict -}}
{{- if or (get $useOld "dsn") (get $useOld "prefix") -}}
  {{- fail "usageRedis was removed in chart 0.17.0. Set redis.usage instead." -}}
{{- end -}}
{{- $rSecOld := $values.redisSecret | default dict -}}
{{- if or (get $rSecOld "enabled") (get $rSecOld "name") (not (empty (get $rSecOld "annotations"))) -}}
  {{- fail "redisSecret was removed in chart 0.17.0. Set redis.existingSecret instead." -}}
{{- end -}}
{{- if not (empty (index $values "logfire-redis" | default dict)) -}}
  {{- fail "logfire-redis was removed in chart 0.17.0. Move its settings to redis.bundled." -}}
{{- end -}}

{{- if not (kindIs "invalid" $values.adminEmail) -}}
  {{- fail "adminEmail was removed in chart 0.17.0. New installs can omit it (defaults to system@logfire.internal); existing 0.16.x upgrades should set admin.email instead." -}}
{{- end -}}
{{- $adminCfg := $values.admin | default dict -}}
{{- $adminSecOld := $values.adminSecret | default dict -}}
{{- if or (get $adminSecOld "enabled") (get $adminSecOld "name") (not (empty (get $adminSecOld "annotations"))) -}}
  {{- fail "adminSecret was removed in chart 0.17.0. The chart no longer creates or passes bootstrap admin password/TOTP Secrets; remove adminSecret from your values." -}}
{{- end -}}
{{- $adminExistingOld := get $adminCfg "existingSecret" | default dict -}}
{{- if or (get $adminExistingOld "enabled") (get $adminExistingOld "name") (not (empty (get $adminExistingOld "annotations"))) -}}
  {{- fail "admin.existingSecret was removed in chart 0.17.0. The chart no longer creates or passes bootstrap admin password/TOTP Secrets (logfire-admin-password, logfire-admin-totp-secret, logfire-admin-totp-recovery-codes); remove admin.existingSecret from your values." -}}
{{- end -}}
{{- if not (empty ($values.adminApiKeys | default list)) -}}
  {{- fail "adminApiKeys was removed in chart 0.17.0. Set admin.apiKeys instead." -}}
{{- end -}}

{{- if not (kindIs "invalid" $values.allowOrganizationCreation) -}}
  {{- fail "allowOrganizationCreation was removed in chart 0.17.0. Set auth.allowOrganizationCreation instead." -}}
{{- end -}}
{{- if not (empty ($values.groupOrganizationMapping | default list)) -}}
  {{- fail "groupOrganizationMapping was removed in chart 0.17.0. Set auth.groupOrganizationMapping instead." -}}
{{- end -}}

{{- $gwLegacy := index $values "logfire-ai-gateway" | default dict -}}
{{- if not (kindIs "invalid" (index $gwLegacy "enabled")) -}}
  {{- fail "logfire-ai-gateway.enabled was removed in chart 0.17.0. Set aiGateway.enabled instead." -}}
{{- end -}}
{{- if not (kindIs "invalid" (index $gwLegacy "proxyTimeout")) -}}
  {{- fail "logfire-ai-gateway.proxyTimeout was removed in chart 0.17.0. Set aiGateway.proxyTimeout instead." -}}
{{- end -}}
{{- $gwOauthOld := $values.aiGatewayOauth | default dict -}}
{{- if or (get $gwOauthOld "resourceUrl") (get $gwOauthOld "issuer") -}}
  {{- fail "aiGatewayOauth was removed in chart 0.17.0. Set aiGateway.oauth instead." -}}
{{- end -}}
{{- $gwSecOld := $values.existingGatewaySecret | default dict -}}
{{- if or (get $gwSecOld "enabled") (get $gwSecOld "name") (not (empty (get $gwSecOld "annotations"))) -}}
  {{- fail "existingGatewaySecret was removed in chart 0.17.0. Set aiGateway.existingSecret instead." -}}
{{- end -}}
{{- $mcpLegacy := index $values "logfire-remote-mcp" | default dict -}}
{{- if not (kindIs "invalid" (index $mcpLegacy "enabled")) -}}
  {{- fail "logfire-remote-mcp.enabled was removed in chart 0.17.0. Set mcp.enabled instead." -}}
{{- end -}}

{{- if not (empty (get $values "otelResourceAttributes" | default dict)) -}}
  {{- fail "otelResourceAttributes was removed in chart 0.17.0. Set telemetry.resourceAttributes instead." -}}
{{- end -}}
{{- if not (kindIs "invalid" $values.otelTraceSampleRatio) -}}
  {{- fail "otelTraceSampleRatio was removed in chart 0.17.0. Set telemetry.traceSampleRatio instead." -}}
{{- end -}}
{{- $otelOld := $values.otel_collector | default dict -}}
{{- $otel016Image := dict "repository" "ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib" "tag" "0.163.1@sha256:1175b03003053962012f5a231f5567f66a3e8fdb960c7835c0e48f7aa1555806" "pullPolicy" "IfNotPresent" -}}
{{- $otelCurrImage := dig "collector" "image" dict ($values.telemetry | default dict) -}}
{{- range $k, $oldVal := $otelOld -}}
  {{- $isUntouched016Image := and (eq $k "image") (or (eq (toJson $oldVal) (toJson $otel016Image)) (eq (toJson $oldVal) (toJson $otelCurrImage))) -}}
  {{- if not $isUntouched016Image -}}
    {{- fail "otel_collector was removed in chart 0.17.0. Move its settings to telemetry.collector." -}}
  {{- end -}}
{{- end -}}

{{- if not (kindIs "invalid" $values.fusionfireForceConsoleLogging) -}}
  {{- fail "fusionfireForceConsoleLogging was removed in chart 0.17.0. Set fusionfire.forceConsoleLogging instead." -}}
{{- end -}}
{{- if not (empty ($values.fusionfireMaterializedViews | default dict)) -}}
  {{- fail "fusionfireMaterializedViews was removed in chart 0.17.0. Set fusionfire.materializedViews instead." -}}
{{- end -}}

{{- $smtp := $values.smtp | default dict -}}
{{- if not (kindIs "invalid" (index $smtp "use_tls")) -}}
  {{- fail "smtp.use_tls was removed in chart 0.17.0. Set smtp.useTls instead." -}}
{{- end -}}
{{- if not (kindIs "invalid" (index $smtp "validate_certs")) -}}
  {{- fail "smtp.validate_certs was removed in chart 0.17.0. Set smtp.validateCerts instead." -}}
{{- end -}}

{{- $oldExisting := $values.existingSecret | default dict -}}
{{- if or (get $oldExisting "enabled") (get $oldExisting "name") (not (empty (get $oldExisting "annotations"))) -}}
  {{- fail "existingSecret was removed in chart 0.17.0. Set secrets.existingSecret instead." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.keepAliveTimeout)) (ne ($values.keepAliveTimeout | toString) "") -}}
  {{- fail "keepAliveTimeout was removed in chart 0.17.0. Set haproxy.keepAliveTimeout instead." -}}
{{- end -}}
{{- $oldIntakeOauth := $values.intakeOauth | default dict -}}
{{- if get $oldIntakeOauth "resourceUrl" -}}
  {{- fail "intakeOauth was removed in chart 0.17.0. Set public.intakeOauthResourceUrl instead." -}}
{{- end -}}
{{- if not (empty ($values.hooksAnnotations | default dict)) -}}
  {{- fail "hooksAnnotations was removed in chart 0.17.0. Set migrations.annotations instead." -}}
{{- end -}}
{{- if not (empty (dig "annotations" dict ($values.hooks | default dict))) -}}
  {{- fail "hooks.annotations was removed in chart 0.17.0. Set migrations.annotations instead." -}}
{{- end -}}
{{- $devCfg := $values.dev | default dict -}}
{{- if get $devCfg "deployPostgres" -}}
  {{- fail "dev.deployPostgres was removed in chart 0.17.0. Set dev.postgres.enabled instead." -}}
{{- end -}}
{{- if get $devCfg "deployRustfs" -}}
  {{- fail "dev.deployRustfs was removed in chart 0.17.0. Set dev.rustfs.enabled instead." -}}
{{- end -}}
{{- if get $devCfg "deployMaildev" -}}
  {{- fail "dev.deployMaildev was removed in chart 0.17.0. Set dev.maildev.enabled instead." -}}
{{- end -}}
{{- if get $devCfg "deployCertManager" -}}
  {{- fail "dev.deployCertManager was removed in chart 0.17.0. Set dev.certManager.enabled instead." -}}
{{- end -}}
{{- if not (empty ($values.devPostgres | default dict)) -}}
  {{- fail "devPostgres was removed in chart 0.17.0. Move its settings to dev.postgres." -}}
{{- end -}}
{{- if not (empty ($values.rustfs | default dict)) -}}
  {{- fail "rustfs was removed in chart 0.17.0. Move its settings to dev.rustfs." -}}
{{- end -}}
{{- if not (empty ($values.maildev | default dict)) -}}
  {{- fail "maildev was removed in chart 0.17.0. Move its settings to dev.maildev." -}}
{{- end -}}
{{- $dexCfgRaw := dig "config" dict (index $values "logfire-dex" | default dict) -}}
{{- if and (hasKey $dexCfgRaw "enablePasswordDB") (not (kindIs "invalid" (index $dexCfgRaw "enablePasswordDB"))) -}}
  {{- fail "logfire-dex.config.enablePasswordDB was removed in chart 0.17.0. Set auth.passwordLogin instead." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.variablesApiKey)) (ne ($values.variablesApiKey | toString) "") -}}
  {{- fail "variablesApiKey was removed in chart 0.17.0. Set frontend.variablesApiKey instead." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" $values.frontendApplicationToken)) (ne ($values.frontendApplicationToken | toString) "") -}}
  {{- fail "frontendApplicationToken was removed in chart 0.17.0. Set frontend.applicationToken instead." -}}
{{- end -}}
{{- end -}}

{{/*
Fail with a clear message when required values are missing or inconsistent. The checks run in
order, so the first failing check names the error.
*/}}
{{- define "logfire.validateConfig" -}}
{{- $values := .Values -}}

{{- include "logfire.rejectRemovedLegacyKeys" . -}}

{{- with $values.sizingPreset -}}
  {{- $presets := $values.sizingPresets | default dict -}}
  {{- if not (hasKey $presets .) -}}
    {{- fail (printf "Unknown sizingPreset %q. Valid presets: %s" .
        ((keys $presets | sortAlpha) | join ", ")) -}}
  {{- end -}}
{{- end -}}

{{- if and (not (include "logfire.dev.rustfsEnabled" .)) (not (include "logfire.objectStoreUri" . | trim)) -}}
  {{- fail
      "objectStore.uri is required. Set objectStore.uri to your S3/Azure/GCS bucket URI (e.g., 's3://bucket-name' or 'az://container-name'). For local development, you can set dev.rustfs.enabled=true instead." -}}
{{- end -}}

{{- /* Kubernetes rejects a pod that lists the same volume name or mount path twice. The entries
reach FusionFire and the Python services (backend, worker), so a name or path any of them mounts
is reserved. The in-cluster TLS and trusted CA volumes are reserved only while enabled. */ -}}
{{- $reservedNames := list "tmp" "scratch-data" "ingest-data" "logfire-data" -}}
{{- $reservedMountPaths := list "/tmp" "/scratch" "/fusionfire/ingest-data" "/var/lib/logfire" -}}
{{- if include "logfire.inClusterTls.enabled" . | eq "true" -}}
  {{- $reservedNames = concat $reservedNames (list "logfire-incluster-tls"
      "logfire-incluster-ca-bundle") -}}
  {{- $reservedMountPaths = concat $reservedMountPaths (list "/etc/tls"
      "/etc/logfire/incluster-ca") -}}
{{- end -}}
{{- if include "logfire.trustedCa.enabled" (dict "ctx" . "serviceName" "logfire-worker") -}}
  {{- $reservedNames = concat $reservedNames (list "logfire-trusted-ca-sources"
      "logfire-trusted-ca") -}}
  {{- $reservedMountPaths = concat $reservedMountPaths (list "/etc/logfire/trusted-ca-sources"
      "/etc/logfire/trusted-ca") -}}
{{- end -}}
{{- $objectStore := $values.objectStore | default dict -}}
{{- range $index, $volume := get $objectStore "volumes" | default list -}}
  {{- if has (get $volume "name") $reservedNames -}}
    {{- fail
        (printf "objectStore.volumes[%d].name '%s' is reserved by the chart. Rename the volume, because chart-owned containers mount a volume with that name. Reserved names: %s."
        $index (get $volume "name") ($reservedNames | join ", ")) -}}
  {{- end -}}
{{- end -}}
{{- range $index, $mount := get $objectStore "volumeMounts" | default list -}}
  {{- if has (get $mount "mountPath") $reservedMountPaths -}}
    {{- fail
        (printf "objectStore.volumeMounts[%d].mountPath '%s' is reserved by the chart. Use another mount path, because chart-owned containers mount a writable volume at that path. Reserved paths: %s."
        $index (get $mount "mountPath") ($reservedMountPaths | join ", ")) -}}
  {{- end -}}
{{- end -}}

{{- $public := $values.public | default dict -}}
{{- $publicAliases := $public.aliases | default list -}}
{{- $publicHostname := $public.hostname | default "" -}}
{{- $ing := $values.ingress | default dict -}}
{{- $gw := $values.gateway | default dict -}}
{{- $routedByK8s := or (get $ing "enabled") (get $gw "enabled") -}}
{{- $bareDnsRegex := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" -}}
{{- $bareDnsOrPortRegex := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*(:[0-9]+)?$" -}}
{{- $wildcardOrDnsRegex := "^(\\*\\.)?[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" -}}
{{- $wildcardOrDnsOrPortRegex := "^(\\*\\.)?[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*(:[0-9]+)?$" -}}

{{- if and $publicAliases (not $publicHostname) -}}
  {{- fail "public.aliases requires public.hostname to be set as the canonical hostname." -}}
{{- end -}}

{{- if $publicHostname -}}
  {{- if not (kindIs "string" $public.hostname) -}}
    {{- fail (printf "public.hostname must be a string, got %v. Quote the hostname." $public.hostname) -}}
  {{- end -}}
  {{- $primaryRegex := ternary $bareDnsRegex $bareDnsOrPortRegex $routedByK8s -}}
  {{- if not (regexMatch $primaryRegex $public.hostname) -}}
    {{- fail
        (printf "public.hostname %q is not a valid canonical hostname. Set a bare lowercase hostname such as logfire.example.com, without a scheme, a wildcard or a path%s." $public.hostname (ternary ", and without a port when Ingress or Gateway is enabled" "" $routedByK8s)) -}}
  {{- end -}}
  {{- $aliasRegex := ternary $wildcardOrDnsRegex $wildcardOrDnsOrPortRegex $routedByK8s -}}
  {{- range $index, $alias := $publicAliases -}}
    {{- if not (kindIs "string" $alias) -}}
      {{- fail (printf "public.aliases[%d] must be a string, got %v. Quote the hostname." $index $alias) -}}
    {{- end -}}
    {{- if not (regexMatch $aliasRegex $alias) -}}
      {{- fail
          (printf "public.aliases[%d] %q is not a valid hostname. List a bare lowercase hostname such as alt.example.com, without a scheme or a path%s." $index $alias (ternary ", and without a port when Ingress or Gateway is enabled" "" $routedByK8s)) -}}
    {{- end -}}
    {{- if eq $alias $public.hostname -}}
      {{- fail (printf "public.aliases[%d] %q repeats public.hostname. List each hostname once." $index $alias) -}}
    {{- end -}}
    {{- if has $alias (slice $publicAliases 0 $index) -}}
      {{- fail (printf "public.aliases[%d] %q repeats an earlier entry. List each alias once." $index $alias) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- if not (dig "tls" false $public) -}}
  {{- if and (not (kindIs "invalid" (index $ing "tls"))) (get $ing "tls") -}}
    {{- fail "public.tls is false, so ingress.tls cannot be true. Set public.tls=true, or leave ingress.tls unset." -}}
  {{- end -}}
  {{- if and (not (kindIs "invalid" (index $gw "tls"))) (get $gw "tls") -}}
    {{- fail "public.tls is false, so gateway.tls cannot be true. Set public.tls=true, or leave gateway.tls unset." -}}
  {{- end -}}
{{- end -}}

{{- if not (include "logfire.effective_hostnames" . | fromJson).hosts -}}
  {{- fail
      "At least one hostname is required for Logfire. Set public.hostname so the chart can generate public URLs and CORS settings." -}}
{{- end -}}

{{- /* Strict host enforcement compares the request Host literally. A wildcard never matches, so every
UI request would get 421. */ -}}
{{- if $public.strictHost -}}
  {{- range (include "logfire.frontend_hostnames" . | fromJson).hosts -}}
    {{- if hasPrefix "*" . -}}
      {{- fail
          (printf "public.strictHost needs literal hostnames, but %q is a wildcard that never matches a request, so the UI would answer 421 on every host. List each hostname explicitly, or turn public.strictHost off." .) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- if and (get $gw "enabled") (get $gw "create") (not (get $gw "gatewayClassName")) -}}
  {{- fail
      "gateway.gatewayClassName is required when gateway.create is true. Specify the GatewayClass name (e.g., 'istio', 'cilium', 'nginx', 'envoy-gateway')." -}}
{{- end -}}
{{- if and (get $gw "enabled") (not (get $gw "create")) (not (get $gw "name")) -}}
  {{- fail
      "gateway.name is required when gateway.enabled is true and gateway.create is false. Provide the name of the existing Gateway resource to attach the HTTPRoute to." -}}
{{- end -}}
{{- if and (get $ing "enabled") (get $gw "enabled") -}}
  {{- fail
      "Both ingress.enabled and gateway.enabled are true. Enable only one of Ingress or Gateway API to avoid routing conflicts. Set ingress.enabled=false to use Gateway API, or gateway.enabled=false to use Ingress." -}}
{{- end -}}

{{- /* An HTTPRoute lists at most 16 hostnames. The Gateway that the chart creates has a listener per hostname,
and a Gateway is invalid when two listeners have one port and hostname. */ -}}
{{- if get $gw "enabled" -}}
  {{- $uiHosts := (include "logfire.effective_hostnames" . | fromJson).hosts -}}
  {{- if gt (len $uiHosts) 16 -}}
    {{- fail (printf "public.hostname/public.aliases lists %d hostnames, but an HTTPRoute lists at most 16." (len $uiHosts)) -}}
  {{- end -}}
{{- end -}}

{{- /* An ingest-only hostname is written into HAProxy ACLs, so it must be a lowercase RFC 1123 name. A
repeated hostname gives the Gateway two listeners with one hostname, and the Gateway is invalid. */ -}}
{{- $frontendHosts := (include "logfire.frontend_hostnames" . | fromJson).hosts -}}
{{- $intakeHosts := (include "logfire.intake_hostnames" . | fromJson).hosts -}}
{{- if and (get $gw "enabled") (gt (len $intakeHosts) 16) -}}
  {{- fail (printf "public.intake lists %d hostnames, but an HTTPRoute lists at most 16." (len $intakeHosts)) -}}
{{- end -}}
{{- range $index, $host := $intakeHosts -}}
  {{- if not (kindIs "string" $host) -}}
    {{- fail
        (printf "public.intake[%d] must be a string, got %v. Quote the hostname." $index $host) -}}
  {{- end -}}
  {{- if not (regexMatch $bareDnsRegex (toString $host)) -}}
    {{- fail
        (printf "public.intake[%d] %q is not a valid hostname. List a bare lowercase hostname, such as ingest.example.com, without a scheme, a port, a wildcard or a path." $index $host) -}}
  {{- end -}}
  {{- if has $host (slice $intakeHosts 0 $index) -}}
    {{- fail
        (printf "public.intake[%d] %q repeats an earlier entry. List each ingest-only hostname once." $index $host) -}}
  {{- end -}}
  {{- if has $host $frontendHosts -}}
    {{- fail
        (printf "public.intake[%d] %q is also a UI hostname. An ingest-only hostname serves no UI, so remove it from public.hostname/public.aliases, or from public.intake." $index $host) -}}
  {{- end -}}
{{- end -}}

{{- /* MailDev hostname overlap guard. */ -}}
{{- $maildevHost := lower (include "logfire.maildev_hostname" . | trim) -}}
{{- if and $intakeHosts (include "logfire.dev.maildevEnabled" .) $routedByK8s $maildevHost (or (has $maildevHost $frontendHosts) (has $maildevHost $intakeHosts)) -}}
  {{- fail (printf "MailDev hostname %q is also a UI or ingest-only hostname. Use a hostname of its own." $maildevHost) -}}
{{- end -}}

{{- $pg := $values.postgres | default dict -}}
{{- $pgDex := get $pg "dex" | default dict -}}
{{- $pgDexHost := get $pgDex "host" | default "" | toString | trim -}}
{{- $pgDexSslMode := get $pgDex "sslMode" | default "" | toString | trim -}}
{{- $pgDexSslCaFile := get $pgDex "sslCaFile" | default "" | toString | trim -}}
{{- $pgDexRawPw := hasKey $pgDex "password" | ternary (index $pgDex "password") nil -}}
{{- $pgDexHasPw := and (not (kindIs "invalid" $pgDexRawPw)) (or (and (kindIs "map" $pgDexRawPw) (not (empty $pgDexRawPw))) (and (not (kindIs "map" $pgDexRawPw)) (ne (toString $pgDexRawPw) ""))) -}}
{{- $pgDexNonDefaultOther := or
    (and (hasKey $pgDex "port") (not (kindIs "invalid" (index $pgDex "port"))) (ne (int (index $pgDex "port")) 5432))
    (and (hasKey $pgDex "database") (not (kindIs "invalid" (index $pgDex "database"))) (ne (toString (index $pgDex "database")) "dex") (ne (toString (index $pgDex "database")) ""))
    (and (hasKey $pgDex "user") (not (kindIs "invalid" (index $pgDex "user"))) (ne (toString (index $pgDex "user")) "postgres") (ne (toString (index $pgDex "user")) "")) -}}
{{- if and (not $pgDexHost) (or $pgDexHasPw $pgDexSslMode $pgDexSslCaFile $pgDexNonDefaultOther) -}}
  {{- fail "postgres.dex.host is required when setting other postgres.dex.* options (password, sslMode, sslCaFile, port, user, database)." -}}
{{- end -}}
{{- if and $pgDexSslMode (not (has $pgDexSslMode (list "disable" "require" "verify-ca" "verify-full"))) -}}
  {{- fail (printf "postgres.dex.sslMode must be one of disable, require, verify-ca, verify-full, got %q." $pgDexSslMode) -}}
{{- end -}}
{{- $pgSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "postgres") | fromJson -}}
{{- $dexStorage := dig "config" "storage" dict (index $values "logfire-dex" | default dict) -}}
{{- $dexStorageType := lower (toString (dig "type" "postgres" $dexStorage)) -}}
{{- if get $pgSecret "dexPassword" -}}
  {{- if not (get $pgSecret "enabled") -}}
    {{- fail "postgres.existingSecret.dexPassword requires postgres.existingSecret.name (or secrets.shareExistingSecret: true with dev.postgres.enabled: false)." -}}
  {{- end -}}
  {{- if ne $dexStorageType "postgres" -}}
    {{- fail (printf "postgres.existingSecret.dexPassword cannot be used with logfire-dex.config.storage.type=%q." $dexStorageType) -}}
  {{- end -}}
  {{- if and (not $pgDexHost) (include "logfire.dev.postgresEnabled" .) -}}
    {{- fail "postgres.existingSecret.dexPassword requires external PostgreSQL (set dev.postgres.enabled=false or postgres.dex.host)." -}}
  {{- end -}}
{{- end -}}
{{- if not (include "logfire.dev.postgresEnabled" .) -}}
  {{- if get $pgSecret "enabled" -}}
    {{- if not (get $pgSecret "name") -}}
      {{- fail
          "postgres.existingSecret.name is required when postgres.existingSecret.enabled is true. Provide the name of your Kubernetes Secret containing 'postgresDsn' and 'postgresFFDsn' keys." -}}
    {{- end -}}
  {{- else if not (get $pg "dsn") -}}
    {{- fail
        "postgres.dsn is required when not using dev.postgres.enabled or postgres.existingSecret. Provide a PostgreSQL DSN for the crud database." -}}
  {{- else if not (get $pg "ffDsn") -}}
    {{- fail
        "postgres.ffDsn is required when not using dev.postgres.enabled or postgres.existingSecret. Provide a PostgreSQL DSN for the ff database." -}}
  {{- end -}}
  {{- $dexStorage := dig "config" "storage" dict (index $values "logfire-dex" | default dict) -}}
  {{- if and (not $pgDexHost) (eq (dig "type" "" $dexStorage) "postgres")
      (not (dig "config" dict $dexStorage).host) -}}
    {{- fail
        "postgres.dex.host (or logfire-dex.config.storage.config.host) is required when using postgres storage type. Configure the Dex storage to point to your PostgreSQL instance." -}}
  {{- end -}}
{{- end -}}

{{- $ai := $values.ai | default dict -}}
{{- $openAi := get $ai "openAi" | default dict -}}
{{- $anthropic := get $ai "anthropic" | default dict -}}
{{- $google := get $ai "google" | default dict -}}
{{- $vertexAi := get $ai "vertexAi" | default dict -}}
{{- $azureOpenAi := get $ai "azureOpenAi" | default dict -}}
{{- $multiRegionLocation := get $vertexAi "multiRegionLocation" -}}
{{- if and $multiRegionLocation (not (has $multiRegionLocation (list "us" "eu"))) -}}
  {{- fail
      (printf "ai.vertexAi.multiRegionLocation must be exactly 'us' or 'eu', got '%s'. Do not use 'global' as a data-residency workaround."
      $multiRegionLocation) -}}
{{- end -}}
{{- range $name := list "ai.model" "ai.chatModel" "ai.sqlEditorModel" "ai.insightModel" "ai.reasoningModel" "ai.fastModel" "ai.thoroughModel" "ai.llmJudgeModel" "ai.linkifyModel" -}}
  {{- range $fallback := get $ai (trimPrefix "ai." $name) | default "" | splitList "," -}}
    {{- $fallback = trim $fallback -}}
    {{- if has $fallback (list "google-cloud:gemini-3.5-flash" "google-cloud:gemini-3.8-flash") -}}
      {{- if not $multiRegionLocation -}}
        {{- fail
            (printf "ai.vertexAi.multiRegionLocation is required when %s contains Google Cloud model '%s'. Set it to 'us' or 'eu'."
            $name $fallback) -}}
      {{- end -}}
    {{- else if and (hasPrefix "google-cloud:" $fallback) (not (get $vertexAi "region")) -}}
      {{- fail
          (printf "ai.vertexAi.region is required when %s contains regional Google Cloud model '%s'."
          $name $fallback) -}}
    {{- else if and (regexMatch "^openai(-chat|-responses)?:" $fallback)
        (not (get $openAi "apiKey")) -}}
      {{- fail
          (printf "ai.openAi.apiKey is required when %s uses OpenAI model '%s'. Provide your OpenAI API key."
          $name $fallback) -}}
    {{- else if and (hasPrefix "anthropic:" $fallback) (not (get $anthropic "apiKey")) -}}
      {{- fail
          (printf "ai.anthropic.apiKey is required when %s uses Anthropic model '%s'. Provide your Anthropic API key."
          $name $fallback) -}}
    {{- else if and (hasPrefix "google-gla:" $fallback) (not (get $google "apiKey")) -}}
      {{- fail
          (printf "ai.google.apiKey is required when %s uses Google Gemini model '%s'. Provide your Google API key."
          $name $fallback) -}}
    {{- else if hasPrefix "azure:" $fallback -}}
      {{- if not (get $azureOpenAi "endpoint") -}}
        {{- fail (printf "ai.azureOpenAi.endpoint is required when %s uses Azure OpenAI model '%s'."
            $name $fallback) -}}
      {{- end -}}
      {{- if not (get $azureOpenAi "apiKey") -}}
        {{- fail (printf "ai.azureOpenAi.apiKey is required when %s uses Azure OpenAI model '%s'."
            $name $fallback) -}}
      {{- end -}}
    {{- else if and (hasPrefix "google-vertex:" $fallback) (not (get $vertexAi "region")) -}}
      {{- fail (printf "ai.vertexAi.region is required when %s uses Google Vertex AI model '%s'."
          $name $fallback) -}}
    {{- else if hasPrefix "anthropic-vertex:" $fallback -}}
      {{- if not (or (get $vertexAi "anthropicRegion") (get $vertexAi "region")) -}}
        {{- fail (printf "ai.vertexAi.anthropicRegion or ai.vertexAi.region is required when %s uses Anthropic Vertex model '%s'."
            $name $fallback) -}}
      {{- end -}}
      {{- if not (get $vertexAi "anthropicProjectId") -}}
        {{- fail
            (printf "ai.vertexAi.anthropicProjectId is required when %s uses Anthropic Vertex model '%s'."
            $name $fallback) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- $slackApp := include "logfire.slackApp.enabled" . -}}
{{- $secretsCfg := $values.secrets | default dict -}}
{{- $appSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "app") | fromJson -}}
{{- if and (get $secretsCfg "shareExistingSecret") (or (not (get $appSecret "enabled")) (not (get $appSecret "name"))) -}}
  {{- fail "secrets.existingSecret.name must be set and enabled when secrets.shareExistingSecret is true. Provide the name of the Kubernetes Secret shared across Logfire subsystems (and do not set secrets.existingSecret.enabled=false)." -}}
{{- end -}}
{{- if and (get $appSecret "enabled") (not (get $appSecret "name")) -}}
  {{- $msg :=
      "secrets.existingSecret.name is required when secrets.existingSecret.enabled is true. Provide the name of your Kubernetes Secret containing logfire-dex-client-secret, logfire-encryption-key, logfire-meta-write-token, logfire-jwt-secret, logfire-unsubscribe-secret, and logfire-mcp-oauth-client-secret keys" -}}
  {{- if include "logfire.admin.breakGlassTokenEnabled" . -}}
    {{- $msg = printf "%s (plus logfire-meta-frontend-token while admin.breakGlassToken is true)." $msg -}}
  {{- else -}}
    {{- $msg = printf "%s." $msg -}}
  {{- end -}}
  {{- if $values.webPush.enabled -}}
    {{- $msg = printf "%s It must also hold a logfire-web-push-vapid-key key when webPush.enabled, unless webPush.privateKey sets valueFrom."
        $msg -}}
  {{- end -}}
  {{- if $slackApp -}}
    {{- $msg = printf
        "%s It must also hold logfire-slack-client-secret and logfire-slack-signing-secret keys when integrations.slack.clientId is set, unless those values set valueFrom."
        $msg -}}
  {{- end -}}
  {{- if (include "logfire.fleet.enabled" . | eq "true") -}}
    {{- $msg = printf
        "%s It must also hold a logfire-fleet-transport-token key of at least 32 characters when fleet.enabled."
        $msg -}}
  {{- end -}}
  {{- fail $msg -}}
{{- end -}}
{{- if (include "logfire.fleet.enabled" . | eq "true") -}}
  {{- $fleetUrl := include "logfire.fleet.opampUrl" . | trim -}}
  {{- if not (regexMatch "^wss?://[^/@#?]+/v1/opamp$" $fleetUrl) -}}
    {{- fail (printf "fleet.opampUrl must be a ws:// or wss:// URL whose path is /v1/opamp, got %q." $fleetUrl) -}}
  {{- end -}}
  {{- $fleetValues := $values.fleet | default dict -}}
  {{- $rawDrain := 30 -}}
  {{- if hasKey $fleetValues "drainSeconds" -}}
    {{- $rawDrain = index $fleetValues "drainSeconds" -}}
  {{- end -}}
  {{- if or (kindIs "invalid" $rawDrain) (kindIs "bool" $rawDrain) (kindIs "string" $rawDrain) (kindIs "map" $rawDrain) (kindIs "slice" $rawDrain) -}}
    {{- fail (printf "fleet.drainSeconds must be an integer between 5 and 600, got %v." $rawDrain) -}}
  {{- end -}}
  {{- $drainInt := int $rawDrain -}}
  {{- if or (ne (float64 $drainInt) (float64 $rawDrain)) (lt $drainInt 5) (gt $drainInt 600) -}}
    {{- fail (printf "fleet.drainSeconds must be an integer between 5 and 600, got %v." $rawDrain) -}}
  {{- end -}}
{{- end -}}
{{- $gatewaySecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "aiGateway") | fromJson -}}
{{- if and (include "logfire.aiGatewayEnabled" .) (get $gatewaySecret "enabled")
    (not (get $gatewaySecret "name")) -}}
  {{- fail
      "aiGateway.existingSecret.name is required when aiGateway.existingSecret.enabled is true. Provide the name of your Kubernetes Secret containing 'key' (gateway encryption key) and 'internalSecret' (gateway internal secret) keys." -}}
{{- end -}}
{{- $admin := $values.admin | default dict -}}
{{- $adminEmail := (get $admin "email" | default "" | toString | trim) -}}
{{- if and $adminEmail (not (regexMatch "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$" $adminEmail)) -}}
  {{- fail (printf "admin.email (%q) does not appear to be a valid email address." $adminEmail) -}}
{{- end -}}
{{- if and $values.webPush.enabled (not (trim (toString (get $values.webPush "subject" | default "")))) -}}
  {{- fail "webPush.subject is required when webPush.enabled is true. Set a contact URI such as 'mailto:ops@example.com' or 'https://example.com'." -}}
{{- end -}}
{{- range $index, $apiKey := get $admin "apiKeys" | default list -}}
  {{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9 ._-]*$" (toString (default "" $apiKey.name))) -}}
    {{- fail
        (printf "admin.apiKeys[%d].name is required and may contain only letters, digits, spaces, dots, underscores, and dashes."
        $index) -}}
  {{- end -}}
  {{- if or (not $apiKey.secretName) (not $apiKey.secretKey) -}}
    {{- fail
        (printf "admin.apiKeys[%d] needs secretName and secretKey. Provide the Kubernetes Secret and the key that hold the token."
        $index) -}}
  {{- end -}}
  {{- $badScopes := or (not (kindIs "slice" $apiKey.scopes)) (not $apiKey.scopes) -}}
  {{- range kindIs "slice" $apiKey.scopes | ternary $apiKey.scopes (list) -}}
    {{- if not (regexMatch "^[a-z_]+:[a-z_]+$" (toString .)) -}}
      {{- $badScopes = true -}}
    {{- end -}}
  {{- end -}}
  {{- if $badScopes -}}
    {{- fail
        (printf "admin.apiKeys[%d].scopes must list at least one scope, and each scope looks like instance:admin."
        $index) -}}
  {{- end -}}
{{- end -}}

{{- $redis := $values.redis | default dict -}}
{{- $redisSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "redis") | fromJson -}}
{{- if and (get $redisSecret "enabled") (not (get $redisSecret "name")) -}}
  {{- fail
      "redis.existingSecret.name is required when redis.existingSecret.enabled is true. Set it to a Secret that holds the sharedDsn, tailDsn, tokenDsn and usageDsn keys." -}}
{{- end -}}
{{- if and (not (get $redisSecret "enabled")) (not (include "logfire.redisBundledEnabled" .)) (not (get $redis "dsn")) -}}
  {{- fail
      "redis.dsn is required when redis.bundled.enabled is false and redis.existingSecret is not in use. Provide a Redis DSN for your external Redis instance, or set redis.existingSecret.name to a Secret that holds the Redis DSNs." -}}
{{- end -}}

{{- /* The platform does not send email as pydantic.dev from a self-hosted install, and the task
runner and the worker refuse to start without EMAIL_FROM_ADDRESS, so this stops the install
before any workload rolls out. With dev.maildev.enabled the workloads get a placeholder sender. */ -}}
{{- $smtp := $values.smtp | default dict -}}
{{- if and (get $smtp "host") (not (get $smtp "fromAddress")) (not (include "logfire.dev.maildevEnabled" .)) -}}
  {{- fail
      "smtp.fromAddress is required when smtp.host is set. Set it to the sender address of Logfire email, such as logfire@example.com, on a domain that your SMTP server may send for. Logfire does not send email as pydantic.dev from a self-hosted install." -}}
{{- end -}}
{{- $domain := get $smtp "fromAddress" | default "" | toString | splitList "@" | last | trim
    | trimSuffix "." | lower -}}
{{- if or (eq $domain "pydantic.dev") (hasSuffix ".pydantic.dev" $domain) -}}
  {{- fail
      "smtp.fromAddress must not be a pydantic.dev address. Set it to an address on a domain that your SMTP server may send for." -}}
{{- end -}}
{{- $smtpCaBundle := get $smtp "caBundle" | default dict -}}
{{- if and (dig "existingConfigMap" "name" "" $smtpCaBundle)
    (dig "existingSecret" "name" "" $smtpCaBundle) -}}
  {{- fail "smtp.caBundle: specify only one of existingConfigMap.name or existingSecret.name" -}}
{{- end -}}
{{- $vcVal := index $smtp "validateCerts" -}}
{{- if and (include "logfire.smtp.caBundle.source" .) (not (kindIs "invalid" $vcVal)) (eq (toString $vcVal)
    "false") -}}
  {{- fail
      "smtp.caBundle is set but smtp.validateCerts is false, so the bundle would never be used. Remove smtp.validateCerts to verify the SMTP server against the bundle." -}}
{{- end -}}
{{- $trustedCaBundle := $values.trustedCaBundle | default dict -}}
{{- if and (dig "existingConfigMap" "name" "" $trustedCaBundle)
    (dig "existingSecret" "name" "" $trustedCaBundle) -}}
  {{- fail "trustedCaBundle: specify only one of existingConfigMap.name or existingSecret.name" -}}
{{- end -}}

{{- if include "logfire.inClusterTls.enabled" . | eq "true" -}}
  {{- $mode := include "logfire.inClusterTls.certs.mode" . -}}
  {{- if not (has $mode (list "existingSecrets" "certManager")) -}}
    {{- fail
        (printf "inClusterTls.certs.mode must be one of 'existingSecrets' or 'certManager' (got %q)"
        $mode) -}}
  {{- end -}}
  {{- $caConfigMap := $values.inClusterTls.caBundle.existingConfigMap.name -}}
  {{- $caSecret := dig "existingSecret" "name" "" $values.inClusterTls.caBundle -}}
  {{- if and $caConfigMap $caSecret -}}
    {{- fail
        "inClusterTls.caBundle: specify only one of existingConfigMap.name or existingSecret.name" -}}
  {{- end -}}
  {{- if eq $mode "certManager" -}}
    {{- $issuerKind := include "logfire.inClusterTls.certs.certManager.issuerRef.kind" . -}}
    {{- if not (has $issuerKind (list "Issuer" "ClusterIssuer")) -}}
      {{- fail
          (printf "inClusterTls.certs.certManager.issuerRef.kind must be 'Issuer' or 'ClusterIssuer' (got %q)"
          $issuerKind) -}}
    {{- end -}}
    {{- /* The auto-Issuer can only be a namespaced Issuer. */ -}}
    {{- if and (not (include "logfire.inClusterTls.certs.certManager.issuerRef.name" .))
        (ne $issuerKind "Issuer") -}}
      {{- fail
          "inClusterTls.certs.mode=certManager with an empty issuerRef.name uses the chart-managed *namespaced* Issuer. Set issuerRef.kind=Issuer, or provide a non-empty issuerRef.name (Issuer/ClusterIssuer)." -}}
    {{- end -}}
    {{- if and (not $caConfigMap) (not $caSecret) (not (include
        "logfire.inClusterTls.certs.certManager.autoIssuer" . | eq "true")) -}}
      {{- fail
          "inClusterTls.enabled is true and certs.mode=certManager, but no CA bundle was provided. Set inClusterTls.caBundle.existingConfigMap.name (recommended) or inClusterTls.caBundle.existingSecret.name, or leave issuerRef.name empty to use the chart-managed CA." -}}
    {{- end -}}
    {{- if and (not (include "logfire.dev.certManagerEnabled" .))
        (not (.Capabilities.APIVersions.Has "cert-manager.io/v1")) -}}
      {{- fail
          "inClusterTls.certs.mode=certManager requires cert-manager CRDs (cert-manager.io/v1). Either install cert-manager separately, or set dev.certManager.enabled=true for Kind/dev." -}}
    {{- end -}}
  {{- else if and (not $caConfigMap) (not $caSecret) -}}
    {{- fail
        "inClusterTls.enabled is true and certs.mode=existingSecrets, but no CA bundle was provided. Set inClusterTls.caBundle.existingConfigMap.name (recommended) or inClusterTls.caBundle.existingSecret.name." -}}
  {{- end -}}
{{- end -}}

{{- range $serviceName := list "logfire-ff-compaction-worker" "logfire-ff-maintenance-worker"
    "logfire-ff-query-api" "logfire-ff-query-worker" -}}
  {{- $scratchVolume := include "logfire.effectiveServiceValues"
      (dict "Values" $values "serviceName" $serviceName) | fromJson | dig "scratchVolume" dict -}}
  {{- if and $scratchVolume (not (get $scratchVolume "storage")) -}}
    {{- fail
        (printf "%s.scratchVolume.storage is required when scratchVolume is configured. Omit %s.scratchVolume to use emptyDir scratch storage, or set scratchVolume.storage for an ephemeral PVC."
        $serviceName $serviceName) -}}
  {{- end -}}
{{- end -}}

{{- /* Removed values would otherwise be ignored without an error, so each guard names the move.
A check reads a value, not a key, when the 0.14.0 defaults carry the key, because
`--reuse-values` keeps those defaults. Ignoring the v1 byte cache block would turn zone routing
off, ignoring `dev.deployMinio` would drop the in-cluster object store, and ignoring
`serviceAccountName` would move the pods to another ServiceAccount and drop the cloud identity
bound to it. The 0.14.0 `serviceAccountName` default is `default`, so only another value
fails. */ -}}
{{- if dig "deployMinio" false ($values.dev | default dict) -}}
  {{- fail
      "dev.deployMinio was removed in chart 0.15.0. Set dev.rustfs.enabled=true and move minio.auth and minio.persistence to dev.rustfs.auth and dev.rustfs.persistence. Existing MinIO data does not carry over, and the object store Service is logfire-rustfs." -}}
{{- end -}}
{{- if and $values.serviceAccountName (ne (toString $values.serviceAccountName) "default") -}}
  {{- fail "serviceAccountName was removed in chart 0.15.0. Set serviceAccount.name instead." -}}
{{- end -}}
{{- if hasKey $values "logfire-ff-cache-byte" -}}
  {{- fail
      "logfire-ff-cache-byte is no longer a values block. Move its settings to logfire-ff-bcache: replica, resource, autoscaling and PDB settings keep their names, scratchVolume and cacheDiskCapacity become logfire-ff-bcache.disk.storage, and clientSideRouting.zoneAware becomes logfire-ff-bcache.topology.zoneAware." -}}
{{- end -}}

{{- /* The chart cannot generate the Slack App credentials. */ -}}
{{- if and $slackApp (not (get $appSecret "enabled"))
    (or (not $values.integrations.slack.clientSecret) (not
    $values.integrations.slack.signingSecret)) -}}
  {{- fail
      "integrations.slack.clientSecret and integrations.slack.signingSecret are required with integrations.slack.clientId, unless secrets.existingSecret holds logfire-slack-client-secret and logfire-slack-signing-secret." -}}
{{- end -}}

{{- /* logfire-worker fails startup if visualTestsGithub is partial or lacks the base GitHub App triplet. */ -}}
{{- $integrations := $values.integrations | default dict -}}
{{- $vtGh := get $integrations "visualTestsGithub" | default dict -}}
{{- if or (get $vtGh "appId") (get $vtGh "appSlug") (get $vtGh "privateKey") -}}
  {{- if not (and (get $vtGh "appId") (get $vtGh "appSlug") (get $vtGh "privateKey")) -}}
    {{- fail "integrations.visualTestsGithub requires appId, appSlug, and privateKey to be set together." -}}
  {{- end -}}
  {{- $gh := get $integrations "github" | default dict -}}
  {{- if not (and (get $gh "appId") (get $gh "appSlug") (get $gh "privateKey")) -}}
    {{- fail "integrations.visualTestsGithub requires integrations.github.appId, integrations.github.appSlug, and integrations.github.privateKey to be configured." -}}
  {{- end -}}
{{- end -}}

{{- /* nginx rejects other worker counts only when the frontend pod starts. */ -}}
{{- $workers := dig "nginx" "workerProcesses" "1" (index $values "logfire-frontend-service"
    | default dict) | toString -}}
{{- if not (regexMatch "^(auto|[1-9][0-9]*)$" $workers) -}}
  {{- fail
      (printf "logfire-frontend-service.nginx.workerProcesses must be auto or a positive integer, got %q."
      $workers) -}}
{{- end -}}

{{- /* The chart serves this token to browsers. Only a public token is safe. */ -}}
{{- $token := dig "applicationToken" "" ($values.frontend | default dict) -}}
{{- if and $token (not (regexMatch "^pylf_v1_[a-z]+_pub[a-zA-Z0-9]+$" $token)) -}}
  {{- fail
      (printf "frontend.applicationToken must match pylf_v1_<region>_pub<random>, got %q. The chart serves this token to browsers, so a private token would expose more than telemetry writes."
      $token) -}}
{{- end -}}

{{- /* The OTLP/gRPC listener on logfire-service must not collide with the in-cluster HTTPS port. */ -}}
{{- if and (include "logfire.grpcIngest.enabled" . | eq "true") (include "logfire.inClusterTls.enabled" . | eq "true") -}}
  {{- if eq (int $values.inClusterTls.httpsPort) (int (include "logfire.grpcIngest.haproxyPort" .)) -}}
    {{- fail (printf "inClusterTls.httpsPort must not be %s when grpcIngest.enabled is true: that port is reserved for the OTLP/gRPC listener on logfire-service." (include "logfire.grpcIngest.haproxyPort" .)) -}}
  {{- end -}}
{{- end -}}

{{- /* logfire-dex renders its config as a ConfigMap and expands storage/connector credentials via
       Dex's built-in `$VAR` expansion, so disabling DEX_EXPAND_ENV breaks extracted secrets or
       would leave `$...` literal credentials exposed in the ConfigMap. */ -}}
{{- $dexResolved := include "logfire.dex.configAndSecrets" . | fromJson -}}
{{- if and (get $dexResolved "expandEnvDisabled") (get $dexResolved "hasExpandEnvSensitive") -}}
  {{- fail "logfire-dex.env sets DEX_EXPAND_ENV to false, which is incompatible with chart-managed Dex ConfigMap secret expansion. Remove DEX_EXPAND_ENV=false and pass credentials (including values containing literal `$`) via logfire-dex.env (with valueFrom) and `$VAR` references in logfire-dex.config; Dex expands `$VAR` in a single pass and preserves `$` inside env values." -}}
{{- end -}}
{{- end -}}
