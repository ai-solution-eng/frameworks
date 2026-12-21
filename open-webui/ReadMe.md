# Open WebUI

> **PCAI is a Kubernetes wrapper — you never run `helm` or `kubectl` to deploy.**
> You import the packaged `open-webui` chart (chart name `open-webui-postgres`,
> chart 19.3.0 / app 0.14.3) into PCAI once, then drive the whole deployment by
> setting the chart's values in the PCAI *Helm Values* editor (or via the PCAI
> API). A few one-time platform prep steps (trust bundle, Keycloak client setup,
> reading generated Secrets) still use `kubectl` with cluster-admin access.
>
> The old chart's uncommitted notes are preserved below and updated for 19.3.0:
> the OIDC keys are `sso.*` / `sso.oidc.*` (the earlier `oidc:*` snippet
> was ignored by the template), the PostgreSQL password is no longer a committed
> demo value, and the first admin comes from a generated Secret instead of a
> first-come signup race.

## Deploying on PCAI

Import the chart and set these values in the *Helm Values* editor. Only the
`ezua` endpoint is site-specific; everything else has a hardened default.

```yaml
# values.yaml — the keys PCAI renders from
ezua:
  virtualService:
    endpoint: "open-webui.${DOMAIN_NAME}"      # PCAI substitutes ${DOMAIN_NAME}
    istioGateway: "istio-system/ezaf-gateway"
  # Optional platform oauth2-proxy gate in front of the WHOLE host (no notPaths).
  # Off by default: Open WebUI's own login/OIDC is the gate today. See Security notes.
  authorizationPolicy:
    enabled: false
  # Clone the platform ingress-cert Secret into the release namespace (self-signed clusters).
  selfSignedCert: false

# Bundled PostgreSQL (default on). The password is generated into a Secret; leave
# postgresql.password and postgresql.existingSecret empty for a new install.
postgresql:
  enabled: true
  persistence:
    size: 8Gi
# existingSecret: "my-openwebui-pg"          # key: postgres-password
# password: ""                               # only to adopt an existing DB (see Upgrading)
# databaseUrl: "postgresql://<user>:<password>@<host>:<port>/<db>"  # external DB; ignored while postgresql.enabled

# Bootstrap admin (default on): created at first startup from a generated Secret.
adminUser:
  enabled: true
  email: "admin@open-webui.local"            # change before first install if you want a real address
  # existingSecret: "my-openwebui-admin"     # key: admin-password
  # password: ""                             # discouraged; empty = generated

# Point at models deployed on MLIS (OpenAI-compatible endpoints). No key is committed.
# Multiple endpoints: URLs in openaiBaseApiUrls, keys matched by position and read
# from a Secret (semicolon-separated values) — or list them in openaiApiKeys.
openaiBaseApiUrls:
  - "https://<model>.<ns>.serving.<domain>/v1"
openaiApiKeysExistingSecret: "openai-api-keys"   # key: semicolon-separated tokens
openaiApiKeysExistingSecretKey: "api-keys"
# Single endpoint alternative (uses the singular key):
# openaiBaseApiUrl: "https://<model>.<ns>.serving.<domain>/v1"
# openaiApiKeyExistingSecret: "openai-api-key"
# openaiApiKeyExistingSecretKey: "api-key"

# SSO / OIDC (optional, off by default; set the exact sso.* keys — see below)
# sso:
#   enabled: true
#   enableSignup: true
#   oidc:
#     enabled: true
#     clientId: "ua"
#     providerUrl: "http://keycloak.keycloak.svc.cluster.local/realms/UA/.well-known/openid-configuration"
#     clientExistingSecret: "open-webui-oidc"
#     clientExistingSecretKey: "client-secret"
```

**First login.** With the default `adminUser.enabled: true` the chart creates the admin
account at startup while the database is empty; no first-signup race is possible.
Read the generated password (Secret `<helm-fullname>-admin`, key `admin-password`;
for release `open-webui` that is `open-webui-open-webui-postgres-admin`):

```bash
kubectl -n <namespace> get secret -l app.kubernetes.io/component=open-webui-postgres -o name
kubectl -n <namespace> get secret <fullname>-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

Log in as `adminUser.email` (default `admin@open-webui.local`) with that password
through the local login form (`ENABLE_LOGIN_FORM: "true"`), then change it in
*Settings → Account*. To choose your own email or password before the first
install, set `adminUser.email` and either `adminUser.existingSecret` (key
`admin-password`) or `adminUser.password`.

**Users and roles (hardened defaults).**

| Setting | Default | Effect |
|---|---|---|
| `DEFAULT_USER_ROLE` | `pending` | New signup/OIDC-JIT users see the pending screen until an admin approves them; no auto-activation. |
| `ENABLE_SIGNUP` | `false` | Local self-registration is closed. Admins create users in *Settings → Users*; OIDC JIT is separate. |
| `ENABLE_LOGIN_FORM` | `true` | Local login form for the bootstrap admin. Set `false` only for an SSO-only instance. |
| `ENABLE_INITIAL_ADMIN_SIGNUP` | `false` | Blocks the empty-DB signup bootstrap when the login form is off. |
| `adminUser.enabled` | `true` | Headless bootstrap admin from a Secret; closes the fresh-database first-signup-becomes-admin race. |

If you disable `adminUser` (`adminUser.enabled: false`) on an empty database, then:
- with `ENABLE_LOGIN_FORM: "true"`, the first local signup becomes admin (Open WebUI
  ignores `ENABLE_SIGNUP` for the very first account and then disables signup in the DB);
- with `ENABLE_LOGIN_FORM: "false"`, signup is refused unless you set
  `ENABLE_INITIAL_ADMIN_SIGNUP: "true"` for the bootstrap (or use the OIDC first-login
  flow below).
Either way, do the bootstrap deliberately and immediately after import.

**Scale the DB.** When you plan to have a lot of users (talking like more than 10)
and several documents in there, either use an external database (`databaseUrl`,
with `postgresql.enabled: false`) or raise `postgresql.persistence.size`
(default 8Gi). The Open WebUI data PVC defaults to 20Gi for uploads and local
data. If you do not size it, you might hit weird error messages in the pod logs
regarding the database/storage.

## Running alongside other Open WebUI releases

Several Open WebUI releases can run on one PCAI unit. Each release needs its own
namespace, its own hostname, and its own database/Redis/PVCs — the chart already
names resources per release, but two imports into the *same* namespace (or two
releases claiming the *same* `ezua.virtualService.endpoint`) collide.

Pick a release name/namespace/endpoint before importing, for example:

| Item | Example value |
|---|---|
| Framework / release name | `owui-0-14-3` (or leave the chart name `open-webui-postgres`) |
| Namespace | `openwebui-0-14-3` (new; do not reuse an existing Open WebUI namespace) |
| Endpoint (`ezua.virtualService.endpoint`) | `openwebui-0-14-3.<domain>` (must be unique) |
| OIDC redirect URI | `https://openwebui-0-14-3.<domain>/oauth/oidc/callback` |

Steps:

1. Create the namespace and register the callback + client Secret **with the new endpoint**
   (the script's default host is `open-webui.<domain>`; pass `--endpoint` for a parallel
   release):

   ```bash
   kubectl create namespace openwebui-0-14-3
   ./configure_oidc.sh --namespace openwebui-0-14-3 \
     --endpoint openwebui-0-14-3 --create-secret   # bare name -> openwebui-0-14-3.<domain>
   ```

2. Import the chart into that namespace with `ezua.virtualService.endpoint` set to the
   same hostname and the OIDC values from section *Single Sign-On*
   (`sso.oidc.clientExistingSecret: open-webui-oidc`).

3. Verify the new VirtualService host only routes the new release and that the old
   releases still answer on their own hosts:

   ```bash
   kubectl get vs,sts,deploy -n openwebui-0-14-3
   kubectl get vs -n <old-namespace> -o jsonpath='{range .items[*]}{.spec.hosts}{"\n"}{end}'
   curl -sI https://openwebui-0-14-3.<domain>/ | head -1   # 302 to Keycloak / 200
   ```

Notes:
- Resource names include the release name (`<release>-open-webui-postgres...`), so two
  releases can share a namespace only if their release names differ; separate namespaces
  are still recommended to keep PVCs, Secrets and RBAC isolated.
- Do **not** copy another release's `open-webui-oidc` Secret: the client id/secret are the
  shared `ua` client, but the script also adds the new redirect URI. Re-running it for the
  new endpoint is idempotent.
- Old releases keep running unchanged; the new chart never touches their resources.
- **Proxy / kubeconfig:** `configure_oidc.sh` shells out to plain `kubectl` and `curl`, so a
  helper that sets `--kubeconfig` / `https_proxy` per call does not reach it. Pass
  `--kubeconfig <path> --proxy <url>` (exported to both tools), or export `KUBECONFIG` and
  `https_proxy` / `HTTPS_PROXY` in the shell first. The script preflights the cluster and
  prints the kubeconfig, proxy and kubectl error it saw when it cannot connect.
## PCAI with self-signed certificate

When adding Open WebUI as an additional Framework in an AI Essentials
environment that uses self-signed certificates, additional steps are required
to interact with other frameworks within AIE seamlessly — for example models
deployed via MLIS.

### Edit the trust bundle resource (one-time platform-admin step)

> This step is required only once per cluster, and it is a PCAI/platform
> admin action, not an app deployment step. If frameworks have been imported
> before, it may already be done.

Ensure the `useDefaultCAs: true` flag is added to the `spec:` section of your
bundle. This collects all standard public CAs and cluster custom CAs into a
single configmap:

```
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

Note: By default `useDefaultCAs` is often not set. Once the bundle is edited,
the `ezaf-root-ca` configmap is automatically updated in every namespace.

### Enable the root CA in Open WebUI values

The 19.3.0 chart mounts the bundle and exports the certificate env vars for you:
set `ezafRootCa.enabled: true`. Defaults match the ConfigMap created by the
bundle (`ezaf-root-ca`, key `ezaf-root-ca.crt`, mount path
`/etc/ssl/certs/ca-certificates.crt`) and set `REQUESTS_CA_BUNDLE`,
`SSL_CERT_FILE` and `AIOHTTP_CLIENT_SESSION_SSL`:

```yaml
ezafRootCa:
  enabled: true
  # configMapName: "ezaf-root-ca"           # override if your trust bundle target differs
  # configMapKey: "ezaf-root-ca.crt"
  # mountPath: "/etc/ssl/certs/ca-certificates.crt"
```

For reference, the equivalent manual configuration (only needed on older charts
or if the ConfigMap name/key differs) is:

```yaml
volumes:
  - name: ezaf-root-ca
    configMap:
      defaultMode: 420
      name: ezaf-root-ca
      items:
      - key: ezaf-root-ca.crt
        path: ca-certificates.crt
volumeMounts:
  container:
    - mountPath: /etc/ssl/certs/ca-certificates.crt
      name: ezaf-root-ca
      readOnly: true
      subPath: ca-certificates.crt
extraEnvVars:
  REQUESTS_CA_BUNDLE: /etc/ssl/certs/ca-certificates.crt
  SSL_CERT_FILE: /etc/ssl/certs/ca-certificates.crt
  AIOHTTP_CLIENT_SESSION_SSL: /etc/ssl/certs/ca-certificates.crt
```

## Single Sign-On (SSO) with OIDC

Open WebUI can be configured to use OAuth and SSO with OpenID Connect (OIDC),
which is used for identity and access management in PCAI/AIE (Keycloak realm
`UA`, client `ua`). The included script automates the addition of a valid
redirect URI for the Keycloak OIDC endpoint and prints the client secret.

### 1. Register the Open WebUI callback and get the client secret

Run the provided script ([configure_oidc.sh](configure_oidc.sh)) from a terminal
configured with the admin `KUBECONFIG` (it reads Keycloak's `admin-pass` Secret):

```bash
chmod +x configure_oidc.sh
./configure_oidc.sh --create-secret
# Parallel release on a different host (see "Running alongside other Open WebUI releases"):
# ./configure_oidc.sh --namespace openwebui-0-14-3 --endpoint openwebui-0-14-3 --create-secret
```

What the script does:
- adds `https://<endpoint>/oauth/oidc/callback` to the `ua` client in realm `UA`
  (`<endpoint>` is `open-webui.<domain>` by default or `--endpoint <fqdn>`;
  preserving the rest of the client representation; it no longer overwrites
  client fields);
- prints the secret and, with `--create-secret`, creates/updates the Secret
  `open-webui-oidc` (key `client-secret`) in the release namespace (default
  `open-webui`; override with `--namespace` or `OPENWEBUI_NAMESPACE`);
- uses TLS verification by default. On a self-signed cluster pass
  `KEYCLOAK_CA_CERT=/path/to/ca.crt` (or set `KEYCLOAK_INSECURE=1` to opt into
  `-k` for one run);
- accepts `--remove` (with `--endpoint`) to delete that callback from the `ua`
  client again (e.g. to clean up a callback registered for a mistyped hostname); it
  never touches the Secret;
- accepts `--show` (print the `ua` client's current `redirectUris`, the expected
  callback and whether it is present, then exit without changing anything), which is the
  first thing to run when Keycloak answers *Invalid parameter: redirect_uri*;
- accepts `--kubeconfig <path>` and `--proxy <url>` (or respects exported
  `KUBECONFIG` / `https_proxy` / `HTTPS_PROXY` / `ALL_PROXY`) and preflights
  cluster reachability before changing anything. A shell helper that passes
  `--kubeconfig` / sets a proxy only for its own call (e.g. a fish `k` function)
  does not configure this script's plain `kubectl`/`curl` — export the variables
  or pass the flags.

Without `--create-secret` the script prints the `clientSecret` value; either
copy it into `sso.oidc.clientSecret` (stored in the PCAI values — not
recommended) or create a Secret yourself:

```bash
kubectl -n <namespace> create secret generic open-webui-oidc \
  --from-literal=client-secret='<secret from configure_oidc.sh>'
```

### 2. Set the sso.* values (the chart reads these exact keys)

```yaml
sso:
  enabled: true
  # JIT account creation for OIDC logins. Enable for onboarding; new users start
  # as DEFAULT_USER_ROLE (pending) unless the groups role mapping below grants a role.
  enableSignup: true
  enableRoleManagement: true
  oidc:
    enabled: true
    clientId: "ua"                          # already the PCAI default
    providerUrl: "http://keycloak.keycloak.svc.cluster.local/realms/UA/.well-known/openid-configuration"
    clientExistingSecret: "open-webui-oidc" # preferred
    clientExistingSecretKey: "client-secret"
    # clientSecret: "<from configure_oidc.sh>"  # only if not using existingSecret
  roleManagement:
    rolesClaim: "groups"                    # already the PCAI default
    allowedRoles: "*"                       # "*" = any token with a groups claim; set to exact Keycloak group value(s) to gate
    adminRoles: "admin"                     # exact Keycloak admin group value(s)
```

`WEBUI_URL` and `OPENID_REDIRECT_URI` are derived from
`ezua.virtualService.endpoint` automatically (`https://<endpoint>` and
`https://<endpoint>/oauth/oidc/callback`) unless you override them in `extraEnvVars`.
If you change the endpoint, re-run `configure_oidc.sh` so Keycloak has the new
callback.

> **`--endpoint` must be exactly the host in `ezua.virtualService.endpoint`**
> (character-for-character: `open-webui-x` and `openwebui-x` are different
> hostnames). A mismatch registers a callback Keycloak never receives, and the SSO
> button then shows *Invalid parameter: redirect_uri*. Use `--show` with the same
> `--endpoint` to compare, and `--remove --endpoint <wrong-host>` to clean the stale
> entry up.

### 3. First login / onboarding flow

**OIDC onboarding (recommended; keeps the generated bootstrap admin).** With the
default `adminUser` the database already has an admin, so the first OIDC user
is **not** promoted to admin: with `sso.enableSignup: true` a new OIDC account
is created `pending` when the token has no `groups` claim, or mapped to
`user`/`admin` when the `groups` claim matches `allowedRoles`/`adminRoles` (with
the shipped `allowedRoles: "*"` any token that carries a `groups` claim becomes
an active `user` immediately). Approved by the bootstrap admin in
*Settings → Users*. This keeps the admin bootstrap race-free, but note that
**signup is reachable by any account that can complete the OIDC flow** — the
platform oauth2-proxy admits any Keycloak realm account (including pending ones)
— so gate it with Keycloak/oauth2-proxy group scoping and/or a narrower
`allowedRoles`.

**Choosing who gets in (role mapping).** The shipped defaults keep the PCAI
groups strategy but avoid locking every SSO user out:
`enableRoleManagement: true`, `rolesClaim: groups`, `allowedRoles: "*"`,
`adminRoles: "admin"`. Open WebUI 0.14.3 denies a login whose token carries a
`groups` claim that matches neither list, and its own empty-value fallback is
only `user,admin` / `admin` — so empty values can 403 tokens carrying other
group names. `"*"` admits any authenticated token that has a `groups` claim as
active `user`; tokens without a `groups` claim stay `pending` until approved.
- To gate access to specific Keycloak groups, replace `"*"` with the exact
  claim value(s) (e.g. `"/UA-Users"` or `open-webui-users`) and set
  `adminRoles` to the admin group value(s) (a matching `adminRoles` value gives
  `admin`; a matching `allowedRoles` value gives active `user`).
- To require **admin approval for every JIT user** even when the token carries a
  groups claim, set `enableRoleManagement: false`: new OIDC users then keep
  `DEFAULT_USER_ROLE` (`pending`) until approved. (Existing accounts keep
  their role.)
- **Roles are recomputed on every OIDC login** while role management is on: a
  user promoted to admin in *Settings → Users* is set back to `user` on their
  next SSO login unless their token's `groups` claim matches `adminRoles` (a
  token with no groups claim keeps the existing role). For durable OIDC admins
  either put them in the Keycloak group mapped by `adminRoles`, or run with
  `enableRoleManagement: false` and promote in the UI.
- **Closing signup after onboarding:** `sso.enableSignup: false` (with the
  default `sso.mergeAccountsByEmail: false`) stops *new* OIDC accounts from
  being created; OIDC accounts that already logged in keep signing in (lookup
  is by `(provider, sub)`). Admin-created local accounts are **not** linked to
  OIDC automatically — linking an existing local account by email requires
  `sso.mergeAccountsByEmail: true`, which trusts the IdP email (and would let a
  matching email claim take over, including the bootstrap admin's); keep it off.

**First-OIDC-login-becomes-admin bootstrap (only when you disable `adminUser`).**
If `adminUser.enabled: false` and the database is empty, Open WebUI promotes the
first OIDC account to admin when `sso.enableSignup: true`. Do this immediately
after import with the intended admin account, before exposing the endpoint; then
gate who may log in with `allowedRoles`/`adminRoles` and consider turning
`sso.enableSignup` off once accounts exist. Open WebUI's role management
(`enableRoleManagement: true`, `rolesClaim: groups`) reads the Keycloak
`groups` claim: a groups-claim value matching `adminRoles` gives admin, matching
`allowedRoles` gives active user (this bypasses `pending`), and a user with
no groups claim keeps `DEFAULT_USER_ROLE` (`pending`). Open WebUI's own
fallback when these values are empty is `user,admin` (allowed) / `admin`
(admin), so a token carrying a `groups` claim with other names is denied with
"Access Prohibited"; that is why PCAI defaults to `allowedRoles: "*"` and
`adminRoles: "admin"`. Replace them with your realm's exact group values to
gate access.

If you keep the old ReadMe flow of copying `clientSecret` into values: note that
the correct key is `sso.oidc.clientSecret` (and `sso.enabled`,
`sso.oidc.enabled` must both be `true`). The template refuses to render OIDC
with neither `sso.oidc.clientSecret` nor `sso.oidc.clientExistingSecret`, and
there is no placeholder secret in the shipped values.

## Upgrading from chart 16.3.0 (app 0.13.5 → 0.14.3)

Back up the database first: Open WebUI 0.14.0 is a breaking 0.x release and runs
migrations on startup.

1. **PostgreSQL password.** 16.3.0 initialised the bundled PostgreSQL with a fixed
   demo password (equal to the database/user name, `openwebui`). The new chart
   generates a random password, which will not match an existing data volume.
   For an existing release set `postgresql.password` to the old password (it is
   wrapped into the chart Secret and kept) or point `postgresql.existingSecret`
   at a Secret holding it under key `postgres-password`, then upgrade. For a
   fresh install leave both empty to use the generated Secret. Alternatively
   migrate to an external DB with `postgresql.enabled: false` + `databaseUrl`.
2. **Persisted Open WebUI config.** Open WebUI stores ConfigVar values in its
   database and existing DB values win over new env defaults. After the upgrade
   review *Settings → Admin → Authentication/Admin* (or reset config once with
   `RESET_CONFIG_ON_START=true`) to confirm `DEFAULT_USER_ROLE=pending`,
   `ENABLE_SIGNUP=false` and your intended `ENABLE_LOGIN_FORM`; old values such
   as `default_user_role=user` otherwise stay in effect.
3. **Bootstrap admin.** With an existing DB the headless admin is not created
   (it only runs while there are no users); your existing admin keeps working.
   The generated `<fullname>-admin` Secret is created but unused. Rotate the
   old admin's password if the old chart's signup defaults were ever exposed.
4. **OIDC.** The old placeholder `clientSecret` is gone. Provide the real secret
   via `sso.oidc.clientExistingSecret` (run `configure_oidc.sh --create-secret`)
   or `sso.oidc.clientSecret`, and set `sso.enabled: true` +
   `sso.oidc.enabled: true`.
5. **Hardened defaults** now ship: pipelines/terminals/tika/ollama off,
   `openaiApiKey` empty, `persistence.size` 20Gi. Set what you need explicitly.

## Security notes and residuals

- **No platform SSO gate by default.** Open WebUI authenticates with its own login
  or OIDC; the chart does not render an Istio AuthorizationPolicy unless you set
  `ezua.authorizationPolicy.enabled: true`. That optional policy puts the
  platform `oauth2-proxy` gate in front of the **whole host** (no `notPaths`
  carve-outs; selector `istio: ingressgateway`, which is the only selector that
  matches the live gateway pods). When enabled, Open WebUI's own login still sits
  behind the gate for direct/in-cluster access; an SSO-only setup should therefore
  enable OIDC as well.
- **No committed credentials.** The bootstrap admin password and PostgreSQL
  password are generated into Secrets (`<fullname>-admin`,
  `<fullname>-postgresql`; both carry `helm.sh/resource-policy: keep`) or come
  from `existingSecret`. `openaiApiKey`, all SSO client secrets and the OIDC
  placeholder are empty in values. `WEBUI_SECRET_KEY` is not committed either:
  the container generates and persists it under the data PVC; pin it from a Secret
  via `extraEnvVars` if you run multiple replicas.
- **Remote tools off.** Pipelines, Terminals, Tika and Ollama subcharts are
  disabled by default. Pipelines has no built-in API-key mechanism — if enabled,
  set `pipelines.extraEnvVars` `PIPELINES_API_KEY` from a Secret and match it
  with `openaiApiKeyExistingSecret`. Terminals generates its own `api-key`.
  Ollama (if re-enabled) gets `hpe-ezua/resource-type: gpu` on its pods.
- **configure_oidc.sh** needs cluster-admin `KUBECONFIG` because it reads the
  Keycloak `admin-pass` Secret and mutates the shared `ua` client. It keeps the
  client's other fields and uses TLS verification by default (see above); the
  Keycloak `ua` client is shared with other AIE components, so treat the
  printed client secret as sensitive.
- **Residual risk:** "pending" users can sign in to the pending screen only; no
  content/endpoints. Local password login remains enabled for the bootstrap admin
  unless you set `ENABLE_LOGIN_FORM: "false"` (then use OIDC). OIDC role
  mapping is only as strong as the Keycloak groups claim — verify the realm emits
  it before relying on `allowedRoles`/`adminRoles` gating. With the default
  `allowedRoles: "*"`, a token that carries a `groups` claim is admitted as an
  active `user` without `pending` approval; tighten `allowedRoles` to real
  group names (or set `enableRoleManagement: false`) if every OIDC user must be
  approved by an admin.
