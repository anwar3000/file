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
import 'package:shared_preferences/shared_preferences.dart';

import 'safdrive.dart';
import 'api.dart';
import 'docs.dart';
import 'localdrive.dart';
import 'props.dart' show showFolderProps, editDisk;
import 'backup.dart';
import 'theme.dart';
import 'uploads.dart';
import 'usb.dart' show UsbBackup;
import 'import.dart';
import 'direction.dart';
import 'deviceart.dart';
import 'fileinfo.dart' show showLocalInfo;
import 'videoplayer.dart';

// ======================= what is on the drive =======================
const _photoExt = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif', 'bmp', 'dng', 'insp'};
const _videoExt = {'mp4', 'mov', 'mkv', 'm4v', 'avi', '3gp', 'mts', 'm2ts', 'webm', 'insv'};
const _skip = {'android', 'lost.dir', 'system volume information', r'$recycle.bin'};
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

class LocalMedia {
  final String path;
  final int size;
  final DateTime date; // when it was taken (file name / EXIF / folder month), not when it was copied
  final int mtime; // file time, only for the preview cache
  final bool video;
  final String album;
  LocalMedia(this.path, this.size, this.date, this.video, this.album, [int? mtime]) : mtime = mtime ?? date.millisecondsSinceEpoch;
  String get name => path.split('/').last;
}

class DriveIndex {
  final List<LocalMedia> all;
  late List<LocalMedia> photos, videos, v360; // 360: Insta360 .insv / .insp or a folder named 360 — not in Photos / Videos
  late Map<String, List<LocalMedia>> albums;
  DriveIndex(this.all) { _split(); }

  void _split() {
    final r360 = RegExp(r'\.(insv|insp)$|/[^/]*(360|insta360)[^/]*/', caseSensitive: false);
    v360 = all.where((m) => r360.hasMatch(m.path)).toList();
    final is360 = v360.map((m) => m.path).toSet();
    photos = all.where((m) => !m.video && !is360.contains(m.path)).toList();
    videos = all.where((m) => m.video && !is360.contains(m.path)).toList();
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
      File('${(await getApplicationSupportDirectory()).path}/drive3_${sha1.convert(utf8.encode(root))}.json');

  static DriveIndex _fromDirs(String root, Map<String, (int, List<List>, List<String>)> dirs) {
    final out = <LocalMedia>[];
    dirs.forEach((dir, e) {
      final rel = dir.length > root.length ? dir.substring(root.length + 1).split('/') : <String>[];
      final album = albumOf(rel);
      for (final f in e.$2) {
        final mt = (f[2] as num).toInt();
        final tk = f.length > 4 ? (f[4] as num).toInt() : 0; // >0 taken date, 0 not looked yet, -1 none
        out.add(LocalMedia('$dir/${f[0]}', (f[1] as num).toInt(), DateTime.fromMillisecondsSinceEpoch(tk > 0 ? tk : mt), f[3] == 1, album, mt));
      }
    });
    out.sort((a, b) { final c = b.date.compareTo(a.date); return c != 0 ? c : b.name.compareTo(a.name); });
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
  static DriveIndex? cached(String root) => _cache[root];

  /// Album of a file from its folders — the same layout Pi Cloud uses:
  ///   Camera Backup/<phone>/<album>/<YYYY-MM>/x   ·   Camera Import/<device>/<Photos|Videos>/<YYYY-MM>/x
  ///   Google Photos (from Google)/<album>/<YYYY-MM>/x   ·   anything else: the folder it is in
  static String albumOf(List<String> dirs) {
    var d = List.of(dirs);
    if (d.isNotEmpty && RegExp(r'^\d{4}(-\d{2})?$').hasMatch(d.last)) d.removeLast();
    if (d.isNotEmpty && {'photos', 'videos', 'other files'}.contains(d.last.toLowerCase()) && d.length > 1) d.removeLast();
    return d.isEmpty ? 'Drive' : d.last;
  }

  /// Date in the file name: IMG_20240512_143015, PXL_20240512…, DJI_20240512…, Screenshot_2024-05-12-14-30-15,
  /// IMG-20240512-WA0001, VID_20240512…, or a 13-digit time stamp.
  static final _nameDate = RegExp(r'(?<!\d)((?:19[89]|20[0-3])\d)[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?:[-_ T.]?([01]\d|2[0-3])[-_.:]?([0-5]\d)[-_.:]?([0-5]\d))?');
  static int dateFromName(String name) {
    final ms = RegExp(r'(?<!\d)(1[3-7]\d{11})(?!\d)').firstMatch(name);
    if (ms != null) return int.parse(ms[1]!);
    final m = _nameDate.firstMatch(name);
    if (m == null) return 0;
    int g(int i) => m[i] == null ? 0 : int.parse(m[i]!);
    return DateTime(g(1), g(2), g(3), g(4), g(5), g(6)).millisecondsSinceEpoch;
  }

  static const _ch = MethodChannel('picloud/bg');

  /// Taken dates for one folder: file name first, then the photo's EXIF / video's recorded date (read once,
  /// saved), then the YYYY-MM folder it sits in, then the file time.
  /// Quick pass while reading the drive: the date in the file name (0 = look inside the file later).
  static void _nameDates(String dir, List<List> files) {
    for (final f in files) {
      final t = dateFromName(f[0] as String);
      if (f.length > 4) { f[4] = t; } else { f.add(t); }
    }
    _folderMonth(dir, files, final_: false);
  }

  /// A file in a YYYY-MM folder that says another month was copied later: trust the folder.
  static void _folderMonth(String dir, List<List> files, {required bool final_}) {
    final fm = RegExp(r'/((?:19|20)\d{2})-(0[1-9]|1[0-2])$').firstMatch(dir);
    if (fm == null) return;
    final y = int.parse(fm[1]!), mo = int.parse(fm[2]!);
    for (final f in files) {
      final t = f[4] as int;
      if (t == 0 && !final_) continue; // still to be looked up
      final d = DateTime.fromMillisecondsSinceEpoch(t > 0 ? t : (f[2] as int));
      if (d.year != y || d.month != mo) f[4] = DateTime(y, mo, 15).millisecondsSinceEpoch;
    }
  }

  bool get needsDates => dirs.values.any((e) => e.$2.any((f) => f.length > 4 && f[4] == 0));

  /// Second pass, in the background: the photo's own date (EXIF) / the video's recorded date for files whose
  /// name has none. Saved, so it happens once per file. [update] gets the re-sorted list now and then.
  static Future<DriveIndex> fillDates(String root, DriveIndex idx, bool Function() alive, void Function(DriveIndex) update) async {
    if (!Platform.isAndroid) return idx;
    var last = DateTime.now();
    var changed = false;
    for (final entry in idx.dirs.entries) {
      if (!alive()) break;
      final files = entry.value.$2;
      final need = [for (var i = 0; i < files.length; i++) if (files[i].length > 4 && files[i][4] == 0) i];
      for (var k = 0; k < need.length && alive(); k += 40) {
        final part = need.sublist(k, (k + 40).clamp(0, need.length));
        try {
          final r = ((await _ch.invokeMethod<List>('taken', {'paths': [for (final i in part) '${entry.key}/${files[i][0]}']})) ?? []);
          for (var j = 0; j < part.length && j < r.length; j++) {
            final t = (r[j] as num).toInt();
            files[part[j]][4] = t > 0 ? t : -1; // -1: looked, no date inside → file time
          }
          changed = true;
        } catch (_) { return idx; }
      }
      _folderMonth(entry.key, files, final_: true);
      if (changed && DateTime.now().difference(last).inSeconds >= 4) {
        last = DateTime.now();
        idx = _fromDirs(root, idx.dirs);
        update(idx);
      }
    }
    if (changed) {
      idx = _fromDirs(root, idx.dirs);
      _cache[root] = idx;
      await idx._save(root);
      update(idx);
    }
    return idx;
  }

  Future<void> _save(String root) async {
    try {
      await (await _file(root)).writeAsString(jsonEncode({'dirs': dirs.map((k, v) => MapEntry(k, [v.$1, v.$2, v.$3]))}));
    } catch (_) {}
  }

  /// Read the drive. Folders whose date did not change since last time are taken from the saved list
  /// (no reading at all); [full] reads everything again.
  /// the drive's top folder could not be read last time (shown instead of "No photos")
  static bool rootFailed = false;
  static Future<DriveIndex> load(String root, {bool full = false, void Function(int)? progress, void Function(DriveIndex)? partial}) async {
    rootFailed = false;
    final old = full ? const <String, (int, List<List>, List<String>)>{} : ((await saved(root))?.dirs ?? const {});
    final dirs = <String, (int, List<List>, List<String>)>{};
    var n = 0;
    var shown = DateTime.now();
    Future<void> walk(String path) async {
      int mt;
      try { mt = (await Directory(path).stat()).modified.millisecondsSinceEpoch; } catch (_) { if (path == root) rootFailed = true; return; }
      var e = old[path];
      if (e == null || e.$1 != mt || mt <= 0) {
        final files = <List>[];
        final subs = <String>[];
        var ok = true;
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
        } catch (_) { ok = false; if (path == root) rootFailed = true; }
        _nameDates(path, files);
        e = (ok ? mt : -1, files, subs);   // -1: read again next time
      }
      dirs[path] = e;
      n += e.$2.length;
      progress?.call(n);
      // show what is found so far (the grid fills while the drive is read)
      if (partial != null && n > 0 && DateTime.now().difference(shown).inMilliseconds > 1500) {
        shown = DateTime.now();
        partial(_fromDirs(root, Map.of(dirs)));
      }
      for (final d in e.$3) { await walk('$path/$d'); }
    }
    await walk(root);
    final idx = _fromDirs(root, dirs);
    _cache[root] = idx;
    await idx._save(root);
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
      final f = await _f(m.path, m.mtime);
      if (await f.exists()) continue;
      while (alive() && (_running > 0 || _waiting.isNotEmpty)) { await Future.delayed(const Duration(milliseconds: 250)); }
      if (!alive()) return;
      try { await get(m.path, m.mtime, background: true); } catch (_) {}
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
        image: _ThumbProvider(m.path, m.mtime),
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

/// Safely remove a drive plugged into the phone. Android doesn't let apps unmount drives themselves, so:
/// make sure nothing is still being written, write everything out to the drive, then open Android's storage page
/// where one tap on "Unmount" finishes it.
Future<void> ejectDrive(BuildContext context, String name) async {
  if (Transfer.I.active) {
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 34),
        title: const Text('Something is still copying'),
        content: const Text('Wait until it finishes, or tap Stop first — unplugging now can damage the drive.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
    return;
  }
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.eject_rounded, color: Color(0xFFF97316), size: 36),
      title: Text('Eject $name?'),
      content: const Text('Pi Cloud writes everything still waiting in memory out to the drive, then tells you when it is safe to unplug.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton.icon(onPressed: () => Navigator.pop(c, true), icon: const Icon(Icons.eject_rounded), label: const Text('Eject')),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  final path = (await PhoneVol.list()).where((v) => v.name == name).firstOrNull?.path;
  if (!context.mounted) return;
  // 1) flush, with a little "working" dialog
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => const AlertDialog(content: Row(children: [
      SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)),
      SizedBox(width: 16),
      Expanded(child: Text('Writing everything to the drive…')),
    ])),
  );
  var ok = true;
  try { ok = await const MethodChannel('picloud/bg').invokeMethod<bool>('eject', {'path': path}) ?? true; } catch (_) { ok = false; }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  // 2) the answer
  await showDialog(
    context: context,
    builder: (c) => AlertDialog(
      icon: Icon(ok ? Icons.check_circle_rounded : Icons.warning_amber_rounded, color: ok ? Colors.green : Colors.orange, size: 44),
      title: Text(ok ? 'Safe to unplug $name' : 'Could not confirm'),
      content: Text(ok
          ? 'Everything is written to the drive. You can pull the cable now.\n\n'
              'Android may still say “USB storage removed” — that is normal and nothing is lost.'
          : 'Wait a few seconds before unplugging, or unmount it in Android’s storage settings.'),
      actions: [
        TextButton(
          onPressed: () async {
            Navigator.pop(c);
            try { await const MethodChannel('picloud/bg').invokeMethod('storageSettings'); } catch (_) {}
          },
          child: const Text('Unmount in Settings too'),
        ),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
      ],
    ),
  );
}

/// Open the USB drive / SD card plugged into this phone (asks which one if there are several). Works without internet.
Future<void> openUsbDrive(BuildContext context) async {
  final vols = (await PhoneVol.list()).where((v) => !v.primary).toList();
  if (!context.mounted) return;
  if (vols.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No USB drive or SD card found — plug one into the phone')));
    return;
  }
  if (vols.length > 1) {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const DrivesScreen()));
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
  bool dating = false; // reading the taken dates inside files (once)
  PhoneVol? vol;
  bool _alive = true;
  Map<String, dynamic>? memo; // this drive before: {first, last (before now), seen}
  Map<String, dynamic>? srv;  // the server's record: alias (one name everywhere), home (its Pi Cloud folder)

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) { if (mounted && (p.getBool('drv_head_open') ?? false)) setState(() => headOpen = true); });
    _load();
    _remember();
  }

  /// A drive is known by its ID (the "285D-BEDE" in its path): count the visits
  Future<void> _remember() async {
    final id = widget.root.split('/').last;
    final p = await SharedPreferences.getInstance();
    Map<String, dynamic> m = {};
    try { m = (jsonDecode(p.getString('vol_seen_$id') ?? '{}') as Map).cast<String, dynamic>(); } catch (_) {}
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final known = m.isNotEmpty;
    final before = (m['last'] ?? 0) as int;
    m['first'] ??= now;
    if (now - before > 3600) m['seen'] = ((m['seen'] ?? 0) as int) + 1;
    m['last'] = now;
    m['name'] = widget.name;
    await p.setString('vol_seen_$id', jsonEncode(m));
    // tell the server too: the same drive plugged into the server later is then "known" there,
    // and the server gives back its one name for the disk and the Pi Cloud folder that belongs to it
    try {
      final r = await Api.I.post('disk_phone', {'id': id, 'name': widget.name, 'size': '${vol?.total ?? 0}'});
      if (mounted) setState(() => srv = (r['disk'] as Map?)?.cast<String, dynamic>());
    } catch (_) {}
    if (mounted) setState(() => memo = {'known': known, 'seen': m['seen'], 'first': m['first'], 'prev': before});
  }

  @override
  void dispose() {
    _alive = false;
    super.dispose();
  }

  Future<void> _load({bool full = false}) async {
    if (widget.root.startsWith('/mnt/media_rw/')) return;   // the phone keeps this drive private (HiddenDriveCard)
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
      if (mounted && DateTime.now().difference(last).inMilliseconds > 200) { last = DateTime.now(); setState(() => found = n); }
    }, partial: (p) { if (mounted && (idx == null || saved == null)) setState(() => idx = p); });
    if (!mounted) return;
    setState(() { idx = r; checking = false; });
    // 3) exact dates from inside the files (once), then previews for everything, newest first — both in the background
    if (r.needsDates) {
      setState(() => dating = true);
      final d = await DriveIndex.fillDates(widget.root, r, () => _alive && mounted, (x) { if (mounted) setState(() => idx = x); });
      if (!mounted) return;
      setState(() => dating = false);
      LocalThumbs.warm(d.all, () => _alive && mounted);
    } else {
      LocalThumbs.warm(r.all, () => _alive && mounted);
    }
  }

  /// the drive card is folded to a banner unless opened (remembered)
  bool headOpen = false;
  void _setHead(bool v) {
    setState(() => headOpen = v);
    SharedPreferences.getInstance().then((p) => p.setBool('drv_head_open', v));
  }

  /// The drive card on top: size, what is on it, quick actions
  Widget _header(DriveIndex? i) {
    final v = vol;
    final p = i?.photoBytes ?? 0, vd = i?.videoBytes ?? 0;
    final total = v?.total ?? 0, free = v?.free ?? 0;
    final used = total > 0 ? total - free : p + vd;
    final other = (used - p - vd).clamp(0, used);
    Widget seg(int b, Color c) => total <= 0 || b <= 0 ? const SizedBox.shrink() : Expanded(flex: (b * 1000 ~/ total).clamp(1, 1000), child: Container(color: c));
    Widget key(Color c, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 4),
          Text(t, style: const TextStyle(fontSize: 11.5, color: Colors.white)),
        ]);
    Widget act(IconData ic, String t, VoidCallback f) => Expanded(
          child: TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.white.withOpacity(.12),
                padding: const EdgeInsets.symmetric(vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            onPressed: f,
            child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(ic, size: 20), const SizedBox(height: 2), Text(t, style: const TextStyle(fontSize: 11))]),
          ),
        );
    const cp = Color(0xFF60A5FA), cv = Color(0xFFC084FC), co = Color(0xFFFCD34D);
    const grad = LinearGradient(colors: [Color(0xFFEA580C), Color(0xFF9A3412), Color(0xFF431407)], begin: Alignment.topLeft, end: Alignment.bottomRight);
    // folded: one slim banner (tap to open the details and the copy choices)
    if (!headOpen) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Material(
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _setHead(true),
            child: Ink(
              decoration: const BoxDecoration(gradient: grad),
              padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
              child: Row(children: [
                DeviceArt(guessDev(widget.name, total: total), size: 40),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${srv?['alias'] ?? widget.name}', maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w800)),
                    Text(
                      checking ? 'Checking the drive… ${found > 0 ? '$found found' : ''}'
                          : '${i == null ? '…' : '${i.photos.length} photos · ${i.videos.length} videos'}${total > 0 ? ' · ${fmtSize(free)} free' : ''}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  ]),
                ),
                if (checking || dating) const Padding(padding: EdgeInsets.only(right: 6), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70))),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.white.withOpacity(.14), visualDensity: VisualDensity.compact),
                  onPressed: () => _setHead(true),
                  icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Copy…'),
                ),
                const Icon(Icons.expand_more_rounded, color: Colors.white),
              ]),
            ),
          ),
        ),
      );
    }
    // open: never more than about half the screen (scrolls inside), so the photos stay in view
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .5),
      child: SingleChildScrollView(child: _openCard(i, seg, key, act, cp, cv, co, grad, p, vd, total, free, other)),
    );
  }

  Widget _openCard(DriveIndex? i, Widget Function(int, Color) seg, Widget Function(Color, String) key, Widget Function(IconData, String, VoidCallback) act,
      Color cp, Color cv, Color co, LinearGradient grad, int p, int vd, int total, int free, int other) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(colors: [Color(0xFFEA580C), Color(0xFF9A3412), Color(0xFF431407)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 56, height: 56,
            decoration: BoxDecoration(color: Colors.white.withOpacity(.16), borderRadius: BorderRadius.circular(14)),
            child: DeviceArt(guessDev(widget.name, total: total), size: 56),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${srv?['alias'] ?? widget.name}', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(total > 0 ? '${fmtSize(free)} free of ${fmtSize(total)}' : 'USB drive', style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
              if (memo != null)
                Text(
                  memo!['known'] == true
                      ? 'Known drive${(memo!['seen'] ?? 0) > 1 ? ' · plugged in ${memo!['seen']} times' : ''}${(memo!['prev'] ?? 0) > 0 ? ' · last ${_day(memo!['prev'])}' : ''}'
                      : 'New drive — first time on this phone',
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              if (checking || dating)
                Text(checking ? 'Checking the drive… ${found > 0 ? '$found found' : ''}' : 'Sorting by date taken…',
                    style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
            ]),
          ),
          if (checking || dating) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70)),
          IconButton(tooltip: 'Fold', onPressed: () => _setHead(false), icon: const Icon(Icons.expand_less_rounded, color: Colors.white)),
        ]),
        const SizedBox(height: 12),
        if (total > 0)
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: SizedBox(
              height: 8,
              child: Row(children: [
                seg(p, cp), seg(vd, cv), seg(other, co),
                Expanded(flex: (free * 1000 ~/ total).clamp(1, 1000), child: Container(color: Colors.white.withOpacity(.18))),
              ]),
            ),
          ),
        const SizedBox(height: 6),
        Wrap(spacing: 12, runSpacing: 2, children: [
          key(cp, i == null ? 'Photos …' : '${i.photos.length} photos · ${fmtSize(p)}'),
          key(cv, i == null ? 'Videos …' : '${i.videos.length} videos · ${fmtSize(vd)}'),
          if (total > 0) key(co, 'Other ${fmtSize(other)}'),
        ]),
        const SizedBox(height: 12),
        // its Pi Cloud folder (picked by itself; change it if it is the wrong one) + compare
        if (srv != null)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
            decoration: BoxDecoration(color: Colors.white.withOpacity(.12), borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              const Icon(Icons.folder_rounded, color: Colors.white, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  srv!['home'] is Map ? 'Pi Cloud: /${srv!['home']['path']}${srv!['home']['how'] == 'name' ? ' (by name — check)' : ''}' : 'No Pi Cloud folder yet',
                  style: const TextStyle(color: Colors.white, fontSize: 12.5), maxLines: 2, overflow: TextOverflow.ellipsis,
                ),
              ),
              if (srv!['home'] is Map)
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: Colors.white, visualDensity: VisualDensity.compact),
                  onPressed: () => showFolderProps(context, '${srv!['home']['path']}', phoneRoot: widget.root),
                  child: const Text('Compare'),
                ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Colors.white70, visualDensity: VisualDensity.compact),
                onPressed: () async {
                  final d = await editDisk(context, '${srv!['key']}', folder: true);
                  if (d != null && mounted) setState(() => srv = d);
                },
                child: Text(srv!['home'] is Map ? 'Change' : 'Choose'),
              ),
              IconButton(
                tooltip: 'Rename this disk',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.edit_rounded, color: Colors.white70, size: 18),
                onPressed: () async {
                  final d = await editDisk(context, '${srv!['key']}', alias: '${srv!['alias'] ?? ''}');
                  if (d != null && mounted) setState(() => srv = d);
                },
              ),
            ]),
          ),
        // which way the photos go, as pictures: phone → drive (backup disk), drive → phone (card / camera), drive → Pi Cloud
        DirectionChooser(name: widget.name, root: widget.root),
        const SizedBox(height: 4),
        Row(children: [
          act(Icons.create_new_folder_rounded, 'New folder', _newFolder),
          const SizedBox(width: 8),
          const Expanded(flex: 2, child: Text('Tip: long-press photos below to pick some, then Upload or Copy.', style: TextStyle(color: Colors.white70, fontSize: 11.5))),
        ]),
      ]),
    );
  }

  String _day(num t) { final d = DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000); return '${d.day}/${d.month}/${d.year}'; }

  int _filesGen = 0; // new folder → the Files tab reads the drive again
  Future<void> _newFolder() async {
    final ctl = TextEditingController();
    final n = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('New folder on the drive'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Name'), onSubmitted: (v) => Navigator.pop(c, v)),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Create'))],
      ),
    );
    final name = (n ?? '').trim();
    if (name.isEmpty || name.contains('/')) return;
    try {
      await Directory('${widget.root}/$name').create();
      if (mounted) { setState(() => _filesGen++); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Folder “$name” made — see the Files tab'))); }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not make the folder (the drive may be read-only): $e')));
    }
  }

  Widget _pill(IconData ic, String t) => Tab(
        height: 36,
        child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(ic, size: 16), const SizedBox(width: 5), Flexible(child: Text(t, overflow: TextOverflow.ellipsis))]),
      );

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('USB drive'),
          actions: [
            IconButton(tooltip: 'Read the whole drive again', icon: const Icon(Icons.refresh_rounded), onPressed: () => _load(full: true)),
            IconButton(tooltip: 'Eject', icon: const Icon(Icons.eject_rounded, color: Color(0xFFF97316)), onPressed: () => ejectDrive(context, widget.name)),
          ],
        ),
        body: widget.root.startsWith('/mnt/media_rw/')
            ? HiddenDriveCard(root: widget.root)
            : !access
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
                _header(idx),
                // pill tabs
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 2, 12, 4),
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(.6), borderRadius: BorderRadius.circular(22)),
                  child: TabBar(
                    // five tabs: scroll sideways on the narrow screen
                    isScrollable: MediaQuery.sizeOf(context).width < 520,
                    tabAlignment: MediaQuery.sizeOf(context).width < 520 ? TabAlignment.start : TabAlignment.fill,
                    dividerColor: Colors.transparent,
                    indicatorSize: TabBarIndicatorSize.tab,
                    indicator: BoxDecoration(color: const Color(0xFFF97316), borderRadius: BorderRadius.circular(18)),
                    labelColor: Colors.white,
                    labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                    unselectedLabelStyle: const TextStyle(fontSize: 12.5),
                    tabs: [
                      _pill(Icons.photo_rounded, 'Photos'),
                      _pill(Icons.videocam_rounded, 'Videos'),
                      _pill(Icons.threesixty_rounded, idx == null || idx!.v360.isEmpty ? '360' : '360 · ${idx!.v360.length}'),
                      _pill(Icons.photo_album_rounded, idx == null ? 'Albums' : 'Albums ${idx!.albums.length}'),
                      _pill(Icons.folder_rounded, 'Files'),
                    ],
                  ),
                ),
                Expanded(child: TabBarView(children: [
                _wait((i) => MediaGrid(items: i.photos, empty: DriveIndex.rootFailed ? 'Could not read this drive. Tap ↻ at the top to try again.' : 'No photos on this drive', onDelete: _delete, source: widget.name)),
                _wait((i) => MediaGrid(items: i.videos, empty: DriveIndex.rootFailed ? 'Could not read this drive. Tap ↻ at the top to try again.' : 'No videos on this drive', onDelete: _delete, source: widget.name)),
                _wait((i) => MediaGrid(source: widget.name, items: i.v360, empty: 'No 360° photos or videos on this drive\n(Insta360 .insv / .insp, or a folder named 360)', onDelete: _delete)),
                _wait((i) => _Albums(i, root: widget.root, onDelete: _delete)),
                LocalDriveScreen(key: ValueKey(_filesGen), name: widget.name, root: widget.root, embedded: true),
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
  final String source; // the drive / drone / camera name (folder name in Pi Cloud)
  const MediaGrid({super.key, required this.items, this.empty = 'Nothing here', this.onDelete, this.source = 'USB drive'});
  @override
  State<MediaGrid> createState() => _MediaGridState();
}

class _MediaGridState extends State<MediaGrid> {
  final sel = <String>{};

  /// picked photos → Pi Cloud: <backup drive>/Camera Import/<drive name>/Photos|Videos/YYYY-MM
  Future<void> _uploadSel() async {
    final d = await BackupService.I.targetDrive();
    if (d == null || !mounted) return;
    final pick = widget.items.where((m) => sel.contains(m.path)).toList();
    final src = widget.source.replaceAll('/', '-');
    UploadCenter.I.addFiles([
      for (final m in pick)
        UpItem(File(m.path), m.name, '$d/Camera Import/$src/${m.video ? 'Videos' : 'Photos'}/${m.date.year}-${m.date.month.toString().padLeft(2, '0')}',
            mtime: m.mtime ~/ 1000),
    ]);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Uploading ${pick.length} to $d / Camera Import / $src — see the upload bar')));
    setState(sel.clear);
  }

  /// picked photos → a folder on the phone (or another drive)
  Future<void> _copySel() async {
    final to = await showDialog<String>(context: context, builder: (_) => const LocalFolderPicker(title: 'Copy to', start: '/storage/emulated/0'));
    if (to == null || !mounted) return;
    final pick = Set.of(sel);
    final messenger = ScaffoldMessenger.of(context);
    setState(sel.clear);
    messenger.showSnackBar(SnackBar(content: Text('Copying ${pick.length}…')));
    var ok = 0, skipped = 0, bad = 0;
    for (final p in pick) {
      final dst = File('$to/${p.split('/').last}');
      try {
        if (await dst.exists() && await dst.length() == await File(p).length()) { skipped++; continue; }
        await copyAnyFile(p, dst.path);
        ok++;
      } catch (_) { bad++; }
    }
    messenger.showSnackBar(SnackBar(content: Text('Copied $ok${skipped > 0 ? ' · $skipped already there' : ''}${bad > 0 ? ' · $bad failed' : ''}')));
  }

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
                if (sel.length == 1) IconButton(tooltip: 'Info: camera, lens, mode, place', icon: const Icon(Icons.info_outline_rounded), onPressed: () => showLocalInfo(context, sel.first)),
                IconButton(tooltip: 'Upload to Pi Cloud', icon: const Icon(Icons.cloud_upload_rounded), onPressed: _uploadSel),
                IconButton(tooltip: 'Copy to a folder on the phone', icon: const Icon(Icons.copy_rounded), onPressed: _copySel),
                IconButton(tooltip: 'Share', icon: const Icon(Icons.share_rounded),
                    onPressed: () async => Share.shareXFiles([for (final p in sel.take(100)) XFile(await Saf.realPath(p))])),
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

class _Albums extends StatefulWidget {
  final DriveIndex idx;
  final String root;
  final Future<int> Function(Set<String>)? onDelete;
  const _Albums(this.idx, {required this.root, this.onDelete});
  @override
  State<_Albums> createState() => _AlbumsState();
}

/// Album order / hidden albums of a drive, kept on the phone
class DriveAlbumView {
  static String _k(String root) => 'drive_albums_${sha1.convert(utf8.encode(root))}';
  static Future<(List<String>, Set<String>)> load(String root) async {
    try {
      final j = jsonDecode((await SharedPreferences.getInstance()).getString(_k(root)) ?? '{}') as Map;
      return ((j['order'] as List? ?? []).cast<String>(), (j['hidden'] as List? ?? []).cast<String>().toSet());
    } catch (_) {
      return (<String>[], <String>{});
    }
  }
  static Future<void> save(String root, List<String> order, Set<String> hidden) async =>
      (await SharedPreferences.getInstance()).setString(_k(root), jsonEncode({'order': order, 'hidden': hidden.toList()}));
}

class _AlbumsState extends State<_Albums> {
  List<String> order = [];
  Set<String> hidden = {};

  @override
  void initState() {
    super.initState();
    DriveAlbumView.load(widget.root).then((v) { if (mounted) setState(() { order = v.$1; hidden = v.$2; }); });
  }

  /// your order first, then the rest newest first
  List<MapEntry<String, List<LocalMedia>>> _sorted({bool all = false}) {
    final l = widget.idx.albums.entries.toList()..sort((a, b) => b.value.first.date.compareTo(a.value.first.date));
    final pos = {for (var i = 0; i < order.length; i++) order[i]: i};
    final mine = l.where((e) => pos.containsKey(e.key)).toList()..sort((a, b) => pos[a.key]!.compareTo(pos[b.key]!));
    final rest = l.where((e) => !pos.containsKey(e.key));
    return [...mine, ...rest].where((e) => all || !hidden.contains(e.key)).toList();
  }

  Future<void> _arrange() async {
    final list = _sorted(all: true).map((e) => e.key).toList();
    final hid = Set<String>.of(hidden);
    final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => StatefulBuilder(
      builder: (ctx, set) => Scaffold(
        appBar: AppBar(title: const Text('Arrange albums'), actions: [
          Padding(padding: const EdgeInsets.only(right: 8), child: FilledButton.icon(onPressed: () => Navigator.pop(ctx, true), icon: const Icon(Icons.check_rounded), label: const Text('Save'))),
        ]),
        body: Column(children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: Text('Hold ☰ and drag — the top ones show first. Tap 👁 to hide an album (nothing is deleted).', style: TextStyle(fontSize: 12.5, color: Colors.grey)),
          ),
          Expanded(
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              itemCount: list.length,
              onReorder: (a, b) => set(() => list.insert(b > a ? b - 1 : b, list.removeAt(a))),
              itemBuilder: (_, i) {
                final name = list[i];
                final items = widget.idx.albums[name] ?? const [];
                final off = hid.contains(name);
                return Opacity(
                  key: ValueKey(name),
                  opacity: off ? .45 : 1,
                  child: ListTile(
                    leading: ClipRRect(borderRadius: BorderRadius.circular(8), child: SizedBox(width: 48, height: 48, child: items.isEmpty ? null : LocalThumb(items.first))),
                    title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, decoration: off ? TextDecoration.lineThrough : null)),
                    subtitle: Text('${items.length} items${off ? ' · hidden' : ''}'),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(icon: Icon(off ? Icons.visibility_off_rounded : Icons.visibility_rounded), onPressed: () => set(() => off ? hid.remove(name) : hid.add(name))),
                      PopupMenuButton<String>(
                        onSelected: (v) => set(() { list.remove(name); v == 'top' ? list.insert(0, name) : list.add(name); }),
                        itemBuilder: (_) => const [PopupMenuItem(value: 'top', child: Text('Move to top')), PopupMenuItem(value: 'end', child: Text('Move to bottom'))],
                      ),
                      ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded))),
                    ]),
                  ),
                );
              },
            ),
          ),
        ]),
      ),
    )));
    if (ok != true) return;
    await DriveAlbumView.save(widget.root, list, hid);
    if (mounted) setState(() { order = list; hidden = hid; });
  }

  @override
  Widget build(BuildContext context) {
    final albums = _sorted();
    if (widget.idx.albums.isEmpty) return const Center(child: Text('No albums on this drive'));
    final onDelete = widget.onDelete;
    final idx = widget.idx;
    return CustomScrollView(slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 12, 0),
          child: Row(children: [
            Text('${albums.length} albums${hidden.isNotEmpty ? ' · ${hidden.length} hidden' : ''}', style: TextStyle(color: Theme.of(context).hintColor)),
            const Spacer(),
            FilledButton.tonalIcon(onPressed: _arrange, icon: const Icon(Icons.swap_vert_rounded, size: 18), label: const Text('Arrange & hide')),
          ]),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.all(12),
        sliver: SliverGrid.builder(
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
                        onDelete: onDelete == null ? null : (p) async { final n = await onDelete(p); set(() {}); return n; },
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
        ),
      ),
    ]);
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
          IconButton(tooltip: 'Info: camera, lens, mode, place', icon: const Icon(Icons.info_outline_rounded), onPressed: () => showLocalInfo(context, m.path)),
          IconButton(tooltip: 'Share', icon: const Icon(Icons.share_rounded), onPressed: () async => Share.shareXFiles([XFile(await Saf.realPath(m.path))])),
          IconButton(tooltip: 'Open with…', icon: const Icon(Icons.open_in_new_rounded), onPressed: () async => OpenFilex.open(await Saf.realPath(m.path))),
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
                    onPressed: () async { final p = await Saf.realPath(m.path); if (context.mounted) VideoScreen.openFile(context, File(p)); },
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
                      child: Image(image: ResizeImage.resizeIfNeeded((w * 1.5).round().clamp(800, 4000), null, anyFileImage(m.path)), fit: BoxFit.contain,
                          gaplessPlayback: true,
                          frameBuilder: (_, child, frame, sync) => frame == null && !sync ? Stack(fit: StackFit.passthrough, children: [LocalThumb(m), child]) : child,
                          errorBuilder: (_, __, ___) => Column(mainAxisSize: MainAxisSize.min, children: [
                                const Icon(Icons.broken_image_rounded, color: Colors.white54, size: 48),
                                TextButton(onPressed: () async => OpenFilex.open(await Saf.realPath(m.path)), child: const Text('Open with another app')),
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

// ======================= every drive on the phone + camera / card → drive =======================
class DrivesScreen extends StatefulWidget {
  final String? to; // preselect the drive to copy into
  const DrivesScreen({super.key, this.to});
  @override
  State<DrivesScreen> createState() => _DrivesScreenState();
}

class _DrivesScreenState extends State<DrivesScreen> {
  List<PhoneVol> vols = [];
  PhoneVol? from, to;
  final dev = TextEditingController();
  bool mediaOnly = true;
  bool running = false, stop = false;
  String status = '';
  int done = 0, total = 0, copied = 0, skipped = 0, failed = 0;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _vols();
    _t = Timer.periodic(const Duration(seconds: 5), (_) { if (!running) _vols(); });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _vols() async {
    final v = (await PhoneVol.list()).where((x) => !x.primary).toList();
    if (!mounted) return;
    setState(() {
      vols = v;
      to = v.where((x) => x.path == (to?.path ?? widget.to)).firstOrNull ?? (v.length > 1 ? v.reduce((a, b) => a.total >= b.total ? a : b) : null);
      from = v.where((x) => x.path == from?.path && x.path != to?.path).firstOrNull ?? v.where((x) => x.path != to?.path).firstOrNull;
    });
    if (from != null && dev.text.isEmpty) _detect();
  }

  /// guess the camera from its files (DJI, Insta360, GoPro…); remembered per card
  Future<void> _detect() async {
    final f = from;
    if (f == null) return;
    final p = await SharedPreferences.getInstance();
    final saved = p.getString('cam_${f.path}');
    if (saved != null) { if (mounted) setState(() => dev.text = saved); return; }
    final idx = await DriveIndex.load(f.path);
    if (mounted && from?.path == f.path) setState(() => dev.text = UsbBackup.detect(idx.all.take(400).map((m) => m.path.substring(f.path.length)).toList(), f.name));
  }

  Future<void> _run() async {
    final f = from, t = to;
    if (f == null || t == null || f.path == t.path) return;
    final device = (dev.text.trim().isEmpty ? 'Camera' : dev.text.trim()).replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
    (await SharedPreferences.getInstance()).setString('cam_${f.path}', device);
    setState(() { running = true; stop = false; done = total = copied = skipped = failed = 0; status = 'Finding files…'; });
    final files = <(File, int, DateTime)>[];
    await for (final e in Directory(f.path).list(recursive: true, followLinks: false).handleError((_) {})) {
      if (e is! File) continue;
      final rel = e.path.substring(f.path.length + 1);
      if (rel.split('/').any((x) => x.startsWith('.') || _skip.contains(x.toLowerCase()))) continue;
      final ext = rel.contains('.') ? rel.split('.').last.toLowerCase() : '';
      if (mediaOnly && !_photoExt.contains(ext) && !_videoExt.contains(ext) && !mediaSideExt.contains(ext)) continue;
      try { final st = await e.stat(); files.add((e, st.size, st.modified)); } catch (_) {}
    }
    total = files.length;
    await Transfer.track('Importing $device → ${t.name}', () async {
      for (final (src, size, date) in files) {
        if (stop) break;
        final name = src.path.split('/').last;
        final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
        final kind = _videoExt.contains(ext) || mediaSideExt.contains(ext) ? 'Videos' : _photoExt.contains(ext) ? 'Photos' : 'Other files';
        final dir = Directory('${t.path}/Camera Import/$device/$kind/${date.year}-${date.month.toString().padLeft(2, '0')}');
        if (mounted) setState(() => status = name);
        try {
          await dir.create(recursive: true);
          var dst = File('${dir.path}/$name');
          if (await dst.exists()) {
            if (await dst.length() == size) { skipped++; done++; continue; } // already copied
            final dot = name.lastIndexOf('.');
            var k = 1;
            do { dst = File('${dir.path}/${dot > 0 ? '${name.substring(0, dot)} ($k)${name.substring(dot)}' : '$name ($k)'}'); k++; } while (await dst.exists());
          }
          final part = File('${dir.path}/.${dst.path.split('/').last}.picloud-part');
          await copyAnyFile(src.path, part.path);
          await part.rename(dst.path);
          try { await dst.setLastModified(date); } catch (_) {}
          Transfer.I.addBytes(size);
          copied++;
        } catch (_) {
          failed++;
        }
        done++;
        if (mounted) setState(() {});
      }
    }, onStop: () async { stop = true; });
    if (!mounted) return;
    setState(() {
      running = false;
      status = stop ? 'Stopped — $copied copied.' : '✓ $copied copied · $skipped already there${failed > 0 ? ' · $failed failed' : ''}. Nothing was deleted from ${f.name}.';
    });
  }

  Widget _card(PhoneVol v) {
    final used = v.total - v.free;
    final pct = v.total > 0 ? used / v.total : 0.0;
    return Container(
      width: 280,
      margin: const EdgeInsets.only(right: 10, bottom: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(colors: [Color(0xFFEA580C), Color(0xFF7C2D12)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.usb_rounded, color: Colors.white),
          const SizedBox(width: 8),
          Expanded(child: Text(v.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16))),
          IconButton(tooltip: 'Eject', visualDensity: VisualDensity.compact, icon: const Icon(Icons.eject_rounded, color: Colors.white),
              onPressed: running ? null : () => ejectDrive(context, v.name)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: pct, minHeight: 7, color: Colors.white, backgroundColor: Colors.white.withOpacity(.2))),
        const SizedBox(height: 5),
        Text('${fmtSize(v.free)} free of ${fmtSize(v.total)}${v.readOnly ? ' · read only' : ''}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        const Spacer(),
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(backgroundColor: Colors.white.withOpacity(.16), foregroundColor: Colors.white),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DriveBrowser(name: v.name, root: v.path))),
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
          label: const Text('Open'),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final can = from != null && to != null && from!.path != to!.path && !(to!.readOnly);
    return Scaffold(
      appBar: AppBar(title: const Text('Drives on this phone')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (vols.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Text('No USB drive, SD card or camera found. Plug one in (a USB hub lets you connect two).', textAlign: TextAlign.center)),
        if (vols.isNotEmpty)
          SizedBox(height: 170, child: ListView(scrollDirection: Axis.horizontal, children: [for (final v in vols) _card(v)])),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Row(children: [
                Icon(Icons.swap_horiz_rounded, color: Color(0xFFF97316)),
                SizedBox(width: 8),
                Text('Camera / card → drive', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              ]),
              const SizedBox(height: 4),
              const Text('Copies straight from one drive to the other on this phone — no internet. Already copied files are skipped; nothing is deleted from the card.',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 12),
              if (vols.length < 2)
                const Text('Plug in both: the camera / SD card and the drive to copy into (use a USB hub).', style: TextStyle(color: Colors.orange))
              else ...[
                Row(children: [
                  const SizedBox(width: 44, child: Text('From', style: TextStyle(fontWeight: FontWeight.w600))),
                  Expanded(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: from?.path,
                      items: [for (final v in vols) DropdownMenuItem(value: v.path, child: Text('${v.name}  ·  ${fmtSize(v.total - v.free)} used'))],
                      onChanged: running ? null : (p) {
                        setState(() { from = vols.firstWhere((x) => x.path == p); if (to?.path == p) to = vols.where((x) => x.path != p).firstOrNull; dev.clear(); });
                        _detect();
                      },
                    ),
                  ),
                ]),
                Row(children: [
                  const SizedBox(width: 44, child: Text('To', style: TextStyle(fontWeight: FontWeight.w600))),
                  Expanded(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: vols.any((x) => x.path == to?.path && x.path != from?.path) ? to?.path : null,
                      items: [for (final v in vols.where((x) => x.path != from?.path)) DropdownMenuItem(value: v.path, child: Text('${v.name}  ·  ${fmtSize(v.free)} free'))],
                      onChanged: running ? null : (p) => setState(() => to = vols.firstWhere((x) => x.path == p)),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                TextField(
                  controller: dev,
                  enabled: !running,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Device (its folder on the drive)', border: OutlineInputBorder(), isDense: true),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: mediaOnly,
                  onChanged: running ? null : (v) => setState(() => mediaOnly = v == true),
                  title: const Text('Photos & videos only'),
                ),
                Text('Into: ${to?.name ?? '…'} / Camera Import / ${dev.text.isEmpty ? '<device>' : dev.text} / Photos | Videos / month',
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 12),
                if (running) ...[
                  LinearProgressIndicator(value: total > 0 ? done / total : null, minHeight: 6, borderRadius: BorderRadius.circular(4)),
                  const SizedBox(height: 6),
                  Text('$done of $total · $copied copied · $skipped already there'),
                  Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(onPressed: () => setState(() => stop = true), icon: const Icon(Icons.stop), label: const Text('Stop')),
                ] else ...[
                  if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(status)),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFFF97316), padding: const EdgeInsets.symmetric(vertical: 14)),
                      onPressed: can ? _run : null,
                      icon: const Icon(Icons.download_rounded),
                      label: Text(can ? 'Import ${from!.name} → ${to!.name}' : 'Pick two different drives', overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
              ],
            ]),
          ),
        ),
      ]),
    );
  }
}

// shared with the Import page
const mediaPhotoExt = _photoExt;
const mediaVideoExt = _videoExt;
/// files that belong with a video: a DJI drone's .SRT flight log (GPS, height, exposure) — copied next to it
const mediaSideExt = {'srt'};
const mediaSkipDirs = _skip;
