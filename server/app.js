// Pi Cloud web app
(function () {
'use strict';
const $ = (s) => document.querySelector(s);
const API = 'api.php';
let token = localStorage.getItem('pc_token') || '';
let cwd = '';
let items = [];
let selected = new Set();
let grid = localStorage.getItem('pc_grid') === '1';
let chunk = 10 * 1024 * 1024;
let searchQ = '';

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
function icon(it) {
  if (it.type === 'drive') return it.ok === false ? '⚠️' : '💽';
  if (it.type === 'dir') return '📁';
  const e = it.name.split('.').pop().toLowerCase();
  if (it.kind === 'image') return '🖼️';
  if (it.kind === 'video') return '🎬';
  if (['mp3','wav','m4a','ogg','flac'].includes(e)) return '🎵';
  if (e === 'pdf') return '📕';
  if (['zip','rar','7z','tar','gz'].includes(e)) return '🗜️';
  if (['doc','docx','txt','md','rtf'].includes(e)) return '📝';
  if (['xls','xlsx','csv'].includes(e)) return '📊';
  return '📄';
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
function showLogin() { $('#app').classList.add('hidden'); $('#login').classList.remove('hidden'); $('#lUser').focus(); }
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
    const me = await api('me');
    chunk = me.chunk || chunk;
    $('#ver').textContent = me.version;
    $('#disk').textContent = me.user + ' · ' + (me.drives ? me.drives.length + ' drive' + (me.drives.length === 1 ? '' : 's') + ' · ' : '') + fmtSize(me.disk.free) + ' free';
    // One drive only: open it straight away
    if (!location.hash && me.drives && me.drives.length === 1) location.hash = encodeURIComponent(me.drives[0].path);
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
  } catch (e) {
    if (e.status === 404 && cwd) { toast('Folder not found'); go(''); } else toast(e.message);
  }
}
function render() {
  // breadcrumbs
  const parts = cwd ? cwd.split('/') : [];
  let html = '<a data-p="">Drives</a>', acc = '';
  parts.forEach(p => { acc += (acc ? '/' : '') + p; html += '<span>›</span><a data-p="' + esc(acc) + '">' + esc(p) + '</a>'; });
  if (searchQ) html += '<span>›</span><span>Search “' + esc(searchQ) + '”</span>';
  $('#crumbs').innerHTML = html;
  $('#crumbs').querySelectorAll('a').forEach(a => a.onclick = () => go(a.dataset.p));

  const list = $('#list');
  list.className = 'list' + (grid ? ' grid' : '');
  $('#viewBtn').textContent = grid ? '☰' : '▦';
  $('#empty').classList.toggle('hidden', items.length > 0);
  list.innerHTML = items.map((it, i) => `
    <div class="row${selected.has(it.path) ? ' sel' : ''}" data-i="${i}">
      <input type="checkbox" class="ck" ${selected.has(it.path) ? 'checked' : ''}>
      <div class="ic">${it.thumb ? `<img loading="lazy" src="${esc(it.thumb)}" onerror="this.replaceWith(document.createTextNode('${icon(it)}'))">` : icon(it)}</div>
      ${it.kind === 'video' && grid ? '<span class="badge">▶</span>' : ''}
      <div class="nm"><b title="${esc(it.name)}">${esc(it.name)}</b>
        <small>${it.type === 'drive' ? (it.ok === false ? 'Not available — check the disk' : fmtSize(it.free) + ' free of ' + fmtSize(it.total) + (it.backup ? ' · 📷 photo backup' : '')) : (it.type === 'dir' ? 'Folder' : fmtSize(it.size)) + ' · ' + fmtDate(it.mtime)}${searchQ ? ' · /' + esc(it.path.split('/').slice(0, -1).join('/')) : ''}</small></div>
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
      <div data-a="download">⬇ Download${isFile ? '' : ' as zip'}</div>
      <div data-a="share">🔗 Share link</div>
      <div data-a="rename">✏️ Rename</div>
      <div data-a="move">➜ Move</div>
      <div data-a="copy">⧉ Copy</div>
      <div data-a="delete" style="color:var(--danger)">🗑 Delete</div>
    </div>
    <div class="acts"><button class="btn" data-v="no">Close</button></div>`,
    { init: (close) => $('#dlgCard').querySelectorAll('[data-a]').forEach(d => d.onclick = () => close(d.dataset.a)) });
  if (!v) return;
  if (v === 'open') open(it);
  if (v === 'download') download(it.path);
  if (v === 'share') share(it.path);
  if (v === 'rename') rename(it);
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
  try { const j = await api('delete', { paths }); toast('Deleted ' + j.deleted); load(); } catch (e) { toast(e.message); }
}
async function pickFolder(title) {
  let at = cwd;
  return dialog(`<h3>${esc(title)}</h3><div id="pkPath" class="muted"></div><div class="picker" id="pk"></div>
    <div class="acts"><button class="btn" data-v="no">Cancel</button><button class="btn primary" data-v="ok">Here</button></div>`,
    { value: () => (at ? at : null), init: async function initPk() {
      const fill = async () => {
        $('#pkPath').textContent = '/' + at;
        const j = await api('list', { path: at }, 'GET');
        const dirs = j.items.filter(i => i.type !== 'file');
        $('#pk').innerHTML = (at ? '<div data-p="..">⬆ Up</div>' : '') + (dirs.map(d => `<div data-p="${esc(d.path)}">${d.type === 'drive' ? '💽' : '📁'} ${esc(d.name)}</div>`).join('') || '<div class="muted">No sub-folders</div>');
        $('#pk').querySelectorAll('[data-p]').forEach(d => d.onclick = () => { at = d.dataset.p === '..' ? at.split('/').slice(0, -1).join('/') : d.dataset.p; fill(); });
      };
      fill();
    } });
}
async function moveCopy(paths, mode) {
  const dest = await pickFolder((mode === 'move' ? 'Move' : 'Copy') + ' ' + paths.length + ' item(s) to…');
  if (dest === null || dest === undefined) return;
  try { await api(mode, { paths, dest }); toast(mode === 'move' ? 'Moved' : 'Copied'); load(); } catch (e) { toast(e.message); }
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
      <div class="acts"><button class="btn" data-v="no">Close</button><button class="btn primary" id="shCopy">Copy</button></div>`,
      { init: () => { $('#shCopy').onclick = () => { copyText(url); toast('Link copied'); }; } });
  } catch (e) { toast(e.message); }
}
function copyText(t) {
  if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(t);
  else { const i = document.createElement('textarea'); i.value = t; document.body.appendChild(i); i.select(); document.execCommand('copy'); i.remove(); }
}

// ---------- viewer ----------
let vIndex = -1;
function open(it) {
  if (it.type !== 'file') return go(it.path);
  vIndex = items.indexOf(it);
  showViewer();
}
async function showViewer() {
  const it = items[vIndex];
  $('#viewer').classList.remove('hidden');
  $('#vName').textContent = it.name;
  $('#vBody').innerHTML = '<div style="color:#fff">Loading…</div>';
  const j = await api('link', { path: it.path }, 'GET');
  const url = j.url + '&inline=1';
  $('#vDl').href = j.url; $('#vDl').setAttribute('download', '');
  const e = it.name.split('.').pop().toLowerCase();
  let h;
  if (it.kind === 'image' && !['heic','heif'].includes(e)) h = `<img src="${esc(url)}">`;
  else if (it.kind === 'video' || ['mp3','m4a','wav','ogg'].includes(e)) h = `<video src="${esc(url)}" controls autoplay playsinline></video>`;
  else if (e === 'pdf') h = `<iframe src="${esc(url)}"></iframe>`;
  else if (['txt','log','md','csv','json'].includes(e) && it.size < 2e6) {
    const t = await (await fetch(url)).text(); h = `<pre>${esc(t)}</pre>`;
  } else h = `<div style="color:#fff;text-align:center">No preview for this file.<br><br><a class="btn primary" href="${esc(j.url)}" download>⬇ Download (${fmtSize(it.size)})</a></div>`;
  $('#vBody').innerHTML = h;
}
function stepViewer(d) {
  let i = vIndex;
  do { i += d; } while (i >= 0 && i < items.length && items[i].type !== 'file');
  if (i >= 0 && i < items.length) { vIndex = i; showViewer(); }
}
function closeViewer() { $('#viewer').classList.add('hidden'); $('#vBody').innerHTML = ''; }
$('#vClose').onclick = closeViewer;
$('#vPrev').onclick = () => stepViewer(-1);
$('#vNext').onclick = () => stepViewer(1);
$('#vShare').onclick = () => share(items[vIndex].path);
document.addEventListener('keydown', (e) => {
  if ($('#viewer').classList.contains('hidden')) return;
  if (e.key === 'Escape') closeViewer();
  if (e.key === 'ArrowLeft') stepViewer(-1);
  if (e.key === 'ArrowRight') stepViewer(1);
});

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
    el.innerHTML = `<div class="n"><b>${esc(f.name)}</b><span class="st">Waiting</span></div><div class="pb"><i></i></div>`;
    $('#upList').prepend(el);
    queue.push({ f, dir, el, id: fileId(f, dir) });
  }
  $('#upPanel').classList.remove('hidden');
  pump();
}
function pump() {
  updateUpTitle();
  while (active < MAX_PAR && queue.length) { active++; const job = queue.shift(); runUpload(job).finally(() => { active--; pump(); if (!active && !queue.length) load(); }); }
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
    x.open('POST', API + '?action=upload');
    x.setRequestHeader('Authorization', 'Bearer ' + token);
    x.upload.onprogress = (e) => setProg(job, offset + e.loaded);
    x.onload = () => { let j = {}; try { j = JSON.parse(x.responseText); } catch (e) {}
      if (x.status === 200) resolve(j); else { const er = new Error(j.error || 'HTTP ' + x.status); er.status = x.status; er.data = j; reject(er); } };
    x.onerror = () => reject(new Error('Network error'));
    x.send(fd);
  });
}
function setProg(job, done) {
  const p = job.f.size ? Math.min(100, done / job.f.size * 100) : 100;
  job.el.querySelector('i').style.width = p + '%';
  job.el.querySelector('.st').textContent = Math.floor(p) + '%';
}
async function runUpload(job) {
  const st = job.el.querySelector('.st');
  let offset = 0, tries = 0;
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
$('#fileInput').onchange = (e) => { addUploads([...e.target.files], cwd); e.target.value = ''; };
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
$('#menu').onclick = async (e) => {
  const m = e.target.dataset.m; if (!m) return;
  if (m === 'logout') logout();
  if (m === 'password') changePassword();
  if (m === 'shares') manageShares();
};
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
  const s = e.target.dataset.s; if (!s) return;
  const paths = [...selected];
  if (s === 'clear') { selected.clear(); render(); }
  if (s === 'delete') del(paths);
  if (s === 'move' || s === 'copy') moveCopy(paths, s);
  if (s === 'download') paths.forEach((p, i) => setTimeout(() => download(p), i * 400));
};
window.addEventListener('hashchange', () => { const p = decodeURIComponent(location.hash.slice(1)); if (p !== cwd) go(p); });

if (token) start(); else showLogin();
})();
