<?php
// Pi Cloud user manager — run on the Pi as www-data:
//   sudo -u www-data php users.php add  <user> <password> [home-folder]
//   sudo -u www-data php users.php pass <user> <new-password>
//   sudo -u www-data php users.php del  <user>
//   sudo -u www-data php users.php list
// home-folder (optional) limits the user to a sub-folder of the storage, e.g. "anwar".
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
function fail($m) { fwrite(STDERR, $m . "\n"); exit(1); }
function json_out($d) { print_r($d); exit; }
require __DIR__ . '/config.php';
$file = SYS_DIR . '/users.json';
if (!is_dir(SYS_DIR)) mkdir(SYS_DIR, 0770, true);
$users = is_file($file) ? json_decode(file_get_contents($file), true) : [];
if (!is_array($users)) $users = [];
$cmd = isset($argv[1]) ? $argv[1] : '';
$name = isset($argv[2]) ? $argv[2] : '';
switch ($cmd) {
    case 'add':
    case 'pass':
        if ($name === '' || !isset($argv[3])) fail('Usage: php users.php ' . $cmd . ' <user> <password> [home]');
        if (!preg_match('/^[A-Za-z0-9._-]{2,32}$/', $name)) fail('Username: 2-32 letters, numbers, . _ -');
        if (strlen($argv[3]) < 6) fail('Password must be at least 6 characters');
        if ($cmd === 'pass' && !isset($users[$name])) fail('No such user');
        $u = isset($users[$name]) ? $users[$name] : ['home' => ''];
        $u['hash'] = password_hash($argv[3], PASSWORD_DEFAULT);
        $u['since'] = time();
        if ($cmd === 'add' && isset($argv[4])) $u['home'] = trim($argv[4], '/');
        $users[$name] = $u;
        echo ($cmd === 'add' ? 'Saved user ' : 'Password changed for ') . $name . "\n";
        break;
    case 'del':
        unset($users[$name]);
        echo "Removed user $name (their files are kept)\n";
        break;
    case 'list':
        foreach ($users as $n => $u) echo $n . '  home=/' . $u['home'] . "\n";
        exit;
    default:
        fail("Commands: add, pass, del, list");
}
file_put_contents($file, json_encode($users, JSON_PRETTY_PRINT));
@chmod($file, 0660);
