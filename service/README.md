> **Parado desde la 0.8.0 (20-12-2026).** La app ya no usa este Docker: el
> descargador vive en el panel del Linux Mint (carpeta `mint/`, puerto 8090).
> Se conserva para poder volver atrás (en dockge: arrancar el stack `ytdl` y
> poner `http://192.168.8.165:8090` en Ajustes de la app no basta, porque la
> app la trata como antigua: habría que quitarla de `retiredServiceBases` en
> `PureLogic.swift`).
>
> **Pendiente al dejarlo parado:** en dockge sigue el cron de actualización de este Docker
> (`/etc/cron.d/ytdl-autoupdate`, ver «Actualización automática» abajo). Si se activara con un
> cambio en `service/`, haría `docker compose up -d --build` y **volvería a arrancar ytdl**.
> Quitarlo: `rm /etc/cron.d/ytdl-autoupdate` (no borra nada más). Los tests de `service/` se
> siguen pasando en GitHub Actions para que la vuelta atrás funcione.

# Descargador (:8090) — código del servicio

Copia sincronizada del servicio que corre en el LXC dockge (104),
`/opt/stacks/ytdl` (192.168.8.165:8090, solo LAN, sin exposición a internet
y **sin autenticación**: excluida expresamente por Eduardo). Las
credenciales viven solo en el volumen `/data` del LXC; aquí no hay ninguna.

- `app.py` — servicio Flask completo (un solo archivo).
- `Dockerfile` / `compose.yaml` — imagen y stack tal cual corren.
- `tests/` — pytest con mocks (sin red real ni credenciales).
- `requirements.txt` — lo justo para correr los tests en GitHub Actions.

## Tests

En CI: `pip install -r service/requirements.txt && pytest service/tests -q`
(el test de remux se salta si no hay ffmpeg).

En el LXC, contra la imagen real sin tocar el servicio en marcha:

```sh
cd /opt/stacks/ytdl
docker compose run --rm --no-deps \
  -v "$PWD/tests:/tests:ro" -v "$PWD/app.py:/app.py:ro" \
  ytdl python -m pytest /tests -q -p no:cacheprovider
```

## Registro de errores de la app (client-log)

La app tvOS puede mandar sus errores para verlos en la página del servicio
(sección «Errores de la app», últimos 20).

`POST /api/client-log` — un error, o lote `{"entries": [...]}` (máx. 50,
útil para vaciar una cola sin conexión):

```json
{"ts": "2026-12-19T19:00:00Z", "tab": "YouTube", "level": "error",
 "message": "No carga el vídeo", "app_version": "1.2.3"}
```

- `message` obligatorio (se trunca a 1000); `level`:
  `debug|info|warn|error|fatal` (def. `error`); `tab` se trunca a 60;
  `ts`/`app_version` opcionales. Alias aceptados: `mensaje`, `nivel`,
  `pestaña`, `timestamp`…
- **Solo se guardan esos campos**: cualquier otro (`password`, `token`,
  cabeceras…) se descarta, y el texto se limpia de patrones sensibles
  (`password=…`, `Bearer …`, credenciales en URL…). Cuerpo máx. 64 KB.
- Respuesta `201 {"ok": true, "stored": n, "count": total}`; `400` si no
  valida.
- Rotación: últimos 500 (`CLIENT_LOG_MAX`) en `/data/client-log.jsonl`
  (volumen persistente, 0600).

`GET /api/client-log?limit=100` → `{"entries": [...], "count": n, "max": 500}`
con las entradas más recientes primero; cada una lleva `ts` (del cliente,
puede ser `null`), `received_at` (del servicio), `tab`, `level`, `message`
y `app_version` si venía.

## Actualización automática de yt-dlp

Antes el contenedor hacía `pip install -U yt-dlp` a ciegas en cada arranque;
ya no. Ahora el propio servicio, en un hilo interno:

1. Comprueba PyPI a los 120 s de arrancar y luego cada 24 h
   (`YTDL_UPDATE_INITIAL_DELAY_S`, `YTDL_UPDATE_INTERVAL_HOURS`).
2. Si hay versión nueva: guarda primero la rueda (wheel) de la versión
   actual en `/data/ytdlp-backup/` como copia para la vuelta atrás.
3. Instala la nueva fijada (`yt-dlp==X`) y pasa la prueba básica en
   subproceso: `yt-dlp --version` + extracción `--simulate --print id` de
   un vídeo conocido (sin descargar; `YTDL_SMOKE_VIDEO_ID` lo cambia).
4. Si la instalación o la prueba fallan, reinstala la copia anterior
   (o `yt-dlp==versión-anterior` si no hubo rueda) y lo deja anotado.
5. Si va bien, reinicia el proceso **solo cuando no hay trabajos en
   marcha** (la librería `yt_dlp` ya importada no se recarga en caliente);
   el contenedor (`restart: unless-stopped`) lo levanta con la versión
   nueva. Si hay trabajos, queda `pending_restart` y reinicia al quedar
   libre.

Estado en `/data/ytdlp-update.json`. Endpoints:

- `GET /api/ytdlp/status` → `{yt_dlp: {installed, loaded, latest,
  update_available, autoupdate, interval_hours, last_check, last_update,
  previous_version, pending_restart, status, message}, spotdl: {...}}`.
  `status`: `up_to_date | update_available | updated | rolled_back |
  update_failed | check_failed | sin comprobar`.
- `POST /api/ytdlp/check` `{}` fuerza la comprobación (y la actualización
  si procede); `{"dry_run": true}` solo comprueba y avisa, sin instalar.
  La página del servicio tiene el botón «Comprobar actualización ahora» y
  la sección «Estado yt-dlp / spotDL».

`YTDL_AUTOUPDATE=0` desactiva el hilo (ni comprobación periódica ni
instalación); la comprobación manual sigue disponible y solo avisa.

**spotDL no se actualiza solo** (solo se comprueba y se avisa en la página
y en `/api/ytdlp/status`): arrastra dependencias pesadas y un salto podría
romper las descargas de Spotify; se actualiza al reconstruir la imagen.

Si una descarga falla con patrones típicos de yt-dlp viejo («Unable to
extract…», «nsig extraction failed», «Sign in to confirm you're not a
bot»…), el trabajo en `/api/jobs` lleva `ytdlp_hint` con el aviso y la
página lo muestra bajo el error. `/api/health` incluye además
`components.service.ytdlp_version` y `spotdl_version`.

## Despliegue

Copiar `app.py` (y `tests/`, `Dockerfile` si cambian) a `/opt/stacks/ytdl`
en el LXC, correr los tests montados (arriba) y después
`docker compose build ytdl && docker compose up -d ytdl`. El volumen
`./data:/data` conserva configuración, registro de errores y estado de
actualización. Tras recrear el contenedor, yt-dlp vuelve a la versión de
la imagen y el hilo lo re-actualiza en la primera comprobación si hace
falta.

## Disco lleno: protección (desde 19-12-2026)

El servicio tiene un conserje que se ejecuta al arrancar y cada 10 minutos:

- Caché de YouTube (`/tmp/ytcache`) ≤ `PLAY_CACHE_MAX_BYTES` (compose: 2 GB).
- Caché de MKV→MP4 (`/data/remux-cache`) ≤ `REMUX_CACHE_MAX_GB` (compose: 2 GB).
- Temporales de trabajos sin tocar en 12 h: se borran.
- Si quedan menos de `MIN_FREE_GB` (2 GB) libres, vacía las cachés y no
  prepara vídeos nuevos. Descargas de Real-Debrid y conversiones comprueban
  antes que caben dejando ese margen.
- Registros del contenedor: máx. 30 MB (`logging` en compose).

En el equipo dockge (una vez, fuera del servicio):

    mkdir -p /etc/systemd/journald.conf.d
    printf '[Journal]\nSystemMaxUse=100M\n' > /etc/systemd/journald.conf.d/limite.conf
    systemctl restart systemd-journald
    printf '0 4 * * 0 root docker image prune -f && docker builder prune -f && apt-get clean\n' > /etc/cron.d/limpieza-docker

## Actualización automática (desde 0.7.0)

`autoupdate.sh` corre en dockge cada vez que se abre la app en la tele, o con el botón «Buscar actualización ahora» (cron `/etc/cron.d/ytdl-autoupdate`, que mira cada minuto la marca `data/update-now`).
Si hay un commit nuevo en `main` que toque `service/`: espera a que no haya
descargas, construye la imagen aparte, pasa `pytest` dentro de ella y solo si
todo pasa copia los archivos (con `.bak`) y reinicia `ytdl`. Nunca toca `data/`.
Activar (una vez): `curl -fsSL https://raw.githubusercontent.com/edumu10/musica-radio-appletv/main/service/instalar-autoupdate.sh | sh`
Registro: `/var/log/ytdl-autoupdate.log`. Desactivar: `rm /etc/cron.d/ytdl-autoupdate`.
