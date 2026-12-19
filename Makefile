# Atajos para operar el stack. `make help` lista los comandos.
SHELL := /bin/bash
.DEFAULT_GOAL := help

COMPOSE        ?= docker compose
PROM_IMAGE     := prom/prometheus:v3.17.0
AM_IMAGE       := prom/alertmanager:v0.35.1
DOCKER_RUN     := docker run --rm -v "$(CURDIR)":/w:ro -w /w
PERFILES       := --profile app --profile carga --profile gpu

.PHONY: help env up up-app up-carga up-gpu down logs ps check test-rules smoke reload alerta-prueba backup clean

help: ## Muestra esta ayuda
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'

env: ## Crea .env a partir de .env.example (si no existe)
	@test -f .env || { cp .env.example .env && chmod 600 .env && echo ".env creado: cambiá las contraseñas antes de usarlo en un servidor real."; }

up: env ## Levanta el stack de monitoreo
	$(COMPOSE) up -d

up-app: env ## Levanta el stack + Turnos API (perfil app)
	$(COMPOSE) --profile app up -d --build

up-carga: env ## Levanta el stack + Turnos API + generador de carga
	$(COMPOSE) --profile app --profile carga up -d --build

up-gpu: env ## Agrega el exporter de GPU NVIDIA (perfil gpu; requiere nvidia-container-toolkit)
	$(COMPOSE) --profile gpu up -d

down: ## Baja todo (los volúmenes con datos se conservan)
	$(COMPOSE) $(PERFILES) down

logs: ## Sigue los logs de todos los servicios
	$(COMPOSE) $(PERFILES) logs -f --tail=50

ps: ## Estado de los contenedores
	$(COMPOSE) $(PERFILES) ps

check: test-rules ## Valida toda la configuración (promtool, amtool, compose)
	@# Se monta en las mismas rutas que en docker-compose.yml para que los rule_files resuelvan igual.
	docker run --rm -v "$(CURDIR)/prometheus":/etc/prometheus:ro --entrypoint promtool $(PROM_IMAGE) \
		check config /etc/prometheus/prometheus.yml
	docker run --rm -v "$(CURDIR)/alertmanager":/etc/alertmanager:ro --entrypoint amtool $(AM_IMAGE) \
		check-config /etc/alertmanager/alertmanager.yml
	@for f in grafana/dashboards/*.json; do jq -e '.uid and .title and (.panels | length > 0)' "$$f" > /dev/null || { echo "Dashboard inválido: $$f"; exit 1; }; done; echo "Dashboards JSON: OK"
	@if [ -f .env ]; then $(COMPOSE) $(PERFILES) config -q; \
	 else $(COMPOSE) --env-file .env.example $(PERFILES) config -q; fi; echo "docker compose config: OK"

test-rules: ## Corre los tests unitarios de alertas (promtool test rules)
	$(DOCKER_RUN) --entrypoint promtool $(PROM_IMAGE) test rules tests/*.test.yml

smoke: ## Smoke test contra el stack levantado
	./scripts/smoke-test.sh

reload: ## Recarga la config de Prometheus y Alertmanager sin reiniciar
	curl -fsS -X POST http://127.0.0.1:9090/-/reload && echo "Prometheus recargado"
	curl -fsS -X POST http://127.0.0.1:9093/-/reload && echo "Alertmanager recargado"

alerta-prueba: ## Manda una alerta de prueba a Alertmanager (llega al alert-logger)
	./scripts/alerta-prueba.sh

backup: ## Backup de volúmenes y pg_dump en ./backups
	./scripts/backup.sh

clean: ## Baja todo y BORRA los volúmenes (se pierden métricas, logs y dashboards guardados)
	$(COMPOSE) $(PERFILES) down -v
