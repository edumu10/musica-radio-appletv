"""Solo red local: el panel (8080) y la API de la tele (8090) no deben
atender peticiones que vengan de fuera de casa.

Los dos servicios escuchan en 0.0.0.0 porque el Apple TV y los móviles
entran por la IP del Mint en la LAN; la barrera de verdad es esta:
toda petición cuya IP de origen no sea privada (LAN, loopback o la
red privada de Tailscale 100.64.0.0/10) se rechaza con 403, aunque
alguien abriera el puerto en el router por error. No se toca el
router ni Cloudflare: esto es solo el servicio.

Además se rechazan las peticiones que lanza OTRA página web abierta en un
navegador de casa (su IP sí es local): se mira por qué nombre se ha entrado
(cabecera Host) y qué página hace la petición (Origin). Si entras por un
dominio propio, añádelo a PANEL_HOSTS (separados por comas).

Escotilla de rescate: PANEL_ALLOW_REMOTE=1 desactiva la barrera
(ver RESCATE.md). No usarla salvo emergencia y volver a quitarla.
"""
from __future__ import annotations

import hmac
import ipaddress
import os
from urllib.parse import urlsplit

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


def _nombre(direccion: str | None) -> str:
    """Nombre o IP, sin puerto, de una cabecera Host u Origin ("" si no se entiende)."""
    texto = (direccion or "").strip()
    try:
        return (urlsplit(texto if "://" in texto else "//" + texto).hostname or "").rstrip(".")
    except ValueError:
        return ""


def es_host_de_casa(host: str | None) -> bool:
    """True si se ha entrado por una IP local o un nombre que solo existe en casa.

    Una web maliciosa puede apuntar su dominio a la IP del Mint (DNS rebinding):
    entonces el navegador manda aquí el nombre de esa web, y se rechaza.
    """
    nombre = _nombre(host)
    if not nombre:
        return False
    propios = {n.strip().lower() for n in os.environ.get("PANEL_HOSTS", "").split(",") if n.strip()}
    if nombre in propios or es_ip_local(nombre):
        return True
    if ":" in nombre or nombre.replace(".", "").isdigit():
        return False  # una IP que no es de casa
    return "." not in nombre or nombre.endswith((".local", ".lan", ".home", ".home.arpa", ".ts.net"))


def es_otra_web(cabeceras, metodo: str, ruta: str) -> bool:
    """True si la petición la lanza una página que no es la del propio panel."""
    delicada = metodo not in ("GET", "HEAD", "OPTIONS") or ruta.startswith("/api/")
    if not delicada:
        return False  # abrir la portada desde un enlace no hace nada
    origen = cabeceras.get("Origin")
    if origen is not None:
        return _nombre(origen) != _nombre(cabeceras.get("Host"))  # "null" tampoco vale
    return cabeceras.get("Sec-Fetch-Site") == "cross-site"


def clave_correcta(auth, conf: dict) -> bool:
    """¿Coinciden usuario y clave con los del panel? Sin clave puesta, siempre sí."""
    usuario, clave = str(conf.get("usuario") or ""), str(conf.get("clave") or "")
    if not usuario and not clave:
        return True
    if auth is None:
        return False
    bien_usuario = hmac.compare_digest((auth.username or "").encode(), usuario.encode())
    bien_clave = hmac.compare_digest((auth.password or "").encode(), clave.encode())
    return bien_usuario and bien_clave


def registrar_guardia(app) -> None:
    """Rechaza con 403 lo que venga de fuera de la red local o de otra página web."""
    from flask import jsonify, request

    @app.before_request
    def _solo_red_local():
        if os.environ.get("PANEL_ALLOW_REMOTE", "").strip() == "1":
            return None
        if not es_ip_local(request.remote_addr):
            error = "Este servicio solo atiende dentro de la red de casa."
        elif not es_host_de_casa(request.headers.get("Host")):
            error = "Entra por la IP del Mint (o añade este nombre a PANEL_HOSTS)."
        elif es_otra_web(request.headers, request.method, request.path):
            error = "Petición rechazada: la ha lanzado otra página web."
        else:
            return None
        return jsonify({"ok": False, "error": error}), 403
