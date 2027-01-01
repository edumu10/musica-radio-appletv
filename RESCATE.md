# Rescate: reinstalar «Música y Radio» si algo se rompe

Guía en llano para los tres desastres posibles: que se rompa el
ordenador del Mint, que se rompa Proxmox o que haya que instalar la
app en el Apple TV desde cero. Sin contraseñas ni tokens en este
documento: esos viven en tu gestor de contraseñas y se vuelven a
meter a mano donde se indica.

Estado a 20-12-2026: app **v1.0.8** instalada, panel del Mint sano,
copia diaria del panel en el disco del router y el Docker viejo
«ytdl» parado sin borrar (ya no se usa; no hace falta arrancarlo
para nada de esta guía).

## Las piezas y dónde vive cada cosa

| Pieza | Dónde | Para qué |
|---|---|---|
| App «Música y Radio» | Apple TV del salón, 192.168.8.105 | Lo que se ve en la tele. Identificador `es.edumu.musicaradiotv`: **no cambiarlo nunca**, se perderían los ajustes |
| Panel de descargas | Linux Mint, 192.168.8.113, `/opt/panel-descargas` | Puerto 8080: web para configurar y descargar. Puerto 8090: servicio que usa la app |
| atvloadly | LXC «dockge» (104) de Proxmox, 192.168.8.165:5533 | Firma la app con el Apple ID dedicado y la instala/renueva en el Apple TV. Solo red de casa, sin clave: no exponer a internet |
| Disco del router | 192.168.8.1, montado en el Mint en `/mnt/nas/router` | Vídeos de YouTube, música, podcasts y la copia del panel (`CopiasPanelMusicaRadio/`, con este mismo RESCATE.md) |
| Discos del Mint | Pelis, Series y Música (USB del propio Mint) | Destino de Real-Debrid y Spotify |
| GitHub | `edumu10/musica-radio-appletv` (público, rama `main`) | Código, compilación automática y Releases con el IPA sin firmar (`MusicaRadioTV-unsigned.ipa`) |

Cuenta gratuita de Apple: máximo **3 apps** instaladas así por
dispositivo, firma de **7 días** y máximo **10 identificadores de
app por semana** (cada extensión cuenta aparte; actualizar una app
que ya existe no gasta identificador nuevo; borrar una app no lo
devuelve hasta que caduca a los 7 días de crearse). Hoy hay 2 apps:
«Música y Radio» y Nuvio. atvloadly renueva la firma solo de
madrugada si el Apple TV y dockge están encendidos.

---

## 1. Si se rompe el ordenador del Mint

### Qué se pierde y qué no

**No se pierde:**

- Los vídeos, la música y los podcasts del **disco del router**
  (están en el router, no en el Mint).
- La app del Apple TV y sus ajustes: al abrir, la app restaura sola
  sus ajustes desde el panel (favoritas, ver después, historial;
  sin contraseñas). Radio directa y TV TDT siguen funcionando
  aunque el panel esté caído (modo degradado).
- La configuración del panel: hay **copia diaria en el disco del
  router** (`CopiasPanelMusicaRadio/`, últimas 14, sin secretos) y
  este mismo RESCATE.md viaja con ella.
- El código: está en GitHub.

**Se pierde o hay que rehacer:**

- Los discos USB **Pelis, Series y Música** si el disco muere con el
  ordenador (si solo muere el ordenador, se enchufan al nuevo).
- Las descargas que estuvieran a medias y la caché temporal.
- Los secretos, que la copia **no guarda a propósito**: token de
  Real-Debrid, clave de TMDB, usuario/clave del panel si los pusiste,
  claves de Spotify y la contraseña del disco del router. Se vuelven
  a meter a mano (abajo se dice dónde).

### Montar el panel en otro ordenador Linux, desde cero

Sirve cualquier Mint/Ubuntu/Debian de casa. Lo ideal es darle la
misma IP fija **192.168.8.113** (en el router, reserva DHCP por la
MAC del ordenador nuevo): así la app lo encuentra sin tocar nada.

```bash
git clone https://github.com/edumu10/musica-radio-appletv.git
cd musica-radio-appletv/mint
sudo bash instalar.sh
```

El instalador pone paquetes, Python, yt-dlp/spotDL, Deno, los
montajes del disco del router (pide usuario/clave del disco: están
en tu gestor), el servicio `panel-descargas` que arranca solo al
encender, y abre 8080/8090 solo para la red de casa si el cortafuegos
está activo. Se puede reejecutar sin perder ajustes.

Enchufa los discos Pelis/Series/Música al ordenador nuevo y comprueba
en el panel (8080 → Ajustes) que las carpetas salen accesibles; si
las rutas cambian, corrígelas en cada pestaña.

Comprobar que vive: `http://192.168.8.113:8080` abre el panel y
`http://192.168.8.113:8090/api/health` responde con el semáforo.

### Restaurar la configuración guardada

Con el panel recién instalado y el disco del router montado:

```bash
sudo systemctl stop panel-descargas
cd /opt/panel-descargas
venv/bin/python copia_panel.py restaurar /mnt/nas/router/CopiasPanelMusicaRadio/panel-AAAAMMDD-HHMMSS.json
sudo systemctl start panel-descargas
```

Usa la copia más reciente. Restaura ajustes, historial y datos de la
app de la tele. Al restaurar se conservan los secretos que el panel
nuevo ya tenga; como es nuevo, toca meterlos:

- **Token de Real-Debrid y clave de TMDB:** panel 8080, pestaña
  Real-Debrid. El token se saca de real-debrid.com/apitoken con tu
  cuenta; no se muestra una vez guardado.
- **Usuario/clave del panel**, si los quieres: panel 8080, Ajustes.
- **Claves de Spotify** (opcionales): `/opt/panel-descargas/spotify.env`
  y reiniciar el servicio. Sin ellas se lee la web pública.
- **Cookies de YouTube**, solo si YouTube empieza a pedir «inicia
  sesión»: exportarlas del navegador a
  `/opt/panel-descargas/cookies-youtube.txt` y reiniciar.

### Si el ordenador nuevo no puede tener la 192.168.8.113

La app apunta por defecto a `http://192.168.8.113:8090`. Si el panel
queda en otra IP, en la tele: **Ajustes → Descargador (panel del
Mint)** y escribe la dirección nueva, p. ej. `http://192.168.8.50:8090`.
Mejor aun así arreglar la reserva DHCP para volver a la .113 y no
depender de ese ajuste.

Al terminar, abre la app y mira Ajustes: semáforo en verde (panel,
discos, copia, autoprueba) y ejecuta «Ejecutar autoprueba ahora»
para confirmar búsqueda, reproducción y descarga con datos reales.

---

## 2. Si se rompe Proxmox

### Qué se pierde y qué no

Proxmox (192.168.8.247) lleva, para esta app, solo el LXC **dockge**
con **atvloadly** (firma e instala) y atvtext (escribir en la tele
desde el ordenador, prescindible). El Docker viejo «ytdl» está
parado y ya no hace falta.

**No se pierde:** la app instalada sigue abriendo y funcionando con
normalidad **hasta que caduque su firma** (7 días desde la última
renovación; la fecha se ve en Ajustes de la app y en el semáforo).
El panel del Mint, los discos y las descargas no dependen de
Proxmox. Nuvio igual: funciona hasta que caduque su firma.

**Lo que hay que rehacer antes de que caduque la firma:** un
atvloadly nuevo en cualquier ordenador Linux de casa que esté
encendido de madrugada (puede ser el propio Mint). Si la firma
caduca, la app deja de abrir, pero **no se pierde nada**: al
reinstalarla con el mismo identificador recupera sus ajustes desde
el panel.

### Reinstalar atvloadly en otro sitio

Con Docker en el ordenador elegido:

```bash
mkdir -p /opt/stacks/atvloadly/data
docker run -d --name atvloadly --restart unless-stopped \
  -p 5533:80 \
  -v /opt/stacks/atvloadly/data:/data \
  -v /var/run/avahi-daemon:/var/run/avahi-daemon \
  -v /var/run/dbus:/var/run/dbus \
  bitxeno/atvloadly:latest
```

(Es la misma imagen y montajes que tenía en dockge. Los montajes de
avahi/dbus son para descubrir el Apple TV en la red; si el ordenador
no tiene avahi, quítalos y añade el Apple TV por su IP,
192.168.8.105.)

Después, en su web `http://IP-DEL-ORDENADOR:5533`:

1. **Cuenta:** añade el Apple ID dedicado (contraseña en tu gestor;
   nunca en el repo ni por chat). Si pide código de verificación,
   llega a tus dispositivos Apple.
2. **Dispositivo:** empareja el Apple TV del salón. En la tele puede
   salir un PIN que hay que teclear en la web de atvloadly.
3. **Apps:** añade «Música y Radio» desde GitHub (fuente
   `edumu10/musica-radio-appletv`, Releases,
   `MusicaRadioTV-unsigned.ipa`, actualización automática activada)
   e instálala **con la app cerrada en la tele**. Igual para Nuvio
   si la quieres recuperar (su IPA oficial de `vatax3/NuvioTVOS`).
4. Activa la **renovación automática** de cada app.

Ojo con los límites de la cuenta gratuita al reinstalar: son 3 apps
por dispositivo y 10 identificadores por semana. Reinstalar las
mismas apps con el mismo identificador no debería gastar
identificadores nuevos, pero si Apple dice que no quedan, toca
esperar a que caduquen los de la semana (7 días desde que se
crearon). No crear apps de prueba en esa semana.

Si Proxmox vuelve más tarde, no dejes dos atvloadly renovando a la
vez: apaga uno de los dos.

---

## 3. Instalar la app en el Apple TV desde cero

### Requisitos

- Apple TV encendido, en la misma red de casa, con su IP conocida
  (hoy 192.168.8.105; mejor con reserva DHCP en el router).
- atvloadly en marcha en un ordenador de casa (sección 2) con el
  Apple ID dedicado añadido y el Apple TV emparejado.
- Panel del Mint en marcha (sección 1) para que la app tenga
  vídeos, YouTube y descargas. Sin panel, la app abre pero solo
  radio directa y TV.
- Hueco en la cuenta gratuita: máximo 3 apps así instaladas.

### Pasos, en orden

1. En atvloadly, añade la app desde GitHub: fuente
   `edumu10/musica-radio-appletv`, Releases, archivo
   `MusicaRadioTV-unsigned.ipa`, actualización automática activada.
   No hay que descargar el IPA a mano: atvloadly sigue las Releases.
2. **Cierra la app en la tele** si estaba abierta (o reinicia el
   Apple TV). Nunca dos instalaciones a la vez: se cancelan entre sí.
3. Pulsa instalar/actualizar en atvloadly y espera a que termine
   (menos de un minuto si todo va bien).
4. Abre la app. Si es la primera vez, enlaza Plex con el código que
   muestra en plex.tv/link. En Ajustes, el semáforo debe salir en
   verde y la firma con 7 días.
5. Si la dirección del panel no es la 192.168.8.113, corrígela en
   Ajustes → Descargador (panel del Mint).

### Renovación semanal y cadena de sábados

La firma caduca a los 7 días. atvloadly la renueva solo de
madrugada cuando queda menos de un día, si el Apple TV y el
ordenador de atvloadly están encendidos. Además hay una cadena los
**sábados**: a las 09:00 Home Assistant enciende las regletas, a las
09:06 un cron en dockge refresca todas las apps de atvloadly
(`/opt/stacks/atvloadly/refresh-nuvio.py`, registro en
`/var/log/atvloadly-refresh.log`) y a las 09:15 Proxmox actualiza
los LXC encendidos. Si cambias atvloadly de sitio, recrea el cron de
refresco o fíate solo de la renovación de madrugada.

Actualizar la app en el día a día: subir a `main` → GitHub pasa los
tests, compila y publica una Release → atvloadly la instala sola de
madrugada, al reiniciar el Apple TV (el panel vigila el reinicio), o
al momento con «Check for updates» + «Update» en atvloadly, siempre
con la app cerrada. La app avisa en pantalla si hay versión nueva:
«cierra la app para instalarla». El panel del Mint se actualiza solo
al abrir la app o al arrancar el Mint, con tests antes de instalar;
si los tests fallan, sigue la versión anterior.

### Si una versión sale mal: volver a la anterior

atvloadly instala la Release más nueva que no sea «Pre-release», aunque su
número sea menor que el instalado. Para volver atrás no hay que borrar nada:

1. En GitHub › Releases, edita la versión mala y marca «Set as a
   pre-release».
2. Reinicia el Apple TV, o pulsa «Check for updates» + «Update» en
   atvloadly con la app cerrada. Se instala la anterior y los ajustes siguen.
3. Para volver a la nueva, desmarca «pre-release» y repite el paso 2.

La última versión sin FooTube ni Butaca dentro (antes de Salón) es la
v1.2.2-226.

### Si una instalación se atasca en «installing»

Pasó el 20-12-2026: la instalación quedó muerta sin dar error tras
un reinicio de la tele, y atvloadly seguía diciendo «installing»
con la tele en la versión anterior.

1. Primero lo simple: cierra la app del todo en la tele (o reinicia
   el Apple TV) y espera unos minutos. **No lances otra instalación
   encima.**
2. Si tras ~10 minutos sigue en «installing» y la versión no cambia,
   la instalación está muerta: reinicia solo el contenedor
   atvloadly (`docker restart atvloadly`). Sus datos están en el
   volumen, no se pierde nada.
3. Comprueba que ya no hay instalación en curso y relanza la
   actualización **una sola vez**. Debe terminar en menos de un
   minuto.
4. Verifica en atvloadly la versión y la fecha de firma, y abre la
   app en la tele.

---

## 4. Red: solo casa

- Panel 8080 y API 8090 solo atienden IPs de casa (red local,
  loopback y Tailscale): fuera de ahí, 403 (`mint/red_local.py`).
  También se rechaza lo que lance otra página web o entrar por un
  nombre que no sea de casa; si usas uno propio, `PANEL_HOSTS`.
  atvloadly no tiene clave: que siga solo en la red de casa.
- No abrir puertos en el router ni publicar estos servicios por
  Cloudflare Tunnel. Emergencia puntual: `PANEL_ALLOW_REMOTE=1` en
  el servicio del panel y quitarlo después.
- Desde fuera de casa no debe responder nada de 8080, 8090 ni 5533.

## 5. Si algo falla

| Síntoma | Qué mirar |
|---|---|
| La app no abre / firma caducada | Dejar Apple TV y dockge encendidos de madrugada; o renovar en atvloadly (app cerrada). Si Proxmox murió, sección 2 |
| Instalación atascada en «installing» | Sección 3, último apartado: cerrar app, esperar, y si no, reiniciar el contenedor atvloadly y relanzar una vez |
| «no space left on device» en atvloadly | Disco de dockge lleno |
| No salen los vídeos | Disco del router montado en el Mint (`/mnt/nas/router`, `sudo mount -a`) |
| Descargas/YouTube fallan | Ajustes → semáforo y autoprueba; panel 8080 → Ajustes → estado de yt-dlp. yt-dlp se actualiza solo con copia anterior, prueba real y vuelta atrás si falla |
| El panel no se actualiza | `/opt/panel-descargas/datos-tv/autoupdate.log` y `autoupdate-detalle.log` |
| Autoprueba en rojo | Ajustes → Últimos errores dice qué paso falló; repetir con «Ejecutar autoprueba ahora» |
| Panel caído | `journalctl -u panel-descargas -n 50`; reinstalar con `sudo bash instalar.sh` conserva ajustes. Si el ordenador murió, sección 1 |
| La app dice que el ordenador de casa no responde | Panel caído o IP cambiada: sección 1, último apartado |

Versión de esta guía: 20-12-2026, con la app en v1.0.8. La copia que
viaja con la copia diaria del panel se actualiza sola; si lees una
copia vieja en el disco del router, la buena es la del repo.
