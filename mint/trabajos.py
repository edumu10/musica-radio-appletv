"""Un trabajo en segundo plano (descarga, copia...) cuyo estado lee la página web.

La página pregunta cada segundo por el estado y recibe solo las líneas nuevas del
registro. Si el trabajo necesita que elijas algo (vídeos, artista...), deja una
«pregunta» y espera a que la página mande la respuesta.
"""

from __future__ import annotations

import threading
import time
import traceback
from typing import Any, Callable

import historial

MAX_LINEAS = 4000


class Cancelado(Exception):
    pass


class Trabajo:
    def __init__(self, nombre: str, titulo: str = "") -> None:
        self.nombre = nombre
        self.titulo = titulo or nombre  # cómo sale en el historial (YouTube, Spotify...)
        self._lock = threading.Lock()
        self._lineas: list[str] = []
        self._primera = 0  # número de la primera línea que se conserva
        self._hilo: threading.Thread | None = None
        self._respuesta_lista = threading.Event()
        self._respuesta: Any = None
        self.al_cancelar: Callable[[], None] | None = None
        self.cancelado = False
        self.corriendo = False
        self.progreso: float | None = 0  # None = barra indeterminada
        self.etiqueta = ""
        self.estado = ""
        self.pregunta: dict | None = None
        self.resultado: dict | None = None  # datos extra para la página
        self.ultimo_fin = 0.0

    # ------------------------------------------------------------ registro
    def log(self, texto: str) -> None:
        texto = texto.replace("\r\n", "\n")
        with self._lock:
            for linea in texto.rstrip("\n").split("\n"):
                self._lineas.append(linea)
            sobran = len(self._lineas) - MAX_LINEAS
            if sobran > 0:
                del self._lineas[:sobran]
                self._primera += sobran

    def poner(self, *, progreso: Any = ..., etiqueta: Any = ..., estado: Any = ...) -> None:
        if progreso is not ...:
            self.progreso = progreso
        if etiqueta is not ...:
            self.etiqueta = etiqueta
        if estado is not ...:
            self.estado = estado

    def foto(self, desde: int) -> dict:
        with self._lock:
            total = self._primera + len(self._lineas)
            reinicio = desde < self._primera or desde > total
            nuevas = self._lineas[:] if reinicio else self._lineas[desde - self._primera:]
        return {
            "corriendo": self.corriendo,
            "progreso": self.progreso,
            "etiqueta": self.etiqueta,
            "estado": self.estado,
            "pregunta": self.pregunta,
            "resultado": self.resultado,
            "lineas": nuevas,
            "siguiente": total,
            "reinicio": reinicio,
        }

    # ------------------------------------------------------------ ejecución
    def iniciar(self, funcion: Callable[["Trabajo"], str | None], resumen: str | None = None,
                al_terminar: Callable[[str], None] | None = None) -> bool:
        """Lanza `funcion(trabajo)` en un hilo. Devuelve False si ya hay algo en marcha.

        `resumen`: si se da, al terminar se apunta en el historial con el mensaje final.
        `al_terminar(mensaje_final)`: se llama al acabar (lo usa la cola de YouTube).
        """
        with self._lock:
            if self.corriendo:
                return False
            self.corriendo = True
        self.cancelado = False
        self.pregunta = None
        self.al_cancelar = None
        self.progreso = 0
        self.etiqueta = ""

        def hilo() -> None:
            try:
                final = funcion(self)
            except Cancelado:
                final = "Cancelado."
            except Exception as exc:  # noqa: BLE001
                self.log(traceback.format_exc())
                final = f"Error: {exc}"
            if final:
                self.log(final)
                self.estado = final
            self.pregunta = None
            self.ultimo_fin = time.time()
            if resumen:
                try:
                    historial.registrar(self.titulo, resumen, final or "Terminado")
                except Exception:  # noqa: BLE001  el historial nunca debe tumbar un trabajo
                    pass
            if al_terminar:
                try:
                    al_terminar(final or "")
                except Exception:  # noqa: BLE001
                    pass
            self.corriendo = False

        self._hilo = threading.Thread(target=hilo, daemon=True, name=self.nombre)
        self._hilo.start()
        return True

    def cancelar(self) -> None:
        if not self.corriendo:
            return
        self.cancelado = True
        self.estado = "Cancelando…"
        self._respuesta = None
        self._respuesta_lista.set()
        if self.al_cancelar:
            try:
                self.al_cancelar()
            except Exception:  # noqa: BLE001
                pass

    def comprobar(self) -> None:
        if self.cancelado:
            raise Cancelado()

    # ------------------------------------------------------------ preguntas
    def preguntar(self, pregunta: dict) -> Any:
        """Desde el hilo del trabajo: deja la pregunta y espera la respuesta (None = cancelar)."""
        self._respuesta = None
        self._respuesta_lista.clear()
        pregunta = {**pregunta, "id": f"{time.time():.3f}"}
        self.pregunta = pregunta
        while not self._respuesta_lista.wait(0.3):
            if self.cancelado:
                break
        self.pregunta = None
        return self._respuesta

    def responder(self, id_pregunta: str, respuesta: Any) -> bool:
        if not self.pregunta or self.pregunta.get("id") != id_pregunta:
            return False
        self._respuesta = respuesta
        self._respuesta_lista.set()
        return True
