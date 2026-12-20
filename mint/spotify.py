"""Discografías de Spotify a la biblioteca del NAS (misma lógica que main.py de Windows).

1. busca el artista (Web API oficial si hay credenciales en spotify.env; si no, la web pública)
2. lista sus álbumes y marca los que ya están en la carpeta del artista
3. descarga los elegidos con spotDL en  <destino>/<Artista>/<Álbum>/<nº> - <título>.mp3
"""

from __future__ import annotations

import os
import re
import unicodedata
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

import spotdl_runner
from carpetas import problema_escritura
from spotify_api import Album, Artist, SpotifyAPI
from trabajos import Trabajo

ROOT = Path(__file__).resolve().parent
LINKS_FILE = ROOT / "enlaces.txt"
load_dotenv(ROOT / "spotify.env")

PRESENT, MAYBE, MISSING = "si", "quizas", ""


@dataclass(frozen=True)
class Discography:
    artist: Artist
    albums: list[Album]


# --------------------------------------------------------------------------- utilidades


def normalize(text: str) -> str:
    """'Café Quijano' y 'CAFE QUIJANO' dan lo mismo: sin tildes, mayúsculas ni signos."""
    text = unicodedata.normalize("NFKD", text.casefold())
    return "".join(char for char in text if char.isalnum() and not unicodedata.combining(char))


_FORBIDDEN = str.maketrans({char: "_" for char in '<>:"/\\|?*'} | {"{": "(", "}": ")"})


def safe_folder_name(name: str) -> str:
    """Nombre válido también en Windows/SMB. Las llaves romperían la plantilla de spotDL."""
    cleaned = "".join(char for char in name.translate(_FORBIDDEN) if ord(char) >= 32)
    return cleaned.strip().rstrip(". ") or "Artista desconocido"


def subfolders(folder: Path) -> list[str]:
    try:
        with os.scandir(folder) as entries:
            return [entry.name for entry in entries if entry.is_dir()]
    except OSError:
        return []


_BRACKETS = re.compile(r"[\[({][^\])}]*[\])}]")
_YEARS = re.compile(r"(?:19|20)\d\d")


@dataclass(frozen=True)
class Library:
    """Qué hay ya en la carpeta del artista, para saber qué álbumes faltan.

    Entiende nombres tipo 'AMARAL - Nocturnal (2015)', 'Estrella de mar.2003'
    o una carpeta 'Discografia' con un álbum por subcarpeta.
    """

    artist_key: str
    keys: tuple[str, ...]

    @classmethod
    def scan(cls, artist_dir: Path, artist_name: str) -> "Library":
        names: list[str] = []
        for name in subfolders(artist_dir):
            names.append(name)
            names.extend(subfolders(artist_dir / name))
        library = cls(normalize(artist_name), ())
        keys = {library.key(name) for name in names} | {_YEARS.sub("", library.key(name)) for name in names}
        return cls(library.artist_key, tuple(keys))

    def key(self, name: str) -> str:
        key = normalize(_BRACKETS.sub("", name)) or normalize(name)
        return key.replace(self.artist_key, "") if self.artist_key else key

    def status(self, album_name: str) -> str:
        key = self.key(album_name)
        if key in self.keys:
            return PRESENT
        for folder in self.keys:  # 'Nocturnal' frente a 'Nocturnal Solar Sessions'...
            if min(len(key), len(folder)) >= 6 and (key in folder or folder in key):
                return MAYBE
        return MISSING


def artist_folder(root: Path, artist_name: str) -> Path:
    """Reutiliza la carpeta del artista si ya existe (aunque cambien tildes o mayúsculas)."""
    wanted = normalize(artist_name)
    for name in subfolders(root):
        if normalize(name) == wanted:
            return root / name
    return root / safe_folder_name(artist_name)


def output_template(artist_dir: Path) -> str:
    custom = os.getenv("SPOTDL_OUTPUT_TEMPLATE", "").strip()
    if custom and "\\" not in custom:  # una plantilla con rutas de Windows no vale aquí
        return custom
    return str(artist_dir / "{album}" / "{track-number} - {title}.{output-ext}")


# --------------------------------------------------------------------------- búsqueda


def _find_discography(t: Trabajo, query: str, limit: int, min_tracks: int) -> Discography | None:
    artist: Artist | None = None

    def pick(artists: list[Artist]) -> Artist | None:
        if not artists:
            t.log(f"No se encontró ningún artista con «{query}».")
            return None
        if len(artists) == 1:
            return artists[0]
        t.poner(estado="Elige el artista…")
        idx = t.preguntar({
            "tipo": "artista",
            "titulo": "Hay varios artistas con ese nombre. Elige uno:",
            "items": [{"n": i, "nombre": a.name, "seguidores": a.followers}
                      for i, a in enumerate(artists)],
        })
        t.comprobar()
        if idx is None or not (0 <= int(idx) < len(artists)):
            return None
        return artists[int(idx)]

    client_id = os.getenv("SPOTIFY_CLIENT_ID", "").strip()
    client_secret = os.getenv("SPOTIFY_CLIENT_SECRET", "").strip()
    if client_id and client_secret:
        t.log("Buscando con la Web API oficial de Spotify...")
        try:
            api = SpotifyAPI(client_id, client_secret, os.getenv("SPOTIFY_MARKET", "ES").strip())
            artist = pick(api.search_artist(query))
            if artist is None:
                return None
            groups = os.getenv("INCLUDE_GROUPS", "album,single,compilation").strip()
            albums = api.artist_albums(artist.id, groups)
            kept = [album for album in albums if album.total_tracks >= min_tracks]
            if len(kept) != len(albums):
                t.log(f"   Descartados {len(albums) - len(kept)} lanzamientos de menos de {min_tracks} pistas.")
            return Discography(artist, kept[:limit] if limit else kept)
        except Exception as exc:  # noqa: BLE001  la API es opcional: la web pública es el respaldo
            t.comprobar()
            t.log(f"   La API no respondió bien ({exc}). Sigo con la web pública.")

    from spotify_web import SpotifyWeb  # Playwright tarda en cargar: solo cuando hace falta

    t.log("Leyendo la web pública de Spotify (no necesita cuenta ni Premium)...")
    with SpotifyWeb(headless=True, log=t.log) as web:
        if artist is None:
            artist = pick(web.search_artist(query))
            if artist is None:
                return None
        t.comprobar()
        t.log(f"Recorriendo la discografía de {artist.name}...")
        t.poner(estado=f"Recorriendo la discografía de {artist.name}… (tarda un poco)")
        albums = web.artist_albums(artist.id, max_items=limit, min_tracks=min_tracks)
    return Discography(artist, albums[:limit] if limit else albums)


def _album_dict(album: Album, library: Library | None) -> dict:
    return {
        "id": album.id,
        "nombre": album.name,
        "url": album.url,
        "tipo": album.tipo,
        "anio": album.release_date,
        "pistas": album.total_tracks,
        "estado": library.status(album.name) if library else MISSING,
    }


class Spotify:
    """Guarda la última discografía buscada para poder descargarla después."""

    def __init__(self) -> None:
        self.trabajo = Trabajo("spotify", "Spotify")
        self.artist: Artist | None = None
        self.albums: list[Album] = []
        self.destino: Path | None = None
        self.artist_dir: Path | None = None
        self.python_cmd: list[str] | None = None

    def _publicar(self) -> None:
        library = Library.scan(self.artist_dir, self.artist.name) if self.artist_dir and self.artist else None
        self.trabajo.resultado = {
            "artista": self.artist.name if self.artist else "",
            "carpeta": str(self.artist_dir or ""),
            "albumes": [_album_dict(a, library) for a in self.albums],
        }

    # ---------------------------------------------------------------- buscar
    def buscar(self, query: str, carpeta: str, min_tracks: int, limit: int) -> bool:
        def job(t: Trabajo) -> str:
            destino = Path(carpeta).expanduser()
            t.log(f"\n=== Buscando {query} ===")
            t.poner(progreso=None, etiqueta="", estado=f"Comprobando {destino}…")
            problema = problema_escritura(destino)
            if problema:
                return f"No puedo usar la carpeta {destino}: {problema}"
            t.poner(estado=f"Buscando «{query}» en Spotify… (la primera vez tarda un poco)")
            disc = _find_discography(t, query, max(0, limit), max(1, min_tracks))
            if disc is None or not disc.albums:
                return "No se consiguió la discografía."
            self.artist, self.albums, self.destino = disc.artist, disc.albums, destino
            self.artist_dir = artist_folder(destino, disc.artist.name)
            LINKS_FILE.write_text("".join(f"{a.url}\n" for a in disc.albums), encoding="utf-8")
            self._publicar()
            t.poner(progreso=0)
            presentes = sum(a["estado"] != MISSING for a in t.resultado["albumes"])
            return (f"{disc.artist.name}: {len(disc.albums)} álbumes/EPs, "
                    f"{presentes} ya en la biblioteca.")

        if self.trabajo.corriendo:
            return False
        self.artist, self.albums, self.artist_dir = None, [], None
        self.trabajo.resultado = None
        return self.trabajo.iniciar(job)

    # ---------------------------------------------------------------- descargar
    def descargar(self, ids: list[str]) -> str | None:
        """Devuelve un mensaje de error, o None si la descarga ha empezado."""
        if self.trabajo.corriendo:
            return "Ya hay algo en marcha."
        elegidos = [a for a in self.albums if a.id in set(ids)]
        if not elegidos or not self.artist_dir:
            return "No hay álbumes marcados."

        def job(t: Trabajo) -> str:
            problema = problema_escritura(self.destino)
            if problema:
                return f"No puedo usar la carpeta {self.destino}: {problema}"
            if self.python_cmd is None:
                t.poner(progreso=None, estado="Buscando spotDL…")
                self.python_cmd = spotdl_runner.find_python()
            if self.python_cmd is None:
                return "spotDL no está instalado. Ejecuta actualizar.sh en el Mint."
            pistas = sum(a.total_tracks for a in elegidos)
            commands = spotdl_runner.build_commands(
                self.python_cmd, [a.url for a in elegidos], output_template(self.artist_dir))
            t.poner(progreso=0, etiqueta=f"{len(elegidos)} álbum(es) → {self.artist_dir}",
                    estado=f"Descargando {len(elegidos)} álbum(es)…")
            hechas = 0
            try:
                for number, command in enumerate(commands, 1):
                    t.comprobar()
                    batch = f" (lote {number}/{len(commands)})" if len(commands) > 1 else ""
                    t.log(f"\n=== spotDL{batch} ===\n{spotdl_runner.format_command(command)}\n")
                    proceso = spotdl_runner.start(command)
                    t.al_cancelar = lambda p=proceso: spotdl_runner.stop(p)
                    assert proceso.stdout is not None
                    for line in proceso.stdout:
                        t.log(line)
                        if line.lstrip().startswith(("Downloaded", "Skipping")):
                            hechas += 1
                            t.poner(progreso=hechas * 100 / pistas if pistas else None,
                                    estado=f"Canciones listas: {hechas}" + (f" de {pistas}" if pistas else ""))
                    code = proceso.wait()
                    t.al_cancelar = None
                    t.comprobar()
                    if code != 0:
                        return f"spotDL terminó con código {code}{batch} (mira el registro)."
            finally:
                self._publicar()
            t.poner(progreso=100)
            return f"Descarga terminada en {self.artist_dir}"

        self.trabajo.iniciar(job, resumen=f"{len(elegidos)} álbum(es) de {self.artist.name}")
        return None
