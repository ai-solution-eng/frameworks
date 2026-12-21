# OpenLIT

## Introduction

OpenLIT allows you to simplify your AI development workflow, especially for Generative AI and LLMs. It streamlines essential tasks like experimenting with LLMs, organizing and versioning prompts, and securely handling API keys. With just one line of code, you can enable OpenTelemetry-native observability, offering full-stack monitoring that includes LLMs, vector databases, and GPUs. This enables developers to confidently build AI features and applications, transitioning smoothly from testing to production.

The helm charts in this directory adapt the upstream OpenLIT chart for use with HPE Private Cloud AI.

## Configuration
### Access

After installation, the web UI is at `https://openlit.DOMAIN` and the OTLP/HTTP collector at
`https://openlit-collector.DOMAIN`; both hosts are behind the PCAI gateway SSO
(oauth2-proxy). This chart ships **no default credentials**.

### Security notes (PCAI)

- **SSO gate:** the `AuthorizationPolicy` (CUSTOM `oauth2-proxy`, `istio-system`) is selected
  via `ezua.authorizationPolicy.matchLabels`, which defaults to `istio: ingressgateway` (the
  live gateway pods are `app=istio-ingressgateway,istio=ingressgateway`). The old
  `app: ingressgateway` selector matched no pod (hosts ungated), and the stale
  `/api/v1/*` `notPaths` carve-out is removed. **Both** `openlit.<domain>` and
  `openlit-collector.<domain>` are listed in the policy's `hosts`, so OTLP ingestion through
  the gateway host also requires SSO.
  - **Tradeoff:** external OTLP/HTTP exporters that cannot complete oauth2-proxy SSO should
    send to the in-cluster service instead
    (`http://<release>-openlit.<ns>.svc.cluster.local:4318`), or front the collector with a
    separate API-key-validating proxy. Do not re-expose the collector host ungated.
- **In-app login:** chart 1.20.0 has no `auth.enabled`/OAuth values; its only email/password
  login is the `preview_mode` demo account (upstream defaults `user@openlit.io` /
  `openlituser`). It is pinned **disabled** in `values.yaml` — the earlier README instruction
  to log in with those public defaults was wrong/unsafe. If you need an in-app login as
  defense in depth, enable `openlit.config.preview_mode.enabled` with a unique email and
  password, or move to a newer OpenLIT chart that supports OAuth/NextAuth variables.
- **Privileged controller DaemonSet:** `openlit.openlit-controller.enabled` is **false** by
  default (it was enabled by the wrapper). The controller runs privileged on every node
  (`hostPID`, privileged, hostPath `/proc`, `/sys/kernel/debug`, `/sys/fs/bpf`, all-node
  tolerations, ClusterRole that can patch workloads). Enable it only if you need host/node
  telemetry and accept those privileges:
  `--set openlit.openlit-controller.enabled=true`.
- **Residual upstream defaults:** the subchart still defaults ClickHouse credentials to
  `OPENLIT` / `default` (`openlit.clickhouse.auth.*`, `openlit.config.database.password`);
  override them together (or point at an existing Secret) for stronger in-cluster DB
  credentials.

