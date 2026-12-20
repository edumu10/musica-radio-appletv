#!/bin/sh
# Actualización automática del descargador (ytdl) desde GitHub.
#
# Se ejecuta en dockge al abrir la app en la tele o con el botón (cron, ver instalar-autoupdate.sh).
# 1. Mira el último commit de la rama main que toca service/.
# 2. Si ya está instalado, no hace nada.
# 3. Si hay descargas en marcha, espera a la siguiente vuelta.
# 4. Construye la imagen nueva aparte y le pasa los tests (pytest).
#    Si algún test falla, NO instala nada y lo apunta en el registro.
# 5. Copia los archivos (nunca toca data/), guarda copia .bak y reinicia ytdl.
#
# Registro: /var/log/ytdl-autoupdate.log
set -eu

REPO="edumu10/musica-radio-appletv"
BRANCH="main"
DIR="/opt/stacks/ytdl"
LOG="/var/log/ytdl-autoupdate.log"
STATE="$DIR/.deployed-sha"

log() {
    echo "$(date '+%F %T') $*" >> "$LOG"
    # Copia corta para la web/app del descargador (carpeta compartida).
    mkdir -p "$DIR/data" && tail -n 20 "$LOG" > "$DIR/data/autoupdate.log" 2>/dev/null || true
}
# El registro nunca pasa de ~1 MB.
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 1000000 ]; then
    tail -n 500 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi

# Nunca dos a la vez (la automática y el botón).
exec 9>/var/lock/ytdl-autoupdate.lock
flock -n 9 || exit 0
[ "${MANUAL:-0}" = "1" ] && log "Buscando actualización (pedida a mano)…"

sha=$(curl -fsS "https://api.github.com/repos/$REPO/commits?sha=$BRANCH&path=service&per_page=1" \
      | grep -m1 '"sha"' | cut -d'"' -f4) || { log "GitHub no responde"; exit 0; }
[ -n "$sha" ] || exit 0
if [ "$(cat "$STATE" 2>/dev/null || true)" = "$sha" ]; then
    [ "${MANUAL:-0}" = "1" ] && log "Ya tienes la última versión ($(echo "$sha" | cut -c1-7))"
    exit 0
fi

active=$(docker exec ytdl python3 -c "import json,urllib.request
j=json.load(urllib.request.urlopen('http://127.0.0.1:8090/api/jobs',timeout=10))
print(sum(1 for x in j if x.get('status') not in ('hecho','error','ya existe')))" 2>/dev/null || echo 0)
if [ "$active" != "0" ]; then
    log "Versión nueva $(echo "$sha" | cut -c1-7) esperando: $active descargas en marcha"
    exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/$sha" | tar -xz -C "$tmp" --strip-components=1
src="$tmp/service"
[ -f "$src/app.py" ] && [ -f "$src/Dockerfile" ] || { log "Descarga incompleta de $sha"; exit 0; }

log "Probando versión $sha"
if ! docker build -q -t ytdl-candidate "$src" >> "$LOG" 2>&1; then
    log "Falló la construcción de $sha: no se instala"; exit 0
fi
if ! docker run --rm --entrypoint python ytdl-candidate -m pytest -q /tests >> "$LOG" 2>&1; then
    log "Tests fallidos en $sha: no se instala (sigue la versión anterior)"
    docker image rm ytdl-candidate >/dev/null 2>&1 || true
    exit 0
fi
docker image rm ytdl-candidate >/dev/null 2>&1 || true

for f in app.py Dockerfile compose.yaml; do
    [ -f "$DIR/$f" ] && cp "$DIR/$f" "$DIR/$f.bak"
done
cp "$src/app.py" "$src/Dockerfile" "$src/compose.yaml" "$src/autoupdate.sh" "$DIR/"
rm -rf "$DIR/tests" && cp -r "$src/tests" "$DIR/tests"
chmod +x "$DIR/autoupdate.sh"

cd "$DIR"
if docker compose up -d --build >> "$LOG" 2>&1; then
    echo "$sha" > "$STATE"
    cp "$STATE" "$DIR/data/deployed-sha" 2>/dev/null || true
    log "Instalada versión $(echo "$sha" | cut -c1-7)"
else
    log "Error al arrancar $sha: vuelvo a la anterior"
    for f in app.py Dockerfile compose.yaml; do
        [ -f "$f.bak" ] && cp "$f.bak" "$f"
    done
    docker compose up -d --build >> "$LOG" 2>&1 || true
fi
