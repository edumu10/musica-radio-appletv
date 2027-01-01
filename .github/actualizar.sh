#!/bin/bash
# Pone en Scripts/ la última versión publicada de FooTube y de Butaca.
# No va en Scripts/ para que cambiarlo no cuente como cambio de la app.
# Escribe en GITHUB_OUTPUT: cambios (sí/no) y texto.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${GITHUB_OUTPUT:-/dev/stdout}"
TEXTO=""

poner() { # nombre, repositorio, script
  local tag commit actual
  # releases/latest lleva a la última versión que no esté marcada como «pre-release».
  tag=$(curl -fsS --retry 3 -o /dev/null -w '%{redirect_url}' "https://github.com/$2/releases/latest")
  tag=${tag##*/tag/}
  [[ "$tag" =~ ^v[0-9][0-9A-Za-z.-]*$ ]] || { echo "::error::No encuentro la última versión de $1"; exit 1; }
  commit=$(git ls-remote "https://github.com/$2" "refs/tags/$tag" "refs/tags/$tag^{}" | tail -1 | cut -f1)
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::No encuentro el código de $1 $tag"; exit 1; }
  actual=$(sed -nE 's/^COMMIT="([0-9a-f]+)".*/\1/p' "$3")
  if [ "$actual" = "$commit" ]; then
    echo "$1 ya está en $tag."
  else
    sed -i -E "s/^COMMIT=.*/COMMIT=\"$commit\"   # $tag/" "$3"
    TEXTO="${TEXTO:+$TEXTO y }$1 $tag"
  fi
}

poner FooTube edumu10/footube-newpipe-tvos Scripts/footube.sh
poner Butaca edumu10/butaca Scripts/butaca.sh
if [ -n "$TEXTO" ]; then echo "cambios=sí" >> "$OUT"; else echo "cambios=no" >> "$OUT"; fi
echo "texto=$TEXTO" >> "$OUT"
