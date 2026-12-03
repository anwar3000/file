<?php
// Make photo / video previews ahead of time, so the apps scroll smoothly.
//   php thumbgen.php --queue      previews for newly uploaded files (started automatically after uploads)
//   php thumbgen.php --all        previews for everything that has none yet (nightly, low priority)
//   php thumbgen.php <folder>     one folder
// Runs with nice/ionice; only one copy runs at a time; backs off while the server is busy.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
$mode = $argv[1] ?? '--queue';
$lock = fopen(SYS_DIR . '/thumbgen.lock', 'c');
if (!$lock || !flock($lock, LOCK_EX | LOCK_NB)) exit; // already running (it will pick up the queue too)

$made = 0;
function busy() { // leave the server alone while it is working hard
    $l = sys_getloadavg()[0] ?? 0;
    $cores = (int)@shell_exec('nproc') ?: 2;
    return $l > $cores * 0.8;
}
function one($f) {
    global $made;
    if (!is_file($f) || media_kind($f) === '') return;
    if (is_file(thumb_path($f, 320))) return;
    while (busy()) sleep(5);
    if (ensure_thumb($f, 320, true)) $made++;
}
function drain_queue() {
    $q = SYS_DIR . '/thumbq.txt';
    while (is_file($q) && filesize($q) > 0) {
        $h = fopen($q, 'c+'); flock($h, LOCK_EX);
        $list = array_unique(array_filter(array_map('trim', explode("\n", stream_get_contents($h)))));
        ftruncate($h, 0); flock($h, LOCK_UN); fclose($h);
        foreach ($list as $f) one($f);
        clearstatcache();
    }
}
function walk($root) {
    if (!is_dir($root)) return;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS),
        RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
    foreach ($it as $f) {
        if ($f->isFile()) one($f->getPathname());
        drain_queue(); // new uploads first
    }
}

drain_queue();
if ($mode === '--all') {
    $u = ['name' => '_scan', 'home' => ''];
    foreach (user_drives($u) as $name => $d) {
        $root = rtrim($d['path'], '/');
        if (drive_unmounted($d) || !empty($d['usb'])) continue; // skip missing disks and plugged-in USB disks
        walk($root);
    }
} elseif ($mode !== '--queue' && is_dir($mode)) {
    walk(rtrim($mode, '/'));
}
drain_queue();
if ($made && function_exists("posix_isatty") && posix_isatty(STDOUT)) echo "Made $made previews\n";
