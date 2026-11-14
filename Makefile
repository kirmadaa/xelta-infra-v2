# Local workflow (CI runs the same steps). Usage: make plan ENV=dev
ENV        ?= dev
PROJECT    ?= xelta
TF         ?= terraform
LIVE       := live
VARFILE    := ../envs/$(ENV)/terraform.tfvars
ACCOUNT_ID  = $(shell aws sts get-caller-identity --query Account --output text)

.PHONY: help fmt validate lint scan check init plan apply bootstrap

help: ## list targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

fmt: ## format all Terraform
	$(TF) fmt -recursive

validate: ## validate without a backend
	cd $(LIVE) && $(TF) init -backend=false -input=false >/dev/null && $(TF) validate

lint: ## tflint (all modules)
	tflint --init && tflint --recursive --config "$(CURDIR)/.tflint.hcl"

scan: ## checkov security scan
	checkov --config-file .checkov.yaml

check: ## everything CI runs before plan
	$(TF) fmt -recursive -check && $(MAKE) validate lint scan

bootstrap: ## create the S3 state bucket (once per account)
	./scripts/bootstrap-state.sh

init: ## init the backend for ENV
	cd $(LIVE) && $(TF) init -reconfigure -input=false \
	  -backend-config=../envs/$(ENV)/backend.hcl \
	  -backend-config=bucket=$(PROJECT)-tfstate-$(ACCOUNT_ID)

plan: init ## plan ENV
	cd $(LIVE) && $(TF) plan -input=false -var-file=$(VARFILE) -out=$(ENV).tfplan

apply: ## apply the saved plan for ENV
	cd $(LIVE) && $(TF) apply -input=false $(ENV).tfplan
