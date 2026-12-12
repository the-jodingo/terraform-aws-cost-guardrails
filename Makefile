# Local checks: run `make check` before every push.
# Needs terraform, python3, and (for the scan) checkov: pip install checkov

.PHONY: help init fmt validate scan lint test check clean

help: ## List targets
	@grep -E '^[a-z]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-10s %s\n", $$1, $$2}'

init: ## Download providers without a backend
	terraform init -backend=false -input=false

fmt: ## Fail if any .tf file is not formatted
	terraform fmt -check -recursive

validate: init ## Validate the configuration
	terraform validate

scan: ## Static security scan with the reviewed skips in .checkov.yaml
	checkov -d . --framework terraform --config-file .checkov.yaml --compact --quiet

lint: ## Python style check (settings in .flake8)
	python3 -m flake8 lambda tests

test: ## Lambda unit tests against moto (no AWS account needed)
	python3 -m pytest -v tests

check: fmt validate scan lint test ## Run every check

clean: ## Remove local build output
	rm -rf build .pytest_cache tests/__pycache__ lambda/idle_report/__pycache__
