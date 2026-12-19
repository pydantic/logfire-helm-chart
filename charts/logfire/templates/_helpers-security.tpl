{{/*
Pod and container SecurityContext helpers.
*/}}

{{- define "logfire.securityContext" -}}
{{- with . -}}
securityContext:
  {{- toYaml . | nindent 2 }}
{{- end -}}
{{- end -}}

{{/*
Merge the container SecurityContext layers with later layers winning:
1. the provided chart defaults;
2. the chart-wide `.Values.securityContext`;
3. the service's own `<service>.securityContext` value.

A layer value of `null` removes the field from the result, so a user can clear `runAsUser` or
`runAsGroup` for OpenShift or a policy-managed cluster, and can set `readOnlyRootFilesystem`
back to false. Returns JSON so callers can parse it with `fromJson`.
*/}}
{{- define "logfire.mergeSecurityContext" -}}
{{- $values := .ctx.Values -}}
{{- $merged := .defaults | default dict -}}
{{- $svcObj := $values -}}
{{- range splitList "." .serviceName -}}
  {{- if kindIs "map" $svcObj -}}
    {{- $svcObj = get $svcObj . | default dict -}}
  {{- else -}}
    {{- $svcObj = dict -}}
  {{- end -}}
{{- end -}}
{{- range $layer := list ($values.securityContext | default dict)
    ((get $svcObj "securityContext") | default dict) -}}
  {{- $merged = mergeOverwrite $merged (deepCopy $layer) -}}
  {{- range $key, $value := $layer -}}
    {{- if kindIs "invalid" $value -}}
      {{- $_ := unset $merged $key -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $merged | toJson -}}
{{- end -}}

{{/*
Chart-owned container SecurityContext. The defaults stay in the chart rather than in values, so an
upgrade that carries no service `securityContext` key still applies them.

The kubelet verifies `runAsNonRoot` against `runAsUser`, and a named image user cannot be
verified, so the chart pins each image's numeric identity. The Python, Fusionfire, bcache, and
gateway images run as uid/gid 1000; the frontend nginx image runs as uid/gid 33. The platform
contract tests keep the image `USER` and these numbers in step.
*/}}
{{- define "logfire.containerSecurityContext" -}}
{{- $serviceName := .serviceName -}}
{{- $id := 1000 -}}
{{- if eq $serviceName "logfire-frontend-service" -}}
  {{- $id = 33 -}}
{{- else if not (has $serviceName (list
    "logfire-backend" "logfire-backend-auth" "logfire-backend-migrations"
    "logfire-backend-post-deploy-migrations" "logfire-upgrade-check" "logfire-worker" "logfire-task-runner"
    "logfire-alert-runner" "logfire-remote-mcp" "logfire-ai-gateway" "logfire-fleet-control"
    "logfire-opamp" "logfire-ff-ingest"
    "logfire-ff-ingest-processor" "logfire-ff-query-api" "logfire-ff-query-worker"
    "logfire-ff-crud-api" "logfire-ff-maintenance-scheduler" "logfire-ff-maintenance-worker"
    "logfire-ff-compaction-worker" "logfire-ff-bcache" "logfire-ff-migrations")) -}}
  {{- fail
      (printf "logfire.containerImageIdentity: unknown chart-owned service %q; add its verified image identity"
      $serviceName) -}}
{{- end -}}
{{- $defaults := dict
    "runAsNonRoot" true
    "runAsUser" $id
    "runAsGroup" $id
    "allowPrivilegeEscalation" false
    "capabilities" (dict "drop" (list "ALL"))
    "seccompProfile" (dict "type" "RuntimeDefault")
    "readOnlyRootFilesystem" true -}}
{{- include "logfire.mergeSecurityContext" (dict "ctx" .ctx "serviceName" $serviceName
    "defaults" $defaults) -}}
{{- end -}}

{{/*
Bundled third-party container SecurityContext. `readOnlyRootFilesystem` stays off unless the
caller sets `.readOnlyRootFilesystem`, because an image may write outside its data volume. The
`.identity` names the image; the optional `.serviceName` selects the per-service
`<serviceName>.securityContext` override and defaults to the identity.

Each uid/gid was verified by running the image and reading its `USER` or its user database:
`redis` in `redis:7.2`, the Dex image `USER`, `rustfs` in `rustfs/rustfs:1.0.0`, `node` in
`maildev/maildev:3.0.0`, the collector image `USER`, `postgres` in `postgres:17`, and `curl_user`
in `curlimages/curl:8.12.1`.
*/}}
{{- define "logfire.thirdPartyContainerSecurityContext" -}}
{{- $identities := dict
    "logfire-redis" (list 999 999)
    "logfire-dex" (list 1001 1001)
    "rustfs" (list 10001 10001)
    "maildev" (list 1000 1000)
    "otel_collector" (list 10001 10001)
    "postgres" (list 999 999)
    "tls-wait" (list 101 102) -}}
{{- if not (hasKey $identities .identity) -}}
  {{- fail
      (printf "logfire.thirdPartyImageIdentity: unknown third-party image %q; add its verified image identity"
      .identity) -}}
{{- end -}}
{{- $identity := get $identities .identity -}}
{{- $defaults := dict
    "runAsNonRoot" true
    "runAsUser" (index $identity 0)
    "runAsGroup" (index $identity 1)
    "allowPrivilegeEscalation" false
    "capabilities" (dict "drop" (list "ALL"))
    "seccompProfile" (dict "type" "RuntimeDefault") -}}
{{- if .readOnlyRootFilesystem -}}
  {{- $_ := set $defaults "readOnlyRootFilesystem" true -}}
{{- end -}}
{{- include "logfire.mergeSecurityContext"
    (dict "ctx" .ctx "serviceName" (.serviceName | default .identity) "defaults" $defaults) -}}
{{- end -}}

{{/*
The chart-wide pod security context over a pod-level `RuntimeDefault` seccomp profile, so containers
the chart does not render, such as injected mesh sidecars, pass the `restricted` Pod Security level.
The bundled Redis reads `podSecurityContext` directly, so its pod template stays unchanged.
*/}}
{{- define "logfire.podSecurityContext" -}}
{{- mergeOverwrite (dict "seccompProfile" (dict "type" "RuntimeDefault"))
    (deepCopy (.Values.podSecurityContext | default dict)) | toJson -}}
{{- end -}}
