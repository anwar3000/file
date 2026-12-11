<?php
// PUBLIC PAGE — served on its own port 8088 (no sign-in there, the login site and API are not reachable on that port).
//   /?p=SUB               browse the open folder          /?i=ID&f=SUB   browse something staff shared
//   &dl=1 download · &view=1 open in browser · &th=1 small preview
//   POST ?p=SUB&up=1  (user, pass, file | mkdir) → JSON, one file per request; senders (name + password) are made in Settings → Public page
require __DIR__ . '/lib.php';
header('X-Robots-Tag: noindex, nofollow');
header('Referrer-Policy: no-referrer');
header('X-Content-Type-Options: nosniff');
$c = pub_cfg();
$h = function ($s) { return htmlspecialchars((string)$s, ENT_QUOTES); };
// Only on the public port. On the normal site the address stays a plain sign-in page.
if (!pub_port()) { header('Location: index.html'); exit; }
if (empty($c['on'])) { http_response_code(503); ?><!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Not open right now</title><body style="margin:0;font:16px/1.5 system-ui,sans-serif;background:#F3F5F8;color:#1B2230;display:grid;place-items:center;min-height:100vh;text-align:center;padding:20px">
<div><img src="logo.png" width="56" height="56" alt="" style="border-radius:14px"><h1 style="font-size:22px;margin:14px 0 4px">This page is not open right now</h1>
<p style="margin:0;color:#5B6576">Ask the person who sent you the link to open it again.</p></div></body></html><?php exit; }

// ----- sign-in: nothing on the page (list, preview, download, upload) opens without a name + password -----
if (isset($_GET['logout'])) { pub_session_end(); header('Location: ./'); exit; }
$loginErr = '';
if (isset($_GET['login']) && $_SERVER['REQUEST_METHOD'] === 'POST') {
    list($loginErr, $k) = pub_login($c, param('user'), param('pass'));
    if ($loginErr === '') {
        pub_session_make($c, $k);
        $c['senders'][$k]['seen'] = time(); pub_save($c);
        hist_add(['user' => 'public', 'kind' => 'login', 'label' => 'Public page sign-in: ' . $c['senders'][$k]['name'] . ' · ' . client_ip(), 'ok' => 1]);
        $next = (string)param('next');
        header('Location: ' . (preg_match('/^\?[^\r\n]*$/', $next) ? './' . $next : './')); exit;
    }
}
$me = pub_session($c);
if (!$me) {
    if (isset($_GET['up']) || isset($_GET['th']) || isset($_GET['dl']) || isset($_GET['view']) || isset($_GET['app'])) {
        if (isset($_GET['up'])) fail('Signed out. Reload the page and sign in again.', 401);
        http_response_code(401); exit('Sign in first.');
    }
    $next = (string)($_SERVER['QUERY_STRING'] ?? ''); $next = $next === '' || strpos($next, 'login') !== false ? '' : '?' . $next;
    http_response_code($loginErr === '' ? 200 : 403);
    $title = $c['title'] ?: 'Pi Cloud'; ?><!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title><?= $h($title) ?> · Sign in</title><link rel="icon" href="logo.png"><meta name="theme-color" content="#0C1E3A">
<style>
:root{--navy:#0C1E3A;--gold:#D4A72C;--bg:#F4F6F9;--ink:#15202E;--soft:#5D6878;--line:#C9D0DA;--sheet:#fff;--act:#0F5E73;--bad:#B42318}
@media (prefers-color-scheme:dark){:root{--bg:#0D1520;--ink:#E7ECF3;--soft:#98A3B4;--line:#3A4A61;--sheet:#1A2536;--act:#57BFD2;--bad:#F97066}}
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;padding:20px}
.card{width:100%;max-width:380px;background:var(--sheet);border:1px solid var(--line);border-radius:18px;padding:28px 24px}
.hd{display:flex;align-items:center;gap:12px;margin-bottom:18px}.hd img{width:48px;height:48px;border-radius:12px;background:var(--navy)}
h1{font-size:20px;margin:0}.hd span{color:var(--soft);font-size:14px}
label{display:block;font-size:14px;font-weight:600;margin:12px 0 4px}
input{width:100%;font:inherit;padding:12px 14px;border:1px solid var(--line);border-radius:10px;background:transparent;color:inherit}
input:focus{outline:3px solid var(--gold);outline-offset:1px}
button{width:100%;margin-top:18px;font:600 16px/1 inherit;padding:14px;border:0;border-radius:10px;background:var(--act);color:#fff;cursor:pointer}
@media (prefers-color-scheme:dark){button{color:#0D1520}}
.err{color:var(--bad);margin:12px 0 0;font-size:14.5px}.foot{margin-top:16px;color:var(--soft);font-size:13px;text-align:center}
</style></head><body>
<form class="card" method="post" action="./?login=1">
  <div class="hd"><img src="logo.png" alt=""><div><h1><?= $h($title) ?></h1><span>Sign in to see and send files</span></div></div>
  <input type="hidden" name="next" value="<?= $h($next) ?>">
  <label for="u">Name</label><input id="u" name="user" autocomplete="username" autocapitalize="off" required value="<?= $h(param('user')) ?>" <?= $loginErr === '' ? 'autofocus' : '' ?>>
  <label for="p">Password</label><input id="p" name="pass" type="password" autocomplete="current-password" required <?= $loginErr !== '' ? 'autofocus' : '' ?>>
  <?php if ($loginErr !== ''): ?><p class="err" role="alert"><?= $h($loginErr === 'Wrong name or password' ? 'That name or password is not right.' : $loginErr) ?></p><?php endif; ?>
  <button type="submit">Sign in</button>
  <p class="foot">No account? Ask the person who sent you this link.<br><?= $h(APP_NAME) ?> v<?= $h(APP_VERSION) ?></p>
</form></body></html><?php exit;
}
$who = $me['name'];

// an app / installer uploaded in Settings → Public page → Apps & links
if (isset($_GET['app'])) {
    $l = $c['links'][(int)$_GET['app']] ?? null;
    $o = $l && !empty($l['file']) ? user_record($l['owner'] ?? '') : null;
    $f = $o ? abs_path($o, clean_rel($l['file'])) : null;
    if (!$f || !is_file($f)) { http_response_code(404); exit('This file is not available any more.'); }
    hist_add(['user' => 'public', 'kind' => 'download', 'label' => 'Public download: ' . basename($f) . ' · ' . client_ip(), 'ok' => 1]);
    send_file($f, false);
}
$id = isset($_GET['i']) ? (string)$_GET['i'] : '';
$inItem = $id !== '';
$sub = clean_rel(isset($_GET[$inItem ? 'f' : 'p']) ? (string)$_GET[$inItem ? 'f' : 'p'] : '');
$base = $inItem ? pub_item_path($c, $id) : pub_root($c);
$target = $base === null ? null : ($sub === '' ? $base : $base . '/' . $sub);
$q = function ($s) use ($inItem, $id) { return $inItem ? 'i=' . urlencode($id) . '&f=' . urlencode($s) : 'p=' . urlencode($s); };

// ----- upload (open folder only, sender name + password) -----
if (isset($_GET['up'])) {
    if ($inItem || $target === null || !is_dir($target)) fail('This folder is not available', 404);
    if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
    if (empty($c['upload'])) fail('Sending files is switched off', 403);
    if (isset($_GET['check'])) json_out(['ok' => true]);
    $mk = trim(param('mkdir'));
    if ($mk !== '') { $n = pub_free_name($target, $mk); if (!@mkdir("$target/$n", 0775)) fail('Could not create the folder', 500); hist_add(['user' => 'public', 'kind' => 'upload', 'label' => "Public new folder by $who: " . ($sub === '' ? '' : "$sub/") . $n . ' · ' . client_ip(), 'ok' => 1]); json_out(['ok' => true, 'name' => $n]); }
    if (empty($_FILES['file']) || $_FILES['file']['error'] !== UPLOAD_ERR_OK) fail('Upload failed (max 80 MB per file)', 400);
    $n = pub_free_name($target, $_FILES['file']['name']);
    if (!move_uploaded_file($_FILES['file']['tmp_name'], "$target/$n")) fail('Could not save the file', 500);
    @chmod("$target/$n", 0664);
    hist_add(['user' => 'public', 'kind' => 'upload', 'label' => "Public upload by $who: " . ($sub === '' ? '' : "$sub/") . $n . ' · ' . client_ip(), 'ok' => 1]);
    pub_sender_used($me['key']);
    json_out(['ok' => true, 'name' => $n]);
}

if ($target !== null && !file_exists($target)) $target = null;
if ($target !== null && is_file($target)) {
    if (isset($_GET['th'])) send_thumb($target, 320);
    if (isset($_GET['dl'])) send_file($target, false);
    send_file($target, true);   // view
}

// ----- data for the page -----
$size = function ($b) { return $b >= 1073741824 ? round($b / 1073741824, 2) . ' GB' : ($b >= 1048576 ? round($b / 1048576, 1) . ' MB' : max(1, round($b / 1024)) . ' KB'); };
$when = function ($t) { return $t ? date(date('Y', $t) === date('Y') ? 'j M' : 'j M Y', $t) : ''; };
$skip = function ($n) { return $n === '.' || $n === '..' || $n[0] === '.' || substr($n, -13) === '.picloud-part'; };
$items = [];
if ($target !== null) {
    foreach (scandir($target) as $n) {
        if ($skip($n)) continue;
        $it = item_info("$target/$n", $n, $sub);
        $it['kind'] = $it['type'] === 'dir' ? 'dir' : media_kind($n);
        $items[] = $it;
    }
    usort($items, 'sort_items');
}
$home = !$inItem && $sub === '';
$root = pub_root($c);
$subdirs = [];   // folders of the open folder, for the side menu
if ($root) foreach (scandir($root) as $n) if (!$skip($n) && is_dir("$root/$n")) $subdirs[] = $n;
natcasesort($subdirs);

// one walk over everything public: search, newest files, totals (bounded so a huge folder stays quick)
$s = trim((string)($_GET['s'] ?? ''));
$found = $s !== '' ? [] : null; $recent = []; $nFiles = 0; $nBytes = 0; $newest = 0;
$roots = [];
if ($root) $roots[] = [$root, null, 'Public folder'];
foreach ($c['items'] as $k => $it) if (($p = pub_item_path($c, $k)) !== null) $roots[] = [$p, $k, $it['name']];
$needle = mb_strtolower($s); $seen = 0;
$link = function ($key, $rel) { return $key === null ? '?p=' . urlencode($rel) : '?i=' . urlencode($key) . '&f=' . urlencode($rel); };
foreach ($roots as [$rt, $key, $label]) {
    if (is_file($rt)) {
        $nFiles++; $nBytes += fsize($rt); $m = @filemtime($rt); $newest = max($newest, $m);
        $recent[] = ['name' => basename($rt), 'href' => $link($key, ''), 'size' => fsize($rt), 'mtime' => $m, 'kind' => media_kind($rt), 'where' => 'Shared with you'];
        if ($found !== null && strpos(mb_strtolower(basename($rt)), $needle) !== false) $found[] = ['name' => basename($rt), 'href' => $link($key, ''), 'dir' => false, 'where' => 'Shared with you', 'size' => fsize($rt), 'mtime' => $m, 'kind' => media_kind($rt)];
        continue;
    }
    $stack = [['', 0]];
    while ($stack && $seen < 25000) {
        [$rel, $depth] = array_pop($stack);
        foreach (@scandir($rt . ($rel === '' ? '' : "/$rel")) ?: [] as $n) {
            if ($skip($n)) continue;
            $seen++;
            $r2 = $rel === '' ? $n : "$rel/$n"; $abs = "$rt/$r2"; $dir = is_dir($abs);
            $where = $label . ($rel === '' ? '' : " / $rel");
            if (!$dir) {
                $sz = fsize($abs); $m = (int)@filemtime($abs);
                $nFiles++; $nBytes += $sz; $newest = max($newest, $m);
                $recent[] = ['name' => $n, 'href' => $link($key, $r2), 'size' => $sz, 'mtime' => $m, 'kind' => media_kind($n), 'where' => $where];
                if (count($recent) > 60) { usort($recent, function ($a, $b) { return $b['mtime'] <=> $a['mtime']; }); $recent = array_slice($recent, 0, 8); }
            }
            if ($found !== null && count($found) < 200 && strpos(mb_strtolower($n), $needle) !== false)
                $found[] = ['name' => $n, 'href' => $link($key, $r2), 'dir' => $dir, 'where' => $where, 'size' => $dir ? 0 : fsize($abs), 'mtime' => (int)@filemtime($abs), 'kind' => $dir ? 'dir' : media_kind($n)];
            if ($dir && $depth < 8) $stack[] = [$r2, $depth + 1];
        }
    }
}
usort($recent, function ($a, $b) { return $b['mtime'] <=> $a['mtime']; });
$recent = array_slice($recent, 0, 6);

$shared = [];
if ($home && $found === null) foreach ($c['items'] as $k => $it) if (($p = pub_item_path($c, $k)) !== null) $shared[] = $it + ['id' => $k, 'dir' => is_dir($p), 'size' => is_dir($p) ? 0 : fsize($p), 'mtime' => (int)@filemtime($p), 'kind' => is_dir($p) ? 'dir' : media_kind($it['name'])];
$apps = [];
if (!empty($c['showApp'])) $apps[] = ['title' => APP_NAME, 'note' => 'Photo backup and files for your phone', 'url' => 'https://github.com/anwar3000/file/releases/latest/download/PiCloud.apk', 'app' => 1, 'ext' => 'APK', 'ver' => APP_VERSION];
foreach ($c['links'] as $k => $l) {
    if (!empty($l['file'])) {
        $o = user_record($l['owner'] ?? ''); $f = $o ? abs_path($o, clean_rel($l['file'])) : null;
        if (!$f || !is_file($f)) continue;
        $l['url'] = '?app=' . $k; $l['dl'] = 1; $l['ext'] = strtoupper(pathinfo($f, PATHINFO_EXTENSION)); $l['bytes'] = fsize($f); $l['mtime'] = (int)@filemtime($f);
    } else {
        $l['ext'] = preg_match('/\.(apk|exe|msi|zip)(\?|$)/i', $l['url'], $m) ? strtoupper($m[1]) : '';
    }
    $apps[] = $l;
}
$platform = function ($ext) { return $ext === 'APK' ? 'Android' : (in_array($ext, ['EXE', 'MSI'], true) ? 'Windows' : ($ext === 'DMG' || $ext === 'PKG' ? 'Mac' : ($ext === '' ? 'Web link' : $ext))); };
$canUp = !$inItem && $found === null && $target !== null && !empty($c['upload']);
$crumbs = []; $acc = '';
foreach ($sub === '' ? [] : explode('/', $sub) as $part) { $acc = $acc === '' ? $part : "$acc/$part"; $crumbs[] = [$part, $acc]; }
$rootName = $inItem ? ($c['items'][$id]['name'] ?? 'Shared') : 'Public folder';
$here = $crumbs ? end($crumbs)[0] : $rootName;
$ext = function ($n) { return strtolower(pathinfo($n, PATHINFO_EXTENSION)); };
// file icon: a page with a folded corner, coloured and labelled by type
$icon = function ($kind, $name) use ($ext, $h) {
    if ($kind === 'dir') return '<svg class="fi" viewBox="0 0 40 40" aria-hidden="true"><path d="M4 11.5A2.5 2.5 0 0 1 6.5 9h9l3 3.2h15A2.5 2.5 0 0 1 36 14.7V30a2.5 2.5 0 0 1-2.5 2.5h-27A2.5 2.5 0 0 1 4 30z" fill="var(--gold)"/><path d="M4 16h32v14a2.5 2.5 0 0 1-2.5 2.5h-27A2.5 2.5 0 0 1 4 30z" fill="var(--gold2)"/></svg>';
    $e = $ext($name);
    $map = ['pdf' => ['PDF', '#D1452B'], 'doc' => ['DOC', '#2B5FD9'], 'docx' => ['DOC', '#2B5FD9'], 'xls' => ['XLS', '#1E8A4C'], 'xlsx' => ['XLS', '#1E8A4C'], 'csv' => ['CSV', '#1E8A4C'],
            'ppt' => ['PPT', '#D9772B'], 'pptx' => ['PPT', '#D9772B'], 'zip' => ['ZIP', '#6B7280'], 'rar' => ['RAR', '#6B7280'], '7z' => ['7Z', '#6B7280'], 'apk' => ['APK', '#2F9E6E'],
            'exe' => ['EXE', '#4B5563'], 'msi' => ['MSI', '#4B5563'], 'txt' => ['TXT', '#64748B'], 'dwg' => ['DWG', '#8B3FD9'], 'dxf' => ['DXF', '#8B3FD9']];
    if ($kind === 'image') [$t, $col] = [$e === 'png' ? 'PNG' : 'JPG', '#0E8299'];
    elseif ($kind === 'video') [$t, $col] = ['VID', '#C0306A'];
    elseif ($kind === 'audio') [$t, $col] = ['AUD', '#7A3FD9'];
    else [$t, $col] = $map[$e] ?? [strtoupper(mb_substr($e ?: 'FILE', 0, 4)), '#64748B'];
    return '<svg class="fi" viewBox="0 0 40 40" aria-hidden="true"><path d="M9 3h15l9 9v23a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z" fill="var(--sheet)" stroke="var(--line2)"/><path d="M24 3v7a2 2 0 0 0 2 2h7" fill="none" stroke="var(--line2)"/>'
         . '<rect x="4" y="20" width="' . (strlen($t) > 3 ? 27 : 23) . '" height="11" rx="2.5" fill="' . $col . '"/><text x="' . (strlen($t) > 3 ? 17.5 : 15.5) . '" y="28.2" text-anchor="middle" font-size="7.6" font-weight="700" fill="#fff" font-family="Sora,sans-serif">' . $h($t) . '</text></svg>';
};
$row = function ($name, $href, $kind, $isDir, $bytes, $mtime, $where = '') use ($h, $icon, $size, $when) {
    $media = $kind === 'image' || $kind === 'video';
    $thumb = $media ? '<img class="th" loading="lazy" src="' . $h($href . '&th=1') . '" alt="" onerror="this.remove()">' : '';
    $open = $isDir ? $href : ($media ? $href . '&view=1' : $href . '&dl=1');
    $lb = $media ? ' data-lb="' . $h($href . '&view=1') . '" data-kind="' . $kind . '" data-dl="' . $h($href . '&dl=1') . '"' : '';
    $o = '<tr class="r" data-name="' . $h(mb_strtolower($name)) . '"><td class="c-name"><a class="nm" href="' . $h($open) . '"' . $lb . '><span class="lead">' . $icon($kind, $name) . $thumb . '</span>';
    $o .= '<span class="tx"><span class="t">' . $h($name) . '</span>' . ($where !== '' ? '<span class="w">' . $h($where) . '</span>' : '') . '<span class="m">' . ($isDir ? 'Folder' : $h($size($bytes))) . ($mtime ? ', ' . $h($when($mtime)) : '') . '</span></span></a></td>';
    $o .= '<td class="c-size">' . ($isDir ? '—' : $h($size($bytes))) . '</td><td class="c-date">' . $h($when($mtime)) . '</td>';
    $o .= '<td class="c-act">' . ($isDir ? '<a class="b-open" href="' . $h($href) . '">Open</a>' : '<a class="b-dl" href="' . $h($href . '&dl=1') . '" download aria-label="Download ' . $h($name) . '"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4v11m0 0-4.5-4.5M12 15l4.5-4.5M5 19h14"/></svg><span>Download</span></a>') . '</td></tr>';
    return $o;
};
$table = function ($rows, $empty) {
    if ($rows === '') return '<div class="empty">' . $empty . '</div>';
    return '<div class="tbl"><table><thead><tr><th class="c-name">Name</th><th class="c-size">Size</th><th class="c-date">Modified</th><th class="c-act"><span class="sr">Action</span></th></tr></thead><tbody>' . $rows . '</tbody></table></div>';
};
$title = $c['title'] ?: 'Pi Cloud';
$ago = function ($t) { $d = time() - $t; return $d < 3600 ? 'within the hour' : ($d < 86400 ? 'today' : ($d < 172800 ? 'yesterday' : date('j M', $t))); };
?><!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title><?= $h($title) ?></title><link rel="icon" href="logo.png"><meta name="theme-color" content="#0C1E3A">
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Public+Sans:wght@400;500;600&family=Sora:wght@500;600;700&display=swap" rel="stylesheet">
<style>
:root{--navy:#0C1E3A;--navy2:#13294B;--gold:#D4A72C;--gold2:#E7BE45;--paper:#FFFFFF;--bg:#F4F6F9;--ink:#15202E;--soft:#5D6878;--line:#E2E6EC;--line2:#C9D0DA;--sheet:#FFFFFF;
 --act:#0F5E73;--act2:#0B4B5C;--ok:#1E8A4C;--bad:#B42318;--sans:"Public Sans",system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;--head:"Sora",var(--sans)}
@media (prefers-color-scheme:dark){:root{--paper:#121B29;--bg:#0D1520;--ink:#E7ECF3;--soft:#98A3B4;--line:#223044;--line2:#3A4A61;--sheet:#1A2536;--act:#57BFD2;--act2:#7DD0DF}}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%;scroll-behavior:smooth;scroll-padding-top:78px}
body{margin:0;background:var(--bg);color:var(--ink);font:15.5px/1.55 var(--sans)}
a{color:inherit}:focus-visible{outline:3px solid var(--gold);outline-offset:2px;border-radius:6px}
.sr{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0)}
.wrap{max-width:1180px;margin:0 auto;padding:0 24px}
/* top bar */
.top a.out{color:#fff;opacity:.8;font-size:14px;text-decoration:none;white-space:nowrap}.top a.out:hover{opacity:1;text-decoration:underline}
.top{position:sticky;top:0;z-index:5;background:var(--navy);color:#fff;border-bottom:1px solid rgba(255,255,255,.08)}
.top .wrap{display:flex;align-items:center;gap:14px;height:64px}
.top .logo{width:36px;height:36px;border-radius:10px}
.top .brand{text-decoration:none;line-height:1.15}.top .brand b{display:block;font:700 16.5px var(--head);letter-spacing:-.01em}.top .brand span{font-size:12px;color:#AFC0D8}
.top form{margin-left:auto;display:none;align-items:center;background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.14);border-radius:10px;width:min(360px,40vw)}
.top.scrolled form{display:flex}
.top form input{flex:1;min-width:0;background:transparent;border:0;outline:0;color:#fff;font:inherit;font-size:14.5px;padding:9px 12px}
.top form input::placeholder{color:#AFC0D8}
.top .send{margin-left:12px;text-decoration:none;font:600 14px var(--sans);color:var(--navy);background:var(--gold);padding:9px 14px;border-radius:10px;white-space:nowrap}
.top:not(.scrolled) .send{margin-left:auto}
/* hero */
.hero{background:var(--navy);color:#fff;position:relative;overflow:hidden}
.hero::before{content:"";position:absolute;inset:0;background:
 radial-gradient(700px 300px at 85% -40%,rgba(212,167,44,.28),transparent 70%),
 linear-gradient(rgba(255,255,255,.045) 1px,transparent 1px) 0 0/32px 32px,
 linear-gradient(90deg,rgba(255,255,255,.045) 1px,transparent 1px) 0 0/32px 32px}
.hero .wrap{position:relative;padding-top:46px;padding-bottom:50px}
.hero.compact .wrap{padding-top:26px;padding-bottom:30px}.hero.compact h1{font-size:clamp(24px,3.4vw,34px)}
.hero h1{font:700 clamp(30px,4.6vw,48px)/1.1 var(--head);letter-spacing:-.025em;margin:0 0 10px;max-width:20ch}
.hero p.lede{color:#C4D2E6;margin:0 0 26px;max-width:58ch;font-size:16.5px}
form.find{display:flex;max-width:720px;background:#fff;border-radius:14px;padding:6px;box-shadow:0 18px 40px -18px rgba(0,0,0,.55)}
form.find svg{width:22px;margin:0 6px 0 12px;fill:none;stroke:#7B8798;stroke-width:2;flex:none;align-self:center}
form.find input{flex:1;min-width:0;border:0;outline:0;background:transparent;color:#15202E;font:inherit;font-size:17px;padding:12px 8px}
form.find button{border:0;border-radius:10px;background:var(--gold);color:var(--navy);font:700 15px var(--head);padding:0 24px;cursor:pointer}
form.find button:hover{background:var(--gold2)}
.facts{display:flex;flex-wrap:wrap;gap:28px;margin-top:28px;color:#C4D2E6;font-size:14px}
.facts b{display:block;color:#fff;font:600 22px/1.2 var(--head)}
/* layout */
.layout{display:grid;grid-template-columns:230px 1fr;gap:36px;margin-top:34px;margin-bottom:20px}
aside nav{position:sticky;top:88px}
aside h3{font:600 12.5px var(--head);color:var(--soft);margin:0 0 8px 10px}
aside a{display:flex;align-items:center;gap:10px;padding:8px 10px;border-radius:9px;text-decoration:none;color:var(--ink);font-size:14.5px}
aside a:hover{background:var(--paper)}aside a.on{background:var(--paper);font-weight:600;box-shadow:inset 3px 0 0 var(--gold)}
aside a svg{width:18px;height:18px;flex:none;fill:none;stroke:var(--soft);stroke-width:1.8}
aside .group{margin-bottom:22px}
aside .sub a{padding-left:38px;color:var(--soft)}
main{min-width:0}
section{margin-bottom:40px}
.sh{display:flex;align-items:baseline;justify-content:space-between;gap:14px;margin-bottom:14px;flex-wrap:wrap}
h2{font:600 21px/1.25 var(--head);letter-spacing:-.01em;margin:0}
.sh p{margin:2px 0 0;color:var(--soft);font-size:14.5px;flex-basis:100%}
/* apps */
.apps{display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:14px}
.app{display:flex;flex-direction:column;background:var(--paper);border:1px solid var(--line);border-radius:14px;padding:18px;gap:14px}
.app .hd{display:flex;gap:14px;align-items:center}
.app .ai{width:52px;height:52px;border-radius:13px;flex:none;display:grid;place-items:center;background:var(--navy);color:var(--gold);font:700 13px var(--head);overflow:hidden}
.app .ai img{width:100%;height:100%}
.app b{display:block;font:600 16.5px/1.3 var(--head)}.app .note{color:var(--soft);font-size:14px}
.app .ft{display:flex;align-items:center;gap:10px;margin-top:auto}
.pill{font-size:12.5px;font-weight:600;color:var(--soft);border:1px solid var(--line);border-radius:99px;padding:3px 10px;white-space:nowrap}
.app .go{margin-left:auto;text-decoration:none;font:600 14.5px var(--sans);color:#fff;background:var(--act);padding:9px 16px;border-radius:10px;white-space:nowrap}
@media (prefers-color-scheme:dark){.app .go,.b-dl{color:#0D1520}}
.app .go:hover{background:var(--act2)}
/* recent */
.recent{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:12px}
.rc{display:flex;flex-direction:column;gap:8px;text-decoration:none;background:var(--paper);border:1px solid var(--line);border-radius:12px;padding:14px}
.rc:hover{border-color:var(--act)}
.rc .fi{width:34px;height:34px}.rc b{font-weight:600;font-size:14px;line-height:1.35;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;word-break:break-word}
.rc span{font-size:12.5px;color:var(--soft)}
/* table */
.panel{background:var(--paper);border:1px solid var(--line);border-radius:14px;overflow:hidden}
.panel .ph{display:flex;align-items:center;gap:14px;padding:14px 18px;border-bottom:1px solid var(--line);flex-wrap:wrap}
.crumbs{font-size:14px;color:var(--soft);flex:1;min-width:200px}.crumbs a{color:var(--act);text-decoration:none}.crumbs a:hover{text-decoration:underline}.crumbs i{font-style:normal;margin:0 7px;color:var(--line2)}
.crumbs strong{color:var(--ink);font-weight:600}
.seg{display:inline-flex;border:1px solid var(--line);border-radius:9px;overflow:hidden}
.seg button{border:0;background:transparent;color:var(--soft);font:500 13.5px var(--sans);padding:6px 12px;cursor:pointer}
.seg button[aria-pressed=true]{background:var(--bg);color:var(--ink)}
.filter{border:1px solid var(--line);border-radius:9px;padding:6px 10px;font:inherit;font-size:14px;background:var(--paper);color:var(--ink);width:180px}
table{width:100%;border-collapse:collapse}
thead th{font:600 12.5px var(--sans);color:var(--soft);text-align:left;padding:10px 18px;border-bottom:1px solid var(--line);background:var(--bg)}
tbody td{padding:10px 18px;border-bottom:1px solid var(--line);vertical-align:middle}
tbody tr:last-child td{border-bottom:0}tbody tr:hover{background:var(--bg)}
.c-size,.c-date{white-space:nowrap;color:var(--soft);font-size:14px;width:110px}.c-act{width:1%;white-space:nowrap;text-align:right}
.nm{display:flex;align-items:center;gap:14px;text-decoration:none;min-width:0}
.lead{position:relative;width:40px;height:40px;flex:none}.fi{width:40px;height:40px}
.th{position:absolute;inset:0;width:40px;height:40px;object-fit:cover;border-radius:7px;background:var(--bg)}
.tx{min-width:0}.tx .t{display:block;font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;max-width:52ch}
.tx .w{display:block;font-size:13px;color:var(--soft);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.tx .m{display:none;font-size:13px;color:var(--soft)}
.b-dl{display:inline-flex;align-items:center;gap:7px;text-decoration:none;font:600 14px var(--sans);color:#fff;background:var(--act);padding:8px 14px;border-radius:9px}
.b-dl:hover{background:var(--act2)}.b-dl svg{width:17px;height:17px;fill:none;stroke:currentColor;stroke-width:2.2;stroke-linecap:round;stroke-linejoin:round}
.b-open{text-decoration:none;font:600 14px var(--sans);color:var(--act);border:1px solid var(--line);padding:7px 14px;border-radius:9px}
.b-open:hover{border-color:var(--act)}
.empty{padding:34px 18px;color:var(--soft);text-align:center}
/* tiles */
.tiles .tbl{padding:16px}.tiles table,.tiles tbody{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:14px}
.tiles thead{display:none}.tiles tr{display:flex;flex-direction:column;border:1px solid var(--line);border-radius:12px;overflow:hidden;background:var(--paper)}
.tiles td{display:block;border:0;padding:0}.tiles .c-size,.tiles .c-date{display:none}
.tiles .nm{flex-direction:column;align-items:stretch;gap:0}.tiles .lead{width:100%;height:auto;aspect-ratio:4/3;background:var(--bg);display:grid;place-items:center}
.tiles .lead .th{width:100%;height:100%;border-radius:0}.tiles .fi{width:56px;height:56px}
.tiles .tx{padding:10px 12px 4px}.tiles .tx .t{white-space:normal;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}.tiles .tx .m{display:block}
.tiles .c-act{text-align:left;padding:6px 12px 12px}.tiles .b-dl span{display:none}
/* send files */
.drop{background:var(--paper);border:1.5px dashed var(--line2);border-radius:14px;padding:26px}
.drop.over{border-color:var(--gold);background:color-mix(in srgb,var(--gold) 8%,var(--paper))}
.drop .row{display:flex;gap:10px;flex-wrap:wrap;margin-top:16px}.drop .row input{flex:1 1 180px}
.drop input[type=password]{flex:1 1 220px;min-width:0;padding:12px 14px;border-radius:10px;border:1px solid var(--line2);background:var(--paper);color:var(--ink);font:inherit}
.btn{border:0;border-radius:10px;padding:12px 18px;font:600 15px var(--sans);cursor:pointer;background:var(--act);color:#fff}.btn:hover{background:var(--act2)}
.btn.alt{background:transparent;color:var(--act);border:1px solid var(--line2)}
@media (prefers-color-scheme:dark){.btn{color:#0D1520}.btn.alt{color:var(--act)}}
#msg{margin-top:12px;font-size:14.5px}#msg:empty{display:none}#msg.bad{color:var(--bad)}#msg.ok{color:var(--ok)}
.prog:empty{display:none}.prog{list-style:none;margin:12px 0 0;padding:0;display:grid;gap:6px}
.prog li{position:relative;overflow:hidden;border-radius:8px;background:var(--bg);padding:8px 12px;font-size:14px}
.prog li i{position:absolute;inset:0 auto 0 0;width:0;background:color-mix(in srgb,var(--act) 16%,transparent);transition:width .2s}.prog li span{position:relative}
.prog li.ok i{width:100%;background:color-mix(in srgb,var(--ok) 16%,transparent)}.prog li.bad i{width:100%;background:color-mix(in srgb,var(--bad) 16%,transparent)}
/* viewer */
.lb{position:fixed;inset:0;z-index:9;background:rgba(6,12,22,.95);display:none;flex-direction:column}.lb.on{display:flex}
.lb .tb{display:flex;align-items:center;gap:10px;padding:12px 16px;color:#fff}.lb .tb b{flex:1;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.lb .tb a,.lb .tb button{color:#fff;background:rgba(255,255,255,.12);border:0;border-radius:9px;padding:8px 14px;font:600 14px var(--sans);cursor:pointer;text-decoration:none}
.lb .stage{flex:1;display:grid;place-items:center;padding:0 60px 20px;min-height:0}.lb img,.lb video{max-width:100%;max-height:100%;border-radius:6px}
.lb .nav{position:absolute;top:50%;transform:translateY(-50%);width:44px;height:64px;border:0;border-radius:10px;background:rgba(255,255,255,.12);color:#fff;font-size:26px;cursor:pointer}.lb .prev{left:8px}.lb .next{right:8px}
footer{background:var(--navy);color:#AFC0D8;font-size:13.5px;margin-top:20px}
footer .wrap{display:flex;justify-content:space-between;gap:14px;flex-wrap:wrap;padding-top:22px;padding-bottom:28px}footer b{color:#fff;font-weight:600}
@media (max-width:960px){.layout{grid-template-columns:1fr;gap:0}aside{display:none}}
@media (max-width:640px){.wrap{padding:0 16px}.c-size,.c-date,thead{display:none}.tx .m{display:block}tbody td{padding:10px 12px}.b-dl span{display:none}.b-dl{padding:9px}
 .hero .wrap{padding-top:30px;padding-bottom:34px}.facts{gap:18px}.facts b{font-size:18px}.top .brand span{display:none}.filter{display:none}.lb .stage{padding:0 8px 12px}}
@media (prefers-reduced-motion:reduce){*{transition:none!important;scroll-behavior:auto!important}}
</style></head><body>
<header class="top" id="top"><div class="wrap">
  <img class="logo" src="logo.png" alt="">
  <a class="brand" href="./"><b><?= $h($title) ?></b><span>File and app downloads</span></a>
  <form action="./" method="get" role="search"><input name="s" value="<?= $h($s) ?>" placeholder="Search files" aria-label="Search files"></form>
  <?php if ($canUp): ?><a class="send" href="#send">Send files</a><?php endif; ?>
  <a class="out" href="?logout=1" title="Signed in as <?= $h($who) ?>">Sign out</a>
</div></header>

<div class="hero<?= $home && $found === null ? '' : ' compact' ?>"><div class="wrap">
  <h1><?= $found !== null ? 'Results for “' . $h($s) . '”' : ($home ? 'Everything you need, in one place' : $h($here)) ?></h1>
  <p class="lede"><?= $found !== null ? 'Files and folders whose name contains your search, from every shared folder.' : ($home ? 'Download documents, price lists, manuals and apps shared by ' . $h($title) . '. Search by name or browse the folders below.' : 'Search everything, or pick a file below to download it.') ?></p>
  <form class="find" action="./" method="get" role="search">
    <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
    <input name="s" value="<?= $h($s) ?>" placeholder="Search by name: invoice, manual, price list…" aria-label="Search files" autocomplete="off">
    <button type="submit">Search</button>
  </form>
  <?php if ($found === null && $home): ?>
  <div class="facts">
    <div><b><?= number_format($nFiles) ?></b><?= $nFiles === 1 ? 'file' : 'files' ?> shared</div>
    <div><b><?= $h($size($nBytes)) ?></b>in total</div>
    <?php if (count($apps)): ?><div><b><?= count($apps) ?></b><?= count($apps) === 1 ? 'app or link' : 'apps and links' ?></div><?php endif; ?>
    <?php if ($newest): ?><div><b><?= $h($ago($newest)) ?></b>last update</div><?php endif; ?>
  </div>
  <?php endif; ?>
</div></div>

<div class="wrap layout">
  <aside><nav aria-label="Sections">
    <div class="group"><h3>Browse</h3>
      <a href="./" class="<?= $home && $found === null ? 'on' : '' ?>"><svg viewBox="0 0 24 24"><path d="M4 11 12 4l8 7v8a1 1 0 0 1-1 1h-5v-6h-4v6H5a1 1 0 0 1-1-1z"/></svg>Home</a>
      <?php if ($apps): ?><a href="./#apps"><svg viewBox="0 0 24 24"><rect x="4" y="4" width="7" height="7" rx="2"/><rect x="13" y="4" width="7" height="7" rx="2"/><rect x="4" y="13" width="7" height="7" rx="2"/><rect x="13" y="13" width="7" height="7" rx="2"/></svg>Apps and downloads</a><?php endif; ?>
      <?php if ($recent): ?><a href="./#recent"><svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8"/><path d="M12 8v4l3 2"/></svg>Recently added</a><?php endif; ?>
      <?php if ($c['items']): ?><a href="./#shared"><svg viewBox="0 0 24 24"><path d="M12 3v12m0-12-4 4m4-4 4 4M5 14v5h14v-5"/></svg>Shared with you</a><?php endif; ?>
    </div>
    <?php if ($root): ?><div class="group"><h3>Folders</h3>
      <a href="?p=#files" class="<?= !$inItem && $sub === '' && $found === null ? '' : '' ?>"><svg viewBox="0 0 24 24"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>Public folder</a>
      <div class="sub"><?php foreach (array_slice($subdirs, 0, 14) as $d): ?><a href="?p=<?= $h(urlencode($d)) ?>#files" class="<?= !$inItem && ($sub === $d || strpos($sub, "$d/") === 0) ? 'on' : '' ?>"><?= $h($d) ?></a><?php endforeach; ?></div>
    </div><?php endif; ?>
    <?php if ($canUp || !empty($c['upload'])): ?><div class="group"><h3>Share with us</h3><a href="<?= $canUp ? '#send' : './#send' ?>"><svg viewBox="0 0 24 24"><path d="M12 16V4m0 0-4 4m4-4 4 4M5 15v4h14v-4"/></svg>Send files</a></div><?php endif; ?>
  </nav></aside>

  <main>
  <?php if ($found !== null): ?>
    <section>
      <div class="sh"><h2><?= count($found) ?> <?= count($found) === 1 ? 'result' : 'results' ?></h2><a class="b-open" href="./">Back to all files</a></div>
      <div class="panel"><?php $rows = ''; foreach ($found as $f) $rows .= $row($f['name'], $f['href'], $f['kind'], $f['dir'], $f['size'], $f['mtime'], $f['where']);
        echo $table($rows, 'Nothing matches “' . $h($s) . '”. Try a shorter word or part of the name.'); ?></div>
    </section>
  <?php else: ?>

    <?php if ($home && $apps): ?>
    <section id="apps">
      <div class="sh"><h2>Apps and downloads</h2><p>Android: allow installs from your browser if it asks. Windows: open the downloaded file to install.</p></div>
      <div class="apps">
      <?php foreach ($apps as $a): $file = !empty($a['dl']); $dl = !empty($a['app']) || $file || $a['ext'] !== ''; ?>
        <div class="app">
          <div class="hd"><span class="ai"><?= !empty($a['app']) ? '<img src="logo.png" alt="">' : $h($a['ext'] !== '' ? $a['ext'] : 'WEB') ?></span>
            <div><b><?= $h($a['title']) ?></b><div class="note"><?= $h($a['note'] ?? '') ?></div></div></div>
          <div class="ft"><span class="pill"><?= $h($platform($a['ext'])) ?></span>
            <?php if (!empty($a['ver'])): ?><span class="pill">v<?= $h($a['ver']) ?></span><?php endif; ?>
            <?php if (!empty($a['bytes'])): ?><span class="pill"><?= $h($size($a['bytes'])) ?></span><?php endif; ?>
            <a class="go" href="<?= $h($a['url']) ?>"<?= $file ? ' download' : ' target="_blank" rel="noopener noreferrer"' ?>><?= $dl ? 'Download' : 'Open' ?></a></div>
        </div>
      <?php endforeach; ?></div>
    </section>
    <?php endif; ?>

    <?php if ($home && $recent): ?>
    <section id="recent">
      <div class="sh"><h2>Recently added</h2></div>
      <div class="recent"><?php foreach ($recent as $r): $media = $r['kind'] === 'image' || $r['kind'] === 'video'; ?>
        <a class="rc" href="<?= $h($r['href'] . ($media ? '&view=1' : '&dl=1')) ?>"<?= $media ? ' data-lb="' . $h($r['href'] . '&view=1') . '" data-kind="' . $r['kind'] . '" data-dl="' . $h($r['href'] . '&dl=1') . '" data-n="' . $h($r['name']) . '"' : '' ?>>
          <?= $icon($r['kind'], $r['name']) ?><b><?= $h($r['name']) ?></b><span><?= $h($size($r['size'])) ?>, <?= $h($when($r['mtime'])) ?></span></a>
      <?php endforeach; ?></div>
    </section>
    <?php endif; ?>

    <?php if ($home && $shared): ?>
    <section id="shared">
      <div class="sh"><h2>Shared with you</h2><p>Picked by the team for you.</p></div>
      <div class="panel"><?php $rows = ''; foreach ($shared as $x) $rows .= $row($x['name'], '?i=' . urlencode($x['id']) . '&f=', $x['kind'], $x['dir'], $x['size'], $x['mtime']); echo $table($rows, ''); ?></div>
    </section>
    <?php endif; ?>

    <section id="files">
      <?php if ($home): ?><div class="sh"><h2><?= $h($here) ?></h2></div><?php endif; ?>
      <div class="panel" id="view">
        <div class="ph">
          <div class="crumbs"><a href="./">Home</a><?php if ($inItem): ?><i>/</i><a href="?<?= $h($q('')) ?>"><?= $h($rootName) ?></a><?php elseif ($crumbs): ?><i>/</i><a href="?p=">Public folder</a><?php endif; ?><?php foreach ($crumbs as $i => $cb): ?><i>/</i><?php if ($i === count($crumbs) - 1): ?><strong><?= $h($cb[0]) ?></strong><?php else: ?><a href="?<?= $h($q($cb[1])) ?>"><?= $h($cb[0]) ?></a><?php endif; ?><?php endforeach; ?>
            <?php if (!$crumbs && !$inItem): ?><i>/</i><strong>Public folder</strong><?php endif; ?>
            <span style="margin-left:8px">(<?= count($items) ?> <?= count($items) === 1 ? 'item' : 'items' ?>)</span></div>
          <?php if (count($items) > 8): ?><input class="filter" id="filter" placeholder="Filter this folder" aria-label="Filter this folder"><?php endif; ?>
          <?php if ($items): ?><div class="seg" role="group" aria-label="View"><button type="button" id="vl" aria-pressed="true">List</button><button type="button" id="vt" aria-pressed="false">Tiles</button></div><?php endif; ?>
        </div>
        <?php if ($target === null): ?><div class="empty">This folder is not available right now. <a href="./">Go back to the start</a>.</div>
        <?php else: $rows = ''; foreach ($items as $it) $rows .= $row($it['name'], '?' . $q($it['path']), $it['kind'], $it['type'] === 'dir', $it['size'] ?? 0, $it['mtime'] ?? 0);
          echo $table($rows, $canUp ? 'This folder is empty. Send the first file below.' : 'This folder is empty.'); endif; ?>
      </div>
    </section>

    <?php if ($canUp): ?>
    <section id="send">
      <div class="drop" id="drop">
        <h2>Send files to <?= $h($here) ?></h2>
        <p style="margin:6px 0 0;color:var(--soft)">Choose files or drag them onto this box. Up to 80 MB per file.</p>
        <div class="row"><button class="btn" id="pick" type="button">Choose files</button><button class="btn alt" id="mk" type="button">New folder</button></div>
        <input type="file" id="files-in" multiple hidden>
        <div id="msg" role="status"></div><ul class="prog" id="prog"></ul>
      </div>
    </section>
    <?php endif; ?>
  <?php endif; ?>
  </main>
</div>

<footer><div class="wrap"><span><b><?= $h($title) ?></b>, a product of Oxygen IoT · signed in as <?= $h($who) ?> (<a href="?logout=1">sign out</a>)</span><span><?= $h(APP_NAME) ?> v<?= $h(APP_VERSION) ?></span></div></footer>

<div class="lb" id="lb" role="dialog" aria-modal="true" aria-label="Preview">
  <div class="tb"><b id="lbn"></b><a id="lbd" href="#" download>Download</a><button type="button" id="lbx">Close</button></div>
  <div class="stage" id="lbc"></div>
  <button class="nav prev" id="lbp" type="button" aria-label="Previous">‹</button><button class="nav next" id="lbr" type="button" aria-label="Next">›</button>
</div>

<script>
(() => {   // own scope: names like top / close must not clash with the browser's window.top / window.close
const $ = s => document.querySelector(s);
// the small search appears in the top bar once the big one scrolls away
const top = $('#top'), hero = document.querySelector('form.find');
if (hero && 'IntersectionObserver' in window) new IntersectionObserver(([e]) => top.classList.toggle('scrolled', !e.isIntersecting)).observe(hero);
// list / tiles (remembered; photo folders start as tiles)
const view = $('#view');
function setView(v) { if (!$('#vl')) return; view.classList.toggle('tiles', v === 't'); $('#vl').setAttribute('aria-pressed', v !== 't'); $('#vt').setAttribute('aria-pressed', v === 't'); try { localStorage.setItem('pubview', v); } catch (e) {} }
if ($('#vl')) { $('#vl').onclick = () => setView('l'); $('#vt').onclick = () => setView('t');
  const rows = document.querySelectorAll('#view tbody tr').length, pics = document.querySelectorAll('#view img.th').length;
  let v = null; try { v = localStorage.getItem('pubview'); } catch (e) {}
  setView(pics > rows / 2 ? 't' : (v || 'l')); }
// filter this folder
if ($('#filter')) $('#filter').oninput = e => { const v = e.target.value.trim().toLowerCase(); document.querySelectorAll('#view tbody tr').forEach(r => r.hidden = !!v && !(r.dataset.name || '').includes(v)); };
// photo / video viewer
const media = [...document.querySelectorAll('[data-lb]')]; let cur = -1, opener = null;
function show(i) {
  if (i < 0 || i >= media.length) return; cur = i; const a = media[i];
  $('#lbn').textContent = a.dataset.n || a.closest('tr')?.querySelector('.t')?.textContent || ''; $('#lbd').href = a.dataset.dl;
  $('#lbc').innerHTML = a.dataset.kind === 'video' ? `<video controls autoplay playsinline src="${a.dataset.lb}"></video>` : `<img src="${a.dataset.lb}" alt="">`;
  $('#lb').classList.add('on'); $('#lbp').hidden = i === 0; $('#lbr').hidden = i === media.length - 1; $('#lbx').focus();
}
function close() { $('#lb').classList.remove('on'); $('#lbc').innerHTML = ''; cur = -1; if (opener) opener.focus(); }
media.forEach((a, i) => a.onclick = e => { e.preventDefault(); opener = a; show(i); });
$('#lbx').onclick = close; $('#lbp').onclick = () => show(cur - 1); $('#lbr').onclick = () => show(cur + 1);
$('#lb').onclick = e => { if (e.target.id === 'lb' || e.target.id === 'lbc') close(); };
document.addEventListener('keydown', e => { if (cur < 0) return; if (e.key === 'Escape') close(); if (e.key === 'ArrowLeft') show(cur - 1); if (e.key === 'ArrowRight') show(cur + 1); });
let tx = 0; $('#lb').addEventListener('touchstart', e => tx = e.touches[0].clientX, { passive: true });
$('#lb').addEventListener('touchend', e => { const d = e.changedTouches[0].clientX - tx; if (Math.abs(d) > 60) show(cur + (d < 0 ? 1 : -1)); });
<?php if ($canUp): ?>
const upUrl = '?<?= $h($q($sub)) ?>&up=1', msg = $('#msg');
function say(t, k) { msg.textContent = t; msg.className = k || ''; }
async function send(list) {
  if (!list.length) return; let ok = 0, bad = 0;
  for (const file of list) {
    const li = document.createElement('li'); li.innerHTML = '<i></i><span></span>'; $('#prog').appendChild(li);
    const lab = li.querySelector('span'), fill = li.querySelector('i'); lab.textContent = file.name;
    await new Promise(res => {
      const f = new FormData(); f.append('file', file);
      const x = new XMLHttpRequest(); x.open('POST', upUrl);
      x.upload.onprogress = ev => { const p = Math.round(ev.loaded / ev.total * 100); fill.style.width = p + '%'; lab.textContent = `${file.name}: ${p}%`; };
      x.onload = () => { if (x.status === 401) { setTimeout(() => location.reload(), 1500); } if (x.status === 200) { ok++; li.className = 'ok'; lab.textContent = `Sent: ${file.name}`; } else { bad++; let m = 'not sent'; try { m = JSON.parse(x.responseText).error; } catch (e) {} li.className = 'bad'; lab.textContent = `Not sent: ${file.name} (${m})`; } res(); };
      x.onerror = () => { bad++; li.className = 'bad'; lab.textContent = `Not sent: ${file.name} (connection lost)`; res(); };
      x.send(f);
    });
  }
  say(bad ? `${ok} sent, ${bad} not sent.` : `${ok} ${ok === 1 ? 'file' : 'files'} sent. Updating the list…`, bad ? 'bad' : 'ok');
  if (ok && !bad) setTimeout(() => location.reload(), 1200);
}
$('#pick').onclick = () => { say(''); $('#files-in').click(); };
$('#files-in').onchange = e => { const l = [...e.target.files]; e.target.value = ''; send(l); };
$('#mk').onclick = async () => {
  const n = prompt('Name for the new folder'); if (!n) return;
  const f = new FormData(); f.append('mkdir', n);
  const r = await fetch(upUrl, { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (r.ok) location.href = '?<?= $h($q($sub === '' ? '' : $sub . '/')) ?>' + encodeURIComponent(j.name) + '#files'; else say(j.error || 'Could not create the folder.', 'bad');
};
const drop = $('#drop');
['dragenter', 'dragover'].forEach(t => document.addEventListener(t, e => { e.preventDefault(); drop.classList.add('over'); }));
['dragleave', 'drop'].forEach(t => document.addEventListener(t, e => { e.preventDefault(); if (t === 'drop' || e.target === document.documentElement) drop.classList.remove('over'); }));
document.addEventListener('drop', e => send([...e.dataTransfer.files]));
<?php endif; ?>
})();
</script>
</body></html>
