#!/bin/sh
# Se ejecuta UNA vez en la consola de dockge para activar la actualización
# automática del descargador (cada 30 min, solo si hay versión nueva en main
# y pasa los tests). Para desactivarla: rm /etc/cron.d/ytdl-autoupdate
set -eu
DIR=/opt/stacks/ytdl
curl -fsSLo "$DIR/autoupdate.sh" \
  https://raw.githubusercontent.com/edumu10/musica-radio-appletv/main/service/autoupdate.sh
chmod +x "$DIR/autoupdate.sh"
{
  printf '*/30 * * * * root %s/autoupdate.sh\n' "$DIR"
  # Botón «Buscar actualización ahora» (web y app): marca en data/update-now
  printf '* * * * * root [ -f %s/data/update-now ] && rm -f %s/data/update-now && MANUAL=1 %s/autoupdate.sh\n' "$DIR" "$DIR" "$DIR"
} > /etc/cron.d/ytdl-autoupdate
echo "Actualización automática activada. Primera comprobación ahora…"
"$DIR/autoupdate.sh"
tail -n 5 /var/log/ytdl-autoupdate.log 2>/dev/null || true
