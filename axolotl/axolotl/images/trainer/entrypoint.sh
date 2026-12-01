#!/usr/bin/env bash
# Axolotl training job entrypoint for PCAI.
#
# Stages (each can be skipped with its own flag so a failed run can be resumed):
#   1. preprocess  - tokenize + pack the dataset
#   2. train       - accelerate launch across GPU_COUNT GPUs on this node
#   3. merge       - merge the LoRA adapter back into the base model (LoRA runs only)
#   4. upload      - push the serving-ready model to S3 for MLIS
#
# Everything is driven by env vars set by the MCP server on the Job spec.
set -euo pipefail

CONFIG="${AXOLOTL_CONFIG:?AXOLOTL_CONFIG must point at a YAML recipe}"
RUN_ID="${RUN_ID:?RUN_ID must be set}"
GPU_COUNT="${GPU_COUNT:-1}"
RUN_DIR="${RUN_DIR:-/workspace/data/runs/${RUN_ID}}"
OUTPUT_DIR="${OUTPUT_DIR:-${RUN_DIR}/out}"
MERGED_DIR="${MERGED_DIR:-${RUN_DIR}/merged}"

SKIP_PREPROCESS="${SKIP_PREPROCESS:-0}"
SKIP_TRAIN="${SKIP_TRAIN:-0}"
SKIP_MERGE="${SKIP_MERGE:-0}"
SKIP_UPLOAD="${SKIP_UPLOAD:-0}"

mkdir -p "${RUN_DIR}" "${OUTPUT_DIR}"

log() { printf '[%s] [axolotl-pcai] %s\n' "$(date -u +%H:%M:%S)" "$*"; }

# --- Resolve the recipe -----------------------------------------------------
# A recipe may be a bundled name (qwen3-32b-lora) or an absolute path to a
# config the MCP server wrote into the PVC for this run.
if [[ -f "${CONFIG}" ]]; then
  RECIPE="${CONFIG}"
elif [[ -f "/opt/axolotl-pcai/recipes/${CONFIG}.yaml" ]]; then
  RECIPE="/opt/axolotl-pcai/recipes/${CONFIG}.yaml"
else
  log "ERROR: recipe not found: ${CONFIG}"
  exit 2
fi

# Work on a per-run copy so overrides never mutate the bundled recipe.
RUN_CONFIG="${RUN_DIR}/config.yaml"
cp "${RECIPE}" "${RUN_CONFIG}"
log "recipe ${RECIPE} -> ${RUN_CONFIG}"

# output_dir in the recipe is a placeholder; point it at this run's directory.
python - "$RUN_CONFIG" "$OUTPUT_DIR" <<'PY'
import sys, yaml
path, out = sys.argv[1], sys.argv[2]
with open(path) as fh:
    cfg = yaml.safe_load(fh)
cfg["output_dir"] = out
# Honour per-run overrides passed as AXOLOTL_OVERRIDE_<key>=<value>.
import os, json
for key, value in os.environ.items():
    if not key.startswith("AXOLOTL_OVERRIDE_"):
        continue
    name = key[len("AXOLOTL_OVERRIDE_"):].lower()
    try:
        cfg[name] = json.loads(value)
    except json.JSONDecodeError:
        cfg[name] = value
    print(f"[axolotl-pcai] override {name} = {cfg[name]}", flush=True)
with open(path, "w") as fh:
    yaml.safe_dump(cfg, fh, sort_keys=False)
PY

# --- GPU topology guard -----------------------------------------------------
# The H200 node is two NVLink islands of 4 GPUs bridged by PCIe. Crossing the
# bridge collapses all-reduce bandwidth, so a run must stay inside one island.
nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader || true
VISIBLE=$(python -c "import torch;print(torch.cuda.device_count())")
log "visible GPUs: ${VISIBLE}, requested: ${GPU_COUNT}"
if [[ "${VISIBLE}" -lt "${GPU_COUNT}" ]]; then
  log "ERROR: asked for ${GPU_COUNT} GPUs but only ${VISIBLE} are visible"
  exit 3
fi
if [[ "${GPU_COUNT}" -gt 4 ]]; then
  log "WARNING: ${GPU_COUNT} GPUs spans both NVLink islands on this node; inter-island traffic goes over PCIe"
fi
nvidia-smi topo -m 2>/dev/null | head -20 || true

# --- 1. Preprocess ----------------------------------------------------------
if [[ "${SKIP_PREPROCESS}" != "1" ]]; then
  log "=== preprocess ==="
  axolotl preprocess "${RUN_CONFIG}"
else
  log "skipping preprocess"
fi

# --- 2. Train ---------------------------------------------------------------
if [[ "${SKIP_TRAIN}" != "1" ]]; then
  log "=== train on ${GPU_COUNT} GPU(s) ==="
  if [[ "${GPU_COUNT}" -gt 1 ]]; then
    accelerate launch --num_processes "${GPU_COUNT}" --num_machines 1 \
      -m axolotl.cli.train "${RUN_CONFIG}"
  else
    axolotl train "${RUN_CONFIG}"
  fi
else
  log "skipping train"
fi

# --- 3. Merge ---------------------------------------------------------------
# Only LoRA/QLoRA runs need merging; a full fine-tune already writes full weights.
ADAPTER=$(python -c "import yaml,sys;print(yaml.safe_load(open(sys.argv[1])).get('adapter') or '')" "${RUN_CONFIG}")
if [[ -n "${ADAPTER}" && "${SKIP_MERGE}" != "1" ]]; then
  log "=== merge ${ADAPTER} adapter into base weights ==="
  axolotl merge-lora "${RUN_CONFIG}" --lora-model-dir "${OUTPUT_DIR}"
  # merge-lora writes to <output_dir>/merged by convention.
  if [[ -d "${OUTPUT_DIR}/merged" ]]; then
    mkdir -p "$(dirname "${MERGED_DIR}")"
    rm -rf "${MERGED_DIR}"
    cp -a "${OUTPUT_DIR}/merged" "${MERGED_DIR}"
  fi
  SERVE_DIR="${MERGED_DIR}"
else
  [[ -z "${ADAPTER}" ]] && log "full fine-tune: no merge needed"
  SERVE_DIR="${OUTPUT_DIR}"
fi
log "serving-ready weights: ${SERVE_DIR}"

# --- 4. Upload to S3 for MLIS ----------------------------------------------
# MLIS cannot mount a PVC from the axolotl namespace, so the serving artifact
# is handed off through an S3 registry instead.
if [[ "${SKIP_UPLOAD}" != "1" && -n "${S3_BUCKET:-}" ]]; then
  log "=== upload to s3://${S3_BUCKET}/${S3_PREFIX:-axolotl}/${RUN_ID} ==="
  python -I /opt/axolotl-pcai/upload_s3.py \
    --src "${SERVE_DIR}" \
    --bucket "${S3_BUCKET}" \
    --prefix "${S3_PREFIX:-axolotl}/${RUN_ID}"
else
  log "skipping S3 upload"
fi

log "run ${RUN_ID} complete"
