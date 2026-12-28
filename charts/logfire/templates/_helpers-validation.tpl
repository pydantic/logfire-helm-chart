{{- /* Fail unless .val is an integer within [.min, .max]. */ -}}
{{- define "logfire.validateIntRange" -}}
{{- $raw := .val -}}
{{- if or (kindIs "invalid" $raw) (kindIs "bool" $raw) (kindIs "string" $raw) (kindIs "map" $raw) (kindIs "slice" $raw) -}}
  {{- fail (printf "%s must be an integer between %d and %d, got %v." .path .min .max $raw) -}}
{{- end -}}
{{- $n := int $raw -}}
{{- if or (ne (float64 $n) (float64 $raw)) (lt $n .min) (gt $n .max) -}}
  {{- fail (printf "%s must be an integer between %d and %d, got %v." .path .min .max $raw) -}}
{{- end -}}
{{- end -}}

{{- /* Fail unless .val is a valid HTTP header name (no spaces, newlines, or control chars). */ -}}
{{- define "logfire.validateHttpHeader" -}}
{{- $hdr := toString .val -}}
{{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9-]*$" $hdr) -}}
  {{- fail (printf "%s must be a valid HTTP header name, got %q." .path $hdr) -}}
{{- end -}}
{{- end -}}

{{- /* Fail unless .val is nil, empty, or a supported Kubernetes Service spec.trafficDistribution value. */ -}}
{{- define "logfire.validateTrafficDistribution" -}}
{{- $raw := .val -}}
{{- if not (kindIs "invalid" $raw) -}}
  {{- if not (kindIs "string" $raw) -}}
    {{- fail (printf "%s must be a string (PreferSameZone, PreferSameNode, PreferClose, or \"\"), got %v." .path $raw) -}}
  {{- end -}}
  {{- if and $raw (not (has $raw (list "PreferSameZone" "PreferSameNode" "PreferClose"))) -}}
    {{- fail (printf "%s must be one of PreferSameZone, PreferSameNode, PreferClose, or \"\", got %q." .path $raw) -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Fail with a clear message when required values are missing or inconsistent. The checks run in
order, so the first failing check names the error.
*/}}
{{- define "logfire.validateConfig" -}}
{{- $values := .Values -}}

{{- with $values.sizingPreset -}}
  {{- $presets := $values.sizingPresets | default dict -}}
  {{- if not (hasKey $presets .) -}}
    {{- fail (printf "Unknown sizingPreset %q. Valid presets: %s" .
        ((keys $presets | sortAlpha) | join ", ")) -}}
  {{- end -}}
{{- end -}}

{{- if and (not $values.dev.deployRustfs) (not (include "logfire.objectStoreUri" . | trim)) -}}
  {{- fail
      "objectStore.uri is required. Set objectStore.uri to your S3/Azure/GCS bucket URI (e.g., 's3://bucket-name' or 'az://container-name'). For local development, you can set dev.deployRustfs=true instead." -}}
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
{{- if include "logfire.postgres.caBundle.enabled" . -}}
  {{- $reservedNames = concat $reservedNames (list "logfire-postgres-ca") -}}
  {{- $reservedMountPaths = concat $reservedMountPaths (list "/etc/logfire/postgres-ca") -}}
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
{{- $routedByK8s := or $values.ingress.enabled $values.gateway.enabled -}}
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
  {{- if not (empty $values.gateway.hostnames) -}}
    {{- fail "Set hostnames under public.hostname/public.aliases or gateway.hostnames, not both." -}}
  {{- end -}}
  {{- $ingressHosts := $values.ingress.hostnames | default list -}}
  {{- if and (not (empty $ingressHosts)) (not (and (eq (len $ingressHosts) 1) (eq (toString (first $ingressHosts)) "logfire.example.com"))) -}}
    {{- fail "Set hostnames under public.hostname/public.aliases or ingress.hostnames, not both." -}}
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

{{- if and (not (kindIs "invalid" $public.tls)) (not $public.tls) -}}
  {{- if and $values.ingress.enabled (not (kindIs "invalid" $values.ingress.tls)) $values.ingress.tls -}}
    {{- fail "public.tls is false, so ingress.tls cannot be true. Set public.tls=true, or leave ingress.tls unset." -}}
  {{- end -}}
  {{- if and $values.gateway.enabled (not (kindIs "invalid" $values.gateway.tls)) $values.gateway.tls -}}
    {{- fail "public.tls is false, so gateway.tls cannot be true. Set public.tls=true, or leave gateway.tls unset." -}}
  {{- end -}}
{{- end -}}

{{- if not (include "logfire.effective_hostnames" . | fromJson).hosts -}}
  {{- fail
      "At least one hostname is required for Logfire. Set public.hostname (or legacy gateway.hostnames / ingress.hostnames) so the chart can generate public URLs and CORS settings." -}}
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

{{- if and $values.gateway.enabled $values.gateway.create (not $values.gateway.gatewayClassName) -}}
  {{- fail
      "gateway.gatewayClassName is required when gateway.create is true. Specify the GatewayClass name (e.g., 'istio', 'cilium', 'nginx', 'envoy-gateway')." -}}
{{- end -}}
{{- if and $values.gateway.enabled (not $values.gateway.create) (not $values.gateway.name) -}}
  {{- fail
      "gateway.name is required when gateway.enabled is true and gateway.create is false. Provide the name of the existing Gateway resource to attach the HTTPRoute to." -}}
{{- end -}}
{{- if and $values.ingress.enabled $values.gateway.enabled -}}
  {{- fail
      "Both ingress.enabled and gateway.enabled are true. Enable only one of Ingress or Gateway API to avoid routing conflicts. Set ingress.enabled=false to use Gateway API, or gateway.enabled=false to use Ingress." -}}
{{- end -}}

{{- /* An HTTPRoute lists at most 16 hostnames. The Gateway that the chart creates has a listener per hostname,
and a Gateway is invalid when two listeners have one port and hostname. */ -}}
{{- if $values.gateway.enabled -}}
  {{- $uiHosts := (include "logfire.effective_hostnames" . | fromJson).hosts -}}
  {{- $uiList := ternary "public.hostname/public.aliases" (ternary "gateway.hostnames" "ingress.hostnames" (not (empty $values.gateway.hostnames))) (not (empty $publicHostname)) -}}
  {{- if gt (len $uiHosts) 16 -}}
    {{- fail (printf "%s lists %d hostnames, but an HTTPRoute lists at most 16." $uiList (len $uiHosts)) -}}
  {{- end -}}
  {{- range $index, $host := $uiHosts -}}
    {{- if and $values.gateway.create (has $host (slice $uiHosts 0 $index)) -}}
      {{- fail (printf "%s[%d] %q repeats an earlier entry. The Gateway that the chart creates has one listener per hostname, so list each hostname once." $uiList $index $host) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* An ingest-only hostname is written into HAProxy ACLs, so it must be a lowercase RFC 1123 name. A
repeated hostname gives the Gateway two listeners with one hostname, and the Gateway is invalid. The frontend
hostnames are the URL hostnames and the hostnames that an enabled Ingress renders. */ -}}
{{- $frontendHosts := (include "logfire.frontend_hostnames" . | fromJson).hosts -}}
{{- $intakeHosts := (include "logfire.intake_hostnames" . | fromJson).hosts -}}
{{- if and $values.gateway.enabled (gt (len $intakeHosts) 16) -}}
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
        (printf "public.intake[%d] %q is also a UI hostname. An ingest-only hostname serves no UI, so remove it from public.hostname/public.aliases (or gateway.hostnames/ingress.hostnames), or from public.intake." $index $host) -}}
  {{- end -}}
{{- end -}}

{{- /* MailDev hostname conflicts and overlap guard. */ -}}
{{- $maildevCfg := $values.maildev | default dict -}}
{{- if $maildevCfg.hostname -}}
  {{- if and $values.ingress.enabled $values.ingress.maildevHostname (ne $maildevCfg.hostname $values.ingress.maildevHostname) -}}
    {{- fail "Set the MailDev hostname under maildev.hostname or ingress.maildevHostname, not both." -}}
  {{- end -}}
  {{- if and $values.gateway.enabled $values.gateway.maildevHostname (ne $maildevCfg.hostname $values.gateway.maildevHostname) -}}
    {{- fail "Set the MailDev hostname under maildev.hostname or gateway.maildevHostname, not both." -}}
  {{- end -}}
{{- end -}}
{{- $maildevHost := lower (include "logfire.maildev_hostname" . | trim) -}}
{{- if and $intakeHosts $values.dev.deployMaildev $routedByK8s $maildevHost (or (has $maildevHost $frontendHosts) (has $maildevHost $intakeHosts)) -}}
  {{- fail (printf "MailDev hostname %q is also a UI or ingest-only hostname. Use a hostname of its own." $maildevHost) -}}
{{- end -}}

{{- include "logfire.validateValuesConsolidation" . -}}

{{- if not $values.dev.deployPostgres -}}
  {{- $pgSecret := include "logfire.postgres.existingSecret" . | fromJson -}}
  {{- $pgDsn := include "logfire.postgres.dsn" . -}}
  {{- $pgFFDsn := include "logfire.postgres.ffDsn" . -}}
  {{- if get $pgSecret "enabled" -}}
    {{- if not (get $pgSecret "name") -}}
      {{- $keyName := ternary "postgres.existingSecret.name" "postgresSecret.name" (dig "existingSecret" "enabled" false ($values.postgres | default dict)) -}}
      {{- fail
          (printf "%s is required when %s is true. Provide the name of your Kubernetes Secret containing 'postgresDsn' and 'postgresFFDsn' keys." $keyName (replace ".name" ".enabled" $keyName)) -}}
    {{- end -}}
  {{- else if not $pgDsn -}}
    {{- fail
        "postgres.dsn / postgresDsn is required when not using dev.deployPostgres or postgres.existingSecret. Provide a PostgreSQL DSN for the crud database." -}}
  {{- else if not $pgFFDsn -}}
    {{- fail
        "postgres.ffDsn / postgresFFDsn is required when not using dev.deployPostgres or postgres.existingSecret. Provide a PostgreSQL DSN for the ff database." -}}
  {{- end -}}
  {{- $dexStorage := dig "config" "storage" dict (index $values "logfire-dex" | default dict) -}}
  {{- if and (eq (dig "type" "" $dexStorage) "postgres")
      (not (dig "config" dict $dexStorage).host) -}}
    {{- fail
        "logfire-dex.config.storage.config.host is required when using postgres storage type. Configure the Dex storage to point to your PostgreSQL instance." -}}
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
{{- if and $values.existingSecret.enabled (not $values.existingSecret.name) -}}
  {{- $msg :=
      "existingSecret.name is required when existingSecret.enabled is true. Provide the name of your Kubernetes Secret containing logfire-dex-client-secret, logfire-encryption-key, logfire-meta-write-token, logfire-meta-frontend-token, logfire-jwt-secret and logfire-unsubscribe-secret keys." -}}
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
{{- $gatewaySecret := include "logfire.aiGateway.existingSecret" . | fromJson -}}
{{- if and (include "logfire.aiGateway.enabled" .) (get $gatewaySecret "enabled")
    (not (get $gatewaySecret "name")) -}}
  {{- $gwKeyName := ternary "aiGateway.existingSecret.name" "existingGatewaySecret.name" (dig "existingSecret" "enabled" false ($values.aiGateway | default dict)) -}}
  {{- fail
      (printf "%s is required when %s is true. Provide the name of your Kubernetes Secret containing 'key' (gateway encryption key) and 'internalSecret' (gateway internal secret) keys." $gwKeyName (replace ".name" ".enabled" $gwKeyName)) -}}
{{- end -}}
{{- $adminSecret := include "logfire.admin.existingSecret" . | fromJson -}}
{{- if and (get $adminSecret "enabled") (not (get $adminSecret "name")) -}}
  {{- $adminKeyName := ternary "admin.existingSecret.name" "adminSecret.name" (dig "existingSecret" "enabled" false ($values.admin | default dict)) -}}
  {{- fail
      (printf "%s is required when %s is true. Provide the name of your Kubernetes Secret containing logfire-admin-password, logfire-admin-totp-secret, and logfire-admin-totp-recovery-codes keys." $adminKeyName (replace ".name" ".enabled" $adminKeyName)) -}}
{{- end -}}

{{- $adminEmail := include "logfire.admin.email" . -}}
{{- if not $adminEmail -}}
  {{- fail "admin.email / adminEmail is required. Provide an email address for the initial admin user." -}}
{{- end -}}
{{- if not (regexMatch "^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}$" $adminEmail) -}}
  {{- fail (printf "admin.email / adminEmail '%s' does not appear to be a valid email address."
      $adminEmail) -}}
{{- end -}}
{{- $adminApiKeysRes := include "logfire.admin.apiKeys" . | fromJson -}}
{{- $adminApiKeysPath := get $adminApiKeysRes "key" -}}
{{- range $index, $apiKey := get $adminApiKeysRes "items" -}}
  {{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9 ._-]*$" (toString (default "" $apiKey.name))) -}}
    {{- fail
        (printf "%s[%d].name is required and may contain only letters, digits, spaces, dots, underscores, and dashes."
        $adminApiKeysPath $index) -}}
  {{- end -}}
  {{- if or (not $apiKey.secretName) (not $apiKey.secretKey) -}}
    {{- fail
        (printf "%s[%d] needs secretName and secretKey. Provide the Kubernetes Secret and the key that hold the token."
        $adminApiKeysPath $index) -}}
  {{- end -}}
  {{- $badScopes := or (not (kindIs "slice" $apiKey.scopes)) (not $apiKey.scopes) -}}
  {{- range kindIs "slice" $apiKey.scopes | ternary $apiKey.scopes (list) -}}
    {{- if not (regexMatch "^[a-z_]+:[a-z_]+$" (toString .)) -}}
      {{- $badScopes = true -}}
    {{- end -}}
  {{- end -}}
  {{- if $badScopes -}}
    {{- fail
        (printf "%s[%d].scopes must list at least one scope, and each scope looks like instance:admin."
        $adminApiKeysPath $index) -}}
  {{- end -}}
{{- end -}}

{{- $redisSecret := include "logfire.redis.existingSecret" . | fromJson -}}
{{- if and (get $redisSecret "enabled") (not (get $redisSecret "name")) -}}
  {{- $rKeyName := ternary "redis.existingSecret.name" "redisSecret.name" (dig "existingSecret" "enabled" false ($values.redis | default dict)) -}}
  {{- fail
      (printf "%s is required when %s is true. Set it to a Secret that holds the sharedDsn, tailDsn, tokenDsn and usageDsn keys." $rKeyName (replace ".name" ".enabled" $rKeyName)) -}}
{{- end -}}
{{- $redisDsn := include "logfire.redis.dsn" . -}}
{{- if and (not (get $redisSecret "enabled")) (not (include "logfire.redis.bundledEnabled" .)) (not $redisDsn) -}}
  {{- fail
      "redis.dsn / redisDsn is required when redis.bundled.enabled is false and redis.existingSecret is not in use. Provide a Redis DSN for your external Redis instance, or set redis.existingSecret.name to a Secret that holds the Redis DSNs." -}}
{{- end -}}

{{- /* The platform does not send email as pydantic.dev from a self-hosted install, and the task
runner and the worker refuse to start without EMAIL_FROM_ADDRESS, so this stops the install
before any workload rolls out. With dev.deployMaildev the workloads get a placeholder sender. */ -}}
{{- $smtp := $values.smtp | default dict -}}
{{- if and (get $smtp "host") (not (get $smtp "fromAddress")) (not $values.dev.deployMaildev) -}}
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
{{- $vcRes := include "logfire.smtp.validateCerts" . | fromJson -}}
{{- $vcVal := index $vcRes "value" -}}
{{- $vcKey := get $vcRes "key" -}}
{{- if and (include "logfire.smtp.caBundle.source" .) (not (kindIs "invalid" $vcVal)) (eq (toString $vcVal)
    "false") -}}
  {{- fail
      (printf "smtp.caBundle is set but %s is false, so the bundle would never be used. Remove %s to verify the SMTP server against the bundle." $vcKey $vcKey) -}}
{{- end -}}
{{- $trustedCaBundle := $values.trustedCaBundle | default dict -}}
{{- if and (dig "existingConfigMap" "name" "" $trustedCaBundle)
    (dig "existingSecret" "name" "" $trustedCaBundle) -}}
  {{- fail "trustedCaBundle: specify only one of existingConfigMap.name or existingSecret.name" -}}
{{- end -}}
{{- $postgresCaBundle := ($values.postgres | default dict).caBundle | default dict -}}
{{- $pgCaCm := dig "existingConfigMap" "name" "" $postgresCaBundle | default "" | toString | trim -}}
{{- $pgCaSec := dig "existingSecret" "name" "" $postgresCaBundle | default "" | toString | trim -}}
{{- $pgCaPem := dig "pem" "" $postgresCaBundle | default "" | toString | replace "\r\n" "\n" | trim -}}
{{- $pgCaSources := 0 -}}
{{- if $pgCaCm }}{{- $pgCaSources = add $pgCaSources 1 }}{{- end -}}
{{- if $pgCaSec }}{{- $pgCaSources = add $pgCaSources 1 }}{{- end -}}
{{- if $pgCaPem }}{{- $pgCaSources = add $pgCaSources 1 }}{{- end -}}
{{- if gt $pgCaSources 1 -}}
  {{- fail "postgres.caBundle: specify only one of existingConfigMap.name, existingSecret.name, or pem" -}}
{{- end -}}
{{- if and $pgCaPem (not (contains "-----BEGIN CERTIFICATE-----" $pgCaPem)) -}}
  {{- fail "postgres.caBundle.pem must contain a PEM-encoded certificate (missing '-----BEGIN CERTIFICATE-----')." -}}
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
    {{- if and (not (dig "deployCertManager" false $values.dev))
        (not (.Capabilities.APIVersions.Has "cert-manager.io/v1")) -}}
      {{- fail
          "inClusterTls.certs.mode=certManager requires cert-manager CRDs (cert-manager.io/v1). Either install cert-manager separately, or set dev.deployCertManager=true for Kind/dev." -}}
    {{- end -}}
  {{- else if and (not $caConfigMap) (not $caSecret) -}}
    {{- fail
        "inClusterTls.enabled is true and certs.mode=existingSecrets, but no CA bundle was provided. Set inClusterTls.caBundle.existingConfigMap.name (recommended) or inClusterTls.caBundle.existingSecret.name." -}}
  {{- end -}}
{{- end -}}

{{- range $serviceName := list "logfire-ff-compaction-worker" "logfire-ff-maintenance-worker"
    "logfire-ff-query-api" "logfire-ff-query-worker" "logfire-ff-crud-api" -}}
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
{{- if $values.dev.deployMinio -}}
  {{- fail
      "dev.deployMinio was removed in chart 0.15.0. Set dev.deployRustfs=true and move minio.auth and minio.persistence to rustfs.auth and rustfs.persistence. Existing MinIO data does not carry over, and the object store Service is logfire-rustfs." -}}
{{- end -}}
{{- if and $values.serviceAccountName (ne (toString $values.serviceAccountName) "default") -}}
  {{- fail "serviceAccountName was removed in chart 0.15.0. Set serviceAccount.name instead." -}}
{{- end -}}
{{- if hasKey $values "logfire-ff-cache-byte" -}}
  {{- fail
      "logfire-ff-cache-byte is no longer a values block. Move its settings to logfire-ff-bcache: replica, resource, autoscaling and PDB settings keep their names, scratchVolume and cacheDiskCapacity become logfire-ff-bcache.disk.storage, and clientSideRouting.zoneAware becomes logfire-ff-bcache.topology.zoneAware." -}}
{{- end -}}

{{- /* The chart cannot generate the Slack App credentials. */ -}}
{{- if and $slackApp (not $values.existingSecret.enabled)
    (or (not $values.integrations.slack.clientSecret) (not
    $values.integrations.slack.signingSecret)) -}}
  {{- fail
      "integrations.slack.clientSecret and integrations.slack.signingSecret are required with integrations.slack.clientId, unless existingSecret holds logfire-slack-client-secret and logfire-slack-signing-secret." -}}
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
{{- $token := $values.frontendApplicationToken | default "" -}}
{{- if and $token (not (regexMatch "^pylf_v1_[a-z]+_pub[a-zA-Z0-9]+$" $token)) -}}
  {{- fail
      (printf "frontendApplicationToken must match pylf_v1_<region>_pub<random>, got %q. The chart serves this token to browsers, so a private token would expose more than telemetry writes."
      $token) -}}
{{- end -}}

{{- /* The OTLP/gRPC listener on logfire-service must not collide with the in-cluster HTTPS port. */ -}}
{{- if and (include "logfire.grpcIngest.enabled" . | eq "true") (include "logfire.inClusterTls.enabled" . | eq "true") -}}
  {{- if eq (int $values.inClusterTls.httpsPort) (int (include "logfire.grpcIngest.haproxyPort" .)) -}}
    {{- fail (printf "inClusterTls.httpsPort must not be %s when grpcIngest.enabled is true: that port is reserved for the OTLP/gRPC listener on logfire-service." (include "logfire.grpcIngest.haproxyPort" .)) -}}
  {{- end -}}
{{- end -}}

{{- /* Opt-in 3-port HAProxy listener isolation validation (ports, modes, headers, digests). */ -}}
{{- if include "logfire.haproxy.listeners.enabled" . | eq "true" -}}
  {{- $hListeners := dig "listeners" (dict) ($values.haproxy | default dict) -}}
  {{- $verifiedHdr := "X-Logfire-Verified-Client-Ip" -}}
  {{- range $idx, $hdr := get $hListeners "stripHeaders" | default list -}}
    {{- include "logfire.validateHttpHeader" (dict "path" (printf "haproxy.listeners.stripHeaders[%d]" $idx) "val" $hdr) -}}
  {{- end -}}
  {{- $edgeTok := dig "public" "edgeToken" (dict) $hListeners -}}
  {{- $edgeTokHdr := get $edgeTok "headerName" | default "" | toString -}}
  {{- if $edgeTokHdr -}}
    {{- include "logfire.validateHttpHeader" (dict "path" "haproxy.listeners.public.edgeToken.headerName" "val" $edgeTokHdr) -}}
    {{- if eq (lower $edgeTokHdr) (lower $verifiedHdr) -}}
      {{- fail (printf "haproxy.listeners.public.edgeToken.headerName %q must not equal %q." $edgeTokHdr $verifiedHdr) -}}
    {{- end -}}
  {{- end -}}
  {{- $reservedPorts := list 8080 8181 -}}
  {{- if include "logfire.inClusterTls.enabled" . | eq "true" -}}
    {{- $reservedPorts = append $reservedPorts (int $values.inClusterTls.httpsPort) -}}
  {{- end -}}
  {{- if include "logfire.grpcIngest.enabled" . | eq "true" -}}
    {{- $reservedPorts = append $reservedPorts (int (include "logfire.grpcIngest.haproxyPort" .)) -}}
  {{- end -}}
  {{- $pubEnabled := include "logfire.haproxy.listeners.publicEnabled" . | eq "true" -}}
  {{- $privEnabled := include "logfire.haproxy.listeners.privateEnabled" . | eq "true" -}}
  {{- $pubPort := 0 -}}
  {{- if $pubEnabled -}}
    {{- $pubCfg := get $hListeners "public" | default dict -}}
    {{- $rawPubPort := 8081 -}}
    {{- if hasKey $pubCfg "port" -}}
      {{- $rawPubPort = index $pubCfg "port" -}}
    {{- end -}}
    {{- include "logfire.validateIntRange" (dict "path" "haproxy.listeners.public.port" "val" $rawPubPort "min" 1 "max" 65535) -}}
    {{- $pubPort = int $rawPubPort -}}
    {{- if has $pubPort $reservedPorts -}}
      {{- fail (printf "haproxy.listeners.public.port %d collides with an existing logfire-service listener port (%v). Choose a distinct port." $pubPort $reservedPorts) -}}
    {{- end -}}
    {{- $pubMode := get $pubCfg "clientIpMode" | default "xff" | toString -}}
    {{- if not (has $pubMode (list "xff" "header" "src")) -}}
      {{- fail (printf "haproxy.listeners.public.clientIpMode must be one of xff, header, or src, got %q." $pubMode) -}}
    {{- end -}}
    {{- if eq $pubMode "xff" -}}
      {{- $rawHop := -1 -}}
      {{- if hasKey $pubCfg "xffHopIndex" -}}
        {{- $rawHop = index $pubCfg "xffHopIndex" -}}
      {{- end -}}
      {{- include "logfire.validateIntRange" (dict "path" "haproxy.listeners.public.xffHopIndex" "val" $rawHop "min" -10 "max" -1) -}}
    {{- end -}}
    {{- if eq $pubMode "header" -}}
      {{- $pubHdr := get $pubCfg "headerName" | default "" | toString -}}
      {{- include "logfire.validateHttpHeader" (dict "path" "haproxy.listeners.public.headerName" "val" $pubHdr) -}}
      {{- if eq (lower $pubHdr) (lower $verifiedHdr) -}}
        {{- fail (printf "haproxy.listeners.public.headerName %q must not equal %q." $pubHdr $verifiedHdr) -}}
      {{- end -}}
      {{- if and $edgeTokHdr (eq (lower $edgeTokHdr) (lower $pubHdr)) -}}
        {{- fail (printf "haproxy.listeners.public.edgeToken.headerName %q must not equal haproxy.listeners.public.headerName %q." $edgeTokHdr $pubHdr) -}}
      {{- end -}}
    {{- end -}}
    {{- $edgeTokDigests := get $edgeTok "sha256Digests" | default list -}}
    {{- if and $edgeTokDigests (not $edgeTokHdr) -}}
      {{- fail "haproxy.listeners.public.edgeToken.headerName is required when sha256Digests is non-empty." -}}
    {{- end -}}
    {{- range $idx, $digest := $edgeTokDigests -}}
      {{- if not (regexMatch "^[a-fA-F0-9]{64}$" (toString $digest)) -}}
        {{- fail (printf "haproxy.listeners.public.edgeToken.sha256Digests[%d] must be a 64-character hex SHA-256 digest, got %q." $idx $digest) -}}
      {{- end -}}
    {{- end -}}
    {{- range $idx, $epath := get $edgeTok "exemptPaths" | default list -}}
      {{- if not (regexMatch "^/[A-Za-z0-9._/~-]*$" (toString $epath)) -}}
        {{- fail (printf "haproxy.listeners.public.edgeToken.exemptPaths[%d] must be a valid path starting with '/', got %q." $idx $epath) -}}
      {{- end -}}
    {{- end -}}
    {{- if include "logfire.haproxy.listeners.publicServiceEnabled" . | eq "true" -}}
      {{- $pubSvcName := include "logfire.haproxy.listeners.publicServiceName" . -}}
      {{- if or (not (regexMatch "^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$" $pubSvcName)) (eq $pubSvcName "logfire-service") -}}
        {{- fail (printf "haproxy.listeners.public.service.name must be a valid Kubernetes Service name distinct from 'logfire-service', got %q." $pubSvcName) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- if $privEnabled -}}
    {{- $privCfg := get $hListeners "private" | default dict -}}
    {{- $rawPrivPort := 8082 -}}
    {{- if hasKey $privCfg "port" -}}
      {{- $rawPrivPort = index $privCfg "port" -}}
    {{- end -}}
    {{- include "logfire.validateIntRange" (dict "path" "haproxy.listeners.private.port" "val" $rawPrivPort "min" 1 "max" 65535) -}}
    {{- $privPort := int $rawPrivPort -}}
    {{- if has $privPort $reservedPorts -}}
      {{- fail (printf "haproxy.listeners.private.port %d collides with an existing logfire-service listener port (%v). Choose a distinct port." $privPort $reservedPorts) -}}
    {{- end -}}
    {{- if and $pubEnabled (eq $privPort $pubPort) -}}
      {{- fail (printf "haproxy.listeners.private.port %d must not equal haproxy.listeners.public.port %d." $privPort $pubPort) -}}
    {{- end -}}
    {{- $privMode := get $privCfg "clientIpMode" | default "strip" | toString -}}
    {{- if not (has $privMode (list "strip" "src")) -}}
      {{- fail (printf "haproxy.listeners.private.clientIpMode must be one of strip or src, got %q." $privMode) -}}
    {{- end -}}
  {{- end -}}
  {{- $intCfg := get $hListeners "internal" | default dict -}}
  {{- $intMode := get $intCfg "clientIpMode" | default "strip" | toString -}}
  {{- if not (has $intMode (list "strip" "header")) -}}
    {{- fail (printf "haproxy.listeners.internal.clientIpMode must be one of strip or header, got %q." $intMode) -}}
  {{- end -}}
  {{- if eq $intMode "header" -}}
    {{- $intHdr := get $intCfg "headerName" | default "" | toString -}}
    {{- include "logfire.validateHttpHeader" (dict "path" "haproxy.listeners.internal.headerName" "val" $intHdr) -}}
    {{- if eq (lower $intHdr) (lower $verifiedHdr) -}}
      {{- fail (printf "haproxy.listeners.internal.headerName %q must not equal %q." $intHdr $verifiedHdr) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* Validate HAProxy shutdown timing knobs when present. */ -}}
{{- $haproxyCfg := $values.haproxy | default dict -}}
{{- if and (kindIs "map" $haproxyCfg) (hasKey $haproxyCfg "preStopSleepSeconds") (not (kindIs "invalid" (index $haproxyCfg "preStopSleepSeconds"))) -}}
  {{- include "logfire.validateIntRange" (dict "path" "haproxy.preStopSleepSeconds" "val" (index $haproxyCfg "preStopSleepSeconds") "min" 0 "max" 600) -}}
{{- end -}}
{{- if and (kindIs "map" $haproxyCfg) (hasKey $haproxyCfg "hardStopAfterSeconds") (not (kindIs "invalid" (index $haproxyCfg "hardStopAfterSeconds"))) -}}
  {{- include "logfire.validateIntRange" (dict "path" "haproxy.hardStopAfterSeconds" "val" (index $haproxyCfg "hardStopAfterSeconds") "min" 1 "max" 3600) -}}
{{- end -}}
{{- if and (kindIs "map" $haproxyCfg) (hasKey $haproxyCfg "terminationGracePeriodSeconds") (not (kindIs "invalid" (index $haproxyCfg "terminationGracePeriodSeconds"))) -}}
  {{- include "logfire.validateIntRange" (dict "path" "haproxy.terminationGracePeriodSeconds" "val" (index $haproxyCfg "terminationGracePeriodSeconds") "min" 1 "max" 7200) -}}
{{- end -}}

{{- /* Validate chart-wide, per-service, and dedicated public Service spec.trafficDistribution values,
       and reject non-empty values on headless Services (`clusterIP: None`). */ -}}
{{- if and (hasKey $values "service") (not (kindIs "invalid" $values.service)) (not (kindIs "map" $values.service)) -}}
  {{- fail (printf "service must be a mapping (for example service.trafficDistribution), got %v." $values.service) -}}
{{- end -}}
{{- $globalService := $values.service | default dict -}}
{{- if and (kindIs "map" $globalService) (hasKey $globalService "trafficDistribution") -}}
  {{- include "logfire.validateTrafficDistribution" (dict "path" "service.trafficDistribution" "val" (index $globalService "trafficDistribution")) -}}
{{- end -}}
{{- range $tdSvc := list "logfire-service" "logfire-frontend-service" "logfire-backend"
    "logfire-backend-auth" "logfire-ai-gateway" "logfire-remote-mcp" "logfire-fleet-control"
    "logfire-opamp" "logfire-dex" "logfire-ff-query-api" "logfire-ff-ingest-processor"
    "logfire-ff-crud-api" "logfire-otel-collector" -}}
  {{- $w := index $values $tdSvc | default dict -}}
  {{- $s := (kindIs "map" $w) | ternary (get $w "service" | default dict) dict -}}
  {{- if and (kindIs "map" $s) (hasKey $s "trafficDistribution") -}}
    {{- include "logfire.validateTrafficDistribution" (dict "path" (printf "%s.service.trafficDistribution" $tdSvc) "val" (index $s "trafficDistribution")) -}}
  {{- end -}}
{{- end -}}
{{- $pubListenerSvc := dig "listeners" "public" "service" dict ($values.haproxy | default dict) -}}
{{- if and (kindIs "map" $pubListenerSvc) (hasKey $pubListenerSvc "trafficDistribution") -}}
  {{- include "logfire.validateTrafficDistribution" (dict "path" "haproxy.listeners.public.service.trafficDistribution" "val" (index $pubListenerSvc "trafficDistribution")) -}}
{{- end -}}
{{- range $headlessSvc := list "logfire-ff-ingest" "logfire-ff-bcache" "logfire-ff-query-worker" -}}
  {{- $w := index $values $headlessSvc | default dict -}}
  {{- $s := (kindIs "map" $w) | ternary (get $w "service" | default dict) dict -}}
  {{- if and (kindIs "map" $s) (hasKey $s "trafficDistribution") (not (kindIs "invalid" (index $s "trafficDistribution"))) -}}
    {{- $raw := index $s "trafficDistribution" -}}
    {{- if or (not (kindIs "string" $raw)) (ne $raw "") -}}
      {{- fail (printf "%s.service.trafficDistribution is not supported because %s uses a headless Service (clusterIP: None)." $headlessSvc $headlessSvc) -}}
    {{- end -}}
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
