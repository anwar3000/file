import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'deviceart.dart';
import 'drivebrowser.dart' show DriveIndex;
import 'safdrive.dart';
import 'api.dart';
import 'backup.dart';
import 'import.dart';
import 'localdrive.dart' show PhoneVol;
import 'uploads.dart';

/// Which way do the photos go? Pictures of the two (or three) things with a big arrow between them, so a copy
/// never runs the wrong way. A big USB / NVMe disk: the phone is backed up ONTO it. An SD card / camera / drone:
/// its photos come OFF it onto the phone. Pi Cloud: the drive's photos go up to the server.
enum Way { phoneToDrive, driveToPhone, driveToCloud }

const _photoExt = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif', 'bmp', 'dng', 'insp', 'raw', 'arw', 'cr2', 'nef'};
const _videoExt = {'mp4', 'mov', 'mkv', 'm4v', 'avi', '3gp', 'mts', 'm2ts', 'webm', 'insv', 'lrv'};
const _skip = {'android', 'lost.dir', 'system volume information', r'$recycle.bin', '.thumbnails', 'lost+found'};
const _phoneRoot = '/storage/emulated/0';
const _ch = MethodChannel('picloud/bg');

bool _isMedia(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return _photoExt.contains(ext) || _videoExt.contains(ext) || ext == 'srt';   // .SRT: a drone's flight log, kept next to its video
}

class _Ends {
  final Dev dev;
  final String name;
  final Color color;
  const _Ends(this.dev, this.name, this.color);
}

const _phoneColor = Color(0xFF38BDF8), _driveColor = Color(0xFFF97316), _cloudColor = Color(0xFF34D399);

/// [FROM picture] ━━➜ [TO picture]; the arrow moves while copying
class DirectionPicture extends StatefulWidget {
  final _Ends from, to;
  final bool moving;
  final double size;
  const DirectionPicture({super.key, required this.from, required this.to, this.moving = false, this.size = 64});
  @override
  State<DirectionPicture> createState() => _DirectionPictureState();
}

class _DirectionPictureState extends State<DirectionPicture> with SingleTickerProviderStateMixin {
  late final AnimationController a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void initState() { super.initState(); _sync(); }
  @override
  void didUpdateWidget(covariant DirectionPicture old) { super.didUpdateWidget(old); _sync(); }
  void _sync() {
    final reduce = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
    if (widget.moving && !reduce) { if (!a.isAnimating) a.repeat(); } else { a.stop(); a.value = 0; }
  }
  @override
  void dispose() { a.dispose(); super.dispose(); }

  Widget _end(_Ends e) => SizedBox(
        width: widget.size * 1.3,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          DeviceArt(e.dev, size: widget.size),
          const SizedBox(height: 6),
          Text(e.name, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: widget.size * .2)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final from = widget.from.color, to = widget.to.color;
    return Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
      _end(widget.from),
      Expanded(
        child: SizedBox(
          height: widget.size,
          child: LayoutBuilder(builder: (c, box) => AnimatedBuilder(
                animation: a,
                builder: (_, __) => Stack(alignment: Alignment.centerLeft, children: [
                  Container(height: widget.size * .12, margin: EdgeInsets.only(right: widget.size * .25),
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(9), gradient: LinearGradient(colors: [from, to]))),
                  Positioned(right: 0, child: Icon(Icons.play_arrow_rounded, color: to, size: widget.size * .5)),
                  if (widget.moving)
                    for (final k in [0.0, .33, .66])
                      Positioned(
                        left: ((a.value + k) % 1.0) * (box.maxWidth - widget.size * .5),
                        child: Icon(Icons.photo_rounded, size: widget.size * .3, color: Colors.white),
                      ),
                ]),
              )),
        ),
      ),
      _end(widget.to),
    ]);
  }
}

/// the three ways, as big tiles. The usual one for this kind of drive is marked "Usual for this drive".
class DirectionChooser extends StatefulWidget {
  final String name, root;
  const DirectionChooser({super.key, required this.name, required this.root});
  @override
  State<DirectionChooser> createState() => _DirectionChooserState();
}

class _DirectionChooserState extends State<DirectionChooser> {
  Way? usual;
  Dev dev = Dev.externalDisk;
  int? driveFree, phoneFree, cloudFree;

  @override
  void initState() {
    super.initState();
    _guess();
  }

  /// camera cards have DCIM and are small; backup disks are big and have no camera folders at the top
  Future<void> _guess() async {
    var camera = false;
    try { camera = await Directory('${widget.root}/DCIM').exists() || await Directory('${widget.root}/PRIVATE').exists(); } catch (_) {}
    final vols = await PhoneVol.list();
    final v = vols.where((x) => x.path == widget.root).firstOrNull;
    final small = v != null && v.total > 0 && v.total <= 300 * 1000 * 1000 * 1000;
    if (!mounted) return;
    setState(() {
      dev = guessDev(widget.name, total: v?.total ?? 0, hasDcim: camera);
      usual = camera || (small && RegExp(r'sd|card|dji|gopro|insta|camera|canon|nikon|sony', caseSensitive: false).hasMatch(widget.name)) ? Way.driveToPhone : Way.phoneToDrive;
      driveFree = v?.free;
      phoneFree = vols.where((x) => x.primary).firstOrNull?.free;
    });
    try {
      final d = await Api.I.list('');
      final b = d.where((x) => x.backup).firstOrNull ?? d.firstOrNull;
      if (mounted && b != null && b.total > 0) setState(() => cloudFree = b.free);
    } catch (_) {}
  }

  void _open(Way? w) => Navigator.push(context, MaterialPageRoute(
      builder: (_) => w == null ? const BackupScreen() : w == Way.driveToCloud ? ImportScreen(from: 'p:${widget.root}') : CopyWayScreen(way: w, driveName: widget.name, driveRoot: widget.root)));

  String _free(int? b) {
    if (b == null) return '…';
    if (b >= 1e12) return '${(b / 1e12).toStringAsFixed(1)} TB free';
    if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(b >= 1e11 ? 0 : 1)} GB free';
    return '${(b / 1e6).toStringAsFixed(0)} MB free';
  }

  /// one small pill: [from] › [to], the words, and how much room the destination has
  double chipW = 150;
  Widget _chip(Way? w, Dev from, Dev to, Color toColor, String label, int? free) {
    final on = w != null && usual == w;
    final full = free != null && free > 0 && free < 2e9;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _open(w),
          child: Ink(
            width: chipW,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: LinearGradient(colors: [Colors.white.withOpacity(on ? .28 : .14), toColor.withOpacity(on ? .45 : .22)], begin: Alignment.topLeft, end: Alignment.bottomRight),
              border: Border.all(color: on ? Colors.white : Colors.white24, width: on ? 1.8 : 1),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                DeviceArt(from, size: 40),
                Expanded(child: Icon(Icons.double_arrow_rounded, color: toColor, size: 24)),
                DeviceArt(to, size: 40),
              ]),
              const SizedBox(height: 3),
              Row(children: [
                Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13.5))),
                if (on) const Icon(Icons.star_rounded, color: Color(0xFFFDE047), size: 14),
              ]),
              Text(free == null || free <= 0 ? ' ' : _free(free), maxLines: 1,
                  style: TextStyle(color: full ? const Color(0xFFFECACA) : Colors.white70, fontSize: 10.5, fontWeight: full ? FontWeight.w700 : FontWeight.w400)),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Map<Way?, Widget> chipsNow() => <Way?, Widget>{
      Way.phoneToDrive: _chip(Way.phoneToDrive, Dev.phone, dev, _driveColor, 'Phone → drive', driveFree),
      Way.driveToPhone: _chip(Way.driveToPhone, dev, Dev.phone, _phoneColor, 'Drive → phone', phoneFree),
      Way.driveToCloud: _chip(Way.driveToCloud, dev, Dev.cloud, _cloudColor, 'Drive → Pi Cloud', cloudFree),
      null: _chip(null, Dev.phone, Dev.cloud, _cloudColor, 'Phone → Pi Cloud', cloudFree),
    };
    final order = usual == Way.driveToPhone
        ? [Way.driveToPhone, Way.phoneToDrive, Way.driveToCloud, null]
        : [Way.phoneToDrive, Way.driveToPhone, Way.driveToCloud, null];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      const Padding(padding: EdgeInsets.only(bottom: 6), child: Text('Copy which way?  ★ usual · copies only, nothing is deleted',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12))),
      // the four share the full width (each at least 150 wide; on a narrow phone the row scrolls)
      LayoutBuilder(builder: (c, box) {
        chipW = ((box.maxWidth - 8 * 4) / 4).clamp(150.0, 400.0);
        final chips = chipsNow();
        final row = [for (final w in order) chips[w]!];
        return SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: row));
      }),
    ]);
  }
}

/// One direction, step by step: the picture, what was found, what is already there, then Start.
class CopyWayScreen extends StatefulWidget {
  final Way way;
  final String driveName, driveRoot;
  const CopyWayScreen({super.key, required this.way, required this.driveName, required this.driveRoot});
  @override
  State<CopyWayScreen> createState() => _CopyWayScreenState();
}

class _Job {
  final File src;
  final String dst;
  final int size;
  final DateTime date;
  _Job(this.src, this.dst, this.size, this.date);
}

class _CopyWayScreenState extends State<CopyWayScreen> {
  String phoneName = 'My Phone';
  bool scanning = true, running = false, stop = false, finished = false;
  int found = 0, foundBytes = 0, already = 0, copied = 0, failed = 0, doneBytes = 0;
  int? freeTo;
  String now = '';
  final jobs = <_Job>[];
  DateTime? started;

  Dev devKind = Dev.externalDisk;
  bool get toDrive => widget.way == Way.phoneToDrive;
  /// the same layout Pi Cloud's phone backup uses (server and USB drive): Camera Backup/<phone>/<album>/<YYYY-MM>/<file>
  String get _phoneBase => '${widget.driveRoot}/Camera Backup/$phoneName';
  String get _driveFolder => widget.driveName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
  int get toCopyBytes => jobs.fold(0, (n, j) => n + j.size);

  @override
  void initState() {
    super.initState();
    _scan();
  }

  String _ym(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

  Future<void> _scan() async {
    await BackupService.I.load();
    phoneName = BackupService.I.phoneName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
    final vols = await PhoneVol.list();
    final target = toDrive ? vols.where((v) => v.path == widget.driveRoot).firstOrNull : vols.where((v) => v.primary).firstOrNull;
    freeTo = target?.free;
    final dv = vols.where((v) => v.path == widget.driveRoot).firstOrNull;
    var dcim = false;
    try { dcim = await Directory('${widget.driveRoot}/DCIM').exists(); } catch (_) {}
    if (mounted) setState(() => devKind = guessDev(widget.driveName, total: dv?.total ?? 0, hasDcim: dcim));
    final roots = toDrive ? ['$_phoneRoot/DCIM', '$_phoneRoot/Pictures', '$_phoneRoot/Movies'] : [widget.driveRoot];
    // what the drive already has, anywhere on it (name + size): copied before by any backup, in any folder
    final have = <String>{};
    if (toDrive) {
      if (mounted) setState(() => now = 'Checking what ${widget.driveName} already has…');
      try {
        final idx = DriveIndex.cached(widget.driveRoot) ?? await DriveIndex.load(widget.driveRoot);
        for (final m in idx.all) { have.add('${m.name.toLowerCase()}|${m.size}'); }
      } catch (_) {}
      if (mounted) setState(() => now = '');
    }
    for (final r in roots) {
      if (!mounted) return;
      try {
        await for (final e in Directory(r).list(recursive: true, followLinks: false).handleError((_) {})) {
          if (e is! File) continue;
          final name = e.path.split('/').last;
          if (!_isMedia(name) || name.startsWith('.')) continue;
          final rel = e.path.substring((toDrive ? _phoneRoot : widget.driveRoot).length + 1);
          final parts = rel.split('/');
          if (parts.any((x) => x.startsWith('.') || _skip.contains(x.toLowerCase()))) continue;
          if (toDrive && rel.startsWith('Pictures/From ')) continue;          // what was copied off drives before
          if (!toDrive && rel.startsWith('Phone Backup/')) continue;
          try {
            final st = await e.stat();
            found++; foundBytes += st.size;
            final album = parts.length >= 2 ? parts[parts.length - 2] : 'Photos';
            final dst = toDrive ? '$_phoneBase/$album/${_ym(st.modified)}/$name' : '$_phoneRoot/Pictures/From $_driveFolder/${_ym(st.modified)}/$name';
            if (toDrive && have.contains('${name.toLowerCase()}|${st.size}')) { already++; }
            else {
              final d = File(dst);
              if (await d.exists() && await d.length() == st.size) { already++; } else { jobs.add(_Job(e, dst, st.size, st.modified)); }
            }
          } catch (_) {}
          if (found % 50 == 0 && mounted) setState(() {});
        }
      } catch (_) {}
    }
    if (mounted) setState(() => scanning = false);
  }

  Future<void> _start() async {
    setState(() { running = true; stop = false; started = DateTime.now(); });
    final scanned = <String>[];
    await Transfer.track(toDrive ? 'Phone → ${widget.driveName}' : '${widget.driveName} → phone', () async {
      for (final j in List.of(jobs)) {
        if (stop || !mounted) break;
        setState(() => now = j.src.path.split('/').last);
        try {
          var dst = File(j.dst);
          await dst.parent.create(recursive: true);
          if (await dst.exists()) {        // same name, different file: keep both
            final n = j.dst.split('/').last, dot = n.lastIndexOf('.');
            var k = 1;
            do { dst = File('${dst.parent.path}/${dot > 0 ? '${n.substring(0, dot)} ($k)${n.substring(dot)}' : '$n ($k)'}'); k++; } while (await dst.exists());
          }
          final part = '${dst.parent.path}/.${dst.path.split('/').last}.picloud-part';
          await copyAnyFile(j.src.path, part);
          await File(part).rename(dst.path);
          try { await dst.setLastModified(j.date); } catch (_) {}
          copied++; doneBytes += j.size;
          Transfer.I.addBytes(j.size);
          jobs.remove(j);
          if (!toDrive) { scanned.add(dst.path); if (scanned.length >= 50) { _mediaScan(List.of(scanned)); scanned.clear(); } }
        } catch (_) { failed++; }
        if (mounted) setState(() {});
      }
    }, onStop: () async { stop = true; });
    if (scanned.isNotEmpty) _mediaScan(scanned);
    if (mounted) setState(() { running = false; finished = true; now = ''; });
  }

  /// so the gallery shows the new photos straight away
  void _mediaScan(List<String> paths) { _ch.invokeMethod('mediaScan', {'paths': paths}).catchError((_) => null); }

  String _sz(num b) {
    if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(1)} GB';
    if (b >= 1e6) return '${(b / 1e6).toStringAsFixed(0)} MB';
    return '${(b / 1e3).toStringAsFixed(0)} KB';
  }

  Widget _stat(String n, String label, Color c) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(color: c.withOpacity(.12), borderRadius: BorderRadius.circular(12)),
          child: Column(children: [
            Text(n, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: c)),
            Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const phone = _Ends(Dev.phone, 'This phone', _phoneColor);
    final drive = _Ends(devKind, widget.driveName, _driveColor);
    final from = toDrive ? phone : drive, to = toDrive ? drive : phone;
    final left = jobs.length;
    final noRoom = freeTo != null && freeTo! > 0 && toCopyBytes > freeTo!;
    final where = toDrive ? '${widget.driveName} / Camera Backup / $phoneName / album / month' : 'Phone / Pictures / From $_driveFolder / month';
    final secs = started == null ? 0 : DateTime.now().difference(started!).inSeconds;
    final speed = secs > 2 ? doneBytes / secs : 0;
    return PopScope(
      canPop: !running,
      onPopInvokedWithResult: (did, _) {
        if (!did) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copying… tap Stop first')));
      },
      child: Scaffold(
        appBar: AppBar(title: Text(toDrive ? 'Back up phone → drive' : 'Drive → phone')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 18, 12, 14),
              child: Column(children: [
                DirectionPicture(from: from, to: to, moving: running, size: 104),
                const SizedBox(height: 12),
                Text.rich(TextSpan(children: [
                  const TextSpan(text: 'From '), TextSpan(text: from.name, style: TextStyle(fontWeight: FontWeight.w800, color: from.color)),
                  const TextSpan(text: '  to  '), TextSpan(text: to.name, style: TextStyle(fontWeight: FontWeight.w800, color: to.color)),
                ]), textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 4),
                Text('Into: $where', textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                if (freeTo != null && freeTo! > 0)
                  Text('${_sz(freeTo!)} free on ${to.name}', textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: noRoom ? cs.error : cs.onSurfaceVariant)),
                Text('Nothing on ${from.name} is deleted or changed.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
          const SizedBox(height: 10),
          Row(children: [
            _stat('$found', 'photos & videos\non ${from.name.length > 12 ? 'source' : from.name}', _phoneColor),
            const SizedBox(width: 8),
            _stat('$already', 'already\ncopied', Colors.grey),
            const SizedBox(width: 8),
            _stat(scanning ? '…' : '$left', 'to copy\n${_sz(toCopyBytes)}', _cloudColor),
          ]),
          const SizedBox(height: 12),
          if (scanning)
            Row(children: [
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 10),
              Expanded(child: Text(now.isNotEmpty ? now : 'Looking at ${from.name}… $found found (${_sz(foundBytes)})')),
            ]),
          if (noRoom && !running && !finished)
            Card(
              color: cs.errorContainer,
              child: Padding(padding: const EdgeInsets.all(12), child: Text('Not enough space on ${to.name}: needs ${_sz(toCopyBytes)}, only ${_sz(freeTo!)} free. It will copy until it is full.',
                  style: TextStyle(color: cs.onErrorContainer))),
            ),
          if (running || (finished && copied + failed > 0)) ...[
            LinearProgressIndicator(value: (copied + left) == 0 ? 1 : copied / (copied + left), minHeight: 10, borderRadius: BorderRadius.circular(6)),
            const SizedBox(height: 6),
            Text('${finished ? 'Done' : 'Copying'}: $copied of ${copied + left}  ·  ${_sz(doneBytes)}${speed > 0 ? '  ·  ${_sz(speed)}/s' : ''}${failed > 0 ? '  ·  $failed failed' : ''}'),
            if (now.isNotEmpty) Text(now, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
          ],
          if (!scanning && !running)
            left == 0
                ? Card(child: ListTile(leading: const Icon(Icons.check_circle_rounded, color: Colors.green, size: 32),
                    title: Text(finished ? 'All copied' : 'Everything is already on ${to.name}'),
                    subtitle: Text('$found photos & videos checked')))
                : FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56), backgroundColor: to.color, foregroundColor: Colors.black),
                    onPressed: _start,
                    icon: Icon(toDrive ? Icons.arrow_forward_rounded : Icons.arrow_forward_rounded),
                    label: Text('Copy $left to ${to.name}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
          if (running)
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: () => setState(() => stop = true),
              icon: const Icon(Icons.stop_rounded), label: const Text('Stop (what is copied stays)')),
          const SizedBox(height: 12),
          Text(toDrive
              ? 'Copies the phone\'s Camera, Pictures and Movies folders into Camera Backup, the same place as the Pi Cloud phone backup. A photo already anywhere on the drive (same name and size) is not copied again.'
              : 'Photos and videos go into Pictures › From $_driveFolder › month, so the Gallery shows them as an album. Next time only new ones are copied.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }
}
