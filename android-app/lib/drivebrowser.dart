import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'api.dart';
import 'docs.dart';
import 'localdrive.dart';
import 'theme.dart';
import 'videoplayer.dart';

// ======================= what is on the drive =======================
const _photoExt = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif', 'bmp', 'dng', 'insp'};
const _videoExt = {'mp4', 'mov', 'mkv', 'm4v', 'avi', '3gp', 'mts', 'm2ts', 'webm', 'insv'};
const _skip = {'android', 'lost.dir', 'system volume information', r'$recycle.bin'};
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

class LocalMedia {
  final String path;
  final int size;
  final DateTime date;
  final bool video;
  final String album;
  LocalMedia(this.path, this.size, this.date, this.video, this.album);
  String get name => path.split('/').last;
}

class DriveIndex {
  final List<LocalMedia> all;
  late List<LocalMedia> photos, videos;
  late Map<String, List<LocalMedia>> albums;
  DriveIndex(this.all) { _split(); }

  void _split() {
    photos = all.where((m) => !m.video).toList();
    videos = all.where((m) => m.video).toList();
    final m = SplayTreeMap<String, List<LocalMedia>>((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    for (final x in all) { (m[x.album] ??= []).add(x); }
    albums = m;
  }

  /// files deleted from the drive: take them out of every list
  void remove(Set<String> paths) { all.removeWhere((m) => paths.contains(m.path)); _split(); }

  int get photoBytes => photos.fold(0, (n, m) => n + m.size);
  int get videoBytes => videos.fold(0, (n, m) => n + m.size);
  static int bytesOf(Iterable<LocalMedia> l) => l.fold(0, (n, m) => n + m.size);

  /// folder -> (folder date, media files [name, size, date ms, video 0/1], sub-folders)
  /// Saved on the phone, so the drive opens at once next time; a re-check only reads folders that changed.
  Map<String, (int, List<List>, List<String>)> dirs = {};

  static Future<File> _file(String root) async =>
      File('${(await getApplicationSupportDirectory()).path}/drive_${sha1.convert(utf8.encode(root))}.json');

  static DriveIndex _fromDirs(String root, Map<String, (int, List<List>, List<String>)> dirs) {
    final out = <LocalMedia>[];
    dirs.forEach((dir, e) {
      final rel = dir.length > root.length ? dir.substring(root.length + 1).split('/') : <String>[];
      final album = albumOf(rel);
      for (final f in e.$2) {
        out.add(LocalMedia('$dir/${f[0]}', (f[1] as num).toInt(), DateTime.fromMillisecondsSinceEpoch((f[2] as num).toInt()), f[3] == 1, album));
      }
    });
    out.sort((a, b) => b.date.compareTo(a.date));
    return DriveIndex(out)..dirs = dirs;
  }

  /// What we saw last time (instant), or null
  static Future<DriveIndex?> saved(String root) async {
    if (_cache[root] != null) return _cache[root];
    try {
      final j = jsonDecode(await (await _file(root)).readAsString()) as Map;
      final dirs = <String, (int, List<List>, List<String>)>{};
      (j['dirs'] as Map).forEach((k, v) => dirs[k as String] = ((v[0] as num).toInt(), (v[1] as List).cast<List>(), (v[2] as List).cast<String>()));
      return _cache[root] = _fromDirs(root, dirs);
    } catch (_) {
      return null;
    }
  }

  static final Map<String, DriveIndex> _cache = {}; // per drive, until "refresh"

  /// Album of a file from its folders — the same layout Pi Cloud uses:
  ///   Camera Backup/<phone>/<album>/<YYYY-MM>/x   ·   Camera Import/<device>/<Photos|Videos>/<YYYY-MM>/x
  ///   Google Photos (from Google)/<album>/<YYYY-MM>/x   ·   anything else: the folder it is in
  static String albumOf(List<String> dirs) {
    var d = List.of(dirs);
    if (d.isNotEmpty && RegExp(r'^\d{4}(-\d{2})?$').hasMatch(d.last)) d.removeLast();
    if (d.isNotEmpty && {'photos', 'videos', 'other files'}.contains(d.last.toLowerCase()) && d.length > 1) d.removeLast();
    return d.isEmpty ? 'Drive' : d.last;
  }

  /// Read the drive. Folders whose date did not change since last time are taken from the saved list
  /// (no reading at all); [full] reads everything again.
  static Future<DriveIndex> load(String root, {bool full = false, void Function(int)? progress}) async {
    final old = full ? const <String, (int, List<List>, List<String>)>{} : ((await saved(root))?.dirs ?? const {});
    final dirs = <String, (int, List<List>, List<String>)>{};
    var n = 0;
    Future<void> walk(String path) async {
      int mt;
      try { mt = (await Directory(path).stat()).modified.millisecondsSinceEpoch; } catch (_) { return; }
      var e = old[path];
      if (e == null || e.$1 != mt) {
        final files = <List>[];
        final subs = <String>[];
        try {
          await for (final x in Directory(path).list(followLinks: false)) {
            final name = x.path.split('/').last;
            if (name.startsWith('.')) continue;
            if (x is Directory) {
              if (!_skip.contains(name.toLowerCase())) subs.add(name);
            } else if (x is File) {
              final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
              final video = _videoExt.contains(ext);
              if (!video && !_photoExt.contains(ext)) continue;
              try {
                final st = await x.stat();
                files.add([name, st.size, st.modified.millisecondsSinceEpoch, video ? 1 : 0]);
              } catch (_) {}
            }
          }
        } catch (_) {}
        e = (mt, files, subs);
      }
      dirs[path] = e;
      n += e.$2.length;
      progress?.call(n);
      for (final d in e.$3) { await walk('$path/$d'); }
    }
    await walk(root);
    final idx = _fromDirs(root, dirs);
    _cache[root] = idx;
    try {
      await (await _file(root)).writeAsString(jsonEncode({'dirs': dirs.map((k, v) => MapEntry(k, [v.$1, v.$2, v.$3]))}));
    } catch (_) {}
    return idx;
  }
}

// ======================= fast previews (Android's thumbnailer, cached on the phone) =======================
class LocalThumbs {
  static const _ch = MethodChannel('picloud/bg');
  static Future<Directory>? _dir;
  static Future<Directory> dir() => _dir ??= () async {
        final d = Directory('${(await getApplicationSupportDirectory()).path}/lthumbs'); // not cleared by Android
        await d.create(recursive: true);
        return d;
      }();
  // newest request first; tiles scrolled away are skipped
  static int _running = 0;
  static final _waiting = Queue<Completer<void>>();
  static final Map<String, int> wanted = {};
  static Future<void> _slot() async {
    if (_running < 4) { _running++; return; }
    final c = Completer<void>();
    _waiting.addLast(c);
    await c.future;
  }
  static void _free() { if (_waiting.isNotEmpty) { _waiting.removeLast().complete(); } else { _running--; } }

  static Future<File> _f(String path, int mtime) async => File('${(await dir()).path}/${sha1.convert(utf8.encode('$path|$mtime'))}.jpg');

  /// Make previews in the background (one at a time, only while nothing on screen is waiting),
  /// newest first, so the next visit shows every thumbnail at once.
  static Future<void> warm(List<LocalMedia> list, bool Function() alive) async {
    for (final m in list) {
      if (!alive()) return;
      final f = await _f(m.path, m.date.millisecondsSinceEpoch);
      if (await f.exists()) continue;
      while (alive() && (_running > 0 || _waiting.isNotEmpty)) { await Future.delayed(const Duration(milliseconds: 250)); }
      if (!alive()) return;
      try { await get(m.path, m.date.millisecondsSinceEpoch, background: true); } catch (_) {}
    }
  }

  static Future<Uint8List> get(String path, int mtime, {bool background = false}) async {
    final f = await _f(path, mtime);
    if (await f.exists()) return f.readAsBytes();
    await _slot();
    try {
      if (!background && !wanted.containsKey(path)) throw const _Skip();
      final b = await _ch.invokeMethod<Uint8List>('thumb', {'path': path, 'size': 320});
      if (b == null || b.isEmpty) throw const _NoThumb();
      await f.writeAsBytes(b);
      return b;
    } finally {
      _free();
    }
  }
}

class _Skip implements Exception { const _Skip(); }
class _NoThumb implements Exception { const _NoThumb(); }

class _ThumbProvider extends ImageProvider<_ThumbProvider> {
  final String path;
  final int mtime;
  _ThumbProvider(this.path, this.mtime);
  @override
  Future<_ThumbProvider> obtainKey(ImageConfiguration c) => SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(_ThumbProvider key, ImageDecoderCallback decode) => OneFrameImageStreamCompleter(() async {
        final b = await LocalThumbs.get(path, mtime);
        final codec = await decode(await ui.ImmutableBuffer.fromUint8List(b));
        return ImageInfo(image: (await codec.getNextFrame()).image);
      }());
  @override
  bool operator ==(Object o) => o is _ThumbProvider && o.path == path && o.mtime == mtime;
  @override
  int get hashCode => Object.hash(path, mtime);
}

class LocalThumb extends StatefulWidget {
  final LocalMedia m;
  const LocalThumb(this.m, {super.key});
  @override
  State<LocalThumb> createState() => _LocalThumbState();
}

class _LocalThumbState extends State<LocalThumb> {
  int retry = 0;
  @override
  void initState() { super.initState(); LocalThumbs.wanted[widget.m.path] = (LocalThumbs.wanted[widget.m.path] ?? 0) + 1; }
  @override
  void dispose() {
    final n = (LocalThumbs.wanted[widget.m.path] ?? 1) - 1;
    n <= 0 ? LocalThumbs.wanted.remove(widget.m.path) : LocalThumbs.wanted[widget.m.path] = n;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surfaceContainerHighest;
    final m = widget.m;
    return Stack(fit: StackFit.expand, children: [
      Image(
        key: ValueKey('${m.path}#$retry'),
        image: _ThumbProvider(m.path, m.date.millisecondsSinceEpoch),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        frameBuilder: (_, child, frame, sync) => sync
            ? child
            : ColoredBox(color: frame == null ? bg : Colors.transparent,
                child: AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 160), child: child)),
        errorBuilder: (_, e, __) {
          if (e is _Skip && retry < 3) Future.microtask(() { if (mounted) setState(() => retry++); });
          return ColoredBox(color: bg, child: Icon(m.video ? Icons.movie_rounded : Icons.image_rounded, color: Colors.grey));
        },
      ),
      if (m.video) const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 22, shadows: [Shadow(blurRadius: 4)])),
    ]);
  }
}

/// Open the USB drive / SD card plugged into this phone (asks which one if there are several). Works without internet.
Future<void> openUsbDrive(BuildContext context) async {
  final vols = (await PhoneVol.list()).where((v) => !v.primary).toList();
  if (!context.mounted) return;
  if (vols.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No USB drive or SD card found — plug one into the phone')));
    return;
  }
  var v = vols.first;
  if (vols.length > 1) {
    final pick = await showModalBottomSheet<PhoneVol>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final x in vols)
            ListTile(
              leading: const Icon(Icons.usb_rounded, color: Color(0xFFF97316)),
              title: Text(x.name),
              subtitle: Text('${fmtSize(x.free)} free of ${fmtSize(x.total)}'),
              onTap: () => Navigator.pop(c, x),
            ),
        ]),
      ),
    );
    if (pick == null) return;
    v = pick;
  }
  if (!context.mounted) return;
  await Navigator.push(context, MaterialPageRoute(builder: (_) => DriveBrowser(name: v.name, root: v.path)));
}

// ======================= the drive screen: Photos · Videos · Albums · Files =======================
class DriveBrowser extends StatefulWidget {
  final String name, root;
  final int initialTab;
  const DriveBrowser({super.key, required this.name, required this.root, this.initialTab = 0});
  @override
  State<DriveBrowser> createState() => _DriveBrowserState();
}

class _DriveBrowserState extends State<DriveBrowser> {
  DriveIndex? idx;
  int found = 0;
  bool access = true;
  bool checking = false; // quietly re-checking the drive for changes
  PhoneVol? vol;
  bool _alive = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _alive = false;
    super.dispose();
  }

  Future<void> _load({bool full = false}) async {
    await DocsBackup.I.checkAccess();
    if (!DocsBackup.I.access) { if (mounted) setState(() => access = false); return; }
    PhoneVol.list().then((v) { if (mounted) setState(() => vol = v.where((x) => x.path == widget.root).firstOrNull); });
    // 1) what we saw last time: shown at once
    final saved = full ? null : await DriveIndex.saved(widget.root);
    if (!mounted) return;
    setState(() { access = true; found = 0; checking = true; if (saved != null) idx = saved; if (full) idx = null; });
    // 2) re-check: only folders that changed are read again
    var last = DateTime(2000);
    final r = await DriveIndex.load(widget.root, full: full, progress: (n) {
      if (idx == null && mounted && DateTime.now().difference(last).inMilliseconds > 200) { last = DateTime.now(); setState(() => found = n); }
    });
    if (!mounted) return;
    setState(() { idx = r; checking = false; });
    // 3) previews for everything, in the background, newest first
    LocalThumbs.warm(r.all, () => _alive && mounted);
  }

  Widget _usage(DriveIndex i) {
    final v = vol;
    final p = i.photoBytes, vd = i.videoBytes;
    final total = v?.total ?? 0, free = v?.free ?? 0;
    final used = total > 0 ? total - free : p + vd;
    final other = (used - p - vd).clamp(0, used);
    Widget seg(int b, Color c) => total <= 0 || b <= 0 ? const SizedBox.shrink() : Expanded(flex: (b * 1000 ~/ total).clamp(1, 1000), child: Container(color: c));
    Widget key(Color c, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 4),
          Text(t, style: const TextStyle(fontSize: 11.5)),
        ]);
    const cp = Color(0xFF3B82F6), cv = Color(0xFF8B5CF6), co = Color(0xFFF59E0B);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (total > 0)
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: SizedBox(
              height: 8,
              child: Row(children: [
                seg(p, cp), seg(vd, cv), seg(other, co),
                Expanded(flex: (free * 1000 ~/ total).clamp(1, 1000), child: Container(color: Colors.grey.withOpacity(.2))),
              ]),
            ),
          ),
        const SizedBox(height: 5),
        Wrap(spacing: 12, runSpacing: 2, children: [
          key(cp, 'Photos ${fmtSize(p)}'),
          key(cv, 'Videos ${fmtSize(vd)}'),
          if (total > 0) key(co, 'Other ${fmtSize(other)}'),
          if (total > 0) key(Colors.grey.withOpacity(.4), 'Free ${fmtSize(free)} of ${fmtSize(total)}'),
          if (checking) const Text('· checking for changes…', style: TextStyle(fontSize: 11.5, color: Colors.grey)),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.name),
          actions: [IconButton(tooltip: 'Read the whole drive again', icon: const Icon(Icons.refresh_rounded), onPressed: () => _load(full: true))],
          bottom: TabBar(isScrollable: false, tabs: [
            Tab(icon: const Icon(Icons.photo_rounded), text: idx == null ? 'Photos' : 'Photos ${idx!.photos.length}'),
            Tab(icon: const Icon(Icons.videocam_rounded), text: idx == null ? 'Videos' : 'Videos ${idx!.videos.length}'),
            Tab(icon: const Icon(Icons.photo_album_rounded), text: idx == null ? 'Albums' : 'Albums ${idx!.albums.length}'),
            const Tab(icon: Icon(Icons.folder_rounded), text: 'Files'),
          ]),
        ),
        body: !access
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.folder_off_rounded, size: 56, color: Colors.grey),
                    const SizedBox(height: 12),
                    const Text('Pi Cloud needs “All files access” to show this drive.', textAlign: TextAlign.center),
                    const SizedBox(height: 14),
                    FilledButton.icon(onPressed: () async { await DocsBackup.I.askAccess(); }, icon: const Icon(Icons.lock_open_rounded), label: const Text('Allow file access')),
                    TextButton(onPressed: _load, child: const Text('Done — show the drive')),
                  ]),
                ),
              )
            : Column(children: [
                if (idx != null) _usage(idx!),
                Expanded(child: TabBarView(children: [
                _wait((i) => MediaGrid(items: i.photos, empty: 'No photos on this drive', onDelete: _delete)),
                _wait((i) => MediaGrid(items: i.videos, empty: 'No videos on this drive', onDelete: _delete)),
                _wait((i) => _Albums(i, onDelete: _delete)),
                LocalDriveScreen(name: widget.name, root: widget.root, embedded: true),
              ])),
              ]),
      ),
    );
  }

  /// Delete files from the drive (the grid / viewer has already asked you). Returns how many were deleted.
  Future<int> _delete(Set<String> paths) async {
    final gone = <String>{};
    for (final p in paths) {
      try { await File(p).delete(); gone.add(p); } catch (_) {}
    }
    idx?.remove(gone);
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${gone.length} deleted${gone.length < paths.length ? ', ${paths.length - gone.length} could not be deleted' : ''}')));
    }
    return gone.length;
  }

  Widget _wait(Widget Function(DriveIndex) b) => idx == null
      ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(found == 0 ? 'Reading the drive…' : 'Reading the drive… $found found'),
        ]))
      : b(idx!);
}

/// Grid grouped by month (newest first). Tap = viewer; long-press = select (then Share / Delete).
class MediaGrid extends StatefulWidget {
  final List<LocalMedia> items;
  final String empty;
  final Future<int> Function(Set<String> paths)? onDelete;
  const MediaGrid({super.key, required this.items, this.empty = 'Nothing here', this.onDelete});
  @override
  State<MediaGrid> createState() => _MediaGridState();
}

class _MediaGridState extends State<MediaGrid> {
  final sel = <String>{};

  Future<void> _deleteSel() async {
    final n = sel.length;
    final ok = await confirmLocalDelete(context, n);
    if (!ok || widget.onDelete == null) return;
    await widget.onDelete!(Set.of(sel));
    if (mounted) setState(sel.clear);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    sel.removeWhere((p) => !items.any((m) => m.path == p)); // deleted meanwhile
    if (items.isEmpty) return Center(child: Text(widget.empty));
    final groups = <String, List<int>>{};
    for (var i = 0; i < items.length; i++) {
      final d = items[i].date;
      (groups['${_months[d.month - 1]} ${d.year}'] ??= []).add(i);
    }
    final ext = Screen.wide(context) ? 140.0 : 110.0;
    final grid = CustomScrollView(cacheExtent: 1500, slivers: [
      for (final g in groups.entries) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 6, 6),
            child: Row(children: [
              Expanded(child: Text('${g.key}  ·  ${g.value.length}  ·  ${fmtSize(g.value.fold<int>(0, (n, i) => n + items[i].size))}',
                  style: const TextStyle(fontWeight: FontWeight.w700))),
              if (sel.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() {
                    final all = g.value.every((i) => sel.contains(items[i].path));
                    for (final i in g.value) { all ? sel.remove(items[i].path) : sel.add(items[i].path); }
                  }),
                  child: Text(g.value.every((i) => sel.contains(items[i].path)) ? 'Unselect month' : 'Select month'),
                ),
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: ext, mainAxisSpacing: 3, crossAxisSpacing: 3),
            delegate: SliverChildBuilderDelegate((_, k) {
              final i = g.value[k];
              final m = items[i];
              final on = sel.contains(m.path);
              return GestureDetector(
                onTap: () {
                  if (sel.isNotEmpty) { setState(() => on ? sel.remove(m.path) : sel.add(m.path)); return; }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => LocalViewer(items: items, index: i, onDelete: widget.onDelete)))
                      .then((_) { if (mounted) setState(() {}); });
                },
                onLongPress: widget.onDelete == null ? null : () => setState(() => on ? sel.remove(m.path) : sel.add(m.path)),
                child: Stack(fit: StackFit.expand, children: [
                  AnimatedPadding(
                    duration: const Duration(milliseconds: 120),
                    padding: EdgeInsets.all(on ? 8 : 0),
                    child: ClipRRect(borderRadius: BorderRadius.circular(on ? 10 : 4), child: LocalThumb(m)),
                  ),
                  if (sel.isNotEmpty)
                    Positioned(top: 4, left: 4,
                        child: Icon(on ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            color: on ? Brand.gold : Colors.white, size: 22, shadows: const [Shadow(blurRadius: 4)])),
                ]),
              );
            }, childCount: g.value.length),
          ),
        ),
      ],
      const SliverToBoxAdapter(child: SizedBox(height: 80)),
    ]);
    if (sel.isEmpty) return grid;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) { if (!did) setState(sel.clear); },
      child: Stack(children: [
        grid,
        Positioned(
          left: 10, right: 10, bottom: 10,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(18),
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(children: [
                IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close_rounded), onPressed: () => setState(sel.clear)),
                Expanded(child: Text('${sel.length} selected', style: const TextStyle(fontWeight: FontWeight.w700))),
                TextButton(onPressed: () => setState(() => sel.addAll(items.map((m) => m.path))), child: const Text('All')),
                IconButton(tooltip: 'Share', icon: const Icon(Icons.share_rounded),
                    onPressed: () => Share.shareXFiles(sel.take(100).map((p) => XFile(p)).toList())),
                IconButton(tooltip: 'Delete from the drive', icon: const Icon(Icons.delete_outline_rounded, color: Colors.red), onPressed: _deleteSel),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Every delete from a drive asks first (it is permanent: a USB drive has no recycle bin).
Future<bool> confirmLocalDelete(BuildContext context, int n) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.delete_forever_rounded, color: Colors.red, size: 36),
        title: Text('Delete $n ${n == 1 ? 'file' : 'files'} from the drive?'),
        content: const Text('They are deleted from the USB drive for good — a drive has no recycle bin. '
            'Copies in Pi Cloud or on your phone are not touched.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    ) ==
    true;

class _Albums extends StatelessWidget {
  final DriveIndex idx;
  final Future<int> Function(Set<String>)? onDelete;
  const _Albums(this.idx, {this.onDelete});
  @override
  Widget build(BuildContext context) {
    final albums = idx.albums.entries.toList()..sort((a, b) => b.value.first.date.compareTo(a.value.first.date));
    if (albums.isEmpty) return const Center(child: Text('No albums on this drive'));
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: Screen.wide(context) ? 200 : 170, mainAxisSpacing: 14, crossAxisSpacing: 12, childAspectRatio: .8),
      itemCount: albums.length,
      itemBuilder: (_, i) {
        final a = albums[i];
        final photos = a.value.where((m) => !m.video).length;
        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => StatefulBuilder(
                builder: (ctx, set) => Scaffold(
                  appBar: AppBar(title: Text(a.key)),
                  body: MediaGrid(
                    items: idx.albums[a.key] ?? const [],
                    empty: 'This album is empty now',
                    onDelete: onDelete == null ? null : (p) async { final n = await onDelete!(p); set(() {}); return n; },
                  ),
                ),
              ))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(16), child: LocalThumb(a.value.first))),
            const SizedBox(height: 6),
            Text(a.key, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('$photos photos · ${a.value.length - photos} videos · ${fmtSize(DriveIndex.bytesOf(a.value))}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          ]),
        );
      },
    );
  }
}

// ======================= viewer: zoom, ‹ › to step, videos play inside =======================
class LocalViewer extends StatefulWidget {
  final List<LocalMedia> items;
  final int index;
  final Future<int> Function(Set<String> paths)? onDelete;
  const LocalViewer({super.key, required this.items, required this.index, this.onDelete});
  @override
  State<LocalViewer> createState() => _LocalViewerState();
}

class _LocalViewerState extends State<LocalViewer> {
  late final List<LocalMedia> items = List.of(widget.items);
  late int i = widget.index;

  Future<void> _deleteThis() async {
    if (!await confirmLocalDelete(context, 1) || widget.onDelete == null) return;
    final m = items[i];
    final n = await widget.onDelete!({m.path});
    if (n == 0 || !mounted) return;
    setState(() {
      items.removeAt(i);
      if (i >= items.length) i = items.length - 1;
      tc.value = Matrix4.identity();
    });
    if (items.isEmpty) Navigator.pop(context);
  }
  final tc = TransformationController();
  bool zoomed = false;

  void _step(int d) {
    final n = i + d;
    if (n < 0 || n >= items.length) return;
    setState(() { i = n; tc.value = Matrix4.identity(); zoomed = false; });
  }

  @override
  Widget build(BuildContext context) {
    final m = items[i];
    final w = MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m.name, style: const TextStyle(fontSize: 15)),
          Text('${m.date.toString().substring(0, 16)} · ${fmtSize(m.size)} · ${i + 1} of ${items.length}',
              style: const TextStyle(fontSize: 11, color: Colors.white70)),
        ]),
        actions: [
          IconButton(tooltip: 'Share', icon: const Icon(Icons.share_rounded), onPressed: () => Share.shareXFiles([XFile(m.path)])),
          IconButton(tooltip: 'Open with…', icon: const Icon(Icons.open_in_new_rounded), onPressed: () => OpenFilex.open(m.path)),
          if (widget.onDelete != null)
            IconButton(tooltip: 'Delete from the drive', icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent), onPressed: _deleteThis),
        ],
      ),
      body: Stack(children: [
        Positioned.fill(
          child: m.video
              ? Stack(alignment: Alignment.center, children: [
                  Positioned.fill(child: LocalThumb(m)),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.navy, padding: const EdgeInsets.all(18)),
                    onPressed: () => VideoScreen.openFile(context, File(m.path)),
                    icon: const Icon(Icons.play_arrow_rounded, size: 30),
                    label: const Text('Play'),
                  ),
                ])
              // one photo at a time (no swiping) so pinch / pan / double-tap zoom have full control
              : GestureDetector(
                  onDoubleTap: () => setState(() {
                    zoomed = !zoomed;
                    tc.value = zoomed ? (Matrix4.identity()..scale(2.5)..translate(-MediaQuery.sizeOf(context).width * .3, -MediaQuery.sizeOf(context).height * .3)) : Matrix4.identity();
                  }),
                  child: InteractiveViewer(
                    key: ValueKey(m.path),
                    transformationController: tc,
                    maxScale: 8,
                    child: Center(
                      child: Image.file(File(m.path), fit: BoxFit.contain, cacheWidth: (w * 1.5).round().clamp(800, 4000),
                          gaplessPlayback: true,
                          frameBuilder: (_, child, frame, sync) => frame == null && !sync ? Stack(fit: StackFit.passthrough, children: [LocalThumb(m), child]) : child,
                          errorBuilder: (_, __, ___) => Column(mainAxisSize: MainAxisSize.min, children: [
                                const Icon(Icons.broken_image_rounded, color: Colors.white54, size: 48),
                                TextButton(onPressed: () => OpenFilex.open(m.path), child: const Text('Open with another app')),
                              ])),
                    ),
                  ),
                ),
        ),
        if (i > 0)
          Positioned(left: 4, top: 0, bottom: 0, child: Center(child: _arrow(Icons.chevron_left_rounded, () => _step(-1)))),
        if (i < items.length - 1)
          Positioned(right: 4, top: 0, bottom: 0, child: Center(child: _arrow(Icons.chevron_right_rounded, () => _step(1)))),
      ]),
    );
  }

  Widget _arrow(IconData ic, VoidCallback f) => Material(
        color: Colors.black38,
        shape: const CircleBorder(),
        child: IconButton(icon: Icon(ic, color: Colors.white, size: 30), onPressed: f),
      );
}
