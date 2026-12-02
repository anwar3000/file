# Pi Cloud (Oxygen IoT) — notes for Claude

Personal file manager + cloud storage: Android app (Flutter) + web app, on the owner's home server, reached via a Cloudflare tunnel.

## Layout
- `server/` — PHP backend + web UI, deployed to `/var/www/html/picloud` by `pi-setup/install.sh`.
  `api.php` (all actions), `lib.php` (helpers), `config.php` (APP_VERSION etc.), `index.html` / `app.js` / `style.css` (web UI),
  CLI jobs: `fpscan.php`, `gdrive_cron.php`, `tvsync.php`, `import.php`, `perf.php` (blocked from the web in `pi-setup/picloud.conf`).
- `pi-setup/` — `install.sh` (idempotent: apt deps, Apache vhost on ports 4045 (Cloudflare) + 4046 (LAN browsers), cron, watchdog,
  minidlna, auto-mount udev rule, root helper queue `picloud-rootq` (Apache is sandboxed on Ubuntu 26.04: no sudo, so admin helpers run via SYS_DIR/rootq + picloud-rootq.path)), `picloud-net`, `picloud-automount`, `picloud-prepare`, `picloud-watchdog`, `picloud-health`, `migrate.sh`, `add-drive.sh`, `jellyfin.sh` (optional Jellyfin media server in Docker on port 8096, drives mounted read-only).
- `android-app/` — Flutter 3.24.5 app; APK is built and released by `.github/workflows/build-apk.yml` on every push to main.

## The server
- Ubuntu Server (hostname `cloud`, LAN 192.168.10.251 (static, netplan; was .112 by DHCP)), public URL https://file.thepetals.cc (cloud.thepetals.cc lost its DNS record during the move; Cloudflare tunnel "cloud.thepetals", token install, → http://localhost:4046; Apache serves the same site on 4045 and 4046). Wi-Fi is switched off (rfkill); cable enp1s0 fixed at .251. The owner's other websites (nexoracctv.com etc.) run on the Raspberry Pi 192.168.10.250 with its own tunnel "petals" (cloudflared on the Pi). Never run the same tunnel on two machines.
- Data: `/srv/picloud/files` (drive "Main", on the NVMe) and `/srv/picloud/system` (users, drives.json, albums, tv, fingerprints, thumbs, perf log).
- HDD (4.5 TB WD, exFAT): partitions mounted by `/etc/fstab` UUID at `/mnt/disk1` (WD 01), `/mnt/disk2` (Disk 02, photo backup), `/mnt/disk3` (Disk 03).
- Plugged-in disks are auto-mounted under `/media/picloud/<label>` and appear as orange "USB …" drives.
- Deploy after a change: `cd ~/pi-cloud && git pull && sudo bash pi-setup/install.sh`.
- Users/drives CLI: `sudo -u www-data php /var/www/html/picloud/users.php list|drives|...`.

## Rules from the owner
- Every delete / remove action in the apps must ask for confirmation first.
- Websites show the version number at the bottom.
- Backups run only when started manually.
- Keep the server light: previews and copies run with nice/ionice; never write to a drive whose disk is not mounted.
- Bump versions together: `server/config.php` APP_VERSION, `android-app/pubspec.yaml`, `android-app/lib/main.dart` appVersion, `android-app/lib/server.dart` kAppVersion.
