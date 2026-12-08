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
| Ported chart / app version | `2.5.35` / `1.121.5` (upstream version retained, see §5.1) |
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

Unchanged: the whole of `templates/` except `deployment.yaml`; `templates/ingress.yaml` is
**kept** because it is already gated behind `opencost.ui.ingress.enabled` (false), unlike
charts that ship an always-on Ingress. Nothing to delete.

---

## 5. Changes in detail

### 5.1 `Chart.yaml`

Only `description` changed. The upstream `version: 2.5.35` is **retained** so the folder
name, chart version and upstream artifact all agree.

> **ChartMuseum will not overwrite an existing version.** Every re-import after a change needs
> a version bump — e.g. `2.5.35-aie.1`, or move to `2.5.36` on the next upstream release.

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

### 6.1 Hardware basis

From `PCAI-Hardware-Specs-2.pptx` (Medium G2 configuration):

| Role | Count | Per node |
|---|---|---|
| Control plane | 3x DL325 Gen11 | 1x EPYC 9334 (32 cores), 384 GB |
| AI worker | 2x DL380a Gen12 | 2x Xeon 6760P (128 cores), 1024 GB, 4x H200 |
| Storage | Alletra MP X10000 | 62 TB usable |

Totals: **352 cores, 3200 GiB RAM, 8 GPUs, ~62 TB usable**.

### 6.2 Cost assumptions — REPLACE WITH REAL PROCUREMENT NUMBERS

These are **estimates, not quotes**. They are the only invented numbers in this document;
everything else is measured or read from upstream docs.

| Item | Assumed fully-loaded cost | Over | Hourly |
|---|---|---|---|
| AI worker node | $350,000 | 3 years (26,280 h) | $13.32 / node-h |
| Control node | $45,000 | 3 years | $1.71 / node-h |
| Storage subsystem | $150,000 | 3 years | $5.71 / h |

Cost split within a node: AI worker 60% GPU / 22% CPU / 18% RAM; control node 85% CPU / 15% RAM.

### 6.3 Derivation

```
GPU     = 2 x 13.32 x 0.60          = 15.98 /h  / 8 GPUs        = $2.00   /GPU-h
CPU     = (2 x 13.32 x 0.22) + (3 x 1.71 x 0.85) = 10.22 /h / 352 cores = $0.029  /core-h
RAM     = (2 x 13.32 x 0.18) + (3 x 1.71 x 0.15) =  5.57 /h / 3200 GiB  = $0.00174/GiB-h
storage = 5.71 /h / 63488 GiB                                    = $0.00009/GiB-h
```

### 6.4 Why not just keep the GCP defaults

| Rate | OpenCost default (GCP us-central1) | This chart | Ratio |
|---|---|---|---|
| CPU / core-hour | 0.031611 | **0.029** | 0.92x |
| RAM / GiB-hour | 0.004237 | **0.0017** | 0.41x |
| GPU / GPU-hour | 0.95 | **2.00** | 2.11x |
| storage / GiB-hour | 0.00005479452 | **0.00009** | 1.64x |

The defaults **under-price GPUs by about half and over-price RAM by about 2.4x**. On a
GPU-heavy AI cluster that is backwards: it makes memory-hungry sidecars look expensive and
H200 training look cheap. The shape of the rate card matters more than its absolute level,
and the shape above is the one that matches this hardware.

### 6.5 Egress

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

> Do **not** also enable `opencost.metrics.kubeStateMetrics.emitKsmV1Metrics` on this cluster.
> kube-state-metrics is already scraped, so re-emitting the v1 metric names creates duplicates.
> The values leave both `emitKsmV1Metrics` and `emitKsmV1MetricsOnly` unset (null), which the
> chart resolves to "off".

---

## 8. Final layout

```
opencost/
|-- logo.png                       # tile icon for the import screen
|-- porting.md                     # this file (outside the chart)
|-- opencost-2.5.35.tar.gz         # packaged chart, ready to import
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
mv opencost-2.5.35.tgz ../opencost-2.5.35.tar.gz
cd ..
tar -tzf opencost-2.5.35.tar.gz | grep -E 'ezua/|_hpe-ezua.tpl'
tar -xzOf opencost-2.5.35.tar.gz opencost/values.yaml | grep -A4 '^ezua'
```

---

## 11. Importing into AI Essentials

1. **Tools & Frameworks** -> **Import Framework**.
2. Name `opencost`, add a description.
3. Upload `opencost-2.5.35.tar.gz` and `logo.png`.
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
- **GPU cost is a single flat rate.** One `GPU` number covers all 8 H200s. It cannot express
  MIG, fractional GPUs, or per-model pricing.
- **`max(request, usage)` + overcommit** means the numbers track how teams *ask* for capacity.
- **The exporter API is not exposed** through the VirtualService by design (§5.4).
- **This chart has not been installed on the cluster.** It was linted and rendered only — see
  the validation note below.

---

## Validation status

`helm lint` and `helm template` were run against the adapted chart (chart `opencost-2.5.35`,
appVersion `1.121.5`) with `ezua.virtualService.endpoint` set to the target hostname:

- `helm lint`: 0 charts failed (one INFO: `icon is recommended`).
- `helm template`: rendered 11 objects; the VirtualService resolves to
  `opencost.opencost.svc.cluster.local:9090` behind `istio-system/ezaf-gateway`; the
  AuthorizationPolicy lands in `istio-system` with provider `oauth2-proxy`; both containers
  carry a CPU limit; `hpe-ezua` labels appear on the Deployment, the pod template and the
  VirtualService; `PROMETHEUS_SERVER_ENDPOINT` resolves to
  `http://kubeprom-prometheus.prometheus.svc.cluster.local:9090`.

**Not** validated: an actual install, Prometheus reachability from the `opencost` namespace,
whether the platform Prometheus selects the ServiceMonitor, and the accuracy of the rate card.
