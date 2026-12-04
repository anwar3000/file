<?php
// Reel Studio: study the video library, turn a description into a reel plan, render it with ffmpeg.
// Data per user in SYS_DIR/reels/<user>/:  index.json (studied videos), music.json, study.json (job),
//   projects/<id>.json (reels), thumbs/<id>.jpg (scene previews), tags.json (your own tags per file / folder)
// Everything heavy runs in reels.php at low priority (nice / ionice), one job at a time per user.

const REEL_VIDEO = ['mp4', 'mov', 'm4v', 'mkv', '3gp', 'avi', 'mts', 'm2ts', 'webm', 'insv'];
const REEL_AUDIO = ['mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'opus'];

function reel_dir($u) {
    $d = SYS_DIR . '/reels/' . preg_replace('/[^A-Za-z0-9_.-]/', '_', $u['name']);
    foreach (['', '/projects', '/thumbs'] as $s) if (!is_dir($d . $s)) @mkdir($d . $s, 0770, true);
    return $d;
}
function reel_load($u, $f, $def = []) { $p = reel_dir($u) . '/' . $f; if (!is_file($p)) return $def; $j = json_decode((string)@file_get_contents($p), true); return is_array($j) ? $j : $def; }
function reel_save($u, $f, $data) { $p = reel_dir($u) . '/' . $f; @file_put_contents("$p.tmp", json_encode($data), LOCK_EX); @rename("$p.tmp", $p); }
function reel_job($u) { return reel_load($u, 'study.json'); }
function reel_running($u, $file) { $j = reel_load($u, $file); return !empty($j['pid']) && empty($j['finished']) && pid_alive($j['pid']); }
function reel_spawn($u, $args, $log) {
    $cmd = 'nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/reels.php') . ' ' . implode(' ', array_map('escapeshellarg', $args));
    return (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > ' . escapeshellarg(reel_dir($u) . '/' . $log) . ' 2>&1 < /dev/null & echo $!'));
}
function reel_threads() { $c = (int)@shell_exec('nproc') ?: 2; return max(1, min(4, intdiv($c, 2))); }

// ---------------------------------------------------------------- study ----
function reel_probe($abs) {
    $o = (string)@shell_exec('ffprobe -v error -print_format json -show_format -show_streams ' . escapeshellarg($abs) . ' 2>/dev/null');
    $j = json_decode($o, true);
    if (!is_array($j) || empty($j['streams'])) return null;
    $v = null; $audio = false;
    foreach ($j['streams'] as $s) {
        if (($s['codec_type'] ?? '') === 'video' && $v === null && (($s['disposition']['attached_pic'] ?? 0) == 0)) $v = $s;
        if (($s['codec_type'] ?? '') === 'audio') $audio = true;
    }
    if ($v === null) return null;
    $tags = array_change_key_case(($j['format']['tags'] ?? []) + ($v['tags'] ?? []), CASE_LOWER);
    $rot = (int)($v['tags']['rotate'] ?? 0);
    foreach ($v['side_data_list'] ?? [] as $sd) if (isset($sd['rotation'])) $rot = (int)$sd['rotation'];
    $w = (int)($v['width'] ?? 0); $h = (int)($v['height'] ?? 0);
    if (abs($rot) % 180 === 90) { $t = $w; $w = $h; $h = $t; }
    $fr = explode('/', (string)($v['avg_frame_rate'] ?? '0/1'));
    $fps = count($fr) === 2 && (float)$fr[1] > 0 ? round((float)$fr[0] / (float)$fr[1], 2) : 0;
    $created = 0;
    foreach (['com.apple.quicktime.creationdate', 'creation_time', 'date'] as $k) if (!empty($tags[$k]) && ($t = strtotime($tags[$k])) > 315532800) { $created = $t; break; }
    $make = trim(($tags['com.apple.quicktime.make'] ?? $tags['make'] ?? '') . ' ' . ($tags['com.apple.quicktime.model'] ?? $tags['model'] ?? ''));
    if ($make === '' && !empty($tags['encoder']) && stripos($tags['encoder'], 'dji') !== false) $make = $tags['encoder'];
    if ($make === '' && !empty($v['tags']['handler_name']) && stripos($v['tags']['handler_name'], 'dji') !== false) $make = 'DJI';
    $loc = $tags['com.apple.quicktime.location.iso6709'] ?? $tags['location'] ?? '';
    $gps = null;
    if (preg_match('/([+-]\d+\.\d+)([+-]\d+\.\d+)/', $loc, $m)) $gps = [(float)$m[1], (float)$m[2]];
    return ['dur' => round((float)($j['format']['duration'] ?? $v['duration'] ?? 0), 2), 'w' => $w, 'h' => $h, 'fps' => $fps,
            'audio' => $audio, 'created' => $created, 'make' => $make, 'gps' => $gps];
}

/** brightness / colour / change between frames, sampled from key frames (cheap) or 1 frame/s for short clips */
function reel_samples($abs, $dur, $full) {
    $ff = ffmpeg_bin(); if ($ff === '') return [];
    $vf = ($full ? 'fps=1,' : '') . "scale=160:-2,select='gte(scene\\,0)',signalstats,metadata=print:file=-";
    $cmd = escapeshellarg($ff) . ' -nostdin -hide_banner -loglevel error -threads ' . reel_threads() . ($full ? '' : ' -skip_frame nokey')
         . ' -i ' . escapeshellarg($abs) . ' -an -sn -dn -vf ' . escapeshellarg($vf) . ' -fps_mode passthrough -f null - 2>/dev/null';
    $h = popen($cmd, 'r'); if (!$h) return [];
    $out = []; $cur = null;
    while (($l = fgets($h)) !== false) {
        if (preg_match('/pts_time:([\d.]+)/', $l, $m)) { if ($cur) $out[] = $cur; $cur = ['t' => (float)$m[1], 'sc' => 0, 'y' => 0.5, 's' => 0.2, 'hu' => 0]; continue; }
        if (!$cur || !preg_match('/^lavfi\.([\w.]+)=([\d.eE+-]+)/', trim($l), $m)) continue;
        $v = (float)$m[2];
        if ($m[1] === 'scene_score') $cur['sc'] = $v;
        elseif ($m[1] === 'signalstats.YAVG') $cur['y'] = $v / 255;
        elseif ($m[1] === 'signalstats.SATAVG') $cur['s'] = min(1, $v / 90);
        elseif ($m[1] === 'signalstats.HUEAVG') $cur['hu'] = $v;
        if (is_file(SYS_DIR . '/reels/.stopall')) break;
    }
    if ($cur) $out[] = $cur;
    pclose($h);
    return $out;
}

/** cut the video into shots (scene changes, at most 8 s each) with a quality score */
function reel_segments(array $smp, $dur) {
    if (!$smp) return $dur > 1 ? [['s' => 0, 'e' => round($dur, 2), 'mo' => 0.05, 'y' => 0.5, 'sa' => 0.2, 'hu' => 0, 'q' => 0.4]] : [];
    $segs = []; $start = 0.0; $acc = [];
    $flush = function ($end) use (&$segs, &$start, &$acc) {
        if ($end - $start >= 0.8 && $acc) {
            $n = count($acc); $mo = array_sum(array_column($acc, 'sc')) / $n;
            $y = array_sum(array_column($acc, 'y')) / $n; $sa = array_sum(array_column($acc, 's')) / $n;
            $hu = array_sum(array_column($acc, 'hu')) / $n;
            $sd = 0; foreach ($acc as $a) $sd += ($a['sc'] - $mo) ** 2; $sd = sqrt($sd / $n);
            // well lit, colourful, some movement but not shaky
            $q = 1 - min(1, abs($y - 0.5) * 1.6) * 0.45 + $sa * 0.35 + min($mo, 0.25) * 1.2 - min($sd, 0.3) * 1.0;
            $segs[] = ['s' => round($start, 2), 'e' => round($end, 2), 'mo' => round($mo, 3), 'y' => round($y, 3), 'sa' => round($sa, 3), 'hu' => round($hu), 'q' => round(max(0, $q), 3)];
        }
        $start = $end; $acc = [];
    };
    foreach ($smp as $i => $p) {
        if ($i > 0 && ($p['sc'] > 0.38 || $p['t'] - $start > 8)) $flush($p['t']);
        if ($i > 0 || $p['sc'] <= 0.38) $acc[] = $p;
    }
    $flush($dur);
    return $segs;
}

function reel_words($s) {
    $s = mb_strtolower(preg_replace('/([a-z])([A-Z])/', '$1 $2', $s));
    return array_values(array_filter(preg_split('/[^\p{L}\p{N}]+/u', $s), function ($w) { return mb_strlen($w) >= 2 && !ctype_digit($w); }));
}

/** what the computer can tell about a video: camera kind, folder words, time of day, look, movement */
function reel_auto_tags($rel, array $v) {
    $t = [];
    $name = basename($rel); $low = mb_strtolower($rel); $mk = mb_strtolower($v['make'] ?? '');
    foreach (reel_words(dirname($rel)) as $w) $t[$w] = 1;
    if (preg_match('/dji|mavic|phantom|avata|\bfc\d{3,4}/', $mk) && !preg_match('/osmo|action|pocket/', $mk)) $t['drone'] = 1;
    if (preg_match('/^dji_\d+.*_d\.(mp4|mov)$/i', $name) || preg_match('/drone|mavic|aerial|\bfpv\b|dji mini|dji air/', $low)) $t['drone'] = 1;
    if (preg_match('/osmo|gopro|action/', $mk) || preg_match('/^(gopr|gx|gh)\d+/i', $name)) $t['action'] = 1;
    if (strpos($mk, 'insta360') !== false || preg_match('/\.insv$/i', $name)) $t['360'] = 1;
    if (preg_match('/samsung|apple|iphone|pixel|xiaomi|oneplus/', $mk) || preg_match('/^(vid|pxl)_|^\d{8}_\d{6}/i', $name)) $t['phone'] = 1;
    if (preg_match('/\b(car|cars|be ?6|mahindra|drive|driving|road|dashcam|ride)\b/', $low)) $t['car'] = 1;
    if (!empty($v['created'])) {
        $hr = (int)date('G', $v['created']);
        $t[$hr < 5 ? 'night' : ($hr < 11 ? 'morning' : ($hr < 16 ? 'day' : ($hr < 19 ? 'evening' : 'night')))] = 1;
        $t[mb_strtolower(date('F', $v['created']))] = 1; $t[date('Y', $v['created'])] = 1;
    }
    $segs = $v['segs'] ?? [];
    if ($segs) {
        $n = count($segs);
        $y = array_sum(array_column($segs, 'y')) / $n; $sa = array_sum(array_column($segs, 'sa')) / $n;
        $mo = array_sum(array_column($segs, 'mo')) / $n; $hu = array_sum(array_column($segs, 'hu')) / $n;
        if ($y < 0.22) $t['dark'] = 1; elseif ($y > 0.6) $t['bright'] = 1;
        if ($sa > 0.45) $t['colourful'] = 1;
        if ($y < 0.55 && $sa > 0.25 && ($hu < 60 || $hu > 330) && (isset($t['evening']) || isset($t['morning']))) $t['sunset'] = 1;
        if ($mo > 0.12) $t['fast'] = 1; elseif ($mo < 0.03) $t['calm'] = 1;
    }
    if (($v['h'] ?? 0) > ($v['w'] ?? 0)) $t['vertical'] = 1;
    if (max($v['w'] ?? 0, $v['h'] ?? 0) >= 3800) $t['4k'] = 1;
    return array_keys($t);
}

/** small preview picture of a moment in a video */
function reel_thumb_make($u, $abs, $at) {
    $id = substr(sha1($abs . '|' . round($at, 1)), 0, 16);
    $f = reel_dir($u) . "/thumbs/$id.jpg";
    if (!is_file($f)) {
        $ff = ffmpeg_bin();
        @shell_exec(escapeshellarg($ff) . ' -nostdin -loglevel error -threads 1 -ss ' . sprintf('%.2f', $at) . ' -i ' . escapeshellarg($abs)
            . ' -frames:v 1 -vf scale=240:-2 -q:v 6 -y ' . escapeshellarg($f) . ' 2>/dev/null');
    }
    return is_file($f) ? $id : '';
}

function reel_study_one($u, $abs, $rel) {
    $p = reel_probe($abs);
    if (!$p || $p['dur'] < 1) return null;
    $smp = reel_samples($abs, $p['dur'], false);
    if (count($smp) < max(3, $p['dur'] / 4) && $p['dur'] <= 240) $smp = reel_samples($abs, $p['dur'], true); // few key frames: look closer
    $p['segs'] = reel_segments($smp, $p['dur']);
    // previews for the best moments (max 8 per video)
    $order = $p['segs']; uasort($order, function ($a, $b) { return $b['q'] <=> $a['q']; });
    $n = 0;
    foreach (array_keys($order) as $i) {
        if ($n >= 8) break;
        $s = $p['segs'][$i];
        if ($s['e'] - $s['s'] < 1.2) continue;
        $p['segs'][$i]['th'] = reel_thumb_make($u, $abs, ($s['s'] + $s['e']) / 2); $n++;
    }
    if (empty($p['segs'][0]['th']) && $p['segs']) $p['segs'][0]['th'] = reel_thumb_make($u, $abs, min(1, $p['dur'] / 2));
    $p['size'] = fsize($abs); $p['mtime'] = filemtime($abs); $p['studied'] = time();
    $p['tags'] = reel_auto_tags($rel, $p);
    return $p;
}

/** every video / music file the user can see (rel => abs) */
function reel_scan($u, array $only = []) {
    $vids = []; $music = [];
    $roots = [];
    if ($only) { foreach ($only as $r) { $r = clean_rel($r); $a = resolve($u, $r); if ($a !== null && file_exists($a)) $roots[$r] = $a; } }
    else foreach (user_drives($u) as $dn => $d) { if (drive_unmounted($d)) continue; $a = resolve($u, $dn); if ($a !== null && is_dir($a)) $roots[$dn] = $a; }
    foreach ($roots as $rel => $abs) {
        if (is_file($abs)) { $e = strtolower(pathinfo($abs, PATHINFO_EXTENSION)); if (in_array($e, REEL_VIDEO)) $vids[$rel] = $abs; continue; }
        $it = new RecursiveIteratorIterator(new RecursiveCallbackFilterIterator(new RecursiveDirectoryIterator($abs, FilesystemIterator::SKIP_DOTS),
            function ($f) { $n = $f->getFilename(); return $n[0] !== '.' && $n !== '$RECYCLE.BIN' && $n !== 'System Volume Information'; }),
            RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
        foreach ($it as $f) {
            if (!$f->isFile()) continue;
            $e = strtolower($f->getExtension());
            $r = $rel . substr($f->getPathname(), strlen($abs));
            if (in_array($e, REEL_VIDEO) && $f->getSize() > 200000 && !preg_match('#^[^/]+/Reels/[^/]+$#', $r)) $vids[$r] = $f->getPathname(); // not the finished reels
            elseif (in_array($e, REEL_AUDIO) && $f->getSize() > 300000) $music[$r] = ['size' => $f->getSize(), 'name' => $f->getBasename('.' . $f->getExtension())];
        }
    }
    return [$vids, $music];
}

function reel_study_start($u, array $only = []) {
    if (reel_running($u, 'study.json')) fail('Already studying your videos');
    @unlink(reel_dir($u) . '/stop');
    reel_save($u, 'study.json', ['started' => time(), 'phase' => 'Starting…', 'finished' => 0, 'only' => $only]);
    $pid = reel_spawn($u, array_merge(['study', $u['name']], $only), 'study.log');
    $j = reel_job($u); $j['pid'] = $pid; reel_save($u, 'study.json', $j);
}

// ---------------------------------------------------------------- plan ----
const REEL_SYN = [
    'drone' => ['drone', 'aerial', 'dji', 'mavic', 'fpv', 'sky', 'above', 'bird'],
    'car' => ['car', 'cars', 'be6', 'mahindra', 'drive', 'driving', 'road', 'ride', 'dashcam', 'highway'],
    'sunset' => ['sunset', 'golden', 'dusk', 'sunrise', 'evening'],
    'night' => ['night', 'dark', 'lights', 'city'],
    'fast' => ['fast', 'action', 'speed', 'energetic', 'hype', 'beat', 'quick', 'racing'],
    'calm' => ['calm', 'slow', 'cinematic', 'relax', 'peaceful', 'smooth', 'chill'],
    'phone' => ['phone', 'mobile'],
    'action' => ['gopro', 'osmo', 'action', 'cycle', 'bike', 'cycling'],
];
const REEL_STOP = ['a', 'an', 'the', 'and', 'or', 'of', 'my', 'me', 'make', 'create', 'reel', 'reels', 'real', 'reals', 'video', 'videos', 'clip', 'clips',
    'shots', 'shot', 'with', 'from', 'for', 'in', 'on', 'to', 'some', 'best', 'please', 'about', 'seconds', 'second', 'sec', 'secs', 'minute', 'minutes',
    'min', 'mins', 'long', 'music', 'song', 'title', 'last', 'this', 'year', 'month', 'week', 'today', 'yesterday', 'all', 'only', 'nice', 'good',
    'style', 'mood', 'feel', 'like', 'and', 'into', 'out', 'up', 'it', 'is', 'are', 'be', 'using', 'use', 'just', 'mix', 'mixed', 'original', 'sound', 'audio'];

/** turn "30s energetic drone and car shots from August, sunset, title 'Weekend'" into a clip list */
function reel_plan($u, $desc, array $opt = []) {
    $idx = reel_load($u, 'index.json');
    $mine = reel_load($u, 'tags.json');
    if (!$idx) fail('Nothing studied yet: tap "Study my videos" first');
    $d = mb_strtolower($desc);
    // length
    $len = 30;
    if (preg_match('/(\d+(?:\.\d+)?)\s*(?:m\b|min|minute)/', $d, $m)) $len = (float)$m[1] * 60;
    elseif (preg_match('/(\d+)\s*(?:s\b|sec|second)/', $d, $m)) $len = (int)$m[1];
    if (!empty($opt['len'])) $len = (float)$opt['len'];
    $len = max(5, min(180, $len));
    // mood → clip length
    $mood = 'normal';
    foreach (REEL_SYN['fast'] as $w) if (preg_match('/\b' . $w . '/', $d)) $mood = 'fast';
    foreach (REEL_SYN['calm'] as $w) if (preg_match('/\b' . $w . '/', $d)) $mood = 'calm';
    if (!empty($opt['mood'])) $mood = $opt['mood'];
    $clipLen = $mood === 'fast' ? 1.8 : ($mood === 'calm' ? 4.2 : 2.8);
    // shape
    $fmt = '9:16';
    if (preg_match('/16:9|landscape|youtube|wide/', $d)) $fmt = '16:9'; elseif (preg_match('/square|1:1/', $d)) $fmt = '1:1';
    if (!empty($opt['format'])) $fmt = $opt['format'];
    // title "…"
    $title = '';
    if (preg_match('/["“”\']([^"“”\']{2,40})["“”\']/u', $desc, $m)) $title = trim($m[1]);
    // music
    $audio = preg_match('/no music|original sound|only sound|natural sound/', $d) ? 'original' : (preg_match('/\bmix|both/', $d) ? 'mix' : (preg_match('/music|song|beat/', $d) ? 'music' : 'auto'));
    // dates
    $from = 0; $to = PHP_INT_MAX;
    $months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
    $yr = preg_match('/\b(20\d\d)\b/', $d, $m) ? (int)$m[1] : 0;
    foreach ($months as $i => $mn) if (preg_match('/\b' . $mn . '|\b' . substr($mn, 0, 3) . '\b/', $d)) {
        $y = $yr ?: (int)date('Y'); if (!$yr && $i + 1 > (int)date('n')) $y--;
        $from = mktime(0, 0, 0, $i + 1, 1, $y); $to = mktime(0, 0, 0, $i + 2, 1, $y); break;
    }
    if (!$from && $yr) { $from = mktime(0, 0, 0, 1, 1, $yr); $to = mktime(0, 0, 0, 1, 1, $yr + 1); }
    if (strpos($d, 'last week') !== false) { $from = time() - 7 * 86400; $to = time(); }
    if (strpos($d, 'last month') !== false) { $from = strtotime('first day of last month 00:00'); $to = strtotime('first day of this month 00:00'); }
    if (strpos($d, 'this month') !== false) { $from = strtotime('first day of this month 00:00'); $to = time() + 86400; }
    if (strpos($d, 'this year') !== false) { $from = mktime(0, 0, 0, 1, 1, (int)date('Y')); $to = time() + 86400; }
    if (strpos($d, 'today') !== false) { $from = strtotime('today'); $to = time() + 86400; }
    if (strpos($d, 'yesterday') !== false) { $from = strtotime('yesterday'); $to = strtotime('today'); }
    // what to look for: words → tags (with synonyms)
    $want = [];
    $short = array_map(function ($x) { return substr($x, 0, 3); }, $months);
    $plain = preg_replace('/["“”\'][^"“”\']{2,40}["“”\']/u', ' ', $d);           // the title is not a search word
    foreach (reel_words($plain) as $w) {
        if (in_array($w, REEL_STOP, true) || in_array($w, $months, true) || (in_array($w, $short, true)) || preg_match('/^\d+(s|m|sec|min|k)$/', $w)
            || in_array($w, ['16', '9', '1', 'landscape', 'portrait', 'square', 'youtube', 'instagram', 'insta', 'wide', 'vertical'], true)) continue;
        $hit = false;
        foreach (REEL_SYN as $tag => $syn) if (in_array($w, $syn, true)) { if (!in_array($tag, ['fast', 'calm'], true)) $want[$tag] = 1; $hit = true; }
        if (!$hit) $want[$w] = 1;
    }
    $want = array_keys($want);
    // score every moment
    $cand = []; $matchedTags = [];
    foreach ($idx as $rel => $v) {
        $when = $v['created'] ?: ($v['mtime'] ?? 0);
        if ($when < $from || $when >= $to) continue;
        $tags = array_merge($v['tags'] ?? [], $mine[$rel] ?? []);
        foreach ($mine as $k => $tt) if (substr($k, -1) === '/' && strpos($rel, $k) === 0) $tags = array_merge($tags, $tt); // folder tags
        $words = array_merge($tags, reel_words(basename($rel)));
        $hit = 0;
        foreach ($want as $w) foreach ($words as $t) if ($t === $w || (mb_strlen($w) >= 4 && strpos($t, $w) === 0)) { $hit++; $matchedTags[$w] = ($matchedTags[$w] ?? 0) + 1; break; }
        if ($want && !$hit) continue;
        foreach ($v['segs'] ?? [] as $i => $s) {
            $sl = $s['e'] - $s['s'];
            if ($sl < 1.0) continue;
            $score = $s['q'] + $hit * 0.6 + (!empty($s['th']) ? 0.15 : 0);
            if ($mood === 'fast') $score += min($s['mo'], 0.3); elseif ($mood === 'calm') $score += 0.2 - min($s['mo'], 0.2);
            if ($fmt === '9:16' && ($v['h'] ?? 0) > ($v['w'] ?? 0)) $score += 0.1;
            // a long shot gives several moments (middle first), each a little less important
            $k = max(1, (int)floor(($sl - 0.2) / ($clipLen + 0.3)));
            $mid = $s['s'] + $sl / 2;
            $order = [];
            for ($j = 0; $j < $k; $j++) $order[] = $s['s'] + 0.1 + $j * ($sl - 0.2) / $k;
            usort($order, function ($a, $b) use ($mid, $clipLen) { return abs($a + $clipLen / 2 - $mid) <=> abs($b + $clipLen / 2 - $mid); });
            foreach ($order as $j => $st) {
                $cand[] = ['rel' => $rel, 'i' => $i, 'score' => $score - $j * 0.12, 'when' => $when, 'start' => $st,
                           'room' => min($sl - 0.2, ($sl - 0.2) / $k), 'seg' => $s, 'dur' => $v['dur']];
            }
        }
    }
    if (!$cand) fail($want ? 'No studied videos match "' . implode(', ', $want) . '"' . ($from ? ' in that time' : '') . '. Try other words, or add tags to your videos.' : 'No videos found for that time');
    usort($cand, function ($a, $b) { return $b['score'] <=> $a['score']; });
    // pick: best first, at most 3 moments per video (spread), until the length is filled
    $per = []; $pick = []; $total = 0; $used = [];
    $videos = count(array_unique(array_column($cand, 'rel')));
    $maxPer = max(2, (int)ceil($len / $clipLen / max(1, $videos)));
    // spread over many videos first; if that is not enough material, allow more from each
    for ($round = 0; $round < 4 && $total < $len - 0.5; $round++, $maxPer *= 2) {
        foreach ($cand as $ci => $c) {
            if ($total >= $len - 0.5) break;
            if (isset($used[$ci]) || ($per[$c['rel']] ?? 0) >= $maxPer) continue;
            $l = min($clipLen, $c['room']);
            if ($l < 0.9) continue;
            $l = min($l, $len - $total);
            if ($l < 0.8) continue;
            $start = $c['start'] + max(0, ($c['room'] - $l) / 2);
            $s = $c['seg'];
            $pick[] = ['rel' => $c['rel'], 'start' => round($start, 2), 'len' => round($l, 2), 'th' => $s['th'] ?? '', 'when' => $c['when'], 'dur' => $c['dur']];
            $used[$ci] = 1; $per[$c['rel']] = ($per[$c['rel']] ?? 0) + 1; $total += $l;
        }
    }
    // story order: by the time they were filmed (energetic: mixed for variety)
    usort($pick, function ($a, $b) { return [$a['when'], $a['start']] <=> [$b['when'], $b['start']]; });
    if ($mood === 'fast' && count($pick) > 3) { $a = []; $n = count($pick); for ($i = 0; $i < $n; $i++) $a[] = $pick[$i % 2 ? $n - 1 - intdiv($i, 2) : intdiv($i, 2)]; $pick = $a; }
    $music = reel_load($u, 'music.json');
    $mus = '';
    if ($audio === 'music' || $audio === 'mix' || $audio === 'auto') {
        $ks = array_keys($music);
        foreach ($ks as $k) foreach ($want as $w) if (stripos($k, $w) !== false) { $mus = $k; break 2; }
        if ($mus === '' && $ks && $audio !== 'auto') $mus = $ks[crc32($desc) % count($ks)];
    }
    return ['id' => '', 'title' => $title ?: ucfirst(trim(mb_substr($desc, 0, 40))), 'desc' => $desc, 'format' => $fmt, 'mood' => $mood,
        'fit' => 'blur', 'fade' => $mood !== 'fast', 'clips' => $pick, 'music' => $mus,
        'origVol' => $mus === '' ? 1.0 : ($audio === 'music' ? 0.15 : 0.5), 'musicVol' => $mus !== '' ? 0.9 : 0.0,
        'titleText' => $title, 'matched' => $matchedTags, 'looked' => $want, 'length' => round($total, 1)];
}

/** add preview URLs for the app */
function reel_with_urls($u, array $p) {
    foreach ($p['clips'] as &$c) {
        $c['thumb'] = !empty($c['th']) ? signed_url($u, 'reelthumb/' . $c['th'], 'reel_thumb', 24) : signed_url($u, $c['rel'], 'thumb');
        $c['name'] = basename($c['rel']);
    }
    unset($c);
    if (!empty($p['out'])) { $p['url'] = signed_url($u, $p['out'], 'download'); $p['poster'] = signed_url($u, $p['out'], 'thumb'); }
    return $p;
}

// ---------------------------------------------------------------- render ----
function reel_size($fmt) { return $fmt === '16:9' ? [1920, 1080] : ($fmt === '1:1' ? [1080, 1080] : [1080, 1920]); }
function reel_font() {
    foreach (['/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf', '/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf', '/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf'] as $f) if (is_file($f)) return $f;
    $f = trim((string)@shell_exec('fc-match -f "%{file}" "sans:bold" 2>/dev/null'));
    return is_file($f) ? $f : '';
}
function reel_esc_text($s) { return str_replace(["\\", ':', "'", '%', ','], ["\\\\", '\\:', "\u{2019}", '\\%', '\\,'], $s); }

function reel_render_start($u, $id) {
    foreach (glob(reel_dir($u) . '/projects/*.json') ?: [] as $f) { $p = json_decode((string)@file_get_contents($f), true); if (!empty($p['rendering']) && !empty($p['pid']) && pid_alive($p['pid'])) fail('Another reel is being made — wait for it to finish'); }
    $p = reel_project($u, $id);
    if (!$p['clips']) fail('Add at least one clip');
    $p['rendering'] = 1; $p['progress'] = 0; $p['phase'] = 'Starting…'; $p['error'] = '';
    reel_put_project($u, $p);
    $pid = reel_spawn($u, ['render', $u['name'], $id], 'render.log');
    $p = reel_project($u, $id); $p['pid'] = $pid; reel_put_project($u, $p);
}
function reel_project($u, $id) {
    $id = preg_replace('/[^A-Za-z0-9_-]/', '', $id);
    $p = reel_load($u, "projects/$id.json");
    if (!$p) fail('Reel not found', 404);
    return $p;
}
function reel_put_project($u, $p) { reel_save($u, 'projects/' . $p['id'] . '.json', $p); }

/** where finished reels go: <first writable drive>/Reels */
function reel_out_dir($u) {
    foreach (user_drives($u) as $dn => $d) {
        if (!empty($d['usb']) || drive_unmounted($d)) continue;
        $a = resolve($u, "$dn/Reels");
        if ($a !== null && (is_dir($a) || @mkdir($a, 0775, true))) return ["$dn/Reels", $a];
    }
    fail('No drive to save the reel on');
}
