<?php
// Pi Cloud — server configuration (PHP 7.3+, works on Raspbian Buster)
// To override without editing this file, create config.local.php with your own define()s.

if (is_file(__DIR__ . '/config.local.php')) require __DIR__ . '/config.local.php';

function cfg($k, $v) { if (!defined($k)) define($k, $v); }

cfg('APP_NAME', 'Pi Cloud');
cfg('APP_VERSION', '1.10.10');

// Where the stored files live (writable by www-data, outside the web root)
cfg('STORAGE_ROOT', '/srv/picloud/files');

// Users, secret key, share links and temporary upload chunks
cfg('SYS_DIR', '/srv/picloud/system');

// Login stays valid for this many days
cfg('TOKEN_DAYS', 30);

// Upload chunk size (bytes) used by web + Android. Keep well under Cloudflare's 100 MB request limit.
cfg('CHUNK_SIZE', 10 * 1024 * 1024);

// Max failed logins per IP per 15 minutes
cfg('MAX_LOGIN_FAILS', 10);

// Folders an admin may add as drives from the app (comma-separated)
cfg('DRIVE_BASES', '/mnt,/media,/srv,/home,/data');

// DLNA (home network TV): folder of links to the videos in each user's TV list, served by minidlna
cfg('DLNA_DIR', '/var/lib/picloud-dlna');

// USB / extra disks plugged in later are mounted here automatically (picloud-automount) and show up as drives
cfg('AUTO_MOUNT_DIR', '/media/picloud');
