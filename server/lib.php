<?php
// Pi Cloud shared helpers — PHP 7.3 compatible
require __DIR__ . '/config.php';

function json_out($data, $code = 200) {
    http_response_code($code);
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    echo json_encode($data, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    exit;
}
function fail($msg, $code = 400) { $GLOBALS['LAST_ERR'] = $msg; json_out(['error' => $msg], $code); }

function param($k, $def = '') {
    if (isset($_POST[$k])) return (string)$_POST[$k];
    if (isset($_GET[$k])) return (string)$_GET[$k];
    static $body = null;
    if ($body === null) {
        $body = [];
        $ct = isset($_SERVER['CONTENT_TYPE']) ? $_SERVER['CONTENT_TYPE'] : '';
        if (stripos($ct, 'application/json') !== false) {
            $j = json_decode(file_get_contents('php://input'), true);
            if (is_array($j)) $body = $j;
        }
    }
    if (isset($body[$k]) && !is_array($body[$k])) return (string)$body[$k];
    return $def;
}
function param_list($k) {
    if (isset($_POST[$k]) && is_array($_POST[$k])) return $_POST[$k];
    $ct = isset($_SERVER['CONTENT_TYPE']) ? $_SERVER['CONTENT_TYPE'] : '';
    if (stripos($ct, 'application/json') !== false) {
        $j = json_decode(file_get_contents('php://input'), true);
        if (isset($j[$k]) && is_array($j[$k])) return $j[$k];
    }
    $v = param($k);
    if ($v === '') return [];
    $d = json_decode($v, true);
    return is_array($d) ? $d : [$v];
}


// ---------- 64-bit safe sizes (Raspberry Pi OS often runs 32-bit PHP: ints overflow at 2 GB) ----------
function fsize($f) {
    if (PHP_INT_SIZE >= 8) { $s = @filesize($f); return $s === false ? 0 : $s; }
    $st = @stat($f);
    if (!$st) return 0;
    $low = (float)sprintf('%u', $st['size']);               // size modulo 4 GB
    $approx = (float)$st['blocks'] * 512.0;                 // allocated size, close to the real size
    $k = max(0, round(($approx - $low) / 4294967296.0));
    return $low + $k * 4294967296.0;
}
function dspace($p, $total = false) {
    $v = $total ? @disk_total_space($p) : @disk_free_space($p);
    return $v === false ? 0 : (float)$v;                     // these return float: never cast to int
}
function nstr($n) { return sprintf('%.0f', $n); }           // number as text, no overflow
function big32($size) { return PHP_INT_SIZE < 8 && $size > 2147483000; }
// Is this folder on the system disk (SD card) rather than a separate drive?
function on_system_disk($p) {
    $a = @stat($p); $b = @stat('/');
    return $a && $b && $a['dev'] === $b['dev'];
}
function mount_of($p) {
    $best = '/';
    foreach (explode("\n", (string)@file_get_contents('/proc/mounts')) as $line) {
        $f = preg_split('/\s+/', $line);
        if (count($f) < 2) continue;
        $mp = str_replace('\040', ' ', $f[1]);
        if (($p === $mp || strpos($p . '/', rtrim($mp, '/') . '/') === 0) && strlen($mp) > strlen($best)) $best = $mp;
    }
    return $best;
}

// ---------- storage helpers ----------
function load_json($file) {
    $p = SYS_DIR . '/' . $file;
    if (!is_file($p)) return [];
    $d = json_decode(file_get_contents($p), true);
    return is_array($d) ? $d : [];
}
function save_json($file, $data) {
    if (!is_dir(SYS_DIR)) @mkdir(SYS_DIR, 0770, true);
    $p = SYS_DIR . '/' . $file;
    file_put_contents($p . '.tmp', json_encode($data, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES), LOCK_EX);
    rename($p . '.tmp', $p);
}
function load_users() { return load_json('users.json'); }

function secret() {
    $p = SYS_DIR . '/secret.key';
    if (!is_file($p)) {
        if (!is_dir(SYS_DIR)) @mkdir(SYS_DIR, 0770, true);
        file_put_contents($p, bin2hex(random_bytes(32)));
        @chmod($p, 0600);
    }
    return trim(file_get_contents($p));
}

// ---------- auth ----------
function b64url($s) { return rtrim(strtr(base64_encode($s), '+/', '-_'), '='); }
function b64url_dec($s) { return base64_decode(strtr($s, '-_', '+/')); }
function sign($s) { return b64url(hash_hmac('sha256', $s, secret(), true)); }

function make_token($user, $exp, $tv = false) {
    $data = ['u' => $user, 'exp' => $exp, 'iat' => time()];
    // 'g' ties the token to the current password / TV PIN; changing either signs old tokens out
    $rec = user_record($user);
    if ($tv) { $data['tv'] = 1; $data['g'] = $rec && isset($rec['tvgen']) ? $rec['tvgen'] : ''; }
    else $data['g'] = $rec && isset($rec['gen']) ? $rec['gen'] : '';
    $payload = b64url(json_encode($data));
    return $payload . '.' . sign($payload);
}
function user_record($name) {
    $users = load_users();
    if (!isset($users[$name])) return null;
    $r = $users[$name];
    $r['name'] = $name;
    // every user who is not an admin works in a folder of their own on each drive (BIG1/<name>):
    // their uploads, phone backups and files never mix with the admin's
    if (empty($r['admin']) && empty($r['home'])) $r['home'] = $name;
    return $r;
}
function check_token($tok, $allowTv = false) {
    $parts = explode('.', $tok);
    if (count($parts) !== 2) return null;
    if (!hash_equals(sign($parts[0]), $parts[1])) return null;
    $p = json_decode(b64url_dec($parts[0]), true);
    if (!$p || $p['exp'] < time()) return null;
    if (!empty($p['tv']) && !$allowTv) return null; // TV tokens only open the TV list
    $u = user_record($p['u']);
    if (!$u) return null;
    $g = isset($p['g']) ? $p['g'] : '';
    if (!empty($p['tv'])) { if (empty($u['tvgen']) || $g !== $u['tvgen']) return null; }   // TV PIN changed
    elseif (!empty($u['gen']) && $g !== $u['gen']) return null;                               // password changed
    return $u;
}
function bearer() {
    $h = '';
    if (isset($_SERVER['HTTP_AUTHORIZATION'])) $h = $_SERVER['HTTP_AUTHORIZATION'];
    elseif (isset($_SERVER['REDIRECT_HTTP_AUTHORIZATION'])) $h = $_SERVER['REDIRECT_HTTP_AUTHORIZATION'];
    elseif (function_exists('apache_request_headers')) {
        $all = apache_request_headers();
        foreach ($all as $k => $v) if (strtolower($k) === 'authorization') $h = $v;
    }
    if (stripos($h, 'Bearer ') === 0) return trim(substr($h, 7));
    return '';
}
function require_user() {
    $u = check_token(bearer());
    if (!$u) fail('Please log in again', 401);
    return $u;
}
function user_from_sig_or_token() {
    $tok = bearer();
    if ($tok !== '') { $u = check_token($tok); if ($u) return $u; }
    $name = param('u'); $rel = clean_rel(param('path')); $e = (int)param('e'); $s = param('s');
    if ($e < time() || !hash_equals(sign($name . '|' . $rel . '|' . $e), $s)) fail('Link expired', 401);
    $u = user_record($name);
    if (!$u) fail('Link expired', 401);
    return $u;
}

function client_ip() {
    if (!empty($_SERVER['HTTP_CF_CONNECTING_IP'])) return $_SERVER['HTTP_CF_CONNECTING_IP'];
    return isset($_SERVER['REMOTE_ADDR']) ? $_SERVER['REMOTE_ADDR'] : '0';
}
function login_fails($ip) {
    $f = load_json('login_fails.json');
    $n = 0;
    if (isset($f[$ip])) foreach ($f[$ip] as $t) if ($t > time() - 900) $n++;
    return $n;
}
function add_login_fail($ip) {
    $f = load_json('login_fails.json');
    $list = isset($f[$ip]) ? $f[$ip] : [];
    $keep = [];
    foreach ($list as $t) if ($t > time() - 900) $keep[] = $t;
    $keep[] = time();
    $f[$ip] = $keep;
    save_json('login_fails.json', $f);
}

// ---------- paths ----------
function clean_rel($p) {
    $p = str_replace('\\', '/', (string)$p);
    $out = [];
    foreach (explode('/', $p) as $seg) {
        if ($seg === '' || $seg === '.') continue;
        if ($seg === '..') fail('Invalid path');
        if (strpos($seg, "\0") !== false) fail('Invalid path');
        $out[] = $seg;
    }
    return implode('/', $out);
}
function clean_name($n) {
    $n = trim(str_replace(['/', '\\', "\0"], '', (string)$n));
    if ($n === '' || $n === '.' || $n === '..') fail('Invalid name');
    if (strlen($n) > 240) fail('Name too long');
    return $n;
}
// ---------- drives (multiple storage folders / disks) ----------
// SYS_DIR/drives.json: [{"name":"Main","path":"/srv/picloud/files","backup":true}, ...]
// Every path in the API starts with the drive name: "Main/Camera Backup/...".
// Drives set up by you (drives.json)
function stored_drives() {
    $d = load_json('drives.json');
    if (!$d) $d = [['name' => 'Main', 'path' => STORAGE_ROOT, 'backup' => true]];
    return $d;
}
// ... plus any disk plugged in later (auto-mounted under AUTO_MOUNT_DIR): shown as "USB <label>" while connected
function usb_drives($taken) {
    $out = [];
    $base = rtrim(AUTO_MOUNT_DIR, '/');
    if (!is_dir($base)) return $out;
    $baseDev = @stat($base)['dev'];
    foreach (scandir($base) as $f) {
        if ($f === '.' || $f === '..') continue;
        $p = "$base/$f";
        $st = @stat($p);
        if (!is_dir($p) || !$st || $st['dev'] === $baseDev) continue;        // not a mounted disk
        $skip = false;
        foreach ($taken as $t) if (strpos(rtrim($t['path'], '/') . '/', $p . '/') === 0 || strpos($p . '/', rtrim($t['path'], '/') . '/') === 0) $skip = true;
        if ($skip) continue;                                                // already a drive you set up
        $name = 'USB ' . substr(preg_replace('/[^A-Za-z0-9 ._-]/', '', $f), 0, 30);
        $n = $name; $i = 2;
        while (array_filter(array_merge($taken, $out), function ($d) use ($n) { return strcasecmp($d['name'], $n) === 0; })) $n = $name . ' ' . $i++;
        $out[] = ['name' => $n, 'path' => $p, 'backup' => false, 'usb' => true];
    }
    return $out;
}
function all_drives() {
    $d = stored_drives();
    return array_merge($d, usb_drives($d));
}
function user_drives($u) {
    $out = [];
    $allow = isset($u['drives']) && is_array($u['drives']) && $u['drives'] ? $u['drives'] : null;
    // a user who is not an admin sees ONE drive: their own folder (named after them), on the drive the admin
    // ticked for them — else the photo-backup drive — else the first one. No other drives, no USB disks.
    if (empty($u['admin'])) {
        $pick = null;
        foreach (stored_drives() as $d) {
            if ($allow !== null && !in_array($d['name'], $allow, true)) continue;
            if ($pick === null || (!empty($d['backup']) && $allow === null)) $pick = $d;
            if ($allow !== null) break;
        }
        if ($pick === null) return [];
        $label = ucfirst($u['name']);
        return [$label => ['name' => $label, 'real' => $pick['name']] + $pick];
    }
    foreach (all_drives() as $d) {
        if ($allow !== null && !in_array($d['name'], $allow, true)) continue;
        $out[$d['name']] = $d;
    }
    return $out;
}
// A drive folder under /mnt or /media that sits on the system disk = its disk is NOT mounted.
// Then it is shown as unavailable and nothing is written there (it would silently fill the system SSD).
function drive_unmounted($d) {
    $p = rtrim($d['path'], '/');
    if (!preg_match('#^/(mnt|media)/#', $p) || !empty($d['usb'])) return false;
    $c = $p; while (!is_dir($c) && $c !== '/' && $c !== '') $c = dirname($c);
    $st = @stat($c); $rs = @stat('/');
    return $st && $rs && $st['dev'] === $rs['dev'];
}
function drive_root($u, $d) {
    $root = rtrim($d['path'], '/');
    if (!empty($u['home'])) $root .= '/' . clean_rel($u['home']);
    if (!is_dir($root)) @mkdir($root, 0775, true);
    return $root;
}
function split_rel($rel) {
    $p = strpos($rel, '/');
    return $p === false ? [$rel, ''] : [substr($rel, 0, $p), substr($rel, $p + 1)];
}
// Resolve "Drive/sub/path" to a real path inside that drive, or null.
function resolve($u, $rel) {
    if ($rel === '') return null;
    list($dn, $rest) = split_rel($rel);
    $drives = user_drives($u);
    if (!isset($drives[$dn])) return null;
    if (drive_unmounted($drives[$dn])) fail('Drive "' . $dn . '" is not mounted (disk unplugged or failed to mount). On the server run: sudo mount -a', 503);
    $root = drive_root($u, $drives[$dn]);
    $p = $rest === '' ? $root : $root . '/' . $rest;
    // Guard against symlinks pointing outside the drive
    $check = $p;
    while (!file_exists($check) && strlen($check) > strlen($root)) $check = dirname($check);
    $real = realpath($check);
    $realRoot = realpath($root);
    if ($real === false || $realRoot === false) return null;
    if ($real !== $realRoot && strpos($real . '/', $realRoot . '/') !== 0) return null;
    return $p;
}
function abs_path($u, $rel) {
    if ($rel === '') fail('Open a drive first');
    $p = resolve($u, $rel);
    if ($p === null) fail('Not found', 404);
    return $p;
}
function is_drive_root($rel) { return $rel !== '' && strpos($rel, '/') === false; }
function drive_items($u) {
    $out = [];
    foreach (user_drives($u) as $name => $d) {
        $um = drive_unmounted($d);
        $root = $um ? rtrim($d['path'], '/') : drive_root($u, $d);
        $ok = !$um && is_dir($root) && is_writable($root);
        $out[] = ['name' => $name, 'path' => $name, 'type' => 'drive', 'size' => 0,
            'mtime' => (int)@filemtime($root), 'free' => dspace($root), 'total' => dspace($root, true),
            'backup' => !empty($d['backup']), 'ok' => $ok, 'mount' => mount_of(realpath($root) ?: $root),
            'kind' => !empty($d['usb']) ? 'usb' : null, 'usb' => !empty($d['usb']), 'unmounted' => $um,
            'sd' => on_system_disk($root)] + (!empty($d['usb']) && !$um ? ['device' => usb_device($root)] : []);
    }
    return $out;
}

function unique_path($p) {
    if (!file_exists($p)) return $p;
    $dir = dirname($p); $base = basename($p);
    $dot = strrpos($base, '.');
    if ($dot > 0) { $name = substr($base, 0, $dot); $ext = substr($base, $dot); }
    else { $name = $base; $ext = ''; }
    for ($i = 1; ; $i++) {
        $c = $dir . '/' . $name . ' (' . $i . ')' . $ext;
        if (!file_exists($c)) return $c;
    }
}
function item_info($abs, $name, $parentRel) {
    $isDir = is_dir($abs);
    return [
        'name' => $name,
        'path' => ($parentRel === '' ? '' : $parentRel . '/') . $name,
        'type' => $isDir ? 'dir' : 'file',
        'size' => $isDir ? 0 : fsize($abs),
        'mtime' => (int)@filemtime($abs),
    ];
}
function sort_items($a, $b) {
    if ($a['type'] !== $b['type']) return $a['type'] === 'file' ? 1 : -1;
    return strnatcasecmp($a['name'], $b['name']);
}
function delete_any($p) {
    if (is_dir($p) && !is_link($p)) {
        foreach (scandir($p) as $n) if ($n !== '.' && $n !== '..') delete_any($p . '/' . $n);
        if (!@rmdir($p)) fail('Could not delete ' . basename($p), 500);
    } else {
        if (!@unlink($p)) fail('Could not delete ' . basename($p), 500);
    }
}
// "Stop" for copy / move: the apps create this flag file; copying stops after the current 32 MB piece
function copy_stop_file($u) { return SYS_DIR . '/copystop-' . md5($u['name']); }
function copy_check_stop() {
    $f = $GLOBALS['COPY_STOP'] ?? null;
    if ($f && is_file($f)) { @unlink($f); fail('Stopped — files copied before stopping are kept', 409); }
}
function copy_any($src, $dst) {
    copy_check_stop();
    if (is_dir($src)) {
        @mkdir($dst, 0775);
        foreach (scandir($src) as $n) if ($n !== '.' && $n !== '..') copy_any($src . '/' . $n, $dst . '/' . $n);
    } else {
        $in = @fopen($src, 'rb'); $out = $in ? @fopen($dst, 'wb') : false;
        if (!$in || !$out) fail('Copy failed: ' . basename($src), 500);
        while (!feof($in)) {
            $b = fread($in, 32 << 20);
            if ($b === false || ($b !== '' && fwrite($out, $b) !== strlen($b))) { fclose($in); fclose($out); @unlink($dst); fail('Copy failed: ' . basename($src), 500); }
            $f = $GLOBALS['COPY_STOP'] ?? null;
            if ($f && is_file($f)) { fclose($in); fclose($out); @unlink($dst); copy_check_stop(); }
            if (!empty($GLOBALS['COPY_ACT'])) { $GLOBALS['COPY_DONE'] = ($GLOBALS['COPY_DONE'] ?? 0) + strlen($b); act_put($GLOBALS['COPY_ACT'], ['done' => $GLOBALS['COPY_DONE']]); }
        }
        fclose($in); fclose($out);
        $mt = @filemtime($src); if ($mt) @touch($dst, $mt);
    }
}
function dir_size($p) {
    $s = 0;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($p, FilesystemIterator::SKIP_DOTS));
    foreach ($it as $f) if ($f->isFile()) $s += fsize($f->getPathname());
    return $s;
}
function disk_info($u) {
    $free = 0; $total = 0; $seen = [];
    foreach (drive_items($u) as $d) {
        $k = $d['total'] . ':' . $d['free']; // same disk listed twice counts once
        if (isset($seen[$k])) continue;
        $seen[$k] = 1; $free += $d['free']; $total += $d['total'];
    }
    return ['free' => $free, 'total' => $total];
}
function clean_tmp($dir) {
    foreach (glob($dir . '/*.part') as $f) if (filemtime($f) < time() - 3 * 86400) @unlink($f);
}
function remove_dead_shares() {
    $shares = load_json('shares.json');
    $changed = false;
    foreach ($shares as $tok => $s) {
        $u = user_record($s['user']);
        $p = $u ? resolve($u, $s['path']) : null;
        if ($p === null || !file_exists($p)) { unset($shares[$tok]); $changed = true; }
    }
    if ($changed) save_json('shares.json', $shares);
}

// ---------- sending files ----------
function mime_of($f) {
    $ext = strtolower(pathinfo($f, PATHINFO_EXTENSION));
    $map = ['jpg'=>'image/jpeg','insp'=>'image/jpeg','insv'=>'video/mp4','jpeg'=>'image/jpeg','png'=>'image/png','gif'=>'image/gif','webp'=>'image/webp',
        'svg'=>'image/svg+xml','mp4'=>'video/mp4','webm'=>'video/webm','mov'=>'video/quicktime','mkv'=>'video/x-matroska',
        'mp3'=>'audio/mpeg','m4a'=>'audio/mp4','wav'=>'audio/wav','ogg'=>'audio/ogg','pdf'=>'application/pdf',
        'txt'=>'text/plain; charset=utf-8','log'=>'text/plain; charset=utf-8','csv'=>'text/plain; charset=utf-8',
        'json'=>'text/plain; charset=utf-8','md'=>'text/plain; charset=utf-8','zip'=>'application/zip'];
    return isset($map[$ext]) ? $map[$ext] : 'application/octet-stream';
}
function send_file($f, $inline) {
    $size = fsize($f);
    $mime = mime_of($f);
    // Never render svg/html inline from the same origin (script injection)
    if ($mime === 'image/svg+xml') $inline = false;
    $start = 0.0; $end = $size - 1;
    header('Accept-Ranges: bytes');
    if (isset($_SERVER['HTTP_RANGE']) && preg_match('/bytes=(\d*)-(\d*)/', $_SERVER['HTTP_RANGE'], $m)) {
        if ($m[1] === '' && $m[2] !== '') { $start = max(0, $size - (float)$m[2]); }
        else { $start = (float)$m[1]; if ($m[2] !== '') $end = min((float)$m[2], $size - 1); }
        if ($start > $end || $start >= $size) {
            http_response_code(416); header('Content-Range: bytes */' . nstr($size)); exit;
        }
        http_response_code(206);
        header('Content-Range: bytes ' . nstr($start) . '-' . nstr($end) . '/' . nstr($size));
    }
    $len = $end - $start + 1;
    $name = basename($f);
    header('Content-Type: ' . $mime);
    header('X-Content-Type-Options: nosniff');
    header('Content-Length: ' . nstr($len));
    header('Content-Disposition: ' . ($inline ? 'inline' : 'attachment') .
        "; filename=\"" . str_replace('"', '', $name) . "\"; filename*=UTF-8''" . rawurlencode($name));
    header('Cache-Control: private, max-age=3600');
    @set_time_limit(0);
    while (ob_get_level()) ob_end_clean();
    if (big32($size)) {
        // 32-bit PHP cannot seek past 2 GB: let the system stream that part
        passthru('tail -c +' . nstr($start + 1) . ' ' . escapeshellarg($f) . ' | head -c ' . nstr($len));
        exit;
    }
    $fh = fopen($f, 'rb');
    fseek($fh, (int)$start);
    $left = (int)$len;
    while ($left > 0 && !feof($fh) && !connection_aborted()) {
        $buf = fread($fh, min(1048576, $left));
        echo $buf; flush();
        $left -= strlen($buf);
    }
    fclose($fh);
    exit;
}
function send_zip($dir) {
    if (!class_exists('ZipArchive')) fail('Folder download needs php-zip on the Pi (sudo apt install php-zip)', 501);
    @set_time_limit(0);
    $tmp = tempnam(sys_get_temp_dir(), 'pcz');
    $zip = new ZipArchive();
    $zip->open($tmp, ZipArchive::OVERWRITE);
    $base = strlen(dirname($dir)) + 1;
    $zip->addEmptyDir(basename($dir));
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($dir, FilesystemIterator::SKIP_DOTS),
        RecursiveIteratorIterator::SELF_FIRST);
    foreach ($it as $f) {
        $local = substr($f->getPathname(), $base);
        if ($f->isDir()) $zip->addEmptyDir($local); else $zip->addFile($f->getPathname(), $local);
    }
    $zip->close();
    $name = basename($dir) . '.zip';
    while (ob_get_level()) ob_end_clean();
    header('Content-Type: application/zip');
    header('Content-Length: ' . nstr(fsize($tmp)));
    header("Content-Disposition: attachment; filename=\"" . str_replace('"', '', $name) . "\"; filename*=UTF-8''" . rawurlencode($name));
    readfile($tmp);
    unlink($tmp);
    exit;
}

// ---------- signed URLs + thumbnails ----------
function signed_url($u, $rel, $action, $hours = 6) {
    $exp = (int)(ceil(time() / 3600) * 3600) + $hours * 3600; // rounded so URLs stay cache-friendly
    $sig = sign($u['name'] . '|' . $rel . '|' . $exp);
    return 'api.php?' . http_build_query(['action' => $action, 'u' => $u['name'], 'path' => $rel, 'e' => $exp, 's' => $sig]);
}
function media_kind($name) {
    $ext = strtolower(pathinfo($name, PATHINFO_EXTENSION));
    if (in_array($ext, ['jpg','jpeg','png','gif','webp','heic','heif','bmp','insp'])) return 'image';
    if (in_array($ext, ['mp4','mov','mkv','webm','3gp','avi','m4v','insv'])) return 'video';
    return '';
}
function add_urls($u, $items) {
    foreach ($items as &$it) {
        if ($it['type'] !== 'file') continue;
        $k = media_kind($it['name']);
        // v= changes only when the file changes: the apps keep previews on disk under a key without the signature
        if ($k !== '') { $it['kind'] = $k; $it['thumb'] = signed_url($u, $it['path'], 'thumb') . '&v=' . ($it['mtime'] ?? 0) . '-' . ($it['size'] ?? 0); }
    }
    return $items;
}
// $max: 320 = grid thumbnail, 1600 = screen-size preview for the viewer (much faster than the original)
function thumb_path($f, $max) {
    $key = sha1($f . '|' . nstr(fsize($f)) . '|' . filemtime($f) . '|' . $max);
    return SYS_DIR . '/thumbs/' . substr($key, 0, 2) . '/' . $key . '.jpg';
}
// Make the preview if it isn't there yet. $wait: CLI jobs may wait for a slot; web requests never wait.
// Returns the thumbnail file, '' = cannot be made, null = busy (try again).
function ensure_thumb($f, $max = 320, $wait = false) {
    $t = thumb_path($f, $max);
    if (is_file($t)) return $t;
    @mkdir(dirname($t), 0770, true);
    $lock = null;
    // Cheapest first: the small preview cameras store inside the JPEG (no decoding at all)
    if (!($max <= 320 && exif_thumb($f, $t))) {
        while (true) {
            if (mem_available_mb() >= 220 && ($lock = thumb_slot())) break;
            if (!$wait) return null;
            sleep(1);
        }
    }
    clearstatcache(true, $t);
    $ok = is_file($t) || make_thumb($f, $t, $max);   // another request may have made it meanwhile
    if ($lock) { flock($lock, LOCK_UN); fclose($lock); }
    return $ok ? $t : '';
}
function send_thumb($f, $max = 320) {
    $max = $max >= 1000 ? 1600 : 320;
    $t = ensure_thumb($f, $max);
    // Busy? answer "try again" at once instead of piling up processes
    if ($t === null) { http_response_code(503); header('Retry-After: 2'); exit; }
    if ($t === '') { http_response_code(204); exit; }
    while (ob_get_level()) ob_end_clean();
    header('Content-Type: image/jpeg');
    header('Content-Length: ' . nstr(fsize($t)));
    header('Cache-Control: private, max-age=604800, immutable');
    readfile($t);
    exit;
}
// New photos/videos: queue them so their previews are ready before anyone scrolls to them
function thumb_queue(array $absFiles) {
    $files = array_filter($absFiles, fn($f) => media_kind($f) !== '');
    if (!$files) return;
    @file_put_contents(SYS_DIR . '/thumbq.txt', implode("\n", $files) . "\n", FILE_APPEND | LOCK_EX);
    @exec('nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/thumbgen.php') . ' --queue > /dev/null 2>&1 &');
}
// One free preview "slot" (1 on servers with < 2 GB RAM, else 2) or null at once if busy — never waits
function thumb_slot() {
    $dir = SYS_DIR . '/thumbs';
    // 1 GB Pi: one at a time; bigger servers: about half the cores (max 6)
    $mem = mem_total_mb();
    static $cores = null;
    if ($cores === null) $cores = (int)@shell_exec('nproc') ?: 2;
    $slots = $mem < 2000 ? 1 : ($mem < 4000 ? 2 : max(2, min(6, intdiv($cores, 2))));
    for ($n = 0; $n < $slots; $n++) {
        $h = @fopen("$dir/.slot$n", 'c');
        if ($h && flock($h, LOCK_EX | LOCK_NB)) return $h;
        if ($h) fclose($h);
    }
    return null;
}
function meminfo_mb($key) {
    if (preg_match('/^' . $key . ':\s+(\d+)/m', (string)@file_get_contents('/proc/meminfo'), $m)) return (int)($m[1] / 1024);
    return 99999;
}
function mem_available_mb() { return meminfo_mb('MemAvailable'); }
function mem_total_mb() { return meminfo_mb('MemTotal'); }
// Grid thumbnail from the JPEG's built-in preview (a few KB, no decoding), rotated if needed
function exif_thumb($src, $dst) {
    if (!function_exists('exif_thumbnail') || media_kind($src) !== 'image') return false;
    $data = @exif_thumbnail($src, $w, $h);
    if (!$data || $w < 120) return false;
    $o = jpeg_orientation($src);
    if ($o > 1 && function_exists('imagecreatefromstring') && ($im = @imagecreatefromstring($data))) {
        if ($o == 3) $im = imagerotate($im, 180, 0);
        elseif ($o == 6) $im = imagerotate($im, -90, 0);
        elseif ($o == 8) $im = imagerotate($im, 90, 0);
        $ok = imagejpeg($im, $dst, 80); imagedestroy($im);
        return $ok;
    }
    return @file_put_contents($dst, $data) > 0;
}
function ffmpeg_bin() {
    static $ff = null;
    if ($ff === null) $ff = trim((string)@shell_exec('command -v ffmpeg 2>/dev/null'));
    return $ff;
}
function jpeg_orientation($src) {
    if (!function_exists('exif_read_data')) return 1;
    $ex = @exif_read_data($src);
    return isset($ex['Orientation']) ? (int)$ex['Orientation'] : 1;
}
function make_thumb($src, $dst, $max = 320) {
    $kind = media_kind($src);
    $ff = ffmpeg_bin();
    if ($kind === 'video') {
        if ($ff === '') return false;
        foreach (['-ss 1 ', ''] as $seek) { // very short clips: first frame
            @shell_exec('nice -n 15 ' . escapeshellarg($ff) . ' -threads 1 -loglevel error -y ' . $seek . '-i ' . escapeshellarg($src) .
                ' -frames:v 1 -vf "scale=' . $max . ':-2" -q:v 4 ' . escapeshellarg($dst) . ' 2>&1');
            if (is_file($dst) && fsize($dst) > 0) return true;
        }
        return false;
    }
    $info = @getimagesize($src);
    if (!$info) return false;
    $big = $info[0] * $info[1] > 4000000;           // > 4 MP: let ffmpeg do it (decodes at reduced size, little memory)
    $o = $info[2] === IMAGETYPE_JPEG ? jpeg_orientation($src) : 1;
    // Large photos (phone cameras, 50-200 MP): ffmpeg scales them with little memory
    if (($big || !function_exists('imagecreatetruecolor')) && $ff !== '') {
        $rot = ['3' => ',transpose=1,transpose=1', '6' => ',transpose=1', '8' => ',transpose=2'];
        $vf = "scale='min($max,iw)':'min($max,ih)':force_original_aspect_ratio=decrease" . (isset($rot[(string)$o]) ? $rot[(string)$o] : '');
        // JPEG: decode at 1/2, 1/4 or 1/8 size straight away (memory use drops 4-64x)
        $lowres = 0;
        if ($info[2] === IMAGETYPE_JPEG) { $d = max($info[0], $info[1]); while ($lowres < 3 && $d / 2 >= $max) { $d /= 2; $lowres++; } }
        @shell_exec('nice -n 15 ' . escapeshellarg($ff) . ' -threads 1 -loglevel error -y -noautorotate' . ($lowres ? ' -lowres ' . $lowres : '') . ' -i ' . escapeshellarg($src) .
            ' -frames:v 1 -vf "' . $vf . '" -q:v 3 ' . escapeshellarg($dst) . ' 2>&1');
        if (is_file($dst) && fsize($dst) > 0) return true;
    }
    if (!function_exists('imagecreatetruecolor')) return false;
    if ($big) @ini_set('memory_limit', '768M');
    switch ($info[2]) {
        case IMAGETYPE_JPEG: $im = @imagecreatefromjpeg($src); break;
        case IMAGETYPE_PNG:  $im = @imagecreatefrompng($src); break;
        case IMAGETYPE_GIF:  $im = @imagecreatefromgif($src); break;
        default: $im = (defined('IMAGETYPE_WEBP') && $info[2] === IMAGETYPE_WEBP && function_exists('imagecreatefromwebp'))
            ? @imagecreatefromwebp($src) : false;
    }
    if (!$im) return false;
    if ($o == 3) $im = imagerotate($im, 180, 0);
    elseif ($o == 6) $im = imagerotate($im, -90, 0);
    elseif ($o == 8) $im = imagerotate($im, 90, 0);
    $w = imagesx($im); $h = imagesy($im);
    $sc = min(1, $max / max($w, $h));
    $nw = max(1, (int)($w * $sc)); $nh = max(1, (int)($h * $sc));
    $th = imagecreatetruecolor($nw, $nh);
    imagefill($th, 0, 0, imagecolorallocate($th, 255, 255, 255));
    imagecopyresampled($th, $im, 0, 0, 0, 0, $nw, $nh, $w, $h);
    $ok = imagejpeg($th, $dst, $max > 400 ? 85 : 78);
    imagedestroy($im); imagedestroy($th);
    return $ok;
}
function part_file($u, $id) {
    $id = preg_replace('/[^A-Za-z0-9_-]/', '', (string)$id);
    if ($id === '') fail('Missing upload id');
    $dir = SYS_DIR . '/tmp';
    if (!is_dir($dir)) @mkdir($dir, 0770, true);
    return $dir . '/' . $u['name'] . '_' . $id . '.part';
}

// ---------- admin + server status ----------
function require_admin() {
    $u = require_user();
    if (empty($u['admin'])) fail('Admins only', 403);
    return $u;
}
function save_drives($d) { save_json('drives.json', array_values($d)); smb_refresh(); }
/** drives / users changed: rewrite the network shares (only if someone uses them; does not wait) */
function smb_refresh() {
    $on = json_decode((string)@file_get_contents(SYS_DIR . '/smb.json'), true);
    if ($on && is_file('/usr/local/bin/picloud-smb')) root_run('picloud-smb', ['apply'], 1);
}
function drive_bases() { return array_filter(array_map('trim', explode(',', DRIVE_BASES))); }
function in_bases($p) {
    foreach (drive_bases() as $b) if ($p === $b || strpos($p . '/', rtrim($b, '/') . '/') === 0) return true;
    return false;
}
function norm_abs($p) {
    $p = '/' . clean_rel($p);
    return $p;
}
// Create a folder and hand it to the web server user (uses the sudo helper when the
// parent belongs to root, e.g. a freshly mounted USB disk).
function prepare_folder($p) {
    if (!in_bases($p) || in_array($p, drive_bases(), true)) fail('Choose a folder inside ' . DRIVE_BASES);
    if (is_dir($p) && is_writable($p)) return;
    if (!is_dir($p) && @mkdir($p, 0775, true) && is_writable($p)) return;
    list(, $out) = root_run('picloud-prepare', [$p]);
    clearstatcache();
    if (!is_dir($p) || !is_writable($p)) {
        fail('Pi Cloud cannot write to ' . $p . '. On the Pi run: sudo bash pi-setup/install.sh  (installs the folder helper)'
            . ($out ? ' — ' . trim($out) : ''), 500);
    }
}
function read_file_trim($f) { return is_readable($f) ? trim((string)@file_get_contents($f)) : ''; }
function cpu_sample() {
    $l = explode(' ', preg_replace('/\s+/', ' ', strtok(read_file_trim('/proc/stat'), "\n")));
    if (count($l) < 5) return null;
    $v = array_map('intval', array_slice($l, 1));
    $idle = $v[3] + (isset($v[4]) ? $v[4] : 0);
    return [$idle, array_sum($v)];
}
function sys_status() {
    $a = cpu_sample(); usleep(250000); $b = cpu_sample();
    $cpu = null;
    if ($a && $b && $b[1] > $a[1]) $cpu = round(100 * (1 - ($b[0] - $a[0]) / ($b[1] - $a[1])), 1);
    $mem = [];
    foreach (explode("\n", read_file_trim('/proc/meminfo')) as $line) {
        if (preg_match('/^(\w+):\s+(\d+)/', $line, $m)) $mem[$m[1]] = (int)$m[2] * 1024;
    }
    $memTotal = isset($mem['MemTotal']) ? $mem['MemTotal'] : 0;
    $memAvail = isset($mem['MemAvailable']) ? $mem['MemAvailable'] : 0;
    $temp = cpu_temp();
    if (false) {
    }
    $os = '';
    if (preg_match('/PRETTY_NAME="([^"]+)"/', read_file_trim('/etc/os-release'), $m)) $os = $m[1];
    $model = str_replace("\0", '', read_file_trim('/proc/device-tree/model'));
    if ($model === '' && preg_match('/model name\s*:\s*(.+)/', read_file_trim('/proc/cpuinfo'), $m)) $model = trim($m[1]);
    $cores = 0;
    foreach (explode("\n", read_file_trim('/proc/cpuinfo')) as $line) if (strpos($line, 'processor') === 0) $cores++;
    $load = function_exists('sys_getloadavg') ? sys_getloadavg() : [0, 0, 0];
    $throttled = '';
    if (is_executable('/usr/bin/vcgencmd')) $throttled = trim((string)@shell_exec('vcgencmd get_throttled 2>/dev/null'));
    return [
        'host' => gethostname(), 'model' => $model, 'os' => $os, 'php' => PHP_VERSION,
        'uptime' => (int)floatval(read_file_trim('/proc/uptime')),
        'cores' => max(1, $cores), 'load' => array_map(function ($x) { return round($x, 2); }, $load),
        'cpu' => $cpu, 'temp' => $temp, 'tlim' => temp_limits(),
        'mem' => ['total' => $memTotal, 'used' => max(0, $memTotal - $memAvail), 'free' => $memAvail],
        'throttled' => $throttled, 'time' => time(),
    ];
}
// Real disks mounted on the machine (helps pick where to add a drive)
function disk_list() {
    $out = []; $seen = [];
    foreach (explode("\n", read_file_trim('/proc/mounts')) as $line) {
        $f = preg_split('/\s+/', $line);
        if (count($f) < 3 || strpos($f[0], '/dev/') !== 0) continue;
        $mp = str_replace('\040', ' ', $f[1]);
        if (strpos($mp, '/boot') === 0 || strpos($mp, '/snap') === 0 || isset($seen[$f[0]])) continue;
        $seen[$f[0]] = 1;
        $total = dspace($mp, true);
        if ($total <= 0) continue;
        $out[] = ['device' => $f[0], 'mount' => $mp, 'fs' => $f[2], 'total' => $total,
            'free' => dspace($mp), 'system' => $mp === '/'];
    }
    return $out;
}

// ---------- TV list ----------
function tv_list_for($u) {
    $all = load_json('tv.json');
    return isset($all[$u['name']]) ? $all[$u['name']] : [];
}
function tv_save_for($u, $list) {
    $all = load_json('tv.json');
    $all[$u['name']] = array_values(array_unique($list));
    save_json('tv.json', $all);
}
function require_tv_user() {
    // Simple playlist link for VLC: tv_m3u&u=<user>&p=<TV PIN>
    if (isset($_GET['u'], $_GET['p']) && !isset($_GET['t'])) {
        $ip = client_ip();
        if (login_fails($ip) >= MAX_LOGIN_FAILS) fail('Too many tries. Wait 15 minutes.', 429);
        $u = user_record((string)$_GET['u']);
        if ($u && !empty($u['tvpin']) && password_verify((string)$_GET['p'], $u['tvpin'])) return $u;
        add_login_fail($ip);
        fail('Wrong name or TV PIN', 401);
    }
    $tok = bearer();
    if ($tok === '' && isset($_GET['t'])) $tok = $_GET['t'];
    $u = check_token($tok, true);
    if (!$u) fail('Please sign in on the TV again', 401);
    return $u;
}
function tv_items($u) {
    $out = [];
    foreach (tv_list_for($u) as $rel) {
        $p = resolve($u, $rel);
        if ($p === null || !is_file($p)) continue;
        $it = item_info($p, basename($rel), dirname($rel) === '.' ? '' : dirname($rel));
        $it['url'] = signed_url($u, $rel, 'download', 24) . '&inline=1';
        $it['thumb'] = signed_url($u, $rel, 'thumb', 24);
        $out[] = $it;
    }
    return $out;
}

// ---------- duplicate detection: quick content fingerprint ----------
// fp = "<size>-<sha1(first 64 KB + last 64 KB)>"  (the Android app computes the same)
function read_n($h, $n) {
    $s = '';
    while ($n > 0 && !feof($h)) { $b = fread($h, min($n, 65536)); if ($b === false || $b === '') break; $s .= $b; $n -= strlen($b); }
    return $s;
}
function file_fp($f) {
    if (!is_file($f)) return null;
    $size = fsize($f);
    $h = @fopen($f, 'rb');
    if (!$h) return null;
    $headLen = (int)min(65536, $size);
    $head = read_n($h, $headLen);
    $tailLen = (int)min(65536, $size - $headLen);
    $tail = '';
    if ($tailLen > 0) {
        if (big32($size)) $tail = (string)shell_exec('tail -c ' . $tailLen . ' ' . escapeshellarg($f));
        else { fseek($h, (int)($size - $tailLen)); $tail = read_n($h, $tailLen); }
    }
    fclose($h);
    return nstr($size) . '-' . sha1($head . $tail);
}
function fp_file($fp) {
    if (!preg_match('/^\d+-[0-9a-f]{40}$/', $fp)) return null;
    $h = substr($fp, strpos($fp, '-') + 1, 2);
    return SYS_DIR . '/fp/' . $h . '/' . $fp;
}
function fp_put($abs, $fp = null) {
    if (!is_file($abs)) return;
    if ($fp === null) $fp = file_fp($abs);
    $p = $fp ? fp_file($fp) : null;
    if (!$p) return;
    if (!is_dir(dirname($p))) @mkdir(dirname($p), 0770, true);
    $list = is_file($p) ? (json_decode(file_get_contents($p), true) ?: []) : [];
    if (!in_array($abs, $list, true)) { $list[] = $abs; @file_put_contents($p, json_encode($list)); }
}
// All live copies of a fingerprint (stale entries are dropped)
function fp_get($fp) {
    $p = fp_file($fp);
    if (!$p || !is_file($p)) return [];
    $size = substr($fp, 0, strpos($fp, '-'));
    $list = json_decode(file_get_contents($p), true) ?: [];
    $live = array_values(array_filter($list, function ($a) use ($size) { return is_file($a) && nstr(fsize($a)) === $size; }));
    if (count($live) !== count($list)) { if ($live) @file_put_contents($p, json_encode($live)); else @unlink($p); }
    return $live;
}
function abs_to_rel($u, $abs) {
    foreach (user_drives($u) as $dn => $d) {
        $root = rtrim(drive_root($u, $d), '/');
        if (strpos($abs, $root . '/') === 0) return $dn . '/' . substr($abs, strlen($root) + 1);
    }
    return null;
}
function index_tree($p) {
    if (is_file($p)) { fp_put($p); return; }
    if (!is_dir($p)) return;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($p, FilesystemIterator::SKIP_DOTS),
        RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
    foreach ($it as $f) if ($f->isFile()) fp_put($f->getPathname());
}

// ---------- light server load (shown during transfers) ----------
function quick_load() {
    $a = cpu_sample(); usleep(150000); $b = cpu_sample();
    $cpu = ($a && $b && $b[1] > $a[1]) ? round(100 * (1 - ($b[0] - $a[0]) / ($b[1] - $a[1]))) : null;
    $mem = [];
    foreach (explode("\n", read_file_trim('/proc/meminfo')) as $line) if (preg_match('/^(\w+):\s+(\d+)/', $line, $m)) $mem[$m[1]] = (int)$m[2] * 1024;
    $t = isset($mem['MemTotal']) ? $mem['MemTotal'] : 0; $av = isset($mem['MemAvailable']) ? $mem['MemAvailable'] : 0;
    $temp = cpu_temp(); if ($temp !== null) $temp = round($temp);
    $l = function_exists('sys_getloadavg') ? sys_getloadavg() : [0];
    $c = perf_counters();
    return ['cpu' => $cpu, 'mem' => $t ? round(100 * ($t - $av) / $t) : null, 'temp' => $temp, 'tlim' => temp_limits(), 'load' => round($l[0], 2),
            'net' => [$c['rx'], $c['tx']], 'disk' => [$c['rd'], $c['wr']], 't' => $c['t']];
}

// ================= Google Drive import (rclone, runs on the server) =================
// Files go Google -> server directly over the internet: not through Cloudflare or the phone.
// rclone "copy" never deletes anything here, so files stay even if removed from Google Drive.
function gd_dir() { $d = SYS_DIR . '/gdrive'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function gd_conf() { return gd_dir() . '/rclone.conf'; }
function gd_rclone() {
    foreach (['/usr/bin/rclone', '/usr/local/bin/rclone'] as $p) if (is_executable($p)) return $p;
    return '';
}
function gd_env() {
    $d = gd_dir();
    return 'HOME=' . escapeshellarg($d) . ' XDG_CACHE_HOME=' . escapeshellarg($d . '/cache') . ' XDG_CONFIG_HOME=' . escapeshellarg($d) . ' ';
}
function gd_connected() { return is_file(gd_conf()) && strpos((string)file_get_contents(gd_conf()), 'token') !== false; }
function gd_job() { return load_json('gdrive/job.json'); }
function gd_save_job($j) { gd_dir(); save_json('gdrive/job.json', $j); }
function pid_alive($pid) { return $pid > 0 && file_exists('/proc/' . (int)$pid); }
function gd_spawn($cmd, $log) {
    $full = 'cd ' . escapeshellarg(gd_dir()) . ' && ' . gd_env() . 'setsid nohup sh -c ' . escapeshellarg($cmd)
        . ' > ' . escapeshellarg($log) . ' 2>&1 < /dev/null & echo $!';
    return (int)trim((string)shell_exec($full));
}
// Start (or restart) an import. $u = admin user record.
function gd_start($u, $drive, $folder, $shared, $nightly) {
    $rc = gd_rclone();
    if ($rc === '') fail('rclone is not installed. On the server run: sudo bash pi-setup/install.sh', 500);
    if (!gd_connected()) fail('Connect a Google account first');
    $job = gd_job();
    if (!empty($job['pid']) && pid_alive($job['pid'])) fail('An import is already running');
    $folder = clean_name($folder ?: 'Google Drive');
    $rel = clean_rel($drive . '/' . $folder);
    $dest = resolve($u, $rel);
    if ($dest === null) fail('Drive not found', 404);
    if (!is_dir($dest) && !@mkdir($dest, 0775, true)) fail('Cannot create ' . $rel, 500);
    $log = gd_dir() . '/import.log';
    $common = ' --config ' . escapeshellarg(gd_conf()) . ' --drive-acknowledge-abuse --transfers 2 --checkers 4 --buffer-size 8M'
        . ' --tpslimit 8'
        . ' --use-json-log --log-level INFO --stats 5s --stats-log-level NOTICE --retries 5 --low-level-retries 20';
    foreach (['My Drive', 'Shared with me'] as $sub) { $x = gd_exclude_file($sub); if (!is_file($x)) touch($x); }
    // nice + ionice: the website, tunnel and phone uploads stay responsive while it copies
    $rc = 'nice -n 15 ionice -c3 ' . escapeshellarg($rc);
    $cmd = $rc . ' copy gdrive: ' . escapeshellarg($dest . '/My Drive') . $common
        . ' --exclude-from ' . escapeshellarg(gd_exclude_file('My Drive'));
    if ($shared) $cmd .= ' ; ' . $rc . ' copy gdrive,shared_with_me: ' . escapeshellarg($dest . '/Shared with me') . $common
        . ' --exclude-from ' . escapeshellarg(gd_exclude_file('Shared with me'));
    // afterwards: index the new files so uploads / the duplicate finder know about them
    $cmd .= ' ; php ' . escapeshellarg(__DIR__ . '/fpscan.php') . ' ' . escapeshellarg($dest) . ' >/dev/null 2>&1 ; echo PICLOUD_DONE';
    $pid = gd_spawn($cmd, $log);
    gd_save_job(['pid' => $pid, 'started' => time(), 'user' => $u['name'], 'drive' => $drive, 'folder' => $folder,
        'rel' => $rel, 'shared' => (bool)$shared, 'nightly' => (bool)$nightly, 'finished' => 0]);
    return $pid;
}
function gd_status() {
    $job = gd_job();
    $running = !empty($job['pid']) && pid_alive($job['pid']);
    $log = gd_dir() . '/import.log';
    $stats = null; $errors = []; $done = false;
    if (is_file($log)) {
        $sz = fsize($log);
        $h = fopen($log, 'rb');
        if ($sz > 262144 && !big32($sz)) fseek($h, (int)($sz - 262144));
        $tail = stream_get_contents($h); fclose($h);
        foreach (explode("\n", $tail) as $line) {
            if ($line === '') continue;
            if (strpos($line, 'PICLOUD_DONE') !== false) { $done = true; continue; }
            $j = json_decode($line, true);
            if (!is_array($j)) continue;
            if (isset($j['stats'])) $stats = $j['stats'];
            if (isset($j['level']) && $j['level'] === 'error') $errors[] = (isset($j['object']) ? $j['object'] . ': ' : '') . $j['msg'];
        }
    }
    if (!$running && $done && !empty($job['pid']) && empty($job['finished'])) {
        $job['finished'] = time(); gd_save_job($job);
    }
    return ['installed' => gd_rclone() !== '', 'connected' => gd_connected(), 'running' => $running, 'job' => $job,
        'stats' => $stats, 'errors' => array_slice($errors, -8), 'error_count' => count($errors)];
}
// Remember files removed / renamed / moved inside the Google Drive import folder,
// so the next import does not bring them back from Google (Google itself is never touched).
function gd_exclude_file($sub) { return gd_dir() . '/removed-' . ($sub === 'Shared with me' ? 'shared' : 'mydrive') . '.txt'; }
function gd_glob_escape($s) { return preg_replace('/([\\\\*?\[\]{}])/', '\\\\$1', $s); }
function gd_note_removed($abs, $isDir) {
    $job = gd_job();
    if (empty($job['rel']) || empty($job['user'])) return;
    $owner = user_record($job['user']);
    if (!$owner) return;
    $dest = resolve($owner, $job['rel']);
    $real = realpath($abs);
    if ($dest === null || $real === false) return;
    foreach (['My Drive', 'Shared with me'] as $sub) {
        $base = realpath($dest . '/' . $sub);
        if ($base === false || strpos($real . '/', $base . '/') !== 0 || $real === $base) continue;
        $line = '/' . gd_glob_escape(substr($real, strlen($base) + 1)) . ($isDir ? '/**' : '');
        $f = gd_exclude_file($sub);
        $have = is_file($f) ? file($f, FILE_IGNORE_NEW_LINES) : [];
        if (!in_array($line, $have, true)) file_put_contents($f, $line . "\n", FILE_APPEND | LOCK_EX);
    }
}

// ================= Albums (collections that point at files, nothing is copied) =================
// ================= 360 player: converted panoramas of .insv / .insp, kept in SYS_DIR/v360 (oldest dropped past 40 GB) =================
function v360_dir() { $d = SYS_DIR . '/v360'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function v360_id($abs) { $st = @stat($abs); return substr(sha1($abs . '|' . ($st['size'] ?? 0) . '|' . ($st['mtime'] ?? 0)), 0, 20); }
function v360_state($id) { $j = json_decode((string)@file_get_contents(v360_dir() . "/$id.json"), true); return is_array($j) ? $j : []; }
function v360_put($id, $j) { @file_put_contents(v360_dir() . "/$id.json", json_encode($j), LOCK_EX); }
function v360_info($u, $rel) {
    $abs = resolve($u, clean_rel($rel));
    if ($abs === null || !is_file($abs)) fail('File not found', 404);
    $id = v360_id($abs);
    $s = v360_state($id);
    $state = $s['state'] ?? 'none';
    if ($state === 'working' && (empty($s['pid']) || !pid_alive($s['pid']))) $state = 'failed';
    if ($state === 'ready' && !is_file(v360_dir() . '/' . ($s['file'] ?? '-'))) $state = 'none';
    $photo = (bool)preg_match('/\.insp$/i', $abs);
    $out = ['state' => $state, 'progress' => $s['progress'] ?? 0, 'error' => $state === 'failed' ? ($s['error'] ?? 'Stopped') : '', 'type' => $photo ? 'image' : 'video', 'id' => $id];
    if ($state === 'ready') { $out['url'] = signed_url($u, 'v360/' . $s['file'], 'v360_file', 24); @touch(v360_dir() . '/' . $s['file']); }
    return $out;
}
function v360_start($u, $rel) {
    $i = v360_info($u, $rel);
    if ($i['state'] === 'ready' || $i['state'] === 'working') return;
    foreach (glob(v360_dir() . '/*.json') ?: [] as $f) {
        $j = json_decode((string)@file_get_contents($f), true);
        if (($j['state'] ?? '') === 'working' && !empty($j['pid']) && pid_alive($j['pid'])) fail('Another 360° video is being prepared — wait for it, then try again');
    }
    v360_put($i['id'], ['state' => 'working', 'progress' => 0]);
    $cmd = 'nice -n 15 ionice -c3 php ' . escapeshellarg(__DIR__ . '/v360.php') . ' ' . escapeshellarg($u['name']) . ' ' . escapeshellarg(clean_rel($rel));
    $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null & echo $!'));
    v360_put($i['id'], ['state' => 'working', 'progress' => 0, 'pid' => $pid]);
}
function v360_trim() {
    $files = glob(v360_dir() . '/*.{mp4,jpg}', GLOB_BRACE) ?: [];
    usort($files, function ($a, $b) { return filemtime($a) <=> filemtime($b); });
    $total = 0; foreach ($files as $f) $total += fsize($f);
    while ($total > 40 * 1073741824 && $files) { $f = array_shift($files); $total -= fsize($f); @unlink($f); }
}

/** a 360° photo / video: Insta360 .insv / .insp, or kept in a folder named 360 / Insta360 */
function is_360($rel) {
    if (preg_match('/\.(insv|insp)$/i', $rel)) return true;
    return (bool)preg_match('#(^|/)[^/]*(360|insta360)[^/]*/#i', $rel);
}
// ================= Places: GPS in photos / videos → town, state, country (offline, GeoNames) =================
function places_dir() { $d = SYS_DIR . '/places'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function places_key($u) { return preg_replace('/[^A-Za-z0-9_.-]/', '_', $u['name']); }
function places_load($u) { static $c = []; $k = $u['name']; if (!isset($c[$k])) { $j = json_decode((string)@file_get_contents(places_dir() . '/' . places_key($u) . '.json'), true); $c[$k] = is_array($j) ? $j : []; } return $c[$k]; }
function places_status($u) {
    $j = json_decode((string)@file_get_contents(places_dir() . '/' . places_key($u) . '.status.json'), true) ?: [];
    $j['running'] = !empty($j['pid']) && empty($j['finished']) && pid_alive($j['pid']);
    unset($j['pid']);
    $j['geo'] = is_file(SYS_DIR . '/geo/cities.txt');
    return $j;
}
/** GPS from a photo (EXIF) or a video (location tag): [lat, lon] or null */
function gps_of($abs) {
    $e = strtolower(pathinfo($abs, PATHINFO_EXTENSION));
    if (in_array($e, ['jpg', 'jpeg', 'insp', 'tif', 'tiff', 'dng'], true) && function_exists('exif_read_data')) {
        $x = @exif_read_data($abs, 'GPS');
        if (!$x || empty($x['GPSLatitude']) || empty($x['GPSLongitude'])) return null;
        $f = function ($v) { if (is_string($v) && strpos($v, '/') !== false) { list($a, $b) = explode('/', $v, 2); return (float)$b ? (float)$a / (float)$b : 0; } return (float)$v; };
        $dms = function ($a) use ($f) { return $f($a[0] ?? 0) + $f($a[1] ?? 0) / 60 + $f($a[2] ?? 0) / 3600; };
        $lat = $dms($x['GPSLatitude']) * (strtoupper($x['GPSLatitudeRef'] ?? 'N') === 'S' ? -1 : 1);
        $lon = $dms($x['GPSLongitude']) * (strtoupper($x['GPSLongitudeRef'] ?? 'E') === 'W' ? -1 : 1);
        return (abs($lat) < 0.0001 && abs($lon) < 0.0001) || abs($lat) > 90 || abs($lon) > 180 ? null : [round($lat, 5), round($lon, 5)];
    }
    if (in_array($e, ['mp4', 'mov', 'm4v', '3gp', 'insv'], true)) {
        $o = (string)@shell_exec('ffprobe -v error -show_entries format_tags=location,com.apple.quicktime.location.ISO6709 -of default=nw=1 ' . escapeshellarg($abs) . ' 2>/dev/null');
        if (preg_match('/([+-]\d+\.\d+)([+-]\d+\.\d+)/', $o, $m)) {
            $lat = (float)$m[1]; $lon = (float)$m[2];
            return abs($lat) < 0.0001 && abs($lon) < 0.0001 ? null : [round($lat, 5), round($lon, 5)];
        }
        // a DJI drone writes the position into a .SRT file next to the video
        $srt = dji_srt($abs);
        if (isset($srt['latitude'], $srt['longitude']) && abs((float)$srt['latitude']) > 0.0001) return [round((float)$srt['latitude'], 5), round((float)$srt['longitude'], 5)];
    }
    if (in_array($e, ['heic', 'heif', 'png', 'webp', 'mov', 'mp4'], true) && trim((string)@shell_exec('command -v exiftool'))) {
        $o = (string)@shell_exec('nice exiftool -n -s3 -fast2 -GPSLatitude -GPSLongitude ' . escapeshellarg($abs) . ' 2>/dev/null');
        $l = preg_split('/\s+/', trim($o));
        if (count($l) >= 2 && is_numeric($l[0]) && is_numeric($l[1]) && (abs((float)$l[0]) > 0.0001 || abs((float)$l[1]) > 0.0001)) return [round((float)$l[0], 5), round((float)$l[1], 5)];
    }
    return null;
}
/** the first reading of a DJI .SRT next to a video: iso, shutter, fnum, ev, focal_len, latitude, longitude, rel_alt, abs_alt, color_md */
function dji_srt($abs) {
    $base = preg_replace('/\.[^.\/]+$/', '', $abs);
    foreach (['.SRT', '.srt'] as $x) {
        if (!is_file($base . $x)) continue;
        $t = (string)@file_get_contents($base . $x, false, null, 0, 4000);
        $o = [];
        if (preg_match_all('/\[\s*([a-z_]+)\s*:\s*([^\]]+?)\s*\]/i', $t, $m, PREG_SET_ORDER)) foreach ($m as $k) { $o[strtolower($k[1])] = $k[2]; }
        if (preg_match('/rel_alt:\s*([-\d.]+)\s*abs_alt:\s*([-\d.]+)/', $t, $q)) { $o['rel_alt'] = $q[1]; $o['abs_alt'] = $q[2]; }
        if (preg_match('/GPS\s*\(([-\d.]+),\s*([-\d.]+)/', $t, $q) && !isset($o['latitude'])) { $o['longitude'] = $q[1]; $o['latitude'] = $q[2]; }
        return $o;
    }
    return [];
}
/** how it was shot (drone / camera mode): from the folder DJI saves it in, the file name, XMP and the frame rate */
function shot_mode($rel, $x, $fps = 0) {
    $p = strtolower($rel);
    foreach (['hyperlapse' => 'Hyperlapse', 'panorama' => 'Panorama', 'pano' => 'Panorama', 'quickshot' => 'QuickShots', 'mastershot' => 'MasterShots',
              'timelapse' => 'Timelapse', 'slow' => 'Slow motion', 'night' => 'Night', 'burst' => 'Burst', 'aeb' => 'AEB (bracketing)', 'hdr' => 'HDR',
              'dronie' => 'QuickShots: Dronie', 'rocket' => 'QuickShots: Rocket', 'circle' => 'QuickShots: Circle', 'helix' => 'QuickShots: Helix',
              'boomerang' => 'QuickShots: Boomerang', 'asteroid' => 'QuickShots: Asteroid', 'lrf' => 'Low-res proxy'] as $k => $v)
        if (preg_match('/(^|[\/_ -])' . $k . '/', $p)) return $v;
    foreach ($x as $k => $v) if (stripos($k, 'mode') !== false && is_scalar($v) && $v !== '' && stripos($k, 'flash') === false && stripos($k, 'metering') === false && stripos($k, 'white') === false && stripos($k, 'exposure') === false) return "$v";
    if (($x['ProjectionType'] ?? '') === 'equirectangular') return '360° / Panorama';
    if ($fps >= 100) return 'Slow motion (' . round($fps) . ' fps)';
    return '';
}
/** nearest town (GeoNames, population ≥ 1000) within ~40 km: [town, state, country] */
function geo_name($lat, $lon) {
    static $grid = null, $adm = [], $cty = [];
    if ($grid === null) {
        $grid = [];
        $dir = SYS_DIR . '/geo';
        foreach (@file("$dir/countryInfo.txt") ?: [] as $l) { if ($l[0] === "#") continue; $x = explode("\t", rtrim($l)); if (isset($x[4])) $cty[$x[0]] = trim($x[4]); }
        foreach (@file("$dir/admin1CodesASCII.txt") ?: [] as $l) { $x = explode("\t", rtrim($l)); if (isset($x[1])) $adm[$x[0]] = $x[1]; }
        $h = @fopen("$dir/cities.txt", 'r');
        while ($h && ($l = fgets($h)) !== false) {
            $x = explode("\t", $l);
            if (count($x) < 11) continue;
            $grid[(int)floor((float)$x[4]) . '|' . (int)floor((float)$x[5])][] = [(float)$x[4], (float)$x[5], $x[1], $x[8], $x[10], (int)$x[14]];
        }
        if ($h) fclose($h);
    }
    if (!$grid) return null;
    $best = null; $bd = 1e9;
    $cl = cos(deg2rad($lat));
    for ($a = -1; $a <= 1; $a++) for ($b = -1; $b <= 1; $b++) {
        foreach ($grid[((int)floor($lat) + $a) . '|' . ((int)floor($lon) + $b)] ?? [] as $c) {
            $d = ($c[0] - $lat) ** 2 + (($c[1] - $lon) * $cl) ** 2;
            if ($d < $bd) { $bd = $d; $best = $c; }
        }
    }
    if ($best === null || sqrt($bd) * 111 > 40) return null;
    return [$best[2], $adm[$best[3] . '.' . $best[4]] ?? '', $cty[$best[3]] ?? $best[3]];
}
/** read GPS of every photo / video once (new or changed files only) */
function places_scan($u) {
    $key = places_key($u);
    $file = places_dir() . "/$key.json";
    $idx = json_decode((string)@file_get_contents($file), true) ?: [];
    $stat = ['pid' => getmypid(), 'started' => time(), 'finished' => 0, 'done' => 0, 'found' => 0];
    $sv = function () use (&$stat, $key) { @file_put_contents(places_dir() . "/$key.status.json", json_encode($stat)); };
    $sv();
    $seen = [];
    foreach (user_drives($u) as $dn => $d) {
        if (drive_unmounted($d)) continue;
        $base = drive_root($u, $d);
        if (!is_dir($base)) continue;
        $it = new RecursiveIteratorIterator(new RecursiveCallbackFilterIterator(new RecursiveDirectoryIterator($base, FilesystemIterator::SKIP_DOTS),
            function ($f) { $n = $f->getFilename(); return $n[0] !== '.' && $n !== '$RECYCLE.BIN'; }), RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
        foreach ($it as $f) {
            if (!$f->isFile() || media_kind($f->getFilename()) === '') continue;
            $rel = $dn . substr($f->getPathname(), strlen($base));
            $seen[$rel] = 1;
            $sig = $f->getSize() . ':' . $f->getMTime();
            if (isset($idx[$rel]) && ($idx[$rel][0] ?? '') === $sig) continue;
            $g = gps_of($f->getPathname());
            $idx[$rel] = $g ? array_merge([$sig, $g[0], $g[1]], geo_name($g[0], $g[1]) ?? ['', '', '']) : [$sig];
            if ($g) $stat['found']++;
            if (++$stat['done'] % 200 === 0) { $sv(); @file_put_contents($file, json_encode($idx)); }
        }
    }
    foreach (array_keys($idx) as $r) if (!isset($seen[$r])) unset($idx[$r]);
    @file_put_contents("$file.tmp", json_encode($idx)); @rename("$file.tmp", $file);
    $stat['finished'] = time(); $stat['withGps'] = count(array_filter($idx, function ($x) { return count($x) > 1; })); $stat['files'] = count($idx);
    $sv();
}
/** files whose place (town / state / country) matches a word */
function places_match($u, $w) {
    $out = [];
    foreach (places_load($u) as $rel => $x) {
        if (count($x) < 6) continue;
        foreach ([$x[3], $x[4], $x[5]] as $n) if ($n !== '' && mb_stripos($n, $w) === 0 || ($n !== '' && mb_strlen($w) >= 4 && mb_stripos($n, $w) !== false)) { $out[$rel] = 1; break; }
    }
    return $out;
}
/** the places photos were taken, most photos first: [[name, count], …] */
function places_top($u, $n = 30) {
    $c = [];
    foreach (places_load($u) as $x) if (count($x) >= 6) { if ($x[3] !== '') $c[$x[3]] = ($c[$x[3]] ?? 0) + 1; if ($x[5] !== '') $c[$x[5]] = ($c[$x[5]] ?? 0) + 1; }
    arsort($c);
    $out = []; foreach (array_slice($c, 0, $n, true) as $k => $v) $out[] = [$k, $v];
    return $out;
}

// ================= Photo search =================
// Words in any order; every word must fit. A word fits when it is in the folder / file name (album, phone, camera,
// "Screenshots", "DJI"…), names an album the photo is in, is a video tag from Reels (drone, car, sunset…),
// or is a date: a month ("aug", "august"), a year ("2026"), "2026-08", "today", "yesterday", "last week", "last month".
// "photos" / "videos" pick the kind.
function media_search_parse($u, $q) {
    $q = mb_strtolower(trim((string)$q));
    if ($q === '') return null;
    $months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
    $s = ['words' => [], 'ranges' => [], 'kind' => '', 'albums' => [], 'tags' => [], 'places' => []];
    // phrases first
    $now = time();
    foreach (['last week' => [$now - 7 * 86400, $now + 86400], 'last month' => [strtotime('first day of last month 00:00'), strtotime('first day of this month 00:00')],
              'this month' => [strtotime('first day of this month 00:00'), $now + 86400], 'this year' => [mktime(0, 0, 0, 1, 1, (int)date('Y')), $now + 86400],
              'today' => [strtotime('today'), $now + 86400], 'yesterday' => [strtotime('yesterday'), strtotime('today')]] as $ph => $rg) {
        if (strpos($q, $ph) !== false) { $s['ranges'][] = [$rg]; $q = str_replace($ph, ' ', $q); }
    }
    $year = 0;
    if (preg_match('/\b(19|20)\d{2}\b/', $q, $m) && !preg_match('/\b(19|20)\d{2}-\d{1,2}\b/', $q)) $year = (int)$m[0];
    foreach (preg_split('/[\s,]+/u', $q) as $w) {
        if ($w === '') continue;
        if (preg_match('/^((?:19|20)\d{2})-(\d{1,2})$/', $w, $m)) { $y = (int)$m[1]; $mo = (int)$m[2]; $s['ranges'][] = [[mktime(0, 0, 0, $mo, 1, $y), mktime(0, 0, 0, $mo + 1, 1, $y)]]; continue; }
        if (preg_match('/^(19|20)\d{2}$/', $w)) {
            $hasMonth = false; foreach ($months as $mn) if (preg_match('/\b' . substr($mn, 0, 3) . '/', $q)) $hasMonth = true;
            if (!$hasMonth) $s['ranges'][] = [[mktime(0, 0, 0, 1, 1, (int)$w), mktime(0, 0, 0, 1, 1, (int)$w + 1)]];
            continue;
        }
        $mi = -1;
        foreach ($months as $i => $mn) if (mb_strlen($w) >= 3 && strpos($mn, $w) === 0) $mi = $i;
        if ($mi >= 0) {
            // that month in the given year, or in every year
            $opts = [];
            $years = $year ? [$year] : range((int)date('Y'), 2000, -1);
            foreach ($years as $y) $opts[] = [mktime(0, 0, 0, $mi + 1, 1, $y), mktime(0, 0, 0, $mi + 2, 1, $y)];
            $s['ranges'][] = $opts;
            continue;
        }
        if (in_array($w, ['photo', 'photos', 'picture', 'pictures', 'image', 'images', 'pic', 'pics'], true)) { $s['kind'] = 'image'; continue; }
        if (in_array($w, ['video', 'videos', 'movie', 'movies', 'clip', 'clips'], true)) { $s['kind'] = 'video'; continue; }
        if (in_array($w, ['in', 'of', 'from', 'the', 'and', 'my', 'on', 'at'], true)) continue;
        $s['words'][] = $w;
    }
    // albums whose name has a word → their files fit that word
    foreach ($s['words'] as $w) {
        foreach (albums_of($u) as $a) if (mb_strpos(mb_strtolower($a['name']), $w) !== false) foreach ($a['items'] ?? [] as $r) $s['albums'][$w][$r] = 1;
    }
    // places (GPS → town / state / country)
    foreach ($s['words'] as $w) { $m = places_match($u, $w); if ($m) $s['places'][$w] = $m; }
    // video tags learned by Reels (drone, car, sunset…)
    $dir = SYS_DIR . '/reels/' . preg_replace('/[^A-Za-z0-9_.-]/', '_', $u['name']) . '/index.json';
    if ($s['words'] && is_file($dir)) {
        $idx = json_decode((string)@file_get_contents($dir), true) ?: [];
        foreach ($idx as $r => $v) foreach ($s['words'] as $w) foreach ($v['tags'] ?? [] as $t) if (strpos($t, $w) === 0) { $s['tags'][$w][$r] = 1; break; }
    }
    return $s;
}
/** when it was taken: date in the file name (IMG_20240512_143015, PXL_…, DJI_…, Screenshot_2024-05-12…), else the
 *  YYYY-MM folder it sits in, else the file time */
function media_date($rel, $mtime) {
    $n = basename($rel);
    if (preg_match('/(?<!\d)((?:19[89]|20[0-3])\d)[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?:[-_ T.]?([01]\d|2[0-3])[-_.:]?([0-5]\d)[-_.:]?([0-5]\d))?/', $n, $m))
        return mktime((int)($m[4] ?? 0), (int)($m[5] ?? 0), (int)($m[6] ?? 0), (int)$m[2], (int)$m[3], (int)$m[1]);
    if (preg_match('#/((?:19|20)\d{2})-(0[1-9]|1[0-2])/[^/]+$#', $rel, $m)) {
        $y = (int)$m[1]; $mo = (int)$m[2];
        return ((int)date('Y', $mtime) === $y && (int)date('n', $mtime) === $mo) ? $mtime : mktime(12, 0, 0, $mo, 15, $y);
    }
    return $mtime;
}
function media_search_match(array $s, $rel, $kind, $mtime) {
    if ($s['kind'] !== '' && $kind !== $s['kind']) return false;
    if ($s['ranges']) $mtime = media_date($rel, $mtime);
    foreach ($s['ranges'] as $opts) {
        $ok = false;
        foreach ($opts as $rg) if ($mtime >= $rg[0] && $mtime < $rg[1]) { $ok = true; break; }
        if (!$ok) return false;
    }
    if ($s['words']) {
        $hay = mb_strtolower($rel);
        foreach ($s['words'] as $w) {
            if (mb_strpos($hay, $w) !== false) continue;
            if (isset($s['albums'][$w][$rel]) || isset($s['tags'][$w][$rel]) || isset($s['places'][$w][$rel])) continue;
            return false;
        }
    }
    return true;
}

function albums_all() { return load_json('albums.json'); }
function albums_save($a) { save_json('albums.json', $a); }
function albums_of($u) {
    $all = albums_all();
    return isset($all[$u['name']]) ? $all[$u['name']] : [];
}
function albums_put($u, $list) {
    $all = albums_all();
    $all[$u['name']] = array_values($list);
    albums_save($all);
}
/** per user: which albums come first and which are hidden */
function album_view($u) {
    $all = load_json('album_view.json');
    $v = isset($all[$u['name']]) && is_array($all[$u['name']]) ? $all[$u['name']] : [];
    return ['order' => isset($v['order']) ? $v['order'] : [], 'hidden' => isset($v['hidden']) ? $v['hidden'] : []];
}
function album_view_put($u, $v) {
    $all = load_json('album_view.json');
    $all[$u['name']] = $v;
    save_json('album_view.json', $all);
}
function album_find(&$list, $id) {
    foreach ($list as $i => $a) if ($a['id'] === $id) return $i;
    fail('Album not found', 404);
}
// keep albums correct when files are renamed / moved / deleted
function albums_path_changed($u, $old, $new) {
    $list = albums_of($u); $changed = false;
    foreach ($list as &$a) {
        $out = [];
        foreach ($a['items'] as $p) {
            if ($p === $old || strpos($p, $old . '/') === 0) {
                $changed = true;
                if ($new === null) continue;                         // deleted
                $p = $new . substr($p, strlen($old));                // renamed / moved
            }
            $out[] = $p;
        }
        $a['items'] = array_values(array_unique($out));
        if (!empty($a['cover']) && ($a['cover'] === $old || strpos($a['cover'], $old . '/') === 0)) {
            $a['cover'] = $new === null ? '' : $new . substr($a['cover'], strlen($old));
        }
    }
    unset($a);
    if ($changed) albums_put($u, $list);
}
// Automatic albums: one per phone album folder in the backups
//   <drive>/Camera Backup/<phone>/<album>/YYYY-MM/<file>   (Camera, Screenshots, DJI Album, WhatsApp Images …)
// Same album name from several phones / drives = one album. Always up to date; nothing to maintain.
// Returns [lowercase name => ['name' => ..., 'items' => [rel => mtime]]]
function auto_albums($u) {
    // cached: walking the whole photo library is slow (cleared when photos arrive / every 10 minutes)
    $cf = SYS_DIR . '/autoalbums/' . preg_replace('/[^a-z0-9_-]/i', '_', $u['name']) . '.json';
    if (is_file($cf) && filemtime($cf) > time() - 600 && filemtime($cf) > (int)@filemtime(SYS_DIR . '/autoalbums/.stale')) {
        $c = json_decode((string)file_get_contents($cf), true); if (is_array($c)) return $c;
    }
    $out = [];
    $skip = '/^(\d{4}(-\d{2})?|photos|videos|dcim|camera backup|camera import|\.thumbnails|thumbnails|cache|\.trash.*)$/i';
    foreach (photo_roots($u) as $rel => $abs) {
        $isBackup = preg_match('#/(Camera (Backup|Import)|Photos)$#', $rel);   // the first folder is the phone / camera, not an album
        if (!is_dir($abs)) continue;
            $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($abs, FilesystemIterator::SKIP_DOTS),
            RecursiveIteratorIterator::SELF_FIRST, RecursiveIteratorIterator::CATCH_GET_CHILD);
        $it->setMaxDepth(8);
        foreach ($it as $f) {
            if (!$f->isFile() || media_kind($f->getFilename()) === '') continue;
            if (strpos($f->getPathname(), '/Duplicates (review)/') !== false) continue;
            $sub = substr($f->getPath(), strlen($abs) + 1);        // folders between the root and the file
            if ($sub === false || $sub === '') { $name = basename($rel); }
            else {
                $parts = explode('/', $sub);
                if ($isBackup) array_shift($parts);                // Camera Backup/<phone>/… : the phone is not an album
                // the album is the deepest folder that is not a month / Photos / Videos folder
                $name = '';
                for ($k = count($parts) - 1; $k >= 0; $k--) if (!preg_match($skip, $parts[$k])) { $name = $parts[$k]; break; }
                if ($name === '' && !$isBackup) $name = basename($rel);
            }
            if ($name === '' || preg_match($skip, $name) || $name[0] === '.') continue;
            $k = mb_strtolower($name);
            if (!isset($out[$k])) $out[$k] = ['name' => $name, 'items' => []];
            $out[$k]['items'][$rel . '/' . substr($f->getPathname(), strlen($abs) + 1)] = $f->getMTime();
        }
    }
    foreach ($out as $k => $a) if (count($a['items']) < 2) unset($out[$k]);   // a single stray photo is not an album
    // each family member / user with an own folder: their phone's photos and videos as one album "<name>'s photos"
    if (empty($u['home'])) foreach (load_users() as $n => $x) {
        $x['home'] = !empty($x['home']) ? $x['home'] : (empty($x['admin']) ? $n : '');
        if ($n === $u['name'] || $x['home'] === '' || in_array($x['photos'] ?? 'album', ['timeline', 'hidden'], true)) continue;
        $o = user_record($n); if (!$o) continue;
        $items = [];
        foreach (photo_roots($o) as $rel => $abs) {
            list($dn) = split_rel($rel);
            $ud = user_drives($o);
            $realDn = $ud[$dn]['real'] ?? $dn;   // their one drive "Ali" is BIG1/ali for the admin
            $adminRel = $realDn . '/' . clean_rel($x['home']) . substr($rel, strlen($dn));   // the same folder as the admin sees it
            if (!is_dir($abs)) continue;
            $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($abs, FilesystemIterator::SKIP_DOTS),
                RecursiveIteratorIterator::SELF_FIRST, RecursiveIteratorIterator::CATCH_GET_CHILD);
            $it->setMaxDepth(8);
            foreach ($it as $f) {
                if (!$f->isFile() || media_kind($f->getFilename()) === '' || strpos($f->getPathname(), '/Duplicates (review)/') !== false) continue;
                $items[$adminRel . '/' . substr($f->getPathname(), strlen($abs) + 1)] = $f->getMTime();
                if (count($items) >= 50000) break 2;
            }
        }
        if ($items) $out['user:' . mb_strtolower($n)] = ['name' => ucfirst($n) . "'s photos", 'items' => $items, 'user' => $n];
    }
    if (!is_dir(dirname($cf))) @mkdir(dirname($cf), 0775, true);
    @file_put_contents($cf, json_encode($out), LOCK_EX);
    return $out;
}

/** the photo library: Camera Backup + Camera Import on every drive, folders you added to Photos,
 *  and phone / camera folders found on the drives (DCIM, Pictures, WhatsApp Images, Screenshots …) */
function photo_roots($u) {
    $roots = [];
    $mine = photo_folders($u);
    $only = photo_drives($u);   // the drives that are the photo library (empty = all)
    foreach (user_drives($u) as $dn => $d) {
        if (!empty($d['usb']) || drive_unmounted($d)) continue;
        if ($only && !in_array($dn, $only, true)) continue;
        $base = drive_root($u, $d);
        // Photos = the organised library · Albums = folders saved there (e.g. from the iPhone Files app) are albums with that name
        foreach (['Photos', 'Camera Backup', 'Camera Import', 'Albums'] as $f) if (is_dir("$base/$f")) $roots["$dn/$f"] = "$base/$f";
        foreach (photo_found($dn, $base) as $r) if (is_dir("$base/$r")) $roots["$dn/$r"] = "$base/$r";   // (remembered list: the folder may be gone)
    }
    // other people's own folders (a user with "Own folder", e.g. BIG1/Ali): their phone backups are not in this timeline —
    // they come as an album "Ali's photos" (or in the timeline / not at all: Users → Their photos in my Photos)
    foreach (other_user_homes($u) as $pfx => $how) {
        if ($how === 'timeline') continue;
        foreach (array_keys($roots) as $r) if (strpos($r . '/', $pfx . '/') === 0) unset($roots[$r]);
    }
    foreach ($mine as $r) { if ($only && !in_array(explode('/', $r)[0], $only, true)) continue; $a = resolve($u, $r); if ($a !== null && is_dir($a)) $roots[$r] = $a; }
    // a folder inside another one is already covered
    ksort($roots);
    $out = [];
    foreach ($roots as $r => $a) {
        foreach ($out as $r2 => $_) if (strpos($r . '/', $r2 . '/') === 0) continue 2;
        $out[$r] = $a;
    }
    return $out;
}
/** for a user who sees whole drives: the own folders of the other users, as "Drive/home" => album | timeline | hidden */
function other_user_homes($u) {
    if (!empty($u['home'])) return [];
    $out = [];
    $drives = user_drives($u);
    foreach (load_users() as $n => $x) {
        $x['home'] = !empty($x['home']) ? $x['home'] : (empty($x['admin']) ? $n : '');
        if ($n === $u['name'] || $x['home'] === '') continue;
        $how = in_array($x['photos'] ?? '', ['album', 'timeline', 'hidden'], true) ? $x['photos'] : 'album';
        foreach ($drives as $dn => $_) $out[$dn . '/' . clean_rel($x['home'])] = $how;
    }
    return $out;
}
/** which drives are the photo library (Settings: Photos → Photo folders); empty = every drive */
function photo_drives($u) { $j = load_json('photodrives.json'); $all = user_drives($u); return array_values(array_filter($j[$u['name']] ?? [], function ($d) use ($all) { return isset($all[$d]); })); }
function photo_drives_put($u, array $l) { $j = load_json('photodrives.json'); $j[$u['name']] = array_values(array_unique($l)); save_json('photodrives.json', $j); @touch(SYS_DIR . '/autoalbums/.stale'); }
/** folders the user added to Photos (folder menu → Show in Photos) */
function photo_folders($u) { $j = load_json('photofolders.json'); return array_values($j[$u['name']] ?? []); }
function photo_folders_put($u, array $l) { $j = load_json('photofolders.json'); $j[$u['name']] = array_values(array_unique($l)); save_json('photofolders.json', $j); @touch(SYS_DIR . '/autoalbums/.stale'); }
/** phone / camera folders on a drive (looked for 4 levels deep, remembered for 6 hours) */
function photo_found($dn, $base) {
    $cf = SYS_DIR . '/autoalbums/found-' . md5($base) . '.json';
    if (is_file($cf) && filemtime($cf) > time() - 21600) { $c = json_decode((string)file_get_contents($cf), true); if (is_array($c)) return $c; }
    $pat = '/^(DCIM|Camera|Pictures|Photos|WhatsApp Images|WhatsApp Video|WhatsApp Animated Gifs|Screenshots|Camera Roll|Snapchat|Instagram|Telegram Images|Telegram Video|Movies|DJI Album|Insta360OneX2|Insta360|100MEDIA|PRIVATE)$/i';
    $found = []; $stack = [['', 0]]; $seen = 0;
    while ($stack && $seen < 6000) {
        [$rel, $depth] = array_pop($stack);
        foreach (@scandir($base . ($rel === '' ? '' : "/$rel")) ?: [] as $n) {
            if ($n[0] === '.' || $n === 'lost+found' || !is_dir("$base/" . ($rel === '' ? '' : "$rel/") . $n)) continue;
            $seen++;
            $r2 = $rel === '' ? $n : "$rel/$n";
            if (in_array($n, ['Camera Backup', 'Camera Import', 'TV', 'Public apps'], true) && $rel === '') continue;
            if (preg_match($pat, $n) && !($rel === '' && preg_match('/^(Movies|Photos)$/i', $n))) { $found[] = $r2; continue; }
            if ($depth < 4) $stack[] = [$r2, $depth + 1];
        }
    }
    if (!is_dir(dirname($cf))) @mkdir(dirname($cf), 0775, true);
    @file_put_contents($cf, json_encode($found), LOCK_EX);
    return $found;
}
function auto_album_id($name) { return 'auto-' . b64url(mb_strtolower($name)); }
function auto_album_card($u, $a) {
    arsort($a['items']);
    $newest = array_key_first($a['items']);
    return ['id' => auto_album_id($a['name']), 'name' => $a['name'], 'count' => count($a['items']), 'auto' => true,
        'created' => $a['items'][$newest] ?? 0, 'cover' => $newest !== null ? signed_url($u, $newest, 'thumb') : null];
}
function album_card($u, $a) {
    $cover = !empty($a['cover']) ? $a['cover'] : (count($a['items']) ? $a['items'][count($a['items']) - 1] : '');
    return ['id' => $a['id'], 'name' => $a['name'], 'count' => count($a['items']), 'created' => $a['created'],
        'cover' => $cover !== '' ? signed_url($u, $cover, 'thumb') : null];
}

// ================= DLNA: show the TV lists on the home network ("Pi Cloud TV") =================
// One folder per user ("anwar TV") with links to the videos picked for TV. minidlna serves DLNA_DIR.
function tv_sync_dlna() {
    $root = rtrim(DLNA_DIR, '/');
    if (!is_dir($root) || !is_writable($root)) return false;
    $all = load_json('tv.json');
    $keep = [];
    foreach ($all as $user => $paths) {
        $u = user_record($user);
        if (!$u) continue;
        $dir = $root . '/' . preg_replace('/[^A-Za-z0-9 ._-]/', '', $user) . ' TV';
        $keep[basename($dir)] = 1;
        if (!is_dir($dir)) @mkdir($dir, 0755);
        $want = [];
        foreach ($paths as $rel) {
            $abs = resolve($u, $rel);
            if ($abs === null || !is_file($abs)) continue;
            $name = basename($abs);
            if (isset($want[$name])) $name = basename(dirname($abs)) . ' - ' . $name; // same name twice
            $want[$name] = $abs;
        }
        foreach (scandir($dir) as $f) {                       // remove links no longer wanted
            if ($f === '.' || $f === '..') continue;
            $p = "$dir/$f";
            if (!isset($want[$f]) || !is_link($p) || readlink($p) !== $want[$f]) @unlink($p);
        }
        foreach ($want as $name => $abs) if (!is_link("$dir/$name")) @symlink($abs, "$dir/$name");
    }
    foreach (scandir($root) as $f) {                           // users without a TV list any more
        if ($f === '.' || $f === '..' || isset($keep[$f]) || !is_dir("$root/$f")) continue;
        foreach (scandir("$root/$f") as $x) if ($x !== '.' && $x !== '..') @unlink("$root/$f/$x");
        @rmdir("$root/$f");
    }
    return true;
}

// ================= Import from a plugged-in USB disk / camera (copied locally on the server) =================
// "<dest drive>/Camera Import/<device>/<Photos|Videos>/<YYYY-MM>/<file>" ; files already in Pi Cloud are skipped.
function imp_dir() { $d = SYS_DIR . '/import'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function imp_job() { return load_json('import/job.json'); }
function imp_save($j) { save_json('import/job.json', $j); }
function imp_kind($name) {
    $e = strtolower(pathinfo($name, PATHINFO_EXTENSION));
    if (in_array($e, ['jpg','jpeg','png','heic','heif','webp','gif','dng','arw','cr2','cr3','nef','raf','rw2','orf','insp'])) return 'image';
    if (in_array($e, ['mp4','mov','mkv','m4v','avi','mts','m2ts','3gp','insv','360','webm'])) return 'video';
    if ($e === 'srt') return 'side';   // a drone's flight log (GPS, height, camera): copied next to its video
    return ''; // .lrv / .thm (camera previews) and other files
}
function imp_status() {
    $j = imp_job();
    if (!$j) return ['running' => false];
    $j['running'] = !empty($j['pid']) && pid_alive($j['pid']) && empty($j['finished']);
    unset($j['pid']);
    // speed, time taken and time left
    $end = !empty($j['finished']) ? $j['finished'] : time();
    $j['elapsed'] = max(0, $end - (int)($j['started'] ?? $end));
    $j['speed'] = $j['elapsed'] > 0 ? (int)round(($j['doneBytes'] ?? 0) / $j['elapsed']) : 0;
    $left = max(0, ($j['bytes'] ?? 0) - ($j['doneBytes'] ?? 0));
    $j['eta'] = $j['running'] && $j['speed'] > 0 ? (int)round($left / $j['speed']) : 0;
    return $j;
}
// ---- which camera / device is this? (folder structure and file names) ----
function usb_detect($abs, $label = '') {
    $l = strtolower($label);
    $names = [];
    $scan = function ($d, $depth) use (&$scan, &$names) {
        foreach (array_slice(@scandir($d) ?: [], 0, 200) as $f) {
            if ($f === '.' || $f === '..' || $f[0] === '.') continue;
            $names[] = $f;
            if ($depth < 2 && is_dir("$d/$f")) $scan("$d/$f", $depth + 1);
        }
    };
    $scan($abs, 0);
    $all = strtolower(implode('|', $names));
    if (strpos($l, 'insta') !== false || preg_match('/\.ins[vp]\b|camera01|insta360/', $all)) {
        if (preg_match('/\b(x[2-5]|one ?rs|one ?x2|go ?3|ace ?pro ?\d?|ace ?pro)\b/i', $label, $m)) return 'Insta360 ' . strtoupper(trim($m[1]));
        return 'Insta360';
    }
    if (strpos($l, 'dji') !== false || strpos($l, 'osmo') !== false || preg_match('/\bdji_\d|dji_[0-9a-z]+\.(mp4|jpg|dng)|\bdcim\|dji/', $all)) {
        if (strpos($l, 'pocket') !== false || strpos($all, 'pocket') !== false) return 'DJI Pocket';
        if (preg_match('/mini|air|mavic|avata/', $l . '|' . $all)) return 'DJI Drone';
        return 'DJI Action';
    }
    if (preg_match('/\d{3}gopro|\bg[hxop]\d{6}\.mp4|gopro/', $all . '|' . $l)) return 'GoPro';
    if (preg_match('/\d{3}canon|\d{3}nikon|\d{3}msdcf|\d{3}_fuji|\d{3}olymp|\d{3}_pana/', $all)) return 'Camera';
    if (strpos($all, 'dcim') !== false) return $label !== '' ? $label : 'Camera';
    return $label !== '' ? $label : 'USB disk';
}
/** The physical USB device a mounted disk belongs to: a camera that shows its own memory and its SD card as two
 *  disks gives both the same id. ['id' => USB port path, 'name' => product name] or null */
function usb_device($abs) {
    static $memo = [];
    if (isset($memo[$abs])) return $memo[$abs];
    $src = trim((string)@shell_exec('findmnt -nro SOURCE -T ' . escapeshellarg($abs) . ' 2>/dev/null'));
    if (!preg_match('#^/dev/([a-z]+)\d*$#', $src, $m) && !preg_match('#^/dev/(mmcblk\d+)#', $src, $m)) return $memo[$abs] = null;
    $sys = @realpath('/sys/block/' . $m[1]);
    if (!$sys) return $memo[$abs] = null;
    // .../usb2/2-1/2-1:1.0/host3/target3:0:0/3:0:0:1/block/sdd  → the USB device is .../usb2/2-1
    $id = preg_replace('#/[^/]*:[^/]*/host\d+/.*$#', '', $sys);
    if ($id === $sys) $id = preg_replace('#/host\d+/.*$#', '', $sys);
    $name = trim((string)@file_get_contents("$id/product"));
    if ($name === '') $name = trim((string)@file_get_contents('/sys/block/' . $m[1] . '/device/model'));
    $vendor = trim((string)@file_get_contents("$id/manufacturer"));
    return $memo[$abs] = ['id' => substr(sha1($id), 0, 12), 'name' => $name, 'vendor' => $vendor];
}
function usb_ident($abs) {
    $o = trim((string)shell_exec('findmnt -nro UUID,LABEL -T ' . escapeshellarg($abs) . ' 2>/dev/null'));
    $p = preg_split('/\s+/', $o, 2);
    $label = isset($p[1]) ? str_replace('\x20', ' ', $p[1]) : '';
    return ['uuid' => $p[0] ?? '', 'label' => $label];
}
function imp_devices() { return load_json('import/devices.json'); }
// remembers a device by its disk ID (UUID); without one, by its name
function usb_key($id, $label) { return $id['uuid'] !== '' ? $id['uuid'] : 'label:' . strtolower($label); }
// Info for the import dialog: detected device + remembered (or suggested) folder
function usb_info($u, $usbName) {
    $drives = user_drives($u);
    if (empty($drives[$usbName]['usb'])) fail('USB disk not found (unplugged?)', 404);
    $abs = rtrim($drives[$usbName]['path'], '/');
    $id = usb_ident($abs);
    $label = $id['label'] !== '' ? $id['label'] : preg_replace('/^USB /', '', $usbName);
    $device = usb_detect($abs, $label);
    $rem = imp_devices()[usb_key($id, $label)] ?? null;
    $target = $rem['target'] ?? null;
    if ($target !== null) { list($dn) = split_rel($target); if (!isset($drives[$dn]) || drive_unmounted($drives[$dn])) $target = null; }
    if ($target === null) {
        $dest = null;
        foreach ($drives as $n => $d) if (empty($d['usb']) && !drive_unmounted($d) && !empty($d['backup'])) $dest = $n;
        if ($dest === null) foreach ($drives as $n => $d) if (empty($d['usb']) && !drive_unmounted($d)) { $dest = $n; break; }
        $target = $dest === null ? '' : $dest . '/Camera Import/' . clean_name($device);
    }
    return ['disk' => disk_seen($abs, $usbName), 'uuid' => $id['uuid'], 'label' => $label, 'device' => $device, 'target' => $target,
            'remembered' => $rem !== null && $target === ($rem['target'] ?? ''), 'auto' => !empty($rem['auto']), 'last' => $rem['last'] ?? 0];
}
// $target = "Drive/folder/..." where files go (as <target>/<Photos|Videos>/<YYYY-MM>/file)
function imp_start($u, $usbName, $target, $all, $remember = true, $auto = false, $foreground = false, $layout = 'camera', array $folders = [], $dedupe = true) {
    $layout = in_array($layout, ['same', 'out', 'drive', 'd2d', 'merge'], true) ? $layout : 'camera';
    $j = imp_job();
    if (!empty($j['pid']) && pid_alive($j['pid']) && empty($j['finished'])) fail('An import is already running');
    $drives = user_drives($u);
    $names = array_values(array_filter(explode("\n", $usbName), 'strlen'));
    if ($layout === 'drive') {
        // MOVE A DRIVE: copy a whole Pi Cloud drive into a folder on another drive (admin), then check every file
        $n = $names[0] ?? '';
        $all = stored_drives(); $sd = null; $td = null;
        list($dn) = split_rel($target);
        foreach ($all as $d) { if ($d['name'] === $n) $sd = $d; if ($d['name'] === $dn) $td = $d; }
        if (!$sd || !$td || $n === $dn) fail('Pick two different Pi Cloud drives');
        if (drive_unmounted($sd) || drive_unmounted($td)) fail('Both drives must be connected');
        $sa = realpath($sd['path']); $ta = realpath($td['path']);
        if (!$sa || !$ta || strpos($ta . '/', $sa . '/') === 0 || strpos($sa . '/', $ta . '/') === 0) fail('Those two drives are on the same folder');
        $abs = $ta . '/' . substr($target, strlen($dn) + 1);
        if (!is_dir($abs) && !@mkdir($abs, 0775, true)) fail('Cannot write to ' . $target, 500);
        foreach (['stop', 'pause', 'skipfile'] as $f) @unlink(imp_dir() . "/$f");
        imp_save(['user' => $u['name'], 'src' => $n, 'dest' => $target, 'all' => true, 'layout' => 'drive', 'moveFrom' => $n, 'moveTo' => $dn, 'started' => time(),
                  'phase' => 'Counting files…', 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'copied' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0]);
        $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/import.php') . ' ' . escapeshellarg($u['name']) . ' '
             . escapeshellarg($n) . ' ' . escapeshellarg($target) . ' 1 drive ' . escapeshellarg('') . ' 0';
        $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null & echo $!'));
        $j = imp_job(); $j['pid'] = $pid; imp_save($j);
        return;
    }
    if ($layout === 'merge') {
        // MERGE DRIVES (admin): every picked drive's folders go straight into one drive, same folder names, merged
        $to = $target; $td = null; $all = stored_drives(); $srcs = [];
        foreach ($all as $d) if ($d['name'] === $to) $td = $d;
        if (!$td || drive_unmounted($td)) fail('Pick the big drive (connected)');
        $ta = realpath($td['path']);
        foreach ($names as $n) {
            $sd = null; foreach ($all as $d) if ($d['name'] === $n) $sd = $d;
            if (!$sd || $n === $to) fail('Not a Pi Cloud drive: ' . $n);
            if (drive_unmounted($sd)) fail('"' . $n . '" is not connected');
            $sa = realpath($sd['path']);
            if (!$sa || strpos($ta . '/', $sa . '/') === 0 || strpos($sa . '/', $ta . '/') === 0) fail('"' . $n . '" and "' . $to . '" are on the same folder');
            $srcs[] = $n;
        }
        if (!$srcs) fail('Pick the drives to merge');
        foreach (['stop', 'pause', 'skipfile', 'renamed.jsonl'] as $f) @unlink(imp_dir() . "/$f");
        imp_save(['user' => $u['name'], 'src' => implode(' + ', $srcs), 'dest' => $to, 'all' => true, 'layout' => 'merge', 'sources' => $srcs, 'mergeInto' => $to, 'started' => time(),
                  'phase' => 'Counting files…', 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'copied' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0]);
        $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/import.php') . ' ' . implode(' ', array_map('escapeshellarg', [$u['name'], implode("\n", $srcs), $to, '1', 'd2d', '', '0', '0']));
        $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null & echo $!'));
        $j = imp_job(); $j['pid'] = $pid; imp_save($j);
        return;
    }
    if ($layout === 'd2d') {
        // DRIVE → DRIVE (or folder → folder) on the server: one way, or both ways (nothing is ever deleted)
        $from = clean_rel($names[0] ?? ''); $to = clean_rel($target);
        $a = $from === '' ? null : resolve($u, $from); $b = $to === '' ? null : resolve($u, $to);
        if (!$a || !file_exists($a)) fail('Pick what to copy');
        if (!$b) fail('Pick where it goes');
        if (!is_dir($b) && !@mkdir($b, 0775, true)) fail('Cannot write to ' . $to, 500);
        $ra = realpath($a); $rb = realpath($b);
        if ($ra === $rb || strpos($rb . '/', $ra . '/') === 0 || (is_dir($ra) && strpos($ra . '/', $rb . '/') === 0)) fail('One folder is inside the other — pick two separate places');
        $both = $dedupe === 'both' && is_dir($ra);
        foreach (['stop', 'pause', 'skipfile'] as $f) @unlink(imp_dir() . "/$f");
        imp_save(['user' => $u['name'], 'src' => $from, 'dest' => $to, 'all' => true, 'layout' => 'd2d', 'both' => $both ? 1 : 0, 'pass' => 1, 'started' => time(),
                  'phase' => 'Counting files…', 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'copied' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0]);
        $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/import.php') . ' ' . implode(' ', array_map('escapeshellarg', [$u['name'], $from, $to, '1', 'd2d', '', '0', $both ? '1' : '0']));
        $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null & echo $!'));
        $j = imp_job(); $j['pid'] = $pid; imp_save($j);
        return;
    }
    if ($layout === 'out') {
        // copy OUT: Pi Cloud folders / files → a USB disk
        foreach ($names as $i => $n) {
            $n = $names[$i] = clean_rel($n);
            list($sd) = split_rel($n);
            $a = resolve($u, $n);
            if ($a === null || !file_exists($a) || !empty($drives[$sd]['usb'])) fail('Not found on Pi Cloud: ' . $n, 404);
        }
        if (!$names) fail('Pick what to copy');
        list($dn) = split_rel($target);
        if ($dn === '' || empty($drives[$dn]['usb'])) fail('Pick the USB disk to copy to');
        if (drive_unmounted($drives[$dn])) fail('That disk is not mounted any more');
        $abs = resolve($u, $target);
        if ($abs === null || (!is_dir($abs) && !@mkdir($abs, 0775, true))) fail('Cannot write to ' . $target, 500);
        foreach (['stop', 'pause', 'skipfile'] as $f) @unlink(imp_dir() . "/$f");
        imp_save(['user' => $u['name'], 'src' => 'Pi Cloud (' . count($names) . ' picked)', 'dest' => $target, 'all' => true, 'layout' => 'out', 'started' => time(),
                  'phase' => 'Counting files…', 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'copied' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0]);
        $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/import.php') . ' ' . escapeshellarg($u['name']) . ' '
             . escapeshellarg(implode("\n", $names)) . ' ' . escapeshellarg($target) . ' 1 out ' . escapeshellarg('') . ' 0';
        $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null & echo $!'));
        $j = imp_job(); $j['pid'] = $pid; imp_save($j);
        return;
    }
    foreach ($names as $n) if (empty($drives[$n]['usb'])) fail('USB disk not found (unplugged?): ' . $n, 404);
    if (!$names) fail('Pick what to copy from');
    $usbName = $names[0];
    $allNames = implode("\n", $names);
    list($dn) = split_rel($target);
    if ($dn === '' || !isset($drives[$dn]) || !empty($drives[$dn]['usb'])) fail('Pick a folder on a Pi Cloud drive to copy into');
    if (drive_unmounted($drives[$dn])) fail('Drive "' . $dn . '" is not mounted, pick another one');
    if (strpos($target, '/') === false && $layout === 'camera') $target .= '/Camera Import/' . clean_name(usb_detect(rtrim($drives[$usbName]['path'], '/')));
    if ($layout === 'same') $remember = false;   // a one-off copy: the camera settings of this disk stay as they are
    $abs = resolve($u, $target);
    if ($abs === null || (!is_dir($abs) && !@mkdir($abs, 0775, true))) fail('Cannot create ' . $target, 500);
    if ($remember) {
        $id = usb_ident(rtrim($drives[$usbName]['path'], '/'));
        $lbl = $id['label'] !== '' ? $id['label'] : preg_replace('/^USB /', '', $usbName);
        {
            $devs = imp_devices();
            $devs[usb_key($id, $lbl)] = ['target' => $target, 'user' => $u['name'], 'label' => $id['label'], 'auto' => (bool)$auto, 'all' => (bool)$all, 'last' => time()];
            save_json('import/devices.json', $devs);
        }
    }
    foreach (['stop', 'pause', 'skipfile'] as $f) @unlink(imp_dir() . "/$f");
    imp_save(['user' => $u['name'], 'src' => implode(' + ', $names), 'dest' => $target, 'all' => (bool)$all, 'layout' => $layout, 'started' => time(),
              'phase' => 'Counting files…', 'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'copied' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0]);
    $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/import.php') . ' ' . escapeshellarg($u['name']) . ' '
         . escapeshellarg($allNames) . ' ' . escapeshellarg($target) . ' ' . ($all ? '1' : '0')
         . ' ' . escapeshellarg($layout) . ' ' . escapeshellarg(implode("\n", $folders)) . ' ' . ($dedupe ? '1' : '0');
    if ($foreground) { // auto-import from the plug-in service: run here, this process is the job
        $j = imp_job(); $j['pid'] = getmypid(); $j['autoStarted'] = true; imp_save($j);
        passthru($cmd . ' > ' . escapeshellarg(imp_dir() . '/import.log') . ' 2>&1');
        return;
    }
    $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > ' . escapeshellarg(imp_dir() . '/import.log') . ' 2>&1 < /dev/null & echo $!'));
    $j = imp_job(); $j['pid'] = $pid; imp_save($j);
}

// ================= Two-way sync: <USB disk>/Camera Backup  <->  <drive>/Camera Backup =================
// A record of what was on both sides after the last sync tells "new" apart from "deleted":
//  - new on one side            -> copied to the other side (unless Pi Cloud already has the same content)
//  - moved on one side          -> the same move is made on the other side (found by content)
//  - deleted on one side        -> NOT copied back and NOT deleted automatically: listed for you to decide
// Nothing is ever deleted without you confirming it in the app.
function sync_dir() { $d = SYS_DIR . '/sync'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function sync_disks() { sync_dir(); return load_json('sync/disks.json'); }   // disk key -> {user, dest, auto, label}
function sync_state_key($diskKey, $user, $dest) { return substr(sha1("$diskKey|$user|$dest"), 0, 16); }
function sync_state($k) { sync_dir(); return load_json("sync/state-$k.json"); }
function sync_state_save($k, $s) { sync_dir(); save_json("sync/state-$k.json", $s); }
function sync_job() { sync_dir(); return load_json('sync/job.json'); }
function sync_job_save($j) { sync_dir(); save_json('sync/job.json', $j); }
function sync_running() { $j = sync_job(); return !empty($j['pid']) && pid_alive($j['pid']) && empty($j['finished']); }
// The USB drive + where it syncs to, for this user.
// $pairId '' / 'photos' = <USB>/Camera Backup <-> <dest>/Camera Backup;  otherwise one of the folder pairs you added
function sync_target($u, $usbName, $dest = '', $pairId = '') {
    $drives = user_drives($u);
    if (empty($drives[$usbName]['usb'])) fail('USB disk not found (unplugged?)', 404);
    $abs = rtrim($drives[$usbName]['path'], '/');
    $id = usb_ident($abs);
    $label = $id['label'] !== '' ? $id['label'] : preg_replace('/^USB /', '', $usbName);
    $key = usb_key($id, $label);
    $rem = sync_disks()[$key] ?? null;
    $mine = $rem && ($rem['user'] ?? '') === $u['name'];
    if ($pairId !== '' && $pairId !== 'photos') {
        $pair = null;
        foreach ($mine ? ($rem['pairs'] ?? []) : [] as $p) if ($p['id'] === $pairId) $pair = $p;
        if (!$pair) fail('Folder pair not found', 404);
        $usbRel = clean_rel($pair['usb']); $cloudRel = clean_rel($pair['cloud']);
        list($dest) = split_rel($cloudRel);
    } else {
        $pairId = 'photos';
        if ($dest === '' && $mine) $dest = $rem['dest'];
        if ($dest === '') foreach ($drives as $n => $d) if (empty($d['usb']) && !drive_unmounted($d) && !empty($d['backup'])) $dest = $n;
        if ($dest === '') foreach ($drives as $n => $d) if (empty($d['usb']) && !drive_unmounted($d)) { $dest = $n; break; }
        $usbRel = 'Camera Backup'; $cloudRel = "$dest/Camera Backup";
    }
    if ($dest === '' || !isset($drives[$dest]) || !empty($drives[$dest]['usb'])) fail('Pick a Pi Cloud drive to sync with');
    if (drive_unmounted($drives[$dest])) fail('Drive "' . $dest . '" is not mounted, pick another one');
    $cloud = resolve($u, $cloudRel);
    if ($cloud === null) fail('Cannot use that folder');
    return ['usb' => $usbName, 'usbAbs' => $abs, 'drive' => $usbRel === '' ? $abs : "$abs/$usbRel", 'usbRel' => $usbRel,
            'dest' => $dest, 'cloud' => $cloud, 'cloudRel' => $cloudRel, 'pair' => $pairId,
            'key' => $key, 'label' => $label,
            'state' => $pairId === 'photos' ? sync_state_key($key, $u['name'], $dest) : sync_state_key($key, $u['name'], "pair:$pairId|$cloudRel|$usbRel"),
            'auto' => !empty($rem['auto']) && $mine,
            'pairs' => $mine ? ($rem['pairs'] ?? []) : []];
}
// remember the disk for this user (keeps its folder pairs)
function sync_remember($u, $t, $auto = null, $dest = null) {
    $disks = sync_disks();
    $old = $disks[$t['key']] ?? [];
    if (($old['user'] ?? $u['name']) !== $u['name']) $old = [];
    $disks[$t['key']] = ['user' => $u['name'], 'dest' => $dest ?? ($old['dest'] ?? $t['dest']), 'label' => $t['label'],
        'auto' => $auto === null ? !empty($old['auto']) : (bool)$auto, 'last' => time(), 'pairs' => $old['pairs'] ?? []]
        + (isset($old['mirror']) ? ['mirror' => $old['mirror']] : []);
    save_json('sync/disks.json', $disks);
}
// ================= You can step in while a copy runs: pause / resume, skip this file, skip this folder, stop =================
// The app drops a flag file in the job's folder; the copy loops look at it every few MB.
function job_ctl_dir($kind) { return $kind === 'import' ? imp_dir() : sync_dir(); }
/** in a copy loop: waits while paused; returns 'skip' (this file), 'folder' (rest of this folder), 'stop' or '' */
function job_ctl($dir, array &$job, callable $save) {
    $paused = false;
    clearstatcache();                                  // PHP remembers file checks: look again for real
    while (is_file("$dir/pause")) {
        if (!$paused) { $paused = true; $job['paused'] = 1; $save(); }
        if (is_file("$dir/stop")) break;
        sleep(1);
        clearstatcache();
    }
    if ($paused) { $job['paused'] = 0; $save(); }
    if (is_file("$dir/stop")) return 'stop';
    if (is_file("$dir/skipfile")) { @unlink("$dir/skipfile"); return 'skip'; }
    if (is_file("$dir/skipfolder")) return 'folder';
    return '';
}

// ================= Backup drive mirror: the same top folders on the USB disk and on one Pi Cloud drive =================
// Each mirrored folder is a folder pair  <USB>/<Folder>  <->  <dest>/<Folder>  ("Camera Backup" is the built-in photos pair),
// synced one after another by syncall.php; deletions wait in each pair's review list (Sync screen).
const MIRROR_SKIP = ['system volume information', '$recycle.bin', 'lost+found', 'found.000', 'android', '.trashes', '.spotlight-v100', '.fseventsd'];
function mirror_top($abs) {
    $out = [];
    foreach (@scandir($abs) ?: [] as $f) {
        if ($f === '.' || $f === '..' || $f[0] === '.' || in_array(strtolower($f), MIRROR_SKIP, true) || !is_dir("$abs/$f") || is_link("$abs/$f")) continue;
        $out[] = $f;
    }
    return $out;
}
function mirror_info($u, $usbName, $dest) {
    $t = sync_target($u, $usbName, $dest);              // photos pair: also picks the default Pi Cloud drive
    $dest = $t['dest'];
    $cloudAbs = resolve($u, $dest);
    $onUsb = mirror_top($t['usbAbs']); $onCloud = $cloudAbs ? mirror_top($cloudAbs) : [];
    $pairs = [];
    foreach ($t['pairs'] as $p) if ($p['usb'] !== '' && $p['cloud'] === "$dest/" . $p['usb']) $pairs[$p['usb']] = $p['id'];
    $rem = sync_disks()[$t['key']] ?? [];
    $mirrored = $rem['mirror'] ?? null;               // chosen folders (null = never set up)
    $all = array_values(array_unique(array_merge($onUsb, $onCloud, ['Camera Backup'])));
    natcasesort($all);
    $folders = [];
    foreach ($all as $f) {
        $pid = $f === 'Camera Backup' ? 'photos' : ($pairs[$f] ?? null);
        $gone = 0;
        if ($pid !== null) {
            $tt = $pid === 'photos' ? $t : null;
            if ($tt === null) foreach ($t['pairs'] as $p) if ($p['id'] === $pid) $tt = ['state' => sync_state_key($t['key'], $u['name'], "pair:$pid|{$p['cloud']}|{$p['usb']}")];
            $st = sync_state($tt['state']);
            $gone = count($st['goneDrive'] ?? []) + count($st['goneCloud'] ?? []);
        }
        $folders[] = ['name' => $f, 'onUsb' => in_array($f, $onUsb, true), 'onCloud' => in_array($f, $onCloud, true),
            'on' => $mirrored === null ? (in_array($f, $onUsb, true) || in_array($f, ['Camera Backup', 'Camera Import'], true)) : in_array($f, $mirrored, true),
            'pair' => $pid, 'review' => $gone];
    }
    return ['usb' => $usbName, 'label' => $t['label'], 'dest' => $dest, 'folders' => $folders, 'setUp' => $mirrored !== null, 'last' => $rem['last'] ?? 0];
}
/** remember which folders to mirror; makes the folder pairs (no files are touched) */
function mirror_set($u, $usbName, $dest, array $folders) {
    $t = sync_target($u, $usbName, $dest);
    $dest = $t['dest'];
    sync_remember($u, $t, null, $dest);
    $disks = sync_disks();
    $d = &$disks[$t['key']];
    $folders = array_values(array_filter(array_map(function ($f) { return trim(str_replace(['/', '\\'], '', $f)); }, $folders), 'strlen'));
    $d['mirror'] = $folders;
    $have = [];
    foreach ($d['pairs'] as $p) $have[$p['usb'] . '|' . $p['cloud']] = 1;
    foreach ($folders as $f) {
        if ($f === 'Camera Backup' || isset($have["$f|$dest/$f"])) continue;
        $ua = $t['usbAbs'] . "/$f"; $ca = resolve($u, "$dest/$f");
        if ($ca === null) continue;
        if (!is_dir($ua)) @mkdir($ua, 0775, true);
        if (!is_dir($ca)) @mkdir($ca, 0775, true);
        $d['pairs'][] = ['id' => 'p' . bin2hex(random_bytes(3)), 'usb' => $f, 'cloud' => "$dest/$f", 'mirror' => 1];
    }
    // folders taken out of the mirror: forget their pairs (files stay as they are)
    $d['pairs'] = array_values(array_filter($d['pairs'], function ($p) use ($folders, $dest) {
        return empty($p['mirror']) || (in_array($p['usb'], $folders, true) && $p['cloud'] === "$dest/" . $p['usb']);
    }));
    unset($d);
    save_json('sync/disks.json', $disks);
    return mirror_info($u, $usbName, $dest);
}
/** quick look before syncing: files only on one side, per folder (by name + size, from the file lists) */
function mirror_preview($u, $usbName, $dest) {
    @set_time_limit(600);
    $i = mirror_info($u, $usbName, $dest);
    $t = sync_target($u, $usbName, $i['dest']);
    $out = []; $up = 0; $down = 0;
    foreach ($i['folders'] as $f) {
        if (!$f['on']) continue;
        $a = sync_scan($t['usbAbs'] . '/' . $f['name']);
        $ca = resolve($u, $i['dest'] . '/' . $f['name']);
        $b = $ca ? sync_scan($ca) : [];
        $n1 = 0; $s1 = 0; $n2 = 0; $s2 = 0;
        foreach ($a as $r => $x) if (!isset($b[$r])) { $n1++; $s1 += $x[0]; }
        foreach ($b as $r => $x) if (!isset($a[$r])) { $n2++; $s2 += $x[0]; }
        $out[] = ['name' => $f['name'], 'toCloud' => $n1, 'toCloudBytes' => $s1, 'toDrive' => $n2, 'toDriveBytes' => $s2];
        $up += $s1; $down += $s2;
    }
    return ['folders' => $out, 'toCloudBytes' => $up, 'toDriveBytes' => $down];
}
function mirror_start($u, $usbName, $dest) {
    if (sync_running() || mirror_running()) fail('A sync is already running');
    if (imp_status()['running'] ?? false) fail('An import is running — wait for it to finish');
    $i = mirror_info($u, $usbName, $dest);
    $ids = [];
    foreach ($i['folders'] as $f) if ($f['on'] && $f['pair'] !== null) $ids[] = [$f['pair'], $f['name']];
    if (!$ids) fail('Pick the folders to keep the same first');
    foreach (['pause', 'skipfile', 'skipfolder', 'stop'] as $f) @unlink(sync_dir() . "/$f");
    save_json('sync/queue.json', ['user' => $u['name'], 'usb' => $usbName, 'dest' => $i['dest'], 'items' => $ids, 'index' => 0, 'started' => time(), 'finished' => 0]);
    $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/syncall.php') . ' ' . escapeshellarg($u['name']) . ' ' . escapeshellarg($usbName) . ' ' . escapeshellarg($i['dest']);
    $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > ' . escapeshellarg(sync_dir() . '/syncall.log') . ' 2>&1 < /dev/null & echo $!'));
    $q = load_json('sync/queue.json'); $q['pid'] = $pid; save_json('sync/queue.json', $q);
}
function mirror_running() { $q = load_json('sync/queue.json'); return !empty($q['pid']) && pid_alive($q['pid']) && empty($q['finished']); }
function mirror_status() {
    $q = load_json('sync/queue.json');
    $q['running'] = !empty($q['pid']) && pid_alive($q['pid']) && empty($q['finished']);
    unset($q['pid']);
    $q['job'] = sync_status();
    return $q;
}

function sync_start($u, $usbName, $dest, $auto = null, $foreground = false, $pairId = '') {
    if (sync_running()) fail('A sync is already running');
    $t = sync_target($u, $usbName, $dest, $pairId);
    sync_remember($u, $t, $auto, $t['pair'] === 'photos' ? $t['dest'] : null);
    @unlink(sync_dir() . '/stop');
    sync_job_save(['user' => $u['name'], 'usb' => $usbName, 'dest' => $t['dest'], 'pair' => $t['pair'],
                   'what' => $t['pair'] === 'photos' ? 'Photos' : basename($t['cloudRel']), 'state' => $t['state'], 'started' => time(), 'phase' => 'Comparing…',
                   'files' => 0, 'bytes' => 0, 'done' => 0, 'doneBytes' => 0, 'toCloud' => 0, 'toDrive' => 0, 'moved' => 0, 'skipped' => 0, 'errors' => 0, 'finished' => 0]);
    $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/sync.php') . ' ' . escapeshellarg($u['name']) . ' ' . escapeshellarg($usbName) . ' '
         . escapeshellarg($t['dest']) . ' ' . escapeshellarg($t['pair']);
    if ($foreground) { $j = sync_job(); $j['pid'] = getmypid(); sync_job_save($j); passthru($cmd . ' > ' . escapeshellarg(sync_dir() . '/sync.log') . ' 2>&1'); return; }
    $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > ' . escapeshellarg(sync_dir() . '/sync.log') . ' 2>&1 < /dev/null & echo $!'));
    $j = sync_job(); $j['pid'] = $pid; sync_job_save($j);
}
function sync_status() {
    $j = sync_job();
    if (!$j) return ['running' => false];
    $j['running'] = !empty($j['pid']) && pid_alive($j['pid']) && empty($j['finished']);
    unset($j['pid']);
    $end = !empty($j['finished']) ? $j['finished'] : time();
    $j['elapsed'] = max(0, $end - (int)($j['started'] ?? $end));
    $j['speed'] = $j['elapsed'] > 0 ? (int)round(($j['doneBytes'] ?? 0) / $j['elapsed']) : 0;
    return $j;
}
// files under a folder: rel => [size, mtime]   (skips hidden / unfinished copies / system folders)
function sync_scan($root) {
    $out = [];
    if (!is_dir($root)) return $out;
    $it = new RecursiveIteratorIterator(new RecursiveCallbackFilterIterator(
        new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS),
        function ($f) { $n = $f->getFilename(); return $n[0] !== '.' && $n !== 'System Volume Information' && $n !== '$RECYCLE.BIN' && substr($n, -13) !== '.picloud-part'; }),
        RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
    foreach ($it as $f) if ($f->isFile() && !$f->isLink()) $out[substr($f->getPathname(), strlen($root) + 1)] = [fsize($f->getPathname()), $f->getMTime()];
    return $out;
}

// ================= Computer backup (Syncthing, receive only; see pi-setup/syncthing.sh) =================
// Each computer's folders go to  <backup drive>/Computers/<computer name>/<folder name>.
function st_home() { return SYS_DIR . '/syncthing'; }
function st_key() {
    static $k = null;
    if ($k !== null) return $k;
    $x = @file_get_contents(st_home() . '/config.xml');
    return $k = ($x && preg_match('#<apikey>([^<]+)</apikey>#', $x, $m)) ? $m[1] : '';
}
function st_installed() { return st_key() !== ''; }
function st_api($method, $path, $body = null) {
    $ch = curl_init('http://127.0.0.1:8384/rest/' . $path);
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_CUSTOMREQUEST => $method, CURLOPT_TIMEOUT => 10, CURLOPT_CONNECTTIMEOUT => 3,
        CURLOPT_HTTPHEADER => ['X-API-Key: ' . st_key(), 'Content-Type: application/json']]);
    if ($body !== null) curl_setopt($ch, CURLOPT_POSTFIELDS, json_encode($body));
    $out = curl_exec($ch);
    $code = curl_getinfo($ch, CURLINFO_HTTP_CODE);
    curl_close($ch);
    if ($out === false || $code >= 400) throw new Exception('Computer backup service not answering' . ($code ? " ($code)" : ''));
    $j = json_decode((string)$out, true);
    return $j === null ? [] : $j;
}
// drive that receives computer backups: the photo backup drive, else the first mounted drive
function st_drive() {
    $pick = null;
    foreach (stored_drives() as $d) if (!drive_unmounted($d) && !empty($d['backup'])) $pick = $d;
    if (!$pick) foreach (stored_drives() as $d) if (!drive_unmounted($d)) { $pick = $d; break; }
    return $pick;
}
// Folders a known computer wants to back up: add them here (receive only, ignore deletions, 30-day versions)
function st_accept_folders() {
    if (!st_installed()) return 0;
    $d = st_drive();
    if (!$d) return 0;
    $devs = [];
    foreach (st_api('GET', 'config/devices') as $x) $devs[$x['deviceID']] = $x['name'] ?: substr($x['deviceID'], 0, 7);
    $have = [];
    foreach (st_api('GET', 'config/folders') as $f) $have[$f['id']] = $f;
    $n = 0;
    foreach (st_api('GET', 'cluster/pending/folders') as $fid => $p) {
        foreach (($p['offeredBy'] ?? []) as $dev => $o) {
            if (!isset($devs[$dev])) continue;                  // only computers you accepted
            if (isset($have[$fid])) continue;
            $label = trim($o['label'] ?? '') ?: $fid;
            $path = rtrim($d['path'], '/') . '/Computers/' . clean_name($devs[$dev]) . '/' . clean_name($label);
            @mkdir($path, 0775, true);
            st_api('POST', 'config/folders', ['id' => $fid, 'label' => $label, 'path' => $path, 'type' => 'receiveonly',
                'ignoreDelete' => true, 'ignorePerms' => true, 'rescanIntervalS' => 3600, 'fsWatcherEnabled' => false,
                'devices' => [['deviceID' => $dev]], 'versioning' => ['type' => 'trashcan', 'params' => ['cleanoutDays' => '30']]]);
            $have[$fid] = true; $n++;
        }
    }
    return $n;
}

// ================= Google Takeout import (Google Photos export; see takeout.php) =================
function to_dir() { $d = SYS_DIR . '/takeout'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function to_job() { to_dir(); return load_json('takeout/job.json'); }
function to_job_save($j) { to_dir(); save_json('takeout/job.json', $j); }
function to_status() {
    $j = to_job();
    if (!$j) return ['running' => false];
    $j['running'] = !empty($j['pid']) && pid_alive($j['pid']) && empty($j['finished']);
    unset($j['pid']);
    $end = !empty($j['finished']) ? $j['finished'] : time();
    $j['elapsed'] = max(0, $end - (int)($j['started'] ?? $end));
    return $j;
}
// "Takeout/Google Photos/Album/x.jpg" (also "Google Fotos" etc.) -> "Album/x.jpg"
function to_rel_in_photos($name) {
    return preg_match('#(?:^|/)Google (?:Photos|Fotos|Foto|Фото)/(.+)$#u', $name, $m) ? $m[1] : null;
}
// the "Google Photos" folder inside an unpacked export, or null
function to_photos_dir($dir) {
    $dir = rtrim($dir, '/');
    if (preg_match('#/Google (Photos|Fotos|Foto)$#', $dir)) return $dir;
    foreach (['', '/Takeout'] as $sub) foreach (glob($dir . $sub . '/Google {Photos,Fotos,Foto}', GLOB_BRACE | GLOB_ONLYDIR) ?: [] as $g) return $g;
    return null;
}
// Google's JSON side file for a photo. Names seen in exports:
//   IMG_1.jpg.json · IMG_1.jpg.supplemental-metadata.json · long names cut at 46/51 characters (…supplemental-met.json)
//   IMG_1(1).jpg -> IMG_1.jpg(1).json / IMG_1.jpg.supplemental-metadata(1).json · IMG_1-edited.jpg uses IMG_1.jpg's file
function to_sidecar($dir, $name, array $jsons) {
    if (!$jsons) return null;
    $set = array_flip($jsons);
    $try = function ($n) use ($set, $jsons) {
        foreach (["$n.json", "$n.supplemental-metadata.json"] as $c) if (isset($set[$c])) return $c;
        // cut names: the json's name (without .json) is the start of "<name>.supplemental-metadata"
        $full = "$n.supplemental-metadata"; $best = null;
        foreach ($jsons as $j) {
            $stem = substr($j, 0, -5);
            if (strlen($stem) >= 10 && strpos($full, $stem) === 0 && (!$best || strlen($stem) > strlen($best) - 5)) $best = $j;
        }
        return $best;
    };
    if (preg_match('/^(.*)\((\d+)\)(\.[^.]+)$/', $name, $m)) {           // IMG(1).jpg
        foreach (["{$m[1]}{$m[3]}({$m[2]}).json", "{$m[1]}{$m[3]}.supplemental-metadata({$m[2]}).json"] as $c) if (isset($set[$c])) return $c;
    }
    if ($r = $try($name)) return $r;
    $orig = preg_replace('/-(edited|bearbeitet|modifié)(\.[^.]+)$/i', '$2', $name);
    if ($orig !== $name && ($r = $try($orig))) return $r;
    $noext = preg_replace('/\.[^.]+$/', '', $name);                    // some exports: IMG_1.json
    return isset($set["$noext.json"]) ? "$noext.json" : null;
}
function to_taken_time($json) {
    if (!is_array($json)) return 0;
    foreach (['photoTakenTime', 'creationTime'] as $k) if (!empty($json[$k]['timestamp']) && (int)$json[$k]['timestamp'] > 86400) return (int)$json[$k]['timestamp'];
    return 0;
}
// only ever used on the import's own temporary folder
function to_rmtree($p) {
    if (strpos($p, '/.picloud-takeout-tmp') === false || !file_exists($p)) return;
    if (is_dir($p) && !is_link($p)) { foreach (scandir($p) as $n) if ($n !== '.' && $n !== '..') to_rmtree("$p/$n"); @rmdir($p); }
    else @unlink($p);
}
function to_start($u, $srcRel, $dstRel, $skipPhone) {
    $j = to_job();
    if (!empty($j['pid']) && pid_alive($j['pid']) && empty($j['finished'])) fail('A Takeout import is already running');
    $srcRel = clean_rel($srcRel); $dstRel = clean_rel($dstRel);
    $src = resolve($u, $srcRel);
    if ($src === null || !is_dir($src)) fail('Folder not found', 404);
    list($dn) = split_rel($dstRel);
    $drives = user_drives($u);
    if ($dn === '' || !isset($drives[$dn]) || strpos($dstRel, '/') === false) fail('Pick a folder on a Pi Cloud drive for the photos');
    if (drive_unmounted($drives[$dn])) fail('Drive "' . $dn . '" is not mounted');
    @unlink(to_dir() . '/stop');
    to_job_save(['user' => $u['name'], 'src' => $srcRel, 'dest' => $dstRel, 'started' => time(), 'phase' => 'Starting…', 'finished' => 0]);
    $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/takeout.php') . ' ' . escapeshellarg($u['name']) . ' '
         . escapeshellarg($srcRel) . ' ' . escapeshellarg($dstRel) . ' ' . ($skipPhone ? '1' : '0');
    $pid = (int)trim((string)shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > ' . escapeshellarg(to_dir() . '/takeout.log') . ' 2>&1 < /dev/null & echo $!'));
    $j = to_job(); $j['pid'] = $pid; to_job_save($j);
}

// ================= Performance history (sampled every minute by perf.php from cron) =================
// Counters since boot: network received / sent, disk read / written (bytes)
function perf_counters() {
    $rx = 0; $tx = 0; $rd = 0; $wr = 0;
    foreach (explode("\n", read_file_trim('/proc/net/dev')) as $l) {
        if (!preg_match('/^\s*([^:\s]+):\s*(.*)$/', $l, $m) || $m[1] === 'lo' || strpos($m[1], 'docker') === 0 || strpos($m[1], 'veth') === 0) continue;
        $f = preg_split('/\s+/', trim($m[2]));
        $rx += (float)$f[0]; $tx += (float)$f[8];
    }
    foreach (explode("\n", read_file_trim('/proc/diskstats')) as $l) {
        $f = preg_split('/\s+/', trim($l));
        if (count($f) < 10 || !preg_match('/^(sd[a-z]+|nvme\d+n\d+|mmcblk\d+|vd[a-z]+)$/', $f[2])) continue;
        $rd += (float)$f[5] * 512; $wr += (float)$f[9] * 512;
    }
    return ['rx' => $rx, 'tx' => $tx, 'rd' => $rd, 'wr' => $wr, 't' => microtime(true)];
}
function perf_file() { return SYS_DIR . '/perf.jsonl'; }
// Points for the last $secs seconds, at most ~$max points (averaged when there are more)
function perf_history($secs, $max = 360) {
    $f = perf_file(); $from = time() - $secs; $pts = [];
    if (!is_file($f)) return [];
    // only read the tail of the file that can contain the range (1 line ≈ 120 bytes, 1 per minute)
    $h = fopen($f, 'rb'); $size = fsize($f);
    $need = (int)min($size, ($secs / 60 + 10) * 160);
    if ($size > $need) fseek($h, (int)($size - $need));
    $data = stream_get_contents($h); fclose($h);
    foreach (explode("\n", $data) as $l) { $p = json_decode($l, true); if (is_array($p) && $p['t'] >= $from) $pts[] = $p; }
    $n = count($pts);
    if ($n <= $max) return $pts;
    $step = $n / $max; $out = [];
    for ($i = 0; $i < $max; $i++) {
        $grp = array_slice($pts, (int)floor($i * $step), max(1, (int)floor(($i + 1) * $step) - (int)floor($i * $step)));
        $avg = ['t' => $grp[count($grp) - 1]['t']];
        foreach (['cpu', 'mem', 'temp', 'load', 'rx', 'tx', 'rd', 'wr'] as $k) {
            $vals = array_filter(array_column($grp, $k), function ($v) { return $v !== null; });
            $avg[$k] = $vals ? round(array_sum($vals) / count($vals), 1) : null;
        }
        $out[] = $avg;
    }
    return $out;
}


// ================= Run an admin helper as root =================
// Newer Ubuntu sandboxes Apache (sudo blocked, /etc read-only), so requests go through a small root queue
// (picloud-rootq, started by systemd). Older systems without the queue use sudo directly.
// Returns [exit code, output].
function root_run($tool, array $args, $timeout = 60, $stdin = null) {
    $q = SYS_DIR . '/rootq';
    if (is_file('/etc/picloud/rootq') && is_dir($q) && is_writable($q)) {
        $id = bin2hex(random_bytes(8));
        $old = umask(0077);   // the request may hold a password: only Apache + root can read it
        file_put_contents("$q/$id.tmp", json_encode(['tool' => $tool, 'args' => array_values(array_map('strval', $args))] + ($stdin !== null ? ['stdin' => (string)$stdin] : [])));
        umask($old);
        rename("$q/$id.tmp", "$q/$id.req");
        $end = microtime(true) + $timeout;
        while (microtime(true) < $end) {
            usleep(150000);
            if (is_file("$q/$id.res")) {
                $r = json_decode((string)@file_get_contents("$q/$id.res"), true); @unlink("$q/$id.res");
                return [(int)($r['rc'] ?? 1), (string)($r['out'] ?? '')];
            }
        }
        @unlink("$q/$id.req");
        return [124, 'The server helper did not answer (is picloud-rootq.path running? sudo bash pi-setup/install.sh)'];
    }
    $cmd = 'sudo -n /usr/local/bin/' . $tool;
    foreach ($args as $a) $cmd .= ' ' . escapeshellarg((string)$a);
    if ($stdin !== null) {
        $p = proc_open($cmd . ' 2>&1', [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], $pipes);
        if (!is_resource($p)) return [1, 'could not start ' . $tool];
        fwrite($pipes[0], (string)$stdin); fclose($pipes[0]);
        $out = stream_get_contents($pipes[1]); fclose($pipes[1]);
        return [proc_close($p), trim((string)$out)];
    }
    exec($cmd . ' 2>&1', $o, $rc);
    return [$rc, implode("\n", $o)];
}


// Bigger upload pieces at home (no Cloudflare in between, which allows max 100 MB per request): fewer round trips, faster
function chunk_for_request() {
    $ip = $_SERVER['REMOTE_ADDR'] ?? '';
    $viaCf = !empty($_SERVER['HTTP_CF_CONNECTING_IP']) || !empty($_SERVER['HTTP_CF_RAY']);
    $lan = !$viaCf && preg_match('/^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.|::1|fe80:|fd)/', $ip);
    return $lan ? 64 * 1024 * 1024 : CHUNK_SIZE;
}


// ================= Activity: everything running on the server (shown in the apps) =================
// SYS_DIR/activity/<id>.json = {id, user, kind, label, started, total, done, updated, pid?}
function act_dir() { $d = SYS_DIR . '/activity'; if (!is_dir($d)) @mkdir($d, 0770, true); return $d; }
function act_file($id) { return act_dir() . '/' . preg_replace('/[^A-Za-z0-9_-]/', '', $id) . '.json'; }
function act_put($id, array $data, $throttle = 1) {
    static $last = [];
    if ($throttle && isset($last[$id]) && microtime(true) - $last[$id] < $throttle && empty($data['force'])) return;
    $last[$id] = microtime(true);
    $f = act_file($id);
    $old = is_file($f) ? (json_decode((string)@file_get_contents($f), true) ?: []) : [];
    $rec = array_merge(['id' => $id, 'started' => time()], $old, $data, ['updated' => time()]);
    unset($rec['force']);
    @file_put_contents($f, json_encode($rec), LOCK_EX);
}
function act_end($id) { @unlink(act_file($id)); }
function act_list($u) {
    $out = [];
    foreach (glob(act_dir() . '/*.json') ?: [] as $f) {
        $a = json_decode((string)@file_get_contents($f), true);
        if (!$a) continue;
        $alive = !empty($a['pid']) ? pid_alive($a['pid']) : (time() - ($a['updated'] ?? 0) < 90);
        if (!$alive) { @unlink($f); continue; }
        $out[] = $a;
    }
    $sj = sync_status();
    if (!empty($sj['running'])) $out[] = ['id' => 'sync', 'user' => $sj['user'] ?? '', 'kind' => 'sync', 'label' => 'Syncing ' . ($sj['usb'] ?? '') . ' ⇄ ' . ($sj['dest'] ?? '') . ' · ' . ($sj['phase'] ?? ''),
        'started' => $sj['started'] ?? time(), 'total' => $sj['bytes'] ?? 0, 'done' => $sj['doneBytes'] ?? 0, 'updated' => time()];
    $j = imp_status();
    if (!empty($j['running'])) $out[] = ['id' => 'import', 'user' => $j['user'] ?? '', 'kind' => 'import', 'label' => 'Importing ' . ($j['src'] ?? '') . ' → ' . ($j['dest'] ?? ''),
        'started' => $j['started'] ?? time(), 'total' => $j['bytes'] ?? 0, 'done' => $j['doneBytes'] ?? 0, 'updated' => time()];
    if (!empty($u['admin'])) {
        $g = gd_status();
        if (!empty($g['running'])) { $st = $g['stats'] ?: [];
            $out[] = ['id' => 'gdrive', 'user' => $g['job']['user'] ?? '', 'kind' => 'gdrive', 'label' => 'Google Drive import', 'started' => $g['job']['started'] ?? time(),
                'total' => (float)($st['totalBytes'] ?? 0), 'done' => (float)($st['bytes'] ?? 0), 'speedNow' => (float)($st['speed'] ?? 0), 'updated' => time()]; }
    }
    foreach ($out as &$a) {
        $el = max(1, time() - (int)$a['started']);
        $a['elapsed'] = $el;
        $a['speed'] = isset($a['speedNow']) ? (int)$a['speedNow'] : (int)(($a['done'] ?? 0) / $el);
        $left = max(0, ($a['total'] ?? 0) - ($a['done'] ?? 0));
        $a['eta'] = $a['speed'] > 0 && $left > 0 ? (int)($left / $a['speed']) : null;
        $a['mine'] = ($a['user'] ?? '') === $u['name'];
        unset($a['pid']);
    }
    unset($a);
    if (empty($u['admin'])) $out = array_values(array_filter($out, function ($a) { return $a['mine']; }));
    return $out;
}
function path_size($p) { return is_dir($p) ? dir_size($p) : (is_file($p) ? fsize($p) : 0); }


// CPU temperature: Raspberry Pi thermal zone, or the processor sensor on a PC (AMD k10temp / Intel coretemp)
/** What temperature is normal for THIS processor. Laptop / mini-PC chips are built to run hot:
 *  AMD Ryzen 5000 U/H (e.g. 5700U, 5800H, 5825U) are rated up to 95 °C (Tjmax) and sit at 85–92 °C under full load
 *  by design (they boost until they reach the limit). Desktop Ryzen 5000 X: 90 °C. Raspberry Pi: 85 °C.
 *  max = the chip's limit (it slows itself down there) · warm = busy · hot = close to the limit */
function temp_limits() {
    static $r = null;
    if ($r !== null) return $r;
    $model = '';
    foreach (explode("\n", read_file_trim('/proc/cpuinfo')) as $l) if (preg_match('/^(model name|Model)\s*:\s*(.+)$/', $l, $m)) { $model = trim($m[2]); break; }
    $max = 95;
    if (preg_match('/raspberry|bcm27|bcm28/i', $model) || is_file('/usr/bin/vcgencmd')) $max = 85;
    elseif (preg_match('/ryzen\s+\d\s+(pro\s+)?\d{4}(x3d|x)\b/i', $model)) $max = 90;      // desktop 5800X, 5600X …
    elseif (preg_match('/ryzen.*\d{4}(u|h|hs|hx|g|ge)\b/i', $model)) $max = 95;               // laptop / mini-PC / APU
    elseif (preg_match('/intel/i', $model)) $max = 100;
    $r = ['max' => $max, 'warm' => $max - 20, 'hot' => $max - 5, 'cpu' => $model];
    return $r;
}
function cpu_temp() {
    foreach (glob('/sys/class/hwmon/hwmon*/name') ?: [] as $n) {
        if (!in_array(read_file_trim($n), ['k10temp', 'coretemp', 'zenpower', 'cpu_thermal'], true)) continue;
        $v = (int)read_file_trim(dirname($n) . '/temp1_input');
        if ($v > 0) return round($v / 1000, 1);
    }
    foreach (glob('/sys/class/thermal/thermal_zone*/temp') ?: [] as $t) { $v = (int)read_file_trim($t); if ($v > 0) return round($v / 1000, 1); }
    return null;
}

// ================= History: what happened (uploads, backups, imports, copies, errors) for the landing page recap =================
function hist_file() { return SYS_DIR . '/history.jsonl'; }
function hist_add(array $e) {
    $e['t'] = time();
    $f = hist_file();
    @file_put_contents($f, json_encode($e) . "\n", FILE_APPEND | LOCK_EX);
    if (@filesize($f) > 3000000) { $l = @file($f) ?: []; @file_put_contents($f, implode('', array_slice($l, -15000)), LOCK_EX); }
}
function hist_read($since) {
    $f = hist_file(); $out = [];
    if (!is_file($f)) return $out;
    $h = fopen($f, 'rb'); $size = fsize($f);
    if ($size > 2500000) fseek($h, (int)($size - 2500000));
    foreach (explode("\n", stream_get_contents($h)) as $l) { $e = json_decode($l, true); if (is_array($e) && ($e['t'] ?? 0) >= $since) $out[] = $e; }
    fclose($h);
    return $out;
}
// Summary for the home screen: last N days of backups / uploads / imports / copies, speed, errors, recently added
function recap($u, $days = 7) {
    $since = strtotime('today') - ($days - 1) * 86400;
    $ev = hist_read($since);
    if (empty($u['admin'])) $ev = array_values(array_filter($ev, function ($e) use ($u) { return ($e['user'] ?? '') === $u['name']; }));
    $perDay = [];
    for ($i = 0; $i < $days; $i++) { $d = date('Y-m-d', $since + $i * 86400); $perDay[$d] = ['day' => $d, 'bytes' => 0, 'files' => 0]; }
    $k = ['backup' => ['files' => 0, 'bytes' => 0, 'photos' => 0, 'videos' => 0], 'upload' => ['files' => 0, 'bytes' => 0], 'import' => ['files' => 0, 'bytes' => 0, 'runs' => 0], 'copy' => ['runs' => 0, 'bytes' => 0]];
    $secs = 0; $bytes = 0; $errors = []; $recent = []; $lastBackup = 0;
    foreach ($ev as $e) {
        $kind = $e['kind'] ?? '';
        $b = (float)($e['bytes'] ?? 0);
        if (empty($e['ok'])) { $errors[] = ['t' => $e['t'], 'kind' => $kind, 'label' => $e['label'] ?? $kind, 'error' => $e['error'] ?? 'failed']; continue; }
        $day = date('Y-m-d', $e['t']);
        if (in_array($kind, ['backup', 'upload', 'import'], true) && isset($perDay[$day])) { $perDay[$day]['bytes'] += $b; $perDay[$day]['files'] += (int)($e['files'] ?? 1); }
        if ($kind === 'backup') { $k['backup']['files']++; $k['backup']['bytes'] += $b; if (($e['media'] ?? '') === 'image') $k['backup']['photos']++; if (($e['media'] ?? '') === 'video') $k['backup']['videos']++; $lastBackup = max($lastBackup, $e['t']); }
        elseif ($kind === 'upload') { $k['upload']['files']++; $k['upload']['bytes'] += $b; }
        elseif ($kind === 'import') { $k['import']['runs']++; $k['import']['files'] += (int)($e['files'] ?? 0); $k['import']['bytes'] += $b; }
        elseif ($kind === 'copy' || $kind === 'move') { $k['copy']['runs']++; $k['copy']['bytes'] += $b; }
        if (!empty($e['secs']) && $b > 0) { $secs += (float)$e['secs']; $bytes += $b; }
        if (($kind === 'backup' || $kind === 'upload') && !empty($e['path'])) $recent[] = $e;
    }
    // recently added files that still exist, newest first, with thumbnails
    $items = []; $seen = [];
    foreach (array_reverse($recent) as $e) {
        if (count($items) >= 12 || isset($seen[$e['path']])) continue;
        $seen[$e['path']] = 1;
        $abs = resolve($u, $e['path']);
        if (!$abs || !is_file($abs)) continue;
        $items[] = ['name' => basename($e['path']), 'path' => $e['path'], 'type' => 'file', 'size' => fsize($abs), 'mtime' => (int)@filemtime($abs), 't' => $e['t']];
    }
    return ['days' => array_values($perDay), 'totals' => $k, 'avgSpeed' => $secs > 0 ? (int)($bytes / $secs) : 0,
            'errors' => array_slice(array_reverse($errors), 0, 8), 'errorCount' => count($errors), 'lastBackup' => $lastBackup,
            'recent' => add_urls($u, $items), 'uptime' => (int)floatval(read_file_trim('/proc/uptime')), 'host' => gethostname()];
}

// ---------- PUBLIC PAGE: one open folder + items staff chose to show, no login (public.php) ----------
function pub_cfg() {
    $c = load_json('public.json');
    return $c + ['on' => false, 'title' => 'Pi Cloud', 'owner' => '', 'path' => '', 'upload' => true, 'hash' => '', 'items' => [],
                 'url' => '', 'links' => [], 'showApp' => true, 'sharing' => true, 'senders' => []];
}
/** true when this request came in on the public port (8088 vhost sets PICLOUD_PUBLIC) */
function pub_port() {
    return ($_SERVER['PICLOUD_PUBLIC'] ?? getenv('PICLOUD_PUBLIC')) === '1';
}
function pub_save($c) { save_json('public.json', $c); }
/** absolute folder of the open public folder (created if missing), or null */
function pub_root($c) {
    if (empty($c['on']) || $c['path'] === '' || !($o = user_record($c['owner']))) return null;
    $p = abs_path($o, clean_rel($c['path']));
    if (!is_dir($p) && !@mkdir($p, 0775, true)) return null;
    return is_dir($p) ? $p : null;
}
/** absolute path of a shared item (+ sub path inside a shared folder), or null */
function pub_item_path($c, $id, $sub = '') {
    if (empty($c['on']) || !isset($c['items'][$id])) return null;
    $it = $c['items'][$id];
    if (!($u = user_record($it['user']))) return null;
    $base = abs_path($u, clean_rel($it['path']));
    if (!file_exists($base)) return null;
    $sub = clean_rel($sub);
    if ($sub !== '' && !is_dir($base)) return null;
    return $sub === '' ? $base : $base . '/' . $sub;
}
/** sign-in for the public page: a name + password the admin made (Settings → Public page → Who can open the page).
 *  Nothing on the page opens without it. Shares the login lock-out: too many wrong tries = 15 min wait. Returns [error, key]. */
function pub_login($c, $user, $pass) {
    $ip = client_ip();
    if (login_fails($ip) >= MAX_LOGIN_FAILS) return ['Too many wrong tries. Try again in 15 minutes.', ''];
    $key = mb_strtolower(trim((string)$user));
    $s = $key === '' ? null : ($c['senders'][$key] ?? null);
    // same work for unknown names, so a wrong name and a wrong password look the same
    $ok = password_verify((string)$pass, $s['hash'] ?? '$2y$10$UfvzI/WFlQzwzJvnuNIj3O.peN4glOhQsbuz/T.itRKlELr8CkzaS');
    if (!$s || !$ok || !empty($s['off'])) { add_login_fail($ip); return ['Wrong name or password', '']; }
    return ['', $key];
}
/** the signed-in cookie of the public page; it stops working when the person is removed or gets a new password */
const PUB_COOKIE = 'pcpub';
function pub_session_make($c, $key, $days = 7) {
    $g = substr(hash('sha256', $c['senders'][$key]['hash'] ?? ''), 0, 12);
    $payload = b64url(json_encode(['k' => $key, 'exp' => time() + $days * 86400, 'g' => $g]));
    $tok = $payload . '.' . sign('pub:' . $payload);
    $https = ($_SERVER['HTTPS'] ?? '') === 'on' || ($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https' || !empty($_SERVER['HTTP_CF_VISITOR']) && strpos($_SERVER['HTTP_CF_VISITOR'], 'https') !== false;
    setcookie(PUB_COOKIE, $tok, ['expires' => time() + $days * 86400, 'path' => '/', 'httponly' => true, 'secure' => $https, 'samesite' => 'Lax']);
}
function pub_session_end() { setcookie(PUB_COOKIE, '', ['expires' => time() - 3600, 'path' => '/', 'httponly' => true, 'samesite' => 'Lax']); }
/** the signed-in person's record (with 'key'), or null */
function pub_session($c) {
    $tok = (string)($_COOKIE[PUB_COOKIE] ?? '');
    $parts = explode('.', $tok);
    if (count($parts) !== 2 || !hash_equals(sign('pub:' . $parts[0]), $parts[1])) return null;
    $d = json_decode(b64url_dec($parts[0]), true);
    if (!is_array($d) || ($d['exp'] ?? 0) < time()) return null;
    $s = $c['senders'][$d['k'] ?? ''] ?? null;
    if (!$s || !empty($s['off']) || !hash_equals(substr(hash('sha256', $s['hash'] ?? ''), 0, 12), (string)($d['g'] ?? ''))) return null;
    return $s + ['key' => $d['k']];
}
/** mark when a sender last sent something */
function pub_sender_used($key) {
    $c = pub_cfg(); $key = mb_strtolower($key);
    if (isset($c['senders'][$key])) { $c['senders'][$key]['last'] = time(); $c['senders'][$key]['count'] = (int)($c['senders'][$key]['count'] ?? 0) + 1; pub_save($c); }
}
/** a free file name in $dir ("photo.jpg" → "photo (2).jpg") */
function pub_free_name($dir, $name) {
    $name = trim(str_replace(['/', '\\', "\0"], '_', $name), " .");
    if ($name === '' || $name[0] === '.') $name = 'file' . $name;
    $i = 1; $base = pathinfo($name, PATHINFO_FILENAME); $ext = pathinfo($name, PATHINFO_EXTENSION);
    $n = $name;
    while (file_exists("$dir/$n")) { $i++; $n = $base . " ($i)" . ($ext !== '' ? ".$ext" : ''); }
    return $n;
}

/** after a merge: every saved Pi Cloud path "<old drive>/x" becomes "<new>/x" (renamed files: their new name) — albums, shares, public page, TV, sync, imports, users */
function merge_rewrite_paths(array $map, array $renamed) {
    $fix = function ($v) use (&$fix, $map, $renamed) {
        if (is_array($v)) { $o = []; foreach ($v as $k => $x) { $k2 = is_string($k) ? $fix($k) : $k; $o[$k2] = $fix($x); } return $o; }
        if (!is_string($v) || $v === '') return $v;
        if (isset($renamed[$v])) return $renamed[$v];
        foreach ($map as $old => $new) {
            if ($v === $old) return $new;
            if (strpos($v, $old . '/') === 0) return $new . substr($v, strlen($old));
        }
        return $v;
    };
    $n = 0;
    foreach (['albums.json', 'album_view.json', 'shares.json', 'public.json', 'tv.json', 'sync/disks.json', 'sync/queue.json', 'import/devices.json', 'users.json'] as $f) {
        if (!is_file(SYS_DIR . '/' . $f)) continue;
        $d = load_json($f);
        $d2 = $fix($d);
        if ($d2 !== $d) { @copy(SYS_DIR . '/' . $f, SYS_DIR . '/' . $f . '.before-merge'); save_json($f, $d2); $n++; }
    }
    // users allowed on some drives only: the list must not name a drive twice
    $users = load_users(); $ch = false;
    foreach ($users as &$x) if (isset($x['drives']) && is_array($x['drives'])) { $y = array_values(array_unique($x['drives'])); if ($y !== $x['drives']) { $x['drives'] = $y; $ch = true; } }
    unset($x);
    if ($ch) save_json('users.json', $users);
    return $n;
}

/** why did copying this file fail? (plain words; used for advice) */
function copy_fail_reason($src, $dstDir) {
    $e = error_get_last(); $m = strtolower($e['message'] ?? '');
    if (!file_exists($src)) return 'source gone (disk unplugged or asleep?)';
    $free = @disk_free_space($dstDir);
    if ($free !== false && $free < 64 << 20) return 'disk full';
    if (strpos($m, 'no space') !== false) return 'disk full';
    if (strpos($m, 'input/output') !== false || strpos($m, 'i/o') !== false) return 'read/write error (disk problem)';
    if (strpos($m, 'permission') !== false) return 'permission denied';
    if (strpos($m, 'name too long') !== false || strpos($m, 'invalid argument') !== false) return 'name not allowed on this disk';
    if (strpos($m, 'read-only') !== false) return 'disk is read-only';
    if (!is_readable($src)) return 'cannot read the file';
    return $m !== '' ? mb_substr(preg_replace('/^.*?: /', '', $e['message']), 0, 80) : 'copy failed';
}
/** plain advice for a finished transfer (history entry) */
function transfer_advice(array $e, $temp = null) {
    $a = []; $why = [];
    foreach ($e['failures'] ?? [] as $f) $why[$f['why'] ?? '?'] = ($why[$f['why'] ?? '?'] ?? 0) + 1;
    $msg = strtolower((string)($e['error'] ?? ''));
    if (!empty($e['ok'])) $a[] = ['ok', 'Everything copied without problems.'];
    if (strpos($msg, 'stopped') === 0) $a[] = ['info', 'You stopped it. Start the same copy again to finish — files already copied are skipped.'];
    if (strpos($msg, 'skipped by you') !== false) $a[] = ['info', 'You skipped a folder. Start again to include it.'];
    if (strpos($msg, 'differ') !== false) $a[] = ['warn', 'Some files did not match after copying. Start the same copy again — only those are copied again — then check again.'];
    if (strpos($msg, 'not enough space') !== false || isset($why['disk full'])) $a[] = ['bad', 'The target disk is full. Free some space (Find duplicate files helps) or pick a bigger drive, then Start again.'];
    foreach ($why as $w => $n) {
        if ($w === 'disk full') continue;
        if (strpos($w, 'source gone') === 0) $a[] = ['bad', "$n files vanished while copying — the disk was unplugged or went to sleep. Plug it back in (use a powered USB hub for big HDDs) and Start again."];
        elseif (strpos($w, 'read/write error') === 0) $a[] = ['bad', "$n files had read/write errors — the disk may be failing. Copy what you can now, keep a second copy, and check the disk (Disks & format)."];
        elseif ($w === 'permission denied') $a[] = ['warn', "$n files could not be read or written (permission). Run on the server: sudo bash pi-setup/install.sh — it fixes permissions — then Start again."];
        elseif ($w === 'name not allowed on this disk') $a[] = ['warn', "$n files have names this disk cannot store (exFAT/FAT rules). Rename them, or use an ext4 disk."];
        elseif ($w === 'disk is read-only') $a[] = ['bad', 'The disk switched to read-only — usually a disk error. Unplug, plug in again and check it in Disks & format.'];
        else $a[] = ['warn', "$n files failed ($w). Start again — they are tried again; if it repeats, tell me the reason shown."];
    }
    if (!empty($e['errors']) && !$why && empty($e['ok'])) $a[] = ['warn', ($e['errors']) . ' files failed. Start the same copy again — copied files are skipped, failed ones are tried again.'];
    $tl = temp_limits();
    if ($temp !== null && $temp >= $tl['max']) $a[] = ['warn', "The processor is at its limit ({$temp} °C of {$tl['max']} °C) — it slows itself down. Give it air (vents, fan, not in a closed cupboard)."];
    if (!$a) $a[] = ['info', (string)($e['error'] ?? 'Finished.')];
    return $a;
}

// ---------- DATE TAKEN: photos / videos are sorted by when they were shot, not when they were copied ----------
function taken_dir() { $d = SYS_DIR . '/taken'; if (!is_dir($d)) @mkdir($d, 0775, true); return $d; }
function taken_file($base) { return taken_dir() . '/' . md5(realpath($base) ?: $base) . '.json'; }
/** the real "date taken" of one file: camera EXIF date, video recording date, the date in the file name, else the file time */
function taken_of($abs, $rel, $mtime, $slow = true, &$dev = null) {
    $dev = media_device_from_path($rel);
    $e = strtolower(pathinfo($abs, PATHINFO_EXTENSION));
    if (in_array($e, ['jpg', 'jpeg', 'insp', 'tif', 'tiff', 'dng', 'jpe'], true) && function_exists('exif_read_data')) {
        $x = @exif_read_data($abs, 'EXIF');
        $mk = trim((string)($x['Make'] ?? '')); $md = trim((string)($x['Model'] ?? ''));
        if ($md !== '') $dev = device_name($mk, $md);
        foreach (['DateTimeOriginal', 'DateTimeDigitized', 'DateTime'] as $k) {
            if (!empty($x[$k]) && preg_match('/^(\d{4}):(\d\d):(\d\d) (\d\d):(\d\d):(\d\d)/', $x[$k], $m) && $m[1] > 1980)
                return mktime((int)$m[4], (int)$m[5], (int)$m[6], (int)$m[2], (int)$m[3], (int)$m[1]);
        }
    }
    $fromName = media_date($rel, $mtime);
    if ($slow && in_array($e, ['mp4', 'mov', 'm4v', '3gp', 'insv', 'heic', 'heif', 'mts', 'avi', 'mkv', 'lrv'], true)) {
        $o = (string)@shell_exec('ffprobe -v error -show_entries format_tags=creation_time,com.apple.quicktime.creationdate,com.apple.quicktime.make,com.apple.quicktime.model,com.android.manufacturer,com.android.model,make,model -of default=nw=1 ' . escapeshellarg($abs) . ' 2>/dev/null');
        $tg = []; foreach (explode("\n", $o) as $l) if (($q = strpos($l, '=')) !== false) $tg[strtolower(preg_replace('/^TAG:/', '', substr($l, 0, $q)))] = trim(substr($l, $q + 1));
        $md = $tg['com.apple.quicktime.model'] ?? $tg['com.android.model'] ?? $tg['model'] ?? '';
        if ($md !== '') $dev = device_name($tg['com.apple.quicktime.make'] ?? $tg['com.android.manufacturer'] ?? $tg['make'] ?? '', $md);
        elseif (in_array($e, ['insv', 'lrv'], true)) $dev = $dev ?: 'Insta360';
        if ($fromName !== $mtime) return $fromName;
        if (preg_match('/(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d):(\d\d)/', $o, $m) && $m[1] > 1980) {
            $t = strtotime("$m[1]-$m[2]-$m[3] $m[4]:$m[5]:$m[6] UTC");
            if ($t && $t > 315532800) return $t;
        }
    }
    return $fromName;
}
/** sort key for the Photos page; known dates come from the index, new files get a quick look (EXIF / name), videos are filled in by taken.php */
function taken_lookup(array &$idx, $abs, $rel, $mtime, $size, &$dirty, &$budget) {
    $k = $rel;
    if (isset($idx[$k]) && $idx[$k][0] === $mtime && $idx[$k][1] === $size) return $idx[$k][2];
    if ($budget > 0) {
        $budget--;
        $t = taken_of($abs, $rel, $mtime, false, $dev);
        $idx[$k] = [$mtime, $size, $t, $t === $mtime ? 0 : 1, $dev];   // 0 = not sure yet (videos: taken.php looks deeper)
        $dirty = true;
        return $t;
    }
    return media_date($rel, $mtime);
}

/** everything worth showing about one file: dates, camera, lens, video format, place (for the Info sheet) */
function file_meta($abs, $rel) {
    $m = []; $gps = null; $out = []; $kind = media_kind($abs);
    $add = function ($k, $v) use (&$m) { if ($v !== null && $v !== '' && $v !== false) $m[] = [$k, (string)$v]; };
    $mt = (int)@filemtime($abs);
    $bt = (int)trim((string)@shell_exec('stat -c %W ' . escapeshellarg($abs) . ' 2>/dev/null'));
    if ($kind === 'image' || $kind === 'video') { $tk = taken_of($abs, $rel, $mt, true); if ($tk !== $mt) $out['taken'] = $tk; }
    $e = strtolower(pathinfo($abs, PATHINFO_EXTENSION));
    if (in_array($e, ['jpg', 'jpeg', 'insp', 'tif', 'tiff', 'dng', 'jpe'], true) && function_exists('exif_read_data') && ($x = @exif_read_data($abs, null, true))) {
        $i0 = $x['IFD0'] ?? []; $ex = $x['EXIF'] ?? []; $c = $x['COMPUTED'] ?? [];
        $num = function ($v) { if (is_string($v) && strpos($v, '/') !== false) { [$a, $b] = explode('/', $v, 2); return (float)$b ? (float)$a / (float)$b : null; } return is_numeric($v) ? (float)$v : null; };
        $add('Camera', trim(trim((string)($i0['Make'] ?? '')) . ' ' . trim((string)($i0['Model'] ?? ''))));
        $add('Lens', $ex['UndefinedTag:0xA434'] ?? ($ex['LensModel'] ?? null));
        $f = $num($ex['FNumber'] ?? null); $et = (string)($ex['ExposureTime'] ?? ''); $iso = $ex['ISOSpeedRatings'] ?? null; $fl = $num($ex['FocalLength'] ?? null);
        $exp = [];
        if ($f) $exp[] = 'f/' . rtrim(rtrim(number_format($f, 1), '0'), '.');
        if ($et !== '') { $ev = $num($et); $exp[] = ($ev && $ev < 1 ? '1/' . round(1 / $ev) : ($ev ?: $et)) . ' s'; }
        if ($iso) $exp[] = 'ISO ' . (is_array($iso) ? $iso[0] : $iso);
        if ($fl) $exp[] = round($fl, 1) . ' mm';
        $add('Exposure', implode(', ', $exp));
        if (isset($ex['Flash'])) $add('Flash', ((int)$ex['Flash'] & 1) ? 'Fired' : 'Off');
        $add('Software', $i0['Software'] ?? null);
        if (!empty($c['Width'])) $add('Dimensions', $c['Width'] . ' × ' . $c['Height'] . ' (' . round($c['Width'] * $c['Height'] / 1e6, 1) . ' MP)');
    } elseif ($kind === 'image' && ($g = @getimagesize($abs))) $add('Dimensions', $g[0] . ' × ' . $g[1]);
    if ($kind === 'video' || $kind === 'audio' || in_array($e, ['heic', 'heif', 'insv'], true)) {
        $j = json_decode((string)@shell_exec('ffprobe -v error -print_format json -show_format -show_streams ' . escapeshellarg($abs) . ' 2>/dev/null'), true) ?: [];
        $fmt = $j['format'] ?? []; $tags = array_change_key_case($fmt['tags'] ?? [], CASE_LOWER);
        $v = null; $a = null;
        foreach ($j['streams'] ?? [] as $st) { if (($st['codec_type'] ?? '') === 'video' && !$v && ($st['disposition']['attached_pic'] ?? 0) == 0) $v = $st; if (($st['codec_type'] ?? '') === 'audio' && !$a) $a = $st; }
        if (!empty($fmt['duration'])) { $d = (int)round($fmt['duration']); $add('Duration', ($d >= 3600 ? floor($d / 3600) . ':' : '') . sprintf('%02d:%02d', floor($d / 60) % 60, $d % 60)); }
        if ($v) {
            $fps = ''; if (!empty($v['avg_frame_rate']) && strpos($v['avg_frame_rate'], '/') !== false) { [$fa, $fb] = explode('/', $v['avg_frame_rate']); if ((float)$fb) $fps = ', ' . round($fa / $fb) . ' fps'; }
            $add('Video', ($v['width'] ?? '?') . ' × ' . ($v['height'] ?? '?') . $fps . ', ' . strtoupper($v['codec_name'] ?? ''));
        }
        if ($a) $add('Audio', strtoupper($a['codec_name'] ?? '') . (!empty($a['sample_rate']) ? ', ' . round($a['sample_rate'] / 1000, 1) . ' kHz' : '') . (!empty($a['channels']) ? ', ' . ($a['channels'] == 1 ? 'mono' : ($a['channels'] == 2 ? 'stereo' : $a['channels'] . ' ch')) : ''));
        if (!empty($fmt['bit_rate'])) $add('Bit rate', round($fmt['bit_rate'] / 1e6, 1) . ' Mbps');
        $dev = trim(($tags['com.apple.quicktime.make'] ?? $tags['com.android.manufacturer'] ?? $tags['make'] ?? '') . ' ' . ($tags['com.apple.quicktime.model'] ?? $tags['com.android.model'] ?? $tags['model'] ?? ''));
        $add('Camera', $dev !== '' ? $dev : ($tags['encoder'] ?? null));
        $add('Title', $tags['title'] ?? null); $add('Artist', $tags['artist'] ?? null); $add('Album', $tags['album'] ?? null);
    }
    // more detail when exiftool is there: lens, shooting mode, drone height / gimbal / heading
    $fps = 0; foreach ($m as $r) if ($r[0] === 'Video' && preg_match('/(\d+) fps/', $r[1], $q)) $fps = (int)$q[1];
    $x = [];
    if (($kind === 'image' || $kind === 'video') && trim((string)@shell_exec('command -v exiftool'))) {
        $x = (json_decode((string)@shell_exec('nice -n 10 exiftool -j -fast2 -Make -Model -LensModel -LensInfo -ExposureProgram -ExposureMode -SceneCaptureType -MeteringMode -WhiteBalance'
            . ' -ExposureCompensation -DigitalZoomRatio -FocalLengthIn35mmFormat -ImageWidth -ImageHeight -ProjectionType -XMP-drone-dji:all -XMP-crs:all -Encoder -CompressorName '
            . escapeshellarg($abs) . ' 2>/dev/null'), true) ?: [[]])[0];
        unset($x['SourceFile']);
        $has = array_column($m, 0);
        if (!in_array('Camera', $has, true) || in_array(($m[array_search('Camera', $has)][1] ?? ''), ['', 'Lavf'], true)) {
            $cam = trim(($x['Make'] ?? '') . ' ' . ($x['Model'] ?? ''));
            if ($cam === '' && !empty($x['Encoder']) && stripos($x['Encoder'], 'dji') !== false) $cam = $x['Encoder'];
            if ($cam !== '') $add('Camera', $cam);
        }
        if (!in_array('Lens', $has, true)) $add('Lens', $x['LensModel'] ?? ($x['LensInfo'] ?? null));
        if (!empty($x['FocalLengthIn35mmFormat'])) $add('35 mm equiv.', $x['FocalLengthIn35mmFormat']);
        $add('Program', $x['ExposureProgram'] ?? null);
        if (($x['ExposureMode'] ?? '') !== '' && $x['ExposureMode'] !== 'Auto') $add('Exposure mode', $x['ExposureMode']);
        if (($x['SceneCaptureType'] ?? '') !== '' && $x['SceneCaptureType'] !== 'Standard') $add('Scene', $x['SceneCaptureType']);
        if (!empty($x['ExposureCompensation']) && (float)$x['ExposureCompensation'] != 0) $add('EV', $x['ExposureCompensation']);
        if (!empty($x['DigitalZoomRatio']) && (float)$x['DigitalZoomRatio'] > 1) $add('Zoom', $x['DigitalZoomRatio'] . '×');
        $add('White balance', $x['WhiteBalance'] ?? null);
        if (isset($x['RelativeAltitude'])) $add('Height', round((float)$x['RelativeAltitude'], 1) . ' m above take-off' . (isset($x['AbsoluteAltitude']) ? ' · ' . round((float)$x['AbsoluteAltitude']) . ' m above sea' : ''));
        if (isset($x['GimbalPitchDegree'])) $add('Gimbal', 'pitch ' . round((float)$x['GimbalPitchDegree'], 1) . '°' . (isset($x['FlightYawDegree']) ? ' · heading ' . round(((float)$x['FlightYawDegree'] + 360) % 360) . '°' : ''));
        if (isset($x['FlightXSpeed'])) { $sp = sqrt((float)$x['FlightXSpeed'] ** 2 + (float)($x['FlightYSpeed'] ?? 0) ** 2 + (float)($x['FlightZSpeed'] ?? 0) ** 2); if ($sp > 0.2) $add('Speed', round($sp * 3.6, 1) . ' km/h'); }
    }
    if ($kind === 'video') {
        $srt = dji_srt($abs);
        if ($srt) {
            $exp = [];
            if (!empty($srt['fnum'])) $exp[] = 'f/' . ((float)$srt['fnum'] > 20 ? (float)$srt['fnum'] / 100 : $srt['fnum']);
            if (!empty($srt['shutter'])) $exp[] = preg_replace('/\.0+$/', '', $srt['shutter']) . ' s';
            if (!empty($srt['iso'])) $exp[] = 'ISO ' . $srt['iso'];
            if (!empty($srt['focal_len'])) $exp[] = ((float)$srt['focal_len'] > 100 ? (float)$srt['focal_len'] / 10 : $srt['focal_len']) . ' mm';
            $add('Exposure', implode(', ', $exp));
            if (!empty($srt['color_md'])) $add('Colour', $srt['color_md']);
            if (isset($srt['rel_alt'])) $add('Height', round((float)$srt['rel_alt'], 1) . ' m above take-off' . (isset($srt['abs_alt']) ? ' · ' . round((float)$srt['abs_alt']) . ' m above sea' : ''));
            $add('Drone log', 'from ' . basename(preg_replace('/\.[^.\/]+$/', '', $abs)) . '.SRT');
        }
    }
    $add('Mode', shot_mode($rel, $x, $fps));
    if ($kind === 'image' || $kind === 'video' || in_array($e, ['insp', 'insv', 'dng'], true)) $gps = gps_of($abs);
    $out['meta'] = $m;
    if ($bt > 0) $out['created'] = $bt;
    if ($gps) { $out['gps'] = $gps; $n = geo_name($gps[0], $gps[1]); if ($n) $out['place'] = implode(', ', array_values(array_unique(array_filter($n)))); }
    return $out;
}

/** "samsung" + "SM-F966B" → "Samsung Galaxy Z Fold7"; "Google" + "Pixel 8 Pro" → "Pixel 8 Pro" */
function device_name($make, $model) {
    $make = trim($make); $model = trim($model);
    static $sam = ['SM-F966' => 'Galaxy Z Fold7', 'SM-F956' => 'Galaxy Z Fold6', 'SM-F946' => 'Galaxy Z Fold5', 'SM-F936' => 'Galaxy Z Fold4', 'SM-F926' => 'Galaxy Z Fold3',
        'SM-F766' => 'Galaxy Z Flip7', 'SM-F741' => 'Galaxy Z Flip6', 'SM-F731' => 'Galaxy Z Flip5', 'SM-S938' => 'Galaxy S25 Ultra', 'SM-S936' => 'Galaxy S25+', 'SM-S931' => 'Galaxy S25',
        'SM-S928' => 'Galaxy S24 Ultra', 'SM-S926' => 'Galaxy S24+', 'SM-S921' => 'Galaxy S24', 'SM-S918' => 'Galaxy S23 Ultra', 'SM-S911' => 'Galaxy S23', 'SM-S908' => 'Galaxy S22 Ultra',
        'SM-A556' => 'Galaxy A55', 'SM-A546' => 'Galaxy A54', 'SM-A536' => 'Galaxy A53', 'SM-X' => 'Galaxy Tab'];
    if (stripos($make, 'samsung') === 0 || stripos($model, 'SM-') === 0) {
        foreach ($sam as $k => $v) if (stripos($model, $k) === 0) return "Samsung $v";
        return 'Samsung ' . $model;
    }
    if (stripos($model, 'iPhone') === 0 || stripos($model, 'iPad') === 0) return $model;
    if ($make === '' || stripos($model, $make) === 0) return $model;
    if (stripos($make, 'Google') === 0) return $model;
    return ucfirst(strtolower($make)) === 'Dji' || stripos($make, 'DJI') === 0 ? 'DJI ' . preg_replace('/^DJI\s*/i', '', $model) : "$make $model";
}
/** backups are kept as "Camera Backup/<phone>/…" and imports as "Camera Import/<camera>/…": the folder names the device */
function media_device_from_path($rel) {
    return preg_match('#(?:^|/)(?:Camera Backup|Camera Import)/([^/]+)/#i', $rel, $m) ? $m[1] : '';
}

/** what kind of picture: camera (shot with a phone / camera) · screenshot · received (WhatsApp, Telegram, downloads …) · other */
function media_category($rel, $dev) {
    $n = basename($rel); $l = strtolower($rel);
    if (preg_match('/screenshot|screen shot|screen_recording|screenrecord|screen recording|scrnshot/', $l)) return 'screenshot';
    if (preg_match('#whatsapp|telegram|instagram|messenger|snapchat|signal|wechat|/downloads?/|/download/|facebook|twitter|tiktok#', $l)
        || preg_match('/^(IMG|VID|AUD|PTT|STK)-\d{8}-WA\d+/i', $n)) return 'received';
    if ($dev !== '' && $dev !== 'Unknown') return 'camera';
    if (preg_match('#(^|/)(dcim|camera|camera backup|camera import)(/|$)#', $l) || preg_match('/^(IMG|VID|PXL|DSC|DJI|MVIMG|LRV|INSV|INSP|GOPR|GX|GH)[_\-]?\d/i', $n)
        || preg_match('/^\d{8}_\d{6}/', $n)) return 'camera';
    return 'other';
}

// ---------- ORGANISE LIBRARY (organize.php) ----------
function org_dir() { $d = SYS_DIR . '/organize'; if (!is_dir($d)) @mkdir($d, 0775, true); return $d; }
function org_status() {
    $j = load_json('organize/job.json');
    if (!empty($j['running']) && !pid_alive((int)($j['pid'] ?? 0))) { $j['running'] = false; $j['phase'] = ($j['phase'] ?? '') . ' (stopped unexpectedly)'; }
    $j['canUndo'] = is_file(org_dir() . '/undo.jsonl') && filesize(org_dir() . '/undo.jsonl') > 0;
    return $j;
}
function org_spawn($u, $mode, $drive = '') {
    $s = org_status();
    if (!empty($s['running'])) fail('Already working — wait or stop it');
    @unlink(org_dir() . '/stop');
    $cmd = 'nice -n 10 ionice -c3 php ' . escapeshellarg(__DIR__ . '/organize.php') . ' ' . implode(' ', array_map('escapeshellarg', [$u['name'], $mode, $drive]));
    shell_exec('setsid nohup sh -c ' . escapeshellarg($cmd) . ' > /dev/null 2>&1 < /dev/null &');
}

/** "iPhone 13" → Apple, "Pixel 8 Pro" → Google, "Samsung Galaxy Z Fold7" → Samsung, "DJI Osmo" → DJI */
function device_brand($dev) {
    if ($dev === '' || $dev === 'Unknown') return 'Unknown';
    $l = strtolower($dev);
    foreach (['iphone' => 'Apple', 'ipad' => 'Apple', 'apple' => 'Apple', 'pixel' => 'Google', 'galaxy' => 'Samsung', 'samsung' => 'Samsung', 'fold' => 'Samsung',
              'flip' => 'Samsung', 'sm-' => 'Samsung', 'redmi' => 'Xiaomi', 'xiaomi' => 'Xiaomi', 'poco' => 'Xiaomi', 'dji' => 'DJI', 'osmo' => 'DJI', 'mavic' => 'DJI',
              'gopro' => 'GoPro', 'insta360' => 'Insta360', 'oneplus' => 'OnePlus', 'oppo' => 'Oppo', 'vivo' => 'Vivo', 'realme' => 'Realme', 'huawei' => 'Huawei',
              'honor' => 'Honor', 'nokia' => 'Nokia', 'motorola' => 'Motorola', 'sony' => 'Sony', 'canon' => 'Canon', 'nikon' => 'Nikon', 'fujifilm' => 'Fujifilm',
              'nothing' => 'Nothing'] as $k => $b) if (strpos($l, $k) !== false) return $b;
    return 'Other';
}
/** other names of the cities your photos were taken in (Trivandrum = Thiruvananthapuram, Bombay = Mumbai …), from GeoNames */
function geo_aka(array $names) {
    $cf = SYS_DIR . '/geo/aka.json';
    $c = is_file($cf) ? (json_decode((string)file_get_contents($cf), true) ?: []) : [];
    $miss = array_values(array_filter($names, function ($n) use ($c) { return $n !== '' && !array_key_exists($n, $c); }));
    if ($miss) {
        $want = array_flip($miss);
        foreach ($miss as $n) $c[$n] = [];
        $h = @fopen(SYS_DIR . '/geo/cities.txt', 'r');
        while ($h && ($l = fgets($h)) !== false) {
            $x = explode("\t", $l, 5);
            if (!isset($want[$x[1] ?? ''])) continue;
            foreach (explode(',', $x[3] ?? '') as $a) {
                $a = trim($a);
                if ($a === '' || $a === $x[1] || !preg_match('/^[A-Za-z][A-Za-z .\'-]{2,30}$/', $a)) continue;
                if (!in_array($a, $c[$x[1]], true) && count($c[$x[1]]) < 8) $c[$x[1]][] = $a;
            }
        }
        if ($h) fclose($h);
        @file_put_contents($cf, json_encode($c));
    }
    $out = []; foreach ($names as $n) $out[$n] = $c[$n] ?? [];
    return $out;
}

// ================= Disks it has seen before + folder / drive properties (counts, compare, what is still to copy) =================
// A plugged-in disk is known by its disk ID (UUID), else by its label: SYS_DIR/import/disks.json
function disk_key_of($abs, $label = '') {
    $id = usb_ident($abs);
    $l = $id['label'] !== '' ? $id['label'] : $label;
    return [usb_key($id, $l), $id, $l];
}
/** Remember this disk; returns what was known BEFORE this visit (null = first time) */
function disk_seen($abs, $usbName) {
    list($k, $id, $label) = disk_key_of($abs, preg_replace('/^USB /', '', $usbName));
    $all = load_json('import/disks.json');
    $before = $all[$k] ?? null;
    $r = $before ?: ['first' => time(), 'seen' => 0, 'copies' => []];
    $dev = usb_device($abs);
    $r['label'] = $label; $r['uuid'] = $id['uuid'];
    if ($dev && $dev['name'] !== '') $r['model'] = trim($dev['vendor'] . ' ' . $dev['name']);
    $r['size'] = (float)@disk_total_space($abs);
    $r['device'] = disk_kind($abs, $label, $r['model'] ?? '', $r['size']);
    if (time() - (int)($r['last'] ?? 0) > 3600) $r['seen'] = (int)($r['seen'] ?? 0) + 1;
    if ($before) $r['prevSeen'] = (int)($before['last'] ?? 0);
    $r['last'] = time();
    if (empty($r['alias'])) $r['alias'] = disk_default_alias($r, $all, $k);
    $all[$k] = $r;
    @mkdir(SYS_DIR . '/import', 0775, true);
    save_json('import/disks.json', $all);
    $r['key'] = $k;
    $r['home'] = disk_home($r);
    // "known" = it was here (or on the phone) on an EARLIER occasion, not just a minute ago in this same visit
    $r['known'] = $before !== null && ((int)($before['first'] ?? time()) < time() - 3600 || !empty($before['phone']));
    return $r;
}
/** what kind of disk: a USB-NVMe / SSD / hard disk is a "drive" even when it holds camera footage
 *  (then: "NVMe drive · has Insta360 files"); a small card in a camera is the camera */
function disk_kind($abs, $label, $model, $size) {
    $cam = usb_detect($abs, $label);
    $m = strtolower($model);
    $bridge = preg_match('/rtl9210|rtl9220|asm236|asm246|asm2362|jms58|jms581|jms583|nvme|ssd|portable ssd|t7|extreme/', $m);
    $hdd = preg_match('/my passport|elements|expansion|backup plus|wd |seagate|toshiba|hdd|asm1153|asm1351|jms56/', $m);
    $big = $size > 600e9;   // camera cards are smaller
    if ($bridge || $hdd || $big) {
        $kind = $bridge ? 'NVMe / SSD drive' : ($hdd ? 'Hard disk' : 'USB drive');
        $name = $label !== '' && !preg_match('/^(usb|disk|untitled|no name)$/i', $label) ? $label . ' (' . $kind . ')' : $kind;
        if ($cam !== '' && !in_array($cam, ['USB disk', $label, 'Camera'], true)) $name .= ' · has ' . $cam . ' files';
        return $name;
    }
    return $cam;
}
/** the phone saw this drive (by its ID, e.g. 285D-BEDE) */
function disk_phone_seen($id, $name, $size) {
    $id = strtoupper(preg_replace('/[^A-Za-z0-9-]/', '', $id));
    if ($id === '') return;
    $all = load_json('import/disks.json');
    $k = null;
    foreach ($all as $kk => $r) if (strtoupper((string)($r['uuid'] ?? $kk)) === $id) $k = $kk;
    if ($k === null) $k = $id;
    $r = $all[$k] ?? ['first' => time(), 'seen' => 0, 'copies' => [], 'uuid' => $id, 'label' => $name];
    if (time() - (int)($r['phone'] ?? 0) > 3600) $r['phoneSeen'] = (int)($r['phoneSeen'] ?? 0) + 1;
    $r['phone'] = time();
    if (empty($r['size']) && $size > 0) $r['size'] = (float)$size;
    $r['first'] = min((int)($r['first'] ?? time()), time());
    if (empty($r['alias'])) $r['alias'] = disk_default_alias($r + ['label' => $name], $all, $k);
    $all[$k] = $r;
    @mkdir(SYS_DIR . '/import', 0775, true);
    save_json('import/disks.json', $all);
    $r['key'] = $k; $r['home'] = disk_home($r);
    return $r;
}
/** one name for a disk everywhere (phone and server show different names): label + chip, e.g. "nvme · RTL9210" — unique */
function disk_default_alias(array $r, array $all, $self) {
    $label = trim((string)($r['label'] ?? ''));
    if ($label === '' || preg_match('/^(usb|disk|untitled|no name|[0-9a-f]{4}-[0-9a-f]{4})$/i', $label)) $label = 'Disk';
    $chip = '';
    if (preg_match('/\b(rtl\d{4}|asm\d{4}|jms\d{3}|t7|t5|extreme|my passport|elements|expansion)\b/i', (string)($r['model'] ?? ''), $m)) $chip = strtoupper($m[1]);
    elseif (!empty($r['size'])) $chip = round($r['size'] / 1e12, 1) >= 1 ? round($r['size'] / 1e12, 1) . ' TB' : round($r['size'] / 1e9) . ' GB';
    $base = $chip !== '' ? "$label · $chip" : $label;
    $name = $base; $i = 2;
    $taken = function ($n) use ($all, $self) { foreach ($all as $k => $x) if ($k !== $self && strcasecmp((string)($x['alias'] ?? ''), $n) === 0) return true; return false; };
    while ($taken($name)) $name = $base . ' ' . $i++;
    return $name;
}
/** the Pi Cloud folder that belongs to this disk: the one you chose, else where it was copied to last, else a folder
 *  with the same name (e.g. BIG1/NVME-01). ['path' => 'BIG1/NVME-01', 'how' => 'chosen|copied|name'] or null */
function disk_home(array $r) {
    $drives = [];
    foreach (stored_drives() as $d) if (!drive_unmounted($d)) $drives[$d['name']] = rtrim($d['path'], '/');
    $ok = function ($rel) use ($drives) {
        $rel = trim((string)$rel, '/'); if ($rel === '') return false;
        list($dn) = split_rel($rel);
        return isset($drives[$dn]) && is_dir($drives[$dn] . substr($rel, strlen($dn)));
    };
    if (!empty($r['home']) && is_string($r['home']) && $ok($r['home'])) return ['path' => trim($r['home'], '/'), 'how' => 'chosen'];
    foreach (array_reverse($r['copies'] ?? []) as $c) if (!empty($c['to']) && $ok($c['to'])) return ['path' => trim($c['to'], '/'), 'how' => 'copied'];
    $dev = imp_devices()[$r['key'] ?? ''] ?? null;
    if ($dev && !empty($dev['target']) && $ok($dev['target'])) return ['path' => trim($dev['target'], '/'), 'how' => 'copied'];
    // a folder named like the disk, on a drive or one level down (BIG1/NVME-01, BIG1/Backups/nvme)
    $want = [];
    foreach ([$r['label'] ?? '', preg_replace('/ · .*$/', '', (string)($r['alias'] ?? ''))] as $n) { $n = strtolower(preg_replace('/[^a-z0-9]/i', '', (string)$n)); if (strlen($n) >= 3 && $n !== 'disk') $want[] = $n; }
    if (!$want) return null;
    foreach ($drives as $dn => $root) {
        foreach (array_slice(@scandir($root) ?: [], 0, 400) as $f) {
            if ($f[0] === '.' || !is_dir("$root/$f")) continue;
            $n = strtolower(preg_replace('/[^a-z0-9]/i', '', $f));
            foreach ($want as $w) if ($n === $w || (strlen($w) >= 4 && strpos($n, $w) === 0)) return ['path' => "$dn/$f", 'how' => 'name'];
        }
    }
    return null;
}
function disk_find($id) {
    $all = load_json('import/disks.json');
    if (isset($all[$id])) return [$id, $all[$id], $all];
    foreach ($all as $k => $r) if (strcasecmp((string)($r['uuid'] ?? ''), $id) === 0) return [$k, $r, $all];
    return [null, null, $all];
}
/** after a copy from / to a plugged-in disk: note it on the disk's record */
function disk_note_copy(array $drives, array $names, array $e) {
    $all = load_json('import/disks.json'); $ch = false;
    foreach ($names as $n) {
        if (empty($drives[$n]['usb'])) continue;
        list($k) = disk_key_of(rtrim($drives[$n]['path'], '/'), preg_replace('/^USB /', '', $n));
        if (!isset($all[$k])) continue;
        $all[$k]['copies'][] = $e;
        $all[$k]['copies'] = array_slice($all[$k]['copies'], -15);
        $ch = true;
    }
    if ($ch) save_json('import/disks.json', $all);
}
function props_dir() { $d = SYS_DIR . '/props'; if (!is_dir($d)) @mkdir($d, 0775, true); return $d; }
function props_file($path, $cmp) { return props_dir() . '/' . md5($path . '|' . $cmp) . '.json'; }
/** earlier copies from / into this folder (history), newest first */
function props_history($u, $rel) {
    $out = [];
    $rel = trim($rel, '/');
    foreach (array_reverse(hist_read(time() - 400 * 86400)) as $e) {
        if (($e['kind'] ?? '') !== 'import' || (empty($u['admin']) && ($e['user'] ?? '') !== $u['name'])) continue;
        $s = trim((string)($e['src'] ?? ''), '/'); $d = trim((string)($e['dest'] ?? ''), '/');
        if ($s === '' && $d === '') continue;
        $hit = function ($x) use ($rel) { return $x !== '' && ($x === $rel || strpos($rel . '/', $x . '/') === 0 || strpos($x . '/', $rel . '/') === 0); };
        if ($hit($s) || $hit($d)) $out[] = ['t' => $e['t'], 'from' => $s, 'to' => $d, 'files' => $e['files'] ?? 0, 'bytes' => $e['bytes'] ?? 0, 'ok' => $e['ok'] ?? 0];
        if (count($out) >= 8) break;
    }
    return $out;
}

// ================= Immich: link with an API key, then Pi Cloud makes / updates the "Pi Cloud" external library itself =================
function immich_cfg() { $c = load_json('immich.json'); return is_array($c) ? $c : []; }
function immich_cfg_put(array $c) { save_json('immich.json', $c); @chmod(SYS_DIR . '/immich.json', 0600); }
function immich_api($method, $path, $body = null, $key = null) {
    $key = $key ?? (immich_cfg()['key'] ?? '');
    if ($key === '') throw new Exception('Immich is not linked yet');
    $ch = curl_init('http://127.0.0.1:2283/api' . $path);
    $h = ['x-api-key: ' . $key, 'Accept: application/json'];
    if ($body !== null) { $h[] = 'Content-Type: application/json'; curl_setopt($ch, CURLOPT_POSTFIELDS, json_encode($body)); }
    curl_setopt_array($ch, [CURLOPT_CUSTOMREQUEST => $method, CURLOPT_HTTPHEADER => $h, CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 30, CURLOPT_CONNECTTIMEOUT => 5]);
    $out = curl_exec($ch); $code = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE); $err = curl_error($ch); curl_close($ch);
    if ($out === false || $code === 0) throw new Exception('Immich is not answering (is it running?) ' . $err);
    $j = json_decode((string)$out, true);
    if ($code >= 400) throw new Exception('Immich said: ' . (is_array($j) ? ($j['message'] ?? $out) : $out) . " ($code)");
    return is_array($j) ? $j : [];
}
/** the photo-library folders (BIG1 …), without folders inside other folders (Immich would show them twice) */
function immich_paths($u) {
    $ps = [];
    foreach (photo_roots($u) as $abs) { $r = realpath($abs); if ($r && is_dir($r)) $ps[] = $r; }
    $ps = array_values(array_unique($ps)); sort($ps);
    $out = [];
    foreach ($ps as $p) { $in = false; foreach ($out as $q) if (strpos($p . '/', $q . '/') === 0) $in = true; if (!$in) $out[] = $p; }
    return $out;
}
/** make or update the "Pi Cloud" library in Immich with these folders, then scan it */
function immich_sync_library($u) {
    $c = immich_cfg();
    $me = immich_api('GET', '/users/me');
    $paths = immich_paths($u);
    if (!$paths) throw new Exception('No photo folders — pick the photo drives first (Settings → Photos & videos → Drives & folders)');
    $excl = ['**/Duplicates (review)/**', '**/@eaDir/**', '**/.*/**', '**/#recycle/**', '**/*.picloud-part'];
    $lib = null;
    foreach (immich_api('GET', '/libraries') as $l) if (($l['id'] ?? '') === ($c['lib'] ?? '') || ($l['name'] ?? '') === 'Pi Cloud') { $lib = $l; break; }
    if ($lib) $lib = immich_api('PUT', '/libraries/' . $lib['id'], ['name' => 'Pi Cloud', 'importPaths' => $paths, 'exclusionPatterns' => $excl]);
    else $lib = immich_api('POST', '/libraries', ['ownerId' => $me['id'], 'name' => 'Pi Cloud', 'importPaths' => $paths, 'exclusionPatterns' => $excl]);
    $c['lib'] = $lib['id']; $c['paths'] = $paths; $c['synced'] = time();
    immich_cfg_put($c);
    immich_api('POST', '/libraries/' . $lib['id'] . '/scan', new stdClass());
    return ['id' => $lib['id'], 'paths' => $paths];
}

// ================= What is using the processor: running programs, grouped into the apps you know =================
function proc_app($user, $cmd) {
    $c = strtolower($cmd);
    $rules = [
        ['/taken\.php/', 'Pi Cloud · reading photo dates'], ['/import\.php/', 'Pi Cloud · copying / import'], ['/props\.php/', 'Pi Cloud · counting files (Properties)'],
        ['/organize\.php/', 'Pi Cloud · organising the library'], ['/fpscan\.php/', 'Pi Cloud · finding duplicates'], ['/places\.php/', 'Pi Cloud · finding places'],
        ['/reels\.php/', 'Pi Cloud · making a reel'], ['/gdrive_cron|rclone/', 'Pi Cloud · Google Drive import'], ['/tvsync\.php|minidlna/', 'TV (DLNA)'],
        ['/jellyfin/', 'Jellyfin (videos for TV)'],
        ['/immich|machine.learning|immich_ml|gunicorn.*app\.main/', 'Immich (photos app)'],
        ['/^postgres|postgres:/', 'Immich · database'], ['/redis|valkey/', 'Immich · cache'],
        ['/ffmpeg|ffprobe|vipsthumbnail|heif-convert|convert |magick|exiftool/', 'Pi Cloud · making previews'],
        ['/apache2|httpd|php-fpm/', 'Pi Cloud · web server (Apache)'], ['/cloudflared/', 'Cloudflare tunnel'], ['/smbd|nmbd/', 'Windows share (SMB)'],
        ['/dockerd|containerd/', 'Docker'], ['/sshd/', 'SSH'], ['/^\[?(kworker|ksoftirqd|kswapd|migration|rcu_|jbd2|irq\/|kthreadd|systemd|journald|udevd|exfat|ntfs|usb-storage)/', 'System (Linux)'],
    ];
    foreach ($rules as $r) if (preg_match($r[0], $c)) return $r[1];
    $b = basename(strtok($cmd, ' ') ?: $cmd);
    return $b !== '' ? $b : $cmd;
}
function proc_top() {
    $cores = 0; foreach (explode("\n", read_file_trim('/proc/cpuinfo')) as $l) if (strpos($l, 'processor') === 0) $cores++;
    $cores = max(1, $cores);
    $out = (string)@shell_exec('top -b -n 2 -d 1 -c -w 512 -o %CPU 2>/dev/null');
    $blocks = preg_split('/^top - /m', $out);
    $last = end($blocks);
    $apps = []; $head = false;
    foreach (explode("\n", (string)$last) as $line) {
        if (!$head) { if (preg_match('/^\s*PID\s+USER/', $line)) $head = true; continue; }
        if (!preg_match('/^\s*(\d+)\s+(\S+)\s+\S+\s+\S+\s+\S+\s+(\S+)\s+\S+\s+\S\s+([\d.,]+)\s+([\d.,]+)\s+\S+\s+(.+)$/', $line, $m)) continue;
        $cpu = (float)str_replace(',', '.', $m[4]); $rss = $m[3];
        $kb = preg_match('/^([\d.]+)([mgt]?)$/i', $rss, $x) ? (float)$x[1] * ['' => 1, 'm' => 1024, 'g' => 1048576, 't' => 1073741824][strtolower($x[2])] : 0;
        $name = proc_app($m[2], $m[6]);
        if (!isset($apps[$name])) $apps[$name] = ['name' => $name, 'cpu' => 0, 'mem' => 0, 'n' => 0, 'top' => []];
        $apps[$name]['cpu'] += $cpu; $apps[$name]['mem'] += $kb * 1024; $apps[$name]['n']++;
        if ($cpu > 0 && count($apps[$name]['top']) < 3) $apps[$name]['top'][] = ['pid' => (int)$m[1], 'user' => $m[2], 'cpu' => round($cpu / $cores, 1), 'cmd' => mb_substr($m[6], 0, 160)];
    }
    foreach ($apps as &$a) { $a['cpu'] = round($a['cpu'] / $cores, 1); $a['mem'] = (int)$a['mem']; } unset($a);
    $apps = array_values($apps);
    usort($apps, function ($a, $b) { return $b['cpu'] <=> $a['cpu'] ?: $b['mem'] <=> $a['mem']; });
    return ['cores' => $cores, 'apps' => array_slice($apps, 0, 25), 'time' => time()];
}

// ================= iPhone: upload keys (for the Shortcuts automation) and filing a photo into Camera Backup =================
/** the user's photo-backup drive: the one marked for backup, else the first drive that works */
function backup_drive_of($u, &$why = null) {
    $first = null; $seen = [];
    foreach (user_drives($u) as $dn => $d) {
        if (!empty($d['usb'])) { $seen[] = "$dn: a USB disk"; continue; }
        if (drive_unmounted($d)) { $seen[] = "$dn: its disk is not connected"; continue; }
        $root = drive_root($u, $d);
        if (!is_dir($root) || !is_writable($root)) { $seen[] = "$dn: cannot write to " . $root; continue; }
        if (!empty($d['backup'])) return $dn;
        if ($first === null) $first = $dn;
    }
    if ($first === null) $why = $seen ? 'No drive can be used — ' . implode('; ', $seen) : 'This user has no drives. Admin: Server → Users → ' . $u['name'] . ' → tick a drive (e.g. BIG1).';
    return $first;
}
/** a key that only uploads (no password on the phone): kept as a hash, shown once */
function ios_key_user($key) {
    $key = trim((string)$key);
    if (strlen($key) < 20) return null;
    $h = hash('sha256', $key);
    foreach (load_users() as $n => $x) foreach ($x['upkeys'] ?? [] as $kh => $info) if (hash_equals($kh, $h)) { $u = user_record($n); $u['_dev'] = $info['device'] ?? 'iPhone'; $u['_kh'] = $kh; return $u; }
    return null;
}
/** when was it taken: the date the phone sent, else EXIF / video tags, else now */
function ios_taken($abs, $name, $hint) {
    if ($hint !== '' && ($t = strtotime($hint)) && $t > 315532800 && $t <= time() + 86400) return $t;
    $t = taken_of($abs, $name, (int)@filemtime($abs));
    if ($t && $t > 315532800 && abs($t - (int)@filemtime($abs)) > 5) return $t;
    if (is_executable('/usr/bin/exiftool')) {   // HEIC
        $o = trim((string)@shell_exec('/usr/bin/exiftool -s3 -d %s -DateTimeOriginal -CreateDate ' . escapeshellarg($abs) . ' 2>/dev/null'));
        foreach (explode("\n", $o) as $l) if (ctype_digit(trim($l)) && (int)$l > 315532800) return (int)$l;
    }
    return $t ?: time();
}
/** put an uploaded file into <backup drive>/Camera Backup/<device>/Photos|Videos/YYYY-MM (same layout as the Android app).
 *  Same name and size already there → it is dropped (already backed up). Returns [status, rel path] */
function ios_file_in($u, $tmp, $name, $device, $hint = '') {
    $name = clean_name($name);
    // the Shortcut may send "IMG_1234" without the ending: tell it from the file itself
    if (pathinfo($name, PATHINFO_EXTENSION) === '' || $name === '.') {
        $mt = function_exists('mime_content_type') ? (string)@mime_content_type($tmp) : '';
        $ext = ['image/heic' => 'HEIC', 'image/heif' => 'HEIC', 'image/jpeg' => 'JPG', 'image/png' => 'PNG', 'image/gif' => 'GIF', 'image/webp' => 'WEBP',
                'video/quicktime' => 'MOV', 'video/mp4' => 'MP4', 'video/x-m4v' => 'M4V'][$mt] ?? (strpos($mt, 'video/') === 0 ? 'MOV' : 'JPG');
        $base = trim($name, '. ') !== '' ? trim($name, '. ') : 'IMG-' . date('Ymd-His');
        $name = $base . '.' . $ext;
    }
    $dn = backup_drive_of($u);
    if ($dn === null) { @unlink($tmp); fail('No drive to back up to', 500); }
    $t = ios_taken($tmp, $name, $hint);
    $kind = media_kind($name) === 'video' ? 'Videos' : 'Photos';
    $device = trim(preg_replace('/[\/\\\\\x00-\x1f]/', '-', $device)) ?: 'iPhone';
    $rel = $dn . '/Camera Backup/' . $device . '/' . $kind . '/' . date('Y-m', $t);
    $dir = abs_path($u, $rel);
    if (!is_dir($dir) && !@mkdir($dir, 0775, true)) { @unlink($tmp); fail('Could not create ' . $rel, 500); }
    $size = fsize($tmp);
    $dst = $dir . '/' . $name;
    if (is_file($dst) && fsize($dst) == $size) { @unlink($tmp); return ['skipped', $rel . '/' . $name]; }
    if (file_exists($dst)) {   // same name, different photo (iPhone names repeat after IMG_9999)
        $pi = pathinfo($name); $i = 2;
        do { $n2 = $pi['filename'] . " ($i)" . (isset($pi['extension']) ? '.' . $pi['extension'] : ''); $i++; } while (file_exists("$dir/$n2") && !(is_file("$dir/$n2") && fsize("$dir/$n2") == $size));
        if (is_file("$dir/$n2")) { @unlink($tmp); return ['skipped', "$rel/$n2"]; }
        $name = $n2; $dst = "$dir/$n2";
    }
    if (!@rename($tmp, $dst)) { if (!@copy($tmp, $dst)) { @unlink($tmp); fail('Could not save the file', 500); } @unlink($tmp); }
    @chmod($dst, 0664); @touch($dst, $t);
    @touch(SYS_DIR . '/autoalbums/.stale');
    if (function_exists('hist_add')) hist_add(['kind' => 'backup', 'user' => $u['name'], 'files' => 1, 'bytes' => $size, 'photos' => $kind === 'Photos' ? 1 : 0, 'videos' => $kind === 'Videos' ? 1 : 0, 'src' => $device]);
    return ['saved', $rel . '/' . $name];
}
/** add a file to the user's album of that name (made if missing) */
function album_add_named($u, $album, $rel) {
    $album = trim((string)$album);
    if ($album === '' || mb_strlen($album) > 60) return;
    $list = albums_of($u); $i = null;
    foreach ($list as $k => $a) if (mb_strtolower($a['name']) === mb_strtolower($album)) $i = $k;
    if ($i === null) { $list[] = ['id' => b64url(random_bytes(6)), 'name' => $album, 'items' => [], 'cover' => '', 'created' => time()]; $i = count($list) - 1; }
    if (!in_array($rel, $list[$i]['items'], true)) $list[$i]['items'][] = $rel;
    albums_put($u, $list);
}
