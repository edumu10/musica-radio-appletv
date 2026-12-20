#!/usr/bin/env bash
# Actualiza yt-dlp y spotDL (YouTube y Spotify cambian a menudo) y reinicia el panel.
# Lo mismo que el botón «Actualizar ahora» de la pestaña Ajustes.
#
#   sudo bash /opt/panel-descargas/actualizar.sh
set -euo pipefail
DESTINO=/opt/panel-descargas
DUENO=$(stat -c %U "$DESTINO/venv")
sudo -u "$DUENO" -H "$DESTINO/venv/bin/python" -m pip install --upgrade "yt-dlp[default]" spotdl
systemctl restart panel-descargas
echo "Actualizado y reiniciado."
