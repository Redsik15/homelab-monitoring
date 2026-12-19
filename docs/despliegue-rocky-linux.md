# Despliegue en un servidor real

Guía para pasar del `docker compose up` de prueba a un servidor que queda prendido 24/7. El camino principal es
**Rocky Linux 9** (compatible con RHEL: firewalld y SELinux), pero también se cubre **Debian/Ubuntu Server**
(VPS genérico), **Raspberry Pi** y **Proxmox**.

- [Hardware: qué alcanza](#hardware-qué-alcanza)
- [Ejemplo: PC vieja (i5-2400, 8 GB, GT 1030)](#ejemplo-pc-vieja-i5-2400-8-gb-gt-1030)
- [1. Instalar Docker](#1-instalar-docker)
- [2. Clonar y configurar](#2-clonar-y-configurar)
- [Firewall](#firewall)
- [SELinux](#selinux)
- [3. Nginx con TLS delante de Grafana](#3-nginx-con-tls-delante-de-grafana)
- [4. Backups](#4-backups)
- [5. Actualizar](#5-actualizar)
- [Personalizar](#personalizar)
- [Monitoreo de GPU NVIDIA (opcional)](#monitoreo-de-gpu-nvidia-opcional)
- [Raspberry Pi, Proxmox y equipos con pocos recursos](#raspberry-pi-proxmox-y-equipos-con-pocos-recursos)

## Hardware: qué alcanza

El stack de monitoreo usa **~0,7-1 GB de RAM** en reposo (con Turnos API y su base, ~1,3 GB). Los límites de
memoria de `docker-compose.yml` suman ~2,5 GB para el monitoreo y ~3,6 GB con todos los perfiles: son techos, no
consumo.

| Equipo | ¿Sirve? | Notas |
|---|---|---|
| PC vieja x86_64, 4 GB+ RAM | Sí | Ideal: un SSD hace más diferencia que la CPU |
| Raspberry Pi 4/5 (4-8 GB) | Sí | Todas las imágenes tienen variante `arm64`. Usar SSD por USB, no la microSD |
| VPS 1 vCPU / 1 GB | Justo | Solo el stack de monitoreo, con retención baja (ver [pocos recursos](#raspberry-pi-proxmox-y-equipos-con-pocos-recursos)) |
| VPS 2 vCPU / 2-4 GB | Sí | |
| Proxmox: VM | Sí | Recomendado: una VM Rocky/Debian con Docker |
| Proxmox: contenedor LXC | Con cuidado | Requiere `nesting=1`; cAdvisor y node-exporter ven el LXC, no el host |

## Ejemplo: PC vieja (i5-2400, 8 GB, GT 1030)

Una PC de escritorio de 2011 (Sandy Bridge, 4 núcleos, 8 GB) sobra para este stack con la aplicación incluida.

**Sistema operativo:** Rocky Linux 9 (minimal) o Debian 13 / Ubuntu Server 24.04 LTS. Cualquiera de los tres
funciona igual con Docker; Rocky es el más parecido a lo que se encuentra en empresas (RHEL), Debian el más liviano.
Sin entorno gráfico: se administra por SSH y Grafana se usa desde el navegador de otra máquina.

**BIOS/UEFI:**
- *Restore on AC Power Loss* / *After Power Failure* → **Power On**: si se corta la luz, vuelve a arrancar sola.
- Desactivar suspensión/hibernación (S3) y, si no se usa, el Wake-on-LAN no hace falta.
- Si el equipo lo permite, modo **AHCI** para el disco (no IDE).
- Que arranque sin teclado ni monitor ("halt on: no errors").

En el sistema, por las dudas, desactivar la suspensión:

```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
```

**Disco:** un **SSD** (aunque sea de 120-240 GB) en vez del disco mecánico original. Prometheus y Loki escriben
todo el tiempo; en un HDD viejo eso se nota en el `iowait` y en la vida útil. Si queda el HDD, usarlo para backups.

**Retención estimada** (medida en desarrollo: ~700 muestras/s y ~15 000 series):

| | Por día | 15 días (default) | 30 días |
|---|---|---|---|
| Prometheus | 60-120 MB | 1-2 GB | 2-4 GB |
| Loki (con la app y carga) | 20-100 MB | — | 7 días ≈ 0,2-0,7 GB |

Con 8 GB de RAM y un SSD de 240 GB se puede subir tranquilamente a `PROMETHEUS_RETENTION_TIME=30d`,
`PROMETHEUS_RETENTION_SIZE=10GB` y `LOKI_RETENTION_PERIOD=336h` (14 días) en `.env`.

**GPU:** la GT 1030 se puede monitorear con el perfil `gpu` (ver [más abajo](#monitoreo-de-gpu-nvidia-opcional)).
Es arquitectura Pascal: usar la rama **580** del driver de NVIDIA, la última que soporta Pascal.

**Consumo eléctrico:** un i5-2400 en reposo con SSD ronda los 35-50 W en la pared (unos 25-35 kWh/mes).
Conviene medirlo con un enchufe medidor; el dashboard **GPU** muestra solo el consumo de la placa de video.

## 1. Instalar Docker

### Rocky Linux 9 / AlmaLinux / RHEL

```bash
sudo dnf -y update
sudo dnf -y install dnf-plugins-core git make jq
sudo dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
sudo dnf -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker
sudo usermod -aG docker "$USER"     # cerrar sesión y volver a entrar
docker compose version
```

> Rocky trae Podman por defecto. Este proyecto usa Docker Engine (`docker compose` con perfiles, `deploy.resources`
> y `host-gateway`); Podman Compose no está probado.

### Debian / Ubuntu Server (o cualquier VPS)

```bash
sudo apt-get update && sudo apt-get install -y ca-certificates curl git make jq
curl -fsSL https://get.docker.com -o get-docker.sh   # revisar el script antes de ejecutarlo
sudo sh get-docker.sh
sudo usermod -aG docker "$USER"
```

### Ajustes recomendados del daemon

`/etc/docker/daemon.json` (rotación de logs para todos los contenedores, no solo los de este stack):

```json
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "live-restore": true
}
```

`sudo systemctl restart docker`. `live-restore` mantiene los contenedores corriendo durante un reinicio del daemon.

## 2. Clonar y configurar

```bash
sudo mkdir -p /opt/homelab-monitoring && sudo chown "$USER": /opt/homelab-monitoring
git clone https://github.com/Redsik15/homelab-monitoring.git /opt/homelab-monitoring
cd /opt/homelab-monitoring

cp .env.example .env && chmod 600 .env
# Generar contraseñas y reemplazar los "cambiame":
openssl rand -base64 24   # para GRAFANA_ADMIN_PASSWORD, TURNOS_DB_PASSWORD, TURNOS_ADMIN_PASSWORD
openssl rand -base64 48   # para TURNOS_JWT_SECRET
nano .env

make check     # valida configuración y corre los tests de alertas (descarga las imágenes de Prometheus/Alertmanager)
make up        # o: make up-app (con Turnos API)
make smoke
```

Los contenedores tienen `restart: unless-stopped` y Docker arranca con el sistema: después de un corte de luz
todo vuelve solo (si la BIOS está configurada para encender).

## Firewall

Ningún servicio se publica fuera de `127.0.0.1`, **salvo node-exporter**, que usa la red del host y escucha en
`:9100`. Con la zona `public` por defecto de firewalld, el 9100 ya está cerrado desde afuera; lo único que hay que
abrir es HTTP/HTTPS para Nginx:

```bash
sudo firewall-cmd --permanent --add-service=http --add-service=https
sudo firewall-cmd --reload
sudo firewall-cmd --list-all        # verificar que 9100 NO aparezca
```

Prometheus llega a node-exporter desde la red de Docker. Docker (20.10+) pone sus interfaces en la zona `docker`
de firewalld, que acepta ese tráfico. Si el target `node` aparece caído:

```bash
sudo firewall-cmd --get-active-zones           # br-xxxx y docker0 deberían estar en la zona "docker"
sudo firewall-cmd --permanent --zone=docker --add-port=9100/tcp && sudo firewall-cmd --reload
```

Alternativa más estricta: `NODE_EXPORTER_LISTEN=172.17.0.1:9100` en `.env` (la IP de `docker0`, que es a donde
apunta `host-gateway`), así node-exporter ni siquiera escucha en la interfaz de la LAN.

**Debian/Ubuntu con UFW:**

```bash
sudo ufw default deny incoming
sudo ufw allow OpenSSH
sudo ufw allow 80,443/tcp
sudo ufw enable
```

> Ojo: los puertos que Docker publica con `-p 0.0.0.0:...` **saltean UFW y firewalld** (Docker escribe sus propias
> reglas de iptables/nftables). Por eso en este proyecto todos los puertos están atados a `127.0.0.1` y la única
> puerta de entrada es Nginx.

## SELinux

Rocky deja SELinux en `enforcing` (no lo desactives). Docker CE en RHEL arranca con el soporte de SELinux
**desactivado** (`"selinux-enabled": false`): los contenedores corren sin etiquetas y los bind mounts funcionan
sin cambios. Para endurecerlo:

1. Activarlo en `/etc/docker/daemon.json`: `"selinux-enabled": true` y reiniciar Docker.
2. Etiquetar los directorios de configuración que se montan, para que los contenedores puedan leerlos
   (equivale a agregar `:z` a cada volumen):

   ```bash
   cd /opt/homelab-monitoring
   sudo chcon -R -t container_file_t prometheus alertmanager blackbox loki alloy grafana
   ```

   O, en un `docker-compose.override.yml`, repetir los volúmenes con `:ro,z` (por ejemplo
   `./prometheus/prometheus.yml:/etc/prometheus/prometheus.yml:ro,z`).
3. Los servicios que leen el socket de Docker o el sistema del host (Alloy, cAdvisor, node-exporter) necesitan
   salir del confinamiento, en el override:

   ```yaml
   services:
     alloy:
       security_opt: [no-new-privileges:true, label=disable]
     node-exporter:
       security_opt: [no-new-privileges:true, label=disable]
   ```

   (cAdvisor ya corre `privileged`, que desactiva las etiquetas.)

Para diagnosticar: `sudo ausearch -m AVC -ts recent`.

## 3. Nginx con TLS delante de Grafana

Grafana queda en `127.0.0.1:3000`; Nginx termina TLS y es lo único expuesto.

```bash
sudo dnf -y install nginx certbot python3-certbot-nginx    # Debian/Ubuntu: apt install nginx certbot python3-certbot-nginx
sudo setsebool -P httpd_can_network_connect 1              # SELinux: permitir a Nginx conectarse a 127.0.0.1:3000
sudo systemctl enable --now nginx
```

`/etc/nginx/conf.d/grafana.conf`:

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    server_name grafana.midominio.uy;
    location / { return 301 https://$host$request_uri; }
}

server {
    listen 443 ssl;
    http2 on;
    server_name grafana.midominio.uy;

    # certbot completa estas dos líneas
    ssl_certificate     /etc/letsencrypt/live/grafana.midominio.uy/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/grafana.midominio.uy/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;

    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    # Grafana Live (actualizaciones en tiempo real) usa WebSockets
    location /api/live/ {
        proxy_pass http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
    }
}
```

```bash
sudo certbot --nginx -d grafana.midominio.uy      # obtiene el certificado y deja la renovación programada
sudo nginx -t && sudo systemctl reload nginx
```

En `.env`: `GRAFANA_ROOT_URL=https://grafana.midominio.uy` y `docker compose up -d grafana`.

**Sin dominio público** (solo LAN): usar un certificado autofirmado o [mkcert](https://github.com/FiloSottile/mkcert),
o directamente `GRAFANA_BIND=0.0.0.0` dentro de una red de confianza. Para acceder desde afuera sin abrir puertos,
una VPN (WireGuard, Tailscale) es más segura que exponer Grafana.

Tip: agregar `https://grafana.midominio.uy/api/health` como sonda en `blackbox-externo` para vigilar también el
certificado del propio servidor.

## 4. Backups

Qué respaldar:

| Qué | Dónde | ¿Crítico? |
|---|---|---|
| Configuración | este repositorio (git) + `.env` | **Sí** (`.env` no está en git: guardarlo aparte, cifrado) |
| Base de Turnos API | volumen `turnos-db-data` | **Sí** (`pg_dump`) |
| Grafana | volumen `grafana-data` | Poco: dashboards y datasources se aprovisionan desde archivos; guarda usuarios y preferencias |
| Alertmanager | volumen `alertmanager-data` | Poco: silencios activos |
| Prometheus / Loki | `prometheus-data`, `loki-data` | Opcional: es historial; se regenera solo |

```bash
./scripts/backup.sh /srv/backups/homelab
```

El script detiene unos segundos Prometheus y Loki para copiar un estado consistente, empaqueta cada volumen en un
`.tar.gz`, hace `pg_dump` de la base si está corriendo y borra los backups de más de 14 días. Programarlo con un
timer de systemd o cron:

```bash
# crontab -e   → todos los días a las 4:15
15 4 * * * cd /opt/homelab-monitoring && ./scripts/backup.sh /srv/backups/homelab >> /var/log/homelab-backup.log 2>&1
```

Y copiar los backups **fuera del servidor** (regla 3-2-1): otro disco, un NAS o la nube con `rclone`/`restic`.
Restaurar un volumen está explicado en la cabecera de `scripts/backup.sh`; restaurar la base:
`docker compose --profile app exec -T turnos-db pg_restore -U turnos -d turnos --clean < archivo.dump`.

## 5. Actualizar

```bash
cd /opt/homelab-monitoring
git pull                     # nuevas versiones de imágenes, reglas o dashboards
make check
docker compose pull && docker compose up -d
make smoke
```

Para actualizar una imagen a mano: cambiar el tag en `docker-compose.yml` (leer las release notes, sobre todo en
versiones mayores), `make check`, `docker compose up -d <servicio>`. Turnos API se reconstruye con
`docker compose --profile app build --pull turnos-api`.

## Personalizar

Después de cualquier cambio en `prometheus/` o `alertmanager/`: `make check` y `make reload` (recarga sin reiniciar).

### Agregar un sitio web a vigilar

En `prometheus/prometheus.yml`, job `blackbox-externo`:

```yaml
    static_configs:
      - targets:
          - https://redsik15.github.io/giulianocrottis-portfolio/
          - https://github.com/Redsik15
          - https://mi-otro-sitio.uy/            # ← nuevo
        labels:
          alcance: externo
```

Aparece solo en el dashboard **Disponibilidad**, con latencia, código HTTP y días hasta el vencimiento del
certificado, y queda cubierto por `SitioCaido` y `CertificadoPorVencer`.

### Agregar otro servidor (node-exporter remoto)

En el otro equipo, instalar node-exporter. Con Docker:

```bash
docker run -d --name node-exporter --restart unless-stopped --net host --pid host \
  -v /:/host:ro,rslave prom/node-exporter:v1.13.1 --path.rootfs=/host
```

O sin Docker, el binario de <https://github.com/prometheus/node_exporter/releases> con un servicio de systemd.
Abrir el 9100 **solo para la IP del servidor de monitoreo** (en ese otro equipo):

```bash
sudo firewall-cmd --permanent --zone=public \
  --add-rich-rule='rule family="ipv4" source address="192.168.1.10/32" port port="9100" protocol="tcp" accept'
sudo firewall-cmd --reload
# UFW: sudo ufw allow from 192.168.1.10 to any port 9100 proto tcp
```

Y en `prometheus/prometheus.yml`, en el job `node`, un target más con su nombre legible:

```yaml
  - job_name: node
    static_configs:
      - targets: ["host.docker.internal:9100"]
        labels:
          instance: homelab
      - targets: ["192.168.1.20:9100"]
        labels:
          instance: nas
    # (borrar el relabel_configs que fija instance=homelab: ahora lo define cada target)
```

El dashboard **Servidor** tiene un selector *Servidor* para elegir cuál ver, y todas las alertas de host aplican.

### Agregar una aplicación con métricas propias

Cualquier servicio que exponga `/metrics` en formato Prometheus (Spring Boot, Node con `prom-client`, Go, etc.):

```yaml
  - job_name: mi-app
    metrics_path: /metrics
    static_configs:
      - targets: ["mi-app:8000"]      # si está en la red homelab-monitoring, o IP:puerto
```

Para que la app comparta la red, en su propio compose: `networks: { default: { name: homelab-monitoring, external: true } }`.
Sus logs llegan a Loki automáticamente (Alloy lee todos los contenedores del host).

### Equipos de la red (router, impresora, NAS) por ping

Descomentar el job `blackbox-icmp` de `prometheus.yml` y agregar `cap_add: [NET_RAW]` al servicio `blackbox`.

### Cambiar umbrales

Editar la regla en `prometheus/rules/*.yml` **y su test** en `tests/` (`make test-rules` falla si no coinciden),
y el umbral del panel correspondiente del dashboard para que muestre el mismo número.

### Notificaciones por Telegram

Ver [alertas.md → Receptores](alertas.md#receptores).

## Monitoreo de GPU NVIDIA (opcional)

Perfil `gpu`: [nvidia_gpu_exporter](https://github.com/utkuozdemir/nvidia_gpu_exporter) (imagen
`utkuozdemir/nvidia_gpu_exporter:2.2.0`), dashboard **GPU** y alerta `GPUTemperaturaAlta`. Se eligió este exporter
y no `dcgm-exporter` de NVIDIA porque DCGM no soporta las GeForce de consumo (como la GT 1030).

> **Sin probar con hardware real.** En el entorno de desarrollo no hay GPU: el job, el dashboard y la alerta se
> validaron con el backend `demo` del exporter, que publica datos sintéticos con los mismos nombres de métricas.
> En una GT 1030 algunas métricas pueden faltar (por ejemplo, la del ventilador en modelos pasivos, o el consumo
> en algunos modelos) y esos paneles quedarían vacíos.

### 1. Driver de NVIDIA

La GT 1030 es Pascal: la rama **580** es la última con soporte. Verificar primero que el sistema la ve:
`lspci | grep -i nvidia`.

**Rocky Linux 9** (repositorio oficial de NVIDIA):

```bash
sudo dnf -y install epel-release kernel-devel-$(uname -r) kernel-headers
sudo dnf config-manager --add-repo https://developer.download.nvidia.com/compute/cuda/repos/rhel9/x86_64/cuda-rhel9.repo
sudo dnf module list nvidia-driver          # ver qué ramas ofrece el repositorio
sudo dnf -y module install nvidia-driver:580-dkms
sudo reboot
nvidia-smi
```

Con Secure Boot activado hay que firmar el módulo (o desactivar Secure Boot en la BIOS).

**Ubuntu Server 24.04:** `sudo ubuntu-drivers list` y `sudo apt install nvidia-driver-580-server` (o el que
recomiende `ubuntu-drivers`). **Debian 13:** paquete `nvidia-driver` de `non-free`.

### 2. NVIDIA Container Toolkit

Permite que los contenedores usen la GPU (`deploy.resources.reservations.devices` en compose):

```bash
# Rocky / RHEL
curl -fsSL https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo \
  | sudo tee /etc/yum.repos.d/nvidia-container-toolkit.repo
sudo dnf -y install nvidia-container-toolkit
# Debian / Ubuntu: ver https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html

sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker
docker run --rm --gpus all ubuntu:24.04 nvidia-smi     # tiene que mostrar la GT 1030
```

### 3. Levantar el perfil

```bash
docker compose --profile gpu up -d        # junto con lo que ya esté corriendo
```

Prometheus descubre `gpu-exporter` por DNS en menos de 30 s (job `gpu`); sin el perfil, el job no tiene targets y
no genera alertas.

## Raspberry Pi, Proxmox y equipos con pocos recursos

### Raspberry Pi 4/5

- Raspberry Pi OS Lite (64 bits) o Ubuntu Server arm64. **Tiene que ser 64 bits**: Turnos API (Temurin 21) solo
  existe para `arm64`, no para `armv7`. El stack de monitoreo sí tiene imágenes `arm/v7`.
- Las escrituras constantes de Prometheus y Loki desgastan la microSD: arrancar desde un **SSD por USB 3**.
- Para que cAdvisor vea la memoria de los contenedores, agregar en `/boot/firmware/cmdline.txt`:
  `cgroup_enable=memory cgroup_memory=1` y reiniciar.
- Construir Turnos API en la Pi lleva varios minutos (Maven); conviene usar solo el stack de monitoreo o
  construir la imagen en otra máquina con `docker buildx build --platform linux/arm64`.

### Proxmox

- **VM (recomendado):** Rocky o Debian con Docker, como en un servidor físico. node-exporter mide la VM; para el
  host Proxmox, instalar node-exporter en el host (o [pve-exporter](https://github.com/prometheus-pve/prometheus-pve-exporter))
  y agregarlo como [otro servidor](#agregar-otro-servidor-node-exporter-remoto).
- **LXC:** activar `features: nesting=1,keyctl=1` en el contenedor. Funciona, pero node-exporter y cAdvisor ven
  los recursos del LXC con limitaciones (por ejemplo, el disco y el load average son los del host) y cAdvisor
  puede necesitar un LXC privilegiado. Para un portfolio "limpio", mejor una VM.
- **GPU en Proxmox:** requiere passthrough PCIe a la VM (IOMMU, `vfio`); dentro de la VM se sigue la guía de GPU de arriba.

### Ajustes para 1-2 GB de RAM

En `.env` y `docker-compose.yml`:

- `PROMETHEUS_RETENTION_TIME=7d`, `PROMETHEUS_RETENTION_SIZE=1GB`, `LOKI_RETENTION_PERIOD=72h`.
- No levantar los perfiles `app` ni `carga` (la JVM es lo más pesado).
- Subir los intervalos: `scrape_interval: 30s` en `global` (la mitad de muestras).
- Bajar los límites de memoria de Grafana (384M) y Prometheus (512M).
- Si sobra poco, sacar cAdvisor: se pierden las métricas por contenedor pero se ahorran ~50 MB y bastante CPU.
