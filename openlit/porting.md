# Porting
This chart was created using the [subchart](https://helm.sh/docs/chart_template_guide/subcharts_and_globals/) method. No modifications were made to the upstream openlit chart itself. Rather, the upstream chart is added a [dependency](https://helm.sh/docs/helm/helm_dependency/) in the parent `chart.yaml`, which contains additional necessary PCAI resources.

When creating a new version, `chart.yaml` should be edited with the following modifications:
```yaml
version: 1.20.0 # modify with new openlit chart version
appVersion: "1.20.0" # modify with new openlit app version
dependencies:
  - name: openlit
    alias: openlit
    version: 1.20.0 # modify with new openlit chart version
    repository: "https://openlit.github.io/helm/"
```

Then, run `helm dependency update` and build the chart as normal.

If any [values](https://github.com/openlit/helm/blob/main/charts/openlit/values.yaml) need to be changed from the openlit subchart, they can be addressed in the global `values.yaml` under the `openlit` key.

## PCAI SSO hardening (security wave)

- **Selector:** `templates/ezua/authorizationpolicy.yaml` is a CUSTOM `oauth2-proxy` policy in
  `istio-system`; its selector now comes from `ezua.authorizationPolicy.matchLabels`
  (default `istio: ingressgateway`; live gateway pods are
  `app=istio-ingressgateway,istio=ingressgateway`). The old `app: ingressgateway` selector
  matched no pod, so both OpenLIT hosts were ungated.
- **No `notPaths`:** the `/api/v1/*` carve-out was removed; the entire hosts are delegated to
  oauth2-proxy.
- **Collector host gated:** `openlit-collector.<domain>` was added to the same policy's
  `hosts`. Tradeoff: external OTLP exporters need oauth2-proxy auth or must use the in-cluster
  service / a dedicated API-key proxy; see README "Security notes".
- **Controller off by default:** wrapper `values.yaml` sets
  `openlit.openlit-controller.enabled: false` (previously `true`), avoiding the privileged
  node-level DaemonSet unless explicitly opted in.
- **In-app auth:** chart 1.20.0 has no `openlit.auth.enabled` key (only the
  `config.preview_mode` demo account with public upstream defaults). It is pinned off; do not
  enable it with the defaults. See README for options (unique preview_mode credentials or a
  newer chart with OAuth).