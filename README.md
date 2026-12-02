# Pi Cloud v1.5.0 — a product of Oxygen IoT — file manager, cloud storage and photo backup on your Raspberry Pi

Repo: https://github.com/anwar3000/file

```
server/        → web app + API (PHP 7.3+, runs on the Pi under Apache)
pi-setup/      → install.sh + Apache site on port 4045
android-app/   → Flutter Android app
.github/workflows/build-apk.yml → builds the APK on every push to main
```

## 1. Install on the Pi (192.168.10.250)
On the Pi:

```bash
git clone https://github.com/anwar3000/file pi-cloud   # private repo: use a GitHub token as the password
cd pi-cloud/pi-setup
sudo bash install.sh                      # files stored in /srv/picloud
# or, to keep files on a USB / external disk (recommended for photos):
sudo bash install.sh /mnt/usb/picloud
```
The installer adds php-gd / php-zip / ffmpeg (for photo and video thumbnails, and for folder zip downloads), sets up Apache on **port 4045**, and asks you to create the first user.
Test it on your network at `http://192.168.10.250:4046`.

Manage users:
```bash
sudo -u www-data php /var/www/html/picloud/users.php add shafi Pass123 shafi   # own private folder
sudo -u www-data php /var/www/html/picloud/users.php pass anwar NewPass
sudo -u www-data php /var/www/html/picloud/users.php list
```
A user without a folder name sees the whole storage. A user with a folder name sees only that folder.

To update later: `cd pi-cloud && git pull && sudo bash pi-setup/install.sh` (users and files are kept).

## Drives — multiple folders or disks
Each drive shows up on the app's first screen, with its free space.
```bash
sudo bash pi-setup/add-drive.sh "USB Disk"   /mnt/usb/picloud
sudo bash pi-setup/add-drive.sh "Photos HDD" /mnt/hdd/photos backup    # phone backups go here
sudo -u www-data php /var/www/html/picloud/users.php drives             # list drives + free space
sudo -u www-data php /var/www/html/picloud/users.php drive-backup "USB Disk"
sudo -u www-data php /var/www/html/picloud/users.php drive-rename "Main" "SD Card"
sudo -u www-data php /var/www/html/picloud/users.php drive-del "USB Disk"   # removed from app, files kept
sudo -u www-data php /var/www/html/picloud/users.php access shafi "Photos HDD"   # limit a user (or: all)
```
Moving files between drives works from the app (Move / Copy). If a disk is unplugged, it shows "Not available".
In the Android backup screen you can choose which drive this phone backs up to.

USB / external disk: format it as **ext4**, then mount it at boot by adding this line to `/etc/fstab` (`sudo blkid` shows the UUID), and test with `sudo mount -a`:
```
UUID=xxxx-xxxx  /mnt/usb  ext4  defaults,nofail  0  2
```

## Server dashboard (app → menu → Server & drives)
- Live **CPU, load, temperature, memory, uptime**, refreshed every 5 s
- Every drive with **used / free / total** and a usage bar
- **Admins** can add, edit, rename or remove drives (with a folder browser for the Pi) and add, edit or delete users, all from the phone. Removing a drive never deletes files.
- The first user is admin. Others: `users.php admin <user> on`
- Re-run `install.sh` once after updating. It installs a small helper that lets the app set up folders on USB disks (only inside /mnt, /media, /srv, /data, /home/<user>/…)

## TV / Firestick (only the videos you pick)
1. App → select videos → **📺 Add to TV**
2. App → menu → **TV videos** → **Set TV PIN**
3. Firestick → Silk browser → `cloud.thepetals.cc/tv` → sign in with username + TV PIN. Use the remote: arrows to choose, OK to play, left/right to skip 10 s, up/down to skip 1 min, Back to close.
4. Formats Silk can't play: **VLC** → Browsing → New stream → `https://cloud.thepetals.cc/api.php?action=tv_m3u&u=USER&p=PIN`

The TV login can only see the TV list, never your other files. Changing the TV PIN signs out all TVs.

## No duplicates
- Uploads (app, website, phone backup) check each file's **content** first. If the same file is already anywhere on the cloud, even renamed or in another folder, it is skipped and shown as "Already on cloud".
- To let older files count too, index them once on the Pi: `sudo -u www-data php /var/www/html/picloud/fpscan.php`
- **Duplicate finder:** app → Server → *Find duplicate files* (or a folder's ⋯ menu), or ⋮ → *Find duplicates* on the website. It keeps the oldest copy and asks before deleting the rest.

## Live server load
During uploads, downloads, copies, moves and deletes, a strip shows the transfer speed and the server's **CPU, RAM and temperature**.

## Google Drive import (app → Server → Google Drive import, admins)
1. **Connect Google account** → sign in → the browser then shows "can't be reached" → copy that address (`http://127.0.0.1:53682/?state=…`) and paste it into Pi Cloud → **Finish**.
2. Choose the drive + folder → **Start copy**. Optional: "Shared with me", and **Repeat every night** (3:30 AM, new files only).
- Files go **Google → server directly** (rclone on the server), not through the phone or Cloudflare.
- **Deleting on Google never deletes here.** **Deleting, renaming or moving in Pi Cloud only changes Pi Cloud.** Google is never modified, and the nightly copy won't bring removed files back.
- Google Docs/Sheets/Slides are saved as .docx/.xlsx/.pptx. Google Photos is not part of Drive.

## Connection: Auto / Home / Cloud
Tap the **🏠 Home / ☁ Cloud** chip at the top of Files or Photos to switch. **Auto** uses the home network when it answers and Cloudflare otherwise.

## In-app updates
App → Server → **Pi Cloud app → Check for updates** downloads the newest APK and opens Android's installer. The app also checks by itself every 6 hours. Updates install over the old app only if the `SIGNING_KEYSTORE_B64` repo secret is set (same signing key for every build).

## Home network mode (faster, no Cloudflare)
App → Server → **Home network address** = `http://192.168.10.250:4046`. On the home Wi-Fi the app talks to the server directly (🏠 icon). Away from home it switches to `cloud.thepetals.cc` automatically (☁ icon). On a computer at home, open `http://192.168.10.250:4046`. Browsers block port 4045, which stays for Cloudflare only.

## 2. Cloudflare
In Cloudflare Zero Trust → Tunnels → your Pi tunnel → **Public Hostname**:
- Subdomain `cloud`, domain `llct.ae` → Service `HTTP` → `localhost:4045`

Uploads are sent in 10 MB pieces, so Cloudflare's 100 MB upload limit doesn't matter. A file of any size works, and an interrupted upload continues where it stopped.

## 3. Android app (APK built by GitHub)
1. Every push to `main` builds the APK automatically.
2. One-time: Repo → Settings → Secrets → Actions → **New secret** `SIGNING_KEYSTORE_B64`, and paste the contents of `SIGNING_KEYSTORE_B64.txt` (sent separately — never commit it). This keeps the same signing key, so new versions install over the old one.
3. Actions → *Build Pi Cloud APK* → download **PiCloud-apk** → install on the phone.
4. Sign in with server `https://cloud.llct.ae`, your username and password.

## Photo & video backup
- Photos and videos are kept apart automatically: `Camera Backup/<phone>/Photos/YYYY-MM` and `.../Videos/YYYY-MM`.
- Backup only runs when you tap **Back up now**.
- Open the app. Backup starts automatically (Wi-Fi only by default).
- Saved to `Camera Backup/<phone name>/YYYY-MM/` with the original file name and date. Original quality, with GPS location kept.
- Skips anything already on the Pi, even after you reinstall the app. If you change phones, give the new phone a different name.
- Keep the app open while the first big backup runs (the screen stays on). Later backups only send new photos and take seconds.

## Features
Web and Android: browse, search, upload (files or whole folders on web, plus drag & drop), download, folder download as .zip, photo grid with thumbnails, photo viewer, video streaming, rename, move, copy, delete (always asks first), public share links, change password. The version number is shown at the bottom of the site and in the app menu.

## Notes
- `php_value` lines in `picloud.conf` need mod_php (the Buster default). If you use PHP-FPM, put those limits in php.ini instead.
- Deleting is permanent. Back up the storage folder (e.g. rsync to a second disk) if these are the only copies of your photos.
