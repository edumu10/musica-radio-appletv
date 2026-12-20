#!/usr/bin/env python3
"""Chequeo estático de CI (mejoras 1 y 2).

Rompe el build si:
- aparece un Button con la acción vacía (salvo role: .cancel, que
  cierra la alerta por sí mismo);
- la preparación/sondeo de vídeo de YouTube (/api/play/...) aparece
  fuera de VideoPlayback.swift, la única vía de reproducción;
- Inicio, Buscar o YouTube dejan de usar VideoPlayback.

No sustituye a probar en la tele, pero caza el botón muerto y la
copia divergente antes de publicar la Release.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "MusicaRadioTV" / "Sources"
SHARED = "VideoPlayback.swift"
MUST_USE_SHARED = ["HomeView.swift", "SearchView.swift", "YouTubeView.swift"]

EMPTY_BUTTON = re.compile(r"Button\s*(?:\([^)]*\))?\s*\{\s*\}")
PLAY_API = re.compile(r"/api/play/")


def main() -> int:
    problems = []
    for path in sorted(SOURCES.glob("*.swift")):
        text = path.read_text(encoding="utf-8")
        for m in EMPTY_BUTTON.finditer(text):
            if "role: .cancel" in m.group(0):
                continue
            line = text[: m.start()].count("\n") + 1
            problems.append(f"{path.name}:{line}: Button sin acción")
        if path.name != SHARED and PLAY_API.search(text):
            problems.append(
                f"{path.name}: usa /api/play/ fuera de {SHARED} "
                "(vía única de reproducción)")
    # La barra de reproducción debe ir en el layout (VStack bajo el
    # TabView), no superpuesta en el ZStack: superpuesta el foco del
    # mando no bajaba hasta ella («Reproductor» inalcanzable, foto de
    # Eduardo 20-12-2026).
    app = (SOURCES / "App.swift").read_text(encoding="utf-8")
    if "VStack(spacing: 0) {" not in app or "playerBar" not in app:
        problems.append("App.swift: la barra de reproducción no está "
                        "en el layout (foco inalcanzable)")
    if "playerBarHeight + 12" in app:
        problems.append("App.swift: hueco de barra superpuesta; la barra "
                        "debe ocupar su sitio en el VStack")
    for name in MUST_USE_SHARED:
        if "VideoPlayback." not in (SOURCES / name).read_text(encoding="utf-8"):
            problems.append(f"{name}: no usa VideoPlayback (vía única)")
    if problems:
        print("Chequeo de botones/reproducción FALLA:")
        for p in problems:
            print(" -", p)
        return 1
    print("Chequeo de botones/reproducción OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
