"""Consulta la Web API de Spotify para obtener los álbumes de un artista."""

from __future__ import annotations

import time
from dataclasses import dataclass

import requests


class SpotifyError(RuntimeError):
    """Error al hablar con la API de Spotify."""


@dataclass(frozen=True)
class Album:
    id: str
    name: str
    url: str
    album_type: str
    release_date: str
    total_tracks: int

    @property
    def tipo(self) -> str:
        return {
            "album": "Álbum",
            "ep": "EP",
            "single": "Sencillo",
            "compilation": "Recopilatorio",
            "appears_on": "Aparición",
            "live": "En directo",
        }.get(self.album_type, self.album_type)


@dataclass(frozen=True)
class Artist:
    id: str
    name: str
    followers: int
    popularity: int
    url: str


class SpotifyAPI:
    TOKEN_URL = "https://accounts.spotify.com/api/token"
    BASE_URL = "https://api.spotify.com/v1"

    def __init__(self, client_id: str, client_secret: str, market: str = "ES") -> None:
        if not client_id or not client_secret:
            raise SpotifyError("Faltan SPOTIFY_CLIENT_ID / SPOTIFY_CLIENT_SECRET")
        self._id = client_id
        self._secret = client_secret
        self._market = (market or "ES").upper()
        self._token: str | None = None
        self._expires_at = 0.0

    def _access_token(self) -> str:
        if self._token and time.time() < self._expires_at:
            return self._token
        try:
            response = requests.post(
                self.TOKEN_URL,
                data={"grant_type": "client_credentials"},
                auth=(self._id, self._secret),
                timeout=20,
            )
        except requests.RequestException as exc:
            raise SpotifyError(f"No se pudo contactar con Spotify: {exc}") from exc
        if response.status_code != 200:
            raise SpotifyError(
                f"Error al obtener el token ({response.status_code}): {response.text[:300]}"
            )
        payload = response.json()
        self._token = payload["access_token"]
        self._expires_at = time.time() + int(payload.get("expires_in", 3600)) - 60
        return self._token

    def _get(self, path: str, params: dict | None = None) -> dict:
        headers = {"Authorization": f"Bearer {self._access_token()}"}
        try:
            response = requests.get(
                f"{self.BASE_URL}{path}", headers=headers, params=params, timeout=25
            )
        except requests.RequestException as exc:
            raise SpotifyError(f"Error de red al consultar Spotify: {exc}") from exc

        if response.status_code == 401:  # token caducado a mitad de ejecución
            self._token = None
            headers["Authorization"] = f"Bearer {self._access_token()}"
            response = requests.get(
                f"{self.BASE_URL}{path}", headers=headers, params=params, timeout=25
            )
        if response.status_code != 200:
            raise SpotifyError(
                f"Spotify devolvió {response.status_code}: {response.text[:300]}"
            )
        return response.json()

    def search_artist(self, query: str, limit: int = 5) -> list[Artist]:
        """Busca artistas y devuelve los más probables primero."""
        query = query.strip()
        if not query:
            return []
        data = self._get("/search", {"q": query, "type": "artist", "limit": min(limit, 20)})
        items = data.get("artists", {}).get("items", [])
        normalized = query.casefold()
        items.sort(
            key=lambda item: (
                item.get("name", "").casefold() != normalized,
                -(item.get("popularity") or 0),
            )
        )
        return [
            Artist(
                id=item["id"],
                name=item["name"],
                followers=int((item.get("followers") or {}).get("total") or 0),
                popularity=int(item.get("popularity") or 0),
                url=(item.get("external_urls") or {}).get("spotify", ""),
            )
            for item in items[:limit]
        ]

    def artist_albums(
        self, artist_id: str, include_groups: str = "album,single,compilation"
    ) -> list[Album]:
        """Devuelve todos los álbumes públicos del artista (con paginación)."""
        found: dict[str, Album] = {}
        offset = 0
        while True:
            data = self._get(
                f"/artists/{artist_id}/albums",
                {
                    "include_groups": include_groups,
                    "market": self._market,
                    "limit": 50,
                    "offset": offset,
                },
            )
            items = data.get("items", [])
            for item in items:
                url = (item.get("external_urls") or {}).get("spotify", "")
                if not url:
                    continue
                found[item["id"]] = Album(
                    id=item["id"],
                    name=item["name"],
                    url=url,
                    album_type=item.get("album_type", "album"),
                    release_date=item.get("release_date", ""),
                    total_tracks=int(item.get("total_tracks") or 0),
                )
            offset += len(items)
            if not data.get("next") or not items:
                break
        return sorted(found.values(), key=lambda album: (album.release_date, album.name), reverse=True)
