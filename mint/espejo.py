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

import ajustes as ajustes_panel
import copia_panel
from carpetas import nas_sin_montar
from trabajos import Trabajo

_PROGRESO = re.compile(r"^\s*([\d.,]+)\s+(\d+)%\s+(\S+)\s+(\S+)")


def comando(origen: str, destino: str, excluir: list[str], max_borrados: int, simulacion: bool,
            proteger: list[str] | None = None) -> list[str]:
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
    # Segundo freno. OJO: rsync borra hasta ese número y se salta el resto; quien impide
    # empezar una copia que se pasa del límite es la simulación previa de copiar().
    if max_borrados and max_borrados > 0 and not simulacion:
        cmd.append(f"--max-delete={int(max_borrados)}")
    if simulacion:
        cmd.append("--dry-run")
    for regla in proteger or []:
        cmd.append(f"--filter={regla}")
    for patron in excluir:
        cmd.append(f"--exclude={patron}")
    # La barra final en el origen copia su CONTENIDO dentro del destino (como robocopy).
    cmd += [origen.rstrip("/") + "/", destino.rstrip("/") + "/"]
    return cmd


def carpetas_de_la_app() -> list[Path]:
    """Carpetas donde el panel guarda cosas que no están en el origen de ninguna copia."""
    conf = ajustes_panel.cargar()
    tv = conf.get("tv") or {}
    rutas = [os.environ.get("TV_" + clave.upper()) or tv.get(clave)
             for clave in ("videos", "musica_youtube", "podcasts")]
    rutas.append(conf["youtube"].get("carpeta"))
    rutas.append(conf["spotify"].get("carpeta"))
    rutas += [conf["realdebrid"].get(clave) for clave in ("pelis", "series", "otra")]
    rutas.append(str(copia_panel.destino()))
    return [Path(r) for r in rutas if r]


def _misma(a: Path, b: Path) -> bool:
    """¿Son la misma carpeta? El disco del router (Samba) no suele distinguir mayúsculas:
    /MUSICA y /Musica pueden ser la misma. Ante la duda se responde que sí."""
    if str(a).casefold() == str(b).casefold():
        return True
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False


def _dentro(ruta: Path, base: Path) -> tuple[str, ...] | None:
    """Partes de `ruta` por debajo de `base` (vacío si son la misma), o None si está fuera."""
    ruta, base = ruta.resolve(), base.resolve()
    for n, candidata in enumerate((ruta, *ruta.parents)):
        if _misma(candidata, base):
            return ruta.parts[len(ruta.parts) - n:]
    return None


def _patron(nombre: str) -> str:
    """Nombre como patrón de rsync, sin distinguir mayúsculas y sin comodines."""
    return "".join(f"[{c.lower()}{c.upper()}]" if c.isascii() and c.isalpha()
                   else "\\" + c if c in "*?[]\\" else c for c in nombre)


def reglas_proteccion(destino: Path, carpetas: list[Path]) -> list[str]:
    """Reglas «P» (protect) de rsync: lo que coincide no se borra del destino, aunque no
    esté en el origen. Lo que sí esté en el origen se sigue copiando."""
    reglas: list[str] = []
    for carpeta in carpetas:
        partes = _dentro(carpeta, destino)
        if not partes:
            continue
        patrones = [_patron(p) for p in partes]
        for n in range(1, len(patrones)):
            reglas.append("P /" + "/".join(patrones[:n]) + "/")
        reglas.append("P /" + "/".join(patrones) + "/***")
    return list(dict.fromkeys(reglas))


def _contar_borrados(t: Trabajo, cmd: list[str]) -> tuple[int, int]:
    """Ejecuta `cmd` (una simulación) y devuelve (archivos que borraría, código de rsync)."""
    proceso = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               start_new_session=True)
    t.al_cancelar = proceso.terminate
    borrados = 0
    assert proceso.stdout is not None
    for crudo in proceso.stdout:
        # la línea de progreso acaba en \r y puede ir pegada delante
        linea = crudo.decode("utf-8", errors="replace").rstrip("\r\n").split("\r")[-1]
        if linea.startswith("*deleting"):
            borrados += 1
        elif linea.startswith("rsync"):
            t.log(linea)
    code = proceso.wait()
    t.al_cancelar = None
    t.comprobar()
    return borrados, code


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

    carpetas = carpetas_de_la_app()
    for carpeta in carpetas:
        if _dentro(destino, carpeta) is not None:
            return (f"El destino {destino} está en {carpeta}, donde el panel guarda sus descargas: "
                    "la copia espejo las borraría. Elige otra carpeta de destino.")
    proteger = reglas_proteccion(destino, carpetas)
    if proteger:
        t.log("Dentro del destino hay carpetas de la app (YouTube, podcasts…): no se borrará nada de ellas.")

    excluir, maximo = ajustes.get("excluir") or [], int(ajustes.get("max_borrados") or 0)
    if maximo > 0 and not simulacion:
        t.poner(estado="Contando lo que se borraría…")
        previstos, code = _contar_borrados(
            t, comando(str(origen), str(destino), excluir, maximo, True, proteger))
        if code not in (0, 24):
            return f"{nombre} · la comprobación previa de rsync falló con error {code}: no se ha cambiado nada."
        if previstos > maximo:
            return (f"{nombre} · PARADO: la copia iba a borrar {previstos} archivos del destino y el límite es "
                    f"{maximo}. No se ha copiado ni borrado nada. Si es correcto, sube el límite y vuelve a lanzarla.")

    cmd = comando(str(origen), str(destino), excluir, maximo, simulacion, proteger)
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
        return (f"{nombre} · se llegó al límite de {maximo} borrados a mitad de la copia (el origen cambió "
                f"mientras se copiaba): el resto no se ha borrado. {resumen}.")
    if code not in (0, 24):  # 24 = algún archivo desapareció mientras se copiaba: no es grave
        return f"{nombre} · rsync terminó con error {code} (mira el registro). {resumen}."
    t.poner(progreso=100)
    if simulacion:
        aviso = (f" OJO: pasa del límite de {maximo} borrados, así que la copia de verdad no se haría."
                 if 0 < maximo < borrados else "")
        return f"{nombre} · simulación terminada: se harían {resumen}. No se ha cambiado nada.{aviso}"
    return f"{nombre} · copia terminada: {resumen}."
