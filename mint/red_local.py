"""Solo red local: el panel (8080) y la API de la tele (8090) no deben
atender peticiones que vengan de fuera de casa.

Los dos servicios escuchan en 0.0.0.0 porque el Apple TV y los móviles
entran por la IP del Mint en la LAN; la barrera de verdad es esta:
toda petición cuya IP de origen no sea privada (LAN, loopback o la
red privada de Tailscale 100.64.0.0/10) se rechaza con 403, aunque
alguien abriera el puerto en el router por error. No se toca el
router ni Cloudflare: esto es solo el servicio.

Escotilla de rescate: PANEL_ALLOW_REMOTE=1 desactiva la barrera
(ver RESCATE.md). No usarla salvo emergencia y volver a quitarla.
"""
from __future__ import annotations

import ipaddress
import os

_REDES_LOCALES = [ipaddress.ip_network(r) for r in (
    "127.0.0.0/8",        # el propio Mint
    "10.0.0.0/8",         # LAN
    "172.16.0.0/12",      # LAN
    "192.168.0.0/16",     # LAN (la de casa: 192.168.8.0/24)
    "169.254.0.0/16",     # link-local
    "100.64.0.0/10",      # Tailscale (red privada de Eduardo)
    "::1/128",
    "fe80::/10",
    "fc00::/7",
)]


def es_ip_local(ip: str | None) -> bool:
    """True si la IP es de casa (LAN/loopback/Tailscale)."""
    if os.environ.get("PANEL_ALLOW_REMOTE", "").strip() == "1":
        return True
    try:
        direccion = ipaddress.ip_address((ip or "").strip())
    except ValueError:
        return False
    # IPv4 mapeada en IPv6 (::ffff:192.168.8.105): mirar la IPv4.
    if isinstance(direccion, ipaddress.IPv6Address) and direccion.ipv4_mapped:
        direccion = direccion.ipv4_mapped
    return any(direccion in red for red in _REDES_LOCALES
               if direccion.version == red.version)


def registrar_guardia(app) -> None:
    """Rechaza con 403 cualquier petición de fuera de la red local."""
    from flask import jsonify, request

    @app.before_request
    def _solo_red_local():
        if es_ip_local(request.remote_addr):
            return None
        return jsonify({
            "ok": False,
            "error": "Este servicio solo atiende dentro de la red de casa.",
        }), 403
