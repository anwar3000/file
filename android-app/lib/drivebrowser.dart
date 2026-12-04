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

  static Future<DriveIndex> load(String root, {bool refresh = false, void Function(int)? progress}) async {
    if (!refresh && _cache[root] != null) return _cache[root]!;
    final out = <LocalMedia>[];
    var n = 0;
    Future<void> walk(Directory dir, List<String> rel) async {
      List<FileSystemEntity> list;
      try { list = await dir.list(followLinks: false).toList(); } catch (_) { return; }
      for (final e in list) {
        final name = e.path.split('/').last;
        if (name.startsWith('.')) continue;
        if (e is Directory) {
          if (!_skip.contains(name.toLowerCase())) await walk(e, [...rel, name]);
        } else if (e is File) {
          final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
          final video = _videoExt.contains(ext);
          if (!video && !_photoExt.contains(ext)) continue;
          try {
            final st = await e.stat();
            out.add(LocalMedia(e.path, st.size, st.modified, video, albumOf(rel)));
          } catch (_) {}
          if (++n % 200 == 0) progress?.call(n);
        }
      }
    }
    await walk(Directory(root), []);
    out.sort((a, b) => b.date.compareTo(a.date));
    return _cache[root] = DriveIndex(out);
  }
}

// ======================= fast previews (Android's thumbnailer, cached on the phone) =======================
class LocalThumbs {
  static const _ch = MethodChannel('picloud/bg');
  static Future<Directory>? _dir;
  static Future<Directory> dir() => _dir ??= () async {
        final d = Directory('${(await getTemporaryDirectory()).path}/lthumbs');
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

  static Future<Uint8List> get(String path, int mtime) async {
    final key = sha1.convert(utf8.encode('$path|$mtime')).toString();
    final f = File('${(await dir()).path}/$key.jpg');
    if (await f.exists()) return f.readAsBytes();
    await _slot();
    try {
      if (!wanted.containsKey(path)) throw const _Skip();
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    await DocsBackup.I.checkAccess();
    if (!DocsBackup.I.access) { if (mounted) setState(() => access = false); return; }
    setState(() { access = true; if (refresh) idx = null; found = 0; });
    final r = await DriveIndex.load(widget.root, refresh: refresh, progress: (n) { if (mounted) setState(() => found = n); });
    if (mounted) setState(() => idx = r);
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.name),
          actions: [IconButton(tooltip: 'Read the drive again', icon: const Icon(Icons.refresh_rounded), onPressed: () => _load(refresh: true))],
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
            : TabBarView(children: [
                _wait((i) => MediaGrid(items: i.photos, empty: 'No photos on this drive', onDelete: _delete)),
                _wait((i) => MediaGrid(items: i.videos, empty: 'No videos on this drive', onDelete: _delete)),
                _wait((i) => _Albums(i, onDelete: _delete)),
                LocalDriveScreen(name: widget.name, root: widget.root, embedded: true),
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
              Expanded(child: Text('${g.key}  ·  ${g.value.length}', style: const TextStyle(fontWeight: FontWeight.w700))),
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
            Text('$photos photos · ${a.value.length - photos} videos', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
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
