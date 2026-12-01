#!/usr/bin/env bash
# Create the namespace and the secrets the chart expects, before import.
set -euo pipefail

NHX_NAMESPACE="${NHX_NAMESPACE:-nemo-helix}"
: "${NGC_API_KEY:?Set NGC_API_KEY first}"

kubectl create namespace "$NHX_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

# Image pull secret for nvcr.io. The username is the literal string $oauthtoken.
kubectl -n "$NHX_NAMESPACE" create secret docker-registry nvcrimagepullsecret \
  --docker-server=nvcr.io \
  --docker-username='$oauthtoken' \
  --docker-password="$NGC_API_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -

# NGC API secret. Name and key are both fixed by the chart:
# existingSecret: ngc-api, data key NGC_API_KEY.
kubectl -n "$NHX_NAMESPACE" create secret generic ngc-api \
  --from-literal=NGC_API_KEY="$NGC_API_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -

echo
echo "Done. Secrets in $NHX_NAMESPACE:"
kubectl -n "$NHX_NAMESPACE" get secret ngc-api nvcrimagepullsecret
echo
echo "Note: the Hugging Face token for gated weights (Llama) is NOT a Helm value."
echo "Register it as a platform secret after install, via the nemo CLI or the Secrets API."
