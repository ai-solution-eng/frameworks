# Porting - Mongo Express

## Credentials (security hardening)

**No working credentials ship in this chart.** The previous revision hardcoded
an admin password plus fixed cookie/session secret values; those are removed and
rejected at render if reused (compared by SHA-256 in
`templates/validate.yaml` - the old plaintext values are not stored).

### Default: existingSecret (recommended)

`existingSecret` now defaults to `mongo-express-credentials`. The chart does
**not** create that Secret; pods fail closed (`CreateContainerConfigError`) if
it is missing. It must hold:

| Key | Value |
|---|---|
| `mongodb-root-password` | the **MongoDB root password** (must match the MongoDB chart's `auth.rootPassword` / the deployed MongoDB) |
| `site-cookie-secret` | random string, e.g. `openssl rand -hex 24` |
| `site-session-secret` | random string, e.g. `openssl rand -hex 24` |

Create it in the mongo-express namespace (default key names match
`existingSecretKey*` in `values.yaml`; override those keys if your Secret
differs):

```sh
kubectl -n mongo-express create secret generic mongo-express-credentials \
  --from-literal=mongodb-root-password='<MongoDB root password>' \
  --from-literal=site-cookie-secret="$(openssl rand -hex 24)" \
  --from-literal=site-session-secret="$(openssl rand -hex 24)"
```

Keep `mongodbAdminUsername: root` (must match the MongoDB root user; the
deployment gates the authenticated MongoDB URL on it). Read the MongoDB root
password from the MongoDB namespace's Secret (e.g. key `mongodb-root-password`)
rather than copying it into a tracked values file.

### Literal-values mode (chart-managed Secret)

Clear `existingSecret` to `""` and set `mongodbAdminPassword`; the chart then
renders its own Secret, and `siteCookieSecret`/`siteSessionSecret` are
generated with `randAlphaNum 32` when left empty.

```sh
helm upgrade --install mongo-express ./mongo-express -n mongo-express \
  --set existingSecret="" \
  --set mongodbAdminPassword='<MongoDB root password>'
# optional: --set siteCookieSecret="$(openssl rand -hex 24)" --set siteSessionSecret="$(openssl rand -hex 24)"
```

Validation (`templates/validate.yaml`) fails render with an actionable message
when: both `existingSecret` and literal admin/cookie/session values are set;
`existingSecret` is empty and `mongodbAdminPassword` is missing (the chart
would otherwise render an unauthenticated MongoDB URL); the non-admin mode is
missing user/password/database; or a known-compromised value is supplied.
`helm lint` / `helm template` pass with the default values (no credentials in
the render; only references to `mongo-express-credentials`).

### Rotation (existing deployments)

Any deployment that used the previous defaults must rotate:
- MongoDB root password (`mongodbAdminPassword` / the MongoDB chart) and update
  `mongo-express-credentials` (or values) to match;
- `site-cookie-secret` and `site-session-secret` (invalidates existing admin
  sessions/cookies).

Then restart the mongo-express pod. The old values remain in git history.

## values.yaml

Changed:
```
- Set `mongodbServer` to `mongodb.mongodb.svc.cluster.local` (cross-namespace FQDN pointing to the MongoDB service in the `mongodb` namespace).
- Set `mongodbPort: 27017`.
- Set `mongodbEnableAdmin: true` to connect as administrator.
- Set `mongodbAdminUsername: root` to match MongoDB chart's `auth.rootUser`.
- Removed the hardcoded `mongodbAdminPassword`, `siteCookieSecret`, `siteSessionSecret`; defaults are now empty + `existingSecret: mongo-express-credentials` (see Credentials above). `mongodbAdminPassword` must match the MongoDB root password when literal mode is used.
- `existingSecretKeyMongodbAdminPassword` is `mongodb-root-password` to match the MongoDB chart's Secret key naming.
```

Added `commonLabels` for PCAI resource identification and monitoring:
```yaml
commonLabels:
  hpe-ezua/app: mongo-express
  hpe-ezua/type: vendor-service
  hpe-ezua/component: ui
```

Added `ezua` section at the end of the file for PCAI integration:
```yaml
ezua:
  virtualService:
    endpoint: "mongo-express.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"
  authorizationPolicy:
    namespace: "istio-system"
    providerName: "oauth2-proxy"
    matchLabels:
      istio: "ingressgateway"
```

## templates/ezua/virtualService.yaml

Added file. Configures an Istio VirtualService to expose Mongo Express through the PCAI ingress gateway at `mongo-express.${DOMAIN_NAME}`. Routes traffic to the Mongo Express ClusterIP service on port 8081.

## templates/ezua/authpolicy.yaml

Added file. Configures an Istio AuthorizationPolicy in the `istio-system` namespace to enable SSO via `oauth2-proxy` for the Mongo Express endpoint. The selector is `istio: ingressgateway` (matches the gateway workloads).

## Helm test hook (chart-CVE remediation, 2026-12)

- Replaced the Helm test-hook image `ghcr.io/cowboysysop/pytest:1.2.0` (212
  critical findings in the 2026-12-10 Chart CVE scan) with the pinned
  `docker.io/library/busybox:1.37`.
- `templates/tests/configmap.yaml` now ships `test.sh` (POSIX `sh` + BusyBox
  `wget -q -S -T 10 -O /dev/null`) instead of `test_all.py`; it GETs
  `http://<fullname>:<service.ports.http><siteBaseUrl>` and requires the final
  HTTP response to be 200. `templates/tests/pod.yaml` runs `sh /tests/test.sh`.
- Rebuilt `mongo-express-7.0.0.tgz` with `helm package`; `Chart.yaml` version is
  unchanged.

## Key Decisions

- **Why not use `existingSecret` pointing to MongoDB's Secret?** The Mongo Express chart uses `existingSecret` for all secret values (admin password, cookie secret, session secret). The MongoDB Secret only contains `mongodb-root-password`, so referencing it causes `CreateContainerConfigError` for the missing `site-cookie-secret` and `site-session-secret` keys. Instead, use a dedicated `mongo-express-credentials` Secret (default) or literal mode where the chart generates its own Secret with all required keys.
- **Why set `mongodbEnableAdmin: true`?** Without this, Mongo Express expects a regular user/database pair instead of root admin access, and won't have visibility into all databases.
- **Cross-namespace connectivity:** The `mongodbServer` uses the full FQDN `mongodb.mongodb.svc.cluster.local` because Mongo Express is deployed in the `mongo-express` namespace while MongoDB is in the `mongodb` namespace. If both were in the same namespace, the short name `mongodb` would suffice.
- **Password consistency:** The `mongodbAdminPassword` (or the `mongodb-root-password` key in `existingSecret`) must match `auth.rootPassword` in the MongoDB chart. Read it from the deployed MongoDB Secret; if the MongoDB password changes, rotate the mongo-express Secret/value and restart the pod.
- **Deployment gating:** the authenticated MongoDB URL is rendered when `mongodbAdminUsername` is set and either `mongodbAdminPassword` or `existingSecret` is provided, so `existingSecret` mode does not need a dummy literal password.

# HPE Notes

Chart has been downloaded from the [Cowboy Sysop Helm repository](https://artifacthub.io/packages/helm/cowboysysop/mongo-express) and refers to v7.0.0 (Mongo Express 1.0.2).

```
helm repo add cowboysysop https://cowboysysop.github.io/charts/
helm pull cowboysysop/mongo-express
```

The tracked `mongo-express-7.0.0.tgz` is rebuilt from `mongo-express/` with
`helm package` after template/values changes; verify it contains
`templates/validate.yaml` and the hardened `values.yaml` before importing.
