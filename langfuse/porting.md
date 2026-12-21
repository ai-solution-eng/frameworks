# Porting Langfuse to HPE Private Cloud AI (PCAI)

## 1. Summary

| Item | Value |
|---|---|
| Langfuse chart | `2.4.1-pcai.1` (upstream chart 2.4.1) |
| Langfuse app | 4.98.0 |
| Package | [`langfuse-2.4.1-pcai.1-v4.98.0.tgz`](langfuse-2.4.1-pcai.1-v4.98.0.tgz), built by [`build-pcai.sh`](langfuse-2.4.1-v4.98.0/build-pcai.sh) |
| Prerequisite | [`clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz) imported first as its own framework |
| Import record | [`README.md`](README.md) |
| Supersedes | 2.2.4-pcai.11 / app 4.75.0 (and older 1.5.x packages, removed) |

Langfuse is an LLM observability platform (traces, prompts, evaluations). The chart
bundles PostgreSQL, Valkey, and SeaweedFS, and creates ClickHouse and Keeper custom
resources. A cluster-wide ClickHouse operator is required to turn those custom resources
into running pods, Services, and PVCs.

This port moves the chart from 2.2.4 to 2.4.1 and the app from 4.75.0 to 4.98.0, re-applies
every PCAI customization, and folds the changes from branch `20261215-langfuse-update`
(commit `3a8a487`, `2.2.4-pcai.11`): `ezua.vendorLabels.includePods: false` and no
`LANGFUSE_INIT_*` bootstrap credentials in the committed values. The app upgrade also
picks up the fix for CVE-2026-134835, which affects Langfuse app versions < 4.82.0.

This porting document lives at the framework root and is **not packaged inside the chart**.

## 2. Changes from the upstream chart

### 2.1 `ezua` block in `values.yaml`

| Key | Value | Why |
|---|---|---|
| `ezua.domainName` | `${DOMAIN_NAME}` | Platform convention; PCAI substitutes it at import time |
| `ezua.virtualService.endpoint` | `${RELEASE_NAME}.${DOMAIN_NAME}` | The URL follows the name chosen at import, so route and login URL cannot drift |
| `ezua.virtualService.istioGateway` | `istio-system/ezaf-gateway` | The platform gateway |
| `ezua.authorizationPolicy.enabled` | `true` | Puts the platform SSO gate in front of the whole host |
| `ezua.authorizationPolicy.namespace` / `providerName` | `istio-system` / `oauth2-proxy` | Provider used by the platform gateway |
| `ezua.vendorLabels.enabled` | `true` | Creates the Kyverno policy that adds vendor labels |
| `ezua.vendorLabels.includePods` | `false` | Pods are left unlabelled by default; see 2.4 |
| `ezua.selfSignedCert` | `false` | Only needed when pods must trust in-cluster TLS |

### 2.2 VirtualService and `NEXTAUTH_URL`

The VirtualService routes `ezua.virtualService.endpoint` to the web Service. Two fixes
over the upstream file:

1. The destination is `{{ include "langfuse.fullname" . }}-web`, not
   `{{ .Chart.Name }}-web`. Upstream hard-coded the chart name, so a release with any
   other name pointed at a Service that did not exist.
2. `NEXTAUTH_URL` is derived from the same value via the `langfuse.nextauthUrl` helper,
   so the public route and the URL Langfuse believes it serves cannot disagree. An
   explicit `langfuse.nextauth.url` still wins. Chart 2.4.1 added
   `langfuse.gateway.publicUrl`; the PCAI helper also feeds that derivation, so enabling
   the beta AI gateway ingress keeps the same https scheme. Upstream's
   `http://localhost:3000` default is replaced by `""`; an empty value with an empty
   endpoint fails render instead of silently using localhost.

### 2.3 AuthorizationPolicy (`templates/authorizationPolicy.yaml`)

An Istio `CUSTOM` policy sends all external traffic through `oauth2-proxy`, matching the
other frameworks in this repository. The rule matches the whole host and **has no
`notPaths`/path carve-outs**, so the Langfuse API and UI are both behind the gate.
Langfuse keeps its own login behind the gate for direct and in-cluster access. The policy
lives in the shared `istio-system` namespace, so its name includes the release name and
namespace to stay unique across releases.

This gate is deliberate platform consistency, not a replacement for Langfuse
authentication. For SSO all the way into Langfuse, configure Langfuse's own OIDC
providers (`langfuse.auth.providers`); see 2.6.

### 2.4 Vendor labels (`templates/kyverno.yaml`)

The chart deploys one Kyverno `ClusterPolicy` that labels Deployments and Services with
`hpe-ezua/app: <chart name>` and `hpe-ezua/type: vendor-service`. Labelling Pods is
opt-in through `ezua.vendorLabels.includePods`, which now defaults to `false`
(folded from `3a8a487`).

**Pod-label caveat:** if the cluster's
`assign-custom-scheduler-for-ezua-user-vendor-pods` policy still mutates
`spec.schedulerName` on Pod UPDATE, a labelled Pod gets an immutable field rewritten and
every update is rejected. Job controllers then cannot remove their tracking finalizer,
so Jobs never complete. Enable `includePods` only once that platform policy is scoped to
`operations: [CREATE]`.

### 2.5 Customer-safe defaults

| Key | Upstream 2.4.1 | Here | Why |
|---|---|---|---|
| Web/worker images | `image.registry: docker.langfuse.com`, repo `langfuse/langfuse[-worker]` | `image.registry: docker.io`, repo `langfuse/langfuse[-worker]` | Reachable from customer networks; a local mirror can override `image.registry` or `global.imageRegistry` |
| ClickHouse storage | 100Gi | 50Gi | Measured around 7.8GiB after 33 days of demo traffic |
| Keeper storage | 20Gi × 3 | 5Gi × 3 | Measured around 60MiB per pod |
| Telemetry | On | Off | Most deployments have no public egress |
| Web/worker resources | `{}` | Requests 500m / 1Gi, limits 2 / 6Gi | BestEffort pods get evicted during migrations |
| Web liveness probe | 20s initial delay, threshold 3 | 300s initial delay, threshold 6 | The container migrates before serving; a short probe kills it mid-migration and leaves `Dirty database version N` |
| `waitForDependencies` | — | Off for web and worker | Init containers run before `istio-init` in injected namespaces and cannot resolve Service DNS; the liveness grace protects the first migration |
| `experimentalFeaturesEnabled` | Off | On | Enables Langfuse features needed by this deployment |
| `LANGFUSE_LLM_CONNECTION_WHITELISTED_IP_SEGMENTS` | — | `10.0.0.0/8,172.16.0.0/12,192.168.0.0/16` | Without it Langfuse rejects in-cluster model endpoints as an SSRF risk |
| `serviceAccount.automountServiceAccountToken` | Off (new in 2.4.1) | Off (inherited) | Langfuse needs no Kubernetes API token; no PCAI override |
| Worker readiness probe `/api/ready` | On (new in 2.4.1) | On (inherited) | Default is safe and useful |
| Web/worker `startupProbe` | Optional, off | Optional, off | PCAI keeps the 300s liveness grace; enable if you prefer startup probes |
| `clickhouse.cluster.externalSecret` | Optional, empty (new in 2.4.1) | Empty (inherited) | Existing installs keep the operator-owned Secret |
| `langfuse.features.signUpDisabled` | `false` | `false` | Left open to bootstrap the owner account; when true, only existing users can sign in; see 2.6 |
| `langfuse.additionalEnv` | `[]` | RFC1918 allowlist only | No committed bootstrap credentials |

Notes on the 2.4.1 image model:

- Upstream 2.4.1 separates `image.registry` from `image.repository` and adds
  `global.imageRegistry`. A repository starting with a registry host (`docker.io/...`)
  is still used as-is, so older PCAI overrides of
  `langfuse.web.image.repository: docker.io/langfuse/langfuse` keep working.
- `global.imageRegistry` is honoured by Langfuse web/worker, ClickHouse and Keeper. The
  bundled Postgres sub-chart ignores it (upstream documents this); also set
  `postgresql.image.registry` when using a mirror. The `waitForDependencies` init
  containers use the same image expressions as their target pods.
- The beta AI gateway is disabled by default; its image repository still defaults to
  `docker.langfuse.com/langfuse/ai-gateway`. When enabling it on PCAI, set
  `langfuse.gateway.image.repository: docker.io/langfuse/ai-gateway` (or a mirror) and
  review the new `langfuse.gateway.redis.*` values.

### 2.6 First login, sign-up, and auth hardening

**No bootstrap credentials are shipped.** The committed `LANGFUSE_INIT_*` block from
`2.2.4-pcai.10` was removed in `2.2.4-pcai.11` and is not present in `2.4.1-pcai.1`;
`langfuse.additionalEnv` holds only the RFC1918 allowlist.

Langfuse has no built-in admin account. Sign-up therefore stays enabled
(`langfuse.features.signUpDisabled: false`) so a fresh install can be claimed: the first
**Sign up** creates the first user, organisation, and project, and that user is the owner.

> **Security caveat — first-signup race:** the platform oauth2-proxy gate admits any
> account that can authenticate to the platform, including pending or non-admin accounts.
> On an empty database, the first person to complete **Sign up** becomes the Langfuse
> owner. Import the release when the intended admin is ready to claim it immediately.

Hardening options, both supported without chart changes:

1. **Claim, then close sign-up:** after the owner exists, set
   `langfuse.features.signUpDisabled: true` and upgrade. This sets
   `AUTH_DISABLE_SIGNUP=true`; per upstream docs, only existing users can sign in
   afterwards (all new accounts, including invited users, are blocked). Reopen the value
   temporarily or use Langfuse's user-provisioning API to add users later.
2. **Init credentials at import:** supply `LANGFUSE_INIT_USER_EMAIL`,
   `LANGFUSE_INIT_USER_PASSWORD`, `LANGFUSE_INIT_USER_NAME`, `LANGFUSE_INIT_ORG_ID`,
   `LANGFUSE_INIT_ORG_NAME`, `LANGFUSE_INIT_PROJECT_ID`, `LANGFUSE_INIT_PROJECT_NAME` at
   import time — in `langfuse.additionalEnv` (prefer `valueFrom.secretKeyRef` for the
   password) or via `langfuse.additionalEnvFrom` — **and** set
   `langfuse.features.signUpDisabled: true`. Langfuse reads `LANGFUSE_INIT_*` only while
   the database is empty; later edits do not reset existing users or projects. Remove the
   Secret reference after first boot.

**2.4.1 auth check:** chart 2.4.1 made no changes to auth values, helpers, or env names
compared with 2.2.4. `AUTH_DISABLE_SIGNUP`, `AUTH_DISABLE_USERNAME_PASSWORD`,
`AUTH_<PROVIDER>_<OPTION>` from `langfuse.auth.providers`, and `AUTH_URL`/`AUTH_SECRET`
are wired the same way. Upstream defaults remain: email/password login on, public sign-up
on, OIDC providers opt-in, `auth.disableUsernamePassword` unset. PCAI does not flip those
defaults; it keeps the platform SSO gate in front and documents the sign-up caveat above.

**Generated secrets:** the chart generates `salt`, `encryption-key`,
`nextauth-secret` (in `<release>-langfuse-app`), the ClickHouse password (in
`<release>-langfuse-clickhouse-auth`), and the Postgres/Valkey/SeaweedFS credentials
(`langfuse-postgresql-auth`, `langfuse-redis-auth`, `langfuse-s3-auth`) on first install.
They are persisted with `lookup` and annotated `helm.sh/resource-policy: keep`. Retrieve
them with `kubectl -n <ns> get secret <name> -o jsonpath='{.data.<key>}' | base64 -d` (see
`README.md`). GitOps renderers that cannot use `lookup` must pin the values, otherwise
every sync rotates them (a rotated `salt` breaks API keys; a rotated `encryption-key`
makes encrypted data unreadable).

### 2.7 ClickHouse operator is a prerequisite, not bundled

The Langfuse chart creates `ClickHouseCluster` and `KeeperCluster` custom resources. It
does **not** bundle the operator or its CRDs. Install
[`clickhouse-operator-0.0.10`](clickhouse-operator-0.0.10/porting.md) first as its own
framework. Reasons:

- The EzApp installer runs Helm with 128Mi memory; the operator's two CRDs are ~1MB of
  rendered YAML and would OOMKill the install job if bundled.
- Splitting the import makes the CRD preflight meaningful and gives one cluster-wide
  operator for all Langfuse releases.

The operator chart name is `clickhouse-operator-helm`; its manager pod must carry
`hpe-ezua/app: clickhouse-operator-helm` (the imported app name shown on the tile) and
`hpe-ezua/type: vendor-service` for the platform tile to report Ready. Install the
operator once per cluster. The operator version (0.0.10) is unchanged in this port.

### 2.8 Istio sidecar opt-outs and startup ordering

Helm `--wait` waits for hooks and Jobs. In a sidecar-injected namespace, the proxy stays
alive after the application container exits, so a Job never reaches `Completed` and the
install times out and rolls back.

| One-shot pod | Fix |
|---|---|
| ClickHouse version-probe Job (created by the operator) | `clickhouse.versionProbe.annotations: {sidecar.istio.io/inject: "false"}` rendered into `spec.versionProbeTemplate` of the `ClickHouseCluster` CR |
| SeaweedFS bucket-creation hook (sub-chart) | Build-time template patch in `build-pcai.sh` adds `sidecar.istio.io/inject: "false"` to the hook Pod template |

The KeeperCluster CRD also has a `versionProbeTemplate` field, but operator 0.0.10 marks
it deprecated ("Keeper version probe Jobs are not used"); `templates/clickhouse/keeper.yaml`
is therefore left as upstream and carries no probe annotation.

### 2.9 Postgres on NFS

`nfs-csi` cannot apply `fsGroup`. PVCs arrive owned by the platform tenant uid while the
Postgres container runs as 999, causing `mkdir /var/lib/postgresql/data/pg: Permission
denied` and CrashLoopBackOff. The `postgresql.extraInitContainers` entry chowns the data
directory to `999:999` first. It is harmless when the StorageClass already sets ownership
correctly. The Postgres sub-chart remains at 1.6.3, so this carries over unchanged.

### 2.10 SeaweedFS build patches and packaging

The bundled SeaweedFS sub-chart (4.23.0, upstream template source) needs three patches on PCAI:

1. **`fromToml` compatibility:** PCAI's Helm cannot parse `fromToml` in a template that
   never executes. The call is replaced with `dict()`; behaviour is unchanged because
   `global.seaweedfs.enableSecurity` defaults to false.
2. **Bucket-hook sidecar opt-out:** the hook Pod template gets
   `sidecar.istio.io/inject: "false"`, since the sub-chart exposes no value for it.
3. **SFTP Secret only when SFTP is enabled:** upstream guards `templates/sftp/sftp-secret.yaml`
   with `or .Values.sftp.enabled .Values.allInOne.enabled`. In all-in-one mode (the PCAI
   default) that renders a Secret carrying a static upstream demo SSH host key even though
   the SFTP Deployment/Service are not rendered (`sftp.enabled: false`). The guard is
   narrowed to `.Values.sftp.enabled`, so the demo key is never deployed. **Residual:** the
   demo key literal still exists in the vendored template inside the tarball; replace it
   (or point `sftp.sshPrivateKey` at a real key Secret) before ever enabling SFTP.

`build-pcai.sh` runs `helm dependency build`, re-applies all three patches to
`charts/seaweedfs-4.23.0.tgz`, packages, and verifies all three markers in the final tarball.
The dependency versions are unchanged from 2.2.4 (postgres 1.6.3, valkey 0.9.4, seaweedfs
4.23.0), so the already-patched 4.23.0 sub-chart and Chart.lock from the 2.2.4 package were
reused for the offline build; the first two patch anchors were verified against a
reconstructed upstream 4.23.0 source tree and their patched output is byte-identical, and
the third patch (SFTP guard) was applied to the packaged sub-chart in the tarball. Re-run `build-pcai.sh` on a host with chart-repo network access whenever the
SeaweedFS sub-chart version changes.

### 2.11 Upgrading from 2.2.4-pcai.11 / app 4.75.0 to 2.4.1-pcai.1 / app 4.98.0

**Why:** app 4.75.0 is affected by CVE-2026-134835 (GitHub Enterprise SSO baseUrl SSRF
in an org-admin context; fixed in 4.82.0); 4.98.0 is the current chart 2.4.1 target and is
above that fix threshold.

**Upstream docs reviewed:** `langfuse-k8s/UPGRADE.md` covers only the chart v0.13 → v1.0
restructure and does not apply here (PCAI already ships a v2 chart). The chart README
upgrade notes for the v2.2.x → v2.4.x line are the relevant ones and are reflected below.

Chart-level changes that matter on PCAI:

- **Sub-charts unchanged** (postgres 1.6.3, valkey 0.9.4, seaweedfs 4.23.0) and the
  ClickHouse/Keeper image stays at `26.8.36.3`. The chart upgrade does not roll the
  datastores; only the Langfuse web/worker images move to 4.98.0.
- **Image registry model:** new `image.registry` + `global.imageRegistry`; PCAI stays on
  Docker Hub by setting `image.registry: docker.io`. Full-repository overrides
  (`docker.io/langfuse/langfuse`) remain valid. The gateway image, when enabled, is a
  separate override.
- **Service-account token:** 2.4.1 no longer automounts a service-account token
  (`automountServiceAccountToken: false` upstream). Set
  `langfuse.serviceAccount.automountServiceAccountToken: true` only for OKE Workload
  Identity or a sidecar that reads the token.
- **Probes:** worker gains an `/api/ready` readiness probe; web and worker gain optional
  `startupProbe` blocks (off by default). Web liveness stays PCAI-tuned at 300s/6.
- **ClickHouse `externalSecret`:** optional new value, default empty. Existing installs
  keep the operator-owned Secret; do not set it without seeding the required keys (see
  upstream README).
- **AI gateway (beta, disabled):** new gateway Redis env derivation
  (`langfuse.gateway.redis.*`) and `langfuse.gateway.publicUrl`; PCAI's derived
  `NEXTAUTH_URL` feeds the public URL scheme. Review these values before enabling the
  gateway on a customer cluster.
- **Auth:** unchanged from 2.2.4 (see 2.6).
- **Wiring carried forward from 2.2.4-pcai.11:** `includePods: false` and no committed
  `LANGFUSE_INIT_*` credentials. If an existing deployment relied on the old committed
  admin defaults, either claim the first sign-up with the intended admin or supply
  `LANGFUSE_INIT_*` at import time (see 2.6).
- **`nextauth.url`:** PCAI default stays `""` and derives from the VirtualService
  endpoint; an explicit URL override still wins.

App-level upgrade:

- The web container runs Prisma and ClickHouse migrations at boot; the 300s liveness
  grace exists to keep the kubelet from killing a first-boot migration. Take a backup of
  the Postgres and ClickHouse volumes before upgrading a production release, and allow
  the web pod time to finish migrations. If a migration is interrupted anyway, the
  ClickHouse migrator can leave `Dirty database version N`, which is not repaired by a
  restart.
- `helm upgrade` keeps the `helm.sh/resource-policy: keep` Secrets (app salt/keys and
  datastore credentials), so existing API keys and encrypted data stay readable.

### 2.12 Security decisions and residuals

- **No committed credentials:** no admin/user passwords, API keys, salt, or shared
  secrets in `values.yaml`; everything sensitive is generated into Kubernetes Secrets or
  supplied at import time. `values.lint.yaml` / `values.lint.gateway.yaml` contain
  test-only placeholders for offline lint/tests and are not defaults.
- **Whole-host SSO gate:** the AuthorizationPolicy has no `notPaths` carve-outs.
- **Vendor pod labels off by default:** `includePods: false`.
- **Root CA mount:** the previous Langfuse PCAI chart did not mount `ezaf-root-ca`, and
  this port keeps that behavior (no root-CA-dependent components are added).
- **Residual — sign-up:** sign-up remains open until the first owner exists; see the
  prominent caveat in 2.6 and in `README.md`. Closing it is a one-value upgrade
  (`langfuse.features.signUpDisabled: true`) after the claim.
- **Residual — upstream test fixtures:** `tests/redis-cluster_test.yaml` (upstream test
  file) contains the literal URL `redis://custom:password@custom-host:6380/1` as a test
  fixture. It is not a default or deployed value; the previous package carried the same
  upstream fixture.

## 3. Verification

Build and inspect the package before pushing:

```bash
helm lint langfuse-2.4.1-pcai.1-v4.98.0.tgz
helm template test langfuse-2.4.1-pcai.1-v4.98.0.tgz \
  --set clickhouse.crdCheck=false | grep '^kind:' | sort | uniq -c
helm template test langfuse-2.4.1-pcai.1-v4.98.0.tgz \
  --api-versions clickhouse.com/v1alpha1/ClickHouseCluster \
  --api-versions clickhouse.com/v1alpha1/KeeperCluster | grep '^kind:' | sort | uniq -c
```

Both renders produce the same expected kinds: `VirtualService`, `AuthorizationPolicy`,
`ClusterPolicy` (vendor labels), `ClickHouseCluster`, `KeeperCluster`, web and worker
Deployments, the SeaweedFS hook Job, and no ClickHouse operator objects.

Hardening and behaviour checks:

```bash
PKG=langfuse-2.4.1-pcai.1-v4.98.0.tgz
helm lint clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz
# no bootstrap credentials, no old committed defaults
helm template test $PKG --set clickhouse.crdCheck=false --show-only templates/web/deployment.yaml | grep -c LANGFUSE_INIT        # expect 0
helm template test $PKG --set clickhouse.crdCheck=false --show-only templates/worker/deployment.yaml | grep -c LANGFUSE_INIT     # expect 0
helm template test $PKG --set clickhouse.crdCheck=false | grep -E 'admin@example\.com|value: "Password"|secretSalt|secretPassword|sk-[A-Za-z0-9]' || echo clean
# derived NextAuth URL and override
helm template test $PKG --set clickhouse.crdCheck=false | grep -A1 'name: NEXTAUTH_URL'                       # https://${RELEASE_NAME}.${DOMAIN_NAME}
helm template test $PKG --set clickhouse.crdCheck=false --set ezua.virtualService.endpoint=langfuse.example.com | grep -A1 'name: NEXTAUTH_URL'  # https://langfuse.example.com
helm template test $PKG --set clickhouse.crdCheck=false --set langfuse.nextauth.url=https://custom.example.com | grep -A1 'name: NEXTAUTH_URL'
# vendor-label Pod opt-in
helm template test $PKG --set clickhouse.crdCheck=false | grep -A16 'add-vendor-app-labels' | grep -A4 'kinds:'   # Deployment, Service only
helm template test $PKG --set clickhouse.crdCheck=false --set ezua.vendorLabels.includePods=true | grep -A22 'add-vendor-app-labels' | grep -E '^ *- (Deployment|Service|Pod)'
# dependency-wait init containers (web and worker)
helm template test $PKG --set clickhouse.crdCheck=false --set langfuse.waitForDependencies.enabled=true | grep -c 'name: wait-for-postgres'   # expect 2
# ClickHouse probe opt-out
helm template test $PKG --set clickhouse.crdCheck=false | grep -B2 -A6 'versionProbeTemplate'                    # one CR, annotation sidecar.istio.io/inject: "false"
# full lint values including the beta AI gateway
helm lint $PKG -f langfuse-2.4.1-v4.98.0/values.lint.yaml -f langfuse-2.4.1-v4.98.0/values.lint.gateway.yaml
```

The bundled SeaweedFS patches are verified by `build-pcai.sh` on the packaged tarball:
`fromToml` is absent from `langfuse/charts/seaweedfs/templates/shared/security-configmap.yaml`
and `sidecar.istio.io/inject: "false"` is present in
`langfuse/charts/seaweedfs/templates/shared/post-install-bucket-hook.yaml`.

Acceptance on a real cluster (all through the UI, no kubectl):

1. Import `clickhouse-operator-helm-0.0.10.tgz` with **Wait** ON → Success, manager pod
   Running, platform tile Ready.
2. Import `langfuse-2.4.1-pcai.1-v4.98.0.tgz` with the Configure box empty → Success in
   5–10 minutes.
3. The version-probe Job is Completed, and no probe or hook pod contains `istio-proxy`.
4. The `ClickHouseCluster` reports `All shards are ready`.
5. Postgres and web pods are Running with 0 restarts and no `Dirty database version`.
6. The UI is reachable through the platform SSO gate; the first **Sign up** creates the
   owner account (or `LANGFUSE_INIT_*` credentials supplied at import can sign in).
   Immediately set `langfuse.features.signUpDisabled: true` if further self-service
   sign-ups are not wanted.

## 4. Deploying on PCAI

PCAI UI → **Tools & Frameworks** → **Import Framework** → upload the operator package
first, then the Langfuse package. Leave the Configure box empty for the defaults. See the
values table in [`README.md`](README.md) for import-time overrides (endpoint, storage,
`includePods`, TLS trust, images, sign-up hardening, optional bootstrap credentials).

## 5. Known platform behaviours (not fixable from this chart)

1. The EzApp install job is capped at 128Mi memory, so charts containing CRDs must be
   split into separate imports.
2. `assign-custom-scheduler-for-ezua-user-vendor-pods` lacks `operations: [CREATE]`, so
   Pod labels can break Job-based operators on affected clusters. That is why
   `ezua.vendorLabels.includePods=false` is the default; set it to `true` only once the
   policy is scoped to CREATE.
3. `nfs-csi` does not apply `fsGroup`; PVC ownership must be corrected by an init
   container.
4. Helm hook Jobs never complete in sidecar-injected namespaces unless pods opt out.
5. Init containers run before `istio-init`, so they cannot resolve Kubernetes Service DNS
   in injected namespaces. This is why dependency-wait init containers are off by default.
6. The platform oauth2-proxy gate does not distinguish Langfuse roles; any account that
   passes the platform gate reaches Langfuse's own sign-up page.

## 6. Maintaining this package

- Bump `version` in
  [`langfuse-2.4.1-v4.98.0/Chart.yaml`](langfuse-2.4.1-v4.98.0/Chart.yaml) whenever
  packaged contents change, then run `build-pcai.sh`. Keep this document,
  `README.md`, and the package filename on the same version.
- `Chart.lock`, `charts/`, and `values-override.yaml` are gitignored; `build-pcai.sh` is
  tracked in the chart source but excluded from the package by `.helmignore`. The tarball
  carries `charts/` and `Chart.lock` as built.
- Keep only the current package at the Langfuse root unless older releases are
  intentionally retained.
- Keep the ClickHouse operator prerequisite at
  `clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz`; do not re-add it as a
  Langfuse sub-chart.
