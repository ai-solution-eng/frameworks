{{/*
HPE EZUA labels
*/}}
{{- define "hpe-ezua.labels" -}}
hpe-ezua/app: {{ .Release.Name }}
hpe-ezua/type: vendor-service
{{- end }}

{{/*
Secret that holds n8n credentials. either n8n.existingSecret or the
chart-managed <release>-credentials Secret.
*/}}
{{- define "n8n.secretName" -}}
{{- if .Values.n8n.existingSecret -}}
{{- .Values.n8n.existingSecret -}}
{{- else -}}
{{- printf "%s-credentials" .Release.Name -}}
{{- end -}}
{{- end -}}

{{/*
Resolve one credential value, stable across upgrades:
  1. explicit value from values (migration/back-compat), else
  2. value already stored in the chart-managed Secret, else
  3. legacy value read from the live Deployment env (smooth upgrade of an
     install whose credentials used to live in plaintext env), else
  4. fallback (non-secret defaults such as the username) or random.
lookup is empty under 'helm template', which is fine: the chart still renders.
*/}}
{{- define "n8n.resolveCredential" -}}
{{- $root := .root -}}
{{- $key := .key -}}
{{- $envName := .envName -}}
{{- $explicit := .explicit | default "" -}}
{{- $fallback := .fallback | default "" -}}
{{- $length := .length | default 24 -}}
{{- if $explicit -}}
{{- $explicit -}}
{{- else -}}
{{- $stored := "" -}}
{{- $secretName := printf "%s-credentials" $root.Release.Name -}}
{{- $secret := lookup "v1" "Secret" $root.Release.Namespace $secretName -}}
{{- if and $secret $secret.data (hasKey $secret.data $key) -}}
{{- $stored = index $secret.data $key | b64dec -}}
{{- end -}}
{{- if not $stored -}}
{{- $deploy := lookup "apps/v1" "Deployment" $root.Release.Namespace $root.Release.Name -}}
{{- if $deploy -}}
{{- range $c := (index $deploy.spec.template.spec "containers") -}}
{{- range $e := ($c.env | default list) -}}
{{- if eq $e.name $envName -}}
{{- $stored = $e.value | default "" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $stored -}}
{{- $stored -}}
{{- else if $fallback -}}
{{- $fallback -}}
{{- else -}}
{{- randAlphaNum $length -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "n8n.basicAuthUser" -}}
{{- include "n8n.resolveCredential" (dict "root" . "key" "basic-auth-user" "envName" "N8N_BASIC_AUTH_USER" "explicit" .Values.n8n.basicAuth.user "fallback" "admin") -}}
{{- end -}}

{{- define "n8n.basicAuthPassword" -}}
{{- include "n8n.resolveCredential" (dict "root" . "key" "basic-auth-password" "envName" "N8N_BASIC_AUTH_PASSWORD" "explicit" .Values.n8n.basicAuth.password "length" 24) -}}
{{- end -}}

{{- define "n8n.encryptionKey" -}}
{{- include "n8n.resolveCredential" (dict "root" . "key" "encryption-key" "envName" "N8N_ENCRYPTION_KEY" "explicit" .Values.n8n.encryptionKey "length" 32) -}}
{{- end -}}
