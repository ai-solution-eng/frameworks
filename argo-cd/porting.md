# Porting

https://github.com/HPEEzmeral/byoa-tutorials/tree/main/tutorial#configure-application-endpointvirtualservice

### Notes

The PCAI gateway uses a host-scoped `CUSTOM` AuthorizationPolicy with
`oauth2-proxy`. The policy renders with the VirtualService and uses the same
endpoint. Verify the policy namespace and gateway workload selector on PCAI.
Argo CD still manages its own users and roles. Configure and verify an Argo CD
OIDC administrator before disabling the built-in admin account.

For a PCAI import, include the literal `ezua.virtualService.endpoint:
"argo-cd.${DOMAIN_NAME}"` in `EzAppConfig.spec.values`. The chart uses this
endpoint for Argo CD's HTTPS base URL unless `configs.cm.url` overrides it.
Test the browser callback, CLI authentication, and any Git webhooks that use
the gateway. Keep alternate external routes disabled for this deployment.

Chart `7.8.28` uses Argo CD `v2.14.21`, the final 2.14 patch. That series has
reached end of life. Moving to a supported 3.x version requires reviewing the
RBAC, resource tracking, and Dex changes against the deployment.
[Argo CD 2.14.21 release notes](https://github.com/argoproj/argo-cd/releases/tag/v2.14.21)
[Argo CD 2.14 to 3.0 upgrade guide](https://argo-cd.readthedocs.io/en/stable/operator-manual/upgrading/2.14-3.0/)

## VirtualService.yaml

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

## values.yaml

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

```sh
[root@ez-master01 ~]# k describe virtualservice -n argo-cd
Name:         argo-cd-argo-cd-virtual-service
Namespace:    argo-cd
Labels:       app.kubernetes.io/managed-by=Helm
Annotations:  meta.helm.sh/release-name: argo-cd
              meta.helm.sh/release-namespace: argo-cd
API Version:  networking.istio.io/v1beta1
Kind:         VirtualService
Metadata:
  Creation Timestamp:  2025-04-08T12:34:02Z
  Generation:          1
  Resource Version:    89167467
  UID:                 0e92ba57-fd68-4107-b139-4425df7d616e
Spec:
  Gateways:
    istio-system/ezaf-gateway
  Hosts:
    argo-cd.ingress.pcai0103.sy6.hpecolo.net
  Http:
    Match:
      Uri:
        Prefix:  /
    Rewrite:
      Uri:  /
    Route:
      Destination:
        Host:  argo-cd-argocd-server.argo-cd.svc.cluster.local
        Port:
          Number:  80
Events:            <none>
```

## Getting the default password

The generated password can be obtained running the following command:

```sh
kubectl -n NAMESPACE get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d
```

where NAMESPACE is the namespace specified during the import process.
