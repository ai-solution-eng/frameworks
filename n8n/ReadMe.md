# N8N
## Testing
Tested with version 1.6, 1.9.1 and 1.11 of AIE
## Additional Notes
Note that n8n has a sustainable use license / fairecode license - not fully open source. Please use responsibly.

## Security (2026-12-21)
- No hardcoded credentials: the old `admin`/weak-default basic-auth pair, demo encryption key and commented DB password example were removed (treat the former values as compromised). Basic auth + `N8N_ENCRYPTION_KEY` are generated and persisted in `<release>-credentials`, or supplied through `n8n.existingSecret` (keys `basic-auth-user`, `basic-auth-password`, `encryption-key`). See `porting.md` for the generation/retrieval recipe and upgrade behaviour.
- Image pinned to `n8nio/n8n:2.50.17` (was `latest`); `Chart.yaml` appVersion 1.0.4 is stale metadata, not the image version.
- Platform SSO gate added: Istio AuthorizationPolicy in `istio-system` with the selector that matches the live gateway pods, `matchLabels: {istio: ingressgateway}`, provider `oauth2-proxy`, host `n8n.${DOMAIN_NAME}`, with a narrow webhook carve-out (`/webhook/*`, `/webhook-test/*`, `/webhook-waiting/*`) so external triggers keep working. Editor and REST API are gated.
- The tracked tarball `n8n-helm-chart.tar.gz` was rebuilt and verified against `helmchart/`.
