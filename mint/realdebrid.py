"""Real-Debrid: descarga los archivos de tus torrents de Real-Debrid al NAS (versión Linux).

La lógica (nombres para Plex, identificación de películas en TMDB/IMDb, metadatos, descargas
reanudables) es la de RealDebridDownloader.pyw de Windows, sin la ventana Tkinter.
Al final está GestorRD, que lleva la cola de descargas para el panel web.
"""
import difflib
import json
import os
import re
import shutil
import string
import subprocess
import tempfile
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from xml.sax.saxutils import escape as xml_escape

API = "https://api.real-debrid.com/rest/1.0"
UA = "RDDownloader/1.0"
VIDEO_EXT = (".mkv", ".mp4", ".avi", ".m4v", ".mov", ".wmv", ".ts", ".iso")
CHUNK = 1024 * 1024
NO_WINDOW = 0  # en Windows ocultaba la consola de mkvpropedit/ffmpeg; en Linux no hace falta



def human(n):
    if n is None:
        return "?"
    n = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.2f} {unit}"
        n /= 1024


def safe_name(name):
    name = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", name or "").strip().rstrip(".")
    return name or "archivo"


def folder_name(torrent_name):
    base = torrent_name
    if base.lower().endswith(VIDEO_EXT):
        base = os.path.splitext(base)[0]
    return safe_name(base)


# ----------------------------------------------------------------- nombres Plex
SUB_EXT = (".srt", ".ass", ".ssa", ".sub", ".idx", ".vtt")
MEDIA_EXT = VIDEO_EXT + SUB_EXT
LANGS = {"es", "spa", "esp", "en", "eng", "fr", "fre", "fra", "it", "ita", "de", "ger", "deu",
         "pt", "por", "ca", "cat", "lat", "ja", "jpn"}
JUNK_RE = re.compile(
    r"(?i)(?<![a-z0-9])(?:2160p|1080[pi]|720p|576p|480p|4k|uhd|hdr(?:10)?|bluray|blu-ray|bdrip|brrip|"
    r"bdremux|remux|web-?dl|web-?rip|webrip|hdtv|hdrip|dvdrip|dvdscr|xvid|divx|x264|x265|"
    r"h\.?26[45]|hevc|aac|ac3|eac3|dts(?:-hd)?|truehd|ddp?5|atmos|10bit|proper|repack|"
    r"unrated|remastered|castellano|spanish|español|latino|vose|microhd|"
    r"screener|amzn|dsnp|hmax|atvp|temporada)(?![a-z0-9])")
EP_SE_RE = re.compile(
    r"(?i)(?<![a-z0-9])S(\d{1,2})[ ._-]?E(\d{1,3})(?:-?E(\d{1,3})|-(\d{1,3})(?!\d))?(?!\d)")
EP_X_RE = re.compile(r"(?i)(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?!\d)")
EP_CAP_RE = re.compile(r"(?i)(?<![a-z])Cap[ií]?(?:tulo)?\.?\s*(\d{3,4})(?:[_-](\d{3,4}))?")
SEASON_RE = re.compile(r"(?i)(?<![a-z0-9])(?:S\d{1,2}(?![a-z0-9])|(?:season|temporada)\s*\d{1,2}(?!\d))")
YEAR_RE =re.compile(r"(?<!\d)(19[2-9]\d|20[0-3]\d)(?!\d)")
JUNK_EXT = (".nfo", ".txt", ".url", ".jpg", ".jpeg", ".png", ".exe", ".html", ".htm", ".lnk", ".sfv", ".md5")
CLAIMED = set()
CLAIM_LOCK = threading.Lock()


def parse_release(name):
    """De un nombre tipo 'The.Show.2005.S01E02.1080p.WEB-DL' saca título, año, temporada y episodios."""
    s = re.sub(r"(?i)www\.[^\s\[\]()]+", " ", name or "")
    s = re.sub(r"^\s*(?:\[[^\]]*\]\s*)+", "", s)          # etiquetas al inicio: [Grupo]
    s = re.sub(r"[._]", " ", s) if " " not in s.strip() else s.replace("_", " ")

    season, eps, cuts = None, [], [len(s)]
    m = EP_SE_RE.search(s)
    if m:
        season, first = int(m.group(1)), int(m.group(2))
        last = m.group(3) or m.group(4)
        eps = [first] + ([int(last)] if last and int(last) > first else [])
    else:
        m = EP_X_RE.search(s)
        if m:
            season, eps = int(m.group(1)), [int(m.group(2))]
        else:
            m = EP_CAP_RE.search(s)
            if m:
                n = int(m.group(1))
                season, eps = n // 100, [n % 100]
                if m.group(2) and int(m.group(2)) % 100 > n % 100:
                    eps.append(int(m.group(2)) % 100)
    if m:
        cuts.append(m.start())
    sm = SEASON_RE.search(s)               # packs de temporada: "Show.S03", "Show Season 2"
    if sm:
        cuts.append(sm.start())
    j = JUNK_RE.search(s)
    if j:
        cuts.append(j.start())
    if "[" in s:
        cuts.append(s.index("["))
    cut = min(cuts)
    year = None
    for y in YEAR_RE.finditer(s):          # el último año antes del corte (respeta "1917 (2019)")
        if 0 < y.start() <= cut:
            year = int(y.group(1))
            ycut = y.start()
    if year:
        cut = min(cut, ycut)
    title = re.sub(r"\s+", " ", s[:cut])
    title = re.sub(r"[\s\-–(\[{.,]+$", "", title).strip(" -.")
    if title and (title.islower() or title.isupper()):
        title = string.capwords(title)
    return {"title": title, "year": year, "season": season, "eps": eps}


def plex_target(kind, base, filename, torrent_name="", override="", movie=None):
    """Carpeta y nombre de archivo según la convención de Plex, o None si no se puede."""
    stem, ext = os.path.splitext(filename)
    ext = ext.lower()
    if kind not in ("pelis", "series") or ext not in MEDIA_EXT or "sample" in stem.lower():
        return None
    if kind == "pelis" and movie:
        lang = ""
        if ext in SUB_EXT:
            m = re.search(r"(?i)[ .]([a-z]{2,3})((?:[ .]forced)?)$", stem)
            if m and m.group(1).lower() in LANGS:
                lang = "." + m.group(1).lower() + (".forced" if m.group(2) else "")
        full = safe_name(f"{movie['title']} ({movie['year']})" if movie.get("year") else movie["title"])
        # {tmdb-123} / {imdb-tt123} en la carpeta: Plex la empareja sin posibilidad de error
        folder = f"{full} {{{movie['source']}-{movie['id']}}}"
        return os.path.join(base, folder), f"{full}{lang}{ext}"
    lang = ""
    if ext in SUB_EXT:
        m = re.search(r"(?i)[ .]([a-z]{2,3})((?:[ .]forced)?)$", stem)
        if m and m.group(1).lower() in LANGS:
            lang = "." + m.group(1).lower() + (".forced" if m.group(2) else "")
    f = parse_release(stem)
    t = parse_release(torrent_name) if torrent_name else {"title": "", "year": None, "season": None, "eps": []}
    o = parse_release(override) if override.strip() else None
    if o and not o["title"]:
        o = None
    title = (o and o["title"]) or f["title"] or t["title"]
    year = (o and o["year"]) or f["year"] or (t["year"] if not o or o["title"] == t["title"] else None)
    if not title:
        return None
    full = safe_name(f"{title} ({year})" if year else title)
    if kind == "series":
        if f["season"] is None:
            return None
        e = f["eps"]
        ep = f"S{f['season']:02d}E{e[0]:02d}" + (f"-E{e[-1]:02d}" if len(e) > 1 else "")
        return os.path.join(base, full, f"Season {f['season']:02d}"), f"{full} - {ep}{lang}{ext}"
    return os.path.join(base, full), f"{full}{lang}{ext}"


class RDError(Exception):
    pass


# ----------------------------------------------------------------- base de datos de películas
TMDB_API = "https://api.themoviedb.org/3"
TMDB_IMG = "https://image.tmdb.org/t/p/"


def find_tool(name):
    return shutil.which(name)  # en el Mint: sudo apt install mkvtoolnix ffmpeg


def http_get(url, headers=None, timeout=20):
    req = urllib.request.Request(url, headers={"User-Agent": UA, **(headers or {})})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def norm(s):
    s = unicodedata.normalize("NFKD", s or "")
    s = "".join(c for c in s if not unicodedata.combining(c)).lower()
    s = re.sub(r"^(the|el|la|los|las|le|les|il|der|die|das)\s+", "", s)
    return re.sub(r"[^a-z0-9]+", "", s.replace("&", "and"))


class MovieDB:
    """TMDB si hay API key (títulos en español, sinopsis, géneros…); si no, IMDb sin clave."""

    def __init__(self, tmdb_key=""):
        self.key = (tmdb_key or "").strip()

    @property
    def source(self):
        return "tmdb" if self.key else "imdb"

    def _tmdb(self, path, **params):
        params.setdefault("language", "es-ES")
        headers = {"accept": "application/json"}
        if self.key.startswith("eyJ"):            # token de lectura (v4)
            headers["Authorization"] = "Bearer " + self.key
        else:                                     # API key (v3)
            params["api_key"] = self.key
        try:
            return json.loads(http_get(f"{TMDB_API}{path}?{urllib.parse.urlencode(params)}", headers))
        except urllib.error.HTTPError as e:
            if e.code == 401:
                raise RDError("La clave de TMDB no es válida")
            raise RDError(f"TMDB {e.code}")
        except urllib.error.URLError as e:
            raise RDError(f"TMDB: {e.reason}")

    def search(self, title, year=None):
        if not title.strip():
            return []
        if self.key:
            res = self._tmdb("/search/movie", query=title, include_adult="false").get("results", [])
            if year and not any(str(year) == (r.get("release_date") or "")[:4] for r in res):
                res += self._tmdb("/search/movie", query=title, year=year).get("results", [])
            out, seen = [], set()
            for r in res:
                if r["id"] in seen:
                    continue
                seen.add(r["id"])
                y = (r.get("release_date") or "")[:4]
                out.append({"source": "tmdb", "id": str(r["id"]), "title": r.get("title") or "",
                            "original_title": r.get("original_title") or "", "year": int(y) if y.isdigit() else None,
                            "overview": r.get("overview") or "", "poster": r.get("poster_path") and TMDB_IMG + "w500" + r["poster_path"],
                            "popularity": r.get("popularity") or 0})
            return out
        q = re.sub(r"[^\w\s]", " ", title.lower(), flags=re.U).strip()
        q = urllib.parse.quote(re.sub(r"\s+", " ", q))
        first = (unicodedata.normalize("NFKD", title.strip().lower()) or "x")[0]
        first = first if first.isalnum() and first.isascii() else "x"
        try:
            data = json.loads(http_get(f"https://v3.sg.media-imdb.com/suggestion/{first}/{q}.json"))
        except Exception as e:
            raise RDError(f"IMDb: {e}")
        out = []
        for r in data.get("d", []):
            if r.get("qid") not in ("movie", "tvMovie", "video") or not str(r.get("id", "")).startswith("tt"):
                continue
            out.append({"source": "imdb", "id": r["id"], "title": r.get("l", ""), "original_title": "",
                        "year": r.get("y"), "overview": "Reparto: " + r.get("s", ""), "actors": r.get("s", ""),
                        "poster": (r.get("i") or {}).get("imageUrl"), "popularity": 0})
        return out

    def details(self, m):
        """Completa la ficha (sinopsis, géneros, director, reparto, fondo)."""
        m = dict(m)
        if m["source"] == "tmdb" and self.key:
            d = self._tmdb(f"/movie/{m['id']}", append_to_response="credits,external_ids")
            crew = d.get("credits", {}).get("crew", [])
            m.update({
                "title": d.get("title") or m["title"],
                "original_title": d.get("original_title") or "",
                "overview": d.get("overview") or "",
                "tagline": d.get("tagline") or "",
                "genres": [g["name"] for g in d.get("genres", [])],
                "director": ", ".join(c["name"] for c in crew if c.get("job") == "Director"),
                "actors": ", ".join(c["name"] for c in d.get("credits", {}).get("cast", [])[:8]),
                "studio": ", ".join(c["name"] for c in d.get("production_companies", [])[:2]),
                "date": d.get("release_date") or "",
                "imdb": (d.get("external_ids") or {}).get("imdb_id") or d.get("imdb_id") or "",
                "poster": d.get("poster_path") and TMDB_IMG + "original" + d["poster_path"],
                "fanart": d.get("backdrop_path") and TMDB_IMG + "original" + d["backdrop_path"],
            })
        elif m["source"] == "imdb":
            m["imdb"] = m["id"]
            m["overview"] = ""
        return m


def auto_pick(cands, title, year):
    """Devuelve la película si la coincidencia es clara; None si hay dudas."""
    nt = norm(title)
    if not nt:
        return None

    def sim(c):
        return max(difflib.SequenceMatcher(None, nt, norm(c["title"])).ratio(),
                   difflib.SequenceMatcher(None, nt, norm(c.get("original_title"))).ratio() if c.get("original_title") else 0)
    good = [c for c in cands if sim(c) >= 0.9]
    if year:
        exact = [c for c in good if c.get("year") == year]
        if len(exact) == 1:
            return exact[0]
        near = [c for c in good if c.get("year") and abs(c["year"] - year) <= 1]
        return near[0] if len(near) == 1 else None
    return good[0] if len(good) == 1 else None


def write_metadata(job, db, mkvpropedit, ffmpeg):
    """Carátula/fondo junto al archivo (assets locales de Plex) + etiquetas dentro del vídeo."""
    m = db.details(job.movie)
    folder = job.dest_dir
    done = []
    poster = os.path.join(folder, "poster.jpg")
    for key, fname in (("poster", "poster.jpg"), ("fanart", "fanart.jpg")):
        if m.get(key) and not os.path.exists(os.path.join(folder, fname)):
            try:
                data = http_get(m[key], timeout=60)
                with open(os.path.join(folder, fname), "wb") as f:
                    f.write(data)
                done.append(fname.split(".")[0])
            except Exception:
                pass
    year = str(m.get("year") or "")
    tags = {
        "TITLE": m["title"], "ORIGINAL_TITLE": m.get("original_title", ""),
        "DATE_RELEASED": m.get("date") or year, "GENRE": ", ".join(m.get("genres", [])),
        "DIRECTOR": m.get("director", ""), "ACTOR": m.get("actors", ""), "PRODUCTION_STUDIO": m.get("studio", ""),
        "SUMMARY": m.get("overview", ""), "DESCRIPTION": m.get("tagline", ""),
        "IMDB": m.get("imdb", ""), "TMDB": f"movie/{m['id']}" if m["source"] == "tmdb" else "",
    }
    tags = {k: v for k, v in tags.items() if v}
    ext = os.path.splitext(job.path)[1].lower()
    full_title = f"{m['title']} ({year})" if year else m["title"]
    if ext == ".mkv" and mkvpropedit:
        xml = ['<?xml version="1.0" encoding="UTF-8"?>', "<Tags><Tag><Targets><TargetTypeValue>50</TargetTypeValue></Targets>"]
        for k, v in tags.items():
            xml.append(f"<Simple><Name>{k}</Name><String>{xml_escape(v)}</String></Simple>")
        xml.append("</Tag></Tags>")
        tmp = os.path.join(tempfile.gettempdir(), f"rdtags_{job.iid}.xml")
        with open(tmp, "w", encoding="utf-8") as f:
            f.write("\n".join(xml))
        cmd = [mkvpropedit, job.path, "--edit", "info", "--set", f"title={full_title}", "--tags", f"global:{tmp}"]
        if os.path.exists(poster):
            cmd += ["--attachment-name", "cover.jpg", "--attachment-mime-type", "image/jpeg", "--add-attachment", poster]
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, creationflags=NO_WINDOW)
        finally:
            try:
                os.remove(tmp)
            except OSError:
                pass
        if r.returncode not in (0, 1):            # 1 = avisos
            raise RDError("mkvpropedit: " + (r.stdout or r.stderr).strip().splitlines()[-1])
        done.append("etiquetas")
    elif ext in (".mp4", ".m4v", ".mov") and ffmpeg:
        out = job.path + ".tmp" + ext
        meta = {"title": full_title, "date": tags.get("DATE_RELEASED", ""), "genre": tags.get("GENRE", ""),
                "description": tags.get("SUMMARY", ""), "synopsis": tags.get("SUMMARY", ""),
                "artist": tags.get("DIRECTOR", ""), "comment": tags.get("IMDB", "")}
        cmd = [ffmpeg, "-y", "-v", "error", "-i", job.path, "-map", "0", "-c", "copy"]
        for k, v in meta.items():
            if v:
                cmd += ["-metadata", f"{k}={v}"]
        r = subprocess.run(cmd + [out], capture_output=True, text=True, creationflags=NO_WINDOW)
        if r.returncode != 0:
            if os.path.exists(out):
                os.remove(out)
            raise RDError("ffmpeg: " + r.stderr.strip()[-200:])
        os.replace(out, job.path)
        done.append("etiquetas")
    return done


class RD:
    def __init__(self, token):
        self.token = token.strip()

    def _req(self, method, path, data=None, params=None):
        url = API + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        body = urllib.parse.urlencode(data).encode() if data is not None else None
        req = urllib.request.Request(url, data=body, method=method, headers={
            "Authorization": "Bearer " + self.token, "User-Agent": UA})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                raw = r.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            try:
                msg = json.loads(e.read()).get("error", e.reason)
            except Exception:
                msg = e.reason
            if e.code == 401:
                msg = "Token incorrecto o caducado"
            raise RDError(f"{e.code}: {msg}")
        except urllib.error.URLError as e:
            raise RDError(f"Error de conexión: {e.reason}")

    def user(self):
        return self._req("GET", "/user")

    def torrents(self):
        out, page = [], 1
        while True:
            chunk = self._req("GET", "/torrents", params={"page": page, "limit": 100}) or []
            out += chunk
            if len(chunk) < 100:
                return out
            page += 1

    def torrent_info(self, tid):
        return self._req("GET", "/torrents/info/" + tid)

    def unrestrict(self, link):
        return self._req("POST", "/unrestrict/link", data={"link": link})


# ----------------------------------------------------------------- descargas
class Job:
    _n = 0

    def __init__(self, link, dest_dir, label, kind="otra", base="", torrent_name="", plex=False, override="",
                 movie=None):
        Job._n += 1
        self.movie = movie
        self.iid = f"job{Job._n}"
        self.link = link
        self.dest_dir = dest_dir
        self.name = label
        self.kind = kind
        self.base = base
        self.torrent_name = torrent_name
        self.plex = plex
        self.override = override
        self.claim = None
        self.size = None
        self.done = 0
        self.speed = 0.0
        self.state = "queued"   # queued, running, done, error, paused
        self.msg = "En cola"
        self.stop = False
        self.path = None


def _remote_size(url):
    """Tamaño del archivo según el enlace (HEAD). None si el servidor no lo dice."""
    try:
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=20) as r:
            cl = (r.headers.get("Content-Length") or "").strip()
            return int(cl) if cl.isdigit() else None
    except (urllib.error.URLError, OSError, ValueError):
        return None


def run_job(rd, job, db=None, mkvpropedit=None, ffmpeg=None):
    try:
        job.msg = "Generando enlace…"
        info = rd.unrestrict(job.link)
        url = info["download"]
        original = safe_name(info.get("filename") or job.name)
        job.name = original
        job.size = info.get("filesize") or None
        if job.plex:
            target = plex_target(job.kind, job.base, original, job.torrent_name, job.override, job.movie)
            if target:
                key = os.path.normcase(os.path.join(*target))
                with CLAIM_LOCK:   # dos archivos distintos no pueden acabar con el mismo nombre
                    if key in CLAIMED and job.claim != key:
                        target = None
                    else:
                        CLAIMED.add(key)
                        job.claim = key
            if target:
                job.dest_dir, job.name = target
            elif job.kind in ("pelis", "series"):
                stem, ext = os.path.splitext(original)
                if ext.lower() in JUNK_EXT or "sample" in stem.lower():
                    job.state, job.msg = "done", "Omitido (no es vídeo)"
                    return
        renamed = job.name != original
        os.makedirs(job.dest_dir, exist_ok=True)
        path = os.path.join(job.dest_dir, job.name)
        job.path = path
        part = path + ".part"

        if os.path.exists(path):
            actual = os.path.getsize(path)
            esperado = job.size or _remote_size(url)
            if esperado and actual == esperado:
                job.size = esperado
                job.done = actual
                job.state, job.msg = "done", "Ya existía"
                return
            if not esperado:
                # sin tamaño de referencia no se puede comprobar: no se da por buena la copia
                job.msg = "No puedo comprobar el archivo que ya existe: lo vuelvo a bajar"

        attempts = 0
        while True:
            try:
                _download(url, part, job)
                break
            except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
                if job.stop:
                    raise
                attempts += 1
                if attempts >= 5:
                    raise RDError(f"Fallo de red: {e}")
                job.msg = f"Reintentando ({attempts}/5)…"
                time.sleep(3 * attempts)

        if job.stop:
            job.state, job.msg = "paused", "Pausado"
            return
        os.replace(part, path)
        job.speed = 0
        job.msg = "Completado · renombrado para Plex" if renamed else "Completado"
        if renamed and job.movie and db and os.path.splitext(path)[1].lower() in VIDEO_EXT:
            job.msg = "Añadiendo metadatos…"
            try:
                extra = write_metadata(job, db, mkvpropedit, ffmpeg)
                job.msg = "Completado · Plex · " + (" + ".join(extra) if extra else "sin metadatos")
            except Exception as e:
                job.msg = f"Completado · metadatos fallaron: {e}"
        job.state = "done"
    except Exception as e:
        if job.stop:
            job.state, job.msg = "paused", "Pausado"
        else:
            job.state, job.msg = "error", f"Error: {e}"
        job.speed = 0


def _download(url, part, job):
    start = os.path.getsize(part) if os.path.exists(part) else 0
    if job.size and start >= job.size:
        job.done = start
        return
    headers = {"User-Agent": UA}
    if start:
        headers["Range"] = f"bytes={start}-"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as r:
        if start and r.status != 206:      # el servidor no admite reanudar
            start = 0
        if not job.size:
            cl = r.headers.get("Content-Length")
            if cl:
                job.size = int(cl) + start
        job.done = start
        job.msg = "Descargando" if not start else "Reanudando"
        t0, b0 = time.time(), job.done
        with open(part, "ab" if start else "wb") as f:
            while True:
                if job.stop:
                    return
                buf = r.read(CHUNK)
                if not buf:
                    break
                f.write(buf)
                job.done += len(buf)
                now = time.time()
                if now - t0 >= 1:
                    job.speed = (job.done - b0) / (now - t0)
                    t0, b0 = now, job.done
                    job.msg = "Descargando"
    if job.size and job.done < job.size:
        raise ConnectionError("Descarga incompleta")



# ================================================================= gestor para el panel web

ESTADOS = {"queued": "en cola", "running": "descargando", "done": "hecho", "error": "error", "paused": "pausado"}


class GestorRD:
    """Cola de descargas de Real-Debrid, identificación de películas y lista de torrents.

    `conf()` devuelve la sección "realdebrid" de los ajustes (token, carpetas, opciones).
    `al_terminar(tipo, que, detalle, resultado)` apunta cada archivo terminado en el historial.
    La cola se guarda en `archivo`: si el panel se reinicia, las descargas siguen (se reanudan
    desde el .part).
    """

    def __init__(self, archivo, conf, al_terminar=None):
        self.archivo = archivo
        self.conf = conf
        self.al_terminar = al_terminar
        self.lock = threading.RLock()
        self.jobs: list[Job] = []
        self.torrents: dict = {}
        self.usuario: dict | None = None
        self.error_cuenta = ""
        self.cargando = False
        self.pendientes: list[dict] = []   # películas que hay que identificar a mano
        self.identificando: list[dict] = []
        self._ident_evento = threading.Event()
        self._antes: dict[str, str] = {}
        self.mkvpropedit = find_tool("mkvpropedit")
        self.ffmpeg = find_tool("ffmpeg")
        self._cargar_cola()
        threading.Thread(target=self._bucle, daemon=True, name="rd-cola").start()
        threading.Thread(target=self._identificador, daemon=True, name="rd-ident").start()

    # ------------------------------------------------------------ utilidades
    def rd(self) -> RD:
        token = (self.conf().get("token") or "").strip()
        if not token:
            raise RDError("Falta el API token de Real-Debrid (pestaña Real-Debrid → Cuenta).")
        return RD(token)

    def _db(self) -> MovieDB:
        return MovieDB(self.conf().get("tmdb_key") or "")

    def needs_ident(self) -> bool:
        c = self.conf()
        return c.get("destino") == "pelis" and c.get("plex") and c.get("identificar")

    def dest_dir(self, torrent_name: str | None = None) -> str:
        c = self.conf()
        base = (c.get(c.get("destino") or "pelis") or "").strip()
        if not base.startswith("/"):
            raise ValueError("Elige una carpeta de descarga (una ruta completa, empezando por /).")
        if torrent_name and c.get("subcarpeta"):
            return os.path.join(base, folder_name(torrent_name))
        return base

    def ocupado(self) -> bool:
        return any(j.state in ("queued", "running") for j in self.jobs) or bool(self.identificando)

    # ------------------------------------------------------------ persistencia de la cola
    def _guardar_cola(self) -> None:
        with self.lock:
            datos = [{
                "link": j.link, "dest": j.dest0, "label": j.label0, "kind": j.kind, "base": j.base,
                "torrent_name": j.torrent_name, "plex": j.plex, "override": j.override, "movie": j.movie,
                "state": j.state, "name": j.name, "msg": j.msg, "size": j.size, "done": j.done,
                "dest_final": j.dest_dir,
            } for j in self.jobs]
        tmp = str(self.archivo) + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(datos, f, ensure_ascii=False, indent=1)
        os.replace(tmp, self.archivo)

    def _cargar_cola(self) -> None:
        try:
            with open(self.archivo, encoding="utf-8") as f:
                datos = json.load(f)
        except (OSError, ValueError):
            return
        for d in datos:
            j = self._nuevo_job(d["link"], d["dest"], d["label"], d["kind"], d["base"], d["torrent_name"],
                                d["plex"], d["override"], d.get("movie"))
            j.state = "queued" if d["state"] in ("queued", "running") else d["state"]
            j.msg = {"queued": "En cola (reanudará)", "done": d.get("msg") or "Completado"}.get(j.state, d.get("msg") or "")
            if j.state == "done":
                j.name, j.size, j.done, j.dest_dir = d.get("name") or j.name, d.get("size"), d.get("done") or 0, d.get("dest_final") or j.dest_dir
            self.jobs.append(j)
            self._antes[j.iid] = j.state

    @staticmethod
    def _nuevo_job(link, dest, label, kind, base, torrent_name, plex, override, movie):
        j = Job(link, dest, label, kind, base, torrent_name, plex, override, movie)
        j.dest0, j.label0 = dest, label  # lo original, para poder reanudar tras un reinicio
        return j

    # ------------------------------------------------------------ cuenta y torrents
    def cargar_torrents(self) -> None:
        if self.cargando:
            return
        self.cargando = True
        try:
            rd = self.rd()
            usuario, ts = rd.user(), rd.torrents()
            with self.lock:
                self.usuario = usuario
                self.torrents = {t["id"]: t for t in ts}
                self.error_cuenta = ""
        except Exception as e:  # noqa: BLE001
            self.error_cuenta = str(e)
            raise
        finally:
            self.cargando = False

    def lista_torrents(self) -> list[dict]:
        out = []
        for t in self.torrents.values():
            st = t.get("status", "")
            out.append({
                "id": t["id"], "nombre": t.get("filename", ""), "tamano": human(t.get("bytes")),
                "estado": f"descargando {t.get('progress', 0)}%" if st == "downloading" else ("listo" if st == "downloaded" else st),
                "listo": st == "downloaded" and bool(t.get("links")),
                "enlaces": len(t.get("links") or []), "anadido": (t.get("added") or "")[:16].replace("T", " "),
            })
        return out

    def archivos(self, tid: str, override: str = "") -> dict:
        t = self.torrents.get(tid)
        if not t:
            raise RDError("Ese torrent ya no está en la lista: pulsa Actualizar.")
        info = self.rd().torrent_info(tid)
        files = [f for f in info.get("files", []) if f.get("selected")]
        links = info.get("links") or []
        if len(files) != len(links):
            # RD agrupa a veces varios archivos en un único enlace (p. ej. RAR)
            files = [{"path": f"Enlace {i + 1}", "bytes": None} for i in range(len(links))]
        c = self.conf()
        kind = c.get("destino") or "pelis"
        base = (c.get(kind) or "").strip()
        out = []
        for f in files:
            name = os.path.basename(f["path"])
            tg = plex_target(kind, base, name, t["filename"], override) if c.get("plex") else None
            if tg:
                shown = os.path.relpath(os.path.join(*tg), base) if base else tg[1]
            else:
                try:
                    shown = os.path.relpath(os.path.join(self.dest_dir(t["filename"]), name), base)
                except ValueError:
                    shown = name
            out.append({"archivo": f["path"].lstrip("/"), "tamano": human(f.get("bytes")), "como": shown})
        return {"nombre": t["filename"], "archivos": out}

    # ------------------------------------------------------------ añadir a la cola
    def descargar_torrents(self, ids: list[str]) -> int:
        lotes = []
        for tid in ids:
            t = self.torrents.get(tid)
            if not t or t.get("status") != "downloaded" or not t.get("links"):
                continue
            lotes.append({"links": t["links"], "dest": self.dest_dir(t["filename"]), "torrent_name": t["filename"]})
        if not lotes:
            raise RDError("Los torrents elegidos aún no están listos en Real-Debrid.")
        self._enviar(lotes)
        return sum(len(b["links"]) for b in lotes)

    def descargar_archivos(self, tid: str, indices: list[int], override: str = "") -> int:
        t = self.torrents.get(tid)
        if not t:
            raise RDError("Ese torrent ya no está en la lista: pulsa Actualizar.")
        info = self.rd().torrent_info(tid)
        files = [f for f in info.get("files", []) if f.get("selected")]
        links = info.get("links") or []
        if len(files) != len(links):
            files = [{"path": f"Enlace {i + 1}"} for i in range(len(links))]
        indices = [i for i in indices if 0 <= i < len(links)]
        if not indices:
            raise RDError("No has marcado ningún archivo.")
        self._enviar([{"links": [links[i] for i in indices], "dest": self.dest_dir(t["filename"]),
                       "labels": [os.path.basename(files[i]["path"]) for i in indices],
                       "torrent_name": t["filename"], "override": override}])
        return len(indices)

    def descargar_enlaces(self, links: list[str]) -> int:
        links = [l for l in links if l.startswith("http")]
        if not links:
            raise RDError("Pega uno o varios enlaces (empiezan por http).")
        dest = self.dest_dir()
        if self.needs_ident():
            # hace falta el nombre del archivo para identificar la película: lo saca el identificador
            self._enviar([{"links": [l], "dest": dest, "labels": [l], "torrent_name": "", "sin_nombre": True}
                          for l in links])
        else:
            self._anadir({"links": links, "dest": dest})
        return len(links)

    def _enviar(self, lotes: list[dict]) -> None:
        if not self.needs_ident():
            for b in lotes:
                self._anadir(b)
            return
        with self.lock:
            for b in lotes:
                b["_id"] = f"i{time.time():.6f}{len(self.identificando)}"
                self.identificando.append(b)
        self._ident_evento.set()

    def _anadir(self, b: dict, movie=None, kind: str | None = None, plex: bool | None = None) -> list[str]:
        """Mete en la cola los enlaces del lote `b`. `kind` y `plex` cambian, solo para este
        lote, el destino (pelis/series/otra) y el renombrado de los ajustes (lo usa la tele)."""
        c = self.conf()
        kind = kind or c.get("destino") or "pelis"
        base = (c.get(kind) or "").strip()
        plex = bool(c.get("plex")) if plex is None else bool(plex)
        labels = b.get("labels")
        ids = []
        with self.lock:
            for i, link in enumerate(b["links"]):
                label = labels[i] if labels else link
                job = self._nuevo_job(link, b["dest"], label, kind, base, b.get("torrent_name", ""),
                                      plex, b.get("override", ""), movie)
                self.jobs.append(job)
                ids.append(job.iid)
        self._guardar_cola()
        return ids

    def anadir_lote(self, b: dict, kind: str, plex: bool, movie=None) -> list[str]:
        """Para la app de la tele: la película ya viene identificada (o se pidió sin identificar)."""
        return self._anadir(b, movie=movie, kind=kind, plex=plex)

    # ------------------------------------------------------------ identificación de películas
    def _identificador(self) -> None:
        while True:
            self._ident_evento.wait()
            self._ident_evento.clear()
            while True:
                with self.lock:
                    b = next((x for x in self.identificando if not x.get("_en_curso")), None)
                    if b is None:
                        break
                    b["_en_curso"] = True
                try:
                    self._identificar(b)
                except Exception as e:  # noqa: BLE001
                    self._pedir_eleccion(b, b.get("torrent_name") or "", {"title": "", "year": None}, [], str(e))
                with self.lock:
                    if b in self.identificando:
                        self.identificando.remove(b)

    def _identificar(self, b: dict) -> None:
        if b.pop("sin_nombre", False):
            nombre = self.rd().unrestrict(b["links"][0]).get("filename") or b["links"][0]
            b["labels"], b["torrent_name"] = [nombre], nombre
        name = b.get("override") or b.get("torrent_name") or (b.get("labels") or [""])[0]
        stem, ext = os.path.splitext(name)
        p = parse_release(stem if ext.lower() in MEDIA_EXT else name)
        db = self._db()
        try:
            cands, err = db.search(p["title"], p["year"]), None
        except Exception as e:  # noqa: BLE001
            cands, err = [], str(e)
        pick = None if err else auto_pick(cands, p["title"], p["year"])
        if pick:
            self._anadir(b, movie=pick)
        else:
            self._pedir_eleccion(b, name, p, cands, err)

    def _pedir_eleccion(self, b, name, p, cands, err=None) -> None:
        yr = p.get("year")
        cands = sorted(cands, key=lambda c: (yr is not None and c.get("year") != yr, -(c.get("popularity") or 0)))
        with self.lock:
            self.pendientes.append({
                "id": b["_id"], "nombre": name, "titulo": p.get("title") or "", "anio": yr,
                "fuente": self._db().source.upper(), "candidatos": cands, "error": err or "",
                "archivos": len(b["links"]), "_lote": b,
            })

    def buscar_pelicula(self, pid: str, titulo: str, anio: int | None) -> None:
        pend = self._pendiente(pid)
        db = self._db()
        try:
            cands, err = db.search(titulo, anio), ""
        except Exception as e:  # noqa: BLE001
            cands, err = [], str(e)
        cands = sorted(cands, key=lambda c: (anio is not None and c.get("year") != anio, -(c.get("popularity") or 0)))
        with self.lock:
            pend.update({"titulo": titulo, "anio": anio, "candidatos": cands, "error": err})

    def elegir_pelicula(self, pid: str, opcion) -> None:
        """opcion: índice del candidato, "sin" (descargar sin identificar) o "no" (no descargar)."""
        pend = self._pendiente(pid)
        if opcion is None:
            # sin respuesta: se deja pendiente para poder elegir más tarde
            raise RDError("No has elegido nada: la película sigue pendiente.")
        movie = None
        if opcion not in ("no", "sin"):
            candidatos = pend.get("candidatos") or []
            try:
                indice = int(opcion)
            except (TypeError, ValueError):
                raise RDError("Opción no válida: elige una de la lista.") from None
            if not 0 <= indice < len(candidatos):
                raise RDError("Esa opción ya no está en la lista: vuelve a buscar la película.")
            movie = candidatos[indice]
        with self.lock:
            self.pendientes.remove(pend)
        if opcion == "no":
            return
        self._anadir(pend["_lote"], movie=movie)

    def _pendiente(self, pid: str) -> dict:
        with self.lock:
            for p in self.pendientes:
                if p["id"] == pid:
                    return p
        raise RDError("Esa película ya no está pendiente.")

    # ------------------------------------------------------------ gestión de la cola
    def _sel(self, ids) -> list[Job]:
        ids = set(ids)
        return [j for j in self.jobs if j.iid in ids]

    def pausar(self, ids) -> None:
        for j in self._sel(ids):
            if j.state == "running":
                j.stop = True
            elif j.state == "queued":
                j.state, j.msg = "paused", "Pausado"
        self._guardar_cola()

    def reanudar(self, ids) -> None:
        for j in self._sel(ids):
            if j.state in ("paused", "error"):
                j.stop, j.state, j.msg = False, "queued", "En cola"
        self._guardar_cola()

    def quitar(self, ids) -> None:
        with self.lock:
            for j in self._sel(ids):
                if j.state == "running":
                    j.stop = True
                    j.quitar = True  # se quita cuando se pare
                else:
                    self.jobs.remove(j)
                    if j.claim:
                        CLAIMED.discard(j.claim)
        self._guardar_cola()

    def limpiar(self) -> None:
        with self.lock:
            self.jobs = [j for j in self.jobs if j.state != "done"]
        self._guardar_cola()

    def _bucle(self) -> None:
        while True:
            time.sleep(1)
            try:
                self._tick()
            except Exception:  # noqa: BLE001
                pass

    def _tick(self) -> None:
        cambios = False
        try:
            par = max(1, min(6, int(self.conf().get("simultaneas") or 2)))
        except (TypeError, ValueError):
            par = 2
        with self.lock:
            activos = sum(j.state == "running" for j in self.jobs)
            for j in self.jobs:
                if activos >= par:
                    break
                if j.state == "queued":
                    try:
                        rd = self.rd()
                    except RDError as e:
                        j.state, j.msg = "error", str(e)
                        continue
                    j.state, j.stop = "running", False
                    db = self._db() if j.movie else None
                    threading.Thread(target=run_job, args=(rd, j, db, self.mkvpropedit, self.ffmpeg),
                                     daemon=True).start()
                    activos += 1
            for j in list(self.jobs):
                antes = self._antes.get(j.iid)
                if antes != j.state:
                    self._antes[j.iid] = j.state
                    cambios = True
                    if antes == "running" and j.state in ("done", "error") and self.al_terminar \
                            and not j.msg.startswith("Omitido"):
                        destino = os.path.join(j.dest_dir, j.name) if j.dest_dir else j.name
                        self.al_terminar("Real-Debrid", j.name, f"{j.msg} → {destino}",
                                         "ok" if j.state == "done" else "error")
                    if getattr(j, "quitar", False) and j.state != "running":
                        self.jobs.remove(j)
                        if j.claim:
                            CLAIMED.discard(j.claim)
        if cambios:
            self._guardar_cola()

    # ------------------------------------------------------------ estado para la página
    def estado(self) -> dict:
        with self.lock:
            jobs = [{
                "id": j.iid, "nombre": j.name, "destino": j.dest_dir, "tamano": human(j.size) if j.size else "",
                "progreso": round(j.done * 100 / j.size, 1) if j.size else (100 if j.state == "done" else 0),
                "bajado": human(j.done) if j.done else "",
                "velocidad": f"{human(j.speed)}/s" if j.state == "running" and j.speed else "",
                "estado": j.state, "estado_texto": ESTADOS.get(j.state, j.state), "mensaje": j.msg,
            } for j in self.jobs]
            pend = [{k: v for k, v in p.items() if k != "_lote"} for p in self.pendientes]
            u = self.usuario or {}
            velocidad = sum(j.speed for j in self.jobs if j.state == "running")
        return {
            "cuenta": {"usuario": u.get("username", ""), "tipo": u.get("type", ""),
                       "caduca": (u.get("expiration") or "")[:10], "error": self.error_cuenta,
                       "token": bool((self.conf().get("token") or "").strip())},
            "jobs": jobs,
            "pendientes": pend,
            "identificando": len(self.identificando),
            "velocidad": f"{human(velocidad)}/s" if velocidad else "",
            "activos": sum(j["estado"] in ("queued", "running") for j in jobs),
            "herramientas": {"mkvpropedit": bool(self.mkvpropedit), "ffmpeg": bool(self.ffmpeg)},
            "cargando": self.cargando,
        }
