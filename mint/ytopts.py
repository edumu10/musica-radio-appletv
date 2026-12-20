"""Opciones de yt-dlp comunes a todo lo que el Mint pide a YouTube (panel y app de la tele).

YouTube contesta «Sign in to confirm you're not a bot» mucho más a menudo cuando la
petición sale por IPv6 (el Mint tiene IPv6; el Docker antiguo de Proxmox, no). Por eso:

- se sale siempre por IPv4 (`source_address`), salvo que `YTDLP_IPV6=1`;
- se usa Deno (o Node) para el JavaScript de YouTube, esté donde esté instalado;
- si existe un archivo de cookies de YouTube exportado del navegador
  (`cookies-youtube.txt` junto a este archivo, o la ruta de `YTDLP_COOKIES`),
  se usa: es el último recurso si YouTube sigue pidiendo iniciar sesión.
"""
from __future__ import annotations

import os
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def archivo_cookies() -> str | None:
    ruta = os.environ.get("YTDLP_COOKIES") or str(ROOT / "cookies-youtube.txt")
    return ruta if os.path.isfile(ruta) and os.path.getsize(ruta) > 0 else None


def comunes() -> dict:
    o: dict = {}
    if os.environ.get("YTDLP_IPV6") != "1":
        o["source_address"] = "0.0.0.0"  # fuerza IPv4
    runtimes = {}
    for nombre in ("deno", "node"):
        ruta = shutil.which(nombre) or (str(ROOT / "bin" / nombre) if (ROOT / "bin" / nombre).is_file() else None)
        if ruta:
            runtimes[nombre] = {"path": ruta}
    if runtimes:
        o["js_runtimes"] = runtimes
    cookies = archivo_cookies()
    if cookies:
        o["cookiefile"] = cookies
    return o


def con_comunes(opts: dict | None = None) -> dict:
    """Las opciones dadas mandan sobre las comunes."""
    return {**comunes(), **(opts or {})}
