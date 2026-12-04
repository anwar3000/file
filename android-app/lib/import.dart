import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'drivebrowser.dart';
import 'localdrive.dart';
import 'theme.dart';
import 'uploads.dart';
import 'usb.dart' show UsbBackup;

const _orange = Color(0xFFF97316);

/// One place to back up a camera / SD card:
///  • card plugged into the PHONE  → an external drive on the phone and/or Pi Cloud (both at once = two copies)
///  • card / disk plugged into the SERVER → a Pi Cloud drive (copied on the server, the phone can sleep)
/// Files go to  <where>/Camera Import/<camera>/<Photos|Videos|Other files>/<YYYY-MM>/  — anything already there is skipped,
/// and nothing is ever deleted from the card.
class ImportScreen extends StatefulWidget {
  final String? from; // 'p:<phone path>' or 'g:<server device id>'
  final String? to; // phone drive path to preselect as a destination
  const ImportScreen({super.key, this.from, this.to});

  /// a new card / camera showed up: offer this page
  static void offer(BuildContext context, String name) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text('$name plugged in'),
      action: SnackBarAction(label: 'Import', onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ImportScreen()))),
    ));
  }

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  List<PhoneVol> vols = [];
  List<CloudItem> srvUsb = [], cloud = [];
  bool cloudOk = true;
  String? src; // 'p:<phone path>' or 'g:<server device>'
  final srvParts = <String>{}; // server: which disks (parts) of the device to copy
  final dests = <String>{}; // 'p:<path>' and/or 'cloud'
  String cloudDrive = '';
  final dev = TextEditingController();
  bool mediaOnly = true;
  // running (phone source)
  bool running = false, stop = false;
  int total = 0, done = 0, copied = 0, skipped = 0, failed = 0;
  List<UpItem> ups = [];
  String status = '';
  // server source
  Map<String, dynamic>? srvJob;
  String srvTarget = '';
  Timer? _t;

  @override
  void initState() {
    super.initState();
    src = widget.from;
    if (widget.to != null) dests.add('p:${widget.to}');
    _refresh();
    _t = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final v = (await PhoneVol.list()).where((x) => !x.primary).toList();
    List<CloudItem> drives = [];
    try { drives = (await Api.I.list('')).where((d) => d.isDrive && d.ok).toList(); cloudOk = true; } catch (_) { cloudOk = false; }
    if (!mounted) return;
    setState(() {
      vols = v;
      srvUsb = drives.where((d) => d.kind == 'usb').toList();
      cloud = drives.where((d) => d.kind != 'usb').toList();
      if (cloudDrive.isEmpty || !cloud.any((d) => d.name == cloudDrive)) {
        cloudDrive = (cloud.where((d) => d.backup).firstOrNull ?? cloud.firstOrNull)?.name ?? '';
      }
      // pick a source: a card on the phone (the smaller one = the card, the bigger = the drive), else a server disk
      final have = [...v.map((x) => 'p:${x.path}'), ...groups.keys.map((k) => 'g:$k')];
      if (src == null || !have.contains(src)) {
        final cards = [...v]..sort((a, b) => a.total.compareTo(b.total));
        src = null;
        if (cards.isNotEmpty) { src = 'p:${cards.first.path}'; } else if (groups.isNotEmpty) { _selectGroup(groups.keys.first); }
        dev.clear();
      } else if (src!.startsWith('g:')) {
        srvParts.retainAll(srvUsb.map((d) => d.name));
        if (srvParts.isEmpty) _selectGroup(src!.substring(2));
      }
      dests.removeWhere((d) => d.startsWith('p:') && (!v.any((x) => 'p:${x.path}' == d) || d == src));
    });
    await _pickDefaults();
  }

  Future<void> _pickDefaults() async {
    final s = src;
    if (s == null) return;
    final p = await SharedPreferences.getInstance();
    if (s.startsWith('p:')) {
      final path = s.substring(2);
      if (dests.isEmpty) {
        final saved = p.getStringList('imp_dest_$path');
        if (saved != null) {
          dests.addAll(saved.where((d) => d == 'cloud' || (vols.any((x) => 'p:${x.path}' == d) && d != s)));
        } else {
          // default: the other (bigger) drive on the phone, and Pi Cloud when reachable
          final other = vols.where((x) => x.path != path).toList()..sort((a, b) => b.total.compareTo(a.total));
          if (other.isNotEmpty) dests.add('p:${other.first.path}');
          if (cloudOk && cloud.isNotEmpty && other.isEmpty) dests.add('cloud');
        }
      }
      if (dev.text.isEmpty) {
        final saved = p.getString('cam_$path');
        if (saved != null) {
          dev.text = saved;
        } else {
          final idx = await DriveIndex.load(path);
          dev.text = UsbBackup.detect(idx.all.take(400).map((m) => m.path.substring(path.length)).toList(), vols.where((x) => x.path == path).firstOrNull?.name ?? 'Camera');
        }
      }
    } else {
      // card / disk on the server: what the server suggests (it remembers each card)
      if (srvParts.isEmpty) return;
      try {
        final i = await Api.I.get('usb_info', {'name': srvParts.first});
        if (dev.text.isEmpty) dev.text = '${i['device'] ?? ''}';
        srvTarget = '${i['target'] ?? ''}';
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _tick() async {
    if (!mounted) return;
    if (!TickerMode.of(context) && !running && srvJob?['running'] != true) return; // tab not shown
    if (src != null && src!.startsWith('g:') || (srvJob?['running'] == true)) {
      try { final j = await Api.I.get('usb_import_status'); if (mounted) setState(() => srvJob = j); } catch (_) {}
    }
    if (!running && srvJob?['running'] != true) {
      final before = vols.length + srvUsb.length;
      final v = (await PhoneVol.list()).where((x) => !x.primary).toList();
      if (mounted && v.length + srvUsb.length != before) _refresh();
    }
    if (running && mounted) setState(() {});
  }

  /// server USB disks grouped by the physical device they belong to (a camera's memory + its SD card = one device)
  Map<String, List<CloudItem>> get groups {
    final g = <String, List<CloudItem>>{};
    for (final d in srvUsb) { g.putIfAbsent(d.deviceId ?? d.name, () => []).add(d); }
    return g;
  }

  String _groupName(String key) {
    final parts = groups[key] ?? const [];
    final n = parts.map((p) => p.deviceName ?? '').firstWhere((x) => x.trim().isNotEmpty, orElse: () => '');
    if (n.isNotEmpty) return n;
    return parts.length == 1 ? parts.first.name : parts.map((p) => p.name.replaceFirst('USB ', '')).join(' + ');
  }

  void _selectGroup(String key) {
    src = 'g:$key';
    srvParts..clear()..addAll((groups[key] ?? const []).map((d) => d.name));
  }

  String get _device => (dev.text.trim().isEmpty ? 'Camera' : dev.text.trim()).replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  // ---------------- card on the phone ----------------
  Future<void> _runPhone() async {
    final from = src!.substring(2);
    final device = _device;
    final p = await SharedPreferences.getInstance();
    await p.setString('cam_$from', device);
    await p.setStringList('imp_dest_$from', dests.toList());
    setState(() { running = true; stop = false; total = done = copied = skipped = failed = 0; ups = []; status = 'Finding files on the card…'; });
    final files = <(File, int, DateTime)>[];
    await for (final e in Directory(from).list(recursive: true, followLinks: false).handleError((_) {})) {
      if (e is! File) continue;
      final rel = e.path.substring(from.length + 1);
      if (rel.split('/').any((x) => x.startsWith('.') || mediaSkipDirs.contains(x.toLowerCase()))) continue;
      final ext = rel.contains('.') ? rel.split('.').last.toLowerCase() : '';
      if (mediaOnly && !mediaPhotoExt.contains(ext) && !mediaVideoExt.contains(ext)) continue;
      try { final st = await e.stat(); files.add((e, st.size, st.modified)); } catch (_) {}
      if (files.length % 200 == 0 && mounted) setState(() => status = 'Finding files on the card… ${files.length}');
    }
    String kindOf(String name) {
      final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
      return mediaVideoExt.contains(ext) ? 'Videos' : mediaPhotoExt.contains(ext) ? 'Photos' : 'Other files';
    }
    String month(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';
    // Pi Cloud: queue the uploads (they skip what Pi Cloud already has) — runs alongside the drive copy
    if (dests.contains('cloud') && cloudDrive.isNotEmpty) {
      ups = [
        for (final (f, _, d) in files)
          UpItem(f, f.path.split('/').last, '$cloudDrive/Camera Import/$device/${kindOf(f.path)}/${month(d)}', mtime: d.millisecondsSinceEpoch ~/ 1000),
      ];
      if (ups.isNotEmpty) UploadCenter.I.addFiles(ups);
    }
    // drives on the phone
    final locals = [for (final d in dests.where((d) => d.startsWith('p:'))) vols.where((x) => 'p:${x.path}' == d).firstOrNull].whereType<PhoneVol>().toList();
    total = files.length * locals.length;
    for (final t in locals) {
      if (stop) break;
      await Transfer.track('Importing $device → ${t.name}', () async {
        for (final (srcF, size, date) in files) {
          if (stop) break;
          final name = srcF.path.split('/').last;
          final dir = Directory('${t.path}/Camera Import/$device/${kindOf(name)}/${month(date)}');
          status = '${t.name}: $name';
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
            await srcF.copy(part.path);
            await part.rename(dst.path);
            try { await dst.setLastModified(date); } catch (_) {}
            Transfer.I.addBytes(size);
            copied++;
          } catch (_) {
            failed++;
          }
          done++;
        }
      }, onStop: () async { stop = true; });
    }
    if (!mounted) return;
    setState(() {
      running = false;
      status = stop
          ? 'Stopped — $copied copied.'
          : '✓ Done${locals.isNotEmpty ? ' · drives: $copied copied, $skipped already there${failed > 0 ? ', $failed failed' : ''}' : ''}'
              '${ups.isNotEmpty ? ' · Pi Cloud: uploading in the background (see Transfers)' : ''}. Nothing was deleted from the card.';
    });
  }

  // ---------------- card / disk on the server ----------------
  Future<void> _runServer() async {
    if (srvParts.isEmpty) { _snack('Tick at least one part of the device'); return; }
    final target = srvTarget.isNotEmpty ? srvTarget : '$cloudDrive/Camera Import/$_device';
    try {
      await Api.I.post('usb_import', {'names': srvParts.toList(), 'target': target, 'all': mediaOnly ? '0' : '1'});
      _snack('Copying on the server — you can close the app');
      _tick();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  // ---------------- UI ----------------
  @override
  Widget build(BuildContext context) {
    final s = src;
    final onPhone = s != null && s.startsWith('p:');
    final job = srvJob;
    final srvRunning = job?['running'] == true;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Import camera / card'),
        actions: [IconButton(tooltip: 'Look again', onPressed: _refresh, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(padding: const EdgeInsets.fromLTRB(12, 4, 12, 30), children: [
          if (s != null) _flow(s, job),
          _step(1, 'Copy from'),
          if (vols.isEmpty && groups.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
                  Text('Nothing plugged in', style: TextStyle(fontWeight: FontWeight.w700)),
                  SizedBox(height: 4),
                  Text('• Plug the SD card (reader) or camera into the phone — with a USB hub you can add the external drive too.\n'
                      '• Or plug it into the Pi Cloud server: it is copied there, even with the phone off.', style: TextStyle(fontSize: 13, height: 1.4)),
                ]),
              ),
            ),
          for (final v in vols) _source('p:${v.path}', Icons.sd_card_rounded, v.name, 'On this phone · ${fmtSize(v.total - v.free)} used of ${fmtSize(v.total)}'),
          for (final e in groups.entries) _serverDevice(e.key, e.value),
          if (s != null) ...[
            _step(2, 'Copy to'),
            if (onPhone) ...[
              for (final v in vols.where((x) => 'p:${x.path}' != s))
                _dest('p:${v.path}', Icons.usb_rounded, _orange, v.name, 'Drive on this phone · ${fmtSize(v.free)} free', v.readOnly),
              _dest('cloud', Icons.cloud_upload_rounded, Brand.blue, 'Pi Cloud', cloudOk ? 'Uploaded over Wi-Fi / internet' : 'Not reachable now', !cloudOk || cloud.isEmpty),
              if (dests.contains('cloud') && cloud.length > 1) _cloudPicker(),
              if (dests.length > 1)
                const Padding(padding: EdgeInsets.fromLTRB(8, 2, 8, 0), child: Text('✓ Two copies at once — safest.', style: TextStyle(color: Colors.green, fontSize: 12.5))),
            ] else ...[
              _dest('cloud', Icons.dns_rounded, Brand.blue, 'Pi Cloud drive', srvTarget.isEmpty ? '$cloudDrive / Camera Import / $_device' : srvTarget.replaceAll('/', ' / '), false, fixed: true),
              if (cloud.length > 1) _cloudPicker(server: true),
            ],
            _step(3, 'Options'),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextField(
                    controller: dev,
                    enabled: !running && !srvRunning,
                    onChanged: (_) => setState(() { if (!onPhone) srvTarget = '$cloudDrive/Camera Import/$_device'; }),
                    decoration: const InputDecoration(labelText: 'Camera name (its own folder)', hintText: 'DJI, GoPro, Canon…', border: OutlineInputBorder(), isDense: true,
                        prefixIcon: Icon(Icons.photo_camera_rounded)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: mediaOnly,
                    onChanged: running || srvRunning ? null : (v) => setState(() => mediaOnly = v),
                    title: const Text('Photos & videos only'),
                    subtitle: const Text('Off: every file on the card'),
                  ),
                  Text('Into: … / Camera Import / $_device / Photos · Videos / month', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 10),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            if (onPhone) _phoneRun() else _serverRun(job),
          ],
        ]),
      ),
    );
  }

  // ---------- the picture on top: device → arrow → where it goes, with progress ----------
  String _srcName(String s) => s.startsWith('p:')
      ? (vols.where((x) => 'p:${x.path}' == s).firstOrNull?.name ?? 'Card')
      : _groupName(s.substring(2));

  IconData _devIcon(String name) {
    final d = '${dev.text} $name'.toLowerCase();
    if (d.contains('dji') || d.contains('drone') || d.contains('mavic')) return Icons.flight_rounded;
    if (d.contains('gopro') || d.contains('osmo') || d.contains('insta')) return Icons.videocam_rounded;
    if (d.contains('canon') || d.contains('nikon') || d.contains('sony') || d.contains('fuji') || d.contains('camera')) return Icons.photo_camera_rounded;
    return Icons.sd_card_rounded;
  }

  Widget _flow(String s, Map<String, dynamic>? job) {
    final onPhone = s.startsWith('p:');
    final name = _srcName(s);
    final srvRunning = job?['running'] == true;
    // latest photos on the card (phone source, from the saved drive index)
    final idx = onPhone ? DriveIndex.cached(s.substring(2)) : null;
    final peek = idx == null ? const <LocalMedia>[] : idx.photos.take(3).toList();
    final targets = <(IconData, Color, String, double?, String)>[];
    if (onPhone) {
      for (final d in dests.where((d) => d.startsWith('p:'))) {
        final v = vols.where((x) => 'p:${x.path}' == d).firstOrNull;
        if (v == null) continue;
        targets.add((Icons.usb_rounded, _orange, v.name, running || done > 0 ? (total > 0 ? done / total : null) : null,
            running ? '${done.clamp(0, total)} / $total' : (done > 0 ? '✓ $copied new' : '${fmtSize(v.free)} free')));
      }
      if (dests.contains('cloud')) {
        final upDone = ups.where((u) => u.done || u.failed).length;
        targets.add((Icons.cloud_rounded, Brand.blue, 'Pi Cloud', ups.isEmpty ? null : upDone / ups.length,
            ups.isEmpty ? cloudDrive : '$upDone / ${ups.length}'));
      }
    } else {
      final b = ((job?['bytes'] ?? 0) as num).toDouble(), db = ((job?['doneBytes'] ?? 0) as num).toDouble();
      targets.add((Icons.dns_rounded, Brand.blue, 'Pi Cloud', srvRunning || (job?['finished'] ?? 0) != 0 ? (b > 0 ? db / b : null) : null,
          srvRunning ? '${job?['done'] ?? 0} / ${job?['files'] ?? 0}' : (srvTarget.split('/').firstOrNull ?? cloudDrive)));
    }
    final busy = running || srvRunning;
    Widget tile(IconData ic, Color c, String t, String sub, {double? p, Widget? extra}) => Container(
          width: 128,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.white.withOpacity(.10), borderRadius: BorderRadius.circular(18), border: Border.all(color: Colors.white24)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Stack(alignment: Alignment.center, children: [
              SizedBox(width: 58, height: 58, child: CircularProgressIndicator(value: p ?? 0, strokeWidth: 4, color: c, backgroundColor: Colors.white12)),
              CircleAvatar(radius: 24, backgroundColor: c, child: Icon(ic, color: Colors.white, size: 26)),
            ]),
            const SizedBox(height: 6),
            Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
            if (extra != null) ...[const SizedBox(height: 6), extra],
          ]),
        );
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(colors: [Color(0xFF0F172A), Color(0xFF1E3A5F), Color(0xFF7C2D12)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(children: [
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          tile(_devIcon(name), _orange, dev.text.isNotEmpty ? dev.text : name, onPhone ? 'On this phone' : 'On the server',
              p: busy ? 1 : 0,
              extra: peek.isEmpty
                  ? null
                  : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      for (final m in peek)
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 1.5),
                            child: ClipRRect(borderRadius: BorderRadius.circular(5), child: SizedBox(width: 32, height: 32, child: LocalThumb(m)))),
                    ])),
          Expanded(
            child: Column(children: [
              _Arrow(moving: busy),
              const SizedBox(height: 4),
              Text(busy ? 'copying…' : targets.isEmpty ? 'pick where' : 'copy', style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ]),
          ),
          Column(mainAxisSize: MainAxisSize.min, children: [
            if (targets.isEmpty) tile(Icons.help_outline_rounded, Colors.grey, 'Where to?', 'pick below'),
            for (final (i, t) in targets.indexed) ...[
              if (i > 0) const SizedBox(height: 8),
              tile(t.$1, t.$2, t.$3, t.$5, p: t.$4),
            ],
          ]),
        ]),
        if (status.isNotEmpty && onPhone) ...[
          const SizedBox(height: 10),
          Text(status, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      ]),
    );
  }

  Widget _step(int n, String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Row(children: [
          CircleAvatar(radius: 11, backgroundColor: _orange, child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800))),
          const SizedBox(width: 8),
          Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        ]),
      );

  Widget _source(String id, IconData ic, String name, String sub) {
    final on = src == id;
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: on ? _orange : Colors.transparent, width: 2)),
      child: ListTile(
        leading: Icon(ic, color: _orange),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(sub, style: const TextStyle(fontSize: 12)),
        trailing: Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, color: on ? _orange : null),
        onTap: running ? null : () { setState(() { src = id; dests.clear(); dev.clear(); srvTarget = ''; }); _pickDefaults(); },
      ),
    );
  }

  /// one card per physical device on the server; its parts (own memory, SD card…) as ticks, all ticked
  Widget _serverDevice(String key, List<CloudItem> parts) {
    final id = 'g:$key';
    final on = src == id;
    final busy = running || srvJob?['running'] == true;
    final used = parts.fold<int>(0, (a, d) => a + (d.total - d.free));
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: on ? _orange : Colors.transparent, width: 2)),
      child: Column(children: [
        ListTile(
          leading: Icon(_devIcon(_groupName(key)), color: _orange),
          title: Text(_groupName(key), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('On the Pi Cloud server · ${parts.length > 1 ? '${parts.length} parts · ' : ''}${fmtSize(used)} used', style: const TextStyle(fontSize: 12)),
          trailing: Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, color: on ? _orange : null),
          onTap: busy ? null : () { setState(() { _selectGroup(key); dests.clear(); dev.clear(); srvTarget = ''; }); _pickDefaults(); },
        ),
        if (on && parts.length > 1)
          for (final d in parts)
            CheckboxListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 56, right: 12),
              value: srvParts.contains(d.name),
              onChanged: busy ? null : (v) => setState(() => v == true ? srvParts.add(d.name) : srvParts.remove(d.name)),
              title: Text(d.name.replaceFirst('USB ', ''), style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${fmtSize(d.total - d.free)} used of ${fmtSize(d.total)}', style: const TextStyle(fontSize: 12)),
            ),
      ]),
    );
  }

  Widget _dest(String id, IconData ic, Color c, String name, String sub, bool disabled, {bool fixed = false}) {
    final on = fixed || dests.contains(id);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: CheckboxListTile(
        secondary: Icon(ic, color: disabled ? Colors.grey : c),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(sub, style: const TextStyle(fontSize: 12)),
        value: on && !disabled,
        onChanged: disabled || fixed || running ? null : (v) => setState(() => v == true ? dests.add(id) : dests.remove(id)),
      ),
    );
  }

  Widget _cloudPicker({bool server = false}) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
        child: Row(children: [
          const Text('Pi Cloud drive: '),
          DropdownButton<String>(
            value: cloud.any((d) => d.name == cloudDrive) ? cloudDrive : null,
            items: [for (final d in cloud) DropdownMenuItem(value: d.name, child: Text('${d.name} · ${fmtSize(d.free)} free'))],
            onChanged: running ? null : (v) => setState(() { cloudDrive = v ?? cloudDrive; if (server) srvTarget = '$cloudDrive/Camera Import/$_device'; }),
          ),
        ]),
      );

  Widget _phoneRun() {
    final upDone = ups.where((u) => u.done || u.failed).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (running || ups.isNotEmpty) ...[
        if (total > 0) ...[
          Text('Drives on the phone: $done of $total · $copied copied · $skipped already there', style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: total > 0 ? done / total : null, minHeight: 7, color: _orange, borderRadius: BorderRadius.circular(4)),
          const SizedBox(height: 10),
        ],
        if (ups.isNotEmpty) ...[
          Text('Pi Cloud: $upDone of ${ups.length} · ${ups.where((u) => u.skipped).length} already there', style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: ups.isEmpty ? null : upDone / ups.length, minHeight: 7, color: Brand.blue, borderRadius: BorderRadius.circular(4)),
          const SizedBox(height: 10),
        ],
      ],
      if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(status, maxLines: 3, overflow: TextOverflow.ellipsis)),
      if (running)
        OutlinedButton.icon(onPressed: () => setState(() => stop = true), icon: const Icon(Icons.stop_rounded), label: const Text('Stop'))
      else
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _orange, padding: const EdgeInsets.symmetric(vertical: 15)),
          onPressed: dests.isEmpty ? null : _runPhone,
          icon: const Icon(Icons.download_rounded),
          label: Text(dests.isEmpty ? 'Pick where to copy to' : 'Start import (${dests.length} ${dests.length == 1 ? 'copy' : 'copies'})',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ),
      const SizedBox(height: 6),
      const Text('The app keeps running while it copies (the screen may turn off). Eject the drives before unplugging.',
          style: TextStyle(fontSize: 12, color: Colors.grey)),
    ]);
  }

  Widget _serverRun(Map<String, dynamic>? j) {
    final running = j?['running'] == true;
    final files = ((j?['files'] ?? 0) as num).toInt(), dn = ((j?['done'] ?? 0) as num).toInt();
    final bytes = ((j?['bytes'] ?? 0) as num).toInt(), db = ((j?['doneBytes'] ?? 0) as num).toInt();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (j != null && (running || (j['finished'] ?? 0) != 0)) ...[
        Text(running ? 'Copying on the server: $dn of $files files' : '${j['phase'] ?? ''} · ${j['copied'] ?? 0} copied · ${j['skipped'] ?? 0} already on Pi Cloud',
            style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 4),
        if (running) ...[
          LinearProgressIndicator(value: bytes > 0 ? db / bytes : null, minHeight: 7, color: Brand.blue, borderRadius: BorderRadius.circular(4)),
          const SizedBox(height: 3),
          Text('${fmtSize(db)} of ${fmtSize(bytes)}${(j['speed'] ?? 0) > 0 ? ' · ${fmtSize(j['speed'])}/s' : ''}${(j['eta'] ?? 0) > 0 ? ' · ${((j['eta'] as num) / 60).ceil()} min left' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          if ((j['current'] ?? '') != '') Text('${j['current']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        ],
        const SizedBox(height: 10),
      ],
      if (running)
        OutlinedButton.icon(onPressed: () async { await Api.I.get('usb_import_stop'); _tick(); }, icon: const Icon(Icons.stop_rounded), label: const Text('Stop'))
      else
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _orange, padding: const EdgeInsets.symmetric(vertical: 15)),
          onPressed: cloud.isEmpty ? null : _runServer,
          icon: const Icon(Icons.download_rounded),
          label: const Text('Start import on the server', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ),
      const SizedBox(height: 6),
      const Text('Runs on the server: you can close the app. Files Pi Cloud already has (anywhere) are skipped.', style: TextStyle(fontSize: 12, color: Colors.grey)),
    ]);
  }
}

/// → arrow with dots running along it while copying
class _Arrow extends StatefulWidget {
  final bool moving;
  const _Arrow({required this.moving});
  @override
  State<_Arrow> createState() => _ArrowState();
}

class _ArrowState extends State<_Arrow> with SingleTickerProviderStateMixin {
  late final AnimationController a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
  @override
  void initState() { super.initState(); if (widget.moving) a.repeat(); }
  @override
  void didUpdateWidget(covariant _Arrow o) {
    super.didUpdateWidget(o);
    if (widget.moving && !a.isAnimating) a.repeat();
    if (!widget.moving && a.isAnimating) { a.stop(); a.value = 0; }
  }
  @override
  void dispose() { a.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 24,
        child: AnimatedBuilder(
          animation: a,
          builder: (_, __) => CustomPaint(painter: _ArrowPainter(a.value, widget.moving), size: const Size(double.infinity, 24)),
        ),
      );
}

class _ArrowPainter extends CustomPainter {
  final double t;
  final bool moving;
  _ArrowPainter(this.t, this.moving);
  @override
  void paint(Canvas c, Size s) {
    final y = s.height / 2;
    final line = Paint()..color = Colors.white38..strokeWidth = 2.5..strokeCap = StrokeCap.round;
    c.drawLine(Offset(6, y), Offset(s.width - 10, y), line);
    final head = Path()..moveTo(s.width - 14, y - 7)..lineTo(s.width - 4, y)..lineTo(s.width - 14, y + 7);
    c.drawPath(head, line..style = PaintingStyle.stroke);
    if (moving) {
      final dot = Paint()..color = const Color(0xFFFBBF24);
      for (var k = 0; k < 3; k++) {
        final x = 6 + ((t + k / 3) % 1) * (s.width - 20);
        c.drawCircle(Offset(x, y), 4, dot);
      }
    }
  }
  @override
  bool shouldRepaint(covariant _ArrowPainter o) => o.t != t || o.moving != moving;
}
