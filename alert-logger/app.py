"""alert-logger: receptor de webhooks de Alertmanager que escribe cada alerta en stdout (JSON).

Sirve para ver las notificaciones sin configurar Telegram, mail ni ningún secreto:
  docker compose logs -f alert-logger
Alloy envía esos logs a Loki, así que también aparecen en el dashboard "Alertas" de Grafana.

Endpoints:
  POST /alertas  webhook de Alertmanager
  GET  /health   para el healthcheck
  GET  /metrics  contador alertas_recibidas_total{estado, severidad} para Prometheus
"""

import json
import sys
from collections import Counter
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock

PUERTO = 9095
MAX_BODY = 1024 * 1024  # 1 MiB alcanza de sobra para un grupo de alertas

recibidas = Counter()
# Series conocidas en 0 desde el arranque: sin esto, increase() en Prometheus no ve la primera alerta
# (la serie aparecería directamente con valor 1).
for _estado in ("firing", "resolved"):
    for _severidad in ("critical", "warning"):
        recibidas[(_estado, _severidad)] = 0
lock = Lock()


def log(evento: dict) -> None:
    evento = {"ts": datetime.now(timezone.utc).isoformat(timespec="seconds"), **evento}
    print(json.dumps(evento, ensure_ascii=False), flush=True)


class Handler(BaseHTTPRequestHandler):
    server_version = "alert-logger/1.0"

    def _responder(self, codigo: int, cuerpo: str, tipo: str = "text/plain; charset=utf-8") -> None:
        datos = cuerpo.encode()
        self.send_response(codigo)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(datos)))
        self.end_headers()
        self.wfile.write(datos)

    def do_GET(self):
        if self.path == "/health":
            self._responder(200, "ok\n")
        elif self.path == "/metrics":
            lineas = [
                "# HELP alertas_recibidas_total Alertas recibidas desde Alertmanager.",
                "# TYPE alertas_recibidas_total counter",
            ]
            with lock:
                for (estado, severidad), n in sorted(recibidas.items()):
                    lineas.append(f'alertas_recibidas_total{{estado="{estado}",severidad="{severidad}"}} {n}')
            self._responder(200, "\n".join(lineas) + "\n", "text/plain; version=0.0.4")
        else:
            self._responder(404, "no encontrado\n")

    def do_POST(self):
        if self.path != "/alertas":
            self._responder(404, "no encontrado\n")
            return
        largo = int(self.headers.get("Content-Length") or 0)
        if largo <= 0 or largo > MAX_BODY:
            self._responder(413, "cuerpo vacío o demasiado grande\n")
            return
        try:
            payload = json.loads(self.rfile.read(largo))
        except json.JSONDecodeError:
            self._responder(400, "JSON inválido\n")
            return

        for alerta in payload.get("alerts", []):
            etiquetas = alerta.get("labels", {})
            estado = alerta.get("status", "desconocido")
            severidad = etiquetas.get("severity", "none")
            with lock:
                recibidas[(estado, severidad)] += 1
            log({
                "level": "warn" if estado == "firing" else "info",
                "evento": "alerta",
                "estado": estado,
                "alertname": etiquetas.get("alertname"),
                "severity": severidad,
                "instance": etiquetas.get("instance"),
                "summary": alerta.get("annotations", {}).get("summary"),
                "inicio": alerta.get("startsAt"),
                "receptor": payload.get("receiver"),
                "labels": etiquetas,
            })
        self._responder(200, "ok\n")

    def log_message(self, formato, *args):
        # Sin logs de acceso (el healthcheck y el scrape generarían mucho ruido).
        pass


if __name__ == "__main__":
    log({"level": "info", "evento": "inicio", "mensaje": f"alert-logger escuchando en :{PUERTO}"})
    try:
        ThreadingHTTPServer(("0.0.0.0", PUERTO), Handler).serve_forever()
    except KeyboardInterrupt:
        sys.exit(0)
