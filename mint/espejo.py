"""Copia espejo de la música con rsync (lo que en Windows hacía robocopy /MIR).

robocopy "\\\\192.168.8.113\\musica" "\\\\192.168.8.1\\disk1_part1\\MUSICA" /MIR /FFT ...
equivale a
rsync -rt --delete --modify-window=2  /mnt/nas/musica/  /mnt/nas/router/MUSICA/

OJO: como /MIR, lo que se borre del origen se borra también del destino.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

from carpetas import nas_sin_montar
from trabajos import Trabajo

_PROGRESO = re.compile(r"^\s*([\d.,]+)\s+(\d+)%\s+(\S+)\s+(\S+)")


def comando(origen: str, destino: str, excluir: list[str], max_borrados: int, simulacion: bool) -> list[str]:
    cmd = [
        "rsync",
        "-rt",                   # carpetas y fechas (sin permisos ni dueños: el NAS es Samba)
        "--delete",              # /MIR: borra del destino lo que ya no está en el origen
        "--modify-window=2",     # /FFT: tolera la diferencia de 2 s de algunos discos
        "--itemize-changes",     # una línea por archivo copiado o borrado
        "--info=progress2",      # barra de progreso global
        "--stats",
        "--human-readable",
    ]
    if max_borrados and max_borrados > 0:
        cmd.append(f"--max-delete={int(max_borrados)}")
    if simulacion:
        cmd.append("--dry-run")
    for patron in excluir:
        cmd.append(f"--exclude={patron}")
    # La barra final en el origen copia su CONTENIDO dentro del destino (como robocopy).
    cmd += [origen.rstrip("/") + "/", destino.rstrip("/") + "/"]
    return cmd


def _problema(origen: Path, destino: Path) -> str | None:
    if not shutil.which("rsync"):
        return "rsync no está instalado (sudo apt install rsync)."
    for nombre, ruta in (("origen", origen), ("destino", destino)):
        problema = nas_sin_montar(ruta)
        if problema:
            return f"El {nombre}: {problema}"
    if not origen.is_dir():
        return f"El origen {origen} no existe o no está accesible."
    try:
        with os.scandir(origen) as entradas:
            vacio = next(entradas, None) is None
        if vacio:
            # Con --delete, un origen vacío dejaría el destino vacío. Mejor no.
            return f"El origen {origen} está vacío: no hago la copia para no vaciar el destino."
    except OSError as exc:
        return f"No puedo leer el origen {origen}: {exc.strerror or exc}"
    o, d = origen.resolve(), destino.resolve()
    if o == d:
        return "El origen y el destino son la misma carpeta."
    if o in d.parents:
        return "El destino está dentro del origen: la copia se copiaría a sí misma."
    if d in o.parents:
        return "El origen está dentro del destino: la copia espejo borraría el resto del destino."
    if not destino.is_dir():
        try:
            destino.mkdir(parents=True)
        except OSError as exc:
            return f"No puedo crear el destino {destino}: {exc.strerror or exc}"
    return None


def copiar_todas(t: Trabajo, ajustes: dict) -> str:
    """Copia automática: hace una tras otra las copias marcadas con «auto»."""
    copias = [c for c in ajustes.get("copias") or [] if c.get("auto")]
    if not copias:
        return "Copia automática: no hay ninguna copia marcada."
    resumen = []
    for copia in copias:
        t.comprobar()
        resultado = copiar(t, copia, ajustes, simulacion=False, automatico=True)
        t.log(resultado)
        resumen.append(f"{copia.get('nombre') or copia.get('origen')}: {resultado}")
    return "Copia automática terminada. " + " | ".join(resumen)


def copiar(t: Trabajo, copia: dict, ajustes: dict, simulacion: bool, automatico: bool = False) -> str:
    """Copia espejo de `copia` (origen, destino). `ajustes` da excluir y max_borrados."""
    if not (copia.get("origen") or "").startswith("/"):
        return "Falta el origen (una ruta completa, empezando por /)."
    if not (copia.get("destino") or "").startswith("/"):
        return "Falta el destino: escribe la carpeta donde quieres la copia (empezando por /)."
    origen, destino = Path(copia["origen"]), Path(copia["destino"])
    nombre = copia.get("nombre") or origen.name
    titulo = "SIMULACIÓN (no se cambia nada)" if simulacion else ("Copia automática" if automatico else "Copia espejo")
    t.log(f"\n=== {titulo} · {nombre}: {origen}  →  {destino}")
    t.poner(progreso=None, etiqueta=f"{origen}  →  {destino}", estado="Comprobando las carpetas…")
    problema = _problema(origen, destino)
    if problema:
        return problema

    cmd = comando(str(origen), str(destino), ajustes.get("excluir") or [],
                  int(ajustes.get("max_borrados") or 0), simulacion)
    t.log(" ".join(cmd))
    t.poner(progreso=0, estado="Comparando carpetas…")
    proceso = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               start_new_session=True)
    t.al_cancelar = proceso.terminate
    nuevos = cambiados = borrados = 0
    assert proceso.stdout is not None
    resto = b""
    while True:
        trozo = proceso.stdout.read1(65536) if hasattr(proceso.stdout, "read1") else proceso.stdout.read(4096)
        if not trozo:
            break
        resto += trozo
        # rsync reescribe la línea de progreso con \r; las demás acaban en \n
        partes = re.split(rb"[\r\n]", resto)
        resto = partes.pop()
        for crudo in partes:
            linea = crudo.decode("utf-8", errors="replace")
            if not linea.strip():
                continue
            m = _PROGRESO.match(linea)
            if m:
                t.poner(progreso=int(m.group(2)),
                        estado=f"{m.group(2)}%  ·  {m.group(1)} copiados  ·  {m.group(3)}  ·  quedan {m.group(4)}")
                continue
            if linea.startswith("*deleting"):
                borrados += 1
            elif linea.startswith(">f+++"):
                nuevos += 1
            elif linea.startswith(">f"):
                cambiados += 1
            t.log(linea)
    if resto.strip():
        t.log(resto.decode("utf-8", errors="replace"))
    code = proceso.wait()
    t.al_cancelar = None
    t.comprobar()

    resumen = f"{nuevos} archivos nuevos, {cambiados} actualizados, {borrados} borrados del destino"
    if code == 25:
        return (f"{nombre} · PARADO: la copia iba a borrar más de {ajustes.get('max_borrados')} archivos del destino. "
                "Si es correcto, sube el límite en Ajustes y vuelve a lanzarla.")
    if code not in (0, 24):  # 24 = algún archivo desapareció mientras se copiaba: no es grave
        return f"{nombre} · rsync terminó con error {code} (mira el registro). {resumen}."
    t.poner(progreso=100)
    if simulacion:
        return f"{nombre} · simulación terminada: se harían {resumen}. No se ha cambiado nada."
    return f"{nombre} · copia terminada: {resumen}."
