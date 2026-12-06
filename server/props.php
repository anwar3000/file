<?php
// Properties of a drive / folder in the background: how many files, photos, videos, size, oldest / newest,
// and (with a second folder) what is NOT there yet = still to copy. A file counts as "already there" when the
// other side has a file with the same name and size anywhere in it (camera copies are sorted into other folders).
// php props.php <user> <path> [<compare path>]
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
ini_set('memory_limit', '2048M');
list(, $user, $rel, $cmp) = $argv + [null, '', '', ''];
$u = user_record($user);
$out = props_file($rel, $cmp);
$r = ['path' => $rel, 'compare' => $cmp, 'started' => time(), 'running' => 1, 'pid' => getmypid(), 'phase' => 'Counting…',
      'files' => 0, 'folders' => 0, 'bytes' => 0, 'photos' => 0, 'pbytes' => 0, 'videos' => 0, 'vbytes' => 0, 'others' => 0, 'obytes' => 0,
      'oldest' => 0, 'newest' => 0, 'types' => []];
$save = function () use (&$r, $out) { @file_put_contents($out . '.tmp', json_encode($r, JSON_UNESCAPED_SLASHES)); @rename($out . '.tmp', $out); };
$a = $u ? resolve($u, $rel) : null;
if (!$a || !is_dir($a)) { $r['running'] = 0; $r['error'] = 'Folder not found'; $save(); exit; }
$skipName = function ($f) { return $f[0] === '.' || in_array($f, ['System Volume Information', '$RECYCLE.BIN', 'lost+found', '@eaDir'], true); };
$walk = function ($dir, $each) use ($skipName) {
    $stack = [$dir];
    while ($stack) {
        $d = array_pop($stack);
        foreach (@scandir($d) ?: [] as $f) {
            if ($f === '.' || $f === '..' || $skipName($f)) continue;
            $p = "$d/$f";
            if (is_link($p)) continue;
            if (is_dir($p)) { $each($p, null); $stack[] = $p; continue; }
            $each($p, $f);
        }
    }
};
$save();
$n = 0; $al = strlen($a);
// the name + size list is kept too: a phone comparing its own drive with this folder gets it at once
$names = @fopen($out . '.names.tmp', 'wb');
$walk($a, function ($p, $f) use (&$r, &$n, $save, $names) {
    if ($f === null) { $r['folders']++; return; }
    $s = (float)@filesize($p); $m = (int)@filemtime($p);
    if ($names) fwrite($names, mb_strtolower($f) . '|' . (int)$s . "\n");
    $r['files']++; $r['bytes'] += $s;
    $k = imp_kind($f);
    if ($k === 'image') { $r['photos']++; $r['pbytes'] += $s; } elseif ($k === 'video') { $r['videos']++; $r['vbytes'] += $s; } else { $r['others']++; $r['obytes'] += $s; }
    $e = strtolower(pathinfo($f, PATHINFO_EXTENSION)); $e = $e === '' ? '(none)' : $e;
    $r['types'][$e] = ($r['types'][$e] ?? 0) + 1;
    if ($m > 0) { if (!$r['oldest'] || $m < $r['oldest']) $r['oldest'] = $m; if ($m > $r['newest']) $r['newest'] = $m; }
    if ((++$n % 3000) === 0) { $r['phase'] = 'Counting… ' . number_format($r['files']); $save(); }
});
if ($names) { fclose($names); @rename($out . '.names.tmp', props_file($rel, '') . '.names'); }
arsort($r['types']); $r['types'] = array_slice($r['types'], 0, 12, true);
if ($cmp !== '') {
    $b = resolve($u, $cmp);
    if (!$b || !is_dir($b)) { $r['cmpError'] = 'The other folder was not found (drive unplugged?)'; }
    else {
        // the other side: name + size of every file
        $r['phase'] = 'Reading ' . $cmp . '…'; $save();
        $have = []; $bn = 0;
        $walk($b, function ($p, $f) use (&$have, &$bn, &$r, $save) {
            if ($f === null) return;
            $have[strtolower($f) . '|' . @filesize($p)] = 1;
            if ((++$bn % 5000) === 0) { $r['phase'] = 'Reading the other side… ' . number_format($bn); $save(); }
        });
        $r['phase'] = 'Comparing…'; $save();
        $c = ['files' => $bn, 'there' => 0, 'missing' => 0, 'mbytes' => 0, 'mphotos' => 0, 'mvideos' => 0, 'mothers' => 0, 'byFolder' => [], 'sample' => []];
        $walk($a, function ($p, $f) use (&$c, &$have, $al) {
            if ($f === null) return;
            $s = @filesize($p);
            if (isset($have[strtolower($f) . '|' . $s])) { $c['there']++; return; }
            $c['missing']++; $c['mbytes'] += (float)$s;
            $k = imp_kind($f);
            if ($k === 'image') $c['mphotos']++; elseif ($k === 'video') $c['mvideos']++; else $c['mothers']++;
            $rp = substr($p, $al + 1);
            $top = strpos($rp, '/') === false ? '(top)' : substr($rp, 0, strpos($rp, '/'));
            $c['byFolder'][$top] = ($c['byFolder'][$top] ?? 0) + 1;
            if (count($c['sample']) < 60) $c['sample'][] = $rp;
        });
        arsort($c['byFolder']); $c['byFolder'] = array_slice($c['byFolder'], 0, 20, true);
        $r['cmp'] = $c;
    }
}
$r['running'] = 0; $r['finished'] = time(); $r['phase'] = 'Done';
$save();
