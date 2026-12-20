"""Actualizar al reiniciar.

- Apple TV: el panel vigila si el Apple TV desaparece de la red y vuelve al poco
  (un reinicio dura uno o dos minutos; el reposo largo no cuenta). Justo entonces
  la app «Música y Radio» está cerrada, así que se le pide a atvloadly que mire
  las Releases de GitHub e instale la versión nueva si la hay.
- PC (Mint): al arrancar el panel se busca actualización del propio panel
  (lo hace tv_api con este mismo módulo: ver ``al_arrancar``).

Solo LAN: Apple TV y atvloadly están en casa. atvloadly no lleva clave; su
lista de apps trae un campo «password» que aquí nunca se lee ni se guarda.
"""
from __future__ import annotations

import json
import os
import socket
import subprocess
import threading
import time
import urllib.request
from typing import Callable

ATV_HOST = os.environ.get('ATV_HOST', '192.168.8.105')       # Apple TV «salón»
ATV_PORT = int(os.environ.get('ATV_PORT') or 7000)           # AirPlay: siempre abierto
ATVLOADLY = os.environ.get('ATVLOADLY_URL', 'http://192.168.8.165:5533').rstrip('/')
BUNDLE = os.environ.get('ATV_BUNDLE', 'es.edumu.musicaradiotv')

CADA = 10            # segundos entre comprobaciones
CAIDA_MIN = 20       # fuera de la red al menos esto…
CAIDA_MAX = 10 * 60  # …y como mucho esto: más largo es reposo o apagado, no reinicio
ESPERA = 45          # tras volver, deja que arranque y se vea con atvloadly


def responde(host: str = ATV_HOST, port: int = ATV_PORT, timeout: float = 2.0) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        pass
    try:  # por si AirPlay está desactivado: un ping
        return subprocess.run(['ping', '-c', '1', '-W', '2', host], capture_output=True,
                              timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def _api(metodo: str, ruta: str, cuerpo: dict | None = None, timeout: float = 60):
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    req = urllib.request.Request(ATVLOADLY + ruta, data=datos, method=metodo,
                                 headers={'Content-Type': 'application/json'} if datos else {})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        res = json.loads(r.read().decode() or '{}')
    if res.get('code') != 200:
        raise RuntimeError(res.get('msg') or 'atvloadly respondió con error')
    return res.get('data')


def actualizar_app(api: Callable = _api) -> str:
    """Pide a atvloadly que instale la última Release si es más nueva. Devuelve qué pasó."""
    if api('GET', '/api/apps/installing'):
        return 'atvloadly ya está instalando algo: no hago nada'
    apps = api('POST', '/api/sources/check', timeout=120) or []
    app = next((a for a in apps if a.get('bundle_identifier') == BUNDLE), None)
    if app is None:
        return 'atvloadly no tiene la app «Música y Radio»'
    src = app.get('source') or {}
    if not src.get('kind'):
        return 'la app no está vinculada a GitHub en atvloadly'
    nueva = src.get('latest_build_id') or ''
    if not nueva or nueva == src.get('build_id'):
        return f"ya tiene la última versión ({app.get('version') or src.get('version') or '?'})"
    r = api('POST', f"/api/apps/{app['ID']}/source/update",
            {'build_id': nueva, 'filter': src.get('filter') or ''}) or {}
    return f"instalando la versión {r.get('version') or src.get('latest_version') or nueva}"


def estado_version(api: Callable = _api) -> dict:
    """Versión instalada y última Release según atvloadly, sin instalar nada.

    La app lo consulta al abrir para avisar en pantalla si hay versión
    nueva. Nunca devuelve campos sensibles de atvloadly.
    """
    instalando = bool(api('GET', '/api/apps/installing'))
    apps = api('POST', '/api/sources/check', timeout=120) or []
    app = next((a for a in apps if a.get('bundle_identifier') == BUNDLE), None)
    if app is None:
        return {'installed': None, 'latest': None,
                'update_available': False, 'installing': instalando}
    src = app.get('source') or {}
    nueva = src.get('latest_build_id') or ''
    return {
        'installed': app.get('version') or src.get('version'),
        'latest': src.get('latest_version') or None,
        'update_available': bool(nueva and nueva != src.get('build_id')),
        'installing': instalando,
    }


_pendiente: threading.Timer | None = None
_pendiente_lock = threading.Lock()


def programar_actualizacion(log: Callable[[str], None], espera: float = 30,
                            api: Callable = _api) -> bool:
    """Reintenta la instalación cuando la app se cierra en la tele.

    La app avisa al panel al pasar a segundo plano; se espera un poco
    (por si solo cambió de app un instante) y se pide a atvloadly que
    instale si hay Release nueva. Un solo intento pendiente: avisos
    seguidos reinician la espera, nunca hay dos instalaciones a la vez
    (actualizar_app además comprueba /api/apps/installing).
    """
    global _pendiente

    def _intentar():
        global _pendiente
        with _pendiente_lock:
            _pendiente = None
        try:
            log('App cerrada en la tele: ' + actualizar_app(api))
        except Exception as exc:  # noqa: BLE001  nunca tumbar el panel
            log(f'App cerrada: no pude hablar con atvloadly ({type(exc).__name__})')

    with _pendiente_lock:
        if _pendiente is not None:
            _pendiente.cancel()
        _pendiente = threading.Timer(espera, _intentar)
        _pendiente.daemon = True
        _pendiente.start()
    return True


_ESTADO = {'watching': False, 'last_seen_at': None, 'down_since': None,
           'last_reboot_at': None, 'last_action': None, 'last_action_at': None}
_ESTADO_LOCK = threading.Lock()
_HILO = None


def estado() -> dict:
    """Estado del vigilante para el semáforo de salud, sin secretos."""
    with _ESTADO_LOCK:
        return dict(_ESTADO)


def _marcar(**kw):
    with _ESTADO_LOCK:
        _ESTADO.update(kw)


class Vigilante:
    """Detecta un reinicio del Apple TV (caída corta y vuelta) sin hilos ni red: testeable."""

    def __init__(self):
        self.visto = None      # última vez que respondió
        self.caido = None      # desde cuándo no responde

    def paso(self, ok: bool, ahora: float) -> bool:
        """True cuando acaba de volver tras una caída que parece un reinicio."""
        if not ok:
            if self.visto is not None and self.caido is None:
                self.caido = ahora
            return False
        reinicio = (self.caido is not None
                    and CAIDA_MIN <= ahora - self.caido <= CAIDA_MAX)
        self.visto, self.caido = ahora, None
        return reinicio


def paso_vigilante(v: Vigilante, ok: bool, ahora: float,
                   log: Callable[[str], None], api: Callable = _api,
                   dormir: Callable[[float], None] = time.sleep) -> bool:
    """Un paso del vigilante, testeable sin red ni esperas reales.

    True si detectó un reinicio y pidió a atvloadly la versión nueva.
    """
    reinicio = v.paso(ok, ahora)
    _marcar(last_seen_at=v.visto, down_since=v.caido)
    if not reinicio:
        return False
    _marcar(last_reboot_at=ahora)
    log('Apple TV reiniciado: buscando versión nueva de la app…')
    dormir(ESPERA)
    resultado = actualizar_app(api)
    _marcar(last_action=resultado, last_action_at=time.time())
    log('Apple TV: ' + resultado)
    return True


def vigilar(log: Callable[[str], None]) -> None:
    v = Vigilante()
    _marcar(watching=True)
    while True:
        try:
            paso_vigilante(v, responde(), time.time(), log)
        except Exception as exc:  # noqa: BLE001  nunca tumbar el panel por esto
            _marcar(last_action=f'no pude hablar con atvloadly ({type(exc).__name__})',
                    last_action_at=time.time())
            log(f'Apple TV: no pude hablar con atvloadly ({type(exc).__name__})')
        time.sleep(CADA)


def arrancar(log: Callable[[str], None]) -> bool:
    """Arranca el vigilante una sola vez, aunque al_arrancar se llame dos veces."""
    global _HILO
    if not ATV_HOST or os.environ.get('ATV_VIGILAR', '1') == '0':
        _marcar(watching=False)
        return False
    if _HILO is not None and _HILO.is_alive():
        return True
    _HILO = threading.Thread(target=vigilar, args=(log,), daemon=True,
                             name='vigila-apple-tv')
    _HILO.start()
    _marcar(watching=True)
    return True
