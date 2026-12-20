# Descargadores en Mint

Panel web que junta en un solo sitio tres herramientas que antes funcionaban en Windows, y que
ahora viven en el Linux Mint (192.168.8.113). Se maneja desde el navegador de cualquier equipo o
móvil de casa:

**http://192.168.8.113:8080**

Las descargas y copias siguen en marcha en el Mint aunque cierres el navegador o apagues Windows.

## Qué hace cada pestaña

| Pestaña | Qué hace | Sustituye a |
|---|---|---|
| **YouTube** | Cola de enlaces (vídeos, listas y canales) que se bajan uno detrás de otro en MP4, con nombres que Plex entiende como series, miniatura, descripción y subtítulos en español. Si hay más de 5 vídeos, deja elegir cuáles. | `Descargar YouTube` |
| **Spotify** | Busca un artista, marca los álbumes que ya están en la biblioteca y baja los que faltan en MP3 con spotDL (sin Spotify Premium). | `Descargar musica Spotify` |
| **Real-Debrid** | Lista tus torrents de Real-Debrid y baja los archivos al disco que elijas (Películas, Series u otra), con nombres para Plex, identificación de la película (TMDB/IMDb), carátula y metadatos. Varias descargas a la vez, pausar, reanudar y enlaces sueltos. La cola sigue tras un reinicio. | `RealDebridDownloader` |
| **Copia espejo** | Varias copias espejo (Música, Series, Películas…), cada una con su origen y destino. Botón para simular, copia a mano o automática cada día, y frenos de seguridad para no vaciar un destino por error. | `Copia espejo de Musica` (robocopy /MIR) |
| **Historial** | Todo lo descargado y copiado, con fecha y resultado, filtrable por tipo. | — |
| **Ajustes** | Muestra si las unidades están conectadas y actualiza yt-dlp y spotDL: con un botón o sola cada semana (de madrugada, sin interrumpir descargas). | `actualizar_yt-dlp.bat` |

## Cómo está montado en el Mint

- Programa: `/opt/panel-descargas` (servicio `panel-descargas`, arranca solo al encender).
- Ajustes guardados: `/opt/panel-descargas/ajustes.json`.
- Claves opcionales de Spotify: `/opt/panel-descargas/spotify.env`.
- Colas e historial: `cola_youtube.json`, `cola_realdebrid.json` e `historial.json` en la misma carpeta.
- El token de Real-Debrid y la clave de TMDB se guardan en `ajustes.json` (solo legible por el usuario `mint`).

| Carpeta en el Mint | Qué es |
|---|---|
| `/mnt/nas/musica` | Enlace al disco USB MUSIC (`/media/mint/MUSIC/MUSICA`), la carpeta que se comparte como `\\192.168.8.113\musica` |
| `/mnt/nas/router` | `\\192.168.8.1\disk1_part1` (disco del router GL-AX1800), con usuario y contraseña en `/etc/panel-descargas/router.cred` |
| `/media/mint/Amarillo/Series` | Origen de la copia espejo de Series |
| `/media/mint/Negro/Pelis` | Origen de la copia espejo de Películas |

Carpetas por defecto: YouTube → `/mnt/nas/router/Videos/Youtube`; Spotify → `/mnt/nas/musica`;
copia de Música → `/mnt/nas/router/MUSICA`.

## Archivos del proyecto

| Archivo | Para qué |
|---|---|
| `app.py` | Servidor web (Flask) y API del panel |
| `tv_api.py` | API de la app «Música y Radio» del Apple TV (puerto 8090); manda sus descargas a las colas del panel |
| `actualizar-desde-github.sh` | Instala sola la última versión de la carpeta `mint/` de GitHub si pasa los tests |
| `tests/` | Tests (pytest) de la API de la tele y de las colas |
| `youtube.py` | Lógica de descarga de YouTube (yt-dlp) |
| `spotify.py`, `spotify_api.py`, `spotify_web.py`, `spotdl_runner.py` | Búsqueda de discografías y descarga con spotDL |
| `espejo.py` | Copias espejo con rsync |
| `realdebrid.py` | Real-Debrid: torrents, nombres Plex, identificación de películas y cola de descargas |
| `historial.py` | Historial de descargas y copias (`historial.json`) |
| `trabajos.py` | Tareas en segundo plano, registro y preguntas a la página |
| `carpetas.py` | Comprueba que las unidades estén montadas y se pueda escribir |
| `ajustes.py` | Lee y guarda `ajustes.json` |
| `static/` | La página web (HTML, CSS y JavaScript) |
| `instalar.sh` | Instalador para Linux Mint (`sudo bash instalar.sh`) |
| `actualizar.sh` | Actualiza yt-dlp y spotDL y reinicia el panel |
| `LEEME.md` | Instrucciones de instalación y uso |

## Actualizar el programa en el Mint

Se actualiza solo desde GitHub (carpeta `mint/` del repositorio `edumu10/musica-radio-appletv`)
cada vez que se abre la app en la tele. A mano: copia la carpeta al Mint y vuelve a ejecutar
`sudo bash instalar.sh`: actualiza el programa y conserva los ajustes. Para reiniciar el panel: `sudo systemctl restart panel-descargas`.

Descarga solo contenido que tengas derecho a guardar.
