# Porting the OpenCost Helm chart to HPE Private Cloud AI (AI Essentials)

This document records how the upstream OpenCost Helm chart was adapted so it can be
imported as a framework tile in HPE AI Essentials on Private Cloud AI (PCAI), and what
was found on the target cluster that shaped the configuration. It covers every change,
how to build and import the chart, the on-prem rate card, and how to troubleshoot an
import that does not come up.

| | |
|---|---|
| Upstream repo | https://github.com/opencost/opencost-helm-chart |
| Chart artifact used | `https://github.com/opencost/opencost-helm-chart/releases/download/opencost-2.5.35/opencost-2.5.35.tgz` |
| Upstream chart / app version | `2.5.35` / `1.121.5` |
| Ported chart / app version | `2.5.35-pcai.1` / `1.121.5` (see §5.1) |
| Integration method | Manual (VirtualService + AuthorizationPolicy + `hpe-ezua` labels) |
| Target cluster | PCAI, domain `pcai-se-ai-application.hst.rdlabs.hpecorp.net` |

---

## 1. What OpenCost is and how it runs

OpenCost is a CNCF cost-monitoring tool for Kubernetes. It is a **cost allocator, not a
meter**: it reads metrics from an existing Prometheus, multiplies resource quantities by a
rate card, and returns cost broken down by cluster / node / namespace / controller / pod /
container / label.

It ships as **one Deployment with two containers**:

| Container | Port | Purpose |
|---|---|---|
| exporter (cost model) | 9003 | the `/allocation` API and the Prometheus `/metrics` endpoint |
| UI (nginx) | 9090 | the web UI, proxying the API |

Plus, from the chart: a ClusterRole/ClusterRoleBinding (read-only, cluster-wide), a
ServiceAccount, a Service, and optionally a ConfigMap holding the custom pricing model.

**It has a hard dependency on Prometheus** and does not scrape nodes itself. It queries
Prometheus over HTTP; the endpoint is passed as `PROMETHEUS_SERVER_ENDPOINT`. The required
metric families come from node-exporter and kube-state-metrics.

---

## 2. Cluster findings that shaped this port

Read on the target cluster on 2026-12-08 (read-only: `kubectl get` only, nothing created).

| Finding | Value | Consequence |
|---|---|---|
| Prometheus present | kube-prometheus-stack, release `kubeprom`, namespace `prometheus`, age 353d | reuse it; do not install a second one |
| Query endpoint | `kubeprom-prometheus.prometheus.svc.cluster.local:9090` | `prometheus.internal.*` values below |
| Retention | `--storage.tsdb.retention.time=60d`, `--storage.tsdb.retention.size=2376GB` | 60 days of cost history is the ceiling; monthly reports are fine, quarterly are not |
| kube-state-metrics | `prometheus-kube-state-metrics:8080` | satisfies the `kube_*` metrics OpenCost needs |
| node-exporter | `prometheus-prometheus-node-exporter:9100` | satisfies the `node_*` metrics OpenCost needs |
| Ingress gateway | `istio-system/ezaf-gateway` (standard across the cluster; one outlier uses `anywhere-gw`) | `ezua.virtualService.istioGateway` |
| Hostname pattern | `<app>.pcai-se-ai-application.hst.rdlabs.hpecorp.net` | `ezua.virtualService.endpoint` |
| Default StorageClass | `gl4f-filesystem` (VAST CSI) | leave `storageClassName` empty to use it |
| Cluster capacity | 699.6 cores, 6,122 GiB RAM, **16 GPUs** across 5 nodes | drives the rate card — see §6.1 |
| Existing OpenCost/Kubecost | none | greenfield install |

The `--data.retention=120h` line seen in `kubectl get sts -o yaml` belongs to **alertmanager**,
not Prometheus — do not read it as Prometheus retention.

---

## 3. Why the manual method and not AutoHelm

The HPE doc recommends `ezua.autoHelm: true` for simple charts, but notes it works best with
**a single service on port 80**. OpenCost's UI is on **9090** and it exposes a second port
(9003) for the API, so the manual method was used: the chart ships its own VirtualService and
AuthorizationPolicy and applies the `hpe-ezua` labels itself.

---

## 4. Summary of changes

| # | File | Change | Required by PCAI? |
|---|---|---|---|
| 1 | `Chart.yaml` | Description | Housekeeping |
| 2 | `templates/_hpe-ezua.tpl` | **New** `hpe-ezua.labels` helper | Yes |
| 3 | `templates/deployment.yaml` | `hpe-ezua` labels on Deployment + pod template | Yes |
| 4 | `templates/ezua/virtualService.yaml` | **New** Istio VirtualService | Yes |
| 5 | `templates/ezua/authpolicy.yaml` | **New** Istio AuthorizationPolicy (SSO) | Yes |
| 6 | `values.yaml` | New `ezua` section with `${DOMAIN_NAME}` | Yes |
| 7 | `values.yaml` | `resources.limits.cpu` on both containers | Yes (EzLicense) |
| 8 | `values.yaml` | `prometheus.internal.*` pointed at `kubeprom-prometheus` | Yes |
| 9 | `values.yaml` | `customPricing.enabled: true` + on-prem rate card | Yes (on-prem) |
| 10 | `values.yaml` | `exporter.defaultClusterId: pcai-se` | Functional |
| 11 | `values.yaml` | `metrics.serviceMonitor.enabled: true` | Optional (see §7) |
| 12 | `values.yaml` | `kubeStateMetrics.emitKsmV1Metrics: false` + `serviceMonitor.metricRelabelings` | Yes — avoids duplicate `kube_*` metrics |
| 13 | `values.yaml` | `ui.securityContext` pinned to `runAsUser: 1001 / runAsGroup: 1000` | Yes — namespaces that inject a pod-level UID |

Unchanged: the whole of `templates/` except `deployment.yaml`; `templates/ingress.yaml` is
**kept** because it is already gated behind `opencost.ui.ingress.enabled` (false), unlike
charts that ship an always-on Ingress. Nothing to delete.

---

## 5. Changes in detail

### 5.1 `Chart.yaml`

`description` set for the PCAI framework tile; `version` is `2.5.35-pcai.1` (upstream 2.5.35
plus the re-import suffix). The chart folder keeps the upstream name `opencost-2.5.35/`.

> **ChartMuseum will not overwrite an existing version.** Every re-import after a change needs
> a version bump — e.g. `2.5.35-pcai.2`, or move to `2.5.36` on the next upstream release.

### 5.2 New `templates/_hpe-ezua.tpl`

```yaml
{{- define "hpe-ezua.labels" -}}
hpe-ezua/app: {{ .Release.Name }}
hpe-ezua/type: vendor-service
{{- end }}
```

- `hpe-ezua/app` — the EzAppConfig controller finds the app's pods with
  `hpe-ezua/app=<release>` to compute tile health.
- `hpe-ezua/type: vendor-service` — classifies the pods as an imported framework and enables
  resource-usage collection.

Without **both** labels the tile shows health `Unknown`.

### 5.3 `templates/deployment.yaml`

```diff
   labels: {{- include "opencost.labels" . | nindent 4 }}
+  labels:
+    {{- include "opencost.labels" . | nindent 4 }}
+    {{- include "hpe-ezua.labels" . | nindent 4 }}
   annotations:

       labels:
         {{- include "opencost.selectorLabels" . | nindent 8 }}
+        {{- include "hpe-ezua.labels" . | nindent 8 }}
         {{- with .Values.podLabels }}
```

The labels go on the Deployment and on the pod template (the pod labels are what the
controller queries). They are deliberately **not** added to `selectorLabels`: a Deployment's
selector is immutable, so changing it would break `helm upgrade`.

### 5.4 New `templates/ezua/virtualService.yaml`

Routes the gateway to the **UI port (9090)**, not the API port:

```yaml
spec:
  gateways:
    - istio-system/ezaf-gateway
  hosts:
    - opencost.<domain>
  http:
    - match: [{ uri: { prefix: / } }]
      rewrite: { uri: / }
      route:
        - destination:
            host: opencost.opencost.svc.cluster.local
            port:
              number: 9090
```

The destination uses the same `opencost.fullname` / `opencost.namespace` helpers as
`service.yaml`, so the two always agree whatever the release name. `required` makes
`helm template` fail loudly if the `ezua` values are missing.

**The exporter API (9003) is deliberately not exposed.** Cost data is sensitive and the API
has no authentication of its own. Reach it from inside the cluster with
`kubectl port-forward svc/opencost 9003` or the `kubectl-cost` plugin.

### 5.5 New `templates/ezua/authpolicy.yaml`

A `CUSTOM` AuthorizationPolicy **in `istio-system`** that sends every request for the
OpenCost host through the platform `oauth2-proxy`, so users must sign in to PCAI (Keycloak)
to reach the tile.

**No Keycloak redirect URI is needed.** OpenCost does not speak OAuth2 itself, so gateway-level
SSO is the whole story — the Appendix E "direct SSO" flow in the BYOA guide does not apply.

### 5.6 `values.yaml` — new `ezua` section

```yaml
ezua:
  virtualService:
    enabled: true
    endpoint: 'opencost.${DOMAIN_NAME}'
    istioGateway: 'istio-system/ezaf-gateway'
  authorizationPolicy:
    enabled: true
    namespace: 'istio-system'
    providerName: 'oauth2-proxy'
    matchLabels:
      istio: 'ingressgateway'
```

`${DOMAIN_NAME}` is substituted by AI Essentials at import time, and only inside
`EzAppConfig.Spec.Values`. With plain `helm install` pass the real host yourself.

### 5.7 `values.yaml` — CPU limits

Upstream sets a **memory** limit on both containers but no CPU limit. PCAI's licensing
requires `resources.limits.cpu` on every pod it schedules, so:

| Container | requests | limits |
|---|---|---|
| exporter | `10m` / `55Mi` | `500m` / `1Gi` |
| ui | `10m` / `55Mi` | `200m` / `1Gi` |

These are small because OpenCost is a query layer: it holds no time series of its own, it
reads Prometheus. Raise them only if `/allocation` on a 30-day window is slow.

### 5.8 `values.yaml` — Prometheus endpoint

```yaml
opencost:
  prometheus:
    internal:
      enabled: true
      serviceName: kubeprom-prometheus
      namespaceName: prometheus
      port: 9090
```

This renders as:

```yaml
- name: PROMETHEUS_SERVER_ENDPOINT
  value: "http://kubeprom-prometheus.prometheus.svc.cluster.local:9090"
```

If that Prometheus sits behind basic auth or TLS, also set
`opencost.prometheus.username`/`password` (or `secret_name`) and `insecureSkipVerify`.
On the cluster as surveyed the endpoint was reachable without credentials from inside the
cluster, but this was **not** verified from a pod in the `opencost` namespace.

### 5.9 `values.yaml` — cluster id

`exporter.defaultClusterId: pcai-se` — used as the `cluster_id` label when Prometheus
metrics do not carry one.

---

## 6. The on-prem rate card

**This is the part that decides whether the numbers mean anything.**

On-prem there is no cloud billing API, so every dollar figure is
`max(request, usage) x a rate you type in`. If `customPricing.enabled` is left `false`,
OpenCost does not fail and does not report zero — **it silently prices the cluster at GCP
us-central1 list rates**. That is why custom pricing is enabled here.

### 6.1 Hardware basis — measured, not assumed

From `kubectl get nodes -o jsonpath=...` on 2026-12-08. These are **allocatable** values,
which is what OpenCost actually bills against, not nameplate capacity:

| Node | Count | CPU allocatable | Memory allocatable | GPUs |
|---|---|---|---|---|
| `pcai-se-ez-master0{1,2,3}` | 3 | 3.92 cores each | 27.7 GiB each | — |
| `pcai-se-scs0{4,5}` | 2 | 343.92 cores each | 3,019.6 GiB each | 8 each |
| **Total** | **5** | **699.6 cores** | **6,122 GiB** | **16** |

> An earlier revision of this document derived the rates from the "Medium G2" entry in
> `PCAI-Hardware-Specs-2.pptx` (128 cores / 1 TB / 4 GPUs per worker). **That does not
> describe this cluster.** The real workers carry roughly 2.7x the cores, 3x the RAM and 2x
> the GPUs. Everything below is derived from the measured allocatable above.

Storage is 62 TB usable on Alletra MP X10000.

### 6.2 Cost assumptions — REPLACE WITH REAL PROCUREMENT NUMBERS

These are **estimates, not quotes**. They are the only invented numbers in this document;
everything else is measured or read from upstream docs.

| Item | Assumed fully-loaded cost | Over | Hourly |
|---|---|---|---|
| AI worker node (8 GPU, 344c, 3,020 GiB) | $600,000 | 3 years (26,280 h) | $22.83 / node-h |
| Control node (3.92c, 27.7 GiB) | $20,000 | 3 years | $0.76 / node-h |
| Storage subsystem (62 TB usable) | $150,000 | 3 years | $5.71 / h |

Cost split within a node: AI worker 65% GPU / 20% CPU / 15% RAM; control node 85% CPU / 15% RAM.

### 6.3 Derivation

```
GPU     = 2 x 22.83 x 0.65                     = 29.68 /h / 16 GPUs       = $1.86    /GPU-h
CPU     = (2 x 22.83 x 0.20) + (3 x 0.76 x 0.85) = 11.07 /h / 699.6 cores = $0.0158  /core-h
RAM     = (2 x 22.83 x 0.15) + (3 x 0.76 x 0.15) =  7.19 /h / 6122 GiB    = $0.0012  /GiB-h
storage = 5.71 /h / 63488 GiB                                           = $0.00009 /GiB-h
```

As set in `values.yaml`: `CPU: 0.0158`, `RAM: 0.0012`, `GPU: 1.86`, `storage: '0.00009'`.

`spotCPU` / `spotRAM` are set equal to the on-demand rates because no `spotLabel` is
configured — they are inert today, but leaving them at different values is a trap for
whoever adds a spot label later. Keep `storage` quoted: unquoted, YAML renders it as `9e-05`
in the generated ConfigMap JSON. It parses, but it is needlessly odd-looking.

### 6.4 Why not just keep the GCP defaults

| Rate | OpenCost default (GCP us-central1) | This chart | Ratio |
|---|---|---|---|
| CPU / core-hour | 0.031611 | **0.0158** | 0.50x |
| RAM / GiB-hour | 0.004237 | **0.0012** | 0.28x |
| GPU / GPU-hour | 0.95 | **1.86** | 1.96x |
| storage / GiB-hour | 0.00005479452 | **0.00009** | 1.64x |

The defaults **under-price GPUs by half and over-price RAM by 3.5x**. On a GPU-heavy AI
cluster that is backwards: it makes memory-hungry sidecars look expensive and H200 training
look cheap. The shape of the rate card matters more than its absolute level, and the shape
above is the one that matches this hardware.

### 6.5 Sanity check against the first week of data

The first 7 days of allocation (read 2026-12-08) reported CPU $1,976.96, GPU $4,664.33,
RAM $796.52 and PV $147.89. Back-solving through the rate card gives an implied average
allocation, which must at least be physically possible:

| Resource | Implied allocation | Capacity | Utilisation |
|---|---|---|---|
| GPU | 13.9 GPUs | 16 | 87% |
| CPU | 406 cores | 699.6 | 58% |
| RAM | 2,789 GiB | 6,122 | 46% |

Three independent resources landing in a 46–87% band is the check that the card is at least
the right *shape*. It does **not** validate the level: a card twice as expensive would show
43% GPU utilisation and look equally plausible. Only real procurement figures settle that.

GPU is the only one of the four that cannot overcommit — it is an extended resource and is
strictly counted — so it is the one rate that can be checked against hardware.

### 6.6 Egress

`zoneNetworkEgress` / `regionNetworkEgress` / `internetNetworkEgress` are left at upstream
defaults (0.01 / 0.01 / 0.12). There is no cloud egress bill on-prem; set them to `0` if you
want network cost excluded entirely.

---
## 7. Prometheus scraping OpenCost back (optional)

OpenCost **generates** cost metrics (`node_cpu_hourly_cost`, `node_ram_hourly_cost`,
`container_cpu_allocation`, `pod_pvc_allocation`, `pv_hourly_cost`, ...) and serves them on
`:9003/metrics`. The project ships a Prometheus scrape job for them.

This is **not needed for `/allocation` to work** — OpenCost computes allocations from the
metrics it reads. It is needed only if you want cost metrics **queryable in Prometheus**
(Grafana panels, alerting, historical cost trends).

`metrics.serviceMonitor.enabled: true` is set, which creates a `ServiceMonitor` selecting the
`http` port. **Whether it is actually picked up depends on the platform Prometheus'
`serviceMonitorSelector`** — that is a platform-team question, not something this chart can
answer. If the `opencost` job never appears in Prometheus' target list, ask the platform team
to add `release: kubeprom` (or whatever label their selector requires) to
`opencost.metrics.serviceMonitor.additionalLabels`.

> `kubeStateMetrics.emitKsmV1Metrics` is pinned `false` and `serviceMonitor.metricRelabelings`
> drops the 11 `kube_*` families that kube-state-metrics already provides. Do not re-enable
> emission — duplicate `kube_*` series break alert rules that join on `kube_pod_labels`.

---

## 8. Final layout

```
opencost/
|-- logo.png                       # tile icon for the import screen
|-- porting.md                     # this file (outside the chart)
|-- opencost-2.5.35-pcai.1.tgz     # packaged chart, ready to import
`-- opencost-2.5.35/
    `-- opencost/                  # chart source
        |-- Chart.yaml             # modified
        |-- values.yaml            # modified
        `-- templates/
            |-- _hpe-ezua.tpl      # NEW
            |-- deployment.yaml    # modified
            `-- ezua/              # NEW
                |-- authpolicy.yaml
                `-- virtualService.yaml
```

`porting.md` lives **next to** the chart, not inside it, so it is never packaged into the
`.tar.gz` that gets uploaded to AI Essentials.

---

## 9. Rendered output

With `DOMAIN_NAME=pcai-se-ai-application.hst.rdlabs.hpecorp.net`, release and namespace
`opencost`:

| Kind | Name | Namespace |
|---|---|---|
| Deployment | `opencost` | opencost |
| Service (ClusterIP 9003, 9090) | `opencost` | opencost |
| ServiceAccount | `opencost` | opencost |
| ClusterRole / ClusterRoleBinding | `opencost` | cluster-scoped |
| ConfigMap | `custom-pricing-model` | opencost |
| ConfigMap | `opencost-ui-nginx-config` | opencost |
| ServiceMonitor | `opencost` | opencost |
| VirtualService | `opencost-opencost-virtual-service` | opencost |
| AuthorizationPolicy | `opencost-opencost-auth-policy` | **istio-system** |

Verify before importing:

```bash
helm lint ./opencost --set ezua.virtualService.endpoint=opencost.<your-domain>
helm template opencost ./opencost -n opencost \
  --set ezua.virtualService.endpoint=opencost.<your-domain> | grep -E 'kind:|hpe-ezua|number: 9090'
```

---

## 10. Build and package

From the directory containing `opencost-2.5.35/opencost`:

```bash
cd opencost-2.5.35
helm package ./opencost
mv opencost-2.5.35-pcai.1.tgz ../
cd ..
tar -tzf opencost-2.5.35-pcai.1.tgz | grep -E 'ezua/|_hpe-ezua.tpl'
tar -xzOf opencost-2.5.35-pcai.1.tgz opencost/values.yaml | grep -A4 '^ezua'
```

---

## 11. Importing into AI Essentials

1. **Tools & Frameworks** -> **Import Framework**.
2. Name `opencost`, add a description.
3. Upload `opencost-2.5.35-pcai.1.tgz` and `logo.png`.
4. Namespace: `opencost`.
5. Review values. Do **not** enable *Apply Helm Chart Config* (AutoHelm) — the chart already
   carries its own VirtualService and labels.
6. Submit. The tile appears; **Open** goes to `https://opencost.<domain>` after the pod is
   Ready and SSO completes.

### Verify after install

```bash
kubectl get pods -n opencost                     # 2/2 Running
kubectl get virtualservice -n opencost
kubectl get authorizationpolicy -n istio-system | grep opencost
kubectl port-forward -n opencost svc/opencost 9003
curl 'http://localhost:9003/allocation/compute?window=60m' | head -c 600
```

If `/allocation` returns empty or zero cost for namespaces you know are busy, the Prometheus
endpoint or the rate card is wrong — not the deployment.

---

## 12. Known limitations

- **Cost reflects reservations, not consumption.** OpenCost measures each resource as
  `max(request, usage)`. A namespace holding 40 idle cores looks expensive, and that is by
  design. Say so before anyone sees the first dashboard.
- **60-day ceiling.** Prometheus retains 60 days, so no quarter-over-quarter reporting.
- **No cloud bill to reconcile against.** Cloud Costs are not supported on-prem; there is no
  ground truth for the dollars, only the rate card.
- **GPU cost is a single flat rate.** One `GPU` number covers all 16 GPUs. It cannot express
  MIG, fractional GPUs, or per-model pricing.
- **`max(request, usage)` + overcommit** means the numbers track how teams *ask* for capacity.
- **The exporter API is not exposed** through the VirtualService by design (§5.4).
- **The UI logs a 404 on `/model/cloudCost/view/table`.** Cloud Costs are disabled on-prem,
  but the UI calls the endpoint regardless and then falls back to "No cloud cost data
  available". Expected, not a fault.
- **The UI container is pinned to UID 1001.** Project/tenant namespaces inject a pod-level
  `runAsUser` (e.g. 70002); the image's `/var/www` is owned by 1001:1000 and the entrypoint
  writes there, so `opencost.ui.securityContext` sets `runAsUser: 1001 / runAsGroup: 1000`
  to override it. Do not remove it — without it the UI crash-loops with `Permission denied`.
- **First page load is slow.** Tens of seconds at the default `queryResolutionSeconds: 300`
  on a 7-day window. Raise it to 600–900 for snappier panels, coarser graphs.

---

## Validation status

**Rendered.** `helm lint` and `helm template` were run against the adapted chart (chart
`opencost-2.5.35-pcai.1`, appVersion `1.121.5`) with `ezua.virtualService.endpoint` set to the target
hostname:

- `helm lint`: 0 charts failed (one INFO: `icon is recommended`).
- `helm template`: rendered 11 objects; the VirtualService resolves to
  `opencost.opencost.svc.cluster.local:9090` behind `istio-system/ezaf-gateway`; the
  AuthorizationPolicy lands in `istio-system` with provider `oauth2-proxy`; both containers
  carry a CPU limit; `hpe-ezua` labels appear on the Deployment, the pod template and the
  VirtualService; `PROMETHEUS_SERVER_ENDPOINT` resolves to
  `http://kubeprom-prometheus.prometheus.svc.cluster.local:9090`.

**Deployed.** Imported as a framework tile and running on 2026-12-08. The UI is reachable at
`https://opencost.pcai-se-ai-application.hst.rdlabs.hpecorp.net` behind PCAI SSO (the
VirtualService is HTTPS/443 at the gateway and plain HTTP to the service — that is the
platform contract, not a chart setting). `/allocation` returns data for the 7-day window:
total cluster cost, per-namespace breakdown, efficiency 22.3%.

**Not** validated:

- Whether the platform Prometheus selects the `ServiceMonitor`. If the `opencost` job never
  appears in Prometheus targets, add the label the platform selector requires to
  `opencost.metrics.serviceMonitor.additionalLabels`.
- The absolute accuracy of the rate card. §6.5 checks its shape, not its level.
- Prometheus reachability was never tested from inside the `opencost` namespace; it evidently
  works, since allocation queries succeed, but the auth path was not confirmed.
