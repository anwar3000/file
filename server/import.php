<?php
// Background copy from a plugged-in USB disk / camera into Pi Cloud (started by api.php usb_import)
// php import.php <user> <usb drive name> <target "Drive/folder"> <all 0|1> [layout camera|same] [folders "a\nb"] [dedupe 1|0]
//   camera: <target>/Photos|Videos|Other files/<YYYY-MM>/file      same: <target>/<the disk's own folders>/file (a plain copy)
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $srcName, $target, $all, $layout, $onlyFolders, $dedupe, $both) = $argv + [null, '', '', '', '0', 'camera', '', '1', '0'];
$plain = in_array($layout, ['same', 'out', 'drive', 'd2d'], true);   // keep the same folders (no camera sorting)
$keepHidden = $layout === 'drive' || $layout === 'd2d';
$only = array_values(array_filter(explode("\n", (string)$onlyFolders), 'strlen'));   // top folders to copy (empty = all)
$u = user_record($user);
$drives = $u ? user_drives($u) : [];
$job = imp_job();
$log = function ($file, $size, $res) use (&$job) {
    $job['recent'][] = [time(), ($job['layout'] ?? '') === 'out' ? 'down' : 'up', $file, $size, $res];
    if (count($job['recent']) > 40) $job['recent'] = array_slice($job['recent'], -40);
};
$save = function () use (&$job) { $keep = imp_job(); if (isset($keep['pid'])) $job['pid'] = $keep['pid']; imp_save($job); };
$end = function ($msg) use (&$job, $save, $both, $drives, $srcName, $target) {
    $job['phase'] = $msg; $job['finished'] = time(); $save();
    // new photos / videos: read their dates taken in the background
    shell_exec('setsid nohup nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/taken.php') . ' > /dev/null 2>&1 < /dev/null &');
    hist_add(['user' => $job['user'] ?? '', 'kind' => 'import', 'label' => 'Import ' . ($job['src'] ?? '') . ' → ' . ($job['dest'] ?? ''),
              'files' => $job['copied'] ?? 0, 'bytes' => $job['doneBytes'] ?? 0, 'secs' => max(1, time() - (int)($job['started'] ?? time())),
              'ok' => (empty($job['errors']) && strpos($msg, 'Finished') === 0) ? 1 : 0, 'error' => (empty($job['errors']) && strpos($msg, 'Finished') === 0) ? null : $msg,
              'errors' => $job['errors'] ?? 0, 'skipped' => $job['skipped'] ?? 0, 'skippedByYou' => $job['skippedByYou'] ?? 0, 'failures' => array_slice($job['failures'] ?? [], 0, 20),
              'verified' => $job['verified'] ?? null, 'layout' => $job['layout'] ?? '', 'src' => $job['src'] ?? '', 'dest' => $job['dest'] ?? '']);
    // a plugged-in disk: remember on the disk what was copied (shown next time it is plugged in)
    $names = array_values(array_filter(explode("\n", (string)$srcName), 'strlen'));
    list($tn) = split_rel((string)$target);
    disk_note_copy($drives, array_merge($names, [$tn]), ['t' => time(), 'from' => $job['src'] ?? '', 'to' => $job['dest'] ?? '',
        'files' => $job['copied'] ?? 0, 'bytes' => $job['doneBytes'] ?? 0, 'ok' => (empty($job['errors']) && strpos($msg, 'Finished') === 0) ? 1 : 0]);
    // "both ways": after A → B finished cleanly, copy B → A in the same job (nothing is ever deleted)
    if ($both === '1' && strpos($msg, 'Finished') === 0 && empty($job['errors'])) {
        $j2 = ['user' => $job['user'], 'src' => $job['dest'], 'dest' => $job['src'], 'all' => true, 'layout' => 'd2d', 'both' => 1, 'pass' => 2, 'started' => time(),
               'phase' => 'Now the other way: counting files…', 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'copied' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0,
               'firstPass' => ['copied' => $job['copied'] ?? 0, 'bytes' => $job['doneBytes'] ?? 0, 'msg' => $msg], 'recent' => $job['recent'] ?? []];
        $keep = imp_job(); if (isset($keep['pid'])) $j2['pid'] = $keep['pid'];
        imp_save($j2);
        passthru('php ' . escapeshellarg(__FILE__) . ' ' . implode(' ', array_map('escapeshellarg', [$job['user'], $job['dest'], $job['src'], '1', 'd2d', '', '0', '0'])));
    }
    exit;
};
$destRoot = $u ? resolve($u, $target) : null;
// several parts of one device (e.g. a camera's own memory + its SD card) come as one list: "name1\nname2"
$srcNames = array_values(array_filter(explode("\n", $srcName), 'strlen'));
if (!$u || !$srcNames || $destRoot === null) $end('USB disk or folder not found');
// "out": the sources are Pi Cloud folders / files, the target is a USB disk
if (!in_array($layout, ['out', 'drive', 'd2d'], true)) foreach ($srcNames as $n) if (empty($drives[$n]['usb'])) $end('USB disk not found: ' . $n);
if (in_array($layout, ['out', 'drive', 'd2d'], true)) $dedupe = '0';   // "drive": moving a whole Pi Cloud drive onto another disk — copy every file
if (!is_dir($destRoot)) @mkdir($destRoot, 0775, true);
$stopFile = imp_dir() . '/stop';

// 1) list the files to copy
$list = [];
$walk = function ($d) use (&$walk, &$list, $all, $keepHidden) {
    foreach (@scandir($d) ?: [] as $f) {
        if ($f === '.' || $f === '..' || $f === 'System Volume Information' || $f === '$RECYCLE.BIN' || $f === 'lost+found') continue;
        // a whole-drive move keeps hidden files too (except Pi Cloud's own work files and part-copies)
        if ($f[0] === '.' && (!$keepHidden || strpos($f, '.picloud') === 0 || substr($f, -14) === '.picloud-part' || in_array($f, ['.Trashes', '.Trash-1000', '.Spotlight-V100', '.fseventsd'], true))) continue;
        $p = "$d/$f";
        if (is_link($p)) continue;
        if (is_dir($p)) { $walk($p); continue; }
        if ($all === '1' || imp_kind($f) !== '') $list[] = $p;
    }
};
$roots = [];
$renamedTo = [];   // list index → new name (two different files had the same name)
$rootOf = [];   // d2d: source folder → its Pi Cloud name (for the log and for renamed files)
foreach ($srcNames as $n) {
    if ($layout === 'out') {
        $a = resolve($u, clean_rel($n));
        if ($a === null || !file_exists($a)) continue;
        $src = dirname($a);                       // keep the folder's own name on the disk
        $from = count($list);
        if (is_dir($a)) $walk($a); else $list[] = $a;
        for ($i = $from; $i < count($list); $i++) $roots[$i] = $src;
        continue;
    }
    if ($layout === 'd2d') {
        // drive → drive: the folder's CONTENTS go into the target folder, same structure
        $a = resolve($u, clean_rel($n));
        if ($a === null || !file_exists($a)) $end('Not found: ' . $n);
        $from = count($list);
        if (is_dir($a)) { $src = $a; $walk($a); } else { $src = dirname($a); $list[] = $a; }
        $rootOf[$src] = $n;
        for ($i = $from; $i < count($list); $i++) $roots[$i] = $src;
        continue;
    }
    if (!isset($drives[$n])) continue;
    $src = rtrim($drives[$n]['path'], '/');
    $from = count($list);
    if ($only) {
        foreach ($only as $f) {
            $f = str_replace(['/', '\\'], '', $f);
            if ($f === '' || $f === '.' || $f === '..') continue;
            if (is_dir("$src/$f") && !is_link("$src/$f")) $walk("$src/$f");
            elseif (is_file("$src/$f")) $list[] = "$src/$f";
        }
    } else $walk($src);
    for ($i = $from; $i < count($list); $i++) $roots[$i] = $src;
}
$job['files'] = count($list);
foreach ($list as $p) $job['bytes'] += fsize($p);
if ($layout === 'd2d' && $destRoot !== null) {
    $free = @disk_free_space($destRoot);
    if ($free !== false && $job['bytes'] > $free + 1048576) $end('Not enough space: needs ' . round($job['bytes'] / 1e9, 1) . ' GB, free ' . round($free / 1e9, 1) . ' GB');
}
$job['phase'] = 'Copying'; $save();

// 2) copy, skipping anything Pi Cloud already has (same content anywhere, not counting the USB disk itself)
$last = 0;
foreach ($list as $li => $p) {
    $src = $roots[$li];
    if (is_file($stopFile)) { @unlink($stopFile); $end('Stopped'); }
    $size = fsize($p);
    $job['current'] = substr($p, strlen($src) + 1);
    $job['dir'] = $layout === 'out' ? 'down' : 'up'; $job['file'] = $job['current']; $job['curSize'] = $size; $job['curStart'] = $job['doneBytes'];
    $job['from'] = ($layout === 'd2d' ? ($rootOf[$src] ?? basename($src)) : basename($src)) . '/' . $job['current'];
    $relHere = substr($p, strlen($src) + 1);
    $mt = (int)@filemtime($p);
    if ($plain) {
        // a plain copy: the same folders as on the disk
        $dst = "$destRoot/$relHere";
        $dir = dirname($dst);
        if (is_file($dst) && fsize($dst) === $size) { $job['skipped']++; $job['done']++; $job['doneBytes'] += $size; $log($relHere, $size, 'already there'); continue; }
    }
    $fp = $dedupe === '1' ? file_fp($p) : '';
    $have = $fp ? array_filter(fp_get($fp), function ($a) { return strpos($a, rtrim(AUTO_MOUNT_DIR, '/') . '/') !== 0; }) : [];
    if ($have) { $job['skipped']++; $job['done']++; $job['doneBytes'] += $size; $log($relHere, $size, 'already on Pi Cloud'); continue; }
    if ($layout === 'camera') {
        $k = imp_kind($p);
        $sub = $k === 'video' || $k === 'side' ? 'Videos' : ($k === 'image' ? 'Photos' : 'Other files');
        $dir = "$destRoot/$sub/" . date('Y-m', $mt ?: time());
        $dst = "$dir/" . basename($p);
    }
    if (!is_dir($dir)) @mkdir($dir, 0775, true);
    $job['to'] = rtrim($target, '/') . '/' . substr($dst, strlen($destRoot) + 1);
    if (file_exists($dst)) {
        $dst = unique_path($dst);
        // two different files with the same name: both kept; remember the new name so albums / shares can follow
        $renamedTo[$li] = substr($dst, strlen($destRoot) + 1);
        if ($layout === 'd2d') @file_put_contents(imp_dir() . '/renamed.jsonl', json_encode([$rootOf[$src] ?? '', $relHere, substr($dst, strlen($destRoot) + 1)]) . "\n", FILE_APPEND);
    }
    $tmp = "$dst.picloud-part";
    $skippedNow = false;
    $c0 = job_ctl(imp_dir(), $job, $save);
    if ($c0 === 'skip') { $job['skippedByYou'] = ($job['skippedByYou'] ?? 0) + 1; $job['done']++; $job['doneBytes'] += $size; continue; }
    $in = @fopen($p, 'rb'); $out = $in ? @fopen($tmp, 'wb') : false;
    $ok = $in && $out;
    while ($ok && !feof($in)) {
        $b = fread($in, 4 << 20);
        if ($b === false || ($b !== '' && fwrite($out, $b) !== strlen($b))) { $ok = false; break; }
        $job['doneBytes'] += strlen($b);
        $c = job_ctl(imp_dir(), $job, $save);
        if ($c === 'skip') { $ok = false; $job['skippedByYou'] = ($job['skippedByYou'] ?? 0) + 1; $job['doneBytes'] = $job['curStart'] + $size; $skippedNow = true; break; }
        if (time() - $last >= 2) {
            $last = time(); $save();
            if (is_file($stopFile)) { fclose($in); fclose($out); @unlink($tmp); @unlink($stopFile); $end('Stopped'); }
        }
    }
    if ($in) fclose($in);
    if ($out) fclose($out);
    if ($ok && fsize($tmp) == $size && @rename($tmp, $dst)) {
        if ($mt) @touch($dst, $mt);
        fp_put($dst, $fp);
        $job['copied']++;
        $log($job['current'], $size, 'ok');
    } elseif ($skippedNow) {
        @unlink($tmp); $log($job['current'], $size, 'skipped by you');
    } else {
        $why = copy_fail_reason($p, dirname($dst));
        @unlink($tmp); $job['errors']++; $log($job['current'], $size, 'failed: ' . $why);
        if (count($job['failures'] ?? []) < 40) $job['failures'][] = ['f' => $job['current'], 'why' => $why];
        if ($why === 'disk full') $end('Not enough space on the target disk');
    }
    $job['done']++;
    if (time() - $last >= 2) { $last = time(); $save(); }
}
$job['current'] = '';
if (($layout === 'drive' || $layout === 'd2d') && !$job['errors']) {
    // check: every file of the old drive is on the new disk, same size (hidden Pi Cloud work files excepted)
    $job['phase'] = 'Checking every file…'; $job['file'] = ''; $save();
    $miss = 0; $checked = 0; $bad = [];
    foreach ($list as $li => $p) {
        $relHere = substr($p, strlen($roots[$li]) + 1);
        $d = "$destRoot/" . ($renamedTo[$li] ?? $relHere);
        $checked++;
        if (!is_file($d) || fsize($d) !== fsize($p)) { $miss++; if (count($bad) < 20) $bad[] = $relHere; }
        if ($checked % 500 === 0) { $job['phase'] = "Checking every file… $checked / " . count($list); $save(); }
    }
    $job['verified'] = ['files' => $checked, 'missing' => $miss, 'examples' => $bad, 'ok' => $miss === 0, 'at' => time()];
    $end($miss ? "Copied, but $miss files differ — not safe to switch yet" : "Finished · all $checked files checked");
}
$end($job['errors'] ? 'Finished with ' . $job['errors'] . ' errors' : 'Finished');
