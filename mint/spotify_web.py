"""Alternativa sin credenciales: lee la web pública de open.spotify.com.

Útil porque desde febrero 2026 la Web API oficial exige Premium al dueño de la app.
No necesita login ni cuenta de Spotify.
"""

from __future__ import annotations

import html
import re
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import replace
from urllib.parse import quote

import requests
from playwright.sync_api import sync_playwright

from spotify_api import Album, Artist

_ALBUM_ID = re.compile(r"/album/([A-Za-z0-9]{22})")
_ARTIST_ID = re.compile(r"/artist/([A-Za-z0-9]{22})")
_COUNT = re.compile(r"(\d+)\s+(?:songs?|canciones?|pistas?|tracks?)\b", re.IGNORECASE)
_YEAR = re.compile(r"\b(19|20)\d{2}\b")
_HEADERS = {"User-Agent": "Mozilla/5.0 (X11; Linux x86_64)"}


def _album_info(album_id: str) -> dict:
    """Lee tipo, año y número de pistas de la meta-descripción pública del álbum."""
    try:
        response = requests.get(
            f"https://open.spotify.com/album/{album_id}", headers=_HEADERS, timeout=15
        )
        if response.status_code != 200:
            return {}
        match = re.search(r'<meta name="description" content="([^"]*)"', response.text)
        if not match:
            return {}
        description = html.unescape(match.group(1))
        parts = [part.strip() for part in description.split("·")]
        count = _COUNT.search(parts[-1]) or _COUNT.search(description)
        if not count:
            return {}
        year = None
        for part in parts:
            found = _YEAR.search(part)
            if found:
                year = found.group(0)
                break
        album_type = parts[1].lower().replace(" ", "_") if len(parts) > 1 else "album"
        return {"total_tracks": int(count.group(1)), "release_date": year or "", "album_type": album_type}
    except requests.RequestException:
        return {}


class SpotifyWeb:
    def __init__(self, *, headless: bool = True, timeout: int = 60,
                 log: Callable[[str], None] | None = None) -> None:
        self.headless = headless
        self.timeout = timeout
        self._log = log or (lambda _texto: None)
        self._playwright = None
        self._page = None

    def __enter__(self) -> "SpotifyWeb":
        self._playwright = sync_playwright().start()
        browser = self._playwright.chromium.launch(headless=self.headless)
        self._page = browser.new_page()
        return self

    def __exit__(self, exc_type, exc, traceback) -> None:
        if self._playwright is not None:
            self._playwright.stop()

    def _goto(self, url: str) -> None:
        assert self._page is not None
        self._page.goto(url, wait_until="domcontentloaded", timeout=self.timeout * 1000)
        self._page.wait_for_timeout(3000)

    @staticmethod
    def _title(element) -> str:
        titled = element.locator("p[title]").first
        if titled.count():
            return titled.get_attribute("title") or ""
        return (element.inner_text() or "").strip()[:80]

    def search_artist(self, query: str, limit: int = 8) -> list[Artist]:
        assert self._page is not None
        self._goto(f"https://open.spotify.com/search/{quote(query)}/artists")
        found: dict[str, Artist] = {}
        links = self._page.locator('a[href*="/artist/"]')
        for index in range(min(links.count(), 120)):
            element = links.nth(index)
            match = _ARTIST_ID.search(element.get_attribute("href") or "")
            if not match or match.group(1) in found:
                continue
            name = self._title(element)
            if name:
                found[match.group(1)] = Artist(
                    id=match.group(1),
                    name=name,
                    followers=0,
                    popularity=0,
                    url=f"https://open.spotify.com/artist/{match.group(1)}",
                )
            if len(found) >= limit:
                break
        return list(found.values())

    def artist_albums(
        self, artist_id: str, include_groups: str = "", max_items: int = 0, min_tracks: int = 3
    ) -> list[Album]:
        assert self._page is not None
        self._goto(f"https://open.spotify.com/artist/{artist_id}")

        # "Ver todo" de la discografía; el selector por href funciona en cualquier idioma.
        show_all = self._page.locator(f'a[href*="/artist/{artist_id}/discography/all"]')
        if show_all.count():
            show_all.first.click()
            self._page.wait_for_timeout(3000)

        found: dict[str, str] = {}
        stale = 0
        # Spotify usa lista virtual: van apareciendo álbumes al hacer scroll.
        for _ in range(600):
            links = self._page.locator('a[href*="/album/"]')
            before = len(found)
            for index in range(links.count()):
                element = links.nth(index)
                match = _ALBUM_ID.search(element.get_attribute("href") or "")
                if not match:
                    continue
                name = self._title(element)
                if name:
                    found[match.group(1)] = name
            stale = 0 if len(found) > before else stale + 1
            # Recogemos de sobra porque luego se descartan los lanzamientos cortos.
            target = max_items * 4 if max_items else 0
            if stale > 40 or (target and len(found) >= target):
                break
            self._page.mouse.wheel(0, 150)
            self._page.wait_for_timeout(120)

        albums = [
            Album(
                id=album_id,
                name=name,
                url=f"https://open.spotify.com/album/{album_id}",
                album_type="album",
                release_date="",
                total_tracks=0,
            )
            for album_id, name in found.items()
        ]

        # Consultamos la ficha pública de cada disco para saber cuántas pistas tiene.
        by_id = {album.id: album for album in albums}
        with ThreadPoolExecutor(max_workers=5) as pool:
            futures = {pool.submit(_album_info, album.id): album.id for album in albums}
            for future in as_completed(futures):
                info = future.result()
                if info:
                    album_id = futures[future]
                    by_id[album_id] = replace(by_id[album_id], **info)

        albums = list(by_id.values())
        before = len(albums)
        albums = [album for album in albums if album.total_tracks >= min_tracks]
        if before != len(albums):
            self._log(f"   Descartados {before - len(albums)} lanzamientos de menos de {min_tracks} pistas.")
        priority = {"album": 0, "compilation": 1, "ep": 2, "single": 3}
        return sorted(albums, key=lambda album: (priority.get(album.album_type, 9), album.name))
