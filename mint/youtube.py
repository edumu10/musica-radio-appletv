"""Descarga de vídeos y listas de YouTube en MP4 con nombres que Plex entiende.

Misma lógica que la ventana de Windows (ventana.pyw), sin la interfaz Tkinter.
"""

from __future__ import annotations

import os
import re
import shutil
import time
from pathlib import Path

import yt_dlp
from yt_dlp.utils import DownloadCancelled

import ytopts
from carpetas import problema_escritura
from trabajos import Trabajo

TEMP_DIR = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "panel-descargas" / "youtube"

# Etiqueta -> altura máxima (None = la mejor disponible)
CALIDADES = {
    "Mejor disponible": None,
    "2160p (4K)": 2160,
    "1440p": 1440,
    "1080p": 1080,
    "720p": 720,
    "480p": 480,
    "360p": 360,
}

# Nombres que Plex reconoce como serie de TV:
#  - Vídeo suelto o canal entero: Canal/Season 2024/Canal - 2024-05-03 - Título.mp4
#  - Lista de reproducción:       Lista/Season 01/Lista - S01E001 - Título.mp4
#
# Los campos van recortados (`.40s`, `.70s`): Windows no abre rutas de más de 260
# caracteres (VLC falla con «No such file or directory»). Con la carpeta del NAS
# (~41 caracteres) y estos límites, ningún nombre pasa de ~225.
_CANAL = "%(channel,uploader|Desconocido).40s"
PLANTILLA_CANAL = (f"{_CANAL}/Season %(upload_date>%Y|0000)s/"
                   f"{_CANAL} - %(upload_date>%Y-%m-%d|0000-00-00)s - %(title).70s.%(ext)s")
PLANTILLA_LISTA = ("%(playlist_title).40s/Season 01/"
                   "%(playlist_title).40s - S01E%(playlist_index)03d - %(title).70s.%(ext)s")
# Solo audio (MP3), p. ej. desde la app de la tele: Canal/Título.mp3
PLANTILLA_AUDIO = f"{_CANAL}/%(title).90s.%(ext)s"

MAX_SIN_PREGUNTAR = 5  # con más vídeos que esto, se pregunta cuáles bajar
MAX_SIN_ELEGIR = 100   # si nadie puede elegir (pedido desde la tele), se bajan como mucho estos


def avisos_herramientas() -> list[str]:
    avisos = []
    if not shutil.which("ffmpeg"):
        avisos.append("No encuentro ffmpeg: solo se podrán bajar calidades bajas. "
                      "Instálalo con: sudo apt install ffmpeg")
    if not (shutil.which("deno") or shutil.which("node")):
        avisos.append("No encuentro Deno ni Node: YouTube los necesita y sin ellos muchos "
                      "vídeos fallan. Vuelve a ejecutar instalar.sh.")
    return avisos


def fmt_duration(seconds) -> str:
    if not seconds:
        return ""
    s = int(seconds)
    h, m, s = s // 3600, s % 3600 // 60, s % 60
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m}:{s:02d}"


class SubsYDL(yt_dlp.YoutubeDL):
    """Elige UN subtítulo por vídeo, sin pedir traducciones automáticas a YouTube
    (las traducciones dan error 429 casi siempre):
      1. español puesto por el autor;
      2. español automático, si el vídeo está en español;
      3. si no hay español, los del idioma original del vídeo (del autor o automáticos)."""

    def process_subtitles(self, video_id, normal_subtitles, automatic_captions):
        normal = {k: v for k, v in (normal_subtitles or {}).items() if k != "live_chat"}
        auto = automatic_captions or {}
        pick = None  # (nombre en el archivo, formatos, es_del_autor)

        es_manual = sorted((k for k in normal if k == "es" or k.startswith("es-")), key=lambda k: k != "es")
        if es_manual:
            pick = ("es", normal[es_manual[0]], True)
        elif "es-orig" in auto:
            pick = ("es", auto["es-orig"], False)
        else:
            orig = next((k[:-5] for k in auto if k.endswith("-orig")), None)
            if orig:
                same = sorted((k for k in normal if k == orig or k.startswith(orig + "-")), key=lambda k: k != orig)
                pick = (orig, normal[same[0]], True) if same else (orig, auto[orig + "-orig"], False)
            elif normal:
                first = next(iter(normal))
                pick = (first.split("-")[0], normal[first], True)
        if not pick:
            return None
        name, formats, manual = pick
        if self.params.get("writesubtitles") or self.params.get("writeautomaticsub"):
            self.to_screen(f"[info] {video_id}: subtítulos «{name}» "
                           f"({'del autor' if manual else 'automáticos de YouTube'})")
        return super().process_subtitles(video_id, {name: formats} if manual else None,
                                         None if manual else {name: formats})


class Registro:
    """Recibe los mensajes de yt-dlp y los manda al registro del panel."""

    def __init__(self, trabajo: Trabajo) -> None:
        self.t = trabajo
        self.errores: list[str] = []

    def debug(self, msg: str) -> None:
        if msg.startswith("[download]") and "%" in msg:
            return  # el progreso ya se ve en la barra
        if not msg.startswith("[debug]"):
            self.t.log(msg)

    def info(self, msg: str) -> None:
        self.debug(msg)

    def warning(self, msg: str) -> None:
        self.t.log(f"Aviso: {msg}")

    def error(self, msg: str) -> None:
        self.errores.append(msg)
        self.t.log(f"✖ {msg}")


# --------------------------------------------------------------------------- copia segura al NAS
#
# yt-dlp deja cada vídeo terminado en LISTOS (disco del Mint) y desde ahí lo copiamos nosotros
# al destino. El disco del router corta a veces la conexión al copiar archivos grandes
# ("Software caused connection abort", "Error -32"): así se comprueba que la copia llegó entera
# y se reintenta, y lo que no se pueda copiar se queda en el Mint y se reintenta en la próxima.

LISTOS = TEMP_DIR / "terminados"
_INTERMEDIOS = re.compile(r"(\.part|\.ytdl|\.temp|\.copiando|-Frag\d+)$|\.f\d+(-\d+)?\.\w+$|\.temp\.\w+$")


def _es_intermedio(nombre: str) -> bool:
    return bool(_INTERMEDIOS.search(nombre))


# El disco del router rechaza los nombres con emojis ("Invalid argument"): se quitan al copiar.
# Los emojis están casi todos por encima de U+FFFF; acentos, eñes, «：» y «｜» se conservan.
_EMOJIS = re.compile("[\U00010000-\U0010FFFF]")
_RESTOS_EMOJI = re.compile("[\u200d\ufe0e\ufe0f]")  # uniones y variantes que acompañan a un emoji


def nombre_destino(rel: Path) -> Path:
    """La misma ruta relativa, sin emojis. Los nombres que no los llevan no se tocan."""
    def limpiar(parte: str) -> str:
        if not _EMOJIS.search(parte):
            return parte
        parte = _RESTOS_EMOJI.sub("", _EMOJIS.sub(" ", parte))
        parte = re.sub(r"\s+", " ", parte)
        return re.sub(r" (?=\.)", "", parte).strip() or "_"
    return Path(*(limpiar(x) for x in rel.parts))


BLOQUE = 4 * 1024 * 1024          # se escribe en trozos de 4 MB
GUARDAR_CADA = 64 * 1024 * 1024   # y se obliga al disco de red a guardarlo cada 64 MB


def iguales(a: Path, b: Path) -> bool:
    """¿Mismo tamaño y mismo contenido, byte a byte? Lee `b` del disco de red, no de la caché."""
    try:
        if a.stat().st_size != b.stat().st_size:
            return False
        with open(a, "rb") as fa, open(b, "rb") as fb:
            try:
                os.posix_fadvise(fb.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)  # olvida la caché local
            except (AttributeError, OSError):
                pass
            while True:
                x, y = fa.read(BLOQUE), fb.read(BLOQUE)
                if x != y:
                    return False
                if not x:
                    return True
    except OSError:
        return False


def _copiar_por_trozos(origen: Path, tmp: Path, desde: int, t: Trabajo | None) -> int:
    """Copia desde el byte `desde`, guardando cada 64 MB. Devuelve hasta dónde quedó guardado."""
    total = origen.stat().st_size
    guardado = desde
    with open(origen, "rb") as fi, open(tmp, "r+b" if tmp.exists() else "wb") as fo:
        fo.truncate(desde)
        fi.seek(desde)
        fo.seek(desde)
        pendiente = 0
        while True:
            trozo = fi.read(BLOQUE)
            if not trozo:
                break
            fo.write(trozo)
            pendiente += len(trozo)
            if pendiente >= GUARDAR_CADA:
                fo.flush()
                os.fsync(fo.fileno())
                guardado, pendiente = fo.tell(), 0
                if t and total:
                    t.poner(estado=f"Copiando «{origen.name[:60]}» al destino: {guardado * 100 // total}%")
        fo.flush()
        os.fsync(fo.fileno())
        guardado = fo.tell()
    return guardado


def mover_seguro(origen: Path, destino: Path, t: Trabajo | None = None, intentos: int = 4) -> bool:
    """Copia `origen` a `destino` por trozos, comprueba byte a byte y solo entonces borra el original.

    Si la conexión se corta, sigue desde lo último que quedó guardado.
    """
    tmp = destino.with_name(destino.name + ".copiando")
    guardado = 0
    for intento in range(1, intentos + 1):
        try:
            if destino.exists() and iguales(origen, destino):
                origen.unlink()  # ya estaba copiado y entero
                tmp.unlink(missing_ok=True)
                return True
            destino.parent.mkdir(parents=True, exist_ok=True)
            guardado = _copiar_por_trozos(origen, tmp, guardado, t)
            if t:
                t.poner(estado=f"Comprobando «{origen.name[:60]}» en el destino…")
            if not iguales(origen, tmp):
                guardado = 0  # algo llegó mal: se copia entero otra vez
                raise OSError("la copia no coincide con el original")
            os.replace(tmp, destino)
            origen.unlink()
            return True
        except OSError as exc:
            if t:
                t.log(f"Aviso: no se pudo copiar «{destino.name}» al destino ({exc.strerror or exc}); "
                      + (f"reintento {intento + 1} de {intentos} en {10 * intento} s…" if intento < intentos
                         else "se queda en el Mint y se reintentará en la próxima descarga."))
            if intento < intentos:
                time.sleep(10 * intento)
    try:
        tmp.unlink(missing_ok=True)
    except OSError:
        pass
    return False


def _mover_hermanos(principal: Path, dest: Path, t: Trabajo) -> None:
    """Mueve el vídeo y sus compañeros (.es.srt, .jpg, .description) de LISTOS al destino."""
    try:
        rel_dir = principal.parent.relative_to(LISTOS)
    except ValueError:
        return  # ya está en otro sitio
    base = principal.stem
    for f in sorted(principal.parent.glob("*")):
        if f.is_file() and f.name.startswith(base) and not _es_intermedio(f.name):
            final = dest / nombre_destino(rel_dir / f.name)
            if mover_seguro(f, final, t):
                t.log(f"✔ Guardado: {final}")


def recuperar_pendientes(t: Trabajo, dest: Path) -> tuple[int, int]:
    """Copia al destino lo que se quedó en el Mint en descargas anteriores. Devuelve (copiados, fallidos)."""
    pendientes = []
    for raiz in (LISTOS, TEMP_DIR):
        if raiz.is_dir():
            for f in raiz.rglob("*"):
                if f.is_file() and not _es_intermedio(f.name) and (raiz == LISTOS or LISTOS not in f.parents):
                    pendientes.append((raiz, f))
    if not pendientes:
        return 0, 0
    t.log(f"Copiando al destino {len(pendientes)} archivo(s) que se quedaron en el Mint en una descarga anterior…")
    bien = mal = 0
    for raiz, f in pendientes:
        if mover_seguro(f, dest / nombre_destino(f.relative_to(raiz)), t, intentos=2):
            bien += 1
        else:
            mal += 1
    for raiz in (LISTOS, TEMP_DIR):  # quita carpetas vacías
        for d in sorted((p for p in raiz.rglob("*") if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
            try:
                d.rmdir()
            except OSError:
                pass
    if bien:
        t.log(f"✔ {bien} archivo(s) recuperados.")
    return bien, mal


def _item_label(info: dict) -> str:
    title = info.get("title") or "?"
    idx, total = info.get("playlist_index"), info.get("n_entries") or info.get("playlist_count")
    return f"[{idx}/{total}] {title}" if idx and total else title


def _build_opts(t: Trabajo, dest: Path, height: int | None, whole_list: bool, subs: bool,
                audio: bool = False) -> dict:
    if audio:
        subs = False
    sort = ["vcodec:h264", "ext:mp4:m4a"]
    if height:
        sort.insert(0, f"res:{height}")
    has_ffmpeg = bool(shutil.which("ffmpeg"))
    subs_opts = {
        # Subtítulos: quedan como "Vídeo.es.srt" al lado del MP4 (Plex los reconoce) y dentro del MP4.
        "writesubtitles": True,
        "writeautomaticsub": True,
        "subtitleslangs": ["all"],  # SubsYDL ya deja solo uno
        "subtitlesformat": "srt/vtt/best",
        "sleep_interval_subtitles": 2,  # YouTube corta (error 429) si se piden muy seguidos
    } if subs else {}
    subs_pps = [
        {"key": "FFmpegSubtitlesConvertor", "format": "srt", "when": "before_dl"},
        {"key": "FFmpegEmbedSubtitle", "already_have_subtitle": True},
    ] if subs and has_ffmpeg else []

    reanudado = {"avisado": False}
    def hook(d: dict) -> None:
        if t.cancelado:
            raise DownloadCancelled()
        info = d.get("info_dict") or {}
        if d["status"] == "downloading":
            # Si el primer aviso ya trae bytes, yt-dlp está continuando
            # un .part anterior: se dice en el estado, no se empieza de cero.
            if not reanudado["avisado"] and (d.get("downloaded_bytes") or 0) > 1024 * 1024:
                reanudado["avisado"] = True
                t.log("Reanudando la descarga donde iba (archivo parcial conservado).")
            total = d.get("total_bytes") or d.get("total_bytes_estimate")
            pct = d["downloaded_bytes"] * 100 / total if total else 0
            speed = (d.get("_speed_str") or "").strip()
            eta = (d.get("_eta_str") or "").strip()
            t.poner(progreso=pct, etiqueta=_item_label(info),
                    estado=f"{pct:5.1f}%  ·  {speed}  ·  quedan {eta}")
        elif d["status"] == "finished":
            t.poner(progreso=100, etiqueta=_item_label(info), estado="Procesando…")

    opts = {
        **subs_opts,
        "format": "bv*+ba/b" if has_ffmpeg else "b",
        "format_sort": sort,
        "merge_output_format": "mp4",
        # Vídeo y audio se bajan y unen en una carpeta temporal del Mint; cuando el MP4 está
        # terminado se copia al destino con mover_seguro (comprueba y reintenta).
        "paths": {"home": str(LISTOS), "temp": str(TEMP_DIR)},
        "outtmpl": {"default": PLANTILLA_CANAL, "pl_thumbnail": ""},
        # Nombres válidos también en Windows / Samba (el NAS se ve desde los dos sitios)
        "windowsfilenames": True,
        "writethumbnail": has_ffmpeg,
        "postprocessors": subs_pps + [
            {"key": "FFmpegThumbnailsConvertor", "format": "jpg", "when": "before_dl"},
            {"key": "FFmpegMetadata", "add_metadata": True, "add_chapters": True},
            # Además de incrustarla, deja la .jpg al lado (Plex y la app de la tele la usan)
            {"key": "EmbedThumbnail", "already_have_thumbnail": True},
        ] if has_ffmpeg else [],
        "writedescription": True,
        "noplaylist": not whole_list,
        # Con subtítulos tiene que ser True: con "only_download", si YouTube no da los
        # subtítulos (error 429) tampoco baja el vídeo.
        "ignoreerrors": True if subs else "only_download",
        # Reanudación: conservar el .part y seguir donde iba si se corta
        # la red o se reinicia el panel; reintentos de fragmentos y red.
        "continuedl": True,
        "retries": 10,
        "fragment_retries": 10,
        "file_access_retries": 5,
        "logger": Registro(t),
        "progress_hooks": [hook],
        "post_hooks": [lambda path: _mover_hermanos(Path(path), dest, t)],
        "noprogress": True,
        "js_runtimes": {r: {} for r in ("deno", "node") if shutil.which(r)} or {"deno": {}},
        **ytopts.comunes(),  # IPv4, ruta de Deno y cookies si las hay (ver ytopts.py)
    }
    if audio:
        # Solo el sonido, en MP3 con la carátula dentro (sin subtítulos ni descripción).
        opts.update({
            "format": "bestaudio/best",
            "outtmpl": {"default": PLANTILLA_AUDIO, "pl_thumbnail": ""},
            "writedescription": False,
            "writethumbnail": has_ffmpeg,
            "postprocessors": [
                {"key": "FFmpegExtractAudio", "preferredcodec": "mp3", "preferredquality": "192"},
                {"key": "FFmpegMetadata", "add_metadata": True},
                {"key": "EmbedThumbnail"},
            ] if has_ffmpeg else [],
        })
        opts.pop("merge_output_format", None)
        opts.pop("format_sort", None)
    return opts


def _flatten(ydl, info: dict) -> list[dict]:
    """Entradas de vídeo de una lista; si alguna es otra lista (pestaña de canal), la abre."""
    out = []
    for e in info.get("entries") or []:
        if not e:
            continue
        if e.get("_type") == "playlist" or (e.get("_type") == "url" and e.get("ie_key") == "YoutubeTab"):
            sub = e if e.get("_type") == "playlist" else ydl.extract_info(e["url"], download=False)
            out += _flatten(ydl, sub or {})
        else:
            out.append(e)
    return out


def descargar(t: Trabajo, url: str, carpeta: str, calidad: str, lista_completa: bool,
              subtitulos: bool, audio: bool = False, preguntar: bool = True) -> str:
    """`audio`: solo MP3. `preguntar`: False si nadie puede elegir vídeos en la página
    (pedido desde la tele): se bajan todos, hasta MAX_SIN_ELEGIR."""
    dest = Path(carpeta).expanduser()
    problema = problema_escritura(dest)
    if problema:
        return f"No puedo usar la carpeta {dest}: {problema}"
    TEMP_DIR.mkdir(parents=True, exist_ok=True)
    LISTOS.mkdir(parents=True, exist_ok=True)
    for aviso in avisos_herramientas():
        t.log(f"Aviso: {aviso}")
    recuperar_pendientes(t, dest)

    t.log(f"\n=== {url}")
    t.poner(progreso=None, etiqueta="", estado="Obteniendo la lista de vídeos…")
    opts = _build_opts(t, dest, CALIDADES.get(calidad), lista_completa, subtitulos, audio)
    targets = [url]
    try:
        with SubsYDL({**opts, "progress_hooks": [], "postprocessors": [],
                      "extract_flat": "in_playlist"}) as ydl:
            first = ydl.extract_info(url, download=False) or {}
            is_list = first.get("_type") == "playlist"
            is_channel = is_list and first.get("id") in (first.get("channel_id"), first.get("uploader_id"))
            entries = _flatten(ydl, first) if is_list else []
        t.comprobar()

        if is_list:
            nombre = first.get("channel") if is_channel else first.get("title")
            if is_channel:
                t.log(f"Canal: {nombre or first.get('title')}")
            else:
                if not audio:
                    opts["outtmpl"] = {"default": PLANTILLA_LISTA, "pl_thumbnail": ""}
                t.log(f"Lista: {nombre}")
            t.log(f"{len(entries)} vídeos encontrados.")
            if not entries:
                return "No hay vídeos que descargar en ese enlace."

            chosen = list(range(1, len(entries) + 1))
            if not preguntar and len(entries) > MAX_SIN_ELEGIR:
                t.log(f"Pedido desde la tele: se bajan los {MAX_SIN_ELEGIR} primeros de {len(entries)}.")
                chosen = chosen[:MAX_SIN_ELEGIR]
            elif preguntar and len(entries) > MAX_SIN_PREGUNTAR:
                t.poner(estado="Elige qué vídeos descargar…")
                chosen = t.preguntar({
                    "tipo": "videos",
                    "titulo": nombre or "",
                    "items": [{"n": i,
                               "titulo": e.get("title") or f"(privado o no disponible) {e.get('id', '')}",
                               "duracion": fmt_duration(e.get("duration"))}
                              for i, e in enumerate(entries, start=1)],
                })
                t.comprobar()
                chosen = sorted({int(n) for n in chosen or [] if 1 <= int(n) <= len(entries)})
                if not chosen:
                    return "Cancelado: no se eligió ningún vídeo."
                t.log(f"Se descargarán {len(chosen)} de {len(entries)}.")
            if is_channel:
                # En un canal el nombre sale del propio vídeo: se bajan uno a uno
                targets = [entries[i - 1].get("url") or entries[i - 1]["id"] for i in chosen]
            elif len(chosen) < len(entries):
                # En una lista se mantiene el número de episodio original
                opts["playlist_items"] = ",".join(map(str, chosen))

        t.poner(progreso=0, estado="Descargando…")
        with SubsYDL(opts) as ydl:
            code = ydl.download(targets)
    except DownloadCancelled:
        return "Cancelado."
    if t.cancelado:
        return "Cancelado."
    _, sin_copiar = recuperar_pendientes(t, dest)
    if sin_copiar:
        return (f"Terminado con errores: {sin_copiar} archivo(s) no se pudieron copiar al destino "
                "y se quedan en el Mint; se reintentará en la próxima descarga.")
    errores = opts["logger"].errores
    if code and errores and all("Errno" in e for e in errores):
        code = 0  # eran fallos de copia al disco de red y ya están resueltos
    if code:
        return "Terminado con errores (mira el registro)."
    t.poner(progreso=100)
    return "¡Descarga terminada!"


# --------------------------------------------------------------------------- cola


class ColaYouTube:
    """Enlaces pendientes: se descargan uno detrás de otro con el mismo Trabajo.

    La cola se guarda en cola_youtube.json, así que sobrevive a un reinicio del panel
    (lo que se estaba bajando vuelve a la cola y yt-dlp lo continúa).
    """

    def __init__(self, trabajo: Trabajo, archivo: Path) -> None:
        import json
        import threading
        self._json = json
        self.t = trabajo
        self.archivo = archivo
        self._lock = threading.Lock()
        self.items: list[dict] = []
        self.en_curso: str | None = None   # id del ítem que tiene el Trabajo ocupado
        try:
            self.items = json.loads(archivo.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            self.items = []
        for item in self.items:
            if item.get("estado") == "descargando":
                item["estado"] = "en cola"
        threading.Thread(target=self._bucle, daemon=True, name="cola-youtube").start()

    def _guardar(self) -> None:
        tmp = self.archivo.with_suffix(".tmp")
        tmp.write_text(self._json.dumps(self.items, ensure_ascii=False, indent=1), encoding="utf-8")
        tmp.replace(self.archivo)

    def anadir(self, urls: list[str], carpeta: str, calidad: str, lista_completa: bool, subtitulos: bool,
               **extra) -> int:
        self.anadir_ids(urls, carpeta, calidad, lista_completa, subtitulos, **extra)
        return len(urls)

    def anadir_ids(self, urls: list[str], carpeta: str, calidad: str, lista_completa: bool,
                   subtitulos: bool, audio: bool = False, preguntar: bool = True, origen: str = "web",
                   titulo: str = "") -> list[str]:
        """Como anadir, pero devuelve los ids. `origen`: "web" o "tele" (la app del Apple TV)."""
        import time
        ids = []
        with self._lock:
            for n, url in enumerate(urls):
                ident = f"{time.time():.6f}-{n}"
                self.items.append({
                    "id": ident, "url": url, "carpeta": carpeta, "calidad": calidad,
                    "lista_completa": lista_completa, "subtitulos": subtitulos,
                    "audio": audio, "preguntar": preguntar, "origen": origen, "titulo": titulo,
                    "estado": "en cola", "resultado": "",
                })
                ids.append(ident)
            self._guardar()
        return ids

    def buscar(self, ident: str) -> dict | None:
        with self._lock:
            return next((dict(i) for i in self.items if i["id"] == ident), None)

    def quitar(self, ident: str) -> bool:
        with self._lock:
            for item in self.items:
                if item["id"] == ident:
                    if self.en_curso == ident and self.t.corriendo:
                        self.t.cancelar()  # al terminar se marcará como cancelado
                    else:
                        self.items.remove(item)
                        if self.en_curso == ident:
                            self.en_curso = None
                        self._guardar()
                    return True
        return False

    def limpiar(self) -> None:
        with self._lock:
            self.items = [i for i in self.items if i["estado"] in ("en cola", "descargando")]
            self._guardar()

    def pendientes(self) -> int:
        return sum(i["estado"] in ("en cola", "descargando") for i in self.items)

    def _bucle(self) -> None:
        import time
        while True:
            time.sleep(1)
            if self.t.corriendo:
                continue
            with self._lock:
                item = next((i for i in self.items if i["estado"] == "en cola"), None)
                if item is None:
                    continue
                item["estado"] = "descargando"
                self.en_curso = item["id"]
                self._guardar()

            def terminar(final: str, item=item) -> None:
                with self._lock:
                    if self.en_curso == item["id"]:
                        self.en_curso = None
                    item["resultado"] = final
                    intentos = int(item.get("intentos") or 0)
                    if ("cancel" not in final.lower()
                            and not final.startswith("¡Descarga terminada")
                            and not final.startswith("No puedo")
                            and not final.startswith("No hay vídeos")
                            and intentos < 3):
                        # Se cortó (red, reinicio…): vuelve a la cola y
                        # yt-dlp continúa el .part donde iba.
                        item["intentos"] = intentos + 1
                        item["estado"] = "en cola"
                        item["resultado"] = (f"Se cortó; reanudando donde iba "
                                             f"(intento {intentos + 2} de 4)…")
                        self._guardar()
                        return
                    if "cancel" in final.lower():
                        item["estado"] = "cancelado"
                    elif final.startswith("¡Descarga terminada"):
                        item["estado"] = "hecho"
                    else:
                        item["estado"] = "error"
                    self._guardar()

            if not self.t.iniciar(
                    lambda t, i=item: descargar(t, i["url"], i["carpeta"], i["calidad"],
                                                i["lista_completa"], i["subtitulos"],
                                                bool(i.get("audio")), i.get("preguntar", True)),
                    resumen=("📺 " if item.get("origen") == "tele" else "") + (item.get("titulo") or item["url"]),
                    al_terminar=terminar):
                # otro trabajo se ha adelantado: el ítem vuelve a la cola y se reintenta
                with self._lock:
                    item["estado"] = "en cola"
                    self.en_curso = None
                    self._guardar()
