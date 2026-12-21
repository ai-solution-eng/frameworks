# Langfuse on HPE Private Cloud AI (PCAI)

Langfuse is an open-source LLM engineering platform for observability, tracing, prompt
management, and evaluation. This directory packages Langfuse as an importable PCAI
framework.

## What is in this directory

| Path | What it is | Status |
|---|---|---|
| [`langfuse-2.4.1-v4.98.0/`](langfuse-2.4.1-v4.98.0/) | PCAI chart source for Langfuse Helm chart `2.4.1-pcai.1` (upstream chart 2.4.1, app 4.98.0) | **current** |
| [`langfuse-2.4.1-pcai.1-v4.98.0.tgz`](langfuse-2.4.1-pcai.1-v4.98.0.tgz) | Built Langfuse chart to upload to PCAI | **current** |
| [`clickhouse-operator-0.0.10/`](clickhouse-operator-0.0.10/) | Required ClickHouse operator framework; import before Langfuse | **prerequisite** |
| [`clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz) | Built ClickHouse operator chart to upload to PCAI | **prerequisite** |
| [`porting.md`](porting.md) | Porting decisions, platform caveats, upgrade notes, verification steps, and maintenance rules | reference |

Older Langfuse packages (1.5.x and 2.2.4) were removed in the 2.4.1 port. The app version
jump from 4.75.0 to 4.98.0 also picks up the fix for CVE-2026-134835 (GitHub Enterprise
SSO baseUrl SSRF; affects < 4.82.0); see the upgrade notes in [`porting.md`](porting.md).

## Deploy to a customer cluster

There are two UI imports. The order matters: the Langfuse chart creates ClickHouse custom
resources, so the ClickHouse operator CRDs must already exist.

| # | Upload | Namespace | In the wizard |
|---|---|---|---|
| 1 | [`clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-0.0.10/clickhouse-operator-helm-0.0.10.tgz) | `clickhouse` | Edit Chart: turn **Wait** ON; leave the framework/release name at its default |
| 2 | [`langfuse-2.4.1-pcai.1-v4.98.0.tgz`](langfuse-2.4.1-pcai.1-v4.98.0.tgz) | `langfuse` | Leave the Configure box empty unless you need to override a value below |

Wait for import 1 to reach Success before starting import 2. That means the operator
Deployment is Ready. Import 2 normally reaches Success in 5–10 minutes: the install job
runs, the ClickHouse version-probe Job completes, ClickHouse and its keepers start, and
the Langfuse web pod becomes Ready. If the operator is missing, the Langfuse preflight
fails fast with a clear CRD error.

The operator is cluster-wide. Import it once per cluster; multiple Langfuse releases can
share it. Importing the operator twice gives you two controllers reconciling the same
resources.

### First login — claim the owner account immediately

No bootstrap credentials are shipped. Open `https://<release-name>.<domain>` (for example
`https://langfuse.aiedemo.com`), pass the platform SSO gate, then use **Sign up** — the
first account becomes the organisation owner. Langfuse has no built-in admin account,
so sign-up stays open until that first account exists.

> **Claim the first account right after the import succeeds.** The platform oauth2-proxy
> gate admits any account that can authenticate to the platform, including pending or
> non-admin platform accounts you do not intend to be Langfuse admins. On an empty
> database, the first person who completes **Sign up** becomes the Langfuse owner.
> Import when an operator is ready to claim it.

Two ways to close the first-signup window:

- **Claim then close sign-up:** sign up as the intended admin immediately, then set
  `langfuse.features.signUpDisabled: true` in the Configure box and upgrade the release.
  `AUTH_DISABLE_SIGNUP` blocks all new accounts, including invited users; only existing
  users can sign in while it is true. Reopen sign-up temporarily or use Langfuse's
  user-provisioning API to add users later.
- **Bootstrap with init credentials:** supply `LANGFUSE_INIT_USER_EMAIL`,
  `LANGFUSE_INIT_USER_PASSWORD`, `LANGFUSE_INIT_USER_NAME` and the `LANGFUSE_INIT_ORG_*` /
  `LANGFUSE_INIT_PROJECT_*` variables at import time — in `langfuse.additionalEnv` (with
  the password read from an existing Kubernetes Secret via `valueFrom.secretKeyRef`) or
  via `langfuse.additionalEnvFrom` — together with
  `langfuse.features.signUpDisabled: true`. Langfuse reads `LANGFUSE_INIT_*` only while
  the database is empty; remove the Secret reference after first boot.

For SSO all the way into Langfuse, configure `langfuse.auth.providers` (Auth.js OIDC
providers) and `langfuse.auth.disableUsernamePassword: true`. The platform oauth2-proxy
gate remains in front of the whole host either way. Chart 2.4.1 keeps the upstream auth
defaults: password login and public sign-up are on, OIDC providers are opt-in.

### Generated secrets

The chart does not commit passwords, salts, or API keys. On first install it generates
the application secrets and datastore credentials into Kubernetes Secrets annotated
`helm.sh/resource-policy: keep`, so upgrades and `helm uninstall` do not rotate them:

| Secret | Contents |
|---|---|
| `<release>-langfuse-app` | `salt` (API-key hashing), `encryption-key`, `nextauth-secret` (NextAuth JWT and email tokens) |
| `<release>-langfuse-clickhouse-auth` | `password` (ClickHouse `default` user, shared by Langfuse and the `ClickHouseCluster`) |
| `langfuse-postgresql-auth` | `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `USERDB_USER`, `USERDB_PASSWORD` |
| `langfuse-redis-auth` | `default` (Valkey ACL user name and password) |
| `langfuse-s3-auth` | `accessKey`, `secretKey`, `seaweedfs_s3_config` |

Read a value with `kubectl`:

```bash
kubectl -n langfuse get secret <release>-langfuse-app -o jsonpath='{.data.salt}' | base64 -d
kubectl -n langfuse get secret langfuse-postgresql-auth -o jsonpath='{.data.USERDB_PASSWORD}' | base64 -d
```

The datastore Secret names are fixed defaults. When running two Langfuse releases in one
namespace, override the matching `*.existingSecret` values so each release has its own
secrets. Replacing the generated `salt` invalidates existing API keys, and replacing
`encryption-key` makes previously encrypted data unreadable. Pin them with
`langfuse.salt.value`/`secretKeyRef` (and likewise `encryptionKey`, `nextauth.secret`) when
using a GitOps renderer that cannot use Helm `lookup`.

### Values you may need to override at import

| Value | Default | Change it when |
|---|---|---|
| `ezua.virtualService.endpoint` | `${RELEASE_NAME}.${DOMAIN_NAME}` | Placeholders are not substituted, or the public URL differs |
| `clickhouse.cluster.storage.size` | `50Gi` | The project storage quota is smaller |
| `s3.allInOne.data.size` | `50Gi` | The project storage quota is smaller |
| `ezua.vendorLabels.includePods` | `false` | You want vendor labels on Pods too **and** the cluster policy `assign-custom-scheduler-for-ezua-user-vendor-pods` is scoped to `operations: [CREATE]` |
| `ezua.selfSignedCert` | `false` | Pods report TLS errors trusting the in-cluster ingress certificate |
| `langfuse.features.signUpDisabled` | `false` | The owner account is claimed and you want to close public sign-up (existing users keep signing in; new accounts are blocked) |
| `langfuse.waitForDependencies.enabled` | `false` | Namespaces do not inject Istio sidecars and you want web/worker to wait for Postgres and ClickHouse |
| `langfuse.additionalEnv` | RFC1918 LLM allowlist | You need other model-endpoint ranges, `LANGFUSE_INIT_*` bootstrap credentials, or OIDC settings |

See [`porting.md`](porting.md) for the detailed chart decisions, the 2.2.4 → 2.4.1 upgrade
notes, platform quirks, and the acceptance checklist.
