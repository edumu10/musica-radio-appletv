# Panel de descargas para Linux Mint

Un único panel web que sustituye a las herramientas de Windows
(la guía completa está en **DOCUMENTACION.md**):

| Pestaña | Sustituye a | Qué hace |
|---|---|---|
| **YouTube** | `Descargar YouTube\ventana.pyw` | Cola de enlaces (vídeos, listas y canales) en MP4 con nombres para Plex, subtítulos en español y ventana para elegir vídeos si hay más de 5 |
| **Spotify** | `Descargar musica Spotify\ventana.pyw` | Busca un artista, marca los álbumes que ya tienes y baja los que faltan con spotDL |
| **Real-Debrid** | `RealDebridDownloader` | Baja tus torrents de Real-Debrid con nombres para Plex, identificación de la película y metadatos |
| **Copia espejo** | el `robocopy /MIR` de `Copia espejo de Musica` | Varias copias espejo (Música, Series, Películas…), con simulación previa y copia automática diaria opcional |
| **Historial** | — | Todo lo descargado y copiado, con fecha y resultado |
| **Ajustes** | `actualizar_yt-dlp.bat` | Muestra si las unidades están montadas y actualiza yt-dlp y spotDL (a mano o sola cada semana) |
| **API de la tele** (puerto 8090) | el Docker «ytdl» de Proxmox | La app «Música y Radio» del Apple TV: vídeos del disco, streaming, YouTube, TDT, radio, podcasts y sus descargas (que entran en las colas de este panel) |

Se maneja desde el navegador de cualquier equipo o móvil de casa: `http://IP-DEL-MINT:8080`.
Lo que está en marcha sigue en el Mint aunque cierres el navegador o apagues el PC de Windows.

## Instalación

1. Copia esta carpeta al Mint (USB, carpeta compartida, lo que sea).
2. Abre un terminal dentro de la carpeta y ejecuta:

   ```bash
   sudo bash instalar.sh
   ```

3. Te pedirá el usuario y la contraseña de cada carpeta del NAS (Enter si entra sin usuario).
4. Al terminar te dice la dirección para abrir el panel, por ejemplo `http://192.168.8.50:8080`.

El instalador:

- instala Python, ffmpeg, rsync, Deno, yt-dlp, spotDL y Chromium (para leer la web de Spotify);
- deja el programa en `/opt/panel-descargas`;
- monta las carpetas del NAS:

  | En Windows | En el Mint |
  |---|---|
  | `\\192.168.8.1\disk1_part1` | `/mnt/nas/router` |
  | `\\192.168.8.113\musica` | `/mnt/nas/musica` |

  (las contraseñas quedan en `/etc/panel-descargas/`, solo legibles por root; si las IPs cambian,
  pásalas así: `IP_ROUTER=192.168.8.1 IP_MINT=192.168.8.113 sudo -E bash instalar.sh`);
- crea el servicio `panel-descargas`, que arranca solo al encender el Mint.

Se puede volver a ejecutar cuando quieras: actualiza el programa y conserva tus ajustes.

**Linux Mint 22** trae Python 3.12 y va directo. En **Mint 21** (Python 3.10) el instalador
baja aparte un Python 3.12 para spotDL, sin tocar el del sistema.

## Carpetas por defecto

| Uso | Carpeta |
|---|---|
| YouTube | `/mnt/nas/router/Videos/Youtube` |
| Música de Spotify | `/mnt/nas/musica` |
| Copia espejo | `/mnt/nas/musica` → `/mnt/nas/router/MUSICA` |

Se pueden cambiar en cada pestaña; se recuerdan en `/opt/panel-descargas/ajustes.json`.

## Claves de Spotify (opcional)

Sin claves se lee la web pública de Spotify, como ahora. Si tenías `SPOTIFY_CLIENT_ID` y
`SPOTIFY_CLIENT_SECRET` en el `.env` de Windows, pásalas a `/opt/panel-descargas/spotify.env`
y reinicia: `sudo systemctl restart panel-descargas`.

## Copia espejo

Puedes tener varias copias (Música, Series, Películas…), cada una con su origen y su destino
escritos a mano; el cuadro va sugiriendo las carpetas que existen en el Mint. Cada copia tiene
sus botones **Simular** y **Copiar ahora**, y la casilla **Incluir en la copia automática**.

Funciona como `robocopy /MIR`: lo que borres del origen se borra del destino. Para evitar sustos:

- **Simular** enseña qué se copiaría y qué se borraría, sin tocar nada.
- Si el NAS de origen no está montado o la carpeta está vacía, no copia (si no, vaciaría el destino).
- Si una copia fuera a borrar más de 1000 archivos, se para. El límite se cambia en la misma pestaña.

## Contraseña para el panel (opcional)

Cualquier equipo de tu red de casa puede abrir el panel. Si no hay contraseña, el panel lo avisa
en una franja amarilla con un enlace a **Ajustes**; también puedes ponerla a mano editando
`/opt/panel-descargas/ajustes.json` y añadiendo:

```json
"usuario": "eduardo",
"clave": "lo-que-quieras"
```

Luego reinicia con `sudo systemctl restart panel-descargas`. No abras el puerto 8080 a internet en el router.

## Comandos útiles

```bash
sudo systemctl restart panel-descargas     # reiniciar
sudo systemctl status panel-descargas      # ver si está en marcha
journalctl -u panel-descargas -f           # ver lo que va haciendo
sudo bash /opt/panel-descargas/actualizar.sh   # actualizar yt-dlp y spotDL
sudo mount -a                              # volver a montar el NAS
```

Para quitarlo: `sudo systemctl disable --now panel-descargas`, borra `/opt/panel-descargas`
y las líneas con `# panel-descargas` de `/etc/fstab`.

Descarga solo contenido que tengas derecho a guardar.
