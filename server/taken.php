<?php
// Date taken for every photo / video on every drive (camera EXIF date, video recording date, date in the name).
// Run nightly and after imports, low priority:   php taken.php
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@mkdir(SYS_DIR . '/autoalbums', 0775, true); @touch(SYS_DIR . '/autoalbums/.stale');
@set_time_limit(0);
$fh = fopen(taken_dir() . '/run.lock', 'c');
if (!$fh || !flock($fh, LOCK_EX | LOCK_NB)) exit;                // already running
foreach (stored_drives() as $d) {
    if (drive_unmounted($d) || !is_dir($d['path'])) continue;
    $base = $d['path']; $file = taken_file($base);
    $idx = is_file($file) ? (json_decode((string)file_get_contents($file), true) ?: []) : [];
    $seen = []; $n = 0;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($base, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
    foreach ($it as $f) {
        if (!$f->isFile() || media_kind($f->getFilename()) === '') continue;
        $rel = substr($f->getPathname(), strlen($base));
        if (strpos($rel, '/.') !== false) continue;
        $mt = $f->getMTime(); $sz = $f->getSize(); $seen[$rel] = 1;
        if (isset($idx[$rel]) && $idx[$rel][0] === $mt && $idx[$rel][1] === $sz && !empty($idx[$rel][3]) && array_key_exists(4, $idx[$rel])) continue;
        $t = taken_of($f->getPathname(), $rel, $mt, true, $dev);
        $idx[$rel] = [$mt, $sz, $t, 1, $dev];
        if (++$n % 500 === 0) @file_put_contents($file, json_encode($idx), LOCK_EX);
    }
    foreach (array_keys($idx) as $k) if (!isset($seen[$k])) unset($idx[$k]);   // gone
    @file_put_contents($file, json_encode($idx), LOCK_EX);
}
