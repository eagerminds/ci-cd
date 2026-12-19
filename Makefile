SHELL := bash
SCRIPTS := toolkit/bin/cicd $(shell find toolkit/lib toolkit/ops actions images scripts tests -name '*.sh')
TARGETS := lint test helm-lint actionlint images check

.PHONY: help $(TARGETS)

help:  ## Show targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

# Every target runs in the development container (compose.yaml sets
# CICD_DEV_CONTAINER there), where shellcheck, Helm, actionlint and the Docker
# CLI are installed. On the machine, `make <target>` runs it there: Docker is the
# only requirement. --build rebuilds the container when dev.Dockerfile changes.
ifndef CICD_DEV_CONTAINER
$(TARGETS):
	docker compose run --rm --build --quiet-build dev make $@ $(foreach v,FILTER JOBS,$(if $($(v)),$(v)='$($(v))'))
else

lint:  ## shellcheck every script
	shellcheck -x $(SCRIPTS)

test:  ## Run the toolkit test suite (FILTER=name to select)
	./tests/run.sh $(FILTER)

helm-lint:  ## Lint and render the corporate Helm chart
	helm lint charts/app --strict
	helm template demo charts/app --set image.repository=example/app --set image.tag=1.0.0 >/dev/null
	helm template demo charts/app -f charts/app/ci/full-values.yaml >/dev/null

actionlint:  ## Lint the workflows of this repository and the examples
	actionlint -color=false .github/workflows/*.yml examples/*.yml

images:  ## Build runner images locally, in parallel (FILTER=php or php:8.5,node:26; JOBS=4)
	./scripts/build-images.sh $(if $(FILTER),--filter '$(FILTER)',) $(if $(JOBS),--jobs '$(JOBS)',)

check: lint test helm-lint actionlint  ## Everything CI runs before building images
endif
