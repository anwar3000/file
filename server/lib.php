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
function fail($msg, $code = 400) { json_out(['error' => $msg], $code); }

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

function make_token($user, $exp) {
    $payload = b64url(json_encode(['u' => $user, 'exp' => $exp, 'iat' => time()]));
    return $payload . '.' . sign($payload);
}
function user_record($name) {
    $users = load_users();
    if (!isset($users[$name])) return null;
    $r = $users[$name];
    $r['name'] = $name;
    return $r;
}
function check_token($tok) {
    $parts = explode('.', $tok);
    if (count($parts) !== 2) return null;
    if (!hash_equals(sign($parts[0]), $parts[1])) return null;
    $p = json_decode(b64url_dec($parts[0]), true);
    if (!$p || $p['exp'] < time()) return null;
    $u = user_record($p['u']);
    if (!$u) return null;
    if (!empty($u['since']) && $p['iat'] < $u['since']) return null; // password changed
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
function all_drives() {
    $d = load_json('drives.json');
    if (!$d) $d = [['name' => 'Main', 'path' => STORAGE_ROOT, 'backup' => true]];
    return $d;
}
function user_drives($u) {
    $out = [];
    $allow = isset($u['drives']) && is_array($u['drives']) && $u['drives'] ? $u['drives'] : null;
    foreach (all_drives() as $d) {
        if ($allow !== null && !in_array($d['name'], $allow, true)) continue;
        $out[$d['name']] = $d;
    }
    return $out;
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
        $root = drive_root($u, $d);
        $ok = is_dir($root) && is_writable($root);
        $out[] = ['name' => $name, 'path' => $name, 'type' => 'drive', 'size' => 0,
            'mtime' => (int)@filemtime($root), 'free' => (int)@disk_free_space($root),
            'total' => (int)@disk_total_space($root), 'backup' => !empty($d['backup']), 'ok' => $ok];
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
        'size' => $isDir ? 0 : (int)@filesize($abs),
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
function copy_any($src, $dst) {
    if (is_dir($src)) {
        @mkdir($dst, 0775);
        foreach (scandir($src) as $n) if ($n !== '.' && $n !== '..') copy_any($src . '/' . $n, $dst . '/' . $n);
    } else {
        if (!@copy($src, $dst)) fail('Copy failed: ' . basename($src), 500);
    }
}
function dir_size($p) {
    $s = 0;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($p, FilesystemIterator::SKIP_DOTS));
    foreach ($it as $f) if ($f->isFile()) $s += $f->getSize();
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
    $map = ['jpg'=>'image/jpeg','jpeg'=>'image/jpeg','png'=>'image/png','gif'=>'image/gif','webp'=>'image/webp',
        'svg'=>'image/svg+xml','mp4'=>'video/mp4','webm'=>'video/webm','mov'=>'video/quicktime','mkv'=>'video/x-matroska',
        'mp3'=>'audio/mpeg','m4a'=>'audio/mp4','wav'=>'audio/wav','ogg'=>'audio/ogg','pdf'=>'application/pdf',
        'txt'=>'text/plain; charset=utf-8','log'=>'text/plain; charset=utf-8','csv'=>'text/plain; charset=utf-8',
        'json'=>'text/plain; charset=utf-8','md'=>'text/plain; charset=utf-8','zip'=>'application/zip'];
    return isset($map[$ext]) ? $map[$ext] : 'application/octet-stream';
}
function send_file($f, $inline) {
    $size = filesize($f);
    $mime = mime_of($f);
    // Never render svg/html inline from the same origin (script injection)
    if ($mime === 'image/svg+xml') $inline = false;
    $start = 0; $end = $size - 1;
    header('Accept-Ranges: bytes');
    if (isset($_SERVER['HTTP_RANGE']) && preg_match('/bytes=(\d*)-(\d*)/', $_SERVER['HTTP_RANGE'], $m)) {
        if ($m[1] === '' && $m[2] !== '') { $start = max(0, $size - (int)$m[2]); }
        else { $start = (int)$m[1]; if ($m[2] !== '') $end = min((int)$m[2], $size - 1); }
        if ($start > $end || $start >= $size) {
            http_response_code(416); header("Content-Range: bytes */$size"); exit;
        }
        http_response_code(206);
        header("Content-Range: bytes $start-$end/$size");
    }
    $name = basename($f);
    header('Content-Type: ' . $mime);
    header('X-Content-Type-Options: nosniff');
    header('Content-Length: ' . ($end - $start + 1));
    header('Content-Disposition: ' . ($inline ? 'inline' : 'attachment') .
        "; filename=\"" . str_replace('"', '', $name) . "\"; filename*=UTF-8''" . rawurlencode($name));
    header('Cache-Control: private, max-age=3600');
    @set_time_limit(0);
    while (ob_get_level()) ob_end_clean();
    $fh = fopen($f, 'rb');
    fseek($fh, $start);
    $left = $end - $start + 1;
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
    header('Content-Length: ' . filesize($tmp));
    header("Content-Disposition: attachment; filename=\"" . str_replace('"', '', $name) . "\"; filename*=UTF-8''" . rawurlencode($name));
    readfile($tmp);
    unlink($tmp);
    exit;
}

// ---------- signed URLs + thumbnails ----------
function signed_url($u, $rel, $action) {
    $exp = (int)(ceil(time() / 3600) * 3600) + 6 * 3600; // rounded so URLs stay cache-friendly
    $sig = sign($u['name'] . '|' . $rel . '|' . $exp);
    return 'api.php?' . http_build_query(['action' => $action, 'u' => $u['name'], 'path' => $rel, 'e' => $exp, 's' => $sig]);
}
function media_kind($name) {
    $ext = strtolower(pathinfo($name, PATHINFO_EXTENSION));
    if (in_array($ext, ['jpg','jpeg','png','gif','webp','heic','heif','bmp'])) return 'image';
    if (in_array($ext, ['mp4','mov','mkv','webm','3gp','avi','m4v'])) return 'video';
    return '';
}
function add_urls($u, $items) {
    foreach ($items as &$it) {
        if ($it['type'] !== 'file') continue;
        $k = media_kind($it['name']);
        if ($k !== '') { $it['kind'] = $k; $it['thumb'] = signed_url($u, $it['path'], 'thumb'); }
    }
    return $items;
}
function send_thumb($f) {
    $dir = SYS_DIR . '/thumbs';
    if (!is_dir($dir)) @mkdir($dir, 0770, true);
    $key = sha1($f . '|' . filesize($f) . '|' . filemtime($f));
    $t = $dir . '/' . substr($key, 0, 2) . '/' . $key . '.jpg';
    if (!is_file($t)) {
        @mkdir(dirname($t), 0770, true);
        if (!make_thumb($f, $t)) { http_response_code(204); exit; }
    }
    while (ob_get_level()) ob_end_clean();
    header('Content-Type: image/jpeg');
    header('Content-Length: ' . filesize($t));
    header('Cache-Control: private, max-age=604800, immutable');
    readfile($t);
    exit;
}
function make_thumb($src, $dst, $max = 320) {
    $kind = media_kind($src);
    if ($kind === 'video') {
        $ff = trim((string)@shell_exec('command -v ffmpeg'));
        if ($ff === '') return false;
        $cmd = escapeshellarg($ff) . ' -loglevel error -y -ss 1 -i ' . escapeshellarg($src) .
            ' -frames:v 1 -vf "scale=' . $max . ':-2" ' . escapeshellarg($dst) . ' 2>&1';
        @shell_exec($cmd);
        if (!is_file($dst)) { // very short clip: grab first frame
            @shell_exec(escapeshellarg($ff) . ' -loglevel error -y -i ' . escapeshellarg($src) .
                ' -frames:v 1 -vf "scale=' . $max . ':-2" ' . escapeshellarg($dst) . ' 2>&1');
        }
        return is_file($dst) && filesize($dst) > 0;
    }
    if (!function_exists('imagecreatetruecolor')) return false;
    $info = @getimagesize($src);
    if (!$info) return false;
    switch ($info[2]) {
        case IMAGETYPE_JPEG: $im = @imagecreatefromjpeg($src); break;
        case IMAGETYPE_PNG:  $im = @imagecreatefrompng($src); break;
        case IMAGETYPE_GIF:  $im = @imagecreatefromgif($src); break;
        default: $im = (defined('IMAGETYPE_WEBP') && $info[2] === IMAGETYPE_WEBP && function_exists('imagecreatefromwebp'))
            ? @imagecreatefromwebp($src) : false;
    }
    if (!$im) return false;
    // Respect phone camera rotation
    if ($info[2] === IMAGETYPE_JPEG && function_exists('exif_read_data')) {
        $ex = @exif_read_data($src);
        $o = isset($ex['Orientation']) ? $ex['Orientation'] : 1;
        if ($o == 3) $im = imagerotate($im, 180, 0);
        elseif ($o == 6) $im = imagerotate($im, -90, 0);
        elseif ($o == 8) $im = imagerotate($im, 90, 0);
    }
    $w = imagesx($im); $h = imagesy($im);
    $s = min(1, $max / max($w, $h));
    $nw = max(1, (int)($w * $s)); $nh = max(1, (int)($h * $s));
    $th = imagecreatetruecolor($nw, $nh);
    imagefill($th, 0, 0, imagecolorallocate($th, 255, 255, 255));
    imagecopyresampled($th, $im, 0, 0, 0, 0, $nw, $nh, $w, $h);
    $ok = imagejpeg($th, $dst, 78);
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
