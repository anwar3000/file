import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'safdrive.dart';
import 'api.dart';
import 'drivebrowser.dart';
import 'localdrive.dart';
import 'main.dart' show FolderPicker;
import 'props.dart';
import 'theme.dart';
import 'uploads.dart';
import 'xferstats.dart';
import 'sync.dart';
import 'usbdisks.dart' show UsbActions;
import 'usb.dart' show UsbBackup;

const _orange = Color(0xFFF97316);
const _green = Color(0xFF10B981);
/// camera imports kept on the phone itself (to copy to the HDD later)
const phoneImportRoot = '/storage/emulated/0/Pi Cloud';
const phoneCamDir = '/storage/emulated/0/DCIM'; // the phone's own camera photos & videos
const _sysDirs = {'system volume information', r'$recycle.bin', 'lost+found', 'found.000', 'android', 'lost.dir', '.trashes'};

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
  Map<String, dynamic>? srvDisk; // the server remembers each disk: seen before? what was copied from it?
  // what the selected device is: 'camera' (copy photos off it) or 'backup' (a drive kept the same as Pi Cloud)
  String role = 'camera';
  // drive → drive on the server (src 'd:<Drive/folder>'): where to, and one way or both ways
  String d2dTo = '';
  bool d2dBoth = false;
  bool remembered = false; // the choices came from last time
  Set<String> _seen = {};
  // backup drive on the server
  Map<String, dynamic>? mirror, preview, mq;
  final mirrorSel = <String>{};
  bool checking = false;
  // backup drive on the phone
  List<String> hddFolders = [];
  final hddSel = <String>{};
  bool goUp = true, goDown = true, phoneToHdd = true, hasPhoneImports = false;
  int downTotal = 0, downDone = 0, downCopied = 0;
  // "copy in": which top folders, into which folder on Pi Cloud
  List<String> devFolders = [];
  final copySel = <String>{};
  final intoCtl = TextEditingController();
  bool dedupe = true, everyFile = true;
  // "copy out": browsing Pi Cloud to pick what goes onto the device
  String outAt = '';
  List<CloudItem> outItems = [];
  bool outLoading = false;
  final outSel = <String, int>{}; // Pi Cloud path → size (0 = folder)
  final outInto = TextEditingController(text: 'From Pi Cloud');
  // what the phone is copying right now: direction ('up' to Pi Cloud / 'down' to a drive), from, to, size
  ({String dir, String from, String to, int size})? now;
  DateTime? started;
  int phoneBytes = 0;
  bool pausedPhone = false;
  /// phone copies: wait here while paused
  Future<void> _gate() async { while (pausedPhone && !stop) { await Future.delayed(const Duration(milliseconds: 400)); } }
  Timer? _t;
  int _n = 0;

  @override
  void initState() {
    super.initState();
    src = widget.from;
    if (widget.to != null) dests.add('p:${widget.to}');
    _refresh();
    _t = Timer.periodic(const Duration(seconds: 1), (_) { _n++; if (running && mounted) setState(() {}); if (_n % 2 == 0) _tick(); });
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
      // something NEW was plugged in: show it straight away (with what it did last time)
      final fresh = have.where((h) => !_seen.contains(h)).toList();
      if (_seen.isNotEmpty && fresh.isNotEmpty && !running && srvJob?['running'] != true) {
        src = fresh.first; srvParts.clear(); dests.clear(); dev.clear(); srvTarget = ''; srvDisk = null; mirror = null; preview = null; hddFolders = [];
        if (src!.startsWith('g:')) _selectGroup(src!.substring(2));
      }
      _seen = have.toSet();
      if (src != null && (src!.startsWith('d:') || src!.startsWith('p:$phoneCamDir'))) {
        // a Pi Cloud drive / folder, or the phone's own camera folder, is the source: nothing to check here
      } else if (src == null || !have.contains(src)) {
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
    if (s.startsWith('d:')) {
      d2dTo = p.getString('d2d_to_${s.substring(2)}') ?? d2dTo;
      d2dBoth = p.getBool('d2d_both_${s.substring(2)}') ?? false;
      remembered = p.containsKey('d2d_to_${s.substring(2)}');
      if (mounted) setState(() => role = 'd2d');
      return;
    }
    final cd = p.getString('cdrv_${_roleKey(s)}');
    if (cd != null && cloud.any((d) => d.name == cd)) cloudDrive = cd;
    remembered = p.containsKey(_roleKey(s));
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
        srvDisk = (i['disk'] as Map?)?.cast<String, dynamic>();
      } catch (_) {}
    }
    if (mounted) setState(() {});
    await _loadRole();
  }

  Future<void> _tick() async {
    if (!mounted) return;
    if (!TickerMode.of(context) && !running && srvJob?['running'] != true) return; // tab not shown
    if (src != null && (src!.startsWith('g:') || src!.startsWith('d:')) || (srvJob?['running'] == true)) {
      if (role == 'backup' && !src!.startsWith('d:')) {
        try { final j = await Api.I.get('mirror_status'); if (mounted) setState(() => mq = j); } catch (_) {}
      } else {
        try { final j = await Api.I.get('usb_import_status'); if (mounted) setState(() => srvJob = j); } catch (_) {}
      }
    }
    if (!running && srvJob?['running'] != true) {
      final before = vols.length + srvUsb.length;
      final v = (await PhoneVol.list()).where((x) => !x.primary).toList();
      if (mounted && v.length + srvUsb.length != before) _refresh();
    }
  }

  String _roleKey(String s) => s.startsWith('d:') ? 'role_d_${s.substring(2)}' : s.startsWith('p:') ? 'role_p_${s.substring(2)}' : 'role_g_${_groupName(s.substring(2))}';
  String? get _srvName => srvParts.isNotEmpty ? srvParts.first : null;

  Future<void> _loadRole() async {
    final s = src;
    if (s == null) return;
    final p = await SharedPreferences.getInstance();
    var r = p.getString(_roleKey(s));
    if (r == null) {
      // a guess: big drives and drives that already hold a Pi Cloud copy are backup drives; cards / cameras are small
      if (s.startsWith('p:')) {
        final path = s.substring(2);
        final v = vols.where((x) => x.path == path).firstOrNull;
        r = (await Directory('$path/Camera Backup').exists()) || (v != null && v.total >= 400000000000) ? 'backup' : 'camera';
      } else {
        final parts = groups[s.substring(2)] ?? const [];
        final total = parts.fold<int>(0, (a, d) => a + d.total);
        r = total >= 400000000000 ? 'backup' : 'camera';
      }
    }
    if (!mounted) return;
    setState(() => role = r!);
    if (role == 'backup') await _loadBackup();
    if (role == 'copy') await _loadCopy();
  }

  Future<void> _setRole(String r) async {
    final s = src;
    if (s == null) return;
    (await SharedPreferences.getInstance()).setString(_roleKey(s), r);
    setState(() { role = r; preview = null; });
    _saveDrive();
    if (r == 'backup') await _loadBackup();
    if (r == 'copy') await _loadCopy();
  }

  Future<void> _outOpen(String at) async {
    setState(() { outAt = at; outLoading = true; });
    try {
      final l = await Api.I.list(at);
      if (mounted && outAt == at) setState(() => outItems = at.isEmpty ? l.where((d) => d.isDrive && d.kind != 'usb').toList() : l);
    } catch (e) {
      if (mounted) _snack('$e');
    }
    if (mounted) setState(() => outLoading = false);
  }

  Future<void> _runOutServer() async {
    final drive = srvParts.isNotEmpty ? srvParts.first : null;
    if (drive == null || outSel.isEmpty) return;
    final into = outInto.text.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    try {
      await Api.I.post('usb_import', {'names': outSel.keys.toList(), 'target': into.isEmpty ? drive : '$drive/$into', 'layout': 'out', 'all': '1'});
      _snack('Copying onto the disk on the server — you can close the app');
      _tick();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  /// phone: download the picked Pi Cloud folders / files onto the drive plugged into the phone
  Future<void> _runOutPhone() async {
    final root = src!.substring(2);
    final into = outInto.text.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final base = into.isEmpty ? root : '$root/$into';
    setState(() { running = true; stop = false; pausedPhone = false; downTotal = downDone = downCopied = 0; failed = 0; status = 'Listing what to copy…'; started = DateTime.now(); phoneBytes = 0; now = null; });
    final todo = <(String, String, int, int)>[]; // cloud path, local path, size, mtime
    for (final e in outSel.entries) {
      final name = e.key.split('/').last;
      final parent = e.key.contains('/') ? e.key.substring(0, e.key.lastIndexOf('/')) : '';
      try {
        final j = await Api.I.get('list_all', {'path': e.key});
        final files = (j['files'] as List);
        if (files.isEmpty && e.value > 0) {
          todo.add((e.key, '$base/$name', e.value, 0)); // a single file
        } else {
          for (final x in files) {
            todo.add(('${e.key}/${x[0]}', '$base/$name/${x[0]}', (x[1] as num).toInt(), (x[2] as num).toInt()));
          }
        }
      } catch (_) {
        if (e.value > 0) todo.add((e.key, '$base/$name', e.value, 0));
      }
      if (parent.isEmpty) {}
    }
    downTotal = todo.length;
    await Transfer.track('Copying Pi Cloud → ${_srcName(src!)}', () async {
      for (final (cp, lp, size, mt) in todo) {
        await _gate();
        if (stop) break;
        final dst = File(lp);
        now = (dir: 'down', from: cp, to: '${_srcName(src!)}${lp.substring(root.length)}', size: size);
        status = '↓ ${cp.split('/').last}';
        try {
          if (await dst.exists() && await dst.length() == size) { downDone++; continue; }
          await dst.parent.create(recursive: true);
          final part = File('${dst.parent.path}/.${lp.split('/').last}.picloud-part');
          int last = 0;
          await Api.I.download(cp, part, onProgress: (g, t) { Transfer.I.addBytes(g - last); phoneBytes += g - last; last = g; });
          await part.rename(dst.path);
          if (mt > 0) { try { await dst.setLastModified(DateTime.fromMillisecondsSinceEpoch(mt * 1000)); } catch (_) {} }
          downCopied++;
        } catch (_) {
          failed++;
        }
        downDone++;
      }
    }, onStop: () async { stop = true; });
    now = null;
    if (!mounted) return;
    setState(() { running = false; status = stop ? 'Stopped — $downCopied copied.' : '✓ Done · $downCopied copied · ${downTotal - downCopied - failed} already there${failed > 0 ? ' · $failed failed' : ''}.'; });
  }

  List<Widget> _outUi(bool onPhone, Map<String, dynamic>? job) {
    final srvBusy = job?['running'] == true;
    final busy = srvBusy || running;
    if (outItems.isEmpty && !outLoading && outAt.isEmpty) WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && outItems.isEmpty) _outOpen(''); });
    final picked = outSel.length;
    final pickedBytes = outSel.values.fold<int>(0, (a, b) => a + b);
    return [
      _step(2, 'Pick from Pi Cloud'),
      Card(
        child: Column(children: [
          ListTile(
            dense: true,
            leading: outAt.isEmpty ? const Icon(Icons.cloud_rounded, color: Brand.blue) : IconButton(
              icon: const Icon(Icons.arrow_upward_rounded),
              onPressed: busy ? null : () => _outOpen(outAt.contains('/') ? outAt.substring(0, outAt.lastIndexOf('/')) : ''),
            ),
            title: Text(outAt.isEmpty ? 'Pi Cloud drives' : '/$outAt', style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Tick to copy · tap a folder name to open it'),
          ),
          if (outLoading) const LinearProgressIndicator(minHeight: 2),
          for (final it in outItems)
            CheckboxListTile(
              dense: true,
              controlAffinity: ListTileControlAffinity.trailing,
              value: outSel.containsKey(it.path),
              onChanged: busy || outAt.isEmpty ? null : (v) => setState(() => v == true ? outSel[it.path] = it.isDir ? 0 : it.size : outSel.remove(it.path)),
              secondary: Icon(it.isDir ? Icons.folder_rounded : Icons.insert_drive_file_outlined, color: it.isDir ? Brand.gold : Colors.grey),
              title: InkWell(
                onTap: it.isDir && !busy ? () => _outOpen(it.path) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Expanded(child: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                    if (it.isDir) const Icon(Icons.chevron_right_rounded, size: 18, color: Colors.grey),
                  ]),
                ),
              ),
              subtitle: Text(it.isDir ? (outAt.isEmpty ? 'Open to pick folders' : 'Folder') : fmtSize(it.size), style: const TextStyle(fontSize: 11.5)),
            ),
        ]),
      ),
      if (picked > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
          child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Picked $picked${pickedBytes > 0 ? ' · files ${fmtSize(pickedBytes)}' : ''}:', style: const TextStyle(fontWeight: FontWeight.w700)),
            for (final p in outSel.keys)
              InputChip(
                visualDensity: VisualDensity.compact,
                label: Text(p.split('/').last, style: const TextStyle(fontSize: 12)),
                onDeleted: busy ? null : () => setState(() => outSel.remove(p)),
              ),
          ]),
        ),
      _step(3, 'Onto ${_srcName(src!)}'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: TextField(
          controller: outInto,
          enabled: !busy,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Folder on the device (empty = top of the disk)', prefixIcon: Icon(Icons.create_new_folder_outlined),
              border: OutlineInputBorder(), isDense: true),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Text('Into: ${_srcName(src!)}${outInto.text.trim().isEmpty ? '' : ' / ${outInto.text.trim()}'} / <picked folders>. Files already there are skipped.',
            style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ),
      if (onPhone) ...[
        if (!running && status.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(status)),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _orange, padding: const EdgeInsets.symmetric(vertical: 15)),
          onPressed: running || picked == 0 || !cloudOk ? null : _runOutPhone,
          icon: const Icon(Icons.logout_rounded),
          label: Text(picked == 0 ? 'Pick what to copy' : 'Copy $picked onto the device', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ),
      ] else
        _serverRun(job, startLabel: picked == 0 ? 'Pick what to copy' : 'Copy $picked onto the disk', onStart: picked == 0 ? null : _runOutServer),
    ];
  }

  /// the device's top folders (to tick which ones go into Pi Cloud)
  Future<void> _loadCopy() async {
    final s = src;
    if (s == null) return;
    final out = <String>[];
    if (s.startsWith('p:')) {
      try {
        await for (final e in Directory(s.substring(2)).list(followLinks: false)) {
          final n = e.path.split('/').last;
          if (n.startsWith('.') || _sysDirs.contains(n.toLowerCase())) continue;
          out.add(e is Directory ? n : '$n\u0000');
        }
      } catch (_) {}
    } else {
      for (final part in srvParts) {
        try {
          for (final it in await Api.I.list(part)) {
            if (it.name.startsWith('.') || _sysDirs.contains(it.name.toLowerCase())) continue;
            out.add(it.isDir ? it.name : '${it.name}\u0000');
          }
        } catch (_) {}
      }
    }
    out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (!mounted) return;
    setState(() {
      devFolders = out.toSet().toList();
      copySel..clear()..addAll(devFolders);
    });
  }

  Future<void> _runCopyServer() async {
    if (srvParts.isEmpty || cloudDrive.isEmpty) return;
    final into = intoCtl.text.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final target = into.isEmpty ? cloudDrive : '$cloudDrive/$into';
    final picked = copySel.map((f) => f.replaceAll('\u0000', '')).toList();
    try {
      await Api.I.post('usb_import', {
        'names': srvParts.toList(), 'target': target, 'all': everyFile ? '1' : '0', 'layout': 'same', 'dedupe': dedupe ? '1' : '0',
        if (picked.length < devFolders.length) 'folders': picked,
      });
      _snack('Copying on the server — you can close the app');
      _tick();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  /// phone: upload the ticked folders, same structure
  Future<void> _runCopyPhone() async {
    final root = src!.substring(2);
    final into = intoCtl.text.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final base = into.isEmpty ? cloudDrive : '$cloudDrive/$into';
    setState(() { running = true; stop = false; ups = []; status = 'Finding files…'; started = DateTime.now(); phoneBytes = 0; });
    final items = <UpItem>[];
    for (final f in copySel) {
      final name = f.replaceAll('\u0000', '');
      final e0 = FileSystemEntity.typeSync('$root/$name');
      final List<FileSystemEntity> found = [];
      if (e0 == FileSystemEntityType.file) {
        found.add(File('$root/$name'));
      } else if (e0 == FileSystemEntityType.directory) {
        await for (final e in Directory('$root/$name').list(recursive: true, followLinks: false).handleError((_) {})) { found.add(e); }
      }
      for (final e in found) {
        if (e is! File) continue;
        final rel = e.path.substring(root.length + 1);
        if (rel.split('/').any((x) => x.startsWith('.'))) continue;
        final ext = rel.contains('.') ? rel.split('.').last.toLowerCase() : '';
        if (!everyFile && !mediaPhotoExt.contains(ext) && !mediaVideoExt.contains(ext)) continue;
        final dir = rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
        try { items.add(UpItem(e, rel.split('/').last, dir.isEmpty ? base : '$base/$dir', mtime: (await e.lastModified()).millisecondsSinceEpoch ~/ 1000)); } catch (_) {}
      }
    }
    ups = items;
    if (items.isNotEmpty) UploadCenter.I.addFiles(items);
    if (mounted) {
      setState(() {
        running = false;
        status = items.isEmpty ? 'Nothing to copy.' : '↑ ${items.length} files going to Pi Cloud in the background (already there = skipped). See the progress below.';
      });
    }
  }

  List<Widget> _copyUi(bool onPhone, Map<String, dynamic>? job) {
    final srvBusy = job?['running'] == true;
    final into = intoCtl.text.trim();
    return [
      _step(2, 'What to copy'),
      Card(
        child: Column(children: [
          if (devFolders.isEmpty) const ListTile(title: Text('Reading the device…')),
          if (devFolders.length > 1)
            CheckboxListTile(
              dense: true,
              title: const Text('Everything', style: TextStyle(fontWeight: FontWeight.w700)),
              value: copySel.length == devFolders.length,
              onChanged: srvBusy || running ? null : (v) => setState(() { copySel.clear(); if (v == true) copySel.addAll(devFolders); }),
            ),
          for (final f in devFolders)
            CheckboxListTile(
              dense: true,
              secondary: Icon(f.endsWith('\u0000') ? Icons.insert_drive_file_outlined : Icons.folder_rounded, color: _orange),
              title: Text(f.replaceAll('\u0000', ''), style: const TextStyle(fontWeight: FontWeight.w600)),
              value: copySel.contains(f),
              onChanged: srvBusy || running ? null : (v) => setState(() => v == true ? copySel.add(f) : copySel.remove(f)),
            ),
        ]),
      ),
      _step(3, 'Copy into'),
      if (cloud.length > 1) _cloudPicker(),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: TextField(
          controller: intoCtl,
          enabled: !srvBusy && !running,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Folder on Pi Cloud (empty = straight onto the drive)',
            hintText: 'e.g. From NVMe',
            prefixIcon: Icon(Icons.create_new_folder_outlined),
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
        child: Text('Into: $cloudDrive${into.isEmpty ? '' : ' / $into'} / <the same folders>', style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ),
      SwitchListTile(
        dense: true,
        value: dedupe,
        onChanged: srvBusy || running ? null : (v) => setState(() => dedupe = v),
        title: const Text('Skip files Pi Cloud already has anywhere'),
        subtitle: const Text('Saves space. Off: copy everything, even duplicates'),
      ),
      SwitchListTile(
        dense: true,
        value: everyFile,
        onChanged: srvBusy || running ? null : (v) => setState(() => everyFile = v),
        title: const Text('Every file'),
        subtitle: const Text('Off: photos & videos only'),
      ),
      const SizedBox(height: 8),
      if (onPhone) ...[
        if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(status)),
        if (ups.isNotEmpty) ...[
          Text('↑ ${ups.where((u) => u.done || u.failed).length} of ${ups.length} · ${ups.where((u) => u.skipped).length} already there', style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: ups.where((u) => u.done || u.failed).length / ups.length, minHeight: 7, color: Brand.blue, borderRadius: BorderRadius.circular(4)),
          const SizedBox(height: 10),
        ],
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _orange, padding: const EdgeInsets.symmetric(vertical: 15)),
          onPressed: running || copySel.isEmpty || !cloudOk ? null : _runCopyPhone,
          icon: const Icon(Icons.drive_file_move_rounded),
          label: Text(cloudOk ? 'Copy into Pi Cloud' : 'Pi Cloud not reachable', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ),
      ] else
        _serverRun(job, startLabel: 'Copy into Pi Cloud', onStart: copySel.isEmpty ? null : _runCopyServer),
    ];
  }

  Future<void> _loadBackup() async {
    final s = src;
    if (s == null) return;
    if (s.startsWith('g:')) {
      final n = _srvName;
      if (n == null) return;
      try {
        final j = await Api.I.get('mirror_info', {'name': n, if (cloudDrive.isNotEmpty) 'dest': cloudDrive});
        if (!mounted) return;
        setState(() {
          mirror = j;
          mq = (j['status'] as Map?)?.cast<String, dynamic>();
          if ((j['dest'] ?? '') != '') cloudDrive = j['dest'];
          mirrorSel..clear()..addAll([for (final f in (j['folders'] as List)) if (f['on'] == true) '${f['name']}']);
        });
      } on ApiError catch (e) {
        _snack(e.message);
      }
    } else {
      final path = s.substring(2);
      final dirs = <String>[];
      try {
        await for (final e in Directory(path).list(followLinks: false)) {
          if (e is! Directory) continue;
          final n = e.path.split('/').last;
          if (n.startsWith('.') || _sysDirs.contains(n.toLowerCase())) continue;
          dirs.add(n);
        }
      } catch (_) {}
      dirs.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      final p = await SharedPreferences.getInstance();
      final saved = p.getStringList('mirror_p_$path');
      hasPhoneImports = await Directory('$phoneImportRoot/Camera Import').exists();
      if (!mounted) return;
      setState(() {
        hddFolders = dirs;
        hddSel..clear()..addAll(saved ?? dirs.where((d) => d != 'Pi Cloud'));
      });
    }
  }

  /// server: keep the chosen folders the same on the HDD and the Pi Cloud drive
  Future<void> _mirrorCheck() async {
    final n = _srvName;
    if (n == null) return;
    setState(() { checking = true; preview = null; });
    try {
      await Api.I.post('mirror_set', {'name': n, 'dest': cloudDrive, 'folders': mirrorSel.toList()});
      final j = await Api.I.get('mirror_preview', {'name': n, 'dest': cloudDrive});
      if (mounted) setState(() => preview = j);
    } on ApiError catch (e) {
      _snack(e.message);
    }
    if (mounted) setState(() => checking = false);
  }

  Future<void> _mirrorStart() async {
    final n = _srvName;
    if (n == null) return;
    try {
      await Api.I.post('mirror_set', {'name': n, 'dest': cloudDrive, 'folders': mirrorSel.toList()});
      await Api.I.post('mirror_start', {'name': n, 'dest': cloudDrive});
      _snack('Syncing on the server — you can close the app');
      final j = await Api.I.get('mirror_status');
      if (mounted) setState(() => mq = j);
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  /// phone: HDD folders ⇄ the same folders on a Pi Cloud drive (+ the phone's camera imports → HDD)
  Future<void> _runPhoneMirror() async {
    final hdd = src!.substring(2);
    final sel = hddSel.toList();
    await (await SharedPreferences.getInstance()).setStringList('mirror_p_$hdd', sel);
    setState(() { running = true; stop = false; pausedPhone = false; ups = []; downTotal = downDone = downCopied = 0; copied = skipped = failed = 0; status = 'Looking at both sides…'; started = DateTime.now(); phoneBytes = 0; now = null; });
    // ↑ HDD → Pi Cloud (the upload queue skips what Pi Cloud already has)
    if (goUp && cloudDrive.isNotEmpty) {
      final items = <UpItem>[];
      for (final f in sel) {
        final root = Directory('$hdd/$f');
        if (!await root.exists()) continue;
        await for (final e in root.list(recursive: true, followLinks: false).handleError((_) {})) {
          if (e is! File) continue;
          final rel = e.path.substring(hdd.length + 1);
          if (rel.split('/').any((x) => x.startsWith('.'))) continue;
          final dir = rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
          try { items.add(UpItem(e, rel.split('/').last, '$cloudDrive/$dir', mtime: (await e.lastModified()).millisecondsSinceEpoch ~/ 1000)); } catch (_) {}
        }
      }
      ups = items;
      if (items.isNotEmpty) UploadCenter.I.addFiles(items);
    }
    await Transfer.track('Keeping ${_srcName(src!)} the same as Pi Cloud', () async {
      // ↓ Pi Cloud → HDD: what the HDD does not have yet
      if (goDown && cloudDrive.isNotEmpty) {
        final todo = <(String, int, int)>[];
        for (final f in sel) {
          if (stop) break;
          try {
            final j = await Api.I.get('list_all', {'path': '$cloudDrive/$f'});
            for (final x in (j['files'] as List)) {
              final rel = '$f/${x[0]}';
              final size = (x[1] as num).toInt();
              final local = File('$hdd/$rel');
              if (await local.exists() && await local.length() == size) continue;
              todo.add((rel, size, (x[2] as num).toInt()));
            }
          } catch (_) {}
        }
        downTotal = todo.length;
        for (final (rel, size, mt) in todo) {
          await _gate();
          if (stop) break;
          status = '↓ $rel';
          now = (dir: 'down', from: '$cloudDrive/$rel', to: '${_srcName(src!)}/$rel', size: size);
          final dst = File('$hdd/$rel');
          final part = File('${dst.parent.path}/.${rel.split('/').last}.picloud-part');
          try {
            await dst.parent.create(recursive: true);
            if (await dst.exists()) { downDone++; failed++; continue; } // a different file with that name: leave it
            int last = 0;
            await Api.I.download('$cloudDrive/$rel', part, onProgress: (g, t) { Transfer.I.addBytes(g - last); phoneBytes += g - last; last = g; });
            await part.rename(dst.path);
            try { await dst.setLastModified(DateTime.fromMillisecondsSinceEpoch(mt * 1000)); } catch (_) {}
            downCopied++;
          } catch (_) {
            try { await part.delete(); } catch (_) {}
            failed++;
          }
          downDone++;
        }
      }
      // the phone's own camera imports → HDD (same Camera Import folders)
      if (phoneToHdd && hasPhoneImports && !stop) {
        final from = '$phoneImportRoot/Camera Import';
        await for (final e in Directory(from).list(recursive: true, followLinks: false).handleError((_) {})) {
          await _gate();
          if (stop) break;
          if (e is! File) continue;
          final rel = e.path.substring(from.length + 1);
          final dst = File('$hdd/Camera Import/$rel');
          try {
            final size = await e.length();
            now = (dir: 'down', from: 'This phone/Camera Import/$rel', to: '${_srcName(src!)}/Camera Import/$rel', size: size);
            if (await dst.exists() && await dst.length() == size) { skipped++; continue; }
            if (await dst.exists()) { failed++; continue; }
            await dst.parent.create(recursive: true);
            final part = File('${dst.parent.path}/.${dst.path.split('/').last}.picloud-part');
            await copyAnyFile(e.path, part.path);
            await part.rename(dst.path);
            try { await dst.setLastModified(await e.lastModified()); } catch (_) {}
            Transfer.I.addBytes(size);
            copied++;
            status = 'Phone → HDD: $rel';
          } catch (_) {
            failed++;
          }
        }
      }
    }, onStop: () async { stop = true; });
    now = null;
    if (!mounted) return;
    setState(() {
      running = false;
      status = stop
          ? 'Stopped.'
          : '✓ Done · ↓ $downCopied new on the HDD${copied > 0 ? ' · $copied phone imports → HDD' : ''}${ups.isNotEmpty ? ' · ↑ uploading ${ups.length} to Pi Cloud in the background (already there = skipped)' : ''}'
              '${failed > 0 ? ' · $failed left (same name, different file)' : ''}. Nothing was deleted.';
    });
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
    setState(() { running = true; stop = false; pausedPhone = false; total = done = copied = skipped = failed = 0; ups = []; status = 'Finding files on the card…'; started = DateTime.now(); phoneBytes = 0; now = null; });
    final files = <(File, int, DateTime)>[];
    await for (final e in Directory(from).list(recursive: true, followLinks: false).handleError((_) {})) {
      if (e is! File) continue;
      final rel = e.path.substring(from.length + 1);
      if (rel.split('/').any((x) => x.startsWith('.') || mediaSkipDirs.contains(x.toLowerCase()))) continue;
      final ext = rel.contains('.') ? rel.split('.').last.toLowerCase() : '';
      if (mediaOnly && !mediaPhotoExt.contains(ext) && !mediaVideoExt.contains(ext) && !mediaSideExt.contains(ext)) continue;
      try { final st = await e.stat(); files.add((e, st.size, st.modified)); } catch (_) {}
      if (files.length % 200 == 0 && mounted) setState(() => status = 'Finding files on the card… ${files.length}');
    }
    String kindOf(String name) {
      final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
      return mediaVideoExt.contains(ext) || mediaSideExt.contains(ext) ? 'Videos' : mediaPhotoExt.contains(ext) ? 'Photos' : 'Other files';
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
    final locals = <({String name, String path})>[
      for (final d in dests.where((d) => d.startsWith('p:')))
        if (vols.where((x) => 'p:${x.path}' == d).firstOrNull case final v?) (name: v.name, path: v.path),
      if (dests.contains('phone')) (name: 'This phone', path: phoneImportRoot),
    ];
    total = files.length * locals.length;
    for (final t in locals) {
      if (stop) break;
      await Transfer.track('Importing $device → ${t.name}', () async {
        for (final (srcF, size, date) in files) {
          await _gate();
          if (stop) break;
          final name = srcF.path.split('/').last;
          final dir = Directory('${t.path}/Camera Import/$device/${kindOf(name)}/${month(date)}');
          status = '${t.name}: $name';
          now = (dir: 'down', from: '${_srcName(src!)}/${srcF.path.substring(from.length + 1)}', to: '${t.name}/Camera Import/$device/${kindOf(name)}/${month(date)}/$name', size: size);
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
            await copyAnyFile(srcF.path, part.path);
            await part.rename(dst.path);
            try { await dst.setLastModified(date); } catch (_) {}
            Transfer.I.addBytes(size);
            phoneBytes += size;
            copied++;
          } catch (_) {
            failed++;
          }
          done++;
        }
      }, onStop: () async { stop = true; });
    }
    now = null;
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
          ..._jobCards(),
          if (s != null) _flow(s, _mine(s) ? job : null),
          _shortcuts(),
          _step(1, s == null || s.startsWith('d:') ? 'Copy from'
              : role == 'out' ? 'Copy TO this device (from Pi Cloud)'
              : role == 'backup' ? 'Keep this device the same as Pi Cloud'
              : 'Copy from'),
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
          if (cloud.isNotEmpty) ...[
            const Padding(padding: EdgeInsets.fromLTRB(6, 8, 6, 4), child: Text('Pi Cloud drives — copy or sync drive to drive', style: TextStyle(fontSize: 12.5, color: Colors.grey))),
            if (s != null && s.startsWith('d:') && s.substring(2).contains('/')) _source(s, Icons.folder_rounded, s.substring(2).split('/').last, 'Folder on Pi Cloud · /${s.substring(2)}'),
            for (final d in cloud) _source('d:${d.name}', Icons.storage_rounded, d.name, 'Pi Cloud drive · ${fmtSize(d.total - d.free)} used · ${fmtSize(d.free)} free'),
          ],
          if (s != null && s.startsWith('d:')) ..._d2dUi(job),
          if (s != null && !s.startsWith('d:')) _roleRow(),
          if (s != null && !s.startsWith('d:') && role == 'backup') ..._backupUi(onPhone),
          if (s != null && !s.startsWith('d:') && role == 'copy') ..._copyUi(onPhone, job),
          if (s != null && !s.startsWith('d:') && role == 'out') ..._outUi(onPhone, job),
          if (s != null && !s.startsWith('d:') && role == 'camera') ...[
            _step(2, 'Copy to'),
            if (onPhone) ...[
              for (final v in vols.where((x) => 'p:${x.path}' != s))
                _dest('p:${v.path}', Icons.usb_rounded, _orange, v.name, 'Drive on this phone · ${fmtSize(v.free)} free', v.readOnly),
              _dest('cloud', Icons.cloud_upload_rounded, Brand.blue, 'Pi Cloud', cloudOk ? 'Uploaded over Wi-Fi / internet' : 'Not reachable now', !cloudOk || cloud.isEmpty),
              _dest('phone', Icons.smartphone_rounded, _green, 'This phone', 'Keep a copy on the phone (Pi Cloud / Camera Import) — copy it to the HDD later', false),
              if (dests.contains('cloud') && cloud.length > 1) _cloudPicker(),
              if (dests.length > 1)
                const Padding(padding: EdgeInsets.fromLTRB(8, 2, 8, 0), child: Text('✓ Two copies at once — safest.', style: TextStyle(color: Colors.green, fontSize: 12.5))),
            ] else ...[
              if (srvDisk != null) _diskMemo(srvDisk!, srvParts.isEmpty ? '' : srvParts.first),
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
  String _srcName(String s) => s.startsWith('p:$phoneCamDir') ? 'This phone' : s.startsWith('d:') ? s.substring(2).split('/').last : s.startsWith('p:')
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
          srvRunning ? '${job?['done'] ?? 0} / ${job?['files'] ?? 0}' : role == 'out' ? 'copy from here' : role == 'copy' ? cloudDrive : (srvTarget.split('/').firstOrNull ?? cloudDrive)));
    }
    if (role == 'out' && onPhone) {
      targets.clear();
      targets.add((Icons.cloud_download_rounded, Brand.blue, 'Pi Cloud', downTotal > 0 ? downDone / downTotal : null, downTotal > 0 ? '$downDone / $downTotal' : '${outSel.length} picked'));
    }
    if (role == 'copy' && onPhone) {
      targets.clear();
      final upDone = ups.where((u) => u.done || u.failed).length;
      targets.add((Icons.cloud_upload_rounded, Brand.blue, 'Pi Cloud', ups.isEmpty ? null : upDone / ups.length, ups.isEmpty ? cloudDrive : '$upDone / ${ups.length}'));
    }
    if (s.startsWith('d:')) {
      targets.clear();
      final b = ((job?['bytes'] ?? 0) as num).toDouble(), db = ((job?['doneBytes'] ?? 0) as num).toDouble();
      targets.add((Icons.storage_rounded, Brand.blue, d2dTo.isEmpty ? 'Where to?' : d2dTo.split('/').last,
          srvRunning || (job?['finished'] ?? 0) != 0 ? (b > 0 ? db / b : null) : null,
          srvRunning ? '${job?['done'] ?? 0} / ${job?['files'] ?? 0}' : d2dTo.isEmpty ? 'tap to pick' : '/$d2dTo'));
    }
    if (role == 'backup' && !s.startsWith('d:')) {
      targets.clear();
      final q = mq;
      final jb = (q?['job'] as Map?)?.cast<String, dynamic>();
      double? pr;
      String sub = cloudDrive;
      if (onPhone && (running || downTotal > 0)) { pr = downTotal > 0 ? downDone / downTotal : null; sub = '↓ $downDone / $downTotal'; }
      if (!onPhone && q?['running'] == true) {
        final b = ((jb?['bytes'] ?? 0) as num).toDouble();
        pr = b > 0 ? ((jb?['doneBytes'] ?? 0) as num) / b : null;
        sub = '${(q?['index'] ?? 0) + 1} / ${(q?['items'] as List?)?.length ?? 0} folders';
      }
      targets.add((Icons.cloud_sync_rounded, Brand.blue, 'Pi Cloud', pr, sub));
    }
    final pausedNow = pausedPhone || (srvRunning && job?['paused'] == 1) || (role == 'backup' && ((mq?['job'] as Map?)?['paused'] == 1));
    final busy = (running || srvRunning || (role == 'backup' && mq?['running'] == true)) && !pausedNow;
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
          _tap(_pickSource, tile(s.startsWith('d:') ? Icons.storage_rounded : role == 'backup' ? Icons.save_rounded : (role == 'copy' || role == 'out') ? Icons.storage_rounded : _devIcon(name),
              s.startsWith('d:') ? Brand.blue : role == 'backup' ? _green : _orange,
              role == 'camera' && !s.startsWith('d:') ? (dev.text.isNotEmpty ? dev.text : name) : name, s.startsWith('d:') ? 'Pi Cloud · tap to change' : role == 'out' ? 'copy goes here' : onPhone ? 'On this phone' : 'On the server',
              p: busy ? 1 : 0,
              extra: peek.isEmpty
                  ? null
                  : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      for (final m in peek)
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 1.5),
                            child: ClipRRect(borderRadius: BorderRadius.circular(5), child: SizedBox(width: 32, height: 32, child: LocalThumb(m)))),
                    ]))),
          Expanded(
            child: Column(children: [
              _tap(_cycleArrow, Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: _Arrow(moving: busy, both: s.startsWith('d:') ? d2dBoth : role == 'backup', reverse: !s.startsWith('d:') && role == 'out'),
              )),
              Text(_arrowLabel(s, busy), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600)),
              if (!busy) const Text('tap arrow to change', style: TextStyle(color: Colors.white54, fontSize: 10)),
              if (remembered && !busy) const Padding(padding: EdgeInsets.only(top: 4), child: Text('✓ same as last time', style: TextStyle(color: Color(0xFF86EFAC), fontSize: 10.5))),
            ]),
          ),
          Column(mainAxisSize: MainAxisSize.min, children: [
            if (targets.isEmpty) _tap(_pickTarget, tile(Icons.help_outline_rounded, Colors.grey, 'Where to?', 'tap to pick')),
            for (final (i, t) in targets.indexed) ...[
              if (i > 0) const SizedBox(height: 8),
              _tap(_pickTarget, tile(t.$1, t.$2, t.$3, t.$5, p: t.$4)),
            ],
          ]),
        ]),
        if (status.isNotEmpty && onPhone && !running) ...[
          const SizedBox(height: 10),
          Text(status, maxLines: 3, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      ]),
    );
  }

  String _eta(num secs) => secs <= 0 ? '' : secs < 90 ? '~${secs.round()} s left' : secs < 5400 ? '~${(secs / 60).round()} min left' : '~${(secs / 3600).toStringAsFixed(1)} h left';

  /// "what exactly is happening": direction, the file, from → to, this file's and the whole job's progress
  Widget _nowPanel(bool onPhone, Map<String, dynamic>? impJob, {String? only}) {
    final sync = only != null ? only == 'sync' : role == 'backup';
    String? dir, from, to, head, phase;
    int size = 0, fileDone = -1, files = 0, doneN = 0, bytes = 0, doneB = 0, speed = 0, youSkipped = 0, elapsedSrv = 0;
    bool paused = false;
    String? kind; // server job to control: 'sync' or 'import'
    if (onPhone) {
      final n = now;
      if (!running) return const SizedBox.shrink();
      if (n != null) { dir = n.dir; from = n.from; to = n.to; size = n.size; }
      phase = n == null ? status : null;
      if (role == 'backup' || role == 'out') {
        files = downTotal; doneN = downDone;
        head = ups.isNotEmpty ? '↑ ${ups.where((u) => u.done || u.failed).length} of ${ups.length} going to Pi Cloud (in the background)' : null;
      } else {
        files = total; doneN = done;
      }
      paused = pausedPhone;
      final secs = started == null ? 0 : DateTime.now().difference(started!).inSeconds;
      speed = secs > 0 ? phoneBytes ~/ secs : 0;
      doneB = phoneBytes;
    } else {
      Map<String, dynamic>? j;
      if (sync) {
        final q = mq;
        if (q?['running'] != true) return const SizedBox.shrink();
        j = (q?['job'] as Map?)?.cast<String, dynamic>();
        head = 'Folder ${(q?['index'] ?? 0) + 1} of ${(q?['items'] as List?)?.length ?? 0}: ${q?['current'] ?? ''}';
      } else {
        if (impJob?['running'] != true) return const SizedBox.shrink();
        j = impJob;
      }
      if (j == null) return const SizedBox.shrink();
      final ph = '${j['phase'] ?? ''}';
      if ((j['file'] ?? '') != '' && ph == 'Copying' || (!sync && (j['file'] ?? '') != '')) {
        dir = '${j['dir'] ?? 'up'}'; from = '${j['from'] ?? ''}'; to = '${j['to'] ?? ''}';
        size = ((j['curSize'] ?? 0) as num).toInt();
        fileDone = (((j['doneBytes'] ?? 0) as num) - ((j['curStart'] ?? 0) as num)).toInt().clamp(0, size);
      } else {
        phase = ph == 'Comparing…' ? 'Comparing the HDD and Pi Cloud: listing the files on both sides…' : ph;
      }
      kind = sync ? 'sync' : 'import';
      paused = j['paused'] == 1 || j['paused'] == true;
      youSkipped = ((j['skippedByYou'] ?? 0) as num).toInt();
      files = ((j['files'] ?? 0) as num).toInt(); doneN = ((j['done'] ?? 0) as num).toInt();
      bytes = ((j['bytes'] ?? 0) as num).toInt(); doneB = ((j['doneBytes'] ?? 0) as num).toInt();
      speed = ((j['speed'] ?? 0) as num).toInt();
      elapsedSrv = ((j['elapsed'] ?? 0) as num).toInt();
    }
    final up = dir == 'up';
    final c = up ? const Color(0xFF60A5FA) : const Color(0xFFFBBF24);
    final name = (from ?? '').split('/').last;
    const w70 = TextStyle(color: Colors.white70, fontSize: 12);
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.black.withOpacity(.28), borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (head != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(head, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13))),
        if (dir == null)
          Row(children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70)),
            const SizedBox(width: 8),
            Expanded(child: Text(phase == null || phase.isEmpty ? 'Working…' : phase, style: const TextStyle(color: Colors.white, fontSize: 13))),
          ])
        else ...[
          Row(children: [
            Icon(up ? Icons.cloud_upload_rounded : Icons.download_rounded, color: c, size: 18),
            const SizedBox(width: 6),
            Text(up ? 'Copying to Pi Cloud' : (to ?? '').startsWith('This phone') ? 'Copying to the phone' : 'Copying to ${(to ?? '').split('/').first}',
                style: TextStyle(color: c, fontWeight: FontWeight.w800, fontSize: 13)),
            const Spacer(),
            if (size > 0) Text(fileDone >= 0 ? '${fmtSize(fileDone)} / ${fmtSize(size)}' : fmtSize(size), style: w70),
          ]),
          const SizedBox(height: 4),
          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14)),
          if (fileDone >= 0 && size > 0) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(value: fileDone / size, minHeight: 4, color: c, backgroundColor: Colors.white12, borderRadius: BorderRadius.circular(3)),
          ],
          const SizedBox(height: 6),
          Text('From  ${from ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: w70),
          Text('To      ${to ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: w70),
        ],
        if (files > 0) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: bytes > 0 ? doneB / bytes : doneN / files, minHeight: 6, color: _green, backgroundColor: Colors.white12, borderRadius: BorderRadius.circular(3)),
          const SizedBox(height: 4),
          Text([
            '$doneN of $files files',
            if (youSkipped > 0) '$youSkipped skipped by you',
          ].join(' · '), style: w70),
          const SizedBox(height: 6),
          XferStats(
            done: doneB, total: bytes,
            elapsed: onPhone ? (started == null ? 0 : DateTime.now().difference(started!).inSeconds) : elapsedSrv,
            left: paused || speed <= 0 || bytes <= doneB ? 0 : (bytes - doneB) / speed,
            speed: paused ? 0 : speed,
          ),
        ],
        // ---- step in ----
        const SizedBox(height: 10),
        if (paused)
          const Padding(padding: EdgeInsets.only(bottom: 6), child: Text('⏸ Paused — nothing is being copied', style: TextStyle(color: Color(0xFFFBBF24), fontWeight: FontWeight.w700))),
        Wrap(spacing: 8, runSpacing: 6, children: [
          _ctlBtn(paused ? Icons.play_arrow_rounded : Icons.pause_rounded, paused ? 'Resume' : 'Pause',
              () => onPhone ? setState(() => pausedPhone = !pausedPhone) : _ctl(kind!, paused ? 'resume' : 'pause')),
          if (!onPhone && dir != null) _ctlBtn(Icons.skip_next_rounded, 'Skip this file', () => _ctl(kind!, 'skipfile')),
          if (!onPhone && role == 'backup') _ctlBtn(Icons.fast_forward_rounded, 'Skip this folder', () => _ctl(kind!, 'skipfolder')),
          _ctlBtn(Icons.stop_rounded, 'Stop', () async {
            final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
              title: const Text('Stop copying?'),
              content: const Text('What is already copied stays. Start again any time — it carries on with what is missing.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep going')),
                FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Stop')),
              ],
            ));
            if (ok != true) return;
            if (onPhone) { setState(() { stop = true; pausedPhone = false; }); } else { _ctl(kind!, 'stop'); }
          }, danger: true),
        ]),
        if (!onPhone && dir != null)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Skipped files are not lost: they are offered again at the next sync / import.', style: TextStyle(color: Colors.white54, fontSize: 11)),
          ),
      ]),
    );
  }

  Widget _ctlBtn(IconData ic, String label, VoidCallback onTap, {bool danger = false}) => OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: danger ? const Color(0xFFFCA5A5) : Colors.white,
          side: BorderSide(color: danger ? const Color(0x88FCA5A5) : Colors.white38),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: onTap,
        icon: Icon(ic, size: 18),
        label: Text(label),
      );

  Future<void> _ctl(String kind, String what) async {
    try {
      await Api.I.post('job_ctl', {'kind': kind, 'do': what});
      _snack(switch (what) {
        'pause' => 'Pausing…',
        'resume' => 'Going on',
        'skipfile' => 'Skipping this file…',
        'skipfolder' => 'Skipping the rest of this folder…',
        _ => 'Stopping…',
      });
      _tick();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  Widget _roleRow() => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('What to do with it (or tap the arrow above)', style: TextStyle(fontSize: 12.5, color: Colors.grey)),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact, padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4))),
              segments: [
                for (final (v, ic, t) in const [
                  ('camera', Icons.photo_camera_rounded, 'Camera'),
                  ('backup', Icons.sync_alt_rounded, 'Sync'),
                  ('copy', Icons.arrow_forward_rounded, 'Copy in'),
                  ('out', Icons.arrow_back_rounded, 'Copy out'),
                ])
                  ButtonSegment(value: v, label: FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(ic, size: 16), const SizedBox(width: 4), Text(t, maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 13)),
                  ]))),
              ],
              selected: {role},
              onSelectionChanged: running ? null : (v) => _setRole(v.first),
            ),
          ),
          const SizedBox(height: 4),
          Text(role == 'backup'
                  ? '💾 Kept the SAME as Pi Cloud: new files go both ways, same folders. Deleted files wait for your review.'
                  : role == 'copy'
                      ? '➡ Copy INTO Pi Cloud, one way, keeping its own folders (e.g. an old NVMe / SSD / disk). Nothing is written to it or deleted.'
                      : role == 'out'
                          ? '⬅ Copy OUT of Pi Cloud onto this device: pick folders / files, they keep their names. Nothing is deleted anywhere.'
                      : '📷 Photos are copied OFF it into Camera Import / <camera> / month. Nothing is written to it.',
              style: const TextStyle(fontSize: 12.5)),
        ]),
      );

  List<Widget> _backupUi(bool onPhone) {
    final q = mq;
    final srvBusy = q?['running'] == true;
    final job = (q?['job'] as Map?)?.cast<String, dynamic>();
    return [
      _step(2, 'Keep the same on both'),
      if (cloud.length > 1) _cloudPicker(),
      if (onPhone) ...[
        Card(
          child: Column(children: [
            if (hddFolders.isEmpty) const ListTile(title: Text('No folders on this drive yet'), subtitle: Text('Pi Cloud folders you tick below are copied here')),
            for (final f in hddFolders)
              CheckboxListTile(
                dense: true,
                secondary: const Icon(Icons.folder_rounded, color: _orange),
                title: Text(f, style: const TextStyle(fontWeight: FontWeight.w600)),
                value: hddSel.contains(f),
                onChanged: running ? null : (v) => setState(() => v == true ? hddSel.add(f) : hddSel.remove(f)),
              ),
          ]),
        ),
        SwitchListTile(value: goUp, onChanged: running ? null : (v) => setState(() => goUp = v), dense: true,
            title: const Text('↑ New on the HDD → Pi Cloud'), subtitle: Text('into $cloudDrive / <same folder>')),
        SwitchListTile(value: goDown, onChanged: running ? null : (v) => setState(() => goDown = v), dense: true,
            title: const Text('↓ New on Pi Cloud → the HDD'), subtitle: const Text('e.g. today\'s camera imports')),
        if (hasPhoneImports)
          SwitchListTile(value: phoneToHdd, onChanged: running ? null : (v) => setState(() => phoneToHdd = v), dense: true,
              title: const Text('📱 Camera imports kept on this phone → the HDD'), subtitle: const Text('Pi Cloud / Camera Import on the phone')),
        const SizedBox(height: 8),
        if (running || status.isNotEmpty) ...[
          if (downTotal > 0) ...[
            Text('↓ Pi Cloud → HDD: $downDone of $downTotal', style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 3),
            LinearProgressIndicator(value: downDone / downTotal, minHeight: 7, color: _orange, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 8),
          ],
          if (ups.isNotEmpty) ...[
            Text('↑ HDD → Pi Cloud: ${ups.where((u) => u.done || u.failed).length} of ${ups.length} · ${ups.where((u) => u.skipped).length} already there',
                style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 3),
            LinearProgressIndicator(value: ups.where((u) => u.done || u.failed).length / ups.length, minHeight: 7, color: Brand.blue, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 8),
          ],
          if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(status, maxLines: 3, overflow: TextOverflow.ellipsis)),
        ],
        if (running)
          OutlinedButton.icon(onPressed: () => setState(() => stop = true), icon: const Icon(Icons.stop_rounded), label: const Text('Stop'))
        else
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(vertical: 15)),
            onPressed: hddSel.isEmpty || (!goUp && !goDown && !phoneToHdd) || !cloudOk ? null : _runPhoneMirror,
            icon: const Icon(Icons.sync_rounded),
            label: Text(cloudOk ? 'Sync now' : 'Pi Cloud not reachable', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ),
        const SizedBox(height: 6),
        const Text('Over Wi-Fi through the phone. Faster: plug the HDD into the Pi Cloud server and sync there.', style: TextStyle(fontSize: 12, color: Colors.grey)),
      ] else ...[
        if (mirror == null)
          const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
        else
          Card(
            child: Column(children: [
              for (final f in (mirror!['folders'] as List).cast<Map>())
                CheckboxListTile(
                  dense: true,
                  secondary: Icon(Icons.folder_rounded, color: f['onUsb'] == true ? _orange : Brand.blue),
                  title: Text('${f['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text([
                    if (f['onUsb'] == true && f['onCloud'] == true) 'on both' else if (f['onUsb'] == true) 'only on the HDD' else 'only on Pi Cloud',
                    if ((f['review'] ?? 0) > 0) '⚠ ${f['review']} deletions to review',
                    if (preview != null)
                      for (final x in (preview!['folders'] as List).where((x) => x['name'] == f['name']))
                        '↑ ${x['toCloud']} (${fmtSize(x['toCloudBytes'])}) · ↓ ${x['toDrive']} (${fmtSize(x['toDriveBytes'])})',
                  ].join(' · '), style: const TextStyle(fontSize: 12)),
                  value: mirrorSel.contains('${f['name']}'),
                  onChanged: srvBusy ? null : (v) => setState(() { v == true ? mirrorSel.add('${f['name']}') : mirrorSel.remove('${f['name']}'); preview = null; }),
                ),
            ]),
          ),
        const SizedBox(height: 6),
        if (preview != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Text('Total: ↑ ${fmtSize(preview!['toCloudBytes'])} to Pi Cloud · ↓ ${fmtSize(preview!['toDriveBytes'])} to the HDD',
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        if (q != null && (srvBusy || (q['finished'] ?? 0) != 0)) ...[
          if (srvBusy) ...[
            Text('Folder ${(q['index'] ?? 0) + 1} of ${(q['items'] as List?)?.length ?? 0}: ${q['current'] ?? ''} · ${job?['phase'] ?? ''}', style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 3),
            LinearProgressIndicator(
                value: ((job?['bytes'] ?? 0) as num) > 0 ? ((job?['doneBytes'] ?? 0) as num) / ((job?['bytes'] ?? 1) as num) : null,
                minHeight: 7, color: _green, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 3),
            Text('${job?['done'] ?? 0} of ${job?['files'] ?? 0} files · ↑ ${job?['toCloud'] ?? 0} · ↓ ${job?['toDrive'] ?? 0}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ] else
            for (final d in (q['done'] as List? ?? []).cast<Map>())
              Text('${d['name']}: ${d['phase']} · ↑ ${d['toCloud']} · ↓ ${d['toDrive']}${(d['review'] ?? 0) > 0 ? ' · ⚠ ${d['review']} to review' : ''}',
                  style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 8),
        ],
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: srvBusy || checking || mirrorSel.isEmpty ? null : _mirrorCheck,
              icon: checking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.compare_arrows_rounded),
              label: const Text('Check differences'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: srvBusy
                ? OutlinedButton.icon(onPressed: () async { await Api.I.get('mirror_stop'); _tick(); }, icon: const Icon(Icons.stop_rounded), label: const Text('Stop'))
                : FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(vertical: 13)),
                    onPressed: mirrorSel.isEmpty ? null : _mirrorStart,
                    icon: const Icon(Icons.sync_rounded),
                    label: const Text('Sync now', style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
          ),
        ]),
        if ((mirror?['folders'] as List? ?? []).any((f) => (f['review'] ?? 0) > 0) && _srvName != null)
          TextButton.icon(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SyncScreen(usb: _srvName!))).then((_) => _loadBackup()),
            icon: const Icon(Icons.rule_rounded, color: Colors.red),
            label: const Text('Review deleted files'),
          ),
        const SizedBox(height: 6),
        const Text('Runs on the server: you can close the app. Files deleted on one side are never deleted on the other without your review.',
            style: TextStyle(fontSize: 12, color: Colors.grey)),
      ],
    ];
  }

  // ---------- running copies: one card each, folded; tap to see everything ----------
  final Set<String> _open = {};
  final Set<String> _gone = {}; // finished cards closed with ✕

  /// is the server job about the source picked below?
  bool _mine(String s) {
    final j = srvJob;
    if (j == null) return false;
    final lay = '${j['layout'] ?? ''}';
    if (s.startsWith('d:')) return lay == 'd2d' && (j['src'] == s.substring(2) || j['dest'] == s.substring(2));
    if (s.startsWith('g:')) {
      final names = (groups[s.substring(2)] ?? const <CloudItem>[]).map((p) => p.name).toSet();
      final parts = '${j['src'] ?? ''}'.split(' + ').toSet();
      return !['d2d', 'merge', 'drive'].contains(lay) && (names.intersection(parts).isNotEmpty || names.any((n) => '${j['dest'] ?? ''}'.startsWith(n)));
    }
    return false;
  }

  String _jobTitle(Map<String, dynamic> j) {
    final lay = '${j['layout'] ?? ''}';
    final into = '${j['mergeInto'] ?? j['moveTo'] ?? j['dest'] ?? ''}'.split('/').first;
    switch (lay) {
      case 'merge': return 'Merge drives';
      case 'drive': return 'Move a drive';
      case 'd2d': return j['both'] == 1 || j['both'] == true ? 'Drive ⇄ drive (both ways)' : 'Drive → drive';
      case 'out': return 'Copy out';
      case 'same': return 'Copy in';
      default: return 'Camera import${into.isEmpty ? '' : ''}';
    }
  }

  List<Widget> _jobCards() {
    final out = <Widget>[];
    // the server copy / merge / import
    final j = srvJob;
    if (j != null && (j['running'] == true || ((j['finished'] ?? 0) != 0 && DateTime.now().millisecondsSinceEpoch ~/ 1000 - ((j['finished'] ?? 0) as num) < 1800))) {
      final key = 'srv${j['started']}';
      if (!_gone.contains(key)) {
        final lay = '${j['layout'] ?? ''}';
        final from = '${j['src'] ?? ''}', to = '${j['mergeInto'] ?? j['dest'] ?? ''}';
        out.add(_jobCard(
          key: key, running: j['running'] == true, paused: j['paused'] == 1 || j['paused'] == true,
          kind: _jobTitle(j),
          fromIcon: lay == 'merge' ? Icons.dns_rounded : lay == 'out' ? Icons.cloud_rounded : lay == 'd2d' || lay == 'drive' ? Icons.storage_rounded : Icons.usb_rounded,
          fromColor: lay == 'out' ? Brand.blue : _orange,
          toIcon: lay == 'out' ? Icons.usb_rounded : Icons.storage_rounded, toColor: lay == 'out' ? _orange : Brand.blue,
          both: j['both'] == 1 || j['both'] == true,
          title: '${from.isEmpty ? '…' : from} → ${to.split('/').first}',
          done: ((j['doneBytes'] ?? 0) as num).toDouble(), total: ((j['bytes'] ?? 0) as num).toDouble(),
          speed: ((j['speed'] ?? 0) as num).toDouble(), eta: ((j['eta'] ?? 0) as num).toDouble(),
          filesLine: '${j['done'] ?? 0} of ${j['files'] ?? 0} files · copied ${j['copied'] ?? 0} · already there ${j['skipped'] ?? 0}${(j['errors'] ?? 0) != 0 ? ' · errors ${j['errors']}' : ''}',
          result: j['running'] == true ? null : '${j['phase'] ?? 'Finished'}',
          body: _nowPanel(false, j, only: 'import'),
        ));
      }
    }
    // the HDD ⇄ Pi Cloud sync
    final q = mq;
    if (q?['running'] == true) {
      final sj = (q?['job'] as Map?)?.cast<String, dynamic>() ?? const {};
      out.add(_jobCard(
        key: 'sync', running: true, paused: sj['paused'] == 1 || sj['paused'] == true, kind: 'Sync — kept the same',
        fromIcon: Icons.save_rounded, fromColor: _green, toIcon: Icons.cloud_rounded, toColor: Brand.blue, both: true,
        title: 'Folder ${(q?['index'] ?? 0) + 1} of ${(q?['items'] as List?)?.length ?? 0}: ${q?['current'] ?? ''}',
        done: ((sj['doneBytes'] ?? 0) as num).toDouble(), total: ((sj['bytes'] ?? 0) as num).toDouble(),
        speed: ((sj['speed'] ?? 0) as num).toDouble(), eta: ((sj['eta'] ?? 0) as num).toDouble(),
        filesLine: '${sj['done'] ?? 0} of ${sj['files'] ?? 0} files',
        body: _nowPanel(false, null, only: 'sync'),
      ));
    }
    // the copy this phone is doing itself
    if (running && src != null) {
      final secs = started == null ? 0 : DateTime.now().difference(started!).inSeconds;
      final sp = secs > 0 ? phoneBytes / secs : 0.0;
      out.add(_jobCard(
        key: 'phone', running: true, paused: pausedPhone, kind: 'On this phone',
        fromIcon: _devIcon(_srcName(src!)), fromColor: _orange,
        toIcon: dests.length > 1 ? Icons.copy_all_rounded : dests.contains('cloud') ? Icons.cloud_upload_rounded : Icons.usb_rounded, toColor: Brand.blue,
        reverse: role == 'out', both: role == 'backup',
        title: '${_srcName(src!)} → ${dests.map((d) => d == 'cloud' ? 'Pi Cloud' : d == 'phone' ? 'Phone' : (vols.where((v) => 'p:${v.path}' == d).firstOrNull?.name ?? 'drive')).join(' + ')}',
        done: phoneBytes.toDouble(), total: 0, speed: sp.toDouble(), eta: 0,
        filesLine: '${role == 'backup' || role == 'out' ? downDone : done} of ${role == 'backup' || role == 'out' ? downTotal : total} files',
        body: _nowPanel(true, null),
      ));
    }
    if (out.isNotEmpty) out.insert(0, const Padding(padding: EdgeInsets.fromLTRB(4, 4, 4, 6), child: Text('Running now', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))));
    return out;
  }

  Widget _jobCard({
    required String key, required bool running, bool paused = false, required String kind,
    required IconData fromIcon, required Color fromColor, required IconData toIcon, required Color toColor, bool both = false, bool reverse = false,
    required String title, required double done, required double total, required double speed, required double eta,
    required String filesLine, String? result, required Widget body,
  }) {
    final open = _open.contains(key);
    final p = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
    final cs = Theme.of(context).colorScheme;
    final ok = result != null && !result.toLowerCase().contains('stop') && !result.toLowerCase().contains('differ') && !result.toLowerCase().contains('not ');
    Widget dot(IconData ic, Color c) => Container(width: 40, height: 40, decoration: BoxDecoration(color: c, shape: BoxShape.circle), child: Icon(ic, color: Colors.white, size: 21));
    final line = result ?? [
      if (paused) 'Paused',
      if (p != null) '${(p * 100).floor()}%',
      if (speed > 0) '${fmtSize(speed.round())}/s',
      if (eta > 0) _eta(eta).replaceAll('~', ''),
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        InkWell(
          onTap: () => setState(() => open ? _open.remove(key) : _open.add(key)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 6, 10),
            child: Column(children: [
              Row(children: [
                // the picture: from → to
                dot(fromIcon, fromColor),
                SizedBox(width: 46, child: _Arrow(moving: running && !paused, both: both, reverse: reverse)),
                dot(toIcon, toColor),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(kind.toUpperCase(), style: TextStyle(fontSize: 10.5, letterSpacing: .6, fontWeight: FontWeight.w800, color: cs.primary)),
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                  Text(line, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: result == null ? cs.onSurfaceVariant : ok ? Colors.green : cs.error, fontWeight: result == null ? null : FontWeight.w700)),
                ])),
                if (!running)
                  IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded, size: 20), onPressed: () => setState(() => _gone.add(key)))
                else
                  Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
              ]),
              if (running) ...[
                const SizedBox(height: 10),
                LinearProgressIndicator(value: p, minHeight: 6, borderRadius: BorderRadius.circular(4), color: paused ? Colors.amber : Brand.blue),
                const SizedBox(height: 4),
                Align(alignment: Alignment.centerLeft, child: Text(filesLine, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant))),
              ],
            ]),
          ),
        ),
        if (open && running)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
            decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF16213E), Color(0xFF1E3A5F)])),
            child: body,
          ),
      ]),
    );
  }

  // ---------- one-tap shortcuts ----------
  /// the card / camera = the smaller drive on the phone, the HDD = the bigger one (a single big drive = HDD)
  (PhoneVol?, PhoneVol?) get _cardHdd {
    final v = [...vols]..sort((a, b) => a.total.compareTo(b.total));
    if (v.length >= 2) return (v.first, v.last);
    if (v.length == 1) return v.first.total >= 200000000000 ? (null, v.first) : (v.first, null);
    return (null, null);
  }

  Future<void> _preset(String k) async {
    final (card, hdd) = _cardHdd;
    String? id;
    var r = 'camera';
    final d = <String>{};
    switch (k) {
      case 'cam_cloud':
        if (card != null) { id = 'p:${card.path}'; d.add('cloud'); }
        else if (groups.isNotEmpty) { id = 'g:${groups.keys.first}'; }
        else { _snack('Plug in the camera or SD card first (into the phone or the server)'); return; }
      case 'cam_phone_hdd':
        if (card == null || hdd == null) { _snack('Plug in both the camera / SD card and the external HDD (USB hub)'); return; }
        id = 'p:${card.path}'; d..add('phone')..add('p:${hdd.path}');
      case 'cam_phone_cloud':
        if (card == null) { _snack('Plug the camera or SD card into the phone first'); return; }
        id = 'p:${card.path}'; d..add('phone')..add('cloud');
      case 'phone_hdd':
        if (hdd == null) { _snack('Plug the external HDD into the phone first'); return; }
        id = 'p:$phoneCamDir'; d.add('p:${hdd.path}');
      case 'hdd_cloud':
        if (hdd == null) { _snack('Plug the external HDD into the phone first'); return; }
        id = 'p:${hdd.path}'; r = 'backup';
    }
    final p = await SharedPreferences.getInstance();
    await p.setString(_roleKey(id!), r);
    if (k == 'phone_hdd') await p.setString('cam_$phoneCamDir', 'Phone');
    if (d.isNotEmpty && id.startsWith('p:')) await p.setStringList('imp_dest_${id.substring(2)}', d.toList());
    setState(() {
      src = id; srvParts.clear(); dests..clear()..addAll(d); dev.clear(); srvTarget = ''; srvDisk = null; mirror = null; preview = null; hddFolders = [];
      role = r; remembered = false; mediaOnly = true; goUp = goDown = true;
      if (k == 'phone_hdd') dev.text = 'Phone';
    });
    if (id.startsWith('g:')) _selectGroup(id.substring(2));
    await _pickDefaults();
    _snack(switch (k) {
      'cam_phone_hdd' => 'Ready: the card is copied to the phone AND the HDD in one go — check and tap Start',
      'phone_hdd' => "Ready: the phone's camera photos & videos → HDD / Camera Import / Phone — tap Start",
      'hdd_cloud' => 'Ready: the HDD is kept the same as Pi Cloud — pick folders and tap Start',
      _ => 'Ready — check and tap Start',
    });
  }

  Widget _shortcuts() {
    Widget chip(String k, IconData ic, String t) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ActionChip(
            avatar: Icon(ic, size: 18, color: _orange),
            label: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            onPressed: _busyAny ? null : () => _preset(k),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Padding(padding: EdgeInsets.fromLTRB(4, 0, 4, 6), child: Text('Quick start', style: TextStyle(fontSize: 12.5, color: Colors.grey))),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
          chip('cam_cloud', Icons.photo_camera_rounded, 'Camera → Pi Cloud'),
          chip('cam_phone_hdd', Icons.photo_camera_rounded, 'Camera → Phone + HDD'),
          chip('cam_phone_cloud', Icons.photo_camera_rounded, 'Camera → Phone + Pi Cloud'),
          chip('phone_hdd', Icons.smartphone_rounded, 'Phone → HDD'),
          chip('hdd_cloud', Icons.sync_alt_rounded, 'HDD ⇄ Pi Cloud'),
        ])),
      ]),
    );
  }

  bool get _busyAny => running || srvJob?['running'] == true || (role == 'backup' && mq?['running'] == true);

  Widget _tap(VoidCallback onTap, Widget child) => Material(
        color: Colors.transparent,
        child: InkWell(borderRadius: BorderRadius.circular(18), onTap: _busyAny ? null : onTap, child: child),
      );

  String _arrowLabel(String s, bool busy) {
    if (s.startsWith('d:')) return d2dBoth ? (busy ? 'copying ⇄' : '⇄ both ways\nnew files only') : (busy ? 'copying →' : 'copy →');
    switch (role) {
      case 'backup': return busy ? 'syncing ⇄' : '⇄ sync\nsame folders';
      case 'out': return busy ? '← copying' : '← copy out';
      case 'copy': return busy ? 'copying →' : 'copy in →\nkeep folders';
      default: return busy ? 'copying →' : 'backup photos →\nby month';
    }
  }

  /// the arrow: → copy (camera / copy in) · ← copy out · ⇄ keep the same. For drive → drive: → one way · ⇄ both ways
  Future<void> _cycleArrow() async {
    final s = src;
    if (s == null) return;
    if (s.startsWith('d:')) {
      setState(() => d2dBoth = !d2dBoth);
      (await SharedPreferences.getInstance()).setBool('d2d_both_${s.substring(2)}', d2dBoth);
      return;
    }
    final p = await SharedPreferences.getInstance();
    final fwd = p.getString('fwd_${_roleKey(s)}') ?? 'camera'; // camera or copy: which "→" this device uses
    if (role == 'camera' || role == 'copy') {
      p.setString('fwd_${_roleKey(s)}', role);
      await _setRole('out');
    } else if (role == 'out') {
      await _setRole('backup');
    } else {
      await _setRole(fwd);
    }
    _snack(_arrowLabel(s, false).replaceAll('\n', ' · '));
  }

  Future<void> _saveDrive() async {
    final s = src;
    if (s == null || s.startsWith('d:')) return;
    (await SharedPreferences.getInstance()).setString('cdrv_${_roleKey(s)}', cloudDrive);
  }

  void _pickFrom(String id) {
    Navigator.pop(context);
    setState(() { src = id; srvParts.clear(); dests.clear(); dev.clear(); srvTarget = ''; srvDisk = null; mirror = null; preview = null; hddFolders = []; remembered = false; });
    if (id.startsWith('g:')) _selectGroup(id.substring(2));
    _pickDefaults();
  }

  /// tap the left tile: every device on the phone / server, every Pi Cloud drive, or any folder
  Future<void> _pickSource() async {
    await showModalBottomSheet(context: context, isScrollControlled: true, showDragHandle: true, builder: (c) => SafeArea(
      child: ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .75), child: ListView(shrinkWrap: true, children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Copy from', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        for (final v in vols) ListTile(leading: const Icon(Icons.sd_card_rounded, color: _orange), title: Text(v.name), subtitle: const Text('On this phone'),
            selected: src == 'p:${v.path}', onTap: () => _pickFrom('p:${v.path}')),
        for (final e in groups.entries) ListTile(leading: const Icon(Icons.usb_rounded, color: _orange), title: Text(_groupName(e.key)), subtitle: const Text('Plugged into the server'),
            selected: src == 'g:${e.key}', onTap: () => _pickFrom('g:${e.key}')),
        for (final d in cloud) ListTile(leading: const Icon(Icons.storage_rounded, color: Brand.blue), title: Text(d.name), subtitle: Text('Pi Cloud drive · ${fmtSize(d.free)} free'),
            selected: src == 'd:${d.name}', onTap: () => _pickFrom('d:${d.name}')),
        ListTile(leading: const Icon(Icons.folder_open_rounded), title: const Text('A folder on Pi Cloud…'), onTap: () async {
          Navigator.pop(c);
          final f = await showDialog<String>(context: context, builder: (_) => const FolderPicker(start: '', title: 'Copy from this folder'));
          if (f != null && f.isNotEmpty && mounted) {
            setState(() { src = 'd:$f'; remembered = false; });
            _pickDefaults();
          }
        }),
      ])),
    ));
  }

  /// tap the right tile: where it goes
  Future<void> _pickTarget() async {
    final s = src;
    if (s == null) return;
    if (role == 'out' && !s.startsWith('d:')) { _snack('Copy out goes onto this device — pick what to copy below'); return; }
    Future<void> folder() async {
      final start = s.startsWith('d:') ? (d2dTo.isEmpty ? '' : d2dTo) : cloudDrive;
      final f = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: start, title: 'Copy into this folder'));
      if (f == null || f.isEmpty || !mounted) return;
      final p = await SharedPreferences.getInstance();
      setState(() {
        if (s.startsWith('d:')) {
          d2dTo = f;
          p.setString('d2d_to_${s.substring(2)}', f);
        } else {
          cloudDrive = f.split('/').first;
          final rest = f.contains('/') ? f.substring(f.indexOf('/') + 1) : '';
          if (role == 'copy') intoCtl.text = rest;
          if (role == 'camera' && !s.startsWith('p:')) srvTarget = f;
          if (role == 'camera' && s.startsWith('p:')) dests.add('cloud');
        }
      });
      _saveDrive();
      if (role == 'backup') _loadBackup();
    }
    if (s.startsWith('d:')) { await folder(); return; }
    await showModalBottomSheet(context: context, isScrollControlled: true, showDragHandle: true, builder: (c) => StatefulBuilder(builder: (c, ss) => SafeArea(
      child: ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .75), child: ListView(shrinkWrap: true, children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Copy to', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        if (role == 'camera' && s.startsWith('p:')) ...[
          for (final v in vols.where((x) => 'p:${x.path}' != s))
            CheckboxListTile(secondary: const Icon(Icons.usb_rounded, color: _orange), title: Text(v.name), subtitle: Text('Drive on this phone · ${fmtSize(v.free)} free'),
                value: dests.contains('p:${v.path}'), onChanged: v.readOnly ? null : (x) { setState(() => x == true ? dests.add('p:${v.path}') : dests.remove('p:${v.path}')); ss(() {}); }),
          CheckboxListTile(secondary: const Icon(Icons.smartphone_rounded, color: _green), title: const Text('This phone'), subtitle: const Text('Keep a copy on the phone'),
              value: dests.contains('phone'), onChanged: (x) { setState(() => x == true ? dests.add('phone') : dests.remove('phone')); ss(() {}); }),
          CheckboxListTile(secondary: const Icon(Icons.cloud_upload_rounded, color: Brand.blue), title: const Text('Pi Cloud'), subtitle: Text(cloudOk ? 'Drive: $cloudDrive' : 'Not reachable now'),
              value: dests.contains('cloud'), onChanged: !cloudOk ? null : (x) { setState(() => x == true ? dests.add('cloud') : dests.remove('cloud')); ss(() {}); }),
          const Divider(),
        ],
        const Padding(padding: EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text('Pi Cloud drive', style: TextStyle(color: Colors.grey, fontSize: 12.5))),
        for (final d in cloud)
          RadioListTile<String>(value: d.name, groupValue: cloudDrive, title: Text(d.name), subtitle: Text('${fmtSize(d.free)} free'),
              onChanged: (v) {
                setState(() { cloudDrive = v ?? cloudDrive; preview = null; if (role == 'camera' && !s.startsWith('p:')) srvTarget = '$cloudDrive/Camera Import/$_device'; });
                ss(() {}); _saveDrive(); if (role == 'backup') _loadBackup();
              }),
        if (role != 'backup')
          ListTile(leading: const Icon(Icons.folder_open_rounded), title: const Text('A folder on Pi Cloud…'), onTap: () { Navigator.pop(c); folder(); }),
        Padding(padding: const EdgeInsets.all(12), child: FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))),
      ])),
    )));
  }

  // ---------- drive → drive on the server ----------
  List<Widget> _d2dUi(Map<String, dynamic>? job) {
    final from = src!.substring(2);
    return [
      _step(2, 'Copy to'),
      Card(child: ListTile(
        leading: const Icon(Icons.storage_rounded, color: Brand.blue),
        title: Text(d2dTo.isEmpty ? 'Pick a drive or folder' : d2dTo.split('/').last, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(d2dTo.isEmpty ? 'Tap to choose' : '/$d2dTo'),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: _busyAny ? null : _pickTarget,
      )),
      _step(3, 'How'),
      SizedBox(width: double.infinity, child: SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: [
          seg1(false, 'One way', icon: Icons.arrow_forward_rounded),
          seg1(true, 'Both ways', icon: Icons.sync_alt_rounded),
        ],
        selected: {d2dBoth},
        onSelectionChanged: _busyAny ? null : (v) async { setState(() => d2dBoth = v.first); (await SharedPreferences.getInstance()).setBool('d2d_both_$from', d2dBoth); },
      )),
      const SizedBox(height: 6),
      Text(d2dBoth
          ? '⇄ New files go both ways: what is only in /$from is copied to ${d2dTo.isEmpty ? 'the other side' : '/$d2dTo'}, then the other way. Same folders. Nothing is deleted or overwritten.'
          : '→ Everything in /$from is copied into ${d2dTo.isEmpty ? 'the folder you pick' : '/$d2dTo'}, same folders. Files already there are skipped. Nothing is deleted.',
          style: const TextStyle(fontSize: 12.5)),
      const SizedBox(height: 4),
      const Text('Every file is checked after copying. Pause, skip or stop any time.', style: TextStyle(fontSize: 12, color: Colors.grey)),
      const SizedBox(height: 12),
      _serverRun(job, startLabel: d2dBoth ? 'Start — both ways' : 'Start copying', onStart: _runD2d, useDefault: false),
    ];
  }

  Future<void> _runD2d() async {
    final from = src!.substring(2);
    if (d2dTo.isEmpty) { _pickTarget(); return; }
    try {
      await Api.I.post('d2d_start', {'from': from, 'to': d2dTo, 'both': d2dBoth ? '1' : '0'});
      final p = await SharedPreferences.getInstance();
      p.setString('d2d_to_$from', d2dTo);
      _snack('Copying on the server — you can close the app');
      _tick();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  Widget _step(int n, String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Row(children: [
          CircleAvatar(radius: 11, backgroundColor: _orange, child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800))),
          const SizedBox(width: 8),
          Flexible(child: Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
        ]),
      );

  /// "Known disk — 4th time here; last copy 3 Dec: 1,240 files → BIG1/Camera Import/DJI" + Properties & compare
  Widget _diskMemo(Map<String, dynamic> d, String driveName) {
    String day(num t) { final x = DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000); return '${x.day}/${x.month}/${x.year}'; }
    final copies = ((d['copies'] as List?) ?? const []).cast<Map>();
    final last = copies.isEmpty ? null : copies.last;
    return Container(
      margin: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: _orange.withOpacity(.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: _orange.withOpacity(.4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(d['known'] == true ? 'Known disk${(d['seen'] ?? 0) > 1 ? ' · on the server ${d['seen']} times' : ''}${(d['phone'] ?? 0) > 0 ? ' · also seen on the phone' : ''}' : 'New disk — first time here',
            style: const TextStyle(fontWeight: FontWeight.w800)),
        if ((d['alias'] ?? '') != '') Text('${d['alias']}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        if ((d['device'] ?? '') != '') Text('${d['device']}', style: const TextStyle(fontSize: 12.5)),
        if (d['home'] is Map) Text('Pi Cloud folder: /${d['home']['path']}', style: const TextStyle(fontSize: 12.5)),
        if (d['known'] == true && (d['prevSeen'] ?? 0) > 0) Text('Last time: ${day(d['prevSeen'])}', style: const TextStyle(fontSize: 12.5)),
        if (last != null) Text('Last copy ${day(last['t'] ?? 0)}: ${last['files']} files → ${last['to']}${last['ok'] == 1 ? '' : ' (not finished)'}', style: const TextStyle(fontSize: 12.5)),
        if (driveName.isNotEmpty)
          TextButton.icon(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            onPressed: () => showFolderProps(context, driveName),
            icon: const Icon(Icons.analytics_rounded, size: 18),
            label: const Text('Properties & compare — what is still to copy'),
          ),
      ]),
    );
  }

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
        onTap: running ? null : () { setState(() { src = id; dests.clear(); dev.clear(); srvTarget = ''; srvDisk = null; mirror = null; preview = null; hddFolders = []; }); _pickDefaults(); },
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
          leading: Icon(on && role == 'backup' ? Icons.save_rounded : _devIcon(_groupName(key)), color: on && role == 'backup' ? _green : _orange),
          title: Text(_groupName(key), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('On the Pi Cloud server · ${parts.length > 1 ? '${parts.length} parts · ' : ''}${fmtSize(used)} used', style: const TextStyle(fontSize: 12)),
          trailing: Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, color: on ? _orange : null),
          onTap: busy ? null : () { setState(() { _selectGroup(key); dests.clear(); dev.clear(); srvTarget = ''; srvDisk = null; mirror = null; preview = null; }); _pickDefaults(); },
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 4),
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: _orange, visualDensity: VisualDensity.compact),
              onPressed: busy ? null : () async {
                if (await UsbActions.ejectAll(context, _groupName(key), parts.map((p) => p.name).toList())) _refresh();
              },
              icon: const Icon(Icons.eject_rounded, size: 18),
              label: Text(parts.length > 1 ? 'Eject all ${parts.length} parts' : 'Eject'),
            ),
          ),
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
            onChanged: running ? null : (v) { setState(() { cloudDrive = v ?? cloudDrive; preview = null; if (server) srvTarget = '$cloudDrive/Camera Import/$_device'; }); _saveDrive(); if (role == 'backup') _loadBackup(); },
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

  Widget _serverRun(Map<String, dynamic>? j, {String startLabel = 'Start import on the server', VoidCallback? onStart, bool useDefault = true}) {
    final running = j?['running'] == true;
    final mine = src != null && _mine(src!);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (running)
        Card(
          color: Brand.blue.withOpacity(.12),
          child: ListTile(
            leading: const Icon(Icons.arrow_upward_rounded, color: Brand.blue),
            title: Text(mine ? 'Copying now — see the card at the top' : 'Another copy is running (card at the top)'),
            subtitle: Text(mine ? 'Tap the card to see the file, pause, skip or stop.' : 'Start this one when it has finished — one server copy at a time.'),
          ),
        )
      else
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _orange, padding: const EdgeInsets.symmetric(vertical: 15)),
          onPressed: cloud.isEmpty ? null : (startLabel == 'Start import on the server' ? _runServer : onStart),
          icon: const Icon(Icons.download_rounded),
          label: Text(startLabel, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ),
      const SizedBox(height: 6),
      const Text('Runs on the server: you can close the app. Files Pi Cloud already has (anywhere) are skipped.', style: TextStyle(fontSize: 12, color: Colors.grey)),
    ]);
  }
}

/// → arrow with dots running along it while copying
class _Arrow extends StatefulWidget {
  final bool moving, both, reverse; // reverse: Pi Cloud → device (copy out)
  const _Arrow({required this.moving, this.both = false, this.reverse = false});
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
          builder: (_, __) => Transform.flip(flipX: widget.reverse, child: CustomPaint(painter: _ArrowPainter(a.value, widget.moving, widget.both), size: const Size(double.infinity, 24))),
        ),
      );
}

class _ArrowPainter extends CustomPainter {
  final double t;
  final bool moving, both;
  _ArrowPainter(this.t, this.moving, [this.both = false]);
  @override
  void paint(Canvas c, Size s) {
    final y = s.height / 2;
    final line = Paint()..color = Colors.white38..strokeWidth = 2.5..strokeCap = StrokeCap.round;
    c.drawLine(Offset(6, y), Offset(s.width - 10, y), line);
    final head = Path()..moveTo(s.width - 14, y - 7)..lineTo(s.width - 4, y)..lineTo(s.width - 14, y + 7);
    c.drawPath(head, line..style = PaintingStyle.stroke);
    if (both) c.drawPath(Path()..moveTo(14, y - 7)..lineTo(4, y)..lineTo(14, y + 7), line);
    if (moving) {
      final dot = Paint()..color = const Color(0xFFFBBF24);
      for (var k = 0; k < 3; k++) {
        final x = 6 + ((t + k / 3) % 1) * (s.width - 20);
        c.drawCircle(Offset(x, both ? y - 4 : y), 4, dot);
        if (both) c.drawCircle(Offset(s.width - 14 - ((t + k / 3) % 1) * (s.width - 20), y + 4), 4, Paint()..color = const Color(0xFF60A5FA));
      }
    }
  }
  @override
  bool shouldRepaint(covariant _ArrowPainter o) => o.t != t || o.moving != moving || o.both != both;
}
