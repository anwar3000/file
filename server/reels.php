<?php
// Reel Studio background jobs (started by api.php, low priority):
//   php reels.php study  <user> [rel ...]   study videos (all drives, or only these files / folders); only new or changed ones
//   php reels.php render <user> <projectId>  make the reel MP4 into <drive>/Reels/
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
require __DIR__ . '/reelslib.php';
@set_time_limit(0);
$mode = $argv[1] ?? ''; $user = $argv[2] ?? '';
$u = user_record($user);
if (!$u) { fwrite(STDERR, "no user\n"); exit(1); }
$dir = reel_dir($u);

if ($mode === 'study') {
    $only = array_slice($argv, 3);
    $job = reel_job($u) + ['started' => time()];
    $job = array_merge($job, ['phase' => 'Looking for videos…', 'total' => 0, 'done' => 0, 'new' => 0, 'finished' => 0, 'current' => '']);
    $save = function () use (&$job, $u) { $k = reel_job($u); if (isset($k['pid'])) $job['pid'] = $k['pid']; reel_save($u, 'study.json', $job); };
    $act = function ($force = 0) use (&$job, $u) {
        act_put('reelstudy-' . $u['name'], ['user' => $u['name'], 'kind' => 'reels', 'pid' => getmypid(), 'label' => 'Studying videos for reels · ' . $job['phase'],
            'total' => $job['total'], 'done' => $job['done'], 'force' => $force]);
    };
    $save(); $act(1);
    if (ffmpeg_bin() === '') { $job['phase'] = 'ffmpeg is not installed on the server'; $job['finished'] = time(); $save(); act_end('reelstudy-' . $u['name']); exit; }
    list($vids, $music) = reel_scan($u, $only);
    if (!$only) reel_save($u, 'music.json', $music);
    $idx = reel_load($u, 'index.json');
    $ai = ai_ready(); $aiErr = '';
    if (!$only) foreach (array_keys($idx) as $r) if (!isset($vids[$r])) unset($idx[$r]); // gone
    // newest first, so recent trips are ready soonest
    $todo = [];
    foreach ($vids as $r => $a) {
        $st = @stat($a); if (!$st) continue;
        if (isset($idx[$r]) && ($idx[$r]['size'] ?? 0) == $st['size'] && ($idx[$r]['mtime'] ?? 0) == $st['mtime']) {
            if ($ai && empty($idx[$r]['ai']['summary']) && empty($idx[$r]['ai']['error'])) $todo[$r] = $st['mtime'];   // studied before AI was on: only the AI look
            continue;
        }
        $todo[$r] = $st['mtime'];
    }
    arsort($todo);
    $job['total'] = count($todo); $job['videos'] = count($vids); $job['phase'] = count($todo) ? 'Studying' : 'Up to date'; $save(); $act(1);
    $n = 0;
    foreach ($todo as $r => $mt) {
        if (is_file("$dir/stop")) { @unlink("$dir/stop"); $job['phase'] = 'Stopped — what was studied is kept'; break; }
        $job['current'] = basename($r); $save(); $act();
        $st = @stat($vids[$r]);
        $fresh = !(isset($idx[$r]) && ($idx[$r]['size'] ?? 0) == ($st['size'] ?? -1) && ($idx[$r]['mtime'] ?? 0) == ($st['mtime'] ?? -1));
        $v = $fresh ? reel_study_one($u, $vids[$r], $r) : $idx[$r];
        // AI vision: what is in it, and which moments look best
        if ($v && $ai && $aiErr === '') {
            $job['phase'] = 'Studying · AI looking'; 
            $look = reel_ai_look($vids[$r], $v);
            if ($look && !empty($look['error'])) { if (preg_match('/key|auth|credit|billing|permission|401|403/i', $look['error'])) $aiErr = $look['error']; $v['ai'] = ['error' => $look['error']]; }
            elseif ($look) { reel_ai_apply($v, $look); $job['ai'] = ($job['ai'] ?? 0) + 1; }
            $job['phase'] = 'Studying';
        }
        if ($v) { $idx[$r] = $v; if ($fresh) $job['new']++; }
        $job['done']++;
        if (++$n % 5 === 0) reel_save($u, 'index.json', $idx);
    }
    reel_save($u, 'index.json', $idx);
    if ($job['phase'] === 'Studying' || $job['phase'] === 'Up to date') $job['phase'] = 'Ready · ' . count($idx) . ' videos studied';
    if ($aiErr !== '') $job['phase'] .= ' · AI stopped: ' . $aiErr;
    $job['finished'] = time(); $job['current'] = ''; $save();
    act_end('reelstudy-' . $u['name']);
    hist_add(['user' => $u['name'], 'kind' => 'reels', 'label' => 'Studied ' . $job['new'] . ' videos for reels', 'files' => $job['new'], 'ok' => 1]);
    exit;
}

if ($mode === 'render') {
    $id = $argv[3] ?? '';
    $p = reel_project($u, $id);
    $tmp = "$dir/render-$id"; @mkdir($tmp, 0770, true);
    $actId = 'reel-' . $id;
    $set = function (array $ch) use (&$p, $u, $actId) {
        $keep = reel_load($u, 'projects/' . $p['id'] . '.json');
        if (isset($keep['pid'])) $p['pid'] = $keep['pid'];
        $p = array_merge($p, $ch); reel_put_project($u, $p);
        act_put($actId, ['user' => $u['name'], 'kind' => 'reels', 'pid' => getmypid(), 'label' => 'Making reel “' . $p['title'] . '” · ' . ($p['phase'] ?? ''),
            'total' => 100, 'done' => (int)(($p['progress'] ?? 0) * 100), 'force' => 1]);
    };
    $clean = function () use ($tmp) { foreach (glob("$tmp/*") ?: [] as $f) @unlink($f); @rmdir($tmp); };
    $failNow = function ($msg) use ($set, $clean, $actId, $u, $p) {
        $set(['rendering' => 0, 'phase' => 'Failed', 'error' => $msg]); $clean(); act_end($actId);
        hist_add(['user' => $u['name'], 'kind' => 'reels', 'label' => 'Reel “' . $p['title'] . '”', 'ok' => 0, 'error' => $msg]);
        exit;
    };
    $ff = ffmpeg_bin();
    if ($ff === '') $failNow('ffmpeg is not installed on the server');
    list($W, $H) = reel_size($p['format'] ?? '9:16');
    $thr = reel_threads();
    $font = reel_font();
    $list = ''; $n = count($p['clips']); $total = 0;
    foreach ($p['clips'] as $i => $c) {
        if (is_file("$dir/stop-$id")) { @unlink("$dir/stop-$id"); $failNow('Stopped'); }
        $set(['phase' => 'Clip ' . ($i + 1) . ' of ' . $n, 'progress' => round($i / ($n + 1), 3)]);
        $abs = resolve($u, clean_rel($c['rel']));
        if ($abs === null || !is_file($abs)) $failNow('Video missing: ' . $c['rel']);
        $pr = reel_probe($abs);
        if (!$pr) $failNow('Cannot read ' . basename($c['rel']));
        $len = max(0.5, (float)$c['len']); $ss = max(0, (float)$c['start']);
        $speed = max(0.25, min(4, (float)($c['speed'] ?? 1)));
        $inLen = $len * $speed;
        $srcAr = $pr['h'] > 0 ? $pr['w'] / $pr['h'] : 1; $dstAr = $W / $H;
        $fill = ($p['fit'] ?? 'blur') === 'crop' || abs($srcAr - $dstAr) / $dstAr < 0.12;
        $pts = $speed != 1 ? 'setpts=PTS/' . $speed . ',' : '';
        $v = $fill
            ? "[0:v]{$pts}scale=$W:$H:force_original_aspect_ratio=increase,crop=$W:$H,fps=30,setsar=1"
            : "[0:v]{$pts}split[a][b];[a]scale=" . intdiv($W, 4) . ':' . intdiv($H, 4) . ':force_original_aspect_ratio=increase,crop=' . intdiv($W, 4) . ':' . intdiv($H, 4)
              . ",boxblur=12:2,eq=brightness=-0.06,scale={$W}:{$H}[bg];[b]scale={$W}:{$H}:force_original_aspect_ratio=decrease[fg];[bg][fg]overlay=(W-w)/2:(H-h)/2,fps=30,setsar=1";
        if (!empty($p['fade'])) $v .= ',fade=t=in:st=0:d=0.2,fade=t=out:st=' . sprintf('%.2f', max(0, $len - 0.2)) . ':d=0.2';
        if ($i === 0 && trim($p['titleText'] ?? '') !== '' && $font !== '') {
            $fs = (int)($W / 13);
            $v .= ",drawtext=fontfile='" . $font . "':text='" . reel_esc_text(trim($p['titleText'])) . "':fontcolor=white:fontsize=$fs"
                . ':borderw=3:bordercolor=black@0.55:x=(w-text_w)/2:y=h*0.16:alpha=\'if(lt(t,0.3),t/0.3,if(lt(t,' . sprintf('%.2f', min(3, $len) - 0.4) . '),1,max(0,(' . sprintf('%.2f', min(3, $len)) . '-t)/0.4)))\'';
        }
        $v .= ',format=yuv420p[v]';
        $atempo = $speed != 1 ? ',atempo=' . max(0.5, min(2, $speed)) : '';
        if ($pr['audio']) { $in2 = ''; $a = "[0:a]aresample=48000,aformat=channel_layouts=stereo$atempo,afade=t=in:d=0.12,afade=t=out:st=" . sprintf('%.2f', max(0, $len - 0.15)) . ':d=0.15[a]'; }
        else { $in2 = ' -f lavfi -t ' . sprintf('%.2f', $len) . ' -i anullsrc=r=48000:cl=stereo'; $a = '[1:a]anull[a]'; }
        $seg = sprintf('%s/c%03d.mp4', $tmp, $i);
        $cmd = escapeshellarg($ff) . ' -nostdin -hide_banner -loglevel error -y -threads ' . $thr . ' -ss ' . sprintf('%.2f', $ss) . ' -t ' . sprintf('%.2f', $inLen + 0.1)
             . ' -i ' . escapeshellarg($abs) . $in2 . ' -filter_complex ' . escapeshellarg("$v;$a") . ' -map [v] -map [a] -t ' . sprintf('%.2f', $len)
             . ' -c:v libx264 -preset veryfast -crf 20 -r 30 -c:a aac -b:a 160k -ar 48000 ' . escapeshellarg($seg) . ' 2>&1';
        $o = []; exec($cmd, $o, $rc);
        if ($rc !== 0 || !is_file($seg)) $failNow('Could not cut ' . basename($c['rel']) . ': ' . mb_substr(implode(' ', array_slice($o, -2)), 0, 200));
        $list .= "file '" . str_replace("'", "'\\''", $seg) . "'\n";
        $total += $len;
    }
    file_put_contents("$tmp/list.txt", $list);
    $set(['phase' => 'Adding sound', 'progress' => round($n / ($n + 1), 3)]);
    list($outRel, $outDir) = reel_out_dir($u);
    $nm = trim(mb_substr(preg_replace('/[\/\\\\:*?"<>|\x00-\x1f]+/u', ' ', (string)$p['title']), 0, 60));
    $name = date('Y-m-d') . ' ' . ($nm !== '' ? $nm : 'Reel') . '.mp4';
    $out = unique_path("$outDir/$name");
    $mus = trim($p['music'] ?? '');
    $musAbs = $mus !== '' ? resolve($u, clean_rel($mus)) : null;
    $ov = (float)($p['origVol'] ?? 1); $mv = (float)($p['musicVol'] ?? 0.9);
    $part = "$tmp/final.mp4";
    if ($musAbs !== null && is_file($musAbs) && $mv > 0) {
        $af = '[0:a]volume=' . $ov . '[a0];[1:a]volume=' . $mv . ',afade=t=in:d=0.8,afade=t=out:st=' . sprintf('%.2f', max(0, $total - 2)) . ':d=2[a1];'
            . '[a0][a1]amix=inputs=2:duration=first:normalize=0,alimiter=limit=0.95[a]';
        $cmd = escapeshellarg($ff) . ' -nostdin -hide_banner -loglevel error -y -f concat -safe 0 -i ' . escapeshellarg("$tmp/list.txt")
             . ' -stream_loop -1 -ss ' . sprintf('%.2f', (float)($p['musicStart'] ?? 0)) . ' -i ' . escapeshellarg($musAbs)
             . ' -filter_complex ' . escapeshellarg($af) . ' -map 0:v -map [a] -c:v copy -c:a aac -b:a 192k -t ' . sprintf('%.2f', $total) . ' -movflags +faststart ' . escapeshellarg($part) . ' 2>&1';
    } else {
        $cmd = escapeshellarg($ff) . ' -nostdin -hide_banner -loglevel error -y -f concat -safe 0 -i ' . escapeshellarg("$tmp/list.txt")
             . ($ov != 1 ? ' -af volume=' . $ov . ' -c:a aac -b:a 192k' : ' -c:a copy') . ' -c:v copy -movflags +faststart ' . escapeshellarg($part) . ' 2>&1';
    }
    $o = []; exec($cmd, $o, $rc);
    if ($rc !== 0 || !is_file($part)) $failNow('Could not join the clips: ' . mb_substr(implode(' ', array_slice($o, -2)), 0, 200));
    if (!@rename($part, $out) && !(@copy($part, $out) && @unlink($part))) $failNow('Could not save the reel');
    @touch($out);
    $clean();
    $rel = $outRel . '/' . basename($out);
    thumb_queue([$out]);
    $set(['rendering' => 0, 'progress' => 1, 'phase' => 'Ready', 'out' => $rel, 'outSize' => fsize($out), 'outLen' => round($total, 1), 'made' => time(), 'seen' => 0]);
    act_end($actId);
    hist_add(['user' => $u['name'], 'kind' => 'reels', 'label' => 'Reel ready: ' . basename($out), 'files' => 1, 'bytes' => fsize($out), 'ok' => 1]);
    exit;
}
fwrite(STDERR, "usage: reels.php study|render <user> …\n");
