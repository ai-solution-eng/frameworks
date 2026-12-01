# Axolotl MCP server: the tool surface Open WebUI calls.
# Small CPU-only image; all GPU work happens in the Jobs it creates.
FROM python:3.12-slim

RUN useradd -u 10001 -m axolotl

WORKDIR /app
COPY images/mcp/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY images/mcp/axolotl_mcp/ /app/axolotl_mcp/
# The same recipe files the trainer image carries, so list_recipes and the
# trainer can never disagree about what is available.
COPY recipes/ /opt/axolotl-pcai/recipes/

ENV PYTHONUNBUFFERED=1 \
    RECIPE_DIR=/opt/axolotl-pcai/recipes \
    PORT=8000

USER 10001
EXPOSE 8000
CMD ["python", "-m", "axolotl_mcp.server"]
