<?php
// Where photos / videos were taken: reads the GPS in each file (once) and names the nearest town, state and country
// from the offline GeoNames list (SYS_DIR/geo, downloaded by install.sh). Used by photo search ("dubai", "kerala").
//   php places.php <user>      one user          php places.php --all   everyone (nightly, low priority)
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
$who = $argv[1] ?? '';
$users = $who === '--all' ? array_keys(load_users()) : [$who];
foreach ($users as $name) {
    $u = user_record($name);
    if (!$u) continue;
    $lock = places_dir() . '/' . places_key($u) . '.lock';
    $fh = fopen($lock, 'c');
    if (!$fh || !flock($fh, LOCK_EX | LOCK_NB)) continue;        // already running for this user
    places_scan($u);
    flock($fh, LOCK_UN);
}
