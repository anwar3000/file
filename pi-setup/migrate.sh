#!/bin/bash
# Move Pi Cloud from the old server (Raspberry Pi) to this new server.
# Run ON THE NEW SERVER:   sudo bash pi-setup/migrate.sh <user>@<old-pi-ip>
#   e.g.                   sudo bash pi-setup/migrate.sh pi@192.168.10.250
#
# What it does (safe to run again; copies resume where they stopped):
#   1. copies users, passwords, drives, albums, TV list, shares, duplicate index,
#      Google Drive link and the sign-in key (so phones stay signed in)
#   2. disks moved from the Pi to this PC are mounted at the same place;
#      folders that are not on a moved disk are copied over the network
#   3. installs Pi Cloud here (Apache, PHP, previews, TV/DLNA, watchdog)
#   4. moves the Cloudflare tunnel (cloud.thepetals.cc) to this server
#   5. switches the old Pi's Pi Cloud off (only after you confirm), nothing deleted there
set -e
OLD="$1"
HERE="$(cd "$(dirname "$0")" && pwd)"
WEB=/var/www/html/picloud
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
[ -n "$OLD" ] || { echo "Usage: sudo bash $0 <user>@<old-pi-ip>   (e.g. pi@192.168.10.250)"; exit 1; }
ME="${SUDO_USER:-root}"; MYHOME=$(getent passwd "$ME" | cut -d: -f6)

say() { echo; echo "=== $* ==="; }
ask() { read -r -p "$1 [y/N] " a </dev/tty; [ "$a" = y ] || [ "$a" = Y ]; }

say "1/6  Connecting to the old server $OLD"
apt-get update -qq || true
apt-get install -y rsync openssh-client exfatprogs >/dev/null 2>&1 || apt-get install -y rsync openssh-client >/dev/null
KEY="$MYHOME/.ssh/id_ed25519"
if [ ! -f "$KEY" ]; then sudo -u "$ME" mkdir -p "$MYHOME/.ssh"; sudo -u "$ME" ssh-keygen -q -t ed25519 -N '' -f "$KEY"; fi
SSH="ssh -i $KEY -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -o LogLevel=ERROR"
if ! $SSH -o BatchMode=yes "$OLD" true 2>/dev/null; then
  echo "Enter the OLD Pi's password once (to allow this PC to copy from it):"
  sudo -u "$ME" ssh-copy-id -i "$KEY.pub" -o StrictHostKeyChecking=accept-new "$OLD"
fi
$SSH -n "$OLD" "sudo -n true" || { echo "The user on the Pi needs password-free sudo (default for 'pi'). Fix: on the Pi run  sudo visudo"; exit 1; }
$SSH -n "$OLD" "command -v rsync >/dev/null || sudo apt-get install -y rsync"
R() { $SSH -n "$OLD" "$@"; }
RSYNC() { rsync -aHAX --info=progress2 --partial -e "$SSH" --rsync-path="sudo rsync" "$@"; }

# Old paths (STORAGE_ROOT / SYS_DIR, from its config)
OLDP=$(R "php -r 'require \"$WEB/config.php\"; echo STORAGE_ROOT,\" \",SYS_DIR,PHP_EOL;'")
OLD_ROOT=${OLDP%% *}; OLD_SYS=${OLDP#* }
[ -n "$OLD_ROOT" ] && [ -n "$OLD_SYS" ] || { echo "Could not read Pi Cloud settings on the Pi ($WEB/config.php). Output: $OLDP"; exit 1; }
echo "Old storage: $OLD_ROOT   old system data: $OLD_SYS"

say "2/6  Copying settings, users, albums, TV list, index (Pi Cloud keeps running meanwhile)"
mkdir -p "$OLD_SYS" "$OLD_ROOT"
RSYNC --exclude tmp/ --exclude 'login_fails.json' "$OLD:$OLD_SYS/" "$OLD_SYS/"
R "test -f $WEB/config.local.php" && RSYNC "$OLD:$WEB/config.local.php" /tmp/picloud-config.local.php || rm -f /tmp/picloud-config.local.php

say "3/6  Drives"
DRIVES=$(R "sudo -u www-data php -r 'require \"$WEB/lib.php\"; foreach (all_drives() as \$d) echo \$d[\"name\"],\"\t\",\$d[\"path\"],\"\n\";'")
echo "$DRIVES" | sed 's/^/   /'
FSTAB_ADDED=0
declare -A DONE_MNT
while IFS=$'\t' read -r NAME DIR; do
  [ -n "$DIR" ] || continue
  # which disk is this folder on, on the Pi?
  read -r SRC TGT FST < <(R "findmnt -no SOURCE,TARGET,FSTYPE -T '$DIR'") || true
  ROOTSRC=$(R "findmnt -no SOURCE /")
  if [ "$SRC" != "$ROOTSRC" ] && [ -z "${DONE_MNT[$TGT]}" ]; then
    UUID=$(R "sudo blkid -s UUID -o value '$SRC'")
    if [ -n "$UUID" ] && blkid -U "$UUID" >/dev/null 2>&1; then
      echo "Disk for \"$NAME\" ($UUID, $FST) is connected to this PC -> mounting at $TGT"
      OPTS=$(R "awk -v t='$TGT' '\$2==t{print \$4}' /etc/fstab")
      [ -n "$OPTS" ] || case "$FST" in exfat|vfat) OPTS="defaults,nofail,uid=33,gid=33,umask=002";; *) OPTS="defaults,nofail";; esac
      mkdir -p "$TGT"
      if ! grep -q "UUID=$UUID" /etc/fstab; then echo "UUID=$UUID $TGT $FST $OPTS 0 0" >> /etc/fstab; FSTAB_ADDED=1; fi
      [ "$FSTAB_ADDED" = 1 ] && systemctl daemon-reload
      mountpoint -q "$TGT" || mount "$TGT"
      DONE_MNT[$TGT]=1
      continue
    fi
  fi
  [ -n "${DONE_MNT[$TGT]}" ] && [ "$SRC" != "$ROOTSRC" ] && continue
  SIZE=$(R "sudo du -sh '$DIR' 2>/dev/null | cut -f1")
  if [ "$SRC" != "$ROOTSRC" ]; then
    echo "Disk for \"$NAME\" is NOT connected here. Faster: shut the Pi down, plug that disk into this PC and run this script again."
    ask "Copy \"$NAME\" ($SIZE) over the network instead?" || { echo "Skipped \"$NAME\""; continue; }
  else
    echo "\"$NAME\" is on the Pi's SD card ($SIZE) -> copying over the network"
  fi
  mkdir -p "$DIR"
  RSYNC "$OLD:$DIR/" "$DIR/"
  chown -R www-data:www-data "$DIR" 2>/dev/null || true
done <<< "$DRIVES"
# Default storage folder (if not already covered above)
if [ -d "$OLD_ROOT" ] && [ -z "$(ls -A "$OLD_ROOT" 2>/dev/null)" ] && R "test -n \"\$(ls -A '$OLD_ROOT' 2>/dev/null)\""; then
  RSYNC "$OLD:$OLD_ROOT/" "$OLD_ROOT/"
fi

say "4/6  Installing Pi Cloud on this server"
DATA=$(dirname "$OLD_SYS")
cd "$HERE" && bash install.sh "$DATA" </dev/null
[ -f /tmp/picloud-config.local.php ] && cp /tmp/picloud-config.local.php "$WEB/config.local.php"
chown -R www-data:www-data "$OLD_SYS"
sudo -u www-data php "$WEB/tvsync.php" || true
systemctl reload apache2

say "5/6  Cloudflare tunnel (cloud.thepetals.cc)"
if ! command -v cloudflared >/dev/null; then
  ARCH=$(dpkg --print-architecture)
  curl -fsSL -o /tmp/cloudflared.deb "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH.deb"
  dpkg -i /tmp/cloudflared.deb
fi
EXEC=$(R "systemctl cat cloudflared 2>/dev/null | grep -m1 '^ExecStart='" || true)
TOKEN=$(echo "$EXEC" | grep -o -- '--token [^ ]*' | cut -d' ' -f2)
if [ -n "$TOKEN" ]; then
  systemctl stop cloudflared 2>/dev/null || true
  cloudflared service uninstall 2>/dev/null || true
  cloudflared service install "$TOKEN"
else
  # config-file tunnel: copy /etc/cloudflared (+ credentials from the Pi user's ~/.cloudflared)
  mkdir -p /etc/cloudflared
  RSYNC "$OLD:/etc/cloudflared/" /etc/cloudflared/ || true
  RHOME=$(R 'echo $HOME'); RSYNC "$OLD:$RHOME/.cloudflared/" /etc/cloudflared/ || true
  sed -i "s#$RHOME/.cloudflared#/etc/cloudflared#g" /etc/cloudflared/config.yml 2>/dev/null || true
  cloudflared --config /etc/cloudflared/config.yml service install 2>/dev/null || systemctl restart cloudflared
fi
systemctl enable cloudflared >/dev/null 2>&1 || true
systemctl restart cloudflared
sleep 3; systemctl is-active cloudflared && echo "Tunnel running on this server."

say "6/6  Switch the old Pi off"
echo "Both servers are now connected to cloud.thepetals.cc. Visitors would be split between them,"
echo "so the Pi's Pi Cloud should be switched off (nothing is deleted there; can be switched back on)."
if ask "Stop Pi Cloud on the old Pi now (tunnel, TV/DLNA, nightly jobs)?"; then
  R "sudo mv /etc/cron.d/picloud /root/picloud.cron.off 2>/dev/null; sudo systemctl disable --now cloudflared minidlna 2>/dev/null; true"
  echo "Old Pi: Pi Cloud switched off. (To undo there: sudo mv /root/picloud.cron.off /etc/cron.d/picloud; sudo systemctl enable --now cloudflared minidlna)"
  # last catch-up copy of anything changed during the move
  RSYNC --exclude tmp/ --exclude 'login_fails.json' "$OLD:$OLD_SYS/" "$OLD_SYS/" >/dev/null && chown -R www-data:www-data "$OLD_SYS"
fi

IP=$(hostname -I | awk '{print $1}')
echo
echo "Done. Pi Cloud now runs here:"
echo "   Internet: https://cloud.thepetals.cc"
echo "   Home:     http://$IP:4046   <- in the app: tap the connection chip -> Home address"
echo "   Users, drives, albums, TV list and sign-ins were copied. Check: sudo -u www-data php $WEB/users.php drives"
