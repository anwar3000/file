<?php
// Nightly Google Drive import (new files only). Run by /etc/cron.d/picloud as www-data.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
$job = gd_job();
if (empty($job['nightly']) || !gd_connected()) exit;
if (!empty($job['pid']) && pid_alive($job['pid'])) exit;
$u = user_record($job['user']);
if (!$u) exit;
gd_start($u, $job['drive'], $job['folder'], !empty($job['shared']), true);
echo "Started nightly Google Drive import\n";
