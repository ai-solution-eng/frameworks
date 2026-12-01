"""Axolotl MCP server for PCAI.

Exposes fine-tuning as a handful of tools an agent in Open WebUI can call:
list the recipes, start a run, watch it, then deploy the result on MLIS.

Transport is streamable HTTP on /mcp so Open WebUI can reach it over the
cluster's Istio ingress.
"""
from __future__ import annotations

import glob
import json
import os
from typing import Any

import yaml
from mcp.server.fastmcp import FastMCP
from starlette.requests import Request
from starlette.responses import HTMLResponse, PlainTextResponse

from . import k8s, mlis

RECIPE_DIR = os.environ.get("RECIPE_DIR", "/opt/axolotl-pcai/recipes")

mcp = FastMCP(
    "axolotl",
    instructions=(
        "Fine-tune open-weight LLMs with Axolotl on this cluster's GPUs, then "
        "serve the result through MLIS. Start with list_recipes to see what is "
        "available and how many GPUs each one needs."
    ),
    host="0.0.0.0",
    port=int(os.environ.get("PORT", "8000")),
)


def _recipes() -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    for path in sorted(glob.glob(os.path.join(RECIPE_DIR, "*.yaml"))):
        name = os.path.splitext(os.path.basename(path))[0]
        try:
            cfg = yaml.safe_load(open(path)) or {}
        except yaml.YAMLError as exc:
            out[name] = {"error": f"unreadable recipe: {exc}"}
            continue
        out[name] = {
            "base_model": cfg.get("base_model"),
            "method": cfg.get("adapter") or "full fine-tune",
            "sharding": "FSDP2" if cfg.get("fsdp_version") else cfg.get("deepspeed"),
            "sequence_len": cfg.get("sequence_len"),
            "epochs": cfg.get("num_epochs"),
            "datasets": [d.get("path") for d in (cfg.get("datasets") or [])],
        }
    return out


# --- Plain HTTP routes ------------------------------------------------------
# The MCP protocol itself lives at /mcp, which answers 406 to an ordinary GET.
# PCAI's Import Framework checks the application endpoint over plain HTTP and
# holds the app in "installing" until it gets a success, so the root path has
# to answer 200 with something a browser can render.


@mcp.custom_route("/", methods=["GET"])
async def index(request: Request) -> HTMLResponse:  # noqa: ARG001
    recipes = _recipes()
    rows = "".join(
        f"<tr><td><code>{name}</code></td><td>{info.get('base_model', '?')}</td>"
        f"<td>{info.get('method', '?')}</td>"
        f"<td>{RECOMMENDED_GPUS.get(name, 1)}</td></tr>"
        for name, info in recipes.items()
    )
    return HTMLResponse(
        f"""<!doctype html>
<html><head><meta charset="utf-8"><title>Axolotl MCP</title>
<style>
 body{{font:15px/1.5 system-ui,sans-serif;margin:3rem auto;max-width:48rem;padding:0 1rem}}
 table{{border-collapse:collapse;margin:1rem 0}}
 th,td{{text-align:left;padding:.35rem .9rem .35rem 0;border-bottom:1px solid #ddd}}
 code{{background:#f4f4f5;padding:.1rem .3rem;border-radius:3px}}
</style></head><body>
<h1>Axolotl fine-tuning</h1>
<p>This service exposes Axolotl over MCP. It has no UI of its own: connect an
MCP client such as Open WebUI to <code>/mcp</code> on this host.</p>
<h2>Recipes</h2>
<table><tr><th>Recipe</th><th>Base model</th><th>Method</th><th>GPUs</th></tr>
{rows}</table>
<p>Tools: <code>list_recipes</code>, <code>cluster_gpus</code>,
<code>start_training</code>, <code>training_status</code>, <code>training_logs</code>,
<code>list_runs</code>, <code>cancel_training</code>, <code>deploy_model</code>,
<code>deployment_status</code>.</p>
</body></html>"""
    )


@mcp.custom_route("/healthz", methods=["GET"])
async def healthz(request: Request) -> PlainTextResponse:  # noqa: ARG001
    return PlainTextResponse("ok")


# Recommended GPU count per recipe. The H200 nodes are two NVLink islands of
# four GPUs bridged by PCIe, so nothing here asks for more than four.
RECOMMENDED_GPUS = {
    "qwen3-8b-full": 2,
    "qwen3-32b-lora": 2,
    "llama33-70b-lora": 4,
}


@mcp.tool()
def list_recipes() -> str:
    """List the available fine-tuning recipes with their model, method and GPU count."""
    recipes = _recipes()
    for name, info in recipes.items():
        info["recommended_gpus"] = RECOMMENDED_GPUS.get(name, 1)
    return json.dumps(recipes, indent=2)


@mcp.tool()
def start_training(
    recipe: str,
    gpus: int | None = None,
    num_epochs: float | None = None,
    learning_rate: float | None = None,
    dataset_path: str | None = None,
    skip_upload: bool = False,
) -> str:
    """Start a fine-tuning run as a Kubernetes Job and return its run id.

    Args:
        recipe: a name from list_recipes, e.g. qwen3-32b-lora.
        gpus: GPUs for this run (1-4). Defaults to the recipe's recommendation.
        num_epochs: override the recipe's epoch count.
        learning_rate: override the recipe's learning rate.
        dataset_path: override the Hugging Face dataset path.
        skip_upload: leave the model on the PVC instead of uploading it to S3.
    """
    available = _recipes()
    if recipe not in available:
        return json.dumps(
            {"error": f"unknown recipe {recipe}", "available": sorted(available)}
        )

    gpu_count = gpus or RECOMMENDED_GPUS.get(recipe, 1)
    overrides: dict[str, str] = {}
    if num_epochs is not None:
        overrides["num_epochs"] = json.dumps(num_epochs)
    if learning_rate is not None:
        overrides["learning_rate"] = json.dumps(learning_rate)
    if dataset_path:
        base = (
            yaml.safe_load(open(os.path.join(RECIPE_DIR, f"{recipe}.yaml"))) or {}
        ).get("datasets") or [{}]
        entry = dict(base[0])
        entry["path"] = dataset_path
        overrides["datasets"] = json.dumps([entry])

    run_id = k8s.run_name(recipe)
    try:
        job = k8s.build_job(
            run_id=run_id,
            recipe=recipe,
            gpus=gpu_count,
            overrides=overrides,
            skip_upload=skip_upload,
        )
        k8s.create(job)
    except ValueError as exc:
        return json.dumps({"error": str(exc)})

    return json.dumps(
        {
            "run_id": run_id,
            "recipe": recipe,
            "gpus": gpu_count,
            "overrides": overrides,
            "next": f"call training_status with run_id={run_id}",
        },
        indent=2,
    )


@mcp.tool()
def training_status(run_id: str) -> str:
    """Report the phase of a training run: pending, running, succeeded or failed."""
    return json.dumps(k8s.status(run_id), indent=2)


@mcp.tool()
def training_logs(run_id: str, tail: int = 100) -> str:
    """Return the last N log lines from a training run."""
    return k8s.logs(run_id, tail=tail)


@mcp.tool()
def list_runs(limit: int = 20) -> str:
    """List recent training runs, newest first."""
    return json.dumps(k8s.listing(limit=limit), indent=2)


@mcp.tool()
def cancel_training(run_id: str) -> str:
    """Cancel a training run and release its GPUs."""
    return k8s.cancel(run_id)


@mcp.tool()
def deploy_model(
    run_id: str,
    deployment_name: str | None = None,
    gpus: int = 1,
    max_model_len: int = 8192,
    auth_required: bool = True,
) -> str:
    """Serve a finished run on MLIS and return the deployment details.

    Registers the run's S3 artifact as an MLIS packaged model, then creates a
    deployment for it. The endpoint afterwards appears in the MLIS UI and under
    AI Essentials GenAI -> Model Endpoints, where an API token can be generated.

    Args:
        run_id: the run to serve; it must have finished and uploaded to S3.
        deployment_name: defaults to the run id.
        gpus: GPUs for serving (tensor-parallel size).
        max_model_len: context length vLLM should allow.
        auth_required: require a bearer token on the endpoint.
    """
    state = k8s.status(run_id)
    if state["phase"] != "succeeded":
        return json.dumps(
            {"error": f"run {run_id} is {state['phase']}, not succeeded", "status": state}
        )

    name = (deployment_name or run_id)[:60]
    try:
        model = mlis.create_packaged_model(
            name=name, run_id=run_id, gpus=gpus, max_model_len=max_model_len
        )
        deployment = mlis.create_deployment(
            name=name, model_name=name, auth_required=auth_required
        )
    except mlis.MlisError as exc:
        return json.dumps({"error": str(exc)})

    return json.dumps(
        {
            "packaged_model": model,
            "deployment": deployment,
            "next": f"call deployment_status with name={name}",
        },
        indent=2,
    )


@mcp.tool()
def deployment_status(name: str) -> str:
    """Report whether an MLIS deployment is Ready and give its endpoint URL."""
    try:
        return json.dumps(mlis.deployment_status(name), indent=2)
    except mlis.MlisError as exc:
        return json.dumps({"error": str(exc)})


@mcp.tool()
def cluster_gpus() -> str:
    """Report the GPU capacity the training namespace can draw on."""
    nodes = k8s.core_api().list_node().items
    out = []
    for node in nodes:
        capacity = (node.status.capacity or {}).get(k8s.GPU_RESOURCE)
        if not capacity or capacity == "0":
            continue
        labels = node.metadata.labels or {}
        out.append(
            {
                "node": node.metadata.name,
                "gpus": capacity,
                "product": labels.get("nvidia.com/gpu.product"),
            }
        )
    return json.dumps(
        {
            "nodes": out,
            "max_gpus_per_run": k8s.MAX_GPUS_PER_RUN,
            "note": (
                "H200 nodes are two NVLink islands of 4 GPUs bridged by PCIe; "
                "runs stay inside one island."
            ),
        },
        indent=2,
    )


def main() -> None:
    mcp.run(transport="streamable-http")


if __name__ == "__main__":
    main()
