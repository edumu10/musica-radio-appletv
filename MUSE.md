# Instrucciones para Muse: compilar y subir al Apple TV

## Resumen rápido (desde 0.8.0, al día en 1.0.8)

- **Descargador:** panel del Linux Mint 192.168.8.113 (`mint/`; la app
  usa el puerto 8090, la web de configurar es el 8080). Se actualiza
  solo al abrir la app en la tele o al arrancar el Mint: mira `main`,
  pasa los tests de `mint/` y solo entonces instala, reiniciándose
  cuando no hay descargas. Registro:
  `/opt/panel-descargas/datos-tv/autoupdate.log`. El Docker «ytdl» de
  dockge (`service/`) está **parado sin borrar**; dockge solo lleva
  atvloadly y atvtext.
- **App:** subir a `main` → GitHub Actions pasa tests, compila sin
  firma y publica una Release con `MusicaRadioTV-unsigned.ipa` →
  atvloadly (192.168.8.165:5533, vinculado a las Releases) la firma
  con el Apple ID dedicado y la instala sola de madrugada, al
  reiniciar el Apple TV, o al momento con «Check for updates» +
  «Update». **Cierra la app en la tele antes de instalar** y nunca
  dos instalaciones a la vez.
- **Firma:** cuenta gratuita, 7 días, 3 apps por dispositivo, 10
  identificadores por semana. atvloadly renueva solo de madrugada;
  además, cadena de sábados 09:00 regletas (Home Assistant), 09:06
  refresco en dockge, 09:15 actualización de LXC en Proxmox.
- **Identificador** `es.edumu.musicaradiotv`: no cambiarlo, se
  perderían los ajustes. Sin extensiones/App Groups/iCloud: la firma
  gratuita los rechaza.
- **Rescate:** si se rompe el Mint, Proxmox o hay que instalar desde
  cero, sigue [RESCATE.md](RESCATE.md). Ahí está también qué hacer si
  una instalación se atasca en «installing» (pasó el 20-12-2026:
  reiniciar el contenedor atvloadly y relanzar una sola vez).
- Cambios de cada versión: `CHANGELOG.md`. Sube el número de versión
  en `project.yml` y anota el cambio en cada ronda.

Repositorio **público** `edumu10/musica-radio-appletv`, rama `main`
(en repos públicos los runners estándar de Actions, incluido macOS,
son gratis). **No pegues ni pidas contraseñas ni tokens**: no hacen
falta, y el repo es público. La API de atvloadly devuelve un campo
`password`: no copiarlo ni registrarlo.

## Comprobar en la tele (2 minutos)

- Ajustes muestra la versión nueva y el semáforo en verde.
- Inicio reducido: lo de siempre, Continuar viendo, Novedades y
  Añadidos recientemente, sin duplicados.
- Vídeos: títulos limpios, descripción desplazable con ▶/▲▼/◀,
  deslizar el pad avanza con tiempo destino en pantalla.
- Buscar: Ver/Descargar/Después funcionan y el vídeo arranca en
  segundos (reproducción progresiva HLS), sin esperar la descarga.
- Radio sonando: se baja con el mando a la barra de reproducción.

Si algo no funciona, pide foto de la tele: la foto manda sobre los
tests y la API.
