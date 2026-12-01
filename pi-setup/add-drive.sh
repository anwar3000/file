#!/bin/bash
# Add another folder or disk to Pi Cloud.
# Usage:  sudo bash add-drive.sh "<Name shown in app>" <folder> [backup]
#   sudo bash add-drive.sh "USB Disk" /mnt/usb/picloud
#   sudo bash add-drive.sh "Photos HDD" /mnt/hdd/photos backup   # also send phone backups here
set -e
NAME="$1"; DIR="$2"; WEB=/var/www/html/picloud
if [ -z "$NAME" ] || [ -z "$DIR" ]; then
  echo "Usage: sudo bash add-drive.sh \"Name\" /path/to/folder [backup]"
  echo; echo "Disks on this machine:"; lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT | grep -v loop
  exit 1
fi
mkdir -p "$DIR"
# Warn if the folder is on the boot SD card / system disk
if [ "$(df --output=source "$DIR" | tail -1)" = "$(df --output=source / | tail -1)" ]; then
  echo "NOTE: $DIR is on the system disk (SD card), not a separate drive."
  echo "      If you meant a USB disk, make sure it is mounted first (see README)."
fi
FS=$(df --output=fstype "$DIR" | tail -1)
case "$FS" in vfat|exfat|fuseblk|ntfs*) echo "WARNING: $FS disk — Linux permissions are not stored. ext4 is recommended."; esac
chown -R www-data:www-data "$DIR"
sudo -u www-data php "$WEB/users.php" drive-add "$NAME" "$DIR"
[ "$3" = "backup" ] && sudo -u www-data php "$WEB/users.php" drive-backup "$NAME"
echo; sudo -u www-data php "$WEB/users.php" drives
