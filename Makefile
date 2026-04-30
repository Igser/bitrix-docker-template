# =============================================================================
# Generium Bitrix Docker — automation
# Run `make help` for the full command list.
# =============================================================================

SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

# Load .env if present so values are available inside recipes
ifneq (,$(wildcard ./.env))
include .env
export
endif

DC := docker compose

# -----------------------------------------------------------------------------
# Lifecycle
# -----------------------------------------------------------------------------

.PHONY: install
install: ## First-time setup: prepare .env, download Bitrix, build & start
	@bash ./install.sh

.PHONY: build
build: ## Build all images
	$(DC) build

.PHONY: rebuild
rebuild: ## Rebuild all images without cache
	$(DC) build --no-cache --pull

.PHONY: up
up: ## Start all services in background
	$(DC) up -d

.PHONY: down
down: ## Stop and remove containers (keeps DB volume)
	$(DC) down

.PHONY: restart
restart: down up ## Restart all services

.PHONY: stop
stop: ## Stop services without removing containers
	$(DC) stop

.PHONY: start
start: ## Start previously stopped services
	$(DC) start

.PHONY: ps
ps: ## Show service status
	$(DC) ps

# -----------------------------------------------------------------------------
# Logs
# -----------------------------------------------------------------------------

.PHONY: logs
logs: ## Tail logs of all services
	$(DC) logs -f --tail=200

.PHONY: logs-php
logs-php: ## Tail PHP-FPM logs
	$(DC) logs -f --tail=200 php

.PHONY: logs-web
logs-web: ## Tail web server logs
	$(DC) logs -f --tail=200 web_server

.PHONY: logs-db
logs-db: ## Tail database logs
	$(DC) logs -f --tail=200 db

# -----------------------------------------------------------------------------
# Shell access
# -----------------------------------------------------------------------------

.PHONY: shell
shell: ## Enter workspace container as www-data (Composer, Node, git)
	$(DC) exec -u www-data workspace zsh

.PHONY: root-shell
root-shell: ## Enter workspace container as root
	$(DC) exec workspace zsh

.PHONY: php-shell
php-shell: ## Enter PHP-FPM container
	$(DC) exec php bash

.PHONY: web-shell
web-shell: ## Enter web server container
	$(DC) exec web_server bash

.PHONY: db-shell
db-shell: ## Open MySQL CLI as bitrix user
	$(DC) exec db mysql -u$(MYSQL_USER) -p$(MYSQL_PASSWORD) $(MYSQL_DATABASE)

.PHONY: db-root-shell
db-root-shell: ## Open MySQL CLI as root
	$(DC) exec db mysql -uroot -p$(MYSQL_ROOT_PASSWORD)

# -----------------------------------------------------------------------------
# Bitrix helpers
# -----------------------------------------------------------------------------

.PHONY: download-bitrix
download-bitrix: ## Download bitrixsetup.php into ./www
	@curl -fsSL -o www/bitrixsetup.php https://www.1c-bitrix.ru/download/scripts/bitrixsetup.php
	@echo "bitrixsetup.php downloaded to www/"

# -----------------------------------------------------------------------------
# Replication
# -----------------------------------------------------------------------------

.PHONY: clone
clone: ## Bootstrap a new project from this template (TARGET=/path NAME=project_name)
	@if [ -z "$(TARGET)" ]; then \
		echo "Usage: make clone TARGET=/path/to/new-project [NAME=project_name]"; \
		exit 1; \
	fi
	@bash scripts/bootstrap-new-project.sh "$(TARGET)" "$(NAME)"

# -----------------------------------------------------------------------------
# Cleanup
# -----------------------------------------------------------------------------

.PHONY: clean
clean: ## Stop services and remove the DB volume (keeps www/)
	$(DC) down -v

.PHONY: nuke
nuke: ## Stop services, remove the DB volume AND wipe ./www, ./logs
	$(DC) down -v
	@rm -rf www/* logs/*/*.log

# -----------------------------------------------------------------------------
# Help
# -----------------------------------------------------------------------------

.PHONY: help
help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n\nTargets:\n"} \
		/^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
