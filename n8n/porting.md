# n8n

Helm chart for n8n. The chart metadata says version 0.1.4 / appVersion 1.0.4 (historical; appVersion is not the image version - see `image.tag` in `values.yaml`).

Changes have been made to be able to import this application to PCAI, using the **Import Framework** button.

The following has been edited:

* Following instructions from the documentation page, we made these edits:
   * Adding **virtualservice.yaml** under the **templates** folder, configured for n8n service routing with proper TLS and HTTP configurations
   * Adding this section to **values.yaml**:

```yaml
ezua:
  virtualService:
    endpoint: "n8n.${DOMAIN_NAME}" # change this part based on your instance - in doubt, look at the other frameworks' endpoints
    istioGateway: "istio-system/ezaf-gateway"
```

* Adding **kyvernoclusterpolicy.yaml** under the **templates** folder, without any change (historical note; the current chart carries the HPE EZUA labels via `_hpe-ezua.tpl`)
* In **values.yaml**, SQLite database has been configured as default to simplify deployment, though PostgreSQL can be enabled if needed
* To avoid EzLicense capacity issues that prevent pods to be scheduled, each pod deployed by the application must specify *resources.limits.cpu*. Hence, these additional changes:
* In **deployment.yaml** under the **templates** folder, resources have been properly defined and referenced from values:

```yaml
resources:
  {{- toYaml .Values.resources | nindent 10 }}
```

* In **values.yaml**, cpu and memory limits have been defined:

```yaml
resources:
  requests:
    memory: "1Gi"
    cpu: "500m"
  limits:
    memory: "2Gi"
    cpu: "1000m"
```

* Added **_hpe-ezua.tpl** template file for HPE EZUA specific labels:

```yaml
{{- define "hpe-ezua.labels" -}}
hpe-ezua/app: {{ .Release.Name }}
hpe-ezua/type: vendor-service
{{- end }}
```

* Security contexts have been properly configured to run as non-root user (UID/GID 1000) for security compliance
* Health checks have been implemented using n8n's `/healthz` endpoint for both liveness and readiness probes
* Persistent storage configuration added with **pvc.yaml** for workflow data persistence

## Security hardening (2026-12-21)

### Credentials (no hardcoded defaults)

The old default basic-auth credentials (user `admin` plus a weak published password), the demo encryption key and the commented DB-password example were removed from `values.yaml` and the packaged tarball. See git history for the exact former values, which must be treated as compromised.

- **Chart-managed Secret (default):** when `n8n.existingSecret` is empty, the chart renders `<release>-credentials` with keys `basic-auth-user`, `basic-auth-password` and `encryption-key`.
  - `basic-auth-user`: `n8n.basicAuth.user` if set, else the value already in the Secret, else a legacy `N8N_BASIC_AUTH_USER` read from the live Deployment env, else `admin`.
  - `basic-auth-password`: `n8n.basicAuth.password` if set, else stored value, else legacy Deployment env value, else random 24 chars.
  - `encryption-key`: `n8n.encryptionKey` if set, else stored value, else legacy Deployment env value, else random 32 chars.
  - The lookup chain keeps the encryption key and credentials stable across upgrades and migrates an existing release whose credentials used to live in plaintext env; nothing is rotated silently.
- **existingSecret (recommended for GitOps/production):** pre-create a Secret with keys `basic-auth-user`, `basic-auth-password`, `encryption-key` and set `n8n.existingSecret`. The chart does not create a Secret and the values are ignored.

```bash
kubectl create secret generic n8n-credentials -n <namespace> \
  --from-literal=basic-auth-user=admin \
  --from-literal=basic-auth-password="$(openssl rand -base64 24)" \
  --from-literal=encryption-key="$(openssl rand -hex 16)"
# helm install ... --set n8n.existingSecret=n8n-credentials
```

- **Retrieve generated credentials:**

```bash
kubectl get secret -n <namespace> <release>-credentials -o jsonpath='{.data.basic-auth-user}' | base64 -d; echo
kubectl get secret -n <namespace> <release>-credentials -o jsonpath='{.data.basic-auth-password}' | base64 -d; echo
kubectl get secret -n <namespace> <release>-credentials -o jsonpath='{.data.encryption-key}' | base64 -d; echo
```

- **Important n8n behaviour:** the `N8N_BASIC_AUTH_*` env vars are legacy - n8n >= 1.0 uses its own user management/owner account (and current 2.x ignores basic auth env vars). The Secret-backed basic-auth values are kept for older images and defence in depth; **the gateway SSO gate below is the primary access control**, and you should still create/secure the n8n owner account in the UI. Never change `encryption-key` after workflows have stored credentials (they become undecryptable).
- **Existing releases / site values:** if your untracked site values still set `n8n.basicAuth.user/password` or `n8n.encryptionKey` (for example a legacy fixed encryption key), those explicit values are honoured and copied into the Secret so the upgrade does not break stored credentials. Clear them and rotate to a generated/existingSecret value deliberately. Keep the old encryption key until stored credentials are migrated.
- **PostgreSQL:** when `n8n.database.type=postgres`, the password must come from `n8n.database.existingSecret` (key `n8n.database.passwordKey`, default `password`); a plaintext `n8n.database.password` is only accepted as an explicit override and the render fails closed if neither is set.
- **Image pin:** `image.tag` is pinned to `2.50.17` (current n8n release on 2026-12-21; the live G2 pod was on the `latest` digest) with `pullPolicy: IfNotPresent`. Bump deliberately and test workflows. `Chart.yaml` `appVersion: 1.0.4` is stale metadata (version bumping is handled by the release tooling) - do not read it as the image version.

### Gateway SSO (AuthorizationPolicy)

`templates/authorizationpolicy.yaml` renders an Istio `AuthorizationPolicy`:

- `namespace: istio-system`; `action: CUSTOM`; `provider.name: oauth2-proxy`
- `selector.matchLabels: {istio: ingressgateway}` - matches the live gateway pods (`app=istio-ingressgateway,istio=ingressgateway`). Any other selector selects nothing and leaves the host ungated.
- `hosts: [<ezua.virtualService.endpoint>]` (i.e. `n8n.${DOMAIN_NAME}`)
- `notPaths: [/webhook/*, /webhook-test/*, /webhook-waiting/*]` - **narrow, intentional carve-out** so external webhook triggers keep working without a browser session. The editor, `/rest/` API and everything else on the host are gated. Set `ezua.authorizationPolicy.notPaths: []` to gate the entire host, or extend the list for other machine endpoints you need; never add the editor or `/rest/` to `notPaths`.
- Public n8n REST API clients using n8n API keys (rather than webhooks) are gated by default; they need the platform SSO session or should use the webhook endpoints. Document/allow them explicitly if required.
- Set `ezua.authorizationPolicy.enabled=false` only if you deliberately front n8n another way. The chart fails closed if `providerName` is anything other than `oauth2-proxy`.

## Notes

* Basic authentication (legacy images) is enabled by default and backed by the Secret above; **no credentials are hardcoded in the chart**. Use `n8n.existingSecret` in production.
* The encryption key is generated/persisted or supplied via Secret; the old demo value is gone.
* Database is configured to use SQLite by default for simplicity. For production environments, consider switching to PostgreSQL (use `n8n.database.existingSecret`).
* The CPU limit value of 1000m (1 CPU core) is based on n8n's typical resource requirements. Feel free to adjust based on your workflow complexity
* Version number in **Chart.yaml** has been changed to 0.1.4-pcai to indicate customisation. As PCAI does not allow for reuploading helm charts for the same application name and version (in case the few first uploads led to import failures), you need to change the version in **Chart.yaml**
* Timezone is set to "Europe/Berlin" (CET) by default - adjust as needed for your deployment region
* The chart includes proper Istio VirtualService configuration for both TLS and HTTP traffic routing
* The tracked tarball `n8n-helm-chart.tar.gz` was rebuilt from `helmchart/` and verified to match the source tree.
