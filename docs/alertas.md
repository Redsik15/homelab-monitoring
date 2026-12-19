# Alertas y runbooks

Todas las reglas están en [`prometheus/rules/`](../prometheus/rules) y tienen tests unitarios en
[`tests/`](../tests) (`make test-rules`). Cada alerta lleva:

- `severity`: `critical` (hay que actuar ya) o `warning` (hay que mirarlo hoy).
- `summary` y `description` en español, con los valores reales interpolados.
- `runbook_url`: apunta a la sección correspondiente de este documento.

## Resumen

| Alerta | Severidad | Condición | `for` | Origen |
|---|---|---|---|---|
| [InstanciaCaida](#instanciacaida) | critical | `up == 0` | 1m | Prometheus |
| [CPUAlta](#cpualta) | warning | CPU > 85 % | 10m | node-exporter |
| [MemoriaAlta](#memoriaalta) | warning | Memoria usada > 90 % | 10m | node-exporter |
| [DiscoCasiLleno](#discocasilleno) | warning / critical | Uso > 85 % / > 95 % | 5m | node-exporter |
| [DiscoSeLlenaraEn24h](#discosellenaraen24h) | warning | `predict_linear` 6 h → 24 h < 0 y uso > 50 % | 30m | node-exporter |
| [ContenedorReiniciando](#contenedorreiniciando) | warning | > 2 reinicios en 15 min | 0m | cAdvisor |
| [SitioCaido](#sitiocaido) | critical | `probe_success == 0` | 2m | blackbox-exporter |
| [CertificadoPorVencer](#certificadoporvencer) | warning | Certificado TLS vence en < 14 días | 1h | blackbox-exporter |
| [ApiErrores5xx](#apierrores5xx) | critical | > 5 % de respuestas 5xx (con > 0,1 req/s) | 5m | Turnos API |
| [ApiLatenciaAlta](#apilatenciaalta) | warning | p95 > 1 s | 10m | Turnos API |
| [GPUTemperaturaAlta](#gputemperaturaalta) | warning | GPU > 85 °C | 5m | nvidia_gpu_exporter (perfil `gpu`) |

### Criterios de diseño

- **Alertar por síntomas, con `for`**: un pico de CPU de 30 segundos no despierta a nadie; 10 minutos seguidos sí.
- **Pocas alertas `critical`**: solo las que implican que un servicio no funciona o está a punto de dejar de hacerlo.
- **Umbrales mínimos de tráfico**: `ApiErrores5xx` exige al menos 0,1 req/s para que 1 error sobre 2 pedidos no sea un 50 %.
- **Recording rules** (`prometheus/rules/registros.yml`): las expresiones que comparten alertas y dashboards
  se calculan una vez (`instance:node_cpu_utilizacion:ratio`, `job:http_server_requests_latencia:p95_5m`, etc.).

## Ruteo e inhibiciones (Alertmanager)

Configuración: [`alertmanager/alertmanager.yml`](../alertmanager/alertmanager.yml).

| Severidad | `group_wait` | `repeat_interval` |
|---|---|---|
| critical | 10 s | 1 h |
| warning | 1 min | 12 h |

Inhibiciones (para no recibir cinco avisos por un solo problema):

1. Una `critical` silencia la `warning` de la misma alerta e instancia (ej.: `DiscoCasiLleno` al 97 % avisa una vez, no dos).
2. `InstanciaCaida` silencia el resto de las alertas de esa instancia.
3. `SitioCaido` silencia `CertificadoPorVencer` del mismo sitio.

### Receptores

- **alert-logger** (por defecto): un servicio mínimo en Python incluido en el stack que escribe cada notificación
  como una línea JSON. Se ve con `docker compose logs -f alert-logger` y en el dashboard **Alertas** de Grafana.
  Permite probar toda la cadena sin configurar ningún secreto.
- **Telegram** (opcional, comentado en la configuración):
  1. Crear un bot con [@BotFather](https://t.me/BotFather) y obtener el token.
  2. Mandarle un mensaje al bot y obtener el `chat_id` con
     `curl -s "https://api.telegram.org/bot<TOKEN>/getUpdates" | jq '.result[0].message.chat.id'`.
  3. Guardar el token en un archivo que **no** se commitea (el directorio está en `.gitignore`):
     ```bash
     mkdir -p alertmanager/secrets
     printf '%s' 'TOKEN_DEL_BOT' > alertmanager/secrets/telegram_token
     chmod 600 alertmanager/secrets/telegram_token
     # El contenedor corre como "nobody" (65534): tiene que poder leerlo
     sudo chown 65534:65534 alertmanager/secrets/telegram_token
     ```
  4. En `docker-compose.yml`, descomentar el volumen `./alertmanager/secrets:/etc/alertmanager/secrets:ro`.
  5. En `alertmanager.yml`, descomentar el receiver `telegram`, poner el `chat_id` y usarlo en las rutas
     (por ejemplo, `receiver: telegram` en la ruta de `critical`).
  6. `make check && docker compose up -d alertmanager`.

  Alertmanager **no expande variables de entorno** en su configuración; por eso el token va en un archivo
  (`bot_token_file`) y nunca en el YAML.

### Probar las notificaciones

```bash
make alerta-prueba          # manda una alerta sintética a Alertmanager y espera a verla en el alert-logger
docker compose stop node-exporter   # InstanciaCaida (critical) llega en ~1,5 min
docker compose start node-exporter  # ... y la notificación "resolved" poco después
```

---

## Runbooks

### InstanciaCaida

**Qué significa:** Prometheus no puede leer las métricas de un target hace más de 1 minuto.

**Por qué importa:** o el servicio está caído, o no lo estamos viendo (y entonces el resto de las alertas de esa instancia no sirven).

**Qué hacer:**
1. Ver qué target falla y el error: Prometheus → *Status → Targets* (`http://127.0.0.1:9090/targets`).
2. `docker compose ps` — ¿el contenedor está `Up`/`healthy`? Si se reinicia en loop, ver `ContenedorReiniciando`.
3. `docker compose logs --tail=100 <servicio>`.
4. Si es `node` (node-exporter, red del host): verificar que escuche en 9100 (`ss -ltnp | grep 9100`) y que el
   firewall permita el tráfico desde la red de Docker.
5. Si es un servidor remoto: ping, SSH y estado del exporter allí (`systemctl status node_exporter`).

### CPUAlta

**Qué significa:** el uso promedio de CPU supera el 85 % durante 10 minutos.

**Qué hacer:**
1. Dashboard **Servidor** → *Uso de CPU por modo*: si domina `iowait`, el cuello de botella es el disco, no la CPU.
2. Dashboard **Contenedores** → *CPU por contenedor* para identificar al responsable.
3. En el host: `top -o %CPU` o `htop`.
4. Si es un contenedor, ajustar su límite (`deploy.resources.limits.cpus`) o investigar la causa (loop, carga real, cron).

### MemoriaAlta

**Qué significa:** queda menos del 10 % de memoria disponible (`MemAvailable`, que ya descuenta la caché liberable).

**Qué hacer:**
1. Dashboard **Contenedores** → *Memoria por contenedor*.
2. `free -h`, `ps aux --sort=-rss | head`.
3. Revisar si hubo OOM kills: `dmesg -T | grep -i oom` o `journalctl -k | grep -i oom`.
4. Bajar límites/retención (Prometheus y Loki son los que más crecen) o agregar swap/RAM.

### DiscoCasiLleno

**Qué significa:** un sistema de archivos supera el 85 % (warning) o el 95 % (critical).

**Por qué importa:** con el disco lleno fallan las escrituras de bases de datos, logs y del propio Prometheus.

**Qué hacer:**
1. `df -h` y `sudo du -xh --max-depth=1 / | sort -h | tail` para encontrar qué crece.
2. Docker suele ser el culpable: `docker system df`, `docker image prune -a` (borra imágenes sin usar),
   `docker builder prune`.
3. Revisar la retención: `PROMETHEUS_RETENTION_SIZE` y `LOKI_RETENTION_PERIOD` en `.env`.
4. Logs del sistema: `journalctl --disk-usage` y `sudo journalctl --vacuum-size=500M`.

### DiscoSeLlenaraEn24h

**Qué significa:** proyectando la tendencia de las últimas 6 horas, el disco se llena en menos de un día
(y ya está por encima del 50 %, para ignorar descargas puntuales en discos vacíos).

**Qué hacer:** lo mismo que `DiscoCasiLleno`, pero con tiempo para investigar con calma. El panel
*Espacio libre y proyección* del dashboard **Servidor** muestra la tendencia. Causas típicas: un log que crece
sin rotación, un backup que no limpia los anteriores, una descarga grande.

### ContenedorReiniciando

**Qué significa:** un contenedor arrancó más de 2 veces en 15 minutos (crash loop). Se detecta con
`changes(container_start_time_seconds[15m])`, porque cAdvisor no expone un contador de reinicios.

**Qué hacer:**
1. `docker compose ps` y `docker inspect <contenedor> --format '{{.State.ExitCode}} {{.State.OOMKilled}}'`.
2. Si `OOMKilled=true`: el límite de memoria es chico → subir `deploy.resources.limits.memory`.
3. `docker logs --tail=200 <contenedor>` o el panel de logs en Grafana (Explore → Loki → `{container="<nombre>"}`).
4. Si falla el healthcheck: revisar dependencias (base de datos, variables de entorno, permisos de volúmenes).

### SitioCaido

**Qué significa:** la sonda HTTP de blackbox-exporter falla hace más de 2 minutos (timeout, DNS, error TLS o código no 2xx).

**Qué hacer:**
1. Dashboard **Disponibilidad** → tabla *Detalle por sitio* (código HTTP) y *Tiempo de respuesta*.
2. Ver el motivo exacto: `http://127.0.0.1:9115/probe?target=<URL>&module=http_2xx&debug=true`.
3. Probar desde el servidor y desde afuera: `curl -sv <URL>`. Si falla solo desde el servidor, el problema es
   la conectividad del servidor (DNS, salida a internet), no el sitio.
4. Sitios en GitHub Pages: revisar <https://www.githubstatus.com>.

### CertificadoPorVencer

**Qué significa:** el certificado TLS del sitio vence en menos de 14 días.

**Qué hacer:**
1. Ver el certificado: `echo | openssl s_client -connect host:443 -servername host 2>/dev/null | openssl x509 -noout -dates -issuer`.
2. Si es Let's Encrypt con certbot: `sudo certbot renew --dry-run` y revisar el timer (`systemctl list-timers | grep certbot`).
3. GitHub Pages renueva solo; si no lo hace, revisar el dominio personalizado y el registro DNS.

### ApiErrores5xx

**Qué significa:** más del 5 % de los pedidos a Turnos API terminan en 5xx durante 5 minutos.

**Qué hacer:**
1. Dashboard **Turnos API** → *Respuestas por código* y *Logs* (filtrar nivel `error`).
2. Verificar la base de datos: `docker compose ps turnos-db`, panel *Pool de conexiones (HikariCP)*:
   si hay conexiones esperando, la base está lenta o caída.
3. `curl -s http://127.0.0.1:8080/actuator/health | jq`.
4. Si empezó con un deploy, volver a la imagen anterior.

### ApiLatenciaAlta

**Qué significa:** el percentil 95 de latencia supera 1 segundo durante 10 minutos.

**Qué hacer:**
1. Panel *Latencia p95 por endpoint* para encontrar el endpoint lento.
2. JVM: *Memoria heap* cerca del máximo y *Pausas de GC* altas indican falta de memoria.
3. Base de datos: *Tiempo para obtener una conexión* alto → pool saturado o consultas lentas
   (`pg_stat_statements`, índices).
4. CPU del host (dashboard **Servidor**).

### GPUTemperaturaAlta

**Qué significa:** la GPU supera 85 °C durante 5 minutos (solo con el perfil `gpu`).

**Qué hacer:**
1. Dashboard **GPU**: ¿coincide con uso alto (transcodificación, cómputo)?
2. Limpiar polvo, revisar el flujo de aire del gabinete. Una GT 1030 pasiva depende del ventilador del gabinete.
3. `nvidia-smi -q -d TEMPERATURE,PERFORMANCE` muestra si la GPU ya está bajando su frecuencia (*thermal slowdown*).
