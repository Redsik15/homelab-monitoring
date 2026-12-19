"""Generador de carga para Turnos API.

Simula un cliente que navega el catálogo, consulta disponibilidad, reserva y cancela turnos,
y de vez en cuando provoca rechazos esperables (horario ocupado, fuera de horario, en el pasado)
para que los dashboards y las métricas de negocio tengan datos. Solo usa la biblioteca estándar.

Variables de entorno: API_URL, LOADGEN_EMAIL, LOADGEN_PASSWORD, LOADGEN_RPS.
"""

import json
import os
import random
import time
import urllib.error
import urllib.request
from collections import Counter
from datetime import date, datetime, timedelta, timezone

API = os.environ.get("API_URL", "http://turnos-api:8080").rstrip("/")
EMAIL = os.environ.get("LOADGEN_EMAIL", "cliente@turnos.local")
PASSWORD = os.environ.get("LOADGEN_PASSWORD", "cliente123")
RPS = max(0.1, float(os.environ.get("LOADGEN_RPS", "4")))

# Datos del perfil "demo" de Turnos API: 1 = Nico, 2 = Sofía; servicio 1 = Corte clásico (ambos lo ofrecen).
PROFESIONALES = [1, 2]
SERVICIO = 1

token = None
mis_turnos: list[int] = []
estadisticas: Counter = Counter()


def log(**campos) -> None:
    campos = {"ts": datetime.now(timezone.utc).isoformat(timespec="seconds"), **campos}
    print(json.dumps(campos, ensure_ascii=False), flush=True)


def pedir(metodo: str, ruta: str, cuerpo=None, auth: bool = False):
    """Hace un pedido y devuelve (status, json|None). Nunca lanza por errores HTTP."""
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    req = urllib.request.Request(API + ruta, data=datos, method=metodo)
    req.add_header("Content-Type", "application/json")
    req.add_header("User-Agent", "homelab-loadgen/1.0")
    if auth and token:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            estado, crudo = resp.status, resp.read()
    except urllib.error.HTTPError as e:
        estado, crudo = e.code, e.read()
    except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
        estadisticas["error_conexion"] += 1
        log(level="warn", mensaje="error de conexión", ruta=ruta, error=str(e))
        return 0, None
    estadisticas[f"{estado // 100}xx"] += 1
    if estado == 401 and auth:
        login()
    try:
        return estado, json.loads(crudo) if crudo else None
    except json.JSONDecodeError:
        return estado, None


def login() -> None:
    global token
    estado, cuerpo = pedir("POST", "/api/v1/auth/login", {"email": EMAIL, "password": PASSWORD})
    if estado == 200 and cuerpo:
        token = cuerpo.get("accessToken")
        log(level="info", mensaje="login correcto", email=EMAIL)
    else:
        token = None
        log(level="warn", mensaje="login fallido", status=estado)


def dia_habil_futuro() -> date:
    """Un martes a viernes entre 2 y 60 días adelante (ambos profesionales atienden)."""
    while True:
        dia = date.today() + timedelta(days=random.randint(2, 60))
        if dia.weekday() in (1, 2, 3, 4):
            return dia


def disponibilidad(profesional: int, dia: date) -> list:
    _, cuerpo = pedir("GET", f"/api/v1/profesionales/{profesional}/disponibilidad?fecha={dia}&servicioId={SERVICIO}")
    return (cuerpo or {}).get("slots", [])


def reservar(profesional: int, inicio: str):
    return pedir("POST", "/api/v1/turnos",
                 {"profesionalId": profesional, "servicioId": SERVICIO, "inicio": inicio,
                  "notas": "Reserva generada por homelab-loadgen"}, auth=True)


# --- Acciones -----------------------------------------------------------------------------

def ver_servicios():
    pedir("GET", "/api/v1/servicios")


def ver_profesionales():
    pedir("GET", "/api/v1/profesionales")


def ver_disponibilidad():
    disponibilidad(random.choice(PROFESIONALES), dia_habil_futuro())


def ver_mis_turnos():
    pedir("GET", "/api/v1/turnos/mios?size=10", auth=True)


def reservar_turno():
    profesional = random.choice(PROFESIONALES)
    slots = disponibilidad(profesional, dia_habil_futuro())
    if not slots:
        return
    inicio = random.choice(slots)["inicio"][:19]  # LocalDateTime en hora de Montevideo
    estado, cuerpo = reservar(profesional, inicio)
    if estado == 201 and cuerpo:
        mis_turnos.append(cuerpo["id"])
        # A veces "otro cliente" (en realidad el mismo) intenta el mismo horario: 409.
        if random.random() < 0.4:
            reservar(profesional, inicio)                       # profesional ocupado
        elif random.random() < 0.3:
            otro = 2 if profesional == 1 else 1
            reservar(otro, inicio)                              # cliente con otro turno a esa hora


def cancelar_turno():
    if mis_turnos:
        turno = mis_turnos.pop(random.randrange(len(mis_turnos)))
        pedir("PATCH", f"/api/v1/turnos/{turno}/cancelar", auth=True)


def reserva_invalida():
    if random.random() < 0.5:
        inicio = (date.today() - timedelta(days=3)).isoformat() + "T10:00:00"    # en el pasado
    else:
        inicio = dia_habil_futuro().isoformat() + "T22:00:00"                   # fuera de horario
    reservar(random.choice(PROFESIONALES), inicio)


def recurso_inexistente():
    pedir("GET", f"/api/v1/servicios/{random.randint(1000, 9999)}")             # 404


ACCIONES = [
    (ver_servicios, 30),
    (ver_profesionales, 15),
    (ver_disponibilidad, 20),
    (ver_mis_turnos, 10),
    (reservar_turno, 10),
    (cancelar_turno, 4),
    (reserva_invalida, 6),
    (recurso_inexistente, 5),
]


def main() -> None:
    log(level="info", mensaje="generador de carga iniciado", api=API, rps=RPS)
    while token is None:
        login()
        if token is None:
            time.sleep(5)
    funciones, pesos = zip(*ACCIONES)
    ultimo_resumen = time.monotonic()
    while True:
        inicio = time.monotonic()
        random.choices(funciones, pesos)[0]()
        if time.monotonic() - ultimo_resumen >= 60:
            log(level="info", mensaje="resumen del último minuto", **estadisticas, turnos_activos=len(mis_turnos))
            estadisticas.clear()
            ultimo_resumen = time.monotonic()
        time.sleep(max(0.0, 1 / RPS - (time.monotonic() - inicio)))


if __name__ == "__main__":
    main()
