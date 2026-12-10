# Langfuse Framework

Langfuse is an open-source LLM engineering platform designed to provide observability, tracing, and evaluation for Generative AI applications. It helps teams collaboratively debug, analyze, and iterate on their LLM applications by providing a visual interface for complex traces, prompt management, and performance metrics. In the context of HPE Private Cloud AI (PCAI), Langfuse serves as the critical "command center" for understanding how models are performing and how they are being utilized by end-users.

## Deployment versions

| Folder | Helm chart | Langfuse app | Status |
|---|---|---|---|
| `langfuse-1.5.17-v3.146.0/` | 1.5.17 | 3.146.0 | superseded |
| `langfuse-1.5.18-v3.146.0/` | 1.5.18 | 3.146.0 | superseded |
| `langfuse-1.5.33-v3.177.0/` | 1.5.33 | 3.177.0 | staged, never deployed |
| `langfuse-2.2.4-v4.75.0/` | 2.2.4-pcai.3 | 4.75.0 | **currently deployed** (v4, `langfuse-2.2.4-pcai.3-v4.75.0.tgz`) |
| `clickhouse-operator-0.0.8/` | 0.0.8 | — | cluster-wide prerequisite for the v4 chart |

> **v4.75.0 needs the ClickHouse operator, imported first as its own framework.**
> See [Deploying to a customer cluster](#deploying-to-a-customer-cluster).

## Deploying to a customer cluster

Two UI imports (tested on `ai-cluster`, 2026-12-10):

| # | Import | Namespace | In the wizard |
|---|---|---|---|
| 1 | `clickhouse-operator-0.0.8` | `clickhouse` | Edit Chart: turn **Wait** ON; leave framework/release name default |
| 2 | `langfuse-2.2.4-pcai.3-v4.75.0.tgz` | `langfuse` | Configure box empty |

**Wait** on import 1 makes Success mean the operator Deployment is Ready, so you know it
is safe to start import 2. Wrong order fails fast anyway: the chart's CRD preflight
refuses to install without the operator.

Import 2 reaches Success in 5–10 min: install job → version-probe Job `Completed` →
`clickhouse-0-0-0` + 3 keepers → web Ready. The operator is cluster-wide, so more than
one Langfuse release per cluster is fine.

### Knobs

| Value | Default | Change when |
|---|---|---|
| `ezua.virtualService.endpoint` | `${RELEASE_NAME}.${DOMAIN_NAME}` | platform does not substitute the placeholders, or the public URL differs from the route |
| `clickhouse.cluster.storage.size` | `50Gi` | size at import time; growing an existing PVC needs `allowVolumeExpansion: true` |


# Why do we need it

While LiteLLM acts as the gateway for your models, Langfuse provides the deep visibility required to move from prototype to production. Within the HPE AI Essentials stack, Langfuse enables:

*   **Deep Traceability:** Log every step of a multi-turn conversation or an agentic workflow, including retrieval steps, tool calls, and model responses.
*   **Prompt Management:** Decouple prompts from your application code, allowing your team to version, test, and deploy prompt updates directly from the Langfuse UI.
*   **Evaluation & Quality Control:** Implement human-in-the-loop annotations or "LLM-as-a-judge" to score outputs, ensuring your PCAI-hosted models maintain high quality over time.

### The "Tokenomics" of Langfuse
Langfuse takes the raw usage data from your applications and transforms it into actionable financial and operational intelligence:

*   **Cost & Usage Tracking:** Automatically calculates the cost of every generation based on model-specific pricing tiers (input/output/cached tokens).
*   **User & Team Analytics:** Track token consumption and costs per individual user or project team, providing the transparency needed for internal chargeback models.
*   **Latency vs. Cost Analysis:** Use built-in dashboards to identify which models or prompts are the most expensive or slowest, enabling data-driven optimization of your PCAI resources.
*   **Session Management:** Group traces into user sessions to understand the total cost and token "burn" of a complete user interaction, rather than just isolated API calls.

# Pre-requisites to use this

To successfully deploy Langfuse in your PCAI/AIE environment, ensure you have:

1.  **Postgres Database:** Langfuse requires a dedicated PostgreSQL instance (12+) to store traces, prompts, and analytics data. You can either have the Helm Chart deploy an instance or refer to an already existing instance.
2.  **Authentication Provider:** For production use, you should configure an SSO provider (like Okta, GitHub, or GitLab) or use the default credentials for initial setup.
3.  **App Integration:** You will need to integrate the Langfuse SDK (Python or JS) into your application or point your LiteLLM proxy to Langfuse to begin capturing data.

Settings such as `DATABASE_URL`, `NEXTAUTH_SECRET`, and initial `SALT` values are defined in the `values.yaml` file. 
For official Kubernetes deployment patterns and advanced configuration, refer to the [langfuse-k8s repository](https://github.com/langfuse/langfuse-k8s)

# Changes with respect to the official Langfuse Helm Chart

## 2.2.4-pcai.x (PCAI packaging)

| Version | Change |
|---|---|
| `2.2.4-pcai.1` | Customer-safe defaults: `docker.io` images, CH 50Gi / Keeper 5Gi, telemetry off, web/worker resources. `NEXTAUTH_URL` derived from `ezua.virtualService.endpoint`. VirtualService uses the real Service name. |
| `2.2.4-pcai.2` | ClickHouse operator as an optional sub-chart, **off by default** (128Mi installer). CRD preflight stays armed for the split install. |
| `2.2.4-pcai.3` | Vendor-label hook no longer labels Pods — the platform scheduler policy rewrites `schedulerName` on Pod UPDATE, which is rejected and hung the version-probe Job. |

Upstream chart is unmodified apart from these; `build-pcai.sh` also re-applies the
SeaweedFS `fromToml` patch needed by older Helm. See
[Deploying to a customer cluster](#deploying-to-a-customer-cluster).

**NOTE:** We bumped the Helm chart version to `v1.5.18`. The official Langfuse Helm Chart version is still `v1.5.17` as of the time this commit was made.

We modified the `templates/_helpers.tpl` to ensure that when we define the `langfuse.postgres.hostname`, `langfuse.redis.hostname`, `langfuse.clickhous.hostname` and `langfuse.s3.endpoint` they get dynamically generated to include the full internal kubernetes service name including the `.svc.cluster.local`.
This is in order to avoid the Kubernetes known `ndots:5` issue. ([1](https://pracucci.com/kubernetes-dns-resolution-ndots-options-and-why-it-may-affect-application-performances.html#:~:text=When%20an%20application%20connects%20to,absolute%20name%20only%20at%20last.)) ([2](https://dev.to/imjoseangel/tune-up-your-kubernetes-application-performance-with-a-small-dns-configuration-1o46#:~:text=ndots:5%20can%20negatively%20affect,in%20case%20of%20heavy%20traffic.))
