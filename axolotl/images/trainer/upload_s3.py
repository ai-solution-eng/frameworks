#!/usr/bin/env python3
"""Upload a finished model directory to S3 so MLIS can serve it.

MLIS reads a packaged model from an S3 registry prefix. The layout it expects is
simply the model directory contents (config.json, *.safetensors, tokenizer files)
at the top of the prefix, which is what the storage-initializer pulls into
/mnt/models.
"""
from __future__ import annotations

import argparse
import os
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import boto3
from botocore.config import Config

# Checkpoint shards and optimizer state are not needed for serving and can be
# hundreds of GB; skip them so the handoff stays quick.
SKIP_DIRS = {"checkpoint-", "runs", "last_run_prepared", ".ipynb_checkpoints"}
SKIP_SUFFIXES = (".pt", ".pth", ".bin.index.json.tmp")


def wanted(path: Path, root: Path) -> bool:
    rel = path.relative_to(root)
    for part in rel.parts[:-1]:
        if any(part.startswith(prefix) for prefix in SKIP_DIRS):
            return False
    return not path.name.endswith(SKIP_SUFFIXES)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True)
    ap.add_argument("--bucket", required=True)
    ap.add_argument("--prefix", required=True)
    ap.add_argument("--workers", type=int, default=8)
    args = ap.parse_args()

    root = Path(args.src).resolve()
    if not root.is_dir():
        print(f"ERROR: not a directory: {root}", file=sys.stderr)
        return 2

    files = [p for p in root.rglob("*") if p.is_file() and wanted(p, root)]
    if not files:
        print(f"ERROR: nothing to upload under {root}", file=sys.stderr)
        return 2

    total = sum(p.stat().st_size for p in files)
    print(f"[upload] {len(files)} files, {total / 1e9:.1f} GB -> s3://{args.bucket}/{args.prefix}", flush=True)

    # S3_ENDPOINT_URL lets the same code target PCAI's MinIO or AWS S3.
    client = boto3.client(
        "s3",
        endpoint_url=os.environ.get("S3_ENDPOINT_URL") or None,
        config=Config(retries={"max_attempts": 5, "mode": "standard"}),
    )

    def put(path: Path) -> None:
        key = f"{args.prefix.rstrip('/')}/{path.relative_to(root).as_posix()}"
        client.upload_file(str(path), args.bucket, key)
        print(f"[upload] {key}", flush=True)

    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for _ in pool.map(put, files):
            pass

    # A marker the MCP server polls to confirm the handoff finished.
    client.put_object(
        Bucket=args.bucket,
        Key=f"{args.prefix.rstrip('/')}/.upload-complete",
        Body=b"ok",
    )
    print(f"[upload] done: s3://{args.bucket}/{args.prefix}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
