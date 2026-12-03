<?php
// Import a Google Takeout export of Google Photos (started by api.php takeout_start)
//   php takeout.php <user> <source "Drive/folder"> <target "Drive/folder"> <skipPhone 0|1>
// Source: a folder with takeout-*.zip / .tgz archives (as Takeout puts them in Google Drive), or an unpacked Takeout folder.
// Result:  <target>/<album>/<YYYY-MM>/<file>   ("Photos from 2019" folders -> <target>/Photos/...),
//          each file dated with the original "photo taken" time from Google's JSON side files.
// Skips what Pi Cloud already has (same content), album copies of the same photo, and optionally photos whose
// original (same file name) is already in a phone backup. The archives are never changed or deleted.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $srcRel, $dstRel, $skipPhone) = $argv + [null, '', '', '', '1'];
$job = to_job() + ['started' => time(), 'files' => 0, 'done' => 0, 'imported' => 0, 'skipped' => 0, 'phoneSkipped' => 0, 'errors' => 0,
                   'bytes' => 0, 'doneBytes' => 0, 'archives' => 0, 'archive' => 0, 'finished' => 0];
$save = function () use (&$job) { $keep = to_job(); if (isset($keep['pid'])) $job['pid'] = $keep['pid']; to_job_save($job); };
$act = function ($force = 0) use (&$job) {
    act_put('takeout', ['user' => $job['user'] ?? '', 'kind' => 'import', 'pid' => getmypid(),
        'label' => 'Google Takeout → ' . ($job['dest'] ?? '') . ' · ' . ($job['phase'] ?? ''), 'total' => $job['files'] ?? 0, 'done' => $job['done'] ?? 0, 'force' => $force]);
};
$end = function ($msg) use (&$job, $save) {
    if (!empty($GLOBALS['TQ'])) { thumb_queue($GLOBALS['TQ']); $GLOBALS['TQ'] = []; }
    $job['phase'] = $msg; $job['finished'] = time(); $job['current'] = ''; $save();
    act_end('takeout');
    $ok = strpos($msg, 'Finished') === 0;
    hist_add(['user' => $job['user'] ?? '', 'kind' => 'import', 'label' => 'Google Takeout → ' . ($job['dest'] ?? ''), 'files' => $job['imported'] ?? 0,
              'bytes' => $job['doneBytes'] ?? 0, 'secs' => max(1, time() - (int)($job['started'] ?? time())), 'ok' => $ok ? 1 : 0, 'error' => $ok ? null : $msg]);
    exit;
};
register_shutdown_function(function () use (&$job, $save) {
    if (!empty($job['finished'])) return;
    $job['phase'] = $GLOBALS['LAST_ERR'] ?? 'Stopped unexpectedly'; $job['finished'] = time(); $save(); act_end('takeout');
});
$u = user_record($user);
if (!$u) $end('User not found');
$src = resolve($u, $srcRel); $dst = resolve($u, $dstRel);
if ($src === null || !is_dir($src)) $end('Takeout folder not found');
if ($dst === null) $end('Target folder not usable');
if (!is_dir($dst) && !@mkdir($dst, 0775, true)) $end('Cannot create ' . $dstRel);
$stopFile = to_dir() . '/stop';
$usbRoot = rtrim(AUTO_MOUNT_DIR, '/') . '/';
$stopped = function () use ($stopFile) { if (is_file($stopFile)) { @unlink($stopFile); return true; } return false; };

// photos already backed up from phones: file names in every "Camera Backup" folder
$phoneNames = [];
if ($skipPhone === '1') {
    $job['phase'] = 'Reading your phone backups…'; $save(); $act(1);
    foreach (user_drives($u) as $dn => $d) {
        if (!empty($d['usb']) || drive_unmounted($d)) continue;
        $cb = resolve($u, "$dn/Camera Backup");
        if ($cb === null || !is_dir($cb)) continue;
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($cb, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
        foreach ($it as $f) if ($f->isFile()) $phoneNames[mb_strtolower($f->getFilename())] = 1;
    }
}

// ---- sources: archives (.zip / .tgz / .tar) and/or unpacked Takeout folders ----
$archives = [];
foreach (@scandir($src) ?: [] as $f) if (preg_match('/\.(zip|tgz|tar\.gz|tar)$/i', $f) && is_file("$src/$f")) $archives[] = "$src/$f";
natcasesort($archives);
$unpacked = to_photos_dir($src);   // an already unpacked "Takeout/Google Photos" (or "Google Photos") folder
if (!$archives && $unpacked === null) $end('No Takeout archives (.zip / .tgz) or "Google Photos" folder found there');
$job['archives'] = count($archives) + ($unpacked !== null ? 1 : 0);

// One Takeout part = a list of entries: rel path inside "Google Photos/" => reader
// Process album folders before "Photos from YYYY" so the album copy wins and the year copy is skipped as a duplicate.
$order = function (array $rels) {
    usort($rels, function ($a, $b) {
        $ya = preg_match('#^Photos from \d{4}/#', $a); $yb = preg_match('#^Photos from \d{4}/#', $b);
        return $ya === $yb ? strnatcasecmp($a, $b) : $ya - $yb;
    });
    return $rels;
};
$seen = []; // fingerprints imported in this run (album copies)
// place one media file (already extracted to $tmp) into the target
$place = function ($rel, $tmp, $json) use (&$job, &$seen, $dst, $usbRoot, $u, $dstRel) {
    $parts = explode('/', $rel);
    $name = array_pop($parts);
    $album = $parts ? $parts[count($parts) - 1] : 'Photos';
    if (preg_match('/^Photos from \d{4}$/', $album) || $album === '') $album = 'Photos';
    $album = clean_name($album) ?: 'Photos';
    $t = to_taken_time($json) ?: (int)@filemtime($tmp);
    $fp = file_fp($tmp);
    if ($fp && (isset($seen[$fp]) || array_filter(fp_get($fp), function ($p) use ($usbRoot) { return strpos($p, $usbRoot) !== 0; }))) {
        @unlink($tmp); $job['skipped']++; return;                       // Pi Cloud already has this exact file
    }
    $dir = "$dst/$album/" . date('Y-m', $t ?: time());
    if (!is_dir($dir) && !@mkdir($dir, 0775, true)) { @unlink($tmp); $job['errors']++; return; }
    $target = unique_path("$dir/" . clean_name($name));
    if (!@rename($tmp, $target)) { @unlink($tmp); $job['errors']++; return; }
    if ($t) @touch($target, $t);
    fp_put($target, $fp);
    $GLOBALS['TQ'][] = $target;                                         // previews: queued in batches
    if (count($GLOBALS['TQ']) >= 100) { thumb_queue($GLOBALS['TQ']); $GLOBALS['TQ'] = []; }
    if ($fp) $seen[$fp] = 1;
    $job['imported']++;
};
// helper per part: decide which entries to import
$plan = function (array $names) use ($phoneNames, &$job, $order) {
    $media = []; $jsons = [];
    foreach ($names as $rel) {
        $base = basename($rel);
        if (substr($rel, -5) === '.json') { $jsons[dirname($rel)][] = $base; continue; }
        if (imp_kind($base) === '') continue;
        $top = explode('/', $rel)[0];
        if (in_array(mb_strtolower($top), ['trash', 'bin'], true)) continue;          // Google's trash: not wanted
        $media[] = $rel;
    }
    $todo = [];
    foreach ($order($media) as $rel) {
        $n = mb_strtolower(preg_replace('/-(edited|bearbeitet|modifié)(\.\w+)$/i', '$2', basename($rel)));
        if ($phoneNames && isset($phoneNames[$n])) { $job['phoneSkipped']++; continue; }  // original is in a phone backup
        $todo[$rel] = to_sidecar(dirname($rel), basename($rel), $jsons[dirname($rel)] ?? []);
    }
    return $todo;
};

$job['phase'] = 'Reading the export…'; $save(); $act(1);
$last = 0;
$tick = function () use (&$last, &$job, $save, $act) { if (time() - $last >= 2) { $last = time(); $save(); $act(); } };
$tmpDir = $dst . '/.picloud-takeout-tmp';
@mkdir($tmpDir, 0775, true);

// ---- unpacked folder ----
if ($unpacked !== null) {
    $job['archive']++; $job['phase'] = 'Importing the unpacked folder';
    $names = [];
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($unpacked, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
    foreach ($it as $f) if ($f->isFile()) $names[] = substr($f->getPathname(), strlen($unpacked) + 1);
    $todo = $plan($names);
    $job['files'] += count($todo); $save();
    foreach ($todo as $rel => $jsonRel) {
        if ($stopped()) $end('Stopped');
        $job['current'] = $rel;
        $json = $jsonRel ? json_decode((string)@file_get_contents("$unpacked/" . dirname($rel) . "/$jsonRel"), true) : null;
        $tmp = "$tmpDir/" . bin2hex(random_bytes(6));
        if (@copy("$unpacked/$rel", $tmp)) { $job['doneBytes'] += fsize($tmp); $place($rel, $tmp, $json); } else $job['errors']++;
        $job['done']++; $tick();
    }
}

// ---- archives ----
foreach ($archives as $a) {
    if ($stopped()) $end('Stopped');
    $job['archive']++; $job['phase'] = 'Archive ' . $job['archive'] . ' of ' . $job['archives'] . ': ' . basename($a); $save(); $act(1);
    if (preg_match('/\.zip$/i', $a)) {
        $z = new ZipArchive();
        if ($z->open($a, ZipArchive::RDONLY) !== true) { $job['errors']++; continue; }
        $names = []; $idx = [];
        for ($i = 0; $i < $z->numFiles; $i++) {
            $st = $z->statIndex($i);
            if (!$st || substr($st['name'], -1) === '/') continue;
            $r = to_rel_in_photos($st['name']);
            if ($r === null) continue;
            $names[] = $r; $idx[$r] = $i;
        }
        $todo = $plan($names);
        $job['files'] += count($todo); $save();
        foreach ($todo as $rel => $jsonRel) {
            if ($stopped()) { $z->close(); $end('Stopped'); }
            $job['current'] = $rel;
            $json = null;
            if ($jsonRel !== null) {
                $jr = (dirname($rel) === '.' ? '' : dirname($rel) . '/') . $jsonRel;
                if (isset($idx[$jr])) $json = json_decode((string)$z->getFromIndex($idx[$jr]), true);
            }
            $tmp = "$tmpDir/" . bin2hex(random_bytes(6));
            $in = $z->getStream($z->getNameIndex($idx[$rel]));
            $out = $in ? @fopen($tmp, 'wb') : false;
            $ok = $in && $out;
            while ($ok && !feof($in)) {
                $b = fread($in, 4 << 20);
                if ($b === false || ($b !== '' && fwrite($out, $b) !== strlen($b))) { $ok = false; break; }
                $job['doneBytes'] += strlen($b);
                $tick();
            }
            if ($in) fclose($in);
            if ($out) fclose($out);
            if ($ok) $place($rel, $tmp, $json); else { @unlink($tmp); $job['errors']++; }
            $job['done']++; $tick();
        }
        $z->close();
    } else {
        // .tgz / .tar: unpack the Google Photos part into a temporary folder on the target drive, then import it
        $x = "$tmpDir/x" . bin2hex(random_bytes(4));
        @mkdir($x, 0775, true);
        $job['phase'] = 'Unpacking ' . basename($a) . '…'; $save(); $act(1);
        $z = preg_match('/\.tar$/i', $a) ? '' : 'z';
        exec('nice -n 15 ionice -c3 tar -x' . $z . 'f ' . escapeshellarg($a) . ' -C ' . escapeshellarg($x) . ' --wildcards "*Google Photos/*" 2>&1', $o, $rc);
        $root = to_photos_dir($x);
        if ($root === null) { to_rmtree($x); continue; }
        $names = [];
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
        foreach ($it as $f) if ($f->isFile()) $names[] = substr($f->getPathname(), strlen($root) + 1);
        $todo = $plan($names);
        $job['files'] += count($todo); $job['phase'] = 'Archive ' . $job['archive'] . ' of ' . $job['archives'] . ': ' . basename($a); $save();
        foreach ($todo as $rel => $jsonRel) {
            if ($stopped()) { to_rmtree($x); $end('Stopped'); }
            $job['current'] = $rel;
            $json = $jsonRel ? json_decode((string)@file_get_contents("$root/" . dirname($rel) . "/$jsonRel"), true) : null;
            $tmp = "$tmpDir/" . bin2hex(random_bytes(6));
            if (@rename("$root/$rel", $tmp)) { $job['doneBytes'] += fsize($tmp); $place($rel, $tmp, $json); } else $job['errors']++;
            $job['done']++; $tick();
        }
        to_rmtree($x);   // our own temporary unpack folder
    }
}
to_rmtree($tmpDir);
if (!empty($GLOBALS['TQ'])) thumb_queue($GLOBALS['TQ']);
$end('Finished');
