"""Kubernetes Job orchestration for Axolotl training runs.

Each run is its own Job so GPUs are held only while training, and so a crash
cannot take the MCP server down with it. The Job mounts the shared training PVC
and is pinned to a single node, because the H200 nodes are two NVLink islands
of four GPUs bridged by PCIe: a run that spans islands loses most of its
all-reduce bandwidth.
"""
from __future__ import annotations

import os
import re
from datetime import datetime, timezone
from typing import Any

from kubernetes import client, config

NAMESPACE = os.environ.get("AXOLOTL_NAMESPACE", "axolotl")
TRAINER_IMAGE = os.environ.get("TRAINER_IMAGE", "caovd/axolotl-trainer:0.1.0")
PVC_NAME = os.environ.get("PVC_NAME", "axolotl-data")
HF_SECRET = os.environ.get("HF_SECRET_NAME", "axolotl-hf-token")
S3_SECRET = os.environ.get("S3_SECRET_NAME", "axolotl-s3")
S3_BUCKET = os.environ.get("S3_BUCKET", "")
S3_PREFIX = os.environ.get("S3_PREFIX", "axolotl")
GPU_RESOURCE = os.environ.get("GPU_RESOURCE", "nvidia.com/gpu")
# Label selector that pins runs to a GPU model, e.g. "nvidia.com/gpu.product=NVIDIA-H200".
GPU_NODE_SELECTOR = os.environ.get("GPU_NODE_SELECTOR", "")
MAX_GPUS_PER_RUN = int(os.environ.get("MAX_GPUS_PER_RUN", "4"))

_SAFE = re.compile(r"[^a-z0-9-]")


_clients: dict[str, Any] = {}


def _load() -> None:
    """Load cluster config once, on first use rather than at import.

    Importing must not fail just because no kubeconfig is present, so the
    server can start and report a clear error from the tool instead.
    """
    if _clients.get("loaded"):
        return
    try:
        config.load_incluster_config()
    except config.ConfigException:
        config.load_kube_config()
    _clients["loaded"] = True


def batch_api() -> client.BatchV1Api:
    _load()
    if "batch" not in _clients:
        _clients["batch"] = client.BatchV1Api()
    return _clients["batch"]


def core_api() -> client.CoreV1Api:
    _load()
    if "core" not in _clients:
        _clients["core"] = client.CoreV1Api()
    return _clients["core"]


def run_name(recipe: str) -> str:
    """A DNS-safe, time-stamped run id: axl-qwen3-32b-lora-20261130-0412."""
    stem = _SAFE.sub("-", recipe.lower()).strip("-")[:28]
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M")
    return f"axl-{stem}-{stamp}"


def _node_selector() -> dict[str, str] | None:
    if not GPU_NODE_SELECTOR:
        return None
    key, _, value = GPU_NODE_SELECTOR.partition("=")
    return {key: value} if value else None


def build_job(
    run_id: str,
    recipe: str,
    gpus: int,
    overrides: dict[str, str] | None = None,
    skip_upload: bool = False,
) -> client.V1Job:
    if gpus < 1 or gpus > MAX_GPUS_PER_RUN:
        raise ValueError(
            f"gpus must be between 1 and {MAX_GPUS_PER_RUN} "
            f"(this node's NVLink island holds {MAX_GPUS_PER_RUN} GPUs)"
        )

    env = [
        client.V1EnvVar(name="RUN_ID", value=run_id),
        client.V1EnvVar(name="AXOLOTL_CONFIG", value=recipe),
        client.V1EnvVar(name="GPU_COUNT", value=str(gpus)),
        client.V1EnvVar(name="RUN_DIR", value=f"/workspace/data/runs/{run_id}"),
        client.V1EnvVar(name="S3_BUCKET", value="" if skip_upload else S3_BUCKET),
        client.V1EnvVar(name="S3_PREFIX", value=S3_PREFIX),
        # NCCL: stay on NVLink inside the island, no IB on this node.
        client.V1EnvVar(name="NCCL_P2P_LEVEL", value="NVL"),
        client.V1EnvVar(name="NCCL_IB_DISABLE", value="1"),
    ]
    for key, value in (overrides or {}).items():
        env.append(client.V1EnvVar(name=f"AXOLOTL_OVERRIDE_{key.upper()}", value=value))

    # HF token is optional (only gated models such as Llama need it); S3 creds
    # are reused from the platform's existing MinIO Secret.
    env_from = [
        client.V1EnvFromSource(
            secret_ref=client.V1SecretEnvSource(name=HF_SECRET, optional=True)
        ),
        client.V1EnvFromSource(
            secret_ref=client.V1SecretEnvSource(name=S3_SECRET, optional=True)
        ),
    ]

    container = client.V1Container(
        name="trainer",
        image=TRAINER_IMAGE,
        image_pull_policy="Always",
        env=env,
        env_from=env_from,
        resources=client.V1ResourceRequirements(
            limits={GPU_RESOURCE: str(gpus)},
            requests={GPU_RESOURCE: str(gpus)},
        ),
        volume_mounts=[
            client.V1VolumeMount(name="data", mount_path="/workspace/data"),
            # DeepSpeed and NCCL need a large /dev/shm or they die with SIGBUS.
            client.V1VolumeMount(name="dshm", mount_path="/dev/shm"),
        ],
    )

    pod_spec = client.V1PodSpec(
        restart_policy="Never",
        containers=[container],
        node_selector=_node_selector(),
        volumes=[
            client.V1Volume(
                name="data",
                persistent_volume_claim=client.V1PersistentVolumeClaimVolumeSource(
                    claim_name=PVC_NAME
                ),
            ),
            client.V1Volume(
                name="dshm",
                empty_dir=client.V1EmptyDirVolumeSource(medium="Memory", size_limit="64Gi"),
            ),
        ],
    )

    return client.V1Job(
        metadata=client.V1ObjectMeta(
            name=run_id,
            namespace=NAMESPACE,
            labels={"app": "axolotl", "axolotl/run": run_id, "axolotl/recipe": recipe},
        ),
        spec=client.V1JobSpec(
            backoff_limit=0,  # a failed training run is not retried blindly
            ttl_seconds_after_finished=7 * 24 * 3600,
            template=client.V1PodTemplateSpec(
                metadata=client.V1ObjectMeta(
                    labels={"app": "axolotl", "axolotl/run": run_id}
                ),
                spec=pod_spec,
            ),
        ),
    )


def create(job: client.V1Job) -> str:
    created = batch_api().create_namespaced_job(namespace=NAMESPACE, body=job)
    return created.metadata.name


def status(run_id: str) -> dict[str, Any]:
    job = batch_api().read_namespaced_job_status(name=run_id, namespace=NAMESPACE)
    st = job.status
    phase = "pending"
    if st.succeeded:
        phase = "succeeded"
    elif st.failed:
        phase = "failed"
    elif st.active:
        phase = "running"

    pods = core_api().list_namespaced_pod(
        namespace=NAMESPACE, label_selector=f"axolotl/run={run_id}"
    ).items
    pod = pods[0] if pods else None
    detail = None
    if pod and pod.status and pod.status.container_statuses:
        cs = pod.status.container_statuses[0]
        waiting = cs.state.waiting if cs.state else None
        terminated = cs.state.terminated if cs.state else None
        if waiting and waiting.reason:
            detail = f"{waiting.reason}: {waiting.message or ''}".strip()
        elif terminated and terminated.reason:
            detail = f"{terminated.reason} (exit {terminated.exit_code})"

    return {
        "run_id": run_id,
        "phase": phase,
        "recipe": (job.metadata.labels or {}).get("axolotl/recipe"),
        "started": st.start_time.isoformat() if st.start_time else None,
        "finished": st.completion_time.isoformat() if st.completion_time else None,
        "pod": pod.metadata.name if pod else None,
        "pod_phase": pod.status.phase if pod and pod.status else None,
        "detail": detail,
    }


def logs(run_id: str, tail: int = 200) -> str:
    pods = core_api().list_namespaced_pod(
        namespace=NAMESPACE, label_selector=f"axolotl/run={run_id}"
    ).items
    if not pods:
        return f"no pod found for run {run_id}"
    name = pods[0].metadata.name
    try:
        return core_api().read_namespaced_pod_log(
            name=name, namespace=NAMESPACE, tail_lines=tail
        )
    except client.ApiException as exc:
        return f"logs unavailable for {name}: {exc.reason}"


def listing(limit: int = 20) -> list[dict[str, Any]]:
    jobs = batch_api().list_namespaced_job(
        namespace=NAMESPACE, label_selector="app=axolotl"
    ).items
    jobs.sort(
        key=lambda j: j.metadata.creation_timestamp or datetime.min.replace(tzinfo=timezone.utc),
        reverse=True,
    )
    out = []
    for job in jobs[:limit]:
        st = job.status
        phase = "pending"
        if st.succeeded:
            phase = "succeeded"
        elif st.failed:
            phase = "failed"
        elif st.active:
            phase = "running"
        out.append(
            {
                "run_id": job.metadata.name,
                "recipe": (job.metadata.labels or {}).get("axolotl/recipe"),
                "phase": phase,
                "created": job.metadata.creation_timestamp.isoformat()
                if job.metadata.creation_timestamp
                else None,
            }
        )
    return out


def cancel(run_id: str) -> str:
    batch_api().delete_namespaced_job(
        name=run_id,
        namespace=NAMESPACE,
        body=client.V1DeleteOptions(propagation_policy="Foreground"),
    )
    return f"cancelled {run_id}"
