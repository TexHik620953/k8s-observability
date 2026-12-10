{{/*
Chart name (overridable).
*/}}
{{- define "k8s-observability.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Chart fullname. Components use their own names below; this helper is kept for
labels and future use.
*/}}
{{- define "k8s-observability.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Common labels (without app.kubernetes.io/name: it differs per component).
*/}}
{{- define "k8s-observability.commonLabels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Component names.
*/}}
{{- define "k8s-observability.openobserve.fullname" -}}
{{- if .Values.openobserve.fullnameOverride -}}
{{- .Values.openobserve.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else if contains "openobserve" .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-openobserve" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "k8s-observability.agent.fullname" -}}
{{- if .Values.otelAgent.fullnameOverride -}}
{{- .Values.otelAgent.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else if contains "otel-agent" .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-otel-agent" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "k8s-observability.cluster.fullname" -}}
{{- if .Values.otelCluster.fullnameOverride -}}
{{- .Values.otelCluster.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else if contains "otel-cluster" .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-otel-cluster" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Labels and selectors per component.
*/}}
{{- define "k8s-observability.openobserve.labels" -}}
{{ include "k8s-observability.commonLabels" . }}
app.kubernetes.io/name: openobserve
app.kubernetes.io/component: openobserve
{{- end -}}

{{- define "k8s-observability.openobserve.selectorLabels" -}}
app.kubernetes.io/name: openobserve
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: openobserve
{{- end -}}

{{- define "k8s-observability.agent.labels" -}}
{{ include "k8s-observability.commonLabels" . }}
app.kubernetes.io/name: otel-agent
app.kubernetes.io/component: agent
{{- end -}}

{{- define "k8s-observability.agent.selectorLabels" -}}
app.kubernetes.io/name: otel-agent
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: agent
{{- end -}}

{{- define "k8s-observability.cluster.labels" -}}
{{ include "k8s-observability.commonLabels" . }}
app.kubernetes.io/name: otel-cluster
app.kubernetes.io/component: cluster-collector
{{- end -}}

{{- define "k8s-observability.cluster.selectorLabels" -}}
app.kubernetes.io/name: otel-cluster
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: cluster-collector
{{- end -}}

{{/*
OpenObserve API base URL (without /api/<org>).
*/}}
{{- define "k8s-observability.otlpEndpoint" -}}
{{- if .Values.openobserveUrl -}}
{{- .Values.openobserveUrl | trimSuffix "/" -}}
{{- else if .Values.openobserve.enabled -}}
{{- printf "http://%s:%v" (include "k8s-observability.openobserve.fullname" .) .Values.openobserve.service.httpPort -}}
{{- else -}}
{{- fail "openobserve.enabled=false requires openobserveUrl (e.g. https://api.openobserve.ai)" -}}
{{- end -}}
{{- end -}}

{{/*
Full OTLP API base URL including /api/<org>. The otlp_http exporter appends
/v1/<signal> to this value.
*/}}
{{- define "k8s-observability.otlpApiEndpoint" -}}
{{- printf "%s/api/%s" (include "k8s-observability.otlpEndpoint" .) .Values.organization -}}
{{- end -}}

{{/*
OTLP HTTP encoding: proto (default) or json.
*/}}
{{- define "k8s-observability.otlpEncoding" -}}
{{- if not (has .Values.otlpEncoding (list "proto" "json")) -}}
{{- fail "otlpEncoding must be \"proto\" or \"json\"" -}}
{{- end -}}
{{- .Values.otlpEncoding -}}
{{- end -}}

{{/*
Secret with OpenObserve root credentials (created by the chart or existing).
*/}}
{{- define "k8s-observability.openobserve.rootSecretName" -}}
{{- .Values.auth.existingSecret | default (include "k8s-observability.openobserve.fullname" .) -}}
{{- end -}}

{{/*
Secret with the OO_AUTH header for collectors.
*/}}
{{- define "k8s-observability.otlpAuthSecretName" -}}
{{- .Values.auth.otlp.existingSecret | default (printf "%s-otlp-auth" .Release.Name | trunc 63 | trimSuffix "-") -}}
{{- end -}}

{{/*
Value of the OO_AUTH header. Fails when it cannot be derived safely.
*/}}
{{- define "k8s-observability.otlpAuthorization" -}}
{{- if .Values.auth.otlp.authorization -}}
{{- .Values.auth.otlp.authorization -}}
{{- else if .Values.auth.existingSecret -}}
{{- fail "auth.existingSecret is set, so auth.password is unknown: set auth.otlp.authorization or auth.otlp.existingSecret" -}}
{{- else -}}
{{- printf "Basic %s" (printf "%s:%s" .Values.auth.email .Values.auth.password | b64enc) -}}
{{- end -}}
{{- end -}}
