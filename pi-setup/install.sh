#!/bin/bash
# Pi Cloud installer: Raspberry Pi OS / Raspbian, Debian or Ubuntu Server (22.04 / 24.04 / 26.04), Pi or mini PC
# Usage:  sudo bash install.sh [storage-folder]
#   storage-folder defaults to /srv/picloud  (use your USB drive, e.g. /mnt/usb/picloud)
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
DATA="${1:-/srv/picloud}"
WEB=/var/www/html/picloud

echo "== Pi Cloud install  (files go to $DATA) =="
apt-get update -qq || true
# Fresh Ubuntu / Debian server: install the web server + PHP first
if ! command -v php >/dev/null 2>&1 || ! command -v apache2 >/dev/null 2>&1; then
  apt-get install -y apache2 php libapache2-mod-php php-cli php-curl php-json 2>/dev/null || apt-get install -y apache2 php libapache2-mod-php php-cli php-curl
fi
apt-get install -y cron curl >/dev/null 2>&1 || true
apt-get install -y libimage-exiftool-perl >/dev/null 2>&1 || true   # iPhone HEIC photos: the date they were taken
# Thumbnails (gd, exif), folder zip download (zip), video thumbnails (ffmpeg)
PHPV=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
apt-get install -y php${PHPV}-gd php${PHPV}-zip php${PHPV}-mbstring ffmpeg || apt-get install -y php-gd php-zip php-mbstring ffmpeg || true
apt-get install -y fonts-dejavu-core >/dev/null 2>&1 || true   # reel titles
# Report anything still missing (photo previews need php-gd or ffmpeg)
php -m | grep -qi '^gd$' || echo "WARNING: php-gd not installed: run  sudo apt install -y php${PHPV}-gd"
command -v ffmpeg >/dev/null || echo "WARNING: ffmpeg not installed: run  sudo apt install -y ffmpeg"
systemctl restart apache2 2>/dev/null || true
a2enmod headers >/dev/null || true
a2enmod rewrite >/dev/null || true
# Newer Ubuntu runs Apache with /proc hidden (ProcSubset=pid): the dashboard then shows no CPU / RAM / uptime
for svc in apache2 $(systemctl list-unit-files 'php*-fpm.service' --no-legend 2>/dev/null | awk '{print $1}' | sed 's/.service$//'); do
  mkdir -p /etc/systemd/system/$svc.service.d
  printf '[Service]\nProcSubset=all\nProtectProc=default\n' > /etc/systemd/system/$svc.service.d/picloud-proc.conf
done
systemctl daemon-reload

# rclone: Google Drive import (downloads straight to this server, not through Cloudflare)
# Needs rclone 1.60+ (the Buster package, 1.45, is too old for Google sign-in)
RCV=$(rclone version 2>/dev/null | head -1 | sed -n 's/^rclone v\([0-9]*\)\.\([0-9]*\).*/\1\2/p')
if [ -z "$RCV" ] || [ "${RCV:-0}" -lt 160 ]; then
  apt-get remove -y rclone >/dev/null 2>&1 || true
  apt-get install -y curl unzip >/dev/null 2>&1 || true
  curl -fsSL https://rclone.org/install.sh | bash || echo "WARNING: rclone install failed (Google Drive import unavailable)"
fi
# Nightly Google Drive import (only runs if switched on in the app)
install -m 755 -o root -g root "$HERE/picloud-watchdog" /usr/local/bin/picloud-watchdog
install -m 755 -o root -g root "$HERE/picloud-health" /usr/local/bin/picloud-health
# Keep system logs across reboots (to diagnose freezes)
mkdir -p /var/log/journal && systemctl restart systemd-journald 2>/dev/null || true
# Hardware watchdog: a frozen server reboots itself after ~15 s
if [ -e /dev/watchdog ] && ! grep -q '^RuntimeWatchdogSec=' /etc/systemd/system.conf; then
  sed -i 's/^#\?RuntimeWatchdogSec=.*/RuntimeWatchdogSec=15/' /etc/systemd/system.conf
  grep -q '^RuntimeWatchdogSec=' /etc/systemd/system.conf || echo 'RuntimeWatchdogSec=15' >> /etc/systemd/system.conf
  systemctl daemon-reexec
fi
# Public address the watchdog checks (edit /etc/default/picloud to change)
[ -f /etc/default/picloud ] || echo 'PICLOUD_PUBLIC_URL=https://cloud.thepetals.cc' > /etc/default/picloud
cat > /etc/cron.d/picloud <<'CRON'
30 3 * * * www-data php /var/www/html/picloud/gdrive_cron.php >/dev/null 2>&1
*/2 * * * * root /usr/local/bin/picloud-watchdog >/dev/null 2>&1
* * * * * root /usr/local/bin/picloud-health >/dev/null 2>&1
*/10 * * * * www-data php /var/www/html/picloud/tvsync.php >/dev/null 2>&1
* * * * * www-data php /var/www/html/picloud/perf.php >/dev/null 2>&1
*/5 * * * * www-data nice -n 15 ionice -c3 php /var/www/html/picloud/thumbgen.php --queue >/dev/null 2>&1
45 2 * * * www-data nice -n 15 ionice -c3 php /var/www/html/picloud/thumbgen.php --all >/dev/null 2>&1
*/3 * * * * www-data php /var/www/html/picloud/computers.php >/dev/null 2>&1
15 4 * * * www-data nice -n 15 ionice -c3 php /var/www/html/picloud/places.php --all >/dev/null 2>&1
45 3 * * * www-data nice -n 15 ionice -c3 php /var/www/html/picloud/taken.php >/dev/null 2>&1
CRON
chmod 644 /etc/cron.d/picloud

mkdir -p "$WEB" "$DATA/files" "$DATA/system"
# offline place names for "search by place" (GeoNames towns over 5,000 people, ~3 MB, downloaded once)
if [ ! -s "$DATA/system/geo/cities.txt" ]; then
  apt-get install -y unzip >/dev/null 2>&1 || true
  mkdir -p "$DATA/system/geo"
  ( cd /tmp && curl -fsSL -o cities5000.zip https://download.geonames.org/export/dump/cities5000.zip && unzip -o -q cities5000.zip \
      && mv cities5000.txt "$DATA/system/geo/cities.txt" \
      && curl -fsSL -o "$DATA/system/geo/admin1CodesASCII.txt" https://download.geonames.org/export/dump/admin1CodesASCII.txt \
      && curl -fsSL -o "$DATA/system/geo/countryInfo.txt" https://download.geonames.org/export/dump/countryInfo.txt; rm -f /tmp/cities5000.zip ) \
    || echo "Place names could not be downloaded now — search by place starts working after the next install with internet."
  chown -R www-data:www-data "$DATA/system/geo" 2>/dev/null || true
fi
cp -r "$HERE/../server/"* "$WEB/"
# Keep existing local settings on re-install
if [ "$DATA" != "/srv/picloud" ] && [ ! -f "$WEB/config.local.php" ]; then
  cat > "$WEB/config.local.php" <<CONF
<?php
define('STORAGE_ROOT', '$DATA/files');
define('SYS_DIR', '$DATA/system');
CONF
fi
chown -R www-data:www-data "$WEB" "$DATA"
chmod 750 "$DATA/system"

# Folder helper so drives can be added from the app (only /mnt, /media, /srv, /data, /home/<user>/...)
install -m 755 -o root -g root "$HERE/picloud-prepare" /usr/local/bin/picloud-prepare
# Disks plugged in later: mounted automatically under /media/picloud, shown in the app (orange), import / keep / format
apt-get install -y acl exfatprogs fdisk psmisc >/dev/null 2>&1 || apt-get install -y acl exfat-utils >/dev/null 2>&1 || true
install -m 755 -o root -g root "$HERE/picloud-automount" /usr/local/bin/picloud-automount
install -m 755 -o root -g root "$HERE/picloud-net" /usr/local/bin/picloud-net
# Root helper queue: lets the (sandboxed) web server ask for disk / network actions without sudo
install -m 755 -o root -g root "$HERE/picloud-rootq" /usr/local/bin/picloud-rootq
install -m 755 -o root -g root "$HERE/picloud-jellyfin" /usr/local/bin/picloud-jellyfin
install -m 755 -o root -g root "$HERE/picloud-immich" /usr/local/bin/picloud-immich
install -m 755 -o root -g root "$HERE/picloud-smb" /usr/local/bin/picloud-smb
# network share for Mac / Windows at home (Samba; + Bonjour so Macs see it, + wsdd so Windows sees it)
apt-get install -y samba avahi-daemon >/dev/null 2>&1 || true
apt-get install -y wsdd >/dev/null 2>&1 || apt-get install -y wsdd2 >/dev/null 2>&1 || true
[ -x /usr/sbin/smbd ] && /usr/local/bin/picloud-smb apply >/dev/null 2>&1 || true
RQ="$DATA/system/rootq"; mkdir -p "$RQ" /etc/picloud; chown www-data:www-data "$RQ"; chmod 770 "$RQ"
cat > /etc/systemd/system/picloud-rootq.service <<UNIT
[Unit]
Description=Pi Cloud admin helper queue
[Service]
Type=oneshot
ExecStart=/usr/local/bin/picloud-rootq $RQ
UNIT
cat > /etc/systemd/system/picloud-rootq.path <<UNIT
[Unit]
Description=Pi Cloud admin helper queue (watch)
[Path]
PathExistsGlob=$RQ/*.req
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload; systemctl enable --now picloud-rootq.path >/dev/null 2>&1 && touch /etc/picloud/rootq
cat > /etc/udev/rules.d/99-picloud-automount.rules <<'UDEV'
ACTION=="add", SUBSYSTEM=="block", ENV{ID_FS_USAGE}=="filesystem", RUN+="/usr/bin/systemd-run --no-block --collect /usr/local/bin/picloud-automount add %k"
ACTION=="remove", SUBSYSTEM=="block", RUN+="/usr/bin/systemd-run --no-block --collect /usr/local/bin/picloud-automount remove %k"
UDEV
udevadm control --reload-rules 2>/dev/null || true
/usr/local/bin/picloud-automount scan >/dev/null 2>&1 || true
printf '%s\n' 'www-data ALL=(root) NOPASSWD: /usr/local/bin/picloud-prepare' 'www-data ALL=(root) NOPASSWD: /usr/local/bin/picloud-automount' 'www-data ALL=(root) NOPASSWD: /usr/local/bin/picloud-net' > /etc/sudoers.d/picloud
chmod 440 /etc/sudoers.d/picloud
visudo -cf /etc/sudoers.d/picloud >/dev/null || rm -f /etc/sudoers.d/picloud

# Small servers (1 GB RAM): cap Apache processes so many photo requests can't use up all memory
MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
if [ "$MEM_MB" -lt 2000 ] && [ -f /etc/apache2/mods-available/mpm_prefork.conf ]; then
  sed -i 's/^\(\s*MaxRequestWorkers\s*\).*/\118/' /etc/apache2/mods-available/mpm_prefork.conf
fi
# More swap on 1 GB Pis (Raspberry Pi OS default is only 100 MB)
if [ "$MEM_MB" -lt 2000 ] && [ -f /etc/dphys-swapfile ] && grep -q '^CONF_SWAPSIZE=100$' /etc/dphys-swapfile; then
  sed -i 's/^CONF_SWAPSIZE=.*/CONF_SWAPSIZE=1024/' /etc/dphys-swapfile && dphys-swapfile setup && dphys-swapfile swapon
fi

cp "$HERE/picloud.conf" /etc/apache2/sites-available/picloud.conf
a2ensite picloud >/dev/null
apache2ctl configtest
systemctl restart apache2; for f in $(systemctl list-units "php*-fpm.service" --no-legend 2>/dev/null | awk "{print \$1}"); do systemctl restart "$f"; done

if [ -z "$(sudo -u www-data php $WEB/users.php list)" ]; then
  read -p "Create first user - username: " U
  read -s -p "Password (min 6): " P; echo
  sudo -u www-data php "$WEB/users.php" add "$U" "$P"
fi

sudo -u www-data php "$WEB/users.php" ensure-admin

# ---- Home network TV (DLNA): your TV list shows up as "Pi Cloud TV" in VLC / Kodi / smart TVs ----
if ! command -v minidlnad >/dev/null 2>&1; then apt-get install -y minidlna || echo "WARNING: minidlna not installed - home network TV list unavailable"; fi
mkdir -p /var/lib/picloud-dlna && chown www-data:www-data /var/lib/picloud-dlna && chmod 755 /var/lib/picloud-dlna
if command -v minidlnad >/dev/null 2>&1; then
  cat > /etc/minidlna.conf <<'DLNA'
media_dir=V,/var/lib/picloud-dlna
friendly_name=Pi Cloud TV
db_dir=/var/cache/minidlna
log_dir=/var/log/minidlna
port=8200
inotify=yes
wide_links=yes
notify_interval=300
DLNA
  # stream over the cable when there is one (much smoother than the server's Wi-Fi)
  ETHIF=$(for i in /sys/class/net/en* /sys/class/net/eth*; do [ -e "$i/carrier" ] && [ "$(cat $i/carrier 2>/dev/null)" = 1 ] && basename "$i"; done | head -1)
  [ -n "$ETHIF" ] && echo "network_interface=$ETHIF" >> /etc/minidlna.conf
  # minidlna must be able to read the drives the links point to
  usermod -a -G www-data minidlna 2>/dev/null || true
  sudo -u www-data php "$WEB/tvsync.php"
  systemctl enable minidlna >/dev/null 2>&1
  systemctl stop minidlna; rm -f /var/cache/minidlna/files.db; systemctl start minidlna
fi

IP=$(hostname -I | awk '{print $1}')
echo
echo "Done. Open http://$IP:4046 on your network (browsers block port 4045)."
echo "Cloudflare Tunnel: add a public hostname (e.g. cloud.llct.ae) -> http://localhost:4046 (4045 works too)"
echo "Public page (no sign-in): http://$IP:8088 — Cloudflare: add e.g. share.thepetals.cc -> http://localhost:8088"
echo "Add users later:  sudo -u www-data php $WEB/users.php add <name> <password> [own-folder]"
echo "Add another folder / disk:  sudo bash $HERE/add-drive.sh \"USB Disk\" /mnt/usb/picloud"
