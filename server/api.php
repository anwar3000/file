<?php
// Pi Cloud API — PHP 7.3 compatible
require __DIR__ . '/lib.php';

$action = isset($_GET['action']) ? $_GET['action'] : '';

header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Headers: Authorization, Content-Type');
header('Access-Control-Allow-Methods: GET, POST, OPTIONS');
if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') exit;

try {
    switch ($action) {

    case 'info':
        json_out(['app' => APP_NAME, 'version' => APP_VERSION, 'chunk' => CHUNK_SIZE]);

    case 'login':
        $ip = client_ip();
        if (login_fails($ip) >= MAX_LOGIN_FAILS) fail('Too many failed logins. Try again in 15 minutes.', 429);
        $u = trim(param('user'));
        $p = param('pass');
        $users = load_users();
        if ($u === '' || !isset($users[$u]) || !password_verify($p, $users[$u]['hash'])) {
            add_login_fail($ip);
            fail('Wrong username or password', 401);
        }
        $exp = time() + TOKEN_DAYS * 86400;
        json_out(['token' => make_token($u, $exp), 'user' => $u, 'exp' => $exp,
                  'version' => APP_VERSION, 'chunk' => CHUNK_SIZE]);

    case 'me':
        $u = require_user();
        json_out(['user' => $u['name'], 'version' => APP_VERSION, 'chunk' => CHUNK_SIZE,
                  'disk' => disk_info($u), 'drives' => drive_items($u)]);

    case 'list':
        $u = require_user();
        $rel = clean_rel(param('path'));
        if ($rel === '') json_out(['path' => '', 'items' => drive_items($u)]);
        $dir = abs_path($u, $rel);
        if (!is_dir($dir)) fail('Folder not found', 404);
        $items = [];
        foreach (scandir($dir) as $n) {
            if ($n === '.' || $n === '..') continue;
            $items[] = item_info($dir . '/' . $n, $n, $rel);
        }
        usort($items, 'sort_items');
        json_out(['path' => $rel, 'items' => add_urls($u, $items)]);

    case 'search':
        $u = require_user();
        $rel = clean_rel(param('path'));
        $q = mb_strtolower(trim(param('q')));
        if ($q === '') fail('Enter something to search');
        $roots = [];
        if ($rel === '') { foreach (user_drives($u) as $dn => $d) $roots[$dn] = drive_root($u, $d); }
        else $roots[$rel] = abs_path($u, $rel);
        $out = [];
        foreach ($roots as $baseRel => $base) {
            if (!is_dir($base)) continue;
            $it = new RecursiveIteratorIterator(
                new RecursiveDirectoryIterator($base, FilesystemIterator::SKIP_DOTS),
                RecursiveIteratorIterator::SELF_FIRST, RecursiveIteratorIterator::CATCH_GET_CHILD);
            foreach ($it as $f) {
                if (count($out) >= 300) break 2;
                $name = $f->getFilename();
                if (mb_strpos(mb_strtolower($name), $q) === false) continue;
                $sub = substr($f->getPath(), strlen($base));
                $parent = clean_rel($baseRel . '/' . $sub);
                $out[] = item_info($f->getPathname(), $name, $parent);
            }
        }
        usort($out, 'sort_items');
        json_out(['path' => $rel, 'q' => $q, 'items' => add_urls($u, $out)]);

    case 'mkdir':
        $u = require_user();
        $rel = clean_rel(param('path'));
        $name = clean_name(param('name'));
        $target = abs_path($u, $rel) . '/' . $name;
        if (file_exists($target)) fail('A file or folder with that name already exists');
        if (!@mkdir($target, 0775)) fail('Could not create folder', 500);
        json_out(['ok' => true]);

    case 'rename':
        $u = require_user();
        $rel = clean_rel(param('path'));
        if ($rel === '' || is_drive_root($rel)) fail('Drives are renamed on the Pi (users.php drive-rename)');
        $src = abs_path($u, $rel);
        if (!file_exists($src)) fail('Not found', 404);
        $name = clean_name(param('name'));
        $dst = dirname($src) . '/' . $name;
        if (file_exists($dst)) fail('A file or folder with that name already exists');
        if (!@rename($src, $dst)) fail('Rename failed', 500);
        json_out(['ok' => true]);

    case 'move':
    case 'copy':
        $u = require_user();
        $dest = abs_path($u, clean_rel(param('dest')));
        if (!is_dir($dest)) fail('Destination folder not found', 404);
        $paths = param_list('paths');
        foreach ($paths as $p) {
            $rel = clean_rel($p);
            if ($rel === '' || is_drive_root($rel)) fail('A whole drive cannot be moved or copied');
            $src = abs_path($u, $rel);
            if (!file_exists($src)) continue;
            if (is_dir($src) && strpos($dest . '/', $src . '/') === 0) fail('Cannot put a folder inside itself');
            $dst = unique_path($dest . '/' . basename($src));
            if ($action === 'move') {
                if (!@rename($src, $dst)) { copy_any($src, $dst); delete_any($src); } // between different disks
            }
            else copy_any($src, $dst);
        }
        json_out(['ok' => true]);

    case 'delete':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $n = 0;
        foreach (param_list('paths') as $p) {
            $rel = clean_rel($p);
            if ($rel === '' || is_drive_root($rel)) fail('A whole drive cannot be deleted');
            $t = abs_path($u, $rel);
            if (file_exists($t) || is_link($t)) { delete_any($t); $n++; }
        }
        remove_dead_shares();
        json_out(['ok' => true, 'deleted' => $n]);

    case 'upload_status':
        // How many bytes of an interrupted upload the server already has (for resume)
        $u = require_user();
        $part = part_file($u, param('id'));
        json_out(['received' => is_file($part) ? filesize($part) : 0]);

    case 'upload':
        // Resumable chunked upload.
        // Fields: path, name, id (stable per file), offset, size (full file size), mtime (optional),
        //         mkdirs=1 (create path if missing), dup=skip|rename, file=<chunk>
        $u = require_user();
        $rel = clean_rel(param('path'));
        $dir = abs_path($u, $rel);
        if (!is_dir($dir)) {
            if (param('mkdirs') !== '1') fail('Folder not found', 404);
            if (!@mkdir($dir, 0775, true)) fail('Could not create folder', 500);
        }
        $name = clean_name(param('name'));
        $size = (int)param('size');
        $offset = (int)param('offset');
        $part = part_file($u, param('id'));
        $have = is_file($part) ? filesize($part) : 0;
        if ($offset === 0 && $have > 0) { unlink($part); $have = 0; }
        if ($offset !== $have) json_out(['error' => 'offset mismatch', 'received' => $have], 409);
        if (!isset($_FILES['file']) || $_FILES['file']['error'] !== UPLOAD_ERR_OK) {
            $err = isset($_FILES['file']) ? $_FILES['file']['error'] : 'none';
            fail('Upload chunk failed (error ' . $err . ')', 400);
        }
        $in = fopen($_FILES['file']['tmp_name'], 'rb');
        $out = fopen($part, 'ab');
        stream_copy_to_stream($in, $out);
        fclose($in); fclose($out);
        clearstatcache(true, $part);
        $have = filesize($part);
        if ($have < $size) json_out(['ok' => true, 'done' => false, 'received' => $have]);
        if ($have > $size) { unlink($part); fail('Size mismatch, please retry', 409); }
        $dst = $dir . '/' . $name;
        if (file_exists($dst)) {
            if (param('dup') === 'skip' && is_file($dst) && filesize($dst) === $size) {
                unlink($part);
                json_out(['ok' => true, 'done' => true, 'name' => $name, 'skipped' => true]);
            }
            $dst = unique_path($dst);
        }
        if (!@rename($part, $dst)) fail('Could not save file', 500);
        @chmod($dst, 0664);
        $mt = (int)param('mtime');
        if ($mt > 0) @touch($dst, $mt);
        clean_tmp(SYS_DIR . '/tmp');
        json_out(['ok' => true, 'done' => true, 'name' => basename($dst)]);

    case 'exists':
        // Backup helper: which of these files (name + size) are already in a folder?
        // Body JSON: {path, files:[{name,size}]}  ->  {exists:[names]}
        $u = require_user();
        $rel = clean_rel(param('path'));
        $dir = abs_path($u, $rel);
        $found = [];
        if (is_dir($dir)) foreach (param_list('files') as $f) {
            if (!is_array($f) || !isset($f['name'])) continue;
            $p = $dir . '/' . str_replace(['/', '\\'], '', $f['name']);
            if (is_file($p) && (!isset($f['size']) || filesize($p) == $f['size'])) $found[] = $f['name'];
        }
        json_out(['exists' => $found]);

    case 'thumb':
        $u = user_from_sig_or_token();
        $f = abs_path($u, clean_rel(param('path')));
        if (!is_file($f)) fail('Not found', 404);
        send_thumb($f);

    case 'link':
        // Short-lived signed URL for downloads / previews (no token in URL)
        $u = require_user();
        $rel = clean_rel(param('path'));
        $f = abs_path($u, $rel);
        if (!file_exists($f)) fail('Not found', 404);
        json_out(['url' => signed_url($u, $rel, 'download'), 'thumb' => signed_url($u, $rel, 'thumb')]);

    case 'download':
        $u = user_from_sig_or_token();
        $rel = clean_rel(param('path'));
        $f = abs_path($u, $rel);
        if (is_dir($f)) send_zip($f);
        if (!is_file($f)) fail('Not found', 404);
        send_file($f, !empty($_GET['inline']));

    case 'share_create':
        $u = require_user();
        $rel = clean_rel(param('path'));
        $f = abs_path($u, $rel);
        if (!file_exists($f) || $rel === '') fail('Not found', 404);
        $days = (int)param('days');
        $shares = load_json('shares.json');
        foreach ($shares as $tok => $s) {
            if ($s['user'] === $u['name'] && $s['path'] === $rel) {
                json_out(['token' => $tok, 'url' => 'share.php?s=' . $tok, 'share' => $s]);
            }
        }
        $tok = b64url(random_bytes(12));
        $shares[$tok] = ['user' => $u['name'], 'path' => $rel, 'created' => time(),
                         'exp' => $days > 0 ? time() + $days * 86400 : 0];
        save_json('shares.json', $shares);
        json_out(['token' => $tok, 'url' => 'share.php?s=' . $tok, 'share' => $shares[$tok]]);

    case 'share_list':
        $u = require_user();
        $out = [];
        foreach (load_json('shares.json') as $tok => $s) {
            if ($s['user'] !== $u['name']) continue;
            $s['token'] = $tok; $s['url'] = 'share.php?s=' . $tok;
            $out[] = $s;
        }
        json_out(['shares' => $out]);

    case 'share_delete':
        $u = require_user();
        $tok = param('token');
        $shares = load_json('shares.json');
        if (isset($shares[$tok]) && $shares[$tok]['user'] === $u['name']) {
            unset($shares[$tok]);
            save_json('shares.json', $shares);
        }
        json_out(['ok' => true]);

    case 'password':
        $u = require_user();
        $users = load_users();
        if (!password_verify(param('old'), $users[$u['name']]['hash'])) fail('Current password is wrong', 403);
        $new = param('new');
        if (strlen($new) < 6) fail('New password must be at least 6 characters');
        $users[$u['name']]['hash'] = password_hash($new, PASSWORD_DEFAULT);
        $users[$u['name']]['since'] = time(); // logs out other devices
        save_json('users.json', $users);
        $exp = time() + TOKEN_DAYS * 86400;
        json_out(['ok' => true, 'token' => make_token($u['name'], $exp)]);

    default:
        fail('Unknown action', 404);
    }
} catch (Exception $e) {
    fail($e->getMessage(), 500);
}
