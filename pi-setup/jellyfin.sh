#!/bin/bash
# Jellyfin media server next to Pi Cloud (Netflix-style library for the TV, phone and browser).
#   sudo bash pi-setup/jellyfin.sh            install / update
#   sudo bash pi-setup/jellyfin.sh remove     stop and remove (your videos are not touched)
# Runs in Docker (works on every Ubuntu version). Your drives are shared READ-ONLY:
# Jellyfin can show and play everything but can never change or delete your files.
# Then open http://<server>:8096 and add libraries from /media/... (/media/TV = the Pi Cloud TV list)
# The same folders are also mounted at their real paths, so the TV list's links work inside Jellyfin.
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
if [ "$1" = remove ]; then
  docker rm -f jellyfin 2>/dev/null || true
  echo "Jellyfin removed. Its settings stay in /srv/jellyfin (delete that folder yourself if you want)."; exit 0
fi

command -v docker >/dev/null || { apt-get update -qq; apt-get install -y docker.io; }
systemctl enable --now docker >/dev/null
mkdir -p /srv/jellyfin/config /srv/jellyfin/cache /media/picloud /var/lib/picloud-dlna

# hardware video decoding/encoding (Intel / AMD graphics) if present: smooth playback on weak TV sticks
DEV=""; [ -d /dev/dri ] && DEV="--device /dev/dri:/dev/dri"
RENDER_GID=$(getent group render | cut -d: -f3); [ -n "$RENDER_GID" ] && DEV="$DEV --group-add $RENDER_GID"

# never let Jellyfin take the whole machine: leave at least one core (about 25%) for Pi Cloud, backups and the system
N=$(nproc); LIM=$(( N > 2 ? N * 3 / 4 : 1 ))

docker pull jellyfin/jellyfin:latest
docker rm -f jellyfin 2>/dev/null || true
docker run -d --name jellyfin --restart unless-stopped --network host \
  --cpu-shares 512 --cpus $LIM \
  -v /srv/jellyfin/config:/config -v /srv/jellyfin/cache:/cache \
  -v /srv/picloud/files:/media/Main:ro \
  --mount type=bind,source=/mnt,target=/media/disks,readonly,bind-propagation=rslave \
  --mount type=bind,source=/media/picloud,target=/media/usb,readonly,bind-propagation=rslave \
  --mount type=bind,source=/mnt,target=/mnt,readonly,bind-propagation=rslave \
  -v /srv/picloud/files:/srv/picloud/files:ro \
  --mount type=bind,source=/media/picloud,target=/media/picloud,readonly,bind-propagation=rslave \
  -v /var/lib/picloud-dlna:/media/TV:ro \
  $DEV jellyfin/jellyfin:latest >/dev/null

# hardware transcoding on the graphics chip (AMD Vega / Intel): switch it on once, unless already chosen in Jellyfin
if [ -n "$RENDER_GID" ] && [ -e /dev/dri/renderD128 ]; then
  for i in $(seq 1 30); do [ -f /srv/jellyfin/config/config/encoding.xml ] || [ -f /srv/jellyfin/config/encoding.xml ] && break; sleep 2; done
  E=$(ls /srv/jellyfin/config/config/encoding.xml /srv/jellyfin/config/encoding.xml 2>/dev/null | head -1)
  if ! grep -q '<HardwareAccelerationType>vaapi\|<HardwareAccelerationType>qsv' "$E" 2>/dev/null; then
    picloud-jellyfin fast 2>/dev/null || bash "$(dirname "$0")/picloud-jellyfin" fast || true
  fi
fi

IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')
echo
echo "Jellyfin is starting (first start takes ~1 minute)."
echo "  Open:  http://${IP:-<server-ip>}:8096   -> create your Jellyfin user"
echo "  Add libraries (Dashboard -> Libraries -> Add):"
echo "     /media/TV  = your Pi Cloud TV list (videos you 'Add to TV')"
echo "     /media/disks/disk1   /media/disks/disk2   /media/disks/disk3   /media/Main   (/media/usb for plugged-in disks)"
echo "  CPU limit: Jellyfin may use at most $LIM of $N cores."
[ -n "$RENDER_GID" ] && echo "  Hardware transcoding: Dashboard -> Playback -> Transcoding -> VAAPI (AMD/Intel), device /dev/dri/renderD128"
echo "  TV: install the 'Jellyfin' app on Fire TV / Android TV / Apple TV and enter this address."
