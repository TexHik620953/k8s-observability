{{/*
OpenTelemetry Collector configuration for the cluster-level collector.
Reads Kubernetes events and cluster metrics from the API server. There is
exactly one replica, so no leader election is needed.
*/}}
{{- define "k8s-observability.clusterConfig" -}}
{{- $c := .Values.otelCluster -}}
{{- $base := include "k8s-observability.otlpApiEndpoint" . -}}
extensions:
  health_check:
    endpoint: ${env:MY_POD_IP}:13133
receivers:
  {{- if $c.events.enabled }}
  k8sobjects:
    objects:
      - name: events
        mode: watch
        group: events.k8s.io
        exclude_watch_type:
          - DELETED
  {{- end }}
  {{- if $c.clusterMetrics.enabled }}
  k8s_cluster:
    collection_interval: {{ $c.clusterMetrics.interval }}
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
exporters:
  {{- if $c.events.enabled }}
  otlp_http/openobserve_events:
    endpoint: {{ $base | quote }}
    encoding: {{ include "k8s-observability.otlpEncoding" . }}
    headers:
      Authorization: ${env:OO_AUTH}
      stream-name: {{ .Values.streams.events | quote }}
  {{- end }}
  {{- if $c.clusterMetrics.enabled }}
  otlp_http/openobserve_metrics:
    endpoint: {{ $base | quote }}
    encoding: {{ include "k8s-observability.otlpEncoding" . }}
    headers:
      Authorization: ${env:OO_AUTH}
      stream-name: {{ .Values.streams.metrics | quote }}
  {{- end }}
service:
  extensions:
    - health_check
  pipelines:
    {{- if $c.events.enabled }}
    logs:
      receivers:
        - k8sobjects
      processors:
        - memory_limiter
        - resource/cluster
        - batch
      exporters:
        - otlp_http/openobserve_events
    {{- end }}
    {{- if $c.clusterMetrics.enabled }}
    metrics:
      receivers:
        - k8s_cluster
      processors:
        - memory_limiter
        - resource/cluster
        - batch
      exporters:
        - otlp_http/openobserve_metrics
    {{- end }}
{{- end }}
