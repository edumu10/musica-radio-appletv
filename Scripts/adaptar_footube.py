#!/usr/bin/env python3
"""Adapta la copia descargada de FooTube para ser un módulo de Salón.

Los cambios obligatorios paran la compilación si FooTube ha cambiado tanto
que ya no encajan; los de texto solo avisan.
"""
import pathlib
import re
import shutil
import sys

from adaptar_butaca import cambiar

OBLIGATORIOS = [
    # Solo puede haber un punto de entrada, y es el de Salón.
    ("App/FooTubeApp.swift", "@main\nstruct FooTubeApp: App", "struct FooTubeApp: App"),
    # La barra de pestañas está en una pantalla abierta sobre el lanzador, no en la raíz.
    ("App/tvOS/TabBarRestorer.swift",
     "controller.view.window?.rootViewController?.presentedViewController == nil",
     "controller.estaDelante"),
    ("App/tvOS/TabBarRestorer.swift",
     ".compactMap(\\.rootViewController)\n",
     ".compactMap(\\.rootViewController)\n            .flatMap(\\.conLoPresentado)\n"),
]
DE_TEXTO = [
    ("App/SettingsParts.swift",
     'return "\\(short) (\\(build))"',
     'return "\\(FooTubeVersion.text), en Salón \\(short) (\\(build))"'),
]


def main() -> int:
    raiz = pathlib.Path(sys.argv[1])
    for cambio in OBLIGATORIOS:
        if not cambiar(raiz, *cambio):
            print(f"::error::FooTube ha cambiado: no encuentro «{cambio[1]}» en {cambio[0]}")
            return 1
    for cambio in DE_TEXTO:
        if not cambiar(raiz, *cambio):
            print(f"::warning::FooTube ha cambiado: texto sin adaptar en {cambio[0]}")
    version = re.search(r'MARKETING_VERSION: "([^"]+)"',
                        (raiz / "project.yml").read_text(encoding="utf-8"))
    if not version:
        print("::error::No encuentro la versión de FooTube en su project.yml")
        return 1
    (raiz / "App/FooTubeVersion.swift").write_text(
        f'enum FooTubeVersion {{ static let text = "{version.group(1)} ({sys.argv[2]})" }}\n',
        encoding="utf-8")
    # FooTube busca su dibujo en la app principal. Solo ese: los iconos son los de Salón.
    dibujo = "Assets.xcassets/AppArtwork.imageset"
    recursos = raiz / "Recursos.xcassets"
    shutil.copytree(raiz / "App" / dibujo, recursos / "AppArtwork.imageset")
    shutil.copy(raiz / "App/Assets.xcassets/Contents.json", recursos / "Contents.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
