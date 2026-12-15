# Langfuse on HPE Private Cloud AI (PCAI)

Langfuse is an open-source LLM engineering platform for observability, tracing, prompt
management, and evaluation. This directory packages Langfuse as an importable PCAI
framework.

## What is in this directory

| Path | What it is | Status |
|---|---|---|
| [`langfuse-2.2.4-v4.75.0/`](langfuse-2.2.4-v4.75.0/) | PCAI chart source for Langfuse Helm chart `2.2.4-pcai.10` (upstream chart 2.2.4, app 4.75.0) | **current** |
| [`langfuse-2.2.4-pcai.10-v4.75.0.tgz`](langfuse-2.2.4-pcai.10-v4.75.0.tgz) | Built Langfuse chart to upload to PCAI | **current** |
| [`clickhouse-operator-0.0.10/`](clickhouse-operator-0.0.10/) | Required ClickHouse operator framework; import before Langfuse | **prerequisite** |
| [`clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz) | Built ClickHouse operator chart to upload to PCAI | **prerequisite** |
| [`porting.md`](porting.md) | Porting decisions, platform caveats, verification steps, and maintenance rules | reference |
| `langfuse-1.5.17-v3.146.0/`, `langfuse-1.5.18-v3.146.0/`, `langfuse-1.5.33-v3.177.0/` | Older Langfuse releases kept for reference | superseded |

## Deploy to a customer cluster

There are two UI imports. The order matters: the Langfuse chart creates ClickHouse custom
resources, so the ClickHouse operator CRDs must already exist.

| # | Upload | Namespace | In the wizard |
|---|---|---|---|
| 1 | [`clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz) | `clickhouse` | Edit Chart: turn **Wait** ON; leave the framework/release name at its default |
| 2 | [`langfuse-2.2.4-pcai.10-v4.75.0.tgz`](langfuse-2.2.4-pcai.10-v4.75.0.tgz) | `langfuse` | Leave the Configure box empty unless you need to override a value below |

Wait for import 1 to reach Success before starting import 2. That means the operator
Deployment is Ready. Import 2 normally reaches Success in 5–10 minutes: the install job
runs, the ClickHouse version-probe Job completes, ClickHouse and its keepers start, and
the Langfuse web pod becomes Ready. If the operator is missing, the Langfuse preflight
fails fast with a clear CRD error.

The operator is cluster-wide. Import it once per cluster; multiple Langfuse releases can
share it. Importing the operator twice gives you two controllers reconciling the same
resources.

### First login

The chart commits first-boot setup defaults in `langfuse.additionalEnv`:

| Setting | Default |
|---|---|
| Admin email / password / name | `admin@example.com` / `Password` / `Admin` |
| Organisation id / name | `my-org` / `My Org` |
| Project id / name | `my-project` / `My Project` |

Langfuse reads these `LANGFUSE_INIT_*` variables only while its database is empty. They
are intentional defaults for this PCAI package, aimed at demos and initial setup. For a
real production deployment, override the credentials at import time or change the admin
password in the UI immediately after first login. Changing the environment variables
after the database has been initialised does not reset existing users.

Open `https://<release-name>.<domain>` (for example `https://langfuse.aiedemo.com`),
pass the platform SSO gate, then sign in with the Langfuse admin credentials above.

### Values you may need to override at import

| Value | Default | Change it when |
|---|---|---|
| `ezua.virtualService.endpoint` | `${RELEASE_NAME}.${DOMAIN_NAME}` | Placeholders are not substituted, or the public URL differs |
| `clickhouse.cluster.storage.size` | `50Gi` | The project storage quota is smaller |
| `s3.allInOne.data.size` | `50Gi` | The project storage quota is smaller |
| `ezua.vendorLabels.includePods` | `true` | The cluster still applies `assign-custom-scheduler-for-ezua-user-vendor-pods` on Pod UPDATE |
| `ezua.selfSignedCert` | `false` | Pods report TLS errors trusting the in-cluster ingress certificate |
| `langfuse.additionalEnv` | RFC1918 LLM allowlist + first-boot admin defaults | You need different bootstrap credentials or model-endpoint ranges |

## Platform behaviours handled by the chart

| Platform behaviour | Effect without a fix | How this chart handles it |
|---|---|---|
| EzApp install job runs Helm with 128Mi memory | Charts containing the ClickHouse CRDs are OOMKilled | Operator is imported separately as its own framework |
| Platform policy `assign-custom-scheduler-for-ezua-user-vendor-pods` mutates `schedulerName` on Pod UPDATE | Pod updates are rejected and Job-based operators hang | Pod vendor labelling is controlled by `ezua.vendorLabels.includePods` (default `true`); set it to `false` on affected clusters |
| Project namespaces have Istio sidecar injection | Sidecars keep one-shot Job pods alive, so Helm `--wait` hangs | Version-probe Job pod opts out of injection; SeaweedFS bucket hook is patched at build time to opt out |
| `nfs-csi` cannot apply `fsGroup`; PVCs arrive owned by the tenant uid | Postgres fails with `Permission denied` creating its data directory | Postgres init container chowns the data directory to uid 999 |
| Helm waits for migrations while ClickHouse is still starting | A killed first migration leaves `Dirty database version N` | Web liveness probe gets a 300s grace; optional dependency-wait init containers are off by default because they cannot resolve Service DNS before `istio-init` |
| Project storage quota may be smaller than the default PVC footprint | PVCs remain Pending | Lower the ClickHouse and S3 sizes at import time |
| One organisation-wide ingress certificate | In-cluster TLS trust may fail | Set `ezua.selfSignedCert: true` if pods report TLS errors |

The chart puts the platform SSO gate (`oauth2-proxy`) in front of the UI. Langfuse's own
login remains available behind it for direct and in-cluster access.

## Rebuilding the packages

The ClickHouse operator package is built from its chart source:

```bash
cd clickhouse-operator-0.0.10
helm package 0.0.10 -d .
```

The Langfuse package must be rebuilt through `build-pcai.sh`, which downloads the bundled
Postgres, Valkey, and SeaweedFS sub-charts and applies the two SeaweedFS patches required
on PCAI:

```bash
./langfuse-2.2.4-v4.75.0/build-pcai.sh
```

The script writes `langfuse-<chart-version>-v<app-version>.tgz` into this directory.
Bump `version` in `langfuse-2.2.4-v4.75.0/Chart.yaml` whenever the package contents
change, and keep the README, porting notes, and package filename in sync.

## Revision history (Langfuse 2.2.4-pcai.x)

| Chart version | Change |
|---|---|
| `2.2.4-pcai.10` | Removed the optional bundled ClickHouse operator dependency — operator `clickhouse-operator-0.0.10` is now strictly a prerequisite framework. Added committed first-boot admin/org/project defaults to `additionalEnv`. Moved porting notes to [`porting.md`](porting.md). |
| `2.2.4-pcai.9` | Added RFC1918 SSRF allowlist for in-cluster model endpoints (`LANGFUSE_LLM_CONNECTION_WHITELISTED_IP_SEGMENTS`) and enabled `experimentalFeaturesEnabled`. |
| `2.2.4-pcai.8` | Added `ezua.domainName`, platform SSO `AuthorizationPolicy` (oauth2-proxy), configurable vendor Pod labels, and porting documentation. |
| `2.2.4-pcai.6` | Dependency-wait init containers disabled by default (they cannot resolve Service DNS before `istio-init` in injected namespaces); the 300s liveness grace protects the first migration. |
| `2.2.4-pcai.5` | Web liveness probe grace raised to 300s with failure threshold 6; optional Postgres/ClickHouse wait init containers added. |
| `2.2.4-pcai.4` | ClickHouse version-probe pod excluded from Istio injection; Postgres data directory chowned to uid 999 for `nfs-csi`. |
| `2.2.4-pcai.3` | Vendor-label Kyverno policy no longer labels Pods by default (Pod labelling was later made configurable in `pcai.8`). |
| `2.2.4-pcai.2` | Added the ClickHouse operator as an optional bundled sub-chart; this path was removed in `pcai.10`. |
| `2.2.4-pcai.1` | Customer-safe defaults: `docker.io` images, ClickHouse 50Gi / Keeper 5Gi, telemetry off, explicit web/worker resources, `NEXTAUTH_URL` derived from the VirtualService endpoint, and correct Service names. |

## Why Langfuse on PCAI

Langfuse is the observability layer for LLM applications in the HPE AI Essentials stack.
It complements the model gateway by recording requests, tool calls, prompt versions,
scores, and token costs so teams can debug and evaluate applications in production.

See [`porting.md`](porting.md) for the detailed chart decisions, platform quirks, and
acceptance checklist.
