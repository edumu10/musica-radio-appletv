#!/usr/bin/env python3
"""Adapta la copia descargada de Butaca para ser un módulo de Salón.

Los cambios obligatorios paran la compilación si Butaca ha cambiado tanto
que ya no encajan; los de texto solo avisan.
"""
import pathlib
import re
import sys

OBLIGATORIOS = [
    # Solo puede haber un punto de entrada, y es el de Salón.
    ("Sources/ButacaApp.swift", "@main\nstruct ButacaApp: App", "struct ButacaApp: App"),
    # El aviso de la copia de seguridad se usa también desde ButacaSection.
    ("Sources/ButacaApp.swift", "private struct ApprovalPrompt", "struct ApprovalPrompt"),
    # Salón tiene que enterarse de cuándo hay un vídeo, para pausar la música.
    ("Sources/Updater.swift", "    var playing = false\n", "    @Published var playing = false\n"),
]
DE_TEXTO = [
    ("Sources/SearchView.swift",
     'Text("Butaca \\(updater.version) (\\(updater.build))")',
     'Text("Butaca \\(updater.version)")'),
    ("Sources/SearchView.swift",
     'Button("Buscar actualización") { Task { await updater.check() } }.disabled(updater.busy)',
     'Text("Se actualiza junto con Salón.").font(.callout).foregroundStyle(.secondary)'),
]


def cambiar(raiz: pathlib.Path, archivo: str, antes: str, despues: str) -> bool:
    ruta = raiz / archivo
    texto = ruta.read_text(encoding="utf-8") if ruta.exists() else ""
    if texto.count(antes) != 1:
        return False
    ruta.write_text(texto.replace(antes, despues), encoding="utf-8")
    return True


def main() -> int:
    raiz = pathlib.Path(sys.argv[1])
    for cambio in OBLIGATORIOS:
        if not cambiar(raiz, *cambio):
            print(f"::error::Butaca ha cambiado: no encuentro «{cambio[1]}» en {cambio[0]}")
            return 1
    for cambio in DE_TEXTO:
        if not cambiar(raiz, *cambio):
            print(f"::warning::Butaca ha cambiado: texto sin adaptar en {cambio[0]}")
    version = re.search(r'MARKETING_VERSION: "([^"]+)"',
                        (raiz / "project.yml").read_text(encoding="utf-8"))
    if not version:
        print("::error::No encuentro la versión de Butaca en su project.yml")
        return 1
    (raiz / "Sources/ButacaVersion.swift").write_text(
        f'enum ButacaVersion {{ static let text = "{version.group(1)}" }}\n', encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
