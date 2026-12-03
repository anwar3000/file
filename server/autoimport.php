<?php
// Started by picloud-automount when a disk is plugged in: if this device (by its UUID) was set to
// "import automatically", copy its new photos/videos into the remembered folder. Otherwise does nothing.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
$dir = rtrim($argv[1] ?? '', '/');
if ($dir === '') exit;
sleep(3); // let the disk settle
$id = usb_ident($dir);
// set to "sync automatically"? (two-way sync with Pi Cloud; deletions still wait for the user)
$sd = sync_disks()[usb_key($id, $id['label'] !== '' ? $id['label'] : basename($dir))] ?? null;
if ($sd && !empty($sd['auto']) && ($su = user_record($sd['user']))) {
    foreach (user_drives($su) as $name => $d) {
        if (!empty($d['usb']) && rtrim($d['path'], '/') === $dir) {
            // photos first, then every folder pair (one after the other)
            foreach (array_merge(['photos'], array_column($sd['pairs'] ?? [], 'id')) as $pid) {
                if (!is_dir($dir)) break;                                  // unplugged meanwhile
                $cmd = 'php ' . escapeshellarg(__DIR__ . '/autosync.php') . ' ' . escapeshellarg($su['name']) . ' ' . escapeshellarg($name) . ' ' . escapeshellarg($sd['dest']) . ' ' . escapeshellarg($pid);
                passthru($cmd);
            }
            exit;
        }
    }
}
$dev = imp_devices()[usb_key($id, $id['label'] !== '' ? $id['label'] : basename($dir))] ?? null;
if (!$dev || empty($dev['auto'])) exit;
$u = user_record($dev['user']);
if (!$u) exit;
foreach (user_drives($u) as $name => $d) {
    if (!empty($d['usb']) && rtrim($d['path'], '/') === $dir) {
        imp_start($u, $name, $dev['target'], !empty($dev['all']), true, true, true);
        break;
    }
}
