# OpenBao 0.30.8 on AIE

OpenBao (the open-source fork of HashiCorp Vault) stores our application secrets. The deployment enables **two ways** for pods to receive secrets. Both can be used side by side: each one only acts on the pods that ask for it.

| | Agent Injector | CSI (Secrets Store CSI Driver) |
|---|---|---|
| How a pod opts in | Annotations on the pod | A `csi:` volume referencing a `SecretProviderClass` |
| Extra containers in the pod | Yes (init container + sidecar) | No |
| Where secrets appear | Files in `/vault/secrets/` | Files in the mounted volume (optionally also a K8s `Secret`) |
| Templating (e.g. `.env`, config files) | Yes | No (one key per file) |
| Kept up to date | Yes, by the sidecar | Yes, by the driver's rotation (every 2 min) |

Use one method per pod.

---

## Changes from the upstream chart

The OpenBao Helm chart is vendored in this repository from the official `openbao/openbao` chart. This section lists what differs from the upstream version, so that upgrades can re-apply the same changes.

### Changed files

- `values.yaml`
- Server templates that include the new labels

### Added files

- An Istio `VirtualService` template
- A `Secret` template with the S3 credentials for the snapshot agent

### Detailed changes

#### `values.yaml`

Values that differ from the upstream defaults:

| Area | Upstream default | Our value | Why |
|---|---|---|---|
| Server mode | Standalone, `file` storage | HA mode with **Raft**, `replicas: 1` | Raft is required for snapshots, and allows scaling to 3 replicas later without migrating storage |
| Raft node ID | `setNodeId: false` | `true` | Stable node name (`openbao-0`) |
| Disruption budget | Enabled | Disabled | With one replica, the chart sets `maxUnavailable: 0`, which would block every node drain |
| Server config | Default listener, no telemetry | Adds the `telemetry` blocks (listener + top level) | Exposes Prometheus metrics |
| Agent Injector | Enabled | Enabled | Kept on: one of the two ways pods receive secrets |
| CSI provider | Disabled | **Enabled** | The other way pods receive secrets (with the Secrets Store CSI Driver) |
| Data storage | Enabled | Enabled, `10Gi`, default StorageClass | Persistent Raft data |
| Audit storage | Disabled | **Enabled** | Disk space for the audit log |
| ServiceMonitor | Disabled | **Enabled** (PrometheusRule disabled) | Prometheus scraping via the Prometheus Operator |
| Snapshot agent | Disabled | **Enabled**: S3 endpoint over plain HTTP, path-style URLs, 14-day retention | Scheduled backups to S3 |


#### Server templates

The new label helpers are included in the metadata labels of the chart's resources.

#### Added: Istio `VirtualService`

Exposes the OpenBao UI and API through the Istio ingress gateway, routing to the `openbao` service on port `8200`. Without it, the UI is only reachable with a port-forward.

#### Added: snapshot agent S3 credentials `Secret`

A `Secret` named `openbao-s3-credentials` holding `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`, referenced by `snapshotAgent.s3CredentialsSecret`.

> ⚠️ **Not best practice.** As a plain template, the credentials end up in the chart's values or files in Git, readable by anyone with repository access, and they appear in the Helm release history. Better options:
>
> - Create the Secret **outside the chart** (once, by an administrator) and only reference its name in `values.yaml`.
> - Encrypt it in Git with **SOPS** or **Sealed Secrets**.
> - Sync it from a secrets store with the **External Secrets Operator**.
>
> Don't store these credentials in OpenBao itself: the backups must keep working when OpenBao is down.

### Net effect

The chart behaves like upstream OpenBao, plus:

- **Storage:** single-node Raft instead of file storage, ready to scale out.
- **Secret delivery:** both the injector and CSI are enabled.
- **Operations:** metrics for Prometheus, an audit-log volume, and scheduled S3 backups.
- **Platform integration:** our standard labels and an Istio `VirtualService` for access.
- **Open item:** the S3 credentials Secret should move out of the chart.

When upgrading to a newer upstream chart version, pull the new version, then re-apply the changes listed above. Keeping the customisations in `values.yaml` and separate added templates, rather than editing upstream templates, makes this easier.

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

---

## Backups: snapshot agent

The deployment also enables the **snapshot agent**, a CronJob that regularly takes a snapshot of all OpenBao data and uploads it to an S3-compatible bucket. Snapshots require OpenBao's **Raft** storage, which this deployment uses.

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

### Step 1: Create the bucket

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

### Step 2: Create the policy (UI terminal)

```
write sys/policies/acl/snapshot policy='path "sys/storage/raft/snapshot" { capabilities = ["read"] }'
```

The policy allows exactly one thing: reading (taking) a Raft snapshot.

```hcl
path "sys/storage/raft/snapshot" {
  capabilities = ["read"]
}
```

### Step 3: Create the role (UI terminal)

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

### Step 4: Verify

After the next scheduled run (every 15 minutes), open the `openbao-snapshots` bucket in the S3 console. A new `bao_<date>-<time>.snapshot` file should appear after each run.

> A backup is only proven once it has been restored. Test a restore on a separate, throwaway OpenBao, never on the live one: a restore replaces all of its data.