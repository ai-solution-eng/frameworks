# Langflow IDE — PCAI chart (0.1.14, Langflow 1.14.1)

Helm chart for [Langflow](https://github.com/langflow-ai/langflow) as an IDE, adapted for
**HPE Private Cloud AI**: Istio route with an optional platform-SSO gate, external
PostgreSQL, Keycloak authentication through a pluggable `auth_service` (no custom
image), platform CA trust and corporate-proxy support.

| | |
|---|---|
| Chart version | `0.1.14` |
| appVersion (Langflow) | `1.14.1` |
| Images | `langflowai/langflow:1.14.1`, `langflowai/langflow-frontend:1.14.1` |

This is a **reference implementation** validated on an HPE lab PCAI cluster. Everything
site-specific is a value; the tables below list what to change. The companion
[`../porting.md`](../porting.md) records the 1.13.0 → 1.14.1 compatibility evidence and
the security decisions behind this chart.

---

## 1. Customize before installing

| Value | Default | Set it to |
|---|---|---|
| `ezua.domainName` | `${DOMAIN_NAME}` | your PCAI domain. The PCAI **Import Framework** substitutes it; with plain `helm` you must set it |
| `ezua.virtualService.endpoint` | `langflow.${DOMAIN_NAME}` | the browser hostname |
| `ezua.authorizationPolicy.enabled` | `true` | `false` to drop the SSO gate |
| `langflow.backend.oidc.realm` | `UA` | your Keycloak realm — **case-sensitive** |
| `langflow.backend.oidc.keycloakNamespace` | `keycloak` | namespace of the in-cluster Keycloak |
| `langflow.backend.oidc.audience` | `ua` | the expected JWT audience: the platform oauth2-proxy client id (`ua`), or this deployment's own client id if it has one. **Always verified**; empty fails render and startup |
| `langflow.backend.oidc.jit.autoActivate` | `false` | `true` to let first-time SSO users become active without an admin (see §3.4) |
| `ezua.mcpVirtualService.enabled` | `false` | `true` only when you need the separate SSO-free machine hostname for MCP/API-key clients |
| `langfuse.enabled` | `false` | `true` only if you run Langfuse and have its Secret |
| `proxy.enabled` | `false` | `true` if the cluster has no direct egress |
| `langflow.backend.resources` | 4 CPU / 10 GiB req | size to your nodes |
| `postgresql.image` | `bitnamilegacy/postgresql` | your registry mirror if air-gapped |

### Prerequisites the chart does not create

**Secret `langflow-auth`** — three keys:

```bash
kubectl create secret generic langflow-auth -n <namespace> \
  --from-literal=secret-key="$(openssl rand -base64 32)" \
  --from-literal=superuser-password='<password>' \
  --from-literal=nvidia-api-key='<nvapi-key>'
```

> `secret-key` is the Fernet key that encrypts stored global variables and credentials.
> **It must never change** — re-keying makes existing encrypted data unreadable.
> `superuser-password` is the local `admin` bootstrap login and should be a strong,
> unique password (it is the way to activate pending SSO users, see §3.4).

**Secret `langflow-postgres-auth`** — used by the bundled PostgreSQL subchart and by
the backend's external-database URL. Both keys are required (`postgres-password` for the
`postgres` admin user, `password` for the `langflow` user):

```bash
kubectl create secret generic langflow-postgres-auth -n <namespace> \
  --from-literal=postgres-password="$(openssl rand -hex 24)" \
  --from-literal=password="$(openssl rand -hex 24)"
```

> Use hex (or another URL-safe alphabet): the chart composes the SQLAlchemy URL as
> `postgresql://user:password@host:port/db` without escaping. There is no committed
> default password in `values.yaml`; `postgresql.auth.existingSecret` names this Secret.
> If you change the Secret name, update `langflow.backend.externalDatabase.password`
> (and, if PostgreSQL is external, `postgresql.enabled: false`).

**Secret `langfuse-credentials`** — only when `langfuse.enabled: true` (keys `public-key`, `secret-key`).

**ConfigMap `ezaf-root-ca`** — present in every PCAI namespace once the `ezaf-root-ca`
bundle has `useDefaultCAs: true`. The backend mounts it for outbound TLS (§5).

---

## 2. Install

**From the folder** (edit `values.yaml` in place):

```bash
helm install langflow-ide ./0.1.14-sso -n <namespace> --create-namespace
```

**From the packaged chart** (keep your own overrides):

```bash
helm show values langflow-ide-0.1.14.tgz > my-values.yaml   # comments included
$EDITOR my-values.yaml
helm install langflow-ide ./langflow-ide-0.1.14.tgz -n <namespace> -f my-values.yaml
```

**Through PCAI**: *Tools & Frameworks → Import Framework*, upload the `.tgz`, pick a
namespace, edit the values in the wizard. `${DOMAIN_NAME}` is substituted for you.

---

## 3. Authentication — two independent layers

```
  gate ON   browser → ezaf-gateway → oauth2-proxy → Keycloak → Langflow
            every request carries the SSO identity; Langflow's own login page is
            unreachable (use /oauth2/sign_out to end the session)

  gate OFF  browser → Langflow → its own login page (local accounts)
```

`ezua.authorizationPolicy.enabled` controls the gate only. It does **not** touch
Langflow's internal auth (`LANGFLOW_AUTO_LOGIN=false` stays), the route, or the machine door.
The policy matches the whole browser host — there are deliberately **no `notPaths`
carve-outs**; the machine door is a separate opt-in hostname (§4).

**Never** pair "gate off" with `LANGFLOW_AUTO_LOGIN=true`: that gives anonymous superuser
access to anyone who can reach the service, including in-cluster callers.

### 3.1 SSO plugin

`files/sso/pcai_keycloak` is delivered as a ConfigMap, mounted on `PYTHONPATH` and
registered through `lfx.toml` (config-file discovery overrides the built-in auth factory)
— no custom image. The StatefulSet renders its env from `langflow.backend.oidc`; those
vars are deliberately not in the user-editable env list, because dropping one silently
disables SSO. `LANGFLOW_EXTERNAL_AUTH_ENABLED=false` is also rendered by the StatefulSet
so the stock `EXTERNAL_AUTH_*` header/cookie path cannot become a second SSO entry point.

```bash
kubectl logs -n <namespace> sts/langflow-service | grep -i "KeycloakAuthService active"
```

Token flow: oauth2-proxy validates the user with Keycloak and forwards the user's **Keycloak ID token as `Authorization: Bearer <jwt>`** (its alpha config injects `Authorization` from claim `id_token` with prefix `Bearer `; see `../porting.md` for the evidence). The ID token carries `aud=azp=ua` (the oauth2-proxy `clientID`), payload `typ: ID` and header `typ: JWT`, `preferred_username`/`email`, and `groups` only when the realm emits a group mapper; `realm_access`/`resource_access` are generally absent. Langflow's stock `oauth2_login` reads that header (or the `access_token_lf` cookie of a local login); the plugin trusts **only the signed JWT** — it reads no `X-Forwarded-User` / `X-Forwarded-Email` / `X-Forwarded-Access-Token` identity headers.

### 3.2 Token validation

- **Signature:** asymmetric algorithms only (`RS256` default, `OIDC_ALGORITHMS` override limited to `RS*/PS*/ES*`); `none`/HMAC confusion is rejected. The JWT **header** `typ` must be **present** and in the RFC 9068 allowlist (`JWT`, `at+jwt`, `application/jwt`, `application/at+jwt`) — an absent or foreign `typ` is rejected. Only the header is checked: the Keycloak ID token's payload `typ: ID` is accepted and no code path requires payload `typ: Bearer`.
- **Issuer:** `OIDC_ISSUER` (public `https://keycloak.<domain>/realms/<realm>`) must match `iss` exactly.
- **Audience:** `OIDC_AUDIENCE` is **required** and always verified — it matches the token's `azp` when present, otherwise `aud`. Empty value fails both `helm template` and plugin startup, so audience checking can never silently disable. Default `ua` matches the ID token issued for the platform oauth2-proxy `clientID: ua`; set this deployment's own client id only if the IdP emits it in `aud`/`azp` for this token.
- **Time:** `exp` required; `nbf`/`iat` verified; 60 s clock-skew leeway (`OIDC_CLOCK_SKEW_SECONDS`).
- **Claims:** `sub` required. `preferred_username` (or `OIDC_USERNAME_CLAIM`) is used as the Langflow username; a present-but-unusable claim rejects the token. `email` (or `OIDC_EMAIL_CLAIM`) is stored on the SSO profile only — never used to match an account.
- **Keys:** the in-cluster `http://keycloak.<ns>.svc.cluster.local/.../certs` URL is allowed only for cluster-local hosts (`*.svc`, `*.svc.cluster.local`, loopback); any other JWKS URL must be HTTPS. One `PyJWKClient` per process caches keys with a 300 s TTL and a 16-key bound; no tokens are cached.
- **Failures:** only JWT credential verdicts become 401. A JWKS/IdP outage returns 503 (`AuthBackendUnavailableError`); database errors propagate instead of being reported as "invalid token".

### 3.3 Account binding

- SSO identity is bound **only** by `(sso_provider, sso_user_id)` in `sso_user_profile`, protected by its unique indexes. A Keycloak `sub` is mapped only to the user that owns that profile.
- **No auto-link by username or email:** a token never attaches to an existing local account. If the desired username is already taken by a local user, the SSO user gets an opaque `keycloak-<digest>` username; the local account is untouched.
- Existing profiles are never re-bound to a different `sub`; a missing/inactive mapped user fails closed. Templates for new profiles are created only after the user row is flushed, and a concurrent-creation race re-reads the profile instead of minting a duplicate.
- Changing `langflow.backend.oidc.providerName` starts a new provider namespace: existing profiles stop matching and users are created fresh. Keep it stable (`keycloak`).
- User creation goes through Langflow 1.14.1's `admit_user_creation` pre-creation authorization hook, so an installed authorization plugin can refuse signup/JIT.

### 3.4 JIT provisioning — pending by default

A first-time SSO user is created **inactive** (pending an administrator) unless an explicit
policy authorises activation:

| `oidc.jit.autoActivate` | `oidc.jit.allowedGroups` | Result for a new SSO user |
|---|---|---|
| `false` (default) | any | Created inactive; login is refused (`InactiveUserError`) until activated |
| `true` | non-empty | Active only if a claim matches `allowedGroups`; otherwise inactive |
| `true` | empty | Active only if `email_verified` is `true` in the token; otherwise inactive |

`oidc.jit.groupsClaim` selects the claim; default `groups`. The forwarded **ID token** has no `realm_access` / `resource_access` claims and carries `groups` only when the realm configures a group mapper — an absent groups claim is a no-match, so with `allowedGroups` set the user stays **pending** (fail closed, no fallback). If you need group-based auto-activation, add the group mapper to the `ua` client's ID token first. With `allowedGroups` empty, auto-activation uses the `email_verified=true` claim; if the IdP omits `email_verified`, keep `autoActivate=false` and activate users explicitly. **Startup warning:** `autoActivate: true` with `allowedGroups: []` is a weaker, email-only policy — the plugin logs a `WARNING` at startup naming it (visible in `kubectl logs … | grep -i OIDC_JIT_AUTO_ACTIVATE`); prefer `allowedGroups` when the realm can emit `groups`. Independent of SSO: `LANGFLOW_ENABLE_SIGNUP=false` closes public self-registration (1.14.1 defaults it to `true`) and `LANGFLOW_NEW_USER_IS_ACTIVE=false` keeps admin-created users inactive as well.

**Activating a pending user** (gate ON means the local login page is behind oauth2-proxy):
use an authenticated administrator session. Easiest options:

1. Temporarily enable the machine door (`ezua.mcpVirtualService.enabled=true`), obtain an admin token with `POST https://langflow-mcp.<domain>/api/v1/login` (local `admin` + `superuser-password`), then `PATCH https://langflow-mcp.<domain>/api/v1/users/<id>` with `{"is_active": true}`, and disable the machine door again; or
2. `kubectl port-forward -n <ns> svc/langflow-service-backend 7860:7860` and use the same `/api/v1/login` + `PATCH /api/v1/users/<id>` against `http://127.0.0.1:7860`; or
3. For a managed realm, prefer `autoActivate: true` with `allowedGroups` so Keycloak group membership is the authorization decision.

Existing SSO users (profiles already bound) are unaffected by the pending change; their
`is_active` state is whatever the database already holds.

### 3.5 What changed in Langflow 1.14.1 for the plugin

Verified against upstream `v1.13.0` (`63082cf`) → `v1.14.1` (`0557add`), see `../porting.md`:

- The plugin still subclasses `langflow.services.auth.service.AuthService` and overrides only `_authenticate_with_token` (signature unchanged). `BaseAuthService` / `AuthService` gained `external_token=` parameters on `get_current_user_from_access_token`, `get_current_user_mcp` and `get_current_user`; the inherited implementations pass them through, and the plugin keeps `LANGFLOW_EXTERNAL_AUTH_ENABLED=false` so that path is never active.
- 1.14.1 added a supported `EXTERNAL_AUTH_IDENTITY_RESOLVER` hook, but its built-in JWKS path rejects the in-cluster `http://keycloak...` URL (`EXTERNAL_AUTH_JWKS_URL` is HTTPS-only) and its JIT path hard-codes `is_active=True`. This chart keeps the `auth_service` plugin so split-horizon JWKS and pending-by-default JIT stay under one reviewed module.
- 1.14.1 authz hooks (`admit_user_creation`) and the new `session_version`/refresh-session logic are inherited from the stock `AuthService`; the plugin's JIT path calls the same pre-creation hook.
- 1.14.1 changed `ENABLE_SIGNUP` default to `true` and added `/healthz`; the chart pins signup off, keeps probes on `/health`, and keeps the stock CLI entrypoint.

---

## 4. Machine door (MCP / API-key clients) — opt-in, default off

`ezua.mcpVirtualService.enabled` (default **`false`**) adds a second hostname routed to
`/api/` only. Because the AuthorizationPolicy matches a single host, that hostname is never
delegated to oauth2-proxy: no SSO, Langflow API keys only. When enabled, treat it as
machine-only and do not publish it broadly; it also exposes `POST /api/v1/login` for the
local superuser, which is how pending JIT users can be activated (§3.4). MCP transport
paths (`/api/v1/mcp`, `/api/v2/mcp`) stay under `/api/`, so the prefix route covers them.

---

## 5. TLS trust

Langflow's MCP client uses `httpx` with `verify=True`, which trusts certifi's Mozilla
bundle only — HTTPS endpoints signed by the platform CA fail with *"unable to get local
issuer certificate"*.

```
SSL_CERT_FILE / REQUESTS_CA_BUNDLE / NODE_EXTRA_CA_CERTS
  -> /etc/ssl/certs/ezaf-ca-bundle.crt   (single-file mount of ezaf-root-ca)
```

The bundle is **merged** (public roots + cluster CA) on purpose: `SSL_CERT_FILE` replaces
the default store rather than extending it, so a CA-only file would break outbound public
HTTPS. The mount is one file beside the image trust store, never the whole directory.

## 6. Corporate proxy

`proxy.enabled: true` injects `HTTP(S)_PROXY` / `NO_PROXY` into the backend. `noProxy`
**must** cover cluster DNS (`.svc.cluster.local`) or the Keycloak JWKS fetch and Langfuse
go through the proxy and break. The chart refuses to render with an empty `noProxy`.

## 7. File uploads

`langflow.frontend.maxFileSizeUpload` (MB) becomes `LANGFLOW_MAX_FILE_SIZE_UPLOAD`,
consumed by the frontend image's own nginx template (`client_max_body_size`; the
entrypoint's `start-nginx.sh` envsubst contract is unchanged in 1.14.1).

## 8. Upgrading from 0.1.13 (Langflow 1.13.0)

1. **PostgreSQL secret.** 0.1.13 shipped a default PostgreSQL password and let the
   subchart create `langflow-ide-postgresql-service`. 0.1.14 requires
   `langflow-postgres-auth`. Reuse the existing DB password so the data directory keeps
   working:

   ```bash
   OLD_PW=$(kubectl get secret langflow-ide-postgresql-service -n <ns> \
     -o jsonpath='{.data.password}' | base64 -d)
   kubectl create secret generic langflow-postgres-auth -n <ns> \
     --from-literal=password="$OLD_PW" \
     --from-literal=postgres-password="$(openssl rand -hex 24)"
   ```

   (Or set `postgresql.auth.existingSecret` and the external-database `secretKeyRef.name`
   to `langflow-ide-postgresql-service`.) The old Secret is no longer referenced once the
   release is upgraded and can be removed after verification.
2. **Audience is now required.** Default `ua` matches the ID token the platform oauth2-proxy
   forwards (`aud=azp=ua`); only change it if the IdP emits a different `aud`/`azp` for this
   token. Existing SSO users keep working (same `iss`, same profiles); tokens that fail
   `azp`/`aud` now get 401.
3. **JIT users are pending by default.** Existing profiles are unaffected; set
   `langflow.backend.oidc.jit.autoActivate: true` (ideally with `allowedGroups` and a
   realm group mapper in the ID token) if first logins must activate immediately.
4. **Machine door is off by default.** If you relied on `langflow-mcp.<domain>`, set
   `ezua.mcpVirtualService.enabled: true`.
5. **Self-signup is off** (`LANGFLOW_ENABLE_SIGNUP=false`); admins can still create users.
6. Langflow runs its Alembic migrations on startup against the existing PostgreSQL;
   back up the database before upgrading (1.14.1 adds tables/columns such as refresh
   token sessions and `user.session_version`).

## 9. Known limitations

- **`/app/data` is an `emptyDir`.** Langflow's local storage (uploaded files, anything
  written to the config dir) does not survive a pod restart. Flows are safe — they live in
  PostgreSQL. Mount a PVC at `/app/data` if uploaded files must persist.
- **`helm uninstall` does not delete the PostgreSQL PVC.** Delete it explicitly for a
  clean reinstall.
- **Pending JIT users need an administrator** when `jit.autoActivate=false` (default); see §3.4.
- **Default audience `ua` is shared** across `ua`-fronted PCAI apps; set a per-app client id
  to get audience isolation (this mirrors the fleet advisory for the other OIDC apps).
- The Kyverno vendor-label ClusterPolicy is a `pre-install` hook: not refreshed on upgrade,
  not removed on uninstall.
- The `ezua.selfSignedCert: true` path from older charts is not used by the CA-bundle
  design; see `../porting.md` (it mounted over the whole `/etc/ssl/certs` directory).

## 10. Verify after install

```bash
kubectl get pods -n <namespace>                       # backend, frontend, postgres
kubectl logs -n <namespace> sts/langflow-service | grep -i "KeycloakAuthService active"
kubectl exec -n <namespace> sts/langflow-service -- \
  python -c "import ssl; print(ssl.get_default_verify_paths().cafile)"
# expect: /etc/ssl/certs/ezaf-ca-bundle.crt
```

Render checks (no cluster needed):

```bash
helm lint 0.1.14-sso
helm template langflow-ide 0.1.14-sso --set ezua.virtualService.endpoint=langflow.example.com >/dev/null
helm template langflow-ide 0.1.14-sso --set ezua.virtualService.endpoint=langflow.example.com \
  --set langflow.backend.oidc.audience="" 2>&1 | grep -i "audience"   # refuses
helm template langflow-ide 0.1.14-sso --set ezua.virtualService.endpoint=langflow.example.com \
  --set ezua.mcpVirtualService.enabled=true | grep -c "kind: VirtualService"   # 2
```
