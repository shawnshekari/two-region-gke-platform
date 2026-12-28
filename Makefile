# Short commands for the local test cluster. The work itself is done in scripts/.
.DEFAULT_GOAL := help
.PHONY: help up down check

help: ## Show the available commands
	@awk -F ':.*## ' '/^[a-z-]+:.*## / {printf "  make %-8s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

up: ## Create the local test cluster
	@./scripts/local_up.sh

check: ## Prove that the local test cluster works
	@./scripts/local_check.sh

down: ## Delete the local test cluster and its data
	@./scripts/local_down.sh
