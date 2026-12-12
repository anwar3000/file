// Pi Cloud web app
(function () {
'use strict';
const $ = (s) => document.querySelector(s);
const API = 'api.php';
// On an iPhone / iPad the simple backup page opens first (it has a link back here: "Open full Pi Cloud")
const IS_IOS = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
if (IS_IOS && !localStorage.getItem('pc_full') && !location.hash) { location.replace('iphone/'); return; }
if (IS_IOS) document.addEventListener('DOMContentLoaded', () => { const l = document.getElementById('iosLink'); if (l) { l.classList.remove('hidden'); l.onclick = () => localStorage.removeItem('pc_full'); } });
let token = localStorage.getItem('pc_token') || '';
let cwd = '';
let items = [];
let selected = new Set();
let grid = localStorage.getItem('pc_grid') === '1';
let chunk = 10 * 1024 * 1024;
let searchQ = '';
let ME = {};

// ---------- helpers ----------
function toast(msg, ms) {
  const t = $('#toast'); t.textContent = msg; t.classList.remove('hidden');
  clearTimeout(t._h); t._h = setTimeout(() => t.classList.add('hidden'), ms || 2500);
}
function esc(s) { return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
function fmtSize(b) {
  if (!b) return '0 B';
  const u = ['B','KB','MB','GB','TB']; let i = 0;
  while (b >= 1024 && i < 4) { b /= 1024; i++; }
  return (i ? b.toFixed(1) : b) + ' ' + u[i];
}
function fmtDate(t) { return new Date(t * 1000).toLocaleString([], {dateStyle:'medium', timeStyle:'short'}); }
// ---------- icons (inline SVG, no external files) ----------
const ICONS = {
  folder:'<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  folderplus:'<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 11v5M9.5 13.5h5"/>',
  folderup:'<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 16v-5M9.5 13.5 12 11l2.5 2.5"/>',
  file:'<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5"/>',
  image:'<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="9" cy="10" r="2"/><path d="m21 16-5-5-9 9"/>',
  video:'<rect x="3" y="6" width="13" height="12" rx="2"/><path d="m16 10 5-3v10l-5-3z"/>',
  audio:'<path d="M9 18V5l11-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="17" cy="16" r="3"/>',
  pdf:'<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5M9 13h6M9 17h4"/>',
  zip:'<path d="M21 8v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8"/><path d="M1 3h22v5H1zM10 12h4"/>',
  doc:'<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5M9 12h6M9 16h6"/>',
  sheet:'<rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18M3 15h18M9 3v18"/>',
  slide:'<rect x="2" y="4" width="20" height="13" rx="2"/><path d="M12 17v4M8 21h8"/>',
  apk:'<rect x="6" y="2" width="12" height="20" rx="2"/><path d="M11 18h2"/>',
  drive:'<rect x="2" y="13" width="20" height="8" rx="2"/><path d="M5.5 5h13L22 13H2zM6 17h.01M10 17h.01"/>',
  usb:'<path d="M12 2v14M8 6l4-4 4 4"/><circle cx="12" cy="19" r="3"/><path d="M12 12l-5-2V7M12 14l5-2V9"/><rect x="5" y="5" width="4" height="2"/><circle cx="17" cy="8" r="1.2"/>',
  warn:'<path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0zM12 9v4M12 17h.01"/>',
  server:'<rect x="3" y="3" width="18" height="8" rx="2"/><rect x="3" y="13" width="18" height="8" rx="2"/><path d="M7 7h.01M7 17h.01"/>',
  tv:'<rect x="2" y="5" width="20" height="13" rx="2"/><path d="m8 2 4 3 4-3M7 21h10"/>',
  dups:'<rect x="8" y="8" width="13" height="13" rx="2"/><path d="M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/>',
  copy:'<rect x="8" y="8" width="13" height="13" rx="2"/><path d="M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/>',
  cloud:'<path d="M17.5 19a4.5 4.5 0 1 0-1.4-8.8A6 6 0 0 0 4.3 12 3.5 3.5 0 0 0 6 19z"/>',
  link:'<path d="M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7"/><path d="M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7"/>',
  phone:'<rect x="6" y="2" width="12" height="20" rx="2.5"/><path d="M11 18h2"/>',
  key:'<circle cx="7.5" cy="15.5" r="4.5"/><path d="m10.7 12.3 9.8-9.8M17 6l3 3M14.5 8.5l2 2"/>',
  logout:'<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4M16 17l5-5-5-5M21 12H9"/>',
  menu:'<path d="M3 6h18M3 12h18M3 18h18"/>',
  search:'<circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/>',
  grid:'<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
  list:'<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
  more:'<circle cx="12" cy="5" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="12" cy="19" r="1"/>',
  upload:'<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4M17 8l-5-5-5 5M12 3v12"/>',
  download:'<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4M7 10l5 5 5-5M12 15V3"/>',
  move:'<path d="M5 12h14M13 6l6 6-6 6"/>',
  trash:'<path d="M3 6h18M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6M10 11v6M14 11v6"/>',
  x:'<path d="M18 6 6 18M6 6l12 12"/>',
  back:'<path d="M19 12H5M12 19l-7-7 7-7"/>',
  plus:'<path d="M12 5v14M5 12h14"/>',
  eject:'<path d="M5 15h14L12 6zM5 19h14"/>',
  pin:'<path d="M12 17v5M9 3h6l-1 6 4 4H6l4-4z"/>',
  chart:'<path d="M3 3v18h18"/><path d="m7 15 4-4 3 3 6-7"/>',
  importIc:'<path d="M12 3v12M7 10l5 5 5-5"/><rect x="3" y="17" width="18" height="4" rx="1"/>',
};
function svg(n) { return `<svg class="ico" viewBox="0 0 24 24">${ICONS[n] || ICONS.file}</svg>`; }
function paintIcons(root) { (root || document).querySelectorAll('i[data-ic]:not([data-done])').forEach(i => { i.innerHTML = svg(i.dataset.ic); i.dataset.done = '1'; }); }
new MutationObserver(() => paintIcons()).observe(document.documentElement, { childList: true, subtree: true });
document.addEventListener('DOMContentLoaded', () => paintIcons());
function ftype(it) {
  if (it.type === 'drive') return it.ok === false ? 'warn' : (it.usb ? 'usb' : 'drive');
  if (it.type === 'dir') return 'folder';
  const e = it.name.split('.').pop().toLowerCase();
  if (it.kind === 'image') return 'image';
  if (it.kind === 'video') return 'video';
  if (['mp3','wav','m4a','ogg','flac','aac'].includes(e)) return 'audio';
  if (e === 'pdf') return 'pdf';
  if (['zip','rar','7z','tar','gz'].includes(e)) return 'zip';
  if (['doc','docx','txt','md','rtf','odt'].includes(e)) return 'doc';
  if (['xls','xlsx','csv','ods'].includes(e)) return 'sheet';
  if (['ppt','pptx','key'].includes(e)) return 'slide';
  if (e === 'apk') return 'apk';
  return 'file';
}
function icon(it) { const t = ftype(it); return `<span class="fi ft-${t}">${svg(t)}</span>`; }

// Insta360 .insv / .insp: the server makes one panorama (first time only), then the 360° player shows it
async function view360(it) {
  const body = $('#vBody');
  const show = (t) => { body.innerHTML = `<div style="color:#fff;text-align:center;max-width:420px">${t}</div>`; };
  try {
    let j = await api('v360', { path: it.path }, 'GET');
    if (j.state === 'none' || j.state === 'failed') j = await api('v360_make', { path: it.path });
    while (j.state === 'working') {
      if ($('#vName').textContent !== it.name || $('#viewer').classList.contains('hidden')) return;   // closed / moved on
      show(`<div style="font-size:40px">🌐</div><b>Preparing the 360° view…</b><br><small>The two lenses become one panorama — only the first time.</small><br><br>
        <progress max="100" value="${Math.round((j.progress || 0) * 100)}" style="width:240px"></progress> ${Math.round((j.progress || 0) * 100)}%`);
      await new Promise(r => setTimeout(r, 2000));
      j = await api('v360', { path: it.path }, 'GET');
    }
    if (j.state !== 'ready') return show('Could not prepare the 360° view: ' + esc(j.error || ''));
    const src = new URL(j.url, location.href).href;
    body.innerHTML = `<iframe allow="autoplay; fullscreen; accelerometer; gyroscope" allowfullscreen style="width:100%;height:100%;border:0;background:#000"
      src="v360.html#src=${encodeURIComponent(src)}&type=${j.type}&title=${encodeURIComponent(it.name)}"></iframe>`;
  } catch (e) { show(esc(e.message)); }
}

async function api(action, data, method) {
  const opts = { method: method || (data ? 'POST' : 'GET'), headers: {} };
  let url = API + '?action=' + action;
  if (token) opts.headers.Authorization = 'Bearer ' + token;
  if (data instanceof FormData) opts.body = data;
  else if (data && opts.method === 'POST') { opts.headers['Content-Type'] = 'application/json'; opts.body = JSON.stringify(data); }
  else if (data) url += '&' + new URLSearchParams(data);
  const r = await fetch(url, opts);
  let j = {};
  try { j = await r.json(); } catch (e) { j = { error: 'Server error (' + r.status + ')' }; }
  if (r.status === 401 && action !== 'login') { logout(); throw new Error(j.error || 'Please sign in'); }
  if (!r.ok) { const er = new Error(j.error || ('Error ' + r.status)); er.status = r.status; er.data = j; throw er; }
  return j;
}

// ---------- dialogs ----------
function dialog(html, onReady) {
  return new Promise((resolve) => {
    $('#dlgCard').innerHTML = html;
    $('#dlg').classList.remove('hidden');
    const close = (v) => { $('#dlg').classList.add('hidden'); resolve(v); };
    $('#dlgCard').querySelectorAll('[data-v]').forEach(b => b.onclick = () => close(b.dataset.v === 'ok' ? (onReady && onReady.value ? onReady.value() : true) : null));
    const inp = $('#dlgCard').querySelector('input');
    if (inp) { inp.focus(); inp.select(); inp.onkeydown = (e) => { if (e.key === 'Enter') close(onReady && onReady.value ? onReady.value() : true); }; }
    if (onReady && onReady.init) onReady.init(close);
  });
}
function ask(title, value, okText) {
  return dialog(`<h3>${esc(title)}</h3><input id="dlgIn" value="${esc(value || '')}">
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">${esc(okText || 'OK')}</button></div>`,
    { value: () => $('#dlgIn').value.trim() || null });
}
function confirmBox(title, msg, okText, danger) {
  return dialog(`<h3>${esc(title)}</h3><p>${msg}</p>
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn ${danger ? 'danger solid' : 'primary'}" data-v="ok">${esc(okText)}</button></div>`);
}

// ---------- auth ----------
function showLogin() { $('#app').classList.add('hidden'); $('#login').classList.remove('hidden'); $('#lUser').focus(); api('info', null, 'GET').then(j => { if (j.version) document.querySelectorAll('.verText').forEach(e => e.textContent = j.version); }).catch(() => {}); }
function logout() { token = ''; localStorage.removeItem('pc_token'); showLogin(); }
$('#loginForm').onsubmit = async (e) => {
  e.preventDefault(); $('#lErr').textContent = '';
  try {
    const j = await api('login', { user: $('#lUser').value, pass: $('#lPass').value });
    token = j.token; localStorage.setItem('pc_token', token);
    $('#lPass').value = '';
    start();
  } catch (er) { $('#lErr').textContent = er.message; }
};

async function start() {
  try {
    const me = await api('me'); ME = me;
    document.querySelectorAll('.admin-menu').forEach(e => e.classList.toggle('hidden', !me.admin));
    chunk = me.chunk || chunk;
    $('#ver').textContent = me.version;
    $('#whoName').textContent = me.user; $('#avatar').textContent = (me.user || '?').slice(0, 1);
    $('#whoRole').textContent = me.admin ? 'Administrator' : 'User';
    renderSideDrives(me.drives || []);
    startSideLoad();
    $('#disk').textContent = me.user + ' · ' + (me.drives ? me.drives.length + ' drive' + (me.drives.length === 1 ? '' : 's') + ' · ' : '') + fmtSize(me.disk.free) + ' free';
    $('#login').classList.add('hidden'); $('#app').classList.remove('hidden');
    go(decodeURIComponent(location.hash.slice(1)) || '');
  } catch (e) { showLogin(); }
}

// ---------- browsing ----------
async function go(path) {
  cwd = path; searchQ = ''; $('#search').value = '';
  if (decodeURIComponent(location.hash.slice(1)) !== path) location.hash = encodeURIComponent(path);
  await load();
}
async function load() {
  try {
    const j = searchQ ? await api('search', { path: cwd, q: searchQ }, 'GET') : await api('list', { path: cwd }, 'GET');
    items = j.items; selected.clear();
    // Auto grid view for photo folders
    const media = items.filter(i => i.kind).length;
    if (localStorage.getItem('pc_grid') === null) grid = media > 0 && media >= items.length / 2;
    if (cwd === '' && !searchQ) grid = false;
    render();
    if (cwd === '' && !searchQ) loadHome();
  } catch (e) {
    if (e.status === 404 && cwd) { toast('Folder not found'); go(''); } else toast(e.message);
  }
}
function render() {
  // breadcrumbs
  const parts = cwd ? cwd.split('/') : [];
  let html = '<a data-p="">Home</a>', acc = '';
  parts.forEach(p => { acc += (acc ? '/' : '') + p; html += '<span>›</span><a data-p="' + esc(acc) + '">' + esc(p) + '</a>'; });
  if (searchQ) html += '<span>›</span><span>Search “' + esc(searchQ) + '”</span>';
  $('#crumbs').innerHTML = html;
  $('#crumbs').querySelectorAll('a').forEach(a => a.onclick = () => go(a.dataset.p));

  const list = $('#list');
  const atRoot = cwd === '' && !searchQ;
  list.className = 'list' + (atRoot ? ' drives' : grid ? ' grid' : '');
  $('#viewBtn').innerHTML = svg(grid ? 'list' : 'grid');
  $('#viewBtn').classList.toggle('hidden', atRoot);
  $('#empty').classList.toggle('hidden', items.length > 0);
  if (!document.querySelector('.panel:not(.hidden)')) setNav('files'); sideActive();
  if (atRoot) {
    list.className = 'list home';
    $('#empty').classList.add('hidden');
    renderHome();
    updateSelBar();
    document.querySelector('.bar-actions').classList.add('hidden');
    return;
  }
  list.innerHTML = items.map((it, i) => `
    <div class="row${selected.has(it.path) ? ' sel' : ''}" data-i="${i}">
      <input type="checkbox" class="ck" ${selected.has(it.path) ? 'checked' : ''}>
      <div class="ic">${icon(it)}${it.thumb ? `<img loading="lazy" src="${esc(it.thumb)}" onerror="this.remove()">` : ''}</div>
      ${it.kind === 'video' && grid ? '<span class="badge">▶</span>' : ''}
      <div class="nm"><b title="${esc(it.name)}">${esc(it.name)}</b>
        <small>${it.type === 'drive' ? (it.ok === false ? 'Not available — check the disk' : fmtSize(it.free) + ' free of ' + fmtSize(it.total) + (it.backup ? ' · 📷 photo backup' : '') + (it.sd ? ' · ⚠ on SD card' : '')) : (it.type === 'dir' ? 'Folder' : fmtSize(it.size)) + ' · ' + fmtDate(it.mtime)}${searchQ ? ' · /' + esc(it.path.split('/').slice(0, -1).join('/')) : ''}</small></div>
      ${it.type === 'drive' ? '' : '<button class="more" title="More">⋯</button>'}
    </div>`).join('');
  list.querySelectorAll('.row').forEach(row => {
    const it = items[+row.dataset.i];
    row.querySelector('.ck').onclick = (e) => { e.stopPropagation(); toggleSel(it); };
    if (it.type === 'drive') { row.querySelector('.ck').remove(); row.onclick = () => go(it.path); return; }
    row.querySelector('.more').onclick = (e) => { e.stopPropagation(); itemMenu(it); };
    row.onclick = () => { if (selected.size) toggleSel(it); else open(it); };
    row.oncontextmenu = (e) => { e.preventDefault(); itemMenu(it); };
  });
  updateSelBar();
  document.querySelector('.bar-actions').classList.toggle('hidden', cwd === '' || !!searchQ);
}
function toggleSel(it) {
  selected.has(it.path) ? selected.delete(it.path) : selected.add(it.path);
  render();
}
function updateSelBar() {
  $('#selBar').classList.toggle('hidden', selected.size === 0);
  $('#selCount').textContent = selected.size + ' selected';
}

// ---------- actions ----------
async function itemMenu(it) {
  const isFile = it.type === 'file';
  const v = await dialog(`<h3>${esc(it.name)}</h3>
    <div class="picker">
      <div data-a="open">${isFile ? '👁 Open' : '📂 Open'}</div>
      <div data-a="info">ℹ️ Info</div>
      <div data-a="download">⬇ Download${isFile ? '' : ' as zip'}</div>
      <div data-a="share">🔗 Share link</div>
      ${it.kind === 'video' ? '<div data-a="tv">📺 Add to TV</div>' : ''}
      ${isFile ? '' : '<div data-a="dups">🧹 Find duplicates here</div>'}
      ${isFile ? '' : `<div data-a="fav">${favs().includes(it.path) ? '★ Remove from favourites' : '☆ Add to favourites'}</div>`}
      <div data-a="rename">✏️ Rename</div>
      <div data-a="move">➜ Move</div>
      <div data-a="copy">⧉ Copy</div>
      <div data-a="delete" style="color:var(--danger)">🗑 Delete</div>
    </div>
    <div class="acts"><button class="btn" data-v="no">Close</button></div>`,
    { init: (close) => $('#dlgCard').querySelectorAll('[data-a]').forEach(d => d.onclick = () => close(d.dataset.a)) });
  if (!v) return;
  if (v === 'open') open(it);
  if (v === 'info') showInfo(it);
  if (v === 'download') download(it.path);
  if (v === 'share') share(it.path);
  if (v === 'tv') addToTV([it.path]);
  if (v === 'rename') rename(it);
  if (v === 'dups') openDups(it.path);
  if (v === 'fav') toggleFav(it.path);
  if (v === 'move' || v === 'copy') moveCopy([it.path], v);
  if (v === 'delete') del([it.path]);
}
async function rename(it) {
  const n = await ask('Rename', it.name, 'Rename');
  if (!n || n === it.name) return;
  try { await api('rename', { path: it.path, name: n }); toast('Renamed'); load(); } catch (e) { toast(e.message); }
}
async function del(paths) {
  const names = paths.map(p => p.split('/').pop());
  const ok = await confirmBox('Delete ' + (paths.length > 1 ? paths.length + ' items' : '“' + esc(names[0]) + '”') + '?',
    'This permanently deletes ' + (paths.length > 1 ? 'these items' : 'it') + ' from the Pi. Folders are deleted with everything inside. This cannot be undone.',
    'Delete', true);
  if (!ok) return;
  try { const j = await busy('Deleting…', () => api('delete', { paths })); toast('Deleted ' + j.deleted); load(); } catch (e) { toast(e.message); }
}
async function pickFolder(title, start) {
  let at = start !== undefined && start !== null ? start : cwd;
  return dialog(`<h3>${esc(title)}</h3><div id="pkPath" class="muted"></div>
    <div id="pkNewRow" hidden style="display:flex;gap:8px;margin:8px 0"><input id="pkNewName" placeholder="New folder name" style="flex:1"><button class="btn primary" id="pkNewGo" type="button">Create</button></div>
    <div class="picker" id="pk"></div>
    <div class="acts"><button class="btn" id="pkNew" type="button" style="margin-right:auto">📁 New folder</button><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">Here</button></div>`,
    { value: () => (at ? at : null), init: async function initPk() {
      const fill = async () => {
        $('#pkPath').textContent = '/' + at;
        const j = await api('list', { path: at }, 'GET');
        const dirs = j.items.filter(i => i.type !== 'file');
        $('#pk').innerHTML = (at ? '<div data-p="..">⬆ Up</div>' : '') + (dirs.map(d => `<div data-p="${esc(d.path)}">${d.type === 'drive' ? '💽' : '📁'} ${esc(d.name)}</div>`).join('') || '<div class="muted">No sub-folders</div>');
        $('#pk').querySelectorAll('[data-p]').forEach(d => d.onclick = () => { at = d.dataset.p === '..' ? at.split('/').slice(0, -1).join('/') : d.dataset.p; fill(); });
        $('#pkNew').disabled = !at;
      };
      // a new folder here, then go into it
      const row = $('#pkNewRow'), nm = $('#pkNewName');
      row.hidden = true; row.style.display = 'none';
      $('#pkNew').onclick = () => { row.hidden = false; row.style.display = 'flex'; nm.value = ''; nm.focus(); };
      const make = async () => {
        const n = nm.value.trim(); if (!n || !at) return;
        try { await api('mkdir', { path: at, name: n }); at = at + '/' + n; row.style.display = 'none'; fill(); } catch (e) { toast(e.message); }
      };
      $('#pkNewGo').onclick = make;
      nm.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); e.stopPropagation(); make(); } if (e.key === 'Escape') { e.stopPropagation(); row.style.display = 'none'; } };
      fill();
    } });
}
async function moveCopy(paths, mode) {
  const busyNow = (window.ACTS || []).filter(a => ['copy', 'move', 'import', 'gdrive'].includes(a.kind));
  if (busyNow.length && !await confirmBox('Something is already running', 'Running on the server now:<br><b>' + busyNow.map(a => esc(a.label)).join('<br>') + '</b><br><br>Starting another copy at the same time makes both slower. Start anyway?', 'Start anyway')) return;
  const dest = await pickFolder((mode === 'move' ? 'Move' : 'Copy') + ' ' + paths.length + ' item(s) to…');
  if (dest === null || dest === undefined) return;
  stopAction = () => api('copy_stop', null, 'GET');
  try { await busy(mode === 'move' ? 'Moving…' : 'Copying…', () => api(mode, { paths, dest })); toast(mode === 'move' ? 'Moved' : 'Copied'); } catch (e) { toast(e.message); }
  stopAction = null; load();
}
async function download(path) {
  try {
    const j = await api('link', { path }, 'GET');
    const a = document.createElement('a'); a.href = j.url; a.download = ''; document.body.appendChild(a); a.click(); a.remove();
  } catch (e) { toast(e.message); }
}
async function share(path) {
  try {
    const j = await api('share_create', { path });
    const url = new URL(j.url, location.href).href;
    await dialog(`<h3>Share link</h3><p class="muted">Anyone with this link can view and download.</p><input id="shUrl" value="${esc(url)}" readonly>
      <div class="acts"><button class="btn" id="shPub" hidden>Show on public page</button><button class="btn" data-v="no">Close</button><button class="btn primary" id="shCopy">Copy</button></div>`,
      { init: () => { $('#shCopy').onclick = () => { copyText(url); toast('Link copied'); };
        api('pub_get', null, 'GET').then(j => { if (j.on && $('#shPub')) $('#shPub').hidden = false; }).catch(() => {});
        $('#shPub').onclick = async () => { try { const r = await api('pub_add', { path }); toast(r.on ? 'On the public page — anyone with the address can see it' : 'Added — the public page is switched off (Settings)'); } catch (e) { toast(e.message); } }; } });
  } catch (e) { toast(e.message); }
}
function copyText(t) {
  if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(t);
  else { const i = document.createElement('textarea'); i.value = t; document.body.appendChild(i); i.select(); document.execCommand('copy'); i.remove(); }
}

// ---------- file / folder info ----------
async function showInfo(it) {
  const p = dialog(`<h3>ℹ️ ${esc(it.name)}</h3><div id="infoBody" class="muted">${it.type === 'file' ? '' : 'Adding up folder size…'}</div>
    <div class="acts"><button class="btn" data-v="no">Close</button></div>`);
  let j; try { j = await api('info', { path: it.path }, 'GET'); } catch (e) { $('#infoBody').textContent = e.message; return p; }
  const row = (k, v) => `<tr><td class="muted" style="padding:4px 12px 4px 0">${k}</td><td><b>${v}</b></td></tr>`;
  let h = '<table>';
  h += row('Size', fmtSize(j.size) + (j.size >= 1024 ? ` <span class="muted">(${Math.round(j.size).toLocaleString()} bytes)</span>` : '') + (j.partial ? ' (so far)' : ''));
  if (j.type !== 'file') h += row('Contains', j.files.toLocaleString() + ' files, ' + j.folders.toLocaleString() + ' folders');
  if (j.type === 'drive') h += row('Disk', fmtSize(j.free) + ' free of ' + fmtSize(j.total));
  if (j.width) h += row('Dimensions', j.width + ' × ' + j.height);
  if (j.mime) h += row('Type', esc(j.mime));
  h += row('Modified', fmtDate(j.mtime)) + row('Location', '/' + esc(j.path)) + '</table>';
  $('#infoBody').innerHTML = h; $('#infoBody').classList.remove('muted');
  return p;
}

// ---------- viewer ----------
let vIndex = -1;
let vList = [];   // what the viewer steps through: the folder's files, or the photos on the Photos page
function open(it) {
  if (it.type !== 'file') return go(it.path);
  vList = items;
  vIndex = items.indexOf(it);
  showViewer();
}
async function showViewer() {
  const it = vList[vIndex];
  $('#viewer').classList.remove('hidden');
  $('#vName').textContent = it.name;
  $('#vBody').innerHTML = '<div style="color:#fff">Loading…</div>';
  const j = await api('link', { path: it.path }, 'GET');
  const url = j.url + '&inline=1';
  $('#vDl').href = j.url; $('#vDl').setAttribute('download', '');
  const e = it.name.split('.').pop().toLowerCase();
  if (e === 'insv' || e === 'insp') return view360(it);   // Insta360: the 360° player
  let h;
  if (it.kind === 'image' && it.thumb) h = `<img src="${esc(it.thumb)}&size=1600" onerror="this.onerror=null;this.src='${esc(url)}'">
      <a class="btn" style="position:absolute;right:20px;bottom:20px" href="${esc(url)}" target="_blank">🔍 Original (${fmtSize(it.size)})</a>`;
  else if (it.kind === 'image' && !['heic','heif'].includes(e)) h = `<img src="${esc(url)}">`;
  else if (it.kind === 'video' || ['mp3','m4a','wav','ogg'].includes(e)) h = `<video src="${esc(url)}" controls autoplay playsinline></video>`;
  else if (e === 'pdf') h = `<iframe src="${esc(url)}"></iframe>`;
  else if (['txt','log','md','csv','json'].includes(e) && it.size < 2e6) {
    const t = await (await fetch(url)).text(); h = `<pre>${esc(t)}</pre>`;
  } else h = `<div style="color:#fff;text-align:center">No preview for this file.<br><br><a class="btn primary" href="${esc(j.url)}" download>⬇ Download (${fmtSize(it.size)})</a></div>`;
  $('#vBody').innerHTML = h;
}
function stepViewer(d) {
  let i = vIndex;
  do { i += d; } while (i >= 0 && i < vList.length && vList[i].type !== 'file');
  if (i >= 0 && i < vList.length) { vIndex = i; showViewer(); }
  // Photos page: near the end → load more
  if (vList === PH.items && vIndex > PH.items.length - 5) phMore();
}
function closeViewer() { $('#viewer').classList.add('hidden'); $('#vBody').innerHTML = ''; }
$('#vClose').onclick = closeViewer;
$('#vPrev').onclick = () => stepViewer(-1);
$('#vNext').onclick = () => stepViewer(1);
$('#vShare').onclick = () => share(vList[vIndex].path);
document.addEventListener('keydown', (e) => {
  if ($('#viewer').classList.contains('hidden')) return;
  if (e.key === 'Escape') closeViewer();
  if (e.key === 'ArrowLeft') stepViewer(-1);
  if (e.key === 'ArrowRight') stepViewer(1);
});

// ---------- live server load while transferring ----------
let lsTimer = null, busyN = 0, bytesWin = [];
let sess = { start: 0, bytes: 0 }, statTimer = null, stopAction = null, upStopped = false;
const upXhrs = new Set();
// cancel one upload: waiting -> removed from the queue; running -> stopped (the part already sent is discarded later)
function cancelJob(job) {
  const i = queue.indexOf(job);
  if (i >= 0) queue.splice(i, 1);
  if (job.xhr) { job.cancelled = true; job.xhr.abort(); }
  if (job.el.classList.contains('done') || job.el.classList.contains('bad') || i >= 0 || job.cancelled) {
    job.el.remove(); updateUpTitle(); showStats();
    if (!$('#upList').children.length && !active) $('#upPanel').classList.add('hidden');
  }
}
async function stopTransfers() {
  if (stopAction) { try { await stopAction(); toast('Stopping… files already copied are kept'); } catch (e) {} }
  if (queue.length || active) {
    upStopped = true;
    queue.splice(0).forEach(j => { j.el.classList.add('bad'); j.el.querySelector('.st').textContent = 'Stopped'; });
    upXhrs.forEach(x => x.abort());
    toast('Uploads stopped');
  }
}
const runningJobs = new Set();
function fmtDur(ms) { const s = Math.max(0, Math.round(ms / 1000)), h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), x = s % 60; return h ? `${h}h ${m}m` : m ? `${m}m ${x}s` : `${x}s`; }
function remainingBytes() { let r = 0; queue.forEach(j => r += j.f.size); runningJobs.forEach(j => r += Math.max(0, j.f.size - (j.sent || 0))); return r; }
function showStats() {
  const el = $('#upStats'); if (!el) return;
  const myCopy = stopAction && !sess.bytes ? (window.ACTS || []).find(a => a.mine && (a.kind === 'copy' || a.kind === 'move')) : null;
  if (myCopy) {
    el.className = 'upstats';
    const p = myCopy.total ? Math.round(myCopy.done / myCopy.total * 100) : 0;
    el.innerHTML = `<button class="btn sm danger" id="xferStop" style="margin-left:auto;order:9">■ Stop</button><span><b>${p}%</b> · ${fmtSize(myCopy.done)} of ${fmtSize(myCopy.total)}</span><span><b>${fmtSize(myCopy.speed)}/s</b> speed</span><span><b>${fmtDur(myCopy.elapsed * 1000)}</b> elapsed</span>${myCopy.eta ? `<span><b>~${fmtDur(myCopy.eta * 1000)}</b> left</span>` : ''}`;
    $('#xferStop').onclick = stopTransfers; return;
  }
  const sp = speed(), el2 = Date.now() - sess.start, rem = remainingBytes();
  if (!sess.bytes && !rem && !stopAction) { el.className = 'upstats hidden'; return; }
  el.className = 'upstats';
  el.innerHTML = `<button class="btn sm danger" id="xferStop" style="margin-left:auto;order:9">■ Stop</button><span><b>${fmtSize(Math.round(sp))}/s</b> speed</span><span><b>${fmtSize(sess.bytes)}</b> sent</span><span><b>${fmtDur(el2)}</b> elapsed</span>` +
    (rem > 0 && sp > 0 ? `<span><b>~${fmtDur(rem / sp * 1000)}</b> left</span>` : '');
  $('#xferStop').onclick = stopTransfers;
}
function busyStart(label) {
  if (busyN === 0) { upStopped = false; }
  if (busyN === 0) { sess = { start: Date.now(), bytes: 0 }; clearInterval(statTimer); statTimer = setInterval(showStats, 1000); showStats(); }
  busyN++;
  $('#upPanel').classList.remove('hidden');
  $('#loadStrip').classList.remove('hidden');
  if (label) $('#upTitle').textContent = label;
  if (!lsTimer) { pollLoad(); lsTimer = setInterval(pollLoad, 3000); }
}
function busyEnd() {
  busyN = Math.max(0, busyN - 1);
  if (busyN) return;
  clearInterval(lsTimer); lsTimer = null; bytesWin = [];
  clearInterval(statTimer); statTimer = null;
  const took = Date.now() - sess.start;
  if (sess.bytes > 0 && $('#upStats')) {
    $('#upStats').className = 'upstats done';
    $('#upStats').innerHTML = `<span>✓ <b>${fmtSize(sess.bytes)}</b> in <b>${fmtDur(took)}</b></span><span>average <b>${fmtSize(Math.round(sess.bytes / Math.max(1, took / 1000)))}/s</b></span>`;
  }
  $('#loadStrip').classList.add('hidden');
  updateUpTitle();
  if (!$('#upList').children.length) $('#upPanel').classList.add('hidden');
}
async function busy(label, fn) { busyStart(label); try { return await fn(); } finally { busyEnd(); } }
function addBytes(n) {
  const now = Date.now(); bytesWin.push([now, n]); sess.bytes += n;
  bytesWin = bytesWin.filter(x => now - x[0] < 3000);
}
function speed() {
  if (!bytesWin.length) return 0;
  const span = Math.max(500, Date.now() - bytesWin[0][0]);
  return bytesWin.reduce((a, x) => a + x[1], 0) * 1000 / span;
}
// what is normal for THIS processor (the server says: Ryzen 5000 laptop / mini-PC chips are rated to 95 °C)
let TLIM = { max: 95, warm: 75, hot: 90 };
function setTLim(t) { if (t && t.max) TLIM = t; }
function tWord(t) {
  if (t === null || t === undefined) return 'no sensor';
  return t >= TLIM.max ? '🔥 At the limit — it slows itself down' : t >= TLIM.hot ? 'Hot — normal at full load' : t >= TLIM.warm ? 'Warm — busy' : 'Cool';
}
function tBar(t) { const p = t === null ? 0 : Math.min(100, Math.round(t / TLIM.max * 100)); return `<div class="meter ${t >= TLIM.max ? 'bad' : t >= TLIM.hot ? 'warn' : ''}"><i style="width:${p}%"></i></div>`; }
// ---- what is using the processor / memory (click the CPU or Memory card)
$('#cards').addEventListener('click', (e) => { const c = e.target.closest('[data-top]'); if (c) showTop(c.dataset.top); });
async function showTop(by) {
  let timer, sort = by || 'cpu';
  const draw = async () => {
    const box = document.getElementById('topList'); if (!box) { clearInterval(timer); return; }
    let j; try { j = await api('top', null, 'GET'); } catch (e) { box.innerHTML = `<p class="muted">${esc(e.message)}</p>`; return; }
    const apps = j.apps.slice().sort((a, b) => sort === 'mem' ? b.mem - a.mem : b.cpu - a.cpu || b.mem - a.mem).slice(0, 15);
    const maxMem = Math.max(1, ...apps.map(a => a.mem));
    box.innerHTML = apps.map(a => `<div class="tp"><div class="tph"><b>${esc(a.name)}</b><span>${a.cpu.toFixed(1)}% CPU · ${fmtSize(a.mem)}${a.n > 1 ? ` · ${a.n} parts` : ''}</span></div>
      <div class="meter ${a.cpu >= 50 ? 'bad' : a.cpu >= 20 ? 'warn' : ''}"><i style="width:${sort === 'mem' ? Math.round(a.mem / maxMem * 100) : Math.min(100, a.cpu)}%"></i></div>
      ${a.top.length ? `<details><summary class="muted small">details</summary>${a.top.map(t => `<div class="small mono">${t.pid} · ${esc(t.user)} · ${t.cpu}% · ${esc(t.cmd)}</div>`).join('')}</details>` : ''}</div>`).join('')
      + `<p class="muted small">% of the whole processor (${j.cores} threads) · refreshes every 3 s</p>`;
  };
  dialog(`<h3>What is using the ${sort === 'mem' ? 'memory' : 'processor'}</h3>
    <div class="phkinds" style="background:var(--card);margin-bottom:10px"><button data-ts="cpu" class="${sort === 'cpu' ? 'on' : ''}">By CPU</button><button data-ts="mem" class="${sort === 'mem' ? 'on' : ''}">By memory</button></div>
    <div id="topList" class="toplist"><p class="muted">Measuring for a second…</p></div>
    <div class="acts"><button class="btn" data-v="no">Close</button></div>`, { init: () => {
      $('#dlgCard').querySelectorAll('[data-ts]').forEach(b => b.onclick = () => { sort = b.dataset.ts; $('#dlgCard').querySelectorAll('[data-ts]').forEach(x => x.classList.toggle('on', x === b)); draw(); });
    } }).then(() => clearInterval(timer));
  draw(); timer = setInterval(draw, 3000);
}
async function pollLoad() {
  let j; try { j = await api('load', null, 'GET'); } catch (e) { return; }
  setTLim(j.tlim);
  const m = (lbl, v, unit, max) => `<div>${lbl} <b>${v === null ? '–' : v + unit}</b>${bar(v === null ? 0 : Math.min(100, Math.round(v / max * 100)))}</div>`;
  const sp = speed();
  $('#loadStrip').innerHTML = m('CPU', j.cpu, '%', 100) + m('RAM', j.mem, '%', 100) + m('Temp', j.temp, '°C', TLIM.max) +
    (sp > 0 ? `<span class="spd">${fmtSize(Math.round(sp))}/s</span>` : '');
}

// ---------- duplicate-safe upload: same content already on the cloud? skip ----------
async function fingerprint(f) {
  if (!(window.crypto && crypto.subtle)) return null; // needs https
  const headLen = Math.min(65536, f.size), tailLen = Math.min(65536, f.size - headLen);
  const head = await f.slice(0, headLen).arrayBuffer();
  const tail = tailLen > 0 ? await f.slice(f.size - tailLen).arrayBuffer() : new ArrayBuffer(0);
  const both = new Uint8Array(headLen + tailLen); both.set(new Uint8Array(head), 0); both.set(new Uint8Array(tail), headLen);
  const h = await crypto.subtle.digest('SHA-1', both);
  return f.size + '-' + [...new Uint8Array(h)].map(b => b.toString(16).padStart(2, '0')).join('');
}

// ---------- uploads (resumable, 3 at a time) ----------
const queue = []; let active = 0; const MAX_PAR = 3;
function fileId(f, rel) {
  const s = rel + '|' + f.size + '|' + f.lastModified; let h1 = 0x811c9dc5, h2 = 0;
  for (let i = 0; i < s.length; i++) { h1 = Math.imul(h1 ^ s.charCodeAt(i), 16777619); h2 = (h2 * 31 + s.charCodeAt(i)) | 0; }
  return 'w' + (h1 >>> 0).toString(36) + (h2 >>> 0).toString(36);
}
function addUploads(files, baseDir) {
  for (const f of files) {
    const relDir = f.webkitRelativePath ? f.webkitRelativePath.split('/').slice(0, -1).join('/') : (f._rel || '');
    const dir = [baseDir, relDir].filter(Boolean).join('/');
    const el = document.createElement('div'); el.className = 'up';
    el.innerHTML = `<div class="n"><b>${esc(f.name)}</b><span class="st">Waiting</span><button class="upx" title="Cancel this upload">✕</button></div><div class="pb"><i></i></div>`;
    $('#upList').prepend(el);
    const job = { f, dir, el, id: fileId(f, dir) };
    queue.push(job);
    el.querySelector('.upx').onclick = () => cancelJob(job);
  }
  $('#upPanel').classList.remove('hidden');
  pump();
}
let upBusy = false;
function pump() {
  if (!upBusy && (queue.length || active)) { upBusy = true; busyStart(); }
  updateUpTitle();
  while (active < MAX_PAR && queue.length) {
    active++; const job = queue.shift(); runningJobs.add(job);
    runUpload(job).finally(() => {
      active--; runningJobs.delete(job); pump();
      if (!active && !queue.length) { load(); if (upBusy) { upBusy = false; busyEnd(); } }
    });
  }
}
function updateUpTitle() {
  const left = queue.length + active;
  $('#upTitle').textContent = left ? 'Uploading ' + left + ' file(s)…' : 'Uploads complete';
}
function sendChunk(job, offset, blob) {
  return new Promise((resolve, reject) => {
    const fd = new FormData();
    fd.append('path', job.dir); fd.append('name', job.f.name); fd.append('id', job.id);
    fd.append('offset', offset); fd.append('size', job.f.size); fd.append('mkdirs', '1');
    fd.append('mtime', Math.floor(job.f.lastModified / 1000));
    fd.append('file', blob, 'chunk');
    const x = new XMLHttpRequest();
    x.open('POST', API + '?action=upload'); upXhrs.add(x); job.xhr = x;
    x.onloadend = () => upXhrs.delete(x);
    x.onabort = () => { const er = new Error('Stopped'); er.status = -1; reject(er); };
    x.setRequestHeader('Authorization', 'Bearer ' + token);
    let sent = 0;
    x.upload.onprogress = (e) => { addBytes(e.loaded - sent); sent = e.loaded; setProg(job, offset + e.loaded); };
    x.onload = () => { let j = {}; try { j = JSON.parse(x.responseText); } catch (e) {}
      if (x.status === 200) resolve(j); else { const er = new Error(j.error || 'HTTP ' + x.status); er.status = x.status; er.data = j; reject(er); } };
    x.onerror = () => reject(new Error('Network error'));
    x.send(fd);
  });
}
function setProg(job, done) {
  job.sent = done;
  const p = job.f.size ? Math.min(100, done / job.f.size * 100) : 100;
  job.el.querySelector('i').style.width = p + '%';
  job.el.querySelector('.st').textContent = Math.floor(p) + '%';
}
async function runUpload(job) {
  const st = job.el.querySelector('.st');
  let offset = 0, tries = 0;
  // Skip files whose exact content is already on the cloud (anywhere)
  try {
    st.textContent = 'Checking…';
    const fp = await fingerprint(job.f);
    if (fp) {
      const r = await api('exists_fp', { fps: [fp] });
      if (r.found && r.found[fp]) {
        job.el.classList.add('done'); setProg(job, job.f.size);
        st.textContent = 'Already on cloud'; st.title = '/' + r.found[fp];
        return;
      }
    }
  } catch (e) {}
  try { offset = (await api('upload_status', { id: job.id }, 'GET')).received || 0; } catch (e) {}
  if (offset > job.f.size) offset = 0;
  while (true) {
    try {
      const end = Math.min(job.f.size, offset + chunk);
      const j = await sendChunk(job, offset, job.f.slice(offset, end));
      tries = 0;
      if (j.done) { job.el.classList.add('done'); setProg(job, job.f.size); st.textContent = j.skipped ? 'Already there' : '✓ Done'; return; }
      offset = j.received;
    } catch (e) {
      if (e.status === 409 && e.data && typeof e.data.received === 'number') { offset = e.data.received; continue; }
      if (e.status === -1 || upStopped || job.cancelled) { st.textContent = 'Stopped'; job.el.classList.add('bad'); return; }
      if (e.status === 401) { st.textContent = 'Signed out'; job.el.classList.add('bad'); return; }
      if (++tries > 6) {
        job.el.classList.add('bad'); st.innerHTML = '<a href="#" class="retry">Retry</a>';
        st.querySelector('.retry').onclick = (ev) => { ev.preventDefault(); job.el.classList.remove('bad'); queue.push(job); pump(); };
        return;
      }
      st.textContent = 'Retrying…';
      await new Promise(r => setTimeout(r, Math.min(30000, 1000 * Math.pow(2, tries))));
    }
  }
}
$('#fileInput').onchange = (e) => { if (cwd) upRemember(cwd); addUploads([...e.target.files], cwd); e.target.value = ''; };
$('#dirInput').onchange = (e) => { addUploads([...e.target.files], cwd); e.target.value = ''; };
$('#upClose').onclick = () => { if (!active && !queue.length) { $('#upPanel').classList.add('hidden'); $('#upList').innerHTML = ''; } else $('#upPanel').classList.add('hidden'); };
window.addEventListener('beforeunload', (e) => { if (active || queue.length) { e.preventDefault(); e.returnValue = ''; } });

// drag & drop (files and folders)
let dragN = 0;
document.addEventListener('dragenter', (e) => { if (token && e.dataTransfer.types.includes('Files')) { dragN++; $('#drop').classList.remove('hidden'); } });
document.addEventListener('dragleave', () => { if (--dragN <= 0) { dragN = 0; $('#drop').classList.add('hidden'); } });
document.addEventListener('dragover', (e) => e.preventDefault());
document.addEventListener('drop', async (e) => {
  e.preventDefault(); dragN = 0; $('#drop').classList.add('hidden');
  if (!token) return;
  if (!cwd) return toast('Open a drive first, then drop files');
  const entries = [...e.dataTransfer.items].map(i => i.webkitGetAsEntry && i.webkitGetAsEntry()).filter(Boolean);
  if (!entries.length) return addUploads([...e.dataTransfer.files], cwd);
  const files = [];
  const walk = (en, path) => new Promise((res) => {
    if (en.isFile) en.file(f => { f._rel = path; files.push(f); res(); }, res);
    else { const r = en.createReader(); const all = [];
      const read = () => r.readEntries(async (b) => { if (!b.length) { for (const c of all) await walk(c, (path ? path + '/' : '') + en.name); res(); } else { all.push(...b); read(); } }, res);
      read(); }
  });
  for (const en of entries) await walk(en, '');
  addUploads(files, cwd);
});

// ---------- top bar ----------
$('#newFolderBtn').onclick = async () => {
  const n = await ask('New folder', '', 'Create'); if (!n) return;
  try { await api('mkdir', { path: cwd, name: n }); load(); } catch (e) { toast(e.message); }
};
$('#viewBtn').onclick = () => { grid = !grid; localStorage.setItem('pc_grid', grid ? '1' : '0'); render(); };
$('#homeBtn').onclick = () => go('');
let sT;
$('#search').oninput = (e) => { clearTimeout(sT); sT = setTimeout(() => { searchQ = e.target.value.trim(); load(); }, 350); };
$('#menuBtn').onclick = (e) => { e.stopPropagation(); $('#menu').classList.toggle('hidden'); };
document.addEventListener('click', () => $('#menu').classList.add('hidden'));
function closePanels() { document.querySelectorAll('.panel:not(.hidden) .phead .btn').forEach(b => b.click()); }
function setNav(n) { document.querySelectorAll('.nav-i').forEach(b => b.classList.toggle('active', b.dataset.nav === n)); }
function closeSide() { $('#side').classList.remove('open'); $('#scrim').classList.add('hidden'); }
$('#sideBtn').onclick = () => { $('#side').classList.add('open'); $('#scrim').classList.remove('hidden'); };
$('#scrim').onclick = closeSide;
// Tools / Settings groups open and close (remembered)
function grpSet(g, open) {
  document.querySelectorAll(`[data-grp="${g}"]`).forEach(x => x.classList.toggle('open', open));
  document.querySelectorAll(`[data-of="${g}"]`).forEach(x => x.classList.toggle('open', open));
  try { localStorage.setItem('pc_grp_' + g, open ? '1' : '0'); } catch (e) {}
}
['tools', 'copy', 'set'].forEach(g => grpSet(g, localStorage.getItem('pc_grp_' + g) === '1'));
$('#side').addEventListener('click', (e) => {
  const g = e.target.closest('[data-grp]'); if (!g) return;
  e.stopPropagation(); grpSet(g.dataset.grp, !g.classList.contains('open'));
}, true);
$('#side').onclick = async (e) => {
  const b = e.target.closest('[data-m],[data-nav]'); if (!b) return;
  closeSide();
  if (b.dataset.nav === 'files') { closePanels(); go(''); return; }
  if (b.dataset.m) { if (!['password', 'logout', 'shares'].includes(b.dataset.m)) closePanels(); runMenu(b.dataset.m); if (b.dataset.nav) setNav(b.dataset.nav); }
};
$('#menu').onclick = (e) => { const b = e.target.closest('[data-m]'); if (b) { closePanels(); runMenu(b.dataset.m); } };
async function runMenu(m) {
  if (m === 'logout') logout();
  if (m === 'password') changePassword();
  if (m === 'shares') manageShares();
  if (m === 'server') openServer();
  if (m === 'tv') openTV();
  if (m === 'dups') openDups(cwd);
  if (m === 'gdrive') openGDrive();
  if (m === 'perf') openPerf();
  if (m === 'photos') openPhotos();
  if (m === 'upload') sideUpload();
  if (m === 'compare') toolCompare();
  if (m === 'cp-sd' || m === 'cp-clone' || m === 'cp-any') toolCopy(m);
  if (m === 'apps') appsDialog();
  if (m.startsWith('srv-')) {
    const t = m.slice(4);
    openServer(t === 'jellyfin' ? 'overview' : t);
    if (t === 'jellyfin') setTimeout(() => { const c = $('#jfCard'); if (c) c.scrollIntoView({ behavior: 'smooth' }); }, 400);
  }
}
// ---- Upload: a default place (the last one used), change it if needed, then Files / Photos / Videos / a folder
const UP_REC = 'pc_upRecent';
function upRecent() { try { return JSON.parse(localStorage.getItem(UP_REC) || '[]'); } catch (e) { return []; } }
function upRemember(p) { const r = [p, ...upRecent().filter(x => x !== p)].slice(0, 6); localStorage.setItem(UP_REC, JSON.stringify(r)); }
function upDefault() {
  const r = upRecent(); if (r.length) return r[0];
  if (cwd) return cwd;
  const d = (ME.drives || []).find(x => x.backup && !x.usb) || (ME.drives || []).find(x => !x.usb);
  return d ? d.name + '/Uploads' : '';
}
// pick the files straight away (inside the click, so the browser allows it), upload into dest, then open that folder
function upPick(kind, dest) {
  if (!dest) return toast('Choose where to upload first');
  const inp = document.createElement('input'); inp.type = 'file'; inp.multiple = true; inp.hidden = true;
  if (kind === 'photo') inp.accept = 'image/*';
  if (kind === 'video') inp.accept = 'video/*';
  if (kind === 'folder') inp.webkitdirectory = true;
  inp.onchange = () => {
    const files = [...inp.files]; inp.remove();
    if (!files.length) return;
    upRemember(dest);
    addUploads(files, dest);
    closePanels();
    // open that folder (made if it is new, e.g. Main/Uploads)
    const parts = dest.split('/'), name = parts.pop();
    api('mkdir', { path: parts.join('/'), name }).catch(() => {}).finally(() => go(dest));
  };
  document.body.appendChild(inp); inp.click();
}
async function sideUpload(dest) {
  dest = dest || upDefault();
  const rec = upRecent().filter(x => x !== dest).slice(0, 5);
  const r = await dialog(`<h3>Upload</h3>
    <div class="updest"><span class="muted small">To</span><b>/${esc(dest || '…')}</b><button class="btn sm" data-u="chg">Change</button></div>
    ${rec.length ? `<div class="uprec"><span class="muted small">Last used</span>${rec.map(p => `<button class="chip" data-r="${esc(p)}">📁 ${esc(p.split('/').pop())}<small>/${esc(p)}</small></button>`).join('')}</div>` : ''}
    <div class="upkinds">
      <button data-k="file"><span>📄</span>Files</button><button data-k="photo"><span>🖼️</span>Photos</button>
      <button data-k="video"><span>🎬</span>Videos</button><button data-k="folder"><span>📁</span>A whole folder</button></div>
    <div class="acts"><button class="btn" data-v="no">Cancel</button></div>`, { init: (close) => {
      $('#dlgCard').querySelectorAll('[data-k]').forEach(b => b.onclick = () => { close(null); upPick(b.dataset.k, dest); });
      $('#dlgCard').querySelectorAll('[data-r]').forEach(b => b.onclick = () => close('r:' + b.dataset.r));
      $('#dlgCard').querySelector('[data-u=chg]').onclick = () => close('chg');
    } });
  if (r === 'chg') { const d = await pickFolder('Upload into…', dest || ''); return sideUpload(d || dest); }
  if (r && r.startsWith('r:')) return sideUpload(r.slice(2));
}
// ---- Drive compare: two folders → counts, what is missing, copy the missing ones
// two boxes side by side (one above the other on a narrow screen); click a box to choose its drive or folder
async function toolCompare() {
  let a = '', b = '';
  try { a = localStorage.getItem('pc_cmpA') || ''; b = localStorage.getItem('pc_cmpB') || ''; } catch (e) {}
  for (;;) {
    const slot = (v, k, label) => `<button type="button" class="cmpslot${v ? ' set' : ''}" data-u="${k}"><span class="muted small">${label}</span>
      <span class="ic">${v ? (v.includes('/') ? '📁' : '🖴') : '＋'}</span><b>${v ? esc(v.split('/').pop()) : 'Click to choose a drive or folder'}</b>
      ${v ? `<span class="muted small">/${esc(v)}</span><span class="small chg">Click to change</span>` : ''}</button>`;
    const same = a && b && a === b;
    const r = await dialog(`<h3>Drive compare</h3>
      <div class="cmpsetup">${slot(a, 'a', 'Compare this')}<button type="button" class="btn cmpswap" data-u="swap" title="Swap" ${a || b ? '' : 'disabled'}>⇄</button>${slot(b, 'b', 'With this')}</div>
      ${same ? '<p class="bad small">Pick two different folders</p>' : ''}
      <p class="muted small">Shows what each has, which files are already in the second one and which are missing, and lets you copy the missing ones. Nothing is deleted.</p>
      <div class="acts"><button class="btn" data-v="no">Close</button><button class="btn primary" data-u="go" ${a && b && !same ? '' : 'disabled'}>Compare</button></div>`,
      { init: close => $('#dlgCard').querySelectorAll('[data-u]').forEach(x => x.onclick = () => close(x.dataset.u)) });
    if (r === 'a' || r === 'b') { const v = await pickFolder(r === 'a' ? 'Compare — this drive or folder' : '…with this drive or folder', r === 'a' ? a : b); if (v) { if (r === 'a') a = v; else b = v; } }
    else if (r === 'swap') { const t = a; a = b; b = t; }
    else if (r === 'go') break;
    else return;
    try { localStorage.setItem('pc_cmpA', a); localStorage.setItem('pc_cmpB', b); } catch (e) {}
  }
  let timer;
  const draw = async () => {
    const box = document.getElementById('cmpBox'); if (!box) return clearInterval(timer);
    let j; try { j = await api('props', { path: a, compare: b }, 'GET'); } catch (e) { box.innerHTML = `<p class="bad">${esc(e.message)}</p>`; return clearInterval(timer); }
    const p = j.props || {}, c = p.cmp;
    if (p.running) { box.innerHTML = `<p class="muted"><span class="spin"></span> ${esc(p.phase || 'Counting…')}</p>`; return; }
    clearInterval(timer);
    if (p.cmpError) { box.innerHTML = `<p class="bad">${esc(p.cmpError)}</p>`; return; }
    box.innerHTML = `<p><b>/${esc(a)}</b>: ${(p.files || 0).toLocaleString()} files · ${fmtSize(p.bytes || 0)} — ${(p.photos || 0).toLocaleString()} pictures, ${(p.videos || 0).toLocaleString()} videos, ${(p.others || 0).toLocaleString()} other</p>
      <div class="cmpbig"><div class="ok"><b>${(c.there || 0).toLocaleString()}</b>already in /${esc(b)}</div><div class="${c.missing ? 'miss' : 'ok'}"><b>${(c.missing || 0).toLocaleString()}</b>still to copy · ${fmtSize(c.mbytes || 0)}</div></div>
      ${c.missing ? `<p class="small muted">${c.mphotos} pictures · ${c.mvideos} videos · ${c.mothers} other</p>
        <div class="small">${Object.entries(c.byFolder || {}).slice(0, 8).map(([f, n]) => `📁 ${esc(f)} — ${n}`).join('<br>')}</div>
        <button class="btn primary" id="cmpCopy" style="margin-top:10px">Copy the ${c.missing.toLocaleString()} missing files to /${esc(b)}</button>` : '<p><b>✓ Everything is already there.</b></p>'}
      <p class="small muted">A file counts as there when /${esc(b)} has one with the same name and size (in any folder).</p>`;
    const cb = document.getElementById('cmpCopy');
    if (cb) cb.onclick = async () => {
      if (!await confirmBox('Copy the missing files?', `From /${esc(a)} to /${esc(b)}. Folders are kept, files already there are skipped, nothing is deleted. It runs on the server.`, 'Copy')) return;
      try { await api('d2d_start', { from: a, to: b, both: '0' }); toast('Copying on the server — see "running" at the top'); } catch (e) { toast(e.message); }
    };
  };
  dialog(`<h3>Compare</h3><p class="muted small">/${esc(a)} ⇄ /${esc(b)}</p><div id="cmpBox"><p class="muted">Counting…</p></div><div class="acts"><button class="btn" data-v="no">Close</button></div>`).then(() => clearInterval(timer));
  draw(); timer = setInterval(draw, 2500);
}
// ---- Copy / Backup
async function toolCopy(kind) {
  let from;
  if (kind === 'cp-sd') {
    // a card / camera plugged into the SERVER (orange USB drives)
    const usb = (ME.drives || []).filter(d => d.usb);
    if (!usb.length) return toast('No card or camera is plugged into the server. Plug it in, wait 10 seconds, try again.');
    const pick = usb.length === 1 ? usb[0].name : await dialog(`<h3>Copy from which card?</h3>${usb.map(d => `<button class="btn" style="width:100%;margin:4px 0" data-u="${esc(d.name)}">${esc(d.name)}</button>`).join('')}<div class="acts"><button class="btn" data-v="no">Cancel</button></div>`,
      { init: (close) => $('#dlgCard').querySelectorAll('[data-u]').forEach(x => x.onclick = () => close(x.dataset.u)) });
    if (!pick) return;
    const to = await pickFolder(`Copy the photos & videos of ${pick} to…`); if (!to) return;
    if (!await confirmBox('Copy the card?', `Photos and videos of <b>${esc(pick)}</b> go to <b>/${esc(to)}</b>, sorted by the month they were taken. Ones already there are skipped. Nothing is deleted from the card.`, 'Copy')) return;
    try { await api('usb_import', { name: pick, target: to, layout: 'camera', all: '0' }); toast('Copying on the server — see "running" at the top'); } catch (e) { toast(e.message); }
    return;
  }
  from = await pickFolder(kind === 'cp-clone' ? 'Clone — which drive?' : 'Copy from…'); if (!from) return;
  const to = await pickFolder(kind === 'cp-clone' ? `Clone /${from} into…` : `Copy /${from} to…`); if (!to) return;
  if (to === from || to.startsWith(from + '/')) return toast('The target cannot be inside the source');
  if (!await confirmBox(kind === 'cp-clone' ? 'Clone the drive?' : 'Copy?', `Everything in <b>/${esc(from)}</b> is copied to <b>/${esc(to)}</b>, with the same folders. Files already there are skipped. Nothing is deleted on either side. It runs on the server — you can close this page.`, 'Start')) return;
  try { await api('d2d_start', { from, to, both: '0' }); toast('Copying on the server — see "running" at the top'); } catch (e) { toast(e.message); }
}
// ---- Apps: the newest versions
function appsDialog() {
  dialog(`<h3>Apps — newest version</h3>
    <a class="btn primary" style="width:100%;margin:6px 0" href="https://github.com/anwar3000/file/releases/latest/download/PiCloud.apk">${svg('phone')} Android app (APK)</a>
    <a class="btn" style="width:100%;margin:6px 0" href="iphone/">${svg('phone')} iPhone backup page</a>
    <p class="muted small">On the Android phone: open the APK → Install / Update. On the iPhone: open the page in Safari → Share → Add to Home Screen.<br>This server runs Pi Cloud v${esc(ME.version || '')}.</p>
    <div class="acts"><button class="btn" data-v="no">Close</button></div>`);
}
async function changePassword() {
  const r = await dialog(`<h3>Change password</h3><input id="pOld" type="password" placeholder="Current password"><input id="pNew" type="password" placeholder="New password (min 6)">
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">Save</button></div>`,
    { value: () => ({ old: $('#pOld').value, new: $('#pNew').value }) });
  if (!r) return;
  try { const j = await api('password', r); token = j.token; localStorage.setItem('pc_token', token); toast('Password changed. Other devices are signed out.'); } catch (e) { toast(e.message); }
}
async function manageShares() {
  const j = await api('share_list', null, 'GET');
  const rows = j.shares.map(s => `<div class="sharerow"><span>/${esc(s.path)}</span><button class="btn sm" data-c="${esc(s.url)}">Copy</button><button class="btn sm danger" data-d="${esc(s.token)}">Remove</button></div>`).join('') || '<p class="muted">No share links yet.</p>';
  await dialog(`<h3>My share links</h3><div>${rows}</div><div class="acts"><button class="btn" data-v="no">Close</button></div>`, { init: (close) => {
    $('#dlgCard').querySelectorAll('[data-c]').forEach(b => b.onclick = () => { copyText(new URL(b.dataset.c, location.href).href); toast('Link copied'); });
    $('#dlgCard').querySelectorAll('[data-d]').forEach(b => b.onclick = async () => {
      const ok = confirm('Remove this share link? People with the link will lose access.');
      if (!ok) return;
      await api('share_delete', { token: b.dataset.d }); b.parentElement.remove(); toast('Link removed');
    });
  } });
}
$('#selBar').onclick = (e) => {
  const sb = e.target.closest('[data-s]'); if (!sb) return; const s = sb.dataset.s;
  const paths = [...selected];
  if (s === 'clear') { selected.clear(); render(); }
  if (s === 'delete') del(paths);
  if (s === 'move' || s === 'copy') moveCopy(paths, s);
  if (s === 'download') paths.forEach((p, i) => setTimeout(() => download(p), i * 400));
  if (s === 'tv') addToTV(paths);
};
window.addEventListener('hashchange', () => { const p = decodeURIComponent(location.hash.slice(1)); if (p !== cwd) go(p); });

// ================= Server dashboard =================
let srvTimer = null;
function pct(a, b) { return b > 0 ? Math.min(100, Math.round(a / b * 100)) : 0; }
function bar(p) { return `<div class="meter ${p >= 90 ? 'bad' : p >= 75 ? 'warn' : ''}"><i style="width:${p}%"></i></div>`; }
function fmtUp(s) { const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60); return (d ? d + 'd ' : '') + h + 'h ' + m + 'm'; }
let srvTabNow = 'overview';
function openServer(tab) {
  $('#server').classList.remove('hidden');
  document.querySelectorAll('.admin-only').forEach(e => e.classList.toggle('hidden', !ME.admin));
  loadStatus(true);
  clearInterval(srvTimer); srvTimer = setInterval(() => loadStatus(false), 5000);
  srvTab(tab || 'overview');
}
function srvTab(t) {
  srvTabNow = t;
  document.querySelectorAll('#srvTabs [data-st]').forEach(b => b.classList.toggle('on', b.dataset.st === t));
  document.querySelectorAll('#server .stab').forEach(d => d.classList.toggle('hidden', d.dataset.tab !== t));
  setNav(t === 'perf' ? 'perf' : 'server');
  clearInterval(perfTimer); perfTimer = null;
  if (t === 'perf') { $('#charts').innerHTML = ''; setRange(perfRange); }
  if (t === 'disks') loadDisks();
  if (t === 'overview' && ME.admin) loadJellyfin();
  if (t === 'network') loadNet();
  if (t === 'users') loadUsers();
  if (t === 'speed') { showSpeedHist(); fillDiskSelect(); }
}
$('#srvTabs').onclick = (e) => { const b = e.target.closest('[data-st]'); if (b) srvTab(b.dataset.st); };
$('#srvBack').onclick = () => { $('#server').classList.add('hidden'); clearInterval(srvTimer); clearInterval(perfTimer); perfTimer = null; load(); };
async function loadStatus(full) {
  let st;
  try { st = await api('status', null, 'GET'); } catch (e) { toast(e.message); return; }
  $('#srvHost').textContent = st.host;
  const memP = pct(st.mem.used, st.mem.total);
  const loadP = Math.round(st.load[0] / st.cores * 100);
  const t = st.temp; setTLim(st.tlim);
  $('#cards').innerHTML = `
    <div class="cardx tap" data-top="cpu" title="See what is using it"><div class="lbl">CPU ›</div><div class="val">${st.cpu === null ? '–' : st.cpu + '%'}</div>${bar(st.cpu || 0)}<div class="sub">${st.cores} cores</div></div>
    <div class="cardx"><div class="lbl">Load (1 / 5 / 15 min)</div><div class="val">${st.load[0]}</div>${bar(Math.min(100, loadP))}<div class="sub">${st.load.join(' / ')}</div></div>
    <div class="cardx"><div class="lbl">Temperature</div><div class="val">${t === null ? '–' : t + ' °C'}</div>${tBar(t)}<div class="sub">${tWord(t)}${t !== null ? ` · limit ${TLIM.max} °C` : ''}</div></div>
    <div class="cardx tap" data-top="mem" title="See what is using it"><div class="lbl">Memory ›</div><div class="val">${memP}%</div>${bar(memP)}<div class="sub">${fmtSize(st.mem.used)} of ${fmtSize(st.mem.total)}</div></div>
    <div class="cardx"><div class="lbl">Uptime</div><div class="val">${fmtUp(st.uptime)}</div><div class="sub">${esc(st.model)}</div></div>`;
  $('#srvInfo').innerHTML = (st.missing && st.missing.length ? '<div class="card2" style="color:#b45309"><b>⚠ Server check</b><br>' + st.missing.map(esc).join('<br>') + '</div>' : '') + esc(`${st.os} · PHP ${st.php}${st.throttled && st.throttled !== 'throttled=0x0' ? ' · ⚠ Pi power/heat throttling: ' + st.throttled : ''} · Pi Cloud v${ME.version || ''} · refreshes every 5 s`);
  $('#impCard').innerHTML = importCard(st.import);
  if ($('#impStop')) $('#impStop').onclick = async () => { await api('usb_import_stop', null, 'GET'); loadStatus(false); };
  $('#driveList').innerHTML = st.drives.map(d => {
    const used = d.total - d.free, p = pct(used, d.total);
    if (d.usb) return `<div class="drow usb"><div class="t"><div><b>${svg('usb')} ${esc(d.name)}</b><span class="tag usb">USB</span></div>
      <div class="acts"><button class="btn sm usb" data-ui="${esc(d.name)}">${svg('importIc')} Import photos &amp; videos</button>${ME.admin ? `<button class="btn sm" data-uk="${esc(d.name)}">${svg('pin')} Keep as drive</button><button class="btn sm" data-ue="${esc(d.name)}">${svg('eject')} Eject</button>` : ''}</div></div>
      <div class="meta">${fmtSize(used)} used · <b>${fmtSize(d.free)} free</b> of ${fmtSize(d.total)}</div>${bar(p)}</div>`;
    return `<div class="drow"><div class="t"><div><b>${svg('drive')} ${esc(d.name)}</b>${d.backup ? '<span class="tag">📷 photo backup</span>' : ''}${d.ok ? '' : '<span class="tag red">not available</span>'}${d.unmounted ? '<span class="tag red" title="The disk is not mounted. On the server run: sudo mount -a">⚠ disk not mounted</span>' : d.sd ? '<span class="tag red" title="This folder is on the system disk, not on a separate disk">on system disk</span>' : ''}</div>
      ${ME.admin ? `<div class="acts"><button class="btn sm" data-de="${esc(d.name)}">Edit</button><button class="btn sm danger" data-dd="${esc(d.name)}">Remove</button></div>` : ''}</div>
      <div class="meta">${d.ok ? fmtSize(used) + ' used · <b>' + fmtSize(d.free) + ' free</b> of ' + fmtSize(d.total) + ' (' + p + '%)' : 'Disk missing or not writable'}${d.dir ? ' · ' + esc(d.dir) : ''}${d.mount ? ' · disk: ' + esc(d.mount) : ''}</div>
      ${bar(p)}</div>`;
  }).join('');
  const byName = (n) => st.drives.find(d => d.name === n);
  $('#driveList').querySelectorAll('[data-ui]').forEach(b => b.onclick = () => usbImport(byName(b.dataset.ui)));
  $('#driveList').querySelectorAll('[data-uk]').forEach(b => b.onclick = () => usbKeep(byName(b.dataset.uk)));
  $('#driveList').querySelectorAll('[data-ue]').forEach(b => b.onclick = () => usbEject(byName(b.dataset.ue)));
  if (ME.admin && (full || netPending)) loadNet();
  if (ME.admin) {
    $('#driveList').querySelectorAll('[data-de]').forEach(b => b.onclick = () => driveDialog(st.drives.find(d => d.name === b.dataset.de)));
    $('#driveList').querySelectorAll('[data-dd]').forEach(b => b.onclick = () => removeDrive(b.dataset.dd));
    if (full) loadUsers();
  }
  window._drives = st.drives;
}
async function removeDrive(name) {
  const ok = await confirmBox('Remove drive “' + esc(name) + '”?', 'It disappears from Pi Cloud for everyone. <b>Files on the disk are NOT deleted</b> — you can add it back later.', 'Remove', true);
  if (!ok) return;
  try { await api('drive_delete', { name }); toast('Drive removed'); loadStatus(true); } catch (e) { toast(e.message); }
}
$('#addDrive').onclick = () => driveDialog(null);
async function driveDialog(d) {
  let dir = d ? d.dir : '';
  const r = await dialog(`<h3>${d ? 'Edit drive' : 'Add drive'}</h3>
    <input id="dvName" placeholder="Name shown in the app, e.g. USB Disk" value="${esc(d ? d.name : '')}">
    <div class="chk"><input id="dvDir" placeholder="Folder on the Pi, e.g. /mnt/usb/picloud" value="${esc(dir)}" style="flex:1"><button class="btn" id="dvPick">Browse…</button></div>
    <div id="dvBrowse" class="hidden"><div class="muted small" id="dvAt"></div><div class="picker" id="dvList"></div></div>
    <label class="chk"><input type="checkbox" id="dvBk" ${d && d.backup ? 'checked' : ''}> Phone photo &amp; video backup goes to this drive</label>
    <p class="muted small">Tip: pick a folder on a USB disk (under /mnt or /media). A new folder name is created for you.</p>
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">Save</button></div>`,
    { value: () => ({ orig: d ? d.name : '', name: $('#dvName').value.trim(), dir: $('#dvDir').value.trim(), backup: $('#dvBk').checked ? '1' : '0' }),
      init: () => {
        const browse = async (path) => {
          let j; try { j = await api('fs_browse', { path }, 'GET'); } catch (e) { toast(e.message); return; }
          $('#dvBrowse').classList.remove('hidden');
          $('#dvAt').textContent = j.path ? j.path + ' · ' + fmtSize(j.free) + ' free of ' + fmtSize(j.total) + (j.sd ? ' · ⚠ this is the SD card, not the HDD (is the disk mounted?)' : ' · disk: ' + j.mount) : 'Choose a location';
          let h = j.path ? `<div data-p="${esc(j.path.split('/').slice(0, -1).join('/') || '')}">⬆ Up</div><div data-use="${esc(j.path)}"><b>✓ Use this folder</b></div>` : '';
          if (!j.path && j.disks) h += j.disks.filter(x => !x.system).map(x => `<div data-p="${esc(x.mount)}">💽 ${esc(x.mount)} <span class="muted">(${x.fs}, ${fmtSize(x.free)} free of ${fmtSize(x.total)})</span></div>`).join('');
          h += j.dirs.map(x => `<div data-p="${esc(x.path)}">📁 ${esc(x.name)}</div>`).join('');
          if (j.path) h += `<div data-new="1">＋ New folder here…</div>`;
          $('#dvList').innerHTML = h || '<div class="muted">Nothing here</div>';
          $('#dvList').querySelectorAll('[data-p]').forEach(x => x.onclick = () => browse(x.dataset.p));
          $('#dvList').querySelectorAll('[data-use]').forEach(x => x.onclick = () => { $('#dvDir').value = x.dataset.use; $('#dvBrowse').classList.add('hidden'); });
          $('#dvList').querySelectorAll('[data-new]').forEach(x => x.onclick = () => {
            const n = prompt('New folder name', 'picloud'); if (n) { $('#dvDir').value = j.path + '/' + n.replace(/[\/\\]/g, ''); $('#dvBrowse').classList.add('hidden'); }
          });
        };
        $('#dvPick').onclick = () => browse('');
      } });
  if (!r) return;
  try { await api('drive_save', r); toast('Drive saved'); loadStatus(true); } catch (e) { toast(e.message); }
}
async function loadUsers() {
  let j; try { j = await api('users_list', null, 'GET'); } catch (e) { return; }
  $('#userList').innerHTML = j.users.map(u => `<div class="drow"><div class="t"><div><b>👤 ${esc(u.name)}</b>${u.admin ? '<span class="tag green">admin</span>' : ''}</div>
    <div class="acts"><button class="btn sm" data-ue="${esc(u.name)}">Edit</button>${u.name === ME.user ? '' : `<button class="btn sm danger" data-ud="${esc(u.name)}">Delete</button>`}</div></div>
    <div class="meta">Drives: ${u.drives.length ? u.drives.map(esc).join(', ') : 'all'}${u.home ? ' · own folder: /' + esc(u.home) : ''}</div></div>`).join('');
  $('#userList').querySelectorAll('[data-ue]').forEach(b => b.onclick = () => userDialog(j.users.find(u => u.name === b.dataset.ue)));
  $('#userList').querySelectorAll('[data-ud]').forEach(b => b.onclick = async () => {
    const ok = await confirmBox('Delete user “' + esc(b.dataset.ud) + '”?', 'They can no longer sign in. Their files are kept.', 'Delete', true);
    if (!ok) return;
    try { await api('user_delete', { name: b.dataset.ud }); toast('User deleted'); loadUsers(); } catch (e) { toast(e.message); }
  });
}
$('#addUser').onclick = () => userDialog(null);
async function userDialog(u) {
  const drives = window._drives || [];
  const r = await dialog(`<h3>${u ? 'Edit ' + esc(u.name) : 'Add user'}</h3>
    ${u ? '' : '<input id="usName" placeholder="Username" autocomplete="off">'}
    <input id="usPass" type="password" placeholder="${u ? 'New password (leave empty to keep)' : 'Password (min 6)'}" autocomplete="new-password">
    <input id="usHome" placeholder="Own folder (optional, e.g. ${u ? esc(u.name) : 'shafi'})" value="${esc(u ? u.home : '')}">
    <div class="muted small">Drives this user can see (none ticked = all):</div>
    ${drives.map(d => `<label class="chk"><input type="checkbox" class="usDrv" value="${esc(d.name)}" ${u && u.drives.includes(d.name) ? 'checked' : ''}> ${esc(d.name)}</label>`).join('')}
    <label class="chk"><input type="checkbox" id="usAdmin" ${u && u.admin ? 'checked' : ''}> Admin (can manage drives &amp; users)</label>
    <div class="muted small">Their phone's photos in my Photos (needs an own folder):</div>
    <select id="usPhotos"><option value="album" ${!u || (u.photos || 'album') === 'album' ? 'selected' : ''}>As an album with their name (not in my timeline)</option>
      <option value="timeline" ${u && u.photos === 'timeline' ? 'selected' : ''}>Mixed into my timeline</option>
      <option value="hidden" ${u && u.photos === 'hidden' ? 'selected' : ''}>Don't show</option></select>
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">Save</button></div>`,
    { value: () => ({ name: u ? u.name : $('#usName').value.trim(), pass: $('#usPass').value, home: $('#usHome').value.trim(),
        drives: [...document.querySelectorAll('.usDrv:checked')].map(x => x.value), admin: $('#usAdmin').checked ? '1' : '0', photos: $('#usPhotos').value }) });
  if (!r) return;
  try { await api('user_save', r); toast('User saved'); loadUsers(); } catch (e) { toast(e.message); }
}

// ================= TV =================
async function addToTV(paths) {
  const vids = paths.filter(p => { const it = items.find(i => i.path === p); return it && it.kind === 'video'; });
  if (!vids.length) return toast('Select video files to add to TV');
  try { const j = await api('tv_add', { paths: vids }); toast(j.added + ' added to TV (' + j.total + ' on TV)'); selected.clear(); render(); } catch (e) { toast(e.message); }
}
async function openTV() {
  $('#tvp').classList.remove('hidden');
  const base = location.origin + location.pathname.replace(/[^/]*$/, '');
  $('#tvUrl').textContent = base.replace(/^https?:\/\//, '') + 'tv';
  $('#tvM3u').textContent = base + 'api.php?action=tv_m3u&u=' + ME.user + '&p=YOUR-TV-PIN';
  let j; try { j = await api('tv_list', null, 'GET'); } catch (e) { toast(e.message); return; }
  $('#tvPinState').textContent = j.pin ? '✓ PIN is set' : 'not set yet';
  $('#tvList').innerHTML = j.items.length ? j.items.map(it => `<div class="row"><div class="ic"><img loading="lazy" src="${esc(it.thumb)}" onerror="this.replaceWith(document.createTextNode('🎬'))"></div>
      <div class="nm"><b>${esc(it.name)}</b><small>${fmtSize(it.size)} · /${esc(it.path)}</small></div>
      <button class="btn sm danger" data-tr="${esc(it.path)}">Remove</button></div>`).join('')
    : '<p class="muted">No videos on TV yet.</p>';
  $('#tvList').querySelectorAll('[data-tr]').forEach(b => b.onclick = async () => {
    const ok = await confirmBox('Remove from TV?', 'The video is only removed from the TV list — the file stays in Pi Cloud.', 'Remove', true);
    if (!ok) return;
    await api('tv_remove', { paths: [b.dataset.tr] }); openTV();
  });
}
$('#tvBack').onclick = () => $('#tvp').classList.add('hidden');
$('#tvPin').onclick = async () => {
  const pin = await ask('TV PIN (4–8 digits)', '', 'Save');
  if (!pin) return;
  try { await api('tv_pin', { pin }); toast('TV PIN saved. TVs using the old PIN are signed out.'); openTV(); } catch (e) { toast(e.message); }
};

// ================= Duplicate finder =================
let dupDel = new Set(), dupGroups = [], dupPath = '';
async function openDups(path) {
  dupPath = path || '';
  $('#dupp').classList.remove('hidden');
  $('#dupScope').textContent = dupPath ? '/' + dupPath : 'all drives';
  $('#dupBar').classList.add('hidden');
  $('#dupBody').innerHTML = '<p style="text-align:center;padding:40px">⏳ Comparing files… big drives can take a minute.</p>';
  let j;
  try { j = await busy('Scanning for duplicates…', () => api('duplicates', { path: dupPath }, 'GET')); }
  catch (e) { $('#dupBody').innerHTML = '<p>' + esc(e.message) + '</p>'; return; }
  dupGroups = j.groups; dupDel = new Set();
  dupGroups.forEach(g => g.files.slice(1).forEach(f => dupDel.add(f.path))); // keep the oldest copy
  renderDups(j);
}
function renderDups(j) {
  const ok = !dupGroups.length;
  $('#dupBody').innerHTML = `<div class="dupsum ${ok ? 'ok' : ''}"><b style="font-size:18px">${ok ? '✓ No duplicates found' : dupGroups.length + ' files have copies'}</b><br>
      ${ok ? 'Checked ' + j.scanned + ' files' : fmtSize(j.wasted) + ' can be freed · checked ' + j.scanned + ' files'}${j.partial ? '<br>Large drive: showing the first part — run again after deleting.' : ''}</div>
    ${ok ? '' : '<p class="muted small">The oldest copy is kept. Ticked copies will be deleted — click to change.</p>'}` +
    dupGroups.map((g, gi) => `<div class="dupg"><div class="h">${g.files[0].thumb ? `<img src="${esc(g.files[0].thumb)}" onerror="this.replaceWith(Object.assign(document.createElement('div'),{className:'ph'}))">` : '<div class="ph"></div>'}
      <div><b>${esc(g.files[0].name)}</b><div class="muted small">${g.files.length} copies · ${fmtSize(g.size)} each</div></div></div>
      ${g.files.map(f => `<label><input type="checkbox" data-dp="${esc(f.path)}" ${dupDel.has(f.path) ? 'checked' : ''}> <span>/${esc(f.path)}</span> <span class="${dupDel.has(f.path) ? 'd' : 'k'}">${dupDel.has(f.path) ? 'Delete' : 'Keep'}</span></label>`).join('')}</div>`).join('');
  $('#dupBody').querySelectorAll('[data-dp]').forEach(c => c.onchange = () => { c.checked ? dupDel.add(c.dataset.dp) : dupDel.delete(c.dataset.dp); renderDups(j); });
  const bytes = dupGroups.reduce((a, g) => a + g.files.filter(f => dupDel.has(f.path)).length * g.size, 0);
  $('#dupBar').classList.toggle('hidden', !dupDel.size);
  $('#dupDel').textContent = '🗑 Delete ' + dupDel.size + ' selected · ' + fmtSize(bytes);
}
$('#dupBack').onclick = () => { $('#dupp').classList.add('hidden'); $('#dupBar').classList.add('hidden'); load(); };
$('#dupDel').onclick = async () => {
  if (dupGroups.some(g => g.files.every(f => dupDel.has(f.path)))) return toast('Keep at least one copy in every group');
  const paths = [...dupDel];
  const ok = await confirmBox('Delete ' + paths.length + ' duplicate' + (paths.length === 1 ? '' : 's') + '?', 'One copy of every file is kept. Deleted files cannot be recovered.', 'Delete', true);
  if (!ok) return;
  try {
    for (let i = 0; i < paths.length; i += 100) await busy('Deleting duplicates…', () => api('delete', { paths: paths.slice(i, i + 100) }));
    toast('Deleted ' + paths.length + ' duplicates'); openDups(dupPath);
  } catch (e) { toast(e.message); }
};

// ================= Google Drive import =================
let gdTimer = null;
async function openGDrive() {
  $('#gdp').classList.remove('hidden');
  await renderGD();
  clearInterval(gdTimer); gdTimer = setInterval(() => { if (!$('#gdp').classList.contains('hidden')) renderGD(true); }, 3000);
}
$('#gdBack').onclick = () => { $('#gdp').classList.add('hidden'); clearInterval(gdTimer); load(); };
async function renderGD(quiet) {
  let st;
  try { st = await api('gdrive_status', null, 'GET'); }
  catch (e) { if (!quiet) $('#gdBody').innerHTML = `<div class="card2" style="color:var(--danger)"><b>Could not load Google Drive status</b><br>${esc(e.message)}</div>`; return; }
  if (quiet) {
    updateGDProgress(st);
    if ($('#gdStart')) $('#gdStart').disabled = !st.connected || st.running;
    if ($('#gdStop')) $('#gdStop').disabled = !st.running;
    return;
  }
  let drives = [];
  try { drives = (await api('me')).drives || []; } catch (e) {}
  const job = st.job || {};
  const def = job.drive || (drives.find(d => d.backup && !d.sd) || drives.find(d => !d.sd) || drives[0] || {}).name;
  let h = '';
  if (!st.installed) h += `<div class="card2"><b>⚠ rclone is not installed on the server.</b><br>On the Pi run: <code>cd ~/pi-cloud && git pull && sudo bash pi-setup/install.sh</code></div>`;
  h += `<div class="card2"><b>1 · Google account</b><br>`;
  if (st.connected) {
    h += `<p>✅ Connected. <button class="btn sm danger" id="gdDisc">Disconnect</button></p>`;
  } else {
    h += `<p class="muted small">Sign in once. The server downloads your files straight from Google, not through your phone or Cloudflare.</p>
      <ol class="small"><li><button class="btn primary sm" id="gdConnect">Connect Google account</button> <span id="gdLink"></span></li>
      <li>Sign in and allow access. The page then shows <b>"This site can't be reached"</b>. That's expected.</li>
      <li>Copy the <b>whole address</b> from that tab (it starts with <code>http://127.0.0.1:53682/?state=</code>) and paste it here:</li></ol>
      <div class="chk"><input id="gdCode" placeholder="http://127.0.0.1:53682/?state=...&code=..." style="flex:1"><button class="btn primary" id="gdFinish">Finish</button></div>`;
  }
  h += `</div><div class="card2"><b>2 · Copy everything to the server</b>
    <p class="muted small">Copies all of <b>My Drive</b> (Google Docs/Sheets/Slides are saved as Word/Excel/PowerPoint). Nothing is ever deleted here, even if you delete it on Google. Running it again only fetches new or changed files.</p>
    <div class="chk">Drive: <select id="gdDrive">${drives.map(d => `<option ${d.name === def ? 'selected' : ''}>${esc(d.name)}</option>`).join('')}</select>
      Folder: <input id="gdFolder" value="${esc(job.folder || 'Google Drive')}" style="flex:1"></div>
    <label class="chk"><input type="checkbox" id="gdShared" ${job.shared ? 'checked' : ''}> Also copy "Shared with me"</label>
    <label class="chk"><input type="checkbox" id="gdNightly" ${job.nightly ? 'checked' : ''}> Repeat every night at 3:30 (new files only)</label>
    <div id="gdProg"></div>
    <div class="acts" style="justify-content:flex-start;margin-top:8px">
      <button class="btn primary" id="gdStart" ${st.connected && !st.running ? '' : 'disabled'}>▶ Start copy</button>
      <button class="btn danger" id="gdStop" ${st.running ? '' : 'disabled'}>■ Stop</button>
    </div></div>
    <p class="muted small">Google Photos is not part of Google Drive. To bring photos from Google Photos, use Google Takeout and upload the zip files, or keep backing up from the phone.</p>`;
  $('#gdBody').innerHTML = h;
  updateGDProgress(st);
  const c = $('#gdConnect'); if (c) c.onclick = async () => {
    c.disabled = true;
    $('#gdLink').innerHTML = '⏳ Starting Google sign-in on the server (can take ~20 s on a Pi)…';
    try {
      const j = await api('gdrive_auth_start', null, 'GET');
      $('#gdLink').innerHTML = `<a class="btn primary sm" href="${esc(j.url)}" target="_blank" rel="noopener">Open Google sign-in ↗</a>
        <button class="btn sm" id="gdCopyLink">Copy link</button>`;
      $('#gdCopyLink').onclick = () => { copyText(j.url); toast('Link copied — open it in any browser'); };
    } catch (e) {
      $('#gdLink').innerHTML = `<span style="color:var(--danger)">${esc(e.message)}</span>`;
    }
    c.disabled = false;
  };
  const f = $('#gdFinish'); if (f) f.onclick = async () => {
    f.disabled = true; f.textContent = 'Checking…';
    try { await api('gdrive_auth_finish', { code: $('#gdCode').value.trim() }); toast('Google Drive connected'); renderGD(); }
    catch (e) { toast(e.message); $('#gdLink').innerHTML = `<span style="color:var(--danger)">${esc(e.message)}</span>`; f.disabled = false; f.textContent = 'Finish'; }
  };
  const d = $('#gdDisc'); if (d) d.onclick = async () => {
    if (!await confirmBox('Disconnect Google account?', 'Pi Cloud forgets the Google sign-in. <b>Files already copied are kept.</b>', 'Disconnect', true)) return;
    await api('gdrive_disconnect', {}); renderGD();
  };
  $('#gdStart').onclick = async () => {
    try { await api('gdrive_start', { drive: $('#gdDrive').value, folder: $('#gdFolder').value, shared: $('#gdShared').checked ? '1' : '0', nightly: $('#gdNightly').checked ? '1' : '0' }); toast('Copy started'); renderGD(); } catch (e) { toast(e.message); }
  };
  $('#gdStop').onclick = async () => {
    if (!await confirmBox('Stop the copy?', 'Files copied so far are kept. Start again later to continue where it stopped.', 'Stop', true)) return;
    await api('gdrive_stop', {}); renderGD();
  };
  $('#gdNightly').onchange = () => api('gdrive_nightly', { on: $('#gdNightly').checked ? '1' : '0' });
}
function updateGDProgress(st) {
  const el = $('#gdProg'); if (!el) return;
  const s = st.stats, job = st.job || {};
  if (!s && !st.running) { el.innerHTML = job.finished ? `<p class="small">✅ Last copy finished ${new Date(job.finished * 1000).toLocaleString()}</p>` : ''; return; }
  const pb = s && s.totalBytes ? Math.round(s.bytes / s.totalBytes * 100) : 0;
  const eta = s && s.eta ? (s.eta > 3600 ? Math.floor(s.eta / 3600) + 'h ' : '') + Math.floor(s.eta % 3600 / 60) + 'm' : '–';
  el.innerHTML = `<div class="drow" style="margin-top:10px"><div class="t"><b>${st.running ? '⏳ Copying…' : (job.finished ? '✅ Finished' : '⏸ Stopped')}</b><span class="muted small">${s ? fmtSize(s.speed || 0) + '/s · ETA ' + eta : ''}</span></div>
    <div class="meta">${s ? fmtSize(s.bytes) + ' of ' + fmtSize(s.totalBytes) + ' · ' + s.transfers + ' of ' + s.totalTransfers + ' files' + (s.errors ? ' · ⚠ ' + s.errors + ' errors' : '') : 'Starting…'}</div>${bar(pb)}
    ${st.errors && st.errors.length ? '<div class="small" style="color:var(--danger);margin-top:6px">' + st.errors.map(esc).join('<br>') + '</div>' : ''}</div>`;
}

if (token) start(); else showLogin();


// ================= Sidebar: drives + live CPU / RAM =================
function renderSideDrives(drives) {
  window._sideDrives = drives;
  $('#sideDrives').innerHTML = drives.map(d => {
    const p = d.total ? Math.round((d.total - d.free) / d.total * 100) : 0;
    return `<button class="sd${d.usb ? ' usb' : ''}" data-p="${esc(d.path)}" title="${esc(d.name)} · ${fmtSize(d.free)} free">
      <div class="r">${svg(d.usb ? 'usb' : d.ok === false ? 'warn' : 'drive')}<span>${esc(d.name)}</span><em>${d.ok === false ? 'offline' : fmtSize(d.free)}</em></div>
      <div class="meter"><i style="width:${p}%;${!d.usb && p >= 90 ? 'background:var(--danger)' : !d.usb && p >= 75 ? 'background:var(--warn)' : ''}"></i></div></button>`;
  }).join('') || '<div class="muted small" style="padding:8px 12px">No drives</div>';
  $('#sideDrives').querySelectorAll('.sd').forEach(b => b.onclick = () => { closeSide(); closePanels(); go(b.dataset.p); });
  sideActive();
}
function sideActive() { const top = (cwd || '').split('/')[0]; document.querySelectorAll('.sd').forEach(b => b.classList.toggle('active', !!top && b.dataset.p === top)); }
let sideTimer = null, sideN = 0;
function startSideLoad() {
  clearInterval(sideTimer);
  const tick = async () => {
    if (document.hidden || !token) return;
    try {
      const j = await api('load', null, 'GET');
      const set = (id, v) => { $('#' + id).textContent = v === null || v === undefined ? '–' : v + '%'; const b = $('#' + id + 'Bar'); b.style.width = (v || 0) + '%'; b.style.background = v >= 90 ? 'var(--danger)' : v >= 70 ? 'var(--warn)' : 'var(--ok)'; };
      set('slCpu', j.cpu); set('slRam', j.mem);
      if (++sideN % 6 === 0) { const me = await api('me', null, 'GET'); ME = Object.assign(ME, me); renderSideDrives(me.drives || []); if (cwd === '' && !searchQ && $('#server').classList.contains('hidden')) load(); }
    } catch (e) { /* offline: keep last values */ }
  };
  tick(); sideTimer = setInterval(tick, 5000);
}

// ================= USB / plugged-in disks (server panel) =================
async function usbImport(d) {
  let info;
  try { info = await api('usb_info', { name: d.name }, 'GET'); } catch (e) { return toast(e.message); }
  let target = info.target, all = false, auto = info.auto;
  for (;;) {
    const r = await dialog(`<h3>Import from ${esc(d.name)}</h3>
      <p><span class="chip usb">${esc(info.device)}</span> ${info.remembered ? '<span class="muted small">— same folder as last time; only new files are copied</span>' : '<span class="muted small">— detected</span>'}</p>
      <label class="small muted">Copy into</label>
      <div class="chk"><input id="imTarget" value="${esc(target)}" style="flex:1"><button class="btn" data-v="pick">Change…</button></div>
      <p class="muted small">Inside it: Photos / Videos / month. Files already in Pi Cloud are skipped; nothing is deleted from the camera / disk.</p>
      <label class="chk"><input type="checkbox" id="imAll" ${all ? 'checked' : ''}> Copy all files (off = only photos &amp; videos, incl. 360 .insv / .insp and RAW)</label>
      <label class="chk"><input type="checkbox" id="imAuto" ${auto ? 'checked' : ''}> Import new files automatically when this device is plugged in</label>
      <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn usb" data-v="ok">Start import</button></div>`,
      { value: () => ({ target: $('#imTarget').value.trim(), all: $('#imAll').checked, auto: $('#imAuto').checked }),
        init: (close) => { $('#dlgCard').querySelector('[data-v="pick"]').onclick = () => { target = $('#imTarget').value.trim(); all = $('#imAll').checked; auto = $('#imAuto').checked; close('pick'); }; } });
    if (r === 'pick') { const p = await pickFolder('Import into…'); if (p) target = p; continue; }
    if (!r) return;
    try { await api('usb_import', { name: d.name, target: r.target, all: r.all ? '1' : '0', auto: r.auto ? '1' : '0' }); toast('Import started'); loadStatus(false); } catch (e) { toast(e.message); }
    return;
  }
}
async function usbEject(d) {
  if (!await confirmBox('Eject ' + d.name + '?', 'Unmounts it safely so you can unplug it. Nothing is deleted.', 'Eject')) return;
  try { await api('drive_eject', { name: d.name }); toast('Ejected — you can unplug it now'); loadStatus(true); } catch (e) { toast(e.message); }
}
async function usbKeep(d) {
  const n = await ask('Keep as a Pi Cloud drive — name', d.name.replace(/^USB /, ''), 'Keep');
  if (!n) return;
  try { await api('disk_keep', { name: d.name, newname: n }); toast('“' + n + '” added to your drives'); loadStatus(true); } catch (e) { toast(e.message); }
}
function importCard(j) {
  if (!j || !j.src) return '';
  const fresh = j.running || (j.finished && Date.now() / 1000 - j.finished < 3600);
  if (!fresh) return '';
  const p = j.bytes ? Math.round(j.doneBytes / j.bytes * 100) : 0;
  return `<div class="card2 usb" style="margin-top:14px"><div class="t" style="display:flex;justify-content:space-between;align-items:center;gap:8px">
    <b>${j.running ? 'Importing' : esc(j.phase)} · ${esc(j.src)} → ${esc(j.dest)}</b>${j.running ? '<button class="btn sm" id="impStop">Stop</button>' : ''}</div>
    ${j.running ? `<div class="meter" style="margin:10px 0 6px"><i style="width:${p}%;background:var(--usb)"></i></div>` : ''}
    <div class="muted small">${j.running && !j.files ? esc(j.phase) : `${j.running ? p + '% · ' : ''}${j.done} of ${j.files} files · ${fmtSize(j.doneBytes)} of ${fmtSize(j.bytes)} · ${j.copied} copied · ${j.skipped} already in Pi Cloud${j.errors ? ' · ' + j.errors + ' errors' : ''}`}</div>
    ${j.files ? `<div class="upstats${j.running ? '' : ' done'}" style="margin:8px 0 0;border-radius:10px"><span><b>${fmtSize(j.speed || 0)}/s</b> ${j.running ? 'speed' : 'average'}</span><span><b>${fmtDur((j.elapsed || 0) * 1000)}</b> ${j.running ? 'elapsed' : 'taken'}</span>${j.running && j.eta ? `<span><b>~${fmtDur(j.eta * 1000)}</b> left</span>` : ''}</div>` : ''}
    ${j.running && j.current ? `<div class="muted small" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(j.current)}</div>` : ''}</div>`;
}

// ================= Performance graphs =================
let perfTimer = null, perfRange = 'live', live = [], lastCnt = null;
const PERF = [
  { k: 'cpu', t: 'CPU', unit: '%', max: 100, c: ['#6366f1'] },
  { k: 'mem', t: 'Memory (RAM)', unit: '%', max: 100, c: ['#ec4899'] },
  { k: 'net', t: 'Network', unit: 'B/s', keys: ['rx', 'tx'], names: ['Download (in)', 'Upload (out)'], c: ['#06b6d4', '#f59e0b'] },
  { k: 'disk', t: 'Disk activity', unit: 'B/s', keys: ['rd', 'wr'], names: ['Read', 'Write'], c: ['#10b981', '#e11d48'] },
  { k: 'temp', t: 'Temperature', unit: '°C', get max() { return TLIM.max + 5; }, c: ['#f97316'] },
  { k: 'load', t: 'Load (1 min)', unit: '', c: ['#8b5cf6'] },
];
function openPerf() { openServer('perf'); }
$('#perfRange').onclick = (e) => { const b = e.target.closest('[data-r]'); if (b) setRange(b.dataset.r); };
function setRange(r) {
  perfRange = r;
  $('#perfRange').querySelectorAll('button').forEach(b => b.classList.toggle('on', b.dataset.r === r));
  clearInterval(perfTimer);
  if (r === 'live') {
    $('#perfNote').textContent = 'Live: updates every 2 seconds (last 5 minutes).';
    livePoll(); perfTimer = setInterval(livePoll, 2000);
  } else {
    $('#perfNote').textContent = 'Recorded every minute on the server (kept for 7 days).';
    histLoad(); perfTimer = setInterval(histLoad, 60000);
  }
}
async function livePoll() {
  if ($('#server').classList.contains('hidden') || srvTabNow !== 'perf') return;
  let j; try { j = await api('load', null, 'GET'); } catch (e) { return; }
  const p = { t: Date.now() / 1000, cpu: j.cpu, mem: j.mem, temp: j.temp, load: j.load };
  if (j.net && lastCnt) {
    const dt = Math.max(0.5, j.t - lastCnt.t);
    p.rx = Math.max(0, (j.net[0] - lastCnt.net[0]) / dt); p.tx = Math.max(0, (j.net[1] - lastCnt.net[1]) / dt);
    p.rd = Math.max(0, (j.disk[0] - lastCnt.disk[0]) / dt); p.wr = Math.max(0, (j.disk[1] - lastCnt.disk[1]) / dt);
  }
  if (j.net) lastCnt = j;
  live.push(p); if (live.length > 150) live.shift();
  if (perfRange === 'live') drawCharts(live);
}
async function histLoad() {
  try { const j = await api('perf_history', { range: perfRange }, 'GET');
    if (!j.points.length) $('#perfNote').textContent = 'No history yet: the server records one point per minute after updating (install.sh). Use Live meanwhile.';
    drawCharts(j.points);
  } catch (e) { toast(e.message); }
}
function fmtVal(v, unit) {
  if (v === null || v === undefined || isNaN(v)) return '–';
  if (unit === 'B/s') return fmtSize(Math.round(v)) + '/s';
  return (Math.round(v * 10) / 10) + (unit ? (unit === '%' ? '%' : ' ' + unit) : '');
}
function drawCharts(pts) {
  const box = $('#charts');
  if (!box.children.length) box.innerHTML = PERF.map(c => `<div class="chart" id="ch_${c.k}"><div class="ch"><b>${c.t}</b><span class="now"></span></div>
    ${c.keys ? `<div class="lg">${c.names.map((n, i) => `<span><i style="background:${c.c[i]}"></i>${n}</span>`).join('')}</div>` : ''}<svg></svg><div class="tip hidden"></div></div>`).join('');
  PERF.forEach(c => drawChart(c, pts));
}
function drawChart(c, pts) {
  const el = $('#ch_' + c.k), svgEl = el.querySelector('svg');
  const W = Math.max(300, svgEl.clientWidth || 400), H = 170, L = 52, B = 22, T = 8;
  const keys = c.keys || [c.k];
  const series = keys.map(k => pts.map(p => [p.t, p[k]]).filter(x => x[1] !== null && x[1] !== undefined));
  const last = keys.map(k => { for (let i = pts.length - 1; i >= 0; i--) if (pts[i][k] !== null && pts[i][k] !== undefined) return pts[i][k]; return null; });
  el.querySelector('.now').innerHTML = keys.length > 1
    ? last.map((v, i) => `<span style="color:${c.c[i]}">${fmtVal(v, c.unit)}</span>`).join('<small> / </small>')
    : fmtVal(last[0], c.unit);
  const all = series.flat().map(x => x[1]);
  if (!pts.length || !all.length) { svgEl.innerHTML = `<text x="${W / 2}" y="${H / 2}" text-anchor="middle">Waiting for data…</text>`; return; }
  let max = c.max || Math.max(...all) * 1.15 || 1;
  if (!c.max && c.unit === 'B/s') { const steps = [1e3, 1e4, 1e5, 1e6, 5e6, 1e7, 2.5e7, 5e7, 1e8, 2.5e8, 5e8, 1e9]; max = steps.find(s => s >= max) || max; }
  if (!c.max && c.k === 'load') max = Math.max(1, Math.ceil(max));
  const t0 = pts[0].t, t1 = pts[pts.length - 1].t, span = Math.max(1, t1 - t0);
  const X = t => L + (t - t0) / span * (W - L - 6), Y = v => T + (1 - Math.min(1, v / max)) * (H - T - B);
  let g = '';
  for (let i = 0; i <= 4; i++) { const v = max * i / 4, y = Y(v); g += `<line class="grid" x1="${L}" x2="${W - 6}" y1="${y}" y2="${y}"/><text x="${L - 8}" y="${y + 4}" text-anchor="end">${c.unit === 'B/s' ? fmtSize(Math.round(v)).replace(' ', '') : (max <= 5 ? v.toFixed(1) : Math.round(v)) + (c.unit === '%' ? '%' : '')}</text>`; }
  // temperature: the chip's own limits — "hot but normal under load" band and its limit line
  if (c.k === 'temp') {
    const yh = Y(TLIM.hot), ym = Y(TLIM.max), yw = Y(TLIM.warm);
    g += `<rect x="${L}" y="${ym}" width="${W - 6 - L}" height="${yh - ym}" fill="#f59e0b" opacity=".10"/>`;
    g += `<line x1="${L}" x2="${W - 6}" y1="${yw}" y2="${yw}" stroke="#10b981" stroke-dasharray="4 4" opacity=".7"/><text x="${W - 8}" y="${yw - 4}" text-anchor="end" fill="#10b981">busy ${TLIM.warm}°</text>`;
    g += `<line x1="${L}" x2="${W - 6}" y1="${ym}" y2="${ym}" stroke="#ef4444" stroke-dasharray="4 4"/><text x="${W - 8}" y="${ym - 4}" text-anchor="end" fill="#ef4444">limit ${TLIM.max}° (normal up to here)</text>`;
  }
  const tf = (t) => new Date(t * 1000).toLocaleString([], span > 86400 * 1.5 ? { weekday: 'short', hour: '2-digit', minute: '2-digit' } : { hour: '2-digit', minute: '2-digit', second: perfRange === 'live' ? '2-digit' : undefined });
  g += `<text x="${L}" y="${H - 4}">${tf(t0)}</text><text x="${W - 6}" y="${H - 4}" text-anchor="end">${tf(t1)}</text>`;
  series.forEach((s, i) => {
    if (!s.length) return;
    const d = s.map((x, j) => (j ? 'L' : 'M') + X(x[0]).toFixed(1) + ',' + Y(x[1]).toFixed(1)).join('');
    const id = 'gr_' + c.k + i;
    g += `<defs><linearGradient id="${id}" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stop-color="${c.c[i]}" stop-opacity=".35"/><stop offset="1" stop-color="${c.c[i]}" stop-opacity="0"/></linearGradient></defs>`;
    g += `<path d="${d}L${X(s[s.length - 1][0]).toFixed(1)},${H - B}L${X(s[0][0]).toFixed(1)},${H - B}Z" fill="url(#${id})"/>`;
    g += `<path d="${d}" fill="none" stroke="${c.c[i]}" stroke-width="2.2" stroke-linejoin="round" stroke-linecap="round"/>`;
  });
  g += `<line class="cur" x1="0" x2="0" y1="${T}" y2="${H - B}" stroke="var(--muted)" stroke-dasharray="3 3" style="display:none"/>`;
  svgEl.setAttribute('viewBox', `0 0 ${W} ${H}`);
  svgEl.innerHTML = g;
  const tip = el.querySelector('.tip'), cur = svgEl.querySelector('.cur');
  svgEl.onmousemove = (e) => {
    const r = svgEl.getBoundingClientRect(), x = (e.clientX - r.left) / r.width * W;
    const t = t0 + (x - L) / (W - L - 6) * span;
    let best = 0; pts.forEach((p, i) => { if (Math.abs(p.t - t) < Math.abs(pts[best].t - t)) best = i; });
    const p = pts[best], px = X(p.t);
    cur.setAttribute('x1', px); cur.setAttribute('x2', px); cur.style.display = '';
    tip.innerHTML = `${tf(p.t)} · ` + keys.map((k, i) => `<b style="color:${c.c[i]}">${fmtVal(p[k], c.unit)}</b>`).join(' / ');
    tip.style.left = (px / W * r.width + 18) + 'px'; tip.style.top = (Y(Math.max(...keys.map(k => p[k] || 0))) / H * r.height + 50) + 'px';
    tip.classList.remove('hidden');
  };
  svgEl.onmouseleave = () => { tip.classList.add('hidden'); cur.style.display = 'none'; };
}
window.addEventListener('resize', () => { if (!$('#server').classList.contains('hidden') && srvTabNow === 'perf') { $('#charts').innerHTML = ''; setRange(perfRange); } });

// ================= Network: fixed IP addresses (admin) =================
let netPending = false, netData = null;
async function loadNet() {
  try { netData = await api('net_status', null, 'GET'); } catch (e) { $('#netList').innerHTML = `<div class="card2 muted small">${esc(e.message)}</div>`; return; }
  const p = netData.pending; netPending = !!p;
  $('#netList').innerHTML = (p ? `<div class="card2" style="border-color:var(--warn)"><b>New network setting applied</b> — keep it?
      <div class="muted small">If you don't press Keep within <b>${p.secondsLeft}s</b>, the old setting comes back by itself.${p.mode === 'static' ? ' Open <b>http://' + esc(p.ip) + ':4046</b> if this page stops responding.' : ''}</div>
      <div style="margin-top:8px"><button class="btn primary sm" id="netKeep">Keep this setting</button></div></div>` : '') +
    netData.ifaces.map(n => `<div class="drow"><div class="t"><div><b>${svg(n.type === 'wifi' ? 'cloud' : 'link')} ${n.type === 'wifi' ? 'Wi-Fi' : 'Cable (Ethernet)'}</b>
        <span class="tag ${n.mode === 'static' ? 'green' : ''}">${n.mode === 'static' ? 'Fixed' : 'Automatic'}</span>${n.default ? '<span class="tag">in use</span>' : ''}${n.up ? '' : '<span class="tag red">not connected</span>'}</div>
        <div class="acts">${n.type === 'wifi' ? `<button class="btn sm ${netData.wifiOff ? 'primary' : 'danger'}" data-wifi="${netData.wifiOff ? 1 : 0}">${netData.wifiOff ? 'Turn Wi-Fi on' : 'Turn Wi-Fi off'}</button>` : ''}<button class="btn sm" data-ni="${esc(n.name)}">Change</button></div></div>
      <div class="meta">${n.ips.length ? '<b>' + n.ips.map(x => esc(x.split('/')[0])).join(', ') + '</b>' : 'no address'} · ${esc(n.name)}${n.ssid ? ' · network “' + esc(n.ssid) + '”' : ''} · router ${esc(netData.gateway)}</div></div>`).join('') || '<div class="muted small">No network cards found.</div>';
  if ($('#netKeep')) $('#netKeep').onclick = async () => { await api('net_confirm', null, 'GET'); toast('Network setting kept'); loadNet(); };
  $('#netList').querySelectorAll('[data-ni]').forEach(b => b.onclick = () => netDialog(netData.ifaces.find(n => n.name === b.dataset.ni)));
  $('#netList').querySelectorAll('[data-wifi]').forEach(b => b.onclick = async () => {
    const on = b.dataset.wifi === '1';
    if (!on && !await confirmBox('Turn Wi-Fi off?', 'All traffic then goes over the network cable (faster and steadier). Wi-Fi stays off after a restart until you turn it on here. Only possible while the cable is connected.', 'Turn off')) return;
    try { await api('net_wifi', { on: on ? '1' : '0' }); toast(on ? 'Wi-Fi on' : 'Wi-Fi off — using the cable'); setTimeout(loadNet, 1500); } catch (e) { toast(e.message); }
  });
}
async function netDialog(n) {
  const cur = n.fixed || (n.ips[0] || '').split('/')[0];
  const r = await dialog(`<h3>${n.type === 'wifi' ? 'Wi-Fi' : 'Cable (Ethernet)'} address</h3>
    <label class="chk"><input type="radio" name="nm" value="dhcp" ${n.mode !== 'static' ? 'checked' : ''}> Automatic (router decides)</label>
    <label class="chk"><input type="radio" name="nm" value="static" ${n.mode === 'static' ? 'checked' : ''}> Fixed address</label>
    <input id="nIp" value="${esc(cur)}" placeholder="e.g. 192.168.10.251">
    <p class="muted small">Router: ${esc(netData.gateway)}. After applying you have 2 minutes to press <b>Keep</b>; otherwise the old setting returns by itself, so you can't lock yourself out.</p>
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">Apply</button></div>`,
    { value: () => ({ mode: document.querySelector('input[name=nm]:checked').value, ip: $('#nIp').value.trim() }) });
  if (!r) return;
  try {
    await api('net_set', { iface: n.name, mode: r.mode, ip: r.ip });
    toast('Applying… press Keep when it is shown');
    netPending = true; setTimeout(loadNet, 4000);
  } catch (e) { toast(e.message); }
}

// ================= Network speed test (this device <-> server) =================
function showSpeedHist() {
  let h = []; try { h = JSON.parse(localStorage.getItem('pc_speed') || '[]'); } catch (e) {}
  $('#stHist').innerHTML = h.length ? 'Earlier tests: ' + h.map(x => `${new Date(x.t).toLocaleString([], { dateStyle: 'short', timeStyle: 'short' })} · ${esc(x.host)} · ⬇ ${x.d} / ⬆ ${x.u} Mbit/s`).join('<br>') : '';
}
$('#stBtn').onclick = async () => {
  const b = $('#stBtn'); b.disabled = true; const out = $('#stRes');
  const mbps = (bytes, ms) => Math.round(bytes * 8 / (ms / 1000) / 1e6);
  const gauge = (lbl, v, note) => `<div class="g"><span>${lbl}</span><b>${v === null ? '…' : v + ' <small style="font-size:15px">Mbit/s</small>'}</b><span>${note || ''}</span></div>`;
  try {
    out.innerHTML = gauge('⬇ Download', null, 'testing…') + gauge('⬆ Upload', null, '');
    const mb = location.hostname.match(/^(\d+\.){3}\d+$/) ? 100 : 30;
    let t = performance.now();
    const r = await fetch(API + '?action=speedtest&mb=' + mb, { headers: { Authorization: 'Bearer ' + token }, cache: 'no-store' });
    const n = (await r.arrayBuffer()).byteLength; const d = mbps(n, performance.now() - t);
    out.innerHTML = gauge('⬇ Download', d, fmtSize(d * 125000) + '/s') + gauge('⬆ Upload', null, 'testing…');
    const body = new Uint8Array((mb >> 1) << 20); crypto.getRandomValues(body.subarray(0, 65536));
    t = performance.now();
    await fetch(API + '?action=speedtest', { method: 'POST', headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/octet-stream' }, body });
    const u = mbps(body.length, performance.now() - t);
    out.innerHTML = gauge('⬇ Download', d, fmtSize(d * 125000) + '/s') + gauge('⬆ Upload', u, fmtSize(u * 125000) + '/s');
    let h = []; try { h = JSON.parse(localStorage.getItem('pc_speed') || '[]'); } catch (e) {}
    h.unshift({ t: Date.now(), host: location.host, d, u }); try { localStorage.setItem('pc_speed', JSON.stringify(h.slice(0, 5))); } catch (e) {}
    showSpeedHist();
  } catch (e) { out.textContent = 'Test failed: ' + e.message; }
  b.disabled = false;
};

// ================= Disks & format (admin) =================
async function loadDisks() {
  $('#diskList').innerHTML = '<div class="muted small">Loading…</div>';
  let j; try { j = await api('disks', null, 'GET'); } catch (e) { $('#diskList').innerHTML = `<div class="card2 muted small">${esc(e.message)}</div>`; return; }
  $('#diskList').innerHTML = j.disks.map(d => `<div class="dk"><div class="h"><div><b>${svg(d.tran === 'usb' ? 'usb' : 'drive')} ${esc(d.model || d.name)}</b> <span class="muted small">· ${fmtSize(d.size)} · /dev/${esc(d.name)}${d.tran ? ' · ' + esc(d.tran.toUpperCase()) : ''}</span></div>
      <button class="btn sm danger" data-fd="${esc(d.name)}" data-fx="${d.parts.some(p => p.fixed) ? 1 : 0}">Format whole disk</button></div>
      ${d.parts.map(p => `<div class="p"><span><b>${esc(p.name)}</b> · ${fmtSize(p.size)} · ${p.fs ? esc(p.fs) : 'not formatted'}${p.label ? ' · ' + esc(p.label) : ''} · <span class="muted">${p.fixed ? 'fixed drive ' + esc(p.mount) : p.mount ? 'mounted at ' + esc(p.mount) : 'not mounted'}</span></span>
        ${p.name !== d.name ? `<button class="btn sm" data-fd="${esc(p.name)}" data-fx="${p.fixed ? 1 : 0}">Format</button>` : ''}</div>`).join('')}</div>`).join('') || '<div class="card2 muted">No other disks found.</div>';
  $('#diskList').querySelectorAll('[data-fd]').forEach(b => b.onclick = () => formatDisk(b.dataset.fd, b.dataset.fx === '1'));
}
$('#disksReload').onclick = loadDisks;
async function formatDisk(dev, fixed) {
  if (fixed) {
    // a disk that was a fixed drive: once no Pi Cloud drive uses it, release it (stop mounting at start-up), then format
    const ok = await confirmBox('Release this disk first?', `/dev/${dev} is set up to mount at every start (it was a fixed drive). To format it, Pi Cloud stops mounting it. Nothing is erased yet — you are asked again before formatting.`, 'Release');
    if (!ok) return;
    try { await api('disk_release', { dev }); toast('Released — now choose how to format it'); await loadDisks(); }
    catch (e) { return toast(e.message); }
  }
  const r = await dialog(`<h3 style="color:var(--danger)">Erase and format /dev/${esc(dev)}?</h3>
    <p><b>Everything on it will be deleted permanently.</b> This cannot be undone.</p>
    <label class="chk"><input type="radio" name="ffs" value="ext4" checked> ext4 — best for a disk that stays on the server</label>
    <label class="chk"><input type="radio" name="ffs" value="exfat"> exFAT — also works on Windows / Mac</label>
    <input id="fLabel" value="PiCloud" maxlength="11" placeholder="Disk name">
    <label class="small muted">Type <b>${esc(dev)}</b> to confirm</label><input id="fConfirm" placeholder="${esc(dev)}">
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn danger solid" data-v="ok">Erase &amp; format</button></div>`,
    { value: () => ({ fs: document.querySelector('input[name=ffs]:checked').value, label: $('#fLabel').value.trim(), confirm: $('#fConfirm').value.trim() }) });
  if (!r) return;
  if (r.confirm !== dev) return toast('Not formatted: the name you typed did not match');
  try { toast('Formatting… this can take a minute'); await api('disk_format', { dev, fs: r.fs, label: r.label, confirm: r.confirm }); toast('Formatted — it now appears in orange under Drives'); loadDisks(); }
  catch (e) { toast(e.message); }
}

// ================= Colour theme: Auto / Light / Dark =================
function setTheme(t) {
  try { localStorage.setItem('pc_theme', t); } catch (e) {}
  if (t === 'auto') delete document.documentElement.dataset.theme; else document.documentElement.dataset.theme = t;
  document.querySelectorAll('#themes [data-th]').forEach(b => b.classList.toggle('on', b.dataset.th === t));
}
$('#themes').onclick = (e) => { const b = e.target.closest('[data-th]'); if (b) setTheme(b.dataset.th); };
setTheme((() => { try { return localStorage.getItem('pc_theme') || 'auto'; } catch (e) { return 'auto'; } })());

// ================= Activity pill: what is running on the server =================
window.ACTS = [];
let actTimer = null;
async function pollActivity() {
  if (!token || document.hidden) return schedAct(10000);
  try { window.ACTS = (await api('activity', null, 'GET')).items || []; } catch (e) { return schedAct(15000); }
  const n = window.ACTS.length;
  $('#actPill').classList.toggle('hidden', !n); $('#actCount').textContent = n;
  if (!n) $('#actMenu').classList.add('hidden');
  if (!$('#actMenu').classList.contains('hidden')) renderActs();
  if (statTimer) showStats();
  schedAct(n ? 2000 : 8000);
}
function schedAct(ms) { clearTimeout(actTimer); actTimer = setTimeout(pollActivity, ms); }
function renderActs() {
  const icon = { copy: 'copy', move: 'move', upload: 'upload', import: 'usb', gdrive: 'cloud' };
  $('#actMenu').innerHTML = '<div class="muted small" style="padding:4px 10px 8px">Running on the server</div>' + window.ACTS.map(a => {
    const p = a.total ? Math.min(100, Math.round(a.done / a.total * 100)) : 0;
    return `<div class="act"><div class="l"><b>${svg(icon[a.kind] || 'server')} ${esc(a.label)}</b><span>${a.total ? p + '%' : ''}</span></div>
      ${a.total ? `<div class="meter"><i style="width:${p}%"></i></div>` : ''}
      <div class="m">${a.total ? fmtSize(a.done) + ' of ' + fmtSize(a.total) + ' · ' : ''}${fmtSize(a.speed)}/s · ${fmtDur(a.elapsed * 1000)} elapsed${a.eta ? ' · ~' + fmtDur(a.eta * 1000) + ' left' : ''}${a.mine ? '' : ' · by ' + esc(a.user)}</div></div>`;
  }).join('');
}
$('#actPill').onclick = (e) => { e.stopPropagation(); renderActs(); $('#actMenu').classList.toggle('hidden'); };
document.addEventListener('click', (e) => { if (!e.target.closest('#actMenu')) $('#actMenu').classList.add('hidden'); });
pollActivity();

// ================= Disk speed test (per drive) =================
const dsRuns = [];
function fillDiskSelect() {
  const ds = (window._drives || window._sideDrives || []).filter(d => d.ok !== false);
  const cur = $('#dsDrive').value;
  $('#dsDrive').innerHTML = ds.map(d => `<option ${d.name === cur ? 'selected' : ''}>${esc(d.name)}</option>`).join('');
}
$('#dsBtn').onclick = async () => {
  const dn = $('#dsDrive').value; if (!dn) return;
  const b = $('#dsBtn'); b.disabled = true;
  const g = (lbl, v, note) => `<div class="g"><span>${lbl}</span><b>${v === null ? '…' : v + ' <small style="font-size:15px">MB/s</small>'}</b><span>${note || ''}</span></div>`;
  $('#dsRes').innerHTML = g('✍ Write', null, 'testing ' + esc(dn) + '…') + g('📖 Read', null, '');
  try {
    const r = await api('disk_speedtest', { drive: dn });
    $('#dsRes').innerHTML = g('✍ Write', r.write, esc(r.drive) + (r.fs ? ' · ' + esc(r.fs) : '')) + g('📖 Read', r.read, r.readCached ? 'from memory cache — may look faster' : esc(r.drive));
    dsRuns.unshift(`${new Date().toLocaleTimeString()} · ${esc(r.drive)}: write ${r.write} / read ${r.read} MB/s`);
    $('#dsHist').innerHTML = dsRuns.slice(0, 6).join('<br>');
  } catch (e) { $('#dsRes').textContent = 'Test failed: ' + e.message; }
  b.disabled = false;
};

// ================= Jellyfin media server: status / pause / start / remove (admin) =================
async function loadJellyfin(j) {
  if (!j) { try { j = await api('jellyfin', null, 'GET'); } catch (e) { $('#jfCard').innerHTML = ''; return; } }
  if (!j.installed) { $('#jfCard').innerHTML = ''; return; }
  const on = j.state === 'running';
  $('#jfCard').innerHTML = `<div class="card2" style="display:flex;align-items:center;gap:12px;flex-wrap:wrap;margin-top:14px">
    <div style="flex:1;min-width:220px"><b>Jellyfin media server</b> <span class="tag ${on ? 'green' : 'red'}">${on ? 'Running' : 'Paused'}</span>
      <div class="muted small">${on ? 'Using ' + esc(j.mem || '?') + ' memory · ' : ''}<a href="http://${location.hostname}:8096" target="_blank" rel="noopener">Open Jellyfin ↗</a> · read-only access to your drives</div></div>
    ${on ? '<button class="btn" data-jf="stop">Pause</button>' : '<button class="btn primary" data-jf="start">Start</button>'}
    <button class="btn danger" data-jf="remove">Remove</button></div>`;
  $('#jfCard').querySelectorAll('[data-jf]').forEach(b => b.onclick = async () => {
    const d = b.dataset.jf;
    if (d === 'remove' && !await confirmBox('Remove Jellyfin?', 'Jellyfin is removed from the server. <b>Your videos are NOT deleted</b>, and its settings stay in /srv/jellyfin, so you can install it again later with pi-setup/jellyfin.sh.', 'Remove', true)) return;
    if (d === 'stop' && !await confirmBox('Pause Jellyfin?', 'It stops and frees its memory. It stays paused after a restart until you press Start.', 'Pause')) return;
    b.disabled = true;
    try { await loadJellyfin(await api('jellyfin', { do: d })); toast(d === 'stop' ? 'Jellyfin paused' : d === 'start' ? 'Jellyfin started' : 'Jellyfin removed'); }
    catch (e) { toast(e.message); b.disabled = false; }
  });
}

// ---------- home dashboard ----------
function favs() { try { return JSON.parse(localStorage.getItem('pc_favs') || '[]'); } catch (e) { return []; } }
async function toggleFav(p) {
  let f = favs();
  if (f.includes(p)) {
    if (!await confirmBox('Remove from favourites?', 'Only the shortcut on the home page is removed — <b>' + esc(p.split('/').pop()) + '</b> and its files stay.', 'Remove')) return;
    f = f.filter(x => x !== p);
  } else { f.unshift(p); toast('Added to favourites'); }
  localStorage.setItem('pc_favs', JSON.stringify(f));
  if (cwd === '' && !searchQ) renderHome();
}
function agoT(t) {
  if (!t) return 'never';
  const s = Date.now() / 1000 - t;
  if (s < 60) return 'just now'; if (s < 3600) return Math.round(s / 60) + ' min ago';
  if (s < 86400) return Math.round(s / 3600) + ' h ago'; if (s < 172800) return 'yesterday';
  return Math.round(s / 86400) + ' days ago';
}
function pl(n, w) { return n + ' ' + w + (n === 1 ? '' : 's'); }
function upT(s) { return s >= 86400 ? Math.floor(s / 86400) + 'd ' + Math.floor(s % 86400 / 3600) + 'h' : Math.floor(s / 3600) + 'h ' + Math.floor(s % 3600 / 60) + 'm'; }
let homeR = null, homeL = null;
function renderHome() {
  const list = $('#list');
  const drives = items.filter(i => i.type === 'drive');
  const seen = new Set(); let total = 0, free = 0;
  drives.forEach(d => { if (d.ok === false || d.usb || seen.has(d.mount || d.name)) return; seen.add(d.mount || d.name); total += d.total; free += d.free; });
  const used = total - free, p = total ? Math.round(used / total * 100) : 0;
  const col = x => x >= 90 ? 'var(--danger)' : x >= 75 ? 'var(--warn)' : 'var(--ok)';
  const h = new Date().getHours(), greet = h < 12 ? 'Good morning' : h < 17 ? 'Good afternoon' : 'Good evening';
  const r = homeR, l = homeL;
  const driveRows = drives.map((d, i) => {
    const u = d.total - d.free, dp = d.total ? Math.round(u / d.total * 100) : 0, c = d.usb ? 'var(--usb)' : col(dp);
    return `<div class="hd-row" data-p="${esc(d.path)}"><span class="hd-ic" style="--c:${c}">${svg(d.usb ? 'usb' : 'drive')}</span>
      <div class="hd-grow"><div class="hd-line"><b>${esc(d.name)}</b>${d.backup ? '<span class="chip gold">Photo backup</span>' : ''}${d.usb ? '<span class="chip usb">USB</span>' : ''}
      <span class="muted small">${d.ok === false ? '<span style="color:var(--danger)">not available</span>' : fmtSize(d.free) + ' free of ' + fmtSize(d.total)}</span></div>
      <div class="hd-bar"><i style="width:${d.ok === false ? 0 : dp}%;background:${c}"></i></div></div></div>`;
  }).join('');
  let recap = '<div class="hd-load">Loading…</div>';
  if (r) {
    const mx = Math.max(1, ...r.days.map(d => d.bytes)), t = r.totals;
    const wd = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    recap = `<div class="hd-bars">${r.days.map(d => `<div title="${d.day}: ${fmtSize(d.bytes)} · ${d.files} files"><i style="height:${Math.max(4, Math.round(70 * d.bytes / mx))}px" class="${d.bytes ? '' : 'z'}"></i><small>${wd[new Date(d.day + 'T12:00').getDay()]}</small></div>`).join('')}</div>
      <div class="hd-stats">
        <div><span style="--c:var(--ok)">${svg('image')}</span><b>${pl(t.backup.photos, 'photo')} · ${pl(t.backup.videos, 'video')}</b><small>backed up · ${fmtSize(t.backup.bytes)}</small></div>
        <div><span style="--c:var(--pri)">${svg('upload')}</span><b>${pl(t.upload.files, 'file')}</b><small>uploaded · ${fmtSize(t.upload.bytes)}</small></div>
        <div><span style="--c:#8b5cf6">${svg('chart')}</span><b>${r.avgSpeed ? fmtSize(r.avgSpeed) + '/s' : '–'}</b><small>average speed</small></div>
        <div><span style="--c:var(--usb)">${svg('usb')}</span><b>${pl(t.import.files, 'file')}</b><small>imported from cameras</small></div>
      </div>
      <div class="hd-note">📷 Last photo backup: <b>${agoT(r.lastBackup)}</b>${t.copy.runs ? ` · ${t.copy.runs} copy/move job${t.copy.runs === 1 ? '' : 's'} (${fmtSize(t.copy.bytes)})` : ''}</div>
      ${r.errorCount ? `<details class="hd-err"><summary>⚠ ${r.errorCount} problem${r.errorCount === 1 ? '' : 's'} in the last 7 days</summary>${r.errors.map(e => `<div><b>${esc(e.label)}</b><small>${esc(e.error)} · ${agoT(e.t)}</small></div>`).join('')}</details>`
        : '<div class="hd-ok">✓ No errors in the last 7 days</div>'}`;
  }
  const f = favs();
  const recent = r && r.recent.length ? `<div class="hd-card"><h4>Recently added</h4><div class="hd-recent">${r.recent.map((x, i) => `<a data-i="${i}" title="${esc(x.name)}">${x.thumb ? `<img loading="lazy" src="${esc(x.thumb)}" onerror="this.remove()">` : ''}<span>${icon(x)}</span>${x.kind === 'video' ? '<em>▶</em>' : ''}</a>`).join('')}</div></div>` : '';
  list.innerHTML = `<div class="hd">
    <div class="hd-col">
      <div class="hd-hero"><h2>${greet}, ${esc(ME.user)}</h2>
        <div class="hd-on"><i></i>Server online${r ? ' · up ' + upT(r.uptime) : ''}${r && r.host ? ' · ' + esc(r.host) : ''}</div>
        <div class="hd-chips"><span>CPU ${l && l.cpu != null ? l.cpu : '–'}%</span><span>RAM ${l && l.mem != null ? l.mem : '–'}%</span>${l && l.temp != null ? `<span>${l.temp}°C</span>` : ''}</div></div>
      <div class="hd-card hd-up"><h4>Upload <a id="hdUpTo" class="small">to /${esc(upDefault())} · change</a></h4>
        <div class="upkinds"><button data-hk="file"><span>📄</span>File</button><button data-hk="photo"><span>🖼️</span>Photo</button><button data-hk="video"><span>🎬</span>Video</button></div></div>
      <div class="hd-card"><h4>Storage <span style="color:${col(p)}">${fmtSize(free)} free</span></h4>
        <div class="hd-sum"><div class="ring" style="--p:${p};--c:${col(p)}"><div>${p}%</div></div><div><b>${fmtSize(used)} of ${fmtSize(total)}</b><small class="muted">${seen.size} disk${seen.size === 1 ? '' : 's'} · ${drives.length} drive${drives.length === 1 ? '' : 's'}</small></div></div>
        ${driveRows}</div>
      <div class="hd-card hd-acts">
        ${ME && ME.admin ? `<a data-nav="perf"><span style="--c:#db2777">${svg('chart')}</span>Performance</a>` : `<a data-nav="photos"><span style="--c:#db2777">${svg('image')}</span>Photos</a>`}
        <a data-nav="tv"><span style="--c:#7c3aed">${svg('tv')}</span>TV videos</a>
        <a data-nav="dups"><span style="--c:#d97706">${svg('dups')}</span>Duplicates</a>
        ${ME && ME.admin ? `<a data-nav="server"><span style="--c:#2563eb">${svg('server')}</span>Server</a>` : `<a data-nav="shares"><span style="--c:#2563eb">${svg('link')}</span>Share links</a>`}
      </div>
    </div>
    <div class="hd-col">
      <div class="hd-card"><h4>Last 7 days <button class="btn sm" id="hdRef">↻</button></h4>${recap}</div>
      <div class="hd-card"><h4>Favourites <span style="color:var(--gold)">★</span></h4>
        ${f.length ? f.map(x => `<div class="hd-row hd-fav" data-p="${esc(x)}"><span class="hd-ic" style="--c:var(--gold)">${svg('folder')}</span><div class="hd-grow"><b>${esc(x.split('/').pop())}</b><small class="muted">/${esc(x)}</small></div><button class="more" data-rm="${esc(x)}" title="Remove from favourites">★</button></div>`).join('')
          : '<p class="muted small">Open a folder’s ⋯ menu and choose “Add to favourites” to pin it here.</p>'}</div>
      ${recent}
    </div></div>`;
  list.querySelectorAll('.hd-row[data-p]').forEach(e => e.onclick = () => go(e.dataset.p));
  list.querySelectorAll('[data-rm]').forEach(b => b.onclick = (e) => { e.stopPropagation(); toggleFav(b.dataset.rm); });
  list.querySelectorAll('[data-hk]').forEach(b => b.onclick = () => upPick(b.dataset.hk, upDefault()));
  const hu = document.getElementById('hdUpTo'); if (hu) hu.onclick = () => sideUpload();
  list.querySelectorAll('.hd-acts a').forEach(a => a.onclick = () => { const b = document.querySelector('.nav-i[data-nav="' + a.dataset.nav + '"]'); if (b) b.click(); });
  list.querySelectorAll('.hd-recent a').forEach(a => a.onclick = async () => {
    const x = r.recent[+a.dataset.i];
    try { const j = await api('link', { path: x.path }, 'GET'); window.open(j.url + '&inline=1', '_blank'); } catch (e) { toast(e.message); }
  });
  const ref = $('#hdRef'); if (ref) ref.onclick = () => loadHome(true);
}
async function loadHome(force) {
  try {
    const [a, b] = await Promise.all([api('recap', null, 'GET'), api('load', null, 'GET').catch(() => null)]);
    homeR = a; homeL = b;
    if (cwd === '' && !searchQ) renderHome();
  } catch (e) { if (force) toast(e.message); }
}
// ================= PHOTOS (like the Android app): browser on the left, photos by month on the right =================
const PH = { kind: 'image', items: [], total: 0, busy: false, facets: null, aka: {}, albums: [], open: new Set(),
             year: '', month: '', day: '', place: '', brand: '', device: '', cat: 'camera', cats: {}, q: '', album: null };
const MN = ['January','February','March','April','May','June','July','August','September','October','November','December'];
function openPhotos() {
  $('#photosp').classList.remove('hidden'); setNav('photos'); paintIcons($('#photosp'));
  if (!PH.facets) phLoad(true); else phRender();
  if (!PH.albums.length) api('albums', null, 'GET').then(j => { PH.albums = j.albums || []; phNav(); }).catch(() => {});
}
$('#phBack').onclick = () => { $('#photosp').classList.add('hidden'); setNav('files'); };
$('#phKinds').onclick = (e) => {
  const b = e.target.closest('[data-k]'); if (!b) return;
  PH.kind = b.dataset.k; PH.album = null;
  document.querySelectorAll('#phKinds button').forEach(x => x.classList.toggle('on', x === b));
  PH.kind === 'albums' ? phAlbums() : phLoad(true);
};
let phQT;
$('#phQ').oninput = () => { PH.q = $('#phQ').value.trim(); phNav(); clearTimeout(phQT); phQT = setTimeout(() => { if (!phAny()) phLoad(true); }, 600); };
function phAny() { return !!(PH.year || PH.place || PH.brand || PH.device); }
function phParams() {
  const p = { path: '*backups', kind: PH.kind === '360' ? '360' : PH.kind, limit: '150' };
  if (PH.q && !phAny()) { p.q = PH.q; p.path = ''; } else if (PH.cat) p.cat = PH.cat;
  if (PH.year) {
    let a, b;
    if (PH.day) { a = new Date(PH.day + 'T00:00:00'); b = new Date(a); b.setDate(b.getDate() + 1); }
    else if (PH.month) { a = new Date(PH.month + '-01T00:00:00'); b = new Date(a.getFullYear(), a.getMonth() + 1, 1); }
    else { a = new Date(+PH.year, 0, 1); b = new Date(+PH.year + 1, 0, 1); }
    p.from = Math.floor(a / 1000); p.to = Math.floor(b / 1000) - 1;
  }
  if (PH.place) p.place = PH.place;
  if (PH.device) p.device = PH.device; else if (PH.brand) p.brand = PH.brand;
  return p;
}
async function phLoad(fresh) {
  if (PH.busy) return; PH.busy = true;
  if (fresh) { PH.items = []; PH.total = 0; $('#phGrid').innerHTML = ''; $('#phMore').textContent = 'Loading…'; }
  try {
    const p = phParams(); p.offset = PH.items.length; if (fresh) p.facets = '1';
    const j = await api('media', p, 'GET');
    if (fresh && j.facets) { PH.facets = j.facets; PH.aka = j.aka || {}; }
    if (fresh && j.cats && !p.q) PH.cats = j.cats;
    PH.items = PH.items.concat((j.items || []).filter(x => x.type === 'file'));
    PH.total = j.total || 0;
    phRender(); if (fresh) phNav();
  } catch (e) { $('#phMore').textContent = e.message; }
  PH.busy = false;
}
function phMore() { if (!PH.album && PH.items.length < PH.total) phLoad(false); }
$('#photosp').addEventListener('scroll', () => { const el = $('#photosp'); if (el.scrollTop + el.clientHeight > el.scrollHeight - 600) phMore(); });
function phLabel() {
  const d = PH.day ? new Date(PH.day + 'T00:00:00').toLocaleDateString([], {day:'numeric', month:'short', year:'numeric'}) : PH.month ? MN[+PH.month.slice(5) - 1] + ' ' + PH.month.slice(0, 4) : PH.year;
  return [d, PH.place, PH.device || PH.brand, PH.album ? PH.album.name : ''].filter(Boolean).join(' · ');
}
function phRender() {
  const show = phLabel();
  $('#phShow').classList.toggle('hidden', !show);
  $('#phShow').innerHTML = show ? `Showing: ${esc(show)} <button class="btn sm" id="phAll">Show all</button>` : '';
  if (show) $('#phAll').onclick = () => { Object.assign(PH, {year:'', month:'', day:'', place:'', brand:'', device:'', album:null}); if (PH.kind === 'albums') PH.kind = 'image'; document.querySelectorAll('#phKinds button').forEach(x => x.classList.toggle('on', x.dataset.k === PH.kind)); phLoad(true); };
  // by month of the date taken
  let h = '', cur = '';
  PH.items.forEach((it, i) => {
    const t = new Date((it.taken || it.mtime) * 1000), m = MN[t.getMonth()] + ' ' + t.getFullYear();
    if (!PH.album && m !== cur) { if (cur) h += '</div>'; h += `<div class="phmonth">${m}</div><div class="phg">`; cur = m; }
    else if (PH.album && i === 0) h += '<div class="phg">';
    h += `<div class="ph" data-i="${i}"><img loading="lazy" src="${esc(it.thumb || '')}" onerror="this.style.opacity=0">${it.kind === 'video' ? '<span class="vd">▶</span>' : ''}</div>`;
  });
  if (PH.items.length) h += '</div>';
  $('#phGrid').innerHTML = h;
  $('#phMore').textContent = !PH.items.length ? (PH.busy ? 'Loading…' : 'No photos here') : PH.items.length < PH.total ? 'Scroll for more…' : `${PH.total} ${PH.kind === 'video' ? 'videos' : 'items'}`;
}
$('#phGrid').onclick = (e) => {
  const c = e.target.closest('.ph'); if (c) { vList = PH.items; vIndex = +c.dataset.i; showViewer(); return; }
  const a = e.target.closest('.al'); if (a) phAlbum(PH.albums.find(x => x.id === a.dataset.id));
};
// ---- Upload photos (into an album): pick photos or a whole folder → <backup drive>/Camera Backup/Web uploads/… by date taken
let phUpAlbum = '';
$('#phUp').onclick = async () => {
  const own = PH.albums.filter(a => !String(a.id).startsWith('auto-'));
  const r = await dialog(`<h3>Upload photos &amp; videos</h3>
    <label class="small muted">Album</label>
    <select id="upAlb"><option value="">No album — just back up</option>${own.map(a => `<option value="${esc(a.name)}">${esc(a.name)} (${a.count || 0})</option>`).join('')}<option value="__new">＋ New album…</option></select>
    <input id="upNew" class="hidden" placeholder="New album name" maxlength="60">
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn" data-v="dir">A whole folder</button><button class="btn primary" data-v="ok">Choose photos</button></div>`,
    { init: () => { $('#upAlb').onchange = () => $('#upNew').classList.toggle('hidden', $('#upAlb').value !== '__new'); } });
  // dialog() resolves true for "ok", null for the others — read the choice before it closes
};
document.addEventListener('click', (e) => {
  const b = e.target.closest('#dlgCard [data-v]'); if (!b || !document.getElementById('upAlb')) return;
  const v = $('#upAlb').value; phUpAlbum = v === '__new' ? $('#upNew').value.trim() : v;
  if (b.dataset.v === 'ok') $('#phFiles').click();
  if (b.dataset.v === 'dir') $('#phDir').click();
}, true);
$('#phFiles').onchange = (e) => { const f = [...e.target.files]; e.target.value = ''; phUpload(f, phUpAlbum); };
$('#phDir').onchange = (e) => {
  const all = [...e.target.files], f = all.filter(x => /\.(jpe?g|png|heic|heif|gif|webp|dng|arw|mp4|mov|m4v|mkv|insv|insp)$/i.test(x.name));
  const folder = all[0] && all[0].webkitRelativePath ? all[0].webkitRelativePath.split('/')[0] : '';
  e.target.value = '';
  phUpload(f, phUpAlbum || folder);   // a whole folder with no album chosen → an album with the folder's name
};
async function phUpload(files, album) {
  if (!files.length) return;
  let drive = '';
  try { const k = await api('ios_keys', null, 'GET'); drive = k.drive; if (!drive) return toast(k.why || 'No drive to back up to'); } catch (er) { return toast(er.message); }
  const tot = files.reduce((a, f) => a + f.size, 0); let done = 0, ok = 0, skip = 0, bad = 0;
  const show = (t) => { $('#phShow').classList.remove('hidden'); $('#phShow').innerHTML = t; };
  for (const f of files) {
    show(`⬆ Uploading ${ok + skip + bad + 1} of ${files.length} · ${fmtSize(done)} of ${fmtSize(tot)}${album ? ' · into “' + esc(album) + '”' : ''}`);
    try {
      const id = ('web' + f.name + f.size + f.lastModified).replace(/[^A-Za-z0-9]/g, '').slice(0, 60) + f.size;
      const path = drive + '/Camera Backup/.incoming';
      let off = 0;
      for (;;) {
        const fd = new FormData();
        fd.append('path', path); fd.append('name', f.name); fd.append('id', id); fd.append('offset', off); fd.append('size', f.size);
        fd.append('mtime', Math.floor(f.lastModified / 1000)); fd.append('mkdirs', '1'); fd.append('dup', 'rename');
        fd.append('file', f.slice(off, Math.min(f.size, off + chunk)), f.name);
        let j;
        try { j = await api('upload', fd); } catch (er) { if (er.status === 409 && er.data && er.data.received !== undefined) { off = er.data.received; continue; } throw er; }
        if (j.done) { const p = await api('ios_place', { path: path + '/' + (j.name || f.name), device: 'Web uploads', album }); p.status === 'skipped' ? skip++ : ok++; break; }
        off = j.received;
      }
    } catch (er) { bad++; }
    done += f.size;
  }
  show(`✓ Uploaded ${ok}${skip ? `, ${skip} already there` : ''}${bad ? `, <b style="color:var(--danger)">${bad} failed</b>` : ''}${album ? ' · album “' + esc(album) + '”' : ''} <button class="btn sm" id="phAll">OK</button>`);
  $('#phAll').onclick = () => { $('#phShow').classList.add('hidden'); };
  toast(`Uploaded ${ok}${skip ? `, ${skip} already there` : ''}${bad ? `, ${bad} failed` : ''}${album ? ' · album “' + album + '”' : ''}`, 6000);
  api('albums', null, 'GET').then(j => { PH.albums = j.albums || []; phNav(); }).catch(() => {});
  phLoad(true);
}
function phAlbums() {
  PH.album = null; $('#phShow').classList.add('hidden');
  const list = PH.albums.filter(a => !PH.q || a.name.toLowerCase().includes(PH.q.toLowerCase()));
  $('#phGrid').innerHTML = `<div class="phalb">${list.map(a => `<div class="al" data-id="${esc(a.id)}"><div class="cv">${a.cover ? `<img loading="lazy" src="${esc(a.cover)}">` : ''}</div><b>${esc(a.name)}</b><small>${a.count || 0} items</small></div>`).join('')}</div>`;
  $('#phMore').textContent = list.length ? '' : 'No albums yet';
}
async function phAlbum(a) {
  if (!a) return;
  PH.album = a; $('#phGrid').innerHTML = ''; $('#phMore').textContent = 'Loading…';
  try {
    const j = await api('album_items', { id: a.id }, 'GET');
    PH.items = (j.items || []).filter(x => x.type === 'file'); PH.total = PH.items.length;
    phRender(); $('#photosp').scrollTop = 0;
  } catch (e) { $('#phMore').textContent = e.message; }
}
// ---- the browser on the left
function phHit(s, also) { const w = PH.q.toLowerCase(); return !w || String(s).toLowerCase().includes(w) || (also || []).some(a => a.toLowerCase().includes(w)); }
function phRow(o) {
  // o: {id, label, n, on, level, canOpen, act, sub}
  const open = o.id && (PH.open.has(o.id) || (PH.q && o.canOpen));
  return `<div class="pn l${o.level || 0}${o.on ? ' on' : ''}" data-act="${esc(o.act)}">${o.canOpen ? `<button class="arr${open ? ' open' : ''}" data-tog="${esc(o.id)}">${open ? '▾' : '›'}</button>` : '<span class="sp"></span>'}
    <span class="t">${esc(o.label)}${o.sub ? `<small>${esc(o.sub)}</small>` : ''}</span><span class="n">${o.n ?? ''}</span></div>`;
}
function phNav() {
  const f = PH.facets || {}, q = PH.q, h = [];
  const cats = [['camera','Camera'],['screenshot','Screenshots'],['received','WhatsApp & apps'],['other','Other'],['','Everything']];
  const kinds = cats.filter(([k, t]) => (k === '' || (PH.cats[k] || 0) > 0 || PH.cat === k) && phHit(t))
    .map(([k, t]) => phRow({label: t, n: k === '' ? Object.values(PH.cats).reduce((a, b) => a + b, 0) : PH.cats[k] || 0, on: PH.cat === k, act: 'cat:' + k}));
  if (kinds.length) h.push(`<div class="h">${svg('image')} Show</div>`, ...kinds);
  // places: country › state › town
  const pl = [];
  for (const [c, cv] of Object.entries(f.places || {})) {
    const st = cv.s || {}, towns = Object.values(st).flatMap(s => Object.keys(s.t || {}));
    const cHit = phHit(c);
    if (!cHit && !Object.keys(st).some(s => phHit(s)) && !towns.some(t => phHit(t, PH.aka[t]))) continue;
    const cid = 'c:' + c;
    pl.push(phRow({id: cid, label: c, n: cv.n, on: PH.place === c, act: 'place:' + c, canOpen: Object.keys(st).length > 0}));
    if (!(PH.open.has(cid) || q)) continue;
    for (const [s, sv] of Object.entries(st)) {
      const tw = sv.t || {}, sid = 's:' + c + '/' + s, one = Object.keys(tw).length === 1 && Object.keys(tw)[0] === s;
      if (q && !cHit && !phHit(s) && !Object.keys(tw).some(t => phHit(t, PH.aka[t]))) continue;
      pl.push(phRow({id: sid, label: s, n: sv.n, on: PH.place === s, act: 'place:' + s, level: 1, canOpen: Object.keys(tw).length > 0 && !one}));
      if (one || !(PH.open.has(sid) || q)) continue;
      for (const [t, n] of Object.entries(tw)) {
        const aka = PH.aka[t] || [];
        if (q && !cHit && !phHit(s) && !phHit(t, aka)) continue;
        const via = q && !t.toLowerCase().includes(q.toLowerCase()) ? aka.find(a => a.toLowerCase().includes(q.toLowerCase())) : '';
        pl.push(phRow({label: t, n, on: PH.place === t, act: 'place:' + t, level: 2, sub: via ? 'also called ' + via : ''}));
      }
    }
  }
  if (pl.length) h.push(`<div class="h">📍 Places</div>`, ...pl);
  // dates: year › month › day
  const dl = [];
  for (const [y, yv] of Object.entries(f.years || {}).sort((a, b) => b[0].localeCompare(a[0]))) {
    const ms = Object.entries(yv.m || {}).sort((a, b) => b[0].localeCompare(a[0]));
    const mHits = ms.filter(([k]) => phHit(MN[+k.slice(5) - 1]) || phHit(k)).map(([k]) => k);
    if (!phHit(y) && !mHits.length) continue;
    const yid = 'y:' + y;
    dl.push(phRow({id: yid, label: y, n: yv.n, on: PH.year === y && !PH.month, act: 'date:' + y, canOpen: true}));
    if (!(PH.open.has(yid) || q)) continue;
    for (const [m, mv] of ms) {
      if (q && !phHit(y) && !mHits.includes(m)) continue;
      const days = Object.entries(mv.d || {}).sort((a, b) => b[0].localeCompare(a[0])), mid = 'm:' + m;
      dl.push(phRow({id: mid, label: MN[+m.slice(5) - 1], n: mv.n, on: PH.month === m && !PH.day, act: 'date:' + y + '|' + m, level: 1, canOpen: days.length > 1}));
      if (!PH.open.has(mid)) continue;
      for (const [d, n] of days) {
        const dt = new Date(d + 'T00:00:00');
        dl.push(phRow({label: dt.toLocaleDateString([], {day: 'numeric', month: 'short', weekday: 'short'}), n, on: PH.day === d, act: 'date:' + y + '|' + m + '|' + d, level: 2}));
      }
    }
  }
  if (dl.length) h.push(`<div class="h">📅 Dates</div>`, ...dl);
  // taken with: brand › model
  const vl = [];
  for (const [b, bv] of Object.entries(f.devices || {})) {
    const ms = Object.entries(bv.m || {}), single = ms.length === 1 && ms[0][0] === b;
    const mHits = ms.filter(([m]) => phHit(m)).map(([m]) => m);
    if (!phHit(b) && !mHits.length) continue;
    const bid = 'b:' + b;
    vl.push(phRow({id: bid, label: b, n: bv.n, on: PH.brand === b && !PH.device, act: 'brand:' + b, canOpen: !single}));
    if (single || !(PH.open.has(bid) || q)) continue;
    for (const [m, n] of ms) { if (q && !phHit(b) && !mHits.includes(m)) continue; vl.push(phRow({label: m, n, on: PH.device === m, act: 'dev:' + b + '|' + m, level: 1})); }
  }
  if (vl.length) h.push(`<div class="h">📷 Taken with</div>`, ...vl);
  const al = PH.albums.filter(a => phHit(a.name)).slice(0, q ? 40 : 25);
  if (al.length) h.push(`<div class="h">🗂 Albums</div>`, ...al.map(a => phRow({label: a.name, n: a.count, on: PH.album && PH.album.id === a.id, act: 'album:' + a.id})));
  $('#phNav').innerHTML = h.length ? h.join('') : `<p class="muted" style="padding:14px">${PH.facets ? 'Nothing matches “' + esc(q) + '”' : 'Loading…'}</p>`;
}
$('#phNav').onclick = (e) => {
  const t = e.target.closest('[data-tog]');
  if (t) { const id = t.dataset.tog; PH.open.has(id) ? PH.open.delete(id) : PH.open.add(id); phNav(); return; }
  const r = e.target.closest('[data-act]'); if (!r) return;
  const [k, v] = [r.dataset.act.split(':')[0], r.dataset.act.slice(r.dataset.act.indexOf(':') + 1)];
  if (k === 'album') { phAlbum(PH.albums.find(a => a.id === v)); phNav(); return; }
  PH.album = null;
  if (PH.kind === 'albums') { PH.kind = 'image'; document.querySelectorAll('#phKinds button').forEach(x => x.classList.toggle('on', x.dataset.k === 'image')); }
  if (k === 'cat') PH.cat = v;
  if (k === 'place') PH.place = PH.place === v ? '' : v;
  if (k === 'brand') { const same = PH.brand === v && !PH.device; PH.brand = same ? '' : v; PH.device = ''; }
  if (k === 'dev') { const [b, m] = v.split('|'); const same = PH.device === m; PH.device = same ? '' : m; PH.brand = same ? '' : b; }
  if (k === 'date') {
    const [y, m = '', d = ''] = v.split('|'); const same = PH.year === y && PH.month === m && PH.day === d;
    PH.year = same ? '' : y; PH.month = same ? '' : m; PH.day = same ? '' : d;
  }
  phNav(); phLoad(true); $("#photosp").scrollTop = 0;
};

})();
