{{- define "ai-toolkit.hpe-ezua.labels" -}}
hpe-ezua/app: {{ .Release.Name | quote }}
hpe-ezua/component: {{ .Chart.Name | quote }}
hpe-ezua/type: vendor-service
{{- end -}}
