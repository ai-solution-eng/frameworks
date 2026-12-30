# Porting

https://github.com/HPEEzmeral/byoa-tutorials/tree/main/tutorial

## Notes

As part of framework hardening, `AuthorizationPolicy` is enabled by default without disabling flag in `Values.yaml`
However ArgoCD prefers bearer JWT token than argocd.token cookie, so it rejects local login with `SSO is not configured` error message.
So Configuring SSO is mandatory for ArgoCD, and we will leverage PCAI Internal Keycloak instance.

Chart `7.8.28` uses Argo CD `v2.14.9`. The application upgrade is deferred.
Moving from the end-of-life 2.14 series to a supported release requires reviewing
the RBAC, resource tracking, and Dex changes against the deployment.
[Argo CD 2.14 to 3.0 upgrade guide](https://argo-cd.readthedocs.io/en/stable/operator-manual/upgrading/2.14-3.0/)

### VirtualService.yaml

```yaml
apiVersion: networking.istio.io/v1alpha3
kind: VirtualService
metadata:
  name: {{ printf "%s-%s-virtual-service" .Release.Name .Chart.Name }}
  namespace: {{ include "argo-cd.namespace" . }}
spec:
  gateways:
    - {{ required "Set ezua.virtualService.istioGateway" .Values.ezua.virtualService.istioGateway | quote }}
  hosts:
    - {{ required "Set ezua.virtualService.endpoint" .Values.ezua.virtualService.endpoint | quote }}
  http:
    - match:
        - uri:
            prefix: /
      rewrite:
        uri: /
      route:
        - destination:
            host: {{ printf "%s.%s.svc.cluster.local" (include "argo-cd.server.fullname" .) (include "argo-cd.namespace" .) | quote }}
            port:
              number: {{ .Values.server.service.servicePortHttp }}

```

### values.yaml

Uncommented podLabels and set to:
```yaml
podLabels:
  hpe-ezua/app: argo-cd
  hpe-ezua/type: vendor-service

```

Also uncommented resource requests and limits, and kept the proposed values.

```yaml
ezua:
  #Use next options in order to configure the application endpoint.
  virtualService:
    endpoint: "argo-cd.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"

  authorizationPolicy:
    namespace: istio-system
    providerName: oauth2-proxy
    matchLabels:
      istio: ingressgateway

configs:
...
  params:
  ...
    # Set insecure as True to enable Istio Ingress sending traffic with HTTP ref: https://argo-cd.readthedocs.io/en/stable/operator-manual/ingress/#istio
    server.insecure: true
```

Configure OIDC with PCAI Internal Keycloak. Add PCAI Certififacte (https://home.{DOMAIN_NAME}/ca), once SSL Verification failed.
```yaml
    oidc.config: |
      name: Keycloak
      issuer: https://keycloak.${DOMAIN_NAME}/realms/UA
      clientID: "${OIDC_CLIENT_ID}"
      clientSecret: "${OIDC_CLIENT_SECRET}"
      requestedScopes:
        - openid
        - profile
        - email
    #   rootCA: |
    #     -----BEGIN CERTIFICATE-----
    #     ... encoded certificate data here ...
    #     -----END CERTIFICATE-----
```

### Configure PCAI Keycloak
After Configuring ArgoCD with OIDC, we need to set redirect URL into Keycloak.
1. Get admin password for Keycloak admin user:
```bash
kubectl get secret admin-pass -n keycloak -o jsonpath='{.data.password}' | base64 -d
```
2. Open Keycloak home page at this URL: https://keycloak.<DOMAIN_NAME>/ [!NOTE] Use actual <DOMAIN_NAME> above.
3. Go to Administration Console, and login with username admin and obtained password.
4. Change realm from master to UA.
5. Go to the Clients on the left nav bar, and select ua client from the list.
6. Go to the Access settings section and in the Valid redirect URIs list click on add button and add the URL (or several URLs) of ArgoCD
```text
https://argo-cd.${DOMAIN_NAME}/auth/callback
```
Ref: https://github.com/HPEEzmeral/byoa-tutorials/tree/main/tutorial#how-to-add-redirect-url-into-keycloak-optional 