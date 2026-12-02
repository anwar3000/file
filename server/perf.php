<?php
// Records one performance sample (run every minute by /etc/cron.d/picloud). Keeps 7 days.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
$a = cpu_sample(); $c0 = perf_counters(); sleep(2); $b = cpu_sample();
$cpu = ($a && $b && $b[1] > $a[1]) ? round(100 * (1 - ($b[0] - $a[0]) / ($b[1] - $a[1])), 1) : null;
$q = quick_load();
// network / disk rates averaged since the previous sample (or over the 2 s above for the first one)
$lastF = SYS_DIR . '/perf_last.json';
$last = is_file($lastF) ? json_decode(file_get_contents($lastF), true) : null;
$now = perf_counters();
$base = ($last && $now['t'] - $last['t'] < 600 && $now['rx'] >= $last['rx']) ? $last : $c0;
$dt = max(0.5, $now['t'] - $base['t']);
$p = ['t' => time(), 'cpu' => $cpu, 'mem' => $q['mem'], 'temp' => $q['temp'], 'load' => $q['load'],
      'rx' => round(($now['rx'] - $base['rx']) / $dt), 'tx' => round(($now['tx'] - $base['tx']) / $dt),
      'rd' => round(($now['rd'] - $base['rd']) / $dt), 'wr' => round(($now['wr'] - $base['wr']) / $dt)];
file_put_contents($lastF, json_encode($now));
$f = perf_file();
file_put_contents($f, json_encode($p) . "\n", FILE_APPEND | LOCK_EX);
if (fsize($f) > 1600000) { $l = file($f); file_put_contents($f, implode('', array_slice($l, -10080))); } // 7 days
