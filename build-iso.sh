#!/usr/bin/env bash
# S.E.T.U.N. OS: сборка загрузочного образа (ISO для флешки).
# Запускать от root на Ubuntu 22.04/24.04 или Debian:  sudo ./build-iso.sh all
# Шаги можно запускать по одному:  deps bootstrap packages config image
# Рядом должен лежать файл setun-os-local.html (сам рабочий стол).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/tmp/setun-build}"
ROOT="$WORK/root"
OUT="${OUT:-$HERE/setun-os.iso}"
MIRROR="${MIRROR:-http://archive.ubuntu.com/ubuntu}"
SUITE="${SUITE:-noble}"
export DEBIAN_FRONTEND=noninteractive

chr() { chroot "$ROOT" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"; }
mounts() { mountpoint -q "$ROOT/proc" || { mount --bind /dev "$ROOT/dev"; mount -t proc proc "$ROOT/proc"; mount -t sysfs sys "$ROOT/sys"; mount -t devpts devpts "$ROOT/dev/pts"; }; }
umounts() { for m in dev/pts dev proc sys; do umount -lf "$ROOT/$m" 2>/dev/null || true; done; }
trap umounts EXIT

step_deps() {
  apt-get update -qq
  apt-get install -y -qq debootstrap squashfs-tools xorriso grub-pc-bin grub-efi-amd64-bin mtools dosfstools
}

step_bootstrap() {
  mkdir -p "$WORK"
  if [ ! -d "$ROOT/etc" ]; then
    debootstrap --variant=minbase --arch=amd64 "$SUITE" "$ROOT" "$MIRROR"
  fi
}

step_packages() {
  mounts
  cat > "$ROOT/etc/apt/sources.list" <<EOF
deb $MIRROR $SUITE main universe
deb $MIRROR $SUITE-updates main universe
deb http://security.ubuntu.com/ubuntu $SUITE-security main universe
EOF
  printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"; chmod +x "$ROOT/usr/sbin/policy-rc.d"
  chr dpkg --configure -a || true
  chr apt-get update -qq
  chr apt-get install -y --no-install-recommends \
    live-boot initramfs-tools linux-image-generic linux-firmware \
    systemd-sysv udev dbus kmod iproute2 network-manager ca-certificates \
    xserver-xorg-core xserver-xorg-input-libinput xserver-xorg-video-fbdev \
    xinit x11-xserver-utils x11-xkb-utils xkb-data \
    python3-pyqt5.qtwebengine \
    fonts-noto-core fonts-dejavu-core locales tzdata alsa-utils
}

step_config() {
  [ -f "$HERE/setun-os-local.html" ] || { echo "Рядом со сценарием нет файла setun-os-local.html"; exit 1; }
  mounts
  mkdir -p "$ROOT/opt/setun" "$ROOT/usr/local/bin"
  cp "$HERE/setun-os-local.html" "$ROOT/opt/setun/index.html"
  echo setun > "$ROOT/etc/hostname"
  printf '127.0.0.1 localhost\n127.0.1.1 setun\n' > "$ROOT/etc/hosts"
  ln -sf /usr/share/zoneinfo/Europe/Amsterdam "$ROOT/etc/localtime"
  echo 'LANG=ru_RU.UTF-8' > "$ROOT/etc/default/locale"
  echo 'ru_RU.UTF-8 UTF-8' > "$ROOT/etc/locale.gen"; chr locale-gen

  # оболочка: полноэкранное окно движка Chromium с нашим рабочим столом
  cat > "$ROOT/usr/local/bin/setun-shell" <<'PY'
#!/usr/bin/python3
import os, sys, subprocess
from PyQt5.QtCore import QUrl, Qt
from PyQt5.QtGui import QKeySequence
from PyQt5.QtWidgets import QApplication, QShortcut
from PyQt5.QtWebEngineWidgets import QWebEngineView, QWebEnginePage, QWebEngineProfile, QWebEngineSettings

HOST = {'poweroff': ['systemctl', 'poweroff'], 'reboot': ['systemctl', 'reboot']}
app = QApplication(sys.argv)
os.makedirs('/var/lib/setun', exist_ok=True)
prof = QWebEngineProfile('setun')
prof.setPersistentStoragePath('/var/lib/setun')
prof.setCachePath('/var/cache/setun')
prof.setPersistentCookiesPolicy(QWebEngineProfile.ForcePersistentCookies)
wins = []

class Page(QWebEnginePage):
    def createWindow(self, kind):          # «Открыть в обычном браузере»: отдельное окно, Esc закрывает
        v = QWebEngineView()
        v._page = Page(prof, v)
        v.setPage(v._page)
        QShortcut(QKeySequence('Escape'), v, activated=v.close)
        QShortcut(QKeySequence('Ctrl+W'), v, activated=v.close)
        v.showFullScreen()
        wins.append(v)
        return v._page

page = Page(prof)
st = page.settings()
st.setAttribute(QWebEngineSettings.LocalContentCanAccessRemoteUrls, True)
st.setAttribute(QWebEngineSettings.PlaybackRequiresUserGesture, False)
st.setAttribute(QWebEngineSettings.FullScreenSupportEnabled, True)
page.fullScreenRequested.connect(lambda r: r.accept())

def on_title(t):                           # рабочий стол просит выключить или перезагрузить компьютер
    if t.startswith('setun:'):
        cmd = HOST.get(t.split(':')[1])
        if cmd:
            subprocess.Popen(cmd)
page.titleChanged.connect(on_title)

view = QWebEngineView()
view.setPage(page)
view.setContextMenuPolicy(Qt.NoContextMenu)
view.load(QUrl.fromLocalFile('/opt/setun/index.html'))
view.showFullScreen()
sys.exit(app.exec_())
PY
  chmod +x "$ROOT/usr/local/bin/setun-shell"

  cat > "$ROOT/usr/local/bin/setun-session" <<'SH'
#!/bin/sh
setxkbmap -layout us,ru -option grp:alt_shift_toggle 2>/dev/null
xset s off -dpms 2>/dev/null
exec /usr/local/bin/setun-shell
SH
  chmod +x "$ROOT/usr/local/bin/setun-session"

  cat > "$ROOT/etc/systemd/system/setun.service" <<'UNIT'
[Unit]
Description=S.E.T.U.N. OS desktop
After=systemd-user-sessions.service dbus.service network.target
Conflicts=getty@tty1.service
After=getty@tty1.service

[Service]
Environment=HOME=/root XDG_RUNTIME_DIR=/run/user/0 LANG=ru_RU.UTF-8 QT_QPA_PLATFORM=xcb
Environment="QTWEBENGINE_CHROMIUM_FLAGS=--no-sandbox --disable-gpu --autoplay-policy=no-user-gesture-required"
ExecStartPre=/bin/mkdir -p /run/user/0
ExecStart=/usr/bin/xinit /usr/local/bin/setun-session -- /usr/bin/Xorg :0 vt1 -nolisten tcp
StandardInput=tty
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
UNIT
  chr systemctl enable setun.service NetworkManager.service
  chr systemctl mask getty@tty1.service
  chr systemctl set-default multi-user.target
  chr update-initramfs -u -k all

  # уменьшаем размер
  chr apt-get clean
  rm -rf "$ROOT"/var/lib/apt/lists/* "$ROOT"/usr/share/doc/* "$ROOT"/usr/share/man/* "$ROOT"/var/cache/apt/* "$ROOT/usr/sbin/policy-rc.d"
  # убираем микропрограммы серверных и редких устройств (видеокарты, Wi-Fi и сетевые карты ноутбуков остаются)
  if [ "${PRUNE_FIRMWARE:-1}" = 1 ]; then
    for d in nvidia mrvl mellanox qcom qed netronome dpaa2 cxgb4 ti-connectivity intel/vpu intel/ipu intel/ice intel/qat; do
      rm -rf "$ROOT/usr/lib/firmware/$d"
    done
  fi
  find "$ROOT/usr/share/locale" -mindepth 1 -maxdepth 1 ! -name 'ru*' ! -name 'en*' -exec rm -rf {} + 2>/dev/null || true
}

step_image() {
  umounts
  local I="$WORK/iso"
  rm -rf "$I"; mkdir -p "$I/boot/grub" "$I/live"
  cp "$(ls -1 "$ROOT"/boot/vmlinuz-* | sort -V | tail -1)" "$I/boot/vmlinuz"
  cp "$(ls -1 "$ROOT"/boot/initrd.img-* | sort -V | tail -1)" "$I/boot/initrd.img"
  mksquashfs "$ROOT" "$I/live/filesystem.squashfs" -noappend -comp zstd -Xcompression-level "${ZLEVEL:-12}" \
    -wildcards -e 'boot/vmlinuz-*' -e 'boot/initrd.img-*' -e 'boot/*.old'
  cat > "$I/boot/grub/grub.cfg" <<'CFG'
set default=0
set timeout=3
menuentry "S.E.T.U.N. OS" {
  linux /boot/vmlinuz boot=live quiet loglevel=3 noprompt
  initrd /boot/initrd.img
}
menuentry "S.E.T.U.N. OS (безопасная графика)" {
  linux /boot/vmlinuz boot=live nomodeset noprompt
  initrd /boot/initrd.img
}
CFG
  grub-mkrescue -o "$OUT" "$I" -- -volid SETUN_OS >/dev/null
  ls -lh "$OUT"
}

case "${1:-all}" in
  deps) step_deps ;; bootstrap) step_bootstrap ;; packages) step_packages ;;
  config) step_config ;; image) step_image ;;
  all) step_deps; step_bootstrap; step_packages; step_config; step_image ;;
  *) echo "usage: $0 [all|deps|bootstrap|packages|config|image]"; exit 2 ;;
esac
