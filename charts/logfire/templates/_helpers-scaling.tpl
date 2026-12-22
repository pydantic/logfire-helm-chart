{{/*
Sizing presets, replicas, HPA/autoscaling, PDB, resources, scheduling, and storage helpers.
*/}}

{{/*
Only sizing and portable availability keys are inherited from presets.
*/}}
{{- define "logfire.effectiveServiceValues" -}}
{{- $serviceName := .serviceName -}}
{{- $serviceValues := get .Values $serviceName | default dict | deepCopy -}}
{{- $resources := get $serviceValues "resources" -}}
{{- if and (kindIs "map" $resources) (or (hasKey $resources "cpu") (hasKey $resources "memory")) -}}
  {{- $limitsSpecified := hasKey $resources "limits" -}}
  {{- $requests := get $resources "requests" | default dict -}}
  {{- $limits := get $resources "limits" | default dict -}}
  {{- range $key := list "cpu" "memory" -}}
    {{- if hasKey $resources $key -}}
      {{- $value := get $resources $key -}}
      {{- $_ := unset $resources $key -}}
      {{- if not (hasKey $requests $key) -}}
        {{- $_ := set $requests $key $value -}}
      {{- end -}}
      {{- if not $limitsSpecified -}}
        {{- $_ := set $limits $key $value -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $resources "requests" $requests -}}
  {{- $_ := set $resources "limits" $limits -}}
{{- end -}}
{{- $merged := dict -}}
{{- with .Values.sizingPreset -}}
  {{- $presets := $.Values.sizingPresets | default dict -}}
  {{- if not (hasKey $presets .) -}}
    {{- fail (printf "Unknown sizingPreset %q. Valid presets: %s" .
        ((keys $presets | sortAlpha) | join ", ")) -}}
  {{- end -}}
  {{- $presetValues := get $presets . | default dict -}}
  {{- if and (eq . "large") (hasKey $presets "standard") -}}
    {{- $presetValues = mergeOverwrite (deepCopy (get $presets "standard"))
        (deepCopy $presetValues) -}}
  {{- end -}}
  {{- $presetServiceValues := get $presetValues $serviceName | default dict -}}
  {{- $presetHpaBehaviors := get $presetValues "hpaBehaviors" | default dict -}}
  {{- $presetHpaBehavior := get $presetHpaBehaviors $serviceName | default (get $presetValues "hpaBehavior") | default dict -}}
  {{- if and $presetHpaBehavior (hasKey $presetServiceValues "autoscaling") -}}
    {{- $presetServiceValues = deepCopy $presetServiceValues -}}
    {{- $autoscaling := get $presetServiceValues "autoscaling" | default dict -}}
    {{- $hpa := get $autoscaling "hpa" | default dict -}}
    {{- if and $hpa (not (hasKey $hpa "behavior")) -}}
      {{- $_ := set $hpa "behavior" (deepCopy $presetHpaBehavior) -}}
      {{- $_ := set $autoscaling "hpa" $hpa -}}
      {{- $_ := set $presetServiceValues "autoscaling" $autoscaling -}}
    {{- end -}}
  {{- end -}}
  {{- range $key := list "resources" "autoscaling" "pdb" "replicas" "maxQueryCostPerPod"
      "queryParallelism" "datafusionThreads" "datafusionTargetPartitions"
      "datafusionBatchSize" "ioThreads" "datafusionMemory" "recordBatchMemoryLimit"
      "maintenanceRecordBatchMemory" "spillToDiskQuota" "scratchVolume" "disk"
      "volumeClaimTemplates" "jobParallelism" "cpuConcurrency" "parquetSpoolThresholdBytes"
      "maxCompactionJobSizeBytes" "directFileBufferMaxBytes" "directFileSubmitConcurrency"
      "topologySpreadConstraints" "spreadAcrossZones" "spreadAcrossHosts" "sendingQueueBytes"
      "maxColdCompactionJobs" "closeoutSpread" "terminationGracePeriodSeconds" -}}
    {{- if hasKey $presetServiceValues $key -}}
      {{- $_ := set $merged $key (deepCopy (get $presetServiceValues $key)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $merged = mergeOverwrite $merged (deepCopy $serviceValues) -}}
{{- $merged | toJson -}}
{{- end -}}

{{/* Render spec.replicas only when no autoscaler is enabled for the workload. */}}
{{- define "logfire.replicas" -}}
{{- $serviceValues := include "logfire.effectiveServiceValues" . | fromJson -}}
{{- $autoscaling := get $serviceValues "autoscaling" | default dict -}}
{{- if not (or (dig "hpa" "enabled" false $autoscaling | toString | eq "true")
    (dig "keda" "enabled" false $autoscaling | toString | eq "true")) -}}
replicas: {{ dig "replicas" "1" $serviceValues }}
{{- end -}}
{{- end -}}

{{- define "logfire.autoscaler" }}
{{- $serviceName := .serviceName }}
{{- $serviceValues := include "logfire.effectiveServiceValues"
    (dict "Values" .root.Values "serviceName" $serviceName) | fromJson }}
{{- with $serviceValues.autoscaling }}
{{- $hpa := .hpa | default dict }}
{{- $hpaEnabled := dig "hpa" "enabled" false . | toString | eq "true" }}
{{- $kedaEnabled := dig "keda" "enabled" false . | toString | eq "true" }}
{{- range $key := list "cpuAverage" "memAverage" "extraMetrics" }}
  {{- if hasKey $serviceValues.autoscaling $key }}
    {{- fail
        (printf "%s.autoscaling.%s was removed in chart 0.15.0. Move it to %s.autoscaling.hpa.%s and set autoscaling.hpa.enabled=true."
        $serviceName $key $serviceName $key) }}
  {{- end }}
{{- end }}
{{- if and $hpaEnabled $kedaEnabled }}
  {{- fail
      (printf "Both HPA and KEDA are enabled for '%s'. Only one autoscaler should be enabled at a time to avoid conflicts."
      $serviceName) }}
{{- end }}
{{- $hasMetrics := or $hpa.cpuAverage $hpa.memAverage $hpa.extraMetrics }}
{{- if and $hpaEnabled (not $hasMetrics) }}
  {{- fail
      (printf "HPA is enabled for '%s', but no metrics are configured. Set autoscaling.hpa.cpuAverage, autoscaling.hpa.memAverage, or autoscaling.hpa.extraMetrics."
      $serviceName) }}
{{- end }}
{{- if and .minReplicas .maxReplicas (gt (int .minReplicas) (int .maxReplicas)) }}
  {{- fail
      (printf "autoscaling.minReplicas (%d) cannot be greater than autoscaling.maxReplicas (%d) for '%s'."
      (int .minReplicas) (int .maxReplicas) $serviceName) }}
{{- end }}
{{- $kind := has $serviceName (list "logfire-ff-ingest" "logfire-ff-bcache")
    | ternary "StatefulSet" "Deployment" }}
{{- if $hpaEnabled }}
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: {{ $serviceName }}
  labels:
    app.kubernetes.io/component: {{ $serviceName }}
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: {{ $kind }}
    name: {{ $serviceName }}
  minReplicas: {{ .minReplicas | default "1" }}
  maxReplicas: {{ .maxReplicas | default "2" }}
  {{- if $hasMetrics }}
  metrics:
  {{- range $name, $average := dict "cpu" $hpa.cpuAverage "memory" $hpa.memAverage }}
  {{- if $average }}
  - type: Resource
    resource:
      name: {{ $name }}
      target:
        type: Utilization
        averageUtilization: {{ $average }}
  {{- end }}
  {{- end }}
  {{- with $hpa.extraMetrics }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
  {{- end }}
  {{- with $hpa.behavior }}
  behavior:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- else if $kedaEnabled }}
---
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata:
  name: {{ $serviceName }}
  labels:
    app.kubernetes.io/component: {{ $serviceName }}
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: {{ $kind }}
    name: {{ $serviceName }}
  minReplicaCount: {{ .minReplicas | default "1" }}
  maxReplicaCount: {{ .maxReplicas | default "2" }}
  {{- with .keda.triggers }}
  triggers:
  {{- toYaml . | nindent 2 }}
  {{- end }}
{{- end }}
{{- end }}
{{- template "logfire.pdb" . }}
{{- end }}

{{- define "logfire.pdb" }}
{{- $root := .root }}
{{- $serviceName := .serviceName }}
{{- $serviceValues := include "logfire.effectiveServiceValues"
    (dict "Values" $root.Values "serviceName" $serviceName) | fromJson }}
{{- $pdb := hasKey . "pdb" | ternary .pdb $serviceValues.pdb | default dict }}
{{- if and (hasKey $pdb "minAvailable") (hasKey $pdb "maxUnavailable") }}
  {{- fail
      (printf "pdb.minAvailable and pdb.maxUnavailable are mutually exclusive for '%s'. Specify only one."
      $serviceName) }}
{{- end }}
{{- with $pdb }}
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ $serviceName }}
  labels:
    {{- include "logfire.labels" $root | nindent 4 }}
    app.kubernetes.io/component: {{ $serviceName }}
spec:
  {{- if hasKey . "maxUnavailable" }}
  maxUnavailable: {{ .maxUnavailable }}
  {{- end }}
  {{- if hasKey . "minAvailable" }}
  minAvailable: {{ .minAvailable }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "logfire.selectorLabels" $root | nindent 6 }}
      app.kubernetes.io/component: {{ $serviceName }}
{{- end }}
{{- end }}

{{- define "logfire.resources" -}}
{{- $serviceValues := include "logfire.effectiveServiceValues" . | fromJson -}}
{{- $resources := index $serviceValues "resources" | default dict -}}
{{- if $resources -}}
{{- if hasKey $resources "ephemeralStorageRequest" -}}
{{- fail
    (printf "resources.ephemeralStorageRequest is not supported for '%s'. Use resources.ephemeralStorage instead."
    .serviceName) -}}
{{- end -}}
{{- if hasKey $resources "ephemeralStorageLimit" -}}
{{- fail
    (printf "resources.ephemeralStorageLimit is not supported for '%s'. Use resources.ephemeralStorage instead."
    .serviceName) -}}
{{- end -}}
{{- $effectiveResources := include "logfire.effectiveResources" . | fromJson -}}
{{- $limits := get $resources "limits" | default dict -}}
{{- $usesFlatResources := or (hasKey $resources "cpu") (hasKey $resources "memory")
    (hasKey $resources "ephemeralStorage") (hasKey $resources "ephemeral-storage") -}}
{{- $renderLimits := or $usesFlatResources (not (empty $limits)) -}}
{{- $cpuRequest := get $effectiveResources "cpuRequest" -}}
{{- $memoryRequest := get $effectiveResources "memoryRequest" -}}
{{- $ephemeralStorageRequest := get $effectiveResources "ephemeralStorageRequest" -}}
{{- $cpuLimit := get $effectiveResources "cpuLimit" -}}
{{- $memoryLimit := get $effectiveResources "memoryLimit" -}}
{{- $ephemeralStorageLimit := get $effectiveResources "ephemeralStorageLimit" -}}
resources:
  requests:
    memory: {{ $memoryRequest }}
    cpu: {{ $cpuRequest }}
    {{- if $ephemeralStorageRequest }}
    ephemeral-storage: {{ $ephemeralStorageRequest }}
    {{- end }}
  {{- if $renderLimits }}
  limits:
    {{- if or $usesFlatResources (hasKey $limits "memory") }}
    memory: {{ $memoryLimit }}
    {{- end }}
    {{- if or $usesFlatResources (hasKey $limits "cpu") }}
    cpu: {{ $cpuLimit }}
    {{- end }}
    {{- if or (and $usesFlatResources $ephemeralStorageLimit) (hasKey $limits "ephemeral-storage")
        (hasKey $limits "ephemeralStorage") }}
    ephemeral-storage: {{ $ephemeralStorageLimit }}
    {{- end }}
  {{- end }}
{{- end -}}
{{- end -}}

{{/*
Component values win over defaultStorageClassName. A value of "-" renders storageClassName: "" to
disable dynamic provisioning.
*/}}
{{- define "logfire.storageClassName" -}}
{{- $storageClassName := get (.values | default dict) "storageClassName"
    | default .root.Values.defaultStorageClassName | default "" | toString -}}
{{- if eq $storageClassName "-" -}}
storageClassName: ""
{{- else if $storageClassName -}}
storageClassName: {{ $storageClassName | quote }}
{{- end -}}
{{- end -}}

{{- define "logfire.scratchVolume" -}}
{{- $root := .root -}}
- name: scratch-data
{{- if and .scratchVolume (get .scratchVolume "storage") }}
{{- with .scratchVolume }}
  ephemeral:
    volumeClaimTemplate:
      {{- with .labels }}
      metadata:
        labels:
          {{- toYaml . | nindent 10 }}
      {{- end }}
      spec:
        accessModes: [ "ReadWriteOnce" ]
        {{- include "logfire.storageClassName" (dict "root" $root "values" .) | nindent 8 }}
        resources:
          requests:
            storage: {{ .storage }}
{{- end }}
{{- else }}
  emptyDir: {}
{{- end -}}
{{- end -}}

{{/*
Optional preset and default topology spread constraints are appended only when the merged
user/preset list does not already contain the same topologyKey.
*/}}
{{- define "logfire.podScheduling" -}}
{{- $serviceValues := include "logfire.effectiveServiceValues" . | fromJson -}}
{{- $nodeSelector := merge (deepCopy ($serviceValues.nodeSelector | default dict))
    (.Values.nodeSelector | default dict) -}}
{{- $affinity := merge (deepCopy ($serviceValues.affinity | default dict))
    (.Values.affinity | default dict) -}}
{{- $tolerations := concat ($serviceValues.tolerations | default list)
    (.Values.tolerations | default list) -}}
{{- $constraints := concat ($serviceValues.topologySpreadConstraints | default list)
    (.Values.topologySpreadConstraints | default list) -}}
{{- $extra := list -}}
{{- if get $serviceValues "spreadAcrossZones" -}}
  {{- $selector := dict "matchLabels" (dict "app.kubernetes.io/component" .serviceName) -}}
  {{- range list "topology.kubernetes.io/zone" "kubernetes.io/hostname" -}}
    {{- $extra = append $extra (dict "maxSkew" 1 "topologyKey" . "whenUnsatisfiable"
        "ScheduleAnyway" "labelSelector" $selector) -}}
  {{- end -}}
{{- end -}}
{{- if get $serviceValues "spreadAcrossHosts" -}}
  {{- $selector := dict "matchLabels" (dict "app.kubernetes.io/component" .serviceName) -}}
  {{- $extra = append $extra (dict "maxSkew" 1 "topologyKey" "kubernetes.io/hostname"
      "whenUnsatisfiable" "ScheduleAnyway" "labelSelector" $selector) -}}
{{- end -}}
{{- range concat $extra (.defaultTopologySpreadConstraints | default list) -}}
  {{- $topologyKey := get . "topologyKey" -}}
  {{- $hasTopologyKey := false -}}
  {{- range $constraints -}}
    {{- if eq (get . "topologyKey") $topologyKey -}}
      {{- $hasTopologyKey = true -}}
    {{- end -}}
  {{- end -}}
  {{- if not $hasTopologyKey -}}
    {{- $constraints = append $constraints . -}}
  {{- end -}}
{{- end -}}
{{- $blocks := list -}}
{{- range list
    (list "nodeSelector" $nodeSelector)
    (list "affinity" $affinity)
    (list "tolerations" $tolerations)
    (list "topologySpreadConstraints" $constraints) -}}
  {{- if index . 1 -}}
    {{- $blocks = append $blocks (printf "%s:%s" (index . 0)
        (toYaml (index . 1) | nindent 2 | trimSuffix "\n")) -}}
  {{- end -}}
{{- end -}}
{{- join "\n" $blocks -}}
{{- end -}}
