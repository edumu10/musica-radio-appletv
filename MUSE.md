# Instrucciones para Muse: compilar y subir al Apple TV

## Resumen rápido (desde 0.7.0)

- **Descargador (ytdl):** se actualiza solo cada vez que se abre la app en la
  tele (o con el botón «Buscar actualización ahora»): dockge mira la rama `main`; si hay cambios en `service/`, construye la imagen,
  pasa los tests y solo entonces la instala (espera si hay descargas en
  marcha). Registro: `/var/log/ytdl-autoupdate.log` en dockge. No hace falta
  pegar comandos.
- **App:** cada versión nueva se compila en GitHub Actions y se instala con
  atvloadly (pasos 2 y 3). Cierra la app en la tele antes de instalar.
- **Firma:** la renovación semanal la hace Muse, como hasta ahora.
- Cambios de cada versión: `CHANGELOG.md`.

No hace falta tocar código. Solo compilar en GitHub Actions e instalar con
atvloadly. **No pegues ni pidas contraseñas ni tokens**: no hacen falta.

## 1. Subir el código al repositorio

Repositorio privado `edumu10/musica-radio-appletv` (rama `main`).
Sustituye su contenido por el de esta carpeta (incluida `.github/`), y en
el commit escribe «v0.6.0: controles de vídeo, cuadrículas, audio».

Borra del repo, si siguen ahí, la carpeta `TopShelf/` y el archivo
`MusicaRadioTV/MusicaRadioTV.entitlements` (ya no se usan).

## 2. Compilar

Al subir a `main` el workflow «Compilar tvOS (sin firmar)» arranca solo
(o pestaña **Actions** → ese workflow → **Run workflow**). Hace, por orden:
1. Tests del servicio (pytest): 67 deben pasar.
2. Tests de lógica Swift (macOS): 17 deben pasar.
3. Compila la app tvOS sin firma y empaqueta `MusicaRadioTV-unsigned.ipa`.

**Si la compilación falla** (esta versión se revisó con el analizador de
Swift pero no se pudo compilar contra el SDK de tvOS, que solo existe en
Mac): abre el log del paso «Compilar sin firma», busca las líneas
`error:` y corrige solo esas líneas, sin cambiar el comportamiento. Los
avisos (`warning:`) se pueden ignorar. Errores típicos y arreglo:
- «… is only available in tvOS 18» → envolver en `if #available(tvOS 18, *)`.
- «main actor-isolated … from a nonisolated context» → envolver la llamada
  en `MainActor.assumeIsolated { … }` o `Task { @MainActor in … }`.
- «cannot infer type» en una vista larga → partirla en `@ViewBuilder var`.

## 3. Instalar

1. Descarga el artefacto `MusicaRadioTV-unsigned-ipa` (es un zip con el IPA).
2. En atvloadly (http://192.168.8.165:5533) instala el IPA sobre «Música y
   Radio», **mismo bundle ID** `es.edumu.musicaradiotv` (así no se pierden
   Plex, emisoras ni ajustes). La renovación de los sábados sigue igual.

## 4. Comprobar en la tele (2 minutos)

- Ajustes muestra la versión 0.6.0 (6).
- Vídeos: abrir un vídeo → ▲ ▼ cambia subtítulos con la lista a la
  derecha; ◀ ▶ salta 10 s; OK abre el panel; Menu sale.
- Vídeos: la descripción se lee a la derecha y nada queda tapado.
- Música: cuadrícula de carátulas; abrir un álbum y reproducir.
- YouTube: cuadrícula; mantener pulsado OK en un vídeo muestra acciones.
- Radio: con una emisora sonando, el título sale en la barra de abajo.

Dile a Eduardo qué cambió (resumen en README.md) y que **sí** hay que
reinstalar con atvloadly. Si algo no funciona, que mande foto de la tele.
