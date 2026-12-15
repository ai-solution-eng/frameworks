# Porting ClickHouse Operator to HPE Private Cloud AI (PCAI)

## 1. Summary

| Item | Value |
|---|---|
| Chart name | `clickhouse-operator-helm` (unchanged — the PCAI tile and `hpe-ezua/app` label depend on it) |
| PCAI chart version | `0.0.10` |
| Upstream basis | `clickhouse-operator-helm` chart 0.0.8, operator image `v0.0.8` |
| Source | [`0.0.10/`](0.0.10/) |
| Package | [`clickhouse-operator-helm-0.0.10.tgz`](clickhouse-operator-helm-0.0.10.tgz) |
| Import order | Import this framework **before** Langfuse, once per cluster |

The operator is cluster-wide and has no user interface. It watches
`ClickHouseCluster` and `KeeperCluster` resources in every namespace and turns them
into ClickHouse pods, Services, and PVCs. Langfuse Helm chart v2.0.0 and later create
those resources instead of bundling ClickHouse, so this framework is a prerequisite for
Langfuse v4.

## 2. Changes from the upstream chart

### 2.1 PCAI vendor labels on the manager pod

`values.yaml` adds the platform labels to the operator manager pod:

```yaml
manager:
  pod:
    labels:
      hpe-ezua/app: clickhouse-operator-helm
      hpe-ezua/type: vendor-service
```

The EzAppConfig controller decides whether the tile is **Ready** from pods carrying
`hpe-ezua/app=<imported app name>` and `hpe-ezua/type=vendor-service`. `hpe-ezua/app`
must match the app name PCAI imported — the chart name shown on the tile,
`clickhouse-operator-helm`, not the trimmed `clickhouse-operator` used by the chart's
own Kubernetes labels. If either label is missing or wrong, the tile stays **Unknown**.
If you import the chart under a different application name, update `hpe-ezua/app` to
match it.

### 2.2 Controller resources

The upstream default memory limit of 128Mi is too small on clusters with a few hundred
namespaces. The controller is OOMKilled (exit 137) and sits in CrashLoopBackOff. This
package requests 50m CPU / 128Mi memory and limits the controller to 500m CPU / 512Mi
memory.

### 2.3 Chart version

The PCAI package is chart version `0.0.10`, derived from upstream chart `0.0.8`.
`appVersion` stays `v0.0.8` because that selects the operator image tag. Keep the two
separate.

## 3. What the chart installs

- The two ClickHouse CRDs (`ClickHouseCluster`, `KeeperCluster`)
- The controller manager Deployment, ServiceAccount, RBAC, webhooks, metrics Service,
  and network policies
- cert-manager `Issuer` and `Certificate` resources for webhook and metrics TLS

There is no VirtualService or user-facing UI; those are not required for this framework.

## 4. Prerequisites and importing

- **cert-manager must already be installed.** PCAI ships it, and the chart needs it for
  the webhook and metrics certificates.
- **Import once per cluster.** Two imports create two controllers reconciling the same
  resources.
- In the PCAI UI: **Tools & Frameworks** → **Import Framework** → upload
  `clickhouse-operator-helm-0.0.10.tgz`, choose the namespace (commonly `clickhouse`),
  and turn **Wait** ON. Leave the framework and release names at their defaults. Wait for
  Success before importing Langfuse.

Install order: **clickhouse-operator-0.0.10 → Langfuse**.

The Langfuse chart fails its own preflight when the CRDs are missing:

```text
ClickHouse operator CRDs not found (clickhouse.com/v1alpha1/ClickHouseCluster)
```

## 5. Known issue: version-probe Job can hang

Before creating ClickHouse, the operator runs a "version probe" Job. On a cluster where a
mutating admission policy rewrites `schedulerName` on Pod **updates**, that Job never
reaches `Completed`: `schedulerName` is immutable, so the Job controller cannot remove
its `batch.kubernetes.io/job-tracking` finalizer. The operator then blocks indefinitely
and no ClickHouse server is created.

Symptom — the Job remains incomplete even though its pod finished:

```text
NAME                                      STATUS    COMPLETIONS
langfuse-clickhouse-version-probe-xxxxx   Running   0/1
```

If the cause is the Langfuse chart's vendor Pod labelling, set
`ezua.vendorLabels.includePods=false` on the Langfuse release. The real fix belongs to
the platform: scope `assign-custom-scheduler-for-ezua-user-vendor-pods` to
`operations: [CREATE]`.

As a last-resort workaround, mark the Job complete manually:

```bash
kubectl patch job -n <namespace> <job-name> --subresource=status --type=json -p '[
  {"op":"replace","path":"/status/uncountedTerminatedPods","value":{"succeeded":[],"failed":[]}},
  {"op":"add","path":"/status/succeeded","value":1},
  {"op":"add","path":"/status/completionTime","value":"2026-01-01T00:00:00Z"},
  {"op":"add","path":"/status/conditions/-","value":{
    "type":"Complete","status":"True","reason":"CompletionsReached",
    "lastTransitionTime":"2026-01-01T00:00:00Z"}}
]'
```

## 6. Rebuilding or refreshing this package

Repackage after editing `0.0.10/values.yaml`:

```bash
cd clickhouse-operator-0.0.10
helm package 0.0.10 -d .
```

If you need to rebase on the upstream chart, download the upstream 0.0.8 base (the
version this package derives from), copy its contents into the next PCAI version folder,
re-apply the label and resource changes above, keep `appVersion: v0.0.8` so the operator
image tag stays valid, and set a new chart `version` before packaging:

```bash
helm pull oci://ghcr.io/clickhouse/clickhouse-operator-helm --version 0.0.8
```

Only keep the current package tarball in this directory. Older builds (`0.0.8`,
`0.0.9`) are obsolete.
