<?php
// Two-way sync between a plugged-in USB disk and Pi Cloud (started by api.php sync_start / autoimport.php)
//   php sync.php <user> <usb drive name> <Pi Cloud drive>
// Both sides: <root>/Camera Backup/<phone>/<album>/<YYYY-MM>/<file>
// Never deletes anything: files deleted on one side since the last sync are listed for the user to decide.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $usbName, $dest, $pairId) = $argv + [null, '', '', '', ''];
$job = sync_job() + ['user' => $user, 'usb' => $usbName, 'dest' => $dest, 'started' => time(), 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0,
                     'toCloud' => 0, 'toDrive' => 0, 'moved' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0];
// last files handled, for the live activity page: [time, dir, file, size, result]
$log = function ($dir, $file, $size, $res) use (&$job) {
    $job['recent'][] = [time(), $dir, $file, $size, $res];
    if (count($job['recent']) > 40) $job['recent'] = array_slice($job['recent'], -40);
};
$save = function () use (&$job) { $keep = sync_job(); if (isset($keep['pid'])) $job['pid'] = $keep['pid']; sync_job_save($job); };
$act = function ($force = 0) use (&$job) {
    act_put('sync', ['user' => $job['user'] ?? '', 'kind' => 'sync', 'pid' => getmypid(),
        'label' => 'Syncing ' . ($job['usb'] ?? '') . ' ⇄ ' . ($job['dest'] ?? '') . ' · ' . ($job['phase'] ?? ''),
        'total' => $job['bytes'] ?? 0, 'done' => $job['doneBytes'] ?? 0, 'force' => $force]);
};
$end = function ($msg) use (&$job, $save) {
    if (!empty($GLOBALS['TQ'])) { thumb_queue($GLOBALS['TQ']); $GLOBALS['TQ'] = []; }
    $job['phase'] = $msg; $job['finished'] = time(); $save();
    act_end('sync');
    $ok = strpos($msg, 'Finished') === 0 && empty($job['errors']);
    hist_add(['user' => $job['user'] ?? '', 'kind' => 'import', 'label' => 'Sync ' . ($job['usb'] ?? '') . ' ⇄ ' . ($job['dest'] ?? ''),
              'files' => ($job['toCloud'] ?? 0) + ($job['toDrive'] ?? 0), 'bytes' => $job['doneBytes'] ?? 0,
              'secs' => max(1, time() - (int)($job['started'] ?? time())), 'ok' => $ok ? 1 : 0, 'error' => $ok ? null : $msg,
              'errors' => $job['errors'] ?? 0, 'skippedByYou' => $job['skippedByYou'] ?? 0, 'failures' => array_slice($job['failures'] ?? [], 0, 20)]);
    exit;
};
// if anything stops the job early (an error message from the checks), still mark it as finished
register_shutdown_function(function () use (&$job, $save) {
    if (!empty($job['finished'])) return;
    $job['phase'] = $GLOBALS['LAST_ERR'] ?? 'Stopped unexpectedly'; $job['finished'] = time(); $save(); act_end('sync');
});
$u = user_record($user);
if (!$u) $end('User not found');
try { $t = sync_target($u, $usbName, $dest, $pairId); } catch (Throwable $e) { $end('Cannot start: ' . $e->getMessage()); }
$D = $t['drive']; $C = $t['cloud'];
if (!is_dir($C) && !@mkdir($C, 0775, true)) $end('Cannot create ' . $t['cloudRel']);
if (!is_dir($D) && !@mkdir($D, 0775, true)) $end('Cannot write to the USB disk (read-only?)');
$stopFile = sync_dir() . '/stop';
$st = sync_state($t['state']);
$M = $st['manifest'] ?? [];          // rel => size, on both sides after the last sync
$first = !$M;
$usbRoot = rtrim(AUTO_MOUNT_DIR, '/') . '/';

// ---- 1) compare ----
$job['phase'] = 'Comparing…'; $save(); $act(1);
$d = sync_scan($D);
$c = sync_scan($C);
$toCloud = []; $toDrive = []; $goneDrive = []; $goneCloud = []; $conflicts = 0;
foreach ($d as $rel => $x) {
    if (isset($c[$rel])) { if ($c[$rel][0] != $x[0]) $conflicts++; continue; }
    if (isset($M[$rel])) $goneCloud[$rel] = $x; else $toCloud[$rel] = $x;
}
foreach ($c as $rel => $x) {
    if (isset($d[$rel])) continue;
    if (isset($M[$rel])) $goneDrive[$rel] = $x; else $toDrive[$rel] = $x;
}
// content of the files that are new on the drive (to find moves, and what Pi Cloud already has)
$fpNewDrive = [];
foreach ($toCloud as $rel => $x) { $fp = file_fp("$D/$rel"); if ($fp) $fpNewDrive[$fp] = $rel; if (is_file($stopFile)) { @unlink($stopFile); $end('Stopped'); } }
$movedRel = function ($from, $to) use (&$M) { if (isset($M[$from])) { $M[$to] = $M[$from]; unset($M[$from]); } };
$move = function ($a, $b) {
    if (file_exists($b)) return false;
    if (!is_dir(dirname($b)) && !@mkdir(dirname($b), 0775, true)) return false;
    if (!@rename($a, $b)) return false;
    @rmdir(dirname($a));
    return true;
};
// moved in Pi Cloud (e.g. to another album): make the same move on the drive
foreach ($goneCloud as $rel => $x) {
    $fp = file_fp("$D/$rel");
    if (!$fp) continue;
    foreach (fp_get($fp) as $p) {
        if (strpos($p, $C . '/') !== 0) continue;
        $nrel = substr($p, strlen($C) + 1);
        if (isset($toDrive[$nrel]) && $move("$D/$rel", "$D/$nrel")) {
            unset($goneCloud[$rel], $toDrive[$nrel]); $movedRel($rel, $nrel); $M[$nrel] = $x[0]; $job['moved']++;
            break;
        }
    }
}
// moved on the drive: make the same move in Pi Cloud
foreach ($goneDrive as $rel => $x) {
    $fp = file_fp("$C/$rel");
    if (!$fp || !isset($fpNewDrive[$fp])) continue;
    $nrel = $fpNewDrive[$fp];
    if (isset($toCloud[$nrel]) && $move("$C/$rel", "$C/$nrel")) {
        fp_put("$C/$nrel");
        albums_path_changed($u, $t['cloudRel'] . '/' . $rel, $t['cloudRel'] . '/' . $nrel);
        unset($goneDrive[$rel], $toCloud[$nrel], $fpNewDrive[$fp]); $movedRel($rel, $nrel); $M[$nrel] = $x[0]; $job['moved']++;
    }
}
// new on the drive but Pi Cloud already has the same content somewhere: don't copy it again
$force = $st['force'] ?? [];   // "copy back" chosen by the user: always copy
foreach ($fpNewDrive as $fp => $rel) {
    if (!isset($toCloud[$rel]) || isset($force[$rel])) continue;
    $have = array_filter(fp_get($fp), function ($p) use ($usbRoot) { return strpos($p, $usbRoot) !== 0; });
    if ($have) { unset($toCloud[$rel]); $job['skipped']++; }
}

// ---- 2) copy new files both ways ----
$job['files'] = count($toCloud) + count($toDrive);
$job['bytes'] = array_sum(array_map(function ($x) { return $x[0]; }, $toCloud)) + array_sum(array_map(function ($x) { return $x[0]; }, $toDrive));
$job['phase'] = 'Copying'; $save(); $act(1);
$last = 0;
$copy = function ($src, $dst, $mt) use (&$job, &$last, $save, $act, $stopFile, $end) {
    $size = fsize($src);
    if (!is_dir(dirname($dst)) && !@mkdir(dirname($dst), 0775, true)) return false;
    $free = @disk_free_space(dirname($dst));
    if ($free !== false && $free < $size + 64 * 1024 * 1024) { $job['full'] = true; return false; }
    $tmp = "$dst.picloud-part";
    $in = @fopen($src, 'rb'); $out = $in ? @fopen($tmp, 'wb') : false;
    $ok = $in && $out;
    while ($ok && !feof($in)) {
        $b = fread($in, 4 << 20);
        if ($b === false || ($b !== '' && fwrite($out, $b) !== strlen($b))) { $ok = false; break; }
        $job['doneBytes'] += strlen($b);
        $c = job_ctl(sync_dir(), $job, $save);
        if ($c === 'skip' || $c === 'folder') { fclose($in); fclose($out); @unlink($tmp); return $c; }
        if (time() - $last >= 2) {
            $last = time(); $save(); $act();
            if (is_file($stopFile)) { fclose($in); fclose($out); @unlink($tmp); @unlink($stopFile); $end('Stopped'); }
        }
    }
    if ($in) fclose($in);
    if ($out) fclose($out);
    if ($ok && fsize($tmp) == $size && @rename($tmp, $dst)) { if ($mt) @touch($dst, $mt); return true; }
    @unlink($tmp);
    return false;
};
foreach ($toCloud as $rel => $x) {
    if (is_file($stopFile)) { @unlink($stopFile); $end('Stopped'); }
    $job['current'] = 'to Pi Cloud: ' . $rel;
    $job['dir'] = 'up'; $job['file'] = $rel; $job['curSize'] = $x[0]; $job['curStart'] = $job['doneBytes'];
    $job['from'] = rtrim($t['usb'] . '/' . $t['usbRel'], '/') . '/' . $rel; $job['to'] = $t['cloudRel'] . '/' . $rel;
    $dst = "$C/$rel";
    if (file_exists($dst)) { $job['errors']++; continue; }
    $c = job_ctl(sync_dir(), $job, $save);
    if ($c === 'folder') { @unlink(sync_dir() . '/skipfolder'); $end('Skipped by you'); }
    if ($c === 'skip') { $job['skippedByYou'] = ($job['skippedByYou'] ?? 0) + 1; $job['done']++; continue; }
    $r = $copy("$D/$rel", $dst, $x[1]);
    if ($r === 'folder') { @unlink(sync_dir() . '/skipfolder'); $end('Skipped by you'); }
    if ($r === 'skip') { $job['skippedByYou'] = ($job['skippedByYou'] ?? 0) + 1; $job['done']++; $job['doneBytes'] = $job['curStart'] + $x[0]; $log('up', $rel, $x[0], 'skipped by you'); continue; }
    if ($r) {
        $log('up', $rel, $x[0], 'ok');
        fp_put($dst); $M[$rel] = $x[0]; $job['toCloud']++;
        $GLOBALS['TQ'][] = $dst; if (count($GLOBALS['TQ']) >= 100) { thumb_queue($GLOBALS['TQ']); $GLOBALS['TQ'] = []; }
    }
    else {
        $why = !empty($job['full']) ? 'disk full' : copy_fail_reason("$D/$rel", dirname($dst));
        $log('up', $rel, $x[0], $why === 'disk full' ? 'disk full' : 'failed: ' . $why); $job['errors']++;
        if (count($job['failures'] ?? []) < 40) $job['failures'][] = ['f' => $rel, 'why' => $why];
        if (!empty($job['full'])) break;
    }
    $job['done']++;
}
$fullCloud = !empty($job['full']); unset($job['full']);
foreach ($toDrive as $rel => $x) {
    if (is_file($stopFile)) { @unlink($stopFile); $end('Stopped'); }
    $job['current'] = 'to USB: ' . $rel;
    $job['dir'] = 'down'; $job['file'] = $rel; $job['curSize'] = $x[0]; $job['curStart'] = $job['doneBytes'];
    $job['from'] = $t['cloudRel'] . '/' . $rel; $job['to'] = rtrim($t['usb'] . '/' . $t['usbRel'], '/') . '/' . $rel;
    $dst = "$D/$rel";
    if (file_exists($dst)) { $job['errors']++; continue; }
    $c = job_ctl(sync_dir(), $job, $save);
    if ($c === 'folder') { @unlink(sync_dir() . '/skipfolder'); $end('Skipped by you'); }
    if ($c === 'skip') { $job['skippedByYou'] = ($job['skippedByYou'] ?? 0) + 1; $job['done']++; continue; }
    $r = $copy("$C/$rel", $dst, $x[1]);
    if ($r === 'folder') { @unlink(sync_dir() . '/skipfolder'); $end('Skipped by you'); }
    if ($r === 'skip') { $job['skippedByYou'] = ($job['skippedByYou'] ?? 0) + 1; $job['done']++; $job['doneBytes'] = $job['curStart'] + $x[0]; $log('down', $rel, $x[0], 'skipped by you'); continue; }
    if ($r) { $M[$rel] = $x[0]; $job['toDrive']++; $log('down', $rel, $x[0], 'ok'); }
    else {
        $why = !empty($job['full']) ? 'disk full' : copy_fail_reason("$C/$rel", dirname($dst));
        $log('down', $rel, $x[0], $why === 'disk full' ? 'disk full' : 'failed: ' . $why); $job['errors']++;
        if (count($job['failures'] ?? []) < 40) $job['failures'][] = ['f' => $rel, 'why' => $why];
        if (!empty($job['full'])) break;
    }
    $job['done']++;
}
$fullDrive = !empty($job['full']); unset($job['full']);
@exec('sync');

// ---- 3) remember what is on both sides; deletions wait for the user ----
foreach ($d as $rel => $x) if (isset($c[$rel]) && $c[$rel][0] == $x[0]) $M[$rel] = $x[0];
foreach (array_keys($force) as $rel) if (isset($M[$rel])) unset($force[$rel]);   // done
$st = ['manifest' => $M, 'force' => $force, 'goneDrive' => $goneDrive, 'goneCloud' => $goneCloud, 'last' => time(),
       'result' => ['toCloud' => $job['toCloud'], 'toDrive' => $job['toDrive'], 'moved' => $job['moved'], 'skipped' => $job['skipped'],
                    'errors' => $job['errors'], 'conflicts' => $conflicts, 'first' => $first]];
sync_state_save($t['state'], $st);
$job['goneDrive'] = count($goneDrive); $job['goneCloud'] = count($goneCloud); $job['current'] = ''; $job['dir'] = ''; $job['file'] = '';
$job['conflicts'] = $conflicts;
if ($fullCloud) $end('Pi Cloud drive is full — copied what fitted');
if ($fullDrive) $end('USB disk is full — copied what fitted');
$end('Finished');
