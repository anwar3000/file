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
if (empty($c['on'])) { http_response_code(503); ?><!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Closed</title><body style="font:16px system-ui;background:#0b1020;color:#cbd5e1;display:grid;place-items:center;height:100vh;margin:0">
<div style="text-align:center"><img src="logo.png" width="56" style="border-radius:14px"><p>This page is closed right now.</p></div></body><?php exit; }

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
$size = function ($b) { return $b >= 1073741824 ? round($b / 1073741824, 2) . ' GB' : ($b >= 1048576 ? round($b / 1048576, 1) . ' MB' : max(1, round($b / 1024)) . ' KB'); };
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
$shared = [];
if ($home) foreach ($c['items'] as $k => $it) if (($p = pub_item_path($c, $k)) !== null) $shared[] = $it + ['id' => $k, 'dir' => is_dir($p), 'size' => is_dir($p) ? 0 : fsize($p), 'kind' => is_dir($p) ? 'dir' : media_kind($it['name'])];
$apps = [];
if ($home && !empty($c['showApp'])) $apps[] = ['title' => APP_NAME . ' for Android', 'note' => 'Version ' . APP_VERSION . ' · photo backup, files, TV', 'url' => 'https://github.com/anwar3000/file/releases/latest/download/PiCloud.apk', 'app' => 1];
if ($home) foreach ($c['links'] as $l) $apps[] = $l;
$canUp = !$inItem && $target !== null && !empty($c['upload']) && $c['hash'] !== '';
$crumbs = []; $acc = '';
foreach ($sub === '' ? [] : explode('/', $sub) as $part) { $acc = $acc === '' ? $part : "$acc/$part"; $crumbs[] = [$part, $acc]; }
$rootName = $inItem ? ($c['items'][$id]['name'] ?? 'Shared') : 'Public folder';
$icons = ['dir' => '📁', 'image' => '🖼️', 'video' => '🎬', 'audio' => '🎵', 'pdf' => '📕'];
$ico = function ($kind, $name = '') use ($icons) {
    if (isset($icons[$kind])) return $icons[$kind];
    $e = strtolower(pathinfo($name, PATHINFO_EXTENSION));
    if ($e === 'pdf') return '📕'; if ($e === 'apk') return '🤖'; if (in_array($e, ['zip', 'rar', '7z', 'gz'], true)) return '🗜️';
    if (in_array($e, ['xls', 'xlsx', 'csv'], true)) return '📊'; if (in_array($e, ['doc', 'docx', 'txt'], true)) return '📝'; if (in_array($e, ['ppt', 'pptx'], true)) return '📽️';
    return '📄';
};
$card = function ($name, $href, $kind, $meta, $dl, $thumb) use ($h, $ico) {
    $media = $kind === 'image' || $kind === 'video';
    $open = $media ? ' data-lb="' . $h($href . '&view=1') . '" data-kind="' . $kind . '" data-dl="' . $h($dl) . '"' : '';
    $o = '<div class="it" data-name="' . $h(mb_strtolower($name)) . '"><a class="tile" href="' . $h($kind === 'dir' ? $href : ($media ? $href . '&view=1' : $dl)) . '"' . $open . '>';
    $o .= $thumb ? '<img loading="lazy" src="' . $h($thumb) . '" alt="" onerror="this.replaceWith(Object.assign(document.createElement(\'span\'),{className:\'ic\',textContent:\'' . $ico($kind, $name) . '\'}))">' : '<span class="ic">' . $ico($kind, $name) . '</span>';
    if ($kind === 'video') $o .= '<span class="play">▶</span>';
    $o .= '</a><div class="cap"><div class="nm" title="' . $h($name) . '">' . $h($name) . '</div><div class="mt">' . $h($meta) . '</div></div>';
    if ($kind !== 'dir') $o .= '<a class="dlb" href="' . $h($dl) . '" title="Download">⬇</a>';
    return $o . '</div>';
};
?><!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title><?= $h($c['title']) ?></title><link rel="icon" href="logo.png"><meta name="theme-color" content="#0b1020">
<style>
:root{--bg:#0b1020;--bg2:#111833;--card:rgba(255,255,255,.055);--card2:rgba(255,255,255,.09);--ink:#eef2ff;--mut:#94a3b8;--line:rgba(255,255,255,.09);--a1:#38bdf8;--a2:#818cf8;--a3:#f472b6;--ok:#34d399;--bad:#fb7185}
@media (prefers-color-scheme:light){:root{--bg:#f4f6fb;--bg2:#e9eefb;--card:#fff;--card2:#f1f4fb;--ink:#0f172a;--mut:#64748b;--line:#e3e8f2}}
*{box-sizing:border-box}html{scroll-behavior:smooth}
body{margin:0;font:15px/1.45 Inter,system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;color:var(--ink);background:var(--bg);min-height:100vh;
 background-image:radial-gradient(900px 500px at 10% -10%,rgba(56,189,248,.18),transparent 60%),radial-gradient(800px 500px at 100% 0%,rgba(129,140,248,.18),transparent 60%),radial-gradient(700px 400px at 50% 110%,rgba(244,114,182,.10),transparent 60%);background-attachment:fixed}
a{color:inherit}
.wrap{max-width:1120px;margin:auto;padding:0 18px}
.hero{padding:34px 0 18px;display:flex;align-items:center;gap:16px;flex-wrap:wrap}
.hero img{width:58px;height:58px;border-radius:16px;box-shadow:0 10px 30px rgba(56,189,248,.25)}
.hero h1{margin:0;font-size:clamp(24px,4vw,34px);letter-spacing:-.02em;background:linear-gradient(90deg,var(--a1),var(--a2),var(--a3));-webkit-background-clip:text;background-clip:text;color:transparent}
.hero p{margin:2px 0 0;color:var(--mut)}
.hero .grow{flex:1;min-width:220px}
.search{flex:1 1 280px;max-width:380px;display:flex;align-items:center;gap:8px;background:var(--card);border:1px solid var(--line);border-radius:14px;padding:10px 14px;backdrop-filter:blur(10px)}
.search input{flex:1;border:0;outline:0;background:transparent;color:var(--ink);font-size:15px}
section{margin:18px 0 26px}
.sh{display:flex;align-items:center;gap:10px;margin:0 2px 12px}
.sh h2{margin:0;font-size:17px;font-weight:700}.sh .cnt{font-size:12px;color:var(--mut);background:var(--card);border:1px solid var(--line);padding:2px 9px;border-radius:99px}
.sh .sp{flex:1}
.crumbs{display:flex;flex-wrap:wrap;gap:6px;align-items:center;margin:0 2px 14px;font-size:14px;color:var(--mut)}
.crumbs a{text-decoration:none;background:var(--card);border:1px solid var(--line);padding:4px 11px;border-radius:99px;color:var(--ink)}
.crumbs a:hover{border-color:var(--a1)}
.apps{display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:12px}
.app{display:flex;align-items:center;gap:14px;padding:14px;border-radius:18px;background:linear-gradient(135deg,rgba(56,189,248,.14),rgba(129,140,248,.10));border:1px solid var(--line);text-decoration:none;transition:.18s}
.app:hover{transform:translateY(-2px);border-color:var(--a1)}
.app .ai{width:46px;height:46px;border-radius:13px;display:grid;place-items:center;font-size:24px;background:var(--card2);flex:none;overflow:hidden}
.app .ai img{width:100%;height:100%}
.app .tx{flex:1;min-width:0}.app b{display:block}.app small{display:block;color:var(--mut)}.app .go{margin-left:auto;font-size:13px;font-weight:700;color:#fff;background:linear-gradient(90deg,var(--a1),var(--a2));padding:7px 12px;border-radius:10px;white-space:nowrap}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:12px}
.list .grid{grid-template-columns:1fr;gap:6px}
.it{position:relative;background:var(--card);border:1px solid var(--line);border-radius:16px;overflow:hidden;transition:.18s}
.it:hover{transform:translateY(-2px);border-color:rgba(56,189,248,.6);box-shadow:0 10px 26px rgba(0,0,0,.18)}
.tile{display:grid;place-items:center;aspect-ratio:4/3;background:var(--card2);text-decoration:none;position:relative}
.tile img{width:100%;height:100%;object-fit:cover}
.tile .ic{font-size:44px}
.tile .play{position:absolute;width:40px;height:40px;border-radius:50%;background:rgba(0,0,0,.55);color:#fff;display:grid;place-items:center;font-size:15px;backdrop-filter:blur(4px)}
.cap{padding:9px 11px 10px}.nm{font-size:13.5px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.mt{font-size:12px;color:var(--mut)}
.dlb{position:absolute;top:8px;right:8px;width:32px;height:32px;border-radius:10px;display:grid;place-items:center;text-decoration:none;background:rgba(0,0,0,.5);color:#fff;opacity:0;transition:.15s;backdrop-filter:blur(4px)}
.it:hover .dlb,.list .dlb{opacity:1}@media (hover:none){.dlb{opacity:1}}
.list .it{display:flex;align-items:center}.list .tile{width:54px;height:54px;aspect-ratio:auto;flex:none;border-radius:12px;margin:6px}
.list .tile .ic{font-size:26px}.list .cap{flex:1;min-width:0}.list .dlb{position:static;margin-right:10px;background:var(--card2);color:var(--ink)}
.list .play{width:24px;height:24px;font-size:10px}
.seg{display:flex;background:var(--card);border:1px solid var(--line);border-radius:11px;overflow:hidden}
.seg button{border:0;background:transparent;color:var(--mut);padding:6px 10px;cursor:pointer;font-size:15px}.seg button.on{background:var(--card2);color:var(--ink)}
.empty{padding:28px;text-align:center;color:var(--mut);background:var(--card);border:1px dashed var(--line);border-radius:16px}
.drop{border:2px dashed var(--line);border-radius:20px;padding:22px;text-align:center;background:var(--card);transition:.15s}
.drop.over{border-color:var(--a1);background:rgba(56,189,248,.10)}
.drop h3{margin:0 0 4px;font-size:16px}.drop p{margin:0 0 14px;color:var(--mut);font-size:13px}
.row{display:flex;gap:8px;flex-wrap:wrap;justify-content:center}
.inp{padding:10px 13px;border-radius:12px;border:1px solid var(--line);background:var(--bg2);color:var(--ink);font-size:15px;min-width:200px}
.btn{border:0;border-radius:12px;padding:10px 16px;font-weight:700;cursor:pointer;font-size:14px;color:#fff;background:linear-gradient(90deg,var(--a1),var(--a2))}
.btn.gh{background:var(--card2);color:var(--ink);border:1px solid var(--line)}
.bars{margin-top:14px;display:grid;gap:6px;text-align:left}
.bar{font-size:12.5px;background:var(--bg2);border-radius:10px;padding:7px 10px;position:relative;overflow:hidden}
.bar i{position:absolute;inset:0 auto 0 0;background:rgba(56,189,248,.22);width:0;transition:width .2s}.bar span{position:relative}
.bar.ok i{background:rgba(52,211,153,.25);width:100%}.bar.bad i{background:rgba(251,113,133,.25);width:100%}
.lb{position:fixed;inset:0;background:rgba(3,6,15,.92);display:none;align-items:center;justify-content:center;z-index:9;padding:56px 12px 20px}
.lb.on{display:flex}.lb img,.lb video{max-width:100%;max-height:100%;border-radius:12px}
.lb .bar2{position:fixed;top:0;left:0;right:0;display:flex;gap:8px;align-items:center;padding:12px 14px;color:#fff}
.lb .bar2 b{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-weight:600}
.lb .x{background:rgba(255,255,255,.12);border:0;color:#fff;width:38px;height:38px;border-radius:12px;font-size:18px;cursor:pointer;text-decoration:none;display:grid;place-items:center}
.nav{position:fixed;top:50%;transform:translateY(-50%);background:rgba(255,255,255,.1);border:0;color:#fff;width:44px;height:64px;border-radius:12px;font-size:22px;cursor:pointer}
.nav.l{left:8px}.nav.r{right:8px}
footer{text-align:center;color:var(--mut);font-size:12px;padding:20px 0 30px}
.hide{display:none!important}
</style></head><body>
<div class="wrap">
  <div class="hero">
    <img src="logo.png" alt="">
    <div class="grow"><h1><?= $h($c['title']) ?></h1><p>Files and apps shared with you — tap to view, ⬇ to download</p></div>
    <label class="search">🔎<input id="q" placeholder="Search on this page" autocomplete="off"></label>
  </div>

<?php if ($apps): ?>
  <section><div class="sh"><h2>📲 Apps &amp; links</h2><span class="cnt"><?= count($apps) ?></span></div>
    <div class="apps">
    <?php foreach ($apps as $a): ?>
      <a class="app it2" data-name="<?= $h(mb_strtolower($a['title'])) ?>" href="<?= $h($a['url']) ?>" target="_blank" rel="noopener noreferrer">
        <span class="ai"><?= !empty($a['app']) ? '<img src="logo.png" alt="">' : (preg_match('/\.apk(\?|$)/i', $a['url']) ? '🤖' : '🔗') ?></span>
        <span class="tx"><b><?= $h($a['title']) ?></b><small><?= $h($a['note'] ?? '') ?></small></span>
        <span class="go"><?= !empty($a['app']) || preg_match('/\.apk(\?|$)/i', $a['url']) ? 'Download' : 'Open' ?></span></a>
    <?php endforeach; ?></div></section>
<?php endif; ?>

<?php if ($shared): ?>
  <section><div class="sh"><h2>📌 Shared with everyone</h2><span class="cnt"><?= count($shared) ?></span></div>
    <div class="grid">
    <?php foreach ($shared as $s): $u = '?i=' . urlencode($s['id']) . '&f=';
      echo $card($s['name'], $u, $s['kind'], ($s['dir'] ? 'Folder' : $size($s['size'])) . ' · ' . $s['user'], $u . '&dl=1', in_array($s['kind'], ['image', 'video'], true) ? $u . '&th=1' : '');
    endforeach; ?></div></section>
<?php endif; ?>

  <section id="fs">
    <div class="sh"><h2>📂 <?= $h($rootName) ?></h2><span class="cnt"><?= count($items) ?></span><span class="sp"></span>
      <div class="seg"><button id="vg" title="Tiles">▦</button><button id="vl" title="List">☰</button></div></div>
    <?php if ($crumbs || $inItem): ?><div class="crumbs"><a href="./">🏠 Home</a><?php if ($inItem): ?><a href="?<?= $h($q('')) ?>"><?= $h($rootName) ?></a><?php endif; ?>
      <?php foreach ($crumbs as $cb): ?><a href="?<?= $h($q($cb[1])) ?>"><?= $h($cb[0]) ?></a><?php endforeach; ?></div><?php endif; ?>
    <?php if ($target === null): ?><div class="empty">This folder is not available right now. <a href="./">Back to start</a></div>
    <?php elseif (!$items): ?><div class="empty">Nothing here yet.</div>
    <?php else: ?><div class="grid">
      <?php foreach ($items as $it): $u = '?' . $q($it['path']);
        echo $card($it['name'], $u, $it['kind'], $it['type'] === 'dir' ? 'Folder' : $size($it['size']) . ' · ' . date('j M Y', $it['mtime']), $u . '&dl=1', in_array($it['kind'], ['image', 'video'], true) ? $u . '&th=1' : '');
      endforeach; ?></div><?php endif; ?>
  </section>

<?php if ($canUp): ?>
  <section><div class="drop" id="drop">
    <h3>⬆ Send files to this folder</h3><p>Drop files here or choose them · passcode needed · up to 80 MB per file</p>
    <div class="row"><input class="inp" type="password" id="pc" placeholder="Passcode" autocomplete="off">
      <button class="btn" id="pick">Choose files</button><button class="btn gh" id="mk">New folder</button></div>
    <input type="file" id="files" multiple hidden><div class="bars" id="bars"></div><div id="msg" class="mt" style="margin-top:8px"></div>
  </div></section>
<?php endif; ?>
  <footer>A product of Oxygen IoT · <?= $h(APP_NAME) ?> v<?= $h(APP_VERSION) ?></footer>
</div>

<div class="lb" id="lb"><div class="bar2"><b id="lbn"></b><a class="x" id="lbd" title="Download">⬇</a><button class="x" id="lbx" title="Close">✕</button></div>
  <button class="nav l" id="lbp">‹</button><div id="lbc" style="display:contents"></div><button class="nav r" id="lbr">›</button></div>

<script>
const $ = s => document.querySelector(s);
// search on this page
$('#q').oninput = e => { const v = e.target.value.trim().toLowerCase();
  document.querySelectorAll('.it,.it2').forEach(x => x.classList.toggle('hide', !!v && !(x.dataset.name || '').includes(v))); };
// tiles / list (remembered)
const files = $("#fs");
function view(v) { files.classList.toggle('list', v === 'l'); $('#vg').classList.toggle('on', v !== 'l'); $('#vl').classList.toggle('on', v === 'l'); try { localStorage.setItem('pv', v); } catch (e) {} }
$('#vg').onclick = () => view('g'); $('#vl').onclick = () => view('l');
try { view(localStorage.getItem('pv') || 'g'); } catch (e) { view('g'); }
// photo / video viewer with next / previous
const media = [...document.querySelectorAll('a[data-lb]')]; let cur = -1;
function show(i) {
  if (i < 0 || i >= media.length) return; cur = i; const a = media[i];
  const n = a.closest('.it').querySelector('.nm').textContent;
  $('#lbn').textContent = n; $('#lbd').href = a.dataset.dl;
  $('#lbc').innerHTML = a.dataset.kind === 'video' ? `<video controls autoplay playsinline src="${a.dataset.lb}"></video>` : `<img src="${a.dataset.lb}" alt="">`;
  $('#lb').classList.add('on'); $('#lbp').style.visibility = i > 0 ? '' : 'hidden'; $('#lbr').style.visibility = i < media.length - 1 ? '' : 'hidden';
}
function close() { $('#lb').classList.remove('on'); $('#lbc').innerHTML = ''; cur = -1; }
media.forEach((a, i) => a.onclick = e => { e.preventDefault(); show(i); });
$('#lbx').onclick = close; $('#lbp').onclick = () => show(cur - 1); $('#lbr').onclick = () => show(cur + 1);
$('#lb').onclick = e => { if (e.target.id === 'lb') close(); };
document.onkeydown = e => { if (cur < 0) return; if (e.key === 'Escape') close(); if (e.key === 'ArrowLeft') show(cur - 1); if (e.key === 'ArrowRight') show(cur + 1); };
let tx = 0; $('#lb').addEventListener('touchstart', e => tx = e.touches[0].clientX, { passive: true });
$('#lb').addEventListener('touchend', e => { const d = e.changedTouches[0].clientX - tx; if (Math.abs(d) > 60) show(cur + (d < 0 ? 1 : -1)); });
<?php if ($canUp): ?>
// upload with passcode
const upUrl = '?<?= $h($q($sub)) ?>&up=1', pc = $('#pc'), msg = $('#msg');
try { pc.value = sessionStorage.getItem('pc') || ''; } catch (e) {}
async function check() {
  if (!pc.value) { msg.textContent = 'Type the passcode first.'; pc.focus(); return false; }
  const f = new FormData(); f.append('pass', pc.value);
  const r = await fetch(upUrl + '&check=1', { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (!r.ok) { msg.textContent = j.error || 'Not allowed'; return false; }
  msg.textContent = ''; try { sessionStorage.setItem('pc', pc.value); } catch (e) {} return true;
}
async function send(list) {
  if (!list.length || !(await check())) return; let ok = 0;
  for (const file of list) {
    const b = document.createElement('div'); b.className = 'bar'; b.innerHTML = '<i></i><span></span>'; $('#bars').appendChild(b);
    const lab = b.querySelector('span'), fill = b.querySelector('i'); lab.textContent = file.name;
    await new Promise(res => {
      const f = new FormData(); f.append('pass', pc.value); f.append('file', file);
      const x = new XMLHttpRequest(); x.open('POST', upUrl);
      x.upload.onprogress = ev => { const p = Math.round(ev.loaded / ev.total * 100); fill.style.width = p + '%'; lab.textContent = `${file.name} — ${p}%`; };
      x.onload = () => { if (x.status === 200) { ok++; b.classList.add('ok'); lab.textContent = '✓ ' + file.name; } else { let m = 'failed'; try { m = JSON.parse(x.responseText).error; } catch (e) {} b.classList.add('bad'); lab.textContent = `✕ ${file.name}: ${m}`; } res(); };
      x.onerror = () => { b.classList.add('bad'); lab.textContent = `✕ ${file.name}: network error`; res(); };
      x.send(f);
    });
  }
  if (ok) { msg.textContent = `${ok} file(s) sent — refreshing…`; setTimeout(() => location.reload(), 1200); }
}
$('#pick').onclick = async () => { if (await check()) $('#files').click(); };
$('#files').onchange = e => send([...e.target.files]);
$('#mk').onclick = async () => {
  if (!(await check())) return; const n = prompt('New folder name'); if (!n) return;
  const f = new FormData(); f.append('pass', pc.value); f.append('mkdir', n);
  const r = await fetch(upUrl, { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (r.ok) location.reload(); else msg.textContent = j.error || 'Failed';
};
const drop = $('#drop');
['dragenter', 'dragover'].forEach(t => document.addEventListener(t, e => { e.preventDefault(); drop.classList.add('over'); }));
['dragleave', 'drop'].forEach(t => document.addEventListener(t, e => { e.preventDefault(); if (t === 'drop' || e.target === document.documentElement) drop.classList.remove('over'); }));
document.addEventListener('drop', e => send([...e.dataTransfer.files]));
<?php endif; ?>
</script>
</body></html>
