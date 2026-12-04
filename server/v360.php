<?php
// Insta360 .insv / .insp → a normal 360° panorama (equirectangular) the 360 player can show. Started by api.php, low priority.
//   php v360.php <user> <rel path>
// .insv / .insp hold the two round fisheye pictures of the two lenses (side by side, as two video tracks, or — older
// cameras — a second file "_10_" next to "_00_"). ffmpeg's v360 filter bends them into one panorama. The seam is not
// calibrated like Insta360 Studio, so it can show a little; everything else is the real 360° picture.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $rel) = $argv + [null, '', ''];
$u = user_record($user);
$abs = $u ? resolve($u, clean_rel($rel)) : null;
if (!$abs || !is_file($abs)) exit(1);
$id = v360_id($abs);
$st = function (array $x) use ($id) { $o = v360_state($id); v360_put($id, array_merge($o, $x)); };
$ff = ffmpeg_bin();
if ($ff === '') { $st(['state' => 'failed', 'error' => 'ffmpeg is not installed on the server']); exit; }
$st(['state' => 'working', 'progress' => 0, 'pid' => getmypid(), 'started' => time()]);
$isPhoto = preg_match('/\.insp$/i', $abs);
// what is inside
$j = json_decode((string)shell_exec('ffprobe -v error -print_format json -show_streams -show_format ' . escapeshellarg($abs) . ' 2>/dev/null'), true) ?: [];
$vs = []; $audio = false;
foreach ($j['streams'] ?? [] as $s) {
    if (($s['codec_type'] ?? '') === 'video' && empty($s['disposition']['attached_pic'])) $vs[] = $s;
    if (($s['codec_type'] ?? '') === 'audio') $audio = true;
}
if (!$vs) { $st(['state' => 'failed', 'error' => 'No picture found in this file']); exit; }
$dur = (float)($j['format']['duration'] ?? 0);
$inputs = ' -i ' . escapeshellarg($abs);
$w = (int)$vs[0]['width']; $h = (int)$vs[0]['height'];
// the two lenses → one side-by-side dual-fisheye picture
if (count($vs) >= 2) {
    $pre = "[0:v:0][0:v:1]hstack=inputs=2";                       // X3 / X4: one track per lens
} elseif (abs($w - 2 * $h) < $h / 10) {
    $pre = "[0:v:0]null";                                         // X2 / RS / X: both lenses side by side
} else {
    // ONE X / ONE R: the other lens is a second file  …_00_… ↔ …_10_…
    $other = preg_replace('/_00_(\d+)\.insv$/i', '_10_$1.insv', $abs);
    if ($other !== $abs && is_file($other)) { $inputs .= ' -i ' . escapeshellarg($other); $pre = "[0:v:0][1:v:0]hstack=inputs=2"; }
    else $pre = "[0:v:0]null";
}
$outW = $isPhoto ? 6144 : 3840; $outH = intdiv($outW, 2);
// Insta360 lenses see a bit more than half the world (~200°)
$vf = "$pre,v360=input=dfisheye:output=equirect:ih_fov=200:iv_fov=200:w=$outW:h=$outH,format=yuv420p[v]";
$out = v360_dir() . "/$id." . ($isPhoto ? 'jpg' : 'mp4');
$tmp = "$out.part." . ($isPhoto ? 'jpg' : 'mp4');
$thr = max(1, min(4, intdiv((int)@shell_exec('nproc') ?: 2, 2)));
if ($isPhoto) {
    $cmd = escapeshellarg($ff) . " -nostdin -hide_banner -loglevel error -y$inputs -filter_complex " . escapeshellarg($vf) . ' -map [v] -frames:v 1 -q:v 2 ' . escapeshellarg($tmp) . ' 2>&1';
    $o = []; exec($cmd, $o, $rc);
} else {
    $cmd = escapeshellarg($ff) . " -nostdin -hide_banner -loglevel error -y -threads $thr$inputs -filter_complex " . escapeshellarg($vf)
         . ' -map [v]' . ($audio ? ' -map 0:a:0? -c:a aac -b:a 160k' : '') . ' -c:v libx264 -preset veryfast -crf 22 -movflags +faststart'
         . ' -metadata:s:v:0 spherical=1 -progress pipe:1 -nostats ' . escapeshellarg($tmp) . ' 2>/tmp/v360-' . $id . '.err';
    $p = popen($cmd, 'r');
    $last = 0;
    while ($p && ($l = fgets($p)) !== false) {
        if (preg_match('/^out_time_(?:ms|us)=(\d+)/', $l, $m) && $dur > 0 && time() - $last >= 2) {
            $last = time();
            $st(['progress' => round(min(0.99, ((int)$m[1] / 1e6) / $dur), 3)]);
            if (is_file(v360_dir() . "/$id.stop")) { pclose($p); $p = null; @unlink(v360_dir() . "/$id.stop"); @unlink($tmp); $st(['state' => 'none', 'error' => 'Stopped']); exit; }
        }
    }
    $rc = $p ? pclose($p) : 1;
    $o = @file('/tmp/v360-' . $id . '.err') ?: []; @unlink('/tmp/v360-' . $id . '.err');
}
if ($rc !== 0 || !is_file($tmp) || fsize($tmp) < 1000) { @unlink($tmp); $st(['state' => 'failed', 'error' => 'Could not convert: ' . mb_substr(trim(implode(' ', array_slice($o, -2))), 0, 200)]); exit; }
@rename($tmp, $out);
$st(['state' => 'ready', 'progress' => 1, 'file' => basename($out), 'made' => time()]);
v360_trim();
