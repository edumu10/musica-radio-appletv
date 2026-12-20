"""Historial de lo que ha hecho el panel (descargas y copias), guardado en historial.json."""

from __future__ import annotations

import datetime as dt
import json
import threading
from pathlib import Path

ARCHIVO = Path(__file__).resolve().parent / "historial.json"
MAXIMO = 1000  # entradas que se guardan; las más antiguas se van borrando

_lock = threading.Lock()


def resultado_de(texto: str) -> str:
    """'ok', 'error' o 'cancelado' a partir del mensaje final de un trabajo."""
    t = (texto or "").lower()
    if "cancel" in t:
        return "cancelado"
    malas = ("error", "no puedo", "falló", "fallo", "parado", "no se consiguió", "no hay", "no está",
             "no encuentro", "no existe", "terminó con")
    return "error" if any(p in t for p in malas) else "ok"


def _leer() -> list[dict]:
    try:
        return json.loads(ARCHIVO.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []


def registrar(tipo: str, que: str, detalle: str, resultado: str | None = None) -> None:
    entrada = {
        "fecha": dt.datetime.now().isoformat(timespec="seconds"),
        "tipo": tipo,
        "que": que,
        "detalle": detalle,
        "resultado": resultado or resultado_de(detalle),
    }
    with _lock:
        datos = _leer()
        datos.append(entrada)
        datos = datos[-MAXIMO:]
        tmp = ARCHIVO.with_suffix(".tmp")
        tmp.write_text(json.dumps(datos, ensure_ascii=False, indent=0), encoding="utf-8")
        tmp.replace(ARCHIVO)


def listar() -> list[dict]:
    with _lock:
        return list(reversed(_leer()))  # lo más reciente primero


def borrar() -> None:
    with _lock:
        ARCHIVO.unlink(missing_ok=True)
