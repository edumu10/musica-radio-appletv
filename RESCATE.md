# Rescate: reinstalar «Música y Radio» desde cero

Si el Mint muere, se cambia el Apple TV o algo deja de abrir, esta es
la receta completa. Sin contraseñas ni tokens: esos viven en tu gestor
de contraseñas y se vuelven a meter a mano donde se indica.

## Las piezas

| Pieza | Dónde | Para qué |
|---|---|---|
| App «Música y Radio» | Apple TV salón, 192.168.8.105 | Lo que se ve en la tele. Identificador `es.edumu.musicaradiotv` (no cambiar: se perderían los ajustes) |
| Panel de descargas | Linux Mint, 192.168.8.113, `/opt/panel-descargas` | Puerto 8080: web para configurar y descargar. Puerto 8090: servicio que usa la app |
| atvloadly | LXC «dockge» de Proxmox, 192.168.8.165:5533 | Firma la app con el Apple ID dedicado y la instala en el Apple TV. Solo LAN, sin clave: no exponer a internet |
| Disco del router | 192.168.8.1, montado en el Mint en `/mnt/nas/router` | Vídeos de YouTube, música, podcasts y la copia del panel (`CopiasPanelMusicaRadio/`, con este mismo RESCATE.md) |
| Discos del Mint | Pelis, Series y Música | Destino de Real-Debrid y Spotify |
| GitHub | `edumu10/musica-radio-appletv` (público, rama `main`) | Código, compilación y Releases con el IPA sin firmar |

Cuenta gratuita de Apple: máximo 3 apps sideloaded por dispositivo,
firma de 7 días, máximo 10 identificadores de app por semana. Hoy hay
2 apps: «Música y Radio» y Nuvio. atvloadly renueva la firma solo de
madrugada si el Apple TV y dockge están encendidos.

## 1. Panel del Mint desde cero

En un Mint/Ubuntu/Debian nuevo, con IP fija 192.168.8.113 si se puede
(la app apunta ahí por defecto):

```bash
git clone https://github.com/edumu10/musica-radio-appletv.git
cd musica-radio-appletv/mint
sudo bash instalar.sh
```

El instalador pone paquetes, Python, yt-dlp/spotDL, Deno, montajes del
disco del router (pide usuario/clave del disco: están en tu gestor),
el servicio systemd `panel-descargas` y, si ufw está activo, abre
8080/8090 solo para la red de casa. Se puede reejecutar sin perder
ajustes.

Comprobar: `http://192.168.8.113:8080` abre el panel y
`http://192.168.8.113:8090/api/health` responde con el semáforo.

### Restaurar la configuración guardada

La copia diaria vive en el disco del router:
`/mnt/nas/router/CopiasPanelMusicaRadio/panel-AAAAMMDD-HHMMSS.json`
(últimas 14, sin secretos). Con el panel parado:

```bash
sudo systemctl stop panel-descargas
cd /opt/panel-descargas
venv/bin/python copia_panel.py restaurar /mnt/nas/router/CopiasPanelMusicaRadio/panel-XXXX.json
sudo systemctl start panel-descargas
```

Después, volver a meter a mano lo que la copia no guarda, solo en el
panel (nunca en el repo ni por chat):

- Token de Real-Debrid y clave TMDB: panel 8080, pestaña Real-Debrid.
- Usuario/clave del panel si los pusiste: panel 8080, Ajustes.
- Claves de Spotify si las usas: `/opt/panel-descargas/spotify.env`.

La app restaura sola sus ajustes desde el panel al abrir tras
reinstalar (favoritas, ver después, historial; sin contraseñas).

## 2. App en el Apple TV desde cero

1. atvloadly en dockge: si el LXC se perdió, recrearlo con Docker y
   atvloadly escuchando solo en LAN (5533), datos persistentes en
   `/opt/stacks/atvloadly/data`. Emparejar el Apple TV (192.168.8.105)
   desde su web y meter el Apple ID dedicado (contraseña en tu
   gestor; nunca en el repo).
2. Añadir la app desde GitHub: fuente `edumu10/musica-radio-appletv`,
   Releases, archivo `MusicaRadioTV-unsigned.ipa`, renovación
   automática activada. Igual para Nuvio si se quiere recuperar.
3. Instalar con la app cerrada en la tele. Nunca dos instalaciones a
   la vez: se cancelan entre sí. Si se queda en «installing», cerrar
   la app del todo (o reiniciar el Apple TV) y esperar, sin relanzar.
4. Abrir la app: en Ajustes, el semáforo debe salir en verde
   (panel, Plex, discos, copia, caché HLS, autoprueba, yt-dlp) y la
   firma con 7 días. Enlazar Plex con código en plex.tv/link si lo pide.

Actualizar en el día a día: subir a `main` → GitHub pasa tests,
compila y publica Release → atvloadly la instala sola de madrugada,
al reiniciar el Apple TV, o al momento con «Check for updates» +
«Update» en atvloadly (app cerrada). El panel del Mint se actualiza
solo al abrir la app o al arrancar el Mint, con tests antes de
instalar; si los tests fallan, sigue la versión anterior.

## 3. Red: solo casa

- Panel 8080 y API 8090 solo atienden IPs de casa (LAN, loopback y
  Tailscale): fuera de ahí, 403 (`mint/red_local.py`). atvloadly no
  tiene clave: que siga solo en LAN.
- No abrir puertos en el router ni publicar estos servicios por
  Cloudflare Tunnel. Si alguna vez hay que saltarse la barrera en una
  emergencia: `PANEL_ALLOW_REMOTE=1` en el servicio y quitarlo después.
- Comprobar desde fuera de casa no debe responder nada de 8080, 8090
  ni 5533.

## 4. Si algo falla

| Síntoma | Qué mirar |
|---|---|
| La app no abre / firma caducada | Dejar Apple TV y dockge encendidos de madrugada; o renovar en atvloadly (app cerrada) |
| Instalación atascada | Cerrar la app del todo y esperar; nunca lanzar otra encima |
| «no space left on device» en atvloadly | Disco de dockge lleno |
| No salen los vídeos | Disco del router montado en el Mint (`/mnt/nas/router`, `sudo mount -a`) |
| Descargas/YouTube fallan | Ajustes → semáforo y autoprueba; panel 8080 → Ajustes → estado de yt-dlp. yt-dlp se actualiza solo con copia anterior, prueba real y vuelta atrás si falla (rueda anterior en `datos-tv/ytdlp-backup/`) |
| El panel no se actualiza | `/opt/panel-descargas/datos-tv/autoupdate.log` y `autoupdate-detalle.log` |
| Autoprueba en rojo | Ajustes → Últimos errores dice qué paso falló (búsqueda, reproducción o descarga); repetir con «Ejecutar autoprueba ahora» |
| Panel caído | `journalctl -u panel-descargas -n 50`; reinstalar con `sudo bash instalar.sh` conserva ajustes |

Versión 1.0.0 (20-12-2026): funciones congeladas una semana; solo
arreglos si algo se rompe.
