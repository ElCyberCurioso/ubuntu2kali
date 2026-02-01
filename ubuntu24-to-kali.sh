#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

if [ "$(id -u)" -ne 0 ]; then
  echo "Ejecuta este script como root"
  exit 1
fi

VNC_USER="${VNC_USER:-${SUDO_USER:-kali}}"
VNC_DISPLAY="${VNC_DISPLAY:-:1}"
VNC_GEOMETRY="${VNC_GEOMETRY:-1280x800}"
VNC_DEPTH="${VNC_DEPTH:-24}"

retry() {
  local -r max=5
  local -r delay=6
  local attempt=1
  while true; do
    "$@" && break
    if [ "${attempt}" -ge "${max}" ]; then
      return 1
    fi
    attempt=$((attempt + 1))
    sleep "${delay}"
  done
}

apt_repair() {
  dpkg --configure -a --force-confask,confnew,confold || true
  apt-get -o Dpkg::Options::="--force-overwrite" -f install -y
}

# 1. Instalación de prerrequisitos
retry apt-get update -y
retry apt-get install -y curl gnupg wget apt-transport-https ca-certificates openssh-server ufw openssl

# 2. Instalar el llavero de Kali de forma robusta
# Este método es a prueba de fallos y no depende de URLs específicas
echo "deb [trusted=yes] http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware" > /etc/apt/sources.list.d/kali.list
retry apt-get update -y
retry apt-get install -y kali-archive-keyring
# Ahora que tenemos las claves, corregimos el repositorio para que sea seguro
sed -i 's/\[trusted=yes\]/[signed-by=\/usr\/share\/keyrings\/kali-archive-keyring.gpg]/' /etc/apt/sources.list.d/kali.list

# 3. Forzar la preferencia por paquetes de Kali
cat > /etc/apt/preferences.d/kali <<EOF
Package: *
Pin: release a=kali-rolling
Pin-Priority: 1001
EOF

cat > /etc/apt/apt.conf.d/99kali-default-release <<EOF
APT::Default-Release "kali-rolling";
EOF

# 4. Actualización del sistema con lógica de reparación y forzado
retry apt-get update -y
if ! apt-get -o Dpkg::Options::="--force-overwrite" -y dist-upgrade; then
  apt_repair
  retry apt-get -o Dpkg::Options::="--force-overwrite" -y dist-upgrade
fi

# 5. Instalación de herramientas de Kali y escritorio
if ! retry apt-get -o Dpkg::Options::="--force-overwrite" install -y kali-linux-default kali-tools-top10; then
  apt_repair
  retry apt-get -o Dpkg::Options::="--force-overwrite" install -y kali-linux-default kali-tools-top10
fi

if ! retry apt-get install -y xfce4 xfce4-goodies tigervnc-standalone-server tigervnc-common; then
  apt_repair
  retry apt-get install -y xfce4 xfce4-goodies tigervnc-standalone-server tigervnc-common
fi

# 6. Configuración de usuario y VNC
if ! id "${VNC_USER}" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "${VNC_USER}"
fi

install -d -m 700 "/home/${VNC_USER}/.vnc"
if [ -z "${VNC_PASSWORD:-}" ]; then
  VNC_PASSWORD="$(openssl rand -base64 12)"
fi
echo "${VNC_PASSWORD}" | vncpasswd -f > "/home/${VNC_USER}/.vnc/passwd"
chown -R "${VNC_USER}:${VNC_USER}" "/home/${VNC_USER}/.vnc"
chmod 600 "/home/${VNC_USER}/.vnc/passwd"

cat > "/home/${VNC_USER}/.vnc/xstartup" <<EOF
#!/usr/bin/env bash
xrdb "\$HOME/.Xresources"
startxfce4 &
EOF
chown "${VNC_USER}:${VNC_USER}" "/home/${VNC_USER}/.vnc/xstartup"
chmod 700 "/home/${VNC_USER}/.vnc/xstartup"

# 7. Configuración de servicios (VNC y SSH)
cat > /etc/systemd/system/vncserver@.service <<EOF
[Unit]
Description=TigerVNC server
After=network.target

[Service]
Type=forking
User=%i
PAMName=login
PIDFile=/home/%i/.vnc/%H${VNC_DISPLAY}.pid
ExecStartPre=-/usr/bin/vncserver -kill ${VNC_DISPLAY}
ExecStart=/usr/bin/vncserver ${VNC_DISPLAY} -geometry ${VNC_GEOMETRY} -depth ${VNC_DEPTH}
ExecStop=/usr/bin/vncserver -kill ${VNC_DISPLAY}

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable ssh
systemctl start ssh
systemctl enable "vncserver@${VNC_USER}"
systemctl start "vncserver@${VNC_USER}"

# 8. Configuración del firewall
ufw allow 22/tcp
ufw allow 5901/tcp
ufw --force enable

# 9. Limpieza final
apt-get autoremove -y

echo "--- Configuración completada ---"
echo "VNC usuario: ${VNC_USER}"
echo "VNC display: ${VNC_DISPLAY}"
echo "VNC password: ${VNC_PASSWORD}"
