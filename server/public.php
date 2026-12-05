<?php
// PUBLIC PAGE (no login): one open folder + files/folders staff chose to show. Uploads need the passcode set in Settings.
//   public.php?p=SUB            browse the open folder        public.php?i=ID&f=SUB   browse a shared item
//   &dl=1 download · &view=1 open in browser · &th=1 small preview
//   POST public.php?p=SUB&up=1  (pass, file) → JSON, one file per request
require __DIR__ . '/lib.php';
header('X-Robots-Tag: noindex, nofollow');
header('Referrer-Policy: no-referrer');
$c = pub_cfg();
$h = function ($s) { return htmlspecialchars((string)$s, ENT_QUOTES); };
if (empty($c['on'])) { header('Location: index.html?login'); exit; }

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
    if (empty($_FILES['file']) || $_FILES['file']['error'] !== UPLOAD_ERR_OK) fail('Upload failed (max 80 MB per file here)', 400);
    $n = pub_free_name($target, $_FILES['file']['name']);
    if (!move_uploaded_file($_FILES['file']['tmp_name'], "$target/$n")) fail('Could not save the file', 500);
    @chmod("$target/$n", 0664);
    hist_add(['user' => 'public', 'kind' => 'upload', 'label' => 'Public upload: ' . ($sub === '' ? '' : "$sub/") . $n . ' · ' . client_ip(), 'ok' => 1]);
    json_out(['ok' => true, 'name' => $n]);
}

if ($target === null || !file_exists($target)) { http_response_code(404); $target = null; }
if ($target !== null && is_file($target)) {
    if (isset($_GET['th'])) send_thumb($target, 320);
    if (isset($_GET['dl'])) send_file($target, false);
    if (isset($_GET['view'])) send_file($target, true);
}

// ----- page -----
$items = [];
if ($target !== null && is_dir($target)) {
    foreach (scandir($target) as $n) {
        if ($n === '.' || $n === '..' || $n[0] === '.' || substr($n, -13) === '.picloud-part') continue;
        $items[] = item_info("$target/$n", $n, $sub);
    }
    usort($items, 'sort_items');
}
$shared = [];
if (!$inItem && $sub === '') foreach ($c['items'] as $k => $it) if (pub_item_path($c, $k) !== null) $shared[$k] = $it;
$isFile = $target !== null && is_file($target);
$canUp = !$inItem && !$isFile && $target !== null && !empty($c['upload']) && $c['hash'] !== '';
$crumbs = [];
$acc = '';
foreach ($sub === '' ? [] : explode('/', $sub) as $part) { $acc = $acc === '' ? $part : "$acc/$part"; $crumbs[] = [$part, $acc]; }
$rootName = $inItem ? ($c['items'][$id]['name'] ?? 'Shared') : 'Public folder';
$size = function ($b) { return $b >= 1073741824 ? round($b / 1073741824, 2) . ' GB' : ($b >= 1048576 ? round($b / 1048576, 1) . ' MB' : max(1, round($b / 1024)) . ' KB'); };
$icon = function ($it) { if ($it['type'] === 'dir') return '📁'; $k = media_kind($it['name']); return $k === 'image' ? '🖼️' : ($k === 'video' ? '🎬' : ($k === 'audio' ? '🎵' : '📄')); };
?><!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title><?= $h($c['title']) ?></title><link rel="icon" href="logo.png">
<style>
:root{--bg:#f5f7fb;--card:#fff;--ink:#0f172a;--mut:#64748b;--line:#e5e9f2;--acc:#2563eb}
@media (prefers-color-scheme:dark){:root{--bg:#0b1220;--card:#121a2b;--ink:#e6ebf5;--mut:#8b97ad;--line:#1f2a40;--acc:#60a5fa}}
*{box-sizing:border-box}body{margin:0;font:15px/1.45 system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:var(--bg);color:var(--ink)}
header{display:flex;align-items:center;gap:10px;padding:14px 18px;max-width:980px;margin:auto}
header img{width:32px;height:32px;border-radius:8px}header h1{font-size:19px;margin:0;flex:1}
.signin{font-size:12px;color:var(--mut);text-decoration:none;border:1px solid var(--line);border-radius:99px;padding:4px 10px}
main{max-width:980px;margin:auto;padding:0 14px 30px}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:14px;margin-bottom:14px}
h2{font-size:15px;margin:2px 4px 10px;display:flex;align-items:center;gap:8px}
.crumbs{font-size:13px;color:var(--mut);margin:0 4px 10px}.crumbs a{color:var(--acc);text-decoration:none}
.list{list-style:none;margin:0;padding:0}.list li{display:flex;align-items:center;gap:10px;padding:8px 6px;border-top:1px solid var(--line)}
.list li:first-child{border-top:0}.list a.n{flex:1;color:var(--ink);text-decoration:none;word-break:break-word}
.list .th{width:44px;height:44px;border-radius:8px;object-fit:cover;background:var(--line);flex:none;display:flex;align-items:center;justify-content:center;font-size:22px}
.list .m{font-size:12px;color:var(--mut);white-space:nowrap}.dl{font-size:13px;color:var(--acc);text-decoration:none;padding:4px 8px}
.empty{color:var(--mut);padding:10px 6px}
.btn{border:0;border-radius:10px;padding:9px 14px;background:var(--acc);color:#fff;font-weight:600;cursor:pointer;font-size:14px}
.btn.ghost{background:transparent;color:var(--acc);border:1px solid var(--line)}
.up{display:flex;flex-wrap:wrap;gap:8px;align-items:center}.up input[type=password]{flex:1;min-width:150px;padding:9px 10px;border-radius:10px;border:1px solid var(--line);background:var(--bg);color:var(--ink)}
#prog{font-size:13px;color:var(--mut);margin-top:8px;white-space:pre-line}
.file{text-align:center}.file img,.file video{max-width:100%;max-height:70vh;border-radius:12px}
footer{text-align:center;font-size:12px;color:var(--mut);padding:10px}
</style></head><body>
<header><img src="logo.png" alt=""><h1><?= $h($c['title']) ?></h1><a class="signin" href="index.html?login">Sign in</a></header>
<main>
<?php if ($target === null): ?>
  <div class="card"><p class="empty">This folder is not available right now.</p><a class="dl" href="public.php">← Back</a></div>
<?php elseif ($isFile): $k = media_kind($target); $u = 'public.php?' . $q($sub); ?>
  <div class="crumbs"><a href="public.php">Home</a> › <a href="public.php?<?= $h($q(dirname($sub) === '.' ? '' : dirname($sub))) ?>"><?= $h($rootName) ?></a></div>
  <div class="card file"><h2 style="justify-content:center"><?= $h(basename($target)) ?></h2>
    <?php if ($k === 'image'): ?><img src="<?= $h($u) ?>&amp;view=1" alt=""><?php elseif ($k === 'video'): ?><video controls playsinline src="<?= $h($u) ?>&amp;view=1"></video><?php endif; ?>
    <p class="m"><?= $size(fsize($target)) ?></p><a class="btn" href="<?= $h($u) ?>&amp;dl=1">Download</a></div>
<?php else: ?>
  <?php if ($shared): ?>
  <div class="card"><h2>📌 Shared with everyone</h2><ul class="list">
    <?php foreach ($shared as $k => $it): $p = pub_item_path($c, $k); $dir = is_dir($p); $u = 'public.php?i=' . urlencode($k) . '&f='; ?>
    <li><span class="th"><?= $dir ? '📁' : $icon(['type' => 'file', 'name' => $it['name']]) ?></span>
      <a class="n" href="<?= $h($u) ?>"><?= $h($it['name']) ?></a><span class="m"><?= $dir ? 'folder' : $size(fsize($p)) ?> · <?= $h($it['user']) ?></span>
      <?php if (!$dir): ?><a class="dl" href="<?= $h($u) ?>&amp;dl=1">⬇</a><?php endif; ?></li>
    <?php endforeach; ?></ul></div>
  <?php endif; ?>
  <div class="card"><h2>📂 <?= $h($rootName) ?></h2>
    <?php if ($crumbs || $inItem): ?><div class="crumbs"><a href="public.php">Home</a><?php if ($inItem): ?> › <a href="public.php?<?= $h($q('')) ?>"><?= $h($rootName) ?></a><?php endif; ?>
      <?php foreach ($crumbs as $cb): ?> › <a href="public.php?<?= $h($q($cb[1])) ?>"><?= $h($cb[0]) ?></a><?php endforeach; ?></div><?php endif; ?>
    <ul class="list">
    <?php foreach ($items as $it): $u = 'public.php?' . $q($it['path']); $k = media_kind($it['name']); ?>
      <li><?php if ($it['type'] === 'file' && ($k === 'image' || $k === 'video')): ?><img class="th" loading="lazy" src="<?= $h($u) ?>&amp;th=1" alt=""><?php else: ?><span class="th"><?= $icon($it) ?></span><?php endif; ?>
        <a class="n" href="<?= $h($u) ?>"><?= $h($it['name']) ?></a>
        <span class="m"><?= $it['type'] === 'file' ? $size($it['size']) : '' ?></span>
        <?php if ($it['type'] === 'file'): ?><a class="dl" href="<?= $h($u) ?>&amp;dl=1">⬇</a><?php endif; ?></li>
    <?php endforeach; ?>
    <?php if (!$items): ?><li class="empty">Nothing here yet.</li><?php endif; ?></ul>
  </div>
  <?php if ($canUp): ?>
  <div class="card"><h2>⬆ Upload to this folder</h2>
    <div class="up"><input type="password" id="pc" placeholder="Passcode" autocomplete="off">
      <button class="btn" id="pick">Choose files</button><button class="btn ghost" id="mk">New folder</button>
      <input type="file" id="files" multiple hidden></div>
    <div id="prog">Up to 80 MB per file.</div></div>
  <?php endif; ?>
<?php endif; ?>
</main>
<footer>A product of Oxygen IoT · <?= $h(APP_NAME) ?> v<?= $h(APP_VERSION) ?></footer>
<?php if (!empty($canUp)): ?>
<script>
const upUrl = 'public.php?<?= $h($q($sub)) ?>&up=1', pc = document.getElementById('pc'), prog = document.getElementById('prog');
try { pc.value = sessionStorage.getItem('pc') || ''; } catch (e) {}
async function check() {
  if (!pc.value) { prog.textContent = 'Type the passcode first.'; pc.focus(); return false; }
  const f = new FormData(); f.append('pass', pc.value);
  const r = await fetch(upUrl + '&check=1', { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (!r.ok) { prog.textContent = j.error || 'Not allowed'; return false; }
  try { sessionStorage.setItem('pc', pc.value); } catch (e) {} return true;
}
document.getElementById('pick').onclick = async () => { if (await check()) document.getElementById('files').click(); };
document.getElementById('mk').onclick = async () => {
  if (!(await check())) return; const n = prompt('Folder name'); if (!n) return;
  const f = new FormData(); f.append('pass', pc.value); f.append('mkdir', n);
  const r = await fetch(upUrl, { method: 'POST', body: f }); const j = await r.json().catch(() => ({}));
  if (r.ok) location.reload(); else prog.textContent = j.error || 'Failed';
};
document.getElementById('files').onchange = async (e) => {
  const list = [...e.target.files]; let ok = 0, bad = [];
  for (let i = 0; i < list.length; i++) {
    const file = list[i];
    await new Promise(res => {
      const f = new FormData(); f.append('pass', pc.value); f.append('file', file);
      const x = new XMLHttpRequest(); x.open('POST', upUrl);
      x.upload.onprogress = ev => { prog.textContent = `Uploading ${i + 1} of ${list.length}: ${file.name} — ${Math.round(ev.loaded / ev.total * 100)}%`; };
      x.onload = () => { if (x.status === 200) ok++; else { let m = 'failed'; try { m = JSON.parse(x.responseText).error; } catch (e) {} bad.push(file.name + ': ' + m); } res(); };
      x.onerror = () => { bad.push(file.name + ': network error'); res(); };
      x.send(f);
    });
  }
  prog.textContent = `${ok} uploaded` + (bad.length ? `\n${bad.join('\n')}` : '');
  if (ok) setTimeout(() => location.reload(), 900);
};
</script>
<?php endif; ?>
</body></html>
