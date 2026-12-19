# Música y Radio para Apple TV (FrameAmp + Radio Frame)

App tvOS única con las dos apps de la Frame:

- **Música Plex**: enlace con código en plex.tv/link (o servidor + token en
  Ajustes), artistas, álbumes, listas, carátulas y cola de reproducción.
- **Radio**: emisoras por defecto de Radio Frame (Sednastream 8150 y
  Café del Mar), añadir/borrar emisoras, guardadas en el Apple TV.
- **Pantalla en negro** a los 8 s mientras suena (5/8/15/30/60 en Ajustes);
  en pausa no se apaga. En el Apple TV es capa negra, no apaga el panel.

## Estado

Preparada el 2026-12-19 **sin compilar**: no hay Mac local capaz (Mac mini
2014, Xcode 14.2) y Muse no tiene Mac. Falta la primera compilación para
corregir lo que el compilador rechace; no dar por verificada hasta instalarla
y probarla en el Apple TV.

## Compilar gratis con GitHub Actions

1. Crear un repositorio (privado vale) y subir esta carpeta tal cual.
2. Pestaña **Actions** → «Compilar tvOS (sin firmar)» → **Run workflow**
   (también corre solo al subir a `main`).
3. Al terminar, descargar el artefacto `MusicaRadioTV-unsigned-ipa`.
4. Instalar ese IPA con **atvloadly** (http://192.168.8.165:5533), igual que
   Nuvio y MonkTV, con renovación automática los sábados 09:06.
   Mantener el bundle ID `es.edumu.musicaradiotv` en futuras versiones para
   no perder el enlace con Plex ni las emisoras.

El workflow usa XcodeGen (sin proyecto .xcodeproj a mano) y compila con
`CODE_SIGNING_ALLOWED=NO`; la firma la pone atvloadly con el Apple ID
dedicado, caduca a los 7 días y se renueva sola.

## Pendiente tras la primera prueba

- Buscar emisoras en radio-browser.info (en Radio Frame sí estaba).
- Inicio de FrameAmp: añadidos recientemente y mezcla aleatoria.
- Transcodificación a MP3 si Plex no puede servir un formato tal cual.
- Registrar escuchas en Plex («Reproduciendo ahora»).
