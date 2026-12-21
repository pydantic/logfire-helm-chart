{{/*
Core chart naming, labels, workload metadata, environment, image, and pod spec helpers.
*/}}

{{- define "logfire.aiGatewayEnabled" -}}
{{- if get (.Values.aiGateway | default dict) "enabled" -}}true{{- end -}}
{{- end -}}

{{- define "logfire.mcpEnabled" -}}
{{- $val := index (.Values.mcp | default dict) "enabled" -}}
{{- if or (kindIs "invalid" $val) $val -}}true{{- end -}}
{{- end -}}

{{- define "logfire.dev.postgresEnabled" -}}
{{- if dig "postgres" "enabled" false (.Values.dev | default dict) -}}true{{- end -}}
{{- end -}}

{{- define "logfire.dev.rustfsEnabled" -}}
{{- if dig "rustfs" "enabled" false (.Values.dev | default dict) -}}true{{- end -}}
{{- end -}}

{{- define "logfire.dev.maildevEnabled" -}}
{{- if dig "maildev" "enabled" false (.Values.dev | default dict) -}}true{{- end -}}
{{- end -}}

{{- define "logfire.dev.certManagerEnabled" -}}
{{- if dig "certManager" "enabled" false (.Values.dev | default dict) -}}true{{- end -}}
{{- end -}}

{{- define "logfire.admin.breakGlassTokenEnabled" -}}
{{- $val := index (.Values.admin | default dict) "breakGlassToken" -}}
{{- if or (kindIs "invalid" $val) $val -}}true{{- end -}}
{{- end -}}

{{- define "logfire.redisBundledEnabled" -}}
{{- $val := index (dig "bundled" dict (.Values.redis | default dict)) "enabled" -}}
{{- if or (kindIs "invalid" $val) $val -}}true{{- end -}}
{{- end -}}

{{/*
Truncated at 63 chars for DNS-limited name fields. A release name that contains the chart name is
used as the full name.
*/}}
{{- define "logfire.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "logfire.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63
    | trimSuffix "-" }}
{{ include "logfire.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Hash rendered configuration without the chart-version label. The label is
resource metadata and must not restart workloads during a version-only chart
promotion.
*/}}
{{- define "logfire.configChecksum" -}}
{{- regexReplaceAll
    `(?m)(^metadata:\n(?:^[ \t]+[^\n]*\n)*?^[ \t]+labels:\n)[ \t]+helm[.]sh/chart:[^\n]*\n` . `${1}`
    | sha256sum -}}
{{- end }}

{{- define "logfire.selectorLabels" -}}
app.kubernetes.io/name: {{ default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "logfire.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
  {{- default (include "logfire.fullname" .) .Values.serviceAccount.name }}
{{- else }}
  {{- .Values.serviceAccount.name | default "default" }}
{{- end }}
{{- end }}

{{/*
On first install with create=true, the ServiceAccount isn't created yet when hooks run, so hooks
fall back to default.
*/}}
{{- define "logfire.hookServiceAccountName" -}}
{{- if and .Release.IsInstall .Values.serviceAccount.create }}
  {{- "default" }}
{{- else }}
  {{- include "logfire.serviceAccountName" . }}
{{- end }}
{{- end }}

{{- define "logfire.serviceTag" -}}
{{- $image := (index .Values .serviceName | default dict).image | default dict -}}
{{- $image.tag | default (default .Chart.AppVersion .Values.image.tag) -}}
{{- end -}}

{{- define "logfire.serviceVersion" -}}
{{- include "logfire.serviceTag" (dict "Values" .root.Values "serviceName" (.imageTagOwner | default .serviceName)
    "Chart" .root.Chart) -}}
{{- end -}}

{{/*
Platform release tag reported in `APP_VERSION` / `Logfire-Version`.

Workloads running the chart's own `appVersion` images report `Chart.yaml`'s
`annotations["logfire.pydantic.dev/releaseVersion"]` when present. Earlier charts (0.13.45 through
0.16.4) defaulted `values.yaml` `releaseVersion` to the bundled tag, which `helm upgrade
--reuse-values` carries forward across upgrades; reading the bundled release from `Chart.yaml`
ensures upgrades advance `APP_VERSION` with `appVersion` instead of staying pinned to the initially
installed chart's tag.

When a workload overrides its image tag (`image.tag` or `<service>.image.tag`) to something other
than `.Chart.AppVersion`, or when the chart carries no release annotation, an explicit
`.Values.releaseVersion` is used if set, falling back to `logfire.serviceVersion`.
*/}}
{{- define "logfire.releaseVersion" -}}
{{- $serviceVersion := include "logfire.serviceVersion" . -}}
{{- $chartReleaseVersion := "" -}}
{{- with .root.Chart.Annotations -}}
  {{- $chartReleaseVersion = index . "logfire.pydantic.dev/releaseVersion" | default "" -}}
{{- end -}}
{{- if and $chartReleaseVersion (eq $serviceVersion .root.Chart.AppVersion) -}}
  {{- $chartReleaseVersion -}}
{{- else -}}
  {{- .root.Values.releaseVersion | default $serviceVersion -}}
{{- end -}}
{{- end -}}

{{- define "logfire.otelResourceAttributes" -}}
{{- $version := include "logfire.serviceVersion" . -}}
{{- $attrs := dict
    "vcs.repository.url.full" "https://github.com/pydantic/platform"
    "vcs.repository.ref.revision" $version
    "service.version" $version -}}
{{- with .codeWorkDir }}
  {{- $_ := set $attrs "logfire.code.work_dir" . -}}
{{- end }}
{{- $attrs = mergeOverwrite $attrs (dig "resourceAttributes" dict (.root.Values.telemetry | default dict)) -}}
{{- include "logfire.renderOtelResourceAttributes" $attrs -}}
{{- end -}}

{{/* Renders a map in OTEL_RESOURCE_ATTRIBUTES format. */}}
{{- define "logfire.renderOtelResourceAttributes" -}}
{{- $pairs := list -}}
{{- range $key, $value := . }}
  {{- $pairs = append $pairs (printf "%s=%v" $key $value) -}}
{{- end -}}
{{- join "," $pairs -}}
{{- end -}}

{{- define "logfire.envValue" -}}
{{- $value := .value -}}
{{- $quote := .quote | default false -}}
{{- if kindIs "map" $value -}}
{{- $lines := list -}}
{{- if and .allowValueKey (hasKey $value "value") -}}
  {{- if kindIs "invalid" $value.value -}}
    {{- $lines = append $lines "value:" -}}
  {{- else -}}
    {{- $lines = append $lines (printf "value: %s" (ternary ($value.value | toString | quote)
        ($value.value | toString) $quote)) -}}
  {{- end -}}
{{- end -}}
{{- if hasKey $value "valueFrom" -}}
  {{- $lines = append $lines (printf "valueFrom:\n%s" (toYaml $value.valueFrom | indent 2
      | trimSuffix "\n")) -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- else if kindIs "invalid" $value -}}
value:
{{- else -}}
value: {{ ternary ($value | toString | quote) ($value | toString) $quote }}
{{- end -}}
{{- end -}}

{{/*
A service's extra environment as a YAML list, or "" when it has none. `<service>.env` is either a
list of EnvVar entries or a map from name to a scalar or to an EnvVar body (`value` or
`valueFrom`). Helm merges maps across values files but replaces lists, so only the map form lets a
layered file add one variable. Map entries render sorted by name and a null entry is dropped.
An empty default stays `null` in values.yaml, because Helm warns when a user value's shape differs
from a non-null default. Call with `(dict "Values" .Values "serviceName" $serviceName)`.
*/}}
{{- define "logfire.serviceEnv" -}}
{{- $env := get (get .Values .serviceName | default dict) "env" -}}
{{- if kindIs "map" $env -}}
  {{- $entries := list -}}
  {{- range $name, $value := $env -}}
    {{- if kindIs "map" $value -}}
      {{- $entry := merge (dict "name" $name) (deepCopy $value) -}}
      {{- if hasKey $entry "value" -}}
        {{- $_ := set $entry "value" (include "logfire.envString" $entry.value) -}}
      {{- end -}}
      {{- $entries = append $entries $entry -}}
    {{- else if not (kindIs "invalid" $value) -}}
      {{- $entries = append $entries (dict "name" $name "value"
          (include "logfire.envString" $value)) -}}
    {{- end -}}
  {{- end -}}
  {{- $env = $entries -}}
{{- end -}}
{{- with $env }}
  {{- toYaml . }}
{{- end -}}
{{- end -}}

{{/*
Whether users may sign in with an email address and a password, as "true" or "false". The Logfire
sign-in page and Dex's password database both follow `auth.passwordLogin`.
*/}}
{{- define "logfire.passwordLoginEnabled" -}}
{{- dig "passwordLogin" true (.Values.auth | default dict) | toString -}}
{{- end -}}

{{/*
Values files load numbers as float64, so print whole numbers without an exponent.
*/}}
{{- define "logfire.envString" -}}
{{- if and (kindIs "float64" .) (eq . (floor .)) -}}
{{- printf "%.0f" . -}}
{{- else -}}
{{- toString . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.renderStringMap" -}}
{{- range $key := keys . | sortAlpha }}
{{- $val := get $ $key -}}
{{- if not (kindIs "invalid" $val) }}
{{ $key }}: {{ $val | toString | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "logfire.hooksAnnotations" -}}
{{- $merged := mergeOverwrite (deepCopy (.Values.podAnnotations | default dict)) (deepCopy (dig "annotations" dict (.Values.migrations | default dict))) -}}
{{- include "logfire.renderStringMap" $merged -}}
{{- end -}}

{{- define "logfire.migrationJobAnnotations" -}}
{{- $ctx := .ctx -}}
{{- $serviceName := .serviceName -}}
{{- $merged := dict -}}
{{- if not (include "logfire.dev.postgresEnabled" $ctx) -}}
  {{- $_ := set $merged "helm.sh/hook" "pre-install,pre-upgrade" -}}
  {{- $_ := set $merged "helm.sh/hook-weight" "0" -}}
  {{- $_ := set $merged "helm.sh/hook-delete-policy" "before-hook-creation,hook-succeeded" -}}
{{- end -}}
{{- $merged = mergeOverwrite $merged (deepCopy ($ctx.Values.annotations | default dict)) -}}
{{- $merged = mergeOverwrite $merged (deepCopy (dig "annotations" dict ($ctx.Values.migrations | default dict))) -}}
{{- $merged = mergeOverwrite $merged (deepCopy (dig "annotations" dict (index $ctx.Values $serviceName | default dict))) -}}
{{- include "logfire.renderStringMap" $merged -}}
{{- end -}}

{{- define "logfire.migrationPodAnnotations" -}}
{{- $ctx := .ctx -}}
{{- $serviceName := .serviceName -}}
{{- $merged := mergeOverwrite (deepCopy ($ctx.Values.podAnnotations | default dict)) (deepCopy (dig "annotations" dict ($ctx.Values.migrations | default dict))) -}}
{{- $merged = mergeOverwrite $merged (deepCopy (dig "podAnnotations" dict (index $ctx.Values $serviceName | default dict))) -}}
{{- include "logfire.renderStringMap" $merged -}}
{{- end -}}

{{- define "isPrometheusExporterEnabled" -}}
{{- $prom := dig "collector" "prometheus" dict (.Values.telemetry | default dict) -}}
{{- if kindIs "map" $prom -}}
  {{- dig "enabled" false $prom | eq true -}}
{{- else -}}
  false
{{- end -}}
{{- end }}

{{/*
Falls back to `image.backendImage` when the per-service key is unset. An install created before
these keys existed upgrades with `--reuse-values`, which carries `image.backendImage` forward and
knows nothing of the newer keys. Without the fallback such an upgrade would move three workloads
onto per-service images that the install never asked for. Setting the per-service key, or taking
the chart's own defaults on a fresh install, opts in.

Charts before 0.15.0 set `backendImage` and `workerImage` to `python-prod`, and `--reuse-values`
carries that value forward. The platform no longer publishes `python-prod`, so the chart replaces
that name with the image of the workload. Otherwise the upgrade pulls a tag that does not exist.
*/}}
{{- define "logfire.pythonImage" -}}
{{- $image := .Values.image -}}
{{- $key := .key -}}
{{- $name := index $image $key -}}
{{- if and (not $name) (has $key (list "authImage" "taskRunnerImage" "remoteMcpImage")) -}}
  {{- $name = $image.backendImage -}}
{{- end -}}
{{- if eq $name "python-prod" -}}
  {{- $name = get (dict
      "backendImage" "logfire-backend-prod"
      "workerImage" "logfire-worker-prod"
      "authImage" "logfire-auth-prod"
      "taskRunnerImage" "logfire-task-runner-prod"
      "remoteMcpImage" "logfire-remote-mcp-prod") $key -}}
{{- end -}}
{{- $name -}}
{{- end }}

{{- define "logfire.applyImageRegistry" -}}
{{- $repo := .repository | default "" -}}
{{- $registry := (.registry | default "") | toString | trim | trimAll "/" -}}
{{- if and $registry $repo -}}
  {{- if hasPrefix (printf "%s/" $registry) $repo -}}
    {{- $repo -}}
  {{- else -}}
    {{- $parts := splitList "/" $repo -}}
    {{- $first := first $parts -}}
    {{- if and (gt (len $parts) 1) (or (contains "." $first) (contains ":" $first) (eq $first "localhost")) -}}
      {{- printf "%s/%s" $registry (slice $parts 1 | join "/") -}}
    {{- else -}}
      {{- printf "%s/%s" $registry $repo -}}
    {{- end -}}
  {{- end -}}
{{- else -}}
  {{- $repo -}}
{{- end -}}
{{- end }}

{{- define "logfire.platformImage" -}}
{{- $ctx := .root -}}
{{- $repoBase := hasKey . "repository" | ternary (.repository | default "") ($ctx.Values.image.repository | default "") -}}
{{- $repo := printf "%s%s" $repoBase .imageName -}}
{{- $repo = include "logfire.applyImageRegistry" (dict "repository" $repo "registry" (dig "registry" "" ($ctx.Values.image | default dict))) -}}
{{- $tag := include "logfire.serviceTag" (dict "Values" $ctx.Values "serviceName" (.imageTagOwner | default .serviceName) "Chart" $ctx.Chart) -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end }}

{{- define "logfire.imageRef" -}}
{{- $image := .image | default dict -}}
{{- $repository := $image.repository | default .defaultRepository -}}
{{- $registry := "" -}}
{{- if .root -}}
  {{- $registry = dig "registry" "" (.root.Values.image | default dict) -}}
{{- end -}}
{{- $repository = include "logfire.applyImageRegistry" (dict "repository" $repository "registry" $registry) -}}
{{- $tag := hasKey $image "tag" | ternary $image.tag .defaultTag -}}
{{- if $tag }}
  {{- printf "%s:%s" $repository $tag -}}
{{- else }}
  {{- $repository -}}
{{- end }}
{{- end }}

{{- define "logfire.otlpExporterEnv" }}
{{- $serviceName := .serviceName -}}
- name: "OTEL_EXPORTER_OTLP_PROTOCOL"
  value: "grpc"
- name: "COLLECTOR_OTLP_GRPC_HOST"
  value: http://logfire-otel-collector:4317
- name: LOGFIRE_SERVICE_NAME
  value: {{ $serviceName }}
- name: LOGFIRE_SERVICE_VERSION
  value: {{ include "logfire.serviceVersion" . | quote }}
- name: OTEL_SERVICE_NAME
  value: {{ $serviceName }}
- name: OTEL_RESOURCE_ATTRIBUTES
  value: {{ include "logfire.otelResourceAttributes" . | quote }}
{{- end }}

{{/*
Merge an annotation map into `.dest`. Comma-separated Stakater Reloader list annotations are
union-joined in order (deduplicated) across layers instead of overwriting earlier secret/configmap
names; setting a key to `null` clears it.
*/}}
{{- define "logfire.mergeWorkloadAnnotationsLayer" -}}
{{- $dest := .dest -}}
{{- $src := .src -}}
{{- $reloaderListKeys := list "secret.reloader.stakater.com/reload" "configmap.reloader.stakater.com/reload" -}}
{{- range $k := keys $src | sortAlpha -}}
  {{- $v := index $src $k -}}
  {{- if has $k $reloaderListKeys -}}
    {{- if kindIs "invalid" $v -}}
      {{- $_ := set $dest $k nil -}}
    {{- else -}}
      {{- $items := list -}}
      {{- $prev := index $dest $k -}}
      {{- if not (kindIs "invalid" $prev) -}}
        {{- range splitList "," (toString $prev) -}}
          {{- $trimmed := trim . -}}
          {{- if and $trimmed (not (has $trimmed $items)) -}}
            {{- $items = append $items $trimmed -}}
          {{- end -}}
        {{- end -}}
      {{- end -}}
      {{- range splitList "," (toString $v) -}}
        {{- $trimmed := trim . -}}
        {{- if and $trimmed (not (has $trimmed $items)) -}}
          {{- $items = append $items $trimmed -}}
        {{- end -}}
      {{- end -}}
      {{- if $items -}}
        {{- $_ := set $dest $k (join "," $items) -}}
      {{- else -}}
        {{- $_ := set $dest $k $v -}}
      {{- end -}}
    {{- end -}}
  {{- else -}}
    {{- $_ := set $dest $k $v -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Secret annotations are copied for external secret reload controllers. Later sources win, except
comma-separated Reloader list annotations which are joined across layers; per-workload annotations
have final precedence (and can set a key to `null` to clear it).
*/}}
{{- define "logfire.workloadAnnotations" -}}
{{- $values := .Values -}}
{{- $ctx := dict "Values" $values -}}
{{- $merged := deepCopy ($values.annotations | default dict) -}}
{{- range .secretSources | default list }}
  {{- $secret := dict -}}
  {{- if eq . "postgres" -}}
    {{- $secret = include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "postgres") | fromJson -}}
  {{- else if eq . "redis" -}}
    {{- $secret = include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "redis") | fromJson -}}
  {{- else if eq . "existing" -}}
    {{- $secret = include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "app") | fromJson -}}
  {{- else if eq . "gateway" -}}
    {{- $secret = include "logfire.existingSecretFor" (dict "ctx" $ctx "source" "aiGateway") | fromJson -}}
  {{- end -}}
  {{- $gatewayOff := and (eq . "gateway") (not (include "logfire.aiGatewayEnabled" $ctx)) -}}
  {{- if and (get $secret "enabled") (get $secret "annotations") (not $gatewayOff) -}}
    {{- $_ := include "logfire.mergeWorkloadAnnotationsLayer" (dict "dest" $merged "src" (get $secret "annotations")) -}}
  {{- end -}}
{{- end -}}
{{- with (index $values .serviceName | default dict).annotations -}}
  {{- $_ := include "logfire.mergeWorkloadAnnotationsLayer" (dict "dest" $merged "src" .) -}}
{{- end -}}
{{- with (include "logfire.renderStringMap" $merged | trim) -}}
{{- . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.podAnnotations" -}}
{{- $merged := mergeOverwrite (deepCopy (.Values.podAnnotations | default dict)) (deepCopy (dig "podAnnotations" dict (index .Values .serviceName | default dict))) -}}
{{- with (include "logfire.renderStringMap" $merged | trim) -}}
{{- . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.workloadLabels" -}}
{{- $merged := mergeOverwrite (deepCopy (.Values.labels | default dict)) (deepCopy (dig "labels" dict (index .Values .serviceName | default dict))) -}}
{{- with (include "logfire.renderStringMap" $merged | trim) -}}
{{- . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.podLabels" -}}
{{- $merged := mergeOverwrite (deepCopy (.Values.podLabels | default dict)) (deepCopy (dig "podLabels" dict (index .Values .serviceName | default dict))) -}}
{{- with (include "logfire.renderStringMap" $merged | trim) -}}
{{- . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.serviceAnnotations" -}}
{{- with ((index .Values .serviceName | default dict).service | default dict).annotations -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.migrationJobName" -}}
{{- if include "logfire.dev.postgresEnabled" .ctx -}}
{{- printf "%s-%d" .name .ctx.Release.Revision | quote -}}
{{- else -}}
{{- .name | quote -}}
{{- end -}}
{{- end -}}

{{/*
The writable `/tmp` mount every chart-owned container gets. The production images keep a
writable `HOME` or write scratch data under `/tmp`, so a read-only image root needs this
emptyDir. List the mount before any mount nested under `/tmp`, because the kubelet applies
container mounts in spec order and a later `/tmp` mount shadows the nested path.
*/}}
{{- define "logfire.tmpVolumeMounts" -}}
- name: tmp
  mountPath: /tmp
{{- end -}}

{{- define "logfire.tmpVolume" -}}
- name: tmp
  emptyDir: {}
{{- end -}}

{{/*
Self-hosted deployments default the session-replay and visual-test stores to
`file:///var/lib/logfire`, so the backend and the worker need the directory writable under a
read-only image root.
*/}}
{{- define "logfire.logfireDataVolumeMounts" -}}
- name: logfire-data
  mountPath: /var/lib/logfire
{{- end -}}

{{- define "logfire.logfireDataVolume" -}}
- name: logfire-data
  emptyDir: {}
{{- end -}}

{{- define "logfire.standardPodSpecFields" -}}
{{- $ctx := .ctx -}}
{{- $lines := list -}}
{{- with $ctx.Values.priorityClassName -}}
  {{- $lines = append $lines (printf "priorityClassName: %s" .) -}}
{{- end -}}
{{- $lines = append $lines (printf "serviceAccountName: %s"
    (include "logfire.serviceAccountName" $ctx | trim)) -}}
{{- with $ctx.Values.imagePullSecrets -}}
  {{- $pullSecretLines := list "imagePullSecrets:" -}}
  {{- range . -}}
    {{- $pullSecretLines = append $pullSecretLines (printf "  - name: %s" (. | quote)) -}}
  {{- end -}}
  {{- $lines = append $lines (join "\n" $pullSecretLines) -}}
{{- end -}}
{{- with include "logfire.initContainers" . | trim -}}
  {{- $lines = append $lines . -}}
{{- end -}}
{{- with .podSecurityContext | default (include "logfire.podSecurityContext" $ctx | fromJson) -}}
  {{- $lines = append $lines (include "logfire.securityContext" . | trim) -}}
{{- end -}}
{{- with include "logfire.podScheduling" (dict "Values" $ctx.Values "serviceName" .serviceName)
    | trim -}}
  {{- $lines = append $lines . -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end -}}

{{/*
The `dev.postgres` values, JSON encoded. A `--reuse-values` upgrade from an older chart renders
with the old release's values in place of this chart's defaults, so the block may be missing or
partial. Every reader goes through here so that upgrade fails clearly.
*/}}
{{- define "logfire.devPostgres.values" -}}
{{- $devPostgres := dig "postgres" dict (.Values.dev | default dict) -}}
{{- range $key := list "fullnameOverride" "image" "auth" "initdb" "persistence" "podSecurityContext"
    "resources" -}}
  {{- if not (hasKey $devPostgres $key) -}}
    {{- fail
        (printf "dev.postgres.enabled needs dev.postgres.%s. Upgrade with --reset-then-reuse-values, or pass your values file with -f."
        $key) -}}
  {{- end -}}
{{- end -}}
{{- $devPostgres | toJson -}}
{{- end -}}

{{/* The database wait init container runs the same image, so a mirrored image reaches both. */}}
{{- define "logfire.devPostgres.image" -}}
{{- include "logfire.imageRef" (dict "root" . "image" (include "logfire.devPostgres.values" .
    | fromJson).image) -}}
{{- end -}}

{{/*
Chart-owned init containers come first, then the service's own `initContainers`. A user init
container with the same name replaces `check-db-ready` or `wait-for-absurd-schema`.

`logfire-task-runner` drains the `default` Absurd queue and exits 1 at startup when that queue is
missing. Only `absurd.create_queue` creates the per-queue tables, and `logfire-backend-migrations`
calls it through `ensure_queues` right after it installs the `absurd` schema (see
`logfire_db.migrations.main`). Migrations are a Helm hook only when the bundled Postgres is off
(see the annotations on that Job), so nothing otherwise orders the two. Waiting for the runner's
queue makes the dependency explicit rather than leaving it to scheduling order.

The post-deploy migrations Job name hashes this output, so keep its whitespace stable.
*/}}
{{- define "logfire.initContainers" -}}
{{- $ctx := .ctx -}}
{{- $serviceName := .serviceName -}}
{{- $userInit := (index $ctx.Values $serviceName | default dict).initContainers -}}
{{- $userNames := list -}}
{{- range $userInit -}}
  {{- $userNames = append $userNames .name -}}
{{- end -}}
{{- $trustedCa := include "logfire.trustedCa.enabled" (dict "ctx" $ctx "serviceName" $serviceName) -}}
{{- $devInit := and (include "logfire.dev.postgresEnabled" $ctx | eq "true") (not (has "check-db-ready" $userNames))
    (has $serviceName (list "logfire-backend" "logfire-backend-auth" "logfire-worker"
        "logfire-task-runner" "logfire-alert-runner" "logfire-dex" "logfire-backend-migrations"
        "logfire-backend-post-deploy-migrations" "logfire-ff-migrations" "logfire-ff-crud-api"
        "logfire-ff-maintenance-scheduler" "logfire-ff-maintenance-worker"
        "logfire-ff-compaction-worker" "logfire-ff-query-api" "logfire-ff-query-worker"
        "logfire-ff-ingest" "logfire-ff-ingest-processor" "logfire-ai-gateway"
        "logfire-remote-mcp" "logfire-fleet-control")) -}}
{{- $absurdInit := and (eq $serviceName "logfire-task-runner")
    (not (has "wait-for-absurd-schema" $userNames)) -}}
{{- if or $trustedCa $devInit $userInit $absurdInit -}}
initContainers:
{{- if $trustedCa }}
{{- $containerSecurityContext := include "logfire.containerSecurityContext"
    (dict "ctx" $ctx "serviceName" $serviceName) | fromJson }}
{{- $gateway := eq $serviceName "logfire-ai-gateway" }}
{{- $inClusterCa := and $gateway (include "logfire.inClusterTls.enabled" $ctx | eq "true") }}
{{- $baseFile := "/etc/ssl/certs/ca-certificates.crt" }}
{{- if $gateway }}
  {{- $baseFile = ternary "/etc/logfire/incluster-ca/ca.crt" "" $inClusterCa }}
{{- end }}

  - name: trusted-ca-bundle
    image: {{ include "logfire.platformImage" (dict "root" $ctx "imageName" (include "logfire.pythonImage" (dict "Values" $ctx.Values "key" "backendImage")) "serviceName" "logfire-backend") | quote }}
    imagePullPolicy: "{{ $ctx.Values.image.pullPolicy }}"
    command:
      - python
      - -c
      - |
        import glob
        paths = [{{ with $baseFile }}{{ . | quote }}, {{ end }}*sorted(glob.glob("/etc/logfire/trusted-ca-sources/*.crt"))]
        with open("/etc/logfire/trusted-ca/ca-bundle.crt", "wb") as bundle:
            for path in paths:
                with open(path, "rb") as source:
                    bundle.write(source.read() + b"\n")
    {{- include "logfire.resources" (dict "Values" $ctx.Values "serviceName" $serviceName)
        | nindent 4 }}
    {{- include "logfire.securityContext" $containerSecurityContext | nindent 4 }}
    volumeMounts:
      - name: logfire-trusted-ca-sources
        mountPath: /etc/logfire/trusted-ca-sources
        readOnly: true
      - name: logfire-trusted-ca
        mountPath: /etc/logfire/trusted-ca
      {{- if $inClusterCa }}
      {{- include "logfire.inClusterTls.caBundle.volumeMount"
          (dict "ctx" $ctx "mountPath" "/etc/logfire/incluster-ca") | nindent 6 }}
      {{- end }}
{{- end }}
{{- if $devInit }}

  - name: check-db-ready
    image: {{ include "logfire.devPostgres.image" $ctx }}
    command:
      - sh
      - -c
      - >-
        until pg_isready -h {{ (include "logfire.devPostgres.values" $ctx
            | fromJson).fullnameOverride }} -p 5432 -U postgres; do echo "Waiting for postgres..."; sleep 2; done
    {{- $waitSecurityContext := include "logfire.thirdPartyContainerSecurityContext"
        (dict "ctx" $ctx "identity" "postgres" "serviceName" "postgres-wait"
        "readOnlyRootFilesystem" true) | fromJson }}
    {{- include "logfire.securityContext" $waitSecurityContext | nindent 4 }}
{{- end }}
{{- if $absurdInit }}
{{- $containerSecurityContext := include "logfire.containerSecurityContext"
    (dict "ctx" $ctx "serviceName" $serviceName) | fromJson }}

  - name: wait-for-absurd-schema
    image: {{ include "logfire.platformImage" (dict "root" $ctx "imageName" (include "logfire.pythonImage" (dict "Values" $ctx.Values "key" "taskRunnerImage")) "serviceName" $serviceName) | quote }}
    imagePullPolicy: "{{ $ctx.Values.image.pullPolicy }}"
    command:
      - python
      - -c
      - |
        import os, time, psycopg

        dsn = os.environ["CRUD_PG_DSN"]
        while True:
            try:
                with psycopg.connect(dsn) as conn:
                    (queue_ready,) = conn.execute("SELECT to_regclass('absurd.t_default')").fetchone()
                if queue_ready:
                    break
                print("Waiting for the 'default' Absurd queue...", flush=True)
            except psycopg.OperationalError as exc:
                print(f"Waiting for postgres: {exc}", flush=True)
            time.sleep(2)
    env:
      - name: CRUD_PG_DSN
        valueFrom:
          secretKeyRef:
            name: {{ include "logfire.postgresSecretName" $ctx }}
            key: postgresDsn
      {{- with (include "logfire.trustedCa.env" (dict "ctx" $ctx "serviceName" $serviceName) | trim) }}
      {{- . | nindent 6 }}
      {{- end }}
    {{- include "logfire.securityContext" $containerSecurityContext | nindent 4 }}
    volumeMounts:
      {{- include "logfire.tmpVolumeMounts" $ctx | nindent 6 }}
      {{- with (include "logfire.trustedCa.volumeMount" (dict "ctx" $ctx "serviceName" $serviceName) | trim) }}
      {{- . | nindent 6 }}
      {{- end }}
{{- end }}
{{- with $userInit }}
{{ toYaml . | nindent 2 }}
{{- end }}
{{- end -}}
{{- end -}}

{{/*
The container lifecycle with a preStop hook that delays shutdown, so endpoint removal reaches the
load balancers before the process stops. It uses the native `sleep` action, so the image needs no
`sleep` binary. Kubernetes enables that action by default from 1.30. On older clusters, an image
that ships `container-probe` runs `container-probe sleep` in its place. Other images get no hook,
and the container stops as soon as Kubernetes sends SIGTERM.

Pass (dict "ctx" $ "seconds" N), and add "probe" true for an image that ships `container-probe`.
*/}}
{{- define "logfire.preStopSleep" -}}
{{- if semverCompare ">=1.30-0" .ctx.Capabilities.KubeVersion.Version -}}
lifecycle:
  preStop:
    sleep:
      seconds: {{ .seconds }}
{{- else if .probe -}}
lifecycle:
  preStop:
    exec:
      command: ["container-probe", "sleep", {{ .seconds | quote }}]
{{- end }}
{{- end -}}

{{/*
Standard ClusterIP Service for a Logfire HTTP/HTTPS workload.
Pass (dict "ctx" . "serviceName" $serviceName "port" 8003) and optional "targetPort", "portName" (default "http"),
"httpsTargetPort" (default "https"), or "noHttps" true.
*/}}
{{- define "logfire.clusterIpService" -}}
{{- $ctx := .ctx -}}
{{- $serviceName := .serviceName -}}
{{- $port := .port -}}
{{- $targetPort := .targetPort | default $port -}}
{{- $portName := .portName | default "http" -}}
apiVersion: v1
kind: Service
metadata:
  name: {{ $serviceName }}
  labels:
    {{- include "logfire.labels" $ctx | nindent 4 }}
    app.kubernetes.io/component: {{ $serviceName }}
  annotations:
    {{- include "logfire.serviceAnnotations" (dict "Values" $ctx.Values "serviceName" $serviceName) | nindent 4 }}
spec:
  selector:
    {{- include "logfire.selectorLabels" $ctx | nindent 4 }}
    app.kubernetes.io/component: {{ $serviceName }}
  ports:
  - port: {{ $port }}
    targetPort: {{ $targetPort }}
    name: {{ $portName | quote }}
  {{- if not .noHttps }}
  {{- include "logfire.inClusterTls.https.servicePort" (dict "ctx" $ctx "targetPort" (.httpsTargetPort | default "https")) | nindent 2 }}
  {{- end }}
  type: ClusterIP
{{- end -}}

{{/*
Standard Deployment metadata and top-level spec header (replicas, revisionHistoryLimit, optional strategy, selector).
Pass (dict "ctx" . "serviceName" $serviceName "secretSources" (list ...)) and optional "strategy" (dict ...).
*/}}
{{- define "logfire.deploymentHeader" -}}
{{- $ctx := .ctx -}}
{{- $serviceName := .serviceName -}}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $serviceName }}
  labels:
    {{- include "logfire.labels" $ctx | nindent 4 }}
    {{- include "logfire.workloadLabels" (dict "Values" $ctx.Values "serviceName" $serviceName) | nindent 4 }}
    app.kubernetes.io/component: {{ $serviceName }}
  annotations:
    {{- include "logfire.workloadAnnotations" (dict "Values" $ctx.Values "serviceName" $serviceName "secretSources" (.secretSources | default list)) | nindent 4 }}
spec:
  {{- include "logfire.replicas" (dict "Values" $ctx.Values "serviceName" $serviceName) | nindent 2 }}
  revisionHistoryLimit: {{ $ctx.Values.revisionHistoryLimit }}
  {{- with .strategy }}
  strategy:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "logfire.selectorLabels" $ctx | nindent 6 }}
      app.kubernetes.io/component: {{ $serviceName }}
{{- end -}}

{{/*
Standard pod template labels block (selectorLabels + podLabels + app.kubernetes.io/component).
Pass (dict "ctx" . "serviceName" $serviceName).
*/}}
{{- define "logfire.podLabelsBlock" -}}
{{- include "logfire.selectorLabels" .ctx }}
{{- include "logfire.podLabels" (dict "Values" .ctx.Values "serviceName" .serviceName) | nindent 0 }}
app.kubernetes.io/component: {{ .serviceName }}
{{- end -}}

{{/*
Standard volumeMounts shared by stateless workloads: /tmp, in-cluster CA bundle, trusted CA bundle,
and optional in-cluster server TLS cert mount (when "serverTls" is true).
Pass (dict "ctx" . "serviceName" $serviceName "serverTls" true).
*/}}
{{- define "logfire.standardVolumeMounts" -}}
{{- include "logfire.tmpVolumeMounts" .ctx }}
{{- with (include "logfire.inClusterTls.caBundle.volumeMount" (dict "ctx" .ctx "mountPath" "/etc/logfire/incluster-ca") | trim) }}
{{ . }}
{{- end }}
{{- with (include "logfire.trustedCa.volumeMount" (dict "ctx" .ctx "serviceName" .serviceName) | trim) }}
{{ . }}
{{- end }}
{{- if .serverTls }}
{{- with (include "logfire.inClusterTls.server.volumeMount" (dict "ctx" .ctx "mountPath" "/etc/tls") | trim) }}
{{ . }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Standard volumes matching `logfire.standardVolumeMounts`.
Pass (dict "ctx" . "serviceName" $serviceName "serverTls" true).
*/}}
{{- define "logfire.standardVolumes" -}}
{{- include "logfire.tmpVolume" .ctx }}
{{- with (include "logfire.inClusterTls.caBundle.volume" (dict "ctx" .ctx) | trim) }}
{{ . }}
{{- end }}
{{- with (include "logfire.trustedCa.volumes" (dict "ctx" .ctx "serviceName" .serviceName) | trim) }}
{{ . }}
{{- end }}
{{- if .serverTls }}
{{- with (include "logfire.inClusterTls.server.volume" (dict "ctx" .ctx "serviceName" .serviceName) | trim) }}
{{ . }}
{{- end }}
{{- end }}
{{- end -}}
