#!/bin/bash
# Computer backup (MacBook / Windows / Linux) with Syncthing — BACKUP ONLY:
# the computer sends its folders, the server only receives them into  <backup drive>/Computers/<computer>/<folder>.
# Deleting a file on the computer never deletes it here; a file changed on the computer replaces the copy here
# and the old version is kept 30 days (hidden .stversions folder).
#   sudo bash pi-setup/syncthing.sh            install / update and start
#   sudo bash pi-setup/syncthing.sh remove     stop and remove the service (backed-up files stay)
# Then add the computer in the Pi Cloud app: Server → Computer backup.
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
HOME_DIR=/srv/picloud/system/syncthing
UNIT=/etc/systemd/system/picloud-syncthing.service

if [ "$1" = remove ]; then
  systemctl disable --now picloud-syncthing 2>/dev/null || true
  rm -f "$UNIT"; systemctl daemon-reload
  echo "Computer backup stopped and removed. Backed-up files are not touched; settings stay in $HOME_DIR."; exit 0
fi

command -v syncthing >/dev/null || { apt-get update -qq; apt-get install -y syncthing curl; }
mkdir -p "$HOME_DIR"; chown www-data:www-data "$HOME_DIR"; chmod 770 "$HOME_DIR"

cat > "$UNIT" <<UNITEOF
[Unit]
Description=Pi Cloud computer backup (Syncthing, receive only)
After=network-online.target
Wants=network-online.target

[Service]
User=www-data
Group=www-data
UMask=0002
ExecStart=$(command -v syncthing) serve --no-browser --no-restart --home=$HOME_DIR --gui-address=127.0.0.1:8384 --logflags=0
Restart=on-failure
RestartSec=10
# keep the server light
Nice=10
IOSchedulingClass=idle
Environment=STNODEFAULTFOLDER=1

[Install]
WantedBy=multi-user.target
UNITEOF
systemctl daemon-reload
systemctl enable --now picloud-syncthing
systemctl restart picloud-syncthing

# wait for its settings file and API
for i in $(seq 1 30); do [ -f "$HOME_DIR/config.xml" ] && grep -q '<apikey>' "$HOME_DIR/config.xml" && break; sleep 1; done
KEY=$(sed -n 's:.*<apikey>\(.*\)</apikey>.*:\1:p' "$HOME_DIR/config.xml" | head -1)
API() { curl -fsS -H "X-API-Key: $KEY" -H 'Content-Type: application/json' -X "$1" "http://127.0.0.1:8384/rest/$2" ${3:+-d "$3"}; }
for i in $(seq 1 30); do API GET system/ping >/dev/null 2>&1 && break; sleep 1; done

# no usage reports, no browser; name it "Pi Cloud"
API PATCH config/options '{"urAccepted":-1,"crashReportingEnabled":false,"startBrowser":false}' >/dev/null
MYID=$(API GET system/status | python3 -c 'import sys,json;print(json.load(sys.stdin)["myID"])')
API PATCH "config/devices/$MYID" '{"name":"Pi Cloud"}' >/dev/null
# new folders: receive only, ignore deletions from the computer, keep replaced versions 30 days
API PATCH config/defaults/folder '{"type":"receiveonly","ignoreDelete":true,"ignorePerms":true,"rescanIntervalS":3600,"versioning":{"type":"trashcan","params":{"cleanoutDays":"30"}}}' >/dev/null || true

echo
echo "Computer backup is running."
echo "Pi Cloud's ID (the app shows it too):  $MYID"
echo "Next: Pi Cloud app → Server → Computer backup, and follow the steps there."
