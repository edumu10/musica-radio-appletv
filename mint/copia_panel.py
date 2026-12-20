"""Copia de seguridad de la configuración del panel, fuera del Mint.

Guarda un JSON con ajustes.json, historial.json y los JSON de datos-tv
(config, channels, app-backup) en el disco del router (montado en el Mint),
una vez al día y a mano desde la app. Sin secretos: token de Real-Debrid,
clave TMDB, usuario/clave del panel y cualquier clave tipo token/secret se
excluyen de la copia (quedan anotados en «excluidos»); al restaurar se
conservan los secretos que ya tenga el panel. Restaurar a mano:

    python3 copia_panel.py restaurar /mnt/nas/router/CopiasPanelMusicaRadio/panel-....json

con el panel parado. Rotación: se conservan las últimas 14 copias.
"""
from __future__ import annotations

import json
import os
import re
import sys
import threading
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DESTINO_DEFECTO = "/mnt/nas/router/CopiasPanelMusicaRadio"
CONSERVAR = 14
_SECRETO = re.compile(r"(token|clave|password|passwd|secret|api[_-]?key|tmdb_key|cookie)", re.I)
_lock = threading.Lock()


def destino() -> Path:
    return Path(os.environ.get("PANEL_BACKUP_DIR") or DESTINO_DEFECTO)


def _sanitizar(obj, ruta: str, excluidos: list):
    if isinstance(obj, dict):
        out = {}
        for k, v in obj.items():
            if _SECRETO.search(str(k)):
                if v:
                    excluidos.append(f"{ruta}{k}")
                out[k] = ""
            else:
                out[k] = _sanitizar(v, f"{ruta}{k}.", excluidos)
        return out
    if isinstance(obj, list):
        return [_sanitizar(v, ruta, excluidos) for v in obj]
    return obj


def _leer_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def archivos(raiz: Path | None = None, datos_tv: Path | None = None) -> dict:
    raiz = raiz or ROOT
    datos_tv = datos_tv or (raiz / "datos-tv")
    return {
        "ajustes.json": raiz / "ajustes.json",
        "historial.json": raiz / "historial.json",
        "datos-tv/config.json": datos_tv / "config.json",
        "datos-tv/channels.json": datos_tv / "channels.json",
        "datos-tv/app-backup.json": datos_tv / "app-backup.json",
    }


def crear(dest: Path | None = None, raiz: Path | None = None,
          datos_tv: Path | None = None) -> dict:
    """Crea una copia y devuelve {ok, archivo, fecha, excluidos} o {ok:False,error}."""
    dest = dest or destino()
    with _lock:
        try:
            from carpetas import nas_sin_montar
            problema = nas_sin_montar(dest)
        except Exception:
            problema = None
        if problema:
            return {"ok": False, "error": problema}
        excluidos: list = []
        contenido = {}
        for nombre, path in archivos(raiz, datos_tv).items():
            datos = _leer_json(path)
            if datos is not None:
                contenido[nombre] = _sanitizar(datos, nombre + ":", excluidos)
        if not contenido:
            return {"ok": False, "error": "No hay configuración que copiar."}
        ahora = datetime.now(timezone.utc)
        bundle = {
            "tipo": "copia-panel-musica-radio",
            "creada": ahora.isoformat().replace("+00:00", "Z"),
            "excluidos": excluidos,
            "nota": "Sin secretos: al restaurar se conservan los del panel "
                    "(token Real-Debrid, clave TMDB, usuario/clave).",
            "archivos": contenido,
        }
        try:
            dest.mkdir(parents=True, exist_ok=True)
            nombre = "panel-" + ahora.strftime("%Y%m%d-%H%M%S") + ".json"
            tmp = dest / ("." + nombre + ".tmp")
            tmp.write_text(json.dumps(bundle, ensure_ascii=False, indent=1),
                           encoding="utf-8")
            tmp.replace(dest / nombre)
            # La guía de rescate viaja con la copia: si el Mint muere,
            # en el disco del router queda cómo reinstalar todo.
            rescate_ok = False
            try:
                guia = ROOT / "RESCATE.md"
                if guia.exists():
                    (dest / "RESCATE.md").write_text(
                        guia.read_text(encoding="utf-8"), encoding="utf-8")
                    rescate_ok = True
            except OSError:
                pass
            viejas = sorted(dest.glob("panel-*.json"))
            for v in viejas[:-CONSERVAR]:
                v.unlink(missing_ok=True)
        except OSError as exc:
            return {"ok": False, "error": f"No se pudo escribir la copia: {exc}"}
        return {"ok": True, "archivo": nombre, "carpeta": str(dest),
                "rescate": rescate_ok,
                "fecha": bundle["creada"], "excluidos": excluidos,
                "archivos": sorted(contenido)}


def estado(dest: Path | None = None) -> dict:
    dest = dest or destino()
    try:
        copias = sorted(dest.glob("panel-*.json"))
    except OSError:
        copias = []
    if not copias:
        return {"ok": False, "carpeta": str(dest), "copias": 0,
                "ultima": None, "fecha": None,
                "error": "Todavía no hay copia del panel fuera del Mint."}
    ultima = copias[-1]
    datos = _leer_json(ultima) or {}
    return {"ok": True, "carpeta": str(dest), "copias": len(copias),
            "ultima": ultima.name, "fecha": datos.get("creada"),
            "excluidos": datos.get("excluidos") or [], "error": None}


def _fusionar_secretos(nuevo, actual):
    """Rellena en `nuevo` los secretos vacíos con los que ya tiene el panel."""
    if isinstance(nuevo, dict) and isinstance(actual, dict):
        for k, v in nuevo.items():
            if _SECRETO.search(str(k)) and not v and actual.get(k):
                nuevo[k] = actual[k]
            else:
                _fusionar_secretos(v, actual.get(k))
    elif isinstance(nuevo, list) and isinstance(actual, list):
        for v, a in zip(nuevo, actual):
            _fusionar_secretos(v, a)
    return nuevo


def restaurar(archivo: Path, raiz: Path | None = None,
              datos_tv: Path | None = None) -> dict:
    bundle = _leer_json(Path(archivo))
    if not bundle or bundle.get("tipo") != "copia-panel-musica-radio":
        return {"ok": False, "error": "Ese archivo no es una copia del panel."}
    destinos = archivos(raiz, datos_tv)
    escritos = []
    for nombre, datos in (bundle.get("archivos") or {}).items():
        path = destinos.get(nombre)
        if path is None:
            continue
        datos = _fusionar_secretos(datos, _leer_json(path) or {})
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(datos, ensure_ascii=False, indent=2),
                       encoding="utf-8")
        os.chmod(tmp, 0o600)
        tmp.replace(path)
        escritos.append(nombre)
    return {"ok": bool(escritos), "escritos": escritos,
            "error": None if escritos else "La copia no traía archivos."}


def hilo_diario() -> None:
    """Copia al arrancar si la última tiene más de un día, y luego diaria."""
    import time
    while True:
        try:
            est = estado()
            fecha = est.get("fecha")
            vieja = True
            if fecha:
                dt = datetime.fromisoformat(str(fecha).replace("Z", "+00:00"))
                vieja = (datetime.now(timezone.utc) - dt).total_seconds() > 86400
            if vieja:
                crear()
        except Exception:
            pass
        time.sleep(3600)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "restaurar":
        print(restaurar(Path(sys.argv[2])))
    elif len(sys.argv) == 2 and sys.argv[1] == "crear":
        print(crear())
    else:
        print(estado())
