<?php
// ORGANISE LIBRARY — one tidy photo library:  <drive>/Photos/<phone or camera>/<year>/<year-month>/…
//   Screenshots, WhatsApp / Telegram / … and Other each get their own folder; identical copies are kept once
//   (the extra copies go to "<drive>/Photos/Duplicates (review)" — nothing is deleted); named folders become albums.
//   php organize.php <user> plan <drive>     → plan.json + a summary (nothing moves)
//   php organize.php <user> run              → moves by the plan, logs every move (undo.jsonl)
//   php organize.php <user> undo             → moves everything back
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $mode, $drive) = $argv + [null, '', '', ''];
$u = user_record($user);
if (!$u) exit(1);
$dir = org_dir();
$jf = "$dir/job.json";
$job = is_file($jf) ? (json_decode((string)file_get_contents($jf), true) ?: []) : [];
$save = function () use (&$job, $jf) { $job['beat'] = time(); @file_put_contents($jf, json_encode($job), LOCK_EX); };
$stopped = function () use ($dir) { clearstatcache(); return is_file("$dir/stop"); };
$job = array_merge($job, ['user' => $user, 'mode' => $mode, 'pid' => getmypid(), 'running' => true, 'started' => time(), 'finished' => 0, 'error' => null]);
$save();
$end = function ($msg, $ok = true) use (&$job, $save) {
    $job['running'] = false; $job['finished'] = time(); $job['phase'] = $msg; if (!$ok) $job['error'] = $msg;
    $save();
    @touch(SYS_DIR . '/autoalbums/.stale');
    exit;
};

// generic folder names: not albums
$generic = '/^(\d{4}(-\d{2})?|photos|videos|dcim|camera|camera backup|camera import|pictures|images|screenshots|whatsapp.*|telegram.*|instagram|snapchat|download|downloads|movies|100andro|100media|\d{3}[a-z]{5}|private|other|misc|new folder.*|backup|phone|mobile|.*\bhdd\b.*|my photos|google photos.*|insta360.*|dji.*|gopro.*|osmo.*)$/i';

if ($mode === 'plan') {
    $drives = user_drives($u);
    if (!isset($drives[$drive]) || drive_unmounted($drives[$drive])) $end('Pick a connected drive', false);
    $destRel = "$drive/Photos";
    $job['phase'] = 'Looking at your photos…'; $job['drive'] = $drive; $job['plan'] = null; $save();
    $roots = photo_roots($u);
    $moves = []; $groups = []; $albums = []; $seenFp = []; $dups = 0; $n = 0; $already = 0;
    $sizes = [];   // size → [abs …] to find identical copies cheaply
    $files = [];
    foreach ($roots as $rel => $abs) {
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($abs, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
        foreach ($it as $f) {
            if (!$f->isFile() || media_kind($f->getFilename()) === '') continue;
            $r = $rel . '/' . substr($f->getPathname(), strlen($abs) + 1);
            if (strpos($r, '/.') !== false || substr($r, -13) === '.picloud-part') continue;
            $files[] = [$r, $f->getPathname(), $f->getSize(), $f->getMTime()];
            if (++$n % 2000 === 0) { $job['phase'] = "Looking at your photos… $n found"; $save(); if ($stopped()) $end('Stopped'); }
        }
    }
    // dates taken + devices from the index (taken.php), else a quick look
    $ud = $drives; $idxs = [];
    $i = 0;
    foreach ($files as [$r, $abs, $size, $mt]) {
        $i++;
        if ($i % 1000 === 0) { $job['phase'] = "Reading dates and cameras… $i of " . count($files); $save(); if ($stopped()) $end('Stopped'); }
        $dn = explode('/', $r)[0]; $dp = $ud[$dn]['path'] ?? null;
        $dev = ''; $tk = $mt;
        if ($dp !== null && strpos($abs, $dp) === 0) {
            if (!isset($idxs[$dp])) { $tf = taken_file($dp); $idxs[$dp] = is_file($tf) ? (json_decode((string)file_get_contents($tf), true) ?: []) : []; }
            $ir = substr($abs, strlen($dp)); $e = $idxs[$dp][$ir] ?? null;
            if ($e && $e[0] === $mt && $e[1] === $size) { $tk = $e[2]; $dev = (string)($e[4] ?? ''); }
            else { $tk = taken_of($abs, $ir, $mt, false, $dev); }
        }
        if ($dev === '') $dev = media_device_from_path($r);
        $cat = media_category($r, $dev);
        $y = date('Y', $tk); $ym = date('Y-m', $tk);
        $l = strtolower($r);
        if ($cat === 'screenshot') $sub = "Screenshots/$y";
        elseif ($cat === 'received') {
            $app = 'Received';
            foreach (['whatsapp' => 'WhatsApp', 'telegram' => 'Telegram', 'instagram' => 'Instagram', 'snapchat' => 'Snapchat', 'messenger' => 'Messenger', 'facebook' => 'Facebook', 'download' => 'Downloads'] as $k => $v) if (strpos($l, $k) !== false) { $app = $v; break; }
            if (preg_match('/^(IMG|VID|AUD|PTT|STK)-\d{8}-WA\d+/i', basename($r))) $app = 'WhatsApp';
            $sub = "$app/$y";
        } elseif ($cat === 'camera') {
            $d = ($dev === '' || $dev === 'Unknown') ? 'Camera' : preg_replace('#[/\\\\:*?"<>|]#', '-', $dev);
            $sub = "$d/$y/$ym";
        } else $sub = "Other/$y";
        // a named folder ("Trip Kerala") is kept as an album
        $parts = array_slice(explode('/', $r), 1, -1); $album = '';
        for ($k = count($parts) - 1; $k >= 0; $k--) if (!preg_match($generic, $parts[$k]) && media_device_from_path(implode('/', array_slice($parts, 0, $k + 1)) . '/x') !== $parts[$k]) { $album = $parts[$k]; break; }
        if ($album !== '' && preg_match('/^(Camera Backup|Camera Import)$/', $parts[0] ?? '') && count($parts) >= 2 && $parts[1] === $album) $album = '';   // the phone folder
        $to = "$destRel/$sub/" . basename($r);
        if ($to === $r) { $already++; continue; }
        if (strpos($r, "$destRel/") === 0 && strpos($r, "$destRel/Duplicates (review)/") !== 0) {
            // already inside Photos/: only move if it is in the wrong place
            if (dirname($r) === dirname($to)) { $already++; continue; }
        }
        $sizes[$size][] = count($moves);
        $moves[] = ['from' => $r, 'to' => $to, 'size' => $size, 'cat' => $cat, 'group' => explode('/', $sub)[0], 'album' => $album];
    }
    // identical copies: same size, then same fingerprint (first + last 64 KB) — the first one stays, the others go to review
    $job['phase'] = 'Finding identical copies…'; $save();
    foreach ($sizes as $size => $idx) {
        if (count($idx) < 2 || $size < 1024) continue;
        $fps = [];
        foreach ($idx as $k) {
            $fp = file_fp(resolve($u, $moves[$k]['from']));
            if ($fp === null) continue;
            if (isset($fps[$fp])) {
                $moves[$k]['dup'] = $moves[$fps[$fp]]['to'];
                $moves[$k]['to'] = "$destRel/Duplicates (review)/" . $moves[$k]['group'] . '/' . basename($moves[$k]['from']);
                $moves[$k]['group'] = 'Duplicates (review)';
                $dups++;
            } else $fps[$fp] = $k;
        }
    }
    foreach ($moves as $m) {
        $g = $m['group'];
        if (!isset($groups[$g])) $groups[$g] = ['files' => 0, 'bytes' => 0];
        $groups[$g]['files']++; $groups[$g]['bytes'] += $m['size'];
        if ($m['album'] !== '') $albums[$m['album']] = ($albums[$m['album']] ?? 0) + 1;
    }
    uasort($groups, function ($a, $b) { return $b['files'] <=> $a['files']; });
    arsort($albums);
    @file_put_contents("$dir/plan.json", json_encode(['drive' => $drive, 'dest' => $destRel, 'moves' => $moves, 'made' => time()]), LOCK_EX);
    $examples = []; foreach (array_slice($moves, 0, 400, true) as $m) if (count($examples) < 8 && ($m['group'] !== 'Duplicates (review)' || count($examples) > 5)) $examples[] = [$m['from'], $m['to']];
    $job['plan'] = ['dest' => $destRel, 'files' => count($moves), 'bytes' => array_sum(array_column($moves, 'size')), 'groups' => $groups,
                    'albums' => array_slice($albums, 0, 40, true), 'albumCount' => count($albums), 'dups' => $dups, 'already' => $already, 'examples' => $examples];
    $end('Plan ready — nothing has been moved yet');
}

if ($mode === 'run') {
    $plan = json_decode((string)@file_get_contents("$dir/plan.json"), true);
    if (!$plan || empty($plan['moves'])) $end('Make a plan first', false);
    $log = fopen("$dir/undo.jsonl", 'a');
    $total = count($plan['moves']); $done = 0; $moved = 0; $failed = 0; $bytes = 0;
    $map = [];         // old Pi Cloud path → new
    $rw = [];          // the same, but copies point at the kept file
    $albumItems = [];  // album name → new paths
    $job['progress'] = ['done' => 0, 'total' => $total, 'moved' => 0, 'failed' => 0]; $job['phase'] = 'Moving…'; $save();
    $t0 = microtime(true);
    foreach ($plan['moves'] as $m) {
        if ($stopped()) break;
        $done++;
        $src = resolve($u, $m['from']); $dst = resolve($u, $m['to']);
        if ($src === null || $dst === null || !is_file($src)) { $failed++; continue; }
        if (!is_dir(dirname($dst)) && !@mkdir(dirname($dst), 0775, true)) { $failed++; continue; }
        if (file_exists($dst)) $dst = unique_path($dst);
        $ok = @rename($src, $dst);
        if (!$ok) {   // another disk: copy, check the size, then remove the original
            $mt = @filemtime($src);
            if (@copy($src, $dst) && fsize($dst) === fsize($src)) { @touch($dst, $mt); $ok = @unlink($src); if (!$ok) @unlink($dst); }
            else @unlink($dst);
        }
        if (!$ok) { $failed++; continue; }
        $newRel = $m['to'] === '' ? '' : dirname($m['to']) . '/' . basename($dst);
        fwrite($log, json_encode([$m['from'], $newRel]) . "\n");
        $map[$m['from']] = $newRel; $moved++; $bytes += $m['size'];
        $rw[$m['from']] = empty($m['dup']) ? $newRel : $m['dup'];   // albums / links: a copy points at the kept one
        if ($m['album'] !== '') $albumItems[$m['album']][] = empty($m['dup']) ? $newRel : $m['dup'];   // a copy: the album gets the kept one
        fp_put($dst);
        if ($done % 200 === 0) {
            $el = max(1, microtime(true) - $t0);
            $job['progress'] = ['done' => $done, 'total' => $total, 'moved' => $moved, 'failed' => $failed, 'eta' => (int)(($total - $done) * $el / $done), 'current' => $m['to']];
            $save();
        }
    }
    fclose($log);
    // albums: named folders become albums (or get the photos added), and saved paths follow the files
    $job['phase'] = 'Updating albums and links…'; $save();
    if ($map) {
        $all = albums_of($u);
        foreach ($albumItems as $name => $items) {
            $found = false;
            foreach ($all as &$a) if (mb_strtolower($a['name']) === mb_strtolower($name)) { $a['items'] = array_values(array_unique(array_merge($a['items'], $items))); $found = true; }
            unset($a);
            $items = array_values(array_unique($items));
            if (!$found) $all[] = ['id' => b64url(random_bytes(6)), 'name' => $name, 'items' => $items, 'cover' => $items[0] ?? '', 'created' => time(), 'fromFolder' => 1];
        }
        albums_put($u, $all);
        merge_rewrite_paths([], $rw);
    }
    // empty folders left behind
    $left = []; foreach (array_keys($map) as $r) { $d = resolve($u, dirname($r)); if ($d) $left[$d] = 1; }
    krsort($left);
    foreach (array_keys($left) as $d) { while ($d && is_dir($d) && count(@scandir($d) ?: []) === 2 && @rmdir($d)) $d = dirname($d); }
    @unlink("$dir/plan.json");
    $job['progress'] = ['done' => $done, 'total' => $total, 'moved' => $moved, 'failed' => $failed];
    $job['result'] = ['moved' => $moved, 'failed' => $failed, 'bytes' => $bytes, 'albums' => count($albumItems), 'at' => time()];
    shell_exec('setsid nohup nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/taken.php') . ' > /dev/null 2>&1 < /dev/null &');
    hist_add(['user' => $user, 'kind' => 'move', 'label' => "Organised photos: $moved moved into " . $plan['dest'], 'ok' => $failed ? 0 : 1, 'errors' => $failed]);
    $end($stopped() ? "Stopped — $moved moved so far (Undo puts them back)" : ($failed ? "Done — $moved moved, $failed could not be moved" : "Done — $moved files organised"));
}

if ($mode === 'undo') {
    $lines = @file("$dir/undo.jsonl", FILE_IGNORE_NEW_LINES) ?: [];
    if (!$lines) $end('Nothing to undo', false);
    $total = count($lines); $done = 0; $back = 0; $map = [];
    $job['phase'] = 'Putting files back…'; $save();
    foreach (array_reverse($lines) as $l) {
        $x = json_decode($l, true); if (!$x) continue;
        [$from, $to] = $x; $done++;
        $cur = resolve($u, $to); $orig = resolve($u, $from);
        if (!$cur || !$orig || !is_file($cur)) continue;
        if (!is_dir(dirname($orig))) @mkdir(dirname($orig), 0775, true);
        if (file_exists($orig)) continue;
        if (@rename($cur, $orig) || (@copy($cur, $orig) && fsize($orig) === fsize($cur) && @unlink($cur))) { $back++; $map[$to] = $from; }
        if ($done % 200 === 0) { $job['progress'] = ['done' => $done, 'total' => $total, 'moved' => $back, 'failed' => 0]; $save(); }
    }
    if ($map) {
        merge_rewrite_paths([], $map);
        $all = albums_of($u); $all = array_values(array_filter($all, function ($a) { return empty($a['fromFolder']) || $a['items']; })); albums_put($u, $all);
    }
    @rename("$dir/undo.jsonl", "$dir/undo-done-" . time() . '.jsonl');
    shell_exec('setsid nohup nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/taken.php') . ' > /dev/null 2>&1 < /dev/null &');
    hist_add(['user' => $user, 'kind' => 'move', 'label' => "Undo organise: $back files put back", 'ok' => 1]);
    $job['result'] = null;
    $end("Undone — $back files are back where they were");
}
$end('Unknown command', false);
