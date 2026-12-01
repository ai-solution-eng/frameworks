#!/usr/bin/env bash
# Render the wrapper chart, check the names the templates depend on, and package it.
# Needs: helm 3, and yq for the version check (skipped if yq is missing).
# No NGC access required - nemo-helix-0.10.0.tgz is already vendored in charts/.
set -euo pipefail

CHART="$(cd "$(dirname "$0")" && pwd)/nemo-helix-pcai"
RELEASE=nemo-helix
NS=nemo-helix
OUT=rendered.yaml
fail=0

command -v helm >/dev/null || { echo "helm not found"; exit 1; }

meta() { # read a scalar from Chart.yaml without needing yq
  sed -n "s/^$1:[[:space:]]*//p" "$CHART/Chart.yaml" | head -1 | tr -d '"'"'"' \r'
}

echo "== 1. chart version must be strict MAJOR.MINOR.PATCH =="
CHART_VERSION="$(meta version)"
if [[ "$CHART_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "  ok: $CHART_VERSION"
else
  echo "  FAIL: '$CHART_VERSION' - the AIE importer rejects build metadata"; fail=1
fi

echo "== 2. vendored subchart present and declared =="
VENDORED="$(ls "$CHART"/charts/nemo-helix-*.tgz 2>/dev/null | head -1 || true)"
if [ -z "$VENDORED" ]; then
  echo "  FAIL: charts/nemo-helix-*.tgz missing - the AIE importer does not run helm dependency build"; fail=1
else
  VENDORED_VERSION="$(basename "$VENDORED" .tgz | sed 's/^nemo-helix-//')"
  echo "  ok: vendored nemo-helix $VENDORED_VERSION"
  # Must also be declared in Chart.yaml or helm lint fails.
  DECLARED="$(awk '/^dependencies:/{d=1} d && /version:/{gsub(/[" \r]/,"",$2); print $2; exit}' "$CHART/Chart.yaml")"
  if [ -z "$DECLARED" ]; then
    echo "  FAIL: no dependencies: block in Chart.yaml - helm lint will fail"; fail=1
  elif [ "$DECLARED" != "$VENDORED_VERSION" ]; then
    echo "  FAIL: Chart.yaml declares nemo-helix $DECLARED but charts/ holds $VENDORED_VERSION"; fail=1
  else
    echo "  ok: declared version matches"
  fi
fi

echo "== 3. helm lint =="
helm lint "$CHART" || fail=1

echo "== 4. render =="
# Release name must be nemo-helix: values.yaml hardcodes service and PVC names
# derived from it.
helm template "$RELEASE" "$CHART" -n "$NS" > "$OUT"
echo "  rendered $(wc -l < "$OUT") lines to $OUT"

echo "== 5. names the templates depend on =="
check() { # description, pattern
  if grep -qE "$2" "$OUT"; then echo "  ok: $1"; else echo "  FAIL: $1 (no match for /$2/)"; fail=1; fi
}
check "Envoy service exists (auth backend)"      '^  name: nemo-helix-envoy$'
check "API service exists"                        '^  name: nemo-helix-api$'
check "shared PVC is nemo-helix-core-storage"     '^  name: nemo-helix-core-storage$'
check "VirtualService points at Envoy"            'host: nemo-helix-envoy\.nemo-helix\.svc\.cluster\.local'
check "PVC check job claims the right PVC"        'claimName: nemo-helix-core-storage'

echo "== 6. GPU execution profiles in the platform ConfigMap =="
check "gpu/default profile present"               'profile: default'
check "RTX Pro node selector present"             'NVIDIA-RTX-PRO-6000-Blackwell-Server-Edition'
check "H200 node selector present"                'NVIDIA-H200-NVL'

echo "== 7. things that should NOT be there =="
if grep -qE '^  name: nemo-helix-nemo-helix' "$OUT"; then
  echo "  FAIL: double-prefixed names - release name is not 'nemo-helix'"; fail=1
else
  echo "  ok: no double-prefixed names"
fi
if grep -q 'timeout: 0s' "$OUT"; then
  echo "  FAIL: timeout 0s is invalid"; fail=1
else
  echo "  ok: no 0s timeout"
fi

echo "== 8. platform admin =="
ADMIN="$(sed -n 's/^[[:space:]]*admin_email:[[:space:]]*//p' "$CHART/values.yaml" | head -1 | tr -d '"'"'"' \r')"
case "$ADMIN" in
  ""|*CHANGEME*|*example.com*)
    echo "  FAIL: admin_email is '$ADMIN'"
    echo "        Set it in $CHART/values.yaml under"
    echo "        nemo-helix.platformConfig.auth.admin_email, to the exact email you"
    echo "        log in to AIE with. Without it nobody gets PlatformAdmin in NeMo Helix."
    fail=1 ;;
  *) echo "  ok: $ADMIN" ;;
esac
# The EzAppConfig values block overrides chart values at import time, so it must
# not set admin_email as well or the placeholder there would win.
EZ="$(cd "$(dirname "$0")" && pwd)/ezappconfig-nemo-helix-template.yaml"
if [ -f "$EZ" ]; then
  if grep -q '^[[:space:]]*admin_email:' "$EZ"; then
    echo "  FAIL: the EzAppConfig also sets admin_email - remove that line,"
    echo "        values.yaml is the single source."
    fail=1
  else
    echo "  ok: EzAppConfig does not override admin_email"
  fi
fi

# Gate: every check above must pass before anything is packaged. This must stay
# AFTER the last check - a gate placed earlier silently packages later failures.
echo
if [ "$fail" -ne 0 ]; then
  echo "FAILED - nothing was packaged. Fix the above and re-run."
  echo "Rendered output is in $OUT"
  exit 1
fi

echo "== 9. package =="
rm -f "nemo-helix-pcai-$CHART_VERSION.tgz"
helm package "$CHART"
ls -lh "nemo-helix-pcai-$CHART_VERSION.tgz"
echo
echo "All checks passed. Import nemo-helix-pcai-$CHART_VERSION.tgz into AIE"
echo "(Tools & Frameworks -> Import Framework), using the values block from"
echo "ezappconfig-nemo-helix-template.yaml."
