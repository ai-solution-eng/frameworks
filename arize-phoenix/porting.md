# Porting
This chart was created using the [subchart](https://helm.sh/docs/chart_template_guide/subcharts_and_globals/) method. No modifications were made to the upstream phoenix chart itself. Rather, the upstream chart is added a [dependency](https://helm.sh/docs/helm/helm_dependency/) in the parent `chart.yaml`, which contains additional necessary PCAI resources.

When creating a new version, `chart.yaml` should be edited with the following modifications:
```yaml
version: 4.0.17 # modify with new phoenix chart version
appVersion: "12.19.0" # modify with new phoenix app version
dependencies:
  - name: phoenix-helm
    alias: phoenix
    version: 4.0.17 # modify with new phoenix chart version
    repository: "oci://registry-1.docker.io/arizephoenix"
```

Then, run `helm dependency update` and build the chart as normal.

If any [values](https://hub.docker.com/r/arizephoenix/phoenix-helm) need to be changed from the phoenix subchart, they can be addressed in the global `values.yaml` under the `phoenix` key.

## PCAI SSO and admin password (security wave)

- **AuthorizationPolicy selector:** `templates/ezua/authorizationpolicy.yaml` is a CUSTOM
  `oauth2-proxy` policy in `istio-system`; `ezua.authorizationPolicy.matchLabels` now defaults
  to `istio: ingressgateway` (live gateway pods are
  `app=istio-ingressgateway,istio=ingressgateway`). The previous `app: <fullname>` selector
  matched no pod, so the policy never attached and the host was ungated; the stale
  `notPaths: [/api/v1/*]` carve-out was removed.
- **Admin password:** `phoenix.auth.defaultAdminPassword` is now empty and the hardcoded
  `super_secret_password` is gone. The parent chart renders
  `templates/ezua/phoenix-admin-secret.yaml` (Secret `phoenix-admin-password`, key
  `admin-password`, random on first install, preserved across upgrades via `lookup`) and
  overrides the subchart `phoenix.auth.secret` list so
  `PHOENIX_DEFAULT_ADMIN_INITIAL_PASSWORD` is injected from that Secret via `secretKeyRef`.
  Login is `admin@localhost`; read the password with the command in the README.
- **Upgrade note:** the parent `values.yaml` mirrors the phoenix-helm 4.0.17 `auth.secret`
  list (only the admin-password entry is wired to the generated Secret). When bumping the
  subchart, re-check the upstream `auth.secret` defaults and keep this list in sync.