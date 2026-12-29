# Short commands for local work. The work itself is done in scripts/.
.DEFAULT_GOAL := help
VERSION ?= 1.0.0
.PHONY: help up check test check-config check-terraform images deploy regression check-apps check-release down

help: ## Show the available commands
	@awk -F ':.*## ' '/^[a-z-]+:.*## / {printf "  make %-14s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

up: ## Create the local test cluster
	@./scripts/local_up.sh

check: ## Prove that the local test cluster works
	@./scripts/local_check.sh

test: ## Check the code style and run the application tests
	@./scripts/test_apps.sh

check-config: ## Check the scripts, Helm charts, session tests, workflow and libraries
	@./scripts/check_config.sh
	@./scripts/check_libraries.sh

check-terraform: ## Check the Terraform code without signing in to Google Cloud
	@./scripts/check_terraform.sh

images: ## Build both images and load them into the test cluster (VERSION=1.0.0)
	@./scripts/build_images.sh $(VERSION)

deploy: images ## Build and install both applications (VERSION=1.0.0)
	@./scripts/deploy_apps.sh $(VERSION)

regression: ## Prove that the live versions still answer correctly
	@./scripts/check_regression.sh

check-apps: ## Prove access rules, shared data and autoscaling
	@./scripts/check_access.sh
	@./scripts/check_shared_data.sh
	@./scripts/check_autoscaling.sh

check-release: ## Prove releases and rollbacks under traffic (VERSION=1.1.0)
	@./scripts/build_images.sh $(VERSION)
	@./scripts/check_release.sh $(VERSION)

down: ## Delete the local test cluster and its data
	@./scripts/local_down.sh
