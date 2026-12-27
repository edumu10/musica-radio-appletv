"""Comprobaciones de carpetas: que existan, que se pueda escribir y que el NAS esté montado."""

from __future__ import annotations

import errno
import os
import uuid
from pathlib import Path


def punto_de_montaje(ruta: Path) -> Path:
    ruta = ruta.resolve()
    while not os.path.ismount(ruta) and ruta != ruta.parent:
        ruta = ruta.parent
    return ruta


def _motivo(ruta: Path, exc: OSError) -> str:
    """Qué decir cuando el sistema ni siquiera deja mirar la carpeta."""
    if exc.errno in (errno.EACCES, errno.EPERM):
        return f"el panel no tiene permiso para entrar en {ruta}"
    return (f"{ruta} no responde: {exc.strerror or exc} "
            "(¿está encendido el NAS o el router? prueba: sudo mount -a)")


def nas_sin_montar(ruta: Path) -> str | None:
    """Si la ruta está en /mnt o /media pero cae en el disco del sistema, el NAS no está montado.

    Esto evita, por ejemplo, que una copia espejo con un origen vacío borre todo el destino,
    o que una descarga se quede en el disco del Mint en vez de en el NAS.
    """
    try:
        absoluta = Path(ruta).expanduser().resolve()
    except OSError as exc:
        return _motivo(Path(ruta), exc)
    # Solo se vigilan los puntos de montaje del NAS (/mnt/nas/...) y los discos USB (/media/...).
    # Una carpeta local (p. ej. /mnt/nas/musica enlazada a /srv/musica) no se toca.
    if absoluta.parts[1:3] != ("mnt", "nas") and absoluta.parts[1:2] != ("media",):
        return None
    # Sube hasta la primera carpeta que exista para saber en qué disco cae.
    # Con el montaje caído, exists() no devuelve False: lanza OSError.
    existente = absoluta
    try:
        while not existente.exists() and existente != existente.parent:
            existente = existente.parent
    except OSError as exc:
        return _motivo(absoluta, exc)
    if punto_de_montaje(existente) == Path("/"):
        return (f"la unidad de red de {absoluta} no está montada "
                "(¿está encendido el NAS? prueba: sudo mount -a)")
    return None


def problema_lectura(ruta: str | Path) -> str | None:
    """Para la lista de Ajustes: None si la carpeta está bien; si no, el motivo. Nunca falla."""
    if not ruta:
        return "sin elegir"
    carpeta = Path(ruta)
    try:
        problema = nas_sin_montar(carpeta)
        if not problema and not carpeta.exists():
            problema = "la carpeta no existe (se creará al usarla)"
        return problema
    except OSError as exc:
        return _motivo(carpeta, exc)
    except Exception as exc:  # noqa: BLE001
        return f"no se pudo comprobar: {exc}"


def problema_escritura(carpeta: Path, crear: bool = True) -> str | None:
    """None si se puede escribir en la carpeta; si no, el motivo."""
    carpeta = Path(carpeta).expanduser()
    if not carpeta.is_absolute():
        return "pon una ruta completa, empezando por /"
    problema = nas_sin_montar(carpeta)
    if problema:
        return problema
    try:
        if crear:
            carpeta.mkdir(parents=True, exist_ok=True)
        if not carpeta.is_dir():
            return "la carpeta no existe"
        prueba = carpeta / f".prueba_escritura_{uuid.uuid4().hex}"
        prueba.write_bytes(b"")
        prueba.unlink()
    except OSError as exc:
        return exc.strerror or str(exc)
    return None
