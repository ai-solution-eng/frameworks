# Weaviate

[Weaviate](https://weaviate.io) is a decentralised vector search engine.

Please visit the [official docs](https://weaviate.io/developers/weaviate/installation/kubernetes)
to learn how to install Weaviate on K8s using helm.

## Install

```bash
helm repo add weaviate https://weaviate.github.io/weaviate-helm
helm install my-weaviate weaviate/weaviate
```

## PCAI security hardening (required reading)

**Anonymous access is disabled and API-key authentication is enabled by
default.** A chart-managed Secret `weaviate-api-keys` is created and wired into
the Weaviate container:

- `authentication.anonymous_access.enabled: false` - unauthenticated requests are rejected.
- `apiKeyAuth.enabled: true` - injects `AUTHENTICATION_APIKEY_ENABLED=true`, `AUTHENTICATION_APIKEY_ALLOWED_KEYS` and `AUTHENTICATION_APIKEY_USERS` from `weaviate-api-keys`.
- `authorization.admin_list.enabled: true` with user `weaviate-api-key-admin` - the identity mapped to the generated key is a Weaviate admin, otherwise it could authenticate but do nothing.

On first install the chart generates a random 40-character key and stores it in
the Secret `weaviate-api-keys` (keys `AUTHENTICATION_APIKEY_ALLOWED_KEYS` and
`AUTHENTICATION_APIKEY_USERS`); the key is reused on upgrade through Helm
`lookup`, and the Secret carries `helm.sh/resource-policy: keep` so it survives
uninstall/reinstall. Retrieve the key after install:

```bash
kubectl -n <namespace> get secret weaviate-api-keys \
  -o jsonpath='{.data.AUTHENTICATION_APIKEY_ALLOWED_KEYS}' | base64 -d; echo
```

Send it on every REST/gRPC request, e.g.

```bash
curl -H "Authorization: Bearer $WEAVIATE_API_KEY" https://<ezua-endpoint>/v1/schema
```

The Python client takes the same value as its API-key credential
(`AuthApiKey(...)` / `auth_credentials=...`).

### Using an existing Secret (recommended for GitOps)

`lookup` cannot see the cluster when rendering with `helm template` / Argo CD,
so `apiKeyAuth.enabled: true` would generate a different key on every render.
Under GitOps, create the Secret yourself and point the chart at it:

```yaml
apiKeyAuth:
  enabled: true
  existingSecret: weaviate-api-keys   # must contain the two keys below
  users: weaviate-api-key-admin
```

The Secret must contain:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: weaviate-api-keys
stringData:
  AUTHENTICATION_APIKEY_ALLOWED_KEYS: "<long-random-key>"   # comma-separated for multiple keys
  AUTHENTICATION_APIKEY_USERS: "weaviate-api-key-admin"     # one user per key, or a single user for all
```

Keep `apiKeyAuth.users` in sync with `authorization.admin_list.users` (or your
RBAC policy): a key whose user is not authorized can authenticate but has no
permissions. Multiple keys must use the same user count as keys, or one shared
user.

### Choosing OIDC or custom API keys

- **OIDC:** set `authentication.oidc.enabled: true` and configure `issuer`,
  `client_id`, `username_claim`/`groups_claim`, then authorize the OIDC
  users/groups through `authorization` (`rbac` or `admin_list`). If you no
  longer want API-key auth, set `apiKeyAuth.enabled: false` and remove the
  API-key block from the config (`authentication.apikey` stays commented).
- **Your own API keys via env/envSecrets:** set `apiKeyAuth.enabled: false`
  first, then configure `AUTHENTICATION_APIKEY_ENABLED`,
  `AUTHENTICATION_APIKEY_ALLOWED_KEYS`, `AUTHENTICATION_APIKEY_USERS` under
  `env`/`envSecrets`. The chart refuses to render when both this block and
  `env`/`envSecrets` define `AUTHENTICATION_APIKEY_*`, to avoid duplicate env
  vars.
- `authorization.rbac.enabled` and `authorization.admin_list.enabled` are
  mutually exclusive in Weaviate; the chart fails closed if both are enabled.
- Do not set `authentication.anonymous_access.enabled: true` on a shared
  cluster: it removes the only access control in front of the API.

### Why there is no oauth2-proxy AuthorizationPolicy

Weaviate's endpoint is a REST (8080/80) and gRPC (50051) API consumed by SDKs
and services, not a browser UI. An Istio `oauth2-proxy` gate on the host would
break those non-browser clients and cannot protect the gRPC port. API-key/OIDC
authentication is the access control; keep the `ezua` endpoint limited to
intended consumers and restrict in-cluster access with NetworkPolicies where
needed. Note that the chart defaults `service.type` and `grpcService.type` to
`NodePort`; set both to `ClusterIP` if only the Istio gateway should reach
Weaviate.

### Upgrade note

Installations created before this hardening ran anonymously and had no
`weaviate-api-keys` Secret. On the first upgrade a key is generated and
enforced: requests without `Authorization: Bearer <key>` start returning 401.
Retrieve the key and update clients as part of the rollout, or pre-create the
Secret and use `apiKeyAuth.existingSecret` so you choose the key.

### Related generated secret

`weaviate-cluster-api-basic-auth` (basic-auth username/password used for
internal cluster API calls) is generated random by the chart and preserved on
upgrade through `lookup`; no static credential exists in values.
