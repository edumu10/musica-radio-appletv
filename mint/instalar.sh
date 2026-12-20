#!/usr/bin/env bash
# Instala el Panel de descargas en Linux Mint (o Ubuntu/Debian).
#
#   sudo bash instalar.sh
#
# Se puede volver a ejecutar sin problema: actualiza el programa y conserva tus ajustes.
set -euo pipefail

DESTINO=/opt/panel-descargas
PUERTO=8080
PUERTO_TV=8090   # API de la app «Música y Radio» del Apple TV (tv_api.py)
SERVICIO=panel-descargas
CRED_DIR=/etc/panel-descargas

# Unidades del NAS: "carpeta de red|punto de montaje|nombre"
# Si cambian las IPs se pueden pasar al ejecutar (sudo -E conserva las variables):
#   IP_ROUTER=192.168.8.1 IP_MINT=192.168.8.113 sudo -E bash instalar.sh
IP_ROUTER=${IP_ROUTER:-192.168.8.1}
IP_MINT=${IP_MINT:-$(hostname -I 2>/dev/null | awk '{print $1}')}
IP_MINT=${IP_MINT:-192.168.8.113}
UNIDADES=(
  "//$IP_ROUTER/disk1_part1|/mnt/nas/router|router"
  "//$IP_MINT/musica|/mnt/nas/musica|musica"
)

verde() { printf '\e[1;32m%s\e[0m\n' "$*"; }
amarillo() { printf '\e[1;33m%s\e[0m\n' "$*"; }
rojo() { printf '\e[1;31m%s\e[0m\n' "$*"; }
paso() { printf '\n\e[1;34m==> %s\e[0m\n' "$*"; }

if [[ $EUID -ne 0 ]]; then
  rojo "Ejecútalo con sudo:  sudo bash instalar.sh"
  exit 1
fi
USUARIO=${SUDO_USER:-}
if [[ -z $USUARIO || $USUARIO == root ]]; then
  rojo "Ejecútalo con sudo desde tu usuario normal (no desde root)."
  exit 1
fi
GRUPO=$(id -gn "$USUARIO")
CASA=$(getent passwd "$USUARIO" | cut -d: -f6)
ORIGEN=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# ¿La carpeta de red //IP/recurso es de este mismo equipo?
es_local() {
  local ip=${1#//}
  ip=${ip%%/*}
  hostname -I | tr ' ' '\n' | grep -qx "$ip"
}
como_usuario() { sudo -u "$USUARIO" -H env PATH="$DESTINO/bin:$PATH" "$@"; }

# --------------------------------------------------------------------------- paquetes
paso "Instalando paquetes del sistema"
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  python3 python3-venv python3-pip ffmpeg rsync cifs-utils mkvtoolnix curl unzip ca-certificates >/dev/null
verde "Paquetes listos."

# --------------------------------------------------------------------------- programa
paso "Copiando el programa a $DESTINO"
mkdir -p "$DESTINO/bin" "$DESTINO/static" "$DESTINO/datos-tv"
if [[ $ORIGEN != "$DESTINO" ]]; then
  cp -f "$ORIGEN"/*.py "$ORIGEN"/*.sh "$ORIGEN"/*.md "$ORIGEN/requirements.txt" \
        "$ORIGEN/spotify.env.example" "$DESTINO/"
  cp -f "$ORIGEN"/static/* "$DESTINO/static/"
  if [[ -d $ORIGEN/tests ]]; then rm -rf "$DESTINO/tests" && cp -r "$ORIGEN/tests" "$DESTINO/tests"; fi
fi
chmod +x "$DESTINO"/*.sh
chmod 700 "$DESTINO/datos-tv"
[[ -f $DESTINO/spotify.env ]] || cp "$DESTINO/spotify.env.example" "$DESTINO/spotify.env"
chown -R "$USUARIO:$GRUPO" "$DESTINO"
verde "Programa copiado."

# --------------------------------------------------------------------------- Python
paso "Preparando Python"
PY=python3
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'; then
  # spotDL necesita Python 3.11+. Linux Mint 21 trae 3.10: se baja uno aparte con uv.
  amarillo "Tu Python es $(python3 -V | cut -d' ' -f2) y spotDL necesita 3.11 o más. Bajo Python 3.12 aparte (no toca el del sistema)."
  if [[ ! -x $DESTINO/bin/uv ]]; then
    curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$DESTINO/bin" UV_NO_MODIFY_PATH=1 sh >/dev/null
    chown -R "$USUARIO:$GRUPO" "$DESTINO/bin"
  fi
  como_usuario "$DESTINO/bin/uv" python install 3.12 >/dev/null
  PY=$(como_usuario "$DESTINO/bin/uv" python find 3.12)
fi
if [[ ! -x $DESTINO/venv/bin/python ]] || ! "$DESTINO/venv/bin/python" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'; then
  rm -rf "$DESTINO/venv"
  como_usuario "$PY" -m venv "$DESTINO/venv"
fi
como_usuario "$DESTINO/venv/bin/python" -m pip install -q --upgrade pip
paso "Instalando yt-dlp, spotDL, Flask y Playwright (tarda unos minutos)"
como_usuario "$DESTINO/venv/bin/python" -m pip install -q --upgrade -r "$DESTINO/requirements.txt"
verde "Python $("$DESTINO/venv/bin/python" -V | cut -d' ' -f2) listo."

paso "Instalando Chromium para leer la web de Spotify"
"$DESTINO/venv/bin/python" -m playwright install-deps chromium >/dev/null
como_usuario "$DESTINO/venv/bin/python" -m playwright install chromium >/dev/null
verde "Chromium listo."

# --------------------------------------------------------------------------- Deno
paso "Instalando Deno (YouTube obliga a ejecutar JavaScript)"
case $(uname -m) in
  x86_64) ARQ=x86_64-unknown-linux-gnu ;;
  aarch64|arm64) ARQ=aarch64-unknown-linux-gnu ;;
  *) ARQ="" ;;
esac
if [[ -n $ARQ ]]; then
  TMP=$(mktemp -d)
  curl -fsSL -o "$TMP/deno.zip" "https://github.com/denoland/deno/releases/latest/download/deno-$ARQ.zip"
  unzip -o -q "$TMP/deno.zip" -d "$DESTINO/bin"
  chmod +x "$DESTINO/bin/deno"
  rm -rf "$TMP"
  chown -R "$USUARIO:$GRUPO" "$DESTINO/bin"
  verde "Deno $("$DESTINO/bin/deno" --version | head -1 | cut -d' ' -f2) listo."
else
  amarillo "No hay Deno para este procesador ($(uname -m)). Instalo Node en su lugar."
  apt-get install -y -qq nodejs >/dev/null
fi

# --------------------------------------------------------------------------- NAS
paso "Unidades del NAS"
CONFIGURAR=s
if grep -q "# panel-descargas" /etc/fstab; then
  if [[ -t 0 ]]; then
    read -rp "Las unidades del NAS ya están configuradas. ¿Volver a configurarlas? [s/N]: " CONFIGURAR
    CONFIGURAR=${CONFIGURAR:-n}
  else
    CONFIGURAR=n
    amarillo "Sin terminal no puedo preguntar: se conservan las unidades del NAS ya configuradas."
  fi
fi
if [[ ${CONFIGURAR,,} == s* ]]; then
  mkdir -p "$CRED_DIR"
  chmod 700 "$CRED_DIR"
  cp /etc/fstab "/etc/fstab.antes-panel-$(date +%Y%m%d%H%M%S)"
  sed -i '/# panel-descargas/d' /etc/fstab
  UID_U=$(id -u "$USUARIO")
  GID_U=$(id -g "$USUARIO")
  mkdir -p /mnt/nas
  for unidad in "${UNIDADES[@]}"; do
    IFS='|' read -r RED MONTAJE NOMBRE <<<"$unidad"
    echo
    echo "Carpeta de red $RED  →  $MONTAJE"
    if es_local "$RED"; then
      # La carpeta compartida es de ESTE equipo: se usa directamente, sin pasar por la red.
      RECURSO=${RED##*/}
      RUTA=$(testparm -s --section-name="$RECURSO" --parameter-name=path 2>/dev/null || true)
      echo "  Esta carpeta compartida está en este mismo equipo."
      if [[ -n $RUTA && -d $RUTA ]]; then
        echo "  Samba dice que «$RECURSO» es la carpeta $RUTA"
      else
        RUTA=""
      fi
      read -rp "  Carpeta local de «$RECURSO» [${RUTA:-escríbela}]: " OTRA
      RUTA=${OTRA:-$RUTA}
      if [[ -z $RUTA || ! -d $RUTA ]]; then
        rojo "  La carpeta «$RUTA» no existe. Vuelve a ejecutar el instalador cuando la tengas."
        continue
      fi
      [[ -d $MONTAJE && ! -L $MONTAJE ]] && rmdir "$MONTAJE" 2>/dev/null || true
      ln -sfn "$RUTA" "$MONTAJE"
      verde "  $MONTAJE apunta a $RUTA"
      continue
    fi
    read -rp "  Usuario (Enter = sin usuario / invitado): " U
    OPC="uid=$UID_U,gid=$GID_U,file_mode=0664,dir_mode=0775,iocharset=utf8,_netdev,nofail,x-systemd.automount,x-systemd.idle-timeout=0,x-systemd.mount-timeout=30"
    if [[ -n $U ]]; then
      read -rsp "  Contraseña: " P
      echo
      printf 'username=%s\npassword=%s\n' "$U" "$P" >"$CRED_DIR/$NOMBRE.cred"
      chmod 600 "$CRED_DIR/$NOMBRE.cred"
      OPC="credentials=$CRED_DIR/$NOMBRE.cred,$OPC"
    else
      OPC="guest,$OPC"
    fi
    mkdir -p "$MONTAJE"
    echo "$RED $MONTAJE cifs $OPC 0 0 # panel-descargas" >>/etc/fstab
  done
  systemctl daemon-reload
  systemctl restart remote-fs.target || true
fi
for unidad in "${UNIDADES[@]}"; do
  IFS='|' read -r RED MONTAJE NOMBRE <<<"$unidad"
  if [[ -L $MONTAJE ]]; then
    if sudo -u "$USUARIO" test -w "$MONTAJE/"; then
      verde "  ✔ $MONTAJE → $(readlink "$MONTAJE") (carpeta de este equipo)"
    else
      amarillo "  ✖ $USUARIO no puede escribir en $(readlink "$MONTAJE")."
      amarillo "    Arréglalo con: sudo chown -R $USUARIO: \"$(readlink "$MONTAJE")\"  (o dale permisos de grupo)"
    fi
    continue
  fi
  if timeout 40 ls "$MONTAJE" >/dev/null 2>&1 && findmnt -t cifs "$MONTAJE" >/dev/null 2>&1; then
    verde "  ✔ $RED montada en $MONTAJE"
  else
    amarillo "  ✖ No pude abrir $RED en $MONTAJE."
    amarillo "    ¿Está encendido el NAS? ¿Usuario y contraseña bien? Mira: sudo dmesg | grep -i cifs | tail"
    amarillo "    Si es un NAS antiguo, añade vers=2.0 (o vers=1.0) a su línea en /etc/fstab y ejecuta: sudo mount -a"
  fi
done

# --------------------------------------------------------------------------- datos del Docker antiguo
# La API de la tele estaba antes en el Docker «ytdl» de Proxmox. Si aún responde, se traen
# los canales seguidos y la copia de ajustes de la app (sin contraseñas). Solo la primera vez.
VIEJO=${DESCARGADOR_VIEJO:-http://192.168.8.165:8090}
for par in "channels|channels.json" "app-backup|app-backup.json"; do
  IFS='|' read -r RUTA ARCHIVO <<<"$par"
  [[ -s $DESTINO/datos-tv/$ARCHIVO ]] && continue
  if curl -fsS --max-time 10 "$VIEJO/api/$RUTA" -o "$DESTINO/datos-tv/$ARCHIVO.tmp" 2>/dev/null \
     && "$DESTINO/venv/bin/python" -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d and "error" not in d else 1)' \
        "$DESTINO/datos-tv/$ARCHIVO.tmp" 2>/dev/null; then
    mv "$DESTINO/datos-tv/$ARCHIVO.tmp" "$DESTINO/datos-tv/$ARCHIVO"
    chmod 600 "$DESTINO/datos-tv/$ARCHIVO"
    verde "Traído del descargador antiguo: $ARCHIVO"
  else
    rm -f "$DESTINO/datos-tv/$ARCHIVO.tmp"
  fi
done
chown -R "$USUARIO:$GRUPO" "$DESTINO/datos-tv"

# --------------------------------------------------------------------------- servicio
paso "Dejando el panel como servicio (arranca solo al encender el Mint)"
cat >/etc/systemd/system/$SERVICIO.service <<EOF
[Unit]
Description=Panel de descargas (YouTube, Spotify, Real-Debrid, copia espejo y API del Apple TV)
Wants=network-online.target
After=network-online.target remote-fs.target

[Service]
User=$USUARIO
Group=$GRUPO
WorkingDirectory=$DESTINO
Environment=PATH=$DESTINO/bin:$DESTINO/venv/bin:/usr/local/bin:/usr/bin:/bin
Environment=HOME=$CASA
Environment=PYTHONUNBUFFERED=1
Environment=PANEL_PUERTO=$PUERTO
Environment=TV_PUERTO=$PUERTO_TV
Environment=PANEL_URL=http://$IP_MINT:$PUERTO
ExecStart=$DESTINO/venv/bin/python $DESTINO/app.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
if ! systemctl enable --now $SERVICIO >/dev/null 2>&1; then
  amarillo "No pude activar el servicio al arranque. Mira qué pasa con: journalctl -u $SERVICIO -n 50"
fi
systemctl restart $SERVICIO || true

if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow from 192.168.0.0/16 to any port $PUERTO proto tcp >/dev/null
  ufw allow from 192.168.0.0/16 to any port $PUERTO_TV proto tcp >/dev/null
  verde "Cortafuegos: abiertos los puertos $PUERTO y $PUERTO_TV para la red de casa."
fi

sleep 3
IP=$(hostname -I | awk '{print $1}')
echo
if systemctl is-active --quiet $SERVICIO; then
  verde "¡Listo! Abre en el navegador de cualquier equipo de casa:"
  verde "    http://$IP:$PUERTO"
  verde "La app del Apple TV usa: http://$IP:$PUERTO_TV  (Ajustes de la app → Descargador)"
else
  rojo "El panel no ha arrancado. Mira qué pasa con:  journalctl -u $SERVICIO -n 50"
fi
echo
echo "Si tenías claves de Spotify en el .env de Windows, cópialas en $DESTINO/spotify.env"
echo "y reinicia con: sudo systemctl restart $SERVICIO"
