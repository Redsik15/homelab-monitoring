#!/usr/bin/env bash
# Smoke test del stack levantado: verifica que cada componente responda y que Prometheus
# vea todos sus targets. Las sondas a sitios externos (alcance="externo") se informan pero no
# hacen fallar el test: dependen de internet, no del stack.
#
# Uso: ./scripts/smoke-test.sh            (timeout por defecto: 180 s)
#      SMOKE_TIMEOUT=300 ./scripts/smoke-test.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

TIMEOUT="${SMOKE_TIMEOUT:-180}"
PROM="http://127.0.0.1:${PROMETHEUS_PORT:-9090}"
AM="http://127.0.0.1:${ALERTMANAGER_PORT:-9093}"
LOKI="http://127.0.0.1:${LOKI_PORT:-3100}"
GRAFANA="http://127.0.0.1:${GRAFANA_PORT:-3000}"
DASHBOARDS=(servidor contenedores disponibilidad turnos-api alertas)

# Credenciales de Grafana desde .env (o .env.example en CI).
ENV_FILE=.env; [[ -f "$ENV_FILE" ]] || ENV_FILE=.env.example
GF_USER="$(grep -E '^GRAFANA_ADMIN_USER=' "$ENV_FILE" | cut -d= -f2- || true)"
GF_PASS="$(grep -E '^GRAFANA_ADMIN_PASSWORD=' "$ENV_FILE" | cut -d= -f2-)"
GF_USER="${GF_USER:-admin}"

verde() { printf '\033[32m✔ %s\033[0m\n' "$*"; }
amarillo() { printf '\033[33m! %s\033[0m\n' "$*"; }
rojo() { printf '\033[31m✘ %s\033[0m\n' "$*"; }

fallos=0
inicio=$(date +%s)

# Reintenta un comando hasta que funcione o se agote el tiempo.
esperar() {
  local descripcion="$1"; shift
  until "$@" > /dev/null 2>&1; do
    if (( $(date +%s) - inicio > TIMEOUT )); then
      rojo "$descripcion (timeout de ${TIMEOUT}s)"; fallos=$((fallos + 1)); return 1
    fi
    sleep 3
  done
  verde "$descripcion"
}

echo "== Componentes"
esperar "Prometheus listo"     curl -fsS "$PROM/-/ready"
esperar "Alertmanager listo"   curl -fsS "$AM/-/ready"
esperar "Loki listo"           curl -fsS "$LOKI/ready"
esperar "Grafana saludable"    bash -c "curl -fsS '$GRAFANA/api/health' | jq -e '.database == \"ok\"'"

echo "== Grafana"
grafana_api() { curl -fsS -u "$GF_USER:$GF_PASS" "$GRAFANA$1"; }
for uid in "${DASHBOARDS[@]}"; do
  esperar "Dashboard '$uid' aprovisionado" bash -c "$(declare -f grafana_api); GRAFANA='$GRAFANA' GF_USER='$GF_USER' GF_PASS='$GF_PASS' grafana_api /api/dashboards/uid/$uid"
done
for ds in prometheus loki; do
  esperar "Datasource '$ds' responde" bash -c "$(declare -f grafana_api); GRAFANA='$GRAFANA' GF_USER='$GF_USER' GF_PASS='$GF_PASS' grafana_api /api/datasources/uid/$ds/health | jq -e '.status == \"OK\"'"
done
# El datasource de Alertmanager no tiene endpoint de health: se consulta su API a través de Grafana.
esperar "Datasource 'alertmanager' responde" bash -c "$(declare -f grafana_api); GRAFANA='$GRAFANA' GF_USER='$GF_USER' GF_PASS='$GF_PASS' grafana_api /api/alertmanager/alertmanager/api/v2/status | jq -e '.config.route != null'"

echo "== Prometheus"
esperar "Reglas cargadas sin errores" bash -c \
  "curl -fsS '$PROM/api/v1/rules' | jq -e '[.data.groups[].rules[]] | length > 0 and all(.health == \"ok\")'"

# Todos los targets internos en "up". Se espera porque algunos (dns_sd, cAdvisor) tardan un scrape.
targets_internos_ok() {
  curl -fsS "$PROM/api/v1/targets?state=active" | jq -e '
    [.data.activeTargets[] | select(.labels.alcance != "externo")] as $t
    | ($t | length > 0) and ($t | all(.health == "up"))'
}
if ! esperar "Todos los targets internos en UP" targets_internos_ok; then
  curl -fsS "$PROM/api/v1/targets?state=active" | jq -r '.data.activeTargets[]
    | select(.labels.alcance != "externo" and .health != "up")
    | "   - \(.labels.job) \(.labels.instance): \(.health) \(.lastError)"'
fi

curl -fsSG "$PROM/api/v1/query" --data-urlencode 'query=probe_success{alcance="externo"}' \
  | jq -r '.data.result[] | "\(.value[1]) \(.metric.instance)"' | while read -r ok instancia; do
  if [[ "$ok" == "1" ]]; then verde "Sonda externa $instancia responde"
  else amarillo "Sonda externa $instancia NO responde (depende de internet; no afecta el resultado)"; fi
done

echo "== Logs"
esperar "Loki recibe logs de los contenedores (Alloy)" bash -c \
  "curl -fsSG '$LOKI/loki/api/v1/label/servicio/values' | jq -e '.data | index(\"prometheus\") != null'"

echo
if (( fallos > 0 )); then
  rojo "Smoke test con $fallos fallo(s)"; exit 1
fi
verde "Smoke test OK ($(( $(date +%s) - inicio )) s)"
