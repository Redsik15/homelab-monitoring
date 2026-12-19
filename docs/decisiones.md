# Decisiones técnicas

Registro de por qué se eligió cada pieza y qué se resignó a cambio.

## Prometheus (y no InfluxDB, Zabbix o un SaaS)

- **Por qué:** es el estándar de facto para métricas en infraestructura moderna; modelo pull, PromQL, reglas de
  alerta versionables y testeables con `promtool`. Spring Boot (Micrometer), node-exporter, cAdvisor y casi
  cualquier software exponen métricas en su formato.
- **Trade-off:** no está pensado para retención larga ni alta disponibilidad en un solo nodo. Para un homelab
  15 días alcanzan; si hiciera falta más, el siguiente paso sería `remote_write` a Thanos/Mimir/VictoriaMetrics.
- **Zabbix** es muy completo pero más pesado (base de datos relacional, agentes, UI propia) y su configuración
  vive en la base, no en archivos versionables.

## Loki + Grafana Alloy (y no ELK)

- **Por qué:** Loki indexa solo etiquetas, no el contenido: usa una fracción de la RAM y del disco de
  Elasticsearch, que en una máquina de 8 GB no es opción. Se consulta desde el mismo Grafana.
- **Alloy en vez de Promtail:** Promtail está deprecado desde Loki 3.x y entró en fin de vida; Alloy es su
  reemplazo oficial (es una distribución del OpenTelemetry Collector) y podría también recolectar métricas o
  trazas más adelante.
- **Lectura de logs por la API de Docker** (`loki.source.docker`) en vez de montar `/var/lib/docker/containers`:
  las etiquetas (nombre del contenedor, servicio de compose) salen directamente del descubrimiento.
- **Trade-off:** búsquedas de texto libre sobre mucho volumen son más lentas que en Elasticsearch. Para este
  volumen es irrelevante.

## node-exporter con `network_mode: host`

- **Por qué:** dentro de una red bridge, node-exporter vería la interfaz de red **del contenedor**, no la del
  servidor. Con la red y el PID del host, las métricas de red y de procesos son las reales.
- **Trade-off:** el puerto 9100 queda abierto en el host (no se puede atar a 127.0.0.1 porque Prometheus llega
  desde la red de Docker por `host.docker.internal`). Se mitiga con el firewall: ver
  [despliegue](despliegue-rocky-linux.md#firewall). Las métricas de node-exporter no contienen secretos, pero sí
  información del sistema.

## cAdvisor privilegiado

- **Por qué:** necesita leer los cgroups y el estado de Docker para atribuir CPU/memoria a cada contenedor.
- **Trade-off:** es el contenedor con más privilegios del stack. Se compensa: no publica puertos, no está en
  ninguna red externa, su filesystem es de solo lectura y se limitan las métricas que exporta (`--enable_metrics`)
  para bajar la cardinalidad.
- **Alternativa descartada:** las métricas del propio daemon de Docker (`metrics-addr`) no dan consumo por contenedor.

## Blackbox exporter

- Monitoreo "desde afuera": responde la pregunta que le importa al usuario (¿el sitio carga?) y además mide
  latencia y el vencimiento de certificados TLS (`probe_ssl_earliest_cert_expiry`) sin instalar nada en el sitio.
- **Limitación:** las sondas salen desde el propio servidor. Si se corta internet en casa, todos los sitios
  externos "caen" a la vez. Para monitoreo externo real convendría un segundo punto (un VPS chico o un servicio
  como Uptime Kuma en otra red).

## Descubrimiento por DNS para los perfiles opcionales

Los jobs de Turnos API y de la GPU usan `dns_sd_configs` con el nombre del contenedor. Si el perfil no está
levantado no hay target (en vez de uno caído para siempre que mantendría `InstanciaCaida` disparada). Es más simple
que `file_sd` (no hay que generar archivos) y no requiere darle a Prometheus acceso al socket de Docker
(`docker_sd_configs`).

## alert-logger propio (y no un receptor externo)

Para que el proyecto funcione "out of the box" y la cadena de alertas se pueda probar en CI sin secretos, el
receptor por defecto es un servicio de ~100 líneas en Python (biblioteca estándar, sin dependencias) que escribe
cada notificación en JSON. Como sus logs van a Loki, también se ven en Grafana. Telegram queda documentado y
comentado: requiere un token que nunca debe estar en el repo, y Alertmanager no expande variables de entorno, así
que se usa `bot_token_file`.

## Alertas en Prometheus (y no en Grafana Alerting)

- Las reglas viven en YAML, se revisan en un PR y **tienen tests unitarios** (`promtool test rules`) que corren
  en CI. Las alertas de Grafana se guardan en su base de datos.
- Alertmanager ofrece agrupación e inhibición maduras.
- Grafana igual muestra las alertas (datasource de Alertmanager y dashboard **Alertas**).

## Dashboards escritos a mano (y no importados de grafana.com)

Los dashboards de la comunidad son útiles, pero traen decenas de paneles que no se usan, variables que no aplican
y textos en inglés. Estos son pocos, en español, con `uid` fijo (links estables), unidades y umbrales coherentes
con las alertas (el umbral de un panel es el mismo número que el de la alerta) y una descripción en cada panel.

## Imágenes fijadas a versión exacta

`prom/prometheus:v3.17.0` y no `latest`: un `docker compose pull` nunca cambia nada sin un commit que lo diga.
Actualizar es editar el tag, correr `make check` y `make smoke`. Todas las imágenes del stack tienen variantes
`linux/amd64` y `linux/arm64` (Raspberry Pi 4/5), verificado con `docker manifest inspect`.

## nvidia_gpu_exporter (y no dcgm-exporter)

`dcgm-exporter` es el exportador oficial de NVIDIA, pero DCGM apunta a GPUs de datacenter (Tesla, A100, H100) y
no soporta bien las GeForce de consumo como la GT 1030. `utkuozdemir/nvidia_gpu_exporter` lee NVML/`nvidia-smi`,
que funciona con cualquier GPU soportada por el driver. **No se pudo probar con una GPU real** en el entorno de
desarrollo: el dashboard se validó con el backend `demo` del propio exporter, que genera datos sintéticos con los
mismos nombres de métricas.

## Turnos API construida desde GitHub

`build.context: https://github.com/Redsik15/turnos-api.git#main` evita duplicar el código de la aplicación: el
stack siempre construye la versión publicada con el Dockerfile multi-stage del propio repo. En un despliegue
"de verdad" lo correcto sería usar una imagen publicada en un registry (GHCR) con tag por versión.

## Lo que quedó afuera (a propósito)

- **Alta disponibilidad** (Prometheus duplicado, Alertmanager en cluster): no tiene sentido en un solo servidor.
- **Trazas distribuidas** (Tempo + OpenTelemetry): sería el siguiente paso natural para la API.
- **Autenticación de Prometheus/Alertmanager**: no se exponen fuera de `127.0.0.1`; si se publicaran, irían detrás
  de Nginx con autenticación básica o un proxy OAuth.
