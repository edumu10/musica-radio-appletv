# Cambios

El número de build lo pone GitHub Actions (nº de ejecución), así cada IPA
es distinto aunque la versión sea la misma. Ajustes › Versión lo muestra.

## 0.7.0 — 20-12-2026

App (Apple TV):
- Subtítulos: «Desactivados» apaga también los que vienen dentro del vídeo.
- Podcasts: cuadrícula de carátulas; ya no atrapa el mando; las
  suscripciones se guardan (antes Podcasts y Buscar se pisaban).
- YouTube: fuera la fila de Shorts; nada queda bajo la barra del reproductor.
- Descargas › Películas/Series RD: lista de tus torrents al entrar.
- Descargas › YouTube: vídeos vistos en la app, para descargarlos.
- Descargas › Podcasts: episodios escuchados y lista completa por podcast.
- Todas las listas de Descargas: seleccionar todo / descargar seleccionados.
- Descargas › Spotify: artistas con foto y discos en cuadrícula con carátula.

Descargador (ytdl):
- El disco ya no se llena: cachés con límite, limpieza cada 10 min, margen
  de 2 GB y comprobación de espacio antes de cada descarga.
- yt-dlp siempre al día al reconstruir (YouTube daba 403).
- Página web: arreglado el JavaScript (Real-Debrid y Spotify no respondían)
  y formularios por POST (el token ya no puede acabar en la dirección).
- Se actualiza solo desde GitHub (autoupdate.sh), pasando los tests antes.

## 0.6.0 — 19-12-2026

Controles de vídeo nuevos, cuadrículas en Música y YouTube, Vídeos sin
solapes, reproductor de audio más fiable.
