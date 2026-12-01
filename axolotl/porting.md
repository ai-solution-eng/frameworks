# Porting Axolotl to HPE Private Cloud AI (PCAI)

## About Axolotl

[Axolotl](https://github.com/axolotl-ai-cloud/axolotl) is an open-source, YAML-native
post-training framework for LLMs. Where most fine-tuning tools optimise for a single
GPU, Axolotl's distinguishing strength is **scaling out**: first-class multi-GPU and
multi-node training through DeepSpeed ZeRO and FSDP2, plus sequence parallelism for
long context. One YAML file describes an entire run, which makes it a natural fit for
an agent that writes the config and submits the job.

### Key features

- **Multi-GPU / multi-node**: DeepSpeed ZeRO-1/2/3 and FSDP2, with `dp_shard_size`,
  `context_parallel_size`, `tensor_parallel_size` and `expert_parallel_size` composable
  for large and MoE models
- **Breadth of methods**: full fine-tuning, LoRA, QLoRA, and preference/RL methods
  (DPO, ORPO, KTO, GRPO) in the same config format
- **Throughput**: sample packing, FlashAttention, Liger kernels
- **100+ model families**: Llama, Qwen, Mistral, Gemma, DeepSeek, Phi, GLM
- **Official image**: `axolotlai/axolotl:0.21.0-py3.12-cu130-2.13.0`
  (Python 3.12, CUDA 13.0, PyTorch 2.13)

### How it differs from the other fine-tuning frameworks in this repo

| Framework | Strength | Weakness |
|---|---|---|
| **Axolotl** | Scaling out across GPUs and nodes; broadest method coverage | No UI at all; YAML/CLI only |
| LLaMA Factory | Easiest to pick up; built-in Gradio UI | Less capable at large-scale sharding |
| Unsloth | Fastest on a single GPU | Weak multi-GPU support |
| NeMo Microservices | NVIDIA enterprise stack, NIM integration | Heavier, more opinionated |

So the demo this package is built around is **a big model across several GPUs**, not
another 8B LoRA that Unsloth or LLaMA Factory already covers.


## What Was Built

No upstream Helm chart exists for Axolotl, and **Axolotl has no training UI**: its only
built-in UI is a Gradio *inference* interface behind `--gradio`, for chatting with a
model after training. Community YAML editors exist but are hobby projects.

So rather than wrap a UI, this package exposes fine-tuning as an **MCP server** and lets
an existing Open WebUI drive it as a tool. Three pieces were built from scratch:

1. **`caovd/axolotl-trainer`** — the official Axolotl image plus an entrypoint that runs
   preprocess → train → merge-lora → S3 upload as skippable stages
2. **`caovd/axolotl-mcp`** — a FastMCP streamable-HTTP server exposing nine tools; it
   creates training Jobs and drives the MLIS API
3. **The `axolotl` chart** (version `0.1.2`, app version `0.21.0`) adapted for the PCAI
   Import Framework

```
Open WebUI  ──MCP──▶  axolotl-mcp  ──creates──▶  training Job (2-4 GPUs, FSDP2/ZeRO-3)
 (separate                 │                            │
  deployment)              │                            ▼
                           │                      training PVC
                           │                            │ merged model
                           │                            ▼
                           └──MLIS API──▶  S3  ──▶  MLIS deployment ──▶ AIE model endpoint
```

Open WebUI is deliberately **not** part of this chart. It is already deployed on the
cluster; this chart only adds the tool surface it connects to.


## Notes

### 1. One Kubernetes Job per training run

A long-running GPU pod would hold its GPUs even when idle, and on a cluster where H200s
are shared and scarce that is the dominant cost. A crash in the pod would also take the
MCP server with it.

**Solution:** the MCP server creates a `Job` per run (`k8s.build_job`), with
`backoffLimit: 0` so a failed training run is not blindly retried, and
`ttlSecondsAfterFinished: 604800` so a week of run history stays inspectable. GPUs are
held only while training. Each Job carries `axolotl/run=<run-id>` labels so the server
can find its pod for status and logs. This needs namespace-scoped RBAC for
`batch/jobs` and `pods`, `pods/log` (`templates/rbac.yaml`).

### 2. NVLink island topology — the 4-GPU cap

This is the most important constraint on the cluster. The H200 node is **two NVLink
islands of 4 GPUs bridged by PCIe**. A run spanning both islands sends all-reduce
traffic over the PCIe bridge, which collapses effective bandwidth and can make 8 GPUs
slower than 4.

**Solution:** three layers.

- `gpu.maxGpusPerRun` (default `4`) caps a run at one island, and `start_training`
  rejects a larger request with an explanatory error rather than scheduling a slow run
- The Job sets `NCCL_P2P_LEVEL=NVL` and `NCCL_IB_DISABLE=1`, keeping peer-to-peer
  traffic on NVLink
- The entrypoint logs `nvidia-smi topo -m` at startup and warns when `GPU_COUNT > 4`

Raise `gpu.maxGpusPerRun` to `8` once the fully NVLinked B300 nodes are in, and lift the
`--num_machines 1` in the entrypoint for multi-node.

**Not solved:** Kubernetes does not guarantee that 4 allocated GPUs come from the *same*
island. See the verification section below.

### 3. Shared memory volume (`/dev/shm`)

DeepSpeed and NCCL need a large `/dev/shm`; the container default of 64MB causes
`SIGBUS` / signal 7 failures partway into a run. Upstream's Docker instructions use
`--ipc=host --shm-size`.

**Solution:** an `emptyDir` with `medium: Memory` and a 64Gi size limit mounted at
`/dev/shm`, which gives the same effect without `hostIPC`.

### 4. PVC for training, S3 for serving

A PVC cannot be mounted across namespaces, and MLIS deploys into the **project-user**
namespace while this chart installs into `axolotl`. MLIS can serve a packaged model
from a PVC, but only one already present in its own namespace.

**Solution:** split the two. Datasets, the HF cache, checkpoints and outputs live on one
`ReadWriteMany` PVC on the PCAI default StorageClass. Once a run finishes, the entrypoint
uploads only the **serving-ready** weights to S3 — skipping `checkpoint-*` directories
and optimizer state, which are often hundreds of GB — and writes a `.upload-complete`
marker. MLIS then deploys from an S3 registry, which is also the most proven path on
this platform.

### 5. PVC bind race - why this chart has no bind-wait hook

The `gl4f-filesystem` provisioner on PCAI needs the claim to bind before a pod is
scheduled onto it. Earlier ports solved this with a post-install hook Job that mounts
the claim and sleeps.

**This chart deliberately has no such hook, and no `storage.waitForBind` value.** The
race only bites when a pod scheduled *at install time* mounts the claim. Nothing here
does: the MCP server does not mount the PVC, and the training Jobs are created on demand
minutes or hours later, by which point the claim is long bound. The trainer entrypoint
also creates its own `runs/`, `cache/` and `hf/` directories.

Including the hook actively broke the install, twice, and the failure mode is worth
recording because it is not obvious from the symptom:

- Helm blocks on post-install hooks. The hook Job was observed with its first pod
  `Succeeded` while the Job itself still read `Running 0/1`, so Helm never saw success
  and the release stayed in `pending-install`. The PCAI tile reported **"installing"**
  indefinitely, even though the application was up and answering 200 on its public
  endpoint.
- `backoffLimit: 3` then kept retrying. Hours later the namespace held a `Succeeded`, a
  `Failed` and a `Pending` hook pod, and PCAI aggregates pod health into application
  health, so the tile flipped to **"Critical"**.
- Helm deletes a hook resource only when the hook *succeeds*
  (`hook-delete-policy: hook-succeeded`), and hook resources are not recorded in the
  release manifest. So a hook that never succeeded is owned by nothing: removing it from
  the chart does **not** clean up the old Job. It has to be deleted by hand once:
  ```bash
  kubectl -n axolotl delete job <release>-pvc-wait
  ```

Only add a bind-wait hook if a future version introduces an install-time pod that
mounts the claim, and give it `hook-delete-policy: before-hook-creation,hook-succeeded,hook-failed`
so a failure cannot orphan it.

### 6. Deploying through MLIS, not raw KServe

MLIS runs on KServe + Knative underneath, so creating an `InferenceService` directly
would work — but the endpoint would not appear in the MLIS UI, and no API token could be
generated for it from AI Essentials.

**Solution:** `deploy_model` drives the MLIS REST API end to end — `POST /api/v1/registries`
(once, idempotent), then `POST /api/v1/models` with `modelFormat: S3` pointing at the
run's S3 prefix, then `POST /api/v1/deployments` with
`security.authenticationRequired: true`. The endpoint then shows in the MLIS UI and under
**GenAI → Model Endpoints**, where **Action → Generate API Token** produces a key.

Two details worth knowing. MLIS's `arguments` field maps to the container's `args:`,
which **replaces** the image's Dockerfile `CMD` rather than appending to it — the vLLM
arguments here are complete for that reason, and should be left empty for an image whose
`CMD` already is. And deployments land in `mlis.namespace`, the project-user namespace,
not the chart's.

### 7. MLIS API authentication under SSO

The standalone MLIS documentation describes `POST /api/v1/login` with a username and
password, but PCAI fronts MLIS with Keycloak SSO, so a bearer token taken from the
platform may be required instead.

**Solution:** the client accepts either. `MLIS_TOKEN` is used directly when set;
otherwise `MLIS_USERNAME`/`MLIS_PASSWORD` are exchanged at `/api/v1/login` and the token
cached for 50 minutes. Which path works needs confirming on the cluster — see below.

### 8. Recipes baked into both images

If the MCP server's recipe list and the trainer's recipe files could drift apart,
`list_recipes` would advertise a recipe the trainer cannot run.

**Solution:** `recipes/` is copied into **both** images from the same source at build
time, so they cannot disagree. A per-run copy of the chosen recipe is written to the PVC
and patched with `output_dir` and any `AXOLOTL_OVERRIDE_*` values, leaving the bundled
file untouched.

### 9. The MCP server has to answer plain HTTP at `/`

Every other framework in this repo serves a browsable UI at `/`. An MCP-only server does
not: the protocol lives at `/mcp`, which answers `406` to an ordinary GET, and `/`
returned `404`. PCAI checks the application endpoint over plain HTTP.

**Solution:** the server registers two ordinary routes alongside the MCP transport - `/`
returns a small landing page listing the recipes and tools, and `/healthz` returns
`200 ok`. The Deployment's readiness and liveness probes use `httpGet /healthz` rather
than a TCP probe, which would pass even if the app were failing to serve.

### 10. Streamable HTTP and the Istio timeout

MCP holds the connection open for the length of a tool call, and a training run can take
hours. The Istio CRD on AIE 1.12.1 rejects `timeout: "0s"` with *"must be a valid
duration greater than 1ms"*.

**Solution:** `ezua.virtualService.timeout` defaults to `86400s`.


## Recipes

Three tiers ship with the chart, each with a public dataset and a scoreable metric, so
the gain from fine-tuning can be shown before and after.

| Recipe | Model | Method | GPUs | Dataset | Metric |
|---|---|---|---|---|---|
| `qwen3-8b-full` | Qwen3-8B | Full fine-tune, ZeRO-3 | 2 | [GSM8K](https://huggingface.co/datasets/openai/gsm8k) | exact match |
| `qwen3-32b-lora` | Qwen3-32B | LoRA, FSDP2 | 2 | [Spider](https://huggingface.co/datasets/xlangai/spider) | execution accuracy |
| `llama33-70b-lora` | Llama 3.3 70B | LoRA, FSDP2 | 4 | [xLAM 60k](https://huggingface.co/datasets/Beryex/xlam-function-calling-60k-sharegpt) | BFCL accuracy |

`llama33-70b-lora` is the headline run: 70B bf16 weights are roughly 140 GB, so they do
not fit on one H200 with room left to train. It demonstrates *why* multiple GPUs are
needed rather than merely using them. `qwen3-8b-full` doubles as the smoke test and as a
distillation student for the 70B's outputs. xLAM is included so results can be compared
against the LLaMA Factory port in this repo.

Check each dataset's licence before using it in a customer-facing demo.


## MCP tools

| Tool | What it does |
|---|---|
| `list_recipes` | Recipes with model, method, sharding and recommended GPU count |
| `cluster_gpus` | GPU capacity per node, the per-run cap, and the topology caveat |
| `start_training` | Creates the Job; overrides for epochs, learning rate and dataset |
| `training_status` | pending / running / succeeded / failed, with the pod's reason on failure |
| `training_logs` | Tail of the trainer log |
| `list_runs` | Recent runs, newest first |
| `cancel_training` | Deletes a Job and frees its GPUs |
| `deploy_model` | Registers the run's S3 artifact with MLIS and creates the deployment |
| `deployment_status` | Whether the deployment is Ready, plus its endpoint URL |


## Credentials & Login

- **The MCP server has no authentication of its own.** Access is controlled at the
  platform level: the Kyverno policy labels the release's resources
  `hpe-ezua/type: vendor-service`, so PCAI fronts the endpoint with its SSO and only
  authenticated platform users can reach it.
- **Hugging Face token** — needed only for gated models such as Llama 3.3. Set
  `huggingface.token` and the chart stores it as a Secret injected as `HF_TOKEN`, or
  point `huggingface.existingSecret` at one you already have.
- **S3 credentials** — set `s3.accessKey`/`s3.secretKey`, or better, reuse the platform's
  existing MinIO Secret with `s3.existingSecret`. It must carry
  `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`.
- **MLIS credentials** — `mlis.token`, or `mlis.username`/`mlis.password`, or
  `mlis.existingSecret`. Training works without any of these; only `deploy_model` needs them.
- **The served endpoint** is created with `authenticationRequired: true`, so callers need
  a bearer token generated from AI Essentials **GenAI → Model Endpoints**.


## Build

```bash
make images IMAGE_VERSION=0.1.0   # builds and pushes caovd/axolotl-trainer and caovd/axolotl-mcp
make chart  CHART_VERSION=0.1.2   # helm lint + template, then packages axolotl-0.1.2.tgz

The chart and the images version independently, so a chart-only fix does not force a
rebuild and re-push of the multi-GB trainer image.
```

Bump `IMAGE_VERSION` on every image rebuild. Pushing over an existing tag leaves stale pods running
wherever the pull policy is `IfNotPresent`; this chart uses `Always`, but the images may
be pulled elsewhere.

The chart version must stay strict `MAJOR.MINOR.PATCH` — build metadata such as
`+pcai.1` is rejected by the AIE Import Framework. The installer also does not run
`helm dependency build`, so any subchart would have to be vendored into
`0.1.2/charts/`. This chart has none.


## Deployment Steps (Summary)

1. In PCAI console → **Tools & Frameworks** → **Import Framework**
2. Upload `axolotl-0.1.2.tgz`, select the `axolotl` namespace
3. In the values editor, set at least:

```yaml
ezua:
  virtualService:
    endpoint: "axolotl.<your-pcai-domain>"
gpu:
  nodeSelector: "nvidia.com/gpu.product=NVIDIA-H200"
  maxGpusPerRun: 4
storage:
  size: 2Ti
huggingface:
  token: "hf_..."                   # for gated Llama 3.3
s3:
  bucket: "pcai-models"
  endpointUrl: "http://minio.minio.svc.cluster.local:9000"
  existingSecret: "minio-creds"     # reuse the platform Secret
mlis:
  baseUrl: "https://mlis.<your-pcai-domain>"
  namespace: "project-user-<slug>"  # where MLIS deploys, NOT the chart namespace
  token: ""                         # or username/password
```

4. Click **Deploy**. AIE installs with `--atomic`, so a bad manifest rolls the whole
   release back rather than leaving it half-installed.
5. In Open WebUI, add an MCP tool server at `https://axolotl.<your-pcai-domain>/mcp`
6. Ask the agent to run `cluster_gpus`, then `list_recipes`


### Upgrading from 0.1.0 or 0.1.1

Those versions shipped the bind-wait hook. Its Job is orphaned once the hook is removed
from the chart, so delete it by hand before or after re-importing, or the application
will keep reporting Critical from its dead pods:

```bash
kubectl -n axolotl delete job axolotl-axolotl-pvc-wait
```

Then confirm the release actually moved, since a failed `--atomic` install rolls back to
the previous revision:

```bash
helm -n axolotl list -a
helm -n axolotl history axolotl
```


## Verify before a demo

Three things are worth confirming on the cluster, in this order.

1. **MLIS API authentication** — establishes which auth path works:
   ```bash
   curl -sk -X POST "$MLIS/api/v1/login" \
     -H 'content-type: application/json' \
     -d '{"username":"...","password":"..."}'
   ```
   If that is refused under SSO, obtain a bearer token from the platform and set
   `mlis.token` instead.

2. **NVLink island placement** — Kubernetes does not guarantee that 4 allocated GPUs
   share an island, so check inside a running Job:
   ```bash
   kubectl exec -n axolotl <pod> -- nvidia-smi topo -m
   ```
   Every GPU pair should report `NV*`. `PHB` or `SYS` means the run is crossing the PCIe
   bridge and needs a topology-aware scheduling policy before the 4-GPU run is
   trustworthy as a benchmark.

3. **Smoke test** — run `qwen3-8b-full` with `num_epochs=0.1`. It exercises
   preprocess → train → S3 → MLIS in minutes, before committing GPUs to a long run.


## Known gotchas carried over from earlier ports

- Istio `VirtualService` rejects `timeout: "0s"` on AIE 1.12.1 — use a real duration.
- The `gl4f-filesystem` provisioner needs the PVC bound before pods schedule.
- MLIS `arguments` **replace** the image's `CMD` args rather than appending.
- `imagePullPolicy: IfNotPresent` with a reused tag means pods never refetch after a
  rebuild.
- DeepSpeed and NCCL need a large `/dev/shm`, or jobs die with `SIGBUS`.


## TODO before contributing upstream

- Add `logo.png` at the framework root — the Axolotl project's own mark, taken from
  upstream rather than redrawn, as the Import Framework uses it for the application tile.
- Generate `axolotl-0.1.2.tgz` with `make chart` once `helm` is available, and commit it
  alongside the `0.1.2/` folder.
- Run `helm lint` and `helm template` (both are in `make lint`).
