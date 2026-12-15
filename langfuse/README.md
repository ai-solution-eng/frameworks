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


See [`porting.md`](porting.md) for the detailed chart decisions, platform quirks, and
acceptance checklist.
