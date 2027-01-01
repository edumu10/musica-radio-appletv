# Cambios

El número de build lo pone GitHub Actions (nº de ejecución), así cada IPA
es distinto aunque la versión sea la misma. Ajustes › Versión lo muestra.

## 2.1.0 — sin publicar

- Lanzador: fila **Seguir viendo** con lo que dejaste a medias en FooTube y
  Butaca, lo último primero (hasta diez). OK lo abre por donde iba, sin pasar por
  la portada de cada app. Al cerrar un vídeo de FooTube se vuelve al lanzador; al
  cerrar uno de Butaca queda su lista de fuentes y Atrás vuelve al lanzador.
- Mantén pulsado OK sobre uno para quitarlo; se quita también en su app.
- Si no hay nada a medias, el lanzador se queda como estaba.

## 2.0.1 — 1-1-2027

- TV: para ordenar los favoritos, mantén pulsado OK sobre un canal y elige
  «Mover». Con ▲▼ lo llevas hasta su sitio (◀ ▶, de cinco en cinco), OK lo deja
  y Atrás cancela. Antes había que abrir el menú para cada puesto.
- Salón se actualiza sola cuando sale una versión nueva de FooTube o Butaca,
  si pasa todas las pruebas.

## 2.0.0 — 1-1-2027

- La app pasa a llamarse **Salón** y se abre con un lanzador de tarjetas:
  FooTube, Butaca, Música y Radio en grande; TV, Podcasts, Vídeos y Más debajo. El foco
  empieza en la última que usaste. «Más» reúne Inicio, Buscar, YouTube,
  Descargas, Ajustes y Ayuda.
- **Butaca va dentro** (0.9.6), con todo lo suyo menos actualizarse sola: se
  actualiza con Salón. Sus datos se pasan con su copia de seguridad.
- **FooTube va dentro**, la primera tarjeta, con todo lo suyo. También se
  actualiza con Salón y sus datos se pasan con su copia de seguridad.
- Ajustes › Espacio de ajustes dice cuánto ocupan las tres juntas y avisa a
  los 400 KB, antes de que tvOS ponga pegas.
- Hace falta tvOS 18.
- Menu, desde la pantalla principal de una sección, vuelve a las tarjetas.
- La música y la radio siguen sonando al cambiar de tarjeta. Al empezar un
  vídeo se pausan y ya no se reanudan solas: play las reanuda.
- Ajustes › Pestañas pasa a «Tarjetas del lanzador»: cada una se muestra o se
  oculta. Las que tenías ocultas siguen ocultas; ya no se agrupan según el uso.
- El identificador no cambia, así que se conservan los ajustes.

## 1.2.2 — 1-1-2027

- TV: los favoritos se pueden ordenar. Mantén pulsado OK sobre uno: subir,
  bajar, el primero o el último. Si abres un canal desde Favoritos, ◀ ▶
  recorren solo los favoritos, en ese orden.
- Reproductor y barra: el artista sale bajo el título, junto al álbum.
- Reproductor: la carátula se ve entera aunque no sea cuadrada, y al abrirlo
  el mando empieza en play/pausa.
- «Siguiente» se ve atenuado si no hay nada más en la cola, y al pulsarlo lo
  dice. Tras añadir una canción, también funciona desde el mando.
- Al terminar la cola, play vuelve a empezar (o sigue con lo que añadieras).
- «Parar» quita el temporizador y deja el volumen normal.
- TV: un canal que no responde se reintenta cada vez más despacio, probando
  sus otras señales, y al final para y lo dice. ⏯ lo intenta de nuevo.

## 1.2.1 — 1-1-2027

- TV: un canal que tarda en cargar ya no se reinicia una y otra vez, que lo
  dejaba en el primer fotograma. Arranca con lo que haya cargado, y solo
  reconecta o cambia de señal si falla, si no llega nada en 10 s o si sigue
  parado a los 30 s (12 s si ya tenía vídeo cargado). También detecta la
  imagen congelada.
- TV: si un canal se para, el motivo sale en pantalla y en el registro del
  panel.

## 1.2.0 — 30-12-2026

- Ajustes › Pestañas: cada pestaña puede ser Automática, Siempre visible u
  Oculta. Al actualizar no cambia nada: todas empiezan en Automática. Se
  guarda en la copia de ajustes.
- Ocultar YouTube la quita también de Buscar y de las Novedades de Inicio.
  No borra canales, «Ver después» ni descargas.
- «Pegar enlace» pasa de la pestaña YouTube a Descargas, junto a la calidad.
- Descargas: arreglado el «pulsa otra vez para bajarlo igualmente», que
  volvía a avisar en vez de descargar.

## 1.1.5 — 30-12-2026

- Reproductor: la carátula ya no sale cortada por arriba ni quedan fuera de
  la pantalla «Cerrar» y «Parar». Ahora va la carátula a la izquierda y el
  título y los botones a la derecha.
- Música y podcasts: si una canción falla al empezar se vuelve a pedir sola
  (dos veces) en vez de pasar a la siguiente, y una precarga fallida ya no
  se usa. Si sigue sin sonar, se le pide a Plex convertida; solo se salta
  si tampoco así funciona.

## 1.1.4 — 29-12-2026

- TV: grupo «Música TV» con videoclips (MTV Biggest Pop/Classic,
  Sol Música, Now 70s/80s/Rock, Deluxe, DanceTV, Trace Urban…),
  solo canales comprobados respondiendo antes de añadirlos.
- TV: CNN Internacional con señales alternativas, porque la de la
  lista principal se corta.
- TV: fuera 17 canales comprobados muertos (404/401/400).

## 1.1.3 — 28-12-2026

- TV: Telemadrid y más canales añadidos. Los que no vienen en la lista
  de TDTChannels se toman de la lista pública de iptv-org: autonómicas
  que faltaban (ETB, TV3, TVG, Canal Sur 2…) en «Autonómicas» y
  temáticas gratis (Pluto TV, cine, historia, anime…) en «Temáticas».
  También salen al buscarlos.
- TV: si un canal se corta y se queda parado, reconecta solo a los
  10 segundos; a la tercera prueba la otra señal si la hay. Si lo
  pausas tú con el mando, no reconecta.
- TV: grupo «UK» con BBC, ITV, Channel 4, documentales, deporte y
  música de la lista británica de iptv-org. Algunos pueden estar
  geo-bloqueados fuera de Reino Unido.

## Panel del Mint — 27-12-2026

- Ajustes › «Unidades del NAS» ya no sale vacío (error 500) cuando el disco
  del router está sin montar: cada carpeta dice su problema y las demás se
  siguen viendo. Descargas y copia espejo dan ese mismo aviso claro.

## 1.1.2 — 27-12-2026

- TV: buscar un canal ya no deja la pantalla vacía. El buscador queda fijo
  arriba, dice cuántos canales encuentra y, si no hay ninguno, lo avisa con
  un botón para borrar la búsqueda. «la 2» y «la2» encuentran lo mismo.

## 1.1.1 — 27-12-2026

- El aviso rojo de que el ordenador de casa no responde se quita solo a los
  8 segundos y no se repite hasta que vuelva y se caiga otra vez. El estado
  sigue en Ajustes › Estado de servicios.

## 1.1.0 — 27-12-2026

- La copia de ajustes guarda también por dónde ibas en cada vídeo y podcast
  y lo ya visto o escuchado: reinstalar la app ya no lo pierde.
- Inicio › «Lo de siempre»: «Seguir en…» recupera la última cola de música
  o podcasts, en la misma canción y segundo. Poner la radio no la borra;
  pararla o terminarla, sí.
- Si Plex no responde se dice, con botón de reintentar, en vez de parecer
  una biblioteca vacía. Si ha caducado el enlace, botón para rehacerlo.
- La copia de ajustes ya no lleva el token de Plex: iba dentro de las
  direcciones del historial de canciones.
- Con el Mint apagado se pueden buscar emisoras y podcasts, y escucharlos.
  Las emisoras se buscan directamente en radio-browser (el Mint queda de
  repuesto) y los episodios se leen del propio podcast sin esperas largas.
- Buscar: cada grupo sale en cuanto contesta. Antes radio y podcasts
  esperaban a los vídeos y a YouTube, que necesitan el Mint.

## 1.0.9 — 27-12-2026

- Copia espejo: el límite de borrados ahora sí frena. Antes de copiar se
  simula y se cuenta; si se pasa del límite no se copia ni se borra nada
  (antes rsync borraba hasta el límite y seguía).
- Copia espejo: nunca borra las carpetas donde guarda la app (YouTube,
  podcasts, Real-Debrid…) aunque estén dentro del destino, también si el
  disco no distingue `MUSICA` de `Musica`. Si el destino es una de esas
  carpetas, la copia no se hace.
- Panel (8080 y 8090): se rechazan las peticiones lanzadas por otras
  páginas web. Si entras por un dominio propio, ponlo en `PANEL_HOSTS`.
- Puerto 8090: borrar vídeos y cambiar las claves de Real-Debrid o Spotify
  pide el usuario y la clave del panel, si los tiene. En la tele se ponen
  en Ajustes → Descargador.
- App: recién reinstalada y con el panel apagado, ya no sube ajustes vacíos
  encima de la copia buena; la restaura cuando el panel responde.
- `ajustes.json` tiene copia (`ajustes.json.bak`): si se daña se recupera
  de ella y el dañado se aparta en vez de perderse el token y las carpetas.

## Panel del Mint — 26-12-2026

- Vídeos con emojis en el título: el disco del router los rechazaba
  («Invalid argument») y se quedaban en el Mint. Ahora los emojis se
  quitan del nombre al copiar, también en los pendientes; el resto de
  nombres no cambia. Se retira `parse_metadata` de las opciones de
  yt-dlp: solo existe en la línea de comandos y aquí no hacía nada.
  Solo panel: la app no cambia.

## Documentación — 20-12-2026

- RESCATE.md reescrito y al día (app v1.0.8): qué se pierde y qué no
  si se rompe el ordenador del Mint (montar el panel en otro Linux,
  restaurar la copia del disco del router, secretos a volver a meter
  y dónde, apuntar la app si cambia la IP), si se rompe Proxmox
  (atvloadly en otro sitio, emparejar el Apple TV, límites de la
  cuenta gratuita y qué pasa con las apps mientras tanto) y cómo
  instalar la app en el Apple TV desde cero (requisitos, pasos,
  renovación semanal, cadena de sábados e instalación atascada en
  «installing»). README, MUSE.md y mint/DOCUMENTACION.md
  actualizados a la 1.0.8. Solo documentación: sin Release nueva.

## 1.0.8 — 20-12-2026

- Inicio simple y reducido, como pidió Eduardo: solo «Lo de
  siempre» a un toque, Continuar viendo, Novedades (disco y
  canales de YouTube seguidos en una fila) y Añadidos
  recientemente sin repetir vídeos de arriba. Fuera las filas por
  canal, radios favoritas, últimos álbumes, episodios de podcasts
  y Reciente: todo eso sigue en su pestaña. Tarjetas y títulos
  más grandes. Con tests de la lógica de secciones.

## 1.0.7 — 20-12-2026

- Tercera pasada de auditoría de experiencia de uso.
- Sensibilidad del deslizamiento del pad ajustable en Ajustes
  (lenta/normal/rápida); la normal va un poco más baja que en la
  1.0.6, como pidió Eduardo.
- Miniaturas en el avance: fotograma del destino mientras se desliza,
  con caché por gesto y sin pedir trozos del HLS aún sin generar.
- Capítulos visibles: en el panel del reproductor, lista de capítulos
  con título y tiempo para saltar entre ellos (del archivo, de la
  descripción que acompaña al vídeo o de YouTube vía el panel del
  Mint, nuevo `GET /api/youtube/chapters/<id>`). El capítulo actual
  se marca y sale junto al tiempo.
- «Seguir viendo» sin fricción: al abrir la app, el último vídeo a
  medias queda enfocado en Inicio para continuar con OK.
- Arreglo de foco prioritario: la barra de reproducción (Pausa,
  Reproductor, Parar) va ahora en el layout bajo las pestañas, no
  superpuesta; desde cualquier pestaña se baja a ella con el mando
  y se vuelve arriba. Chequeo estático en CI para que no vuelva a
  quedar inalcanzable.
- Menos pestañas a la vista: según las estadísticas locales, las
  poco usadas se agrupan bajo «Más» (Inicio, Buscar y Ajustes nunca
  se esconden); reversible en Ajustes.

## 1.0.6 — 20-12-2026

- Títulos de vídeo solo con lo relevante en todas las superficies
  (Inicio y mosaicos, Vídeos, Buscar, YouTube y Descargas): fuera
  fecha inicial o final, canal repetido en cualquier tramo,
  S01E001, hashtags tipo "#ESDLB 718" y separadores sobrantes.
  "2026-11-18 - Feijóo Responde… | #ESDLB 718" se ve como
  "Feijóo Responde…". Con tests con ejemplos reales.
- Scrubbing con el gesto pan de UIKit (toques indirectos del pad):
  DragGesture no existe en tvOS y la 1.0.4/1.0.5 no compilaron.

## 1.0.5 — 20-12-2026

- Ficha de Vídeos: la descripción se lee de verdad con las flechas.
  ▶ desde la lista entra en la ficha (borde marcado), ▲ ▼ la
  desplaza por trozos hasta el final y ◀ vuelve a la lista sin
  perder el vídeo. Antes el foco nunca salía de la lista y las
  flechas no hacían nada. La ficha da más alto a la descripción
  para que no se corte por abajo.
- Títulos de vídeo sin la fecha inicial (2026-11-18, 18/11/2026…),
  también combinada con canal y código de episodio. Con tests.

## 1.0.4 — 20-12-2026

- Scrubbing en el reproductor de vídeo (Vídeos y YouTube): deslizar
  el dedo por el pad táctil del mando mueve el punto de reproducción
  con vista previa del tiempo destino y miniatura si el vídeo la da;
  soltar u OK confirma el salto y Menu cancela. Las flechas siguen
  saltando 10 s (durante el deslizamiento afinan el destino). Si el
  destino está más allá de lo ya generado del HLS progresivo, avisa
  de que esa parte aún se está preparando y espera, sin fallar.
  Con tests de la lógica de scrubbing.

## 1.0.3 — 20-12-2026

- Títulos de vídeo solo con la parte relevante, en Vídeos, Inicio,
  Continuar viendo, Buscar, YouTube y Descargas: fuera el canal o
  la serie repetidos, el código de episodio (S01E001…) y la
  extensión. "Canal - S01E001 - Título" se ve como "Título". Con
  tests de la limpieza.
- Ficha de Vídeos más legible desde el sofá: panel más ancho,
  título más grande y descripción en letra claramente mayor, con
  más interlineado y contraste, desplazable con las flechas.

## 1.0.2 — 20-12-2026

- Segunda pasada de auditoría de experiencia de uso.
- Deshacer: al quitar favorita, emisora, suscripción o vídeo de
  Ver después sale un aviso con Deshacer que lo restaura de verdad.
  Borrar vídeos vistos o duplicados espera 10 segundos con
  Deshacer antes de tocar el disco.
- Nada de esperas mudas: toda espera dice qué está haciendo y
  cuántos segundos lleva; si se alarga, lo dice en llano.
- Atajos del mando: mantener pulsado OK en tarjetas de Inicio y
  filas de Vídeos abre acciones rápidas (marcar visto, quitar de
  Continuar viendo), como ya hacían YouTube, Radio y Podcasts.
- Inicio que aprende también dentro de las filas (favoritas,
  reciente, novedades de YouTube y podcasts); con muy poco uso no
  se mueve nada y «Continuar viendo» va siempre primero. El orden
  fijo de Ajustes se respeta.
- Ayuda en pantalla: pestaña «Ayuda» con lo básico en frases
  cortas y letra grande.

## 1.0.1 — 20-12-2026

- Mejoras de experiencia de uso pedidas por Eduardo tras la 1.0.0
  (rompe la congelación de una semana a petición expresa).
- Lo de siempre a un toque en Inicio: última radio o favorita y
  último vídeo o seguir viendo, arriba del todo.
- El foco vuelve a la tarjeta de la que saliste al volver de un
  vídeo (Inicio y YouTube), no al principio.
- Textos cortos y claros: sin direcciones ni tecnicismos en
  pantalla; qué pasó y qué hacer en una frase.
- Letra más grande en títulos, canales y descripciones de las
  listas principales, legible a tres metros.
- Confirmación visible al instante en la propia tarjeta al
  descargar, guardar en Ver después, seguir un canal o marcar
  favorita/suscripción (✓ en verde).

## 1.0.0 — 20-12-2026

- **Versión 1.0 y congelación de funciones durante una semana**
  (hasta el 27-12-2026): solo arreglos si algo se rompe, sin
  funciones nuevas. Pulido de foco y textos en Ajustes.
- Autoprueba diaria con datos reales en el Mint: búsqueda,
  preparación/reproducción y descarga pequeña de un vídeo corto,
  con lo de prueba borrado al terminar. Resultado en Ajustes
  (semáforo y botón «Ejecutar autoprueba ahora»), en el panel y,
  si falla, en Últimos errores.
- yt-dlp con red de seguridad también desde el panel: copia de la
  versión anterior, prueba real tras actualizar y vuelta atrás
  automática si falla; estado visible en Ajustes y en el panel.
  spotDL ya no se actualiza solo: solo se avisa si hay versión nueva.
- Solo red de casa: el panel (8080) y la API de la tele (8090)
  rechazan peticiones de fuera de la LAN/Tailscale (403), aunque
  alguien abriera el puerto en el router. atvloadly sigue solo LAN.
- Documentación de rescate (`RESCATE.md` en el repo): cómo
  reinstalar panel, app y atvloadly desde cero si el Mint muere.
  La copia diaria del panel deja también `RESCATE.md` en el disco
  del router, junto a la copia.

## 0.8.9 — 20-12-2026

- Descargas con reanudación: si una descarga se corta (red o reinicio
  del panel), vuelve sola a la cola (hasta 3 reintentos) y yt-dlp
  continúa el archivo parcial donde iba, con el estado visible
  («Se cortó; reanudando donde iba…»).
- Duplicados en el disco: antes de descargar, el panel avisa si el
  vídeo ya está en el disco aunque tenga otro nombre (mismo ID o
  título normalizado); pulsar Descargar otra vez lo baja igualmente.
- Velocidad en YouTube verificada: 1×, 1,25×, 1,5× y 2× en el panel
  del reproductor, recordada entre vídeos (misma que en Vídeos).
- Temporizador de apagado visible: cuenta atrás en pantalla (también
  sobre el vídeo) y fundido de volumen en los últimos 30 s.
- Buscar por voz: el dictado es del sistema de tvOS en cualquier
  campo de texto, sin permisos especiales; pista visible en Buscar y
  YouTube (mantener pulsado el micrófono del mando dentro del campo).

## 0.8.8 — 20-12-2026

- Aviso de firma: si caduca en menos de 48 h y no consta renovación
  automática en atvloadly, aviso claro al abrir la app, en Inicio y
  Ajustes, y banner en el panel del Mint, con fecha exacta y qué
  hacer (dejar el Apple TV y dockge encendidos de madrugada).
- Modo degradado: si el panel del Mint no responde, la app lo dice
  con el error exacto y sigue con radio directa y TV TDT (lista
  directa o caché; sin guía si el panel cae), sin pantallas en blanco.
- Estadísticas de uso locales: pestañas y canales más usados se
  guardan solo en el panel del Mint, se ven en Ajustes e Inicio ordena
  sus filas y canales según ese uso, con opción de orden fijo.

## 0.8.7 — 20-12-2026

- Limpieza de caché HLS en el panel del Mint: borrado automático por
  edad (máx. 24 h) y tamaño (máx. 2 GB, LRU), sin borrar lo que se
  esté reproduciendo o precargado hace poco. En Ajustes, semáforo
  «Caché HLS» con tamaño actual y límite.
- Precarga del primer resultado en Buscar y YouTube: el panel prepara
  solo los primeros ~24 s y pausa ffmpeg; al pulsar Ver se reanuda
  donde iba y arranca casi al instante. Buscar otra cosa cancela la
  precarga anterior: ya no se descarga el vídeo entero si nadie lo ve.
- Actualización al reiniciar, visible y comprobable: semáforo
  «Actualización al reiniciar» en Ajustes con el estado del vigilante
  del Apple TV y la última acción; el panel sigue buscando versión
  nueva al arrancar el Mint. Detección probada con simulación y tests;
  falta verla disparar en un reinicio real de la tele.

## 0.8.6 — 20-12-2026

- Salud visible en Ajustes: semáforo con detalle real (espacio libre,
  latencia, días de firma que quedan y hora de la comprobación) y
  botón «Comprobar ahora».
- Copia de seguridad del panel del Mint: copia diaria de ajustes y
  configuración en el disco del router (fuera del Mint, últimas 14),
  sin contraseñas ni token de Real-Debrid; al restaurar se conservan
  los secretos del panel. Botón «Hacer copia ahora» en Ajustes y
  estado en el semáforo. Restaurar a mano con el panel parado:
  `python3 copia_panel.py restaurar <archivo>`.
- Registro de fallos: los últimos errores de la app se ven también en
  Ajustes («Últimos errores de la app»), además de en la página del
  servicio.

## 0.8.5 — 20-12-2026

- Reproducción progresiva de YouTube: el panel genera HLS al vuelo
  (segmentos de 4 s, copia sin recodificar) y la app arranca con los
  primeros segmentos sin esperar a que el vídeo se descargue entero.
  Saltos dentro de lo ya descargado; más allá, AVPlayer espera a que
  lleguen los segmentos. Si HLS falla, reserva a la descarga MP4.

## 0.8.4 — 20-12-2026

- Una sola vía de reproducción: Inicio, Buscar, YouTube y Shorts
  preparan y reproducen el vídeo con el mismo código compartido
  (VideoPlayback: preparar, sondear el estado con progreso y URL
  lista), sin copias por pestaña que puedan divergir.
- Pruebas de botones: catálogo de botones por pestaña con tests y
  chequeo estático en CI que rompe el build si aparece un botón sin
  acción o una copia divergente de la reproducción.
- Versión nueva sin silencio: si hay Release nueva, la app avisa en
  pantalla «Hay versión nueva: cierra la app para instalarla» y, al
  cerrarse, el panel del Mint reintenta la instalación una sola vez,
  sin instalaciones en paralelo.

## 0.8.3 — 20-12-2026

- Arreglo: en Buscar, los botones Ver, Descargar y Después de YouTube
  no hacían nada visible. Ver descargaba el vídeo entero para sondear
  si estaba listo (en vídeos largos, minutos sin respuesta) y el
  estado salía arriba del todo, fuera de pantalla. Ahora prepara y
  consulta el estado como en la pestaña YouTube, cada resultado es
  una tarjeta con miniatura, título y botones juntos, y el estado de
  la acción se ve en la propia tarjeta. Mismo arreglo en Inicio.

## 0.8.2 — 20-12-2026

- Arreglo: el botón ⏯ dejaba de pausar el vídeo al cabo de un rato
  (Vídeos y YouTube). Al ocultarse los controles el foco podía perderse
  y la pulsación no llegaba, o la capturaba el reproductor de música.
  Ahora el vídeo registra los comandos remotos del sistema mientras se
  ve, el foco se recupera al ocultarse la barra o cerrarse el panel, y
  la música ignora el mando mientras manda un vídeo.

## Panel del Mint — 20-12-2026

- Al reiniciar el Apple TV, el panel lo nota (desaparece de la red uno o dos
  minutos y vuelve) y pide a atvloadly que instale la app nueva si hay
  Release nueva. El reposo largo no cuenta. Sigue la instalación de madrugada.
- Al encender el Mint (o reiniciarse el panel), busca solo actualización del panel.
- Solo se publica Release cuando cambia la app, no por cambios del panel.

## 0.8.1 — 20-12-2026

- Descargas › Podcasts: cada episodio con su casilla; OK marca o desmarca
  (mantener pulsado para escucharlo). La ficha se ve a pantalla completa,
  sin la barra de pestañas cortada.
- Cada versión de main se publica sola como Release en GitHub, para que
  atvloadly la instale en la tele sin enlaces.

## 0.8.0 — 20-12-2026

Descargador en el Linux Mint:
- La app usa ahora el panel de descargas del Mint (http://192.168.8.113:8090)
  en lugar del Docker «ytdl» de Proxmox. Si en Ajustes estaba guardada la
  dirección antigua (192.168.8.165:8090), se usa la nueva sola.
- Las descargas de la tele (YouTube, Real-Debrid) entran en las mismas colas
  que la página del panel, con el mismo token, carpetas e historial (📺).
- Disco del router y discos Pelis/Series como carpetas del Mint: sin WebDAV,
  sin SMB y sin contraseñas en el descargador.
- YouTube «solo audio» (MP3) también desde la página del panel.
- El panel se actualiza solo desde GitHub (carpeta `mint/`) al abrir la app,
  pasando los tests antes de instalar.
- Ajustes › Salud: «Discos del Mint (Pelis, Series, Música)».
- Proxmox queda solo con atvloadly (firma) y atvtext.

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
