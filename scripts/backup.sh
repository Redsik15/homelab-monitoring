#!/usr/bin/env bash
# Backup de los volúmenes del stack en archivos .tar.gz (y un pg_dump de Turnos API si está corriendo).
#
# Uso: ./scripts/backup.sh [directorio_destino]     (por defecto ./backups)
# Restaurar un volumen:
#   docker compose stop <servicio>
#   docker run --rm -v homelab-monitoring_<volumen>:/datos -v "$PWD/backups":/backup alpine:3.22 \
#     sh -c 'rm -rf /datos/* && tar xzf /backup/<archivo>.tar.gz -C /datos'
#   docker compose start <servicio>
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1

DESTINO="${1:-./backups}"
FECHA="$(date +%Y%m%d-%H%M%S)"
PROYECTO="homelab-monitoring"
mkdir -p "$DESTINO"
DESTINO="$(cd "$DESTINO" && pwd)"

# Grafana guarda usuarios, preferencias y anotaciones; Alertmanager, los silencios.
# Prometheus y Loki se detienen unos segundos para copiar un estado consistente.
for par in grafana-data:grafana alertmanager-data:alertmanager prometheus-data:prometheus loki-data:loki; do
  volumen="${par%%:*}"; servicio="${par##*:}"
  if ! docker volume inspect "${PROYECTO}_${volumen}" > /dev/null 2>&1; then
    echo "· ${volumen}: no existe, se omite"; continue
  fi
  echo "· ${volumen}"
  docker compose stop "$servicio" > /dev/null
  docker run --rm -v "${PROYECTO}_${volumen}":/datos:ro -v "$DESTINO":/backup alpine:3.22 \
    tar czf "/backup/${volumen}-${FECHA}.tar.gz" -C /datos .
  docker compose start "$servicio" > /dev/null
done

# Base de datos de Turnos API: pg_dump es consistente sin detener nada.
if docker compose --profile app ps --status running turnos-db 2>/dev/null | grep -q turnos-db; then
  echo "· turnos-db (pg_dump)"
  docker compose --profile app exec -T turnos-db pg_dump -U turnos -d turnos --format=custom \
    > "$DESTINO/turnos-db-${FECHA}.dump"
fi

# Retención local: se borran los backups de más de 14 días.
find "$DESTINO" -maxdepth 1 \( -name '*.tar.gz' -o -name '*.dump' \) -mtime +14 -delete

ls -lh "$DESTINO"/*"$FECHA"*
echo "Backup terminado en $DESTINO. Copialo fuera del servidor (otro disco, NAS o nube)."
