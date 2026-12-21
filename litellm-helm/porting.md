# Porting LiteLLM to HPE Private Cloud AI (PCAI)

## 1. Summary

| Item | Value |
|---|---|
| Upstream chart | BerriAI `litellm` chart `1.0.0` (`litellm/deploy/helm/litellm` at tag `v1.114.2`), replacing the retired `litellm-helm` chart |
| Chart | `litellm` version `1.0.0`, appVersion `v1.114.2` |
| Image | `ghcr.io/berriai/litellm:v1.114.2` (single image for proxy/gateway/backend/ui/migrations; old `litellm-database` tag is gone) |
| Package | [`litellm-1.0.0-v1.114.2.tgz`](litellm-1.0.0-v1.114.2.tgz), archive root `litellm-1.0.0-v1.114.2/`; source directory [`litellm-1.0.0-v1.114.2/`](litellm-1.0.0-v1.114.2/) |
| Supersedes | `litellm-helm-main-0.4.12-main-v1.83.14-stable` (+ unreleased 0.4.10 / v1.80.11 / v1.81.0 copies and tarballs, removed) |
| Upstream sources | `litellm-new-1.114.2/litellm/deploy/helm/litellm`; `litellm` source at tag `v1.114.2` |
| User documentation | [`README.md`](README.md) |
| Chart values reference | [`litellm-1.0.0-v1.114.2/README.md`](litellm-1.0.0-v1.114.2/README.md) |

This port moves PCAI from the old single-Deployment `litellm-helm` chart (chart 0.4.12, app
`v1.83.14-stable`, image `ghcr.io/berriai/litellm-database`) to the current upstream chart
(chart 1.0.0, app `v1.114.2`, image `ghcr.io/berriai/litellm`). The old upstream chart is
retired and the app release jumped from 1.83.14 to 1.114.2; the new chart is componentized
by default (gateway/backend/ui), so the PCAI port keeps the old single-Deployment shape by
defaulting `monolith.enabled: true` and re-adds the old PCAI integration and bundled
datastores.

**Upstream chart appVersion lag.** The upstream chart source at tag `v1.114.2` still
declares `appVersion: "1.104.0"` (its image tag defaults to that value). The PCAI port
sets `appVersion: v1.114.2` and `image.tag: v1.114.2` so the chart and the released
application image agree; no other upstream default was changed for this.

**Why v1.114.2 (minimum-version rationale).** `v1.83.14-stable` predates the fixes for:

| Advisory | Issue | Fixed | `v1.83.14` affected? |
|---|---|---|---|
| CVE-2026-49468 (GHSA-4xpc-pv4p-pm3w) | Host-header route confusion in `get_request_route()`; unauthenticated access to protected management routes (CVSS 9.8) | 1.84.0 | Yes |
| CVE-2026-59822 (GHSA-7488-6r32-c95q) | MCP Streamable HTTP auth bypass (fabricated Bearer token reaches MCP tools); on **CISA KEV** | 1.84.0 | Yes |
| CVE-2026-136535 (GHSA-r292-cv88-8fr7) | MCP stdio configuration command injection → RCE (authenticated, CVSS 7.2) | fixed in the later 1.1xx line | presumed yes |
| 5 GHSAs of 2026-12-18 (GHSA-6g5v-v6mm-qqfv, GHSA-w3rf-r5cc-8jcg, GHSA-pr9m-xfj5-j534, GHSA-9wxp-g93x-vmcv, GHSA-p8hg-wgxh-3m7x) | virtual-key → provider-key access, unauth path, SSRF, RCE | 1.108.33 / 1.112.9 / 1.113.7 / 1.114.1 | yes (predates all) |

Other 2026 advisories whose ranges include 1.83.14 (spend-log key exposure, plaintext password
via `/user/bulk_update`, unauth `/public/mcp_hub` enumeration, client `api_base` deployment
poisoning, `/spend/tags` disclosure, raw request headers in spend logs) are also covered by
1.114.2. 1.114.2 is the current patch on the 1.114 line (1.114.2 adds
`scim_settings.attribute_mapping.userName` and **no database migrations** over 1.114.1).

## 2. What changed from the old PCAI chart

| Area | Old PCAI chart (0.4.12 / v1.83.14) | New port (1.0.0 / v1.114.2) |
|---|---|---|
| Chart / package | `litellm-helm` 0.4.12, dir `litellm-helm-main-0.4.12-main-v1.83.14-stable` | `litellm` 1.0.0, dir/package `litellm-1.0.0-v1.114.2` |
| Layout | one Deployment | monolith Deployment + Service by default (upstream componentized supports gateway/backend/ui and is routed by the VirtualService too) |
| Image | `ghcr.io/berriai/litellm-database:main-v1.83.14-stable` | `ghcr.io/berriai/litellm:v1.114.2` |
| Config | `proxy_config` top-level | `gateway.config.proxy_config` |
| Env | `envVars` map + `extraEnvVars` | `gateway.extraEnv` list (supports valueFrom) + `gateway.envSecrets` / `envConfigMaps` |
| Master key | `masterkey: sk-master-admin-key` default, or `masterkeySecretName` | `masterKey.generate: true` (default, `litellm-masterkey`) or `masterKey.secretName`/`secretKey` |
| Salt key | committed `LITELLM_SALT_KEY` in `envVars` | generated `litellm-salt-key` Secret, injected as `LITELLM_SALT_KEY` |
| Admin UI login | `UI_USERNAME: admin`, `UI_PASSWORD: password` in `envVars` | removed; `admin` + master key by default (1.114.2 falls back to the master key when `UI_PASSWORD` is unset) |
| Bundled PostgreSQL | bitnami `postgresql` 18.7.8, password `NoTaGrEaTpAsSwOrD` in values | bitnami `postgresql` 18.7.8 vendored, credentials generated into `litellm-dbcredentials` (lookup + randAlphaNum, keep) |
| Bundled Redis | bitnami `redis` 27.0.12, `redis.enabled: false` | same subchart vendored, `redis.enabled: false` default; proxy `REDIS_*` env wired to it when enabled |
| Database wiring | `db.*` + `DATABASE_*` env built in the old template | upstream `database.writer.*`; PCAI helpers override host/dbname/passwordSecret when `db.deployStandalone: true` |
| VirtualService | redirect `/` → `/ui/`, catch-all to the single Service | same for monolith; componentized routes mirror upstream ingress rules |
| SSO gate | none | optional `ezua.authorizationPolicy` (default **off**, full-host, no `notPaths`, selector `istio: ingressgateway`) |
| Vendor labels | Kyverno policy labels Pod/Deployment/Service | same, with migration Job pods excluded from Pods; `ezua.vendorLabels.{enabled,includePods}` switches |
| Cert-copy | `ezua.selfSignedCert` Kyverno policy | preserved unchanged |
| CA trust | `ezaf-root-ca` volume + `REQUESTS_CA_BUNDLE`/`SSL_CERT_FILE`/`AIOHTTP_CLIENT_SESSION_SSL` | same on proxy;`ezaf-root-ca` volume + CA env also on migration Job; backend too in componentized mode |
| Migration Job | `migrationJob.enabled: false` default (single-pod self-migration), old env control | `migrationJob.enabled: true` default; bundled DB → `post-install,post-upgrade` hook, external DB → `pre-install,pre-upgrade`; disabling the Job restores proxy self-migration |
| Header mapping | `use_x_forwarded_for: true` + `user_header_mappings` trusting `X-OpenWebUI-User-Email` | removed from defaults (spoofable header trust) |
| Langfuse | callbacks enabled with placeholder keys `lf_pk_1234567890`/`lf_sk_1234567890` | callbacks commented out; no placeholder keys; README explains wiring real keys from a Secret |
| HPA / replicas | `replicaCount: 1`, `autoscaling.enabled: false` | `gateway.replicaCount: 1`, `gateway.hpa.enabled: false` |
| Probe/resource defaults | no startupProbe, `resources: {}`, grace 90s | startupProbe 30×10s, requests 500m/1Gi limits 2/4Gi, grace 90s |

## 3. Files added or changed

Chart directory [`litellm-1.0.0-v1.114.2/`](litellm-1.0.0-v1.114.2/):

**Added**

*   `templates/virtualservice.yaml` — redirect `/`→`/ui/`; monolith catch-all to `litellm:4000`;
    componentized path routing (UI/gateway/backend, plus `/lens-ingest` when Lens is enabled).
*   `templates/ezua/_helpers.tpl` — routing tables used by the componentized VirtualService
    (kept in sync with `templates/ingress.yaml` / `litellm/runtime/gateway/routes/allowlist.py`).
*   `templates/authorizationPolicy.yaml` — optional full-host oauth2-proxy `AuthorizationPolicy`.
*   `templates/kyverno.yaml` — hpe-ezua vendor labels policy (migration pods excluded from Pods).
*   `templates/cert-copy.yaml` — ingress cert clone/sync policy when `ezua.selfSignedCert`.
*   `templates/_hpe-ezua.tpl` — kept from the old port (label helper).
*   `templates/secret-saltkey.yaml` — generated `litellm-salt-key` (`LITELLM_SALT_KEY`).
*   `templates/secret-dbcredentials.yaml` — generated `litellm-dbcredentials` for the bundled DB.
*   `charts/postgresql-18.7.8.tgz`, `charts/redis-27.0.12.tgz` — vendored Bitnami subcharts
    (same versions the old chart used; no network needed to install).

**Changed (upstream files touched)**

*   `Chart.yaml` — name `litellm`, version `1.0.0`, appVersion `v1.114.2`, Bitnami dependencies
    with `condition: db.deployStandalone` / `condition: redis.enabled`.
*   `values.yaml` — PCAI `ezua`, `db`, `postgresql`, `redis` (bundled + proxy), `saltKey`, hardened
    `masterKey`, `gateway.config.proxy_config`, CA mount/env, gateway defaults, migrationJob CA/env.
*   `values.schema.json` — allows the `postgresql` object, `redis.enabled`, and PCAI blocks; keeps
    upstream's strict `image`/`monolith`/`gateway.image` checks.
*   `templates/_helpers.tpl` — `litellm.saltKeyEnv`, `litellm.dbcredentials.secretName`,
    `litellm.postgresql.fullname`, `litellm.redis.{fullname,serviceName,port}`; `serverEnv` normalizes
    `database.writer` and `redis` when bundled datastores are on; `DISABLE_SCHEMA_UPDATE` is emitted
    only when `migrationJob.enabled` is true.
*   `templates/_workload.tpl`, `templates/backend/deployment.yaml` — inject `LITELLM_SALT_KEY` from
    the salt Secret next to the master-key env.
*   `templates/migrations-job.yaml` — `migrationJob.hooks.helm.events` value; defaults to
    `post-install,post-upgrade` with bundled PostgreSQL and `pre-install,pre-upgrade` with an external DB.
*   `templates/NOTES.txt` — PCAI names, endpoints, how to read credentials, gate/migration notes.
*   `ci/test-values.yaml`, `tests/values/required.yaml` — updated for the PCAI defaults
    (`db.deployStandalone: false` for the external-DB smoke tests).
*   `README.md` (chart) — PCAI port section, PCAI migration table, testing note.
*   `../README.md` — user-facing PCAI documentation (access, credentials, models, Langfuse, users, CA,
    migration, known issue).
*   `../porting.md` — this document.

**Removed**

*   `litellm-helm-main-0.4.10-main-v1.80.11-stable.1/` and its `.tgz`
*   `litellm-helm-main-0.4.10-main-v1.81.0-stable/` and its `.tgz`
*   `litellm-helm-main-0.4.12-main-v1.83.14-stable/` and its `.tgz`

`litellm_logo.jpg` is kept.

## 4. Key decisions

### 4.1 Chart name and resource naming

*   **Chart name kept as upstream `litellm`** (not `litellm-helm`). The old name existed only because
    the retired chart shared an OCI repository with the `litellm` image; the new chart, package and
    directory are all `litellm`-named (`litellm-1.0.0-v1.114.2`). This also makes the Kyverno
    `hpe-ezua/app` label `litellm`.
*   **`fullnameOverride: litellm` default.** The new upstream fullname helper always appends the chart
    name (`<release>-litellm`), so a release named `litellm` would produce `litellm-litellm`. PCAI sets
    a stable fullname, like `langflow-service` in the Langflow port, so resource names do not depend on
    the import release name: Deployment/Service `litellm`, Job `litellm-migrations`, ConfigMap
    `litellm-config`, Secrets `litellm-masterkey` / `litellm-salt-key` / `litellm-dbcredentials`.
*   Bundled datastores use fixed names: `postgresql.fullnameOverride: litellm-postgresql` and
    `redis.fullnameOverride: litellm-redis`, and the generated DB Secret is fixed at
    `litellm-dbcredentials` because the subchart must be told the Secret name in `values.yaml`
    (subchart values cannot be computed from the parent fullname). Bundled datastores therefore assume
    one LiteLLM release per namespace; use an external DB for multiple releases.

### 4.2 Monolith default and componentized support

`monolith.enabled: true` is the PCAI default: one Deployment/Service named `litellm` on port 4000
serving the proxy, management API and Admin UI at `/ui`, matching the old chart and the single-host
VirtualService. The upstream componentized layout is still supported (`monolith.enabled: false`) and the
VirtualService routes it correctly by mirroring `templates/ingress.yaml`:

*   `/` exact → 302 `/ui/`
*   UI: `/favicon.ico` (exact), `/litellm-asset-prefix`, `/_next`, `/ui` prefixes and root-level
    `*.txt` RSC payloads (Istio regex `^/[^/]*\.txt$`) → `litellm-ui:3000`
*   Gateway: exact `/test`, `/debug/memory/summary`, `/eu_jev/v1/systemone`, and the 102 data-plane
    prefixes from the upstream allowlist → `litellm-gateway:4000`
*   Optional `/lens-ingest` → Lens Service when `lens.enabled`
*   Catch-all `/` → `litellm-backend:4001`

Componentized mode is a derived path: only rendering was verified (helm template), not a live
componentized deployment (see residuals).

### 4.3 Bundled PostgreSQL, credentials and migration ordering

*   Bitnami `postgresql` 18.7.8 is vendored under `charts/`. Its subchart defaults to the
    mutable `registry-1.docker.io/bitnami/postgresql:latest` tag; `values.yaml` pins the
    multi-arch manifest-list digest `sha256:ba3a722cc92ac9117df59b3253734667e805fab90b01f4df50368f7964d44567`
    (pushed 2026-12-12; amd64 `aa52ab47...`, arm64 `5b5c846d...`) through
    `postgresql.image.digest`, which renders `repo@digest` and makes deployments and CVE
    scans deterministic. Bump it deliberately and update this note and `SECURITY.md`.
    `db.deployStandalone: true` (default)
    makes `serverEnv` override `database.writer.host` with `litellm-postgresql`, `dbname` with
    `postgresql.auth.database` and `passwordSecret` with `litellm-dbcredentials` (`username` /
    `password` keys), and points the subchart at the same Secret via `postgresql.auth.existingSecret`
    (`postgres-password` / `password` keys). One generated Secret feeds both sides.
*   The generated Secret uses `lookup` + `randAlphaNum 32` with `helm.sh/resource-policy: keep`, so
    passwords survive upgrades and uninstalls. `helm template` cannot look up, so each render produces
    fresh random values (expected).
*   To use a pre-created DB credentials Secret, set `postgresql.auth.existingSecret` to its name (with
    keys `username`, `password`, `postgres-password`); the chart then stops generating
    `litellm-dbcredentials` and uses the same Secret for writer and subchart. Validation fails the render
    if `postgresql.auth.existingSecret` and the writer Secret disagree.
*   **Migration hook ordering.** Upstream runs the Job as `pre-install,pre-upgrade`. With a bundled
    PostgreSQL that cannot work: Helm runs pre-install hooks before the subchart StatefulSet/Service
    exist. PCAI therefore computes `helm.sh/hook` as `post-install,post-upgrade` when
    `db.deployStandalone` is true and `pre-install,pre-upgrade` otherwise; the operator can override with
    `migrationJob.hooks.helm.events`. On a fresh install the proxy pod may restart briefly while the
    bundled DB and post-install migration complete.
*   `migrationJob.enabled: false` is still supported: `serverEnv` then omits `DISABLE_SCHEMA_UPDATE`
    (the new proxy defaults it to false and migrates on startup), so a single replica can self-migrate
    like the old chart. Multi-replica installs should keep the Job enabled.
*   External DB: `db.deployStandalone: false`, `database.writer.host/dbname/port`,
    `database.writer.passwordSecret.name` (plus keys), optional `urlKey`/`hostKey`/`useIAMAuth`/
    `useAzureEntraAuth`/`sslMode`/`sslRootCert` are the upstream paths, unchanged.

### 4.4 Bundled Redis

Bitnami `redis` 27.0.12 is vendored and off by default (`redis.enabled: false`). A single proxy replica
works without Redis. When enabled, `serverEnv` rewrites the proxy's Redis config to
`REDIS_HOST=litellm-redis-master`, `REDIS_PORT` from the subchart, and `REDIS_PASSWORD` from the
subchart's generated Secret `litellm-redis` (key `redis-password`), or from
`redis.auth.existingSecret` when supplied. When disabled, `redis.host`/`port`/`passwordSecret`/`cluster`/
`ssl` work exactly as upstream for an external Redis. Note: Redis enabled is intended for multiple
replicas; `gateway.hpa.enabled: false` and `gateway.replicaCount: 1` are the PCAI defaults.

### 4.5 Secrets (hardening)

*   **Master key**: no committed default. `masterKey.generate: true` and `secretName: ""` create
    `litellm-masterkey` (`sk-` + 32 random alphanumerics) with `helm.sh/resource-policy: keep` and
    lookup-on-upgrade, via upstream's `templates/secret-masterkey.yaml`. Existing Secret path:
    `masterKey.generate: false` + `secretName`/`secretKey`.
*   **Salt key**: `LITELLM_SALT_KEY` is no longer in values. `templates/secret-saltkey.yaml` creates
    `litellm-salt-key` (`sk-` + 48 random alphanumerics, keep, lookup) and `litellm.saltKeyEnv` injects it
    into the proxy/monolith, backend, and collector containers (not the migration Job: pre-install hooks
    cannot see a chart-generated Secret, and migrations never read it). `saltKey.generate: false` requires
    `secretName`. README and NOTES warn that rotating the salt makes stored provider credentials
    unreadable.
*   **DB credentials**: generated as described in 4.3; no default password in values or templates.
*   **UI credentials**: `UI_USERNAME: admin` / `UI_PASSWORD: password` removed. In 1.114.2 the admin
    login is `admin` with the master key as password when `UI_PASSWORD` is unset
    (`litellm/proxy/auth/login_utils.py::get_ui_credentials`). README documents the override via
    `gateway.extraEnv` with `valueFrom`; no default password is committed.
*   **Self-registration / JIT**: LiteLLM has no public self-signup endpoint; users are created by an
    admin or via configured SSO. The chart does not configure LiteLLM's own SSO/JIT (the PCAI gate is
    oauth2-proxy in front of the host and the LiteLLM login remains the application login), so no
    auto-activated JIT users are created by default.
*   **Header trust removed**: `general_settings.user_header_mappings` and `use_x_forwarded_for` are
    not in the default `proxy_config`; the old `X-OpenWebUI-User-Email` trust was spoofable by any
    client reaching the host. README explains how to re-add it only behind a trusted overwriting proxy.
*   **Langfuse placeholders removed**: callbacks are commented out by default; no `lf_pk_`/`lf_sk_`
    defaults. Prompt bodies are only exported if the operator enables callbacks (and
    `turn_off_message_logging: false` is documented).

### 4.6 SSO gate and VirtualService

*   The old chart had no `AuthorizationPolicy`. The new port ships an **optional** gate,
    `ezua.authorizationPolicy.enabled` **default `false`**, so default behaviour matches the old chart's
    functional contract while making the platform gate a one-line opt-in.
*   When enabled, the `CUSTOM` policy uses `provider: oauth2-proxy` and selector
    `matchLabels: {istio: ingressgateway}`; it matches the **whole host** `ezua.virtualService.endpoint`
    with **no `notPaths` carve-out**. It lives in `istio-system` and its name includes release, chart
    and release namespace to avoid ownership collisions.
*   The gate is whole-host by design. External API clients calling `/v1/*` then need an oauth2-proxy
    token; in-cluster applications (Open WebUI, Langfuse, Langflow) should call
    `http://litellm.<namespace>.svc.cluster.local:4000`, which bypasses the Istio gateway. A separate
    un-gated API hostname (second VirtualService host + policy exempt) was considered and left out to
    avoid claiming Istio CUSTOM-policy behaviour that could not be tested on a live cluster; see
    residuals.
*   VirtualService redirects `/` to `/ui/` like the old chart. In monolith mode it routes everything
    else to the monolith Service on port 4000. In componentized mode it mirrors the upstream ingress
    path rules (section 4.2). A root-level `*.txt` regex rule was added to the componentized route so
    the Next.js App Router RSC payloads reach the UI Service on Istio (upstream's ALB Ingress uses
    `/*.txt`).

### 4.7 Vendor labels and the migration Job stuck issue

*   The Kyverno policy keeps the old behaviour: `add-vendor-app-labels-<release>-<chart>`, Helm
    `pre-install` hook, labels Deployments, Services and Pods in `.Release.Namespace` with
    `hpe-ezua/type: vendor-service` and `hpe-ezua/app: litellm`. `ezua.vendorLabels.enabled` and
    `ezua.vendorLabels.includePods` are switches (both default `true`, matching the old chart).
*   **Migration Job pods are excluded from the Pod rule** (`exclude.any[].resources.selector.matchLabels:
    {app.kubernetes.io/component: migrations}`). The old README documented migration Jobs getting stuck
    because the platform policy `assign-custom-scheduler-for-ezua-user-vendor-pods` rewrites the immutable
    `spec.schedulerName` during Job cleanup on vendor-labelled pods. Leaving the transient Job pod
    unlabelled removes that trigger on clusters where the platform policy selects vendor-labelled pods.
    The recovery script in README is updated to the new Job name `litellm-migrations`.

### 4.8 CA trust and self-signed certificates

*   `ezaf-root-ca` ConfigMap (key `ezaf-root-ca.crt`) mounted at `/etc/ssl/certs/ca-certificates.crt`
    on the proxy (and backend in componentized mode) with `REQUESTS_CA_BUNDLE`, `SSL_CERT_FILE` and
    `AIOHTTP_CLIENT_SESSION_SSL`; also mounted on the migration Job with `REQUESTS_CA_BUNDLE` /
    `SSL_CERT_FILE` (needed if an external DB uses TLS signed by the platform CA). As in the old chart
    the mount is not optional, so `ezaf-root-ca` must exist in the namespace (README's one-time trust
    bundle step).
*   `ezua.selfSignedCert` keeps the old `clone-and-sync-ingress-cert-to-<ns>-namespace` Kyverno policy
    unchanged.

## 5. Migration / breaking changes

See [`README.md#migrating-from-the-old-pcai-chart`](README.md#migrating-from-the-old-pcai-chart-0412--v18314-stable) for
the user-facing steps and values mapping. The breaking points:

1.  **Values structure**: `proxy_config` → `gateway.config.proxy_config`; `envVars`/`extraEnvVars` →
    `gateway.extraEnv`; `replicaCount`/`autoscaling` → `gateway.*`; `db.*` → `database.writer.*` (with
    `db.deployStandalone` still selecting the bundled DB); `masterkey*` → `masterKey.*`.
2.  **Resource names**: old `<release>-*` names become fixed `litellm-*` names (Deployment/Service,
    Job, ConfigMap, Secrets, bundled PostgreSQL `litellm-postgresql`, Redis `litellm-redis`). An
    in-place Helm upgrade of the old release does **not** preserve the bundled PostgreSQL data or old
    Secrets; reuse the old DB as an external DB and copy the master/salt keys (README), or install fresh.
3.  **Secrets**: old master key is distrusted/rotated; new master key generated unless reused. Old
    committed salt must be reused via `saltKey.secretName` if existing encrypted credentials are kept
    in a reused DB, then rotated and credentials re-entered.
4.  **Removed defaults**: UI admin/password, placeholder Langfuse keys, header mapping, committed
    master key/salt/Postgres password.
5.  **Migration Job**: enabled by default and post-install/post-upgrade with the bundled DB; self-migration
    is opt-in (`migrationJob.enabled: false`, single replica).
6.  **New defaults**: monolith on, HPA off, gateway resources/probes/grace changed, CA mount on migration
    Job, optional SSO gate, vendor-label Pod exclusion.

## 6. Packaging

*   Tarball: `litellm-helm/litellm-1.0.0-v1.114.2.tgz`, produced as a plain `tar czf` of the directory
    `litellm-1.0.0-v1.114.2` from `litellm-helm/`, so the archive root is the directory name (matching
    the old PCAI tarball layout: `litellm-helm-main-0.4.12-main-v1.83.14-stable/`). It includes
    `.helmignore`, `README.md`, `ci/`, `tests/`, `charts/*.tgz`, `values.yaml`, `values.schema.json`,
    `templates/`. `helm package` itself is verified to succeed but produces `litellm-1.0.0.tgz` with
    root `litellm/`, which is not the PCAI convention.
*   `Chart.lock` is omitted on purpose: Helm validates the lock digest against the dependency ranges, and
    the Bitnami subchart tarballs are already vendored under `charts/`; regenerating a lock requires
    network access to `oci://registry-1.docker.io/bitnamicharts`. `helm lint`, `helm template`,
    `helm package` and `helm install` work without it.
*   Upstream `tests/` are kept in the source directory for reference, but they are helm-unittest suites
    written against upstream defaults (componentized, no bundled DB) and are not adapted to the PCAI
    defaults; `helm-unittest` is not installed in the porting environment. Verification here is
    `helm lint` + `helm template` across variants (section 7). `tests/` and `ci/` are excluded from
    `helm package` by upstream's `.helmignore`; the PCAI tar includes them as the old tarballs did.

## 7. Verification

Environment: Helm `v4.3.0` (`/usr/bin/helm`). Commands run from
`pcai-solutions/frameworks/litellm-helm`; full log at
`/home/andrew/Code/HPE/.scratch/frameworks-wave/tmp/verify-litellm.txt`.

| Check | Command | Result |
|---|---|---|
| Lint default | `helm lint litellm-1.0.0-v1.114.2 --set ezua.virtualService.endpoint=litellm.example.test` | 0 failed (only "icon is recommended") |
| Render default (bundled DB, monolith) | `helm template litellm litellm-1.0.0-v1.114.2 --set ezua.virtualService.endpoint=litellm.example.test` | exit 0; 16 docs: Deployment `litellm`, Service `litellm`, Job `litellm-migrations`, ConfigMap `litellm-config`, Secrets `litellm-masterkey`/`litellm-salt-key`/`litellm-dbcredentials`, VS `litellm-virtual-service`, ClusterPolicy, PostgreSQL StatefulSet/Service/PodDisruptionBudget/NetworkPolicy/ServiceAccount, test Pod |
| Secret grep (default render) | grep for `sk-master-admin-key`, `NoTaGrEaTpAsSwOrD`, `3WbPlo`, `UI_PASSWORD`, `UI_USERNAME`, `lf_pk_`, `lf_sk_`, `user_header_mappings`, `use_x_forwarded_for`, `notPaths`, `password: password`, `sk-master` | **0 matches each** |
| Generated secrets | decode default render | `master-key` = `sk-` + 32 alnum (len 35); `salt-key` = `sk-` + 48 alnum (len 51); DB `password`/`postgres-password` = 32 alnum; all three Secrets carry `helm.sh/resource-policy: keep`; two renders produce different values |
| Monolith env | inspect Deployment | `LITELLM_MASTER_KEY`/`PROXY_MASTER_KEY` ← `litellm-masterkey/master-key`; `LITELLM_SALT_KEY` ← `litellm-salt-key/salt-key`; `DATABASE_HOST=litellm-postgresql`, `DATABASE_NAME=litellm`, user/password ← `litellm-dbcredentials`; `DISABLE_SCHEMA_UPDATE=true`; CA mount + `REQUESTS_CA_BUNDLE`/`SSL_CERT_FILE`/`AIOHTTP_CLIENT_SESSION_SSL`; image `ghcr.io/berriai/litellm:v1.114.2`; args `proxy --port 4000 --config /app/config/config.yaml` |
| Migration Job | inspect rendered Job | name `litellm-migrations`, hook `post-install,post-upgrade` (bundled DB), `DISABLE_SCHEMA_UPDATE=true`, DB env from bundled wiring, CA mount + CA env, pod label `app.kubernetes.io/component: migrations` (excluded by Kyverno) |
| External DB + existing secrets | `--set db.deployStandalone=false --set database.writer.host=db.example.com --set database.writer.dbname=litellm --set database.writer.passwordSecret.name=my-db --set masterKey.secretName=my-master --set masterKey.generate=false --set saltKey.secretName=my-salt --set saltKey.generate=false` | exit 0; no PostgreSQL/Redis resources, no generated Secrets; env refs `my-db`/`my-master`/`my-salt`; Job hook `pre-install,pre-upgrade` |
| Componentized | `--set monolith.enabled=false` | exit 0; 3 Deployments/Services (gateway/backend/ui), ConfigMap `litellm-gateway-config`, gateway HPA absent (PCAI default), backend HPA present; VS has 5 rules: redirect; 5 UI matches → `litellm-ui:3000`; 3 gateway exact + 102 gateway prefixes → `litellm-gateway:4000`; catch-all → `litellm-backend:4001` |
| Bundled Redis + gate + cert-copy | `--set redis.enabled=true --set ezua.authorizationPolicy.enabled=true --set ezua.selfSignedCert=true` | exit 0; Redis StatefulSet/`litellm-redis-master` Service/Secret `litellm-redis`; proxy `REDIS_HOST=litellm-redis-master`, `REDIS_PORT=6379`, `REDIS_PASSWORD` ← `litellm-redis/redis-password`; AuthorizationPolicy `litellm-litellm-auth-policy-default` in `istio-system` with `selectors.matchLabels.istio: ingressgateway` and hosts `[litellm.example.test]` only; cert-copy ClusterPolicy present |
| Migration Job disabled | `--set migrationJob.enabled=false` | exit 0; 0 Jobs; 0 `DISABLE_SCHEMA_UPDATE` env entries (proxy self-migrates) |
| Validation failures | `--set masterKey.generate=false`; `--set saltKey.generate=false`; `--set db.deployStandalone=false` | exit 1 with clear messages naming the missing Secret / writer host |
| Existing DB Secret | `--set postgresql.auth.existingSecret=my-db-cred` | exit 0; no generated DB Secret; writer and PostgreSQL both reference `my-db-cred` |
| Ingress render unaffected | `--set ingress.enabled=true --set ingress.host=...` in both modes | exit 0; 1 Ingress in each mode |
| Helm package | `helm package litellm-1.0.0-v1.114.2 -d <tmp>` | succeeds (`litellm-1.0.0.tgz`, root `litellm/`); PCAI tarball uses directory-root style instead |
| Tarball | `tar tzf litellm-1.0.0-v1.114.2.tgz` | archive root `litellm-1.0.0-v1.114.2/`; includes `charts/*.tgz`; source dir and tarball contents match |

`helm template` does not run `lookup`, so every render shows fresh random Secret values by design;
upgrade persistence (`lookup` of existing data) is code-identical to upstream's master-key Secret and
the Bitnami `common.secrets.lookup` helpers.

## 8. Residuals and open questions

1.  **No live-cluster verification.** The port was verified with `helm lint` and `helm template` only
    (no cluster deploy, no `helm install` on PCAI). Specifically untested live: the
    post-install migration Job against the bundled PostgreSQL (timing/backoff), the Istio
    componentized routing and the `*.txt` regex match, and whether the platform's
    `assign-custom-scheduler-for-ezua-user-vendor-pods` policy actually matches only vendor-labelled
    pods (if it matches all pods in the namespace, the migration-Job stuck issue can still occur; the
    recovery script remains documented).
2.  **Bundled Bitnami images ship `tag: latest`** in the vendored subcharts and Bitnami no
    longer publishes per-version tags for these repos. PostgreSQL is now pinned by the multi-arch
    digest `sha256:ba3a722c...` via `postgresql.image.digest` (see value comments); Redis is disabled
    by default (`redis.enabled: false`) and would still resolve `bitnami/redis:latest` when enabled
    -- pin `redis.image.digest` before turning it on. Operators on air-gapped/mirrored clusters
    should set `postgresql.image.*` / `redis.image.*` (registry/tag/digest) as needed.
3.  **SSO gate default off.** The old chart had no gate; enabling it by default would break external
    API-key clients and changes the security contract, so it is opt-in. The residual risk is that a
    default install exposes `/ui` and `/v1` on the VirtualService host protected only by the LiteLLM
    login/virtual keys (no longer by the committed defaults). Recommended: enable
    `ezua.authorizationPolicy.enabled` and use the in-cluster Service or oauth2-proxy tokens for API
    clients. A separate un-gated API-only hostname was not implemented.
4.  **Componentized mode** renders and routes, but the PCAI defaults (single replica, no Redis) target
    monolith. To run componentized in production, enable Redis (`redis.enabled: true`), review
    backend/ui HPA defaults, and give `ui.publicUrl`/`backend.gatewayUrl` only if using upstream
    `ingress.componentHosts`.
5.  **Upstream helm-unittest suites** are not adapted (plugin unavailable here) and target upstream
    defaults; do not treat them as a PCAI regression signal.
6.  **MCP surface**: LiteLLM's MCP endpoints are enabled by default in the app; the chart does not
    disable them (no simple config switch was found). `v1.114.2` carries the MCP auth-bypass and
    command-injection fixes; if MCP is unused, keep the service behind the SSO gate/in-cluster only
    and consider an additional caller-restricting NetworkPolicy/AuthorizationPolicy via
    `extraResources`.
7.  **In-place upgrade from the old release** is not data-preserving for the bundled DB/Secrets (see
    section 5); the migration path assumes reinstall or external DB reuse. If PCAI imports the new
    package as a replacement release in the same namespace, old resources with different names
    (`<release>-*`, old PostgreSQL StatefulSet) may need cleanup; the old chart's PostgreSQL PVC and
    `<release>-masterkey` Secret should be kept until the operator confirms data/key migration.
8.  **Chart name `litellm` with `fullnameOverride: litellm`** means a single release per namespace
    unless the operator changes names and the fixed bundled-datastore names; documented in README.
9.  **CVE-2026-136535**: the public advisory did not list a fixed version at the time of the sweep
    (it names LiteLLM 1.88.0 as affected); 1.114.2 is the latest release and is treated as carrying the
    fix per the security sweep. Re-verify the vendor advisory before certifying the deployment.
10. **Redis subchart key reuse**: `redis.enabled`, `redis.auth`, `redis.architecture` are read by the
    Bitnami subchart while `redis.host`/`port`/`passwordSecret`/`cluster`/`ssl*` are read by the proxy
    env helper; the two sets are disjoint and rendering with Redis on/off was verified, but a live
    Redis enablement has not been tested.
