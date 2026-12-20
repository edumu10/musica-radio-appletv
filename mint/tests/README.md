# Tests del Descargador (:8090)

Tests mínimos pytest de los endpoints clave. No usan red real ni las
credenciales guardadas: el disco WebDAV, radio-browser, atvloadly y SMB van
con mocks, y `conftest.py` apunta `YTDL_DATA`/`REMUX_CACHE_DIR` a temporales.
El test de remux crea un MKV sintético con ffmpeg (se salta si no hay ffmpeg).

## Ejecutar en el LXC dockge (104)

```sh
cd /opt/stacks/ytdl
docker compose run --rm --no-deps \
  -v "$PWD/tests:/tests:ro" -v "$PWD/app.py:/app.py:ro" \
  ytdl python -m pytest /tests -q -p no:cacheprovider
```

Esto monta el `app.py` y los tests actuales del stack sobre la imagen (que ya
trae flask, yt-dlp, ffmpeg y pytest) sin tocar el servicio en marcha.

## Contrato nuevo (para la app tvOS)

### `GET /api/health`
200 siempre que el servicio responda (también si un componente falla).
```json
{
  "ok": false, "status": "degraded",
  "checked_at": "2026-12-19T17:30:00Z", "duration_ms": 3100,
  "signing_expires_at": "2026-12-26T17:01:48Z",
  "components": {
    "service":     {"ok": true, "uptime_seconds": 3600, "jobs": 0,
                    "remux_cache_files": 1, "remux_cache_bytes": 123,
                    "remux_cache_max_bytes": 3221225472,
                    "service_disk_free_bytes": 123456},
    "router_disk": {"ok": true, "configured": true, "base": "http://…/Videos/Youtube/",
                    "latency_ms": 12, "error": null,
                    "free_bytes": null, "used_bytes": null},
    "media_pc":    {"ok": false, "host": "192.168.8.113", "port": 445,
                    "latency_ms": 3000, "smb_checked": false,
                    "error": "Puerto SMB 445 no alcanzable: …"},
    "atvloadly":   {"ok": true, "latency_ms": 5, "error": null,
                    "signing_expires_at": "2026-12-26T17:01:48Z",
                    "days_remaining": 6.9}
  }
}
```
`ok` = todos los componentes ok; si no, `status:"degraded"`. `free_bytes`
solo si el router informa de cuota WebDAV (si no, `null`). `media_pc` prueba
TCP 445 y, si hay credenciales SMB guardadas, un `ls` SMB a `Pelis`.
De atvloadly solo se expone la caducidad de «Música y Radio» (nunca el resto
de campos de `/api/apps`).

### Remux MKV → MP4 en `GET /api/videos/stream?path=<ruta>`
Si `path` termina en `.mkv`, el servicio lo convierte con `ffmpeg -c copy`
(sin recodificar) a MP4 en caché (`/data/remux-cache`, clave ruta+tamaño+
mtime, LRU 3 GB / 7 días; `REMUX_CACHE_MAX_GB` lo ajusta) y sirve el MP4.

- Listo: `200`/`206 video/mp4` con `Range` (cabecera `X-Remux: mkv-to-mp4-copy`).
- Primera vez: espera síncrona hasta `?wait=SEG` (def. 20, máx. 120). Si no
  termina: `202 {"status":"preparing","path":…,"retry_after":5}` con
  `Retry-After: 5`. AVPlayer no entiende el 202: la app debe sondear antes
  con `?prepare=1` (misma ruta) cada `retry_after` s hasta `ready`.
- `?prepare=1`: no streamea. `200 {"status":"ready","remux":true,"size":…}`
  / `202` preparando / `422` error. En no-MKV: `200 {"status":"ready","remux":false}`.
- Códecs incompatibles con MP4: `422 {"status":"error","code":"remux_failed",
  "error":"…"}` (error cacheado 10 min; `?retry=1` reintenta). No se
  recodifica por defecto.
- MKV ilegible en el disco: `502 {"code":"remux_source_error",…}`.

### `GET /api/videos/thumbnail?path=<ruta relativa del vídeo>`
Miniatura junto al vídeo en el disco (mismo nombre base en
`<canal>/Season 01/`: `.jpg`/`.jpeg`/`.png`/`.webp` y variantes
`-thumb`/`_thumb`/`-thumbnail`/`_thumbnail`). La app no necesita
credenciales del disco.

- Con miniatura: `200` imagen (`image/jpeg`|`png`|`webp`, por contenido
  real: un webp guardado como `.jpg` se sirve como `image/webp`),
  `Cache-Control: private, max-age=86400`, `ETag` (`304` si
  `If-None-Match` coincide) y `X-Thumbnail-Path` (ruta encontrada, URL-encoded).
- Sin miniatura: `404 {"error":"Sin miniatura junto al vídeo.","path":…}`.
- Ruta fuera de la carpeta de vídeos o traversal: `400` (validación
  `safe_rel_path`, igual que stream/subtitle).
- Sin credenciales configuradas: `400 {"configured":false,"error":…}`,
  como el resto de endpoints de vídeos. Disco ilegible: `502` JSON.
