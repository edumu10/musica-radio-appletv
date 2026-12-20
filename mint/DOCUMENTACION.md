# Panel de descargas · Documentación

Panel instalado por primera vez el 13/12/2026 en el Linux Mint **192.168.8.113**; desde el
20/12/2026 se actualiza solo desde GitHub. Documentación al día con la app **v1.0.8**.
Se abre desde cualquier equipo o móvil de casa en **http://192.168.8.113:8080**.

Todo se ejecuta en el Mint: lo que esté en marcha sigue aunque cierres el navegador o apagues
el PC de Windows. Las colas se guardan en disco, así que también siguen tras un reinicio del panel.

Desde el 20/12/2026 el panel también atiende a la app **«Música y Radio» del Apple TV** en
**http://192.168.8.113:8090** (antes lo hacía el Docker «ytdl» de Proxmox, hoy parado sin
borrar, ver [sección 1b](#1b-app-del-apple-tv-puerto-8090)). La app va por la **v1.0.8**.

**Si se rompe este ordenador, Proxmox o hay que reinstalar la app en el Apple TV,
la guía completa es [../RESCATE.md](../RESCATE.md)** (también viaja una copia con la
copia diaria del panel en el disco del router).

---

## 1. Guía de uso

### YouTube
1. Pega uno o varios enlaces (vídeos, listas o canales), **uno por línea**.
2. Elige carpeta, calidad máxima, si bajar la lista entera y si quieres subtítulos.
3. Pulsa **Añadir a la cola**. Los enlaces se bajan **uno detrás de otro**.
4. Si una lista o canal tiene más de 5 vídeos, sale una ventana para elegir cuáles.

- Nombres para Plex:
  - Vídeo suelto o canal: `Canal/Season 2024/Canal - 2024-05-03 - Título.mp4`
  - Lista: `Lista/Season 01/Lista - S01E001 - Título.mp4`
- Subtítulos: uno por vídeo, en español si existe; si no, en el idioma original. Quedan como
  `.es.srt` al lado del MP4 y dentro del MP4.
- **Cancelar el actual** corta la descarga en curso; **Quitar** saca de la cola un enlace pendiente;
  **Quitar los terminados** limpia la lista.
- Carpeta por defecto: `/mnt/nas/router/Videos/Youtube`.
- Cada vídeo se baja primero al disco del Mint y después se **copia al destino por trozos,
  guardando cada 64 MB y comprobándolo byte a byte**. Si la conexión con el router se corta,
  sigue desde lo último guardado. Si aun así no se puede, el vídeo se queda en el Mint y se
  vuelve a intentar en la siguiente descarga, o con el botón
  **Copiar al destino lo que quedó en el Mint**.

### Spotify
1. Escribe el artista y pulsa **Buscar**. Si hay varios con ese nombre, elige uno.
2. Sale la discografía. Los álbumes que ya están en la carpeta del artista salen como
   «✔ ya está» (o «≈ parecido») y vienen desmarcados.
3. Marca los que quieras (o **Solo los que faltan**) y pulsa **Descargar**.

- Se guarda en `<carpeta>/<Artista>/<Álbum>/<nº> - <título>.mp3`. Carpeta por defecto: `/mnt/nas/musica`.
- Sin Spotify Premium se lee la web pública. Con claves de la Web API (en `spotify.env`) se usa la API oficial.

### Real-Debrid
1. **Cuenta**: pega el API token (real-debrid.com/apitoken) y pulsa **Guardar y conectar**.
   No vuelve a mostrarse; para cambiarlo, escribe otro.
2. **Dónde guardar**: elige Películas, Series u Otra y su carpeta.
   - **Renombrar para Plex**: películas en `Título (Año) {imdb-tt…}/Título (Año).mkv`,
     series en `Serie (Año)/Season 01/Serie (Año) - S01E02.mkv`.
   - **Identificar la película**: busca la película en TMDB (si hay clave) o IMDb y añade
     carátula, fondo y datos (título, año, director, reparto, sinopsis) dentro del MKV o MP4.
   - **Subcarpeta con el nombre del torrent** y **Descargas a la vez** (1 a 6).
3. **Mis torrents**: pulsa **⟳ Actualizar**. Marca los torrents listos y pulsa
   **Descargar marcados**, o pulsa **Archivos…** para elegir archivos concretos y poner a mano
   el título para Plex (p. ej. «Dune (2021)»).
4. **Enlaces sueltos**: pega enlaces de Real-Debrid y pulsa **Añadir**.
5. Si no está claro qué película es, sale una tarjeta amarilla **«¿Qué película es?»**:
   corrige título o año y pulsa **Buscar**, elige la buena y pulsa **Usar esta película**
   (o **Descargar sin identificar** / **No descargar**).
6. **Descargas**: marca filas para **Pausar**, **Reanudar / reintentar** o **Quitar**.
   Las descargas pausadas o interrumpidas continúan desde donde se quedaron (archivo `.part`).

- Carpetas por defecto: Películas `/media/mint/Negro/Pelis`, Series `/media/mint/Amarillo/Series`,
  Otra `/home/mint/Descargas`.

### Copia espejo
Cada copia deja el **destino igual que el origen** (como `robocopy /MIR`):
**lo que se borra del origen se borra también del destino.**

1. Cada copia tiene nombre, **origen** y **destino**. Escribe las rutas; el cuadro sugiere
   las carpetas que existen en el Mint.
2. **Simular** enseña qué se copiaría, actualizaría y borraría, sin tocar nada.
3. **Copiar ahora** hace la copia (pide confirmación).
4. **+ Añadir otra copia** / **Quitar** (quitar no borra archivos). Pulsa **Guardar cambios**.
5. **Copia automática**: pon una hora y marca en cada copia
   «Incluir en la copia automática». A esa hora se hacen una detrás de otra.

Copias configuradas:

| Copia | Origen | Destino |
|---|---|---|
| Música | `/mnt/nas/musica` (USB MUSIC) | `/mnt/nas/router/MUSICA` |
| Series | `/media/mint/Amarillo/Series` | el que elijas |
| Películas | `/media/mint/Negro/Pelis` | el que elijas |

Frenos de seguridad (la copia no se hace si…):
- el origen o el destino es una unidad que no está conectada o montada;
- el origen está vacío (si no, vaciaría el destino);
- el destino está vacío, o una carpeta está dentro de la otra;
- iba a borrar más de **1000** archivos del destino (el límite se cambia en la misma pestaña).

No se copian `Thumbs.db`, `.DS_Store`, `._.DS_Store`, `desktop.ini` ni `.Trash-*` (editable).

### Lo que se pide desde la tele
Las descargas que mandas desde la app del Apple TV entran en estas mismas colas y salen en el
Historial con 📺 delante:
- **YouTube**: en la cola de YouTube, sin ventana para elegir vídeos (de una lista se bajan
  todos, hasta 100). «Solo audio» se guarda en MP3 en `/mnt/nas/router/Musica/YouTube`.
- **Real-Debrid**: en la cola de Real-Debrid, con el destino (Películas/Series/Otra) que elijas
  en la tele. Si no está clara la película, la tele te deja elegir.
- **Spotify**: en la carpeta de música de la pestaña Spotify (`<Artista>/<Álbum>`).
- **Podcasts**: en `/mnt/nas/router/Musica/Podcasts/<podcast>/`.

### Historial
Todo lo descargado y copiado con fecha, tipo y resultado (✔ ok, ✖ error, ⏹ cancelado).
Se puede filtrar por tipo y buscar. Guarda las últimas 1000 entradas.
**Borrar historial** no borra ningún archivo.

### Ajustes
- **Unidades del NAS**: si cada carpeta está accesible (✔) o el motivo si no (✖).
- **Programas**: Python, yt-dlp, ffmpeg, Deno, rsync y mkvpropedit.
- **Actualizar yt-dlp y spotDL**: a mano con **Actualizar ahora**, o sola **una vez por semana**
  entre las 4 y las 6 de la madrugada si no hay nada en marcha. Tras actualizar, el panel se
  reinicia solo cuando no quedan descargas pendientes.

---

## 1b. App del Apple TV (puerto 8090)

La app «Música y Radio» habla con **http://192.168.8.113:8090** (`tv_api.py`, dentro del mismo
programa que el panel). Además de las descargas le da la lista de vídeos del disco del router,
la reproducción de esos vídeos (con conversión de MKV a MP4 sin recodificar), YouTube en
streaming, la guía de TDT, el buscador de radio, los episodios de podcasts, las letras, la copia
de ajustes de la app y el registro de errores de la app.

- En el navegador, `http://192.168.8.113:8090` enseña los trabajos de la tele, los errores de la
  app y el estado de la actualización. Todo lo demás (token de Real-Debrid, carpetas) se cambia
  aquí en el panel (puerto 8080).
- Carpetas de la app (sección `"tv"` de `ajustes.json`):

  | Clave | Por defecto | Para qué |
  |---|---|---|
  | `videos` | `/mnt/nas/router/Videos/Youtube` | Vídeos que ve la tele y los que baja de YouTube |
  | `musica_youtube` | `/mnt/nas/router/Musica/YouTube` | YouTube «solo audio» (MP3) |
  | `podcasts` | `/mnt/nas/router/Musica/Podcasts` | Episodios de podcasts |

- La app solo puede leer y escribir dentro de esas tres carpetas, y **solo puede borrar dentro de
  la de vídeos** (Ajustes → Limpiar vistos / duplicados, siempre con lista y confirmación).
- Sin contraseñas: el disco del router ya está montado en el Mint y los discos Pelis/Series son
  del propio Mint.
- **Actualización sola desde GitHub**: cada vez que se abre la app en la tele (o con «Buscar
  actualización ahora»), el panel mira la carpeta `mint/` del repositorio
  `edumu10/musica-radio-appletv`. Si hay versión nueva la baja aparte, le pasa los tests y solo
  si pasan la copia a `/opt/panel-descargas` (la anterior queda en `.anterior/`). El panel se
  reinicia solo cuando no hay descargas. No toca `ajustes.json`, colas, historial ni `datos-tv/`.
  Registro: `/opt/panel-descargas/datos-tv/autoupdate.log`.
- Datos propios de la app: `/opt/panel-descargas/datos-tv/` (canales seguidos, copia de ajustes
  de la app, errores de la app, caché de vídeos convertidos).

### Caché HLS, precarga y actualización al reiniciar (desde 0.8.7)

- Caché HLS (`/tmp/ytcache/*.hls`): limpieza automática por edad
  (`HLS_CACHE_MAX_AGE_HOURS`, 24 h) y tamaño (`HLS_CACHE_MAX_GB`, 2 GB),
  protegiendo lo que se reproduce o se precargó hace poco. Estado en
  `GET /api/health` → `components.hls_cache` y en Ajustes de la app.
- `POST /api/play/preload` `{id, token}`: prepara solo los primeros
  segmentos (`PRELOAD_SEGMENTS`, 6 ≈ 24 s) y pausa ffmpeg; un token
  nuevo cancela la precarga anterior y `POST /api/play/prepare` sobre
  ese vídeo la promueve y reanuda la generación.
- Actualización al reiniciar: `GET /api/health` →
  `components.restart_updates` muestra si el vigilante del Apple TV
  está activo y su última acción. Al arrancar el panel se busca
  actualización del propio panel una vez.

---

## 2. Cómo está instalado en el Mint

| Qué | Dónde |
|---|---|
| Programa | `/opt/panel-descargas` (dueño: usuario `mint`) |
| Servicio | `panel-descargas` (systemd, arranca al encender el Mint, se reinicia solo si se cae). Puertos 8080 (panel) y 8090 (app del Apple TV) |
| Datos de la app de la tele | `/opt/panel-descargas/datos-tv/` |
| Python | entorno propio en `/opt/panel-descargas/venv` (Python 3.12) |
| Deno | `/opt/panel-descargas/bin/deno` (lo necesita YouTube) |
| Ajustes | `/opt/panel-descargas/ajustes.json` (solo legible por `mint`; guarda el token de Real-Debrid y la clave de TMDB) |
| Colas | `cola_youtube.json`, `cola_realdebrid.json` |
| Historial | `historial.json` |
| Claves de Spotify (opcional) | `/opt/panel-descargas/spotify.env` |
| Programas del sistema | `ffmpeg`, `rsync`, `cifs-utils`, `mkvtoolnix` (apt) |

### Unidades y carpetas

| En el Mint | Qué es |
|---|---|
| `/mnt/nas/musica` | Enlace a `/media/mint/MUSIC/MUSICA` (disco USB MUSIC). Es la carpeta que se comparte como `\\192.168.8.113\musica` |
| `/mnt/nas/router` | `\\192.168.8.1\disk1_part1` (disco del router GL-AX1800), montado con usuario y contraseña (`/etc/panel-descargas/router.cred`, solo root) |
| `/media/mint/Amarillo` | Disco USB Amarillo (Series) |
| `/media/mint/Negro` | Disco USB Negro (Pelis) |

El router se monta solo al acceder (`/etc/fstab`, línea marcada con `# panel-descargas`).
Si el router está apagado, el Mint arranca igual.

---

## 3. Mantenimiento

```bash
sudo systemctl restart panel-descargas          # reiniciar el panel
sudo systemctl status panel-descargas           # ver si está en marcha
journalctl -u panel-descargas -f                # ver lo que va haciendo
sudo bash /opt/panel-descargas/actualizar.sh    # actualizar yt-dlp y spotDL a mano
sudo mount -a                                   # volver a montar el disco del router
```

### Instalar una versión nueva del panel
Se instala sola desde GitHub (ver [1b](#1b-app-del-apple-tv-puerto-8090)): la última versión
está en la carpeta `mint/` del repositorio. A mano, si hiciera falta:
`bash /opt/panel-descargas/actualizar-desde-github.sh; tail /opt/panel-descargas/datos-tv/autoupdate.log`
(con `sudo systemctl restart panel-descargas` después si dice «Instalada»).

Si cambia `instalar.sh` (paquetes o servicio nuevos), el registro lo avisa: hay que ejecutar
`sudo bash /opt/panel-descargas/instalar.sh` una vez.

Manera antigua, desde Windows (la carpeta `Descargadores en Mint`). **Ya no hace falta** con la
actualización automática; se deja solo por si GitHub no estuviera disponible:

1. Desde Windows, copia `panel-descargas.zip` al disco del router (`disk1_part1`).
2. En el terminal del Mint:
   ```bash
   cd /tmp && rm -rf pd && mkdir pd && cd pd && unzip -q /mnt/nas/router/panel-descargas.zip
   chmod -R u+w /opt/panel-descargas/*.py panel-descargas
   cp -r panel-descargas/*.py panel-descargas/*.md panel-descargas/*.sh panel-descargas/static /opt/panel-descargas/
   sudo systemctl restart panel-descargas && rm -f /mnt/nas/router/panel-descargas.zip
   ```
   Ajustes, colas e historial no se tocan. (O bien: `sudo bash instalar.sh` desde la carpeta
   descomprimida, que además revisa paquetes y servicio.)

### Problemas conocidos y soluciones

| Problema | Solución |
|---|---|
| Una carpeta sale con ✖ «no está montada» | Comprueba que el disco o el router están encendidos y ejecuta `sudo mount -a` |
| El router rechaza la conexión (error -13) | Usuario o contraseña del router incorrectos: edita `/etc/panel-descargas/router.cred` y ejecuta `sudo mount -a` |
| YouTube falla de repente | **Ajustes → Actualizar ahora** |
| YouTube: «Sign in to confirm you're not a bot» | El panel ya sale a YouTube por IPv4 (con IPv6 YouTube lo pide mucho más). Para ver qué pasa: `http://192.168.8.113:8090/api/youtube/diagnostico`. Si aun así falla, exporta las cookies de YouTube del navegador (extensión «Get cookies.txt LOCALLY», con la sesión iniciada) a `/opt/panel-descargas/cookies-youtube.txt` y reinicia el panel |
| `cp: … Permiso denegado` al actualizar | El archivo está marcado como solo lectura: `chmod u+w /opt/panel-descargas/*.py` y vuelve a copiar |
| Real-Debrid: «Token incorrecto o caducado» | Pega un token nuevo en **Real-Debrid → Cuenta** |
| YouTube: «Software caused connection abort» o `Error -32` | El disco del router cortó la conexión al copiar. El panel reintenta y comprueba la copia; si queda algo pendiente, pulsa **Copiar al destino lo que quedó en el Mint** (pestaña YouTube) |
| RealVNC no deja transferir archivos | Es normal con este servidor VNC: pasa los archivos por el disco del router |

### Seguridad
- Cualquier equipo de la red de casa puede abrir el panel. Si no hay usuario y clave, el panel
  enseña un aviso con enlace a **Ajustes**. Para pedir usuario y clave, ponlos ahí (o añade
  `"usuario"` y `"clave"` en `ajustes.json`) y reinicia. **No abras el puerto 8080 a internet.**
- El token de Real-Debrid y la clave de TMDB nunca se envían a la página.

---

## 4. Historial de cambios

**20/12/2026 (app 0.8.0 → 1.0.8)**
- Detalle por versión en [../CHANGELOG.md](../CHANGELOG.md). Lo que toca al panel: reproducción
  progresiva HLS con caché limitada y precarga, capítulos de YouTube
  (`GET /api/youtube/chapters/<id>`), vigilante de reinicios del Apple TV, yt-dlp con copia
  anterior y vuelta atrás, copia diaria del panel en el disco del router y semáforo de salud.
- El panel atiende también a la app «Música y Radio» del Apple TV en el puerto **8090**
  (sustituye al Docker «ytdl» de Proxmox, que queda parado). Sus descargas van a las colas del
  panel; carpetas del Mint en vez de WebDAV/SMB, sin contraseñas.
- YouTube: opción de solo audio (MP3) y descargas sin ventana de elección cuando las pide la tele.
- Actualización automática desde GitHub (carpeta `mint/`), con tests antes de instalar.

**13/12/2026 (tarde)**
- Arreglado: el disco del router cortaba la conexión al final de copiar vídeos grandes y la copia
  quedaba del tamaño correcto pero **sin los últimos MB**. Ahora YouTube copia por trozos con
  guardado cada 64 MB, reanuda si se corta y comprueba byte a byte antes de borrar el original.
- Botón **Copiar al destino lo que quedó en el Mint** en la pestaña YouTube.

**13/12/2026**
- Nueva pestaña **Real-Debrid** (sustituye a `RealDebridDownloader` de Windows).
- **Cola de YouTube**: varios enlaces que se bajan uno detrás de otro y siguen tras un reinicio.
- Nueva pestaña **Historial**.
- **Actualización semanal automática** de yt-dlp y spotDL.
- Instalado `mkvtoolnix` (metadatos dentro de los MKV).

**12/12/2026**
- **Copia espejo con varias copias** (Música, Series, Películas), con destino editable y sugerencias de carpetas.
- Panel instalado en el Mint 192.168.8.113: YouTube, Spotify, Copia espejo y Ajustes.
- Unidades: música en el USB MUSIC y disco del router montado con usuario.

---

Descarga solo contenido que tengas derecho a guardar.
