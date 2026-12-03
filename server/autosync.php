<?php
// One automatic sync run (started by autoimport.php when a disk set to "sync automatically" is plugged in)
//   php autosync.php <user> <usb drive name> <dest drive> <pair id>
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require __DIR__ . '/lib.php';
@set_time_limit(0);
list(, $user, $usb, $dest, $pair) = $argv + [null, '', '', '', 'photos'];
$u = user_record($user);
if (!$u) exit;
sync_start($u, $usb, $dest, true, true, $pair);   // runs here; fail() just ends this run
