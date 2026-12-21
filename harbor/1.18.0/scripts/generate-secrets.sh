#!/usr/bin/env bash
# Generate fresh credentials for the PCAI Harbor chart.
#
# The chart ships NO working credentials (the old demo admin password, DB
# passwords, secret key and registry password were removed and are rejected by
# templates/ezua/validate.yaml). Workloads fail closed until you supply values.
#
# Modes:
#   --mode secret (default, recommended)
#       Create the two Secrets the chart's default secretRefs expect:
#         harbor-core-credentials      key HARBOR_ADMIN_PASSWORD
#         harbor-registry-credentials  keys REGISTRY_PASSWD + REGISTRY_HTPASSWD
#       Pass --apply to create them with kubectl (also creates the namespace if
#       needed). Without --apply the Secret manifests are printed to stdout.
#       Requires htpasswd (apache2-utils) for the bcrypt registry htpasswd line.
#
#   --mode values
#       Print a values snippet using literal values instead of pre-created
#       Secrets (clears existingSecretAdminPassword and
#       registry.credentials.existingSecret, sets a strong admin password, a
#       16-char secretKey and a random internal DB password; the chart renders
#       the registry htpasswd secret itself). Pass with -f / paste into the
#       Import Framework form. Output contains live credentials - do not commit.
#
# The internal DB password is auto-generated/persisted by the chart when
# database.internal.password is empty (default), so you do not have to manage it
# unless you want a fixed value (values mode sets one).
#
# Usage:
#   bash scripts/generate-secrets.sh --namespace harbor --apply
#   bash scripts/generate-secrets.sh --namespace harbor > harbor-secrets.yaml
#   bash scripts/generate-secrets.sh --mode values --values-out harbor-values.yaml
#   bash scripts/generate-secrets.sh --mode secret --admin-password '<pw>' --registry-password '<pw>'
#   bash scripts/generate-secrets.sh --help

set -euo pipefail

NAMESPACE="harbor"
MODE="secret"
APPLY=0
ADMIN_PW=""
REG_PW=""
VALUES_OUT=""
REG_USER="harbor_registry_user"

usage() { sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --namespace|-n) NAMESPACE="${2:?--namespace needs a value}"; shift 2 ;;
    --mode) MODE="${2:?--mode needs a value}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --admin-password) ADMIN_PW="${2:?--admin-password needs a value}"; shift 2 ;;
    --registry-password) REG_PW="${2:?--registry-password needs a value}"; shift 2 ;;
    --values-out) VALUES_OUT="${2:?--values-out needs a file path}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "generate-secrets.sh: unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done

case "$MODE" in secret|values) ;; *) echo "generate-secrets.sh: --mode must be 'secret' or 'values'" >&2; exit 2 ;; esac
if [[ "$APPLY" == "1" && "$MODE" != "secret" ]]; then
  echo "generate-secrets.sh: --apply is only valid with --mode secret" >&2; exit 2
fi
[[ "$NAMESPACE" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || { echo "generate-secrets.sh: invalid --namespace '$NAMESPACE' (lowercase DNS label)" >&2; exit 2; }
if ! command -v python3 >/dev/null 2>&1; then
  echo "generate-secrets.sh: python3 is required" >&2; exit 1
fi
if [[ "$APPLY" == "1" ]] && ! command -v kubectl >/dev/null 2>&1; then
  echo "generate-secrets.sh: --apply needs kubectl on PATH" >&2; exit 1
fi

TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT

# Generate admin password (Harbor default policy: >=8 chars, upper/lower/digit/special) and
# registry password + secretKey; preserve caller-supplied passwords if given.
python3 - "$TMPDIR" "$ADMIN_PW" "$REG_PW" <<'PY'
import os
import secrets
import sys

tmpdir, admin_in, reg_in = sys.argv[1:4]

def strong_password(n=24):
    # Guarantee Harbor's default policy classes (upper, lower, digit, special).
    core = secrets.token_urlsafe(n)
    return "Aa1!" + core

admin_pw = admin_in or strong_password()
reg_pw = reg_in or ("Rr1!" + secrets.token_urlsafe(24))
if len(admin_pw) < 12:
    raise SystemExit("generate-secrets.sh: --admin-password must be at least 12 characters (Harbor password policy)")
if len(reg_pw) < 12:
    raise SystemExit("generate-secrets.sh: --registry-password must be at least 12 characters")
secret_key = secrets.token_hex(8)  # exactly 16 chars, as required by the chart
db_pw = "Db1!" + secrets.token_urlsafe(24)

with open(os.path.join(tmpdir, "admin.pw"), "w", encoding="utf-8") as fh:
    fh.write(admin_pw)
with open(os.path.join(tmpdir, "reg.pw"), "w", encoding="utf-8") as fh:
    fh.write(reg_pw)
with open(os.path.join(tmpdir, "secret.key"), "w", encoding="utf-8") as fh:
    fh.write(secret_key)
with open(os.path.join(tmpdir, "db.pw"), "w", encoding="utf-8") as fh:
    fh.write(db_pw)
PY
ADMIN_PW="$(cat "$TMPDIR/admin.pw")"
REG_PW="$(cat "$TMPDIR/reg.pw")"
SECRET_KEY="$(cat "$TMPDIR/secret.key")"
DB_PW="$(cat "$TMPDIR/db.pw")"

if [[ "$MODE" == "values" ]]; then
  cat > "$TMPDIR/values.yaml" <<EOF
# WARNING: this file contains live credentials - do not commit it.
# Harbor values snippet: literal mode (existingSecret values cleared).
# Pass with: helm upgrade --install harbor ./1.18.0 -n $NAMESPACE -f <this file>
existingSecretAdminPassword: ""
harborAdminPassword: "$ADMIN_PW"
existingSecretSecretKey: ""
secretKey: "$SECRET_KEY"
database:
  internal:
    password: "$DB_PW"
registry:
  credentials:
    existingSecret: ""
    username: "$REG_USER"
    password: "$REG_PW"
EOF
  echo "generate-secrets.sh: WARNING: output contains live credentials - do not commit it" >&2
  if [[ -n "$VALUES_OUT" ]]; then
    install -m 600 "$TMPDIR/values.yaml" "$VALUES_OUT"
    echo "generate-secrets.sh: wrote values snippet (mode 600) to $VALUES_OUT" >&2
  else
    cat "$TMPDIR/values.yaml"
  fi
  exit 0
fi

# ---- secret mode: needs bcrypt htpasswd for the registry ----
HTPASSWD_LINE=""
if command -v htpasswd >/dev/null 2>&1; then
  HTPASSWD_LINE="$(htpasswd -nbB "$REG_USER" "$REG_PW" | head -n1 | tr -d '\r\n')"
elif python3 -c 'import bcrypt' >/dev/null 2>&1; then
  HTPASSWD_LINE="$(HTPASSWD_LINE_PW="$REG_PW" HTPASSWD_LINE_USER="$REG_USER" python3 - <<'PY'
import os, bcrypt
pw = os.environ["HTPASSWD_LINE_PW"].encode()
user = os.environ["HTPASSWD_LINE_USER"]
print(f"{user}:{bcrypt.hashpw(pw, bcrypt.gensalt(rounds=10)).decode()}")
PY
)"
else
  echo "generate-secrets.sh: cannot generate the bcrypt registry htpasswd line: neither 'htpasswd' (apache2-utils) nor the python bcrypt module is available." >&2
  echo "  Install one and retry, or use '--mode values' (the chart renders the htpasswd secret itself), or create the Secret manually." >&2
  exit 1
fi
if [[ -z "$HTPASSWD_LINE" || "$HTPASSWD_LINE" != *':$2'* ]]; then
  echo "generate-secrets.sh: generated registry htpasswd line is not bcrypt ($2...); aborting." >&2
  exit 1
fi

cat > "$TMPDIR/secrets.yaml" <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: harbor-core-credentials
  namespace: $NAMESPACE
  labels:
    app.kubernetes.io/name: harbor
    app.kubernetes.io/component: core
    app.kubernetes.io/managed-by: generate-secrets
type: Opaque
stringData:
  HARBOR_ADMIN_PASSWORD: "$ADMIN_PW"
---
apiVersion: v1
kind: Secret
metadata:
  name: harbor-registry-credentials
  namespace: $NAMESPACE
  labels:
    app.kubernetes.io/name: harbor
    app.kubernetes.io/component: registry
    app.kubernetes.io/managed-by: generate-secrets
type: Opaque
stringData:
  REGISTRY_PASSWD: "$REG_PW"
  REGISTRY_HTPASSWD: '$HTPASSWD_LINE'
EOF

if [[ "$APPLY" == "1" ]]; then
  echo "generate-secrets.sh: applying Harbor credentials Secret(s) to namespace '$NAMESPACE'..." >&2
  kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl apply -f "$TMPDIR/secrets.yaml" >&2
  echo "generate-secrets.sh: applied. The chart's default secretRefs (harbor-core-credentials / harbor-registry-credentials) now resolve; install/upgrade the chart in namespace '$NAMESPACE'." >&2
  echo "generate-secrets.sh: keep the admin password and registry password somewhere safe; they are not printed here." >&2
else
  cat "$TMPDIR/secrets.yaml"
  echo "generate-secrets.sh: printed 2 Secret manifest(s) to stdout; apply with 'kubectl apply -f -' (or re-run with --apply)." >&2
fi
