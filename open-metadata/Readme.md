# Open Metadata

**Important: When importing OpenMetadata using openmetadata-1.12.13.tgz chart, use "openmetadata-dependencies" as release name!**

Helm charts for importing Open Metadata to PCAI:
- **openmetadata-1.12.13.tgz** has been packaged using files from the provided **openmetadata-1.12.13-merged** folder. This helm chart has been built from the official Open Metadata 1.12.13 release from the [**Open Metadata Helm Charts repository**](https://github.com/open-metadata/openmetadata-helm-charts), with the following changes:
  - The official repository provides two helm charts: one for Open Metadata's dependencies, and another one for Open Metadata itself. For convenience, we merged both helm charts into one (merging templates, values and subcharts).
  - The official installation requires manually creating secrets before installing the charts. Our chart includes the secrets' creation (change templates/ezua-specific/secrets.yaml if needed), so no manual kubectl is needed for application import.
  - Some subcharts were using bitnami as image repository, they have been updated to use bitnamilegacy.
  - As usual when porting an application to PCAI, a virtual service has been created to expose Open Metadata web UI, which becomes accessible by clicking on the "Open" button in the Tools & Frameworks page. For reference, we also expose the airflow backend service accessible at the URL appending "-airflow" to "open-metadata" from the Web UI URL. 
  - The following additional values have been added to the airflow section of the values.yaml file to overcome some installation issues:
```
  createUserJob:
    useHelmHooks: false
    applyCustomEnv: false
    
  migrateDatabaseJob:
    useHelmHooks: false
    applyCustomEnv: false
```
- **openmetadata-1.2.4.tgz** corresponds to the former Open Metadata helm chart found in this folder (previously labelled as "1.2.702"), before the addition of the newest 1.12.13 version. It has been changed to no longer refer to bitnami, but to use bitnamilegacy images. It is provided for reference only, use the latest version if possible.

# Known issues

* The official Open Metadata helm chart values assume that the dependencies helm chart has been deployed using openmetadata-dependencies as release name. This has not been changed when merging both, so when importing this merged helm chart, **use "openmetadata-dependencies" as release name**. The import will fail without it.
* **Some features of Open Metadata may not work as expected** with this installation. This includes, but may not be limited to executing ingestion pipelines from the UI. Further troubleshooting is required to get a fully working Open Metadata experience on PCAI.

---

# Security hardening (2026-12-21)

## What was removed

The previous chart shipped working credentials in tracked files:

- a hardcoded weak MySQL root password in `mysql.auth.rootPassword` (`values.yaml`)
- `openmetadata_user` / `airflow_user` passwords hardcoded in `mysql.initdbScripts` (SQL ConfigMap)
- hardcoded Secrets `mysql-secrets`, `airflow-secrets`, `airflow-mysql-secrets` in `templates/ezua-specific/secrets.yaml`
- Airflow admin login `admin` with a hardcoded weak password and an example personal email (`airflow.webserver.defaultUser`)
- the Airflow metadata connection password in plaintext values (`airflow.data.metadataConnection.pass`)
- a hardcoded Airflow `webserverSecretKey`
- a committed OpenMetadata Fernet key in `openmetadata.config.fernetkey.value`

(Exact former values are in git history and must be treated as compromised; they were removed from `values.yaml`, templates and the rebuilt tarball.)

## How credentials work now

All service credentials are generated (or reused/preserved) in one chart-managed Secret, `openmetadata-credentials`:

| Key | Used for |
|---|---|
| `mysql-root-password` | MySQL root password (Bitnami `auth.existingSecret`) |
| `mysql-password` | `openmetadata_user` password (OM DB + Bitnami custom user) |
| `airflow-mysql-password` | `airflow_user` password (created by the initdb script; Airflow metadata connection) |
| `airflow-admin-password` | Airflow admin user and OM -> Airflow API basic auth |
| `connection` | Airflow metadata SQLAlchemy URI (`mysql://airflow_user:...@mysql:3306/airflow_db`) |
| `api-secret-key` | Airflow 3 API secret key |
| `jwt-secret` | Airflow 3 JWT secret |
| `webserver-secret-key` | Airflow <3 webserver secret (provisioned) |
| `fernet-key` | Airflow Fernet key |
| `openmetadata-fernet-key` | OpenMetadata `FERNET_KEY` |

- **Default (`credentials.create: true`):** the chart renders the Secret with strong random values (`randAlphaNum`). Each value is resolved as: explicit legacy value from values (if you still set one) -> value already present in `openmetadata-credentials` -> legacy pre-hardening Secret/key -> random. Helm `lookup` makes the values stable across upgrades and makes the first upgrade adopt the old credentials: `mysql` (root), `mysql-secrets` (`openmetadata_user`), `airflow-mysql-secrets` (`airflow_user`), `airflow-secrets` (Airflow admin), `openmetadata-fernetkey-secret` (OM Fernet), `<release>-fernet-key`, `<release>-api-secret-key`, `<release>-jwt-secret`. Nothing is rotated silently and existing DB users / encrypted data keep working.
- **Retrieve generated credentials:**

  ```bash
  NS=<namespace>
  kubectl get secret -n "$NS" openmetadata-credentials -o jsonpath='{.data.mysql-root-password}' | base64 -d; echo
  kubectl get secret -n "$NS" openmetadata-credentials -o jsonpath='{.data.mysql-password}' | base64 -d; echo
  kubectl get secret -n "$NS" openmetadata-credentials -o jsonpath='{.data.airflow-admin-password}' | base64 -d; echo
  ```

- **existingSecret / pre-created Secret:** create `openmetadata-credentials` yourself with all keys in the table above (generate with `openssl rand -base64 24` / `openssl rand -hex 16`, `connection` as the SQLAlchemy URI, Fernet keys as base64 of 32 random bytes) and set `credentials.create=false`. The chart then only references it. The name is fixed because every component's `secretRef`/env points at `openmetadata-credentials`.
- **No credentials in SQL/ConfigMap:** the MySQL init script is now a shell script (`init_airflow_db.sh`) that reads the root password from the mounted Bitnami password file and the `airflow_user` password from the mounted `openmetadata-credentials` key `airflow-mysql-password` (mounted read-only at `/opt/pcai-credentials`); it creates `airflow_db` and grants it to `airflow_user`. `openmetadata_user` / `openmetadata_db` are created by Bitnami from `auth.username`/`auth.database` using the `mysql-password` key. The script runs only on first DB initialisation; existing data directories keep their existing users/passwords (which the legacy lookup preserves).
- **Airflow admin:** the create-user job no longer receives a password in values. It reads `airflow-admin-password` into `AIRFLOW_ADMIN_PASSWORD` via `secretKeyRef` and passes `$(AIRFLOW_ADMIN_PASSWORD)` (expanded by kubelet) to `airflow users create`. The default admin email was changed from the example personal address to `admin@open-metadata.org`; override `airflow.webserver.defaultUser.*` as needed.
- **Airflow / OM Fernet keys:** Airflow reads `fernet-key`, `api-secret-key`, `jwt-secret` from `openmetadata-credentials`; OM reads `openmetadata-fernet-key` via `openmetadata.config.fernetkey.secretRef/secretKey`. The template fails closed if `fernetkey.secretRef` is cleared without a non-empty `value`.
- **Upgrade caveats / rotation note:**
  - First upgrade of an existing release: the new Secret is populated from the legacy Secrets, then Helm removes the legacy Secrets. Existing MySQL/volume data stays usable. To actually rotate credentials, change the matching value in `openmetadata-credentials` (or explicit value) **and** rotate the MySQL user / Airflow user (and Fernet re-encryption for `fernet-key`/`openmetadata-fernet-key`); generated-only secrets cannot rotate a live DB user by themselves.
  - The create-user Job spec changed (password now via env/args); if `helm upgrade` refuses with an immutable-Job error, delete the old job before upgrading: `kubectl delete job -n <ns> <release>-create-user` (with the documented release name `openmetadata-dependencies`: `openmetadata-dependencies-create-user`). The migrate job is unchanged.
  - With `postgresql.enabled: false` on Airflow it is already disabled in the merged chart; do not disable `mysql.auth.usePasswordFiles` while relying on the init script.
  - An existing release that ran with the old defaults has old credentials until rotated: the legacy lookup deliberately preserves them so the upgrade does not corrupt data. Rotate them after upgrade (or pre-create `openmetadata-credentials` with new values and rotate the DB users in the same maintenance window, setting `credentials.create=false`).

## Gateway SSO gates (AuthorizationPolicy)

`templates/ezua-specific/authorizationpolicy.yaml` renders Istio AuthorizationPolicies in `istio-system` with `action: CUSTOM`, `provider: oauth2-proxy` and `selector.matchLabels: {istio: ingressgateway}` (matches the live gateway pods `app=istio-ingressgateway,istio=ingressgateway`; any other selector selects nothing).

- **Airflow host (`open-metadata-airflow.${DOMAIN_NAME}`): GATED by default** (`ezua.authorizationPolicy.airflow.enabled: true`). OpenMetadata server calls Airflow over the in-cluster Service (`http://openmetadata-dependencies-api-server:8080`), not the gateway, so pipeline deployment keeps working. If you have external Airflow API clients hitting the gateway host with token/basic auth, set `ezua.authorizationPolicy.airflow.enabled: false` or have them go through platform SSO.
- **OpenMetadata host (`open-metadata.${DOMAIN_NAME}`): NOT gated by default** (`ezua.authorizationPolicy.openmetadata.enabled: false`). Assessment: the OpenMetadata UI and its token-authenticated REST API share this host. A host-wide gate would redirect API/SDK/ingestion clients that present OpenMetadata bearer tokens to oauth2-proxy and break them; a UI-only gate would require a broad `notPaths: [/api/v1/*]` carve-out (the same bypass pattern that is a finding on other charts, and it would still leave the API ungated). Instead: keep OpenMetadata's own authentication (basic + optional OIDC), rotate the admin credentials after first login, and set `ezua.authorizationPolicy.openmetadata.enabled: true` only if every client is a browser that can complete the platform SSO login (the API then works only with the proxy session; do not add broad `notPaths`).
- The chart fails closed if `ezua.authorizationPolicy.providerName` is not `oauth2-proxy`.

## Residuals / app-level items

- **OpenMetadata's own first admin account** is bootstrapped by the application, not by a chart password value (`openmetadata.config.authorizer.initialAdmins: ["admin"]`). OpenMetadata's documented default first-login credentials are `admin@open-metadata.org` / `admin`; the chart cannot set that password through values. **Log in immediately after install and change the admin password**, and configure OIDC (`openmetadata.config.authentication.oidcConfiguration`) if desired. With the default gate posture the OM host is protected only by OM's own login (plus TLS/gateway), so this rotation is important; enable the optional host gate if you do not need token API clients.
- `openmetadata.config.authentication.enableSelfSignup: true` is left unchanged (users can self-register under basic auth once they reach the UI; with the optional gate enabled only SSO users reach it). Set it to `false` if you want admin-created users only.
- Elasticsearch/OpenSearch auth is disabled in the bundled deployment (`openmetadata.config.elasticsearch.auth.enabled: false`); search is only reachable in-cluster on the service, not published through the PCAI gateway.
- The old `openmetadata-1.2.4.tgz` remains in `open-metadata/` as reference-only (per the existing Readme); only `openmetadata-1.12.13.tgz` was rebuilt from the hardened `openmetadata-1.12.13-merged/` tree. Any deployment still on 1.2.4 is not covered by these changes.
- Upstream `openmetadata.config.authorizer.initialAdmins` still contains principal `admin` (username, not a secret); `openmetadata.config.jwtTokenConfiguration.keyId` is a public key identifier, not key material; JWT private key files are generated by the server at runtime.
