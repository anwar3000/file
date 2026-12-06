#!/bin/bash
# Immich (Google-Photos-style app: faces, smart search "car at sunset", map, memories) next to Pi Cloud.
#   sudo bash pi-setup/immich.sh            install / update
#   sudo bash pi-setup/immich.sh remove     stop and remove (your photos are not touched)
# Your Pi Cloud drives are shared READ-ONLY: Immich shows your photos as "external libraries" and can never change
# or delete them. Its own database lives on the fast NVMe (/srv/immich), uploads from the Immich app go to
# <Main drive>/Immich uploads. Open http://<server>:2283 afterwards.
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
D=/srv/immich
if [ "$1" = remove ]; then
  [ -f $D/docker-compose.yml ] && (cd $D && docker compose down) || true
  echo "Immich removed. Its database and settings stay in $D (delete that folder yourself if you want). Your photos were never touched."; exit 0
fi

# Docker + the compose plugin
command -v docker >/dev/null || { apt-get update -qq; apt-get install -y docker.io; }
docker compose version >/dev/null 2>&1 || { apt-get update -qq; apt-get install -y docker-compose-v2 || apt-get install -y docker-compose-plugin; }
systemctl enable --now docker >/dev/null
mkdir -p $D/postgres

# where the Main drive is (after a merge it is the big disk) — uploads made in the Immich app go there
MAIN=$(php -r '$d=json_decode(@file_get_contents("/srv/picloud/system/drives.json"),true)?:[]; foreach($d as $x) if(($x["name"]??"")==="Main"){echo $x["path"];break;}' 2>/dev/null)
[ -n "$MAIN" ] || MAIN=/srv/picloud/files
UP="$MAIN/Immich uploads"; mkdir -p "$UP"

cd $D
curl -fsSL -o docker-compose.yml https://github.com/immich-app/immich/releases/latest/download/docker-compose.yml
[ -f .env ] || {
  curl -fsSL -o .env https://github.com/immich-app/immich/releases/latest/download/example.env
  PW=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
  sed -i "s#^DB_PASSWORD=.*#DB_PASSWORD=$PW#" .env
}
sed -i "s#^UPLOAD_LOCATION=.*#UPLOAD_LOCATION=$UP#; s#^DB_DATA_LOCATION=.*#DB_DATA_LOCATION=$D/postgres#" .env
grep -q '^TZ=' .env || echo "TZ=$(cat /etc/timezone 2>/dev/null || echo UTC)" >> .env

# thumbnails on the fast internal NVMe (scrolling is much quicker); big video previews stay on the HDD.
# Inside the container the upload folder is wherever the official compose file puts ${UPLOAD_LOCATION}.
CT=$(grep -oE '\$\{UPLOAD_LOCATION\}:[^ "'"'"']+' docker-compose.yml | head -1 | cut -d: -f2)
[ -n "$CT" ] || CT=/data
mkdir -p $D/thumbs
if [ -d "$UP/thumbs" ] && [ -z "$(ls -A $D/thumbs 2>/dev/null)" ]; then
  echo "Moving the thumbnails Immich already made to the NVMe ($D/thumbs)…"
  docker compose stop >/dev/null 2>&1 || true
  cp -a "$UP/thumbs/." $D/thumbs/ && rm -rf "$UP/thumbs" && echo "  done"
fi
mkdir -p "$UP/thumbs"   # stays empty: the NVMe folder is mounted over it

# your drives, read-only, at the same paths as on the server (so the paths Pi Cloud shows work in Immich too);
# leave CPU for Pi Cloud: Immich gets at most 3/4 of the cores, low priority
N=$(nproc); LIM=$(( N > 2 ? N * 3 / 4 : 1 ))
cat > docker-compose.override.yml <<YML
services:
  immich-server:
    cpu_shares: 512
    cpus: $LIM
    volumes:
      - type: bind
        source: /mnt
        target: /mnt
        read_only: true
        bind: { propagation: rslave }
      - type: bind
        source: /media/picloud
        target: /media/picloud
        read_only: true
        bind: { propagation: rslave }
      - /srv/picloud/files:/srv/picloud/files:ro
      - $D/thumbs:$CT/thumbs
  immich-machine-learning:
    cpu_shares: 256
    cpus: $LIM
YML
mkdir -p /media/picloud
docker compose pull
docker compose up -d

IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')
echo
echo "Immich is starting (first start takes 1-2 minutes)."
echo "  1. Open  http://${IP:-<server-ip>}:2283  and create the admin account."
echo "  2. Administration -> External Libraries -> Create library -> add these folders (read-only, nothing is changed):"
php -r '$d=json_decode(@file_get_contents("/srv/picloud/system/drives.json"),true)?:[]; foreach($d as $x){ if(!empty($x["usb"])) continue; foreach(["Photos","Camera Backup","Camera Import"] as $f) if(is_dir($x["path"]."/".$f)) echo "        ".$x["path"]."/".$f."\n"; }' 2>/dev/null
echo "     (any other photo folder works too — the Pi Cloud app shows the exact list in Settings -> Immich)"
echo "  3. Phone: install the Immich app and enter http://${IP:-<server-ip>}:2283 (or your Cloudflare address)."
echo "  Outside home: Cloudflare tunnel -> add e.g. photos.thepetals.cc -> http://localhost:2283"
echo "  CPU limit: Immich may use at most $LIM of $N cores. The first scan of a big library takes hours."
