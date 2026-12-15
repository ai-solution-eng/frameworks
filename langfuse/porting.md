# Porting Langfuse to HPE Private Cloud AI (PCAI)

## 1. Summary

| Item | Value |
|---|---|
| Langfuse chart | `2.2.4-pcai.10` (upstream chart 2.2.4) |
| Langfuse app | 4.75.0 |
| Package | [`langfuse-2.2.4-pcai.10-v4.75.0.tgz`](langfuse-2.2.4-pcai.10-v4.75.0.tgz), built by [`build-pcai.sh`](langfuse-2.2.4-v4.75.0/build-pcai.sh) |
| Prerequisite | [`clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz) imported first as its own framework |
| Import record | [`README.md`](README.md) |

Langfuse is an LLM observability platform (traces, prompts, evaluations). The chart
bundles PostgreSQL, Valkey, and SeaweedFS, and creates ClickHouse and Keeper custom
resources. A cluster-wide ClickHouse operator is required to turn those custom resources
into running pods, Services, and PVCs.

This porting document lives at the framework root and is **not packaged inside the chart**.

## 2. Changes from the upstream chart

### 2.1 `ezua` block in `values.yaml`

| Key | Value | Why |
|---|---|---|
| `ezua.domainName` | `${DOMAIN_NAME}` | Platform convention; PCAI substitutes it at import time |
| `ezua.virtualService.endpoint` | `${RELEASE_NAME}.${DOMAIN_NAME}` | The URL follows the name chosen at import, so route and login URL cannot drift |
| `ezua.virtualService.istioGateway` | `istio-system/ezaf-gateway` | The platform gateway |
| `ezua.authorizationPolicy.enabled` | `true` | Puts the platform SSO gate in front of the UI |
| `ezua.authorizationPolicy.namespace` / `providerName` | `istio-system` / `oauth2-proxy` | Provider used by the platform gateway |
| `ezua.vendorLabels.enabled` | `true` | Creates the Kyverno policy that adds vendor labels |
| `ezua.vendorLabels.includePods` | `true` | Also labels Pods; see the caveat in 2.4 |
| `ezua.selfSignedCert` | `false` | Only needed when pods must trust in-cluster TLS |

### 2.2 VirtualService and `NEXTAUTH_URL`

The VirtualService routes `ezua.virtualService.endpoint` to the web Service. Two fixes
over the upstream file:

1. The destination is `{{ include "langfuse.fullname" . }}-web`, not
   `{{ .Chart.Name }}-web`. Upstream hard-coded the chart name, so a release with any
   other name pointed at a Service that did not exist.
2. `NEXTAUTH_URL` is derived from the same value via the `langfuse.nextauthUrl` helper,
   so the public route and the URL Langfuse believes it serves cannot disagree. An
   explicit `langfuse.nextauth.url` still wins.

### 2.3 AuthorizationPolicy (`templates/authorizationPolicy.yaml`)

An Istio `CUSTOM` policy sends external traffic through `oauth2-proxy`, matching the
other frameworks in this repository. Langfuse keeps its own login behind the gate for
direct and in-cluster access. The policy lives in the shared `istio-system` namespace, so
its name includes the release name and namespace to stay unique across releases.

This gate is deliberate platform consistency, not a replacement for Langfuse
authentication. For SSO all the way into Langfuse, configure Langfuse's own OIDC
providers (`langfuse.auth.providers`).

### 2.4 Vendor labels (`templates/kyverno.yaml`)

The chart deploys one Kyverno `ClusterPolicy` that labels Deployments and Services with
`hpe-ezua/app: <chart name>` and `hpe-ezua/type: vendor-service`. It also labels Pods
when `ezua.vendorLabels.includePods` is `true`, which is the default.

**Pod-label caveat:** if the cluster's
`assign-custom-scheduler-for-ezua-user-vendor-pods` policy still mutates
`spec.schedulerName` on Pod UPDATE, a labelled Pod gets an immutable field rewritten and
every update is rejected. Job controllers then cannot remove their tracking finalizer,
so Jobs never complete. Set `ezua.vendorLabels.includePods=false` on such a cluster until
the platform policy is scoped to `operations: [CREATE]`.

### 2.5 Customer-safe defaults

| Key | Upstream | Here | Why |
|---|---|---|---|
| Web/worker images | `docker.langfuse.com/...` | `docker.io/...` | Reachable from customer networks; a local mirror can override |
| ClickHouse storage | 100Gi | 50Gi | Measured around 7.8GiB after 33 days of demo traffic |
| Keeper storage | 20Gi × 3 | 5Gi × 3 | Measured around 60MiB per pod |
| Telemetry | On | Off | Most deployments have no public egress |
| Web/worker resources | `{}` | Requests 500m / 1Gi, limits 2 / 6Gi | BestEffort pods get evicted during migrations |
| Web liveness probe | 20s initial delay | 300s initial delay, failure threshold 6 | The container migrates before serving; a short probe kills it mid-migration and leaves `Dirty database version N` |
| `waitForDependencies` | — | Off | Init containers run before `istio-init` in injected namespaces and cannot resolve Service DNS; the liveness grace protects the first migration |
| `experimentalFeaturesEnabled` | Off | On | Enables Langfuse features needed by this deployment |
| `LANGFUSE_LLM_CONNECTION_WHITELISTED_IP_SEGMENTS` | — | `10.0.0.0/8,172.16.0.0/12,192.168.0.0/16` | Without it Langfuse rejects in-cluster model endpoints as an SSRF risk |

### 2.6 First-boot admin, organisation, and project defaults

`langfuse.additionalEnv` includes these intentional committed defaults:

| Variable | Value |
|---|---|
| `LANGFUSE_INIT_USER_EMAIL` | `admin@example.com` |
| `LANGFUSE_INIT_USER_PASSWORD` | `Password` |
| `LANGFUSE_INIT_USER_NAME` | `Admin` |
| `LANGFUSE_INIT_ORG_ID` | `my-org` |
| `LANGFUSE_INIT_ORG_NAME` | `My Org` |
| `LANGFUSE_INIT_PROJECT_ID` | `my-project` |
| `LANGFUSE_INIT_PROJECT_NAME` | `My Project` |

These variables bootstrap Langfuse only while the database is empty. They are intended
for demo and initial setup. Override them before first start for a real deployment, or
change the admin password in the UI immediately after first login. Editing the values
after the database has been initialised does not reset existing users or projects.

The block is applied to both the web and worker Deployments; Langfuse uses the variables
during web startup.

### 2.7 ClickHouse operator is a prerequisite, not bundled

The Langfuse chart creates `ClickHouseCluster` and `KeeperCluster` custom resources. It
does **not** bundle the operator or its CRDs. The optional bundled-operator
dependency and its values block from earlier revisions were removed in `2.2.4-pcai.10`.

Install [`clickhouse-operator-0.0.10`](clickhouse-operator-0.0.10/porting.md) first as its
own framework. Reasons:

- The EzApp installer runs Helm with 128Mi memory; the operator's two CRDs are ~1MB of
  rendered YAML and would OOMKill the install job if bundled.
- Splitting the import makes the CRD preflight meaningful and gives one cluster-wide
  operator for all Langfuse releases.

The operator chart name is `clickhouse-operator-helm`; its manager pod must carry
`hpe-ezua/app: clickhouse-operator-helm` (the imported app name shown on the tile) and
`hpe-ezua/type: vendor-service` for the platform tile to report Ready. Install the
operator once per cluster.

### 2.8 Istio sidecar opt-outs and startup ordering

Helm `--wait` waits for hooks and Jobs. In a sidecar-injected namespace, the proxy stays
alive after the application container exits, so a Job never reaches `Completed` and the
install times out and rolls back.

| One-shot pod | Fix |
|---|---|
| ClickHouse version-probe Job (created by the operator) | `clickhouse.versionProbe.annotations: {sidecar.istio.io/inject: "false"}` rendered into `spec.versionProbeTemplate` |
| SeaweedFS bucket-creation hook (sub-chart) | Build-time template patch in `build-pcai.sh` adds `sidecar.istio.io/inject: "false"` to the hook Pod template |

### 2.9 Postgres on NFS

`nfs-csi` cannot apply `fsGroup`. PVCs arrive owned by the platform tenant uid while the
Postgres container runs as 999, causing `mkdir /var/lib/postgresql/data/pg: Permission
denied` and CrashLoopBackOff. The `postgresql.extraInitContainers` entry chowns the data
directory to `999:999` first. It is harmless when the StorageClass already sets ownership
correctly.

### 2.10 SeaweedFS build patches (`build-pcai.sh`)

The bundled SeaweedFS sub-chart needs two patches on PCAI:

1. **`fromToml` compatibility:** PCAI's Helm cannot parse `fromToml` in a template that
   never executes. The call is replaced with `dict()`; behaviour is unchanged because
   `global.seaweedfs.enableSecurity` defaults to false.
2. **Bucket-hook sidecar opt-out:** the hook Pod template gets
   `sidecar.istio.io/inject: "false"`, since the sub-chart exposes no value for it.

`build-pcai.sh` re-applies both patches and verifies both are present in the packaged
sub-chart. Re-run it whenever the SeaweedFS sub-chart version changes.

## 3. Verification

Build and inspect the package before pushing:

```bash
helm lint langfuse-2.2.4-pcai.10-v4.75.0.tgz
helm template test langfuse-2.2.4-pcai.10-v4.75.0.tgz \
  --set clickhouse.crdCheck=false | grep '^kind:' | sort | uniq -c
```

Expected resources include: `VirtualService`, `AuthorizationPolicy`, `ClusterPolicy`
(vendor labels), `ClickHouseCluster`, `KeeperCluster`, web and worker Deployments, the
SeaweedFS hook Job, and no ClickHouse operator objects.

Optional component checks:

```bash
helm lint clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz
helm template test langfuse-2.2.4-pcai.10-v4.75.0.tgz \
  --set clickhouse.crdCheck=false --show-only templates/web/deployment.yaml | grep LANGFUSE_INIT
```

Acceptance on a real cluster (all through the UI, no kubectl):

1. Import `clickhouse-operator-helm-0.0.10.tgz` with **Wait** ON → Success, manager pod
   Running, platform tile Ready.
2. Import `langfuse-2.2.4-pcai.10-v4.75.0.tgz` with the Configure box empty → Success in
   5–10 minutes.
3. The version-probe Job is Completed, and no probe or hook pod contains `istio-proxy`.
4. The `ClickHouseCluster` reports `All shards are ready`.
5. Postgres and web pods are Running with 0 restarts and no `Dirty database version`.
6. The UI is reachable through the platform SSO gate, and the first-boot admin credentials
   can sign in to Langfuse.

## 4. Deploying on PCAI

PCAI UI → **Tools & Frameworks** → **Import Framework** → upload the operator package
first, then the Langfuse package. Leave the Configure box empty for the defaults. See the
values table in [`README.md`](README.md) for import-time overrides (endpoint, storage,
`includePods`, TLS trust, images, bootstrap credentials).

## 5. Known platform behaviours (not fixable from this chart)

1. The EzApp install job is capped at 128Mi memory, so charts containing CRDs must be
   split into separate imports.
2. `assign-custom-scheduler-for-ezua-user-vendor-pods` lacks `operations: [CREATE]`, so
   Pod labels can break Job-based operators on affected clusters; set
   `ezua.vendorLabels.includePods=false`.
3. `nfs-csi` does not apply `fsGroup`; PVC ownership must be corrected by an init
   container.
4. Helm hook Jobs never complete in sidecar-injected namespaces unless pods opt out.
5. Init containers run before `istio-init`, so they cannot resolve Kubernetes Service DNS
   in injected namespaces. This is why dependency-wait init containers are off by default.

## 6. Maintaining this package

- Bump `version` in [`langfuse-2.2.4-v4.75.0/Chart.yaml`](langfuse-2.2.4-v4.75.0/Chart.yaml)
  whenever packaged contents change, then run `build-pcai.sh`. Keep this document,
  `README.md`, and the package filename on the same version.
- Keep only the current package at the Langfuse root unless older releases are
  intentionally retained.
- `values-override.yaml` is gitignored and local-only; it is not packaged or committed.
  If you keep a local copy, refresh it from `values.yaml` after edits.
- Keep the ClickHouse operator prerequisite at
  `clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz`; do not re-add it as a
  Langfuse sub-chart.
