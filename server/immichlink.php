<?php
// Link Pi Cloud with Immich from the server (same as the app's "Link with Immich"):
//   sudo -u www-data php /var/www/html/picloud/immichlink.php <API key>
// Makes / updates the "Pi Cloud" external library in Immich with the photo-library folders and starts the scan.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
$key = trim($argv[1] ?? '');
if ($key === '') { fwrite(STDERR, "Usage: php immichlink.php <Immich API key>\n"); exit(1); }
$admin = null;
foreach (load_users() as $n => $u) if (!empty($u['admin'])) { $admin = user_record($n); break; }
if (!$admin) { fwrite(STDERR, "No Pi Cloud admin user found\n"); exit(1); }
try {
    $me = immich_api('GET', '/users/me', null, $key);
    if (empty($me['isAdmin'])) throw new Exception('Make the key with the Immich admin account');
    $c = immich_cfg(); $c['key'] = $key; $c['user'] = $me['email'] ?? ''; immich_cfg_put($c);
    $r = immich_sync_library($admin);
    echo "Linked as " . ($me['email'] ?? '?') . ". Library \"Pi Cloud\" scanning:\n  " . implode("\n  ", $r['paths']) . "\n";
} catch (Exception $e) { fwrite(STDERR, 'Failed: ' . $e->getMessage() . "\n"); exit(1); }
