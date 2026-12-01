{{- define "axolotl.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "axolotl.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name (include "axolotl.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "axolotl.labels" -}}
app: axolotl
app.kubernetes.io/name: {{ include "axolotl.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "axolotl.pvcName" -}}
{{ include "axolotl.fullname" . }}-data
{{- end -}}

{{- define "axolotl.hfSecret" -}}
{{- if .Values.huggingface.existingSecret -}}
{{ .Values.huggingface.existingSecret }}
{{- else -}}
{{ include "axolotl.fullname" . }}-hf
{{- end -}}
{{- end -}}

{{- define "axolotl.s3Secret" -}}
{{- if .Values.s3.existingSecret -}}
{{ .Values.s3.existingSecret }}
{{- else -}}
{{ include "axolotl.fullname" . }}-s3
{{- end -}}
{{- end -}}

{{- define "axolotl.mlisSecret" -}}
{{- if .Values.mlis.existingSecret -}}
{{ .Values.mlis.existingSecret }}
{{- else -}}
{{ include "axolotl.fullname" . }}-mlis
{{- end -}}
{{- end -}}
