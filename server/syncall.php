<?php
// Backup drive mirror: sync every chosen folder pair of a USB disk, one after another (started by api.php)
//   php syncall.php <user> <usb drive name> <dest drive>
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $usbName, $dest) = $argv + [null, '', '', ''];
$u = user_record($user);
$q = load_json('sync/queue.json');
$fin = function ($msg) use (&$q) { $q['finished'] = time(); $q['phase'] = $msg; save_json('sync/queue.json', $q); exit; };
if (!$u || !$q) $fin('Nothing to do');
// a folder that cannot be synced ends the run with a reason instead of leaving it "running"
register_shutdown_function(function () { $q = load_json('sync/queue.json'); if (empty($q['finished'])) { $q['finished'] = time(); $q['phase'] = $q['phase'] ?? 'Ended'; save_json('sync/queue.json', $q); } });
$q['pid'] = getmypid(); save_json('sync/queue.json', $q);
foreach ($q['items'] as $i => list($pair, $name)) {
    $q = load_json('sync/queue.json');
    $q['index'] = $i; $q['current'] = $name; $q['pid'] = getmypid(); save_json('sync/queue.json', $q);
    try {
        // runs here (foreground) so the next folder starts only when this one is done
        $res = (function () use ($u, $usbName, $dest, $pair) {
            ob_start();
            sync_start($u, $usbName, $dest, null, true, $pair);
            ob_end_clean();
        });
        $res();
    } catch (Throwable $e) { }
    $j = sync_job();
    if (($j['phase'] ?? '') === 'Stopped') $fin('Stopped');   // "Skipped by you" just goes on with the next folder
    $q = load_json('sync/queue.json');
    $q['done'][] = ['name' => $name, 'phase' => $j['phase'] ?? '', 'toCloud' => $j['toCloud'] ?? 0, 'toDrive' => $j['toDrive'] ?? 0,
                    'review' => ($j['goneDrive'] ?? 0) + ($j['goneCloud'] ?? 0), 'errors' => $j['errors'] ?? 0];
    save_json('sync/queue.json', $q);
}
$q = load_json('sync/queue.json');
$fin('Finished');
