# Langflow (HPE Private Cloud AI)

PCAI packaging of [Langflow](https://github.com/langflow-ai/langflow). The current chart is
**`0.1.14-sso/`** (chart `0.1.14`, Langflow `1.14.1`): stock `langflowai/langflow:1.14.1` and
`langflowai/langflow-frontend:1.14.1` images, external/bundled PostgreSQL, Keycloak SSO loaded
at runtime from a ConfigMap (`files/sso/pcai_keycloak`, no custom image), platform CA trust,
optional corporate proxy, optional Langfuse tracing and an opt-in MCP/API-key machine door.

| What | Where |
|---|---|
| Install, values, prerequisites, SSO/JIT runbook, upgrade steps | [`0.1.14-sso/README.md`](0.1.14-sso/README.md) |
| Porting history, 1.13.0 → 1.14.1 compatibility evidence, security decisions | [`porting.md`](porting.md) |
| Packaged chart for PCAI Import Framework | `langflow-ide-0.1.14.tgz` |
| Logo | `logo.png` |

Older chart folders and tarballs (`0.1.1`–`0.1.5`, `0.1.10-sso`, `0.1.13-sso`, `1.10.0`) were
removed in 0.1.14; they remain in git history. The old `Dockerfile` (a 1.5.1 + weaviate custom
image) is gone too — the current chart needs no custom image.

## PCAI cluster prerequisites

### Trust bundle (`ezaf-root-ca`)

Langflow reaches platform endpoints (models via MLIS, MCP servers, Keycloak) over HTTPS
signed by the cluster CA. The chart mounts the merged `ezaf-root-ca` ConfigMap as a single
file (`/etc/ssl/certs/ezaf-ca-bundle.crt`) and points `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`
and `NODE_EXTRA_CA_CERTS` at it. If your cluster uses self-signed certificates and the bundle
has not been configured yet (once per cluster), confirm `useDefaultCAs: true` is set:

```bash
kubectl edit bundle ezaf-root-ca
```

```yaml
spec:
  sources:
  - useDefaultCAs: true
  - secret:
      key: ca.crt
      name: ingress-cert
  target:
    configMap:
      key: ezaf-root-ca.crt
```

`useDefaultCAs: true` is required so the bundle contains public roots as well as the cluster
CA; `SSL_CERT_FILE` replaces the default store rather than extending it, so a CA-only file
breaks outbound public HTTPS. The existing CA-bundle mount replaces the old "copy
ca-certificates.crt and override the whole `/etc/ssl/certs` directory" recipe (which broke on
the UBI 10 backend image).

### Secrets

The chart creates no Secrets; see [`0.1.14-sso/README.md`](0.1.14-sso/README.md#prerequisites-the-chart-does-not-create)
for `langflow-auth` (superuser password, Fernet `secret-key`, `nvidia-api-key`),
`langflow-postgres-auth` (bundled PostgreSQL) and the optional `langfuse-credentials`.
