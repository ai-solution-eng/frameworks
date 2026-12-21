# LiteLLM Framework

![LiteLLM](litellm_logo.jpg)

LiteLLM is a high-performance, lightweight gateway that serves as a universal interface for 100+ LLM APIs. By acting as a standardized proxy, it allows developers to interact with diverse models (from OpenAI, Anthropic, and Google to locally hosted models via vLLM or NVIDIA NIM) using a single, unified OpenAI-compatible format. LiteLLM simplifies the complexity of multi-model environments, making it an essential bridge for GenAI applications within HPE Private Cloud AI (PCAI).

## Why use it

HPE Private Cloud AI and AI Essentials provide robust infrastructure for running local models, but managing application access across different departments and monitoring resource consumption can be challenging. LiteLLM addresses these operational hurdles by providing:

*   **Unified API Interface:** Switch between local models hosted in PCAI and external cloud providers by changing a single line of code.
*   **Load Balancing & High Availability:** Distribute requests across multiple model endpoints to ensure high uptime and optimize throughput.
*   **Observability & Logging:** Built-in support for logging to platforms like Langfuse, Helicone, or Prometheus for deep insights into model performance.

### The "Tokenomics" of LiteLLM

The core value of LiteLLM in a private cloud environment is its sophisticated management of model "tokenomics," allowing administrators to treat LLM access as a finite, billable resource:

*   **Virtual Keys:** Create specific API keys for different teams or applications instead of sharing the master model credentials.
*   **Budgets & Quotas:** Set granular spending limits (in USD or token counts) at the user, team, or key level to prevent accidental resource exhaustion.
*   **Token Rate Limiting:** Implement TPM (Tokens Per Minute) and RPM (Requests Per Minute) limits to ensure fair usage of the high-value GPU resources within PCAI.
*   **Usage Tracking:** Automatically track token consumption by "Team ID" or "User ID," enabling internal chargeback models for GPU and API usage.

---

## Package and versions

| Item | Value |
|---|---|
| Directory | [`litellm-1.0.0-v1.114.2/`](litellm-1.0.0-v1.114.2/) (chart name `litellm`, version `1.0.0`) |
| Package | [`litellm-1.0.0-v1.114.2.tgz`](litellm-1.0.0-v1.114.2.tgz) (archive root `litellm-1.0.0-v1.114.2/`, same style as the old PCAI tarballs) |
| LiteLLM app | `v1.114.2` — image `ghcr.io/berriai/litellm:v1.114.2` |
| Upstream chart | BerriAI `litellm` chart `1.0.0` from `litellm/deploy/helm/litellm` (the old `litellm-helm` chart is retired upstream) |
| Deployment layout | one monolith Deployment/Service (`litellm`) running the proxy, management API and Admin UI at `/ui` on port 4000; componentized mode is also supported |
| Porting decisions | [`porting.md`](porting.md) |

**Why v1.114.2.** The previous chart shipped LiteLLM `v1.83.14-stable`. That version predates the fixes for
`CVE-2026-49468` (Host-header route confusion, unauthenticated access to management routes; fixed in 1.84.0),
`CVE-2026-59822` (MCP Streamable HTTP auth bypass, on CISA KEV; fixed in 1.84.0), and
`CVE-2026-136535` (MCP stdio command injection, authenticated RCE), plus the 2026-12-18
security fixes in 1.108.33 / 1.112.9 / 1.113.7 / 1.114.1. `v1.114.2` is the current patch release on
the 1.114 line and carries those fixes, with no database migrations over 1.114.1.

**Image.** The new chart uses one image for every container, `ghcr.io/berriai/litellm:v1.114.2`. The old
`ghcr.io/berriai/litellm-database:main-v1.83.14-stable` image is no longer used, and there is no
`litellm-database:1.114.2` tag.

## What the PCAI port adds to the upstream chart

*   **Monolith by default** (`monolith.enabled: true`), matching the old single-Deployment chart and the
    single-host PCAI VirtualService. The Admin UI and management API are served by the proxy on port 4000;
    `/ui/` is the Admin UI.
*   **PCAI VirtualService** (`templates/virtualservice.yaml`): redirects `/` to `/ui/` and routes to the
    monolith Service on port 4000. In componentized mode it mirrors the upstream ingress rules: UI paths
    (`/favicon.ico`, `/litellm-asset-prefix`, `/_next`, `/ui`, root-level `*.txt`) to the UI Service,
    gateway data-plane prefixes to the gateway Service, everything else to the backend Service.
*   **Bundled PostgreSQL** (Bitnami chart `18.7.8`, `litellm-postgresql`) is deployed by default and wired to
    `database.writer.*`. The image is pinned by multi-arch digest
    (`bitnami/postgresql@sha256:ba3a722c...`, the 2026-12-12 `latest` build) instead of the
    subchart's mutable `:latest` tag. Set `db.deployStandalone: false` to use an external database instead.
*   **Optional bundled Redis** (Bitnami chart `27.0.12`, `litellm-redis`), off by default. Enable
    `redis.enabled: true` for multiple replicas or shared rate-limit/spend state.
*   **Generated secrets**: the master key (`litellm-masterkey`), the at-rest salt key (`litellm-salt-key`),
    and the database credentials (`litellm-dbcredentials`) are generated with random values on first install
    and kept across upgrades. No credentials are committed in `values.yaml`.
*   **SSO gate** (optional, **off by default**): `ezua.authorizationPolicy.enabled: true` adds a full-host
    oauth2-proxy Istio `AuthorizationPolicy` (selector `istio: ingressgateway`, no `notPaths` carve-outs).
*   **Vendor labels** (`templates/kyverno.yaml`): the pre-install Kyverno `ClusterPolicy` adds
    `hpe-ezua/type: vendor-service` and `hpe-ezua/app: litellm` to Deployments, Services and Pods; migration
    Job pods are excluded so the platform scheduler policy cannot rewrite their `schedulerName`.
*   **CA trust**: the platform `ezaf-root-ca` ConfigMap is mounted at `/etc/ssl/certs/ca-certificates.crt`
    and exported as `REQUESTS_CA_BUNDLE` / `SSL_CERT_FILE` (plus `AIOHTTP_CLIENT_SESSION_SSL`) on the proxy,
    and mounted on the migration Job. `ezua.selfSignedCert: true` enables the cert-copy Kyverno policy.

## Prerequisites

*   **A model endpoint.** Either define models statically in
    `gateway.config.proxy_config.model_list` (in `values.yaml`) or add them live from the Admin UI
    (the default `STORE_MODEL_IN_DB=True` allows that; models added in the UI are stored in the database).
*   **Database.** Bundled by default. For an external PostgreSQL, set `db.deployStandalone: false` and
    `database.writer.{host,dbname,passwordSecret}` (see below).
*   **Root CA trust bundle (self-signed clusters).** The chart mounts ConfigMap `ezaf-root-ca` by default,
    so the bundle must exist in the namespace. This is a one-time cluster step; see
    [PCAI with self-signed certificates](#pcai-with-self-signed-certificates).
*   **Kubectl access** to read the generated Secrets (or to change the admin login).

## Install on PCAI

Import the package `litellm-1.0.0-v1.114.2.tgz` through AI Essentials, or install the directory/chart
with Helm. With the shipped defaults no extra values are required for a working bundled-PostgreSQL monolith
install; `ezua.virtualService.endpoint` defaults to `litellm.${DOMAIN_NAME}`.

```bash
# Plain Helm equivalent (release name does not change resource names: fullnameOverride is "litellm")
helm install litellm ./litellm-1.0.0-v1.114.2 -n litellm --create-namespace
```

Resource names are fixed by default so documentation and the VirtualService do not depend on the release
name: Deployment/Service `litellm`, migration Job `litellm-migrations`, ConfigMap `litellm-config`,
Secrets `litellm-masterkey`, `litellm-salt-key`, `litellm-dbcredentials`, PostgreSQL
`litellm-postgresql`, Redis (if enabled) `litellm-redis`. Set `fullnameOverride` only if you need
distinct names; the bundled datastore names (`litellm-postgresql`, `litellm-dbcredentials`,
`litellm-redis`) are fixed values and one bundled database is expected per namespace.

## How to access

1.  Open the framework from AI Essentials (the "Open" button goes to `https://litellm.${DOMAIN_NAME}/`,
    which the VirtualService redirects to `/ui/`), or port-forward while testing:
    `kubectl -n <namespace> port-forward svc/litellm 4000:4000`, then open `http://localhost:4000/ui/`.
2.  Log in to the Admin UI. **Username `admin`; password is the master key** unless you override
    `UI_USERNAME` / `UI_PASSWORD` (LiteLLM 1.114.2 falls back to the master key as the admin password when
    `UI_PASSWORD` is not set).
3.  Read the master key from the generated Secret:

```bash
kubectl -n <namespace> get secret litellm-masterkey \
  -o jsonpath='{.data.master-key}' | base64 -d
```

The key is `sk-...`. Use it as `Authorization: Bearer <master-key>` for the management API and to mint
virtual keys, or set an existing Secret with `masterKey.generate: false` and `masterKey.secretName`
(key `master-key`, or set `masterKey.secretKey`).

Other generated credentials:

```bash
# At-rest salt for stored provider credentials / MCP secrets. Never rotate after storing credentials.
kubectl -n <namespace> get secret litellm-salt-key -o jsonpath='{.data.salt-key}' | base64 -d

# Bundled PostgreSQL custom-user password (user litellm, database litellm).
kubectl -n <namespace> get secret litellm-dbcredentials -o jsonpath='{.data.password}' | base64 -d
```

**SSO gate decision.** By default the VirtualService host is **not** gated by oauth2-proxy: the Admin UI is
protected only by the LiteLLM login above, and `/v1/*` API calls need a virtual key or the master key.
Set `ezua.authorizationPolicy.enabled: true` to put the platform SSO gate in front of the **whole host**
(no path carve-outs). When the gate is on, external API clients must authenticate through oauth2-proxy;
in-cluster callers such as Open WebUI, Langfuse or Langflow should use the Service URL
`http://litellm.<namespace>.svc.cluster.local:4000`, which bypasses the Istio gateway.
A separate un-gated API-only hostname is deliberately not implemented (see `porting.md`).

**API base URLs.**
*   External: `https://litellm.${DOMAIN_NAME}/v1` (when the gate is off, or with an oauth2-proxy token).
*   In-cluster: `http://litellm.<namespace>.svc.cluster.local:4000/v1` (also works with the gate on).

## Configuring models

Static models live under `gateway.config.proxy_config.model_list` in `values.yaml` and are rendered into
ConfigMap `litellm-config` (mounted at `/app/config/config.yaml`). Example MLIS/vLLM endpoint:

```yaml
gateway:
  config:
    proxy_config:
      model_list:
        - model_name: PCAI-Llama-3.2-1B-Instruct
          litellm_params:
            model: hosted_vllm/meta/llama-3.2-1b-instruct
            api_base: https://llama-32-1b-instruct.project-user-example.serving.<domain>/
            api_key: os.environ/MLIS_ENDPOINT_TOKEN
```

Provide the token as an env var via a Secret (recommended) rather than inline:

```yaml
gateway:
  extraEnv:
    - name: MLIS_ENDPOINT_TOKEN
      valueFrom:
        secretKeyRef:
          name: litellm-provider-keys
          key: mlis-endpoint-token
```

Models can also be added, edited and deleted live from the Admin UI because `gateway.extraEnv` sets
`STORE_MODEL_IN_DB=True` by default. Their provider credentials are encrypted in the database with
`LITELLM_SALT_KEY` (the generated `litellm-salt-key` Secret); back up that Secret and never rotate it
unless you re-enter the credentials.

## Langfuse observability

The old chart enabled Langfuse callbacks with placeholder keys. The new default keeps the callbacks
commented out so nothing is exported until you configure it:

1. Create a Secret with `langfuse-public-key` / `langfuse-secret-key` (and optionally `langfuse-host`).
2. Add `LANGFUSE_HOST`, `LANGFUSE_PUBLIC_KEY` and `LANGFUSE_SECRET_KEY` to `gateway.extraEnv` using
    `valueFrom.secretKeyRef` (host is not secret and may be a literal, e.g.
    `http://langfuse-web.langfuse.svc.cluster.local:3000`).
3. Uncomment `success_callback` / `failure_callback` in
    `gateway.config.proxy_config.litellm_settings`:

```yaml
      litellm_settings:
        success_callback: ["langfuse"]
        failure_callback: ["langfuse"]
        turn_off_message_logging: false   # true = do not send prompt/response bodies to callbacks
        langfuse_default_tags: ["cache_hit", "proxy_base_url", "user_api_key_alias", "user_api_key_user_id", "user_api_key_team_alias"]
```

The CA trust mount means the proxy trusts in-cluster/platform TLS endpoints (including Langfuse) without
extra configuration.

## Users, keys and header mapping

*   Users are created by an admin in the Admin UI (or `POST /user/new` with the master key). The built-in
    SSO/JIT provisioning of LiteLLM is **not** configured by this chart; the PCAI gate is oauth2-proxy in
    front of the host, and the LiteLLM login remains the application login.
*   To pin the admin login instead of using the master key, add `UI_USERNAME` / `UI_PASSWORD` to
    `gateway.extraEnv` (prefer `valueFrom.secretKeyRef` for the password). No default password is shipped.
*   The old chart's `general_settings.user_header_mappings` (trusting `X-OpenWebUI-User-Email` together with
    `use_x_forwarded_for: true`) was removed: any client able to reach the proxy could spoof that header.
    If you need Open WebUI user identity mapping, add it back only behind a trusted proxy that overwrites
    the header, and verify the mapping semantics on 1.114.2 first.

## PCAI with self-signed certificates

When PCAI uses self-signed certificates, the proxy must trust the platform root CA to call MLIS and other
in-cluster HTTPS endpoints.

### Edit the trust bundle (once per cluster)

If earlier framework imports already created the bundle, skip this. Ensure `useDefaultCAs: true` is present
in the bundle spec so standard public CAs are collected together with the cluster CA:

```bash
kubectl edit bundle ezaf-root-ca
```

```yaml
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

Once saved, the `ezaf-root-ca` ConfigMap is updated in every namespace. The chart mounts
`ezaf-root-ca.crt` at `/etc/ssl/certs/ca-certificates.crt` on the proxy and migration Job and sets
`REQUESTS_CA_BUNDLE` / `SSL_CERT_FILE` (the proxy also gets `AIOHTTP_CLIENT_SESSION_SSL`).
The mount is not optional: a namespace without the `ezaf-root-ca` ConfigMap leaves the pod waiting for
its volume.

To also clone the platform ingress certificate into the namespace (BYOA Appendix D), set
`ezua.selfSignedCert: true`; the chart then installs the `clone-and-sync-ingress-cert-to-<ns>-namespace`
Kyverno `ClusterPolicy` (clones `istio-system/ingress-cert` to `platform-ingress-cert`).

## Migrating from the old PCAI chart (0.4.12 / v1.83.14-stable)

The upstream project replaced the single-Deployment `litellm-helm` chart with a new chart and changed the
image to `ghcr.io/berriai/litellm`. The PCAI port keeps the old deployment shape (one monolith Service, one
bundled PostgreSQL, `/ui/` Admin UI, same VirtualService behaviour) but the values structure changed.
Full step-by-step notes and a values mapping table are in the [chart README](litellm-1.0.0-v1.114.2/README.md)
and [`porting.md`](porting.md). Summary:

| Old value | New value |
|---|---|
| (single Deployment) | `monolith.enabled: true` (already the PCAI default) |
| `image.repository: ghcr.io/berriai/litellm-database` | `image.repository: ghcr.io/berriai/litellm` (tag `v1.114.2`) |
| `proxy_config.*` | `gateway.config.proxy_config.*` |
| `envVars: {...}` | `gateway.extraEnv: [{name, value|valueFrom}, ...]` |
| `extraEnvVars: {...}` | `gateway.extraEnv` entries |
| `replicaCount` / `autoscaling.*` | `gateway.replicaCount` / `gateway.hpa.*` |
| `service.*` (port 4000) | `gateway.service.*` |
| `resources`, probes, `volumes`, `volumeMounts` | `gateway.resources`, `gateway.*Probe`, `gateway.volumes`, `gateway.volumeMounts` |
| `masterkey` / `masterkeySecretName` / `masterkeySecretKey` | `masterKey.generate: true` (default, generated `litellm-masterkey`) or `masterKey.secretName` / `masterKey.secretKey` |
| committed `LITELLM_SALT_KEY` in `envVars` | generated `saltKey` Secret (`litellm-salt-key`, env `LITELLM_SALT_KEY`); reuse the old value for an existing DB, then rotate |
| `db.deployStandalone: true` + `postgresql.*` passwords | same key `db.deployStandalone: true`; credentials generated into `litellm-dbcredentials` (`postgresql.auth.existingSecret: litellm-dbcredentials`) |
| `db.useExisting: true` + `db.endpoint`/`db.database`/`db.secret.*` | `db.deployStandalone: false` + `database.writer.{host,dbname,passwordSecret.name,...}` |
| `redis.enabled: true` (bundled) | same `redis.enabled: true`; Redis password is generated by the subchart into `litellm-redis` |
| `ezua.*` (endpoint/gateway) | unchanged `ezua.virtualService.*`, plus optional `ezua.authorizationPolicy` (off by default) and `ezua.vendorLabels` |
| `migrationJob.enabled: false` (pod self-migration) | `migrationJob.enabled: true` default; set false to go back to proxy self-migration (single replica only) |
| `UI_USERNAME` / `UI_PASSWORD` defaults | removed; admin login uses the master key unless you set them in `gateway.extraEnv` |
| `user_header_mappings` / `use_x_forwarded_for` | removed from defaults; see "Users, keys and header mapping" |

**Secrets and data on upgrade.** Do not expect an in-place Helm upgrade of the old release to preserve the
bundled database: the chart name, release resources and bundled PostgreSQL Service/PVC names changed.
For a fresh install the new chart creates a new database and secrets. To keep existing virtual keys,
users, spend data or stored models, either:

1.  **Reuse the old PostgreSQL as an external database**: set `db.deployStandalone: false` and
    `database.writer.host` to the old Service (e.g. `<old-release>-postgresql`), with
    `database.writer.passwordSecret` pointing at a Secret holding the old username/password. Keep the
    old master key and salt (below) so existing keys and stored credentials stay readable.
2.  **Fresh bundled database**: re-enter models and re-create users/keys after install.

**Master key:** the new chart stores the key under `master-key` in `litellm-masterkey` (the old Secret was
`<old-fullname>-masterkey` with data key `masterkey`). To keep existing virtual keys valid, copy the old
value into a Secret you own and set `masterKey.generate: false`, `masterKey.secretName: <that-secret>`,
`masterKey.secretKey: master-key` (or set `masterKey.secretKey: masterkey` to read the old field directly):

```bash
OLD_MASTER_KEY="$(kubectl -n <namespace> get secret <old-fullname>-masterkey -o jsonpath='{.data.masterkey}' | base64 -d)"
kubectl -n <namespace> create secret generic litellm-master-key \
  --from-literal=master-key="$OLD_MASTER_KEY"
unset OLD_MASTER_KEY
```

**Salt key:** the old chart committed `LITELLM_SALT_KEY`. If you reuse an old database that has encrypted
provider credentials, create a Secret with the old salt value and set `saltKey.generate: false`,
`saltKey.secretName`, until credentials are re-entered; then rotate the salt and re-enter them. Rotating
the salt makes previously stored credentials unreadable.

**Old directories removed:** the 0.4.10 / 0.4.12 chart directories and tarballs were removed from this
folder when the new port landed.

## Known issue: migration Job may get stuck during install/upgrade

During install or upgrade the chart runs a Prisma migration Job (`litellm-migrations`). On PCAI clusters
the platform Kyverno policy `assign-custom-scheduler-for-ezua-user-vendor-pods` can rewrite the immutable
`spec.schedulerName` on vendor-labelled pods during Job cleanup, leaving the Job at `0/1` even though the
migration pod completed and blocking the rollout.

The PCAI Kyverno policy now **excludes migration Job pods** from the vendor labels
(`app.kubernetes.io/component: migrations`), which avoids the trigger on clusters where that platform
policy selects only `hpe-ezua/*`-labelled pods. If you still hit a stuck Job, run the recovery script from a
machine with root `kubectl` access:

```bash
#!/usr/bin/env bash
set -euo pipefail
NAMESPACE="${1:?Pass the litellm namespace as the first argument}"
kubectl -n "$NAMESPACE" delete job litellm-migrations
fuser -k 8005/tcp 2>/dev/null || true
kubectl proxy --port=8005 &
PROXY_PID=$!
trap 'kill "$PROXY_PID" 2>/dev/null || true' EXIT
sleep 2
for pod in $(kubectl get pods -n "$NAMESPACE" -l job-name=litellm-migrations -o name | cut -d/ -f2); do
  echo "Wiping finalizers for $pod via the status subresource..."
  kubectl get pod "$pod" -n "$NAMESPACE" -o json \
    | jq 'del(.metadata.finalizers)' \
    | curl -sS -X PUT "http://localhost:8005/api/v1/namespaces/${NAMESPACE}/pods/${pod}/status" \
        -H "Content-Type: application/json" -d @-
done
```

On a fresh install the Job is a Helm `post-install,post-upgrade` hook because the bundled PostgreSQL is
created alongside the release (with an external database it stays `pre-install,pre-upgrade`). If
`migrationJob.enabled: false`, the proxy migrates on startup instead; that is only suitable for a single
replica.

## Verification and further reading

*   [`litellm-1.0.0-v1.114.2/README.md`](litellm-1.0.0-v1.114.2/README.md) — chart values reference,
    componentized/monolith layout and upstream migration table.
*   [`porting.md`](porting.md) — porting decisions, hardening changes, security rationale and the exact
    verification commands/results (helm lint, helm template variants, credential grep).
*   `helm lint litellm-1.0.0-v1.114.2` and `helm template litellm litellm-1.0.0-v1.114.2` are the
    quickest local checks.
