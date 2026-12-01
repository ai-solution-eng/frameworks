# Porting NeMo Helix to HPE Private Cloud AI

How the upstream NeMo Helix chart is wrapped for PCAI / AIE, and what the wrapper has to change
when the platform's configuration schema moves. Follows HPE's *Preparing the Framework Helm Chart*
guide (manual method).

| | |
|---|---|
| Upstream chart | `nemo-helix` **0.10.0** (vendored under `charts/nemo-helix`) |
| Application | NeMo Helix **0.10.0** (`nvcr.io/nvidia/nemo-helix/nhx-api:0.10.0`) |
| Wrapper chart | `nemo-helix-pcai` **0.3.6** — 0.3.2/0.3.3 are kept for history; 0.3.2 does not start |
| Import method | Manual (chart .tgz + EzAppConfig) |

```
nemo-helix/
├── logo-nemo-helix.png
├── nemo-helix-pcai-0.3.6/          # wrapper chart (what you edit)
│   ├── Chart.yaml                  # depends on nemo-helix 0.10.0, vendored in charts/
│   ├── values.yaml                 # ezua block + overrides under "nemo-helix:"
│   ├── templates/
│   │   ├── _hpe-ezua.tpl           # HPE labels (from the guide)
│   │   ├── ezua/virtualService.yaml
│   │   ├── ezua/authpolicy.yaml
│   │   └── pvc-check-job.yaml      # post-install PVC write check
│   └── charts/nemo-helix/          # vendored upstream chart, unmodified
└── nemo-helix-pcai-0.3.6.tgz       # packaged chart (helm package)
```

## What the wrapper adds

- **`ezua` block** — `${DOMAIN_NAME}` / `${OIDC_*}` placeholders, the `ezaf-gateway`
  VirtualService, and an optional gateway AuthorizationPolicy (disabled: NeMo Helix runs its own
  Envoy OIDC gateway against the same Keycloak realm).
- **Single `/` route** to the **Envoy** service, not the API — the API sits behind Envoy's auth
  gateway, so routing to `-api` would bypass authentication.
- **PVC check job** — post-install hook that writes to the shared PVC, because the PVC is created
  by the subchart and cannot be mounted by a pre-install hook.
- **NGC + image pull secrets** — `ngc-api` and `nvcrimagepullsecret` must exist in the namespace.

## 0.3.3 / 0.3.4 — fixes for the 0.10.0 configuration schema

0.3.2 shipped a platform config that 0.10.0 rejects: the API and the core-controller
CrashLoopBackOff'd on validation, so the chart never produced a working release. 0.10.0 tightened
several schema rules that the overlay had written against 0.9-era documentation.

The platform config is validated service-by-service as each one is imported, and the first failure
aborts the process. A fix therefore only reveals the *next* error: the API's `client_id` failure hid
the `audience` failure behind it, and the core-controller reports its own separately. Fix 1–3
together.

Verified on the `nemo-helix` install: with 1–4 applied, the API runs its database migrations and
starts every service, the core-controller loads its job controllers, and the platform-seed hook
completes.

### 1. `auth.oidc.client_id` was removed (API pod)

```
Failed to load service auth: 1 validation error for AuthServiceConfig
oidc  Value error, Removed auth.oidc fields must use explicit client profiles:
client_id -> public_client.client_id or confidential_client.client_id
```

0.10.0 replaced the flat fields with explicit client profiles. Studio and the CLI use the public
client (Authorization Code + PKCE) and the platform holds no client secret, so:

```yaml
auth:
  oidc:
    enabled: true
    issuer: "https://keycloak.${DOMAIN_NAME}/realms/UA"
    public_client:
      client_id: "${OIDC_CLIENT_ID}"
```

A confidential client is only needed for the server-side login broker, which additionally requires
`confidential_client.client_secret_env_var`, `login_redirect_uri` and
`auth.oidc.server_sessions.encryption_key_env_var` backed by a Secret — not used here.

### 2. `auth.oidc.audience` is now required

`auth.oidc.audience is required when auth.oidc.enabled is true`. Set it to the `aud` claim the
IdP issues for this client — here the client id itself, with Keycloak's default `account`
audience accepted alongside it:

```yaml
    audience: "${OIDC_CLIENT_ID}"
    additional_audiences:
      - account
```

Keycloak only puts the client id in `aud` when the client has an audience mapper, hence the second
entry. Drop `account` once the realm maps the client id; until then it is what keeps first login
from failing with 401.

### 3. `jobs.executors[].config` is a required field (core-controller)

```
Failed to load controller jobs: 10 validation errors for JobsServiceConfig
executors.0.KubernetesJobExecutionProfile.config  Field required
executors.0.DockerJobExecutionProfile.backend  Input should be 'docker'
executors.0.VolcanoJobExecutionProfile.backend  Input should be 'volcano_job'
...
```

Every executor profile needs a `config` block — `config: {}` is enough when the profile inherits
defaults. Inheritance is keyed on `(provider, profile)`: an entry that reuses one of the chart's
default profiles (`cpu/default`, `gpu/default`) is merged field-by-field over
`jobs.executor_defaults.kubernetes_job` (jobs service account, launcher image, PVC, pod security
context). An entry with a new key — `gpu/h200-x4` — inherits nothing and must restate that config;
the wrapper renders it with the subchart's own helpers:

```yaml
        - provider: gpu
          profile: h200-x4
          backend: kubernetes_job
          config:
            node_selector:
              nvidia.com/gpu.product: "NVIDIA-H200-NVL"
            namespace: "{{ .Release.Namespace }}"
            service_account_name: "{{ include \"nhx-core.jobsServiceAccountName\" . }}"
            launcher_image: "{{ include \"nhx-core.image\" . }}"
            storage:
              pvc_name: "{{ include \"nhx-core.persistentVolumeClaim\" . }}"
              volume_permissions_image: "{{ .Values.core.storage.volumePermissionsImage }}"
```

`platformConfig` is rendered through `tpl` by the subchart's `calculatedConfig`, so those
expressions resolve to `<fullname>-jobs`, `<fullname>-core-storage` and the chart's image tag.
`pod_security_context` is left at the model default (`{}`); restate it in that block if
`values.podSecurityContext` is ever customised, because this profile does not inherit it.

### 4. Names were hard-coded against the wrong release name

The overlay assumed the release was called `nemo-helix`; it is `nemo-helix-pcai`, so the
fullname is `nemo-helix-pcai`. Both are now derived instead of hard-coded:

| Resource | 0.3.2 | 0.3.3+ |
|---|---|---|
| VirtualService backend | `nemo-helix-envoy` — no such Service, so the AIE URL returned 503 | `<fullname>-envoy` |
| PVC check claim | `nemo-helix-core-storage` — no such PVC, so the hook pod stayed Pending | `<fullname>-core-storage` |

### 5. The VirtualService backend ignored `auth.enabled` (0.3.4)

The chart renders the Envoy proxy only while platform auth is on, and Envoy's ext-authz callout
answers 401 to every request that carries no bearer token. A deployment with
`platformConfig.auth.enabled: false` therefore needs the gateway pointed straight at the API.
0.3.3 hard-coded `<fullname>-envoy` and returned 503 in that mode; 0.3.4 follows the same rule as
the chart's own `ingressBackendService` helper:

| `platformConfig.auth.enabled` | Backend |
|---|---|
| `true` | `<fullname>-envoy` |
| `false` | `<fullname>-api` |

The value lives in `templates/ezua/virtualService.yaml`. It reads the key through `index` —
`.Values.nemo-helix` parses as a subtraction, because of the hyphen — so keep that form if you
edit it.

## Applying the fix to a running 0.3.2 install

Importing 0.3.6 and upgrading the app is the durable fix — it re-renders every object. To get an
existing 0.3.2 release out of CrashLoopBackOff first, patch the two objects and restart:

```bash
# 1) platform config: client profile + audience (fixes 1-2), executor config blocks (fixes 3)
kubectl -n nemo-helix get configmap nemo-helix-pcai-config -o json | jq -r '.data["config.yaml"]' > /tmp/config.yaml
# edit /tmp/config.yaml as described above, then:
kubectl -n nemo-helix create configmap nemo-helix-pcai-config --from-file=config.yaml=/tmp/config.yaml --dry-run=client -o yaml | kubectl apply -f -

# 2) VirtualService: point at the Envoy Service that exists (fixes 4)
kubectl -n nemo-helix patch virtualservice nemo-helix-pcai-vs --type=json -p='[{"op":"replace","path":"/spec/http/0/route/0/destination/host","value":"nemo-helix-pcai-envoy.nemo-helix.svc.cluster.local"}]'

# 3) restart so the pods re-read the file
kubectl -n nemo-helix rollout restart deploy/nemo-helix-pcai-api deploy/nemo-helix-pcai-core-controller
kubectl -n nemo-helix get po -w
```

The ConfigMap is Helm-owned, so the next `helm upgrade` (or EzApp reconcile) overwrites it. That is
fine once 0.3.6 is the deployed chart: it carries the same values.

## SSO — the gateway oauth2-proxy pattern (default in 0.3.6)

HPE's BYOA tutorial is the reference here: an application does not run its own OIDC stack on PCAI.
SSO is an Istio CUSTOM `AuthorizationPolicy` that hands the app's host to AIE's **oauth2-proxy**,
which uses the shared `ua` Keycloak client. 0.3.6 follows that:

- `ezua.authorizationPolicy.enabled: true` renders
  `nemo-helix-pcai-auth-policy` into `istio-system` (provider `oauth2-proxy`, host
  `nemo-helix.<DOMAIN_NAME>`).

- `ezua.authorizationPolicy.exemptPaths` keeps `/health/*` and `/apis/auth/discovery` out of the
  gate. Studio polls `/health/live` on load and shows "could not confirm a connection to the
  platform" if that comes back as a Keycloak redirect; it also reads the discovery endpoint
  before deciding whether to run a login of its own.
- NeMo Helix itself runs with `platformConfig.auth.enabled: false` and no `auth.oidc` block, so
  the app sits behind the gate instead of competing with it.

Register the redirect URI on `ua` once (Keycloak console → realm **UA** → Clients → `ua` →
Valid redirect URIs):

```
https://nemo-helix.<DOMAIN_NAME>/oauth2/callback
```

Without it the gateway login still works, but users are asked to sign in again for the app itself —
the tutorial calls this the "broken SSO experience".

### Why not NeMo Helix's own OIDC with `ua`

Because `ua` is a **confidential** client. Studio is a browser SPA that runs Authorization Code +
PKCE with no client secret, so the token exchange fails even when the redirect is registered:

```
POST /realms/UA/protocol/openid-connect/token   client_id=ua, no secret
→ {"error":"unauthorized_client","description":"Invalid client or Invalid client credentials"}
```

The same probe against `admin-cli` or `account` (public clients) returns `invalid_grant` — the
client type, not the bogus code, is what differs. Native auth needs a dedicated public client (see
the next section), which is a different thing from the `ua` the tutorial tells you to use.

### Turning the gate off

Set `ezua.authorizationPolicy.enabled: false` and re-render, or delete the policy directly:

```bash
kubectl -n istio-system delete authorizationpolicy nemo-helix-pcai-auth-policy
```

### If you run with auth off and no gate

Two things bite, in this order:

1. Studio bakes `auth.oidc.issuer` and `auth.oidc.public_client.client_id` into its UI bundle at
   pod start (`nhx/studio/env_mappings.py`). While they are set the SPA redirects to the IdP even
   though `/apis/auth/discovery` reports `auth_enabled: false` — so an "auth off" deployment with
   the OIDC block still present bounces users to Keycloak.
2. With those values cleared the SPA renders anonymously, and because the API is permissive every
   request is allowed with an empty principal — anyone who can reach the ingress is an admin. Fine
   for a demo, not a posture.

Check what a pod actually baked after a restart — both must come back empty:

```bash
curl -s https://nemo-helix.<DOMAIN_NAME>/studio/assets/environment-*.js \
  | grep -o -E 'VITE_AUTH_(AUTHORITY|CLIENT_ID):[^,]*'
```

## Studio SSO needs its own public OIDC client

AIE's `ua` client is confidential: it is meant for the gateway's oauth2-proxy, which holds the
secret server-side. Studio is a browser SPA that runs Authorization Code + PKCE itself, with no
secret, so it cannot use `ua` — the redirect is rejected before login and the token exchange would
fail after it.

Give Studio a public client in realm `UA`:

| Setting | Value |
|---|---|
| Client ID | `nemo-helix` |
| Client authentication | off (public) |
| Standard flow | on |
| Valid redirect URIs | `https://nemo-helix.<DOMAIN_NAME>/studio/auth/success` |
| Web origins | `https://nemo-helix.<DOMAIN_NAME>` |
| Advanced → PKCE method | `S256` |
| Device authorization grant | on, only if the CLI should log in through it |

Then point the platform at it — the AIE placeholder resolves to `ua`, so it has to be a literal:

```yaml
    auth:
      oidc:
        public_client:
          client_id: "nemo-helix"
        audience: "nemo-helix"          # or keep "account" until the client has an audience mapper
        additional_audiences:
          - account
```

## Rebuild and verify

```bash
cd nemo-helix
helm template nemo-helix-pcai ./nemo-helix-pcai-0.3.6 --namespace nemo-helix > /tmp/render.yaml
helm lint ./nemo-helix-pcai-0.3.6
helm package ./nemo-helix-pcai-0.3.6          # -> nemo-helix-pcai-0.3.6.tgz
```

Validate the rendered platform config against the models the image ships, without a cluster
(`pip install nemo-helix==0.10.0 --no-deps`, Python 3.12):

```python
import yaml
from nhx.core.auth.config import AuthServiceConfig
from nemo_helix_plugin.jobs.execution_profiles import KubernetesJobExecutionProfile

cfg = yaml.safe_load(rendered_configmap["data"]["config.yaml"])
AuthServiceConfig(**cfg["auth"])
for executor in cfg["jobs"]["executors"]:
    KubernetesJobExecutionProfile.model_validate(executor)
```

That is the check that failed at pod startup, so a clean run here means the pods will load the
config.

## Runtime notes

- **Storage** — `core.storage.size` is 500Gi on the cluster default StorageClass, which must
  support RWX (`gl4f-filesystem` on PCAI).
- **Volcano** — `rbac.volcanoEnabled: false`; single-node jobs only, the `gpu_distributed` profile
  is unavailable.
- **Admin** — `auth.admin_email` must match the Keycloak identity you log in with; the
  platform-seed job grants PlatformAdmin to that address. The seed runs as a Helm hook, so if it
  completed against a broken config it has to be re-run after the fix.
- **Profiles** — `gpu/default` selects an RTX Pro 6000 Blackwell; `gpu/h200-x4` selects H200 NVL
  nodes and must be requested explicitly via `training.execution_profile`.
- **Proxy headers** — Istio terminates TLS and forwards plain HTTP, so the pods must be told to
  trust `X-Forwarded-Proto`: 0.3.5 sets `FORWARDED_ALLOW_IPS=*` for the api, core-controller and
  seed pods. Without it uvicorn reports `http`, Starlette's trailing-slash redirect answers
  `http://<host>/studio/`, and the gateway 404s it — which is what made `/` unusable
  (`/ → /studio → http://… → 404`).

## Version history

| Chart | What changed |
|---|---|
| 0.3.2 | First port. Does not start: 0.10.0 rejects the config (see the fixes above). |
| 0.3.3 | 0.10.0 config schema: `public_client`/`audience`, executor `config` blocks, release-name-derived backend and PVC names. |
| 0.3.4 | VirtualService backend follows `platformConfig.auth.enabled` instead of always pointing at Envoy. |
| 0.3.5 | `FORWARDED_ALLOW_IPS=*` so trailing-slash redirects stay on https behind Istio. |
| 0.3.6 | SSO through AIE's oauth2-proxy and the shared `ua` client (BYOA pattern); app auth off. |
| **0.3.7** | **Current.** Exempts `/health/*` and `/apis/auth/discovery` from the SSO gate. |

## Troubleshooting

### "Studio could not confirm a connection to the platform"

The UI loads but shows a retry banner, and the API log has no `/health/live` request at all. The
SSO gate is intercepting the probe and answering with a Keycloak redirect, so the SPA's
unauthenticated `fetch` never gets JSON.

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://nemo-helix.<DOMAIN_NAME>/health/live
# 302 -> the gate covers it; 200 -> fine
```

Fixed in 0.3.7 via `ezua.authorizationPolicy.exemptPaths`. On an older chart, patch the policy with
`notPaths: [/health/*, /apis/auth/discovery]` — and remember that the next `helm upgrade` from an
older chart re-renders the policy without it.

### `curl` returns `000` or "unable to get local issuer certificate"

Not the app. AIE serves a certificate from `AIE Root CA - <DOMAIN_NAME>`, which a management host
does not trust, and installing a system root needs root. Use a user-level bundle instead — the same
convention as `seaweedfs/documentation/CLIENTS.md`:

```bash
mkdir -p ~/.dsh/certs
curl -k -o ~/.dsh/certs/pcai-aie-root-ca.crt https://home.<DOMAIN_NAME>/ca
export CURL_CA_BUNDLE=~/.dsh/certs/pcai-aie-root-ca.crt      # curl
export REQUESTS_CA_BUNDLE=~/.dsh/certs/pcai-aie-root-ca.crt  # python/requests
export SSL_CERT_FILE=~/.dsh/certs/pcai-aie-root-ca.crt
```

The same CA is in the cluster if you prefer not to use `-k` once:

```bash
kubectl -n istio-system get configmap ezaf-root-ca \
  -o jsonpath='{.data.ezaf-root-ca\.crt}' > ~/.dsh/certs/pcai-aie-root-ca.crt
```

Use `-k` only to fetch the CA itself: it hides which host or proxy answered, so it is not a
substitute for trusting the right one.

### Blank Studio page after changing auth settings

`auth.oidc.issuer` and `auth.oidc.public_client.client_id` are baked into the UI bundle at pod
start (`nhx/studio/env_mappings.py`). If they are set — including as unsubstituted
${DOMAIN_NAME} / ${OIDC_CLIENT_ID} placeholders — the SPA redirects to that authority on load and,
when the host does not resolve, the page comes up blank.

```bash
curl -s https://nemo-helix.<DOMAIN_NAME>/studio/assets/environment-*.js \
  | grep -o -E 'VITE_AUTH_(AUTHORITY|CLIENT_ID):[^,]*'
```

Both must be empty for an auth-off deployment. Fix by deleting the `auth.oidc` block and restarting
the API (the bundle is pre-processed once at startup).

### Unsubstituted placeholders in the running config

${DOMAIN_NAME}, ${OIDC_CLIENT_ID} and friends are substituted by the EzApp controller, and only for
placeholders that also appear in `EzAppConfig.spec.values`. A plain `helm upgrade` leaves them
literal, which breaks the UI as described above. Deploy through PCAI, override the values with real
strings, or check the live config after every upgrade:

```bash
kubectl -n nemo-helix get configmap nemo-helix-pcai-config \
  -o json | jq -r '.data["config.yaml"]' | grep -n '${'
```
