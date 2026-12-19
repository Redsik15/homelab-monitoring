# Arquitectura

## Vista general

```mermaid
flowchart LR
    subgraph HOST["Servidor (Docker)"]
        direction LR

        subgraph RECOLECCION["Recolección"]
            NE["node-exporter<br/>(red del host)"]
            CA["cAdvisor"]
            BB["blackbox-exporter"]
            AL["Grafana Alloy"]
            GPU["nvidia_gpu_exporter<br/>(perfil gpu)"]
        end

        subgraph APP["Perfil app"]
            API["Turnos API<br/>/actuator/prometheus"]
            DB[("PostgreSQL 16")]
            LG["loadgen<br/>(perfil carga)"]
        end

        subgraph ALMACEN["Almacenamiento"]
            PR[("Prometheus<br/>TSDB 15d")]
            LK[("Loki<br/>7d")]
        end

        AM["Alertmanager"]
        LOG["alert-logger"]
        GF["Grafana"]

        SOCK[/"docker.sock (ro)"/]
    end

    INTERNET(["Sitios públicos<br/>portfolio, GitHub"])
    USER(["Usuario"])
    TG(["Telegram<br/>(opcional)"])

    PR -- scrape --> NE & CA & BB & API & GPU
    BB -- "HTTP/TLS probe" --> INTERNET
    BB -- "health checks" --> API
    LG -- "HTTP" --> API
    API --> DB
    AL -- "descubre y lee logs" --> SOCK
    AL -- push --> LK
    PR -- alertas --> AM
    AM -- webhook --> LOG
    AM -. "bot_token_file" .-> TG
    GF -- PromQL --> PR
    GF -- LogQL --> LK
    GF -- API --> AM
    USER -- "HTTPS (Nginx)" --> GF
```

## Flujos

### Métricas (pull)

Prometheus scrapea cada 15 s (30 s cAdvisor, 60 s sondas externas):

| Job | Target | Qué mide |
|---|---|---|
| `node` | `host.docker.internal:9100` | CPU, memoria, disco, red y carga del host |
| `cadvisor` | `cadvisor:8080` | CPU, memoria y red por contenedor |
| `blackbox-externo` | sitios públicos vía `blackbox:9115/probe` | disponibilidad, latencia, código HTTP, vencimiento TLS |
| `blackbox-interno` | `/-/healthy`, `/ready`, `/api/health` de cada servicio | salud de los componentes del stack |
| `blackbox-turnos-api` | `turnos-api:8080/actuator/health` | salud de la aplicación (perfil `app`) |
| `turnos-api` | `turnos-api:8080/actuator/prometheus` | HTTP, JVM, HikariCP y métricas de negocio |
| `gpu` | `gpu-exporter:9835` | temperatura, uso, VRAM y consumo de la GPU (perfil `gpu`) |
| `prometheus`, `alertmanager`, `grafana`, `loki`, `alloy`, `blackbox`, `alert-logger` | — | el propio stack ("¿quién vigila al vigilante?") |

Los jobs de los perfiles opcionales (`turnos-api`, `blackbox-turnos-api`, `gpu`) usan `dns_sd_configs` contra el
DNS interno de Docker: si el contenedor no existe, el nombre no resuelve y **no hay target**, en vez de un target
caído permanente que dispararía `InstanciaCaida`. Al levantar el perfil, aparecen solos en menos de 30 s.

### Logs (push)

```mermaid
sequenceDiagram
    participant C as Contenedores
    participant D as Docker (json-file)
    participant A as Alloy
    participant L as Loki
    participant G as Grafana
    C->>D: stdout / stderr
    A->>D: discovery.docker (lista contenedores vía docker.sock)
    A->>D: loki.source.docker (lee logs vía API)
    A->>A: etiquetas container, servicio, proyecto, stream<br/>+ level extraído del JSON
    A->>L: push /loki/api/v1/push
    G->>L: LogQL {servicio="turnos-api", level="error"}
```

Las etiquetas son pocas y de baja cardinalidad a propósito (Loki indexa etiquetas, no contenido). El nivel
(`level`) se extrae del JSON de cada línea: Turnos API escribe en formato ECS (`log.level`), alert-logger y el
generador de carga en JSON simple (`level`).

### Alertas

```mermaid
flowchart LR
    R["Reglas<br/>prometheus/rules/*.yml"] --> P["Prometheus<br/>evalúa cada 15 s"]
    P -- "firing / resolved" --> AM["Alertmanager"]
    AM --> RT{"Ruta por<br/>severity"}
    RT -- "critical<br/>group_wait 10s, repeat 1h" --> W["alert-logger"]
    RT -- "warning<br/>group_wait 1m, repeat 12h" --> W
    AM -. "inhibe: critical > warning,<br/>InstanciaCaida > resto,<br/>SitioCaido > Certificado" .-> AM
```

## Red y puertos

Todos los servicios comparten la red `homelab-monitoring` (bridge). Solo se publican puertos en `127.0.0.1`:

| Servicio | Puerto en el host | Notas |
|---|---|---|
| Grafana | `${GRAFANA_BIND:-127.0.0.1}:3000` | el único pensado para exponerse (detrás de Nginx con TLS) |
| Prometheus | `127.0.0.1:9090` | |
| Alertmanager | `127.0.0.1:9093` | sin clustering (no abre 9094) |
| Loki | `127.0.0.1:3100` | |
| blackbox-exporter | `127.0.0.1:9115` | útil para depurar sondas (`&debug=true`) |
| node-exporter | `:9100` (red del host) | bloquear desde afuera con el firewall |
| Turnos API | `127.0.0.1:8080` | perfil `app` |
| cAdvisor, Alloy, alert-logger, PostgreSQL, gpu-exporter | — | solo red interna |

Para acceder desde otra máquina sin exponer nada: `ssh -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 usuario@servidor`.

## Seguridad

- **Sin secretos en el repositorio**: contraseñas en `.env` (ignorado por git; `.env.example` con valores de ejemplo),
  token de Telegram en un archivo montado en solo lectura.
- **Grafana**: sin usuario anónimo, sin registro de usuarios, contraseña de admin obligatoria
  (`${GRAFANA_ADMIN_PASSWORD:?...}` hace fallar `docker compose up` si falta), datasources y dashboards
  aprovisionados como solo lectura.
- **Contenedores**: `no-new-privileges`, sistema de archivos raíz en solo lectura (`read_only: true` + `tmpfs`
  donde hace falta), montajes de configuración `:ro`, límites de CPU y memoria, rotación de logs de Docker
  (10 MB × 3), healthchecks y `restart: unless-stopped`.
- **Privilegios mínimos**: el único contenedor privilegiado es cAdvisor (necesita leer cgroups del host).
  Alloy monta `docker.sock` en solo lectura; aun así, acceso al socket equivale a mucho poder sobre el host,
  y por eso Alloy no publica puertos. Ver [decisiones.md](decisiones.md).

## Recursos

Medido en el entorno de desarrollo con el stack completo y el generador de carga a 4 req/s:

| Servicio | RAM en uso | Límite |
|---|---|---|
| Grafana | ~200-420 MB | 640 MB |
| Turnos API (JVM) | ~350 MB | 640 MB |
| Prometheus | ~70-150 MB | 768 MB |
| Loki | ~80 MB | 384 MB |
| PostgreSQL | ~75 MB | 384 MB |
| Alloy | ~55 MB | 192 MB |
| resto (exporters, Alertmanager, alert-logger, loadgen) | ~100 MB en total | 64-192 MB c/u |
| **Total** | **~1-1,3 GB** | ~2,5 GB solo monitoreo; ~3,6 GB con todos los perfiles (suma de límites) |

Prometheus ingiere ~700 muestras/s (~15 000 series): con la compresión de la TSDB (~1-2 bytes por muestra)
son unos **60-120 MB por día**, es decir **~1-2 GB para la retención por defecto de 15 días**
(`PROMETHEUS_RETENTION_SIZE=5GB` es el techo de seguridad).
