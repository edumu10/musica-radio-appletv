"""Localiza spotDL y lo lanza por lotes con una lista de URLs de Spotify (versión Linux)."""

from __future__ import annotations

import os
import shlex
import signal
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
URLS_PER_BATCH = 60

# spotDL va instalado en el mismo entorno de Python que el panel.
_CANDIDATES = ([sys.executable], ["python3.12"], ["python3.13"], ["python3.11"], ["python3"])


def _has_spotdl(python_cmd: list[str]) -> bool:
    try:
        result = subprocess.run([*python_cmd, "-m", "spotdl", "--version"],
                                cwd=ROOT, capture_output=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return result.returncode == 0


def find_python() -> list[str] | None:
    """Primer intérprete que tenga spotDL. SPOTDL_PYTHON (en spotify.env) va primero."""
    configured = os.getenv("SPOTDL_PYTHON", "").strip()
    # En Windows el .env traía "py -3.12": eso aquí no existe, se ignora.
    candidates = ([shlex.split(configured)] if configured and not configured.startswith("py ") else [])
    candidates += [list(c) for c in _CANDIDATES]
    seen: set[tuple[str, ...]] = set()
    for command in candidates:
        if tuple(command) in seen:
            continue
        seen.add(tuple(command))
        if _has_spotdl(command):
            return command
    return None


def _extra_args() -> list[str]:
    args = shlex.split(os.getenv("SPOTDL_ARGS", "").strip())
    audio_format = os.getenv("SPOTDL_FORMAT", "").strip()
    if audio_format and "--format" not in args:
        args += ["--format", audio_format]
    return args


def build_commands(python_cmd: list[str], urls: list[str], output_template: str) -> list[list[str]]:
    """Un comando por lote: spotDL recibe las URLs como argumentos sueltos
    (spotDL 4.6 no acepta un .txt de URLs: lo tomaría como una búsqueda)."""
    base = [*python_cmd, "-m", "spotdl", "download"]
    tail = ["--output", output_template, "--print-errors", *_extra_args()]
    return [[*base, *urls[start:start + URLS_PER_BATCH], *tail]
            for start in range(0, len(urls), URLS_PER_BATCH)]


def format_command(command: list[str]) -> str:
    return shlex.join(str(part) for part in command)


def start(command: list[str]) -> subprocess.Popen[str]:
    return subprocess.Popen(
        command,
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        env={**os.environ, "PYTHONIOENCODING": "utf-8", "PYTHONUTF8": "1", "TERM": "dumb"},
        start_new_session=True,  # así se puede cortar spotDL junto con sus ffmpeg
    )


def stop(process: subprocess.Popen[str]) -> None:
    """Corta spotDL y sus hijos (ffmpeg), no solo el proceso principal."""
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        process.terminate()
