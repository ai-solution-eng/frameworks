#!/usr/bin/env bash
# Generate fresh Supabase credentials for the PCAI chart.
#
# The chart ships no working credentials. Every secret block must be supplied
# either through secretRef (default) or through literal values with secretRef:""
# (see values.yaml and templates/validate.yaml).
#
# Two modes:
#   --mode secret (default)  Create one Kubernetes Secret per block:
#                            <prefix>-jwt, <prefix>-db, <prefix>-analytics,
#                            <prefix>-smtp, <prefix>-dashboard, <prefix>-s3,
#                            <prefix>-realtime, <prefix>-meta, <prefix>-minio.
#                            Keys match secretRefKey defaults. Use --apply to
#                            apply them with kubectl (the default prefix
#                            "supabase" matches the chart's default secretRefs).
#   --mode values            Print a ready-to-use values snippet with secretRef:""
#                            and random literal credentials (for -f / pasting).
#
# Generated material:
#   - JWT signing secret (64 random bytes, base64) and HS256-signed anon +
#     service_role JWTs (5-year default expiry); signatures are verified
#     before anything is printed, and the payload roles/alg are checked.
#   - DB/SMTP/dashboard/MinIO passwords, S3 keyId+accessKey, Logflare
#     public/private tokens, Realtime SECRET_KEY_BASE, Postgres-Meta CRYPTO_KEY.
#   - SMTP username/S3 endpoint/etc. are placeholders - replace them for real
#     mail/external storage. SMTP is required by the chart only because GoTrue
#     references the secret keys at pod start; mail sending is disabled by
#     default (GOTRUE_EXTERNAL_EMAIL_ENABLED: "false").
#
# Never commit the output of --mode secret (without --apply) or --mode values:
# it contains live credentials. Treat it like any other Kubernetes Secret and
# apply/delete it from a secure location or pipe it straight into kubectl.
#
# Usage:
#   bash scripts/generate-secrets.sh --namespace supabase --apply
#   bash scripts/generate-secrets.sh --namespace supabase --secret-prefix supabase > secrets.yaml
#   bash scripts/generate-secrets.sh --mode values > values-secrets.yaml   # then -f values-secrets.yaml
#   bash scripts/generate-secrets.sh --secret-prefix myrel --apply --values-out myrel-secrets.yaml
#
# Rotating an existing deployment: generate with a NEW prefix (or delete and
# recreate the same Secrets), kubectl apply the Secrets, then restart the
# Supabase workloads (or helm upgrade). See PORTING.md "Credential rotation".

set -euo pipefail

NAMESPACE="supabase"
PREFIX="supabase"
MODE="secret"
APPLY=0
DAYS=1825
VALUES_OUT=""

usage() {
  sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --namespace|-n) NAMESPACE="${2:?--namespace needs a value}"; shift 2 ;;
    --secret-prefix) PREFIX="${2:?--secret-prefix needs a value}"; shift 2 ;;
    --mode) MODE="${2:?--mode needs a value}"; shift 2 ;;
    --days) DAYS="${2:?--days needs a value}"; shift 2 ;;
    --values-out) VALUES_OUT="${2:?--values-out needs a file path}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "generate-secrets.sh: unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done

case "$MODE" in secret|values) ;; *) echo "generate-secrets.sh: --mode must be 'secret' or 'values'" >&2; exit 2 ;; esac
if [[ "$APPLY" == "1" && "$MODE" != "secret" ]]; then
  echo "generate-secrets.sh: --apply is only valid with --mode secret" >&2; exit 2
fi
[[ "$PREFIX" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || { echo "generate-secrets.sh: invalid --secret-prefix '$PREFIX' (lowercase DNS label)" >&2; exit 2; }
[[ "$NAMESPACE" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || { echo "generate-secrets.sh: invalid --namespace '$NAMESPACE' (lowercase DNS label)" >&2; exit 2; }
[[ "$DAYS" =~ ^[0-9]+$ ]] || { echo "generate-secrets.sh: --days must be a positive integer" >&2; exit 2; }

if ! command -v python3 >/dev/null 2>&1; then
  echo "generate-secrets.sh: python3 is required (used for HS256 JWT signing/verification)" >&2; exit 1
fi
if [[ "$APPLY" == "1" ]] && ! command -v kubectl >/dev/null 2>&1; then
  echo "generate-secrets.sh: --apply needs kubectl on PATH" >&2; exit 1
fi

TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT

python3 - "$NAMESPACE" "$PREFIX" "$MODE" "$DAYS" "$TMPDIR" <<'PY'
import base64
import hashlib
import hmac
import json
import os
import secrets
import sys
import time

namespace, prefix, mode, days, tmpdir = sys.argv[1:6]
days = int(days)

def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")

def make_jwt(payload: dict, key: str) -> str:
    header = {"alg": "HS256", "typ": "JWT"}
    h = b64url(json.dumps(header, separators=(",", ":")).encode())
    p = b64url(json.dumps(payload, separators=(",", ":")).encode())
    sig = hmac.new(key.encode("utf-8"), f"{h}.{p}".encode("ascii"), hashlib.sha256).digest()
    return f"{h}.{p}.{b64url(sig)}"

def verify_jwt(token: str, key: str, role: str) -> None:
    h, p, s = token.split(".")
    expected = b64url(hmac.new(key.encode("utf-8"), f"{h}.{p}".encode("ascii"), hashlib.sha256).digest())
    if not hmac.compare_digest(s, expected):
        raise SystemExit("FATAL: generated JWT signature did not verify")
    header = json.loads(base64.urlsafe_b64decode(h + "=" * (-len(h) % 4)))
    payload = json.loads(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)))
    if header.get("alg") != "HS256" or payload.get("role") != role or payload.get("iss") != "supabase":
        raise SystemExit("FATAL: generated JWT header/payload failed verification")
    if payload.get("exp", 0) <= int(time.time()):
        raise SystemExit("FATAL: generated JWT is already expired")

now = int(time.time())
exp = now + days * 86400
jwt_secret = base64.b64encode(secrets.token_bytes(64)).decode("ascii")
anon_key = make_jwt({"role": "anon", "iss": "supabase", "iat": now, "exp": exp}, jwt_secret)
service_key = make_jwt({"role": "service_role", "iss": "supabase", "iat": now, "exp": exp}, jwt_secret)
verify_jwt(anon_key, jwt_secret, "anon")
verify_jwt(service_key, jwt_secret, "service_role")
print(f"generate-secrets.sh: HS256 anon/service_role JWTs signed and verified (expires {time.strftime('%Y-%m-%d', time.gmtime(exp))} UTC)", file=sys.stderr)

blocks = {
    "jwt": {"anonKey": anon_key, "serviceKey": service_key, "secret": jwt_secret},
    "db": {"password": secrets.token_urlsafe(24), "database": "postgres"},
    "analytics": {
        "publicAccessToken": secrets.token_urlsafe(24),
        "privateAccessToken": secrets.token_urlsafe(24),
    },
    "smtp": {
        "username": f"smtp-{secrets.token_hex(4)}@example.invalid",
        "password": secrets.token_urlsafe(24),
    },
    "dashboard": {
        "username": "supabase",
        "password": secrets.token_urlsafe(24),
        "openAiApiKey": "",
    },
    "s3": {"keyId": secrets.token_hex(16), "accessKey": secrets.token_hex(32)},
    "realtime": {"secretKeyBase": base64.b64encode(secrets.token_bytes(64)).decode("ascii")},
    "meta": {"cryptoKey": secrets.token_hex(32)},
    "minio": {"user": "supa-storage", "password": secrets.token_urlsafe(24)},
}

# ---- Kubernetes Secrets (one per block, keys match secretRefKey defaults) ----
docs = []
for block, data in blocks.items():
    lines = [
        "apiVersion: v1",
        "kind: Secret",
        "metadata:",
        f"  name: {prefix}-{block}",
        f"  namespace: {namespace}",
        "  labels:",
        "    app.kubernetes.io/name: supabase",
        "    app.kubernetes.io/managed-by: generate-secrets",
        f"    app.kubernetes.io/component: {block}",
        "type: Opaque",
        "stringData:",
    ]
    for k, v in data.items():
        lines.append(f"  {k}: {json.dumps(v)}")
    docs.append("\n".join(lines))
with open(os.path.join(tmpdir, "secrets.yaml"), "w", encoding="utf-8") as fh:
    fh.write("\n---\n".join(docs) + "\n")

# ---- values snippets ----
out = []
if mode == "secret":
    out.append(f"# Supabase values snippet: secretRef mode, prefix {prefix!r}, namespace {namespace!r}")
    out.append("# Generated by scripts/generate-secrets.sh. Contains no credentials.")
    out.append("# The Secrets referenced below are the ones created by --apply (or by")
    out.append("# applying the manifests this script printed).")
    out.append("secret:")
    for block in blocks:
        out.append(f"  {block}:")
        out.append(f'    secretRef: "{prefix}-{block}"')
else:
    out.append("# WARNING: this file contains live credentials - do not commit it.")
    out.append("# Supabase values snippet: literal values mode (secretRef cleared).")
    out.append("# Pass with: helm install <release> ./supabase -f <this file>")
    out.append("secret:")
    for block, data in blocks.items():
        out.append(f"  {block}:")
        out.append('    secretRef: ""')
        for k, v in data.items():
            out.append(f"    {k}: {json.dumps(v)}")
with open(os.path.join(tmpdir, "values.yaml"), "w", encoding="utf-8") as fh:
    fh.write("\n".join(out) + "\n")
PY

if [[ "$MODE" == "values" ]]; then
  echo "generate-secrets.sh: WARNING: output contains live credentials - do not commit it" >&2
  if [[ -n "$VALUES_OUT" ]]; then
    install -m 600 "$TMPDIR/values.yaml" "$VALUES_OUT"
    echo "generate-secrets.sh: wrote values snippet (mode 600) to $VALUES_OUT" >&2
  else
    cat "$TMPDIR/values.yaml"
  fi
  exit 0
fi

# secret mode
if [[ "$APPLY" == "1" ]]; then
  echo "generate-secrets.sh: applying $(grep -c '^kind: Secret' "$TMPDIR/secrets.yaml") Secret(s) to namespace '$NAMESPACE'..." >&2
  kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl apply -f "$TMPDIR/secrets.yaml" >&2
  echo "generate-secrets.sh: Secrets applied. Restart existing Supabase workloads to pick up rotated values." >&2
else
  cat "$TMPDIR/secrets.yaml"
  echo "generate-secrets.sh: printed $(grep -c '^kind: Secret' "$TMPDIR/secrets.yaml") Secret manifest(s) to stdout; apply with 'kubectl apply -f -' (or re-run with --apply)." >&2
fi

if [[ -n "$VALUES_OUT" ]]; then
  install -m 600 "$TMPDIR/values.yaml" "$VALUES_OUT"
  echo "generate-secrets.sh: wrote values snippet (mode 600) to $VALUES_OUT" >&2
elif [[ "$APPLY" == "1" || "$PREFIX" != "supabase" ]]; then
  echo "generate-secrets.sh: values snippet for secretRefs (save with --values-out):" >&2
  cat "$TMPDIR/values.yaml" >&2
fi
