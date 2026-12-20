#!/usr/bin/env bash
# Actualiza el panel de descargas del Mint (y la API de la tele) desde GitHub.
#
# Lo lanza el propio panel cuando la app del Apple TV se abre o con el botón
# «Buscar actualización ahora» (Ajustes de la app o página :8090). Se ejecuta como el
# usuario del panel, sin sudo:
#   1. Mira el último commit de la rama main que toca la carpeta mint/.
#   2. Si ya está instalado, no hace nada.
#   3. Baja esa versión aparte y le pasa los tests (pytest). Si falla alguno, NO instala.
#   4. Guarda copia de la versión actual en .anterior/, copia los archivos nuevos
#      (nunca toca ajustes.json, colas, historial ni datos-tv/) y sale con código 10:
#      el panel se reinicia solo en cuanto no haya descargas en marcha.
#
# Registro corto: datos-tv/autoupdate.log (lo enseñan la app y la página :8090);
# la salida de pip y de los tests, en datos-tv/autoupdate-detalle.log.
set -euo pipefail

REPO="edumu10/musica-radio-appletv"
BRANCH="${RAMA:-main}"   # RAMA=otra-rama solo para probar
DIR=${PANEL_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}
# Este script se sobrescribe a sí mismo al instalar: se ejecuta desde una copia.
if [[ -z ${PANEL_DIR:-} ]]; then
    copia=$(mktemp)
    cp "${BASH_SOURCE[0]}" "$copia"
    PANEL_DIR=$DIR exec bash "$copia" "$@"
fi
trap 'rm -f "${BASH_SOURCE[0]}"' EXIT
DATOS=${YTDL_DATA:-$DIR/datos-tv}
LOG="$DATOS/autoupdate.log"
DETALLE="$DATOS/autoupdate-detalle.log"   # salida de pip y pytest de la última prueba
STATE="$DATOS/deployed-sha"
PY="$DIR/venv/bin/python"
[[ -x $PY ]] || PY=python3
mkdir -p "$DATOS"

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
if [[ -f $LOG && $(wc -c < "$LOG") -gt 200000 ]]; then
    tail -n 300 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi

# Nunca dos a la vez.
exec 9>"$DATOS/.autoupdate.lock"
flock -n 9 || exit 0
[[ ${MANUAL:-0} == 1 ]] && log "Buscando actualización…"

json=$(curl -fsS --max-time 20 "https://api.github.com/repos/$REPO/commits?sha=$BRANCH&path=mint&per_page=1") \
    || { log "GitHub no responde"; exit 0; }
sha=$(printf '%s\n' "$json" | grep -m1 '"sha"' | cut -d'"' -f4 || true)
[[ -n $sha ]] || exit 0
if [[ "$(cat "$STATE" 2>/dev/null || true)" == "$sha" ]]; then
    [[ ${MANUAL:-0} == 1 ]] && log "Ya tienes la última versión (${sha:0:7})"
    exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp" "${BASH_SOURCE[0]}"' EXIT
curl -fsSL --max-time 300 "https://codeload.github.com/$REPO/tar.gz/$sha" | tar -xz -C "$tmp" --strip-components=1
src="$tmp/mint"
[[ -f $src/app.py && -f $src/tv_api.py && -d $src/tests ]] || { log "Descarga incompleta de ${sha:0:7}"; exit 0; }

log "Probando versión ${sha:0:7}"
: > "$DETALLE"
if ! cmp -s "$src/requirements.txt" "$DIR/requirements.txt"; then
    if ! "$PY" -m pip install -q -r "$src/requirements.txt" >> "$DETALLE" 2>&1; then
        log "No se pudieron instalar las dependencias de ${sha:0:7}: no se instala"; exit 0
    fi
fi
if ! (cd "$src" && YTDL_DATA="$tmp/datos-prueba" "$PY" -m pytest -q -p no:cacheprovider tests >> "$DETALLE" 2>&1); then
    log "Tests fallidos en ${sha:0:7}: no se instala (sigue la versión anterior; detalle en autoupdate-detalle.log)"
    exit 0
fi

# Copia de lo que hay ahora, por si hay que volver atrás a mano.
rm -rf "$DIR/.anterior" && mkdir -p "$DIR/.anterior"
cp -a "$DIR"/*.py "$DIR"/*.sh "$DIR/static" "$DIR/.anterior/" 2>/dev/null || true

cp -f "$src"/*.py "$src"/*.sh "$src"/*.md "$src/requirements.txt" "$DIR/"
mkdir -p "$DIR/static" && cp -f "$src"/static/* "$DIR/static/"
rm -rf "$DIR/tests" && cp -r "$src/tests" "$DIR/tests"
chmod +x "$DIR"/*.sh
if ! cmp -s "$src/instalar.sh" "$DIR/.anterior/instalar.sh" 2>/dev/null; then
    log "Aviso: cambió instalar.sh. Cuando puedas, en el Mint: sudo bash /opt/panel-descargas/instalar.sh"
fi
echo "$sha" > "$STATE"
log "Instalada versión ${sha:0:7}: el panel se reinicia en cuanto no haya descargas"
exit 10
