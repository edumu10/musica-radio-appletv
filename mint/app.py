"""Panel web: Descargar YouTube · Descargar música de Spotify · Copia espejo de la música.

Arranca con:  python app.py   (instalar.sh lo deja como servicio que se inicia solo)
Ábrelo en el navegador:  http://IP-DEL-MINT:8080

En el puerto 8090 sirve además la API de la app «Música y Radio» del Apple TV
(tv_api.py): sus descargas entran en las mismas colas que las de esta página.
"""

from __future__ import annotations

import datetime as dt
import os
import shutil
import subprocess
import sys
import threading
import time
from functools import wraps
from pathlib import Path

from flask import Flask, Response, jsonify, request, send_from_directory

import ajustes
import espejo
import historial
import youtube
from carpetas import nas_sin_montar
from realdebrid import GestorRD, RDError
from spotify import Spotify
from trabajos import Trabajo

ROOT = Path(__file__).resolve().parent
app = Flask(__name__, static_folder=None)
# Solo red de casa: fuera de la LAN/Tailscale, 403 (ver red_local.py).
try:
    import red_local as _red_local
    _red_local.registrar_guardia(app)
except Exception:
    pass

yt = Trabajo("youtube", "YouTube")
sp = Spotify()
es = Trabajo("espejo", "Copia espejo")
mt = Trabajo("mantenimiento", "Actualización")
TRABAJOS = {"youtube": yt, "spotify": sp.trabajo, "espejo": es, "mantenimiento": mt}
cola_yt = youtube.ColaYouTube(yt, ROOT / "cola_youtube.json")
rd = GestorRD(ROOT / "cola_realdebrid.json", lambda: ajustes.cargar()["realdebrid"], historial.registrar)


def ocupado(salvo: str = "") -> bool:
    """¿Hay algo en marcha o pendiente? (para no reiniciar el panel en mitad de una descarga)"""
    return (any(t.corriendo for n, t in TRABAJOS.items() if n != salvo)
            or cola_yt.pendientes() > 0 or rd.ocupado() or _tv_ocupado())


def _tv_ocupado() -> bool:
    try:
        import tv_api
        return tv_api.ocupado()
    except Exception:  # noqa: BLE001
        return False


# --------------------------------------------------------------------------- acceso


def _con_clave(vista):
    @wraps(vista)
    def envoltorio(*args, **kwargs):
        conf = ajustes.cargar()
        usuario, clave = conf.get("usuario") or "", conf.get("clave") or ""
        if usuario or clave:
            auth = request.authorization
            if not auth or auth.username != usuario or auth.password != clave:
                return Response("Hace falta usuario y clave.", 401,
                                {"WWW-Authenticate": 'Basic realm="Panel de descargas"'})
        return vista(*args, **kwargs)
    return envoltorio


def _datos() -> dict:
    return request.get_json(silent=True) or {}


def _error(texto: str, codigo: int = 400):
    return jsonify({"ok": False, "error": texto}), codigo


# --------------------------------------------------------------------------- páginas


@app.get("/")
@_con_clave
def portada():
    return send_from_directory(ROOT / "static", "index.html")


@app.get("/static/<path:nombre>")
@_con_clave
def estaticos(nombre: str):
    return send_from_directory(ROOT / "static", nombre)


@app.get("/api/estado")
@_con_clave
def estado():
    datos = {}
    for nombre, t in TRABAJOS.items():
        try:
            desde = int(request.args.get(nombre, 0) or 0)
        except (TypeError, ValueError):
            desde = 0
        datos[nombre] = t.foto(desde)
    datos["cola_youtube"] = cola_yt.items
    datos["rd"] = rd.estado()
    return jsonify(datos)


@app.get("/api/firma")
@_con_clave
def firma():
    """Aviso de caducidad de firma para el banner del panel.

    Reutiliza la salud de tv_api (atvloadly) sin exponer ningún campo
    sensible: solo fecha, días, renovación automática y aviso.
    """
    try:
        import tv_api
        estado = tv_api._health_atvloadly()
    except Exception as exc:  # noqa: BLE001
        return jsonify({"ok": False, "signing_warning": None,
                        "error": f"No pude comprobar la firma: {type(exc).__name__}"})
    return jsonify({
        "ok": bool(estado.get("ok")),
        "signing_expires_at": estado.get("signing_expires_at"),
        "days_remaining": estado.get("days_remaining"),
        "signing_auto_renew": estado.get("signing_auto_renew"),
        "signing_warning": estado.get("signing_warning"),
        "error": estado.get("error"),
    })


@app.get("/api/ajustes")
@_con_clave
def ver_ajustes():
    conf = ajustes.cargar()
    conf["clave_puesta"] = bool(conf.pop("clave", ""))
    conf["realdebrid"]["token_puesto"] = bool(conf["realdebrid"].pop("token", ""))
    conf["realdebrid"]["tmdb_puesta"] = bool(conf["realdebrid"].pop("tmdb_key", ""))
    conf["calidades"] = list(youtube.CALIDADES)
    return jsonify(conf)


@app.get("/api/info")
@_con_clave
def info():
    conf = ajustes.cargar()
    carpetas = {
        "YouTube": conf["youtube"]["carpeta"],
        "Música (Spotify)": conf["spotify"]["carpeta"],
    }
    for clave, nombre in (("pelis", "Películas"), ("series", "Series"), ("otra", "Otra")):
        carpetas[f"Real-Debrid · {nombre}"] = conf["realdebrid"][clave]
    for copia in conf["espejo"]["copias"]:
        nombre = copia.get("nombre") or "Copia"
        carpetas[f"Copia «{nombre}» · origen"] = copia.get("origen") or ""
        carpetas[f"Copia «{nombre}» · destino"] = copia.get("destino") or ""
    estado_carpetas = []
    for nombre, ruta in carpetas.items():
        if not ruta:
            estado_carpetas.append({"nombre": nombre, "ruta": "", "problema": "sin elegir"})
            continue
        problema = nas_sin_montar(Path(ruta))
        if not problema and not Path(ruta).exists():
            problema = "la carpeta no existe (se creará al usarla)"
        estado_carpetas.append({"nombre": nombre, "ruta": ruta, "problema": problema})
    herramientas = {h: bool(shutil.which(h)) for h in ("ffmpeg", "deno", "node", "rsync", "mkvpropedit")}
    try:
        import yt_dlp.version
        version_ytdlp = yt_dlp.version.__version__
    except Exception:  # noqa: BLE001
        version_ytdlp = "?"
    try:
        import tv_api
        autoprueba = tv_api.autoprueba_estado()
        ytdlp_estado = tv_api.ytdlp_status()
    except Exception:  # noqa: BLE001
        autoprueba, ytdlp_estado = {}, {}
    return jsonify({
        "autoprueba": autoprueba,
        "ytdlp_estado": ytdlp_estado,
        "carpetas": estado_carpetas,
        "herramientas": herramientas,
        "avisos_youtube": youtube.avisos_herramientas(),
        "yt_dlp": version_ytdlp,
        "python": sys.version.split()[0],
        "mantenimiento": conf["mantenimiento"],
    })


# --------------------------------------------------------------------------- comunes


@app.post("/api/<nombre>/cancelar")
@_con_clave
def cancelar(nombre: str):
    if nombre not in TRABAJOS:
        return _error("No existe", 404)
    TRABAJOS[nombre].cancelar()
    return jsonify({"ok": True})


@app.post("/api/<nombre>/responder")
@_con_clave
def responder(nombre: str):
    if nombre not in TRABAJOS:
        return _error("No existe", 404)
    d = _datos()
    if not TRABAJOS[nombre].responder(str(d.get("id")), d.get("respuesta")):
        return _error("Esa pregunta ya no está activa.")
    return jsonify({"ok": True})


# --------------------------------------------------------------------------- YouTube


@app.post("/api/youtube/descargar")
@_con_clave
def youtube_descargar():
    """Añade uno o varios enlaces (separados por espacios o saltos de línea) a la cola."""
    d = _datos()
    urls = [u for u in (d.get("url") or "").split() if u.startswith("http")]
    if not urls:
        return _error("Pega uno o varios enlaces de YouTube.")
    carpeta = (d.get("carpeta") or "").strip() or ajustes.cargar()["youtube"]["carpeta"]
    calidad = d.get("calidad") if d.get("calidad") in youtube.CALIDADES else "1080p"
    lista, subs = bool(d.get("lista_completa", True)), bool(d.get("subtitulos", True))
    audio = bool(d.get("audio"))  # solo MP3: no se recuerda, es para un enlace concreto
    ajustes.guardar_seccion("youtube", {"carpeta": carpeta, "calidad": calidad,
                                        "lista_completa": lista, "subtitulos": subs})
    n = cola_yt.anadir(urls, carpeta, calidad, lista, subs and not audio, audio=audio)
    return jsonify({"ok": True, "anadidos": n})


@app.post("/api/youtube/cola/quitar")
@_con_clave
def youtube_cola_quitar():
    if not cola_yt.quitar(str(_datos().get("id"))):
        return _error("Ese enlace ya no está en la cola.")
    return jsonify({"ok": True})


@app.post("/api/youtube/recuperar")
@_con_clave
def youtube_recuperar():
    """Copia (y comprueba) al destino lo que se quedó en el Mint en descargas anteriores."""
    dest = Path(ajustes.cargar()["youtube"]["carpeta"])

    def job(t: Trabajo) -> str:
        t.poner(progreso=None, estado="Buscando archivos que se quedaron en el Mint…")
        bien, mal = youtube.recuperar_pendientes(t, dest)
        if mal:
            return f"{bien} archivo(s) copiados; {mal} no se pudieron copiar (se reintentará)."
        return f"{bien} archivo(s) copiados y comprobados." if bien else "No había nada pendiente de copiar."

    if not yt.iniciar(job, resumen="Recuperar archivos que quedaron en el Mint"):
        return _error("Hay una descarga de YouTube en marcha: espera a que termine.")
    return jsonify({"ok": True})


@app.post("/api/youtube/cola/limpiar")
@_con_clave
def youtube_cola_limpiar():
    cola_yt.limpiar()
    return jsonify({"ok": True})


# --------------------------------------------------------------------------- Spotify


@app.post("/api/spotify/buscar")
@_con_clave
def spotify_buscar():
    d = _datos()
    artista = (d.get("artista") or "").strip()
    if not artista:
        return _error("Escribe el nombre de un artista.")
    carpeta = (d.get("carpeta") or "").strip() or ajustes.cargar()["spotify"]["carpeta"]
    try:
        min_pistas, limite = max(1, int(d.get("min_pistas") or 3)), max(0, int(d.get("limite") or 0))
    except ValueError:
        return _error("El mínimo de pistas y el máximo de álbumes deben ser números.")
    ajustes.guardar_seccion("spotify", {"carpeta": carpeta, "min_pistas": min_pistas})
    if not sp.buscar(artista, carpeta, min_pistas, limite):
        return _error("Ya hay una búsqueda o descarga de Spotify en marcha.")
    return jsonify({"ok": True})


@app.post("/api/spotify/descargar")
@_con_clave
def spotify_descargar():
    problema = sp.descargar([str(i) for i in _datos().get("ids") or []])
    return _error(problema) if problema else jsonify({"ok": True})


# --------------------------------------------------------------------------- Copia espejo


@app.post("/api/espejo/ajustes")
@_con_clave
def espejo_ajustes():
    d = _datos()
    nuevos = {}
    if "copias" in d:
        copias, vistos = [], set()
        for i, c in enumerate(d["copias"] or []):
            origen = str(c.get("origen") or "").strip()
            destino = str(c.get("destino") or "").strip()
            nombre = str(c.get("nombre") or "").strip() or (Path(origen).name if origen else f"Copia {i + 1}")
            for clave, valor in (("origen", origen), ("destino", destino)):
                if valor and not valor.startswith("/"):
                    return _error(f"«{nombre}»: el {clave} tiene que ser una ruta completa (empieza por /).")
            ident = str(c.get("id") or "").strip() or f"copia{int(time.time() * 1000)}{i}"
            while ident in vistos:
                ident += "x"
            vistos.add(ident)
            copias.append({"id": ident, "nombre": nombre, "origen": origen, "destino": destino,
                           "auto": bool(c.get("auto"))})
        nuevos["copias"] = copias
    if "automatico" in d:
        hora = str(d["automatico"] or "").strip()
        if hora:
            try:
                dt.datetime.strptime(hora, "%H:%M")
            except ValueError:
                return _error("La hora de la copia automática tiene que ser HH:MM, p. ej. 03:30.")
        nuevos["automatico"] = hora
    if "max_borrados" in d:
        try:
            nuevos["max_borrados"] = max(0, int(d["max_borrados"]))
        except (TypeError, ValueError):
            return _error("El máximo de borrados tiene que ser un número.")
    if "excluir" in d:
        nuevos["excluir"] = [x.strip() for x in str(d["excluir"]).split(",") if x.strip()]
    conf = ajustes.guardar_seccion("espejo", nuevos)
    return jsonify({"ok": True, "copias": conf["espejo"]["copias"]})


@app.post("/api/espejo/ejecutar")
@_con_clave
def espejo_ejecutar():
    d = _datos()
    simulacion = bool(d.get("simulacion"))
    conf = ajustes.cargar()["espejo"]
    copia = next((c for c in conf["copias"] if c.get("id") == d.get("id")), None)
    if copia is None:
        return _error("Esa copia no existe (¿has guardado los cambios?).")
    que = f"{'Simulación' if simulacion else 'Copia'} · {copia.get('nombre') or copia.get('origen')}"
    if not es.iniciar(lambda t: espejo.copiar(t, copia, conf, simulacion), resumen=que):
        return _error("Ya hay una copia en marcha.")
    return jsonify({"ok": True})


@app.get("/api/subcarpetas")
@_con_clave
def subcarpetas():
    """Sugerencias para el cuadro de destino: carpetas dentro de lo que se va escribiendo."""
    ruta = (request.args.get("ruta") or "/").strip() or "/"
    base = Path(ruta) if ruta.endswith("/") else Path(ruta).parent
    if not base.is_absolute():
        return jsonify([])
    try:
        nombres = sorted((e.name for e in os.scandir(base) if e.is_dir() and not e.name.startswith(".")),
                         key=str.casefold)
    except OSError:
        return jsonify([])
    return jsonify([str(base / n) + "/" for n in nombres[:200]])


def _copia_automatica() -> None:
    """Hace cada día, a la hora puesta, las copias marcadas como automáticas."""
    ultima = None
    while True:
        time.sleep(20)
        try:
            conf = ajustes.cargar()["espejo"]
            hora = conf.get("automatico") or ""
            ahora = dt.datetime.now()
            if hora and ahora.strftime("%H:%M") == hora and ultima != ahora.date():
                # si ya hay otra copia en marcha se reintenta en el siguiente ciclo
                if es.iniciar(lambda t: espejo.copiar_todas(t, conf), resumen="Copia automática"):
                    ultima = ahora.date()
        except Exception:  # noqa: BLE001
            pass


# --------------------------------------------------------------------------- mantenimiento


def _reiniciar_cuando_libre() -> None:
    """systemd vuelve a arrancar el panel (Restart=always) y así carga las versiones nuevas."""
    def esperar():
        while ocupado(salvo="mantenimiento"):
            time.sleep(10)
        time.sleep(2)
        os._exit(0)
    threading.Thread(target=esperar, daemon=True).start()


def _lanzar_actualizacion(automatica: bool = False) -> bool:
    """yt-dlp con red de seguridad (tv_api.check_ytdlp_update): copia de
    la versión anterior, prueba real tras actualizar y vuelta atrás
    automática si la prueba falla. spotDL no se actualiza solo
    (dependencias pesadas): solo se avisa si hay versión nueva."""
    def job(t: Trabajo) -> str:
        import tv_api
        t.poner(progreso=None, estado="Comprobando yt-dlp con red de seguridad…")
        t.log("Actualización semanal automática\n" if automatica else
              "Actualización manual de yt-dlp (copia anterior + prueba real"
              " + vuelta atrás si falla)\n")
        estado = tv_api.check_ytdlp_update(allow_restart=False, force=True)
        yt = estado.get("yt_dlp") or {}
        mensaje = yt.get("message") or "Sin mensaje de yt-dlp."
        t.log(mensaje + "\n")
        spot = estado.get("spotdl") or {}
        if spot.get("update_available"):
            t.log(f"spotDL: hay {spot.get('latest')} (instalado "
                  f"{spot.get('installed')}); no se actualiza solo.\n")
        ajustes.guardar_seccion(
            "mantenimiento",
            {"ultima_actualizacion": dt.datetime.now().isoformat(timespec="minutes")})
        t.poner(progreso=100)
        if yt.get("status") in ("rolled_back", "update_failed", "check_failed"):
            return mensaje
        if yt.get("pending_restart"):
            if os.environ.get("INVOCATION_ID"):  # systemd: somos servicio
                _reiniciar_cuando_libre()
                return mensaje + " El panel se reinicia solo en cuanto no haya descargas."
            return mensaje + " Reinicia el panel para usar la versión nueva."
        return mensaje

    return mt.iniciar(job, resumen="yt-dlp (con red de seguridad)"
                      + (" (automática)" if automatica else ""))


@app.post("/api/mantenimiento/actualizar")
@_con_clave
def actualizar():
    if not _lanzar_actualizacion():
        return _error("Ya se está actualizando.")
    return jsonify({"ok": True})


@app.post("/api/mantenimiento/ajustes")
@_con_clave
def mantenimiento_ajustes():
    ajustes.guardar_seccion("mantenimiento", {"auto_actualizar": bool(_datos().get("auto_actualizar"))})
    return jsonify({"ok": True})


def _actualizacion_semanal() -> None:
    """Una vez por semana, entre las 4 y las 6 de la madrugada y sin nada en marcha."""
    while True:
        time.sleep(300)
        try:
            conf = ajustes.cargar()["mantenimiento"]
            if not conf.get("auto_actualizar"):
                continue
            ahora = dt.datetime.now()
            try:
                ultima = dt.datetime.fromisoformat(conf.get("ultima_actualizacion") or "2000-01-01")
            except ValueError:
                ultima = dt.datetime(2000, 1, 1)
            if ahora - ultima >= dt.timedelta(days=7) and 4 <= ahora.hour < 6 and not ocupado():
                _lanzar_actualizacion(automatica=True)
        except Exception:  # noqa: BLE001
            pass


# --------------------------------------------------------------------------- historial


@app.get("/api/historial")
@_con_clave
def ver_historial():
    return jsonify(historial.listar())


@app.post("/api/historial/borrar")
@_con_clave
def borrar_historial():
    historial.borrar()
    return jsonify({"ok": True})


# --------------------------------------------------------------------------- Real-Debrid


def _rd(funcion):
    """Ejecuta una acción de Real-Debrid y convierte sus errores en un mensaje para la página."""
    try:
        resultado = funcion()
    except (RDError, ValueError) as exc:
        return _error(str(exc))
    return jsonify({"ok": True, **(resultado or {})})


@app.post("/api/rd/ajustes")
@_con_clave
def rd_ajustes():
    d = _datos()
    nuevos = {}
    for clave in ("pelis", "series", "otra"):
        if clave in d:
            valor = str(d[clave] or "").strip()
            if valor and not valor.startswith("/"):
                return _error("Las carpetas tienen que ser rutas completas (empiezan por /).")
            nuevos[clave] = valor
    if d.get("destino") in ("pelis", "series", "otra"):
        nuevos["destino"] = d["destino"]
    for clave in ("subcarpeta", "plex", "identificar"):
        if clave in d:
            nuevos[clave] = bool(d[clave])
    if "simultaneas" in d:
        try:
            nuevos["simultaneas"] = max(1, min(6, int(d["simultaneas"])))
        except (TypeError, ValueError):
            return _error("Descargas simultáneas: pon un número del 1 al 6.")
    for clave in ("token", "tmdb_key"):  # solo se cambian si se escribe algo nuevo
        valor = str(d.get(clave) or "").strip()
        if valor:
            nuevos[clave] = valor
        if d.get(f"borrar_{clave}"):
            nuevos[clave] = ""
    ajustes.guardar_seccion("realdebrid", nuevos)
    return jsonify({"ok": True})


@app.get("/api/rd/torrents")
@_con_clave
def rd_torrents():
    def hacer():
        if request.args.get("refrescar") or not rd.torrents:
            rd.cargar_torrents()
        return {"torrents": rd.lista_torrents()}
    return _rd(hacer)


@app.get("/api/rd/archivos/<tid>")
@_con_clave
def rd_archivos(tid: str):
    return _rd(lambda: rd.archivos(tid, request.args.get("override") or ""))


@app.post("/api/rd/descargar")
@_con_clave
def rd_descargar():
    d = _datos()

    def hacer():
        if d.get("enlaces"):
            n = rd.descargar_enlaces(str(d["enlaces"]).split())
        elif d.get("tid"):
            try:
                indices = [int(i) for i in d.get("indices") or []]
            except (TypeError, ValueError):
                raise ValueError("Los números de archivo no son válidos.") from None
            n = rd.descargar_archivos(str(d["tid"]), indices, str(d.get("override") or ""))
        else:
            n = rd.descargar_torrents([str(i) for i in d.get("ids") or []])
        return {"archivos": n, "identificar": bool(rd.needs_ident())}
    return _rd(hacer)


@app.post("/api/rd/identificar/buscar")
@_con_clave
def rd_ident_buscar():
    d = _datos()
    anio = str(d.get("anio") or "").strip()
    return _rd(lambda: rd.buscar_pelicula(str(d.get("id")), str(d.get("titulo") or ""),
                                          int(anio) if anio.isdigit() else None))


@app.post("/api/rd/identificar/elegir")
@_con_clave
def rd_ident_elegir():
    d = _datos()
    return _rd(lambda: rd.elegir_pelicula(str(d.get("id")), d.get("opcion")))


@app.post("/api/rd/cola/<accion>")
@_con_clave
def rd_cola(accion: str):
    ids = [str(i) for i in _datos().get("ids") or []]
    acciones = {"pausar": rd.pausar, "reanudar": rd.reanudar, "quitar": rd.quitar}
    if accion == "limpiar":
        rd.limpiar()
    elif accion in acciones:
        acciones[accion](ids)
    else:
        return _error("Acción desconocida", 404)
    return jsonify({"ok": True})


# --------------------------------------------------------------------------- arranque


def _servir(aplicacion, puerto: int, hilos: int) -> None:
    try:
        from waitress import serve
        serve(aplicacion, host="0.0.0.0", port=puerto, threads=hilos)
    except ImportError:
        aplicacion.run(host="0.0.0.0", port=puerto, threaded=True)


def _arrancar_tv(conf: dict) -> None:
    """API de la app del Apple TV (antes el Docker «ytdl» de Proxmox) en el puerto 8090."""
    import types

    import tv_api
    tv_api.conectar(types.SimpleNamespace(
        ajustes=ajustes, historial=historial, cola_yt=cola_yt, yt=yt, rd=rd,
        actualizar=_lanzar_actualizacion, ocupado=ocupado,
        reiniciar_cuando_libre=_reiniciar_cuando_libre))
    puerto = int(os.environ.get("TV_PUERTO") or conf.get("puerto_tv") or 8090)
    print(f"API de la tele en http://0.0.0.0:{puerto}", flush=True)
    # Streaming de vídeo y «preparar» vídeos de YouTube tienen conexiones largas: más hilos.
    threading.Thread(target=_servir, args=(tv_api.app, puerto, 16), daemon=True, name="api-tele").start()
    # Al encender el Mint: busca versión nueva del panel; y vigila los reinicios del
    # Apple TV para que atvloadly instale la app nueva justo entonces (reinicios.py).
    tv_api.al_arrancar()


def main() -> None:
    conf = ajustes.cargar()
    threading.Thread(target=_copia_automatica, daemon=True, name="copia-automatica").start()
    threading.Thread(target=_actualizacion_semanal, daemon=True, name="actualizacion-semanal").start()
    try:
        _arrancar_tv(conf)
    except Exception as exc:  # noqa: BLE001  el panel tiene que arrancar aunque falle la parte de la tele
        print(f"No pude arrancar la API de la tele: {exc}", flush=True)
    puerto = int(os.environ.get("PANEL_PUERTO") or conf.get("puerto") or 8080)
    print(f"Panel en http://0.0.0.0:{puerto}", flush=True)
    _servir(app, puerto, 8)


if __name__ == "__main__":
    main()
