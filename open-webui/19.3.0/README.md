# open-webui

![Version: 19.3.0](https://img.shields.io/badge/Version-19.3.0-informational?style=flat-square) ![AppVersion: 0.14.3](https://img.shields.io/badge/AppVersion-0.14.3-informational?style=flat-square)

Open WebUI: A User-Friendly Web Interface for Chat Interactions 👋

> **PCAI packaging (chart 19.3.0 / app 0.14.3).** This file is based on the upstream
> helm-docs output, updated for the PCAI defaults below. PCAI deployment (VirtualService,
> bundled PostgreSQL credentials, first-admin bootstrap, Keycloak OIDC and self-signed CA
> steps), upgrade notes and residual security notes are in [../ReadMe.md](../ReadMe.md).

**Homepage:** <https://www.openwebui.com/>

## Source Code

* <https://github.com/open-webui/helm-charts>
* <https://github.com/open-webui/open-webui/pkgs/container/open-webui>
* <https://github.com/otwld/ollama-helm/>
* <https://hub.docker.com/r/ollama/ollama>

## Installing

Before you can install, you need to add the `open-webui` repo to [Helm](https://helm.sh)

```shell
helm repo add open-webui https://helm.openwebui.com/
helm repo update
```

Now you can install the chart:

```shell
helm upgrade --install open-webui open-webui/open-webui
```

## Resource Naming

This chart follows standard Helm naming conventions. Resources are named using a combination of the Helm release name and chart name, which allows multiple instances to be deployed in the same namespace without conflicts.

### Default Naming Behavior

When you install the chart, resources are automatically named based on your release name:

- **Release name contains chart name**: If your release name contains "open-webui" (e.g., `open-webui`, `open-webui-prod`, `my-open-webui`), resources use just the release name to avoid redundancy
  - Example: `helm install open-webui open-webui/open-webui` → Resources named `open-webui`
  - Example: `helm install open-webui-staging open-webui/open-webui` → Resources named `open-webui-staging`

- **Release name does not contain chart name**: Resources are named as `<release-name>-open-webui`
  - Example: `helm install production open-webui/open-webui` → Resources named `production-open-webui`
  - Example: `helm install dev open-webui/open-webui` → Resources named `dev-open-webui`

### Overriding Resource Names

You can customize resource naming using these values:

- **`fullnameOverride`**: Completely overrides the resource name
  ```yaml
  fullnameOverride: "my-custom-name"
  # All resources named "my-custom-name" regardless of release name
  ```

- **`nameOverride`**: Replaces only the chart name portion in resource names
  ```yaml
  nameOverride: "custom"
  # With release "prod" → Resources named "prod-custom"
  ```

### Multiple Instances

To deploy multiple instances in the same namespace, use different release names:

```shell
# Development instance
helm install dev open-webui/open-webui
# Creates resources: dev-open-webui

# Staging instance
helm install staging open-webui/open-webui
# Creates resources: staging-open-webui
```

Or use descriptive release names that include "open-webui":

```shell
# Development instance
helm install open-webui-dev open-webui/open-webui
# Creates resources: open-webui-dev

# Staging instance 
helm install open-webui-staging open-webui/open-webui
# Creates resources: open-webui-staging
```

## Upgrading

Please consult the [CHANGELOG](CHANGELOG.md) for important upgrade notes and breaking changes between versions.

**PCAI notes for 16.3.0 → 19.3.0:** read [../ReadMe.md](../ReadMe.md) first. In short: an existing PostgreSQL volume was
initialised with the old demo password, so either set `postgresql.password` to that value or provide an `existingSecret`;
Open WebUI stores ConfigVar settings in its database, so defaults seeded on first boot (e.g. `DEFAULT_USER_ROLE`,
`ENABLE_SIGNUP`, `ENABLE_LOGIN_FORM`) stay at the persisted value and must be reviewed in the admin UI; and the first
admin of the old chart should be kept or rotated before enabling the new bootstrap admin.

## Requirements

| Repository | Name | Version |
|------------|------|---------|
| https://apache.jfrog.io/artifactory/tika | tika | >=2.9.0 |
| https://helm.openwebui.com | pipelines | >=0.10.1 |
| https://helm.openwebui.com | terminals | >=0.4.0 |
| https://otwld.github.io/ollama-helm/ | ollama | >=0.24.0 |

## Values

### OpenAI API configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| enableOpenaiApi | bool | `true` | Enables the use of OpenAI APIs |
| openaiApiKey | string | `""` | OpenAI API key to use. No default is shipped; prefer `openaiApiKeyExistingSecret` (or `openaiApiKeysExistingSecret`). If Pipelines is enabled it must match the key configured for Pipelines. |
| openaiApiKeyExistingSecret | string | `""` | OpenAI API key from an existing secret |
| openaiApiKeyExistingSecretKey | string | `""` | Key within the existing secret containing the OpenAI API key |
| openaiApiKeys | list | `[]` | List of OpenAI API keys for each OpenAI base API URLs to use. The number of keys must match the number of URLs in `openaiBaseApiUrls` and respect the same order. If `pipelines.enabled` is true, it needs one more key (so the list length should be openaiBaseApiUrls length + 1) and the first key will be used for Pipelines. (ignored if openaiApiKeysExistingSecret is set) |
| openaiApiKeysExistingSecret | string | `""` | Existing secret containing all OpenAI API keys as a semicolon-separated value |
| openaiApiKeysExistingSecretKey | string | `""` | Key within the existing secret containing the semicolon-separated OpenAI API keys |
| openaiBaseApiUrl | string | `"https://api.openai.com/v1"` | OpenAI base API URL to use. Defaults to the Pipelines service endpoint when Pipelines are enabled, and "https://api.openai.com/v1" if Pipelines are not enabled and this value is blank |
| openaiBaseApiUrls | list | `[]` | OpenAI base API URLs to use. Overwrites the value in openaiBaseApiUrl if set |

### Image configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| image.pullPolicy | string | `"IfNotPresent"` | Open WebUI image pull policy |
| image.repository | string | `"ghcr.io/open-webui/open-webui"` | Open WebUI image repository |
| image.tag | string | `""` | Open WebUI image tag (Open WebUI image tags can be found here: https://github.com/open-webui/open-webui) |
| image.useSlim | bool | `false` | Use a slim version of the Open WebUI image |
| imagePullSecrets | list | `[]` | Configure imagePullSecrets to use private registry ref: <https://kubernetes.io/docs/tasks/configure-pod-container/pull-image-private-registry> |

### Ingress configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| ingress.additionalHosts | list | `[]` | Additional hosts for the Ingress record |
| ingress.annotations | object | `{}` | Use appropriate annotations for your Ingress controller, e.g., for NGINX: |
| ingress.class | string | `""` | Ingress class to use, e.g., for GKE Ingress use "gce", for NGINX Ingress use "nginx". If using an Ingress class other than the default, ensure your cluster has the corresponding Ingress controller installed and configured. |
| ingress.enabled | bool | `false` | Enable Ingress controller for Open WebUI |
| ingress.existingSecret | string | `""` | TLS secret name for the Ingress record |
| ingress.extraLabels | object | `{}` | Additional custom labels to add to the Ingress metadata |
| ingress.host | string | `"chat.example.com"` | Host for the Ingress record |
| ingress.tls | bool | `false` | TLS configuration for the Ingress resource |
| managedCertificate.domains | list | `["chat.example.com"]` | Domains to include in the Managed Certificate |
| managedCertificate.enabled | bool | `false` | Enable GKE Managed Certificate for Ingress TLS |
| managedCertificate.name | string | `"mydomain-chat-cert"` | Name of the Managed Certificate resource to create |

### Probes configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| livenessProbe | object | `{}` | Probe for liveness of the Open WebUI container ref: <https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes> |
| readinessProbe | object | `{}` | Probe for readiness of the Open WebUI container ref: <https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes> |
| startupProbe | object | `{}` | Probe for startup of the Open WebUI container ref: <https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes> |

### Logging configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| logging.components.audio | string | `""` | Set the log level for the Audio processing component |
| logging.components.comfyui | string | `""` | Set the log level for the ComfyUI Integration component |
| logging.components.config | string | `""` | Set the log level for the Configuration Management component |
| logging.components.db | string | `""` | Set the log level for the Database Operations (Peewee) component |
| logging.components.images | string | `""` | Set the log level for the Image Generation component |
| logging.components.main | string | `""` | Set the log level for the Main Application Execution component |
| logging.components.models | string | `""` | Set the log level for the Model Management component |
| logging.components.ollama | string | `""` | Set the log level for the Ollama Backend Integration component |
| logging.components.openai | string | `""` | Set the log level for the OpenAI API Integration component |
| logging.components.rag | string | `""` | Set the log level for the Retrieval-Augmented Generation (RAG) component |
| logging.components.webhook | string | `""` | Set the log level for the Authentication Webhook component |
| logging.level | string | `""` | Set the global log level ["notset", "debug", "info" (default), "warning", "error", "critical"] |

### External Tools configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| ollama.enabled | bool | `false` | Automatically install Ollama Helm chart from https://otwld.github.io/ollama-helm/. PCAI: off by default; models are served via MLIS (`openaiBaseApiUrl` / `openaiBaseApiUrls`). |
| ollama.fullnameOverride | string | `""` | Override the Ollama subchart name. If not set, uses the release name with '-ollama' suffix for multiple instance support |
| ollamaUrls | list | `[]` | A list of Ollama API endpoints. These can be added in lieu of automatically installing the Ollama Helm chart, or in addition to it. |
| ollamaUrlsFromExtraEnv | bool | `false` | Disables taking Ollama Urls from `ollamaUrls`  list |
| pipelines.enabled | bool | `false` | Automatically install Pipelines chart to extend Open WebUI functionality using Pipelines: https://github.com/open-webui/pipelines. PCAI: off by default; if enabled set `pipelines.extraEnvVars` `PIPELINES_API_KEY` and match it with `openaiApiKeyExistingSecret` (no default key). |
| pipelines.extraEnvVars | list | `[]` | This section can be used to pass required environment variables to your pipelines (e.g. Langfuse hostname) |
| pipelines.fullnameOverride | string | `""` | Override the Pipelines subchart name. If not set, uses the release name with '-pipelines' suffix for multiple instance support |
| pipelines.resources | object | `{}` | Resource requests/limits for the Pipelines subchart container. See the [pipelines chart's values.yaml](https://github.com/open-webui/helm-charts/blob/main/charts/pipelines/values.yaml) for the full field. |
| terminals.enabled | bool | `false` | Enable the terminals subchart (operator + orchestrator) |
| tika.enabled | bool | `false` | Automatically install Apache Tika to extend Open WebUI |

### Persistence configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| persistence.accessModes | list | `["ReadWriteOnce"]` | If using multiple replicas, you must update accessModes to ReadWriteMany |
| persistence.annotations | object | `{}` | Additional annotations to add to the PVC |
| persistence.enabled | bool | `true` | Enable persistence using PVC for Open WebUI data |
| persistence.existingClaim | string | `""` | Use existingClaim if you want to re-use an existing Open WebUI PVC instead of creating a new one |
| persistence.labels | object | `{}` | Additional labels to add to the PVC |
| persistence.provider | string | `"local"` | Sets the storage provider, availables values are `local`, `s3`, `gcs` or `azure` |
| persistence.selector | object | `{}` | Selector to match to get the volume bound to the claim |
| persistence.size | string | `"20Gi"` | Size of the Open WebUI PVC |
| persistence.storageClass | string | `""` | Storage class of the Open WebUI PVC |
| persistence.subPath | string | `""` | Subdirectory of Open WebUI PVC to mount. Useful if root directory is not empty. |

### Azure Storage configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| persistence.azure.container | string | `""` | Sets the container name for Azure Storage |
| persistence.azure.endpointUrl | string | `""` | Sets the endpoint URL for Azure Storage |
| persistence.azure.key | string | `""` | Set the access key for Azure Storage (ignored if keyExistingSecret is set). Optional - if not provided, credentials will be taken from the environment. User credentials if run locally and Managed Identity if run in Azure services |
| persistence.azure.keyExistingSecret | string | `""` | Set the access key for Azure Storage from existing secret |
| persistence.azure.keyExistingSecretKey | string | `""` | Set the access key for Azure Storage from existing secret key |

### Google Cloud Storage configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| persistence.gcs.appCredentialsJson | string | `""` | Contents of Google Application Credentials JSON file (ignored if appCredentialsJsonExistingSecret is set). Optional - if not provided, credentials will be taken from the environment. User credentials if run locally and Google Metadata server if run on a Google Compute Engine. File can be generated for a service account following this guide: https://developers.google.com/workspace/guides/create-credentials#service-account |
| persistence.gcs.appCredentialsJsonExistingSecret | string | `""` | Set the Google Application Credentials JSON file for Google Cloud Storage from existing secret |
| persistence.gcs.appCredentialsJsonExistingSecretKey | string | `""` | Set the Google Application Credentials JSON file for Google Cloud Storage from existing secret key |
| persistence.gcs.bucket | string | `""` | Sets the bucket name for Google Cloud Storage. Bucket must already exist |

### Amazon S3 Storage configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| persistence.s3.accessKey | string | `""` | Sets the access key ID for S3 storage |
| persistence.s3.accessKeyExistingAccessKey | string | `""` | Set the secret access key for S3 storage from existing k8s secret key |
| persistence.s3.accessKeyExistingSecret | string | `""` | Set the secret access key for S3 storage from existing k8s secret |
| persistence.s3.bucket | string | `""` | Sets the bucket name for S3 storage |
| persistence.s3.endpointUrl | string | `""` | Sets the endpoint url for S3 storage |
| persistence.s3.keyPrefix | string | `""` | Sets the key prefix for a S3 object |
| persistence.s3.region | string | `""` | Sets the region name for S3 storage |
| persistence.s3.secretKey | string | `""` | Sets the secret access key for S3 storage (ignored if secretKeyExistingSecret is set) |
| persistence.s3.secretKeyExistingSecret | string | `""` | Set the secret key for S3 storage from existing k8s secret |
| persistence.s3.secretKeyExistingSecretKey | string | `""` | Set the secret key for S3 storage from existing k8s secret key |

### Service configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| service.annotations | object | `{}` | Additional annotations to add to the Service |
| service.appProtocol | string | `""` | App protocol for the service port (e.g., "kubernetes.io/ws" for WebSocket) |
| service.containerPort | int | `8080` | Target port for the Open WebUI container |
| service.labels | object | `{}` | Additional custom labels to add to the Service metadata |
| service.loadBalancerClass | string | `""` | Load balancer class to use if service type is LoadBalancer (e.g., for GKE use "gce") |
| service.nodePort | string | `""` | Node port to use if service type is NodePort |
| service.port | int | `80` | Port to expose Open WebUI service on |
| service.type | string | `"ClusterIP"` | Service type to expose Open WebUI pods to cluster. Options are ClusterIP, NodePort, LoadBalancer, or ExternalName |

### Service Account configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| serviceAccount.annotations | object | `{}` | Additional annotations to add to the ServiceAccount |
| serviceAccount.automountServiceAccountToken | bool | `false` | Automount service account token for the Open WebUI pods |
| serviceAccount.create | bool | `true` | If create is set to false, set `name` to existing service account name |
| serviceAccount.enable | bool | `true` | Enable service account creation |
| serviceAccount.name | string | `""` | Service account name to use. If `ServiceAccount.create` is false, this assumes an existing service account exists with the set name. If not set and `serviceAccount.create` is true, a name is generated using the fullname template. |

### SSO Configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.enableGroupManagement | bool | `false` | Enable OAuth group management through access token groups claim |
| sso.enableRoleManagement | bool | `true` | Enable OAuth role management through access token roles claim (PCAI: on, reads the Keycloak groups claim). |
| sso.enableSignup | bool | `true` | Enable account creation when logging in with OAuth (JIT; distinct from regular signup). PCAI: on for OIDC onboarding; new users start pending unless the groups mapping grants a role. |
| sso.enabled | bool | `false` | **Enable SSO authentication globally** must enable to use SSO authentication |
| sso.groupManagement.groupsClaim | string | `"groups"` | The claim that contains the groups (can be nested, e.g., user.memberOf) |
| sso.mergeAccountsByEmail | bool | `false` | Allow logging into accounts that match email from OAuth provider (considered insecure) |

### GitHub OAuth configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.github.clientExistingSecret | string | `""` | GitHub OAuth client secret from existing secret |
| sso.github.clientExistingSecretKey | string | `""` | GitHub OAuth client secret key from existing secret |
| sso.github.clientId | string | `""` | GitHub OAuth client ID |
| sso.github.clientSecret | string | `""` | GitHub OAuth client secret (ignored if clientExistingSecret is set) |
| sso.github.enabled | bool | `false` | Enable GitHub OAuth |

### Google OAuth configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.google.clientExistingSecret | string | `""` | Google OAuth client secret from existing secret |
| sso.google.clientExistingSecretKey | string | `""` | Google OAuth client secret key from existing secret |
| sso.google.clientId | string | `""` | Google OAuth client ID |
| sso.google.clientSecret | string | `""` | Google OAuth client secret (ignored if clientExistingSecret is set) |
| sso.google.enabled | bool | `false` | Enable Google OAuth |

### Microsoft OAuth configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.microsoft.clientExistingSecret | string | `""` | Microsoft OAuth client secret from existing secret |
| sso.microsoft.clientExistingSecretKey | string | `""` | Microsoft OAuth client secret key from existing secret |
| sso.microsoft.clientId | string | `""` | Microsoft OAuth client ID |
| sso.microsoft.clientSecret | string | `""` | Microsoft OAuth client secret (ignored if clientExistingSecret is set) |
| sso.microsoft.enabled | bool | `false` | Enable Microsoft OAuth |
| sso.microsoft.tenantId | string | `""` | Microsoft tenant ID - use 9188040d-6c67-4c5b-b112-36a304b66dad for personal accounts |

### OIDC configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.oidc.clientExistingSecret | string | `""` | OICD client secret from existing secret |
| sso.oidc.clientExistingSecretKey | string | `"client-secret"` | OIDC client secret key from existing secret |
| sso.oidc.clientId | string | `"ua"` | OIDC client ID (PCAI Keycloak realm UA client) |
| sso.oidc.clientIdExistingSecretKey | string | `""` | OIDC client ID key from existing secret |
| sso.oidc.clientSecret | string | `""` | OIDC client secret (ignored if clientExistingSecret is set). PCAI: no default; prefer clientExistingSecret. |
| sso.oidc.enabled | bool | `false` | Enable OIDC authentication |
| sso.oidc.existingConfig | string | `""` | OIDC configuration existing configmap |
| sso.oidc.existingConfigProviderUrlKey | string | `""` | OIDC provider URL key in the existing configmap |
| sso.oidc.providerName | string | `"SSO"` | Name of the provider to show on the UI |
| sso.oidc.providerUrl | string | `"http://keycloak.keycloak.svc.cluster.local/realms/UA/.well-known/openid-configuration"` | OIDC provider well known URL (in-cluster PCAI Keycloak realm UA) |
| sso.oidc.scopes | string | `"openid email profile"` | Scopes to request (space-separated). |

### Role management configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.roleManagement.adminRoles | string | `"admin"` | Comma-separated list of roles allowed to log in as admin (receive open webui role admin). PCAI: set to your Keycloak admin group name(s). |
| sso.roleManagement.allowedRoles | string | `"*"` | Comma-separated list of roles allowed to log in (receive open webui role user). PCAI: `*` avoids 403s when the token carries a groups claim; set to your Keycloak group name(s) to gate access (a groups claim that matches nothing yields 403). |
| sso.roleManagement.rolesClaim | string | `"groups"` | The claim that contains the roles (PCAI: Keycloak groups claim) |

### SSO trusted header authentication

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| sso.trustedHeader.emailHeader | string | `""` | Header containing the user's email address |
| sso.trustedHeader.enabled | bool | `false` | Enable trusted header authentication |
| sso.trustedHeader.nameHeader | string | `""` | Header containing the user's name (optional, used for new user creation) |

### Websocket configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| websocket.enabled | bool | `true` | Enables websocket support in Open WebUI with env `ENABLE_WEBSOCKET_SUPPORT` |
| websocket.existingSecret | string | `""` | Name of an existing Kubernetes secret containing the Redis URL. When set, takes precedence over `websocket.url` |
| websocket.existingSecretKey | string | `"redis-url"` | Key within the existing secret that contains the Redis URL |
| websocket.manager | string | `"redis"` | Specifies the websocket manager to use with env `WEBSOCKET_MANAGER`: `redis` (default). Set to an empty string (`""`) to use Open WebUI's built-in in-memory manager, in which case no Redis is required. Set `websocket.redis.enabled` to `false` to skip deploying the bundled Redis. Note: the in-memory manager only works with a single replica, see https://docs.openwebui.com/getting-started/advanced-topics/scaling/#step-2--add-redis for more details. |
| websocket.nodeSelector | object | `{}` | Node selector for websocket pods |
| websocket.redis.affinity | object | `{}` | Redis affinity for pod assignment |
| websocket.redis.annotations | object | `{}` | Redis annotations |
| websocket.redis.args | list | `[]` | Redis arguments (overrides default) |
| websocket.redis.command | list | `[]` | Redis command (overrides default) |
| websocket.redis.containerSecurityContext | object | `{}` | Redis container security context (certain specs are not allowed on a pod level), if readOnlyRootFilesystem is true, an emtpyDir will be mounted on the redis container |
| websocket.redis.enabled | bool | `true` | Enable deployment of the bundled Redis used by the `redis` websocket manager. Set to `false` when using an external Redis or when `websocket.manager` is empty (in-memory manager) |
| websocket.redis.image.pullPolicy | string | `"IfNotPresent"` | Redis image pull policy |
| websocket.redis.image.repository | string | `"redis"` | Redis image repository |
| websocket.redis.image.tag | string | `"7.4.12-alpine3.22"` | Redis image tag |
| websocket.redis.labels | object | `{}` | Redis labels |
| websocket.redis.podSecurityContext | object | `{}` | Redis pod security context |
| websocket.redis.pods.annotations | object | `{}` | Redis pod annotations |
| websocket.redis.pods.labels | object | `{}` | Redis pod labels |
| websocket.redis.resources | object | `{}` | Redis resources |
| websocket.redis.service.annotations | object | `{}` | Redis service annotations |
| websocket.redis.service.containerPort | int | `6379` | Redis container/target port |
| websocket.redis.service.labels | object | `{}` | Redis service labels |
| websocket.redis.service.nodePort | string | `""` | Redis service node port. Valid only when type is `NodePort` |
| websocket.redis.service.port | int | `6379` | Redis service port |
| websocket.redis.service.portName | string | `"http"` | Redis service port name. Istio needs this to be something like `tcp-redis` |
| websocket.redis.service.type | string | `"ClusterIP"` | Redis service type |
| websocket.redis.tolerations | list | `[]` | Redis tolerations for pod assignment |
| websocket.url | string | `""` | Override the Redis URL for websocket communication. If empty, automatically generates URL based on release name. Template: `redis://[:<password>@]<hostname>:<port>/<db>` |

### PostgreSQL configuration

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| postgresql.annotations | object | `{}` | PostgreSQL pod annotations |
| postgresql.affinity | object | `{}` | PostgreSQL affinity |
| postgresql.database | string | `"openwebui"` | Database name to create |
| postgresql.enabled | bool | `true` | Deploy the bundled PostgreSQL database (replaces SQLite). |
| postgresql.existingSecret | string | `""` | Existing Secret holding the password under key `postgres-password`; when set no chart-managed Secret is created. |
| postgresql.image.pullPolicy | string | `"IfNotPresent"` | PostgreSQL image pull policy |
| postgresql.image.repository | string | `"postgres"` | PostgreSQL image repository |
| postgresql.image.tag | string | `"16.16-alpine3.25"` | PostgreSQL image tag |
| postgresql.labels | object | `{}` | PostgreSQL pod labels |
| postgresql.nodeSelector | object | `{}` | PostgreSQL node selector |
| postgresql.password | string | `""` | Database password. Leave empty to auto-generate into Secret `<fullname>-postgresql` (kept across upgrades); set only to adopt an existing database. |
| postgresql.persistence.enabled | bool | `true` | Enable persistent storage for PostgreSQL |
| postgresql.persistence.size | string | `"8Gi"` | Size of the PostgreSQL PVC |
| postgresql.persistence.storageClass | string | `""` | Storage class for the PostgreSQL PVC |
| postgresql.resources | object | `{"limits":{"cpu":"1","memory":"1Gi"},"requests":{"cpu":"200m","memory":"256Mi"}}` | PostgreSQL resource requests and limits |
| postgresql.tolerations | list | `[]` | PostgreSQL tolerations |
| postgresql.user | string | `"openwebui"` | Database user to create |

### Bootstrap admin

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| adminUser.email | string | `"admin@open-webui.local"` | Email of the bootstrap admin account created at first startup when the database is empty (WEBUI_ADMIN_EMAIL). |
| adminUser.enabled | bool | `true` | Create the headless bootstrap admin at first startup; closes the fresh-database first-signup-becomes-admin race. |
| adminUser.existingSecret | string | `""` | Existing Secret holding the admin password under key `admin-password`; empty generates `<fullname>-admin`. |
| adminUser.name | string | `"Admin"` | Display name of the bootstrap admin account. |
| adminUser.password | string | `""` | Plaintext password (discouraged). Leave empty to generate a random password into `<fullname>-admin`. |

### PCAI platform configuration (ezua / ezafRootCa)

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| ezua.authorizationPolicy.enabled | bool | `false` | Put the platform oauth2-proxy SSO gate in front of the whole host (no notPaths carve-outs). Off by default: Open WebUI uses its own login/OIDC as the gate. |
| ezua.authorizationPolicy.matchLabels | object | `{"istio":"ingressgateway"}` | Selector for the real Istio gateway pods; any other selector makes the policy inert. |
| ezua.authorizationPolicy.namespace | string | `"istio-system"` | Namespace of the oauth2-proxy provider and of the AuthorizationPolicy object. |
| ezua.authorizationPolicy.providerName | string | `"oauth2-proxy"` | Provider name registered in the gateway extension config. |
| ezua.domainName | string | `"${DOMAIN_NAME}"` | Platform domain; PCAI substitutes it at import time. |
| ezua.selfSignedCert | bool | `false` | Clone the platform ingress cert into the release namespace (Kyverno ClusterPolicy). |
| ezua.virtualService.endpoint | string | `"open-webui.${DOMAIN_NAME}"` | Hostname the VirtualService serves and the OIDC callback is registered on. |
| ezua.virtualService.istioGateway | string | `"istio-system/ezaf-gateway"` | Istio gateway that fronts the VirtualService. |
| ezafRootCa.configMapKey | string | `"ezaf-root-ca.crt"` | Key in the ConfigMap that holds the CA bundle. |
| ezafRootCa.configMapName | string | `"ezaf-root-ca"` | ConfigMap created by the ezaf-root-ca trust bundle. |
| ezafRootCa.defaultMode | int | `420` | File mode of the mounted CA file. |
| ezafRootCa.enabled | bool | `false` | Mount the root CA ConfigMap and set REQUESTS_CA_BUNDLE / SSL_CERT_FILE / AIOHTTP_CLIENT_SESSION_SSL. |
| ezafRootCa.mountPath | string | `"/etc/ssl/certs/ca-certificates.crt"` | Mount path; also exported as the certificate env vars. |
| ezafRootCa.subPath | string | `"ca-certificates.crt"` | Path of the CA file inside the volume. |
| ezafRootCa.volumeName | string | `"ezaf-root-ca"` | Volume name. |

### Other Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Affinity for pod assignment |
| annotations | object | `{}` | Additional annotations to add to the Open WebUI deployment/statefulset metadata |
| args | list | `[]` | Open WebUI container arguments (overrides default) |
| clusterDomain | string | `"cluster.local"` | Value of cluster domain |
| command | list | `[]` | Open WebUI container command (overrides default entrypoint) |
| commonEnvVars | list | `[]` | Env vars added to the Open WebUI deployment, common across environments. Most up-to-date environment variables can be found here: https://docs.openwebui.com/getting-started/env-configuration/ (caution: environment variables defined in both `extraEnvVars` and `commonEnvVars` will result in a conflict. Avoid duplicates) |
| containerSecurityContext | object | `{}` | Configure container security context ref: <https://kubernetes.io/docs/tasks/configure-pod-container/security-context/#set-the-security-context-for-a-containe> |
| copyAppData.args | list | `[]` | Open WebUI copy-app-data init container arguments (overrides default) |
| copyAppData.command | list | `[]` | Open WebUI copy-app-data init container command (overrides default) |
| copyAppData.resources | object | `{}` | Resource requests and limits for the Open WebUI copy-app-data init container |
| databaseUrl | string | `""` | Configure database URL, needed to work with Postgres (example: `postgresql://<user>:<password>@<service>:<port>/<database>`), leave empty to use the default sqlite database. Alternatively, use extraEnvVars to construct the database URL by setting the `DATABASE_TYPE`, `DATABASE_USER`, `DATABASE_PASSWORD`, `DATABASE_HOST`, `DATABASE_PORT`and `DATABASE_NAME` environment variables. Each DATABASE_* var must be set or database will default to sqlite. |
| extraEnvFrom | list | `[]` | Env vars added from configmap or secret to the Open WebUI deployment. Most up-to-date environment variables can be found here: https://docs.openwebui.com/getting-started/env-configuration/ (caution: `extraEnvVars` will take precedence over the value from `extraEnvFrom`) |
| extraEnvVars | list | `[]` | Env vars added to the Open WebUI deployment. Most up-to-date environment variables can be found here: https://docs.openwebui.com/getting-started/env-configuration. Variables can be defined as list or map style. |
| extraInitContainers | list | `[]` | Additional init containers to add to the deployment/statefulset ref: <https://kubernetes.io/docs/concepts/workloads/pods/init-containers/> |
| extraLabels | object | `{}` | Additional custom labels to add to the Open WebUI deployment/statefulset metadata |
| extraResources | list | `[]` | Extra resources to deploy with Open WebUI |
| fullnameOverride | string | `""` | Override the full resource name completely. When set, this takes precedence over nameOverride and the standard naming convention. Leave empty to use the standard naming pattern. See the "Resource Naming" section in the README for details on how resources are named. |
| hostAliases | list | `[]` | HostAliases to be added to hosts-file of each container |
| nameOverride | string | `""` | Override the chart name used in resource names. When set, this replaces the chart name in the generated resource names (which combine release name and chart name). Example: with nameOverride="custom" and release "prod", resources become "prod-custom" |
| namespaceOverride | string | `""` | Provide a namespace in place of the default release namespace |
| nodeSelector | object | `{}` | Node labels for pod assignment. |
| podAnnotations | object | `{}` | Additional annotations to add to the Open WebUI pods |
| podLabels | object | `{}` | Additional custom labels to add to the Open WebUI pods |
| podSecurityContext | object | `{}` | Configure pod security context ref: <https://kubernetes.io/docs/tasks/configure-pod-container/security-context/#set-the-security-context-for-a-container> |
| priorityClassName | string | `""` | Priority class name for the Open WebUI pods |
| replicaCount | int | `1` | Number of Open WebUI replicas |
| resources | object | `{}` | Resource requests and limits for the Open WebUI container |
| revisionHistoryLimit | int | `10` | Revision history limit for the workload manager (deployment). |
| route.additionalRules | list | `[]` | Additional custom rules that can be added to the route |
| route.annotations | object | `{}` | Annotations to add to the route |
| route.apiVersion | string | `"gateway.networking.k8s.io/v1"` | Set the route apiVersion, e.g. gateway.networking.k8s.io/v1 or gateway.networking.k8s.io/v1alpha2 |
| route.backendRef.group | string | `""` | API group of the backend reference. Use "" for the core API group (which contains `Service`), or "multicluster.x-k8s.io" for `ServiceImport`. |
| route.backendRef.kind | string | `"Service"` | Kind of the backend reference, e.g. `Service` or `ServiceImport`. |
| route.backendRef.weight | int | `1` | Weight assigned to the backend reference for traffic distribution when multiple backendRefs are present. Must be in the range 0-1,000,000. |
| route.enabled | bool | `false` | Enables or disables the route |
| route.filters | list | `[]` | Filters define the filters that are applied to requests that match this rule. |
| route.hostnames | list | `[]` | Hostnames to match for the route |
| route.httpsRedirect | bool | `false` | Enables HTTPS redirect for the route |
| route.kind | string | `"HTTPRoute"` | Set the route kind Valid options are GRPCRoute, HTTPRoute, TCPRoute, TLSRoute, UDPRoute |
| route.labels | object | `{}` | Labels to add to the route |
| route.matches[0].path.type | string | `"PathPrefix"` | Path match type. Note that custom path prefix is not supported in Open WebUI, so any non-default value will break. See https://github.com/open-webui/open-webui/discussions/3431 |
| route.matches[0].path.value | string | `"/"` | Path match value |
| route.parentRefs | list | `[]` | References to the parent resources (e.g. Gateway) |
| route.redirect | object | `{}` | Configuration for the HTTP-to-HTTPS redirect route (only used when httpsRedirect is true) If redirect.parentRefs is set, it will be used as-is for the redirect route's parentRefs. Otherwise, the main route's parentRefs are used with sectionName defaulting to "http". |
| route.timeouts | object | `{}` | Timeouts for the route's default rule (requires Gateway API v1.0+) |
| runtimeClassName | string | `""` | Configure runtime class ref: <https://kubernetes.io/docs/concepts/containers/runtime-class/> |
| strategy | object | `{}` | Strategy for updating the workload manager: deployment or statefulset |
| tolerations | list | `[]` | Tolerations for pod assignment |
| topologySpreadConstraints | list | `[]` | Topology Spread Constraints for pod assignment |
| volumeMounts | object | `{"container":[],"initContainer":[]}` | Configure container volume mounts ref: <https://kubernetes.io/docs/tasks/configure-pod-container/configure-volume-storage/> |
| volumes | list | `[]` | Configure pod volumes ref: <https://kubernetes.io/docs/tasks/configure-pod-container/configure-volume-storage/> |
| workload.kind | string | `""` | Workload kind to use. Options are "Deployment", "StatefulSet". If not set, the chart will determine the kind based on persistence settings. NOTE: When using Deployment with local persistence and replicaCount > 1, ensure persistence.accessModes includes ReadWriteMany (RWX). |

----------------------------------------------

Autogenerated from chart metadata using [helm-docs](https://github.com/norwoodj/helm-docs/).
