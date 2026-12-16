{{/*
HPE AI Essentials (ezua) labels.

hpe-ezua/app  - the EzAppConfig controller selects pods with this label to
                compute tile health. Must equal the release name.
hpe-ezua/type - classifies the pods as an imported vendor framework and
                enables resource-usage collection.

Both are required; without them the framework tile shows health "Unknown".
*/}}
{{- define "hpe-ezua.labels" -}}
hpe-ezua/app: {{ .Release.Name }}
hpe-ezua/type: vendor-service
{{- end }}
