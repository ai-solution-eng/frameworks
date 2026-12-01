# Build the Axolotl framework images and package the chart for PCAI import.
#
#   make images                  build and push both images
#   make chart                   package the chart into axolotl-$(CHART_VERSION).tgz
#   make images IMAGE_VERSION=0.1.1   rebuild and push at a new image tag
#
# Layout follows the ai-solution-eng/frameworks convention:
#   <CHART_VERSION>/      the Helm chart
#   images/               Dockerfiles for the two images this chart runs
#   recipes/              Axolotl YAML, baked into both images
#   axolotl-<CHART_VERSION>.tgz  the packaged chart, imported into AIE
REGISTRY      ?= caovd
# Chart and images version independently: a chart-only fix should not force a
# rebuild and re-push of the multi-GB trainer image.
CHART_VERSION ?= 0.1.1
IMAGE_VERSION ?= 0.1.0
PLATFORM      ?= linux/amd64

TRAINER := $(REGISTRY)/axolotl-trainer:$(IMAGE_VERSION)
MCP     := $(REGISTRY)/axolotl-mcp:$(IMAGE_VERSION)

.PHONY: all images trainer mcp chart lint clean

all: images chart

images: trainer mcp

# Build context is the framework root so recipes/ can be copied into both images.
trainer:
	docker build --platform $(PLATFORM) -f images/trainer/Dockerfile -t $(TRAINER) .
	docker push $(TRAINER)

mcp:
	docker build --platform $(PLATFORM) -f images/mcp/Dockerfile -t $(MCP) .
	docker push $(MCP)

# The AIE installer does not run `helm dependency build`, so any subchart must
# be vendored into <VERSION>/charts/. This chart has none, which keeps import simple.
chart: lint
	helm package $(CHART_VERSION) --destination .
	@echo "Import axolotl-$(CHART_VERSION).tgz in AI Essentials -> Tools & Frameworks -> Import Framework"

lint:
	helm lint $(CHART_VERSION)
	helm template axolotl $(CHART_VERSION) --namespace axolotl > /dev/null
	@echo "chart renders"

clean:
	rm -f axolotl-*.tgz
