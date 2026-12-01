<?php
// Pi Cloud admin tool — run on the server as www-data:
//
// USERS
//   php users.php add    <user> <password> [home-folder]   create / reset a user
//   php users.php pass   <user> <new-password>
//   php users.php access <user> <Drive1,Drive2 | all>      limit which drives a user sees
//   php users.php admin  <user> on|off                     admins manage drives & users in the app
//   php users.php del    <user>
//   php users.php list
//
// DRIVES (folders or disks shown in the apps)
//   php users.php drive-add    <Name> <folder>   e.g. drive-add "USB Disk" /mnt/usb/picloud
//   php users.php drive-backup <Name>            photo & video backup goes to this drive
//   php users.php drive-rename <Name> <NewName>
//   php users.php drive-del    <Name>            removes it from the apps (files are kept)
//   php users.php drives
//
// home-folder (optional) puts the user in their own sub-folder on every drive.
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
function fail($m) { fwrite(STDERR, $m . "\n"); exit(1); }
function json_out($d) { print_r($d); exit; }
require __DIR__ . '/config.php';
if (!is_dir(SYS_DIR)) mkdir(SYS_DIR, 0770, true);

function jload($f) { $p = SYS_DIR . '/' . $f; $d = is_file($p) ? json_decode(file_get_contents($p), true) : null; return is_array($d) ? $d : null; }
function jsave($f, $d) { $p = SYS_DIR . '/' . $f; file_put_contents($p, json_encode($d, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES)); @chmod($p, 0660); }
function valid_drive_name($n) {
    if (!preg_match('/^[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}$/', $n)) fail('Drive name: letters, numbers, space . _ - (max 40)');
}

$users = jload('users.json') ?: [];
$drives = jload('drives.json') ?: [['name' => 'Main', 'path' => STORAGE_ROOT, 'backup' => true]];
$a = $argv; $cmd = isset($a[1]) ? $a[1] : ''; $x = isset($a[2]) ? $a[2] : ''; $y = isset($a[3]) ? $a[3] : '';

function find_drive($drives, $name) { foreach ($drives as $i => $d) if (strcasecmp($d['name'], $name) === 0) return $i; return -1; }

switch ($cmd) {
// ----- users -----
case 'add':
case 'pass':
    if ($x === '' || $y === '') fail("Usage: php users.php $cmd <user> <password>");
    if (!preg_match('/^[A-Za-z0-9._-]{2,32}$/', $x)) fail('Username: 2-32 letters, numbers, . _ -');
    if (strlen($y) < 6) fail('Password must be at least 6 characters');
    if ($cmd === 'pass' && !isset($users[$x])) fail('No such user');
    $u = isset($users[$x]) ? $users[$x] : ['home' => '', 'admin' => count($users) === 0]; // first user is admin
    $u['hash'] = password_hash($y, PASSWORD_DEFAULT);
    $u['gen'] = bin2hex(random_bytes(6)); // signs out old logins
    if ($cmd === 'add' && isset($a[4])) $u['home'] = trim($a[4], '/');
    $users[$x] = $u;
    jsave('users.json', $users);
    echo ($cmd === 'add' ? "Saved user $x\n" : "Password changed for $x\n");
    break;
case 'access':
    if (!isset($users[$x]) || $y === '') fail('Usage: php users.php access <user> <Drive1,Drive2 | all>');
    if (strtolower($y) === 'all') { $users[$x]['drives'] = []; }
    else {
        $list = array_values(array_filter(array_map('trim', explode(',', $y))));
        foreach ($list as $n) if (find_drive($drives, $n) < 0) fail("No drive named '$n'");
        $users[$x]['drives'] = $list;
    }
    jsave('users.json', $users);
    echo "$x can use: " . ($users[$x]['drives'] ? implode(', ', $users[$x]['drives']) : 'all drives') . "\n";
    break;
case 'admin':
    if (!isset($users[$x]) || !in_array($y, ['on', 'off'], true)) fail('Usage: php users.php admin <user> on|off');
    $users[$x]['admin'] = $y === 'on';
    jsave('users.json', $users);
    echo "$x admin: $y\n";
    break;
case 'ensure-admin': // used by install.sh: older installs get their first user as admin
    foreach ($users as $u) if (!empty($u['admin'])) exit(0);
    if (!$users) exit(0);
    $first = array_keys($users)[0];
    $users[$first]['admin'] = true;
    jsave('users.json', $users);
    echo "$first is now admin\n";
    break;
case 'del':
    unset($users[$x]);
    jsave('users.json', $users);
    echo "Removed user $x (their files are kept)\n";
    break;
case 'list':
    foreach ($users as $n => $u) {
        echo str_pad($n, 16) . (!empty($u['admin']) ? '[admin] ' : '        ') . ' home=/' . $u['home'] . '  drives=' .
            (!empty($u['drives']) ? implode(',', $u['drives']) : 'all') . "\n";
    }
    break;

// ----- drives -----
case 'drive-add':
    if ($x === '' || $y === '') fail('Usage: php users.php drive-add <Name> <folder>');
    valid_drive_name($x);
    if (find_drive($drives, $x) >= 0) fail("A drive named '$x' already exists");
    $path = rtrim($y, '/');
    if ($path === '' || $path[0] !== '/') fail('Folder must be a full path, e.g. /mnt/usb/picloud');
    if (!is_dir($path) && !@mkdir($path, 0775, true)) fail("Cannot create $path — run: sudo mkdir -p '$path' && sudo chown www-data:www-data '$path'");
    if (!is_writable($path)) fail("Not writable by the web server — run: sudo chown -R www-data:www-data '$path'");
    $drives[] = ['name' => $x, 'path' => $path, 'backup' => false];
    jsave('drives.json', $drives);
    echo "Added drive '$x' -> $path (" . round(disk_free_space($path) / 1073741824, 1) . " GB free)\n";
    break;
case 'drive-backup':
    $i = find_drive($drives, $x); if ($i < 0) fail("No drive named '$x'");
    foreach ($drives as $k => $d) $drives[$k]['backup'] = ($k === $i);
    jsave('drives.json', $drives);
    echo "Photo & video backup now goes to '{$drives[$i]['name']}'\n";
    break;
case 'drive-rename':
    $i = find_drive($drives, $x); if ($i < 0) fail("No drive named '$x'");
    valid_drive_name($y);
    if (find_drive($drives, $y) >= 0) fail("A drive named '$y' already exists");
    $old = $drives[$i]['name'];
    $drives[$i]['name'] = $y;
    foreach ($users as $n => $u) if (!empty($u['drives'])) {
        $users[$n]['drives'] = array_map(function ($d) use ($old, $y) { return $d === $old ? $y : $d; }, $u['drives']);
    }
    jsave('drives.json', $drives); jsave('users.json', $users);
    echo "Renamed '$old' to '$y' (share links to it stop working)\n";
    break;
case 'drive-del':
    $i = find_drive($drives, $x); if ($i < 0) fail("No drive named '$x'");
    if (count($drives) === 1) fail('Cannot remove the last drive');
    $wasBackup = !empty($drives[$i]['backup']);
    array_splice($drives, $i, 1);
    if ($wasBackup) $drives[0]['backup'] = true;
    jsave('drives.json', $drives);
    echo "Removed drive '$x' from the apps. Files on disk were NOT deleted.\n";
    break;
case 'drives':
    foreach ($drives as $d) {
        $ok = is_dir($d['path']) && is_writable($d['path']);
        echo str_pad($d['name'], 16) . str_pad($d['path'], 32) .
            ($ok ? round(@disk_free_space($d['path']) / 1073741824, 1) . ' GB free' : 'NOT AVAILABLE') .
            (!empty($d['backup']) ? '  [photo backup]' : '') . "\n";
    }
    break;
default:
    fail("Commands: add, pass, access, admin, del, list, drive-add, drive-backup, drive-rename, drive-del, drives");
}
