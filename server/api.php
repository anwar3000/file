<?php
// Pi Cloud API — PHP 7.3 compatible
require __DIR__ . '/lib.php';
require __DIR__ . '/reelslib.php';

$action = isset($_GET['action']) ? $_GET['action'] : '';

header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Headers: Authorization, Content-Type');
header('Access-Control-Allow-Methods: GET, POST, OPTIONS');
if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') exit;

try {
    switch ($action) {

    case 'info':
        json_out(['app' => APP_NAME, 'version' => APP_VERSION, 'chunk' => chunk_for_request()]);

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
        json_out(['token' => make_token($u, $exp), 'user' => $u, 'exp' => $exp, 'admin' => !empty($users[$u]['admin']),
                  'version' => APP_VERSION, 'chunk' => chunk_for_request()]);

    case 'me':
        $u = require_user();
        json_out(['user' => $u['name'], 'admin' => !empty($u['admin']), 'tvpin' => !empty($u['tvpin']),
                  'version' => APP_VERSION, 'chunk' => chunk_for_request(),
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
        // + photos / videos taken at a place with that name (GPS)
        $have = [];
        foreach ($out as $o) $have[$o['path']] = 1;
        foreach (places_match($u, $q) as $pr => $_) {
            if (count($out) >= 400) break;
            if ($rel !== '' && strpos($pr, $rel . '/') !== 0) continue;
            $pp = dirname($pr); $pn = basename($pr);
            if (isset($have[$pr])) continue;
            $pa = resolve($u, $pr);
            if ($pa !== null && is_file($pa)) $out[] = item_info($pa, $pn, $pp);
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
        gd_note_removed($src, is_dir($src));
        if (!@rename($src, $dst)) fail('Rename failed', 500);
        albums_path_changed($u, $rel, (dirname($rel) === '.' ? '' : dirname($rel) . '/') . $name);
        json_out(['ok' => true]);

    case 'copy_stop':
        // Stop a running copy / move of this user (files already copied are kept)
        $u = require_user();
        @touch(copy_stop_file($u));
        json_out(['ok' => true]);
    case 'move':
    case 'copy':
        $u = require_user();
        @set_time_limit(0); ignore_user_abort(true);
        $GLOBALS['COPY_STOP'] = copy_stop_file($u); @unlink($GLOBALS['COPY_STOP']);
        // show it as running activity, with progress (speed / time left) for copies and moves between disks
        $GLOBALS['COPY_ACT'] = 'copy-' . bin2hex(random_bytes(4)); $GLOBALS['COPY_DONE'] = 0;
        $tot = 0; foreach (param_list('paths') as $p0) { $a0 = resolve($u, clean_rel($p0)); if ($a0) $tot += path_size($a0); }
        act_put($GLOBALS['COPY_ACT'], ['user' => $u['name'], 'kind' => $action, 'label' => ($action === 'move' ? 'Moving ' : 'Copying ') . count(param_list('paths')) . ' item(s) to /' . clean_rel(param('dest')), 'total' => $tot, 'done' => 0, 'force' => 1]);
        $GLOBALS['COPY_T0'] = microtime(true); $GLOBALS['COPY_USER'] = $u['name']; $GLOBALS['COPY_KIND'] = $action;
        $GLOBALS['COPY_LABEL'] = ($action === 'move' ? 'Move ' : 'Copy ') . count(param_list('paths')) . ' item(s) to /' . clean_rel(param('dest'));
        register_shutdown_function(function () {
            act_end($GLOBALS['COPY_ACT']);
            hist_add(['user' => $GLOBALS['COPY_USER'], 'kind' => $GLOBALS['COPY_KIND'], 'label' => $GLOBALS['COPY_LABEL'], 'bytes' => $GLOBALS['COPY_DONE'] ?? 0,
                      'secs' => round(microtime(true) - $GLOBALS['COPY_T0'], 1), 'ok' => empty($GLOBALS['LAST_ERR']) ? 1 : 0, 'error' => $GLOBALS['LAST_ERR'] ?? null]);
        });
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
                gd_note_removed($src, is_dir($src));
                if (!@rename($src, $dst)) { copy_any($src, $dst); delete_any($src); } // between different disks
                $newRel = abs_to_rel($u, $dst);
                if ($newRel !== null) albums_path_changed($u, $rel, $newRel);
            }
            else copy_any($src, $dst);
            if (is_file($dst)) fp_put($dst);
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
            if (file_exists($t) || is_link($t)) { gd_note_removed($t, is_dir($t)); delete_any($t); albums_path_changed($u, $rel, null); $n++; }
        }
        remove_dead_shares();
        tv_sync_dlna();
        json_out(['ok' => true, 'deleted' => $n]);

    case 'upload_status':
        // How many bytes of an interrupted upload the server already has (for resume)
        $u = require_user();
        $part = part_file($u, param('id'));
        json_out(['received' => is_file($part) ? fsize($part) : 0]);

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
        $size = (float)param('size');
        $offset = (float)param('offset');
        $part = part_file($u, param('id'));
        $have = is_file($part) ? fsize($part) : 0;
        if ($offset == 0 && $have > 0) { unlink($part); $have = 0; }
        if ($offset != $have) json_out(['error' => 'offset mismatch', 'received' => $have], 409);
        if (!isset($_FILES['file']) || $_FILES['file']['error'] !== UPLOAD_ERR_OK) {
            $err = isset($_FILES['file']) ? $_FILES['file']['error'] : 'none';
            fail('Upload chunk failed (error ' . $err . ')', 400);
        }
        $in = fopen($_FILES['file']['tmp_name'], 'rb');
        $out = fopen($part, 'ab');
        stream_copy_to_stream($in, $out);
        fclose($in); fclose($out);
        clearstatcache(true, $part);
        $have = fsize($part);
        $aid = 'up-' . preg_replace('/[^A-Za-z0-9_-]/', '', param('id'));
        if ($have < $size) {
            act_put($aid, ['user' => $u['name'], 'kind' => 'upload', 'label' => 'Uploading ' . $name, 'total' => $size, 'done' => $have, 'force' => 1]);
            json_out(['ok' => true, 'done' => false, 'received' => $have]);
        }
        $actRec = is_file(act_file($aid)) ? (json_decode((string)@file_get_contents(act_file($aid)), true) ?: []) : [];
        act_end($aid);
        if ($have > $size) { unlink($part); fail('Size mismatch, please retry', 409); }
        $dst = $dir . '/' . $name;
        if (file_exists($dst)) {
            if (param('dup') === 'skip' && is_file($dst) && fsize($dst) == $size) {
                unlink($part);
                if (param('album') !== '') album_add_named($u, param('album'), $rel . '/' . $name);
                json_out(['ok' => true, 'done' => true, 'name' => $name, 'skipped' => true]);
            }
            if (param('dup') === 'replace' && is_file($dst) && fsize($dst) == $size && (int)param('mtime') > 0 && abs(filemtime($dst) - (int)param('mtime')) <= 2) {
                unlink($part);   // unchanged (same size and date): nothing to do
                if (param('album') !== '') album_add_named($u, param('album'), $rel . '/' . $name);
                json_out(['ok' => true, 'done' => true, 'name' => $name, 'skipped' => true]);
            }
            if (param('dup') === 'replace' && is_file($dst)) {
                // a changed document (phone Documents backup): the new version replaces the old one,
                // the old one is kept 30 days in a hidden .picloud-versions folder next to it
                $vd = $dir . '/.picloud-versions';
                if (!is_dir($vd)) @mkdir($vd, 0775);
                $vf = $vd . '/' . $name . '.' . date('Ymd-His', filemtime($dst) ?: time());   // name keeps its old date
                if (@rename($dst, $vf)) @touch($vf);                                                 // 30 days count from now
                foreach (glob($vd . '/*') ?: [] as $old) if (is_file($old) && filemtime($old) < time() - 30 * 86400) @unlink($old);
            }
            if (file_exists($dst)) $dst = unique_path($dst);
        }
        if (!@rename($part, $dst)) fail('Could not save file', 500);
        @chmod($dst, 0664);
        $mt = (int)param('mtime');
        if ($mt > 0) @touch($dst, $mt);
        fp_put($dst);
        thumb_queue([$dst]); // preview ready before anyone scrolls to it
        clean_tmp(SYS_DIR . '/tmp');
        $relDst = abs_to_rel($u, $dst);
        hist_add(['user' => $u['name'], 'kind' => (param('src') === 'backup' || stripos((string)$relDst, 'Camera Backup') !== false) ? 'backup' : 'upload',
                  'path' => $relDst, 'bytes' => $size, 'media' => media_kind($dst), 'ok' => 1,
                  'secs' => isset($actRec['started']) ? max(1, time() - (int)$actRec['started']) : round(max(0.05, microtime(true) - ($_SERVER['REQUEST_TIME_FLOAT'] ?? microtime(true))), 2)]);
        if (param('album') !== '') album_add_named($u, param('album'), $relDst);   // "upload into an album"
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
            if (is_file($p) && (!isset($f['size']) || fsize($p) == (float)$f['size'])) $found[] = $f['name'];
        }
        json_out(['exists' => $found]);

    case 'thumb':
        $u = user_from_sig_or_token();
        $f = abs_path($u, clean_rel(param('path')));
        if (!is_file($f)) fail('Not found', 404);
        send_thumb($f, (int)param('size'));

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

    case 'pub_get':
        // public page settings (admin sees everything) + the items on it
        $u = require_user();
        $c = pub_cfg();
        $items = [];
        foreach ($c['items'] as $id => $it) $items[] = $it + ['id' => $id, 'mine' => $it['user'] === $u['name']];
        $out = ['on' => !empty($c['on']), 'sharing' => !empty($c['sharing']), 'title' => $c['title'], 'items' => $items, 'url' => $c['url'], 'links' => $c['links'], 'showApp' => !empty($c['showApp'])];
        if (!empty($u['admin'])) $out += ['path' => $c['path'], 'owner' => $c['owner'], 'upload' => !empty($c['upload']),
            'senders' => array_values(array_map(function ($x) { return ['name' => $x['name'], 'added' => (int)($x['added'] ?? 0), 'last' => (int)($x['last'] ?? 0), 'seen' => (int)($x['seen'] ?? 0), 'count' => (int)($x['count'] ?? 0), 'note' => $x['note'] ?? '']; }, $c['senders']))];
        json_out($out);
    case 'pub_set':
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $c = pub_cfg();
        $c['on'] = param('on') === '1' || param('on') === 'true';
        $c['upload'] = param('upload') === '1' || param('upload') === 'true';
        $t = trim(param('title')); if ($t !== '') $c['title'] = mb_substr($t, 0, 60);
        $path = clean_rel(param('path', $c['path']));
        if ($path !== $c['path'] || $c['owner'] === '') {
            if ($path === '' || strpos($path, '/') === false) fail('Pick a folder inside a drive, e.g. Main/Public');
            $f = abs_path($u, $path);
            if (!is_dir($f) && !@mkdir($f, 0775, true)) fail('Cannot create ' . $path, 500);
            $c['path'] = $path; $c['owner'] = $u['name'];
        }
        $url = trim(param('url', $c['url']));
        if ($url !== '' && !preg_match('#^https?://[^\s"<>]+$#i', $url)) fail('Public address must start with http:// or https://');
        $c['url'] = rtrim($url, '/');
        $c['showApp'] = param('showApp', '1') !== '0';
        $links = json_decode(param('links', ''), true);
        if (is_array($links)) {
            $c['links'] = [];
            foreach (array_slice($links, 0, 30) as $l) {
                $t = trim((string)($l['title'] ?? '')); $lu = trim((string)($l['url'] ?? ''));
                $note = mb_substr(trim((string)($l['note'] ?? '')), 0, 120);
                // an uploaded app / installer (APK, EXE …) kept on Pi Cloud: visitors download it from the public page
                $file = clean_rel((string)($l['file'] ?? ''));
                if ($t !== '' && $file !== '') {
                    $own = (string)($l['owner'] ?? '') !== '' && user_record($l['owner']) ? $l['owner'] : $u['name'];
                    $abs = abs_path(user_record($own), $file);
                    if (is_file($abs)) { $c['links'][] = ['title' => mb_substr($t, 0, 60), 'file' => $file, 'owner' => $own, 'note' => $note]; continue; }
                }
                if ($t === '' || !preg_match('#^https?://[^\s"<>]+$#i', $lu)) continue;
                $c['links'][] = ['title' => mb_substr($t, 0, 60), 'url' => $lu, 'note' => $note];
            }
        }
        $c['hash'] = '';   // the old shared passcode is gone: senders sign in with their own name + password
        pub_save($c);
        json_out(['ok' => true]);
    case 'pub_sender_set':
        // add a sender for the public page, or give one a new password (admin)
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $name = trim(preg_replace('/\s+/', ' ', (string)param('name')));
        if (!preg_match('/^[\p{L}\p{N} ._@-]{2,40}$/u', $name)) fail('Name: 2–40 letters or numbers');
        $pass = (string)param('pass');
        $c = pub_cfg(); $key = mb_strtolower($name); $old = $c['senders'][$key] ?? null;
        if (!$old && $pass === '') fail('Give a password');
        if ($pass !== '' && strlen($pass) < 8) fail('Password: at least 8 characters');
        $r = $old ?: ['name' => $name, 'added' => time()];
        $r['name'] = $name;
        if ($pass !== '') $r['hash'] = password_hash($pass, PASSWORD_DEFAULT);
        if (param('note', null) !== null) $r['note'] = mb_substr(trim((string)param('note')), 0, 80);
        $c['senders'][$key] = $r;
        pub_save($c);
        json_out(['ok' => true, 'new' => !$old]);
    case 'pub_sender_del':
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $c = pub_cfg(); $key = mb_strtolower(trim((string)param('name')));
        if (!isset($c['senders'][$key])) fail('No such sender', 404);
        unset($c['senders'][$key]); pub_save($c);
        json_out(['ok' => true]);
    case 'disk_phone':
        // the phone tells which drive was plugged into it, so the server knows it next time too
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $r = disk_phone_seen((string)param('id'), mb_substr((string)param('name'), 0, 60), (float)param('size'));
        json_out(['ok' => true, 'disk' => $r]);
    case 'disk_set':
        // name a disk (one name on phone and server) and/or set the Pi Cloud folder it belongs to
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        list($k, $r, $all) = disk_find((string)param('key'));
        if ($k === null) fail('Disk not known', 404);
        if (($a = trim((string)param('alias'))) !== '') {
            $a = mb_substr(preg_replace('/[\x00-\x1f\/]/', '', $a), 0, 40);
            foreach ($all as $kk => $x) if ($kk !== $k && strcasecmp((string)($x['alias'] ?? ''), $a) === 0) fail('Another disk is already called "' . $a . '"');
            $r['alias'] = $a;
        }
        if (param('home') !== null && param('home') !== '') {
            $h = clean_rel(param('home'));
            $ha = resolve($u, $h);
            if (!$ha || !is_dir($ha)) fail('Pick a folder on Pi Cloud');
            $r['home'] = $h;
        }
        $all[$k] = $r;
        save_json('import/disks.json', $all);
        $r['key'] = $k; $r['home'] = disk_home($r);
        json_out(['ok' => true, 'disk' => $r]);
    case 'pub_sharing':
        // admin: lock / unlock "Show on public page" (what is already on the page stays there)
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $c = pub_cfg(); $c['sharing'] = param('on') === '1'; pub_save($c);
        json_out(['ok' => true, 'sharing' => $c['sharing']]);
    case 'pub_add':
        // show a file or folder on the public page (anyone can then see and download it)
        $u = require_user();
        if (empty(pub_cfg()['sharing'])) fail('Adding to the public page is locked (Settings → Public page)', 403);
        $rel = clean_rel(param('path'));
        if ($rel === '' || !file_exists(abs_path($u, $rel))) fail('Not found', 404);
        $c = pub_cfg();
        foreach ($c['items'] as $id => $it) if ($it['user'] === $u['name'] && $it['path'] === $rel) json_out(['ok' => true, 'id' => $id]);
        $id = b64url(random_bytes(9));
        $c['items'][$id] = ['user' => $u['name'], 'path' => $rel, 'name' => basename($rel), 'added' => time()];
        pub_save($c);
        json_out(['ok' => true, 'id' => $id, 'on' => !empty($c['on'])]);
    case 'pub_remove':
        $u = require_user();
        $id = param('id'); $c = pub_cfg();
        if (isset($c['items'][$id]) && ($c['items'][$id]['user'] === $u['name'] || !empty($u['admin']))) { unset($c['items'][$id]); pub_save($c); }
        json_out(['ok' => true]);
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
        $users[$u['name']]['gen'] = bin2hex(random_bytes(6)); // logs out other devices
        save_json('users.json', $users);
        $exp = time() + TOKEN_DAYS * 86400;
        json_out(['ok' => true, 'token' => make_token($u['name'], $exp)]);

    // ================= Server status (any signed-in user) =================
    case 'status':
        $u = require_user();
        $st = sys_status();
        $st['drives'] = drive_items($u);
        $st['admin'] = !empty($u['admin']);
        $st['import'] = imp_status();
        // Server check: tools Pi Cloud needs (shown as warnings in the apps)
        $st['missing'] = [];
        if (!function_exists('imagecreatetruecolor') && ffmpeg_bin() === '') $st['missing'][] = 'Photo previews: install php-gd or ffmpeg (sudo apt install -y php7.3-gd ffmpeg)';
        if (ffmpeg_bin() === '') $st['missing'][] = 'Video thumbnails and big-photo previews: install ffmpeg (sudo apt install -y ffmpeg)';
        if (!is_readable('/proc/meminfo') || !is_readable('/proc/stat')) $st['missing'][] = 'CPU / memory / uptime hidden from the web server (systemd ProcSubset). Fix: cd ~/pi-cloud && git pull && sudo bash pi-setup/install.sh';
        if (!function_exists('exif_read_data')) $st['missing'][] = 'Photo rotation: PHP exif missing';
        if (!class_exists('ZipArchive')) $st['missing'][] = 'Folder download as zip: install php-zip';
        $thumbs = SYS_DIR . '/thumbs';
        if (is_dir($thumbs) && !is_writable($thumbs)) $st['missing'][] = 'Preview cache not writable: sudo chown -R www-data ' . SYS_DIR;
        if (!empty($u['admin'])) {
            $st['disks'] = disk_list();
            $paths = [];
            foreach (all_drives() as $d) $paths[$d['name']] = $d['path'];
            foreach ($st['drives'] as &$d) $d['dir'] = isset($paths[$d['name']]) ? $paths[$d['name']] : '';
            unset($d);
        }
        json_out($st);

    // ================= Admin: drives =================
    case 'fs_browse':
        require_admin();
        $p = param('path');
        $dirs = [];
        if ($p === '') {
            foreach (drive_bases() as $b) if (is_dir($b)) $dirs[] = ['name' => $b, 'path' => $b];
            json_out(['path' => '', 'dirs' => $dirs, 'disks' => disk_list()]);
        }
        $p = norm_abs($p);
        if (!in_bases($p) || !is_dir($p)) fail('Not allowed', 403);
        foreach (@scandir($p) ?: [] as $n) {
            if ($n[0] === '.' || !is_dir("$p/$n")) continue;
            $dirs[] = ['name' => $n, 'path' => "$p/$n"];
        }
        usort($dirs, function ($a, $b) { return strnatcasecmp($a['name'], $b['name']); });
        json_out(['path' => $p, 'dirs' => $dirs, 'free' => dspace($p), 'total' => dspace($p, true), 'sd' => on_system_disk($p), 'mount' => mount_of($p)]);

    case 'usb_import':
        // Copy photos & videos (or everything) from a plugged-in USB disk / camera into a Pi Cloud drive, on the server
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        // target = "Drive/folder" (new apps); dest = drive name only (older apps -> Drive/Camera Import/<device>)
        $target = param('target') !== '' ? param('target') : param('dest');
        $names = param_list('names');   // several parts of one device at once
        imp_start($u, $names ? implode("\n", $names) : param('name'), $target, param('all') === '1', param('remember') !== '0', param('auto') === '1', false,
            in_array(param('layout'), ['same', 'out'], true) ? param('layout') : 'camera', param_list('folders'), param('dedupe') !== '0');
        json_out(['ok' => true]);
    case 'usb_info':
        $u = require_user();
        json_out(usb_info($u, param('name')));
    case 'usb_import_status':
        require_user();
        json_out(imp_status());
    case 'usb_import_stop':
        require_user();
        @touch(imp_dir() . '/stop');
        json_out(['ok' => true]);

    // ---- two-way sync with a plugged-in USB disk (see sync.php) ----
    case 'list_all':
        // every file under a folder (for keeping a drive on the phone the same): [[rel, size, mtime], …]
        $u = require_user();
        $rel = clean_rel(param('path'));
        $abs = $rel === '' ? null : resolve($u, $rel);
        if ($abs === null || !is_dir($abs)) json_out(['files' => []]);
        $out = [];
        foreach (sync_scan($abs) as $r => $x) { $out[] = [$r, $x[0], $x[1]]; if (count($out) >= 300000) break; }
        json_out(['files' => $out]);
    case 'job_ctl':
        // step in while a copy runs: kind=sync|import, do=pause|resume|skipfile|skipfolder|stop
        require_user();
        $dir = job_ctl_dir(param('kind'));
        $do = param('do');
        if ($do === 'pause') @touch("$dir/pause");
        elseif ($do === 'resume') @unlink("$dir/pause");
        elseif ($do === 'skipfile') @touch("$dir/skipfile");
        elseif ($do === 'skipfolder') @touch("$dir/skipfolder");
        elseif ($do === 'stop') { @touch("$dir/stop"); @unlink("$dir/pause"); }
        else fail('Unknown');
        json_out(['ok' => true, 'paused' => is_file("$dir/pause")]);
    case 'v360':
        // 360 player: is the panorama of this .insv / .insp ready? (state none / working / ready / failed, progress, url)
        $u = require_user();
        json_out(v360_info($u, param('path')));
    case 'v360_make':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        v360_start($u, param('path'));
        json_out(v360_info($u, param('path')));
    case 'v360_stop':
        $u = require_user();
        $i = v360_info($u, param('path'));
        @touch(v360_dir() . '/' . $i['id'] . '.stop');
        json_out(['ok' => true]);
    case 'v360_file':
        $u = user_from_sig_or_token();
        $f = basename(param('path'));
        if (!preg_match('/^[a-f0-9]{20}\.(mp4|jpg)$/', $f) || !is_file(v360_dir() . "/$f")) fail('Not found', 404);
        header('Cache-Control: private, max-age=86400');
        send_file(v360_dir() . "/$f", true);
    case 'place':
        // where one photo / video was taken (from the index, or read now)
        $u = require_user();
        $rel = clean_rel(param('path'));
        $x = places_load($u)[$rel] ?? null;
        @ini_set('memory_limit', '256M');
        if ($x === null) { $abs = resolve($u, $rel); $g = $abs ? gps_of($abs) : null; $x = $g ? array_merge(['', $g[0], $g[1]], geo_name($g[0], $g[1]) ?? ['', '', '']) : ['']; }
        json_out(count($x) > 1 ? ['lat' => $x[1], 'lon' => $x[2], 'town' => $x[3], 'state' => $x[4], 'country' => $x[5]] : ['none' => true]);
    case 'places':
        // the places your photos were taken (for the search chips) + how far the reading is
        $u = require_user();
        json_out(['top' => places_top($u), 'status' => places_status($u)]);
    case 'places_scan':
        $u = require_user();
        if (places_status($u)['running']) json_out(['ok' => true]);
        $cmd = 'nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/places.php') . ' ' . escapeshellarg($u['name']);
        shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null &');
        json_out(['ok' => true]);
    case 'dir_sizes':
        // sizes of the folders inside a folder, added up in the background (du, low priority) and kept for an hour
        $u = require_user();
        $rel = clean_rel(param('path'));
        $abs = $rel === '' ? null : abs_path($u, $rel);
        if ($abs === null || !is_dir($abs)) json_out(['sizes' => (object)[], 'pending' => false]);
        $d = SYS_DIR . '/dirsize'; if (!is_dir($d)) @mkdir($d, 0770, true);
        $key = "$d/" . sha1($abs);
        $have = is_file("$key.txt") ? json_decode((string)file_get_contents("$key.txt"), true) : null;
        $fresh = is_array($have) && ($have['t'] ?? 0) > time() - 3600 && ($have['m'] ?? 0) == @filemtime($abs);
        $running = is_file("$key.pid") && pid_alive((int)file_get_contents("$key.pid"));
        if (!$fresh && !$running) {
            $sh = 'nice -n 15 ionice -c3 timeout 900 du -b --max-depth=1 ' . escapeshellarg($abs) . ' > ' . escapeshellarg("$key.du") . ' 2>/dev/null;'
                . ' php -r ' . escapeshellarg('$o=[];foreach(@file($argv[1])?:[] as $l){$x=explode("\t",rtrim($l),2);if(count($x)==2&&$x[1]!==$argv[2])$o[basename($x[1])]=(int)$x[0];}'
                . 'file_put_contents($argv[3],json_encode(["t"=>time(),"m"=>@filemtime($argv[2]),"s"=>$o]));@unlink($argv[1]);@unlink($argv[4]);')
                . ' ' . escapeshellarg("$key.du") . ' ' . escapeshellarg($abs) . ' ' . escapeshellarg("$key.txt") . ' ' . escapeshellarg("$key.pid");
            $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($sh) . ' > /dev/null 2>&1 < /dev/null & echo $!'));
            @file_put_contents("$key.pid", $pid);
            $running = true;
        }
        json_out(['sizes' => (object)($have['s'] ?? []), 'pending' => !$fresh && $running]);
    case 'smb_info':
        // network share for Mac / Windows at home: on or off for me, the share names, how to connect
        $u = require_user();
        $on = json_decode((string)@file_get_contents(SYS_DIR . '/smb.json'), true) ?: [];
        $ips = array_values(array_filter(preg_split('/\s+/', trim((string)@shell_exec('hostname -I 2>/dev/null'))), function ($x) { return preg_match('/^(10\.|192\.168\.|172\.)/', $x); }));
        $shares = [];
        foreach (stored_drives() as $d) {
            if (!empty($u['drives']) && !in_array($d['name'], $u['drives'], true)) continue;
            $shares[] = !empty($u['home']) ? $d['name'] . ' - ' . $u['name'] : $d['name'];
        }
        json_out(['enabled' => !empty($on[$u['name']]), 'user' => $u['name'], 'ip' => $ips[0] ?? '', 'host' => trim((string)@gethostname()),
                  'shares' => $shares, 'ready' => is_file('/usr/local/bin/picloud-smb') && is_file('/usr/sbin/smbd')]);
    case 'smb_set':
        // turn it on / change my network password (at least 8 characters; sent to the helper on stdin, never stored by Pi Cloud)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $pw = (string)param('password');
        if (mb_strlen($pw) < 8) fail('Use at least 8 characters');
        list($rc, $out) = root_run('picloud-smb', ['passwd', $u['name']], 60, $pw . "\n");
        if ($rc !== 0) fail('Could not set it up: ' . trim($out), 500);
        // an "Albums" folder ready in their drive: a folder saved in it becomes a Pi Cloud album
        foreach (user_drives($u) as $d) { if (empty($d['usb']) && !drive_unmounted($d)) { @mkdir(drive_root($u, $d) . '/Albums', 0775, true); break; } }
        json_out(['ok' => true]);
    case 'smb_off':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        list($rc, $out) = root_run('picloud-smb', ['off', $u['name']], 60);
        if ($rc !== 0) fail('Could not turn it off: ' . trim($out), 500);
        json_out(['ok' => true]);
    case 'd2d_start':
        // drive → drive / folder → folder on the server; both=1 copies both ways (new files only, nothing deleted)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        imp_start($u, param('from'), param('to'), true, false, false, false, 'd2d', [], param('both') === '1' ? 'both' : '0');
        json_out(['ok' => true]);
    case 'merge_start':
        // MERGE DRIVES (admin): sources[] → one drive, same folder names
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $src = $_POST['sources'] ?? null;
        if ($src === null) { $b = json_decode(file_get_contents('php://input'), true); $src = $b['sources'] ?? []; }
        imp_start($u, implode("\n", array_map('strval', (array)$src)), param('to'), true, false, false, false, 'merge');
        json_out(['ok' => true]);
    case 'merge_switch':
        // after a checked merge: the big drive becomes "Main" (or keeps its name), the merged drives are retired, saved paths follow, old disks released
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        if (param('confirm') !== 'MERGE') fail('Type MERGE to confirm');
        $j = imp_job();
        if (($j['layout'] ?? '') !== 'merge' || empty($j['finished']) || empty($j['verified']['ok'])) fail('Merge and check first — the last check did not pass');
        $into = $j['mergeInto']; $srcs = $j['sources'];
        $newName = in_array('Main', $srcs, true) ? 'Main' : $into;        // Big1 takes over the name "Main"
        $drives = stored_drives(); $big = null; $keep = []; $retired = [];
        foreach ($drives as $d) {
            if ($d['name'] === $into) { $big = $d; continue; }
            if (in_array($d['name'], $srcs, true)) { $retired[] = $d; continue; }
            $keep[] = $d;
        }
        if (!$big) fail('Drive not found: ' . $into);
        $main = null; foreach ($retired as $d) if ($d['name'] === 'Main') $main = $d;
        $big['name'] = $newName;
        if ($main) { $big['backup'] = !empty($main['backup']) || !empty($big['backup']); $big['mergedFrom'] = $main['path']; }
        $big['mergedAt'] = time();
        array_unshift($keep, $big);
        save_drives($keep);
        $done = load_json('import/merged.json'); $done[] = ['at' => time(), 'into' => $big['path'], 'name' => $newName, 'retired' => $retired];
        save_json('import/merged.json', $done);
        // saved paths follow the files
        $map = []; foreach ($srcs as $s) $map[$s] = $newName; if ($into !== $newName) $map[$into] = $newName;
        uksort($map, function ($a, $b) { return strlen($b) - strlen($a); });
        $ren = [];
        foreach (@file(imp_dir() . '/renamed.jsonl', FILE_IGNORE_NEW_LINES) ?: [] as $l) { $r = json_decode($l, true); if ($r && $r[0] !== '') $ren[$r[0] . '/' . $r[1]] = $newName . '/' . $r[2]; }
        $files = merge_rewrite_paths($map, $ren);
        // release the old disks (the NVMe "Main" folder is kept as it is — a spare copy)
        $notes = [];
        foreach ($retired as $d) {
            if (!preg_match('#^/(mnt|media)/#', $d['path'])) continue;
            list($rc, $out) = root_run('picloud-automount', ['release', $d['path']], 120);
            $notes[] = $rc === 0 ? trim($out) : 'Not released: ' . $d['path'] . ' — ' . trim($out);
        }
        // fingerprints / thumbnails catch up in the background
        shell_exec('setsid nohup nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/fpscan.php') . ' > /dev/null 2>&1 < /dev/null &');
        hist_add(['user' => $u['name'], 'kind' => 'copy', 'label' => 'Merged ' . implode(' + ', $srcs) . ' into ' . $newName, 'ok' => 1]);
        json_out(['ok' => true, 'name' => $newName, 'path' => $big['path'], 'retired' => array_column($retired, 'name'), 'renamed' => count($ren), 'files' => $files, 'notes' => $notes]);
    case 'drive_move':
        // MOVE A DRIVE (admin): copy drive "from" into "<to>/<from>" on another drive, then every file is checked
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $from = param('from'); $to = param('to');
        imp_start($u, $from, "$to/$from", true, false, false, false, 'drive');
        json_out(['ok' => true]);
    case 'drive_switch':
        // after a checked copy: the drive name now opens the copy on the new disk; the old disk is released (ready to format)
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $name = param('name');
        if (param('confirm') !== $name) fail('Type the drive name to confirm');
        $j = imp_job();
        if (($j['layout'] ?? '') !== 'drive' || ($j['moveFrom'] ?? '') !== $name || empty($j['finished']) || empty($j['verified']['ok']))
            fail('Copy and check this drive first (Move a drive → Start) — the last check did not pass');
        $new = false;
        foreach (stored_drives() as $d) if ($d['name'] === ($j['moveTo'] ?? '')) $new = realpath(rtrim($d['path'], '/') . '/' . substr($j['dest'], strlen($j['moveTo']) + 1));
        if (!$new || !is_dir($new)) fail('The copy is not there any more');
        $drives = stored_drives(); $old = null;
        foreach ($drives as $d) if ($d['name'] === $name && realpath($d['path']) === $new) fail('Already switched — "' . $name . '" already opens the copy');
        foreach ($drives as &$d) if ($d['name'] === $name) { $old = $d['path']; $d['path'] = $new; $d['movedFrom'] = $old; $d['movedAt'] = time(); }
        unset($d);
        if ($old === null) fail('Drive not found');
        save_drives($drives);
        // release the old place if no other drive still lives on it
        $still = false;
        foreach ($drives as $d) if (strpos(rtrim($d['path'], '/') . '/', rtrim($old, '/') . '/') === 0) $still = true;
        $msg = '';
        if (!$still && preg_match('#^/(mnt|media)/#', $old)) {
            list($rc, $out) = root_run('picloud-automount', ['release', $old], 120);
            $msg = $rc === 0 ? trim($out) : 'Old disk not released: ' . trim($out);
        }
        hist_add(['user' => $u['name'], 'kind' => 'copy', 'label' => "Drive $name moved to " . ($j['moveTo'] ?? ''), 'ok' => 1]);
        json_out(['ok' => true, 'old' => $old, 'new' => $new, 'note' => $msg]);
    case 'mirror_info':
        $u = require_user();
        json_out(mirror_info($u, param('name'), param('dest')) + ['status' => mirror_status()]);
    case 'mirror_set':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        json_out(mirror_set($u, param('name'), param('dest'), param_list('folders')));
    case 'mirror_preview':
        $u = require_user();
        json_out(mirror_preview($u, param('name'), param('dest')));
    case 'mirror_start':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        mirror_start($u, param('name'), param('dest'));
        json_out(['ok' => true]);
    case 'mirror_status':
        require_user();
        json_out(mirror_status());
    case 'mirror_stop':
        require_user();
        @touch(sync_dir() . '/stop');
        json_out(['ok' => true]);
    case 'sync_info':
        $u = require_user();
        $t = sync_target($u, param('name'), param('dest'), param('pair'));
        $st = sync_state($t['state']);
        $list = function ($gone, $base, $baseRel) use ($u) {
            $items = [];
            foreach (array_slice(array_keys($gone), 0, 300) as $rel) {
                $abs = "$base/$rel";
                if (!is_file($abs)) continue;
                $r = "$baseRel/$rel";
                $items[] = item_info($abs, basename($r), dirname($r)) + ['rel' => $rel];
            }
            return ['count' => count($gone), 'items' => add_urls($u, $items)];
        };
        $dests = [];
        foreach (user_drives($u) as $n => $d) if (empty($d['usb']) && !drive_unmounted($d)) $dests[] = $n;
        json_out(['usb' => $t['usb'], 'label' => $t['label'], 'dest' => $t['dest'], 'dests' => $dests, 'auto' => $t['auto'],
                  'last' => $st['last'] ?? 0, 'result' => $st['result'] ?? null,
                  'pair' => $t['pair'], 'usbRel' => $t['usbRel'], 'cloudRel' => $t['cloudRel'], 'pairs' => $t['pairs'],
                  'goneDrive' => $list($st['goneDrive'] ?? [], $t['cloud'], $t['cloudRel']),                                  // deleted on the USB disk, still in Pi Cloud
                  'goneCloud' => $list($st['goneCloud'] ?? [], $t['drive'], rtrim($t['usb'] . '/' . $t['usbRel'], '/')),     // deleted in Pi Cloud, still on the USB disk
                  'job' => sync_status()]);
    case 'sync_start':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        if (imp_status()['running'] ?? false) fail('An import is running — wait for it to finish');
        foreach (['pause', 'skipfile', 'skipfolder'] as $f) @unlink(sync_dir() . "/$f");
        sync_start($u, param('name'), param('dest'), param('auto') === '' ? null : param('auto') === '1', false, param('pair'));
        json_out(['ok' => true]);
    case 'sync_status':
        require_user();
        json_out(sync_status());
    case 'sync_stop':
        require_user();
        @touch(sync_dir() . '/stop');
        json_out(['ok' => true]);
    case 'sync_auto':
        // sync automatically whenever this disk is plugged in (deletions still wait for you)
        $u = require_user();
        $t = sync_target($u, param('name'), param('dest'));
        sync_remember($u, $t, param('auto') === '1', $t['dest']);
        json_out(['ok' => true]);
    case 'sync_pair_add':
        // another folder to keep in sync: <USB disk>/<usb>  <->  <Pi Cloud folder> (e.g. Documents)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $t = sync_target($u, param('name'));
        $usbRel = clean_rel(param('usb'));
        $cloudRel = clean_rel(param('cloud'));
        $drives = user_drives($u);
        list($cd) = split_rel($cloudRel);
        if ($cloudRel === '' || !isset($drives[$cd]) || !empty($drives[$cd]['usb']) || strpos($cloudRel, '/') === false) fail('Pick a folder on a Pi Cloud drive (not the drive itself)');
        if (drive_unmounted($drives[$cd])) fail('That drive is not mounted');
        $cabs = resolve($u, $cloudRel);
        if ($cabs === null || (!is_dir($cabs) && !@mkdir($cabs, 0775, true))) fail('Cannot use ' . $cloudRel);
        $uabs = $usbRel === '' ? $t['usbAbs'] : $t['usbAbs'] . '/' . $usbRel;
        if (!is_dir($uabs) && !@mkdir($uabs, 0775, true)) fail('Cannot use that folder on the USB disk');
        sync_remember($u, $t);
        $disks = sync_disks();
        foreach ($disks[$t['key']]['pairs'] as $p) if ($p['usb'] === $usbRel && $p['cloud'] === $cloudRel) json_out(['ok' => true, 'id' => $p['id']]);
        $id = 'p' . bin2hex(random_bytes(3));
        $disks[$t['key']]['pairs'][] = ['id' => $id, 'usb' => $usbRel, 'cloud' => $cloudRel];
        save_json('sync/disks.json', $disks);
        json_out(['ok' => true, 'id' => $id]);
    case 'sync_pair_remove':
        // stop syncing a folder pair — no files are touched on either side (the app asks first)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $t = sync_target($u, param('name'), '', param('pair'));
        $disks = sync_disks();
        $disks[$t['key']]['pairs'] = array_values(array_filter($disks[$t['key']]['pairs'] ?? [], function ($p) use ($t) { return $p['id'] !== $t['pair']; }));
        save_json('sync/disks.json', $disks);
        @unlink(sync_dir() . '/state-' . $t['state'] . '.json');
        json_out(['ok' => true]);
    case 'sync_resolve':
        // Files deleted on one side since the last sync:
        //   side=drive: deleted on the USB disk  -> do=delete: delete the Pi Cloud copy too | restore: copy back to the disk at the next sync
        //   side=cloud: deleted in Pi Cloud      -> do=delete: delete the copy on the disk too | restore: copy back to Pi Cloud at the next sync
        // The app always asks for confirmation before "delete".
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        if (sync_running()) fail('Wait for the sync to finish');
        $t = sync_target($u, param('name'), param('dest'), param('pair'));
        $st = sync_state($t['state']);
        $side = param('side') === 'cloud' ? 'cloud' : 'drive';
        $key = $side === 'drive' ? 'goneDrive' : 'goneCloud';
        $del = param('do') === 'delete';   // ("action" is the API's own parameter)
        $n = 0;
        foreach (param_list('paths') as $rel) {
            $rel = clean_rel($rel);
            if ($rel === '' || !isset($st[$key][$rel])) continue;
            if ($del) {
                $abs = ($side === 'drive' ? $t['cloud'] : $t['drive']) . '/' . $rel;
                if (is_file($abs)) {
                    if ($side === 'drive') { delete_any($abs); albums_path_changed($u, $t['cloudRel'] . '/' . $rel, null); }
                    else @unlink($abs);
                    @rmdir(dirname($abs));
                }
            }
            unset($st[$key][$rel], $st['manifest'][$rel]);   // restore: no longer "deleted" -> copied back at the next sync
            if (!$del) $st['force'][$rel] = 1;                // ...even if Pi Cloud has the same photo in another folder
            $n++;
        }
        sync_state_save($t['state'], $st);
        if ($del && $n) hist_add(['user' => $u['name'], 'kind' => 'move', 'label' => "Sync: deleted $n " . ($side === 'drive' ? 'from Pi Cloud' : 'from the USB disk'), 'bytes' => 0, 'ok' => 1]);
        json_out(['ok' => true, 'done' => $n]);

    // ---- computer backup (MacBook / PC) ----
    case 'computers':
        $u = require_admin();
        if (!st_installed()) json_out(['installed' => false]);
        try {
            try { st_accept_folders(); } catch (Exception $e) {}
            $st = st_api('GET', 'system/status');
            $conns = st_api('GET', 'system/connections')['connections'] ?? [];
            $seen = st_api('GET', 'stats/device');
            $fstats = st_api('GET', 'stats/folder');
            $devs = []; $names = [];
            foreach (st_api('GET', 'config/devices') as $x) {
                if ($x['deviceID'] === $st['myID']) continue;
                $names[$x['deviceID']] = $x['name'];
                $devs[$x['deviceID']] = ['id' => $x['deviceID'], 'name' => $x['name'] ?: substr($x['deviceID'], 0, 7), 'paused' => !empty($x['paused']),
                    'connected' => !empty($conns[$x['deviceID']]['connected']), 'lastSeen' => strtotime($seen[$x['deviceID']]['lastSeen'] ?? '') ?: 0, 'folders' => []];
            }
            foreach (st_api('GET', 'config/folders') as $f) {
                $db = []; try { $db = st_api('GET', 'db/status?folder=' . rawurlencode($f['id'])); } catch (Exception $e) {}
                $rel = abs_to_rel($u, $f['path']);
                $info = ['id' => $f['id'], 'label' => $f['label'], 'path' => $rel, 'state' => $db['state'] ?? '',
                    'bytes' => $db['localBytes'] ?? 0, 'files' => $db['localFiles'] ?? 0, 'need' => $db['needBytes'] ?? 0,
                    'lastFile' => $fstats[$f['id']]['lastFile']['filename'] ?? '', 'lastAt' => strtotime($fstats[$f['id']]['lastFile']['at'] ?? '') ?: 0];
                foreach ($f['devices'] as $fd) if (isset($devs[$fd['deviceID']])) $devs[$fd['deviceID']]['folders'][] = $info;
            }
            $pending = [];
            foreach (st_api('GET', 'cluster/pending/devices') as $id => $x) $pending[] = ['id' => $id, 'name' => $x['name'] ?? '', 'address' => $x['address'] ?? '', 'time' => strtotime($x['time'] ?? '') ?: 0];
            $drv = st_drive();
            json_out(['installed' => true, 'running' => true, 'myId' => $st['myID'], 'computers' => array_values($devs), 'pending' => $pending,
                      'drive' => $drv ? $drv['name'] : '']);
        } catch (Exception $e) {
            json_out(['installed' => true, 'running' => false, 'error' => $e->getMessage()]);
        }
    case 'computer_accept':
        // add a computer that asked to connect (its folders are then accepted automatically)
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $id = strtoupper(trim(param('id')));
        if (!preg_match('/^[A-Z0-9]{7}(-[A-Z0-9]{7}){7}$/', $id)) fail('That does not look like a computer ID');
        $name = trim(param('name')) ?: 'Computer';
        try {
            st_api('PUT', 'config/devices/' . $id, ['deviceID' => $id, 'name' => clean_name($name), 'addresses' => ['dynamic'], 'autoAcceptFolders' => false]);
            sleep(1);
            st_accept_folders();
        } catch (Exception $e) { fail($e->getMessage(), 502); }
        json_out(['ok' => true]);
    case 'computer_remove':
        // stop backing up this computer. Its backed-up files stay in Pi Cloud. (The app asks first.)
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $id = trim(param('id'));
        try {
            foreach (st_api('GET', 'config/folders') as $f) {
                $left = array_values(array_filter($f['devices'], function ($d) use ($id) { return $d['deviceID'] !== $id; }));
                if (count($left) !== count($f['devices'])) {
                    if (count($left) <= 1) st_api('DELETE', 'config/folders/' . rawurlencode($f['id']));   // only this computer used it
                    else st_api('PATCH', 'config/folders/' . rawurlencode($f['id']), ['devices' => $left]);
                }
            }
            st_api('DELETE', 'config/devices/' . $id);
        } catch (Exception $e) { fail($e->getMessage(), 502); }
        json_out(['ok' => true]);
    case 'computer_pause':
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        try { st_api('POST', (param('pause') === '1' ? 'system/pause' : 'system/resume') . '?device=' . rawurlencode(param('id'))); } catch (Exception $e) { fail($e->getMessage(), 502); }
        json_out(['ok' => true]);

    // ---- Reel Studio ----
    case 'reel_status':
        // study state, what was learned (top tags), my reels (newest first)
        $u = require_user();
        $j = reel_job($u);
        $j['running'] = !empty($j['pid']) && empty($j['finished']) && pid_alive($j['pid']);
        unset($j['pid']);
        $idx = reel_load($u, 'index.json');
        $tags = []; $secs = 0;
        foreach ($idx as $v) { $secs += $v['dur'] ?? 0; foreach ($v['tags'] ?? [] as $t) $tags[$t] = ($tags[$t] ?? 0) + 1; }
        foreach (reel_load($u, 'tags.json') as $tt) foreach ($tt as $t) $tags[$t] = ($tags[$t] ?? 0) + 1;
        arsort($tags);
        $reels = [];
        foreach (glob(reel_dir($u) . '/projects/*.json') ?: [] as $f) {
            $p = json_decode((string)@file_get_contents($f), true);
            if (!$p) continue;
            if (!empty($p['rendering']) && (empty($p['pid']) || !pid_alive($p['pid']))) { $p['rendering'] = 0; $p['phase'] = 'Stopped'; }
            unset($p['pid']);
            $p['clipCount'] = count($p['clips'] ?? []);
            unset($p['clips']);
            $reels[] = reel_with_urls($u, $p + ['clips' => []]);
        }
        usort($reels, function ($a, $b) { return ($b['updated'] ?? 0) <=> ($a['updated'] ?? 0); });
        json_out(['study' => (object)$j, 'videos' => count($idx), 'hours' => round($secs / 3600, 1), 'music' => count(reel_load($u, 'music.json')),
                  'tags' => (object)array_slice($tags, 0, 40, true), 'reels' => array_slice($reels, 0, 60), 'ffmpeg' => ffmpeg_bin() !== '']);
    case 'reel_study':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        reel_study_start($u, array_values(array_filter(array_map('clean_rel', param_list('paths')))));
        json_out(['ok' => true]);
    case 'reel_study_stop':
        $u = require_user();
        @touch(reel_dir($u) . '/stop');
        json_out(['ok' => true]);
    case 'reel_plan':
        // a description → a reel draft (not saved yet)
        $u = require_user();
        $desc = trim(param('desc'));
        if ($desc === '') fail('Describe the reel');
        $opt = ['len' => param('len'), 'mood' => param('mood'), 'format' => param('format')];
        $p = null; $why = '';
        try { $p = reel_plan($u, $desc, $opt); } catch (Exception $e) { $why = $e->getMessage(); }
        // with AI vision on: the AI reads the request and picks the moments; the word-matching plan is the fallback
        if (ai_ready() && param('ai', '1') !== '0') {
            if (!reel_load($u, 'index.json')) fail('Nothing studied yet: tap "Study my videos" first');
            $base = $p ?: ['id' => '', 'title' => ucfirst(trim(mb_substr($desc, 0, 40))), 'desc' => $desc, 'format' => $opt['format'] ?: '9:16', 'mood' => 'normal',
                'fit' => 'blur', 'fade' => true, 'clips' => [], 'music' => '', 'origVol' => 1.0, 'musicVol' => 0.0, 'titleText' => '', 'matched' => [], 'looked' => [], 'length' => (float)($opt['len'] ?: 30)];
            try { $p = reel_plan_ai($u, $desc, $opt, $base); }
            catch (Exception $e) { if ($p) $p['note'] = 'AI could not plan this one (' . $e->getMessage() . ') — picked by matching words instead.'; else fail('AI: ' . $e->getMessage()); }
        }
        if (!$p) fail($why ?: 'Nothing found');
        json_out(['reel' => reel_with_urls($u, $p)]);
    case 'ai_get':
        // AI vision settings (the key is never sent back, only whether it is set)
        $u = require_user();
        $c = ai_cfg();
        json_out(['on' => !empty($c['on']), 'hasKey' => $c['key'] !== '', 'keyEnd' => $c['key'] !== '' ? substr($c['key'], -4) : '', 'vision' => $c['vision'], 'planner' => $c['planner'],
                  'calls' => $c['calls'], 'in' => $c['in'], 'out' => $c['out'], 'admin' => !empty($u['admin'])]);
    case 'ai_set':
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $c = load_json('ai.json');
        $k = trim(param('key'));
        if ($k !== '') { if (!preg_match('/^sk-[A-Za-z0-9_\-]{20,}$/', $k)) fail('That does not look like an Anthropic API key (it starts with sk-)'); $c['key'] = $k; }
        if (param('forget') === '1') $c['key'] = '';
        $c['on'] = param('on') === '1';
        save_json('ai.json', $c);
        @chmod(SYS_DIR . '/ai.json', 0600);
        if ($k !== '' || param('test') === '1') {
            try { $t = ai_call([['type' => 'text', 'text' => 'Reply with the single word OK.']], 'Be brief.', ai_cfg()['vision'], 10); }
            catch (Exception $e) { fail('Saved, but the test failed: ' . $e->getMessage()); }
        }
        json_out(['ok' => true]);

    case 'reel_save':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $in = json_decode(param('reel'), true);
        if (!is_array($in)) fail('Bad reel');
        $id = preg_replace('/[^A-Za-z0-9_-]/', '', (string)($in['id'] ?? ''));
        $old = $id !== '' ? reel_load($u, "projects/$id.json") : [];
        if ($id === '' || !$old) { $id = b64url(random_bytes(6)); $old = ['created' => time()]; }
        if (!empty($old['rendering']) && !empty($old['pid']) && pid_alive($old['pid'])) fail('This reel is being made right now');
        $clips = [];
        foreach ((array)($in['clips'] ?? []) as $c) {
            $r = clean_rel((string)($c['rel'] ?? ''));
            if ($r === '' || resolve($u, $r) === null) continue;
            $clips[] = ['rel' => $r, 'start' => max(0, round((float)($c['start'] ?? 0), 2)), 'len' => max(0.5, min(60, round((float)($c['len'] ?? 3), 2))),
                        'speed' => max(0.25, min(4, (float)($c['speed'] ?? 1))), 'th' => preg_replace('/[^a-f0-9]/', '', (string)($c['th'] ?? '')),
                        'dur' => (float)($c['dur'] ?? 0), 'when' => (int)($c['when'] ?? 0)];
        }
        $p = array_merge($old, [
            'id' => $id, 'title' => mb_substr(trim((string)($in['title'] ?? '')) ?: 'Reel', 0, 60), 'desc' => mb_substr((string)($in['desc'] ?? ''), 0, 400),
            'format' => in_array($in['format'] ?? '', ['9:16', '16:9', '1:1'], true) ? $in['format'] : '9:16',
            'fit' => ($in['fit'] ?? '') === 'crop' ? 'crop' : 'blur', 'fade' => !empty($in['fade']), 'mood' => (string)($in['mood'] ?? 'normal'),
            'clips' => $clips, 'music' => clean_rel((string)($in['music'] ?? '')), 'musicStart' => max(0, (float)($in['musicStart'] ?? 0)),
            'origVol' => max(0, min(2, (float)($in['origVol'] ?? 1))), 'musicVol' => max(0, min(2, (float)($in['musicVol'] ?? 0.9))),
            'titleText' => mb_substr(trim((string)($in['titleText'] ?? '')), 0, 40), 'updated' => time()]);
        reel_put_project($u, $p);
        if (param('render') === '1') reel_render_start($u, $id);
        json_out(['ok' => true, 'reel' => reel_with_urls($u, reel_project($u, $id))]);
    case 'reel_get':
        $u = require_user();
        $p = reel_project($u, param('id'));
        if (!empty($p['rendering']) && (empty($p['pid']) || !pid_alive($p['pid']))) { $p['rendering'] = 0; $p['phase'] = 'Stopped'; }
        unset($p['pid']);
        json_out(['reel' => reel_with_urls($u, $p)]);
    case 'reel_render':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        reel_render_start($u, param('id'));
        json_out(['ok' => true]);
    case 'reel_stop':
        $u = require_user();
        @touch(reel_dir($u) . '/stop-' . preg_replace('/[^A-Za-z0-9_-]/', '', param('id')));
        json_out(['ok' => true]);
    case 'reel_seen':
        $u = require_user();
        $p = reel_project($u, param('id')); $p['seen'] = 1; reel_put_project($u, $p);
        json_out(['ok' => true]);
    case 'reel_delete':
        // removes the reel from the list; with file=1 also deletes the MP4 (the app asks first)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $p = reel_project($u, param('id'));
        if (param('file') === '1' && !empty($p['out'])) { $a = resolve($u, $p['out']); if ($a !== null && is_file($a)) @unlink($a); }
        @unlink(reel_dir($u) . '/projects/' . $p['id'] . '.json');
        json_out(['ok' => true]);
    case 'reel_thumb':
        $u = user_from_sig_or_token();
        $id = preg_replace('/[^a-f0-9]/', '', basename(param('path')));
        $f = reel_dir($u) . "/thumbs/$id.jpg";
        if ($id === '' || !is_file($f)) fail('Not found', 404);
        header('Cache-Control: private, max-age=604800');
        send_file($f, true);
    case 'reel_videos':
        // studied videos for "add a clip" (search by words / tags), newest first
        $u = require_user();
        $q = reel_words(param('q'));
        $mine = reel_load($u, 'tags.json');
        $out = [];
        $idx = reel_load($u, 'index.json');
        uasort($idx, function ($a, $b) { return ($b['created'] ?: $b['mtime']) <=> ($a['created'] ?: $a['mtime']); });
        foreach ($idx as $rel => $v) {
            $words = array_merge($v['tags'] ?? [], $mine[$rel] ?? [], reel_words(basename($rel)));
            $ok = true;
            foreach ($q as $w) { $hit = false; foreach ($words as $t) if (strpos($t, $w) === 0) { $hit = true; break; } if (!$hit) { $ok = false; break; } }
            if (!$ok) continue;
            $segs = [];
            foreach ($v['segs'] ?? [] as $s) if (!empty($s['th'])) $segs[] = ['s' => $s['s'], 'e' => $s['e'], 'th' => $s['th'], 'thumb' => signed_url($u, 'reelthumb/' . $s['th'], 'reel_thumb', 24)];
            $out[] = ['rel' => $rel, 'name' => basename($rel), 'dur' => $v['dur'], 'when' => $v['created'] ?: $v['mtime'], 'tags' => array_values(array_unique(array_merge($v['tags'] ?? [], $mine[$rel] ?? []))),
                      'w' => $v['w'], 'h' => $v['h'], 'segs' => $segs, 'thumb' => $segs ? $segs[0]['thumb'] : signed_url($u, $rel, 'thumb')];
            if (count($out) >= 80) break;
        }
        json_out(['videos' => $out]);
    case 'reel_music':
        $u = require_user();
        $out = [];
        foreach (reel_load($u, 'music.json') as $rel => $m) $out[] = ['rel' => $rel, 'name' => $m['name'], 'size' => $m['size'], 'url' => signed_url($u, $rel, 'download')];
        usort($out, function ($a, $b) { return strcasecmp($a['name'], $b['name']); });
        json_out(['music' => $out]);
    case 'reel_tag':
        // your own words for a video (or a whole folder: path ending in "/"), used when you describe a reel
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $rel = clean_rel(param('path')) . (substr(param('path'), -1) === '/' ? '/' : '');
        $tags = array_values(array_unique(array_filter(array_map(function ($t) { return mb_strtolower(trim($t)); }, param_list('tags')), function ($t) { return $t !== '' && mb_strlen($t) <= 30; })));
        $all = reel_load($u, 'tags.json');
        if ($tags) $all[$rel] = $tags; else unset($all[$rel]);
        reel_save($u, 'tags.json', $all);
        json_out(['ok' => true]);

    // ---- Google Takeout (Google Photos export) import ----
    case 'takeout_scan':
        // what is in a folder: Takeout archives and/or an unpacked "Google Photos" folder; suggested target
        $u = require_user();
        $rel = clean_rel(param('path'));
        $abs = resolve($u, $rel);
        if ($abs === null || !is_dir($abs)) fail('Folder not found', 404);
        $arch = []; $bytes = 0;
        foreach (@scandir($abs) ?: [] as $f) if (preg_match('/\.(zip|tgz|tar\.gz|tar)$/i', $f) && is_file("$abs/$f")) { $arch[] = $f; $bytes += fsize("$abs/$f"); }
        list($dn) = split_rel($rel);
        json_out(['archives' => $arch, 'bytes' => $bytes, 'unpacked' => to_photos_dir($abs) !== null, 'target' => "$dn/Google Photos (from Google)"]);
    case 'takeout_suggest':
        // where Takeout archives usually are after "Google Drive import": <drive>/<folder>/My Drive/Takeout
        $u = require_user();
        $g = gd_job();
        $cand = [];
        if (!empty($g['drive'])) $cand[] = clean_rel($g['drive'] . '/' . ($g['folder'] ?? 'Google Drive') . '/My Drive/Takeout');
        foreach (user_drives($u) as $n => $d) if (empty($d['usb'])) $cand[] = "$n/Google Drive/My Drive/Takeout";
        foreach ($cand as $c) { $a = resolve($u, $c); if ($a !== null && is_dir($a)) json_out(['path' => $c]); }
        json_out(['path' => '']);
    case 'takeout_start':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        to_start($u, param('source'), param('target'), param('skipPhone') !== '0');
        json_out(['ok' => true]);
    case 'takeout_status':
        require_user();
        json_out(to_status());
    case 'takeout_stop':
        require_user();
        @touch(to_dir() . '/stop');
        json_out(['ok' => true]);

    case 'disks':
        // Every disk except the system disk (for "keep as drive" / format)
        require_admin();
        list(, $o) = root_run('picloud-automount', ['list']);
        $d = json_decode($o, true);
        if (!is_array($d)) fail('Disk tools not installed yet. On the server run: sudo bash pi-setup/install.sh', 500);
        json_out(['disks' => $d]);
    case 'disk_keep':
        // Turn a plugged-in disk into a permanent drive (mounted at every start, keeps its name)
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $usb = null;
        foreach (all_drives() as $d) if ($d['name'] === param('name') && !empty($d['usb'])) $usb = $d;
        if (!$usb) fail('USB disk not found', 404);
        $name = trim(param('newname'));
        if (!preg_match('/^[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}$/', $name)) fail('Drive name: letters, numbers, space . _ - (max 40)');
        $drives = stored_drives();
        foreach ($drives as $d) if (strcasecmp($d['name'], $name) === 0) fail('A drive with that name already exists');
        list($rc, $out) = root_run('picloud-automount', ['keep', $usb['path'], str_replace(' ', '-', $name)]); $o = explode("\n", trim($out));
        $tgt = trim((string)end($o));
        if ($rc !== 0 || strpos($tgt, '/mnt/') !== 0) fail('Could not keep the disk: ' . trim(implode(' ', $o)), 500);
        $drives[] = ['name' => $name, 'path' => $tgt, 'backup' => false];
        save_drives($drives);
        json_out(['ok' => true, 'path' => $tgt]);
    // ================= iPhone: web app uploads + Shortcuts automation =================
    case 'ios_keys':
        $u = require_user();
        $out = [];
        foreach ($u['upkeys'] ?? [] as $kh => $k) $out[] = ['id' => substr($kh, 0, 10), 'device' => $k['device'] ?? '', 'created' => $k['created'] ?? 0, 'last' => $k['last'] ?? 0, 'count' => $k['count'] ?? 0];
        $why = '';
        json_out(['keys' => $out, 'drive' => backup_drive_of($u, $why), 'why' => $why, 'lan' => 'http://' . (explode(' ', trim((string)@shell_exec('hostname -I 2>/dev/null')))[0] ?: ($_SERVER['SERVER_ADDR'] ?? '')) . ':4046',
                  'pub' => 'https://' . ($_SERVER['HTTP_HOST'] ?? '')]);
    case 'ios_key_new':
        // an upload-only key for the iPhone Shortcut (shown once; the phone never needs the password)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $dev = trim(preg_replace('/[\/\\\\\x00-\x1f]/', '-', (string)param('device'))) ?: 'iPhone';
        $key = 'pc_' . bin2hex(random_bytes(20));
        $users = load_users();
        $users[$u['name']]['upkeys'][hash('sha256', $key)] = ['device' => mb_substr($dev, 0, 40), 'created' => time()];
        save_json('users.json', $users);
        json_out(['key' => $key, 'device' => $dev]);
    case 'ios_key_del':
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $users = load_users(); $id = (string)param('id');
        foreach (array_keys($users[$u['name']]['upkeys'] ?? []) as $kh) if ($id !== '' && strpos($kh, $id) === 0) unset($users[$u['name']]['upkeys'][$kh]);
        save_json('users.json', $users);
        json_out(['ok' => true]);
    case 'ios_have':
        // already backed up? (name + size, any month folder of this device) — the Shortcut skips it then
        $u = ios_key_user(param('key') ?: ($_SERVER['HTTP_X_PICLOUD_KEY'] ?? ''));
        if (!$u) { $u = require_user(); $u['_dev'] = param('device') ?: 'iPhone'; }
        $dn = backup_drive_of($u); $name = clean_name(param('name')); $size = (float)param('size');
        $have = false;
        if ($dn !== null && $name !== '') {
            $base = abs_path($u, $dn . '/Camera Backup/' . $u['_dev']);
            foreach (glob($base . '/*/*/' . str_replace(['*', '?', '['], ['\*', '\?', '\['], $name)) ?: [] as $f) if (!$size || fsize($f) == $size) { $have = true; break; }
        }
        if (param('plain') === '1') { header('Content-Type: text/plain'); echo $have ? 'yes' : 'no'; exit; }
        json_out(['have' => $have]);
    case 'ios_put':
        // one photo / video from the iPhone Shortcut: the file is the request body (PUT or POST), the key in the address
        $u = ios_key_user(param('key') ?: ($_SERVER['HTTP_X_PICLOUD_KEY'] ?? ''));
        if (!$u) fail('Upload key not valid — make a new one in the iPhone page', 401);
        @set_time_limit(0);
        $tmp = SYS_DIR . '/tmp/ios-' . bin2hex(random_bytes(6));
        if (!is_dir(dirname($tmp))) @mkdir(dirname($tmp), 0770, true);
        if (!empty($_FILES['file']['tmp_name']) && is_uploaded_file($_FILES['file']['tmp_name'])) {   // sent as a form
            move_uploaded_file($_FILES['file']['tmp_name'], $tmp);
            $name = param('name') ?: $_FILES['file']['name'];
        } else {
            $in = fopen('php://input', 'rb'); $out = fopen($tmp, 'wb');
            stream_copy_to_stream($in, $out); fclose($in); fclose($out);
            $name = param('name');
        }
        if (!is_file($tmp) || fsize($tmp) == 0) { @unlink($tmp); fail('Empty file', 400); }
        list($st, $rel) = ios_file_in($u, $tmp, $name, $u['_dev'], (string)param('date'));
        if (param('album') !== '') album_add_named($u, param('album'), $rel);
        $users = load_users(); $k = &$users[$u['name']]['upkeys'][$u['_kh']];
        $k['last'] = time(); $k['count'] = ($k['count'] ?? 0) + ($st === 'saved' ? 1 : 0); unset($k);
        save_json('users.json', $users);
        if (param('plain') === '1') { header('Content-Type: text/plain'); echo $st; exit; }
        json_out(['ok' => true, 'status' => $st, 'path' => $rel]);
    case 'ios_place':
        // the iPhone web app uploaded a file (chunked) into a staging folder: file it by the date it was taken
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $src = abs_path($u, clean_rel(param('path')));
        if (!is_file($src) || strpos(clean_rel(param('path')), '/Camera Backup/.incoming/') === false) fail('Not found', 404);
        list($st, $rel) = ios_file_in($u, $src, basename($src), (string)param('device'), (string)param('date'));
        if (param('album') !== '') album_add_named($u, param('album'), $rel);
        json_out(['ok' => true, 'status' => $st, 'path' => $rel]);

    case 'top':
        // the programs using the processor / memory right now, grouped (Immich, Jellyfin, Pi Cloud jobs …)
        require_admin();
        json_out(proc_top());
    case 'disk_release':
        // a fixed drive's disk that Pi Cloud no longer uses → stop mounting it at start-up, so it can be formatted
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $dev = param('dev');
        if (!preg_match('/^[a-z0-9]+$/', $dev)) fail('Bad disk name');
        list(, $o) = root_run('picloud-automount', ['list']);
        $mounts = [];
        foreach (json_decode($o, true) ?: [] as $d) foreach ($d['parts'] as $p)
            if (($d['name'] === $dev || $p['name'] === $dev || strpos($p['name'], $dev) === 0) && !empty($p['fixed']) && $p['mount'] !== '') $mounts[] = rtrim($p['mount'], '/');
        // still a Pi Cloud drive? then it must be removed (or moved) first
        foreach (stored_drives() as $sd) {
            $sp = rtrim($sd['path'], '/');
            foreach ($mounts as $m) if ($sp === $m || strpos($sp . '/', $m . '/') === 0)
                fail('Still the Pi Cloud drive "' . $sd['name'] . '" (' . $sp . '). Remove that drive first (Server → Drives) — its files stay on the disk.');
        }
        list($rc, $out) = root_run('picloud-automount', ['release-dev', $dev], 120);
        if ($rc !== 0) fail('Could not release the disk: ' . trim($out), 500);
        json_out(['ok' => true]);
    case 'disk_format':
        // ERASES a disk or partition (never the system disk or a fixed drive). The app asks to type the disk name first.
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $dev = param('dev'); $fs = param('fs') === 'exfat' ? 'exfat' : 'ext4';
        if (!preg_match('/^[a-z0-9]+$/', $dev)) fail('Bad disk name');
        if (param('confirm') !== $dev) fail('Type the disk name to confirm');
        @set_time_limit(900); @ignore_user_abort(true);
        list($rc, $out) = root_run('picloud-automount', ['format', $dev, $fs, param('label')], 880); $o = explode("\n", trim($out));
        if ($rc !== 0) fail('Format failed: ' . trim(implode(' ', $o)), 500);
        json_out(['ok' => true, 'mount' => trim((string)end($o))]);

    case 'net_status':
        // Network settings (admin): interfaces, addresses, fixed / automatic
        require_admin();
        list(, $raw) = root_run('picloud-net', ['show']);
        $j = json_decode($raw, true);
        if (!is_array($j)) fail(is_file('/usr/local/bin/picloud-net')
            ? 'Network helper error: ' . substr(trim($raw), 0, 300)
            : 'Network tools not installed yet. On the server run: cd ~/pi-cloud && git pull && sudo bash pi-setup/install.sh', 500);
        json_out($j);
    case 'net_set':
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $mode = param('mode') === 'static' ? 'static' : 'dhcp';
        list($rc, $out) = root_run('picloud-net', ['set', param('iface'), $mode, param('ip')]); $o = explode("\n", trim($out));
        if ($rc !== 0) fail(trim(implode(' ', $o)) ?: 'Could not change the network', 400);
        json_out(['ok' => true, 'seconds' => 120]);
    case 'net_wifi':
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        list($rc, $out) = root_run('picloud-net', ['wifi', param('on') === '1' ? 'on' : 'off']);
        if ($rc !== 0) fail(trim($out) ?: 'Could not change Wi-Fi', 400);
        json_out(['ok' => true]);
    case 'net_confirm':
        require_admin();
        list($rc) = root_run('picloud-net', ['confirm']);
        json_out(['ok' => $rc === 0]);

    case 'drive_eject':
        // Safely unmount an auto-mounted USB / extra disk so it can be unplugged
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $name = param('name'); $dir = null;
        foreach (all_drives() as $d) if ($d['name'] === $name && !empty($d['usb'])) $dir = $d['path'];
        if ($dir === null) fail('Only plugged-in USB disks can be ejected', 400);
        list($rc, $out) = root_run('picloud-automount', ['eject', $dir]); $o = explode("\n", trim($out));
        if ($rc !== 0) fail('Could not eject: ' . trim(implode(' ', $o)) . ' (close any open files and try again)', 500);
        tv_sync_dlna();
        json_out(['ok' => true]);

    case 'drive_save':
        require_admin();
        $orig = param('orig');
        $name = trim(param('name'));
        if (!preg_match('/^[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}$/', $name)) fail('Drive name: letters, numbers, space . _ - (max 40)');
        $dir = rtrim(norm_abs(param('dir')), '/');
        $backup = param('backup') === '1' || param('backup') === 'true';
        $drives = stored_drives();
        $idx = -1;
        foreach ($drives as $i => $d) {
            if ($orig !== '' && $d['name'] === $orig) $idx = $i;
            elseif (strcasecmp($d['name'], $name) === 0) fail('A drive with that name already exists');
            elseif (rtrim($d['path'], '/') === $dir) fail('That folder is already the drive "' . $d['name'] . '"');
        }
        if ($orig !== '' && $idx < 0) fail('Drive not found', 404);
        $samePath = $idx >= 0 && rtrim($drives[$idx]['path'], '/') === $dir;
        if (!$samePath) prepare_folder($dir);
        $rec = ['name' => $name, 'path' => $dir, 'backup' => $backup];
        if ($idx >= 0) $drives[$idx] = $rec; else $drives[] = $rec;
        if ($backup) foreach ($drives as $i => $d) if ($d['name'] !== $name) $drives[$i]['backup'] = false;
        $hasBackup = false; foreach ($drives as $d) if (!empty($d['backup'])) $hasBackup = true;
        if (!$hasBackup) $drives[0]['backup'] = true;
        save_drives($drives);
        if ($orig !== '' && $orig !== $name) { // keep user access lists in step
            $users = load_users();
            foreach ($users as $n => $x) if (!empty($x['drives'])) {
                $users[$n]['drives'] = array_map(function ($d) use ($orig, $name) { return $d === $orig ? $name : $d; }, $x['drives']);
            }
            save_json('users.json', $users); smb_refresh();
        }
        json_out(['ok' => true]);

    case 'drive_delete':
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $name = param('name');
        $drives = stored_drives();
        if (count($drives) <= 1) fail('Cannot remove the last drive');
        $keep = []; $wasBackup = false;
        foreach ($drives as $d) { if ($d['name'] === $name) { $wasBackup = !empty($d['backup']); continue; } $keep[] = $d; }
        if (count($keep) === count($drives)) fail('Drive not found', 404);
        if ($wasBackup) $keep[0]['backup'] = true;
        save_drives($keep);
        json_out(['ok' => true]); // files on disk are kept

    // ================= Admin: users =================
    case 'users_list':
        require_admin();
        $out = [];
        foreach (load_users() as $n => $x) {
            $out[] = ['name' => $n, 'home' => isset($x['home']) ? $x['home'] : '', 'admin' => !empty($x['admin']),
                      'drives' => !empty($x['drives']) ? $x['drives'] : [], 'photos' => $x['photos'] ?? 'album'];
        }
        json_out(['users' => $out]);

    case 'user_save':
        $me = require_admin();
        $name = trim(param('name'));
        if (!preg_match('/^[A-Za-z0-9._-]{2,32}$/', $name)) fail('Username: 2-32 letters, numbers, . _ -');
        $users = load_users();
        $isNew = !isset($users[$name]);
        $pass = param('pass');
        if ($isNew && strlen($pass) < 6) fail('Password must be at least 6 characters');
        if ($pass !== '' && strlen($pass) < 6) fail('Password must be at least 6 characters');
        $x = $isNew ? [] : $users[$name];
        if ($pass !== '') { $x['hash'] = password_hash($pass, PASSWORD_DEFAULT); $x['gen'] = bin2hex(random_bytes(6)); }
        $x['home'] = clean_rel(param('home'));
        if ($x['home'] === '' && !(param('admin') === '1' || param('admin') === 'true')) $x['home'] = $name;   // own folder, always
        $dl = param_list('drives');
        $names = array_map(function ($d) { return $d['name']; }, all_drives());
        $x['drives'] = array_values(array_filter($dl, function ($d) use ($names) { return in_array($d, $names, true); }));
        // their phone's photos in the admins' Photos: as an album (default) / in the timeline / not at all
        if (in_array(param('photos'), ['album', 'timeline', 'hidden'], true)) { $x['photos'] = param('photos'); @touch(SYS_DIR . '/autoalbums/.stale'); }
        $adm = param('admin') === '1' || param('admin') === 'true';
        if ($name === $me['name'] && !$adm) fail('You cannot remove your own admin rights');
        $x['admin'] = $adm;
        $users[$name] = $x;
        save_json('users.json', $users); smb_refresh();
        json_out(['ok' => true]);

    case 'user_delete':
        $me = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $name = param('name');
        if ($name === $me['name']) fail('You cannot delete yourself');
        $users = load_users();
        unset($users[$name]);
        save_json('users.json', $users); smb_refresh();
        json_out(['ok' => true]); // their files are kept

    // ================= TV (Firestick) =================
    case 'tv_list':
        $u = require_user();
        json_out(['items' => tv_items($u), 'pin' => !empty($u['tvpin']), 'dlna' => is_dir(DLNA_DIR) && is_writable(DLNA_DIR)]);

    case 'tv_add':
        $u = require_user();
        $list = tv_list_for($u);
        $n = 0;
        foreach (param_list('paths') as $p) {
            $rel = clean_rel($p);
            $f = resolve($u, $rel);
            if ($f !== null && is_file($f) && media_kind($f) === 'video' && !in_array($rel, $list, true)) { $list[] = $rel; $n++; }
        }
        tv_save_for($u, $list);
        tv_sync_dlna();
        json_out(['ok' => true, 'added' => $n, 'total' => count($list)]);

    case 'tv_remove':
        $u = require_user();
        $rm = array_map('clean_rel', param_list('paths'));
        tv_save_for($u, array_values(array_filter(tv_list_for($u), function ($p) use ($rm) { return !in_array($p, $rm, true); })));
        tv_sync_dlna();
        json_out(['ok' => true]);

    case 'tv_pin':
        $u = require_user();
        $pin = param('pin');
        if (!preg_match('/^\d{4,8}$/', $pin)) fail('TV PIN must be 4 to 8 digits');
        $users = load_users();
        $users[$u['name']]['tvpin'] = password_hash($pin, PASSWORD_DEFAULT);
        $users[$u['name']]['tvgen'] = bin2hex(random_bytes(6)); // signs out TVs using the old PIN
        save_json('users.json', $users); smb_refresh();
        json_out(['ok' => true]);

    case 'tv_login':
        $ip = client_ip();
        if (login_fails($ip) >= MAX_LOGIN_FAILS) fail('Too many tries. Wait 15 minutes.', 429);
        $name = trim(param('user'));
        $users = load_users();
        if (!isset($users[$name]) || empty($users[$name]['tvpin']) || !password_verify(param('pin'), $users[$name]['tvpin'])) {
            add_login_fail($ip);
            fail('Wrong name or TV PIN (set the PIN in the Pi Cloud app first)', 401);
        }
        json_out(['token' => make_token($name, time() + 365 * 86400, true), 'user' => $name]);

    case 'tv_items':
        $u = require_tv_user();
        json_out(['user' => $u['name'], 'items' => tv_items($u), 'version' => APP_VERSION]);

    case 'tv_m3u':
        $u = require_tv_user();
        $base = (isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off' || (isset($_SERVER['HTTP_X_FORWARDED_PROTO']) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https') || (isset($_SERVER['HTTP_CF_VISITOR']) && strpos($_SERVER['HTTP_CF_VISITOR'], 'https') !== false) ? 'https' : 'http')
            . '://' . $_SERVER['HTTP_HOST'] . rtrim(dirname($_SERVER['SCRIPT_NAME']), '/') . '/';
        header('Content-Type: audio/x-mpegurl; charset=utf-8');
        header('Content-Disposition: inline; filename="PiCloud-TV.m3u"');
        echo "#EXTM3U\n";
        foreach (tv_items($u) as $it) echo '#EXTINF:-1,' . str_replace(["\n", ","], ' ', $it['name']) . "\n" . $base . $it['url'] . "\n";
        exit;

    // ================= No-duplicate uploads =================
    case 'exists_fp':
        // Body JSON {fps:[...]} -> {found:{fp: "Drive/path"}} for files already on the server
        $u = require_user();
        $found = [];
        foreach (array_slice(param_list('fps'), 0, 500) as $fp) {
            $fp = (string)$fp;
            foreach (fp_get($fp) as $abs) { $rel = abs_to_rel($u, $abs); if ($rel !== null) { $found[$fp] = $rel; break; } }
        }
        json_out(['found' => (object)$found]);

    // ================= Duplicate finder =================
    case 'duplicates':
        $u = require_user();
        @set_time_limit(0);
        $rel = clean_rel(param('path'));
        $roots = [];
        if ($rel === '') { foreach (user_drives($u) as $dn => $d) $roots[$dn] = drive_root($u, $d); }
        else $roots[$rel] = abs_path($u, $rel);
        $start = microtime(true); $partial = false;
        $bySize = []; $files = 0;
        foreach ($roots as $baseRel => $base) {
            if (!is_dir($base)) continue;
            $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($base, FilesystemIterator::SKIP_DOTS),
                RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
            foreach ($it as $f) {
                if (!$f->isFile()) continue;
                $sz = PHP_INT_SIZE >= 8 ? $f->getSize() : fsize($f->getPathname());
                if ($sz < 1) continue;
                $bySize[nstr($sz)][] = $f->getPathname();
                $files++;
                if (microtime(true) - $start > 40) { $partial = true; break 2; }
            }
        }
        $groups = [];
        foreach ($bySize as $size => $list) {
            if (count($list) < 2) continue;
            if (microtime(true) - $start > 80) { $partial = true; break; } // stay under Cloudflare's 100 s limit
            $byFp = [];
            foreach ($list as $abs) { $fp = file_fp($abs); if ($fp) { $byFp[$fp][] = $abs; fp_put($abs, $fp); } }
            foreach ($byFp as $fp => $same) {
                if (count($same) < 2) continue;
                $g = [];
                foreach ($same as $abs) {
                    $r = abs_to_rel($u, $abs); if ($r === null) continue;
                    $it2 = item_info($abs, basename($abs), dirname($r));
                    $g[] = $it2;
                }
                usort($g, function ($a, $b) { return $a['mtime'] - $b['mtime'] ?: strcmp($a['path'], $b['path']); });
                if (count($g) > 1) $groups[] = ['fp' => $fp, 'size' => (float)$size, 'wasted' => (float)$size * (count($g) - 1), 'files' => add_urls($u, $g)];
            }
        }
        usort($groups, function ($a, $b) { return $b['wasted'] <=> $a['wasted']; });
        $wasted = 0; foreach ($groups as $g) $wasted += $g['wasted'];
        json_out(['path' => $rel, 'scanned' => $files, 'groups' => array_slice($groups, 0, 500), 'wasted' => $wasted,
                  'partial' => $partial, 'seconds' => round(microtime(true) - $start, 1)]);

    // ================= Photos timeline =================
    case 'media':
        $u = require_user();
        $rel = clean_rel(param('path'));
        $offset = max(0, (int)param('offset')); $limit = min(300, max(1, (int)param('limit') ?: 120));
        $want = param('kind'); // '' = all, 'image' = photos only, 'video' = videos only
        $search = media_search_parse($u, param('q')); // null = no search
        $roots = [];
        $devWant = param('device'); $devCount = [];
        $catWant = param('cat'); $catCount = ['camera' => 0, 'screenshot' => 0, 'received' => 0, 'other' => 0];
        $from = (int)param('from'); $to = (int)param('to');   // date taken range (unix seconds), 0 = open
        $brandWant = param('brand');                            // Apple, Samsung … (every model)
        $placeWant = mb_strtolower(param('place'));             // a town, state or country
        $wantFacets = param('facets') === '1' && $offset === 0;
        $fac = ['years' => [], 'devices' => [], 'places' => []];
        $plc = ($placeWant !== '' || $wantFacets) ? places_load($u) : [];
        if ($rel === '*backups') {
            // the photo library: every phone's backup, camera imports, phone folders found on the drives, folders added to Photos
            $roots = photo_roots($u);
            $rel = '';
        } elseif ($rel === '') {
            // a search looks on every drive — or only the drives picked for Photos (Photo folders → Drives), unless "All drives" is asked
            $only = param('every') === '1' ? [] : photo_drives($u);
            foreach (user_drives($u) as $dn => $d) if (!drive_unmounted($d) && (!$only || in_array($dn, $only, true))) $roots[$dn] = drive_root($u, $d);
        }
        else $roots[$rel] = abs_path($u, $rel);
        $all = []; $seen = [];
        $ud = user_drives($u); $idxs = []; $dirty = []; $budget = 400; $unsure = 0;
        foreach ($roots as $baseRel => $base) {
            if (!is_dir($base)) continue;
            // date-taken index of the drive this folder is on
            $dn = explode('/', $baseRel)[0]; $dp = isset($ud[$dn]) ? $ud[$dn]['path'] : null;
            if ($dp !== null && !isset($idxs[$dp])) { $tf = taken_file($dp); $idxs[$dp] = is_file($tf) ? (json_decode((string)file_get_contents($tf), true) ?: []) : []; $dirty[$dp] = false; }
            $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($base, FilesystemIterator::SKIP_DOTS),
                RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
            foreach ($it as $f) {
                if (!$f->isFile()) continue;
                $mk = media_kind($f->getFilename());
                if ($mk === '') continue;
                // 360 tab: Insta360 files (.insv / .insp) and anything in a folder named like "360"; kept out of Photos / Videos
                $is360 = is_360($baseRel . substr($f->getPathname(), strlen($base)));
                if ($want === '360' ? !$is360 : (($want !== '' && $mk !== $want) || ($want !== '' && $is360))) continue;
                if ($search !== null && !media_search_match($search, $baseRel . substr($f->getPathname(), strlen($base)), $mk, $f->getMTime())) continue;
                $pn = $f->getPathname(); $mt = $f->getMTime();
                if (strpos($pn, '/Duplicates (review)/') !== false) continue;   // extra copies waiting for review
                $dev = '';
                if ($dp !== null && strpos($pn, $dp) === 0) {
                    $ir = substr($pn, strlen($dp));
                    $tk = taken_lookup($idxs[$dp], $pn, $ir, $mt, $f->getSize(), $dirty[$dp], $budget);
                    if (empty($idxs[$dp][$ir][3]) || !array_key_exists(4, $idxs[$dp][$ir])) $unsure++;
                    $dev = (string)($idxs[$dp][$ir][4] ?? media_device_from_path($ir));
                } else $tk = media_date($pn, $mt);
                if ($dev === '') $dev = 'Unknown';
                // the same photo in two folders / drives (same name, size and time taken): show it once
                $dk = $tk . '|' . $f->getSize() . '|' . strtolower($f->getFilename());
                if (isset($seen[$dk])) continue;
                $seen[$dk] = 1;
                $rrel = $baseRel . substr($pn, strlen($base));
                $cat = media_category($rrel, $dev);
                if ($wantFacets && ($catWant === '' || $cat === $catWant)) {
                    // the side browser: year → month → day, brand → model, country → state → town (before the date / phone / place filters)
                    $y = date('Y', $tk); $mo = date('Y-m', $tk); $dy = date('Y-m-d', $tk);
                    $fac['years'][$y]['n'] = ($fac['years'][$y]['n'] ?? 0) + 1;
                    $fac['years'][$y]['m'][$mo]['n'] = ($fac['years'][$y]['m'][$mo]['n'] ?? 0) + 1;
                    $fac['years'][$y]['m'][$mo]['d'][$dy] = ($fac['years'][$y]['m'][$mo]['d'][$dy] ?? 0) + 1;
                    $br = device_brand($dev);
                    $fac['devices'][$br]['n'] = ($fac['devices'][$br]['n'] ?? 0) + 1;
                    $fac['devices'][$br]['m'][$dev] = ($fac['devices'][$br]['m'][$dev] ?? 0) + 1;
                    $px = $plc[$rrel] ?? null;
                    if ($px && count($px) >= 6) $px = array_map(function ($v) { return is_string($v) ? trim($v) : $v; }, $px);
                    if ($px && count($px) >= 6 && $px[5] !== '') {
                        $fac['places'][$px[5]]['n'] = ($fac['places'][$px[5]]['n'] ?? 0) + 1;
                        $st = $px[4] !== '' ? $px[4] : $px[5];
                        $fac['places'][$px[5]]['s'][$st]['n'] = ($fac['places'][$px[5]]['s'][$st]['n'] ?? 0) + 1;
                        if ($px[3] !== '') $fac['places'][$px[5]]['s'][$st]['t'][$px[3]] = ($fac['places'][$px[5]]['s'][$st]['t'][$px[3]] ?? 0) + 1;
                    }
                }
                if (($from && $tk < $from) || ($to && $tk > $to)) continue;
                if ($placeWant !== '') {
                    $px = $plc[$rrel] ?? null;
                    if (!$px || count($px) < 6 || !in_array($placeWant, [mb_strtolower(trim($px[3])), mb_strtolower(trim($px[4])), mb_strtolower(trim($px[5]))], true)) continue;
                }
                if ($brandWant !== '' && device_brand($dev) !== $brandWant) continue;
                $catCount[$cat]++;
                if ($catWant !== '' && $cat !== $catWant) continue;
                $devCount[$dev] = ($devCount[$dev] ?? 0) + 1;
                if ($devWant !== '' && $dev !== $devWant) continue;
                $all[] = [$tk, $pn, $baseRel, $base, $dev];
                if (count($all) >= 200000) break 2;
            }
        }
        foreach ($dirty as $dp => $d) if ($d) @file_put_contents(taken_file($dp), json_encode($idxs[$dp]), LOCK_EX);
        // videos / unknown dates: taken.php reads them in the background (at most every 10 minutes)
        if ($unsure > 0 && @filemtime(taken_dir() . '/kick') < time() - 600) {
            @touch(taken_dir() . '/kick');
            shell_exec('setsid nohup nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/taken.php') . ' > /dev/null 2>&1 < /dev/null &');
        }
        usort($all, function ($a, $b) { return $b[0] <=> $a[0] ?: strcmp($b[1], $a[1]); });
        $page = [];
        foreach (array_slice($all, $offset, $limit) as $x) {
            $r = $x[2] . substr($x[1], strlen($x[3]));
            $page[] = item_info($x[1], basename($x[1]), dirname($r)) + ['taken' => $x[0], 'device' => $x[4]];
        }
        arsort($devCount);
        $out = ['path' => $rel, 'total' => count($all), 'offset' => $offset, 'items' => add_urls($u, $page), 'devices' => $devCount, 'cats' => $catCount];
        if ($wantFacets) {
            krsort($fac['years']);
            foreach ($fac['years'] as &$yy) { krsort($yy['m']); foreach ($yy['m'] as &$mm) krsort($mm['d']); unset($mm); } unset($yy);
            uasort($fac['devices'], function ($a, $b) { return $b['n'] <=> $a['n']; });
            foreach ($fac['devices'] as &$bb) arsort($bb['m']); unset($bb);
            uasort($fac['places'], function ($a, $b) { return $b['n'] <=> $a['n']; });
            $towns = [];
            foreach ($fac['places'] as &$cc) { uasort($cc['s'], function ($a, $b) { return $b['n'] <=> $a['n']; }); foreach ($cc['s'] as &$ss) { arsort($ss['t']); foreach ($ss['t'] as $t => $_) $towns[] = $t; } unset($ss); } unset($cc);
            $out['facets'] = $fac;
            $out['aka'] = (object)array_filter(geo_aka(array_values(array_unique($towns))));   // other names, so "Trivandrum" finds Thiruvananthapuram
        }
        json_out($out);

    case 'organize_backup':
        // Camera Backup/<phone>/<YYYY-MM>/file  ->  Camera Backup/<phone>/<Photos|Videos>/<YYYY-MM>/file
        $u = require_user();
        $rel = clean_rel(param('path')); // e.g. "Disk 03/Camera Backup"
        $base = abs_path($u, $rel);
        if (!is_dir($base)) fail('Folder not found', 404);
        @set_time_limit(0);
        $moved = 0; $skipped = 0;
        foreach (scandir($base) as $phone) {
            if ($phone[0] === '.' || !is_dir("$base/$phone")) continue;
            foreach (scandir("$base/$phone") as $month) {
                if (!preg_match('/^\d{4}-\d{2}$/', $month) || !is_dir("$base/$phone/$month")) continue;
                foreach (scandir("$base/$phone/$month") as $f) {
                    $src = "$base/$phone/$month/$f";
                    if (!is_file($src)) continue;
                    $k = media_kind($f);
                    if ($k === '') { $skipped++; continue; }
                    $dir = "$base/$phone/" . ($k === 'video' ? 'Videos' : 'Photos') . "/$month";
                    if (!is_dir($dir)) @mkdir($dir, 0775, true);
                    $dst = "$dir/$f";
                    if (is_file($dst) && fsize($dst) == fsize($src)) { @unlink($src); $moved++; continue; } // same file already there
                    $dst = unique_path($dst);
                    if (@rename($src, $dst)) { fp_put($dst); $moved++; }
                }
                @rmdir("$base/$phone/$month"); // only removes it if now empty
            }
        }
        json_out(['ok' => true, 'moved' => $moved, 'skipped' => $skipped]);

    case 'sort_albums':
        // Move already backed-up photos into album folders.
        // Body JSON: {base: "Main/Camera Backup/My Phone", dry: 0|1,
        //             items: [{name, size (optional), month: "YYYY-MM", kind: "Photos|Videos", to: "Screenshots"}]}
        // Looks for each file in  base/<kind>/<month>/name  then  base/<month>/name  (older layout); same size only.
        // Moves it to  base/<to>/<month>/name.  Nothing is deleted; a different file with the same name gets a new name.
        // dry=1 only counts what would move.  -> {found, moved, missing, already, byAlbum: {to: found}}
        $u = require_user();
        $baseRel = clean_rel(param('base'));
        $base = abs_path($u, $baseRel);
        if (!is_dir($base)) fail('Backup folder not found', 404);
        $dry = param('dry') === '1';
        @set_time_limit(0); ignore_user_abort(true);
        $r = ['found' => 0, 'moved' => 0, 'missing' => 0, 'already' => 0, 'byAlbum' => [], 'foundIdx' => []];
        $idx = -1;
        $t0 = microtime(true); $bytes = 0;
        foreach (param_list('items') as $it) {
            $idx++;
            if (!is_array($it) || empty($it['name']) || empty($it['to'])) continue;
            $name = clean_name((string)$it['name']);
            $to = clean_name((string)$it['to']);
            $month = preg_match('/^\d{4}-\d{2}$/', (string)($it['month'] ?? '')) ? $it['month'] : '';
            $kind = in_array($it['kind'] ?? '', ['Photos', 'Videos'], true) ? $it['kind'] : 'Photos';
            $size = isset($it['size']) ? (float)$it['size'] : -1;
            if ($name === '' || $to === '' || $month === '') continue;
            $dstDir = "$base/$to/$month";
            if (is_file("$dstDir/$name") && ($size < 0 || fsize("$dstDir/$name") == $size)) { $r['already']++; continue; }
            $src = null;
            foreach (["$base/$kind/$month/$name", "$base/$month/$name"] as $c) {
                if (is_file($c) && ($size < 0 || fsize($c) == $size)) { $src = $c; break; }
            }
            if (!$src) { $r['missing']++; continue; }
            $r['found']++; $r['byAlbum'][$to] = ($r['byAlbum'][$to] ?? 0) + 1; $r['foundIdx'][] = $idx;
            if ($dry) continue;
            if (!is_dir($dstDir)) @mkdir($dstDir, 0775, true);
            $dst = unique_path("$dstDir/$name");
            if (@rename($src, $dst)) { fp_put($dst); $r['moved']++; $bytes += fsize($dst); @rmdir(dirname($src)); }
        }
        if (!$dry && $r['moved']) hist_add(['user' => $u['name'], 'kind' => 'move', 'label' => 'Sorted ' . $r['moved'] . ' backed-up files into albums', 'bytes' => 0, 'ok' => 1]);
        json_out(['ok' => true] + $r);

    case 'speedtest':
        // Network speed test between this device and the server: GET = download N MB, POST = upload (discarded)
        require_user();
        if ($_SERVER['REQUEST_METHOD'] === 'POST') {
            $n = 0; $in = fopen('php://input', 'rb');
            while (!feof($in)) { $b = fread($in, 1 << 20); if ($b === false) break; $n += strlen($b); }
            json_out(['ok' => true, 'bytes' => $n]);
        }
        $mb = max(1, min(200, (int)param('mb')));
        while (ob_get_level()) ob_end_clean();
        header('Content-Type: application/octet-stream');
        header('Content-Length: ' . ($mb << 20));
        header('Cache-Control: no-store');
        $blk = random_bytes(1 << 20);
        for ($i = 0; $i < $mb; $i++) { echo $blk; flush(); }
        exit;

    case 'activity':
        // Everything running on the server right now (copies, moves, uploads, imports)
        $u = require_user();
        // + the file being copied right now (sync / import), so the app can show it big and let you pause / skip / stop
        $now = [];
        $sj = sync_status();
        if (!empty($sj['running'])) {
            $q = mirror_status();
            $now[] = ['kind' => 'sync', 'what' => 'Sync ' . ($sj['usb'] ?? '') . ' ⇄ Pi Cloud', 'phase' => $sj['phase'] ?? '',
                'folder' => !empty($q['running']) ? ($q['current'] ?? '') : ($sj['what'] ?? ''),
                'folderIndex' => !empty($q['running']) ? ($q['index'] ?? 0) + 1 : 0, 'folders' => !empty($q['running']) ? count($q['items'] ?? []) : 0]
                + array_intersect_key($sj, array_flip(['dir', 'file', 'from', 'to', 'curSize', 'curStart', 'done', 'files', 'bytes', 'doneBytes', 'speed', 'paused', 'skippedByYou', 'recent', 'started', 'toCloud', 'toDrive', 'elapsed', 'eta']));
        }
        $ij = imp_status();
        if (!empty($ij['running'])) {
            $now[] = ['kind' => 'import', 'what' => 'Import ' . ($ij['src'] ?? '') . ' → ' . ($ij['dest'] ?? ''), 'phase' => $ij['phase'] ?? '', 'folder' => '']
                + array_intersect_key($ij, array_flip(['dir', 'file', 'from', 'to', 'curSize', 'curStart', 'done', 'files', 'bytes', 'doneBytes', 'speed', 'eta', 'paused', 'skippedByYou', 'recent', 'started', 'copied', 'skipped', 'errors', 'elapsed']));
        }
        // the last finished copy / sync / import: ok or not (the app shows a ✓ or ⚠ at the top)
        $last = null;
        foreach (array_reverse(hist_read(time() - 30 * 86400)) as $e) {
            if (($e['user'] ?? '') !== $u['name'] && empty($u['admin'])) continue;
            if (!in_array($e['kind'] ?? '', ['import', 'copy', 'move', 'usb', 'sync', 'backup'], true)) continue;
            $last = ['label' => $e['label'] ?? '', 't' => $e['t'] ?? 0, 'ok' => !empty($e['ok']), 'errors' => $e['errors'] ?? 0, 'error' => $e['error'] ?? null];
            break;
        }
        json_out(['items' => act_list($u), 'now' => $now, 'last' => $last]);

    case 'disk_speedtest':
        // Write / read speed of one drive: a 256 MB test file is written and read back, then deleted
        $u = require_user();
        $drives = user_drives($u); $dn = param('drive');
        if (!isset($drives[$dn])) fail('Drive not found', 404);
        if (drive_unmounted($drives[$dn])) fail('That drive is not mounted');
        $root = drive_root($u, $drives[$dn]);
        if (dspace($root) < 1024 * 1024 * 1024) fail('Less than 1 GB free on that drive');
        @set_time_limit(300);
        $f = rtrim($root, '/') . '/.picloud-speedtest-' . bin2hex(random_bytes(3));
        $mb = 256;
        $dd = function ($args) {
            $t = microtime(true);
            exec('nice -n 5 dd ' . $args . ' 2>&1', $o, $rc);
            return [$rc, microtime(true) - $t, implode(' ', $o)];
        };
        // write straight to the disk (no memory cache), fall back to "write then flush" where direct I/O is not supported
        list($rc, $tw) = $dd('if=/dev/zero of=' . escapeshellarg($f) . " bs=4M count=" . ($mb / 4) . ' oflag=direct conv=fdatasync');
        if ($rc !== 0) list($rc, $tw, $out) = $dd('if=/dev/zero of=' . escapeshellarg($f) . " bs=4M count=" . ($mb / 4) . ' conv=fdatasync');
        if ($rc !== 0) { @unlink($f); fail('Could not write the test file: ' . substr($out ?? '', 0, 200), 500); }
        list($rc, $tr) = $dd('if=' . escapeshellarg($f) . ' of=/dev/null bs=4M iflag=direct');
        $cached = false;
        if ($rc !== 0) { list($rc, $tr) = $dd('if=' . escapeshellarg($f) . ' of=/dev/null bs=4M'); $cached = true; }
        @unlink($f);
        $fs = trim((string)shell_exec('findmnt -no FSTYPE -T ' . escapeshellarg($root) . ' 2>/dev/null'));
        json_out(['drive' => $dn, 'mb' => $mb, 'fs' => $fs, 'write' => round($mb / max(0.01, $tw), 1),
                  'read' => $rc === 0 ? round($mb / max(0.01, $tr), 1) : null, 'readCached' => $cached]);

    case 'jellyfin':
        // Jellyfin media server (admin): status, or start / stop / remove
        require_admin();
        $do = param('do');
        if (in_array($do, ['start', 'stop', 'remove'], true)) {
            if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
            list($rc, $out) = root_run('picloud-jellyfin', [$do], 120);
            if ($rc !== 0) fail(trim($out) ?: 'Could not ' . $do . ' Jellyfin', 500);
        }
        list(, $out) = root_run('picloud-jellyfin', ['status'], 30);
        $j = json_decode(trim($out), true) ?: ['installed' => false];
        json_out($j);

    case 'immich':
        // Immich photo app (admin): status (+ the photo folders to add as external libraries), or start / stop / remove
        $u = require_admin();
        $do = param('do');
        if (in_array($do, ['start', 'stop', 'remove'], true)) {
            if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
            list($rc, $out) = root_run('picloud-immich', [$do], 300);
            if ($rc !== 0) fail(trim($out) ?: 'Could not ' . $do . ' Immich', 500);
        }
        // link with an Immich API key (kept on the server only), then make / update the "Pi Cloud" library and scan it
        if ($do === 'link' || $do === 'sync' || $do === 'unlink') {
            if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
            try {
                if ($do === 'unlink') { $c = immich_cfg(); unset($c['key']); immich_cfg_put($c); }
                if ($do === 'link') {
                    $key = trim((string)param('key'));
                    if ($key === '') fail('Paste the API key from Immich');
                    $me = immich_api('GET', '/users/me', null, $key);
                    if (empty($me['isAdmin'])) fail('Make the key with the Immich admin account (the first account you made)');
                    $c = immich_cfg(); $c['key'] = $key; $c['user'] = $me['email'] ?? ''; immich_cfg_put($c);
                }
                if ($do !== 'unlink') $res = immich_sync_library($u);
            } catch (Exception $e) { fail($e->getMessage(), 502); }
        }
        list(, $out) = root_run('picloud-immich', ['status'], 30);
        $j = json_decode(trim($out), true) ?: ['installed' => false];
        $ic = immich_cfg();
        $j['linked'] = !empty($ic['key']); $j['linkedAs'] = $ic['user'] ?? ''; $j['synced'] = $ic['synced'] ?? 0; $j['libPaths'] = $ic['paths'] ?? [];
        if ($j['linked'] && !empty($ic['lib'])) {
            try { $st = immich_api('GET', '/libraries/' . $ic['lib'] . '/statistics'); $j['libStats'] = $st; } catch (Exception $e) { $j['libError'] = $e->getMessage(); }
        }
        $paths = [];
        foreach (photo_roots($u) as $rel => $abs) $paths[] = ['rel' => $rel, 'path' => realpath($abs) ?: $abs];
        $j['folders'] = $paths;
        json_out($j);

    case 'transfer_health':
        // "Is anything copying? Did the last one go well? What should I do?" — for the Copy activity page
        $u = require_user();
        $temp = cpu_temp(); if ($temp !== null) $temp = (int)round($temp);
        $list = [];
        foreach (array_reverse(hist_read(time() - 30 * 86400)) as $e) {
            if (($e['user'] ?? '') !== $u['name'] && empty($u['admin'])) continue;
            if (!in_array($e['kind'] ?? '', ['import', 'copy', 'move', 'usb', 'sync', 'backup'], true)) continue;
            $list[] = $e; if (count($list) >= 30) break;
        }
        $last = $list[0] ?? null;
        $bad7 = 0; foreach ($list as $e) if (empty($e['ok']) && ($e['t'] ?? 0) > time() - 7 * 86400) $bad7++;
        $running = [];
        $sj = sync_status(); if (!empty($sj['running'])) $running[] = 'Sync ' . ($sj['usb'] ?? '') . ' ⇄ Pi Cloud';
        $ij = imp_status(); if (!empty($ij['running'])) $running[] = 'Import ' . ($ij['src'] ?? '') . ' → ' . ($ij['dest'] ?? '');
        json_out(['running' => $running, 'temp' => $temp, 'tlim' => temp_limits(), 'last' => $last, 'advice' => $last ? transfer_advice($last, $temp) : [], 'problems7d' => $bad7]);
    case 'copy_history':
        // finished copies / syncs / imports / uploads of the last 30 days, newest first
        $u = require_user();
        $out = [];
        foreach (array_reverse(hist_read(time() - 30 * 86400)) as $e) {
            if (($e['user'] ?? '') !== $u['name'] && empty($u['admin'])) continue;
            if (!in_array($e['kind'] ?? '', ['import', 'copy', 'move', 'upload', 'backup', 'usb', 'sync', 'gdrive', 'takeout'], true)) continue;
            $out[] = $e;
            if (count($out) >= 150) break;
        }
        json_out(['items' => $out]);
    case 'recap':
        // Home screen summary: last 7 days of backups, uploads, imports, copies, speed, errors, recently added
        $u = require_user();
        json_out(recap($u, max(1, min(30, (int)(param('days') ?: 7)))));

    case 'perf_history':
        require_user();
        $r = ['1h' => 3600, '6h' => 21600, '24h' => 86400, '7d' => 604800][param('range')] ?? 3600;
        json_out(['points' => perf_history($r), 'range' => $r, 'now' => time()]);

    case 'load':
        require_user();
        json_out(quick_load());

    // ================= Google Drive import (admin) =================
    case 'gdrive_status':
        require_admin();
        json_out(gd_status());

    case 'gdrive_auth_start':
        // Runs "rclone authorize drive" on the server and returns Google's sign-in link
        require_admin();
        $rc = gd_rclone();
        if ($rc === '') fail('rclone is not installed. On the server run: sudo bash pi-setup/install.sh', 500);
        $old = load_json('gdrive/auth.json');
        if (!empty($old['pid']) && pid_alive($old['pid'])) @posix_kill((int)$old['pid'], 15) || @shell_exec('kill ' . (int)$old['pid']);
        usleep(300000);
        $log = gd_dir() . '/auth.log';
        @unlink($log);
        $pid = gd_spawn(escapeshellarg($rc) . ' authorize drive', $log);
        save_json('gdrive/auth.json', ['pid' => $pid, 'started' => time()]);
        $local = '';
        for ($i = 0; $i < 100 && $local === ''; $i++) { // up to 25 s (rclone starts slowly on a Pi)
            usleep(250000);
            if (preg_match('#http://127\.0\.0\.1:53682/auth\?state=[A-Za-z0-9_-]+#', (string)@file_get_contents($log), $m)) $local = $m[0];
        }
        if ($local === '') fail('Could not start Google sign-in: ' . trim((string)@file_get_contents($log)), 500);
        // rclone's local page redirects to Google: read that redirect
        $ctx = stream_context_create(['http' => ['follow_location' => 0, 'ignore_errors' => true, 'timeout' => 10]]);
        @file_get_contents($local, false, $ctx);
        $google = '';
        foreach (isset($http_response_header) ? $http_response_header : [] as $hdr) {
            if (stripos($hdr, 'Location:') === 0) $google = trim(substr($hdr, 9));
        }
        if ($google === '') fail('Could not get the Google sign-in link', 500);
        json_out(['url' => $google]);

    case 'gdrive_auth_finish':
        // The user pastes the address Google sent them to (http://127.0.0.1:53682/?state=..&code=..)
        require_admin();
        $pasted = trim(param('code'));
        $q = parse_url($pasted, PHP_URL_QUERY);
        if (!$q || strpos($q, 'code=') === false) fail('Paste the whole address from the browser (it starts with http://127.0.0.1:53682/?state=...)');
        $auth = load_json('gdrive/auth.json');
        if (empty($auth['pid']) || !pid_alive($auth['pid'])) fail('Sign-in expired. Press Connect again.');
        $ctx = stream_context_create(['http' => ['ignore_errors' => true, 'timeout' => 30]]);
        @file_get_contents('http://127.0.0.1:53682/?' . $q, false, $ctx);
        $log = gd_dir() . '/auth.log'; $token = null;
        for ($i = 0; $i < 60 && $token === null; $i++) {
            usleep(250000);
            $t = (string)@file_get_contents($log);
            if (preg_match('/--->\s*(.+?)\s*<---End paste/s', $t, $m)) {
                $blob = trim($m[1]);
                $j = json_decode($blob, true);
                if (!is_array($j)) $j = json_decode((string)base64_decode(strtr($blob, '-_', '+/')), true); // newer rclone: base64
                if (is_array($j) && isset($j['token'])) $token = is_string($j['token']) ? $j['token'] : json_encode($j['token']);
                elseif (is_array($j) && isset($j['access_token'])) $token = json_encode($j);
                else fail('Unexpected answer from rclone', 500);
            }
        }
        if ($token === null) fail('Google did not confirm. Press Connect and try again. ' . trim(substr((string)@file_get_contents($log), -300)), 500);
        file_put_contents(gd_conf(), "[gdrive]\ntype = drive\nscope = drive\ntoken = " . str_replace("\n", '', $token) . "\n");
        @chmod(gd_conf(), 0600);
        // quick test
        $test = (string)shell_exec(gd_env() . escapeshellarg(gd_rclone()) . ' about gdrive: --json --config ' . escapeshellarg(gd_conf()) . ' 2>&1');
        json_out(['ok' => true, 'about' => json_decode($test, true)]);

    case 'gdrive_start':
        $u = require_admin();
        $pid = gd_start($u, param('drive'), param('folder'), param('shared') === '1', param('nightly') === '1');
        json_out(['ok' => true, 'pid' => $pid]);

    case 'gdrive_stop':
        require_admin();
        $job = gd_job();
        if (!empty($job['pid']) && pid_alive($job['pid'])) {
            @shell_exec('pkill -TERM -s ' . (int)$job['pid'] . ' 2>/dev/null; kill -TERM -' . (int)$job['pid'] . ' 2>/dev/null; kill ' . (int)$job['pid'] . ' 2>/dev/null');
        }
        $job['stopped'] = time(); gd_save_job($job);
        json_out(['ok' => true]);

    case 'gdrive_nightly':
        require_admin();
        $job = gd_job(); $job['nightly'] = param('on') === '1'; gd_save_job($job);
        json_out(['ok' => true]);

    case 'gdrive_disconnect':
        require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        @unlink(gd_conf());
        $job = gd_job(); $job['nightly'] = false; gd_save_job($job);
        json_out(['ok' => true]); // imported files are kept

    // ================= File / folder info =================
    case 'name_sizes':
        // every file in a folder as "lowercase name|size" lines — the phone compares a drive plugged into it with this
        $u = require_user();
        $rel = clean_rel(param('path'));
        $p = abs_path($u, $rel);
        if (!is_dir($p)) fail('Not a folder', 404);
        @set_time_limit(600);
        header('Content-Type: text/plain; charset=utf-8');
        header('X-Accel-Buffering: no');
        // counted lately (Properties)? that list is sent straight away
        $cached = props_file($rel, '') . '.names';
        if (is_file($cached) && time() - filemtime($cached) < 6 * 3600 && param('fresh') !== '1') { readfile($cached); exit; }
        while (ob_get_level()) ob_end_flush();
        proc_nice(10);
        $stack = [$p]; $buf = '';
        while ($stack) {
            $d = array_pop($stack);
            foreach (@scandir($d) ?: [] as $f) {
                if ($f === '.' || $f === '..' || $f[0] === '.' || in_array($f, ['System Volume Information', '$RECYCLE.BIN', 'lost+found', '@eaDir'], true)) continue;
                $x = "$d/$f";
                if (is_link($x)) continue;
                if (is_dir($x)) { $stack[] = $x; continue; }
                $buf .= mb_strtolower($f) . '|' . @filesize($x) . "\n";
                if (strlen($buf) > 65536) { echo $buf; $buf = ''; flush(); }
            }
        }
        echo $buf;
        exit;
    case 'props':
        // drive / folder properties: counts (photos, videos, other), size, dates; compare=<folder> → what is still to copy.
        // Counting runs in the background (big drives take a while); the app asks again until running = 0.
        $u = require_user();
        $rel = clean_rel(param('path'));
        $cmp = clean_rel(param('compare'));
        $p = abs_path($u, $rel);
        if (!is_dir($p)) fail('Not a folder', 404);
        if ($cmp !== '' && !is_dir(abs_path($u, $cmp))) fail('The folder to compare with was not found', 404);
        $f = props_file($rel, $cmp);
        $r = is_file($f) ? json_decode((string)file_get_contents($f), true) : null;
        $running = $r && !empty($r['running']) && !empty($r['pid']) && pid_alive($r['pid']);
        if (!$running && (!$r || param('again') === '1' || time() - (int)($r['finished'] ?? 0) > 1800)) {
            if ($r) { $r['running'] = 1; $r['phase'] = 'Counting…'; }
            @unlink($f);
            $cmd = 'nice -n 12 ionice -c3 php ' . escapeshellarg(__DIR__ . '/props.php') . ' ' . implode(' ', array_map('escapeshellarg', [$u['name'], $rel, $cmp]));
            shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null &');
            usleep(400000);
            $r = is_file($f) ? json_decode((string)file_get_contents($f), true) : ['running' => 1, 'phase' => 'Counting…'];
            $running = true;
        }
        if ($r) { $r['running'] = $running ? 1 : 0; unset($r['pid']); }
        $out = ['props' => $r, 'history' => props_history($u, $rel)];
        // a plugged-in disk: has it been here before, and what was done with it
        list($dn) = split_rel($rel);
        $drives = user_drives($u);
        if (isset($drives[$dn]) && !empty($drives[$dn]['usb'])) {
            $abs = rtrim($drives[$dn]['path'], '/');
            $out['disk'] = disk_seen($abs, $dn);
            if (!empty($out['disk']['home']['path'])) $out['suggest'] = $out['disk']['home']['path'];
        }
        // what to compare with: the place it was copied to last time, else nothing
        if (empty($out['suggest'])) foreach ($out['history'] as $h) {
            $o = $h['from'] === trim($rel, '/') || strpos(trim($rel, '/') . '/', $h['from'] . '/') === 0 ? $h['to'] : ($h['to'] === trim($rel, '/') ? $h['from'] : '');
            if ($o !== '' && ($oa = resolve($u, $o)) && is_dir($oa)) { $out['suggest'] = $o; break; }
        }
        json_out($out);
    case 'item_info':
        // details of one file / folder (size, contents, place on disk). (The first 'info' above is the app check.)
        $u = require_user();
        $rel = clean_rel(param('path'));
        $p = abs_path($u, $rel);
        if (!file_exists($p)) fail('Not found', 404);
        $out = ['name' => basename($rel), 'path' => $rel, 'mtime' => (int)@filemtime($p)];
        if (is_file($p)) {
            $out['type'] = 'file';
            $out['size'] = fsize($p);
            $out['mime'] = mime_of($p);
            $out['kind'] = media_kind($p);
            if ($out['kind'] === 'image' && ($g = @getimagesize($p))) { $out['width'] = $g[0]; $out['height'] = $g[1]; }
            $out += file_meta($p, $rel);   // date taken, created, camera, lens, exposure, video format, GPS place
        } else {
            // folder: total size and counts (stops after 20 s on huge folders)
            @set_time_limit(60);
            $size = 0.0; $files = 0; $dirs = 0; $start = microtime(true); $partial = false;
            $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($p, FilesystemIterator::SKIP_DOTS),
                RecursiveIteratorIterator::SELF_FIRST, RecursiveIteratorIterator::CATCH_GET_CHILD);
            foreach ($it as $f) {
                if ($f->isDir()) { $dirs++; continue; }
                $files++;
                $size += PHP_INT_SIZE >= 8 ? $f->getSize() : fsize($f->getPathname());
                if (($files & 255) === 0 && microtime(true) - $start > 20) { $partial = true; break; }
            }
            $out += ['type' => is_drive_root($rel) ? 'drive' : 'dir', 'size' => $size, 'files' => $files, 'folders' => $dirs, 'partial' => $partial];
            if (is_drive_root($rel)) { $out['free'] = dspace($p); $out['total'] = dspace($p, true); }
        }
        json_out($out);

    // ================= Albums =================
    case 'albums':
        $u = require_user();
        $list = albums_of($u);
        usort($list, function ($a, $b) { return $b['created'] <=> $a['created']; });
        $cards = array_map(function ($a) use ($u) { return album_card($u, $a); }, $list);
        // then the automatic ones from the phone backups, newest photo first
        $auto = array_map(function ($a) use ($u) { return auto_album_card($u, $a); }, array_values(auto_albums($u)));
        usort($auto, function ($a, $b) { return $b['created'] <=> $a['created']; });
        // the user's own arrangement: albums they put first (in their order), then the rest; hidden ones left out
        // unless all=1 (the "Arrange albums" screen)
        $view = album_view($u);
        $pos = array_flip($view['order']);
        $hid = array_flip($view['hidden']);
        $list = array_merge($cards, $auto);
        foreach ($list as $k => &$a) { $a['hidden'] = isset($hid[$a['id']]); $a['_k'] = isset($pos[$a['id']]) ? $pos[$a['id']] : 100000 + $k; }
        unset($a);
        usort($list, function ($a, $b) { return $a['_k'] <=> $b['_k']; });
        $all = param('all') === '1';
        $out = [];
        foreach ($list as $a) { unset($a['_k']); if ($all || !$a['hidden']) $out[] = $a; }
        json_out(['albums' => $out, 'hiddenCount' => count(array_filter($list, function ($a) { return $a['hidden']; }))]);

    case 'org_status':
        $u = require_user();
        json_out(org_status());
    case 'org_plan':
        // look at the photo library and plan the tidy-up (nothing moves)
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        org_spawn($u, 'plan', param('drive'));
        json_out(['ok' => true]);
    case 'org_run':
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        if (param('confirm') !== 'yes') fail('Confirm first');
        org_spawn($u, 'run');
        json_out(['ok' => true]);
    case 'org_undo':
        $u = require_admin();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        org_spawn($u, 'undo');
        json_out(['ok' => true]);
    case 'org_stop':
        $u = require_admin();
        @touch(org_dir() . '/stop');
        json_out(['ok' => true]);

    case 'photo_folders':
        // folders shown in Photos: found ones + the ones you added; POST add / remove = one folder
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] === 'POST') {
            $l = photo_folders($u); $add = clean_rel(param('add')); $rm = clean_rel(param('remove'));
            if ($add !== '') { if (!is_dir(abs_path($u, $add))) fail('Not a folder'); $l[] = $add; }
            if ($rm !== '') $l = array_values(array_filter($l, function ($x) use ($rm) { return $x !== $rm; }));
            photo_folders_put($u, $l);
            if (param('setDrives') === '1') photo_drives_put($u, array_values(array_filter(array_map('strval', param_list('drives')))));
            // Immich linked: its "Pi Cloud" library follows the same drives / folders
            if (!empty($u['admin']) && !empty(immich_cfg()['key'])) { try { immich_sync_library($u); } catch (Exception $e) {} }
        }
        $dr = [];
        foreach (user_drives($u) as $dn => $d) if (empty($d['usb'])) $dr[] = ['name' => $dn, 'mounted' => !drive_unmounted($d)];
        json_out(['mine' => photo_folders($u), 'all' => array_keys(photo_roots($u)), 'drives' => $dr, 'only' => photo_drives($u)]);

    case 'album_arrange':
        // order: album ids in the order to show them;  hidden: album ids to hide (the photos are not touched)
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $clean = function ($l) { return array_values(array_unique(array_filter(array_map('strval', $l), function ($x) { return $x !== '' && strlen($x) < 400; }))); };
        album_view_put($u, ['order' => $clean(param_list('order')), 'hidden' => $clean(param_list('hidden'))]);
        json_out(['ok' => true]);

    case 'album_create':
        $u = require_user();
        $name = trim(param('name'));
        if ($name === '' || mb_strlen($name) > 60) fail('Album name: 1-60 characters');
        $list = albums_of($u);
        foreach ($list as $a) if (mb_strtolower($a['name']) === mb_strtolower($name)) fail('An album with that name already exists');
        $a = ['id' => b64url(random_bytes(6)), 'name' => $name, 'items' => [], 'cover' => '', 'created' => time()];
        foreach (param_list('paths') as $p) { $r = clean_rel($p); if ($r !== '' && resolve($u, $r) !== null) $a['items'][] = $r; }
        $a['items'] = array_values(array_unique($a['items']));
        $list[] = $a;
        albums_put($u, $list);
        json_out(['ok' => true, 'album' => album_card($u, $a)]);

    case 'album_rename':
        $u = require_user();
        $list = albums_of($u); $i = album_find($list, param('id'));
        $name = trim(param('name'));
        if ($name === '' || mb_strlen($name) > 60) fail('Album name: 1-60 characters');
        $list[$i]['name'] = $name;
        albums_put($u, $list);
        json_out(['ok' => true]);

    case 'album_delete':
        // removes the album only — the photos stay where they are
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $list = albums_of($u); $i = album_find($list, param('id'));
        array_splice($list, $i, 1);
        albums_put($u, $list);
        json_out(['ok' => true]);

    case 'album_add':
        $u = require_user();
        $list = albums_of($u); $i = album_find($list, param('id'));
        $n = 0;
        foreach (param_list('paths') as $p) {
            $r = clean_rel($p);
            $f = $r === '' ? null : resolve($u, $r);
            if ($f === null || !is_file($f) || in_array($r, $list[$i]['items'], true)) continue;
            $list[$i]['items'][] = $r; $n++;
        }
        albums_put($u, $list);
        json_out(['ok' => true, 'added' => $n, 'count' => count($list[$i]['items'])]);

    case 'album_remove':
        // takes photos out of the album only — the files are not deleted
        $u = require_user();
        $list = albums_of($u); $i = album_find($list, param('id'));
        $rm = array_map('clean_rel', param_list('paths'));
        $list[$i]['items'] = array_values(array_filter($list[$i]['items'], function ($p) use ($rm) { return !in_array($p, $rm, true); }));
        if (in_array($list[$i]['cover'], $rm, true)) $list[$i]['cover'] = '';
        albums_put($u, $list);
        json_out(['ok' => true, 'count' => count($list[$i]['items'])]);

    case 'album_cover':
        $u = require_user();
        $list = albums_of($u); $i = album_find($list, param('id'));
        $list[$i]['cover'] = clean_rel(param('path'));
        albums_put($u, $list);
        json_out(['ok' => true]);

    case 'album_move':
        // Move photos from one album to another.  from / to: album ids ("auto-…" = phone album folder);
        // to = "newauto:<name>" makes a new phone album folder,  to = "new:<name>" a new album of your own.
        //  - into a phone album: the FILE moves to  …/Camera Backup/<phone>/<album>/<YYYY-MM>/  (same drive, phone, month)
        //  - into your own album: it is added there (and taken out of your own source album). Files stay put.
        // Nothing is ever deleted.
        $u = require_user();
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
        $from = (string)param('from'); $to = (string)param('to');
        $paths = array_values(array_filter(array_map('clean_rel', param_list('paths'))));
        if (!$paths) fail('Nothing selected');
        $list = albums_of($u);
        $n = 0; $moved = [];
        $toAuto = strpos($to, 'auto-') === 0 || strpos($to, 'newauto:') === 0;
        if ($toAuto) {
            if (strpos($to, 'newauto:') === 0) {
                $tname = trim(substr($to, 8));
                if ($tname === '' || mb_strlen($tname) > 60) fail('Album name: 1-60 characters');
                $tname = clean_name($tname);
                if (in_array($tname, ['Photos', 'Videos'], true) || preg_match('/^\d{4}(-\d{2})?$/', $tname)) fail('Please choose another name');
                $anchorRel = null;
            } else {
                $ta = null;
                foreach (auto_albums($u) as $a) if (auto_album_id($a['name']) === $to) $ta = $a;
                if (!$ta) fail('Album not found', 404);
                $tname = $ta['name'];
                arsort($ta['items']); $anchorRel = array_key_first($ta['items']);
            }
            foreach ($paths as $rel) {
                $src = resolve($u, $rel);
                if ($src === null || !is_file($src)) continue;
                $month = date('Y-m', filemtime($src));
                // where it goes: same drive + phone (+ month folder) when it already is a phone backup
                if (preg_match('#^(.+?/Camera Backup/[^/]+)/[^/]+/(.+)$#', $rel, $m)) {
                    $sub = dirname($m[2]);
                    $destRel = $m[1] . '/' . $tname . '/' . ($sub === '.' ? $month : $sub);
                } elseif ($anchorRel !== null && preg_match('#^(.+?/Camera Backup/[^/]+)/#', $anchorRel, $m)) {
                    $destRel = $m[1] . '/' . $tname . '/' . $month;        // e.g. from a manual upload folder
                } else {
                    $drive = explode('/', $rel)[0];
                    $destRel = "$drive/Camera Backup/Other/$tname/$month";
                }
                $destDir = resolve($u, $destRel);
                if ($destDir === null) continue;
                if (dirname($src) === $destDir) continue;                  // already there
                if (!is_dir($destDir) && !@mkdir($destDir, 0775, true)) fail('Cannot create the album folder');
                $dst = unique_path($destDir . '/' . basename($src));
                if (!@rename($src, $dst)) continue;
                @rmdir(dirname($src));                                    // only if now empty
                fp_put($dst);
                $newRel = $destRel . '/' . basename($dst);
                albums_path_changed($u, $rel, $newRel);
                $moved[$rel] = $newRel; $n++;
            }
            if ($n && $from !== '' && strpos($from, 'auto-') !== 0) {   // moved out of one of your own albums: take them out there
                $l2 = albums_of($u);
                foreach ($l2 as &$a) if ($a['id'] === $from) $a['items'] = array_values(array_diff($a['items'], array_values($moved)));
                unset($a);
                albums_put($u, $l2);
            }
            hist_add(['user' => $u['name'], 'kind' => 'move', 'label' => "Moved $n to album $tname", 'bytes' => 0, 'ok' => 1]);
            json_out(['ok' => true, 'moved' => $n, 'paths' => $moved]);
        }
        // into one of your own albums
        if (strpos($to, 'new:') === 0) {
            $tname = trim(substr($to, 4));
            if ($tname === '' || mb_strlen($tname) > 60) fail('Album name: 1-60 characters');
            foreach ($list as $a) if (mb_strtolower($a['name']) === mb_strtolower($tname)) fail('An album with that name already exists');
            $list[] = ['id' => b64url(random_bytes(6)), 'name' => $tname, 'items' => [], 'cover' => '', 'created' => time()];
            $ti = count($list) - 1;
        } else {
            $ti = album_find($list, $to);
        }
        foreach ($paths as $r) {
            $f = resolve($u, $r);
            if ($f === null || !is_file($f)) continue;
            if (!in_array($r, $list[$ti]['items'], true)) { $list[$ti]['items'][] = $r; $n++; }
        }
        if ($from !== '' && strpos($from, 'auto-') !== 0 && $from !== $list[$ti]['id']) {   // out of your own source album
            foreach ($list as &$a) {
                if ($a['id'] !== $from) continue;
                $a['items'] = array_values(array_filter($a['items'], function ($p) use ($paths) { return !in_array($p, $paths, true); }));
                if (in_array($a['cover'], $paths, true)) $a['cover'] = '';
            }
            unset($a);
        }
        albums_put($u, $list);
        json_out(['ok' => true, 'moved' => $n]);

    case 'album_items':
        $u = require_user();
        if (strpos(param('id'), 'auto-') === 0) {       // automatic album (phone album folder in the backups)
            foreach (auto_albums($u) as $a) {
                if (auto_album_id($a['name']) !== param('id')) continue;
                $items = [];
                foreach ($a['items'] as $r => $_) {
                    $f = resolve($u, $r);
                    if ($f !== null) $items[] = item_info($f, basename($r), dirname($r));
                }
                usort($items, function ($x, $y) { return $y['mtime'] <=> $x['mtime']; });
                json_out(['album' => auto_album_card($u, $a), 'items' => add_urls($u, $items)]);
            }
            fail('Album not found', 404);
        }
        $list = albums_of($u); $i = album_find($list, param('id'));
        $items = []; $alive = [];
        foreach ($list[$i]['items'] as $r) {
            $f = resolve($u, $r);
            if ($f === null || !is_file($f)) continue;        // file gone: drop it
            $alive[] = $r;
            $items[] = item_info($f, basename($r), dirname($r) === '.' ? '' : dirname($r));
        }
        if (count($alive) !== count($list[$i]['items'])) { $list[$i]['items'] = $alive; albums_put($u, $list); }
        usort($items, function ($a, $b) { return $b['mtime'] <=> $a['mtime']; });
        json_out(['album' => album_card($u, $list[$i]), 'items' => add_urls($u, $items)]);

    default:
        fail('Unknown action', 404);
    }
} catch (Exception $e) {
    fail($e->getMessage(), 500);
}
