# Contexto del Repositorio: ugreen-homelab

Este repositorio contiene los stacks de Docker Compose, configuraciones y scripts de mi homelab personal.

## 1. Hardware y Límites de Recursos (Crítico)
* **Servidor principal:** NAS UGREEN DXP2800 (`DXP2800-PRM`).
* **CPU / GPU:** Intel N100 con iGPU integrada (soporta aceleración por hardware QuickSync / OpenVINO mediante `/dev/dri`).
* **Memoria RAM:** 8 GB totales (~7.5 GiB útiles).
* **Regla anti-OOM:** El sistema ejecuta más de 20 contenedores simultáneos. **Todo servicio nuevo o modificado debe incluir límites de memoria explícitos** (`mem_limit` o `deploy.resources.limits.memory`) para evitar reinicios por `exit code 137`.
* **Ajuste de runtimes:** Cuando un contenedor use Java o Node.js, limitar explícitamente el heap (`JAVA_TOOL_OPTIONS`, `--max-old-space-size`) por debajo del `mem_limit` del contenedor.

## 2. Almacenamiento y Rutas
* **`volume1/` (2x 4TB HDD en RAID1):** Almacenamiento masivo, copias de seguridad, multimedia y librerías externas (ej. fotos, contenido de Jellyfin). Montar siempre con `:ro` cuando el contenedor solo necesite lectura.
* **`volume2/docker/` (SSD M.2 512GB):** Ruta raíz para todos los stacks de Docker Compose, archivos de configuración, cachés y bases de datos (PostgreSQL, Valkey, etc.).

## 3. Convenciones de Docker Compose
* **Permisos y zona horaria:** Usar siempre `PUID=1000`, `PGID=100` y `TZ=Europe/Madrid`.
* **Red principal:** Conectar los servicios que necesiten comunicarse entre sí a la red externa `bearslions_network`.
* **Política de reinicio:** Usar `restart: unless-stopped` por defecto.
* **Salud y mantenimiento:** Incluir `healthcheck` en bases de datos y servicios críticos. Evitar etiquetas `:latest` en bases de datos o aplicaciones sensibles a cambios de esquema (fijar versión mayor/menor).
* **Aceleración por hardware:** Para servicios de vídeo o ML (Jellyfin, Immich), mapear `/dev/dri:/dev/dri`.

## 4. Red, Ingress y Seguridad
* **DNS local:** AdGuard Home en el NAS.
* **Acceso remoto e Ingress:** VPS en Ubuntu gestionado con **Pangolin / Newt / Traefik** (no exponer puertos innecesarios directamente en el router local).
* **VPN:** Contenedores que requieran salida anonimizada se enrutan a través de **Gluetun** (WireGuard con Surfshark).
* **Secretos:** Nunca incluir contraseñas, tokens o claves API en los archivos `docker-compose.yml`. Referenciarlos siempre desde un archivo `.env` local (ignorado en Git) y mantener un `.env.example` actualizado si se añaden variables nuevas.

## 5. Servicios Principales en Producción
* **Gestión y monitorización:** Dockhand, Beszel, Uptime Kuma, Dozzle, Homepage.
* **Datos y automatización:** PostgreSQL, dbt Core, Metabase, n8n.
* **Multimedia y personal:** Immich, Jellyfin, Vaultwarden, Obsidian Sync DB.

## 6. Reglas para el Asistente (Gemini)
1. Responde siempre en **español**.
2. Antes de proponer un nuevo contenedor, estima su consumo de RAM y sugiere un `mem_limit` conservador acorde al límite de 8 GB del NAS.
3. No elimines volúmenes, redes ni variables existentes al refactorizar un `docker-compose.yml` sin advertirlo explícitamente.
4. Prioriza configuraciones limpias, sin variables obsoletas ni opciones redundantes.