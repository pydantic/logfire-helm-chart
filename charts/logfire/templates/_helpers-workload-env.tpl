{{/*
Identity, telemetry and in-cluster CA settings that every Python workload needs. Takes `ctx` and
`serviceName`.
*/}}
{{- define "logfire.pythonServiceEnv" -}}
{{- $ctx := .ctx -}}
- name: LOGFIRE_SERVICE_NAME
  value: {{ .serviceName }}
- name: LOGFIRE_SERVICE_VERSION
  value: {{ include "logfire.serviceVersion" (dict "root" $ctx "serviceName" .serviceName)
      | quote }}
- name: OTEL_RESOURCE_ATTRIBUTES
  value: {{ include "logfire.otelResourceAttributes" (dict "root" $ctx "serviceName" .serviceName
      "codeWorkDir" "/app") | quote }}
- name: COLLECTOR_OTLP_GRPC_HOST
  value: http://logfire-otel-collector:4317
- name: ON_PREM
  value: "true"
- name: LOGFIRE_REGION
  value: {{ $ctx.Values.logfireRegion | default "local" }}
{{- if (include "logfire.inClusterTls.enabled" $ctx | eq "true") }}
- name: LOGFIRE_CA_PATH
  value: /etc/logfire/incluster-ca/ca.crt
{{- end }}
{{- end -}}

{{/*
Trace sampling for high-volume workloads. Spans of a sampled parent stay sampled, so the query
services that these workloads call follow the same decision.
*/}}
{{- define "logfire.otelSamplerEnv" -}}
{{- $ratio := index (.Values.telemetry | default dict) "traceSampleRatio" -}}
{{- if kindIs "invalid" $ratio -}}
  {{- $ratio = 0.05 -}}
{{- end -}}
- name: OTEL_TRACES_SAMPLER
  value: parentbased_traceidratio
- name: OTEL_TRACES_SAMPLER_ARG
  value: {{ printf "%v" $ratio | quote }}
{{- end -}}

{{/*
What a workload needs to handle App channels: the key that decrypts stored credentials and the
`integrations` settings. Takes `ctx` and `serviceName`.

An entry that the workload's own `env` already sets is left out. Customers could set these by hand
before the chart managed them, and a duplicate env name can fail an upgrade.
*/}}
{{- define "logfire.appChannelEnv" -}}
{{- $ctx := .ctx -}}
{{- $integrations := $ctx.Values.integrations | default dict -}}
{{- $entries := list -}}
{{- $secrets := dict "ENCRYPTION_KEY" "logfire-encryption-key" -}}
{{- with dig "slack" "clientId" "" $integrations -}}
  {{- $entries = append $entries (dict "name" "INTEGRATION_SLACK_CLIENT_ID" "value" .) -}}
  {{- range $name, $field := dict "INTEGRATION_SLACK_CLIENT_SECRET" "clientSecret"
      "INTEGRATION_SLACK_SIGNING_SECRET" "signingSecret" -}}
    {{- $ref := include "logfire.credentialValueFrom" (dict "value" (get $integrations.slack $field)
        "path" (printf "integrations.slack.%s" $field)) -}}
    {{- if $ref -}}
      {{- $entries = append $entries (dict "name" $name "valueFrom" (fromJson $ref)) -}}
    {{- else -}}
      {{- $_ := set $secrets $name (printf "logfire-slack-%s" (kebabcase $field)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if eq .serviceName "logfire-backend" -}}
  {{- with dig "pagerduty" "appId" "" $integrations -}}
    {{- $entries = append $entries (dict "name" "INTEGRATION_PAGERDUTY_APP_ID" "value" (include "logfire.envString" .)) -}}
  {{- end -}}
{{- end -}}
{{- $inlineCreds := include "logfire.inlineCredentials" $ctx | fromJson -}}
{{- $isBackend := eq .serviceName "logfire-backend" -}}
{{- $isWorker := eq .serviceName "logfire-worker" -}}
{{- if or $isBackend $isWorker -}}
  {{- range $app := list
      (dict "key" "github" "prefix" "INTEGRATION_GITHUB_APP" "worker" true)
      (dict "key" "githubWrite" "prefix" "INTEGRATION_GITHUB_WRITE_APP" "worker" false)
      (dict "key" "visualTestsGithub" "prefix" "VISUAL_TESTS_GITHUB_APP" "worker" true) -}}
    {{- if or $isBackend $app.worker -}}
      {{- $cfg := get $integrations $app.key | default dict -}}
      {{- with (get $cfg "appId") -}}
        {{- $entries = append $entries (dict "name" (printf "%s_ID" $app.prefix) "value" (include "logfire.envString" .)) -}}
      {{- end -}}
      {{- with (get $cfg "appSlug") -}}
        {{- $entries = append $entries (dict "name" (printf "%s_SLUG" $app.prefix) "value" (include "logfire.envString" .)) -}}
      {{- end -}}
      {{- $secretSpecs := list (dict "field" "privateKey" "env" (printf "%s_PRIVATE_KEY" $app.prefix)) -}}
      {{- if $isBackend -}}
        {{- with (get $cfg "clientId") -}}
          {{- $entries = append $entries (dict "name" (printf "%s_CLIENT_ID" $app.prefix) "value" (include "logfire.envString" .)) -}}
        {{- end -}}
        {{- $secretSpecs = append $secretSpecs (dict "field" "clientSecret" "env" (printf "%s_CLIENT_SECRET" $app.prefix)) -}}
        {{- $secretSpecs = append $secretSpecs (dict "field" "webhookSecret" "env" (printf "%s_WEBHOOK_SECRET" $app.prefix)) -}}
      {{- end -}}
      {{- range $spec := $secretSpecs -}}
        {{- $val := get $cfg $spec.field -}}
        {{- if $val -}}
          {{- $credKey := printf "integrations.%s.%s" $app.key $spec.field -}}
          {{- if hasKey $inlineCreds $credKey -}}
            {{- $entries = append $entries (dict "name" $spec.env "valueFrom" (dict "secretKeyRef" (dict "name" "logfire-inline-credentials" "key" $credKey))) -}}
          {{- else if kindIs "map" $val -}}
            {{- $ref := include "logfire.credentialValueFrom" (dict "value" $val "path" $credKey) -}}
            {{- if not $ref -}}
              {{- fail (printf "%s must be a string or a map with a non-empty valueFrom" $credKey) -}}
            {{- end -}}
            {{- $entries = append $entries (dict "name" $spec.env "valueFrom" (fromJson $ref)) -}}
          {{- else -}}
            {{- $entries = append $entries (dict "name" $spec.env "value" (include "logfire.envString" $val)) -}}
          {{- end -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if $isBackend -}}
  {{- $notion := get $integrations "notion" | default dict -}}
  {{- with (get $notion "clientId") -}}
    {{- $entries = append $entries (dict "name" "INTEGRATION_NOTION_CLIENT_ID" "value" (include "logfire.envString" .)) -}}
  {{- end -}}
  {{- with (get $notion "clientSecret") -}}
    {{- $credKey := "integrations.notion.clientSecret" -}}
    {{- if hasKey $inlineCreds $credKey -}}
      {{- $entries = append $entries (dict "name" "INTEGRATION_NOTION_CLIENT_SECRET" "valueFrom" (dict "secretKeyRef" (dict "name" "logfire-inline-credentials" "key" $credKey))) -}}
    {{- else if kindIs "map" . -}}
      {{- $ref := include "logfire.credentialValueFrom" (dict "value" . "path" $credKey) -}}
      {{- if not $ref -}}
        {{- fail (printf "%s must be a string or a map with a non-empty valueFrom" $credKey) -}}
      {{- end -}}
      {{- $entries = append $entries (dict "name" "INTEGRATION_NOTION_CLIENT_SECRET" "valueFrom" (fromJson $ref)) -}}
    {{- else -}}
      {{- $entries = append $entries (dict "name" "INTEGRATION_NOTION_CLIENT_SECRET" "value" (include "logfire.envString" .)) -}}
    {{- end -}}
  {{- end -}}
  {{- $gcp := get $integrations "gcp" | default dict -}}
  {{- with (get $gcp "sourcePrincipal") -}}
    {{- $entries = append $entries (dict "name" "INTEGRATION_GCP_SOURCE_PRINCIPAL" "value" (include "logfire.envString" .)) -}}
  {{- end -}}
  {{- with (get $gcp "delegatePrincipal") -}}
    {{- $entries = append $entries (dict "name" "INTEGRATION_GCP_DELEGATE_PRINCIPAL" "value" (include "logfire.envString" .)) -}}
  {{- end -}}
{{- end -}}
{{- $appSecret := include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "app") | fromJson -}}
{{- range $name, $key := $secrets -}}
  {{- $secretName := include "logfire.externalSecretName"
      (dict "external" $appSecret "secretName" $key) | trim -}}
  {{- $entries = append $entries (dict "name" $name "valueFrom"
      (dict "secretKeyRef" (dict "name" $secretName "key" $key))) -}}
{{- end -}}
{{- $own := get (get $ctx.Values .serviceName | default dict) "env" -}}
{{- $ownNames := list -}}
{{- if kindIs "map" $own -}}
  {{- $ownNames = keys $own -}}
{{- else -}}
  {{- range ($own | default list) -}}
    {{- $ownNames = append $ownNames .name -}}
  {{- end -}}
{{- end -}}
{{- $kept := list -}}
{{- range $entries -}}
  {{- if not (has .name $ownNames) -}}
    {{- $kept = append $kept . -}}
  {{- end -}}
{{- end -}}
{{- if $kept -}}
  {{- toYaml $kept -}}
{{- end -}}
{{- end -}}

{{- define "logfire.slackApp.enabled" -}}
{{- if dig "slack" "clientId" "" (.Values.integrations | default dict) -}}
true
{{- end -}}
{{- end -}}

{{/*
Outbound HTTP(S) egress proxy env var for workloads that make external requests.
Skips rendering when the workload's own `env` already defines `EGRESS_PROXY_URL`.
Takes `ctx` and `serviceName`.
*/}}
{{- define "logfire.egressProxyEnv" -}}
{{- $ctx := .ctx -}}
{{- $url := get ($ctx.Values.egressProxy | default dict) "url" -}}
{{- if $url -}}
  {{- $own := get (get $ctx.Values .serviceName | default dict) "env" -}}
  {{- $ownNames := list -}}
  {{- if kindIs "map" $own -}}
    {{- $ownNames = keys $own -}}
  {{- else -}}
    {{- range ($own | default list) -}}
      {{- $ownNames = append $ownNames .name -}}
    {{- end -}}
  {{- end -}}
  {{- if not (has "EGRESS_PROXY_URL" $ownNames) }}
    {{- if kindIs "map" $url -}}
      {{- $ref := include "logfire.credentialValueFrom" (dict "value" $url "path" "egressProxy.url") -}}
      {{- if not $ref -}}
        {{- fail "egressProxy.url must be a URL string or a map with a non-empty valueFrom" -}}
      {{- end }}
- name: EGRESS_PROXY_URL
  valueFrom:
{{ fromJson $ref | toYaml | indent 4 }}
    {{- else }}
- name: EGRESS_PROXY_URL
  value: {{ include "logfire.envString" $url | quote }}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Rolls the workloads that hold the Slack App credentials when they change.
*/}}
{{- define "logfire.slackAppChecksumAnnotation" -}}
{{- if include "logfire.slackApp.enabled" . -}}
{{- $appSecret := include "logfire.existingSecretFor" (dict "ctx" . "source" "app") | fromJson -}}
{{- if get $appSecret "enabled" -}}
{{- $slack := .Values.integrations.slack -}}
{{- $keys := list -}}
{{- range $field, $key := dict "clientSecret" "logfire-slack-client-secret" "signingSecret"
    "logfire-slack-signing-secret" -}}
  {{- if not (kindIs "map" (get $slack $field)) -}}
    {{- $keys = append $keys $key -}}
  {{- end -}}
{{- end -}}
{{- with $keys -}}
{{- include "logfire.logfireSecretChecksumAnnotations" (dict "ctx" $ "secrets" .) -}}
{{- end -}}
{{- else -}}
{{- $slack := .Values.integrations.slack -}}
{{- $parts := list (printf "%s" $slack.clientId) -}}
{{- range list $slack.clientSecret $slack.signingSecret -}}
  {{- $parts = append $parts (ternary (toJson .) (printf "%s" .) (kindIs "map" .)) -}}
{{- end -}}
{{- printf "checksum/logfire-slack-app: %s" (join "\x00" $parts | sha256sum) -}}
{{- end -}}
{{- end -}}
{{- end -}}
