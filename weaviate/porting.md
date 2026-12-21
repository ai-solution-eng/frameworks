# Porting

## values.yaml

- **resource**: added requests and limits
- replicated **port:80** because it will be used in the service
- changed service type from **LoadBalancer** to **NodePort** (the former is not supported)
- set **startupProbe.enabled: true** 

Added at the end of the file:

```
ezua:
  virtualService:
    endpoint: "weaviate.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"
```

## templates/weaviateStatefulset.yaml

Added the following labels to both **metadata.labels** and **spec.template.metadata.labels**:

```
hpe-ezua/app: weaviate
hpe-ezua/type: vendor-service
```

## templates/virtualService.yaml

Added file.

## Security hardening (PCAI, 2026-12)

- `authentication.anonymous_access.enabled` changed from `true` to `false`.
- `authorization.admin_list.enabled` changed from `false` to `true` with user
  `weaviate-api-key-admin` so the API-key identity has admin rights.
- Added `apiKeyAuth` values block (enabled: true; generated key in Secret
  `weaviate-api-keys`, or `existingSecret`).
- Added `templates/weaviateApiKeySecret.yaml` (lookup-preserved random key,
  `helm.sh/resource-policy: keep`).
- `templates/weaviateStatefulset.yaml` injects `AUTHENTICATION_APIKEY_ENABLED`,
  `AUTHENTICATION_APIKEY_ALLOWED_KEYS`, `AUTHENTICATION_APIKEY_USERS` and adds a
  secret checksum annotation.
- `templates/weaviateConfigMap.yaml` validates rbac/admin_list exclusivity and
  duplicate `AUTHENTICATION_APIKEY_*` env configuration (fail closed).
- Added `templates/NOTES.txt` with key retrieval instructions.
- No Istio AuthorizationPolicy: the endpoint is a REST/gRPC API for SDK clients
  (oauth2-proxy would break them); API-key authentication is the gate. See
  `17.4.5/README.md`.


# HPE notes

Chart has been downloaded from [here](https://github.com/weaviate/weaviate-helm/releases/download/v17.4.2/weaviate.tgz) 
and refers to v17.4.2 (Weaviate version 1.28.4).

Version 17.4.5 has Weaviate 1.30.0.
