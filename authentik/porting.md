# Porting authentik to PCAI
authentik is an open-source Identity Provider (IdP) for modern SSO. It supports SAML, OAuth2/OIDC, LDAP, RADIUS, and more, designed for self-hosting from small labs to large production clusters. [github](https://github.com/goauthentik/authentik)

## Changes in Helm chart
- Add PCAI's virtual service section to Values.yaml.
```yaml
ezua:
  virtualService:
    endpoint: "authentik.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"
```
- add HPE EzUA label for pod monitoring
```yaml
# General configuration shared across resources
global:
...
  # Add PCAI specific labels
  podLabels: 
    hpe-ezua/app: authentik
    hpe-ezua/type: vendor-service 
```

- Add virtualservice ( templates/virtualService.yaml )
```yaml
apiVersion: networking.istio.io/v1alpha3
kind: VirtualService
metadata:
  name: {{ printf "%s-%s-virtual-service" .Release.Name .Chart.Name }}
spec:
  gateways:
    - istio-system/ezaf-gateway
  hosts:
    - {{ .Values.ezua.virtualService.endpoint | required ".Values.ezua.virtualService.endpoint is required !\n" }}
  http:
    - match:
        - uri:
            prefix: /
      rewrite:
        uri: /
      route:
        - destination:
            # Insert target service name here
            host: {{ include "authentik.server.fullname" . }}.{{ .Release.Namespace }}.svc.cluster.local
            port:
              # Insert target service port number here
              number: {{ .Values.server.service.servicePortHttp }}
```

## Authentik-specific changes in values.yaml

Without these changes, the application may not deploy successfully or be unstable.

Most of these changes are listed in the "Example values to get started" section of the [official authentik helm repo Readme](https://github.com/goauthentik/helm/blob/main/charts/authentik/README.md#example-values-to-get-started).

The following values were provided (as of 2026.8.3 release):
 * `authentik.secret_key` - **hardcoded weak default REMOVED (2026-12-21).** Now empty by default; generated (64 chars) and reused from the release Secret. Override with an explicit value or `authentik.existingSecret.secretName` (must contain `AUTHENTIK_SECRET_KEY`).
 * `authentik.postgresql.password` - **hardcoded weak default REMOVED (2026-12-21).** Now empty by default; generated in `<release>-authentik-db` and injected into server/worker when the bundled PostgreSQL is enabled.
 * `postgresql.enabled` - `true` (bundled Bitnami PostgreSQL).
 * `postgresql.auth.password` - **hardcoded weak default REMOVED (2026-12-21).** The subchart now reads both passwords from `<release>-authentik-db` via `postgresql.auth.existingSecret` with custom key names `postgresql-admin-password` / `postgresql-user-password`.
 * `worker.resources.limits.memory` has been increased to 5120Mi, 10 times its original value (see values.yaml).
 * `ezua.authorizationPolicy` added: admin-only gateway SSO gate (see below).

## Credentials and secrets (2026-12-21)

The chart previously shipped weak literal defaults for `authentik.secret_key`, `authentik.postgresql.password` and `postgresql.auth.password` (the same known word). Those working defaults are gone from `values.yaml` and the packaged tarball; see git history for the exact former values, which must be treated as compromised.

### Default (bundled PostgreSQL, empty values)

- `<release>-authentik` (authentik config secret) contains `AUTHENTIK_SECRET_KEY` = random 64-char value generated on first install; on upgrade Helm `lookup` reuses the existing value, so sessions/encrypted data stay valid.
- `<release>-authentik-db` contains `postgresql-admin-password` and `postgresql-user-password` (random 32 chars each, reused on upgrade). Both the bundled PostgreSQL subchart (`postgresql.auth.existingSecret: '{{ .Release.Name }}-authentik-db'`) and authentik (explicit `AUTHENTIK_POSTGRESQL__PASSWORD` env secretKeyRef on server and worker) read the same Secret, so the app and database always agree.
- Retrieve generated values:
  ```bash
  kubectl get secret -n <namespace> <release>-authentik -o jsonpath='{.data.AUTHENTIK_SECRET_KEY}' | base64 -d; echo
  kubectl get secret -n <namespace> <release>-authentik-db -o jsonpath='{.data.postgresql-user-password}' | base64 -d; echo
  ```

### Existing secrets / custom credentials

- **Whole authentik config secret:** create a Secret containing the authentik config keys (at minimum `AUTHENTIK_SECRET_KEY`, `AUTHENTIK_POSTGRESQL__PASSWORD`, `AUTHENTIK_POSTGRESQL__HOST`, `AUTHENTIK_POSTGRESQL__USER`, `AUTHENTIK_POSTGRESQL__NAME`, `AUTHENTIK_POSTGRESQL__PORT`) and set `authentik.existingSecret.secretName`. The chart then skips its config secret. With bundled PostgreSQL, the explicit `AUTHENTIK_POSTGRESQL__PASSWORD` env still overrides envFrom with the value from `<release>-authentik-db`; keep it consistent or disable bundled PostgreSQL.
- **Pre-create the DB secret:** create `<release>-authentik-db` with keys `postgresql-admin-password` and `postgresql-user-password` and set `databaseSecret.create=false`; the chart will reference it but not overwrite it.
- **External PostgreSQL:** set `postgresql.enabled=false`, then set `authentik.postgresql.host`, `user`, `password` (and optionally `name`/`port`), or use `authentik.existingSecret`. The chart **fails closed** if `postgresql.enabled=false` and neither `authentik.postgresql.password` nor `authentik.existingSecret.secretName` is set.
- **Rotating:** changing `secret_key` invalidates authentik sessions and anything encrypted with it. Changing the DB password requires rotating the DB user as well (or recreate). For existing installs that ran with the old weak defaults: on upgrade the chart's lookup reads the old Secret values (or explicit site values), so old credentials persist until you rotate them - change the DB user's password and the Secret keys together (or use existingSecret/databaseSecret.create=false with new values) and restart.

## Admin-only SSO gate (AuthorizationPolicy)

`templates/authorizationpolicy.yaml` adds an Istio `AuthorizationPolicy` in `istio-system`:

- `action: CUSTOM`, `provider.name: oauth2-proxy`, `selector.matchLabels: {istio: ingressgateway}` (matches the live gateway pods `app=istio-ingressgateway,istio=ingressgateway`; any other selector selects nothing).
- `hosts: [<ezua.virtualService.endpoint>]` and **path-scoped** `paths: [/if/admin, /if/admin/*, /if/flow/initial-setup, /if/flow/initial-setup/*]`.
- **Why not a host-wide gate:** authentik is the IdP. Gating the whole host would break OIDC (`/application/o/*`), SAML (`/application/saml/*`), SCIM, outpost, the REST API (`/api/v3/*`) and user login/MFA/consent flows (`/if/flow/*`) for every app and API client that relies on it. This narrow rule only puts the admin console and the one-time initial-setup flow behind the platform SSO gate; those are exactly the browser surfaces that must not be reachable unauthenticated.
- **Bootstrap caveat:** if your gateway's oauth2-proxy itself uses this authentik instance as its OIDC provider, the very first admin setup would be circular. For that case set `ezua.authorizationPolicy.enabled=false` for the initial bootstrap, create the admin, then re-enable the gate. With the standard PCAI setup (oauth2-proxy backed by Keycloak) the gate can stay enabled throughout.
- Set `ezua.authorizationPolicy.enabled=false` to disable the gate; the chart fails closed if `providerName` is not `oauth2-proxy`.
- Residual: the admin REST API (`/api/v3/*`) is intentionally not gated (token-authenticated; also used by API clients and the admin UI). The admin UI still requires an authentik admin session after passing the platform SSO gate. Regular `/if/user/*` self-service pages are also left ungated to avoid interfering with IdP user flows.

## Initialize admin account
After the installation is complete, access authentik at `https://authentik.[PCAI Domain name]/if/flow/initial-setup/`. Here, you can set a password for the default akadmin user. You should automatically be redirected to this page using the 2026.8.3 release. When the admin-only gate is enabled, platform SSO (oauth2-proxy) is checked first.

## For Separate Postgresql Instance
The PostgreSQL database is created by default during installation. To use separate PostgreSQL Instance, User must deploy postgresql separately and create User/Database for Authentik at first.
- Configure Authentik for separate Postgresql Instance
```yaml
authentik:
...
  postgresql:
    # -- set the postgresql hostname to talk to
    # if unset and .Values.postgresql.enabled == true, will generate the default
    # @default -- `{{ .Release.Name }}-postgresql`
    host: "postgresql.postgresql.svc.cluster.local"
    # -- postgresql Database name
    # @default -- `authentik`
    name: "authentik"
    # -- postgresql Username
    # @default -- `authentik`
    user: "postgres"
    # -- postgresql password (required for external DB; there is no default)
    password: "<set-strong-password>"
    # -- postgresql port
    port: 5432
```
- Disable Postgresql deployment in Values.yaml
```yaml
# General configuration shared across resources
global:
...
postgresql:
  # -- enable the Bitnami PostgreSQL chart. Refer to https://github.com/bitnami/charts/blob/main/bitnami/postgresql/ for possible values.
  enabled: false
```

## Other PCAI residuals
- The old `authentik-2026.2.1.tgz` tarball remains in `authentik/` as a previous release; only the current `authentik-2026.8.3.tgz` was rebuilt from the hardened `2026.8.3/` tree.
- `README.md` / `README.md.gotmpl` still carry the upstream "Example values to get started" with `ThisIsNotASecurePassword`; they are documentation examples only. A PCAI note was added above them.
- `global.image.digest` / auth key rotation for existing deployed releases (old weak defaults) is an operator task; the chart cannot rotate the live PostgreSQL user automatically.

## Notes
To Download the original Chart
```bash
helm repo add authentik https://charts.goauthentik.io
helm repo update
helm pull authentik/authentik
```
