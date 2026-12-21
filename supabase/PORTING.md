# Porting guide

All services, except minio for S3 backend, are deployed.

Added virtual service for supabase

```yaml
ezua:
  virtualService:
    endpoint: "supabase.${DOMAIN_NAME}"
```

Added auth policy and virtual service for supabase.

Updated values.yaml with the following:
```yaml
environment:
  studio:
    SUPABASE_PUBLIC_URL: https://supabase.${DOMAIN_NAME}
```

Update auth section in values.yaml to use Keycloak for authentication.

> Please note, internal services still use JWT for authentication. The chart no
> longer ships a JWT secret/tokens or any other working credential; supply your
> own via `secretRef` (default) or generated literal values - see "Credentials"
> below. Never commit generated credentials.

```yaml
environment:
  auth:
    API_EXTERNAL_URL: https://supabase.${DOMAIN_NAME}/auth
    GOTRUE_SITE_URL: https://supabase.${DOMAIN_NAME}
    GOTRUE_EXTERNAL_KEYCLOAK_ENABLED: "true"
    GOTRUE_EXTERNAL_KEYCLOAK_CLIENT_ID: "${OIDC_CLIENT_ID}"
    GOTRUE_EXTERNAL_KEYCLOAK_SECRET: "${OIDC_CLIENT_SECRET}"
    GOTRUE_EXTERNAL_KEYCLOAK_URL: "https://keycloak.${DOMAIN_NAME}/realms/UA"
    GOTRUE_EXTERNAL_KEYCLOAK_REDIRECT_URI: "https://supabase.${DOMAIN_NAME}/auth/v1/callback"
```

Added hpe-ezua.labels to the template and updated selectorLabels with it.
[_helpers.tpl](./templates/_helpers.tpl) Line 51: `{{ include "hpe-ezua.labels" . }}`

If enabled, Keycloak needs callback URL configured. Run `./configure_oidc.sh` to
configure it (it prints the `clientSecret` to paste into the values/import form).

## Credentials (security hardening)

### What ships in the chart

**No working credentials ship in the chart.** Every credential block in
`values.yaml` is empty and defaults to a `secretRef` pointing at a pre-existing
Kubernetes Secret in the release namespace:

| Block | Default `secretRef` | Keys (see `secretRefKey`) |
|---|---|---|
| `secret.jwt` | `supabase-jwt` | `anonKey`, `serviceKey`, `secret` |
| `secret.db` | `supabase-db` | `password`, `database` |
| `secret.analytics` | `supabase-analytics` | `publicAccessToken`, `privateAccessToken` |
| `secret.smtp` | `supabase-smtp` | `username`, `password` |
| `secret.dashboard` | `supabase-dashboard` | `username`, `password`, `openAiApiKey` (optional - key may be omitted/empty) |
| `secret.s3` | `supabase-s3` | `keyId`, `accessKey` |
| `secret.realtime` | `supabase-realtime` | `secretKeyBase` |
| `secret.meta` | `supabase-meta` | `cryptoKey` |
| `secret.minio` | `supabase-minio` | `user`, `password` |

The chart does **not** create Secrets while a block uses `secretRef`. If the
referenced Secrets do not exist, pods fail closed with
`CreateContainerConfigError`; `helm template`/`helm lint` still pass (the
default render contains no credentials). `templates/validate.yaml` fails render
with an actionable message when a block has neither a `secretRef` nor complete
literal values, when both are set, when a value is too short/malformed, or when
a known-compromised value from an earlier revision is supplied.

### Generate credentials (recommended recipe)

```sh
# From the supabase chart directory, with kubectl pointed at the target cluster.
bash scripts/generate-secrets.sh --namespace supabase --apply
# -> creates supabase-{jwt,db,analytics,smtp,dashboard,s3,realtime,meta,minio}
#    in namespace "supabase" (matches the default secretRefs), then helm install/upgrade.
```

The script generates and **verifies** (HMAC-SHA256) the anon/service_role JWTs
signed with a fresh 64-byte JWT secret (5-year expiry by default, `--days N`),
plus random DB/SMTP/dashboard/MinIO passwords, S3 keyId/accessKey, Logflare
tokens, Realtime `SECRET_KEY_BASE` and Meta `CRYPTO_KEY`. It prints only
non-secret values in secretRef mode. To install to a release whose name differs
from `supabase`, or to use another Secret prefix:

```sh
bash scripts/generate-secrets.sh --namespace <ns> --secret-prefix <prefix> --apply \
  --values-out <prefix>-secretrefs.yaml
helm upgrade --install <release> ./supabase -n <ns> -f <prefix>-secretrefs.yaml
```

Literal-values mode (no pre-created Secrets; chart creates them with random
values; the output contains live credentials, do not commit it):

```sh
bash scripts/generate-secrets.sh --mode values --values-out values-secrets.yaml
chmod 600 values-secrets.yaml
helm upgrade --install supabase ./supabase -n supabase -f values-secrets.yaml
```

Validate without installing:

```sh
helm lint .                                           # default secretRef mode
helm template demo . >/dev/null                       # default secretRef mode
helm template demo . -f values-secrets.yaml >/dev/null # literal-values mode
```

Do not set both `secretRef` and literal values for a block; render fails with an
explicit message. `openAiApiKey` is optional: in secretRef mode the Studio
`OPENAI_API_KEY` secretKeyRef is `optional: true`, so a custom dashboard
Secret containing only `username`/`password` (no `openAiApiKey` key) works and
Studio does not block; set the key inside the Secret only if you want Studio's
OpenAI features. In literal mode leave `openAiApiKey` empty to omit the env var.

### Import artifact (`supabase-ezapp.yaml`)

`supabase-ezapp.yaml` embeds the same safe `values.yaml` (empty literals +
default `secretRef`s). **Before** `kubectl apply -f supabase-ezapp.yaml`, create
the referenced Secrets in the target namespace:

```sh
bash scripts/generate-secrets.sh --namespace supabase --apply
kubectl apply -f supabase-ezapp.yaml
```

Without the Secrets the import still renders, but Supabase pods stay in
`CreateContainerConfigError` until the Secrets exist (fail-closed). If you
prefer literal values in the import, paste the `--mode values` snippet into the
EzApp form instead of the default values.

### Gateway SSO and admin surfaces

- `templates/auth-policy.yaml` keeps only the client API prefixes in
  `notPaths`: `/auth/v1*`, `/rest/v1*`, `/graphql/v1*`, `/realtime/v1*`,
  `/storage/v1*`, `/functions/v1*`. Studio (`/`, `/project/*`, `/studio/*`),
  pg-meta (`/pg/*`), `/mcp/*` and `/docs/*` now go through `oauth2-proxy`.
- `templates/virtualService.yaml` no longer injects the Kong dashboard Basic
  authorization header from values. Users pass platform SSO, then authenticate
  to Kong's dashboard basic-auth with `secret.dashboard.username/password`
  (defense in depth; credentials are never rendered into the VirtualService).
  If you want a single login prompt, remove the Kong `basic-auth` plugin for
  the dashboard route only after confirming oauth2-proxy is enforced.
- Residual risk: the API prefixes remain unauthenticated at the gateway layer
  by design (Supabase clients authenticate with the anon/service JWT, and RLS
  is enforced in Postgres). Keep RLS policies tight, keep
  `GOTRUE_EXTERNAL_*`/signup settings appropriate, and do not add admin paths
  back to `notPaths`. `environment.functions.VERIFY_JWT` defaults to `false`
  (edge functions accept unverified JWTs unless changed) - review before
  exposing `/functions/v1` beyond trusted clients.

### Credential rotation (REQUIRED for any existing deployment)

The credentials that shipped in earlier revisions of this chart are in git
history and must be treated as compromised. Rotate **all** of the following on
any existing instance (and revoke/delete the old S3/MinIO access keys at the
storage side):

| Value / token | Where it was | Action |
|---|---|---|
| `secret.jwt.secret` (`b0kL...`) | `values.yaml`, `supabase-ezapp.yaml`, old `supabase-0.5.1-pcai.tgz` (and its `.env`) | Generate a new secret with the script; old secret can mint arbitrary-role JWTs |
| `secret.jwt.anonKey` / `serviceKey` | same | Replace with the newly signed pair (the old service_role token was valid until 2031-03-10) |
| `secret.db.password` (old demo default) | values/ezapp/tarball | Set a new DB password; if Postgres already initialised with the old password, `ALTER USER` / re-init accordingly |
| `secret.dashboard.password` (old demo default) | values/ezapp/tarball | Set a new Studio/Kong basic-auth password |
| `secret.smtp.password` (old demo default) | values/ezapp/tarball | Set the real SMTP password if mail is enabled |
| `secret.analytics.publicAccessToken` / `privateAccessToken` | values/ezapp/tarball | Replace both Logflare tokens |
| `secret.s3.keyId` / `accessKey` | values/ezapp/tarball | Create a new S3/MinIO key pair and remove the old one |
| `secret.minio.password` (and root `user`) | values/ezapp/tarball | Change the bundled MinIO root credentials |
| `secret.realtime.secretKeyBase` | values/ezapp/tarball | Replace (invalidates realtime sessions/tokens) |
| `secret.meta.cryptoKey` | values/ezapp/tarball | Replace; rotate any secrets Meta encrypted with the old key |

Procedure: run `bash scripts/generate-secrets.sh --namespace <ns> --apply` (or
`--mode values`), apply the new Secrets/values, then restart the Supabase
workloads (or `helm upgrade`). Because the old values remain in git history,
scrubbing the working tree alone is not sufficient.

The old tarball `supabase-0.5.1-pcai.tgz` also embedded a `.env` with the JWT
secret/tokens; the rebuilt tarball no longer contains `.env` and carries the
hardened `values.yaml`.

Enabled services:
- analytics
- db
- vector
- studio
- logflare
- edgeFunctions
- postgrest
- postgresMeta

## NOTE

- Make sure CA Root certificate is trusted by the cluster (if using self-signed or custom certs).

- Framework import is possible with `kubectl apply -f supabase-ezapp.yaml` after
  creating the referenced Secrets (see "Import artifact" above).
