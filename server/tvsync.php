<?php
// Refresh the DLNA "Pi Cloud TV" folders (run every 10 minutes by /etc/cron.d/picloud; picks up renamed/moved videos)
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
echo tv_sync_dlna() ? "TV list synced to " . DLNA_DIR . "\n" : "DLNA folder missing or not writable: " . DLNA_DIR . "\n";
