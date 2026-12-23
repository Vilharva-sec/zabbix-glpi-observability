# ==============================================================================
# Makefile — Operacao do stack zabbix-glpi-observability (Linux / macOS / WSL2)
# No Windows sem 'make', utilize o equivalente nativo:
#   powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 help
# ==============================================================================
SHELL := /usr/bin/env bash
ENV_FILE ?= .env
PROJECT ?= zabbix-glpi-observability
COMPOSE := docker compose --env-file $(ENV_FILE) -p $(PROJECT)
COMPOSE_LINUX := docker compose -f docker-compose.yml -f docker-compose.linux.yml --env-file $(ENV_FILE) -p $(PROJECT)

.PHONY: help init-env validate pull up up-demo up-proxy up-full up-linux down restart ps logs smoke backup restore lint audit

help: ## Mostra todos os comandos disponiveis
	@echo "Alvos disponiveis para zabbix-glpi-observability:"
	@grep -E '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

init-env: ## Gera .env com senhas fortes aleatorias (nao sobrescreve existente)
	./scripts/init-env.sh $(ENV_FILE)

validate: ## Valida sintaxe do Compose (base, Linux, demo, proxy), JSON e Caddyfile
	docker compose --env-file .env.example config --quiet
	docker compose -f docker-compose.yml -f docker-compose.linux.yml --env-file .env.example config --quiet
	docker compose --profile demo --profile proxy --env-file .env.example config --quiet
	python3 -m json.tool config/grafana/dashboards/zabbix-stack-overview.json >/dev/null
	docker run --rm -v "$$PWD/config/caddy/Caddyfile:/etc/caddy/Caddyfile:ro" caddy:2.11.9-alpine caddy validate --config /etc/caddy/Caddyfile
	@echo "Validacao completa concluida com sucesso."

pull: ## Baixa todas as imagens fixadas (base + demo + proxy)
	$(COMPOSE) --profile demo --profile proxy pull

up: ## Sobe o stack principal (GLPI + Zabbix + Grafana + Scrutiny)
	$(COMPOSE) up -d

up-demo: ## Sobe o stack principal + profile demo (zabbix-agent2 + mailpit)
	$(COMPOSE) --profile demo up -d

up-proxy: ## Sobe o stack principal + profile proxy (Caddy TLS local)
	$(COMPOSE) --profile proxy up -d

up-full: ## Sobe o stack completo (base + demo + proxy)
	$(COMPOSE) --profile demo --profile proxy up -d

up-linux: ## Sobe o stack com leitura S.M.A.R.T. fisica em Linux (docker-compose.linux.yml)
	$(COMPOSE_LINUX) up -d

down: ## Para e remove containers (preserva volumes e ./dados)
	$(COMPOSE) --profile demo --profile proxy down

restart: ## Reinicia todos os servicos ativos
	$(COMPOSE) restart

ps: ## Exibe status e healthchecks dos containers
	$(COMPOSE) --profile demo --profile proxy ps

logs: ## Acompanha logs em tempo real (use SERVICE=glpi para filtrar)
	$(COMPOSE) --profile demo --profile proxy logs -f --tail=100 $(SERVICE)

smoke: ## Executa smoke test end-to-end (scripts/smoke-test.sh)
	./scripts/smoke-test.sh $(ENV_FILE) $(PROJECT)

backup: ## Executa backup logico MariaDB + volumes + SHA-256 + retencao
	./scripts/backup.sh $(ENV_FILE) $(PROJECT)

restore: ## Restaura backup validando SHA-256 (ex.: make restore BACKUP_DIR=backups/20261222-180000)
	@test -n "$(BACKUP_DIR)" || (echo "Uso: make restore BACKUP_DIR=backups/<timestamp>" >&2; exit 1)
	./scripts/restore.sh "$(BACKUP_DIR)" $(ENV_FILE) $(PROJECT)

lint: ## Valida scripts shell (shellcheck) e arquivos YAML (yamllint) instalados no host
	shellcheck -x init/banco-glpi/*.sh scripts/lib/*.sh scripts/*.sh
	yamllint -c .yamllint.yml .

audit: ## Executa toda a auditoria DevSecOps via Docker (sem instalar CLIs locais)
	docker run --rm -v "$$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:stable -x init/banco-glpi/01-timezones.sh scripts/lib/common.sh scripts/init-env.sh scripts/backup.sh scripts/migrate-from-poc.sh scripts/restore.sh scripts/smoke-test.sh
	docker run --rm -v "$$PWD:/data:ro" cytopia/yamllint:latest -c /data/.yamllint.yml /data
	docker run --rm -v "$$PWD:/path:ro" zricethezav/gitleaks:latest git /path --redact
	docker run --rm -v "$$PWD:/path:ro" zricethezav/gitleaks:latest dir /path --config /path/.gitleaks.toml --redact
	docker run --rm -v "$$PWD:/repo:ro" aquasec/trivy:latest config --severity HIGH,CRITICAL --exit-code 1 /repo
