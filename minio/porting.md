# Porting

## values.yaml

- **resource**: added requests and limits
- **credentials**: the hardcoded root user/password defaults (a public pair) were removed. Both default to `""`: the chart then generates random credentials on first install and reuses the values already stored in its release Secret (`<release>-minio`) on upgrade. For GitOps/production, pre-create a Secret and point `existingSecret` at it (keys `rootUser` and `rootPassword`).
- **gateway SSO**: added `ezua.authorizationPolicy` (Console host only).

Added at the end of the file:

```yaml
ezua:
  virtualService:
    endpoint    : "minio.${DOMAIN_NAME}"
    endpointApi : "minio-api.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"
  authorizationPolicy:
    enabled: true
    namespace: "istio-system"
    providerName: "oauth2-proxy"
    matchLabels:
      istio: "ingressgateway"
```

## New files

These files have been added:
- templates/virtualservice.yaml
- templates/virtualservice2.yaml
- templates/authorizationpolicy.yaml

The second service exposes the REST API to external clients. The url is https://minio-api.${DOMAIN_NAME}

# HPE notes

Chart has been downloaded from [here](https://github.com/minio/minio/tree/master/helm-releases) and refers to v5.4.0 (MinIO version RELEASE.2024-12-18T13-15-44Z) for the 5.4.0 directory and v5.4.1 (silo image) for the 5.4.1 directory.

## Credentials (changed 2026-12-21)

The old chart created the root account with a public default user/password pair (see git history for the exact former values, which must be treated as compromised). **Those defaults have been removed.**

- **Default (empty values):** the chart generates a random `rootUser` (20 chars) and `rootPassword` (40 chars) on first install. On upgrade it reads the existing values back from the release Secret so credentials do not rotate unexpectedly.
- **Retrieve generated credentials:**

  ```bash
  kubectl get secret -n <namespace> <release>-minio \
    -o jsonpath='{.data.rootUser}' | base64 -d; echo
  kubectl get secret -n <namespace> <release>-minio \
    -o jsonpath='{.data.rootPassword}' | base64 -d; echo
  ```

- **Recommended (existingSecret / GitOps):** generate a password and pre-create the Secret:

  ```bash
  PASS="$(openssl rand -base64 24)"
  USER="minio-root-$(openssl rand -hex 4)"
  kubectl create secret generic minio-creds -n <namespace> \
    --from-literal=rootUser="${USER}" \
    --from-literal=rootPassword="${PASS}"
  # helm ... --set existingSecret=minio-creds
  ```

  When `existingSecret` is set the chart does not create its own Secret and ignores `rootUser`/`rootPassword` values.
- **Existing releases:** after upgrading a release that was installed with the old public default credentials, the chart reuses the old Secret values (or explicit site values, which take precedence). Clear `rootUser`/`rootPassword` from site values and rotate the credentials (e.g. update the Secret keys and restart the MinIO pods, or `mc admin user`/root password change) before considering the install remediated.

## SSO gate and S3 clients

- `templates/authorizationpolicy.yaml` adds an Istio `AuthorizationPolicy` in `istio-system` with `selector.matchLabels: {istio: ingressgateway}`, `action: CUSTOM`, `provider: oauth2-proxy`, and `hosts: [<ezua.virtualService.endpoint>]`.
- **Only the Console host (`minio.${DOMAIN_NAME}`) is gated.** The S3 API host (`minio-api.${DOMAIN_NAME}`) is deliberately **not** in the AuthorizationPolicy: S3 clients authenticate with access keys (root credentials or per-user service-account keys), and gating them with oauth2-proxy would break every S3 client. Do not add `endpointApi` to the policy without migrating clients to a session-capable proxy.
- MinIO's own OIDC integration is disabled by default (`oidc.enabled: false`). Console users therefore pass the platform SSO gate and then sign in with MinIO credentials (or enable `oidc` if you want the Console to federate directly). The gate gives defence in depth for the browser UI; it is not the primary auth for S3 clients.
- Set `ezua.authorizationPolicy.enabled=false` only if the Console must be reachable without platform SSO.

## Other notes

- The old root credentials are no longer present in `values.yaml` or in the packaged tarballs (`minio-5.4.0.tar.gz`, `minio-5.4.1-silo.tar.gz`).
