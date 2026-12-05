<?php
// PUBLIC PAGE — served on its own port 8088 (no sign-in there, the login site and API are not reachable on that port).
//   /?p=SUB               browse the open folder          /?i=ID&f=SUB   browse something staff shared
//   &dl=1 download · &view=1 open in browser · &th=1 small preview
//   POST ?p=SUB&up=1  (pass, file | mkdir) → JSON, one file per request; passcode set in Settings → Public page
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

// ----- upload (open folder only, passcode) -----
if (isset($_GET['up'])) {
    if ($inItem || $target === null || !is_dir($target)) fail('This folder is not available', 404);
    if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('Use POST', 405);
    if (($e = pub_check_pass($c, param('pass'))) !== '') fail($e, 403);
    if (isset($_GET['check'])) json_out(['ok' => true]);
    $mk = trim(param('mkdir'));
    if ($mk !== '') { $n = pub_free_name($target, $mk); if (!@mkdir("$target/$n", 0775)) fail('Could not create the folder', 500); json_out(['ok' => true, 'name' => $n]); }
    if (empty($_FILES['file']) || $_FILES['file']['error'] !== UPLOAD_ERR_OK) fail('Upload failed (max 80 MB per file)', 400);
    $n = pub_free_name($target, $_FILES['file']['name']);
    if (!move_uploaded_file($_FILES['file']['tmp_name'], "$target/$n")) fail('Could not save the file', 500);
    @chmod("$target/$n", 0664);
    hist_add(['user' => 'public', 'kind' => 'upload', 'label' => 'Public upload: ' . ($sub === '' ? '' : "$sub/") . $n . ' · ' . client_ip(), 'ok' => 1]);
    json_out(['ok' => true, 'name' => $n]);
}

if ($target !== null && !file_exists($target)) $target = null;
if ($target !== null && is_file($target)) {
    if (isset($_GET['th'])) send_thumb($target, 320);
    if (isset($_GET['dl'])) send_file($target, false);
    send_file($target, true);   // view
}
if ($target === null) http_response_code(404);

// ----- data for the page -----

// ----- data for the page -----
$size = function ($b) { return $b >= 1073741824 ? round($b / 1073741824, 2) . ' GB' : ($b >= 1048576 ? round($b / 1048576, 1) . ' MB' : max(1, round($b / 1024)) . ' KB'); };
$when = function ($t) { return date(date('Y', $t) === date('Y') ? 'j M' : 'j M Y', $t); };
$items = [];
if ($target !== null) {
    foreach (scandir($target) as $n) {
        if ($n === '.' || $n === '..' || $n[0] === '.' || substr($n, -13) === '.picloud-part') continue;
        $it = item_info("$target/$n", $n, $sub);
        $it['kind'] = $it['type'] === 'dir' ? 'dir' : media_kind($n);
        $items[] = $it;
    }
    usort($items, 'sort_items');
}
$home = !$inItem && $sub === '';
// search everything public (the open folder + what staff shared), names only
$s = trim((string)($_GET['s'] ?? ''));
$found = null;
if ($s !== '') {
    $found = []; $needle = mb_strtolower($s); $seen = 0;
    $roots = [];
    if (($r = pub_root($c)) !== null) $roots[] = [$r, null, 'Public folder'];
    foreach ($c['items'] as $k => $it) if (($p = pub_item_path($c, $k)) !== null) $roots[] = [$p, $k, $it['name']];
    foreach ($roots as [$root, $key, $label]) {
        if (is_file($root)) { if (strpos(mb_strtolower(basename($root)), $needle) !== false) $found[] = ['name' => basename($root), 'href' => '?i=' . urlencode($key) . '&f=', 'dir' => false, 'where' => $label, 'size' => fsize($root), 'kind' => media_kind($root)]; continue; }
        $stack = [['', 0]];
        while ($stack && count($found) < 200 && $seen < 20000) {
            [$rel, $depth] = array_pop($stack);
            foreach (@scandir($root . ($rel === '' ? '' : "/$rel")) ?: [] as $n) {
                if ($n === '.' || $n === '..' || $n[0] === '.' || substr($n, -13) === '.picloud-part') continue;
                $seen++;
                $r2 = $rel === '' ? $n : "$rel/$n"; $abs = "$root/$r2"; $dir = is_dir($abs);
                if (strpos(mb_strtolower($n), $needle) !== false) {
                    $found[] = ['name' => $n, 'href' => $key === null ? '?p=' . urlencode($r2) : '?i=' . urlencode($key) . '&f=' . urlencode($r2), 'dir' => $dir,
                                'where' => $label . ($rel === '' ? '' : " / $rel"), 'size' => $dir ? 0 : fsize($abs), 'kind' => $dir ? 'dir' : media_kind($n)];
                }
                if ($dir && $depth < 8) $stack[] = [$r2, $depth + 1];
            }
        }
    }
}
$shared = [];
if ($home && $found === null) foreach ($c['items'] as $k => $it) if (($p = pub_item_path($c, $k)) !== null) $shared[] = $it + ['id' => $k, 'dir' => is_dir($p), 'size' => is_dir($p) ? 0 : fsize($p), 'kind' => is_dir($p) ? 'dir' : media_kind($it['name'])];
$apps = [];
if ($home && $found === null && !empty($c['showApp'])) $apps[] = ['title' => APP_NAME . ' for Android', 'note' => 'Version ' . APP_VERSION, 'url' => 'https://github.com/anwar3000/file/releases/latest/download/PiCloud.apk', 'app' => 1];
if ($home && $found === null) foreach ($c['links'] as $k => $l) {
    if (!empty($l['file'])) {
        $o = user_record($l['owner'] ?? ''); $f = $o ? abs_path($o, clean_rel($l['file'])) : null;
        if (!$f || !is_file($f)) continue;
        $e = strtoupper(pathinfo($f, PATHINFO_EXTENSION));
        $l['url'] = '?app=' . $k; $l['dl'] = 1; $l['ext'] = $e;
        $n0 = trim((string)($l['note'] ?? ''));
        $l['note'] = ($n0 !== '' ? "$n0, " : '') . "$e file, " . $size(fsize($f));
    }
    $apps[] = $l;
}
$canUp = !$inItem && $found === null && $target !== null && !empty($c['upload']) && $c['hash'] !== '';
$crumbs = []; $acc = '';
foreach ($sub === '' ? [] : explode('/', $sub) as $part) { $acc = $acc === '' ? $part : "$acc/$part"; $crumbs[] = [$part, $acc]; }
$rootName = $inItem ? ($c['items'][$id]['name'] ?? 'Shared') : 'Public folder';
$here = $crumbs ? end($crumbs)[0] : $rootName;
$ext = function ($n) { return strtolower(pathinfo($n, PATHINFO_EXTENSION)); };
// a small coloured file badge (type at a glance)
$badge = function ($kind, $name) use ($ext, $h) {
    $e = $ext($name);
    $map = ['pdf' => ['PDF', '#C2410C'], 'doc' => ['DOC', '#1D4ED8'], 'docx' => ['DOC', '#1D4ED8'], 'xls' => ['XLS', '#15803D'], 'xlsx' => ['XLS', '#15803D'], 'csv' => ['CSV', '#15803D'],
            'ppt' => ['PPT', '#B45309'], 'pptx' => ['PPT', '#B45309'], 'zip' => ['ZIP', '#6B7280'], 'rar' => ['RAR', '#6B7280'], '7z' => ['7Z', '#6B7280'], 'apk' => ['APK', '#0E7490'],
            'exe' => ['EXE', '#475569'], 'msi' => ['MSI', '#475569'], 'txt' => ['TXT', '#64748B'], 'dwg' => ['DWG', '#9333EA']];
    if ($kind === 'dir') return '<span class="ic dir" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M3 6.5A1.5 1.5 0 0 1 4.5 5h4.6l2 2.2h8.4A1.5 1.5 0 0 1 21 8.7v9.8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5z"/></svg></span>';
    if ($kind === 'image') [$t, $col] = ['IMG', '#0E7490'];
    elseif ($kind === 'video') [$t, $col] = ['VID', '#BE185D'];
    elseif ($kind === 'audio') [$t, $col] = ['AUD', '#7C3AED'];
    else [$t, $col] = $map[$e] ?? [strtoupper(mb_substr($e ?: 'FILE', 0, 4)), '#64748B'];
    return '<span class="ic" style="--c:' . $col . '" aria-hidden="true">' . $h($t) . '</span>';
};
$row = function ($name, $href, $kind, $isDir, $bytes, $mtime, $where = '') use ($h, $badge, $size, $when) {
    $media = $kind === 'image' || $kind === 'video';
    $thumb = $media ? '<img class="th" loading="lazy" src="' . $h($href . '&th=1') . '" alt="" onerror="this.remove()">' : '';
    $open = $isDir ? $href : ($media ? $href . '&view=1' : $href . '&dl=1');
    $lb = $media ? ' data-lb="' . $h($href . '&view=1') . '" data-kind="' . $kind . '" data-dl="' . $h($href . '&dl=1') . '"' : '';
    $o = '<li class="row" data-name="' . $h(mb_strtolower($name)) . '"><a class="main" href="' . $h($open) . '"' . $lb . '><span class="lead">' . $badge($kind, $name) . $thumb . '</span>';
    $o .= '<span class="nm"><span class="t">' . $h($name) . '</span>' . ($where !== '' ? '<span class="w">in ' . $h($where) . '</span>' : '') . '</span>';
    $o .= '<span class="sz">' . ($isDir ? 'Folder' : $h($size($bytes))) . '</span><span class="dt">' . ($mtime ? $h($when($mtime)) : '') . '</span></a>';
    $o .= $isDir ? '<a class="go" href="' . $h($href) . '">Open</a>' : '<a class="dlb" href="' . $h($href . '&dl=1') . '" download>Download</a>';
    return $o . '</li>';
};
$title = $c['title'] ?: 'Pi Cloud';
?><!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title><?= $h($title) ?></title><link rel="icon" href="logo.png">
<meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)"><meta name="theme-color" content="#101722" media="(prefers-color-scheme: dark)">
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Public+Sans:wght@400;500;600&family=Sora:wght@600;700&display=swap" rel="stylesheet">
<style>
:root{--paper:#fff;--wash:#F3F5F8;--ink:#1B2230;--soft:#5B6576;--line:#E3E7EE;--teal:#0E5E6F;--teal2:#0B4A58;--gold:#C9A227;--ok:#15803D;--bad:#B42318;
 --r:10px;--sans:"Public Sans",system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;--head:"Sora",var(--sans)}
@media (prefers-color-scheme:dark){:root{--paper:#101722;--wash:#172131;--ink:#E8EDF4;--soft:#9AA6B8;--line:#253246;--teal:#5FC3D3;--teal2:#86D6E2;--gold:#D9B648}}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.55 var(--sans)}
a{color:inherit}:focus-visible{outline:3px solid var(--gold);outline-offset:2px;border-radius:6px}
.wrap{max-width:1040px;margin:0 auto;padding:0 20px}
/* header */
header.top{border-bottom:1px solid var(--line)}
header.top .wrap{display:flex;align-items:center;gap:12px;height:64px}
header.top img{width:34px;height:34px;border-radius:9px}
header.top .brand{font:700 17px/1.2 var(--head);text-decoration:none}
header.top .brand small{display:block;font:500 12px var(--sans);color:var(--soft)}
/* hero: the search */
.hero{background:var(--wash);border-bottom:1px solid var(--line)}
.hero .wrap{padding-top:44px;padding-bottom:40px}
.hero h1{font:700 clamp(28px,4.4vw,42px)/1.15 var(--head);letter-spacing:-.02em;margin:0 0 6px;max-width:22ch}
.hero p{margin:0 0 22px;color:var(--soft);max-width:60ch}
form.find{display:flex;max-width:680px;background:var(--paper);border:1.5px solid var(--line);border-radius:14px;overflow:hidden;box-shadow:0 1px 0 var(--line)}
form.find:focus-within{border-color:var(--gold)}
form.find svg{width:22px;margin:0 4px 0 16px;fill:none;stroke:var(--soft);stroke-width:2}
form.find input{flex:1;min-width:0;border:0;outline:0;background:transparent;color:var(--ink);font:inherit;font-size:17px;padding:15px 10px}
form.find button{border:0;background:var(--teal);color:var(--paper);font:600 15px var(--sans);padding:0 22px;cursor:pointer}
form.find button:hover{background:var(--teal2)}
/* sections */
main.wrap{padding-top:36px;padding-bottom:10px}
section{margin-bottom:38px}
h2{font:600 20px/1.3 var(--head);margin:0 0 4px}
.sub{color:var(--soft);font-size:14.5px;margin:0 0 14px}
.bar{display:flex;align-items:flex-end;gap:12px;flex-wrap:wrap;margin-bottom:12px}
.bar .grow{flex:1;min-width:220px}
/* apps */
.apps{display:grid;grid-template-columns:repeat(auto-fill,minmax(270px,1fr));gap:12px}
.app{display:flex;align-items:center;gap:14px;padding:14px 16px;border:1px solid var(--line);border-radius:var(--r);text-decoration:none;background:var(--paper)}
.app:hover{border-color:var(--teal)}
.app .ai{width:44px;height:44px;border-radius:11px;flex:none;display:grid;place-items:center;background:var(--wash);overflow:hidden;font:700 12px var(--head);color:var(--teal)}
.app .ai img{width:100%;height:100%}
.app .tx{flex:1;min-width:0}.app b{display:block;font-weight:600}.app small{color:var(--soft)}
.app .act{font:600 14px var(--sans);color:var(--teal);white-space:nowrap}
/* breadcrumbs */
nav.crumbs{font-size:14.5px;color:var(--soft);margin-bottom:8px}
nav.crumbs a{color:var(--teal);text-decoration:none}nav.crumbs a:hover{text-decoration:underline}
nav.crumbs .sep{margin:0 6px;color:var(--line)}
/* file rows */
ul.files{list-style:none;margin:0;padding:0;border-top:1px solid var(--line)}
.row{display:flex;align-items:center;border-bottom:1px solid var(--line)}
.row .main{flex:1;min-width:0;display:flex;align-items:center;gap:14px;padding:11px 6px;text-decoration:none}
.row:hover{background:var(--wash)}
.lead{position:relative;width:42px;height:42px;flex:none}
.ic{position:absolute;inset:0;border-radius:8px;display:grid;place-items:center;font:700 10.5px var(--head);letter-spacing:.02em;color:#fff;background:var(--c,#64748B)}
.ic.dir{background:transparent}.ic.dir svg{width:36px;fill:var(--gold)}
.th{position:absolute;inset:0;width:42px;height:42px;object-fit:cover;border-radius:8px;background:var(--wash)}
.nm{flex:1;min-width:0}.nm .t{display:block;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.nm .w{display:block;font-size:13px;color:var(--soft);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.sz,.dt{font-size:14px;color:var(--soft);white-space:nowrap;text-align:right}.sz{width:84px}.dt{width:96px}
.dlb,.go{flex:none;margin:0 6px 0 10px;font:600 14px var(--sans);text-decoration:none;padding:8px 14px;border-radius:9px}
.dlb{color:var(--paper);background:var(--teal)}.dlb:hover{background:var(--teal2)}
.go{color:var(--teal);border:1px solid var(--line)}.go:hover{border-color:var(--teal)}
.empty{padding:28px 6px;color:var(--soft);border-bottom:1px solid var(--line)}
/* tiles view (photos) */
.seg{display:inline-flex;border:1px solid var(--line);border-radius:9px;overflow:hidden}
.seg button{border:0;background:transparent;color:var(--soft);font:500 14px var(--sans);padding:7px 12px;cursor:pointer}
.seg button[aria-pressed=true]{background:var(--wash);color:var(--ink)}
.tiles ul.files{display:grid;grid-template-columns:repeat(auto-fill,minmax(160px,1fr));gap:14px;border:0}
.tiles .row{flex-direction:column;align-items:stretch;border:1px solid var(--line);border-radius:var(--r);overflow:hidden}
.tiles .row .main{flex-direction:column;align-items:stretch;gap:0;padding:0}
.tiles .lead{width:100%;height:auto;aspect-ratio:4/3;background:var(--wash)}
.tiles .lead .th{width:100%;height:100%;border-radius:0}.tiles .ic{inset:auto;left:10px;top:10px;width:40px;height:40px}
.tiles .nm{padding:9px 11px 0}.tiles .sz{width:auto;text-align:left;padding:0 11px 10px;font-size:13px}.tiles .dt{display:none}
.tiles .dlb,.tiles .go{margin:0 11px 11px;text-align:center}
/* send files */
.send{border:1.5px dashed var(--line);border-radius:14px;padding:24px;background:var(--wash)}
.send.over{border-color:var(--gold)}
.send .rowf{display:flex;gap:10px;flex-wrap:wrap;margin-top:12px}
.send input[type=password]{flex:1 1 220px;min-width:0;padding:12px 14px;border-radius:10px;border:1px solid var(--line);background:var(--paper);color:var(--ink);font:inherit}
.btn{border:0;border-radius:10px;padding:12px 18px;font:600 15px var(--sans);cursor:pointer;background:var(--teal);color:var(--paper)}
.btn:hover{background:var(--teal2)}.btn.alt{background:transparent;color:var(--teal);border:1px solid var(--line)}
#msg{margin-top:10px;font-size:14.5px}#msg:empty{display:none}#msg.bad{color:var(--bad)}#msg.ok{color:var(--ok)}
.prog:empty{display:none}.prog{list-style:none;margin:12px 0 0;padding:0;display:grid;gap:6px}
.prog li{position:relative;overflow:hidden;border-radius:8px;background:var(--paper);border:1px solid var(--line);padding:8px 12px;font-size:14px}
.prog li i{position:absolute;inset:0 auto 0 0;width:0;background:color-mix(in srgb,var(--teal) 14%,transparent);transition:width .2s}
.prog li span{position:relative}.prog li.ok i{width:100%;background:color-mix(in srgb,var(--ok) 14%,transparent)}.prog li.bad i{width:100%;background:color-mix(in srgb,var(--bad) 14%,transparent)}
/* viewer */
.lb{position:fixed;inset:0;z-index:9;background:rgba(8,12,20,.94);display:none;flex-direction:column}
.lb.on{display:flex}
.lb .tb{display:flex;align-items:center;gap:10px;padding:12px 16px;color:#fff}
.lb .tb b{flex:1;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.lb .tb a,.lb .tb button{color:#fff;background:rgba(255,255,255,.12);border:0;border-radius:9px;padding:8px 14px;font:600 14px var(--sans);cursor:pointer;text-decoration:none}
.lb .stage{flex:1;display:grid;place-items:center;padding:0 56px 20px;min-height:0}
.lb img,.lb video{max-width:100%;max-height:100%;border-radius:6px}
.lb .nav{position:absolute;top:50%;transform:translateY(-50%);width:44px;height:64px;border:0;border-radius:10px;background:rgba(255,255,255,.12);color:#fff;font-size:26px;cursor:pointer}
.lb .prev{left:8px}.lb .next{right:8px}
footer{border-top:1px solid var(--line);color:var(--soft);font-size:13.5px}
footer .wrap{display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap;padding-top:18px;padding-bottom:26px}
@media (max-width:640px){.dt{display:none}.sz{width:auto}.hero .wrap{padding-top:30px;padding-bottom:28px}.dlb{padding:8px 11px}.lb .stage{padding:0 8px 12px}}
@media (prefers-reduced-motion:reduce){*{transition:none!important}}
</style></head><body>
<header class="top"><div class="wrap">
  <img src="logo.png" alt="">
  <a class="brand" href="./"><?= $h($title) ?><small>Shared files and apps</small></a>
</div></header>

<div class="hero"><div class="wrap">
  <h1><?= $found !== null ? 'Search results' : 'Find and download files' ?></h1>
  <p><?= $found !== null ? 'Showing files and folders whose name contains “' . $h($s) . '”.' : 'Everything here is shared with you. Search by name, open a folder, or download a file.' ?></p>
  <form class="find" action="./" method="get" role="search">
    <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
    <input name="s" value="<?= $h($s) ?>" placeholder="Search by file name, e.g. invoice, manual, 2025" aria-label="Search files" autocomplete="off">
    <button type="submit">Search</button>
  </form>
</div></div>

<main class="wrap">
<?php if ($found !== null): ?>
  <section>
    <div class="bar"><div class="grow"><h2><?= count($found) ?> <?= count($found) === 1 ? 'match' : 'matches' ?></h2></div><a class="go" href="./">Back to all files</a></div>
    <?php if (!$found): ?><p class="empty">Nothing matches “<?= $h($s) ?>”. Try a shorter word or part of the name.</p>
    <?php else: ?><ul class="files"><?php foreach ($found as $f) echo $row($f['name'], $f['href'], $f['kind'], $f['dir'], $f['size'], 0, $f['where']); ?></ul><?php endif; ?>
  </section>
<?php else: ?>

<?php if ($apps): ?>
  <section aria-labelledby="h-apps">
    <h2 id="h-apps">Apps and downloads</h2><p class="sub">Tap to download. On Android, allow installs from your browser if it asks; on Windows, run the downloaded file.</p>
    <div class="apps">
    <?php foreach ($apps as $a): $apk = !empty($a['app']) || !empty($a['dl']) || preg_match('/\.(apk|exe|msi|zip)(\?|$)/i', $a['url']); ?>
      <a class="app" href="<?= $h($a['url']) ?>"<?= !empty($a['dl']) ? ' download' : ' target="_blank" rel="noopener noreferrer"' ?>>
        <span class="ai"><?= !empty($a['app']) ? '<img src="logo.png" alt="">' : $h(!empty($a['ext']) ? mb_substr($a['ext'], 0, 4) : ($apk ? 'APK' : 'LINK')) ?></span>
        <span class="tx"><b><?= $h($a['title']) ?></b><small><?= $h($a['note'] ?? '') ?></small></span>
        <span class="act"><?= $apk ? 'Download' : 'Open' ?></span></a>
    <?php endforeach; ?></div>
  </section>
<?php endif; ?>

<?php if ($shared): ?>
  <section aria-labelledby="h-shared">
    <h2 id="h-shared">Shared with you</h2><p class="sub">Files and folders the team picked for you.</p>
    <ul class="files">
    <?php foreach ($shared as $x) echo $row($x['name'], '?i=' . urlencode($x['id']) . '&f=', $x['kind'], $x['dir'], $x['size'], $x['added'] ?? 0); ?>
    </ul>
  </section>
<?php endif; ?>

  <section aria-labelledby="h-files" id="files">
    <div class="bar">
      <div class="grow">
        <?php if ($crumbs || $inItem): ?><nav class="crumbs" aria-label="Folder path"><a href="./">Home</a><?php if ($inItem): ?><span class="sep">/</span><a href="?<?= $h($q('')) ?>"><?= $h($rootName) ?></a><?php endif; ?><?php foreach ($crumbs as $i => $cb): ?><span class="sep">/</span><?php if ($i === count($crumbs) - 1): ?><span><?= $h($cb[0]) ?></span><?php else: ?><a href="?<?= $h($q($cb[1])) ?>"><?= $h($cb[0]) ?></a><?php endif; ?><?php endforeach; ?></nav><?php endif; ?>
        <h2 id="h-files"><?= $h($here) ?></h2>
        <p class="sub" style="margin:0"><?= count($items) === 0 ? 'Empty folder' : count($items) . (count($items) === 1 ? ' item' : ' items') ?></p>
      </div>
      <?php if ($items): ?><div class="seg" role="group" aria-label="View"><button type="button" id="vl" aria-pressed="true">List</button><button type="button" id="vt" aria-pressed="false">Tiles</button></div><?php endif; ?>
    </div>
    <div id="view">
    <?php if ($target === null): ?><p class="empty">This folder is not available right now. <a href="./">Go back to the start</a>.</p>
    <?php elseif (!$items): ?><p class="empty"><?= $canUp ? 'Nothing here yet. Send the first file below.' : 'Nothing here yet.' ?></p>
    <?php else: ?><ul class="files"><?php foreach ($items as $it) echo $row($it['name'], '?' . $q($it['path']), $it['kind'], $it['type'] === 'dir', $it['size'] ?? 0, $it['mtime'] ?? 0); ?></ul><?php endif; ?>
    </div>
  </section>

<?php if ($canUp): ?>
  <section aria-labelledby="h-send">
    <div class="send" id="drop">
      <h2 id="h-send">Send files to <?= $h($here) ?></h2>
      <p class="sub" style="margin:0">Drag files here or choose them. You need the passcode from <?= $h($title) ?>. Up to 80 MB per file.</p>
      <div class="rowf">
        <input type="password" id="pc" placeholder="Passcode" autocomplete="off" aria-label="Passcode">
        <button class="btn" id="pick" type="button">Choose files</button>
        <button class="btn alt" id="mk" type="button">New folder</button>
      </div>
      <input type="file" id="files-in" multiple hidden>
      <div id="msg" role="status"></div><ul class="prog" id="prog"></ul>
    </div>
  </section>
<?php endif; ?>
<?php endif; ?>
</main>

<footer><div class="wrap"><span><?= $h($title) ?> · a product of Oxygen IoT</span><span><?= $h(APP_NAME) ?> v<?= $h(APP_VERSION) ?></span></div></footer>

<div class="lb" id="lb" role="dialog" aria-modal="true" aria-label="Preview">
  <div class="tb"><b id="lbn"></b><a id="lbd" href="#" download>Download</a><button type="button" id="lbx">Close</button></div>
  <div class="stage" id="lbc"></div>
  <button class="nav prev" id="lbp" type="button" aria-label="Previous">‹</button><button class="nav next" id="lbr" type="button" aria-label="Next">›</button>
</div>

<script>
const $ = s => document.querySelector(s);
// list / tiles (remembered)
const view = $('#view');
function setView(v) { if (!view || !$('#vl')) return; view.classList.toggle('tiles', v === 't'); $('#vl').setAttribute('aria-pressed', v !== 't'); $('#vt').setAttribute('aria-pressed', v === 't'); try { localStorage.setItem('pubview', v); } catch (e) {} }
if ($('#vl')) { $('#vl').onclick = () => setView('l'); $('#vt').onclick = () => setView('t');
  let v = null; try { v = localStorage.getItem('pubview'); } catch (e) {}
  if (!v) v = document.querySelectorAll('#view img.th').length > document.querySelectorAll('#view .row').length / 2 ? 't' : 'l';
  setView(v); }
// photo / video viewer
const media = [...document.querySelectorAll('a[data-lb]')]; let cur = -1, opener = null;
function show(i) {
  if (i < 0 || i >= media.length) return; cur = i; const a = media[i];
  $('#lbn').textContent = a.closest('.row').querySelector('.t').textContent; $('#lbd').href = a.dataset.dl;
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
// sending files (passcode)
const upUrl = '?<?= $h($q($sub)) ?>&up=1', pc = $('#pc'), msg = $('#msg');
try { pc.value = sessionStorage.getItem('pc') || ''; } catch (e) {}
function say(t, k) { msg.textContent = t; msg.className = k || ''; }
async function check() {
  if (!pc.value) { say('Enter the passcode first.', 'bad'); pc.focus(); return false; }
  const f = new FormData(); f.append('pass', pc.value);
  const r = await fetch(upUrl + '&check=1', { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (!r.ok) { say(j.error === 'Wrong passcode' ? 'That passcode is not right. Check it and try again.' : (j.error || 'Sending is not allowed right now.'), 'bad'); return false; }
  say(''); try { sessionStorage.setItem('pc', pc.value); } catch (e) {} return true;
}
async function send(list) {
  if (!list.length || !(await check())) return; let ok = 0, bad = 0;
  for (const file of list) {
    const li = document.createElement('li'); li.innerHTML = '<i></i><span></span>'; $('#prog').appendChild(li);
    const lab = li.querySelector('span'), fill = li.querySelector('i'); lab.textContent = file.name;
    await new Promise(res => {
      const f = new FormData(); f.append('pass', pc.value); f.append('file', file);
      const x = new XMLHttpRequest(); x.open('POST', upUrl);
      x.upload.onprogress = ev => { const p = Math.round(ev.loaded / ev.total * 100); fill.style.width = p + '%'; lab.textContent = `${file.name} · ${p}%`; };
      x.onload = () => { if (x.status === 200) { ok++; li.className = 'ok'; lab.textContent = `Sent: ${file.name}`; } else { bad++; let m = 'not sent'; try { m = JSON.parse(x.responseText).error; } catch (e) {} li.className = 'bad'; lab.textContent = `Not sent: ${file.name} (${m})`; } res(); };
      x.onerror = () => { bad++; li.className = 'bad'; lab.textContent = `Not sent: ${file.name} (connection lost)`; res(); };
      x.send(f);
    });
  }
  say(bad ? `${ok} sent, ${bad} not sent.` : `${ok} ${ok === 1 ? 'file' : 'files'} sent. Updating the list…`, bad ? 'bad' : 'ok');
  if (ok && !bad) setTimeout(() => location.reload(), 1200);
}
$('#pick').onclick = async () => { if (await check()) $('#files-in').click(); };
$('#files-in').onchange = e => send([...e.target.files]);
$('#mk').onclick = async () => {
  if (!(await check())) return; const n = prompt('Name for the new folder'); if (!n) return;
  const f = new FormData(); f.append('pass', pc.value); f.append('mkdir', n);
  const r = await fetch(upUrl, { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (r.ok) location.href = '?<?= $h($q($sub === '' ? '' : $sub . '/')) ?>' + encodeURIComponent(j.name); else say(j.error || 'Could not create the folder.', 'bad');
};
const drop = $('#drop');
['dragenter', 'dragover'].forEach(t => document.addEventListener(t, e => { e.preventDefault(); drop.classList.add('over'); }));
['dragleave', 'drop'].forEach(t => document.addEventListener(t, e => { e.preventDefault(); if (t === 'drop' || e.target === document.documentElement) drop.classList.remove('over'); }));
document.addEventListener('drop', e => send([...e.dataTransfer.files]));
<?php endif; ?>
</script>
</body></html>
