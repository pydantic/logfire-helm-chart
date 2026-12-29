{{/*
Core chart naming, labels, workload metadata, environment, image, and pod spec helpers.
*/}}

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
{{- $attrs = mergeOverwrite $attrs (include "logfire.telemetry.resourceAttributes" .root | fromJson) -}}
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
JSON object mapping non-null env var names explicitly set in `<service>.env` to `true`. Templates
that emit chart-managed defaults for overridable env vars skip keys present here so user overrides
never produce duplicate container env entries.
Call with `(dict "Values" .Values "serviceName" $serviceName)`.
*/}}
{{- define "logfire.serviceEnvNames" -}}
{{- $env := get (get .Values .serviceName | default dict) "env" | default list -}}
{{- $names := dict -}}
{{- if kindIs "map" $env -}}
  {{- range $name, $value := $env -}}
    {{- if not (kindIs "invalid" $value) -}}
      {{- $_ := set $names $name true -}}
    {{- end -}}
  {{- end -}}
{{- else -}}
  {{- range $env -}}
    {{- if .name -}}
      {{- $_ := set $names .name true -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- toJson $names -}}
{{- end -}}

{{/*
Whether users may sign in with an email address and a password, as "true" or "false". The Logfire
sign-in page and Dex's password database both follow it. `logfire-dex.config.enablePasswordDB:
false` predates `auth.passwordLogin` and still turns password sign-in off.
*/}}
{{- define "logfire.passwordLoginEnabled" -}}
{{- $dexPasswordDB := dig "config" "enablePasswordDB" true
    (index .Values "logfire-dex" | default dict) -}}
{{- and (dig "passwordLogin" true (.Values.auth | default dict)) $dexPasswordDB | toString -}}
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

{{- define "logfire.hooksAnnotations" -}}
{{- range $key, $value := .Values.hooksAnnotations | default dict }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end -}}

{{- define "isPrometheusExporterEnabled" -}}
{{- $collector := (include "logfire.telemetry.collector" . | fromJson).config | default dict -}}
{{- $prom := index $collector "prometheus" -}}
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

{{- define "logfire.imageRef" -}}
{{- $image := .image | default dict -}}
{{- $repository := $image.repository | default .defaultRepository -}}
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
Secret annotations are copied for external secret reload controllers. Later sources win, and
per-workload annotations have final precedence.
*/}}
{{- define "logfire.workloadAnnotations" -}}
{{- $values := .Values -}}
{{- $ctx := dict "Values" $values -}}
{{- $merged := dict -}}
{{- range .secretSources | default list }}
  {{- $secret := dict -}}
  {{- if eq . "postgres" -}}
    {{- $secret = include "logfire.postgres.existingSecret" $ctx | fromJson -}}
  {{- else if eq . "redis" -}}
    {{- $secret = include "logfire.redis.existingSecret" $ctx | fromJson -}}
  {{- else if eq . "existing" -}}
    {{- $secret = get $values "existingSecret" | default dict -}}
  {{- else if eq . "gateway" -}}
    {{- $secret = include "logfire.aiGateway.existingSecret" $ctx | fromJson -}}
  {{- else if eq . "admin" -}}
    {{- $secret = include "logfire.admin.existingSecret" $ctx | fromJson -}}
  {{- end -}}
  {{- $gatewayOff := and (eq . "gateway") (not (include "logfire.aiGateway.enabled" $ctx)) -}}
  {{- if and (get $secret "enabled") (get $secret "annotations") (not $gatewayOff) -}}
    {{- $merged = mergeOverwrite $merged (get $secret "annotations") -}}
  {{- end -}}
{{- end -}}
{{- with (index $values .serviceName | default dict).annotations -}}
  {{- $merged = mergeOverwrite $merged . -}}
{{- end -}}
{{- with $merged -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.podAnnotations" -}}
{{- with dig "podAnnotations" dict (index .Values .serviceName | default dict) -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.workloadLabels" -}}
{{- with dig "labels" dict (index .Values .serviceName | default dict) -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.podLabels" -}}
{{- with dig "podLabels" dict (index .Values .serviceName | default dict) -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}

{{- define "logfire.serviceAnnotations" -}}
{{- with ((index .Values .serviceName | default dict).service | default dict).annotations -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}

{{/*
Effective `spec.trafficDistribution` for a non-headless Kubernetes Service, or empty string when
unset. Precedence (first non-nil entry wins):
1. Optional `override` dict (e.g. `haproxy.listeners.public.service`), when it sets a non-nil
   `trafficDistribution`.
2. Per-workload `<serviceName>.service.trafficDistribution`, when non-nil.
3. Chart-wide `service.trafficDistribution`.

Setting a more specific key to `""` explicitly opts that Service out of inherited defaults.
Setting it to `null` (or omitting it) inherits from the next level. Never call on headless
Services (`clusterIP: None`).
Pass (dict "Values" .Values "serviceName" $serviceName) and optional "override" (dict ...).
*/}}
{{- define "logfire.service.trafficDistribution" -}}
{{- $globalService := .Values.service | default dict -}}
{{- $val := "" -}}
{{- if and (kindIs "map" $globalService) (hasKey $globalService "trafficDistribution") (not (kindIs "invalid" (index $globalService "trafficDistribution"))) -}}
  {{- $val = index $globalService "trafficDistribution" -}}
{{- end -}}
{{- $workload := index .Values .serviceName | default dict -}}
{{- $svcCfg := (kindIs "map" $workload) | ternary (get $workload "service" | default dict) dict -}}
{{- if and (kindIs "map" $svcCfg) (hasKey $svcCfg "trafficDistribution") (not (kindIs "invalid" (index $svcCfg "trafficDistribution"))) -}}
  {{- $val = index $svcCfg "trafficDistribution" -}}
{{- end -}}
{{- $override := .override | default dict -}}
{{- if and (kindIs "map" $override) (hasKey $override "trafficDistribution") (not (kindIs "invalid" (index $override "trafficDistribution"))) -}}
  {{- $val = index $override "trafficDistribution" -}}
{{- end -}}
{{- $val | toString -}}
{{- end -}}

{{- define "logfire.migrationJobName" -}}
{{- if .ctx.Values.dev.deployPostgres -}}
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
Self-hosted deployments default the session-replay, visual-test, and source-map stores to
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
The `devPostgres` values, JSON encoded. A `--reuse-values` upgrade from a chart before 0.15.0
renders with the old release's values in place of this chart's defaults, so the block is
missing, or holds only the keys the user set. Every reader goes through here, so that upgrade
fails with this message wherever the render stops first.
*/}}
{{- define "logfire.devPostgres.values" -}}
{{- $devPostgres := .Values.devPostgres | default dict -}}
{{- range $key := list "fullnameOverride" "image" "auth" "initdb" "persistence" "podSecurityContext"
    "resources" -}}
  {{- if not (hasKey $devPostgres $key) -}}
    {{- fail
        (printf "dev.deployPostgres needs devPostgres.%s, a chart 0.15.0 default that a --reuse-values upgrade from an older chart does not carry. Upgrade with --reset-then-reuse-values, or pass your values file with -f."
        $key) -}}
  {{- end -}}
{{- end -}}
{{- $devPostgres | toJson -}}
{{- end -}}

{{/* The database wait init container runs the same image, so a mirrored image reaches both. */}}
{{- define "logfire.devPostgres.image" -}}
{{- include "logfire.imageRef" (dict "image" (include "logfire.devPostgres.values" .
    | fromJson).image) -}}
{{- end -}}

{{/*
Chart-owned init containers come first, then the service's own `initContainers`. A user init
container with the same name replaces `check-db-ready` or `wait-for-absurd-schema`.

`logfire-task-runner` drains the `default`, `transactional_emails`, and `notifications` Absurd
queues and exits 1 at startup when one is missing. Only `absurd.create_queue` creates the per-queue
tables, and `logfire-backend-migrations` calls it through `ensure_queues` right after it installs
the `absurd` schema (see `logfire_db.migrations.main`). Migrations are a Helm hook only when the
bundled Postgres is off (see the annotations on that Job), so nothing otherwise orders the two.
Waiting for the runner's queues makes the dependency explicit rather than leaving it to scheduling
order.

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
{{- $devInit := and $ctx.Values.dev.deployPostgres (not (has "check-db-ready" $userNames))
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
    image: '{{ $ctx.Values.image.repository | default "" }}{{ include "logfire.pythonImage"
        (dict "Values" $ctx.Values "key" "backendImage") }}:{{ include "logfire.serviceTag"
        (dict "Values" $ctx.Values "serviceName" "logfire-backend" "Chart" $ctx.Chart) }}'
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
    image: '{{ $ctx.Values.image.repository | default "" }}{{ include "logfire.pythonImage"
        (dict "Values" $ctx.Values "key" "taskRunnerImage") }}:{{ include "logfire.serviceTag"
        (dict "Values" $ctx.Values "serviceName" $serviceName "Chart" $ctx.Chart) }}'
    imagePullPolicy: "{{ $ctx.Values.image.pullPolicy }}"
    command:
      - python
      - -c
      - |
        import os, time, psycopg

        dsn = os.environ["CRUD_PG_DSN"]
        queues = ("default", "transactional_emails", "notifications")
        while True:
            try:
                with psycopg.connect(dsn) as conn:
                    missing = [
                        queue for queue in queues
                        if conn.execute("SELECT to_regclass(%s)", (f"absurd.t_{queue}",)).fetchone()[0] is None
                    ]
                if not missing:
                    break
                print(f"Waiting for Absurd queues: {', '.join(missing)}", flush=True)
            except psycopg.OperationalError as exc:
                print(f"Waiting for postgres: {exc}", flush=True)
            time.sleep(2)
    env:
      - name: CRUD_PG_DSN
        valueFrom:
          secretKeyRef:
            name: {{ include "logfire.postgresSecretName" $ctx }}
            key: postgresDsn
      {{- with (include "logfire.postgres.caBundle.env" (dict "ctx" $ctx "serviceName" $serviceName "skipOverrideCheck" true) | trim) }}
      {{- . | nindent 6 }}
      {{- end }}
    {{- include "logfire.securityContext" $containerSecurityContext | nindent 4 }}
    volumeMounts:
      {{- include "logfire.tmpVolumeMounts" $ctx | nindent 6 }}
      {{- with (include "logfire.postgres.caBundle.volumeMount" $ctx | trim) }}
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
  {{- with (include "logfire.service.trafficDistribution" (dict "Values" $ctx.Values "serviceName" $serviceName)) }}
  trafficDistribution: {{ . }}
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
optional PostgreSQL CA bundle (when "postgresCa" is true), and optional in-cluster server TLS cert
mount (when "serverTls" is true).
Pass (dict "ctx" . "serviceName" $serviceName "serverTls" true "postgresCa" true).
*/}}
{{- define "logfire.standardVolumeMounts" -}}
{{- include "logfire.tmpVolumeMounts" .ctx }}
{{- with (include "logfire.inClusterTls.caBundle.volumeMount" (dict "ctx" .ctx "mountPath" "/etc/logfire/incluster-ca") | trim) }}
{{ . }}
{{- end }}
{{- with (include "logfire.trustedCa.volumeMount" (dict "ctx" .ctx "serviceName" .serviceName) | trim) }}
{{ . }}
{{- end }}
{{- if .postgresCa }}
{{- with (include "logfire.postgres.caBundle.volumeMount" .ctx | trim) }}
{{ . }}
{{- end }}
{{- end }}
{{- if .serverTls }}
{{- with (include "logfire.inClusterTls.server.volumeMount" (dict "ctx" .ctx "mountPath" "/etc/tls") | trim) }}
{{ . }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Standard volumes matching `logfire.standardVolumeMounts`.
Pass (dict "ctx" . "serviceName" $serviceName "serverTls" true "postgresCa" true).
*/}}
{{- define "logfire.standardVolumes" -}}
{{- include "logfire.tmpVolume" .ctx }}
{{- with (include "logfire.inClusterTls.caBundle.volume" (dict "ctx" .ctx) | trim) }}
{{ . }}
{{- end }}
{{- with (include "logfire.trustedCa.volumes" (dict "ctx" .ctx "serviceName" .serviceName) | trim) }}
{{ . }}
{{- end }}
{{- if .postgresCa }}
{{- with (include "logfire.postgres.caBundle.volume" .ctx | trim) }}
{{ . }}
{{- end }}
{{- end }}
{{- if .serverTls }}
{{- with (include "logfire.inClusterTls.server.volume" (dict "ctx" .ctx "serviceName" .serviceName) | trim) }}
{{ . }}
{{- end }}
{{- end }}
{{- end -}}
