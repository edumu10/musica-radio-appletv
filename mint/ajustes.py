"""Ajustes del panel (ajustes.json, junto a este archivo).

Lo que no esté en el archivo toma el valor por defecto de aquí.
"""

from __future__ import annotations

import copy
import json
import os
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ARCHIVO = ROOT / "ajustes.json"

# Puntos de montaje que crea instalar.sh:
#   //192.168.8.1/disk1_part1  -> /mnt/nas/router
#   //192.168.8.113/musica     -> /mnt/nas/musica
POR_DEFECTO: dict = {
    "puerto": 8080,
    # Si pones usuario y clave, el navegador los pedirá al abrir el panel.
    "usuario": "",
    "clave": "",
    "youtube": {
        "carpeta": "/mnt/nas/router/Videos/Youtube",
        "calidad": "1080p",
        "lista_completa": True,
        "subtitulos": True,
    },
    "spotify": {
        "carpeta": "/mnt/nas/musica",
        "min_pistas": 3,
    },
    "espejo": {
        # Cada copia: origen -> destino. "auto": entra en la copia automática diaria.
        "copias": [
            {"id": "musica", "nombre": "Música", "origen": "/mnt/nas/musica",
             "destino": "/mnt/nas/router/MUSICA", "auto": True},
        ],
        "excluir": ["Thumbs.db", ".DS_Store", "._.DS_Store", "desktop.ini", ".Trash-*"],
        # Hora "HH:MM" para hacer las copias marcadas cada día; vacío = solo a mano.
        "automatico": "",
        # Freno de seguridad: si una copia fuera a borrar más archivos que esto, se para.
        "max_borrados": 1000,
    },
    "realdebrid": {
        "token": "",          # https://real-debrid.com/apitoken (no se enseña nunca en la página)
        "pelis": "/media/mint/Negro/Pelis",
        "series": "/media/mint/Amarillo/Series",
        "otra": str(Path.home() / "Descargas"),
        "destino": "pelis",   # pelis, series u otra
        "subcarpeta": False,  # subcarpeta con el nombre del torrent
        "simultaneas": 2,
        "plex": True,         # renombrar para Plex
        "identificar": True,  # identificar la película (TMDB/IMDb) y añadir metadatos
        "tmdb_key": "",
    },
    # Carpetas de la app «Música y Radio» del Apple TV (API en el puerto 8090, tv_api.py)
    "tv": {
        "videos": "/mnt/nas/router/Videos/Youtube",          # vídeos que ve la tele y los que baja
        "musica_youtube": "/mnt/nas/router/Musica/YouTube",  # YouTube «solo audio» (MP3)
        "podcasts": "/mnt/nas/router/Musica/Podcasts",       # episodios de podcasts
    },
    "mantenimiento": {
        # Actualiza yt-dlp y spotDL una vez por semana, de madrugada, si no hay nada en marcha
        "auto_actualizar": True,
        "ultima_actualizacion": "",
    },
}

_lock = threading.Lock()


def _mezclar(base: dict, extra: dict) -> dict:
    out = copy.deepcopy(base)
    for clave, valor in (extra or {}).items():
        if isinstance(valor, dict) and isinstance(out.get(clave), dict):
            out[clave] = _mezclar(out[clave], valor)
        else:
            out[clave] = valor
    return out


def cargar() -> dict:
    with _lock:
        try:
            guardado = json.loads(ARCHIVO.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            guardado = {}
        conf = _mezclar(POR_DEFECTO, guardado)
    # Versión anterior: una sola copia con "origen" y "destino" sueltos.
    espejo = conf["espejo"]
    viejo = guardado.get("espejo", {})
    if "copias" not in viejo and ("origen" in viejo or "destino" in viejo):
        espejo["copias"] = [{"id": "musica", "nombre": "Música",
                             "origen": viejo.get("origen", ""), "destino": viejo.get("destino", ""),
                             "auto": True}]
    espejo.pop("origen", None)
    espejo.pop("destino", None)
    return conf


def guardar_seccion(seccion: str, valores: dict) -> dict:
    """Actualiza solo las claves dadas de una sección y devuelve todos los ajustes."""
    with _lock:
        try:
            guardado = json.loads(ARCHIVO.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            guardado = {}
        guardado.setdefault(seccion, {}).update(valores)
        tmp = ARCHIVO.with_suffix(".tmp")
        tmp.write_text(json.dumps(guardado, indent=2, ensure_ascii=False), encoding="utf-8")
        os.chmod(tmp, 0o600)  # lleva el token de Real-Debrid: solo lo lee el usuario del panel
        tmp.replace(ARCHIVO)
    return cargar()
