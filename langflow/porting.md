# Porting

## Chart.yaml

Changed:

```
appVersion: latest
```

to: 

```
appVersion: 1.4.2
```

because we are targeting a specific version. Also, the patched image refers to LangFlow v1.4.2.

Changed:

```
version: 0.1.1
```

to 

```
version: 0.1.1-pcai
```

to indicate that this chart is configured for deployment in HPE Private Cloud AI environment.


## values.yaml

Changed the container image from **langflowai/langflow** to a custom one. There is no easy way to patch LangFlow without a custom image as the file system where **uv** is located is read-olny:

```
    image:
      repository: acarboni/langflow-ide
      imagePullPolicy: IfNotPresent
      tag: 1.4.2
```

The langflow.backend section has been changed to include CPU limits and to increase the timeout. From this code:
```
    resources:
      requests:
        cpu: 2
        memory: 2Gi
      limits:
        cpu: 4
        memory: 4Gi
    probe:
      failureThreshold: 3
      periodSeconds: 10
      timeoutSeconds: 10
      initialDelaySeconds: 30
```

PostgreSQL has been configured as an external database, so changing this one:
```
    externalDatabase:
      enabled: false
```

to this one:
```
    externalDatabase:
      enabled: true
      driver:
        value: "postgresql"
      host:
        value: "langflow-ide-postgresql-service"
      port:
        value: "5432"
      database:
        value: "langflow-db"
      user:
        value: "langflow"
      password:
        valueFrom:
          secretKeyRef:
            key: "password"
            name: "langflow-ide-postgresql-service"
```

At the end of the file, we also enabled the embedded PostgreSQL database, as we want to use the one provided by LangFlow itself:
```
postgresql:
  enabled: true
  fullnameOverride: "langflow-ide-postgresql-service"
  auth:
    username: "langflow"
    password: "langflow-postgres"
    database: "langflow-db"
```

And, of course, the internal SqlLite DB has been disabled:
```
    sqlite:
      enabled: false
```

The **langflow.frontend** has been changed too, in order to add resource limits:
```
    resources:
      requests:
        cpu: 1
        memory: 512Mi
      limits:
        cpu: 2
        memory: 4Gi
```

We also had to add some pod annotations:
```
  podAnnotations:
    sidecar.istio.io/inject: "false"
```

and, at the end of the file, we added the usual **ezua** block of code to specify the virtual service (with also the configuration for the SSO):
```
ezua:
  domainName: "${DOMAIN_NAME}"
  virtualService:
    endpoint: "langflow.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"

  authorizationPolicy:
    namespace: "istio-system"
    providerName: "oauth2-proxy"
    matchLabels:
      app: "langflow-service"
```

If the cluster is using self-signed certificate, we let the user to adopt this and require them to copy the secret containing the `ca.crt` to the namespace that this chart will be installed. Use this command to copy the secret from `istio-system` to the 'new namespace' (this must match the namespace given in Import Framework wizard, code provided below assumes chart will be installed to `langflow` namespace):

```bash
RELEASE_NAMESPACE=langflow
kubectl create ns ${RELEASE_NAMESPACE}
kubectl get secret ingress-cert \
  --namespace=istio-system \
  -o yaml | \
  grep -v "namespace: istio-system" | \
  kubectl apply --namespace=${RELEASE_NAMESPACE} -f -
```
  <!-- sed "s/namespace: istio-system/namespace: ${RELEASE_NAMESPACE}/" | \ -->

Finally, we've added following to the `ezua` section to indicate self-signed certificate is used by the cluster. Change this to `false` if no need for self-signed certificate injection.

```yaml
ezua:
  selfSignedCert: true
```

## backend-statefulset.yaml

Following changes are mode to the StatefulSet to enable copied secret for Self-signed Certificate to be used if required. This will let this app to access endpoints deployed within the platform using their public URLs.

At line 50, following code is added to attach the copied secret as a volume:

```yaml
        # Private CA certificate should be copied from istio-system namespace to release namespace
        {{- if .Values.ezua.selfSignedCert }}
        - name: ingress-cert
          secret:
            secretName: platform-ingress-cert
        - name: ca-certs
          emptyDir: {}
        {{- end }}

```

And deployed initContainer to copy the certificate onto system ca-certificates.crt file:

```
      {{- if .Values.ezua.selfSignedCert }}
      initContainers:
        - name: copy-ca-certs
          image: alpine:latest
          volumeMounts:
            - name: ca-certs
              mountPath: /certs
            - name: ingress-cert
              mountPath: /usr/local/share/ca-certificates/ca.crt
              subPath: ca.crt
              readOnly: true
          command: ["/bin/sh", "-c"]
          args:
            - cat /etc/ssl/certs/ca-certificates.crt /usr/local/share/ca-certificates/ca.crt >> /certs/ca-certificates.crt
      {{- end }}
```

At line 109, following code is added to mount the certificates into `/etc/ssl/certs` folder:

```yaml
            {{- if .Values.ezua.selfSignedCert }}
            - name: ca-certs
              mountPath: /etc/ssl/certs
              readOnly: true
            {{- end }}
```

## New files

The following new files has been added to complete the configuration:

- templates/ezua/authpolicy.yaml
- templates/ezua/kyverno.yaml
- templates/ezua/virtualService.yaml
- templates/ezua/cert-copy.yaml


# HPE notes

Chart has been downloaded from [here](https://github.com/langflow-ai/langflow-helm-charts/releases/download/langflow-runtime-0.1.1/langflow-runtime-0.1.1.tgz).

The documentation on how to configure LangFlow with PostgreSQL is [here](https://github.com/langflow-ai/langflow-helm-charts/blob/main/examples/langflow-ide/dev-values-postgres.yaml)

To build the patched image, use the following commands:

```
podman build --tag docker.io/acarboni/langflow-ide:1.5.1 .
podman push docker.io/acarboni/langflow-ide:1.5.1
```

# 0.1.13-sso — Langflow 1.13.0 (2026-11)

Chart `0.1.13`, appVersion `1.13.0`. Folder `0.1.13-sso/`, artifact
`langflow-ide-sso-0.1.13.tgz`. Deployed namespace at HPE: `langflow-1-13`.

## This is not a rebase onto a newer upstream chart

`langflow-ai/langflow-helm-charts` is stagnant: last release `langflow-ide-0.1.2`
with `appVersion: latest`, and `main` is byte-identical to that release. The
`0.1.x` series in this repo is HPE-authored, tracking Langflow app releases.

Note also that `1.10.0/` is **not** pristine upstream — it is the pre-SSO HPE
chart. `templates/authpolicy.yaml`, `templates/ezua/*`, the `ezua:` values block
and the frontend nginx rework exist in neither upstream nor 0.1.2. Diffing
`1.10.0` against `0.1.10-sso` therefore understates the PCAI surface.

The upgrade is: appVersion + image tags + SSO-plugin compatibility + the items
below.

## Changes vs 0.1.10-sso

| Change | Why |
|---|---|
| `appVersion: 1.13.0`; 3 image tags → 1.13.0 | `appVersion` is a label; the tags are what actually ship |
| `ezua.authorizationPolicy.enabled` + `{{- if }}` wrapper in `templates/authpolicy.yaml` | on/off switch for the platform SSO gate, modelled on the multimodal-rag chart |
| SSO plugin: removed `_install_oauth2_login()` | its premise ("stock Langflow ships no oauth2_login") was never true; in 1.13 the symbol is a real FastAPI security scheme whose cookie name derives from `auth_cookie_name()` |
| SSO plugin: `except Exception` → `except (InvalidTokenError, TokenExpiredError)` | 1.13 added `AuthBackendUnavailableError` (503); swallowing it reports an outage as "invalid token" |
| CA trust: `SSL_CERT_FILE` / `REQUESTS_CA_BUNDLE` / `NODE_EXTRA_CA_CERTS` → single-file mount of `ezaf-root-ca` | Langflow's MCP client trusts certifi only → "unable to get local issuer certificate" on PCAI HTTPS endpoints |
| `proxy:` block rendered into the backend env | verified on the lab cluster: direct egress `000`, via hpeproxy `404` |
| `templates/mcp-virtualservice.yaml` (was `extras/`) | the hand-applied copy hardcoded namespace `langflow-sso` + the production hostname |
| removed `templates/nginx-configmap.yaml` | mounted at `/etc/nginx/templates/…`; the image entrypoint reads `/etc/nginx/conf.d/default.conf.template`, so it never took effect. Upload cap now via `langflow.frontend.maxFileSizeUpload` |
| removed dead values keys (`backend.command`, `backend.podAnnotations`, `frontend.env/volumes/volumeMounts`, `ezua.oidc`) | the templates hardcode or never read them |
| frontend: restored `imagePullSecrets` | 0.1.10-sso dropped it, so it only applied to the backend (air-gap/private registry) |
| dropped `charts/postgresql-15.5.38.tgz` | duplicate of `charts/postgresql/`; Helm used the directory but `helm package` shipped both (170 KB → 67 KB) |

## Deliberately NOT adopted

**Langflow 1.13's built-in external auth** (`LANGFLOW_EXTERNAL_AUTH_*`) would
replace the `pcai_keycloak` plugin, but it hard-rejects a plain-http JWKS URL
(the chart's split-horizon JWKS is `http://keycloak.keycloak.svc…`) and requires
an audience claim. `LANGFLOW_SSO_*` is foundations only — no OIDC
redirect/callback route exists yet. Revisit when Keycloak is served over
in-cluster TLS and an audience is registered.

**The chart's `ezua.selfSignedCert: true` path** builds an `emptyDir` from an
alpine bundle and mounts it over the whole `/etc/ssl/certs` directory. On the new
**UBI 10** backend base that hides the distro trust store, and it additionally
requires Kyverno plus `secret/istio-system/ingress-cert`. The CA block above is
narrower and does not depend on either.

## Base-image change to watch

1.13.0's backend image moved from Debian to `ubi10/python-314-minimal`
(Python 3.14, uid 1000 / gid 0, `HOME=/app/data`, Node 24 installed for npx-based
MCP servers). Re-verify `readOnlyRootFilesystem`, mounted emptyDirs and anything
that assumed Debian paths (`/etc/ssl/certs/ca-certificates.crt`).

## Verify

```bash
helm lint 0.1.13-sso
helm template lf 0.1.13-sso | grep -c '^kind:'                                  # 18
helm template lf 0.1.13-sso --set ezua.authorizationPolicy.enabled=false \
  | grep -c 'kind: AuthorizationPolicy'                                         # 0
helm template lf 0.1.13-sso --set proxy.noProxy="" 2>&1 | head -1               # refuses
```

# 0.1.14-sso — Langflow 1.14.1 (2026-12)

Chart `0.1.14`, appVersion `1.14.1`. Folder `0.1.14-sso/`, artifact
`langflow-ide-0.1.14.tgz`. Supersedes `0.1.13-sso`; all older chart folders
(`0.1.1`…`0.1.5`, `0.1.10-sso`, `0.1.13-sso`, `1.10.0`) and old tarballs are removed.

## Base and scope

`langflow-ai/langflow-helm-charts` is still stagnant (`langflow-ide-0.1.2`, `appVersion: latest`),
so this is not a rebase: `0.1.x` is the HPE-authored chart tracking Langflow app releases.
The PCAI architecture is unchanged from 0.1.13 — stock Langflow images, external
PostgreSQL subchart, Keycloak SSO plugin via ConfigMap + `lfx.toml`, gateway
AuthorizationPolicy, TLS bundle, proxy, Langfuse, Prometheus annotations. Changes are:

| Area | 0.1.13 | 0.1.14 |
|---|---|---|
| appVersion / image tags | 1.13.0 | 1.14.1 (`langflowai/langflow:1.14.1`, `langflowai/langflow-frontend:1.14.1`) |
| SSO plugin | 1.13.0 auth contract; auto-link; optional aud; JIT active | hardened 1.14.1 contract; see §Security fixes |
| `ezua.mcpVirtualService.enabled` | `true` | **`false`** (opt-in machine door) |
| `langflow.backend.oidc.audience` | `""` (skip aud) | **`"ua"`**, required and always verified |
| JIT activation | `is_active=True` always | pending by default; `jit.autoActivate` + `allowedGroups` / `email_verified` |
| PostgreSQL password | `auth.password: "langflow-postgres"` in values | no password in values; `auth.existingSecret: langflow-postgres-auth` |
| Public self-signup | 1.13 default off for new users | `LANGFLOW_ENABLE_SIGNUP=false` (1.14.1 defaults it **true**) |
| `LANGFLOW_EXTERNAL_AUTH_ENABLED` | unset | rendered `"false"` when SSO is on (stock external-auth path stays off) |

## Langflow 1.14.1 compatibility evidence

Upstream source cloned in the `fw-upstreams-20261221` workbench workspace at
`v1.14.1` (`0557add260c75c95c4b89b17ae367b56eb24bbf2`), compared with `v1.13.0`
(`63082cf9a9c0e5bbeda12bba0aa9e0b05ffffe6a`); file/line references are to v1.14.1.

| Contract the chart/plugin relies on | v1.14.1 evidence | Action |
|---|---|---|
| `lfx.toml` `[services] auth_service = "module:Class"` still overrides the built-in factory | `src/lfx/src/lfx/services/manager.py` L372–411 (`discover_plugins`: config files > decorators > entry points), L511–560 (`_register_service_from_path`, `ServiceType` validation) | unchanged; `files/sso/lfx.toml` kept |
| `_authenticate_with_token(token, db)` signature | `src/backend/base/langflow/services/auth/service.py` L532 (unchanged from 1.13) | plugin override kept |
| `BaseAuthService` / `AuthService` `external_token` declarations | `src/lfx/src/lfx/services/auth/base.py`: `get_current_user_mcp(..., external_token=None)` and `get_current_user_from_access_token(token, db, external_token=None)`; `service.py` L1893 `get_current_user_mcp(..., external_token=None)` | plugin does not override these; inherits them; `LANGFLOW_EXTERNAL_AUTH_ENABLED=false` keeps the external fallback unused |
| Auth failure mapping (no masked backend errors) | `service.py` L397–531: `AuthBackendUnavailableError` re-raised before token fallbacks; `api/v1/login.py` `/session` maps it to 503; `utils.py` `_auth_error_to_http` 503 + `Retry-After` | plugin raises `AuthBackendUnavailableError` on JWKS failure; only `InvalidTokenError`/`TokenExpiredError` fall through from the stock path |
| 1.14.1 authz hooks on user creation | `service.py` L1027, `services/auth/user_admission.py` (`admit_user_creation` → lock + `run_pre_creation_hooks`); enforced on external JIT (`_materialize_external_user` L1027) and signup (`api/v1/users.py` L227) | plugin JIT now calls `admit_user_creation` and maps `PreCreationDenied` with `pre_creation_denied_to_http` |
| JIT user creation semantics | `service.py` L971–1114 (`_materialize_external_user`, `_unique_external_username`, `_initialize_jit_user_defaults`): profile-only binding, unique username fallback `{provider}-{sha256[:12]}`, defaults (folder + variables), flush ordering user→profile, `is_active=True` | plugin mirrors profile-only binding/unique fallback/defaults/flush order, but keeps its own JIT activation policy (stock hard-codes active) |
| Auth service construction | `services/auth/factory.py` (unchanged `AuthService(settings_service)`); `registry` unchanged | plugin `__init__(settings_service)` kept |
| Exceptions imported by the plugin | `services/auth/exceptions.py`: `InvalidTokenError`, `TokenExpiredError`, `InactiveUserError`, `AuthBackendUnavailableError` still present; + `ExternalAuthMaintenanceError` (new) | imports unchanged |
| Session / refresh tokens | `service.py` L589 (`session_version` check), L1662–1767 (refresh sessions); `models/user/model.py` adds `session_version`; `models/auth/refresh_token.py` new | inherited from stock; plugin issues no native tokens itself |
| `users` / signup route | `api/v1/users.py` `POST /api/v1/users/` (L169): public signup only when `AUTO_LOGIN=false` **and** `ENABLE_SIGNUP=true`; `is_active = NEW_USER_IS_ACTIVE`; admin add-user always allowed; `api/v1/registration.py` no longer exists | `LANGFLOW_ENABLE_SIGNUP=false`, `LANGFLOW_NEW_USER_IS_ACTIVE=false` |
| `login.py` / auto-login | `api/v1/login.py` `/login`, `/auto_login` (tokens now returned **only as cookies**, PR 16870), `/logout` revokes refresh token, `/session` 503 on backend outage | no chart change |
| `LANGFLOW_AUTO_LOGIN`, `NEW_USER_IS_ACTIVE`, `ENABLE_SIGNUP`, `SUPERUSER*`, `SECRET_KEY` | `src/lfx/src/lfx/services/settings/auth.py`: `AUTO_LOGIN=False` default, `NEW_USER_IS_ACTIVE=False`, `ENABLE_SIGNUP=True` default (L125), `env_prefix="LANGFLOW_"` (L353) | chart pins `AUTO_LOGIN=false`, `NEW_USER_IS_ACTIVE=false`, `ENABLE_SIGNUP=false`; secret refs unchanged |
| Settings env names / comma lists / config dir | `src/lfx/src/lfx/services/settings/base.py` L75–87 `CustomSource` splits comma-separated lists; L90–106 `Settings` composes mixins (flat fields); L117–119 `env_prefix="LANGFLOW_"`; `config_dir` in `groups/paths.py` | `LANGFLOW_SSRF_ALLOWED_HOSTS`, `LANGFLOW_CONFIG_DIR`, `LANGFLOW_PROMETHEUS_ENABLED`, `LANGFLOW_ALEMBIC_LOG_FILE`, `LANGFLOW_UPDATE_STARTER_PROJECTS` remain valid |
| Stock external-auth hook (not adopted) | `services/auth/external.py`: `EXTERNAL_AUTH_IDENTITY_RESOLVER` via `lfx.services.config_discovery.load_object_from_import_path`; `EXTERNAL_AUTH_JWKS_URL` validator in `settings/auth.py` L436–463 rejects non-loopback `http://`; external JIT hard-codes `is_active=True` | kept `auth_service` plugin: split-horizon in-cluster `http://…svc…` JWKS + pending JIT; documented in README §3.5 |
| Health endpoints / probes | `api/health_check_router.py`: `/health` (L67), `/health_check` (L74), `/healthz` (L90, new); `main.py` includes the router | backend probes stay `/health` |
| Startup command / workers | `__main__.py` `run(... --host --port --backend-only ...)` unchanged; new `ensure_multi_worker_safe` refuses workers>1 without Redis for the default in-memory queue | chart keeps `python -m langflow run --host 0.0.0.0 --port 7860 --backend-only`, `LANGFLOW_NUM_WORKERS=1` |
| Backend runtime base | `docker/build_and_push_backend.Dockerfile`: UBI10 `python-314-minimal`, uid 1000 / gid 0, `HOME=/app/data`, `WORKDIR /app`, `USER user`, Node 24 for npx MCP servers | `readOnlyRootFilesystem`, emptyDir mounts and `/etc/ssl/certs/ezaf-ca-bundle.crt` single-file mount unchanged; no Debian paths |
| Frontend nginx env / upload cap | `docker/frontend/start-nginx.sh` + `default.conf.template`: `BACKEND_URL`, `FRONTEND_PORT`, `LANGFLOW_MAX_FILE_SIZE_UPLOAD` (`client_max_body_size ${…}M`); proxies `/api`, `/health`, `/health_check`; image `nginx-unprivileged:1.30.5-trixie` | frontend Deployment env unchanged; probes `/index.html` still valid |
| MCP routes under `/api/` | `api/v1/mcp.py` router prefix `/mcp`; `api/router.py` mounts v1 at `/api/v1` and v2 at `/api/v2` (both include MCP routers) | machine-door VirtualService `/api/` prefix still covers `/api/v1/mcp*` and `/api/v2/mcp*` |
| Forwarded token envelope (platform side) | oauth2-proxy alpha ConfigMap evidence (`ResearchActivities/scratch_workspace/openwebui-hack/.evidence/cm-oauth2-proxy-alpha.txt`): `injectResponseHeaders` sets `Authorization` from claim `id_token` with prefix `Bearer `; `clientID: ua`; `groupsClaim: groups`; issuer `https://keycloak.<domain>/realms/UA`; `jwksURL: http://keycloak.keycloak.svc.cluster.local/realms/UA/protocol/openid-connect/certs`; scope `openid email profile offline_access` | token = Keycloak **ID token** (`aud=azp=ua`, header `typ=JWT`, payload `typ=ID`, `preferred_username`/`email`, `groups` only with a group mapper, no `realm_access`); plugin requires the JOSE header `typ` to be PRESENT and allowlisted (`JWT`/`at+jwt`/`application/*`), accepts payload `typ=ID` (only the header is checked), and defaults `OIDC_AUDIENCE=ua`, `OIDC_JIT_GROUPS_CLAIM=groups` |

Not adopted from 1.14.1: no custom image / no image patch; the stock backend image already
sets `LANGFLOW_AUTO_LOGIN=false` and runs as uid 1000. The chart still overrides the
command to export the external DB URL first (same as 0.1.13).

## Security fixes (AEGIS `llm_code` findings on the 0.1.13 plugin)

| Finding | 0.1.13 issue | 0.1.14 fix |
|---|---|---|
| `fnd_394bf1fe660c` / `fnd_fdc62ca34bfe` — audience verification disabled when `OIDC_AUDIENCE` unset | `verify_aud: bool(self.audience)` | `OIDC_AUDIENCE` is mandatory: chart `required` + plugin `__init__` `RuntimeError`; verified on every token via `_audience_matches` (`azp` when present else `aud`) |
| `fnd_889119e6a93c` — account takeover via username/email claim matching existing local user | step (b) `get_user_by_username` linked a Keycloak identity to an existing local account | removed; profile-only lookup; collision gets `keycloak-<digest>` username, local account untouched |
| `fnd_61afec0e03d8` — SSO profile linked without checking prior binding | get-or-create could add a second `(user_id, provider)` profile / race | only `(provider, sub)` lookup; unique indexes enforced; `IntegrityError` re-reads the profile; no re-binding |
| `fnd_1e8161361f7a` — JIT users created active without email verification | `is_active=True` unconditionally | default inactive; active only with `jit.autoActivate=true` and (`allowedGroups` match, or — when no group list is configured — `email_verified is True`, which logs a startup WARNING because it is a weaker email-only policy) |
| `fnd_0db95f69e974` — broad `except Exception` masks backend failures | `except Exception: pass` around stock token path | catches only `InvalidTokenError`/`TokenExpiredError`; JWKS connection failures → `AuthBackendUnavailableError` (503); unexpected errors propagate |
| token-source headers/cookies (`fnd_b95227fa1c8c`, 0.1.10) | old extractor read `X-Forwarded-Access-Token`/`X-Auth-Request-Access-Token`/`X-Id-Token` and cookies | only stock `oauth2_login` (the gateway's `Authorization: Bearer <id_token>` / `access_token_lf` cookie) supplies the token; no `X-Forwarded-*` identity header is read (the gateway also injects `X-Auth-Request-Preferred-Username` / `X-Auth-Request-Groups`, deliberately ignored); `LANGFLOW_EXTERNAL_AUTH_ENABLED=false` pins the stock header/cookie external path off |
| runtime monkey-patch (`fnd_f1d9b40b02b5`, 0.1.10) | replaced `oauth2_login` at import time | removed in 0.1.13 (1.13 ships `oauth2_login`); 0.1.14 keeps it removed |
| `fnd_2101a158e588` — "dynamic code execution (eval/exec)" on `db.exec(select(...))` | **false positive**: `AsyncSession.exec` is SQLModel/SQLAlchemy's query method, not builtin `eval`/`exec`; the snippet contains no dynamic code evaluation | kept `db.exec` with a clarifying comment; no user input reaches an interpreter |
| unbounded token/cache growth | `PyJWKClient(cache_keys=True)` with defaults | one client per process with `max_cached_keys=16`, `lifespan=300 s`, `timeout=10 s`; no token cache |
| hardcoded PostgreSQL password (`fnd_a9892d359867` + old dirs) | `postgresql.auth.password: "langflow-postgres"` in values | `auth.existingSecret: langflow-postgres-auth`; no password in values; README documents creating the Secret and the 0.1.13 upgrade path |
| machine door on by default | `ezua.mcpVirtualService.enabled: true` | default `false`; README treats it as opt-in machine-only |
| self-registration | 1.14.1 `ENABLE_SIGNUP` defaults to `true` | chart sets `LANGFLOW_ENABLE_SIGNUP=false` and keeps `NEW_USER_IS_ACTIVE=false` |

Assorted hardening added while touching the verifier: JOSE header `typ` must be PRESENT
and in the RFC 9068 allowlist (`JWT`/`at+jwt`/`application/*`; matching the fleet P2-2
convention; payload `typ=ID` is accepted because only the header is checked),
asymmetric-algorithm allowlist, `exp`/`iss`/`sub` required,
`nbf`/`iat` verified, 60 s clock skew, HTTPS-only JWKS outside cluster-local hosts, and a
tight `sub`/username-claim validation (present-but-unusable claim rejects the token).

## Files and packaging

- `files/sso/pcai_keycloak/auth.py` rewritten; `__init__.py`, `files/sso/lfx.toml` doc updates;
  `templates/sso-plugin-configmap.yaml` still inlines `files/sso/pcai_keycloak/*.py` + `lfx.toml`.
- `templates/backend-statefulset.yaml`: requires `oidc.audience`, renders JIT env, pins
  `LANGFLOW_EXTERNAL_AUTH_ENABLED=false` after the user env list.
- `templates/authpolicy.yaml`: comment records the deliberate whole-host, no-`notPaths` rule.
- `templates/NOTES.txt`: postgres Secret prerequisite, pending-JIT notice, CA ConfigMap.
- `values.yaml`: rewritten for readability; machine door off; audience/JIT block; postgres
  existingSecret; `LANGFLOW_ENABLE_SIGNUP=false`.
- `README.md`: 0.1.14 using decisions, activation runbook and upgrade steps.
- `langflow/Readme.md`: replaced the obsolete 1.5.1/self-signed-cert page with a short index.
- `langflow/Dockerfile` **removed**: it built a 1.5.1 + weaviate custom image, obsolete since the
  stock-image + runtime-plugin design (0.1.10-sso onward); keeping it invited building an old image.
- Artifact: `langflow-ide-0.1.14.tgz` (root `langflow-ide/`, includes `charts/postgresql` + `Chart.lock`).
  Note: 0.1.13's porting note said `langflow-ide-sso-0.1.13.tgz`, but the shipped filename was
  `langflow-ide-0.1.13.tgz`; 0.1.14 returns to `langflow-ide-<version>.tgz`.

## Verify (run 2026-12-21, helm v4.3.0)

```bash
helm lint langflow/0.1.14-sso                                             # 1 chart linted, 0 failed
helm template langflow-ide langflow/0.1.14-sso \
  --set ezua.virtualService.endpoint=langflow.example.com                 # exit 0, 16 kinds
helm template … --set langflow.backend.oidc.audience=""                  # error: audience must be set
helm template … --set ezua.authorizationPolicy.enabled=false             # 0 AuthorizationPolicy (default 1)
helm template … --set ezua.mcpVirtualService.enabled=true                # 2 VirtualServices (default 1, no mcp host)
helm template … --set proxy.enabled=true --set proxy.noProxy=""          # error: noProxy must be set
helm package langflow/0.1.14-sso -d langflow/                            # langflow-ide-0.1.14.tgz
```

Observed on the default render: `LANGFLOW_AUTO_LOGIN` = `"false"` (no `true`), `notPaths`
count 0, `kind: Secret` count 0, plaintext `langflow-postgres` count 0, `langflow-postgres-auth`
referenced 3× (subchart `password` + `postgres-password`, backend external DB), `LANGFLOW_ENABLE_SIGNUP`
= `"false"`, `LANGFLOW_EXTERNAL_AUTH_ENABLED` = `"false"`, `OIDC_AUDIENCE` = `"ua"`, backend
probes `/health`, frontend probes `/index.html`. With `oidc.enabled=false` no `OIDC_*` env is
rendered. The rendered `langflow-service-sso-plugin` ConfigMap carries `__init__.py` + `auth.py`
(24,859 bytes, byte-identical to the source) and `langflow-service-lfx-config` carries `lfx.toml`.

Packaging: `langflow-ide-0.1.14.tgz` — 71,396 bytes, 87 entries, archive root `langflow-ide/`,
including `Chart.lock`, `charts/postgresql` (63 entries), `files/sso/*`; `README.md`, `*.tgz`,
`__pycache__`, `.ruff_cache` excluded by `.helmignore`. Extracted package re-lints and renders.

Plugin logic test (standalone harness `/home/andrew/Code/HPE/.scratch/frameworks-wave/tmp/test_langflow_sso_plugin.py`,
stubs Langflow imports, real PyJWT RS256 tokens): **53 checks pass** — audience (`azp` first, `aud` fallback),
JOSE header `typ` must be present and allowlisted, ID-token payload `typ=ID` accepted with header `typ=JWT`,
header `typ=ID` and absent header `typ` rejected, startup WARNING emitted for `autoActivate` without
`allowedGroups` (and not emitted by default or with `allowedGroups`),
wrong issuer/audience/expired/no-exp/no-sub/tampered-signature/HS256/`alg=none` rejected, JWKS outage →
`AuthBackendUnavailableError`, unknown kid → `InvalidTokenError`, JIT policy matrix, claims mapping,
no auto-link to an existing local `alice`, pending/active/inactive flow, username collision fallback,
pre-creation `PreCreationDenied` → HTTP 403. `ruff check` + `ruff format --check` clean.

## Open items / residuals

- The token is confirmed to be the **ID token** (`Authorization: Bearer <id_token>` from
  the gateway alpha config, `aud=azp=ua`, payload `typ=ID`). If the platform's oauth2-proxy
  `clientID` changes from `ua`, update `langflow.backend.oidc.audience` accordingly.
- Group-based auto-activation needs a Keycloak group mapper that emits `groups` in the ID
  token. Without it, `allowedGroups` never matches (users stay pending); the fallback is
  `email_verified=true` (auto-activation) or explicit admin activation. That email-only
  fallback is a weaker policy: `autoActivate=true` with `allowedGroups: []` logs a startup
  WARNING naming `OIDC_JIT_AUTO_ACTIVATE` / `OIDC_JIT_ALLOWED_GROUPS` (README §3.4).
  `email_verified` presence in the ID token depends on the `ua` client's scopes/mappers —
  the gateway config sets `insecureAllowUnverifiedEmail: true`, so a missing claim is
  treated as unverified (pending).
- Pending JIT users need an admin activation step while the SSO gate is on (runbook in
  README §3.4); `autoActivate` + `allowedGroups` is the recommended managed-realm setup.
- `ezua.selfSignedCert` still renders the legacy Kyverno cert-copy objects when enabled, but
  the CA-bundle design no longer uses that path; left for compatibility, not the recommended route.
- `helm uninstall` still leaves the PostgreSQL PVC; `/app/data` remains an `emptyDir`.
