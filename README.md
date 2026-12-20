# Música y Radio para Apple TV (v1.0.8)

App tvOS (SwiftUI, tvOS 17+) que reúne Música de Plex, Radio, Vídeos del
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

## Estructura

- `MusicaRadioTV/Sources/` — app (un archivo por pestaña + `Player.swift`
  audio, `VideoControls.swift` controles de vídeo compartidos,
  `PureLogic.swift` lógica pura con tests).
- `Tests/LogicTests.swift` — tests de lógica (macOS, sin firma).
- `mint/` — panel de descargas del Linux Mint (8080 web, 8090 app), con sus tests.
- `service/` — Descargador antiguo de Docker, parado; solo por si hay que volver atrás.
- `RESCATE.md` — cómo reinstalar si se rompe el Mint, Proxmox o el Apple TV.
- `project.yml` — XcodeGen. `.github/workflows/build-tvos.yml` — compilación.

Reglas: sin credenciales en el código ni en el repo; todo en la LAN.
