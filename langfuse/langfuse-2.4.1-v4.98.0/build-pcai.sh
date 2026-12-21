#!/usr/bin/env bash
# ================================================================
# Build langfuse-<chartver>-v<appver>.tgz for PCAI
#
# Current bundle: chart 2.4.1-pcai.1 / app 4.98.0, with sub-charts
# postgres 1.6.3, valkey 0.9.4 and seaweedfs 4.23.0. The script reads the
# versions from Chart.yaml and the directory it lives in, so no version
# strings are hard-coded; the output is <repo-root>/langfuse-<chart>-v<app>.tgz.
#
# WHY THIS SCRIPT EXISTS
#   The bundled SeaweedFS sub-chart calls Helm's fromToml function.
#   PCAI's Helm is too old to know it, and Helm parses EVERY template in an
#   enabled sub-chart - even ones whose conditions are false. So the install
#   fails before rendering anything:
#
#       Error: parse error at (langfuse/charts/s3/templates/shared/
#              security-configmap.yaml:21): function "fromToml" not defined
#
#   global.seaweedfs.enableSecurity defaults to false, so that template block
#   never actually executes. We only need it to PARSE, so the call is swapped
#   for dict(). Behaviour is unchanged.
#
# RE-RUN THIS whenever the SeaweedFS sub-chart version changes.
# ================================================================
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$CHART_DIR/.." && pwd)"
cd "$CHART_DIR"

# Chart.lock pins postgres/valkey/seaweedfs to HTTP chart repositories.
# 'helm dependency build' resolves against Chart.lock but needs the repositories
# registered by name, so add them (idempotent) first.
echo "==> helm repo add (idempotent)"
helm repo add groundhog2k https://groundhog2k.github.io/helm-charts/ >/dev/null 2>&1 || true
helm repo add valkey https://valkey-io.github.io/valkey-helm >/dev/null 2>&1 || true
helm repo add seaweedfs https://seaweedfs.github.io/seaweedfs/helm >/dev/null 2>&1 || true

echo "==> helm dependency build"
helm dependency build .

SW_TGZ="$(ls charts/seaweedfs-*.tgz 2>/dev/null | head -1)"
if [ -z "$SW_TGZ" ]; then
  echo "ERROR: no seaweedfs chart found in charts/" >&2
  exit 1
fi

echo "==> patching $SW_TGZ"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

tar xzf "$SW_TGZ" -C "$WORK"
F="$WORK/seaweedfs/templates/shared/security-configmap.yaml"

if grep -q ':= fromToml' "$F"; then
  python3 - "$F" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '{{- $securityConfig := fromToml (dig "data" "security.toml" "" $existing) }}'
new = ('{{- /* PATCHED for PCAI: fromToml needs a newer Helm than the platform ships.\n'
       '       global.seaweedfs.enableSecurity defaults to false, so this block\n'
       '       never executes; dict() keeps the template parseable. */}}\n'
       '  {{- $securityConfig := dict }}')
n = s.count(old)
if n != 1:
    sys.exit("ERROR: expected 1 fromToml call, found %d" % n)
open(p, "w").write(s.replace(old, new))
PY
  ( cd "$WORK" && tar czf "$CHART_DIR/$SW_TGZ" seaweedfs )
  echo "    patched"
else
  echo "    nothing to patch (already patched, or chart changed - verify!)"
fi

# ================================================================
# Patch 2: keep Istio from injecting a sidecar into the bucket-creation Job.
# Helm waits for post-install hooks, and a sidecar keeps the hook pod alive
# after the container exits, so the Job never completes and "helm --wait"
# blocks until the release times out and rolls back. The sub-chart exposes no
# pod annotations for this hook, hence the template patch.
# ================================================================
echo "==> patching $SW_TGZ (bucket-hook: no Istio sidecar)"
tar xzf "$SW_TGZ" -C "$WORK"
H="$WORK/seaweedfs/templates/shared/post-install-bucket-hook.yaml"

if grep -q 'sidecar.istio.io/inject' "$H"; then
  echo "    nothing to patch (already patched, or chart changed - verify!)"
else
  python3 - "$H" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '''spec:
  template:
    metadata:
      name: "{{ .Release.Name }}"
      labels:'''
new = '''spec:
  template:
    metadata:
      name: "{{ .Release.Name }}"
      annotations:
        # PATCHED for PCAI: without this, Istio sidecar injection keeps the hook pod
        # alive after the container exits, the Job never reports Complete, and
        # "helm --wait" blocks until the install times out and rolls back.
        sidecar.istio.io/inject: "false"
      labels:'''
n = s.count(old)
if n != 1:
    sys.exit("ERROR: bucket-hook anchor matched %d times (expected 1)" % n)
open(p, "w").write(s.replace(old, new))
PY
  ( cd "$WORK" && tar czf "$CHART_DIR/$SW_TGZ" seaweedfs )
  echo "    patched"
fi

# ================================================================
# Patch 3: render the SeaweedFS SFTP Secret only when SFTP is enabled.
#   Upstream guards templates/sftp/sftp-secret.yaml with
#   'or .Values.sftp.enabled .Values.allInOne.enabled', so the Secret - which
#   embeds a static upstream demo SSH host key - is rendered in all-in-one mode
#   even though the SFTP Deployment/Service are not (sftp.enabled=false).
#   Guard it on sftp.enabled only; SFTP stays off by default and the demo key
#   is never deployed. If you enable SFTP, replace that key.
# ================================================================
echo "==> patching $SW_TGZ (sftp-secret only when sftp.enabled)"
tar xzf "$SW_TGZ" -C "$WORK"
S="$WORK/seaweedfs/templates/sftp/sftp-secret.yaml"

if grep -q 'or .Values.sftp.enabled .Values.allInOne.enabled' "$S"; then
  python3 - "$S" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '{{- if or .Values.sftp.enabled .Values.allInOne.enabled }}'
new = '{{- if .Values.sftp.enabled }}'
if s.count(old) != 1:
    sys.exit("ERROR: sftp-secret guard matched %d times (expected 1)" % s.count(old))
open(p, "w").write(s.replace(old, new))
PY
  ( cd "$WORK" && tar czf "$CHART_DIR/$SW_TGZ" seaweedfs )
  echo "    patched"
else
  echo "    nothing to patch (already patched, or chart changed - verify!)"
fi

echo "==> helm package"
OUT="$(mktemp -d)"
helm package . -d "$OUT" >/dev/null
BUILT="$(ls "$OUT"/*.tgz | head -1)"

CV="$(grep -E '^version:' Chart.yaml | awk '{print $2}' | tr -d '"')"
AV="$(grep -E '^appVersion:' Chart.yaml | awk '{print $2}' | tr -d '"')"
FINAL="$REPO_ROOT/langfuse-${CV}-v${AV}.tgz"
mv "$BUILT" "$FINAL"

echo
echo "==> package: $FINAL"
echo "==> chart $CV / app $AV"
echo "==> bundled sub-charts:"
tar tzf "$FINAL" | grep '^[^/]*/charts/' | cut -d/ -f3 | sort -u | sed 's/^/    /'

echo
echo "==> verifying the bundled SeaweedFS patches are present"
CFG="$(tar tzf "$FINAL" | grep -m1 "/charts/seaweedfs/templates/shared/security-configmap.yaml$" || true)"
HOOK="$(tar tzf "$FINAL" | grep -m1 "/charts/seaweedfs/templates/shared/post-install-bucket-hook.yaml$" || true)"
if [ -z "$CFG" ] || [ -z "$HOOK" ]; then
  echo "    FAILED - could not find bundled SeaweedFS templates in $FINAL" >&2
  exit 1
fi
if tar xzOf "$FINAL" "$CFG" | grep -q ':= fromToml'; then
  echo "    FAILED - unpatched fromToml still present" >&2
  exit 1
fi
echo "    OK - no fromToml call"
if tar xzOf "$FINAL" "$HOOK" | grep -q 'sidecar.istio.io/inject: "false"'; then
  echo "    OK - bucket hook opts out of Istio injection"
else
  echo "    FAILED - bucket hook is not opted out of Istio sidecar injection" >&2
  exit 1
fi
SFTP="$(tar tzf "$FINAL" | grep -m1 "/charts/seaweedfs/templates/sftp/sftp-secret.yaml$" || true)"
if [ -n "$SFTP" ] && tar xzOf "$FINAL" "$SFTP" | grep -q 'or .Values.sftp.enabled .Values.allInOne.enabled'; then
  echo "    FAILED - sftp-secret guard not patched" >&2
  exit 1
fi
echo "    OK - SFTP secret only renders when sftp.enabled"
