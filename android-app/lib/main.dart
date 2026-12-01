import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'backup.dart';
import 'server.dart';
import 'tv.dart';

const appVersion = '1.2.0';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final loggedIn = await Api.I.restore();
  await BackupService.I.load();
  runApp(PiCloudApp(loggedIn: loggedIn));
}

class PiCloudApp extends StatelessWidget {
  final bool loggedIn;
  const PiCloudApp({super.key, required this.loggedIn});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pi Cloud',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2563EB), useMaterial3: true),
      home: loggedIn ? const BrowserScreen() : const LoginScreen(),
    );
  }
}

void toast(BuildContext c, String m) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 2)));

// ---------------- Login ----------------
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final srv = TextEditingController(text: Api.I.server.isEmpty ? 'https://' : Api.I.server);
  final usr = TextEditingController(text: Api.I.user);
  final pwd = TextEditingController();
  bool busy = false;
  String err = '';

  Future<void> _login() async {
    setState(() { busy = true; err = ''; });
    try {
      await Api.I.login(srv.text, usr.text.trim(), pwd.text);
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const BrowserScreen()));
    } catch (e) {
      setState(() => err = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Icon(Icons.cloud, size: 72, color: Color(0xFF2563EB)),
              const SizedBox(height: 8),
              const Text('Pi Cloud', textAlign: TextAlign.center, style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
              const Text('Your files on your Raspberry Pi', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
              const SizedBox(height: 28),
              TextField(controller: srv, keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'Server address', hintText: 'https://cloud.llct.ae', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              TextField(controller: usr, decoration: const InputDecoration(labelText: 'Username', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              TextField(controller: pwd, obscureText: true, onSubmitted: (_) => _login(),
                  decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder())),
              const SizedBox(height: 16),
              FilledButton(onPressed: busy ? null : _login,
                  child: Padding(padding: const EdgeInsets.all(12), child: busy
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Sign in'))),
              if (err.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12),
                  child: Text(err, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red))),
              const SizedBox(height: 24),
              const Text('v$appVersion', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey, fontSize: 12)),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------- Browser ----------------
class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key});
  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  String path = '';
  List<CloudItem> items = [];
  bool loading = true;
  bool grid = false;
  String? error;
  String query = '';
  bool searching = false;
  final selected = <String>{};
  final uploads = ValueNotifier<String>('');
  String disk = '';

  @override
  void initState() {
    super.initState();
    _load();
    _loadDisk();
    // Easy backup: start automatically when the app opens
    if (BackupService.I.auto) Future.delayed(const Duration(seconds: 2), () => BackupService.I.run(fromAuto: true));
  }

  Future<void> _loadDisk() async {
    try {
      final m = await Api.I.me();
      if (mounted) setState(() => disk = '${Api.I.drives.length} drive(s) · ${fmtSize(m['disk']['free'])} free');
      // Only one drive: open it straight away
      if (mounted && path.isEmpty && query.isEmpty && Api.I.drives.length == 1) _go(Api.I.drives.first.path);
    } on ApiError catch (e) {
      if (e.status == 401) _signOut();
    } catch (_) {}
  }

  Future<void> _load() async {
    setState(() { loading = true; error = null; });
    try {
      final l = query.isEmpty ? await Api.I.list(path) : await Api.I.search(path, query);
      final media = l.where((i) => i.kind != null).length;
      setState(() {
        items = l;
        selected.clear();
        grid = path.isNotEmpty && media > 0 && media >= l.length / 2;
      });
    } on ApiError catch (e) {
      if (e.status == 401) return _signOut();
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _signOut() async {
    await Api.I.logout();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
  }

  void _go(String p) {
    path = p;
    query = '';
    searching = false;
    _load();
  }

  bool get _canGoUp => path.isNotEmpty || query.isNotEmpty || selected.isNotEmpty;
  void _up() {
    if (selected.isNotEmpty) return setState(selected.clear);
    if (query.isNotEmpty) { query = ''; searching = false; _load(); return; }
    _go(path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '');
  }

  // ----- actions -----
  Future<String?> _ask(String title, [String value = '', String ok = 'OK']) {
    final c = TextEditingController(text: value);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(ok)),
        ],
      ),
    );
  }

  Future<void> _newFolder() async {
    final n = await _ask('New folder', '', 'Create');
    if (n == null || n.isEmpty) return;
    try { await Api.I.mkdir(path, n); _load(); } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _rename(CloudItem it) async {
    final n = await _ask('Rename', it.name, 'Rename');
    if (n == null || n.isEmpty || n == it.name) return;
    try { await Api.I.rename(it.path, n); _load(); } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _delete(List<String> paths) async {
    final what = paths.length == 1 ? '"${paths.first.split('/').last}"' : '${paths.length} items';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete $what?'),
        content: const Text('This permanently deletes it from the Pi. Folders are deleted with everything inside. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try { await Api.I.delete(paths); if (mounted) toast(context, 'Deleted'); _load(); } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _moveCopy(List<String> paths, bool move) async {
    final dest = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: path, title: move ? 'Move to' : 'Copy to'));
    if (dest == null) return;
    try {
      move ? await Api.I.move(paths, dest) : await Api.I.copy(paths, dest);
      if (mounted) toast(context, move ? 'Moved' : 'Copied');
      _load();
    } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _addToTv(List<String> paths) async {
    final vids = paths.where((p) => items.any((i) => i.path == p && i.kind == 'video')).toList();
    if (vids.isEmpty) { toast(context, 'Select video files to add to TV'); return; }
    try {
      final j = await Api.I.tvAdd(vids);
      if (mounted) { toast(context, '${j['added']} added to TV (${j['total']} on TV)'); setState(selected.clear); }
    } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _share(String p) async {
    try {
      final link = await Api.I.shareLink(p);
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) toast(context, 'Share link copied');
    } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _downloadAndOpen(CloudItem it) async {
    final dir = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
    final dlDir = Directory('${dir.path}/Downloads');
    await dlDir.create(recursive: true);
    final dest = File('${dlDir.path}/${it.name}');
    final prog = ValueNotifier<double>(0);
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        content: ValueListenableBuilder<double>(valueListenable: prog,
            builder: (_, v, __) => LinearProgressIndicator(value: v == 0 ? null : v)),
      ),
    );
    try {
      await Api.I.download(it.path, dest, onProgress: (g, t) => prog.value = t > 0 ? g / t : 0);
      if (mounted) Navigator.pop(context);
      await OpenFilex.open(dest.path);
    } catch (e) {
      if (mounted) { Navigator.pop(context); toast(context, '$e'); }
    }
  }

  Future<void> _stream(CloudItem it) async {
    final u = await Api.I.downloadUrl(it.path);
    await launchUrl(Uri.parse('$u&inline=1'), mode: LaunchMode.externalApplication);
  }

  void _open(CloudItem it) {
    if (it.isDir) return _go(it.path);
    if (it.kind == 'image' && !it.name.toLowerCase().endsWith('.heic')) {
      final imgs = items.where((i) => i.kind == 'image').toList();
      Navigator.push(context, MaterialPageRoute(builder: (_) => PhotoViewer(items: imgs, index: imgs.indexOf(it))));
      return;
    }
    if (it.kind == 'video') { _stream(it); return; }
    _downloadAndOpen(it);
  }

  void _itemMenu(CloudItem it) {
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(it.name, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(it.isDir ? 'Folder' : fmtSize(it.size))),
          if (!it.isDir) ListTile(leading: const Icon(Icons.download), title: const Text('Download & open'),
              onTap: () { Navigator.pop(c); _downloadAndOpen(it); }),
          ListTile(leading: const Icon(Icons.link), title: const Text('Copy share link'),
              onTap: () { Navigator.pop(c); _share(it.path); }),
          if (it.kind == 'video') ListTile(leading: const Icon(Icons.tv), title: const Text('Add to TV'),
              onTap: () { Navigator.pop(c); _addToTv([it.path]); }),
          ListTile(leading: const Icon(Icons.edit), title: const Text('Rename'),
              onTap: () { Navigator.pop(c); _rename(it); }),
          ListTile(leading: const Icon(Icons.drive_file_move), title: const Text('Move'),
              onTap: () { Navigator.pop(c); _moveCopy([it.path], true); }),
          ListTile(leading: const Icon(Icons.copy), title: const Text('Copy'),
              onTap: () { Navigator.pop(c); _moveCopy([it.path], false); }),
          ListTile(leading: const Icon(Icons.delete, color: Colors.red), title: const Text('Delete', style: TextStyle(color: Colors.red)),
              onTap: () { Navigator.pop(c); _delete([it.path]); }),
        ]),
      ),
    );
  }

  // ----- uploads (resumable) -----
  Future<void> _pickAndUpload() async {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (r == null) return;
    final files = r.files.where((f) => f.path != null).toList();
    final folder = path;
    int done = 0, failed = 0;
    for (final f in files) {
      try {
        await Api.I.upload(File(f.path!), folder, name: f.name, onProgress: (s, t) {
          uploads.value = 'Uploading ${done + 1}/${files.length}: ${f.name}  ${t > 0 ? (s * 100 ~/ t) : 100}%';
        });
        done++;
      } catch (e) {
        failed++;
      }
    }
    uploads.value = '';
    if (mounted) toast(context, 'Uploaded $done file(s)${failed > 0 ? ', $failed failed' : ''}');
    if (folder == path) _load();
  }

  void _addMenu() {
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (path.isNotEmpty && query.isEmpty) ...[
            ListTile(leading: const Icon(Icons.upload_file), title: const Text('Upload files'),
                onTap: () { Navigator.pop(c); _pickAndUpload(); }),
            ListTile(leading: const Icon(Icons.create_new_folder), title: const Text('New folder'),
                onTap: () { Navigator.pop(c); _newFolder(); }),
          ] else
            const ListTile(leading: Icon(Icons.info_outline), title: Text('Open a drive to upload files or make folders')),
          ListTile(leading: const Icon(Icons.photo_library), title: const Text('Back up photos & videos'),
              onTap: () { Navigator.pop(c); Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen())); }),
        ]),
      ),
    );
  }

  // ----- UI -----
  Widget _thumb(CloudItem it, {double size = 44}) {
    if (it.thumb != null) {
      return Image.network(Api.I.url(it.thumb!), width: size, height: size, fit: BoxFit.cover,
          cacheWidth: 320, gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _icon(it, size));
    }
    return _icon(it, size);
  }

  Widget _icon(CloudItem it, double size) {
    IconData ic = Icons.insert_drive_file_outlined;
    Color col = Colors.blueGrey;
    final e = it.name.split('.').last.toLowerCase();
    if (it.isDrive) { ic = it.ok ? Icons.storage : Icons.warning_amber; col = Colors.indigo; }
    else if (it.isDir) { ic = Icons.folder; col = const Color(0xFFF59E0B); }
    else if (it.kind == 'image') { ic = Icons.image; col = Colors.teal; }
    else if (it.kind == 'video') { ic = Icons.movie; col = Colors.deepPurple; }
    else if (e == 'pdf') { ic = Icons.picture_as_pdf; col = Colors.red; }
    else if (['mp3', 'wav', 'm4a', 'ogg'].contains(e)) { ic = Icons.music_note; col = Colors.pink; }
    else if (['zip', 'rar', '7z'].contains(e)) { ic = Icons.archive; col = Colors.brown; }
    return SizedBox(width: size, height: size, child: Icon(ic, color: col, size: size * 0.7));
  }

  void _tap(CloudItem it) {
    if (it.isDrive) return _go(it.path);
    if (selected.isNotEmpty) {
      setState(() => selected.contains(it.path) ? selected.remove(it.path) : selected.add(it.path));
    } else {
      _open(it);
    }
  }

  void _long(CloudItem it) { if (!it.isDrive) setState(() => selected.add(it.path)); }

  @override
  Widget build(BuildContext context) {
    final title = query.isNotEmpty ? 'Search: $query' : (path.isEmpty ? 'Pi Cloud' : path.split('/').last);
    return PopScope(
      canPop: !_canGoUp,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) _up(); },
      child: Scaffold(
        appBar: selected.isNotEmpty
            ? AppBar(
                leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(selected.clear)),
                title: Text('${selected.length} selected'),
                actions: [
                  IconButton(icon: const Icon(Icons.tv), tooltip: 'Add to TV', onPressed: () => _addToTv(selected.toList())),
                  IconButton(icon: const Icon(Icons.drive_file_move), tooltip: 'Move', onPressed: () => _moveCopy(selected.toList(), true)),
                  IconButton(icon: const Icon(Icons.copy), tooltip: 'Copy', onPressed: () => _moveCopy(selected.toList(), false)),
                  IconButton(icon: const Icon(Icons.delete, color: Colors.red), tooltip: 'Delete', onPressed: () => _delete(selected.toList())),
                ],
              )
            : AppBar(
                leading: path.isEmpty && query.isEmpty ? null : IconButton(icon: const Icon(Icons.arrow_back), onPressed: _up),
                title: searching
                    ? TextField(autofocus: true, decoration: const InputDecoration(hintText: 'Search this folder…', border: InputBorder.none),
                        onSubmitted: (v) { query = v.trim(); _load(); })
                    : Text(title),
                actions: [
                  IconButton(icon: Icon(searching ? Icons.close : Icons.search),
                      onPressed: () => setState(() { searching = !searching; if (!searching && query.isNotEmpty) { query = ''; _load(); } })),
                  IconButton(icon: Icon(grid ? Icons.view_list : Icons.grid_view), onPressed: () => setState(() => grid = !grid)),
                ],
              ),
        drawer: _drawer(),
        floatingActionButton: FloatingActionButton(onPressed: _addMenu, child: const Icon(Icons.add)),
        body: Column(children: [
          if (path.isNotEmpty && query.isEmpty) _crumbs(),
          ValueListenableBuilder<String>(valueListenable: uploads, builder: (_, v, __) => v.isEmpty
              ? const SizedBox.shrink()
              : Container(width: double.infinity, color: const Color(0xFFDBEAFE), padding: const EdgeInsets.all(8),
                  child: Text(v, maxLines: 1, overflow: TextOverflow.ellipsis))),
          ListenableBuilder(listenable: BackupService.I, builder: (_, __) {
            final b = BackupService.I;
            if (!b.running) return const SizedBox.shrink();
            return InkWell(
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen())),
              child: Container(width: double.infinity, color: const Color(0xFFDCFCE7), padding: const EdgeInsets.all(8),
                  child: Text('📷 ${b.status}', maxLines: 1, overflow: TextOverflow.ellipsis)),
            );
          }),
          Expanded(child: RefreshIndicator(onRefresh: _load, child: _body())),
        ]),
      ),
    );
  }

  Widget _crumbs() {
    final parts = path.split('/');
    return SizedBox(
      height: 40,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
        TextButton(onPressed: () => _go(''), child: const Text('Drives')),
        for (var i = 0; i < parts.length; i++) ...[
          const Icon(Icons.chevron_right, size: 18, color: Colors.grey),
          TextButton(onPressed: () => _go(parts.sublist(0, i + 1).join('/')), child: Text(parts[i])),
        ],
      ]),
    );
  }

  Widget _body() {
    if (loading && items.isEmpty) return const Center(child: CircularProgressIndicator());
    if (error != null) {
      return ListView(children: [
        const SizedBox(height: 120),
        Center(child: Text(error!, textAlign: TextAlign.center)),
        Center(child: TextButton(onPressed: _load, child: const Text('Retry'))),
      ]);
    }
    if (items.isEmpty) {
      return ListView(children: const [SizedBox(height: 120), Center(child: Text('This folder is empty.\nTap + to upload.', textAlign: TextAlign.center))]);
    }
    if (grid) {
      return GridView.builder(
        padding: const EdgeInsets.all(4),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 130, mainAxisSpacing: 4, crossAxisSpacing: 4),
        itemCount: items.length,
        itemBuilder: (_, i) {
          final it = items[i];
          final sel = selected.contains(it.path);
          return GestureDetector(
            onTap: () => _tap(it),
            onLongPress: () => _long(it),
            child: Stack(fit: StackFit.expand, children: [
              Container(color: const Color(0xFFF1F5F9),
                  child: it.thumb != null ? _thumb(it, size: 130)
                      : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          _icon(it, 48),
                          Padding(padding: const EdgeInsets.all(4),
                              child: Text(it.name, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11))),
                        ])),
              if (it.kind == 'video') const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle, color: Colors.white)),
              if (sel) Container(color: Colors.blue.withOpacity(0.35), child: const Icon(Icons.check_circle, color: Colors.white)),
            ]),
          );
        },
      );
    }
    return ListView.builder(
      itemCount: items.length,
      itemBuilder: (_, i) {
        final it = items[i];
        final d = DateTime.fromMillisecondsSinceEpoch(it.mtime * 1000);
        return ListTile(
          selected: selected.contains(it.path),
          selectedTileColor: const Color(0xFFDBEAFE),
          leading: ClipRRect(borderRadius: BorderRadius.circular(6), child: _thumb(it)),
          title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(it.isDrive
              ? (it.ok ? '${fmtSize(it.free)} free of ${fmtSize(it.total)}${it.backup ? ' · 📷 photo backup' : ''}' : 'Not available — check the disk')
              : '${it.isDir ? 'Folder' : fmtSize(it.size)} · ${d.toString().substring(0, 16)}'),
          trailing: it.isDrive ? const Icon(Icons.chevron_right) : IconButton(icon: const Icon(Icons.more_vert), onPressed: () => _itemMenu(it)),
          onTap: () => _tap(it),
          onLongPress: () => _long(it),
        );
      },
    );
  }

  Widget _drawer() => Drawer(
        child: SafeArea(
          child: ListView(children: [
            ListTile(leading: const Icon(Icons.cloud, color: Color(0xFF2563EB), size: 36),
                title: const Text('Pi Cloud', style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${Api.I.user}\n${Api.I.server}'), isThreeLine: true),
            if (disk.isNotEmpty) ListTile(leading: const Icon(Icons.storage), title: Text(disk)),
            const Divider(),
            ListTile(leading: const Icon(Icons.storage), title: const Text('Drives'), onTap: () { Navigator.pop(context); _go(''); }),
            ListTile(leading: const Icon(Icons.dns), title: const Text('Server & drives'),
                subtitle: const Text('Load, free space, manage drives'),
                onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => const ServerScreen())).then((_) { _loadDisk(); _load(); }); }),
            ListTile(leading: const Icon(Icons.tv), title: const Text('TV videos'),
                onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => const TvScreen())); }),
            ListTile(leading: const Icon(Icons.photo_library), title: const Text('Photos & Videos backup'),
                onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen())); }),
            ListTile(leading: const Icon(Icons.camera_alt), title: const Text('Open Camera Backup folder'),
                onTap: () {
                  Navigator.pop(context);
                  final ds = Api.I.drives;
                  if (ds.isEmpty) return _go('');
                  final b = BackupService.I.drive;
                  final d = ds.firstWhere((x) => x.name == b, orElse: () => ds.firstWhere((x) => x.backup, orElse: () => ds.first));
                  _go('${d.name}/Camera Backup');
                }),
            const Divider(),
            ListTile(leading: const Icon(Icons.logout), title: const Text('Sign out'), onTap: _signOut),
            const Padding(padding: EdgeInsets.all(12), child: Text('Pi Cloud v$appVersion', style: TextStyle(color: Colors.grey, fontSize: 12))),
          ]),
        ),
      );
}

// ---------------- Folder picker ----------------
class FolderPicker extends StatefulWidget {
  final String start, title;
  const FolderPicker({super.key, required this.start, required this.title});
  @override
  State<FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<FolderPicker> {
  late String at = widget.start;
  List<CloudItem> dirs = [];
  bool loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() => loading = true);
    try { dirs = (await Api.I.list(at)).where((i) => i.isDir).toList(); } catch (_) { dirs = []; }
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        height: 320,
        child: Column(children: [
          Align(alignment: Alignment.centerLeft, child: Text('/$at', style: const TextStyle(color: Colors.grey))),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(children: [
                    if (at.isNotEmpty) ListTile(leading: const Icon(Icons.arrow_upward), title: const Text('Up'), onTap: () {
                      at = at.contains('/') ? at.substring(0, at.lastIndexOf('/')) : '';
                      _load();
                    }),
                    for (final d in dirs)
                      ListTile(leading: Icon(d.isDrive ? Icons.storage : Icons.folder, color: d.isDrive ? Colors.indigo : const Color(0xFFF59E0B)),
                          title: Text(d.name), onTap: () { at = d.path; _load(); }),
                    if (dirs.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No sub-folders', style: TextStyle(color: Colors.grey))),
                  ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: at.isEmpty ? null : () => Navigator.pop(context, at), child: const Text('Here')),
      ],
    );
  }
}

// ---------------- Photo viewer ----------------
class PhotoViewer extends StatefulWidget {
  final List<CloudItem> items;
  final int index;
  const PhotoViewer({super.key, required this.items, required this.index});
  @override
  State<PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<PhotoViewer> {
  late final PageController pc = PageController(initialPage: widget.index);
  late int i = widget.index;
  final urls = <String, String>{};

  Future<String> _url(CloudItem it) async => urls[it.path] ??= '${await Api.I.downloadUrl(it.path)}&inline=1';

  @override
  Widget build(BuildContext context) {
    final it = widget.items[i];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(it.name, style: const TextStyle(fontSize: 15)),
        actions: [
          IconButton(icon: const Icon(Icons.link), onPressed: () async {
            final l = await Api.I.shareLink(it.path);
            await Clipboard.setData(ClipboardData(text: l));
            if (context.mounted) toast(context, 'Share link copied');
          }),
        ],
      ),
      body: PageView.builder(
        controller: pc,
        itemCount: widget.items.length,
        onPageChanged: (p) => setState(() => i = p),
        itemBuilder: (_, p) {
          final x = widget.items[p];
          return FutureBuilder<String>(
            future: _url(x),
            builder: (_, s) {
              final thumb = x.thumb != null ? Image.network(Api.I.url(x.thumb!), fit: BoxFit.contain) : const SizedBox();
              if (!s.hasData) return Center(child: thumb);
              return InteractiveViewer(
                maxScale: 6,
                child: Center(
                  child: Image.network(s.data!, fit: BoxFit.contain,
                      loadingBuilder: (_, child, prog) => prog == null ? child : Stack(alignment: Alignment.center, children: [
                            thumb,
                            const CircularProgressIndicator(color: Colors.white),
                          ])),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
