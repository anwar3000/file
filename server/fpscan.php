<?php
// Index existing files so the apps can skip uploading files that are already on the server.
//   sudo -u www-data php fpscan.php            (all drives; safe to re-run)
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
$u = ['name' => '_scan', 'home' => ''];
$n = 0; $t = time();
// Optional: index just one folder (used after a Google Drive import)
if (isset($argv[1]) && is_dir($argv[1])) { index_tree(rtrim($argv[1], '/')); echo "Indexed {$argv[1]}\n"; exit; }
foreach (user_drives($u) as $name => $d) {
    $root = rtrim($d['path'], '/');
    if (!is_dir($root)) { echo "skip $name (not available)\n"; continue; }
    echo "Indexing $name ($root)...\n";
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS),
        RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
    foreach ($it as $f) {
        if (!$f->isFile()) continue;
        fp_put($f->getPathname());
        if (++$n % 1000 === 0) echo "  $n files...\n";
    }
}
echo "Done: $n files indexed in " . (time() - $t) . " s\n";
