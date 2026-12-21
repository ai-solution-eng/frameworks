# Porting guide
Objective: Highlight key steps/solutions to import Harbor private registry to PCAI.

## What is Harbor?
Harbor is an open source trusted cloud native registry project that stores, signs, and scans content. 
[Github](https://github.com/goharbor/harbor)

## Why is Harbor on PCAI?
Below are main benefits of deploying Harbor on-premises

- Security & Compliance: Keep container images within your infrastructure to meet data sovereignty and compliance needs (e.g., HIPAA, GDPR)
- Performance: Faster image pulls and pushes without relying on external networks. Improves CI/CD speed with local image availability.
- Full Control: Customize storage, authentication (e.g., LDAP/AD), TLS, replication, and image scanning to fit internal policies.
- Air-gapped Support: Desired for disconnected or restricted environments. Harbor can replicate from external sources and operate offline.
- Enterprise Integration: Integrates with LDAP, internal CI/CD tools (Jenkins, GitLab), and local security scanners like Trivy.
- Multi-Tenancy: Supports project-based isolation with separate access controls, quotas, and logs for teams or departments.
- Cost Savings: No cloud egress fees or vendor lock-in. Uses your existing on-prem infrastructure efficiently.

## What changes required?
- Download the latest helm chart via this [link](https://helm.goharbor.io/harbor-1.18.0.tgz)
```sh
wget https://helm.goharbor.io/harbor-1.18.0.tgz
```

- Refer to this [instruction](https://github.com/HPEEzmeral/byoa-tutorials/tree/main/tutorial#configuring-hpe-ezua-labels) to integrate application helm chart to deploy on PCAI via Bring Your Own Application feature. 

Make sure to:
- Update application helm chart values.yaml file with ezua.virtualService section.
- Configure Application istio VirtualService
- Add _hpe-ezua.tpl to your helm chart template
- Use hpe-ezua.labels in the helm chart workloads

In values.yaml, make the following changes.

```yaml
ezua:
  #Use next options in order to configure the application endpoint.
  virtualService:
    endpoint: "harbor.${DOMAIN_NAME}"
    istioGateway: "istio-system/ezaf-gateway"
  authorizationPolicy:
    namespace: "istio-system"
    providerName: "oauth2-proxy"
    matchLabels:
      istio: "ingressgateway"
```
```yaml
  type: ingress
  tls:
    # Enable TLS or not.
    # Delete the "ssl-redirect" annotations in "expose.ingress.annotations" when TLS is disabled and "expose.type" is "ingress"
    # Note: if the "expose.type" is "ingress" and TLS is disabled,
    # the port must be included in the command when pulling/pushing images.
    # Refer to https://github.com/goharbor/harbor/issues/5291 for details.
    enabled: false
```
```yaml
  ingress:
    hosts:
      core: harbor.ingress.${DOMAIN_NAME}
```
```yaml
    annotations:
      kubernetes.io/ingress.class: istio
      networking.istio.io/ingress-class: istio
      # ingress.kubernetes.io/force-ssl-redirect: "true"
      # note different ingress controllers may require a different ssl-redirect annotation
      # for Envoy, use ingress.kubernetes.io/force-ssl-redirect: "true" and remove the nginx lines below
      #ingress.kubernetes.io/ssl-redirect: "true"
      #ingress.kubernetes.io/proxy-body-size: "0"
      #nginx.ingress.kubernetes.io/ssl-redirect: "true"
      #nginx.ingress.kubernetes.io/proxy-body-size: "0"
```
```yaml
externalURL: https://harbor.ingress.${DOMAIN_NAME}
```
```yaml
  portal:
    tls:
      enabled: false
```
```yaml
portal:
  image:
    repository: goharbor/harbor-portal
    tag: v2.13.0
  # set the service account to be used, default if left empty
  serviceAccountName: ""
  # mount the service account token
  automountServiceAccountToken: false
  replicas: 1
  revisionHistoryLimit: 10
  resources:
    limits:
      memory: 512Mi
      cpu: 250m
    requests:
      memory: 256Mi
      cpu: 100m
```
```yaml
  resources:
    limits:
      cpu: 500m
      memory: 512Mi
    requests:
      cpu: 250m
      memory: 256Mi
  extraEnvVars:
  - name: HARBOR_AUTH_MODE
    value: db_auth
```
```yaml
jobservice:
  image:
    repository: goharbor/harbor-jobservice
    tag: v2.13.0
  # set the service account to be used, default if left empty
  serviceAccountName: ""
  # mount the service account token
  automountServiceAccountToken: false
  replicas: 1
  revisionHistoryLimit: 10
  resources:
    limits:
      cpu: 500m
      memory: 512Mi
    requests:
      cpu: 250m
      memory: 256Mi
```
```yaml
registry:
  registry:
    image:
      repository: goharbor/registry-photon
      tag: v2.13.0
    resources:
      limits:
        memory: 512Mi
        cpu: 250m
      requests:
        memory: 256Mi
        cpu: 100m
    extraEnvVars: []
  controller:
    image:
      repository: goharbor/harbor-registryctl
      tag: v2.13.0
    resources:
      limits:
        cpu: 500m
        memory: 512Mi
      requests:
        cpu: 250m
        memory: 256Mi
```
```yaml
database:
  # if external database is used, set "type" to "external"
  # and fill the connection information in "external" section
  type: internal
  internal:
    image:
      repository: goharbor/harbor-db
      tag: v2.13.0
    # set the service account to be used, default if left empty
    serviceAccountName: ""
    # mount the service account token
    automountServiceAccountToken: false
    resources:
      limits:
        cpu: 500m
        memory: 512Mi
      requests:
        cpu: 250m
        memory: 256Mi
```
```yaml
    shmSizeLimit: 512Mi
    initContainer:
      migrator: {}
      resources:
        limits:
          cpu: 500m
          memory: 512Mi
        requests:
          cpu: 100m
          memory: 128Mi
      permissions: {}
      resources:
        limits:
          cpu: 500m
          memory: 512Mi
        requests:
          cpu: 250m
          memory: 256Mi
```
```yaml
redis:
  # if external Redis is used, set "type" to "external"
  # and fill the connection information in "external" section
  type: internal
  internal:
    image:
      repository: goharbor/redis-photon
      tag: v2.13.0
    # set the service account to be used, default if left empty
    serviceAccountName: ""
    # mount the service account token
    automountServiceAccountToken: false
    resources:
      limits:
        cpu: 500m
        memory: 512Mi
      requests:
        cpu: 250m
        memory: 256Mi
```
```yaml
exporter:
  image:
    repository: goharbor/harbor-exporter
    tag: v2.13.0
  serviceAccountName: ""
  # mount the service account token
  automountServiceAccountToken: false
  replicas: 1
  revisionHistoryLimit: 10
  resources:
    limits:
      cpu: 500m
      memory: 512Mi
    requests:
      cpu: 250m
      memory: 256Mi
```

Test pusing a docker container image for a demo app locally. Prerequisites:
- The demo-app:latest image is available
- The demo project is created on Harbor UI

```sh
docker push harbor.ingress.pcaiABCD.XYZ.hpecolo.net/demo/demo-app:latest
The push refers to repository [harbor.ingress.pcaiABCD.XYZ.hpecolo.net/demo/demo-app]
f44f286046d9: Pushed 
latest: digest: sha256:d93af1ffa3c9dcaf136ae9cbf575d834dc049b6ba33f7edb0711909e2e54467b size: 527
```

## Credentials (security hardening)

**No working credentials ship in this chart.** The previous values carried the
upstream demo defaults (admin password, 16-char encryption key, internal DB
password, external DB/Swift passwords, internal registry password). They are
removed and rejected at render time by `templates/ezua/validate.yaml`
(compared by SHA-256; plaintext not stored).
`helm lint` / `helm template` pass with the defaults below; pods fail closed
until the referenced Secrets exist.

### Default: existing Secrets + auto-generated internals

| Credential | Default behavior |
|---|---|
| Harbor admin password | Read from `harbor-core-credentials` key `HARBOR_ADMIN_PASSWORD` (`existingSecretAdminPassword` default). Create the Secret before install. |
| Registry internal credentials | Read from `harbor-registry-credentials` keys `REGISTRY_PASSWD` + `REGISTRY_HTPASSWD` (`registry.credentials.existingSecret` default). |
| Internal Postgres password | `database.internal.password: ""` - the chart generates a random 32-char password on first install, persists it in the database Secret, and core/pre-upgrade/exporter read it from that Secret (reused on upgrade via lookup). Set a >=12-char literal to pin it. |
| `secretKey` (16 chars) | `""` - the chart generates a random 16-char key on first install and reuses the existing value on upgrades (lookup of the core Secret). |
| `core.secret`, `jobservice.secret`, `registry.secret`, CSRF | Already auto-generated/persisted by the chart (upstream behavior). |
| External DB / Swift / S3 | Placeholders removed; `validate.yaml` requires a real password or `existingSecret` only when the backend is selected. |

Create the two Secrets (random admin + registry passwords, bcrypt htpasswd
line; requires `htpasswd` from `apache2-utils` or the python `bcrypt`
module):

```sh
# from the chart directory (1.18.0/ or the extracted harbor/ chart)
bash scripts/generate-secrets.sh --namespace harbor --apply
helm upgrade --install harbor ./1.18.0 -n harbor
```

Without `--apply` the script prints the Secret manifests (pipe to
`kubectl apply -f -`). It never prints the admin/registry passwords in
`--apply` mode. The Secret names and keys match the chart's default
`existingSecret*` values.

Literal-values mode (no pre-created Secrets; the chart renders its own
registry htpasswd Secret, and the snippet sets a strong admin password, a
fixed 16-char secretKey and a random DB password):

```sh
bash scripts/generate-secrets.sh --mode values --values-out harbor-values.yaml
chmod 600 harbor-values.yaml
helm upgrade --install harbor ./1.18.0 -n harbor -f harbor-values.yaml
```

Do not mix `existingSecret*` and literal secrets: render fails with an explicit
message. `bash scripts/generate-secrets.sh --help` documents all options.

### Rotation (any deployment that used the old defaults)

The old demo values are in git history and in the old archive; treat them as
compromised for any deployed instance:
- `harborAdminPassword` (old demo admin password): set a new admin password. If
  Harbor already initialised, change it in the portal/API or via the admin
  password secret before restarting; rotate `harbor-core-credentials`.
- `database.internal.password` (if it was the old demo value): change the
  Postgres password (re-init or `ALTER USER`) and update the database Secret
  values.
- `registry.credentials.password` (old demo value): rotate the registry
  htpasswd + core/jobservice secret; recreate `harbor-registry-credentials`.
- `secretKey`: rotating it changes the encryption key - existing encrypted
  data/tokens may need re-creation; set the new 16-char key and update the core
  Secret.
- External DB/Swift passwords and any external S3 keys copied from values.
- The old `harbor-ha-1.18.0.tgz` embedded the old values; the rebuilt archive
  carries the sanitized `values.yaml` and `templates/ezua/validate.yaml`.

### Gateway exposure / authentication (remaining risk)

Unlike most ported frameworks this chart ships **no AuthorizationPolicy OIDC/SSO
gate** and Harbor uses its own `db_auth` login (`HARBOR_AUTH_MODE=db_auth`).
The VirtualService exposes Harbor through `ezaf-gateway`; access control is the
Harbor admin password/accounts. No OIDC/Keycloak redirect was added (see
Notes). Before broad exposure, add an oauth2-proxy AuthorizationPolicy (or
configure Harbor OIDC) and consider TLS; that is a separate follow-up outside
this credential-hardening change. At minimum rotate the admin password from any
demo default and restrict the endpoint.

## Notes
- Redirect URL into keycloak is optional and not added yet
- TLS is not enabled
- Credentials: see "Credentials (security hardening)" above. The tracked
  `harbor-ha-1.18.0.tgz` is rebuilt from `1.18.0/` with `helm package` after
  values/template changes; verify it contains `scripts/generate-secrets.sh`
  and `templates/ezua/validate.yaml`.
- The previous `harbor-1.17.0.tgz` / `1.17.0/` chart was removed in the 2026-12-21
  security wave: it carried upstream demo defaults (`Harbor12345`,
  `harbor_registry_password`, `not-a-secure-key`, ...) and is superseded by 1.18.0.
  It remains in git history; do not re-import it.