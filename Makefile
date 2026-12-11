SHELL := /bin/bash
PYTHON ?= python3.13
export PATH := $(CURDIR)/.bin:$(PATH)
export AWS_ENDPOINT_URL ?= http://localhost:5555
export AWS_ACCESS_KEY_ID ?= test
export AWS_SECRET_ACCESS_KEY ?= test

.PHONY: venv test up seed rollout drift demo add-account down fmt

venv:
	$(PYTHON) -m venv --clear .venv
	.venv/bin/pip install -q -r requirements.txt

fmt:
	terraform fmt -recursive -check

test: fmt
	scripts/test-affected.sh
	cd stacks/org && terraform init -backend=false -input=false >/dev/null && terraform test
	cd stacks/baseline && terraform init -backend=false -input=false >/dev/null && terraform test

up:
	scripts/moto.sh up
	scripts/seed.sh

rollout:
	scripts/rollout.sh

drift:
	scripts/drift.sh

demo:
	scripts/demo.sh

add-account:
	@test -n "$(NAME)" -a -n "$(ENVIRONMENT)" -a -n "$(ID)" || { echo "usage: make add-account NAME=nsa-crewops-dev ENVIRONMENT=dev ID=200000000041"; exit 2; }
	scripts/new-account.sh $(NAME) $(ENVIRONMENT) $(ID)
	cd stacks/org && terraform init -backend=false -input=false >/dev/null && terraform test
	scripts/bootstrap.sh $(NAME)
	ACCOUNTS=$(NAME) scripts/rollout.sh
	ACCOUNTS=$(NAME) scripts/drift.sh

down:
	scripts/moto.sh down
	rm -rf .demo
