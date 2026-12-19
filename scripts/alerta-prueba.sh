#!/usr/bin/env bash
# Envía una alerta sintética a Alertmanager y verifica que llegue al alert-logger.
# Prueba la cadena Alertmanager -> receiver sin tener que romper nada.
set -euo pipefail
cd "$(dirname "$0")/.."

AM="http://127.0.0.1:${ALERTMANAGER_PORT:-9093}"
id="prueba-$(date +%s)"
fin="$(date -u -d '+5 minutes' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v+5M +%Y-%m-%dT%H:%M:%SZ)"

curl -fsS -X POST "$AM/api/v2/alerts" -H 'Content-Type: application/json' -d @- <<JSON
[{
  "labels": {"alertname": "AlertaDePrueba", "severity": "warning", "instance": "$id"},
  "annotations": {"summary": "Alerta de prueba enviada con scripts/alerta-prueba.sh",
                  "description": "Si ves esto en el alert-logger, la cadena de notificación funciona."},
  "endsAt": "$fin"
}]
JSON
echo "Alerta enviada ($id). Esperando a que Alertmanager la notifique (group_wait de warnings: 1 min)..."

for _ in $(seq 1 30); do
  if docker compose logs --no-log-prefix alert-logger 2>/dev/null | grep -q "$id"; then
    docker compose logs --no-log-prefix alert-logger | grep "$id" | tail -1 | jq .
    echo "OK: el alert-logger recibió la alerta."
    exit 0
  fi
  sleep 5
done
echo "La alerta no llegó al alert-logger en 150 s. Revisar: docker compose logs alertmanager" >&2
exit 1
