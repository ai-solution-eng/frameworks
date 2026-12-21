# Apache Pulsar - PCAI / EZUA framework chart

Apache Pulsar chart `4.0.1` (Chart.yaml `appVersion: 4.0.4`; the default image tag
is pinned to Pulsar **4.0.14**) packaged for the HPE Private Cloud AI / AI Essentials
framework catalogue, based on the upstream Apache Pulsar Helm chart `4.0.1`.

| Path | Purpose |
|---|---|
| `4.0.1/` | Helm chart source (`Chart.yaml`: name `pulsar`, version `4.0.1`, appVersion `4.0.4`) |
| `pulsar-4.0.1.tgz` | Packaged chart imported through the EZUA / BYOA flow (rebuilt from `4.0.1/`) |
| `logo.png` | Tile logo |
| `README.md` | This operator note |

## What the chart deploys (default values)

`components` in `4.0.1/values.yaml`:

| Component | Default | Kubernetes workload | Replicas |
|---|---|---|---|
| `zookeeper` | on | StatefulSet `<release>-zookeeper` | 3 |
| `bookkeeper` | on | StatefulSet `<release>-bookie` | 4 |
| `autorecovery` | on | StatefulSet `<release>-recovery` | 1 |
| `broker` | on | StatefulSet `<release>-broker` | 3 |
| `proxy` | on | StatefulSet `<release>-proxy` | 3 |
| `toolset` | on | StatefulSet `<release>-toolset` | 1 |
| `pulsar_manager` | **off** | StatefulSet + init Job + Services + Secret + endpoint (only when enabled) | 1 |
| `functions` | off | -- | -- |
| `oxia` | off | -- | -- |

Also rendered by default:

- Init Jobs `<release>-bookie-init` and `<release>-pulsar-init` (plus
  `<release>-pulsar-manager-init` only when the manager is enabled).
- In-cluster metrics/monitoring via the bundled `victoria-metrics-k8s-stack`
  subchart (`victoria-metrics-k8s-stack.enabled: true`): VMSingle (50Gi),
  VMAgent, victoria-metrics-operator, kube-state-metrics, Grafana (5Gi, Pulsar
  dashboards) and the `VM*` scrape/rule resources. Disable the whole stack with
  `--set victoria-metrics-k8s-stack.enabled=false` if an external monitoring
  stack is used.
- Storage: persistent volumes use the PCAI StorageClass `gl4f-filesystem`
  (ZooKeeper data 20Gi; pulsar-manager data 128Mi when enabled; PVCs are created
  by the operator's VMSingle/Grafana too).
- Services are `ClusterIP` by default. The Pulsar binary protocol (brokers/proxy)
  is **not** exposed through HTTP ingress; the only web endpoint is the
  pulsar-manager VirtualService, and only while the manager is enabled.
- Upstream warning (see `4.0.1/templates/NOTES.txt`): the Pulsar proxy is not
  designed for direct public internet exposure; keep it inside the cluster.

## Security posture

### pulsar-manager is OFF by default

`components.pulsar_manager: false`.

The manager is the only component in this chart that runs an upstream HTTP UI.
The only upstream image, `apachepulsar/pulsar-manager:v0.4.0` (latest upstream
tag, May 2023; upstream is inactive/abandoned), scans with **113 CRITICAL**
findings in the 2026-12-10 chart-CVE scan
(`pcai-solutions/frameworks_scan.md`), including three KEV-listed CVEs:

- `CVE-2022-22965` Spring4Shell (Spring Framework 5.0.6 / Boot 2.0.2 in the image)
- `CVE-2020-1938` Ghostcat (Tomcat 8.5.31)
- `CVE-2025-24813` Tomcat (tomcat-embed-core 8.5.31)

The chart also previously defaulted `pulsar_manager.admin.ui_password` and
`db_password` to the literal `password`. Because `components.pulsar_manager` is
`false`, a default install renders **no** pulsar-manager StatefulSet, init Job,
Service, ConfigMap, Secret or image, and **no** VirtualService / AuthorizationPolicy
(the chart then exposes no HTTP endpoint at all). The rest of the Pulsar cluster
renders normally.

### Enabling pulsar-manager safely (only with a patched image + SSO)

Do not enable the stock `apachepulsar/pulsar-manager:v0.4.0` image. Build or
obtain a patched pulsar-manager image (Spring Boot/Tomcat/Spring libraries
updated) or your own maintained image, and keep the gateway SSO gate enabled:

```yaml
components:
  pulsar_manager: true

images:
  pulsar_manager:
    repository: <your-registry>/pulsar-manager
    tag: <patched-tag>

ezua:
  virtualService:
    endpoint: "pulsar-manager.${DOMAIN_NAME}"   # or pulsar-manager.example.com
    istioGateway: "istio-system/ezaf-gateway"
  authorizationPolicy:
    enabled: true                               # default true
    namespace: "istio-system"
    providerName: "oauth2-proxy"                # MUST stay oauth2-proxy
    matchLabels:
      istio: "ingressgateway"                   # live gateway pods: istio=ingressgateway
```

Dry-run check before deploying:

```bash
helm template pulsar 4.0.1 --kube-version 1.32.5 \
  --set components.pulsar_manager=true \
  --set images.pulsar_manager.repository=<your-registry>/pulsar-manager \
  --set images.pulsar_manager.tag=<patched-tag> \
  --set ezua.virtualService.endpoint=pulsar.example.com | \
  grep -E 'kind: (VirtualService|AuthorizationPolicy)|pulsar-manager:'
```

What gets rendered only when the manager is enabled:

- `VirtualService` `<release>-pulsar-manager` (gateway `istio-system/ezaf-gateway`,
  host `ezua.virtualService.endpoint` -> `<release>-pulsar-manager.<ns>.svc:9527`).
- `AuthorizationPolicy` `<release>-pulsar-auth-policy-<ns>` in `istio-system`
  (only when `ezua.authorizationPolicy.enabled` is true):
  - `action: CUSTOM`, `provider.name: oauth2-proxy`
  - `selector.matchLabels: {istio: ingressgateway}` - the live ingress gateway pods
    are labelled `app=istio-ingressgateway,istio=ingressgateway`
  - `rules[].to[].operation.hosts`: `ezua.virtualService.endpoint` (whole-host gate,
    no `notPaths` carve-out)
  - `providerName` is validated: any value other than `oauth2-proxy` fails the
    render, because Istio allows only one CUSTOM provider per workload and all PCAI
    tiles on the shared gateway use `oauth2-proxy`; a different provider would make
    the gateway deny all traffic ("RBAC: access denied").
- Manager StatefulSet/init Job/Services/ConfigMap and the credentials Secret.
- The optional manager Ingress (`pulsar_manager.ingress.enabled`, default false) is
  gated on `components.pulsar_manager` too, so a disabled manager cannot leave a
  dangling Ingress.

Do not set `ezua.authorizationPolicy.enabled=false` while the manager is exposed:
that leaves the endpoint reachable without the gateway SSO gate.

### Credentials: no default passwords

`pulsar_manager.admin.ui_password` and `db_password` default to `""`.
`templates/pulsar-manager-admin-secret.yaml` then generates a random 32-character
value per key with `randAlphaNum 32` into Secret
`<release>-pulsar-manager-secret` (keys `UI_USERNAME`, `UI_PASSWORD`,
`DB_USERNAME`, `DB_PASSWORD`). The Secret is annotated
`helm.sh/resource-policy: keep` and the template `lookup`s the existing Secret on
upgrade, so generated values are preserved across `helm upgrade`s. Usernames stay
`pulsar` by default (`ui_username` / `db_username`).

Read the generated credentials (release namespace):

```bash
kubectl -n <namespace> get secret -l component=pulsar-manager \
  -o=jsonpath='{.items[0].data.UI_PASSWORD}' | base64 -d; echo
kubectl -n <namespace> get secret -l component=pulsar-manager \
  -o=jsonpath='{.items[0].data.DB_PASSWORD}' | base64 -d; echo
```

Note: `helm template` has no cluster to `lookup`, so every local template render
generates a new random password. On a real install the Secret is created with the
rendered values and reused by the lookup on later upgrades.

Instead of generated values you can point the chart at your own Secret:
`pulsar_manager.admin.existingSecret: <secret>` with the four keys above (the chart
then does not create the Secret). Setting `ui_password`/`db_password` to a literal
still works but is discouraged - never commit real passwords to values files.

### Other credential / auth defaults (reviewed, unchanged)

- `auth.authentication.enabled: false` and `auth.authorization.enabled: false`
  (upstream defaults): Pulsar broker/proxy authentication is off. Brokers and proxy
  are `ClusterIP` only; enable JWT auth and TLS before exposing Pulsar to untrusted
  networks. Broker JWT token Secrets are not hardcoded in values and are only
  mounted when authentication is enabled (operator-supplied).
- `templates/keytool.yaml` generates a random PKCS12 store password at runtime
  (`/dev/urandom`) when TLS is enabled; TLS is off by default (`tls.enabled: false`).
- Grafana: `victoria-metrics-k8s-stack.grafana.adminPassword` is empty, so the
  Grafana subchart generates a random admin password (read with
  `kubectl get secret -l app.kubernetes.io/name=grafana -o=jsonpath='{.items[0].data.admin-password}' | base64 -d`).
- No other hardcoded default passwords were found in `pulsar/4.0.1/values.yaml`.

### Residual risk / image tags

- `defaultPulsarImageTag` is pinned to **`4.0.14`** (latest 4.0.x LTS patch,
  pushed 2026-10-05) instead of the chart appVersion `4.0.4`. In the 2026-12-10
  scan `apachepulsar/pulsar-all:4.0.4` had **12 CRITICAL** findings (incl. KEV
  `CVE-2026-111497`, brotli-libs 1.1.0-r2); 4.0.14 is a same-line patch expected
  to clear them - re-scan to confirm. Override with
  `--set defaultPulsarImageTag=<tag>` or per-component `images.<component>.tag`.
- The bundled monitoring subchart images (Grafana 11.5.1, k8s-sidecar 1.30.0,
  curl 8.9.1, kube-state-metrics 2.14.0, victoria-metrics-operator 0.53.0)
  account for **15** CRITICAL findings in the default render. They come from the
  vendored `4.0.1/charts/victoria-metrics-k8s-stack` subchart; pin newer tags in
  `victoria-metrics-k8s-stack.*` values or disable the stack
  (`victoria-metrics-k8s-stack.enabled=false`). The subchart's Grafana Helm test
  hook (`docker.io/bats/bats:v1.4.1`, 1 critical) is disabled by default
  (`victoria-metrics-k8s-stack.grafana.testFramework.enabled: false`).
- With the manager disabled and the Grafana test hook off, the default render
  drops from **141** scanned findings to **27** rows: 12 are on the old
  `pulsar-all:4.0.4` tag (expected to clear with the 4.0.14 pin; the `bats`
  test-hook row is already removed by `testFramework.enabled=false`), and the
  remaining 15 are the monitoring-stack images above. Manager-off alone leaves
  28 rows (12 + 1 bats + 15). Re-scan to confirm the new `pulsar-all:4.0.14`
  tag is clean.
- `pulsar_manager` image override: `images.pulsar_manager.repository` /
  `images.pulsar_manager.tag` (defaults `apachepulsar/pulsar-manager` / `v0.4.0`).

## Packaging and verification

Run from the `frameworks/` repository root (Helm v4.3.0; wrap with `timeout` in CI):

```bash
helm lint pulsar/4.0.1 --kube-version 1.32.5
helm template pulsar pulsar/4.0.1 --kube-version 1.32.5 > /tmp/pulsar-default.yaml
helm package pulsar/4.0.1 -d pulsar/     # writes pulsar/pulsar-4.0.1.tgz
helm template pulsar pulsar/pulsar-4.0.1.tgz --kube-version 1.32.5
```

- The archive top-level directory is `pulsar/`; keep `pulsar/pulsar-4.0.1.tgz`
  in sync with `pulsar/4.0.1/` whenever chart source changes.
- `Chart.yaml` `version`/`appVersion` are managed by the repo release process
  (`helm-p` / `automation.sh` on the host); do not hand-bump them for source edits.

Quick verification matrix:

| Command | Expected |
|---|---|
| `helm template pulsar 4.0.1` (default) | 0 `VirtualService`, 0 `AuthorizationPolicy`, no `pulsar-manager` image/StatefulSet/init Job/Secret; broker/bookie/zookeeper/proxy/toolset/monitoring render |
| `--set components.pulsar_manager=true` | manager StatefulSet + init Job + Services + Secret; 1 `VirtualService`; 1 `AuthorizationPolicy` (`provider: oauth2-proxy`, selector `istio: ingressgateway`, host = endpoint); Secret `UI_PASSWORD`/`DB_PASSWORD` are random 32-char, not `password` |
| `--set components.pulsar_manager=true --set ezua.virtualService.endpoint=pulsar.example.com` | VS host and AuthorizationPolicy host both `pulsar.example.com` |
| `--set components.pulsar_manager=true --set ezua.authorizationPolicy.enabled=false` | VS renders, AuthorizationPolicy does not (not recommended) |
| `--set components.pulsar_manager=true --set ezua.authorizationPolicy.providerName=foo` | render fails with provider validation error |
