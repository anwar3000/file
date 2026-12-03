<?php
// Every few minutes (cron): accept folders that an added computer wants to back up (see pi-setup/syncthing.sh)
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
if (!st_installed()) exit;
try { st_accept_folders(); } catch (Exception $e) {}
