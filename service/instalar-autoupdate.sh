#!/bin/sh
# Se ejecuta UNA vez en la consola de dockge para activar la actualización
# del descargador al abrir la app (o con el botón), solo si hay versión nueva
# en main y pasa los tests. Para desactivarla: rm /etc/cron.d/ytdl-autoupdate
set -eu
DIR=/opt/stacks/ytdl
curl -fsSLo "$DIR/autoupdate.sh" \
  https://raw.githubusercontent.com/edumu10/musica-radio-appletv/main/service/autoupdate.sh
chmod +x "$DIR/autoupdate.sh"
{
  # Al abrir la app en la tele, o con el botón «Buscar actualización ahora»
  # (web y Ajustes), el descargador deja la marca data/update-now
  printf '* * * * * root [ -f %s/data/update-now ] && rm -f %s/data/update-now && MANUAL=1 %s/autoupdate.sh\n' "$DIR" "$DIR" "$DIR"
} > /etc/cron.d/ytdl-autoupdate
echo "Actualización automática activada. Primera comprobación ahora…"
"$DIR/autoupdate.sh"
tail -n 5 /var/log/ytdl-autoupdate.log 2>/dev/null || true
