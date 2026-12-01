# Axolotl trainer image for PCAI / AI Essentials 1.12.1
# Build from the framework root: docker build -f images/trainer/Dockerfile .
#
# Base: official Axolotl release built against CUDA 13.0, which covers
# Hopper (H200) and Blackwell (B300, RTX PRO) without a source rebuild.
ARG AXOLOTL_TAG=0.21.0-py3.12-cu130-2.13.0
FROM axolotlai/axolotl:${AXOLOTL_TAG}

# boto3 for the S3 handoff to MLIS; hf_transfer for faster base-model pulls.
RUN pip install --no-cache-dir boto3 hf_transfer

ENV HF_HUB_ENABLE_HF_TRANSFER=1 \
    HF_HOME=/workspace/data/hf \
    PYTHONUNBUFFERED=1 \
    NCCL_DEBUG=WARN

COPY images/trainer/entrypoint.sh /opt/axolotl-pcai/entrypoint.sh
COPY images/trainer/upload_s3.py  /opt/axolotl-pcai/upload_s3.py
COPY recipes/ /opt/axolotl-pcai/recipes/
RUN chmod +x /opt/axolotl-pcai/entrypoint.sh

WORKDIR /workspace/data
ENTRYPOINT ["/opt/axolotl-pcai/entrypoint.sh"]
