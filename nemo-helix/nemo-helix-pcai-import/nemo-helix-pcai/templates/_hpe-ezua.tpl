{{/*
HPE EZUA labels. Required for AIE Resource Management and Pod Health monitoring.
NOTE: the nemo-helix subchart's own pods do not get these - only resources this
wrapper creates. Check the Tools & Frameworks tile after install.
*/}}
{{- define "hpe-ezua.labels" -}}
hpe-ezua/app: {{ .Release.Name }}
hpe-ezua/type: vendor-service
{{- end }}
