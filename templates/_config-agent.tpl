{{/*
OpenTelemetry Collector configuration for the per-node agent (DaemonSet).
Receivers are added conditionally; pipelines always keep the OTLP receiver so
applications can send telemetry to the agent.
*/}}
{{- define "k8s-observability.agentConfig" -}}
{{- $a := .Values.otelAgent -}}
{{- $base := include "k8s-observability.otlpApiEndpoint" . -}}
extensions:
  health_check:
    endpoint: ${env:MY_POD_IP}:13133
  {{- if $a.logs.storeCheckpoints }}
  file_storage:
    directory: /var/lib/otelcol
  {{- end }}
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: ${env:MY_POD_IP}:{{ $a.ports.otlp }}
      http:
        endpoint: ${env:MY_POD_IP}:{{ $a.ports.otlpHttp }}
  {{- if $a.logs.enabled }}
  file_log:
    include:
      - /var/log/pods/*/*/*.log
    {{- $exclude := list }}
    {{- if not $a.logs.includeCollectorLogs }}
    {{- $exclude = append $exclude (printf "/var/log/pods/%s_%s-*_*/otel-agent/*.log" .Release.Namespace (include "k8s-observability.agent.fullname" .)) }}
    {{- end }}
    {{- range $a.logs.excludeNamespaces }}
    {{- $exclude = append $exclude (printf "/var/log/pods/%s_*/*/*.log" .) }}
    {{- end }}
    {{- with $exclude }}
    exclude:
      {{- range . }}
      - {{ . | quote }}
      {{- end }}
    {{- end }}
    include_file_name: false
    include_file_path: true
    start_at: {{ $a.logs.startAt | default "end" }}
    retry_on_failure:
      enabled: true
    operators:
      - id: container-parser
        type: container
        max_log_size: 102400
  {{- end }}
  {{- if $a.kubeletMetrics.enabled }}
  kubelet_stats:
    collection_interval: {{ $a.kubeletMetrics.interval }}
    auth_type: serviceAccount
    endpoint: ${env:K8S_NODE_IP}:10250
  {{- end }}
  {{- if $a.hostMetrics.enabled }}
  host_metrics:
    root_path: /hostfs
    collection_interval: {{ $a.hostMetrics.interval }}
    scrapers:
      cpu:
      load:
      memory:
      disk:
      network:
  {{- end }}
processors:
  memory_limiter:
    check_interval: 5s
    limit_percentage: 80
    spike_limit_percentage: 25
  batch:
    send_batch_size: 8192
    timeout: 5s
  resource/cluster:
    attributes:
      - key: k8s.cluster.name
        value: {{ .Values.clusterName | quote }}
        action: upsert
  {{- if $a.kubernetesAttributes.enabled }}
  k8s_attributes:
    filter:
      node_from_env_var: K8S_NODE_NAME
    passthrough: false
    pod_association:
      - sources:
          - from: resource_attribute
            name: k8s.pod.ip
      - sources:
          - from: resource_attribute
            name: k8s.pod.uid
      - sources:
          - from: connection
    extract:
      otel_annotations: true
      metadata:
        - k8s.namespace.name
        - k8s.pod.name
        - k8s.pod.uid
        - k8s.node.name
        - k8s.pod.start_time
        - k8s.deployment.name
        - k8s.replicaset.name
        - k8s.replicaset.uid
        - k8s.daemonset.name
        - k8s.daemonset.uid
        - k8s.job.name
        - k8s.job.uid
        - k8s.container.name
        - k8s.cronjob.name
        - k8s.statefulset.name
        - k8s.statefulset.uid
        - container.image.tags
        - container.image.name
        - container.id
        - k8s.cluster.uid
        - service.namespace
        - service.name
        - service.version
        - service.instance.id
      {{- if $a.kubernetesAttributes.extractAllPodLabels }}
      labels:
        - tag_name: $$1
          key_regex: (.*)
          from: pod
      {{- end }}
      {{- if $a.kubernetesAttributes.extractAllPodAnnotations }}
      annotations:
        - tag_name: $$1
          key_regex: (.*)
          from: pod
      {{- end }}
  {{- end }}
exporters:
  otlp_http/openobserve_logs:
    endpoint: {{ $base | quote }}
    encoding: {{ include "k8s-observability.otlpEncoding" . }}
    headers:
      Authorization: ${env:OO_AUTH}
      stream-name: {{ .Values.streams.logs | quote }}
  otlp_http/openobserve_metrics:
    endpoint: {{ $base | quote }}
    encoding: {{ include "k8s-observability.otlpEncoding" . }}
    headers:
      Authorization: ${env:OO_AUTH}
      stream-name: {{ .Values.streams.metrics | quote }}
  otlp_http/openobserve_traces:
    endpoint: {{ $base | quote }}
    encoding: {{ include "k8s-observability.otlpEncoding" . }}
    headers:
      Authorization: ${env:OO_AUTH}
      stream-name: {{ .Values.streams.traces | quote }}
service:
  extensions:
    - health_check
    {{- if $a.logs.storeCheckpoints }}
    - file_storage
    {{- end }}
  pipelines:
    logs:
      receivers:
        - otlp
        {{- if $a.logs.enabled }}
        - file_log
        {{- end }}
      processors:
        - memory_limiter
        {{- if $a.kubernetesAttributes.enabled }}
        - k8s_attributes
        {{- end }}
        - resource/cluster
        - batch
      exporters:
        - otlp_http/openobserve_logs
    metrics:
      receivers:
        - otlp
        {{- if $a.kubeletMetrics.enabled }}
        - kubelet_stats
        {{- end }}
        {{- if $a.hostMetrics.enabled }}
        - host_metrics
        {{- end }}
      processors:
        - memory_limiter
        {{- if $a.kubernetesAttributes.enabled }}
        - k8s_attributes
        {{- end }}
        - resource/cluster
        - batch
      exporters:
        - otlp_http/openobserve_metrics
    traces:
      receivers:
        - otlp
      processors:
        - memory_limiter
        {{- if $a.kubernetesAttributes.enabled }}
        - k8s_attributes
        {{- end }}
        - resource/cluster
        - batch
      exporters:
        - otlp_http/openobserve_traces
{{- end }}
