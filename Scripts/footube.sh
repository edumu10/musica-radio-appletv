#!/bin/bash
# Trae FooTube a Vendor/footube para compilarla como módulo dentro de Salón.
# La versión es fija: para subirla, cambia COMMIT. FooTube no se edita aquí;
# lo poco que hay que adaptar lo hace Scripts/adaptar_footube.py sobre la copia.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="https://github.com/edumu10/footube-newpipe-tvos"
COMMIT="c74faff6495f8051c98651f42f286c09f930b24e"
DEST="Vendor/footube"

if [ "$(cat "$DEST/.commit" 2>/dev/null || true)" != "$COMMIT" ]; then
  rm -rf "$DEST"
  mkdir -p "$DEST"
  git -C "$DEST" init -q
  git -C "$DEST" fetch -q --depth 1 "$REPO" "$COMMIT"
  git -C "$DEST" checkout -q FETCH_HEAD
  python3 Scripts/adaptar_footube.py "$DEST" "${COMMIT:0:7}"
  echo "$COMMIT" > "$DEST/.commit"
fi
