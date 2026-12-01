"""MLIS REST client: registry -> packaged model -> deployment.

Deploying through MLIS rather than raw KServe is deliberate: the endpoint then
appears in the MLIS UI and under AI Essentials GenAI -> Model Endpoints, where
an API token can be generated for it.

Auth is tried in two ways, because PCAI fronts MLIS with Keycloak SSO while the
standalone docs describe a username/password login:
  1. MLIS_TOKEN  - a bearer token taken from the platform (preferred)
  2. MLIS_USERNAME / MLIS_PASSWORD -> POST /api/v1/login
"""
from __future__ import annotations

import os
import time
from typing import Any

import requests

BASE = os.environ.get("MLIS_BASE_URL", "").rstrip("/")
TOKEN = os.environ.get("MLIS_TOKEN", "")
USERNAME = os.environ.get("MLIS_USERNAME", "")
PASSWORD = os.environ.get("MLIS_PASSWORD", "")
VERIFY = os.environ.get("MLIS_VERIFY_TLS", "true").lower() != "false"

# The namespace MLIS deploys into: a project-user namespace, not the chart's.
TARGET_NAMESPACE = os.environ.get("MLIS_NAMESPACE", "")
REGISTRY_NAME = os.environ.get("MLIS_REGISTRY_NAME", "axolotl-s3")
SERVING_IMAGE = os.environ.get(
    "SERVING_IMAGE", "vllm/vllm-openai:v0.11.2"
)

S3_BUCKET = os.environ.get("S3_BUCKET", "")
S3_PREFIX = os.environ.get("S3_PREFIX", "axolotl")
S3_ENDPOINT = os.environ.get("S3_ENDPOINT_URL", "")
S3_ACCESS_KEY = os.environ.get("AWS_ACCESS_KEY_ID", "")
S3_SECRET_KEY = os.environ.get("AWS_SECRET_ACCESS_KEY", "")

_token_cache: dict[str, Any] = {}


class MlisError(RuntimeError):
    pass


def _require_base() -> str:
    if not BASE:
        raise MlisError("MLIS_BASE_URL is not set; set it in the chart values")
    return BASE


def _bearer() -> str:
    if TOKEN:
        return TOKEN
    cached = _token_cache.get("token")
    if cached and _token_cache.get("expires", 0) > time.time():
        return cached
    if not (USERNAME and PASSWORD):
        raise MlisError(
            "no MLIS credentials: set MLIS_TOKEN, or MLIS_USERNAME and MLIS_PASSWORD"
        )
    resp = requests.post(
        f"{_require_base()}/api/v1/login",
        json={"username": USERNAME, "password": PASSWORD},
        headers={"accept": "application/json"},
        timeout=30,
        verify=VERIFY,
    )
    if resp.status_code >= 400:
        raise MlisError(f"MLIS login failed ({resp.status_code}): {resp.text[:300]}")
    body = resp.json()
    token = body.get("token") or body.get("access_token")
    if not token:
        raise MlisError(f"MLIS login returned no token: {list(body)}")
    _token_cache.update({"token": token, "expires": time.time() + 3000})
    return token


def _call(method: str, path: str, **kwargs: Any) -> Any:
    url = f"{_require_base()}/api/v1{path}"
    headers = {
        "accept": "application/json",
        "Authorization": f"Bearer {_bearer()}",
    }
    headers.update(kwargs.pop("headers", {}))
    resp = requests.request(
        method, url, headers=headers, timeout=120, verify=VERIFY, **kwargs
    )
    if resp.status_code >= 400:
        raise MlisError(f"{method} {path} failed ({resp.status_code}): {resp.text[:500]}")
    if not resp.content:
        return None
    try:
        return resp.json()
    except ValueError:
        return resp.text


# --- Registry ---------------------------------------------------------------

def ensure_registry() -> str:
    """Create the S3 registry MLIS pulls trained models from, once."""
    existing = _call("GET", "/registries") or []
    for reg in existing if isinstance(existing, list) else []:
        if reg.get("name") == REGISTRY_NAME:
            return REGISTRY_NAME
    if not (S3_BUCKET and S3_ACCESS_KEY and S3_SECRET_KEY):
        raise MlisError("S3 bucket and credentials must be set to create the registry")
    body = {
        "name": REGISTRY_NAME,
        "description": "Axolotl fine-tuned models",
        "type": "s3",
        "bucket": S3_BUCKET,
        "accessKey": S3_ACCESS_KEY,
        "secretKey": S3_SECRET_KEY,
    }
    if S3_ENDPOINT:
        body["endpointUrl"] = S3_ENDPOINT
        # PCAI's in-cluster MinIO often has a self-signed certificate.
        body["insecureHttps"] = os.environ.get(
            "S3_INSECURE_HTTPS", "true"
        ).lower() == "true"
    _call("POST", "/registries", json=body)
    return REGISTRY_NAME


# --- Packaged model ---------------------------------------------------------

def create_packaged_model(
    name: str,
    run_id: str,
    gpus: int = 1,
    memory: str = "64Gi",
    cpu: str = "8",
    gpu_type: str = "",
    max_model_len: int = 8192,
) -> dict[str, Any]:
    ensure_registry()
    url = f"s3://{S3_BUCKET}/{S3_PREFIX}/{run_id}"
    body: dict[str, Any] = {
        "name": name,
        "description": f"Axolotl run {run_id}",
        "modelFormat": "S3",
        "registry": REGISTRY_NAME,
        "url": url,
        "image": SERVING_IMAGE,
        # vLLM's entrypoint needs --model; the storage-initializer puts the
        # S3 contents at /mnt/models. (Where an image's CMD is already
        # complete, leave arguments empty instead - MLIS replaces CMD args
        # rather than appending to them.)
        "arguments": [
            "--model", "/mnt/models",
            "--served-model-name", name,
            "--max-model-len", str(max_model_len),
            "--tensor-parallel-size", str(gpus),
        ],
        "environment": {},
        "resources": {
            "limits": {"cpu": cpu, "gpu": str(gpus), "memory": memory},
            "requests": {"cpu": cpu, "gpu": str(gpus), "memory": memory},
        },
    }
    if gpu_type:
        body["resources"]["gpuType"] = gpu_type
    return _call("POST", "/models", json=body) or {"name": name}


# --- Deployment -------------------------------------------------------------

def create_deployment(
    name: str,
    model_name: str,
    min_replicas: int = 1,
    max_replicas: int = 1,
    auth_required: bool = True,
) -> dict[str, Any]:
    body = {
        "name": name,
        "model": model_name,
        "namespace": TARGET_NAMESPACE or None,
        "autoScaling": {
            "minReplicas": min_replicas,
            "maxReplicas": max_replicas,
            "metric": "concurrency",
            "target": 10,
        },
        "security": {"authenticationRequired": auth_required},
        "canaryTrafficPercent": 100,
        "goalStatus": "Ready",
    }
    body = {k: v for k, v in body.items() if v is not None}
    return _call("POST", "/deployments", json=body) or {"name": name}


def deployment_status(name: str) -> dict[str, Any]:
    deployments = _call("GET", "/deployments") or []
    for dep in deployments if isinstance(deployments, list) else []:
        if dep.get("name") == name:
            return {
                "name": name,
                "state": dep.get("state"),
                "status": dep.get("status"),
                "secondaryState": dep.get("secondaryState"),
                "endpoint": dep.get("endpoint") or dep.get("url"),
                "id": dep.get("id"),
            }
    raise MlisError(f"deployment {name} not found")
