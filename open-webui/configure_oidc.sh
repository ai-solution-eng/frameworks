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
#   ./configure_oidc.sh [--create-secret] [--namespace <ns>] [--endpoint <host>]
#                       [--kubeconfig <path>] [--proxy <url>] [--help]
#
# Options / environment:
#   --show              print the ua client's current redirect URIs and exit
#                       (read-only; makes no changes) - use to diagnose
#                       'Invalid parameter: redirect_uri'.
#   --remove            instead of adding, remove this --endpoint's callback from
#                       the ua client (e.g. to clean up a typo'd hostname you
#                       registered by mistake). Combine with --endpoint.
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
#   --kubeconfig <path> kubeconfig file for the cluster; exported as KUBECONFIG
#                       for the kubectl calls this script makes. Defaults to an
#                       already-exported $KUBECONFIG (or ~/.kube/config).
#   --proxy <url>       proxy URL used for BOTH kubectl and curl (exported as
#                       https_proxy/HTTPS_PROXY/all_proxy/ALL_PROXY), e.g.
#                       socks5://127.0.0.1:1080 for an SSH socks tunnel.
#                       Defaults to the already-exported https_proxy/HTTPS_PROXY
#                       (and ALL_PROXY). Needed when the API server/Keycloak are
#                       only reachable through a tunnel.
#
# NOTE: shell helpers such as a fish 'k' function that pass --kubeconfig and set
# https_proxy per call do NOT configure a script that spawns plain kubectl/curl.
# Either export KUBECONFIG and https_proxy in this shell, or pass
# --kubeconfig/--proxy (or run: env KUBECONFIG=... https_proxy=... ./configure_oidc.sh).
# The script preflights cluster reachability and prints the kubeconfig/proxy it saw.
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
SHOW_ONLY=0
REMOVE_ONLY=0
KUBECONFIG_OPT="${OPENWEBUI_KUBECONFIG:-}"
PROXY_URL="${OPENWEBUI_PROXY:-}"

usage() {
  sed -n '2,/^set -euo pipefail/p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --create-secret) CREATE_SECRET=1; shift ;;
    --show) SHOW_ONLY=1; shift ;;
    --remove) REMOVE_ONLY=1; shift ;;
    --namespace)
      [ "$#" -ge 2 ] || { echo "error: --namespace needs a value" >&2; exit 2; }
      NAMESPACE="$2"; shift 2 ;;
    --namespace=*) NAMESPACE="${1#--namespace=}"; shift ;;
  --endpoint)
    [ "$#" -ge 2 ] || { echo "error: --endpoint needs a value" >&2; exit 2; }
    ENDPOINT="$2"; shift 2 ;;
  --endpoint=*) ENDPOINT="${1#--endpoint=}"; shift ;;
    --kubeconfig)
      [ "$#" -ge 2 ] || { echo "error: --kubeconfig needs a value" >&2; exit 2; }
      KUBECONFIG_OPT="$2"; shift 2 ;;
    --kubeconfig=*) KUBECONFIG_OPT="${1#--kubeconfig=}"; shift ;;
    --proxy)
      [ "$#" -ge 2 ] || { echo "error: --proxy needs a value" >&2; exit 2; }
      PROXY_URL="$2"; shift 2 ;;
    --proxy=*) PROXY_URL="${1#--proxy=}"; shift ;;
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

# --- kubectl/curl transport: kubeconfig + proxy ------------------------------
if [ -n "$KUBECONFIG_OPT" ]; then
  [ -r "$KUBECONFIG_OPT" ] || { echo "error: --kubeconfig is not readable: $KUBECONFIG_OPT" >&2; exit 1; }
  export KUBECONFIG="$KUBECONFIG_OPT"
fi
if [ -n "$PROXY_URL" ]; then
  export https_proxy="$PROXY_URL" HTTPS_PROXY="$PROXY_URL" all_proxy="$PROXY_URL" ALL_PROXY="$PROXY_URL"
fi
KUBECTL_BIN="${KUBECTL:-kubectl}"

# Preflight: fail early with something actionable when kubectl cannot reach the
# cluster (e.g. a socks proxy or kubeconfig was only set for a shell helper).
PREFLIGHT_ERR="$(mktemp)"
if ! DOMAIN_NAME="$("$KUBECTL_BIN" get cm ezapp-manager-parameters -n ezapp-system -o jsonpath='{.data.DOMAIN_NAME}' 2>"$PREFLIGHT_ERR")" || [ -z "$DOMAIN_NAME" ]; then
  {
    echo "error: could not reach the cluster / read cm/ezapp-manager-parameters in ezapp-system."
    echo "  kubectl:    $KUBECTL_BIN"
    echo "  kubeconfig: ${KUBECONFIG:-$HOME/.kube/config (default)}"
    if [ -n "${https_proxy:-}${HTTPS_PROXY:-}${all_proxy:-}${ALL_PROXY:-}" ]; then
      echo "  proxy:      https_proxy=${https_proxy:-} HTTPS_PROXY=${HTTPS_PROXY:-} all_proxy=${all_proxy:-}"
    else
      echo "  proxy:      NONE - if the API server (e.g. 192.168.50.10:6443) is only reachable through an SSH tunnel, set one."
    fi
    echo "  kubectl:    $(tr '\n' ' ' < "$PREFLIGHT_ERR" | cut -c1-300)"
    echo
    echo "  A shell helper (e.g. fish k) that passes --kubeconfig and sets https_proxy per call does"
    echo "  not configure this script plain kubectl/curl. Pass --kubeconfig/--proxy, or export them:"
    echo "    ./configure_oidc.sh --kubeconfig \$HOME/SSH/G2/g2_kubeconfig.yaml --proxy socks5://127.0.0.1:1080 \\"
    echo "        --namespace <ns> --endpoint <host> --create-secret"
    echo "    # or: set -gx KUBECONFIG \$HOME/SSH/G2/g2_kubeconfig.yaml; set -gx https_proxy socks5://127.0.0.1:1080"
  } >&2
  rm -f "$PREFLIGHT_ERR"
  exit 1
fi
rm -f "$PREFLIGHT_ERR"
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
KEYCLOAK_ADMIN_PASSWORD=$("$KUBECTL_BIN" get secrets admin-pass -n keycloak -o jsonpath='{.data.password}' | base64 -d)
[ -n "$KEYCLOAK_ADMIN_PASSWORD" ] || { echo "error: could not read password from secret/keycloak/admin-pass" >&2; exit 1; }

# Get an admin access token. The password is URL-encoded and sent on stdin so it
# is not visible in the process list.
FORM=$(PW="$KEYCLOAK_ADMIN_PASSWORD" jq -rn 'env.PW as $p | "username=admin&password=\($p|@uri)&grant_type=password&client_id=admin-cli"')
ADMIN_TOKEN=$(printf '%s' "$FORM" | curl $CURL_TLS -fsS -X POST "$KEYCLOAK_URL/realms/master/protocol/openid-connect/token" \
    -H "Content-Type: application/x-www-form-urlencoded" --data-binary @- | jq -r '.access_token // empty')
[ -n "$ADMIN_TOKEN" ] || { echo "error: could not obtain Keycloak admin token" >&2; exit 1; }
printf 'header = "Authorization: Bearer %s"\n' "$ADMIN_TOKEN" > "$AUTH_CFG"

# Resolve the ua client (there can be more than one client with the same
# clientId in a realm; report that loudly instead of silently picking one).
CLIENTS_JSON="$TMPDIR/clients.json"
curl $CURL_TLS -fsS -K "$AUTH_CFG" \
     "$KEYCLOAK_URL/admin/realms/$REALM/clients?clientId=$CLIENT" > "$CLIENTS_JSON"
CLIENT_COUNT=$(jq 'length' "$CLIENTS_JSON")
[ "${CLIENT_COUNT:-0}" -ge 1 ] || { echo "error: Keycloak client '$CLIENT' not found in realm '$REALM'" >&2; exit 1; }
if [ "$CLIENT_COUNT" -gt 1 ]; then
  echo "warning: $CLIENT_COUNT clients with clientId '$CLIENT' in realm '$REALM' (ids: $(jq -r '.[].id' "$CLIENTS_JSON" | tr '\n' ' ')); using the first." >&2
fi
CLIENT_ID=$(jq -r '.[0].id // empty' "$CLIENTS_JSON")
[ -n "$CLIENT_ID" ] || { echo "error: could not resolve the internal id of client '$CLIENT'" >&2; exit 1; }

# Fetch the full client representation and keep the other fields intact.
curl $CURL_TLS -fsS -K "$AUTH_CFG" "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_ID" > "$CLIENT_JSON"

OIDC_CALLBACK_URL="https://$ENDPOINT/oauth/oidc/callback"

if [ "$SHOW_ONLY" = "1" ]; then
  echo "Client '$CLIENT' (realm $REALM, internal id $CLIENT_ID, matches: $CLIENT_COUNT)"
  echo "redirectUris currently registered:"
  jq -r '(.redirectUris // [])[]' "$CLIENT_JSON" | sed 's/^/  - /'
  if jq -e --arg cb "$OIDC_CALLBACK_URL" '(.redirectUris // []) | index($cb) != null' "$CLIENT_JSON" >/dev/null; then
    echo "expected callback: PRESENT ($OIDC_CALLBACK_URL)"
  else
    echo "expected callback: MISSING ($OIDC_CALLBACK_URL)"
  fi
  echo "post.logout.redirect.uris: $(jq -r '.attributes["post.logout.redirect.uris"] // "(unset)"' "$CLIENT_JSON")"
  exit 0
fi

# Get ua client secret for the OIDC client secret field.
CLIENT_SECRET=$(jq -r '.secret // empty' "$CLIENT_JSON")
[ -n "$CLIENT_SECRET" ] || { echo "error: client '$CLIENT' has no secret (is it a public client?)" >&2; exit 1; }

# Add the Open WebUI callback to the client redirect URIs without duplicating it.
if [ "$REMOVE_ONLY" = "1" ]; then
  jq --arg cb "$OIDC_CALLBACK_URL" '
    .redirectUris = ((.redirectUris // []) | map(select(. != $cb)))
  ' "$CLIENT_JSON" > "$CLIENT_NEW"
else
  jq --arg cb "$OIDC_CALLBACK_URL" '
    .redirectUris = ((.redirectUris // []) as $u
      | if ($u | index($cb)) then $u else ($u + [$cb]) end)
  ' "$CLIENT_JSON" > "$CLIENT_NEW"
fi

if cmp -s "$CLIENT_JSON" "$CLIENT_NEW"; then
  if [ "$REMOVE_ONLY" = "1" ]; then
    echo "Redirect URI was not registered on client '$CLIENT': $OIDC_CALLBACK_URL"
  else
    echo "Redirect URI already registered on client '$CLIENT': $OIDC_CALLBACK_URL"
  fi
else
  # PUT the full client representation so the client's other settings are preserved.
  curl $CURL_TLS -fsS -K "$AUTH_CFG" -X PUT \
    -H "Content-Type: application/json" --data-binary @"$CLIENT_NEW" \
    "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_ID"
  # Read the client back and prove the change landed (a 2xx PUT alone is not
  # proof; this list is what Keycloak matches on the authorize request).
  curl $CURL_TLS -fsS -K "$AUTH_CFG" "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_ID" > "$CLIENT_JSON"
  if [ "$REMOVE_ONLY" = "1" ]; then
    if jq -e --arg cb "$OIDC_CALLBACK_URL" '(.redirectUris // []) | index($cb) != null' "$CLIENT_JSON" >/dev/null; then
      echo "error: PUT succeeded but '$OIDC_CALLBACK_URL' is still in the client's redirectUris after re-read." >&2
      exit 1
    fi
    echo "Removed redirect URI from client '$CLIENT' (id $CLIENT_ID): $OIDC_CALLBACK_URL"
  else
    if ! jq -e --arg cb "$OIDC_CALLBACK_URL" '(.redirectUris // []) | index($cb) != null' "$CLIENT_JSON" >/dev/null; then
      echo "error: PUT succeeded but '$OIDC_CALLBACK_URL' is not in the client's redirectUris after re-read. Current redirectUris:" >&2
      jq -r '(.redirectUris // [])[]' "$CLIENT_JSON" | sed 's/^/  - /' >&2
      exit 1
    fi
    echo "Registered redirect URI on client '$CLIENT' (id $CLIENT_ID): $OIDC_CALLBACK_URL"
  fi
  echo "redirectUris now:"
  jq -r '(.redirectUris // [])[]' "$CLIENT_JSON" | sed 's/^/  - /'
fi

# --remove only edits the client; it never touches the Secret or prints values.
if [ "$REMOVE_ONLY" = "1" ]; then
  exit 0
fi

if [ "$CREATE_SECRET" = "1" ]; then
  # Write the secret to a private file so it is not passed on the kubectl argv.
  printf '%s' "$CLIENT_SECRET" > "$TMPDIR/client-secret"
  "$KUBECTL_BIN" create secret generic "$SECRET_NAME" -n "$NAMESPACE" \
    --from-file="$SECRET_KEY=$TMPDIR/client-secret" \
    --dry-run=client -o yaml | "$KUBECTL_BIN" apply -f -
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
