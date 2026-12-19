# homelab-monitoring 📈

[![CI](https://github.com/Redsik15/homelab-monitoring/actions/workflows/ci.yml/badge.svg)](https://github.com/Redsik15/homelab-monitoring/actions/workflows/ci.yml)
![Prometheus](https://img.shields.io/badge/Prometheus-3.17-E6522C?logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-13.4-F46800?logo=grafana&logoColor=white)
![Loki](https://img.shields.io/badge/Loki-3.7-F2CC0C?logo=grafana&logoColor=black)
![Docker Compose](https://img.shields.io/badge/Docker%20Compose-v2-2496ED?logo=docker&logoColor=white)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Stack de **monitoreo y observabilidad para un servidor casero**, listo para levantar con un solo
`docker compose up -d`: métricas del servidor y de cada contenedor, disponibilidad de sitios web con vencimiento de
certificados TLS, logs centralizados, alertas con runbooks y dashboards de Grafana hechos a mano. Incluye como
ejemplo la [Turnos API](https://github.com/Redsik15/turnos-api) (Spring Boot) instrumentada con métricas técnicas y
de negocio, y un generador de carga para ver todo en movimiento.

> **English summary** — Self-hosted monitoring stack for a homelab server, deployed with Docker Compose:
> **Prometheus** (recording + alerting rules with `promtool` unit tests), **Alertmanager** (severity routing,
> inhibition rules, webhook receiver, optional Telegram), **node-exporter**, **cAdvisor**, **blackbox-exporter**
> (HTTP uptime and TLS expiry), **Loki + Grafana Alloy** (Docker log collection) and **Grafana** with provisioned
> datasources and six hand-built dashboards. Includes a Spring Boot demo app with business metrics, a load
> generator, optional NVIDIA GPU monitoring, security hardening (no default credentials, localhost-only ports,
> read-only containers, resource limits), a smoke test, GitHub Actions CI and a deployment guide for Rocky Linux 9
> (firewalld, SELinux, Nginx + TLS, backups). Docs are in Spanish.

![Dashboard Servidor](docs/img/servidor.png)

---

## Índice

- [Qué incluye](#qué-incluye)
- [Arquitectura](#arquitectura)
- [Inicio rápido](#inicio-rápido)
- [Servicios y puertos](#servicios-y-puertos)
- [Dashboards](#dashboards)
- [Alertas](#alertas)
- [Agregar un target](#agregar-un-target)
- [Calidad: tests y CI](#calidad-tests-y-ci)
- [Seguridad](#seguridad)
- [Estructura del proyecto](#estructura-del-proyecto)
- [Tecnologías](#tecnologías)
- [Documentación](#documentación)

## Qué incluye

- **Servidor**: CPU por modo, memoria, disco por punto de montaje con proyección de llenado a 24 h, I/O, red,
  carga y uptime (node-exporter).
- **Contenedores**: CPU, memoria y red de cada contenedor de Docker (cAdvisor).
- **Disponibilidad**: sondas HTTP a sitios públicos y a los endpoints de salud internos, con latencia, código de
  respuesta, disponibilidad de 24 h y **días hasta que vence el certificado TLS** (blackbox-exporter).
- **Logs**: todos los contenedores, descubiertos automáticamente por Grafana Alloy y guardados en Loki, con el
  nivel extraído de los logs JSON.
- **Aplicación**: Turnos API (Java 21 + Spring Boot 4) con pedidos por segundo, latencia p50/p95/p99 por histograma,
  tasa de errores, JVM, pool de conexiones HikariCP, **turnos reservados, cancelados y rechazados por motivo**,
  y sus logs al lado.
- **Alertas**: 11 reglas con severidad, descripción en español y runbook, enrutadas por Alertmanager con
  inhibiciones. Llegan a un receptor incluido (alert-logger) sin configurar ningún secreto; Telegram es opcional.
- **GPU NVIDIA** (opcional): temperatura, uso, VRAM, consumo y ventilador, pensado para una GeForce GT 1030.
- **Operación**: `Makefile`, smoke test, script de alerta de prueba, backups de volúmenes y guía de despliegue.

## Arquitectura

```mermaid
flowchart LR
    subgraph HOST["Servidor · Docker Compose"]
        NE["node-exporter"]
        CA["cAdvisor"]
        BB["blackbox-exporter"]
        API["Turnos API<br/>(perfil app)"]
        GPU["gpu-exporter<br/>(perfil gpu)"]
        PR[("Prometheus")]
        AM["Alertmanager"] --> LOG["alert-logger"]
        AL["Grafana Alloy"] --> LK[("Loki")]
        GF["Grafana"]
        PR -- scrape --> NE & CA & BB & API & GPU
        PR -- alertas --> AM
        GF --> PR & LK & AM
    end
    BB -- "HTTP / TLS" --> WEB(["Sitios públicos"])
    AL -. "docker.sock (ro)" .-> HOST
    AM -. opcional .-> TG(["Telegram"])
    U(["Navegador"]) -- "HTTPS · Nginx" --> GF
```

Detalle de flujos, red, seguridad y consumo de recursos en [docs/arquitectura.md](docs/arquitectura.md).

## Inicio rápido

Requisitos: Docker Engine con Compose v2 (Linux; en Windows/macOS funciona con Docker Desktop, salvo las métricas
reales del host).

```bash
git clone https://github.com/Redsik15/homelab-monitoring.git
cd homelab-monitoring
cp .env.example .env          # cambiá las contraseñas "cambiame..."
make up                       # = docker compose up -d
make smoke                    # verifica que todo esté arriba
```

Abrí <http://localhost:3000> y entrá con el usuario y la contraseña de `.env`.

Con la aplicación de ejemplo y el generador de carga (la primera vez compila la API desde GitHub, unos minutos):

```bash
make up-carga                 # = docker compose --profile app --profile carga up -d --build
```

Otros comandos: `make help`.

| Comando | Qué hace |
|---|---|
| `make up` / `make down` | levantar / bajar (los datos quedan en volúmenes) |
| `make up-app`, `make up-carga`, `make up-gpu` | perfiles opcionales |
| `make check` | valida Prometheus, reglas, Alertmanager, dashboards y compose; corre los tests de alertas |
| `make smoke` | smoke test contra el stack levantado |
| `make alerta-prueba` | manda una alerta sintética y verifica que llegue al alert-logger |
| `make reload` | recarga Prometheus y Alertmanager sin reiniciar |
| `make backup` | backup de volúmenes y `pg_dump` |

Para un servidor real (firewall, SELinux, Nginx con TLS, backups, PC vieja, Raspberry Pi, Proxmox):
[docs/despliegue-rocky-linux.md](docs/despliegue-rocky-linux.md).

## Servicios y puertos

Todos los puertos se publican **solo en 127.0.0.1**. Desde otra máquina: Nginx (recomendado) o un túnel SSH
(`ssh -L 3000:127.0.0.1:3000 usuario@servidor`).

| Servicio | Imagen | Puerto | Para qué |
|---|---|---|---|
| Grafana | `grafana/grafana:13.4.0` | 3000 (`GRAFANA_BIND`) | dashboards |
| Prometheus | `prom/prometheus:v3.17.0` | 9090 | métricas y reglas |
| Alertmanager | `prom/alertmanager:v0.35.1` | 9093 | ruteo de alertas |
| Loki | `grafana/loki:3.7.11` | 3100 | logs |
| Grafana Alloy | `grafana/alloy:v1.23.0` | — | recolector de logs |
| node-exporter | `prom/node-exporter:v1.13.1` | 9100 (red del host) | métricas del servidor |
| cAdvisor | `gcr.io/cadvisor/cadvisor:v0.55.1` | — | métricas de contenedores |
| blackbox-exporter | `prom/blackbox-exporter:v0.30.0` | 9115 | sondas HTTP/TLS |
| alert-logger | build local (`python:3.14.11-alpine`) | — | receptor de alertas |
| Turnos API *(app)* | build desde GitHub | 8080 | aplicación de ejemplo |
| PostgreSQL *(app)* | `postgres:16.16-alpine` | — | base de Turnos API |
| loadgen *(carga)* | build local (`python:3.14.11-alpine`) | — | genera tráfico |
| gpu-exporter *(gpu)* | `utkuozdemir/nvidia_gpu_exporter:2.2.0` | — | GPU NVIDIA |

Todas las imágenes tienen variantes `amd64` y `arm64`.

## Dashboards

Seis dashboards escritos a mano (no importados), en la carpeta **Homelab**, con `uid` fijo, unidades coherentes y
los mismos umbrales que las alertas:

| Dashboard | Contenido |
|---|---|
| **Servidor** | uptime, CPU, memoria, disco, carga, I/O, red, proyección de llenado |
| **Contenedores** | CPU, memoria y red por contenedor, reinicios, tabla de consumo |
| **Disponibilidad** | estado de cada sonda, historial, latencia, días hasta el vencimiento TLS, detalle por sitio |
| **Turnos API** | RPS, latencia p50/p95/p99, códigos de respuesta, métricas de negocio, JVM, HikariCP, logs |
| **Alertas** | alertas activas por severidad, historial y notificaciones entregadas |
| **GPU** | temperatura, uso, VRAM, consumo, ventilador (perfil `gpu`) |

| | |
|---|---|
| ![Turnos API](docs/img/turnos-api.png) | ![Disponibilidad](docs/img/disponibilidad.png) |
| ![Contenedores](docs/img/contenedores.png) | ![Alertas](docs/img/alertas.png) |

## Alertas

| Alerta | Severidad | Condición |
|---|---|---|
| InstanciaCaida | critical | un target no responde hace 1 min |
| CPUAlta | warning | CPU > 85 % durante 10 min |
| MemoriaAlta | warning | memoria > 90 % durante 10 min |
| DiscoCasiLleno | warning / critical | disco > 85 % / > 95 % |
| DiscoSeLlenaraEn24h | warning | la tendencia de 6 h lo llena en < 24 h |
| ContenedorReiniciando | warning | > 2 reinicios en 15 min |
| SitioCaido | critical | la sonda HTTP falla durante 2 min |
| CertificadoPorVencer | warning | certificado TLS vence en < 14 días |
| ApiErrores5xx | critical | > 5 % de respuestas 5xx durante 5 min |
| ApiLatenciaAlta | warning | p95 > 1 s durante 10 min |
| GPUTemperaturaAlta | warning | GPU > 85 °C durante 5 min |

Ruteo por severidad, inhibiciones, configuración de Telegram y **runbook de cada alerta** (qué significa y qué
hacer) en [docs/alertas.md](docs/alertas.md).

## Agregar un target

Un sitio web a vigilar: sumarlo en `prometheus/prometheus.yml`, job `blackbox-externo`:

```yaml
      - targets:
          - https://redsik15.github.io/giulianocrottis-portfolio/
          - https://mi-sitio.uy/          # ← nuevo
```

y aplicar sin reiniciar:

```bash
make check && make reload
```

Otro servidor con node-exporter, una aplicación con `/metrics` o equipos de la red por ping: ver
[Personalizar](docs/despliegue-rocky-linux.md#personalizar).

## Calidad: tests y CI

- **Tests unitarios de alertas** con `promtool test rules` ([tests/](tests)): cada alerta tiene casos que deben
  disparar (con sus etiquetas y textos exactos) y casos que no (por ejemplo, poco tráfico o un disco casi vacío
  que se llena rápido).
- **`make check`**: `promtool check config`, `promtool check rules`, `amtool check-config`, validación de los JSON
  de dashboards con `jq` y `docker compose config`.
- **Smoke test** ([scripts/smoke-test.sh](scripts/smoke-test.sh)): espera a que Prometheus, Alertmanager, Loki y
  Grafana estén listos, que los 6 dashboards y los 3 datasources estén aprovisionados, que todas las reglas
  carguen sin errores, que todos los targets internos estén `UP` y que Loki reciba logs. Las sondas a internet
  se informan pero no hacen fallar el test.
- **GitHub Actions** ([ci.yml](.github/workflows/ci.yml)): job `lint` (yamllint, shellcheck, promtool, amtool,
  jq, compose) y job `smoke`, que levanta el stack completo en el runner, corre el smoke test y una alerta de prueba
  de punta a punta.

## Seguridad

- Sin credenciales por defecto: la contraseña de Grafana es obligatoria (`docker compose up` falla si falta) y
  todos los secretos viven en `.env`, que no se versiona. Sin usuario anónimo ni registro abierto en Grafana.
- Puertos solo en `127.0.0.1`; la única entrada pensada es Nginx con TLS.
- Contenedores con sistema de archivos de solo lectura, `no-new-privileges`, configuración montada `:ro`,
  límites de CPU y memoria, healthchecks, rotación de logs y reinicio automático.
- El token de Telegram, si se usa, va en un archivo (`bot_token_file`), nunca en el YAML.
- Trade-offs explicados (cAdvisor privilegiado, `docker.sock` en Alloy, node-exporter en la red del host) en
  [docs/decisiones.md](docs/decisiones.md).

## Estructura del proyecto

```
homelab-monitoring/
├── docker-compose.yml           # todo el stack; perfiles app, carga y gpu
├── .env.example                 # variables (copiar a .env)
├── Makefile                     # up, down, check, smoke, backup...
├── prometheus/
│   ├── prometheus.yml           # scrape configs, sondas, descubrimiento por DNS
│   └── rules/                   # recording rules y alertas por área
├── tests/                       # tests unitarios de alertas (promtool test rules)
├── alertmanager/
│   ├── alertmanager.yml         # ruteo por severidad, inhibiciones, receptores
│   └── templates/telegram.tmpl
├── blackbox/blackbox.yml        # módulos http_2xx, https_2xx, tls_connect, icmp
├── loki/loki.yml                # almacenamiento local, retención con compactor
├── alloy/config.alloy           # descubrimiento de contenedores y envío de logs
├── grafana/
│   ├── provisioning/            # datasources y proveedor de dashboards
│   └── dashboards/              # 6 dashboards JSON
├── alert-logger/                # receptor de webhooks (Python, sin dependencias)
├── loadgen/                     # generador de carga para Turnos API
├── scripts/
│   ├── smoke-test.sh
│   ├── alerta-prueba.sh
│   └── backup.sh
├── docs/
│   ├── arquitectura.md
│   ├── alertas.md               # tabla de alertas y runbooks
│   ├── decisiones.md            # por qué cada herramienta
│   ├── despliegue-rocky-linux.md
│   └── img/                     # capturas
└── .github/workflows/ci.yml
```

## Tecnologías

Prometheus · PromQL · Alertmanager · Grafana · Loki · LogQL · Grafana Alloy · node-exporter · cAdvisor ·
blackbox-exporter · nvidia_gpu_exporter · Docker · Docker Compose · Bash · Python · GitHub Actions · Nginx ·
Let's Encrypt · Rocky Linux · firewalld · SELinux · Spring Boot Actuator / Micrometer · PostgreSQL.

## Documentación

- [Arquitectura](docs/arquitectura.md): componentes, flujos de métricas, logs y alertas, red y recursos.
- [Alertas y runbooks](docs/alertas.md).
- [Despliegue en un servidor real](docs/despliegue-rocky-linux.md): Rocky Linux 9, Debian/Ubuntu, PC vieja,
  Raspberry Pi, Proxmox, firewall, SELinux, Nginx + TLS, backups, GPU y cómo personalizar.
- [Decisiones técnicas](docs/decisiones.md).

## Autor

**Giuliano Crotti** — estudiante de Desarrollo de Software en ESI-UTU, Montevideo, Uruguay.
GitHub: [@Redsik15](https://github.com/Redsik15) · Portfolio: <https://redsik15.github.io/giulianocrottis-portfolio/>

## Licencia

[MIT](LICENSE)
