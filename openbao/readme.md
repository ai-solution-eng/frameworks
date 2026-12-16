# OpenBao on Kubernetes

> # ⚠️ Warning: This application must not be deployed in a project namespace
>
> **If you are unsure which namespace is the project namespace, please consult your platform administrator or team lead before deploying.**

OpenBao (the open-source fork of HashiCorp Vault) stores our application secrets. The deployment offers **three ways** for applications to receive them. They can be used side by side: each one only acts on the resources that ask for it.

| | Agent Injector | CSI (Secrets Store CSI Driver) | External Secrets Operator (ESO) |
|---|---|---|---|
| How it is requested | Annotations on the pod | A `csi:` volume referencing a `SecretProviderClass` | A `SecretStore` + `ExternalSecret` in the namespace |
| Extra containers in the pod | Yes (init container + sidecar) | No | No |
| Where secrets appear | Files in `/vault/secrets/` | Files in the mounted volume (optionally also a K8s `Secret`) | A normal Kubernetes `Secret` |
| Needs a running pod | Yes | Yes | **No** |
| Templating (e.g. `.env`, config files) | Yes | No (one key per file) | Yes (`target.template`) |
| Copy stored in etcd | No | Only with `syncSecret` | **Yes** |
| Kept up to date | Yes, by the sidecar | Yes, by the driver's rotation (every 2 min) | Yes, every `refreshInterval` |

Which one to use:

- **ESO**: default for apps and third-party Helm charts that expect a Kubernetes `Secret` (`envFrom`, `existingSecret: ...`).
- **CSI**: secrets as files that never become a Kubernetes `Secret`.
- **Injector**: rendered config files, or secrets that must be refreshed through a sidecar.

Use one method per application.

---

## Changes from the upstream OpenBao chart

The OpenBao Helm chart is vendored in this repository from the official `openbao/openbao` chart. This section lists what differs from the upstream version, so that upgrades can re-apply the same changes.

### Changed files

- `values.yaml`
- Server templates where labels were added

### Added files

- An Istio `VirtualService` template
- A `Secret` template with the S3 credentials for the snapshot agent
- A `Secret` template that generates the static auto-unseal key

### Detailed changes

#### `values.yaml`

Values that differ from the upstream defaults:

| Area | Upstream default | Our value | Why |
|---|---|---|---|
| Server mode | Standalone, `file` storage | HA mode with **Raft**, `replicas: 1` | Raft is required for snapshots, and allows scaling to 3 replicas later without migrating storage |
| Raft node ID | `setNodeId: false` | `true` | Stable node name (`openbao-0`) |
| Disruption budget | Enabled | Disabled | With one replica, the chart sets `maxUnavailable: 0`, which would block every node drain |
| Server config | Default listener, no telemetry | Adds the `telemetry` blocks (listener + top level) | Exposes Prometheus metrics |
| Seal | Shamir (manual unseal) | **`seal "static"`** with the key mounted from the `openbao-unseal` Secret (`server.extraVolumes`) | Automatic unseal after restarts |
| Agent Injector | Enabled | Enabled | Kept on: one of the two ways pods receive secrets |
| CSI provider | Disabled | **Enabled** | The other way pods receive secrets (with the Secrets Store CSI Driver) |
| Data storage | Enabled | Enabled, `10Gi`, default StorageClass | Persistent Raft data |
| Audit storage | Disabled | **Enabled** | Disk space for the audit log |
| ServiceMonitor | Disabled | **Enabled** (PrometheusRule disabled) | Prometheus scraping via the Prometheus Operator |
| Snapshot agent | Disabled | **Enabled**: S3 endpoint over plain HTTP, path-style URLs, 14-day retention | Scheduled backups to S3 |

#### Server templates

Our standard labels were added to the metadata labels of the chart's resources.

#### Added: Istio `VirtualService`

Exposes the OpenBao UI and API through the Istio ingress gateway, routing to the `openbao` service on port `8200`. Without it, the UI is only reachable with a port-forward.

#### Added: snapshot agent S3 credentials `Secret`

A `Secret` named `openbao-snapshot-secret` holding `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`, referenced by `snapshotAgent.s3CredentialsSecret`.

> ⚠️ **Not best practice.** As a plain template, the credentials end up in the chart's values or files in Git, readable by anyone with repository access, and they appear in the Helm release history. Better options:
>
> - Create the Secret **outside the chart** (once, by an administrator) and only reference its name in `values.yaml`.
> - Encrypt it in Git with **SOPS** or **Sealed Secrets**.
> - Sync it from a secrets store with the **External Secrets Operator**.
>
> Don't store these credentials in OpenBao itself: the backups must keep working when OpenBao is down.

#### Added: static auto-unseal key `Secret`

Generates the 32-byte key used by `seal "static"` on the first install, and reuses it afterwards:

```yaml
{{- $existing := lookup "v1" "Secret" .Release.Namespace "openbao-unseal" }}
apiVersion: v1
kind: Secret
metadata:
  name: openbao-unseal
  namespace: {{ .Release.Namespace }}
  annotations:
    helm.sh/resource-policy: keep
type: Opaque
data:
  {{- if $existing }}
  unseal-1.key: {{ index $existing.data "unseal-1.key" }}
  {{- else }}
  unseal-1.key: {{ randBytes 32 }}
  {{- end }}
```

- `randBytes 32` produces 32 cryptographically random bytes (base64-encoded).
- `lookup` reuses the existing key, so `helm upgrade` never replaces it.
- `helm.sh/resource-policy: keep` stops `helm uninstall` from deleting it.

> ⚠️ `lookup` returns nothing with `helm template`, `--dry-run` and Argo CD, so those renders contain a **new** key. Never apply such a render to a running vault: OpenBao would not unseal after its next restart. Deploy this chart with `helm install` / `helm upgrade` only.

### Net effect

The chart behaves like upstream OpenBao, plus:

- **Storage:** single-node Raft instead of file storage, ready to scale out.
- **Secret delivery:** both the injector and CSI are enabled.
- **Operations:** metrics for Prometheus, an audit-log volume, and scheduled S3 backups.
- **Unsealing:** automatic, with a static key generated by the chart.
- **Platform integration:** our standard labels and an Istio `VirtualService` for access.
- **Open item:** the S3 credentials Secret should move out of the chart.

When upgrading to a newer upstream chart version, pull the new version, then re-apply the changes listed above. Keeping the customisations in `values.yaml` and separate added templates, rather than editing upstream templates, makes this easier.

---

## Changes from the upstream External Secrets Operator chart

The ESO chart is vendored from the official `external-secrets/external-secrets` chart (`https://charts.external-secrets.io`, also published as `oci://ghcr.io/external-secrets/charts/external-secrets`) and installed in its own namespace, `external-secrets`. ESO is a CNCF project.

### Added files

- `crds/bundle.yaml`: all ESO CRDs as plain YAML, for the **same version** as the chart.

### Why the CRDs are in `crds/`

Upstream, ESO's CRDs are Helm templates owned by the release. That causes two problems: the install fails if the CRDs already exist in the cluster, and `helm uninstall` can delete them, together with every `SecretStore` and `ExternalSecret`.

Helm treats a chart's `crds/` folder differently:

| Action | Behaviour |
|---|---|
| `helm install`, CRDs missing | Installed |
| `helm install`, CRDs already exist | Skipped, no error |
| `helm uninstall` | CRDs left in place |
| `helm upgrade` | CRDs **not** updated |

`bundle.yaml` is the project's published CRD bundle (`deploy/crds/bundle.yaml` at the release tag), or the CRDs rendered from the chart with `helm template ... --set installCRDs=true`. It must contain no `{{ }}` template syntax. All 25 CRDs carry the `external-secrets.io/component` label.

**When upgrading ESO**, update the CRDs before the chart, because Helm doesn't:

```bash
kubectl apply --server-side -f ./charts/external-secrets/crds/bundle.yaml   # the new version's bundle
helm upgrade external-secrets ./charts/external-secrets -n external-secrets -f values-eso.yaml
```

### `values.yaml`

| Value | Upstream default | Our value | Why |
|---|---|---|---|
| `installCRDs` | `true` | `false` | CRDs come from `crds/bundle.yaml` instead of templates |
| `crds.create…` | `true` | `true` (unchanged) | Ignored while `installCRDs: false`. Setting them to `false` would also require disabling the matching `process…` controllers. |
| `leaderElect` | `false` | `true` | Only one controller replica reconciles at a time, including during rolling updates. Required if `replicaCount` > 1. |
| `vault.enableTokenCache` | `false` | `true` | Reuses the OpenBao token instead of logging in on every sync: fewer logins, fewer leftover tokens, smaller audit log. Role/policy changes apply after the cached token expires (role `ttl`). |
| `serviceMonitor.enabled` | `false` | `true` | ESO metrics in Prometheus. `additionalLabels` stays empty: our Prometheus (`kubeprom-prometheus`) has an empty `serviceMonitorSelector`, which selects all ServiceMonitors. |
| `resources` (controller, webhook, certController) | `{}` | Small requests, e.g. `cpu: 10m`, `memory: 64Mi` | Scheduling guarantees |
| Image repository | `ghcr.io/external-secrets/external-secrets` | Our mirror | Images are mirrored internally. `image.tag` stays `""`, so the tag is the chart's `appVersion`. |
| `certController.enablePartialCache` | `true` | `true` (unchanged) | The cert-controller only watches CRDs labelled `external-secrets.io/component` instead of every CRD in the cluster. Our bundle has the label. |
| `bitwarden-sdk-server.enabled` | `false` | `false` (unchanged) | Only needed for Bitwarden Secrets Manager. We use OpenBao through the built-in `vault` provider. |

Values that affect ESO's permissions, kept at their defaults:

- `rbac.serviceAccountTokenCreate: true`: ESO creates tokens for the ServiceAccount named in a `SecretStore` (`serviceAccountRef`). OpenBao roles limit which ServiceAccount and namespace may log in.
- `scopedRBAC: false`, `scopedNamespace: ""`: ESO watches all namespaces, so each namespace can have its own `SecretStore`.

---

## Initialization and auto-unseal

OpenBao encrypts all its data. At startup it is **sealed** and must decrypt its root key before it can serve requests. This deployment uses the **static seal**: the key that decrypts the root key is the 32-byte `unseal-1.key` stored in the `openbao-unseal` Secret, so OpenBao **unseals itself** on every start.

```mermaid
flowchart LR
    start["Pod starts or restarts"]
    secret[("Secret openbao-unseal<br/>unseal-1.key")]
    data[("Raft data on the PVC<br/>encrypted root key")]
    decrypt["OpenBao decrypts the root key<br/>with the static key"]
    ready["Unsealed and Ready"]

    start --> decrypt
    secret -- "static key" --> decrypt
    data -- "encrypted root key" --> decrypt
    decrypt --> ready
```

### Initialize (once)

A new vault has to be initialized once, after the first install. Run it from the CLI so the keys are saved straight to a file:

```bash
kubectl exec -n openbao openbao-0 -- bao operator init -recovery-shares=5 -recovery-threshold=3 -format=json > init.json
```

`init.json` contains:

```json
{
  "unseal_keys_b64": [],
  "recovery_keys_b64": ["...", "...", "...", "...", "..."],
  "recovery_keys_shares": 5,
  "recovery_keys_threshold": 3,
  "root_token": "s.XXXXXXXX"
}
```

| Field | Meaning |
|---|---|
| `unseal_keys_b64` | Empty: the static key does the unsealing |
| `recovery_keys_b64` | 5 emergency keys, any 3 needed. They authorize generating a new root token or rekeying. They **cannot unseal** the vault. |
| `root_token` | First login to the UI (method *Token*, namespace empty) |

Check that it worked:

```bash
kubectl exec -n openbao openbao-0 -- bao status
```

Expected: `Initialized: true`, `Sealed: false`, `Seal Type: static`.

> ⚠️ Run `init` **only once**. The keys cannot be shown again: if `init.json` is lost or empty, the vault has to be wiped and initialized again. Initializing from the UI shows the keys only on one page, which is easy to skip.

### Back up the unseal key

The unseal key is the **only** way to unseal this vault and to use its snapshots. The recovery keys cannot replace it. Copy it out of the Secret as **text** (base64):

```bash
kubectl get secret openbao-unseal -n openbao -o jsonpath='{.data.unseal-1\.key}'
```

The output is a 44-character base64 string. Store it in a password manager or other offline place.

Don't add `| base64 -d` when copying it: the decoded key is 32 **raw bytes**, not text, so the terminal shows unreadable characters. The base64 text is the same key in a form that can be copied and pasted.

### What to keep offline

| Item | Source | Needed for |
|---|---|---|
| Unseal key (base64 text) | `openbao-unseal` Secret | Unsealing, restoring snapshots |
| Recovery keys | `init.json` | New root token, rekeying |
| Root token | `init.json` | First login (revoke it once an admin login exists) |

Keep these apart from the S3 credentials, so that one leak doesn't expose both the snapshots and the key that decrypts them. Once they are stored, delete `init.json` from your machine.

### Restoring the Secret from the backup

If the `openbao-unseal` Secret is lost, the pod starts but stays **sealed**. Recreate the Secret from the base64 text:

```bash
echo '<base64 string>' | base64 -d > unseal-1.key
kubectl create secret generic openbao-unseal -n openbao --from-file=unseal-1.key=./unseal-1.key
rm unseal-1.key
kubectl delete pod -n openbao openbao-0      # restart: it unseals itself
```

### Day-to-day behaviour

- **Restarts, upgrades, node drains:** OpenBao unseals itself within seconds.
- **Emergency seal** (UI *Seal* button): the vault stays sealed until the pod is restarted.
- **Never remove the `seal "static"` block** or change the key in place. Changing seals requires a migration.

---

## How the Agent Injector works

```mermaid
flowchart LR
    req["Pod created with<br/>vault.hashicorp.com/agent-inject: true"]
    apiserver["Kubernetes API server"]
    webhook["Agent Injector<br/>(mutating webhook)"]

    subgraph pod["Pod (after mutation)"]
        init["1 · init container<br/>OpenBao Agent"]
        side["sidecar<br/>OpenBao Agent"]
        vol[("in-memory volume<br/>/vault/secrets/")]
        app["2 · app container"]
    end

    bao["OpenBao"]
    tr["Kubernetes API<br/>(TokenReview)"]

    req --> apiserver
    apiserver -- "admission request" --> webhook
    webhook -- "patched pod spec:<br/>agent containers + volume" --> apiserver
    apiserver -- "schedules" --> pod
    init -- "login (SA token)<br/>+ read secrets" --> bao
    side -- "renew token,<br/>re-read periodically" --> bao
    bao -- "validates SA token" --> tr
    init -- "writes files,<br/>then exits" --> vol
    side -- "updates files" --> vol
    app -- "reads files" --> vol
```

1. A pod is created with the injector annotations. The Kubernetes API server sends it to the injector's webhook before storing it.
2. The webhook returns a patched pod spec with an **init container**, a **sidecar** (both run the OpenBao Agent) and a shared in-memory volume.
3. The init container logs in with the pod's ServiceAccount token. OpenBao validates that token with the Kubernetes API, then the agent fetches the secrets, writes them to `/vault/secrets/` and exits. Only then does the app container start.
4. The sidecar keeps renewing its OpenBao token and periodically re-reads the secrets, updating the files when they change.

Example annotations:

```yaml
metadata:
  annotations:
    vault.hashicorp.com/agent-inject: "true"
    vault.hashicorp.com/role: "test-demo"
    vault.hashicorp.com/agent-inject-secret-db.txt: "secret/data/test/demo/db"
```

> The injector's webhook is the `vault-k8s` component, so annotations use the `vault.hashicorp.com/` prefix.

---

## How the CSI method works

```mermaid
flowchart LR
    subgraph pod["Pod"]
        app["app container"]
        vol[("CSI volume<br/>/mnt/secrets/")]
    end

    kubelet["kubelet<br/>(pod's node)"]
    spc["SecretProviderClass<br/>(role + secret paths)"]
    driver["Secrets Store CSI Driver<br/>(DaemonSet, every node)"]
    provider["OpenBao CSI provider<br/>(DaemonSet, every node)"]
    k8sapi["Kubernetes API<br/>(TokenRequest / TokenReview)"]
    bao["OpenBao"]
    ksecret[("Kubernetes Secret<br/>(optional, for env vars)")]

    kubelet -- "mount volume" --> driver
    driver -- "reads" --> spc
    driver -- "gRPC (unix socket):<br/>params + pod info" --> provider
    provider -- "SA token for the pod" --> k8sapi
    provider -- "login + read secrets" --> bao
    bao -- "validates SA token" --> k8sapi
    provider -- "returns contents" --> driver
    driver -- "writes files" --> vol
    driver -. "syncs (optional)" .-> ksecret
    app -- "reads files" --> vol
```

1. The pod declares a `csi:` volume that points to a `SecretProviderClass`. Before starting the pod, the kubelet on its node asks the Secrets Store CSI Driver to mount that volume.
2. The driver reads the `SecretProviderClass` and passes its parameters and the pod's details to the OpenBao CSI provider over a local socket.
3. The provider requests a short-lived token for the pod's ServiceAccount from the Kubernetes API, then logs in to OpenBao with it. OpenBao validates the token with the Kubernetes API, then the provider reads the secrets.
4. The provider returns the contents to the driver, which writes them as files into the pod's volume. Optionally, the driver also syncs them to a Kubernetes `Secret` so they can be used as environment variables.
5. Every 2 minutes the driver asks the provider again and updates the files if the values changed.

### Process

```mermaid
sequenceDiagram
    autonumber
    participant K as kubelet
    participant D as CSI driver
    participant P as OpenBao CSI provider
    participant B as OpenBao
    participant A as Kubernetes API
    participant C as App container

    K->>D: Mount volume (SecretProviderClass "demo")
    D->>P: Mount request (SPC params + pod info)
    P->>A: TokenRequest for SA demo (bound to the pod)
    A-->>P: Short-lived SA token (JWT)
    P->>B: Login: auth/kubernetes/login (role test-demo, JWT)
    B->>A: TokenReview (is this JWT valid?)
    A-->>B: Valid: SA demo, ns test-openbao
    B->>B: Check role bindings, attach policy test-demo
    B-->>P: OpenBao token (policy test-demo, ttl 20m)
    P->>B: GET secret/data/test/demo/db
    B->>B: Policy allows read on secret/data/test/demo/*
    B-->>P: {username, password}
    P-->>D: Contents of object "password"
    D->>D: Write /mnt/secrets/password (tmpfs)
    D-->>K: Volume mounted
    K->>C: Start container
    C->>C: Read /mnt/secrets/password

    loop Every rotationPollInterval (2m)
        K->>D: Republish volume
        D->>P: Mount request
        P->>B: GET secret (cached token, or new login if expired)
        B-->>P: Current value
        P-->>D: Contents
        D->>D: Update file if changed
    end
```

The 20-minute `ttl` only applies to the OpenBao token the provider uses to fetch. When it expires, the provider logs in again. The app can read the mounted file for the whole life of the pod.

---

## How the External Secrets Operator works

```mermaid
flowchart LR
    subgraph ns["Application namespace"]
        sa["ServiceAccount<br/>openbao-reader"]
        store["SecretStore<br/>(OpenBao address, mount,<br/>auth role)"]
        es["ExternalSecret<br/>(which secret,<br/>refreshInterval)"]
        ksecret[("Kubernetes Secret")]
        pod["App pod<br/>envFrom / volume"]
    end

    eso["ESO controller<br/>(namespace external-secrets)"]
    k8sapi["Kubernetes API<br/>(TokenRequest / TokenReview)"]
    bao["OpenBao"]

    eso -- "reads" --> store
    eso -- "reads" --> es
    eso -- "token for SA" --> k8sapi
    sa -. "identity used by" .-> store
    eso -- "login + read secret" --> bao
    bao -- "validates SA token" --> k8sapi
    eso -- "creates / updates" --> ksecret
    pod -- "uses" --> ksecret
```

1. A **`SecretStore`** describes **how to reach OpenBao**: the address, the KV mount, and which Kubernetes auth role and ServiceAccount to log in with. It is namespaced, so each namespace has its own store and its own permissions.
2. An **`ExternalSecret`** describes **what to fetch**: which secret in the store, which Kubernetes `Secret` to create, and how often to refresh it.
3. The ESO controller requests a token for the store's ServiceAccount, logs in to OpenBao, reads the secret, and creates or updates the Kubernetes `Secret`.
4. Pods use that `Secret` like any other, through `envFrom`, `secretKeyRef` or a volume. They need no annotations, volumes or extra containers.

Installing ESO doesn't connect anything to OpenBao. The connection is defined by each `SecretStore`, and ESO validates it when the store is created.

### Process

```mermaid
sequenceDiagram
    autonumber
    participant E as ESO controller
    participant A as Kubernetes API
    participant B as OpenBao

    Note over E: SecretStore "openbao" created
    E->>A: TokenRequest for SA openbao-reader
    A-->>E: Short-lived SA token (JWT)
    E->>B: Login: auth/kubernetes/login (role eso-test, JWT)
    B->>A: TokenReview (is this JWT valid?)
    A-->>B: Valid: SA openbao-reader, ns test-openbao
    B-->>E: OpenBao token (policy eso-test, ttl 20m)
    Note over E: SecretStore status: Valid

    Note over E: ExternalSecret "demo-db" created
    E->>B: GET secret/data/test/demo/db (cached token)
    B-->>E: {username, password}
    E->>A: Create Secret demo-db
    Note over E: ExternalSecret status: SecretSynced

    loop Every refreshInterval (1h)
        E->>B: GET secret (cached token, or new login if expired)
        B-->>E: Current value
        E->>A: Update Secret demo-db if changed
    end
```

Pods that read the `Secret` as **environment variables** only see a new value after a restart. Pods that mount it as a **volume** see it after kubelet's sync (about a minute).

---

## Tutorial: giving a pod access to a secret

Everything below is done in the **OpenBao UI**. The policy and role are created from the **UI terminal** (the `>_` icon, top right).

What we are building:

```mermaid
flowchart LR
    sa["ServiceAccount<br/><b>demo</b><br/>ns: test-openbao"]
    role["Role<br/><b>test-demo</b><br/>(Kubernetes auth)"]
    policy["Policy<br/><b>test-demo</b><br/>read"]
    secret[("KV v2<br/><b>secret/test/demo/*</b>")]

    sa -- "is bound to" --> role
    role -- "grants" --> policy
    policy -- "allows read on" --> secret
```

A pod running as ServiceAccount `demo` in namespace `test-openbao` can log in through role `test-demo`, which grants policy `test-demo`, which allows reading the secrets under `secret/test/demo/`.

### Step 1: Enable the KV secrets engine

*Secrets Engines → Enable new engine → **KV** (Generic)*

| Field | Value |
|---|---|
| Path | `secret` |
| Version | 2 |
| Maximum number of versions | empty (keeps 10) |
| Require Check and Set | unchecked |
| Automate secret deletion | off |
| Method Options | defaults |

Click **Enable Engine**.

> Choose **KV**, not the "Kubernetes" secrets engine. That one generates Kubernetes API credentials; it doesn't store app secrets.

### Step 2: Create the secret

*Secrets Engines → `secret/` → Create secret*

| Field | Value |
|---|---|
| Path for this secret | `test/demo/db` |
| Secret data | `username` = `demo`, `password` = `changeme` |

Click **Save**. The UI shows the secret as `secret/test/demo/db`. Internally, KV v2 stores the values at `secret/data/test/demo/db`. That `data/` path is the one used by policies and by pods.

### Step 3: Enable Kubernetes auth

*Access → Authentication Methods → Enable new method → **Kubernetes***

| Field | Value |
|---|---|
| Path | `kubernetes` |
| List method when unauthenticated, Local, Seal wrap | unchecked |
| Lease TTLs, Token Type | defaults |

Click **Enable Method**, then on **Configure**:

| Field | Value |
|---|---|
| Kubernetes host | `https://kubernetes.default.svc.cluster.local` |
| Kubernetes CA Certificate | empty |
| Disable use of local CA and service account JWT | **unchecked** |
| Kubernetes Options | empty |

Click **Save**. Because OpenBao runs inside the cluster, it uses its own pod's CA and ServiceAccount to ask the Kubernetes API whether the tokens that pods present are valid.

### Step 4: Create the policy (UI terminal)

```
write sys/policies/acl/test-demo policy='path "secret/data/test/demo/*" { capabilities = ["read"] }'
```

The policy grants `read` on every secret under `secret/test/demo/`:

```hcl
path "secret/data/test/demo/*" {
  capabilities = ["read"]
}
```

- `secret` is the KV mount, and `data` is the KV v2 prefix for secret values.
- `test/demo` is the folder, and `*` matches everything below it.

The policy then appears under *Policies → ACL Policies*.

### Step 5: Create the role (UI terminal)

Paste it as **one line**:

```
write auth/kubernetes/role/test-demo bound_service_account_names=demo bound_service_account_namespaces=test-openbao policies=test-demo ttl=20m
```

| Parameter | Meaning |
|---|---|
| `bound_service_account_names` | Which ServiceAccount may log in |
| `bound_service_account_namespaces` | Which **Kubernetes** namespace that ServiceAccount must be in |
| `policies` | What the login is allowed to do |
| `ttl` | Lifetime of the OpenBao token issued at login |

Check it with:

```
read auth/kubernetes/role/test-demo
```

### Step 6: Deploy the pod (CSI)

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: demo
  namespace: test-openbao
---
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: demo
  namespace: test-openbao
spec:
  provider: openbao
  parameters:
    roleName: "test-demo"
    vaultAddress: "http://openbao.openbao:8200"
    objects: |
      - objectName: "password"
        secretPath: "secret/data/test/demo/db"
        secretKey: "password"
---
apiVersion: v1
kind: Pod
metadata:
  name: demo
  namespace: test-openbao
spec:
  serviceAccountName: demo
  containers:
    - name: app
      image: busybox
      command: ["sleep", "3600"]
      volumeMounts:
        - name: secrets
          mountPath: /mnt/secrets
          readOnly: true
  volumes:
    - name: secrets
      csi:
        driver: secrets-store.csi.k8s.io
        readOnly: true
        volumeAttributes:
          secretProviderClass: demo
```

| Field | Meaning |
|---|---|
| `roleName` | The OpenBao role from Step 5 |
| `vaultAddress` | The OpenBao service (`<service>.<namespace>:8200`) |
| `secretPath` | API path of the secret (with `data/`) |
| `secretKey` | Which key of the secret goes into the file |
| `objectName` | File name inside the mount |

### Step 7: Verify

```bash
kubectl exec -n test-openbao demo -- cat /mnt/secrets/password
```

Expected output:

```
changeme
```

The whole chain works: ServiceAccount → role → policy → secret → file in the pod.

To see rotation, change `password` in the UI (*secret/test/demo/db → Create new version*), wait about 2 minutes and check the file again.

### Step 8: Deploy a pod with the Agent Injector

The same role `test-demo` also works for the injector, because it is bound to the same ServiceAccount (`demo` in `test-openbao`). No extra OpenBao configuration is needed.

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: demo-injector
  namespace: test-openbao
  annotations:
    vault.hashicorp.com/agent-inject: "true"
    vault.hashicorp.com/role: "test-demo"
    vault.hashicorp.com/agent-inject-secret-db.txt: "secret/data/test/demo/db"
    vault.hashicorp.com/agent-inject-template-db.txt: |
      {{- with secret "secret/data/test/demo/db" -}}
      DB_USER={{ .Data.data.username }}
      DB_PASSWORD={{ .Data.data.password }}
      {{- end }}
spec:
  serviceAccountName: demo
  containers:
    - name: app
      image: busybox
      command: ["sleep", "3600"]
```

| Annotation | Meaning |
|---|---|
| `agent-inject: "true"` | Ask the webhook to inject the OpenBao Agent into this pod |
| `role` | The OpenBao role from Step 5 |
| `agent-inject-secret-db.txt` | Fetch this secret and write it to `/vault/secrets/db.txt` |
| `agent-inject-template-db.txt` | How to format that file (here as `.env` lines) |

> **Deploying from a Helm chart:** Helm treats `{{ ... }}` as its own template syntax and fails with `function "secret" not defined`. Wrap the agent template in Helm's raw-string syntax so it is passed through untouched:
>
> ```yaml
>     vault.hashicorp.com/agent-inject-template-db.txt: |
>       {{`{{- with secret "secret/data/test/demo/db" -}}
>       DB_USER={{ .Data.data.username }}
>       DB_PASSWORD={{ .Data.data.password }}
>       {{- end }}`}}
> ```

The pod shows **2/2** containers: the app plus the agent sidecar added by the webhook. An init container also ran before the app started.

### Step 9: Verify the injector

```bash
kubectl exec -n test-openbao demo-injector -c app -- cat /vault/secrets/db.txt
```

Expected output:

```
DB_USER=demo
DB_PASSWORD=changeme
```

Both methods now deliver the same secret: as a single-value file through CSI, and as a rendered `.env` file through the injector. When the secret changes in the UI, the injector's sidecar picks it up on its next periodic re-read (every 5 minutes by default).

### Step 10: Create the ESO policy and role (UI terminal)

ESO logs in with its own ServiceAccount (`openbao-reader`), so it gets its own role. The policy grants the same read access as `test-demo`.

```
write sys/policies/acl/eso-test policy='path "secret/data/test/demo/*" { capabilities = ["read"] }'
```

Paste as **one line**:

```
write auth/kubernetes/role/eso-test bound_service_account_names=openbao-reader bound_service_account_namespaces=test-openbao policies=eso-test ttl=20m
```

### Step 11: Create the SecretStore

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: openbao-reader
  namespace: test-openbao
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: openbao
  namespace: test-openbao
spec:
  provider:
    vault:
      server: http://openbao-active.openbao.svc.cluster.local:8200
      path: secret
      version: v2
      auth:
        kubernetes:
          mountPath: kubernetes
          role: eso-test
          serviceAccountRef:
            name: openbao-reader
```

| Field | Meaning |
|---|---|
| `provider.vault` | ESO's Vault provider, which works with OpenBao |
| `server` | The active OpenBao node (`openbao-active` service) |
| `path` | The KV mount (`secret`), without `data/` |
| `version` | KV engine version |
| `auth.kubernetes.mountPath` | Where the Kubernetes auth method is mounted |
| `auth.kubernetes.role` | The OpenBao role from Step 10 |
| `serviceAccountRef` | The ServiceAccount ESO logs in as |

The store should show `Valid` / `READY True`: ESO has already logged in to OpenBao successfully.

### Step 12: Create the ExternalSecret

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: demo-db
  namespace: test-openbao
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: openbao
    kind: SecretStore
  target:
    name: demo-db
  dataFrom:
    - extract:
        key: test/demo/db
```

| Field | Meaning |
|---|---|
| `refreshInterval` | How often ESO re-reads the secret from OpenBao |
| `secretStoreRef` | Which store (connection) to use |
| `target.name` | Name of the Kubernetes `Secret` to create |
| `dataFrom.extract.key` | Path of the secret inside the mount (`test/demo/db`), without `secret/` or `data/`. All its keys (`username`, `password`) are copied. |

To copy only some keys, or rename them, use `data` instead of `dataFrom`:

```yaml
  data:
    - secretKey: DB_PASSWORD        # key in the Kubernetes Secret
      remoteRef:
        key: test/demo/db
        property: password          # key in OpenBao
```

> Use a **new** name for `target.name`. With the default `creationPolicy: Owner`, ESO refuses to take over a Secret it didn't create.

The `ExternalSecret` should show `SecretSynced` / `READY True`, and a Kubernetes `Secret` named `demo-db` now exists. Pods use it like any other Secret:

```yaml
envFrom:
  - secretRef:
      name: demo-db
```

### Step 13: Verify ESO

```bash
kubectl get secret demo-db -n test-openbao -o jsonpath='{.data.password}' | base64 -d
```

Expected output:

```
changeme
```

All three methods now deliver the same secret from OpenBao.

---

## Backups: snapshot agent

The deployment has the snapshot agent switched off by the default.  It can be enabled if needed. The **snapshot agent**, a CronJob that regularly takes a snapshot of all OpenBao data and uploads it to an S3-compatible bucket. Snapshots require OpenBao's **Raft** storage, which this deployment uses.

```mermaid
flowchart LR
    cron["CronJob<br/>openbao-snapshot"]
    bao["OpenBao<br/>(Raft storage)"]
    s3[("S3 bucket<br/>openbao-snapshots")]

    cron -- "1 · login<br/>(Kubernetes auth, role snapshot)" --> bao
    cron -- "2 · take snapshot<br/>sys/storage/raft/snapshot" --> bao
    cron -- "3 · upload<br/>bao_YYYY-MM-DD-HHMM.snapshot" --> s3
    cron -- "4 · delete snapshots<br/>older than 14 days" --> s3
```

Each run creates a **new** file named after its date and time (for example `bao_2026-11-30-1711.snapshot`). Files older than the retention period (14 days) are deleted automatically. Snapshots are encrypted by OpenBao and can only be used with this vault's unseal keys.

### Step 1: Enable and configure the agent

The snapshot agent is disabled by default. Set `snapshotAgent.enabled: true` in the Helm values used to install or upgrade the chart. Configure the S3 endpoint, bucket, URI, and retention for your S3 provider; for example:

```yaml
snapshotAgent:
  enabled: true
  s3CredentialsSecret: openbao-snapshot-secret
  config:
    s3Host: "<S3_ENDPOINT>"
    s3Bucket: "openbao-snapshots"
    s3Uri: "s3://openbao-snapshots"
    s3ExpireDays: "14"
```

Replace `<S3_ENDPOINT>` with the endpoint for your S3-compatible service. If that S3 service (for example, MinIO) is reachable at an IP and port over plain HTTP, set `s3Host` to that `IP:PORT` and add `--no-ssl` and `--host-bucket` with the same endpoint to `s3cmdExtraFlag`:

```yaml
snapshotAgent:
  config:
    s3Host: "192.0.2.10:9000"
    s3cmdExtraFlag: "-v --no-ssl --host-bucket=192.0.2.10:9000"
```

Replace the example address with your service's IP and port. For an HTTPS endpoint, omit `--no-ssl`; keep `--host-bucket` set to the endpoint when using an IP address.

The chart's `0.30.8/templates/added/snapshot-secret.yaml` template contains placeholder credentials. Before deploying this template, replace `<ACCESS_KEY_ID>` and `<SECRET_ACCESS_KEY>` with the access key ID and secret access key issued for the snapshot bucket. The template uses Kubernetes `stringData`, so enter the values as plain text (do not base64-encode them). Keep the Secret name `openbao-snapshot-secret` in sync with `snapshotAgent.s3CredentialsSecret`, and make sure its namespace matches the Helm release namespace. Never commit real credentials to Git. For a Secret provisioned outside the chart, do not render this template; if credentials must be managed in Git, encrypt them.

### Step 2: Create the bucket

The agent only uploads files. It does **not** create the bucket, so create it once beforehand.

In your S3 storage's web console (for example the MinIO Console):

1. Sign in with an admin account.
2. *Buckets → Create bucket*.
3. Name: `openbao-snapshots` (must match the bucket configured for the snapshot agent).
4. Create.

The credentials used by the snapshot agent only need these permissions on that bucket:

| Permission | Used for |
|---|---|
| `PutObject` | Uploading snapshots |
| `GetObject`, `ListBucket` | Listing existing snapshots |
| `DeleteObject` | Removing snapshots older than the retention period |

### Step 3: Create the policy (UI terminal)

```
write sys/policies/acl/snapshot policy='path "sys/storage/raft/snapshot" { capabilities = ["read"] }'
```

The policy allows exactly one thing: reading (taking) a Raft snapshot.

```hcl
path "sys/storage/raft/snapshot" {
  capabilities = ["read"]
}
```

### Step 4: Create the role (UI terminal)

Paste it as **one line**:

```
write auth/kubernetes/role/snapshot bound_service_account_names=openbao-snapshot bound_service_account_namespaces=openbao policies=snapshot ttl=1h
```

| Parameter | Value | Meaning |
|---|---|---|
| `bound_service_account_names` | `openbao-snapshot` | The ServiceAccount the snapshot CronJob runs as |
| `bound_service_account_namespaces` | `openbao` | The snapshot agent runs in OpenBao's own namespace |
| `policies` | `snapshot` | The policy from Step 2 |
| `ttl` | `1h` | Lifetime of the token used for each run |

The role name must be `snapshot`, matching the role the agent is configured to log in with.

### Step 5: Verify

After the next scheduled run (every 15 minutes), open the `openbao-snapshots` bucket in the S3 console. A new `bao_<date>-<time>.snapshot` file should appear after each run.

> A backup is only proven once it has been restored. Test a restore on a separate, throwaway OpenBao, never on the live one: a restore replaces all of its data.