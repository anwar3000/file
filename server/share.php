<?php
// Public read-only share link: share.php?s=TOKEN  (add &dl=1 to force download)
require __DIR__ . '/lib.php';
$tok = isset($_GET['s']) ? $_GET['s'] : '';
$shares = load_json('shares.json');
if (!isset($shares[$tok])) { http_response_code(404); exit('This link is no longer available.'); }
$s = $shares[$tok];
if (!empty($s['exp']) && $s['exp'] < time()) { http_response_code(410); exit('This link has expired.'); }
$u = user_record($s['user']);
if (!$u) { http_response_code(404); exit('This link is no longer available.'); }
$base = abs_path($u, clean_rel($s['path']));
$sub = isset($_GET['f']) ? clean_rel($_GET['f']) : '';
$f = $sub === '' ? $base : $base . '/' . $sub;
if (!file_exists($f)) { http_response_code(404); exit('Not found.'); }
if (is_file($f)) {
    if (isset($_GET['dl'])) send_file($f, false);
    if (isset($_GET['view'])) send_file($f, true);
    $name = htmlspecialchars(basename($f));
    $size = filesize($f);
    $kind = media_kind($f);
    $q = 's=' . urlencode($tok) . ($sub !== '' ? '&f=' . urlencode($sub) : '');
    ?><!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title><?= $name ?></title><link rel="stylesheet" href="style.css"></head><body class="share">
<div class="share-box"><h2><?= $name ?></h2><p class="muted"><?= round($size / 1048576, 2) ?> MB</p>
<?php if ($kind === 'image'): ?><img class="share-media" src="share.php?<?= htmlspecialchars($q) ?>&amp;view=1"><?php endif; ?>
<?php if ($kind === 'video'): ?><video class="share-media" controls playsinline src="share.php?<?= htmlspecialchars($q) ?>&amp;view=1"></video><?php endif; ?>
<a class="btn primary" href="share.php?<?= htmlspecialchars($q) ?>&amp;dl=1">Download</a>
<p class="ver"><?= APP_NAME ?> v<?= APP_VERSION ?></p></div></body></html><?php
    exit;
}
// Shared folder: simple listing
$items = [];
foreach (scandir($f) as $n) if ($n !== '.' && $n !== '..') $items[] = item_info($f . '/' . $n, $n, $sub);
usort($items, 'sort_items');
$title = htmlspecialchars(basename($base) . ($sub ? ' / ' . $sub : ''));
?><!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title><?= $title ?></title><link rel="stylesheet" href="style.css"></head><body class="share">
<div class="share-box wide"><h2>📁 <?= $title ?></h2><ul class="share-list">
<?php if ($sub !== ''): ?><li><a href="share.php?s=<?= urlencode($tok) ?>&amp;f=<?= urlencode(dirname($sub) === '.' ? '' : dirname($sub)) ?>">⬆ Up</a></li><?php endif; ?>
<?php foreach ($items as $it): $link = 'share.php?s=' . urlencode($tok) . '&f=' . urlencode($it['path']) . ''; ?>
<li><a href="<?= htmlspecialchars($link) ?>"><?= $it['type'] === 'dir' ? '📁' : '📄' ?> <?= htmlspecialchars($it['name']) ?></a>
<span class="muted"><?= $it['type'] === 'file' ? round($it['size'] / 1048576, 2) . ' MB' : '' ?></span></li>
<?php endforeach; ?></ul><p class="ver"><?= APP_NAME ?> v<?= APP_VERSION ?></p></div></body></html>
