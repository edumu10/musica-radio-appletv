# Salón para Apple TV (antes Música y Radio)

Desde la 2.0.0 la app es un lanzador: FooTube, Butaca y las secciones de
Música y Radio, cada una en su tarjeta.
[FooTube](https://github.com/edumu10/footube-newpipe-tvos) y
[Butaca](https://github.com/edumu10/butaca) siguen en sus repositorios;
`Scripts/footube.sh` y `Scripts/butaca.sh` traen una versión fija y se
compilan como los módulos `FooTubeKit` y `ButacaKit`. Cada madrugada,
`.github/workflows/actualizar.yml` mira si hay versión nueva de alguna y, si
pasa todas las pruebas, publica Salón con ella; para no esperar, lánzalo a
mano en Actions. Se sigue la última versión que no sea «pre-release». En un Mac con Xcode 26:
`Scripts/butaca.sh && Scripts/footube.sh && xcodegen generate`.

App tvOS (SwiftUI, tvOS 18+) que reúne Música de Plex, Radio, Vídeos del
disco, YouTube, TV TDT, Podcasts y Descargas, con Inicio reducido a lo
esencial (lo de siempre, Continuar viendo, Novedades y Añadidos
recientemente). El trabajo pesado lo hace el panel de descargas del
Linux Mint (`mint/`, http://192.168.8.113:8090 para la app y :8080 para
la web). `service/` es el Descargador de Docker antiguo (Proxmox,
192.168.8.165:8090), parado sin borrar desde la 0.8.0; se conserva por
si hay que volver atrás, pero ya no se usa.

**Si algo se rompe (Mint, Proxmox o el Apple TV): [RESCATE.md](RESCATE.md).**
**Para compilar e instalar: [MUSE.md](MUSE.md).** Cambios por versión:
[CHANGELOG.md](CHANGELOG.md). Documentación del panel:
[mint/DOCUMENTACION.md](mint/DOCUMENTACION.md).

## Qué cambia en la 0.6 (histórico)


**Reproductor de vídeo (Vídeos y YouTube), nuevo**
- Pantalla limpia: controles ocultos; aparecen solos al tocar y se van a los 4 s.
- ◀ ▶ salta 10 s (pulsaciones seguidas se suman: +10, +20, +30…).
- **▲ ▼ cambia los subtítulos** (Desactivados → Español → Inglés…) con una
  lista a la derecha que marca el elegido.
- OK abre el panel: pausa, −10/+30 s, saltar intro, velocidad, tamaño de
  letra, anterior/siguiente vídeo, subtítulos y salir. Menu cierra el panel.
- Barra de progreso con tiempo restante y «termina a las HH:mm».
- Al acabar: tarjeta «A continuación en 8 s» (Ver ahora / Cancelar).
- Sigue donde lo dejaste, con aviso.

**Diseño**
- Música en **cuadrícula de carátulas grandes** (tipo Plex): Recientes,
  Álbumes, Artistas, Listas. Artista con sus álbumes; álbum con carátula
  grande y canciones al lado. Mantener pulsado OK: «a continuación» o «a la cola».
- YouTube en **cuadrícula de miniaturas** (tipo YouTube) con duración; OK
  reproduce, mantener pulsado OK: descargar, audio, ver después,
  comentarios, seguir canal. Shorts en fila vertical.
- Vídeos: ficha de la derecha reorganizada (miniatura pequeña + datos)
  para que **la descripción se lea**.
- Ninguna pestaña queda debajo de la barra de pestañas ni de la barra de
  reproducción (cabecera propia en cada pestaña y hueco reservado abajo).
- Filas con foco: texto negro sobre blanco (antes gris sobre blanco).
- Pestañas en el orden de la especificación (TV antes que Podcasts).

**Audio**
- «Reproduciendo ahora» del sistema: título, carátula y botones del mando
  funcionan también desde el Centro de control.
- Radio que se corta: se reconecta sola (hasta 6 intentos).
- Canción que no se puede reproducir: se salta a la siguiente con aviso.
- «Anterior» reinicia la canción si lleva más de 3 s (como Spotify).
- Velocidad de podcast que ya no se pierde al pausar.
- Arreglado un cierre al tocar Aleatorio sin cola.

**Fallos corregidos**
- Radio: con el modo sin distracciones desaparecían **todas** las emisoras
  (no solo el buscador). Ahora borrar/favorita/subir con mantener pulsado OK.
- Plex: buscar «Simon & Garfunkel» o «AC/DC» fallaba (caracteres sin codificar).
- Plex: «Aleatorio» descargaba la biblioteca entera (ignoraba el límite).
- Vídeos: pasar al siguiente episodio podía no arrancar (vista reutilizada).
- Miniaturas: se decodifican fuera del hilo principal y reducidas (menos
  tirones al mover el foco), sin mostrar la miniatura anterior mientras carga.
- Se retiraron Top Shelf y App Group (la firma gratuita los rechaza).

## Estructura

- `MusicaRadioTV/Sources/` — app (un archivo por pestaña + `Player.swift`
  audio, `VideoControls.swift` controles de vídeo compartidos,
  `PureLogic.swift` lógica pura con tests).
- `Salon/` — entrada de FooTube y Butaca como módulos; `Scripts/` — las descargan y adaptan.
- `PruebasTele/` — recorrido del lanzador con el mando, en el simulador.
- `Tests/LogicTests.swift` — tests de lógica (macOS, sin firma).
- `mint/` — panel de descargas del Linux Mint (8080 web, 8090 app), con sus tests.
- `service/` — Descargador antiguo de Docker, parado; solo por si hay que volver atrás.
- `RESCATE.md` — cómo reinstalar si se rompe el Mint, Proxmox o el Apple TV.
- `project.yml` — XcodeGen. `.github/workflows/build-tvos.yml` — compilación.

Reglas: sin credenciales en el código ni en el repo; todo en la LAN.


## 0.8.7: caché HLS, precarga y reinicios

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

Si el Mint muere o hay que reinstalar desde cero: [RESCATE.md](RESCATE.md).
