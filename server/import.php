<?php
// Background copy from a plugged-in USB disk / camera into Pi Cloud (started by api.php usb_import)
// php import.php <user> <usb drive name> <target "Drive/folder"> <all 0|1>
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $srcName, $target, $all) = $argv + [null, '', '', '', '0'];
$u = user_record($user);
$drives = $u ? user_drives($u) : [];
$job = imp_job();
$log = function ($file, $size, $res) use (&$job) {
    $job['recent'][] = [time(), 'up', $file, $size, $res];
    if (count($job['recent']) > 40) $job['recent'] = array_slice($job['recent'], -40);
};
$save = function () use (&$job) { $keep = imp_job(); if (isset($keep['pid'])) $job['pid'] = $keep['pid']; imp_save($job); };
$end = function ($msg) use (&$job, $save) {
    $job['phase'] = $msg; $job['finished'] = time(); $save();
    hist_add(['user' => $job['user'] ?? '', 'kind' => 'import', 'label' => 'Import ' . ($job['src'] ?? '') . ' → ' . ($job['dest'] ?? ''),
              'files' => $job['copied'] ?? 0, 'bytes' => $job['doneBytes'] ?? 0, 'secs' => max(1, time() - (int)($job['started'] ?? time())),
              'ok' => (empty($job['errors']) && strpos($msg, 'Finished') === 0) ? 1 : 0, 'error' => (empty($job['errors']) && strpos($msg, 'Finished') === 0) ? null : $msg]);
    exit;
};
$destRoot = $u ? resolve($u, $target) : null;
// several parts of one device (e.g. a camera's own memory + its SD card) come as one list: "name1\nname2"
$srcNames = array_values(array_filter(explode("\n", $srcName), 'strlen'));
if (!$u || !$srcNames || $destRoot === null) $end('USB disk or folder not found');
foreach ($srcNames as $n) if (empty($drives[$n]['usb'])) $end('USB disk not found: ' . $n);
if (!is_dir($destRoot)) @mkdir($destRoot, 0775, true);
$stopFile = imp_dir() . '/stop';

// 1) list the files to copy
$list = [];
$walk = function ($d) use (&$walk, &$list, $all) {
    foreach (@scandir($d) ?: [] as $f) {
        if ($f === '.' || $f === '..' || $f[0] === '.' || $f === 'System Volume Information' || $f === '$RECYCLE.BIN') continue;
        $p = "$d/$f";
        if (is_link($p)) continue;
        if (is_dir($p)) { $walk($p); continue; }
        if ($all === '1' || imp_kind($f) !== '') $list[] = $p;
    }
};
$roots = [];
foreach ($srcNames as $n) {
    $src = rtrim($drives[$n]['path'], '/');
    $from = count($list);
    $walk($src);
    for ($i = $from; $i < count($list); $i++) $roots[$i] = $src;
}
$job['files'] = count($list);
foreach ($list as $p) $job['bytes'] += fsize($p);
$job['phase'] = 'Copying'; $save();

// 2) copy, skipping anything Pi Cloud already has (same content anywhere, not counting the USB disk itself)
$last = 0;
foreach ($list as $li => $p) {
    $src = $roots[$li];
    if (is_file($stopFile)) { @unlink($stopFile); $end('Stopped'); }
    $size = fsize($p);
    $job['current'] = substr($p, strlen($src) + 1);
    $job['dir'] = 'up'; $job['file'] = $job['current']; $job['curSize'] = $size; $job['curStart'] = $job['doneBytes'];
    $job['from'] = basename($src) . '/' . $job['current'];
    $fp = file_fp($p);
    $have = $fp ? array_filter(fp_get($fp), function ($a) { return strpos($a, rtrim(AUTO_MOUNT_DIR, '/') . '/') !== 0; }) : [];
    if ($have) { $job['skipped']++; $job['done']++; $job['doneBytes'] += $size; $log(substr($p, strlen($src) + 1), $size, 'already on Pi Cloud'); continue; }
    $k = imp_kind($p);
    $sub = $k === 'video' ? 'Videos' : ($k === 'image' ? 'Photos' : 'Other files');
    $mt = (int)@filemtime($p);
    $dir = "$destRoot/$sub/" . date('Y-m', $mt ?: time());
    if (!is_dir($dir)) @mkdir($dir, 0775, true);
    $dst = "$dir/" . basename($p);
    $job['to'] = $target . '/' . substr($dir, strlen($destRoot) + 1) . '/' . basename($p);
    if (file_exists($dst)) $dst = unique_path($dst);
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
        @unlink($tmp); $job['errors']++; $log($job['current'], $size, 'failed');
    }
    $job['done']++;
    if (time() - $last >= 2) { $last = time(); $save(); }
}
$job['current'] = '';
$end($job['errors'] ? 'Finished with ' . $job['errors'] . ' errors' : 'Finished');
