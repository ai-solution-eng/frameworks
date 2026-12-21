#!/bin/bash
# Configure Open WebUI OIDC for PCAI / HPE AI Essentials.
#
# Run this script from a terminal configured with the KUBECONFIG for the AIE
# environment. It reads the Keycloak admin password from the admin-pass Secret,
# registers the Open WebUI OIDC callback on the shared "ua" client in realm "UA",
# and prints the secret in the form the Open WebUI chart expects:
#   sso.oidc.clientExistingSecret / sso.oidc.clientExistingSecretKey  (preferred)
#   sso.oidc.clientSecret                                             (alternative)
#
# Usage:
#   ./configure_oidc.sh [--create-secret] [--namespace <ns>] [--endpoint <host>] [--help]
#
# Options / environment:
#   --create-secret     create or update the Kubernetes Secret
#                       "<ns>/open-webui-oidc" (key: client-secret) with the
#                       client secret, so the values never contain the secret.
#   --namespace <ns>    namespace of the Open WebUI release for the Secret
#                       (default: $OPENWEBUI_NAMESPACE or "open-webui").
#   --endpoint <host>   public hostname the Open WebUI release is served on
#                       (default: open-webui.$DOMAIN_NAME). A bare name without
#                       dots (e.g. openwebui-0-14-3) is expanded to
#                       <name>.$DOMAIN_NAME; a full FQDN is used as given. The
#                       registered callback is https://<endpoint>/oauth/oidc/callback.
#                       Use this when deploying alongside other Open WebUI releases.
#   OPENWEBUI_ENDPOINT  same as --endpoint (env fallback).
#   KEYCLOAK_CA_CERT    path to a CA bundle used to verify keycloak.<domain>.
#                       By default TLS verification is ON.
#   KEYCLOAK_INSECURE=1 explicit opt-in to curl -k (self-signed clusters without
#                       a CA bundle; prefer KEYCLOAK_CA_CERT).
#
# Required tools: kubectl, curl, jq.

set -euo pipefail

# Define the realm, client, and name of the virtual service for the AIE hosted app
REALM="UA"
CLIENT="ua"
DEFAULT_ENDPOINT_NAME="open-webui"
ENDPOINT="${OPENWEBUI_ENDPOINT:-}"
SECRET_NAME="open-webui-oidc"
SECRET_KEY="client-secret"
NAMESPACE="${OPENWEBUI_NAMESPACE:-open-webui}"
CREATE_SECRET=0

usage() {
  sed -n '2,/^set -euo pipefail/p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --create-secret) CREATE_SECRET=1; shift ;;
    --namespace)
      [ "$#" -ge 2 ] || { echo "error: --namespace needs a value" >&2; exit 2; }
      NAMESPACE="$2"; shift 2 ;;
    --namespace=*) NAMESPACE="${1#--namespace=}"; shift ;;
  --endpoint)
    [ "$#" -ge 2 ] || { echo "error: --endpoint needs a value" >&2; exit 2; }
    ENDPOINT="$2"; shift 2 ;;
  --endpoint=*) ENDPOINT="${1#--endpoint=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done

for tool in kubectl curl jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: '$tool' is required" >&2; exit 1; }
done

# TLS verification is on by default. KEYCLOAK_INSECURE=1 is an explicit opt-in to -k.
CURL_TLS=""
if [ "${KEYCLOAK_INSECURE:-0}" = "1" ]; then
  echo "warning: KEYCLOAK_INSECURE=1 - TLS certificate verification is disabled for this run" >&2
  CURL_TLS="-k"
elif [ -n "${KEYCLOAK_CA_CERT:-}" ]; then
  if [ ! -r "$KEYCLOAK_CA_CERT" ]; then
    echo "error: KEYCLOAK_CA_CERT is not readable: $KEYCLOAK_CA_CERT" >&2; exit 1
  fi
  CURL_TLS="--cacert $KEYCLOAK_CA_CERT"
fi

# Domain name for the AIE environment
DOMAIN_NAME=$(kubectl get cm ezapp-manager-parameters -n ezapp-system -o jsonpath='{.data.DOMAIN_NAME}')
[ -n "$DOMAIN_NAME" ] || { echo "error: could not read DOMAIN_NAME from cm/ezapp-manager-parameters in ezapp-system" >&2; exit 1; }
ENDPOINT="${ENDPOINT:-$DEFAULT_ENDPOINT_NAME}"
ENDPOINT="${ENDPOINT#https://}"
ENDPOINT="${ENDPOINT#http://}"
ENDPOINT="${ENDPOINT%%/*}"
[ -n "$ENDPOINT" ] || { echo "error: --endpoint resolves to an empty hostname" >&2; exit 1; }
# A bare name (no dot) is a VirtualService label on this domain; expand it.
case "$ENDPOINT" in
  *.*) ;;
  *) ENDPOINT="$ENDPOINT.$DOMAIN_NAME" ;;
esac
KEYCLOAK_URL="https://keycloak.$DOMAIN_NAME"

# Private scratch directory for tokens and client payloads (never on the command line).
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT
umask 077
AUTH_CFG="$TMPDIR/auth.cfg"
CLIENT_JSON="$TMPDIR/client.json"
CLIENT_NEW="$TMPDIR/client-new.json"

# Get the admin password from the Keycloak admin-pass Secret (never echo it).
KEYCLOAK_ADMIN_PASSWORD=$(kubectl get secrets admin-pass -n keycloak -o jsonpath='{.data.password}' | base64 -d)
[ -n "$KEYCLOAK_ADMIN_PASSWORD" ] || { echo "error: could not read password from secret/keycloak/admin-pass" >&2; exit 1; }

# Get an admin access token. The password is URL-encoded and sent on stdin so it
# is not visible in the process list.
FORM=$(PW="$KEYCLOAK_ADMIN_PASSWORD" jq -rn 'env.PW as $p | "username=admin&password=\($p|@uri)&grant_type=password&client_id=admin-cli"')
ADMIN_TOKEN=$(printf '%s' "$FORM" | curl $CURL_TLS -fsS -X POST "$KEYCLOAK_URL/realms/master/protocol/openid-connect/token" \
    -H "Content-Type: application/x-www-form-urlencoded" --data-binary @- | jq -r '.access_token // empty')
[ -n "$ADMIN_TOKEN" ] || { echo "error: could not obtain Keycloak admin token" >&2; exit 1; }
printf 'header = "Authorization: Bearer %s"\n' "$ADMIN_TOKEN" > "$AUTH_CFG"

# Get the internal client id for the ua client
CLIENT_ID=$(curl $CURL_TLS -fsS -K "$AUTH_CFG" \
                 "$KEYCLOAK_URL/admin/realms/$REALM/clients?clientId=$CLIENT" | jq -r '.[0].id // empty')
[ -n "$CLIENT_ID" ] || { echo "error: Keycloak client '$CLIENT' not found in realm '$REALM'" >&2; exit 1; }

# Fetch the full client representation and keep the other fields intact.
curl $CURL_TLS -fsS -K "$AUTH_CFG" "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_ID" > "$CLIENT_JSON"

# Get ua client secret for the OIDC client secret field.
CLIENT_SECRET=$(jq -r '.secret // empty' "$CLIENT_JSON")
[ -n "$CLIENT_SECRET" ] || { echo "error: client '$CLIENT' has no secret (is it a public client?)" >&2; exit 1; }

# Add the Open WebUI callback to the client redirect URIs without duplicating it.
OIDC_CALLBACK_URL="https://$ENDPOINT/oauth/oidc/callback"
jq --arg cb "$OIDC_CALLBACK_URL" '
  .redirectUris = ((.redirectUris // []) as $u
    | if ($u | index($cb)) then $u else ($u + [$cb]) end)
' "$CLIENT_JSON" > "$CLIENT_NEW"

if cmp -s "$CLIENT_JSON" "$CLIENT_NEW"; then
  echo "Redirect URI already registered on client '$CLIENT': $OIDC_CALLBACK_URL"
else
  # PUT the full client representation (with the appended redirect URI) so the
  # client's other settings are preserved.
  curl $CURL_TLS -fsS -K "$AUTH_CFG" -X PUT \
    -H "Content-Type: application/json" --data-binary @"$CLIENT_NEW" \
    "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_ID"
  echo "Registered redirect URI on client '$CLIENT': $OIDC_CALLBACK_URL"
fi

if [ "$CREATE_SECRET" = "1" ]; then
  # Write the secret to a private file so it is not passed on the kubectl argv.
  printf '%s' "$CLIENT_SECRET" > "$TMPDIR/client-secret"
  kubectl create secret generic "$SECRET_NAME" -n "$NAMESPACE" \
    --from-file="$SECRET_KEY=$TMPDIR/client-secret" \
    --dry-run=client -o yaml | kubectl apply -f -
  echo
  echo "Stored the client secret in Secret $NAMESPACE/$SECRET_NAME (key: $SECRET_KEY)."
else
  echo
  echo "# Copy this into the PCAI Helm Values (sso.oidc.clientSecret), or store it in"
  echo "# a Secret and use sso.oidc.clientExistingSecret instead (recommended):"
  echo "sso.oidc.clientSecret: \"$CLIENT_SECRET\""
fi

cat <<EOF

# --- Next steps (PCAI Helm Values) ------------------------------------------
# Preferred: reference an existing Secret (create it with --create-secret, or
#   kubectl -n $NAMESPACE create secret generic $SECRET_NAME --from-literal=$SECRET_KEY='<secret>')
sso:
  enabled: true
  enableSignup: true          # OIDC JIT; new users start pending unless groups map them
  enableRoleManagement: true
  oidc:
    enabled: true
    clientId: "$CLIENT"
    providerUrl: "http://keycloak.keycloak.svc.cluster.local/realms/$REALM/.well-known/openid-configuration"
    clientExistingSecret: "$SECRET_NAME"
    clientExistingSecretKey: "$SECRET_KEY"
    # clientSecret: "<secret>"   # alternative only when not using clientExistingSecret
  roleManagement:
    rolesClaim: "groups"
    allowedRoles: "*"          # "*" = any token with a groups claim; set exact Keycloak group value(s) to gate
    adminRoles: "admin"        # exact Keycloak group value(s) that become admin

# Note: the chart derives WEBUI_URL and OPENID_REDIRECT_URI from
# ezua.virtualService.endpoint; set it to "$ENDPOINT" and re-run this script
# if the endpoint changes.
EOF
