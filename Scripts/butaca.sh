#!/bin/bash
# Trae Butaca a Vendor/butaca para compilarla como módulo dentro de Salón.
# La versión es fija: para subirla, cambia COMMIT. Butaca no se edita aquí;
# lo poco que hay que adaptar lo hace Scripts/adaptar_butaca.py sobre la copia.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="https://github.com/edumu10/butaca"
COMMIT="3fb316dc89f455949d579a79a92b9789ac0350f2"   # 0.9.6
DEST="Vendor/butaca"

if [ "$(cat "$DEST/.commit" 2>/dev/null || true)" != "$COMMIT" ]; then
  rm -rf "$DEST"
  mkdir -p "$DEST"
  git -C "$DEST" init -q
  git -C "$DEST" fetch -q --depth 1 "$REPO" "$COMMIT"
  git -C "$DEST" checkout -q FETCH_HEAD
  python3 Scripts/adaptar_butaca.py "$DEST"
  echo "$COMMIT" > "$DEST/.commit"
fi
# Reproductor VLC, con la misma versión y comprobación que usa Butaca.
"$DEST/Scripts/vlckit.sh"
