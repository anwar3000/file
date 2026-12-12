import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'xferstats.dart';
import 'bg.dart';
import 'theme.dart';

/// Quick content fingerprint, identical to the server's:
/// "<size>-<sha1(first 64 KB + last 64 KB)>"
Future<String> fingerprint(File f) async {
  final size = await f.length();
  final raf = await f.open();
  try {
    final headLen = min(65536, size);
    final head = await raf.read(headLen);
    final tailLen = min(65536, size - headLen);
    Uint8List tail = Uint8List(0);
    if (tailLen > 0) {
      await raf.setPosition(size - tailLen);
      tail = await raf.read(tailLen);
    }
    final b = BytesBuilder(copy: false)..add(head)..add(tail);
    return '$size-${sha1.convert(b.takeBytes())}';
  } finally {
    await raf.close();
  }
}

// ============================================================
// Transfer activity + live Pi load (CPU / RAM / temperature)
// ============================================================
class Transfer extends ChangeNotifier {
  static final Transfer I = Transfer._();
  Transfer._();

  int _active = 0;
  String label = '';
  double speed = 0; // bytes / second
  int? cpu, mem, temp;
  double? load;
  final List<(DateTime, int)> _samples = []; // (time, total bytes moved so far)
  Timer? _poll;
  // this transfer session: started, bytes moved, finished summary
  DateTime started = DateTime.now();
  int moved = 0;
  String? summary;
  Timer? _clear;
  /// Bytes still to send (set by the upload centre) for "time left"
  int Function()? remaining;
  /// What the Stop button does for the running transfer (null = no Stop button)
  Future<void> Function()? stopAction;

  int get elapsed => DateTime.now().difference(started).inSeconds;
  /// bytes a server-side copy / move still has to do (see [track])
  int serverLeft = 0;

  int? get eta {
    final r = (remaining?.call() ?? 0) + serverLeft;
    return r > 0 && speed > 0 ? (r / speed).round() : null;
  }

  bool get active => _active > 0;

  void begin(String what) {
    if (_active == 0) {
      started = DateTime.now(); moved = 0; summary = null; _clear?.cancel(); _samples..clear()..add((started, 0));
      BgService.start(what); // keeps running at full speed in the background / with the screen off
      WakelockPlus.enable().catchError((_) {}); // and the screen doesn't time out while you watch it
    }
    _active++;
    label = what;
    _poll ??= Timer.periodic(const Duration(seconds: 3), (_) => _fetchLoad());
    _fetchLoad();
    notifyListeners();
  }

  void end() {
    _active = max(0, _active - 1);
    if (_active == 0) {
      _poll?.cancel();
      _poll = null;
      WakelockPlus.disable().catchError((_) {});
      if (moved > 0) {
        final secs = max(1, elapsed);
        summary = '✓ ${fmtSize(moved)} in ${_dur(secs)} · average ${fmtSize(moved ~/ secs)}/s';
        // "finished" notification only when you're not looking at the app
        final away = WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
        BgService.stop(title: away ? 'Pi Cloud: finished' : null, text: summary!.substring(2));
      } else {
        BgService.stop();
      }
      if (moved > 0) {
        _clear?.cancel();
        _clear = Timer(const Duration(seconds: 20), () { summary = null; notifyListeners(); });
      }
      speed = 0;
      _samples.clear();
    }
    notifyListeners();
  }

  /// Real speed = bytes moved / time taken, over the last ~10 seconds — but always reaching back at least
  /// to the previous progress report. Big upload pieces (64 MB at home) report only when a piece is done,
  /// so measuring a single report over a fixed short window gave impossible numbers (64 MB / 0.5 s = 128 MB/s).
  void addBytes(int n) {
    final now = DateTime.now();
    if (_samples.isEmpty) _samples.add((started, moved));
    moved += n;
    _samples.add((now, moved));
    // keep the newest sample that is at least 10 s old as the starting point, drop anything older
    var base = 0;
    for (var i = 0; i < _samples.length - 1; i++) {
      if (now.difference(_samples[i].$1).inMilliseconds >= 10000) base = i;
    }
    if (base > 0) _samples.removeRange(0, base);
    final from = _samples.first;
    final ms = now.difference(from.$1).inMilliseconds;
    if (ms >= 300) speed = (moved - from.$2) * 1000 / ms;
    final left = (remaining?.call() ?? 0) + serverLeft;
    final e = eta;
    BgService.update(label, [
      if (speed > 0) '${fmtSize(speed.round())}/s',
      if (e != null) '${_dur(e)} left',
      '${fmtSize(moved)} sent',
    ].join(' · '), left > 0 ? (moved * 100 ~/ (moved + left)) : -1);
    notifyListeners();
  }

  static String _dur(int s) {
    final h = s ~/ 3600, m = s % 3600 ~/ 60, x = s % 60;
    return h > 0 ? '${h}h ${m}m' : m > 0 ? '${m}m ${x}s' : '${x}s';
  }
  static String dur(int s) => _dur(s);

  Future<void> _fetchLoad() async {
    try {
      final j = await Api.I.get('load');
      cpu = (j['cpu'] as num?)?.toInt();
      mem = (j['mem'] as num?)?.toInt();
      temp = (j['temp'] as num?)?.toInt();
      setTLim(j['tlim']);
      load = (j['load'] as num?)?.toDouble();
      notifyListeners();
    } catch (_) {}
  }

  /// Wraps a server-side job (copy / move / delete) so the load strip shows while it runs.
  static Future<T> track<T>(String what, Future<T> Function() job, {Future<void> Function()? onStop, String? serverKind}) async {
    I.begin(what);
    if (onStop != null) I.stopAction = onStop;
    // a copy / move done by the server: follow its real progress (speed, time left, notification)
    Timer? follow;
    if (serverKind != null) {
      var seen = 0;
      follow = Timer.periodic(const Duration(seconds: 2), (_) async {
        try {
          final items = ((await Api.I.get('activity'))['items'] as List).cast<Map>();
          final mine = items.where((a) => a['mine'] == true && a['kind'] == serverKind).toList();
          if (mine.isEmpty) return;
          final done = mine.fold<num>(0, (n, a) => n + ((a['done'] ?? 0) as num)).toInt();
          final total = mine.fold<num>(0, (n, a) => n + ((a['total'] ?? 0) as num)).toInt();
          I.serverLeft = max(0, total - done);
          if (done > seen) { I.addBytes(done - seen); seen = done; }
        } catch (_) {}
      });
    }
    try {
      return await job();
    } finally {
      follow?.cancel();
      I.serverLeft = 0;
      if (onStop != null) I.stopAction = null;
      I.end();
    }
  }
}

/// Strip shown while anything transfers: speed + Pi CPU / memory / temperature.
class LoadStrip extends StatelessWidget {
  const LoadStrip({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Transfer.I,
      builder: (context, _) {
        final t = Transfer.I;
        if (!t.active) {
          if (t.summary == null) return const SizedBox.shrink();
          return Container(
            margin: const EdgeInsets.fromLTRB(8, 4, 8, 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: Colors.green.withOpacity(0.15), borderRadius: BorderRadius.circular(14)),
            child: Text(t.summary!, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
          );
        }
        Widget chip(IconData ic, String label, int? v, {String unit = '%', double maxV = 100}) {
          final p = v == null ? 0.0 : v / maxV * 100;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Icon(ic, size: 13, color: Colors.white70),
                  const SizedBox(width: 3),
                  Flexible(child: Text('$label ${v == null ? '–' : '$v$unit'}',
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
                ]),
                const SizedBox(height: 3),
                Meter(p, height: 4),
              ]),
            ),
          );
        }

        return Container(
          margin: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(gradient: Brand.headerGradient, borderRadius: BorderRadius.circular(14)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: Brand.gold)),
              const SizedBox(width: 8),
              Expanded(child: Text(t.label, style: const TextStyle(color: Colors.white, fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (t.speed > 0) Text('${(t.speed * 8 / 1e6).toStringAsFixed(0)} Mbps', style: const TextStyle(color: Brand.gold2, fontSize: 12, fontWeight: FontWeight.bold)),
              if (t.stopAction != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: SizedBox(
                    height: 28,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(horizontal: 10), visualDensity: VisualDensity.compact),
                      onPressed: () async {
                        await t.stopAction?.call();
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Stopping… what was already copied is kept')));
                      },
                      icon: const Icon(Icons.stop_rounded, size: 16),
                      label: const Text('Stop', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 4),
            // size · time taken · time left · speed (MB/s + Mbps)
            XferStats(
              done: t.moved,
              total: t.moved + (t.remaining?.call() ?? 0) + t.serverLeft,
              elapsed: t.elapsed,
              left: t.eta ?? 0,
              speed: t.speed,
            ),
            const SizedBox(height: 6),
            Row(children: [
              chip(Icons.memory, 'CPU', t.cpu),
              chip(Icons.storage, 'RAM', t.mem),
              chip(Icons.thermostat, 'Temp', t.temp, unit: '°C', maxV: tLim['max']!.toDouble()),
            ]),
          ]),
        );
      },
    );
  }
}

// ============================================================
// Upload centre: queue, duplicate check, progress
// ============================================================
class UpItem {
  final File file;
  final String name;
  final String folder;
  final int? mtime;
  final String? assetId;
  final String? album;
  int size = 0;
  double progress = 0;
  String status = 'Waiting';
  bool done = false, skipped = false, failed = false;
  UpItem(this.file, this.name, this.folder, {this.mtime, this.assetId, this.album});
}

class UploadCenter extends ChangeNotifier {
  static final UploadCenter I = UploadCenter._();
  UploadCenter._() {
    Transfer.I.remaining = () => running
        ? items.where((i) => !i.done && !i.failed).fold<int>(0, (a, i) => a + (i.size * (1 - i.progress)).round())
        : 0;
  }

  final List<UpItem> items = [];
  bool running = false;
  int get pending => items.where((i) => !i.done && !i.failed).length;
  int get uploaded => items.where((i) => i.done && !i.skipped).length;
  int get skipped => items.where((i) => i.skipped).length;
  int get failed => items.where((i) => i.failed).length;
  void Function(String folder)? onFolderChanged;
  void Function(String assetId)? onAssetDone;

  void clearFinished() {
    items.removeWhere((i) => i.done || i.failed);
    notifyListeners();
  }

  bool _stop = false;

  /// Stop uploading: the current file stops after its current piece, waiting files are marked "Stopped"
  /// (tap "Retry failed" later to continue where it stopped).
  void stop() {
    if (!running) return;
    _stop = true;
    for (final i in items.where((i) => !i.done && !i.failed && i.status == 'Waiting')) {
      i..failed = true..status = 'Stopped';
    }
    notifyListeners();
  }

  void addFiles(List<UpItem> list) {
    items.addAll(list);
    notifyListeners();
    _run();
  }

  Future<void> _run() async {
    if (running) return;
    running = true;
    _stop = false;
    Transfer.I.begin('Uploading…');
    Transfer.I.stopAction = () async => stop();
    try {
      while (true) {
        final batch = items.where((i) => !i.done && !i.failed && i.status == 'Waiting').take(40).toList();
        if (batch.isEmpty || _stop) break;
        // 1) fingerprint + ask the server which files it already has (anywhere) → skip those
        final fps = <String, UpItem>{};
        for (final it in batch) {
          it.status = 'Checking';
          try {
            it.size = await it.file.length();
            fps[await fingerprint(it.file)] = it;
          } catch (_) {
            await _goneDrive(it);
          }
        }
        notifyListeners();
        Map<String, dynamic> found = {};
        try {
          found = ((await Api.I.post('exists_fp', {'fps': fps.keys.toList()}))['found'] as Map).cast<String, dynamic>();
        } catch (_) {}
        for (final e in fps.entries) {
          if (found.containsKey(e.key)) {
            if (e.value.assetId != null) onAssetDone?.call(e.value.assetId!);
            e.value
              ..done = true
              ..skipped = true
              ..progress = 1
              ..status = 'Already on cloud · ${found[e.key]}';
          }
        }
        notifyListeners();
        // 2) upload the rest — several files at once (3 over the internet, 2 at home)
        final queue = batch.where((i) => !i.done && !i.failed).toList();
        Future<void> worker() async {
          while (queue.isNotEmpty) {
            final it = queue.removeAt(0);
            if (it.failed) continue; // its drive was unplugged meanwhile
            if (_stop) { it..failed = true..status = 'Stopped'; continue; }
            it.status = 'Uploading';
            Transfer.I.label = 'Uploading ${it.name}';
            int last = 0;
            try {
              await Api.I.upload(it.file, it.folder, name: it.name, skipDuplicate: true, mtime: it.mtime, album: it.album,
                  id: Api.hashId('${it.folder}|${it.name}|${it.size}'), cancelled: () => _stop, onProgress: (s, t) {
                Transfer.I.addBytes(max(0, s - last));
                last = s;
                it.progress = t == 0 ? 1 : s / t;
                notifyListeners();
              });
              it
                ..done = true
                ..progress = 1
                ..status = 'Uploaded';
              onFolderChanged?.call(it.folder);
              if (it.assetId != null) onAssetDone?.call(it.assetId!);
            } catch (e) {
              if (!_stop && await _goneDrive(it)) { notifyListeners(); continue; }
              it
                ..failed = true
                ..status = _stop ? 'Stopped' : '$e';
            }
            notifyListeners();
          }
        }
        await Future.wait(List.generate(Api.I.usingLocal ? 2 : 3, (_) => worker()));
      }
    } finally {
      running = false;
      Transfer.I.stopAction = null;
      Transfer.I.end();
      notifyListeners();
    }
  }

  // ---- a USB drive / card unplugged in the middle (or the phone cut its power) ----
  static const unplugged = 'Drive unplugged — plug it in again: it carries on by itself';
  /// "/mnt/media_rw/285D-BEDE" or "/storage/285D-BEDE" for a file on a USB drive / card, else null
  static String? driveRootOf(String path) {
    final m = RegExp(r'^(/mnt/media_rw/[^/]+|/saf/[^/]+|/storage/(?!emulated|self)[^/]+)').firstMatch(path);
    return m?.group(1);
  }
  Future<bool> _goneDrive(UpItem it) async {
    final r = driveRootOf(it.file.path);
    if (r == null) return false;
    bool there;
    try { there = await Directory(r).exists() && await it.file.exists(); } catch (_) { there = false; }
    if (there) return false;
    // every waiting file from that drive: hold them instead of 100 errors
    for (final i in items.where((i) => !i.done && (i.status == 'Waiting' || i.status == 'Checking' || i == it) && driveRootOf(i.file.path) == r)) {
      i..failed = true..status = unplugged..progress = 0;
    }
    _watchBack(r);
    notifyListeners();
    return true;
  }
  final _watching = <String>{};
  /// when the drive comes back (within 30 minutes), carry on with its files
  void _watchBack(String root) {
    if (!_watching.add(root)) return;
    var n = 0;
    Timer.periodic(const Duration(seconds: 4), (t) async {
      n++;
      bool back = false;
      try { back = await Directory(root).exists() && (await Directory(root).list().take(1).toList()).isNotEmpty; } catch (_) {}
      if (!back && n < 450) return;
      t.cancel();
      _watching.remove(root);
      if (!back) return;
      await Future.delayed(const Duration(seconds: 3)); // let the phone finish mounting it
      for (final i in items.where((i) => i.failed && i.status == unplugged && driveRootOf(i.file.path) == root)) {
        i..failed = false..status = 'Waiting'..progress = 0;
      }
      notifyListeners();
      _run();
    });
  }

  void retryFailed() {
    for (final i in items.where((i) => i.failed)) {
      i
        ..failed = false
        ..status = 'Waiting'
        ..progress = 0;
    }
    notifyListeners();
    _run();
  }
}

/// Compact upload progress bar shown at the bottom of the app.
class UploadBar extends StatelessWidget {
  const UploadBar({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: UploadCenter.I,
      builder: (context, _) {
        final u = UploadCenter.I;
        if (u.items.isEmpty) return const SizedBox.shrink();
        final total = u.items.length;
        final finished = total - u.pending;
        final cs = Theme.of(context).colorScheme;
        return Material(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => showModalBottomSheet(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => const UploadSheet()),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(children: [
                Icon(u.running ? Icons.cloud_upload_rounded : Icons.cloud_done_rounded, color: u.running ? cs.primary : Brand.green),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(u.running ? 'Uploading $finished of $total' : 'Uploads finished',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    Text('${u.uploaded} uploaded · ${u.skipped} skipped (already there)${u.failed > 0 ? ' · ${u.failed} failed' : ''}',
                        style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
                    const SizedBox(height: 4),
                    Meter(total == 0 ? 0 : finished / total * 100, height: 4, color: cs.primary),
                  ]),
                ),
                if (!u.running) IconButton(icon: const Icon(Icons.close), onPressed: u.clearFinished),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class UploadSheet extends StatelessWidget {
  const UploadSheet({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: UploadCenter.I,
      builder: (context, _) {
        final u = UploadCenter.I;
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.7,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              child: Row(children: [
                const Expanded(child: Text('Uploads', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
                if (u.running) TextButton(onPressed: u.stop, child: const Text('Stop', style: TextStyle(color: Colors.red))),
                if (u.failed > 0 && !u.running) TextButton(onPressed: u.retryFailed, child: Text(u.items.any((i) => i.status == 'Stopped') ? 'Continue' : 'Retry failed')),
                if (!u.running) TextButton(onPressed: () { u.clearFinished(); Navigator.pop(context); }, child: const Text('Clear')),
              ]),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: u.items.length,
                itemBuilder: (_, i) {
                  final it = u.items[u.items.length - 1 - i];
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      it.skipped ? Icons.copy_all_rounded : it.done ? Icons.check_circle : it.failed ? Icons.error : Icons.upload,
                      color: it.skipped ? Brand.orange : it.done ? Brand.green : it.failed ? Colors.red : null,
                    ),
                    title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(it.status, maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (!it.done && !it.failed && it.progress > 0) Meter(it.progress * 100, height: 3, color: Brand.blue),
                    ]),
                  );
                },
              ),
            ),
          ]),
        );
      },
    );
  }
}

// ============================================================
// Gallery picker (no copying: uploads the original files)
// ============================================================
class MediaPicker extends StatefulWidget {
  final String title;
  final bool Function(AssetEntity a)? isOnCloud;
  final RequestType type; // photos only, videos only, or both
  const MediaPicker({super.key, this.title = 'Choose photos & videos', this.isOnCloud, this.type = RequestType.common});
  @override
  State<MediaPicker> createState() => _MediaPickerState();
}

class _MediaPickerState extends State<MediaPicker> {
  List<AssetPathEntity> albums = [];
  AssetPathEntity? album;
  final List<AssetEntity> assets = [];
  final Set<String> sel = {};
  bool loading = true, more = true;
  int page = 0;
  String? error;
  final _thumbs = <String, Future<Uint8List?>>{};

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final p = await PhotoManager.requestPermissionExtend(
        // keep the GPS place in the photos (Android removes it otherwise)
        requestOption: const PermissionRequestOption(androidPermission: AndroidPermission(type: RequestType.common, mediaLocation: true)));
    if (!p.hasAccess) {
      setState(() { error = 'Allow access to photos & videos'; loading = false; });
      return;
    }
    albums = await PhotoManager.getAssetPathList(type: widget.type);
    if (albums.isEmpty) {
      setState(() { loading = false; more = false; });
      return;
    }
    album = albums.first;
    await _more();
  }

  Future<void> _more() async {
    if (album == null) return;
    final list = await album!.getAssetListPaged(page: page, size: 120);
    page++;
    setState(() {
      assets.addAll(list);
      more = list.length == 120;
      loading = false;
    });
  }

  Future<void> _switch(AssetPathEntity a) async {
    setState(() { album = a; assets.clear(); page = 0; loading = true; });
    await _more();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(sel.isEmpty ? widget.title : '${sel.length} selected'),
        actions: [
          if (assets.isNotEmpty)
            TextButton(
              onPressed: () => setState(() {
                final notOnCloud = assets.where((a) => !(widget.isOnCloud?.call(a) ?? false)).map((a) => a.id);
                if (sel.length >= notOnCloud.length) {
                  sel.clear();
                } else {
                  sel.addAll(notOnCloud);
                }
              }),
              child: const Text('Select new'),
            ),
          // the whole album (every photo and video in it, not only the ones loaded so far)
          if (album != null)
            TextButton(
              onPressed: () async {
                final n = await album!.assetCountAsync;
                final all = await album!.getAssetListRange(start: 0, end: n);
                if (!mounted) return;
                setState(() { assets..clear()..addAll(all); more = false; sel..clear()..addAll(all.map((a) => a.id)); });
              },
              child: const Text('Whole album'),
            ),
        ],
        bottom: albums.length > 1
            ? PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: SizedBox(
                  height: 48,
                  child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
                    for (final a in albums)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                        child: ChoiceChip(label: Text(a.name), selected: a.id == album?.id, onSelected: (_) => _switch(a)),
                      ),
                  ]),
                ),
              )
            : null,
      ),
      floatingActionButton: sel.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => Navigator.pop(context, assets.where((a) => sel.contains(a.id)).toList()),
              icon: const Icon(Icons.cloud_upload_rounded),
              label: Text('Upload ${sel.length}'),
            ),
      body: error != null
          ? Center(child: Text(error!))
          : loading && assets.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (more && !loading && n.metrics.pixels > n.metrics.maxScrollExtent - 600) {
                      loading = true;
                      _more();
                    }
                    return false;
                  },
                  child: GridView.builder(
                    padding: const EdgeInsets.all(3),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 120, mainAxisSpacing: 3, crossAxisSpacing: 3),
                    itemCount: assets.length,
                    itemBuilder: (_, i) {
                      final a = assets[i];
                      final on = widget.isOnCloud?.call(a) ?? false;
                      final s = sel.contains(a.id);
                      return GestureDetector(
                        onTap: () => setState(() => s ? sel.remove(a.id) : sel.add(a.id)),
                        child: Stack(fit: StackFit.expand, children: [
                          FutureBuilder<Uint8List?>(
                            future: _thumbs[a.id] ??= a.thumbnailDataWithSize(const ThumbnailSize(240, 240)),
                            builder: (_, snap) => snap.data == null
                                ? Container(color: cs.surfaceContainerHighest)
                                : Image.memory(snap.data!, fit: BoxFit.cover, gaplessPlayback: true),
                          ),
                          if (a.type == AssetType.video)
                            Positioned(
                              left: 4,
                              bottom: 4,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                                child: Text(_dur(a.videoDuration), style: const TextStyle(color: Colors.white, fontSize: 11)),
                              ),
                            ),
                          if (on)
                            const Positioned(right: 4, bottom: 4, child: Icon(Icons.cloud_done_rounded, color: Colors.white, size: 18, shadows: [Shadow(blurRadius: 4)])),
                          if (s) Container(color: Brand.blue.withOpacity(0.35)),
                          Positioned(
                            right: 4,
                            top: 4,
                            child: Icon(s ? Icons.check_circle : Icons.radio_button_unchecked,
                                color: s ? Brand.gold : Colors.white, shadows: const [Shadow(blurRadius: 4)]),
                          ),
                        ]),
                      );
                    },
                  ),
                ),
    );
  }

  String _dur(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

/// Turns picked gallery items into upload jobs (uses the original files, no copies).
Future<List<UpItem>> itemsFromAssets(List<AssetEntity> list, String Function(AssetEntity a) folderFor, {String? album}) async {
  final out = <UpItem>[];
  for (final a in list) {
    final f = await a.originFile;
    if (f == null) continue;
    final t = (await a.titleAsync).trim();
    final name = t.isEmpty ? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}' : t;
    out.add(UpItem(f, name, folderFor(a), mtime: a.createDateSecond, assetId: a.id, album: album));
  }
  return out;
}
