import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fileinfo.dart';
import 'publicpage.dart' show publicPageOn, publicSharing, refreshPublicPage;
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:url_launcher/url_launcher.dart';

import 'safdrive.dart';
import 'api.dart';
import 'videoplayer.dart';
import 'albums.dart';
import 'backup.dart';
import 'bg.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:async';
import 'conn.dart';
import 'duplicates.dart';
import 'home.dart';
import 'liveload.dart';
import 'netimg.dart';
import 'sharefiles.dart';
import 'update.dart';
import 'offline.dart';
import 'activity.dart';
import 'props.dart';
import 'uploadflow.dart';
import 'photonav.dart';
import 'photos.dart';
import 'places.dart';
import 'server.dart';
import 'settings.dart';
import 'reels.dart';
import 'viewer360.dart';
import 'import.dart';
import 'theme.dart';
import 'tv.dart';
import 'uploads.dart';

const appVersion = '1.10.12';

void main() async {
  IOOverrides.global = SafOverrides();   // private USB drives (/saf/…) read through Android's document access
  WidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = LimitedHttp(); // max 6 connections to the server
  // keep plenty of decoded previews in memory: scrolling back up is instant
  PaintingBinding.instance.imageCache
    ..maximumSize = 3000
    ..maximumSizeBytes = 300 << 20;
  final loggedIn = await Api.I.restore();
  await BackupService.I.load();
  UploadCenter.I.onAssetDone = BackupService.I.markDone;
  await ThemeChoice.load();
  runApp(PiCloudApp(loggedIn: loggedIn));
}

class PiCloudApp extends StatelessWidget {
  final bool loggedIn;
  const PiCloudApp({super.key, required this.loggedIn});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeChoice.mode,
      builder: (_, m, __) => MaterialApp(
        title: 'Pi Cloud',
        debugShowCheckedModeBanner: false,
        theme: Brand.theme(Brightness.light),
        darkTheme: Brand.theme(Brightness.dark),
        themeMode: m,
        home: loggedIn ? const HomeShell() : const LoginScreen(),
      ),
    );
  }
}

void toast(BuildContext c, String m) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 2)));

// ======================= Login =======================
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final srv = TextEditingController(text: Api.I.server.isEmpty ? 'https://' : Api.I.server);
  final usr = TextEditingController(text: Api.I.user);
  final pwd = TextEditingController();
  final local = TextEditingController(text: Api.I.localServer);
  bool busy = false;
  String err = '';

  Future<void> _login() async {
    setState(() { busy = true; err = ''; });
    try {
      // use the addresses typed here (not old saved ones); home address first, so sign-in works at home too
      await Api.I.setLocalServer(local.text);
      await Api.I.login(srv.text, usr.text.trim(), pwd.text);
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const HomeShell()));
    } catch (e) {
      setState(() => err = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  InputDecoration _dec(String label, IconData ic) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(ic, color: Colors.white70),
        labelStyle: const TextStyle(color: Colors.white70),
        filled: true,
        fillColor: Colors.white.withOpacity(0.08),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Colors.white24)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Brand.gold, width: 2)),
      );

  @override
  Widget build(BuildContext context) {
    const white = TextStyle(color: Colors.white);
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(gradient: Brand.headerGradient),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Center(child: O2Logo(size: 170, tile: false)),
                  const SizedBox(height: 10),
                  const Text('Pi Cloud', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.bold)),
                  const Text('by Oxygen IoT', textAlign: TextAlign.center, style: TextStyle(color: Brand.gold, fontSize: 15, letterSpacing: 2)),
                  const SizedBox(height: 32),
                  TextField(controller: srv, style: white, keyboardType: TextInputType.url, decoration: _dec('Server address', Icons.dns_rounded)),
                  const SizedBox(height: 12),
                  TextField(controller: usr, style: white, decoration: _dec('Username', Icons.person_rounded)),
                  const SizedBox(height: 12),
                  TextField(controller: pwd, style: white, obscureText: true, onSubmitted: (_) => _login(), decoration: _dec('Password', Icons.lock_rounded)),
                  const SizedBox(height: 12),
                  TextField(controller: local, style: white, keyboardType: TextInputType.url,
                      decoration: _dec('Home network address (optional)', Icons.home_rounded).copyWith(hintText: 'http://192.168.10.250:4046', hintStyle: const TextStyle(color: Colors.white38))),
                  const SizedBox(height: 20),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.navy, minimumSize: const Size.fromHeight(54),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                    onPressed: busy ? null : _login,
                    child: busy
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Brand.navy))
                        : const Text('Sign in', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                  if (err.isNotEmpty)
                    Padding(padding: const EdgeInsets.only(top: 14), child: Text(err, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFCA5A5)))),
                  const SizedBox(height: 30),
                  const Text('A product of Oxygen IoT · o2iot.ae · v$appVersion', textAlign: TextAlign.center, style: TextStyle(color: Colors.white54, fontSize: 12)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ======================= Shell (adapts to Fold cover / inner screen) =======================
/// Main scaffold (opens the Places drawer on a folded phone)
final homeShellKey = GlobalKey<ScaffoldState>();
/// Folder open in Files right now (the Places list highlights it)
final filesPath = ValueNotifier<String>('');

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int tab = 0;
  final filesKey = GlobalKey<FilesPageState>();
  String railMode = 'full'; // big screen side menu: full (with names) or hidden — one menu, open or closed

  Future<void> _setRail(String m) async {
    setState(() => railMode = m);
    (await SharedPreferences.getInstance()).setString('rail_mode', m);
  }
  StreamSubscription? _net;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SharedPreferences.getInstance().then((p) { if (p.getString('rail_mode') == 'hidden' && mounted) setState(() => railMode = 'hidden'); });
    // Home Wi-Fi? use the direct address; re-check whenever the network changes
    Api.I.detectLocal();
    _net = Connectivity().onConnectivityChanged.listen((_) => Api.I.detectLocal());
    _check();
    LiveLoad.I.start(); // live server CPU / RAM bars
    // files shared to Pi Cloud from other apps (Gallery, Files, browser…)
    WidgetsBinding.instance.addPostFrameCallback((_) => ShareIn.start(() => context, _openCloud));
    // once: notification permission + no battery restriction, so uploads keep going in the background
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) BgService.askOnce(context); });
    // New version on GitHub? offer it (checked at most every 6 hours)
    WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 4), () {
          if (mounted) Updater.autoCheck(context, appVersion);
        }));
    // Backup never starts by itself — only when you tap "Back up now".
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) ShareIn.check();
    if (s == AppLifecycleState.resumed) Api.I.detectLocal();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _net?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    try {
      await Api.I.me();
      if (mounted) setState(() {});
    } on ApiError catch (e) {
      if (e.status == 401 && mounted) signOut(context);
    } catch (_) {}
  }

  static const _dest = [
    (Icons.folder_outlined, Icons.folder_rounded, 'Files'),
    (Icons.photo_library_outlined, Icons.photo_library_rounded, 'Photos'),
    (Icons.movie_filter_outlined, Icons.movie_filter_rounded, 'Reels'),
    (Icons.tv_outlined, Icons.tv_rounded, 'TV'),
    (Icons.sd_card_outlined, Icons.sd_card_rounded, 'Import'),
  ];

  void _openCloud(String p) {
    setState(() => tab = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) => filesKey.currentState?.openPath(p));
  }

  void _onTab(int i) => setState(() => tab = i);

  /// the one side menu (rail on the big screen, full list in the drawer)
  Widget _nav({required bool compact, bool inDrawer = false}) => ValueListenableBuilder<String>(
        valueListenable: filesPath,
        builder: (_, cur, __) => SideNav(
          compact: compact,
          inDrawer: inDrawer,
          tab: tab,
          onTab: _onTab,
          openCloud: _openCloud,
          current: cur,
          onExpand: () => homeShellKey.currentState?.openDrawer(),
          onHide: inDrawer ? null : () => _setRail('hidden'),
          onUpload: () => showUploadSheet(context, current: filesPath.value, open: _openCloud),
        ),
      );

  /// big screen on the Photos tab: the left side becomes the Photos browser (search, places, dates, phones, albums)
  Widget _photoSide() {
    final cs = Theme.of(context).colorScheme;
    return PhotoNavPanel(
      top: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
        child: Row(children: [
          IconButton(tooltip: 'Full menu', icon: const Icon(Icons.menu_rounded), onPressed: () => homeShellKey.currentState?.openDrawer()),
          for (var i = 0; i < _dest.length; i++)
            Expanded(
              child: IconButton(
                tooltip: _dest[i].$3,
                isSelected: tab == i,
                color: tab == i ? Brand.gold : cs.onSurfaceVariant,
                icon: Icon(tab == i ? _dest[i].$2 : _dest[i].$1, size: 22),
                onPressed: () => _onTab(i),
              ),
            ),
          IconButton(tooltip: 'Hide side menu', icon: const Icon(Icons.chevron_left_rounded), onPressed: () => _setRail('hidden')),
        ]),
      ),
    );
  }

  Widget _drawer() => Drawer(width: 300, child: SafeArea(child: _nav(compact: false, inDrawer: true)));

  @override
  Widget build(BuildContext context) {
    final wide = Screen.wide(context);
    final photoSide = wide && railMode != 'hidden' && tab == 1;
    if (PhotoNav.side.value != photoSide) WidgetsBinding.instance.addPostFrameCallback((_) => PhotoNav.side.value = photoSide);
    final pages = [FilesPage(key: filesKey), const PhotosPage(), const ReelsPage(), const TvScreen(), const ImportScreen()]; // Server is in Settings now
    final stack = IndexedStack(index: tab, children: [for (var i = 0; i < pages.length; i++) TickerMode(enabled: i == tab, child: pages[i])]);
    final body = Column(children: [
      // what is being copied right now — big, on every page (tap for history + live)
      // same widgets every time (only sizes change), so the pages keep their place when the banner comes and goes
      ListenableBuilder(
        listenable: Activity.I,
        builder: (context, _) => Padding(
          padding: EdgeInsets.only(top: Activity.I.now.isEmpty ? 0 : MediaQuery.paddingOf(context).top),
          child: const CopyBanner(),
        ),
      ),
      Expanded(
        child: ListenableBuilder(
          listenable: Activity.I,
          builder: (context, child) => MediaQuery.removePadding(context: context, removeTop: Activity.I.now.isNotEmpty, child: child!),
          child: stack,
        ),
      ),
      const ActivityBar(),
      const LoadStrip(),
      const Padding(padding: EdgeInsets.fromLTRB(8, 0, 8, 6), child: UploadBar()),
    ]);
    // folded phone, or the big screen with the side menu hidden: top bar + bottom tabs (the phone layout);
    // on the big screen a small › tab on the left edge brings the side menu back
    if (!wide || railMode == 'hidden') {
      final cs = Theme.of(context).colorScheme;
      return Scaffold(
        key: homeShellKey,
        drawerEdgeDragWidth: 28,
        drawer: _drawer(),
        body: !wide ? OfflineFrame(child: body) : Stack(children: [
          Positioned.fill(child: OfflineFrame(child: body)),
          Positioned(
            left: 0, top: MediaQuery.paddingOf(context).top + 90,
            child: Material(
              color: cs.secondaryContainer.withOpacity(.92),
              elevation: 3,
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(14)),
              child: InkWell(
                borderRadius: const BorderRadius.horizontal(right: Radius.circular(14)),
                onTap: () => _setRail('full'),
                onLongPress: () => homeShellKey.currentState?.openDrawer(),
                child: Padding(padding: const EdgeInsets.fromLTRB(4, 14, 6, 14), child: Icon(Icons.chevron_right_rounded, color: cs.onSecondaryContainer)),
              ),
            ),
          ),
        ]),
        bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
          const StripLoad(),
          NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) => setState(() => tab = i),
          height: 66,
          destinations: [for (final d in _dest) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3)],
          ),
        ]),
      );
    }
    // Inner (big) screen: the side menu as a slim rail (full menu with names on very wide screens)
    // side menu: open / closed is your choice (saved) — the buttons under the menu, or the small tab on the left edge when it is hidden
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      key: homeShellKey,
      drawer: _drawer(), // the full menu, slides over from the left (Menu button / long-press)
      body: Row(children: [
        SafeArea(right: false, child: SizedBox(width: 260, child: photoSide ? _photoSide() : _nav(compact: false))),
        const VerticalDivider(width: 1),
        Expanded(child: OfflineFrame(child: body)),
      ]),
    );
  }
}

Future<void> signOut(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Sign out?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sign out')),
      ],
    ),
  );
  if (ok != true) return;
  await Api.I.logout();
  if (!context.mounted) return;
  Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
}

// ======================= Files =======================
class FilesPage extends StatefulWidget {
  const FilesPage({super.key});
  @override
  State<FilesPage> createState() => FilesPageState();
}

class FilesPageState extends State<FilesPage> {
  String path = '';
  List<CloudItem> items = [];
  bool loading = true;
  bool? gridChoice;
  int tileSize = 1; // tiles: 0 small · 1 medium · 2 large (remembered)
  static const _tileW = [96.0, 150.0, 240.0];

  Future<void> _setView(String v) async {
    final p = await SharedPreferences.getInstance();
    setState(() {
      if (v == 'list') { gridChoice = false; } else { gridChoice = true; tileSize = int.parse(v); }
    });
    p.setInt('tile_size', tileSize);
  }
  String? error;
  String query = '';
  bool searching = false;
  int _homeTick = 0; // bumps on refresh so the home dashboard reloads
  final selected = <String>{};
  Map<String, int> dirSizes = {}; // folder name → bytes (added up on the server in the background)
  int _sizeGen = 0;

  /// sizes of the folders shown: asked once, then again a few times while the server is still adding up
  Future<void> _sizes() async {
    final g = ++_sizeGen;
    final at = path;
    dirSizes = {};
    if (at.isEmpty || query.isNotEmpty || !items.any((i) => i.isDir)) return;
    for (var k = 0; k < 20; k++) {
      try {
        final j = await Api.I.get('dir_sizes', {'path': at});
        if (!mounted || g != _sizeGen || path != at) return;
        setState(() => dirSizes = {for (final e in (j['sizes'] as Map).entries) '${e.key}': (e.value as num).toInt()});
        if (j['pending'] != true) return;
      } catch (_) {
        return;
      }
      await Future.delayed(Duration(seconds: k < 5 ? 2 : 6));
    }
  }

  @override
  void initState() {
    super.initState();
    refreshPublicPage();
    SharedPreferences.getInstance().then((p) { final t = p.getInt('tile_size'); if (t != null && mounted) setState(() => tileSize = t.clamp(0, 2)); });
    _load();
    UploadCenter.I.onFolderChanged = (f) {
      if (f == path && mounted) _load(quiet: true);
    };
  }

  bool get grid {
    if (gridChoice != null) return gridChoice!;
    final media = items.where((i) => i.kind != null).length;
    return path.isNotEmpty && media > 0 && media >= items.length / 2;
  }

  /// open a folder from outside (Places)
  void openPath(String p) => _go(p);

  Future<void> _load({bool quiet = false}) async {
    filesPath.value = path;
    if (!quiet) setState(() { loading = true; error = null; });
    try {
      final l = query.isEmpty ? await Api.I.list(path) : await Api.I.search(path, query);
      if (!mounted) return;
      setState(() { items = l; if (path.isEmpty) _homeTick++; selected.removeWhere((p) => !l.any((i) => i.path == p)); });
      _sizes();
    } on ApiError catch (e) {
      if (e.status == 401 && mounted) return signOut(context);
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _go(String p) {
    path = p;
    query = '';
    searching = false;
    selected.clear();
    _load();
  }

  bool get _canGoUp => path.isNotEmpty || query.isNotEmpty || selected.isNotEmpty;
  void _up() {
    if (selected.isNotEmpty) return setState(selected.clear);
    if (query.isNotEmpty) { query = ''; searching = false; _load(); return; }
    _go(path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '');
  }

  // ----- dialogs -----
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

  Future<void> _info(CloudItem it) => showFileInfo(context, it);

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
        icon: const Icon(Icons.delete_forever_rounded, color: Colors.red, size: 36),
        title: Text('Delete $what?'),
        content: const Text('This permanently deletes it from the server. Folders are deleted with everything inside. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Transfer.track('Deleting…', () => Api.I.delete(paths));
      if (mounted) toast(context, 'Deleted');
      _load();
    } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _moveCopy(List<String> paths, bool move) async {
    final dest = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: path, title: move ? 'Move to' : 'Copy to'));
    if (dest == null) return;
    if (!await Activity.confirmIfBusy(context)) return;
    try {
      await Transfer.track(move ? 'Moving ${paths.length} item(s)…' : 'Copying ${paths.length} item(s)…',
          () => move ? Api.I.move(paths, dest) : Api.I.copy(paths, dest),
          onStop: () async { await Api.I.get('copy_stop'); }, serverKind: move ? 'move' : 'copy');
      if (mounted) toast(context, move ? 'Moved' : 'Copied');
      _load();
    } catch (e) { if (mounted) toast(context, '$e'); }
  }

  Future<void> _share(String p) async {
    try {
      final link = await Api.I.shareLink(p);
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) toast(context, 'Share link copied');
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

  Future<void> _downloadAndOpen(CloudItem it) async {
    final dir = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
    final dlDir = Directory('${dir.path}/Downloads');
    await dlDir.create(recursive: true);
    final dest = File('${dlDir.path}/${it.name}');
    Transfer.I.begin('Downloading ${it.name}');
    int last = 0;
    try {
      await Api.I.download(it.path, dest, onProgress: (g, t) {
        Transfer.I.addBytes(g - last);
        last = g;
      });
      await OpenFilex.open(dest.path);
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      Transfer.I.end();
    }
  }

  Future<void> _stream(CloudItem it) async {
    if (is360File(it.name)) return View360Screen.open(context, it.path, it.name);
    final u = await Api.I.downloadUrl(it.path);
    if (!mounted) return;
    if (it.kind == 'video') return VideoScreen.open(context, '$u&inline=1', it.name);
    await launchUrl(Uri.parse('$u&inline=1'), mode: LaunchMode.externalApplication);
  }

  void _open(CloudItem it) {
    if (it.isDir) return _go(it.path);
    if (it.kind == 'image' || it.kind == 'video') {
      final media = items.where((i) => i.kind == 'image' || i.kind == 'video').toList();
      final n = media.length;
      Navigator.push(context, MaterialPageRoute(builder: (_) => MediaViewer(items: media, index: media.indexOf(it))))
          .then((_) { if (media.length != n && mounted) _load(); });
      return;
    }
    _downloadAndOpen(it);
  }

  void _itemMenu(CloudItem it) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: 40),
              title: Text(it.name, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('${it.isDir ? (dirSizes[it.name] != null ? 'Folder · ${fmtSize(dirSizes[it.name]!)}' : 'Folder') : fmtSize(it.size)}\n📍 /${it.path}',
                  maxLines: 3, overflow: TextOverflow.ellipsis),
            ),
            const Divider(),
            ListTile(leading: const Icon(Icons.info_outline_rounded), title: const Text('Info'), subtitle: const Text('Size, contents, date, location'),
                onTap: () { Navigator.pop(c); _info(it); }),
            if (it.isDir || it.isDrive) ListTile(leading: const Icon(Icons.analytics_rounded), title: const Text('Properties & compare'),
                subtitle: const Text('Pictures, videos, files · what is still to copy'),
                onTap: () { Navigator.pop(c); showFolderProps(context, it.path); }),
            if (!it.isDir) ListTile(leading: const Icon(Icons.share_rounded), title: const Text('Share to an app'), subtitle: const Text('Edit in Snapseed, send on WhatsApp…'),
                onTap: () { Navigator.pop(c); ShareFiles.share(context, [it]); }),
            if (!it.isDir) ListTile(leading: const Icon(Icons.open_in_new_rounded), title: const Text('Open with…'),
                onTap: () { Navigator.pop(c); ShareFiles.openWith(context, it); }),
            if (!it.isDir) ListTile(leading: const Icon(Icons.download_rounded), title: const Text('Download & open'), onTap: () { Navigator.pop(c); _downloadAndOpen(it); }),
            if (it.kind == 'video') ListTile(leading: const Icon(Icons.play_circle_rounded), title: const Text('Play (stream)'), onTap: () { Navigator.pop(c); _stream(it); }),
            if (!it.isDir) ListTile(leading: const Icon(Icons.photo_album_rounded), title: const Text('Add to album'),
                onTap: () { Navigator.pop(c); Albums.addTo(context, [it.path]); }),
            if (it.kind == 'video') ListTile(leading: const Icon(Icons.tv_rounded), title: const Text('Add to TV'), onTap: () { Navigator.pop(c); _addToTv([it.path]); }),
            ListTile(leading: const Icon(Icons.link_rounded), title: const Text('Copy share link'), onTap: () { Navigator.pop(c); _share(it.path); }),
            if (publicPageOn.value && publicSharing.value)
            ListTile(leading: const Icon(Icons.public_rounded), title: const Text('Show on public page'), subtitle: const Text('Anyone with the address can see and download it'),
                onTap: () async {
                  Navigator.pop(c);
                  try {
                    final r = await Api.I.post('pub_add', {'path': it.path});
                    if (mounted) toast(context, r['on'] == true ? 'On the public page' : 'Added');
                  } catch (e) { if (mounted) toast(context, '$e'); }
                }),
            if (it.isDir) ListTile(leading: const Icon(Icons.photo_library_rounded), title: const Text('Show in Photos'), subtitle: const Text('Its photos & videos appear in My photos and albums'),
                onTap: () async {
                  Navigator.pop(c);
                  try { await Api.I.post('photo_folders', {'add': it.path}); if (mounted) toast(context, 'Added to Photos'); } catch (e) { if (mounted) toast(context, '$e'); }
                }),
            if (it.isDir) ListTile(leading: const Icon(Icons.content_copy_rounded), title: const Text('Find duplicates in this folder'),
                onTap: () { Navigator.pop(c); Navigator.push(context, MaterialPageRoute(builder: (_) => DuplicatesScreen(path: it.path))).then((_) => _load()); }),
            ListTile(leading: const Icon(Icons.edit_rounded), title: const Text('Rename'), onTap: () { Navigator.pop(c); _rename(it); }),
            ListTile(leading: const Icon(Icons.drive_file_move_rounded), title: const Text('Move'), onTap: () { Navigator.pop(c); _moveCopy([it.path], true); }),
            ListTile(leading: const Icon(Icons.copy_rounded), title: const Text('Copy'), onTap: () { Navigator.pop(c); _moveCopy([it.path], false); }),
            ListTile(leading: const Icon(Icons.delete_rounded, color: Colors.red), title: const Text('Delete', style: TextStyle(color: Colors.red)),
                onTap: () { Navigator.pop(c); _delete([it.path]); }),
          ]),
        ),
      ),
    );
  }

  // ----- uploads (skip files already on the cloud) -----
  Future<void> _uploadMedia() async {
    final picked = await Navigator.push<List>(context, MaterialPageRoute(builder: (_) => MediaPicker(title: 'Upload to /$path', isOnCloud: BackupService.I.isDone)));
    if (picked == null || picked.isEmpty) return;
    final folder = path;
    final assets = picked.cast<AssetEntity>();
    // Picked from several phone albums? Offer to keep them apart: <folder>/Screenshots, <folder>/DJI Album …
    final albums = <String, int>{};
    for (final a in assets) {
      final n = BackupService.albumOf(a) ?? 'Other';
      albums[n] = (albums[n] ?? 0) + 1;
    }
    var keep = false;
    if (albums.length > 1 && mounted) {
      final names = albums.entries.map((e) => '• ${e.key} (${e.value})').join('\n');
      final v = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Keep albums as folders?'),
          content: Text('These come from ${albums.length} albums on your phone:\n\n$names\n\n'
              'Put each album in its own folder inside /$folder, or everything together?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('All together')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Album folders')),
          ],
        ),
      );
      if (v == null) return;
      keep = v;
    }
    UpPlaces.remember(folder);
    UploadCenter.I.addFiles(await itemsFromAssets(assets, (a) => keep ? '$folder/${BackupService.albumOf(a) ?? 'Other'}' : folder));
  }

  Future<void> _uploadFiles() async {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (r == null) return;
    final folder = path;
    UpPlaces.remember(folder);
    UploadCenter.I.addFiles([
      for (final f in r.files.where((f) => f.path != null)) UpItem(File(f.path!), f.name, folder),
    ]);
  }

  /// side menu "Upload file": into the folder you are in — or pick one first
  Future<void> uploadHere() async {
    if (path.isEmpty || query.isNotEmpty) {
      final p = await showDialog<String>(context: context, builder: (_) => const FolderPicker(start: '', title: 'Upload into which folder?'));
      if (p == null || p.isEmpty || !mounted) return;
      openPath(p);
      await Future.delayed(const Duration(milliseconds: 600));   // let the folder open
      if (!mounted) return;
    }
    _addMenu();
  }

  void _addMenu() {
    if (path.isEmpty || query.isNotEmpty) {
      toast(context, 'Open a drive or folder first');
      return;
    }
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Add to /$path', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text('Files already on the cloud are skipped automatically.', style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12)),
            const SizedBox(height: 14),
            Row(children: [
              _bigAction(c, Icons.photo_library_rounded, 'Photos &\nvideos', const [Color(0xFF34D399), Color(0xFF059669)], _uploadMedia),
              const SizedBox(width: 10),
              _bigAction(c, Icons.upload_file_rounded, 'Any\nfiles', const [Color(0xFF60A5FA), Color(0xFF2563EB)], _uploadFiles),
              const SizedBox(width: 10),
              _bigAction(c, Icons.create_new_folder_rounded, 'New\nfolder', const [Color(0xFFFBBF24), Color(0xFFF59E0B)], _newFolder),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _bigAction(BuildContext c, IconData ic, String label, List<Color> g, VoidCallback fn) => Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () { Navigator.pop(c); fn(); },
          child: Container(
            height: 104,
            decoration: BoxDecoration(gradient: LinearGradient(colors: g), borderRadius: BorderRadius.circular(18)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(ic, color: Colors.white, size: 32),
              const SizedBox(height: 6),
              Text(label, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, height: 1.15)),
            ]),
          ),
        ),
      );

  // ----- UI -----
  Widget _thumb(CloudItem it, {double size = 44}) {
    if (it.thumb != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.22),
        child: RetryImage(Api.I.url(it.thumb!), width: size, height: size, cacheWidth: 320,
            fallback: () => FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: size)),
      );
    }
    return FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: size);
  }

  void _tap(CloudItem it) {
    if (it.isDrive) return _go(it.path);
    if (selected.isNotEmpty) {
      setState(() => selected.contains(it.path) ? selected.remove(it.path) : selected.add(it.path));
    } else {
      _open(it);
    }
  }

  void _long(CloudItem it) {
    if (!it.isDrive) setState(() => selected.add(it.path));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_canGoUp,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) _up(); },
      child: Scaffold(
        floatingActionButton: path.isEmpty || query.isNotEmpty
            ? null
            : FloatingActionButton.extended(onPressed: _addMenu, icon: const Icon(Icons.add_rounded), label: const Text('Add')),
        body: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(cacheExtent: 1600, slivers: [
            SliverToBoxAdapter(child: selected.isNotEmpty ? _selHeader() : _header()),
            ..._content(),
            const SliverToBoxAdapter(child: BrandFooter(appVersion)),
            const SliverToBoxAdapter(child: SizedBox(height: 70)),
          ]),
        ),
      ),
    );
  }

  Widget _header() {
    final parts = path.isEmpty ? <String>[] : path.split('/');
    return GradientHeader(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (path.isNotEmpty || query.isNotEmpty)
            IconButton(icon: const Icon(Icons.arrow_back_rounded, color: Colors.white), onPressed: _up)
          else ...[
            if (!Screen.wide(context))
              IconButton(tooltip: 'Places', icon: const Icon(Icons.menu_rounded, color: Colors.white), onPressed: () => homeShellKey.currentState?.openDrawer()),
            const O2Logo(size: 34),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: searching
                ? TextField(
                    autofocus: true,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: Brand.gold,
                    decoration: const InputDecoration(hintText: 'Search names or places (dubai, kerala)…', hintStyle: TextStyle(color: Colors.white54), border: InputBorder.none),
                    onSubmitted: (v) { query = v.trim(); _load(); },
                  )
                : Text(query.isNotEmpty ? '“$query”' : (path.isEmpty ? 'Home' : parts.last),
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (!searching && (path.isEmpty || Screen.wide(context))) const ConnChip(),
          IconButton(
            icon: Icon(searching ? Icons.close_rounded : Icons.search_rounded, color: Colors.white),
            onPressed: () => setState(() { searching = !searching; if (!searching && query.isNotEmpty) { query = ''; _load(); } }),
          ),
          if (path.isNotEmpty && query.isEmpty && !searching)
            ListenableBuilder(
              listenable: Favorites.I,
              builder: (_, __) {
                final fav = Favorites.I.has(path);
                return IconButton(
                  tooltip: fav ? 'Remove from favourites' : 'Add to favourites',
                  icon: Icon(fav ? Icons.star_rounded : Icons.star_border_rounded, color: fav ? Brand.gold : Colors.white),
                  onPressed: () async {
                    if (fav) {
                      final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
                        title: const Text('Remove from favourites?'),
                        content: const Text('Only the shortcut on the home page is removed — the folder and files stay.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
                        ],
                      ));
                      if (ok != true) return;
                    }
                    await Favorites.I.toggle(path);
                    if (!fav && mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Added to favourites on the home page')));
                  },
                );
              },
            ),
          if (path.isNotEmpty)
            // view: list, or tiles small / medium / large
            PopupMenuButton<String>(
              tooltip: 'View',
              icon: Icon(grid ? (tileSize == 0 ? Icons.apps_rounded : tileSize == 1 ? Icons.grid_view_rounded : Icons.view_module_rounded) : Icons.view_list_rounded, color: Colors.white),
              onSelected: _setView,
              itemBuilder: (_) => [
                for (final (v, ic, t) in const [
                  ('list', Icons.view_list_rounded, 'List'),
                  ('0', Icons.apps_rounded, 'Small tiles'),
                  ('1', Icons.grid_view_rounded, 'Medium tiles'),
                  ('2', Icons.view_module_rounded, 'Large tiles'),
                ])
                  CheckedPopupMenuItem(
                    value: v,
                    checked: v == 'list' ? !grid : grid && tileSize == int.parse(v),
                    child: Row(children: [Icon(ic, size: 20), const SizedBox(width: 10), Text(t)]),
                  ),
              ],
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
            onSelected: (v) {
              if (v == 'props') showFolderProps(context, path);
              if (v == 'dup') Navigator.push(context, MaterialPageRoute(builder: (_) => DuplicatesScreen(path: path))).then((_) => _load());
            },
            itemBuilder: (_) => [
              if (path.isNotEmpty) const PopupMenuItem(value: 'props', child: Text('Properties & compare')),
              PopupMenuItem(value: 'dup', child: Text(path.isEmpty ? 'Find duplicates (all drives)' : 'Find duplicates here')),
            ],
          ),
          const TopActions(),
        ]),
        if (parts.isNotEmpty && query.isEmpty)
          SizedBox(
            height: 34,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              _crumb('Drives', ''),
              for (var i = 0; i < parts.length; i++) ...[
                const Icon(Icons.chevron_right_rounded, color: Colors.white54, size: 18),
                _crumb(parts[i], parts.sublist(0, i + 1).join('/')),
              ],
            ]),
          ),
      ]),
    );
  }

  Widget _crumb(String label, String p) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _go(p),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Text(label, style: TextStyle(color: p == path ? Brand.gold : Colors.white70, fontWeight: FontWeight.w600)),
        ),
      );

  Widget _selHeader() => Container(
        color: Theme.of(context).colorScheme.primaryContainer,
        child: SafeArea(
          bottom: false,
          child: Row(children: [
            IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(selected.clear)),
            Expanded(child: Text('${selected.length} selected', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            IconButton(tooltip: 'Select all', icon: const Icon(Icons.select_all_rounded),
                onPressed: () => setState(() => selected.addAll(items.where((i) => !i.isDrive).map((i) => i.path)))),
            IconButton(tooltip: 'Add to album', icon: const Icon(Icons.photo_album_rounded),
                onPressed: () async {
                  final files = items.where((i) => selected.contains(i.path) && !i.isDir).map((i) => i.path).toList();
                  await Albums.addTo(context, files);
                  if (mounted) setState(selected.clear);
                }),
            IconButton(tooltip: 'Share to an app', icon: const Icon(Icons.share_rounded),
                onPressed: () => ShareFiles.share(context, items.where((i) => selected.contains(i.path)).toList())),
            IconButton(tooltip: 'Add to TV', icon: const Icon(Icons.tv_rounded), onPressed: () => _addToTv(selected.toList())),
            IconButton(tooltip: 'Move', icon: const Icon(Icons.drive_file_move_rounded), onPressed: () => _moveCopy(selected.toList(), true)),
            IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy_rounded), onPressed: () => _moveCopy(selected.toList(), false)),
            IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_rounded, color: Colors.red), onPressed: () => _delete(selected.toList())),
          ]),
        ),
      );

  List<Widget> _content() {
    if (loading && items.isEmpty) return [const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()))];
    if (error != null) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cloud_off_rounded, size: 56, color: Colors.grey),
            const SizedBox(height: 8),
            Text(error!, textAlign: TextAlign.center),
            TextButton(onPressed: _load, child: const Text('Retry')),
          ])),
        )
      ];
    }
    if (items.isEmpty) {
      return [
        const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.folder_open_rounded, size: 64, color: Brand.orange),
            SizedBox(height: 8),
            Text('This folder is empty', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            Text('Tap Add to upload photos, videos or files', style: TextStyle(color: Colors.grey)),
          ])),
        )
      ];
    }
    // Home: dashboard (storage, quick actions, last 7 days, favourites, recently added)
    if (path.isEmpty && query.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: HomeDashboard(key: ValueKey(_homeTick), drives: items, open: _go, onSearch: () => setState(() => searching = true)),
        ),
      ];
    }
    if (grid) {
      return [
        SliverPadding(
          padding: const EdgeInsets.all(6),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: _tileW[tileSize], mainAxisSpacing: tileSize == 0 ? 3 : 6, crossAxisSpacing: tileSize == 0 ? 3 : 6),
            delegate: SliverChildBuilderDelegate((_, i) => _gridTile(items[i]), childCount: items.length),
          ),
        ),
      ];
    }
    // List; on the big screen it becomes two columns
    final twoCol = Screen.extraWide(context);
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
        sliver: twoCol
            ? SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 520, mainAxisExtent: 74, crossAxisSpacing: 8),
                delegate: SliverChildBuilderDelegate((_, i) => _row(items[i]), childCount: items.length),
              )
            : SliverList(delegate: SliverChildBuilderDelegate((_, i) => _row(items[i]), childCount: items.length)),
      ),
    ];
  }

  Widget _gridTile(CloudItem it) {
    final sel = selected.contains(it.path);
    return GestureDetector(
      onTap: () => _tap(it),
      onLongPress: () => _long(it),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(fit: StackFit.expand, children: [
          Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: it.thumb != null
                ? _thumb(it, size: tileSize == 2 ? 320 : tileSize == 1 ? 200 : 130)
                : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: [34.0, 52.0, 76.0][tileSize]),
                    if (tileSize > 0 || it.isDir)
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: Text(it.name, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: TextStyle(fontSize: [10.0, 12.0, 14.0][tileSize])),
                      ),
                  ]),
          ),
          // large tiles: the name on photos too
          if (tileSize == 2 && it.thumb != null)
            Positioned(left: 0, right: 0, bottom: 0, child: Container(
              padding: const EdgeInsets.fromLTRB(8, 14, 8, 6),
              decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black54])),
              child: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600)),
            )),
          if (it.kind == 'video') const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, shadows: [Shadow(blurRadius: 4)])),
          if (sel) Container(color: Brand.blue.withOpacity(0.35), child: const Center(child: Icon(Icons.check_circle_rounded, color: Colors.white, size: 34))),
        ]),
      ),
    );
  }

  Widget _row(CloudItem it) {
    final d = DateTime.fromMillisecondsSinceEpoch(it.mtime * 1000);
    final sel = selected.contains(it.path);
    final ds = it.isDir ? dirSizes[it.name] : null;
    final sub = '${it.isDir ? (ds != null ? 'Folder · ${fmtSize(ds)}' : 'Folder') : fmtSize(it.size)} · ${d.day}/${d.month}/${d.year}${query.isNotEmpty ? ' · /${it.path}' : ''}';
    return Card(
      color: sel ? Theme.of(context).colorScheme.primaryContainer : null,
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(10, 0, 0, 0),
        leading: sel ? const SizedBox(width: 44, height: 44, child: Icon(Icons.check_circle_rounded, color: Brand.blue, size: 32)) : _thumb(it),
        title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        trailing: IconButton(icon: const Icon(Icons.more_vert_rounded), onPressed: () => _itemMenu(it)),
        onTap: () => _tap(it),
        onLongPress: () => _long(it),
      ),
    );
  }
}

// ======================= Folder picker =======================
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

  /// make a folder here and go into it
  Future<void> _newFolder() async {
    final c = TextEditingController();
    final n = await showDialog<String>(context: context, builder: (d) => AlertDialog(
      title: const Text('New folder'),
      content: TextField(controller: c, autofocus: true, textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Name', helperText: 'Inside /$at', border: const OutlineInputBorder(), isDense: true),
          onSubmitted: (v) => Navigator.pop(d, v.trim())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Create')),
      ],
    ));
    if (n == null || n.isEmpty || !mounted) return;
    try {
      await Api.I.mkdir(at, n);
      at = '$at/$n';
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        height: 340,
        child: Column(children: [
          Align(alignment: Alignment.centerLeft, child: Text('/$at', style: const TextStyle(color: Colors.grey))),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(children: [
                    if (at.isNotEmpty) ListTile(leading: const Icon(Icons.arrow_upward_rounded), title: const Text('Up'), onTap: () {
                      at = at.contains('/') ? at.substring(0, at.lastIndexOf('/')) : '';
                      _load();
                    }),
                    for (final d in dirs)
                      ListTile(leading: FileTypeIcon(name: d.name, type: d.type, size: 34), title: Text(d.name), onTap: () { at = d.path; _load(); }),
                    if (dirs.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No sub-folders', style: TextStyle(color: Colors.grey))),
                  ]),
          ),
        ]),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton.icon(onPressed: at.isEmpty ? null : _newFolder, icon: const Icon(Icons.create_new_folder_rounded), label: const Text('New folder')),
        Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          const SizedBox(width: 4),
          FilledButton(onPressed: at.isEmpty ? null : () => Navigator.pop(context, at), child: const Text('Here')),
        ]),
      ],
    );
  }
}
