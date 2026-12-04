import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'backup.dart';
import 'docs.dart';
import 'theme.dart';
import 'uploads.dart';

/// A USB drive (or SD card) plugged into the phone, picked once with Android's folder picker.
class UsbDrive {
  String uri;
  String name;
  bool connected = false;
  int lastRun = 0; // last complete copy (ms)
  UsbDrive(this.uri, this.name, {this.lastRun = 0});
  Map<String, dynamic> toJson() => {'uri': uri, 'name': name, 'last': lastRun};
  static UsbDrive fromJson(Map j) => UsbDrive(j['uri'], j['name'] ?? 'USB drive', lastRun: (j['last'] ?? 0) as int);
}

/// An extra phone folder to copy (picked with the folder picker), e.g. Music or Recordings.
class UsbSource {
  String uri, name;
  UsbSource(this.uri, this.name);
  Map<String, dynamic> toJson() => {'uri': uri, 'name': name};
}

/// Second copy on the go: phone → USB drive(s) plugged into the phone, same folders as on Pi Cloud:
///   Camera Backup/<phone>/<album>/YYYY-MM/…      (photos & videos)
///   Phone Backup/<phone>/Documents|Download|<folder>/…
///   Camera Import/<device>/Photos|Videos/YYYY-MM/…   (from an SD card or camera)
/// Several drives can be kept (a copy on each). Files already on a drive are skipped. Phone space can be freed
/// for photos and videos that are confirmed on a drive (and Pi Cloud, if you want) — always after you confirm.
class UsbBackup extends ChangeNotifier {
  static final UsbBackup I = UsbBackup._();
  static const _ch = MethodChannel('picloud/bg');

  UsbBackup._() {
    _ch.setMethodCallHandler((c) async {
      if (c.method == 'usbProgress') _progress((c.arguments as num).toInt());
      return null;
    });
    _load();
  }

  final List<UsbDrive> drives = [];
  final Map<String, bool> what = {'photos': true, 'videos': true, 'documents': true, 'download': true};
  final List<UsbSource> extra = [];
  final Map<String, String> cardNames = {}; // card / camera (picked folder) -> device name used last time
  bool showFree = false; // "Free up space" is hidden until switched on (no accidental taps)
  /// per drive: asset id -> [folder, name, size] confirmed on that drive (used to free phone space safely)
  Map<String, Map<String, List>> onDrive = {};

  bool running = false;
  bool _stop = false;
  String status = '';
  String current = '';
  String drive = ''; // drive being written
  int total = 0, copied = 0, skipped = 0, failed = 0, bytes = 0;
  int _fileBytes = 0;
  String? lastError;
  bool? fast;

  int get processed => copied + skipped + failed;
  List<UsbDrive> get plugged => drives.where((d) => d.connected).toList();

  // ---------- saved settings ----------
  Future<File> _onDriveFile() async => File('${(await getApplicationSupportDirectory()).path}/usb_ondrive.json');

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    try {
      for (final j in (jsonDecode(p.getString('usb_drives') ?? '[]') as List)) {
        drives.add(UsbDrive.fromJson(j));
      }
    } catch (_) {}
    final old = p.getString('usb_uri'); // the single drive of earlier versions
    if (drives.isEmpty && old != null) drives.add(UsbDrive(old, p.getString('usb_name') ?? 'USB drive', lastRun: p.getInt('usb_last') ?? 0));
    try { (jsonDecode(p.getString('usb_what') ?? '{}') as Map).forEach((k, v) => what[k] = v == true); } catch (_) {}
    try { for (final j in (jsonDecode(p.getString('usb_extra') ?? '[]') as List)) { extra.add(UsbSource(j['uri'], j['name'])); } } catch (_) {}
    try { (jsonDecode(p.getString('usb_cards') ?? '{}') as Map).forEach((k, v) => cardNames[k] = '$v'); } catch (_) {}
    showFree = p.getBool('usb_show_free') ?? false;
    try {
      onDrive = (jsonDecode(await (await _onDriveFile()).readAsString()) as Map)
          .map((k, v) => MapEntry(k as String, (v as Map).map((a, b) => MapEntry(a as String, b as List))));
    } catch (_) {}
    await check();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('usb_drives', jsonEncode(drives.map((d) => d.toJson()).toList()));
    await p.setString('usb_what', jsonEncode(what));
    await p.setString('usb_extra', jsonEncode(extra.map((e) => e.toJson()).toList()));
    await p.setString('usb_cards', jsonEncode(cardNames));
    await p.setBool('usb_show_free', showFree);
    try { await (await _onDriveFile()).writeAsString(jsonEncode(onDrive)); } catch (_) {}
  }

  Future<void> setWhat(String k, bool v) async { what[k] = v; notifyListeners(); await _save(); }
  Future<void> setShowFree(bool v) async { showFree = v; notifyListeners(); await _save(); }

  /// Which drives are plugged in (and still allowed)?
  Future<void> check() async {
    if (!Platform.isAndroid) return;
    for (final d in drives) {
      try {
        final r = await _ch.invokeMapMethod<String, dynamic>('usbOk', {'uri': d.uri});
        d.connected = r?['ok'] == true;
        if (d.connected && (r?['name'] ?? '').toString().isNotEmpty) d.name = r!['name'];
      } catch (_) {
        d.connected = false;
      }
    }
    notifyListeners();
  }

  /// Android's folder picker: returns {uri, name} or null
  Future<Map<String, dynamic>?> _pick() async {
    try { return await _ch.invokeMapMethod<String, dynamic>('usbPick'); } catch (_) { return null; }
  }

  Future<void> addDrive() async {
    final r = await _pick();
    if (r == null) return;
    if (!drives.any((d) => d.uri == r['uri'])) drives.add(UsbDrive(r['uri'], r['name'] ?? 'USB drive')..connected = true);
    status = '';
    await _save();
    await check();
  }

  Future<void> forgetDrive(UsbDrive d) async {
    drives.remove(d);
    onDrive.remove(d.uri);
    await _save();
    notifyListeners();
  }

  Future<void> addFolder() async {
    final r = await _pick();
    if (r == null) return;
    if (!extra.any((e) => e.uri == r['uri'])) extra.add(UsbSource(r['uri'], (r['name'] ?? 'Folder').toString()));
    await _save();
    notifyListeners();
  }

  Future<void> removeFolder(UsbSource s) async { extra.remove(s); await _save(); notifyListeners(); }

  void stop() {
    _stop = true;
    _ch.invokeMethod('usbStop').catchError((_) => null);
  }

  void _progress(int b) {
    Transfer.I.addBytes(max(0, b - _fileBytes));
    _fileBytes = b;
    notifyListeners();
  }

  void _set(String s) { status = s; notifyListeners(); }

  /// One file to the drive. Returns false when the whole run must stop (unplugged / full / stopped).
  Future<bool> _one(UsbDrive d, String rel, String name, String src, int size, int mtime, {String? assetId}) async {
    if (_stop) return false;
    current = name;
    _fileBytes = 0;
    Transfer.I.label = 'Copying to ${d.name}: $name';
    _set('${d.name}: ${processed + 1} of $total');
    final r = await _ch.invokeMethod<String>('usbCopy', {'uri': d.uri, 'rel': rel, 'name': name, 'src': src, 'mtime': mtime, 'size': size}) ?? 'error:no answer';
    if (r.startsWith('copied:')) {
      copied++;
      final n = int.tryParse(r.substring(7)) ?? 0;
      bytes += n;
      if (assetId != null) (onDrive[d.uri] ??= {})[assetId] = [rel, name, n];
    } else if (r == 'skipped') {
      skipped++;
      if (assetId != null) (onDrive[d.uri] ??= {})[assetId] = [rel, name, size];
    } else if (r == 'stopped') {
      return false;
    } else if (r == 'gone') {
      d.connected = false;
      lastError = '${d.name} was unplugged';
      return false;
    } else {
      failed++;
      lastError = r.startsWith('error:') ? r.substring(6) : r;
      if (lastError == 'USB drive is full') return false;
    }
    if ((copied + skipped) % 25 == 0) await _save();
    notifyListeners();
    return true;
  }

  /// Copy everything chosen to every plugged-in drive (one after the other).
  Future<void> run() async {
    if (running) return;
    await check();
    final targets = plugged;
    if (targets.isEmpty) return _set(drives.isEmpty ? 'Add a USB drive first.' : 'No drive plugged in — plug one in and tap again.');
    final b = BackupService.I;
    if ((what['photos'] == true || what['videos'] == true) && !(await PhotoManager.requestPermissionExtend(
        // keep the GPS place in the photos (Android removes it otherwise)
        requestOption: const PermissionRequestOption(androidPermission: AndroidPermission(type: RequestType.common, mediaLocation: true)))).hasAccess) {
      return _set('Allow access to Photos & Videos first.');
    }
    await DocsBackup.I.checkAccess();
    running = true;
    _stop = false;
    copied = skipped = failed = bytes = total = 0;
    lastError = null;
    _set('Finding files…');
    Transfer.I.begin('Copying to USB');
    Transfer.I.stopAction = () async => stop();
    final notes = <String>[];
    try {
      // what to copy (the same list for every drive)
      final phone = b.phoneName.replaceAll('/', '-');
      final media = <AssetEntity>[];
      final type = what['photos'] == true && what['videos'] == true
          ? RequestType.common
          : what['photos'] == true ? RequestType.image : what['videos'] == true ? RequestType.video : null;
      if (type != null) {
        final paths = await PhotoManager.getAssetPathList(type: type, onlyAll: true);
        if (paths.isNotEmpty) {
          final all = paths.first;
          final n = await all.assetCountAsync;
          for (var page = 0; page * 500 < n; page++) {
            media.addAll((await all.getAssetListPaged(page: page, size: 500)).where((a) => a.type == AssetType.image || a.type == AssetType.video));
          }
        }
      }
      final files = <(String, String, String, int, int)>[]; // folder on the drive, name, source uri, size, date
      for (final f in ['documents', 'download']) {
        if (what[f] != true) continue;
        if (!DocsBackup.I.access) { notes.add('${f == 'documents' ? 'Documents' : 'Download'} skipped: allow file access below'); continue; }
        final top = f == 'documents' ? 'Documents' : 'Download';
        final dir = Directory('${DocsBackup.root}/$top');
        if (!await dir.exists()) continue;
        await for (final e in dir.list(recursive: true, followLinks: false).handleError((_) {})) {
          if (e is! File) continue;
          final rel = e.path.substring(DocsBackup.root.length + 1);
          if (rel.split('/').any((x) => x.startsWith('.'))) continue;
          try {
            final st = await e.stat();
            final folder = rel.substring(0, rel.lastIndexOf('/'));
            files.add(('Phone Backup/$phone/$folder', rel.split('/').last, Uri.file(e.path).toString(), st.size, st.modified.millisecondsSinceEpoch ~/ 1000));
          } catch (_) {}
        }
      }
      for (final s in extra) {
        try {
          final list = ((await _ch.invokeMethod<List>('usbScan', {'uri': s.uri})) ?? []).cast<Map>();
          for (final m in list) {
            final rel = m['rel'] as String;
            final folder = rel.contains('/') ? '/${rel.substring(0, rel.lastIndexOf('/'))}' : '';
            files.add(('Phone Backup/$phone/${s.name}$folder', rel.split('/').last, m['u'] as String, (m['size'] as num).toInt(), (m['mtime'] as num).toInt()));
          }
        } catch (_) {
          notes.add('${s.name} could not be read');
        }
      }
      for (final d in targets) {
        if (_stop) break;
        drive = d.name;
        total = media.length + files.length;
        copied = skipped = failed = 0;
        lastError = null;
        await _ch.invokeMethod('usbStart');
        try { fast = await _ch.invokeMethod<bool>('usbDirect', {'uri': d.uri}); } catch (_) { fast = null; }
        var ok = true;
        for (final a in media) {
          final src = await a.getMediaUrl();
          if (src == null) { failed++; continue; }
          final t = (await a.titleAsync).trim();
          final name = t.isEmpty ? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}' : t;
          if (!await _one(d, b.relFolder(a), name, src, -1, a.createDateSecond ?? 0, assetId: a.id)) { ok = false; break; }
        }
        if (ok) {
          for (final f in files) {
            if (!await _one(d, f.$1, f.$2, f.$3, f.$4, f.$5)) { ok = false; break; }
          }
        }
        if (ok && !_stop) d.lastRun = DateTime.now().millisecondsSinceEpoch;
        notes.add('${d.name}: ${ok && !_stop ? '✓' : 'stopped —'} $copied copied (${fmtSize(bytes)}), $skipped already there'
            '${failed > 0 ? ', $failed failed' : ''}${lastError != null ? ' · $lastError' : ''}');
        await _save();
      }
      _set(notes.join('\n'));
    } catch (e) {
      _set('Copy error: $e');
    } finally {
      running = false;
      current = '';
      drive = '';
      Transfer.I.stopAction = null;
      Transfer.I.end();
      await _save();
      notifyListeners();
    }
  }

  // ---------- free up phone space ----------
  /// Photos & videos older than [days] that are confirmed on a plugged-in drive (checked on the drive right now)
  /// and, if [needCloud], backed up to Pi Cloud too. Returns the assets and their total size.
  Future<(List<AssetEntity>, int)> freeCandidates(int days, bool needCloud) async {
    await check();
    final cutoff = DateTime.now().subtract(Duration(days: days));
    final want = <String, int>{}; // asset id -> size
    for (final d in plugged) {
      onDrive[d.uri]?.forEach((id, v) => want.putIfAbsent(id, () => (v[2] as num).toInt()));
    }
    if (want.isEmpty) return (<AssetEntity>[], 0);
    final out = <AssetEntity>[];
    for (final id in want.keys) {
      final a = await AssetEntity.fromId(id);
      if (a == null || a.createDateTime.isAfter(cutoff)) continue;
      if (needCloud && !BackupService.I.isDone(a)) continue;
      out.add(a);
    }
    // verify on the drives right now: the file must really be there, with the same size
    final ok = <String>{};
    for (final d in plugged) {
      final ids = out.map((a) => a.id).where((id) => onDrive[d.uri]?.containsKey(id) == true && !ok.contains(id)).toList();
      for (var i = 0; i < ids.length; i += 300) {
        final part = ids.sublist(i, min(i + 300, ids.length));
        final r = ((await _ch.invokeMethod<List>('usbHas', {
              'uri': d.uri,
              'items': [for (final id in part) {'rel': onDrive[d.uri]![id]![0], 'name': onDrive[d.uri]![id]![1], 'size': onDrive[d.uri]![id]![2]}],
            })) ?? []).cast<bool>();
        for (var k = 0; k < part.length && k < r.length; k++) { if (r[k]) ok.add(part[k]); }
      }
    }
    out.retainWhere((a) => ok.contains(a.id));
    final size = out.fold<int>(0, (n, a) => n + max(0, want[a.id] ?? 0));
    return (out, size);
  }

  /// Delete from the phone (Android shows its own confirmation too). Returns how many were removed.
  Future<int> freeSpace(List<AssetEntity> list) async {
    var n = 0;
    for (var i = 0; i < list.length; i += 1000) {   // one Android confirmation per 1000
      final ids = list.sublist(i, min(i + 1000, list.length)).map((a) => a.id).toList();
      final gone = await PhotoManager.editor.deleteWithIds(ids);
      n += gone.length;
      for (final m in onDrive.values) { m.removeWhere((k, _) => gone.contains(k)); }
    }
    await _save();
    notifyListeners();
    return n;
  }

  // ---------- SD card / camera → USB drive ----------
  static String detect(List<String> rels, String label) {
    final all = rels.take(400).join('|').toLowerCase();
    if (all.contains('.insv') || all.contains('.insp') || all.contains('insta360')) return 'Insta360';
    if (all.contains('dji_') || all.contains('/dji')) return 'DJI';
    if (all.contains('gopro') || RegExp(r'\bg[hxop]\d{6}\.mp4').hasMatch(all)) return 'GoPro';
    if (label.isNotEmpty && !label.toLowerCase().contains('usb') && label.length < 30) return label;
    return 'Camera';
  }

  static bool isMedia(String name) => RegExp(
          r'\.(jpe?g|png|heic|heif|webp|gif|dng|arw|cr2|cr3|nef|raf|rw2|orf|insp|mp4|mov|mkv|m4v|avi|mts|m2ts|3gp|insv|360)$',
          caseSensitive: false)
      .hasMatch(name);

  Future<Map<String, dynamic>?> pickCard() => _pick();

  Future<List<Map>> scanCard(String uri) async => ((await _ch.invokeMethod<List>('usbScan', {'uri': uri})) ?? []).cast<Map>();

  /// Copy a card / camera to a drive:  Camera Import/<device>/<Photos|Videos|Other files>/<YYYY-MM>/<file>
  Future<void> importCard(String cardUri, List<Map> list, UsbDrive d, String device, bool mediaOnly) async {
    if (running) return;
    cardNames[cardUri] = device;
    running = true;
    _stop = false;
    copied = skipped = failed = bytes = 0;
    lastError = null;
    drive = d.name;
    final todo = list.where((m) => !mediaOnly || isMedia(m['rel'] as String)).toList();
    total = todo.length;
    Transfer.I.begin('Importing $device to ${d.name}');
    Transfer.I.stopAction = () async => stop();
    try {
      await _ch.invokeMethod('usbStart');
      try { fast = await _ch.invokeMethod<bool>('usbDirect', {'uri': d.uri}); } catch (_) { fast = null; }
      final dev = device.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
      for (final m in todo) {
        final name = (m['rel'] as String).split('/').last;
        final mt = (m['mtime'] as num).toInt();
        final dt = mt > 0 ? DateTime.fromMillisecondsSinceEpoch(mt * 1000) : DateTime.now();
        final kind = RegExp(r'\.(mp4|mov|mkv|m4v|avi|mts|m2ts|3gp|insv|360)$', caseSensitive: false).hasMatch(name)
            ? 'Videos'
            : isMedia(name) ? 'Photos' : 'Other files';
        final rel = 'Camera Import/$dev/$kind/${dt.year}-${dt.month.toString().padLeft(2, '0')}';
        if (!await _one(d, rel, name, m['u'] as String, (m['size'] as num).toInt(), mt)) break;
      }
      _set(_stop
          ? 'Stopped. $copied copied.'
          : '✓ $device → ${d.name}: $copied copied (${fmtSize(bytes)}), $skipped already there${failed > 0 ? ', $failed failed' : ''}'
              '${lastError != null ? ' · $lastError' : ''}. Nothing was deleted from the card.');
    } catch (e) {
      _set('Import error: $e');
    } finally {
      running = false;
      current = '';
      drive = '';
      Transfer.I.stopAction = null;
      Transfer.I.end();
      await _save();
      notifyListeners();
    }
  }
}

/// Card in backup settings.
class UsbCard extends StatefulWidget {
  const UsbCard({super.key});
  @override
  State<UsbCard> createState() => _UsbCardState();
}

class _UsbCardState extends State<UsbCard> {
  final u = UsbBackup.I;

  @override
  void initState() {
    super.initState();
    if (!u.running) u.check();
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _forget(UsbDrive d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove “${d.name}” from the list?'),
        content: const Text('Pi Cloud stops copying to this drive. Nothing on the drive is deleted. Use this to replace a drive that failed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) await u.forgetDrive(d);
  }

  Future<void> _free() async {
    var days = 30;
    var needCloud = true;
    (List<AssetEntity>, int)? found;
    var checking = false;
    final go = await showDialog<List<AssetEntity>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          icon: const Icon(Icons.cleaning_services_rounded, color: Colors.orange, size: 34),
          title: const Text('Free up phone space'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Removes photos and videos from this phone that are safely on a plugged-in USB drive '
                '(checked on the drive right now). Documents are never removed.', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 10),
            Row(children: [
              const Text('Keep on the phone: '),
              DropdownButton<int>(
                value: days,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('nothing')),
                  DropdownMenuItem(value: 7, child: Text('last 7 days')),
                  DropdownMenuItem(value: 30, child: Text('last 30 days')),
                  DropdownMenuItem(value: 90, child: Text('last 90 days')),
                  DropdownMenuItem(value: 365, child: Text('last year')),
                ],
                onChanged: (v) => set(() { days = v ?? 30; found = null; }),
              ),
            ]),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: needCloud,
              onChanged: (v) => set(() { needCloud = v == true; found = null; }),
              title: const Text('Only if also backed up to Pi Cloud'),
              subtitle: const Text('Two copies before anything leaves the phone'),
            ),
            if (checking) const LinearProgressIndicator(),
            if (found != null)
              Text(found!.$1.isEmpty
                  ? 'Nothing to remove with these settings.'
                  : '${found!.$1.length} photos & videos · ${fmtSize(found!.$2)} can be removed.',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            if (found == null)
              FilledButton(
                onPressed: checking ? null : () async {
                  set(() => checking = true);
                  final r = await u.freeCandidates(days, needCloud);
                  set(() { found = r; checking = false; });
                },
                child: const Text('Check'),
              )
            else if (found!.$1.isNotEmpty)
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.red),
                onPressed: () => Navigator.pop(c, found!.$1),
                child: Text('Remove ${found!.$1.length} from phone'),
              ),
          ],
        ),
      ),
    );
    if (go == null || go.isEmpty || !mounted) return;
    final typed = TextEditingController();
    final sure = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 36),
          title: Text('Delete ${go.length} photos & videos from this phone?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('They stay on your USB drive (and Pi Cloud), but they will be gone from this phone. '
                'Android will ask you once more.'),
            const SizedBox(height: 12),
            const Text('Type DELETE to confirm:', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            TextField(
              controller: typed,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'DELETE'),
              onChanged: (_) => set(() {}),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: typed.text.trim().toUpperCase() == 'DELETE' ? () => Navigator.pop(c, true) : null,
              child: const Text('Delete from phone'),
            ),
          ],
        ),
      ),
    );
    if (sure != true) return;
    try {
      final n = await u.freeSpace(go);
      _toast('$n removed from the phone');
    } catch (e) { _toast('$e'); }
  }

  Future<void> _import() async {
    await u.check();
    if (u.plugged.isEmpty) return _toast('Plug in the USB drive first (and add it above).');
    final card = await u.pickCard();
    if (card == null || !mounted) return;
    List<Map> list;
    try { list = await u.scanCard(card['uri']); } catch (e) { return _toast('$e'); }
    if (!mounted) return;
    final ctl = TextEditingController(text: u.cardNames[card['uri']] ?? UsbBackup.detect(list.map((m) => m['rel'] as String).toList(), '${card['name'] ?? ''}'));
    var dest = u.plugged.first;
    var mediaOnly = true;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final n = list.where((m) => !mediaOnly || UsbBackup.isMedia(m['rel'] as String)).length;
          return AlertDialog(
            icon: const Icon(Icons.sd_card_rounded, color: Colors.orange, size: 34),
            title: Text('Import ${card['name'] ?? 'card'}'),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: ctl, decoration: const InputDecoration(labelText: 'Device (its folder on the drive)', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              if (u.plugged.length > 1)
                DropdownButton<UsbDrive>(
                  value: dest,
                  isExpanded: true,
                  items: [for (final d in u.plugged) DropdownMenuItem(value: d, child: Text('To ${d.name}'))],
                  onChanged: (v) => set(() => dest = v ?? dest),
                )
              else
                Text('To ${dest.name}', style: const TextStyle(fontWeight: FontWeight.w600)),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: mediaOnly,
                onChanged: (v) => set(() => mediaOnly = v == true),
                title: const Text('Photos & videos only'),
              ),
              Text('$n files → Camera Import / ${ctl.text} / Photos | Videos / month. Already copied files are skipped; nothing is deleted from the card.',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              FilledButton(onPressed: n == 0 ? null : () => Navigator.pop(c, true), child: const Text('Import')),
            ],
          );
        },
      ),
    );
    if (go != true) return;
    final name = ctl.text.trim().isEmpty ? 'Camera' : ctl.text.trim();
    u.importCard(card['uri'], list, dest, name, mediaOnly);
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final chips = <Widget>[
          for (final e in [('photos', 'Photos', Icons.photo_rounded), ('videos', 'Videos', Icons.videocam_rounded),
                           ('documents', 'Documents', Icons.description_rounded), ('download', 'Download', Icons.download_rounded)])
            FilterChip(
              avatar: Icon(e.$3, size: 18),
              label: Text(e.$2),
              selected: u.what[e.$1] == true,
              onSelected: u.running ? null : (v) => u.setWhat(e.$1, v),
            ),
          for (final s in u.extra)
            InputChip(
              avatar: const Icon(Icons.folder_rounded, size: 18),
              label: Text(s.name),
              selected: true,
              onDeleted: u.running ? null : () => u.removeFolder(s),
            ),
          ActionChip(avatar: const Icon(Icons.add_rounded, size: 18), label: const Text('Folder'), onPressed: u.running ? null : u.addFolder),
        ];
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                  width: 40, height: 40,
                  decoration: BoxDecoration(color: Colors.orange.withOpacity(.15), borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.usb_rounded, color: Colors.orange),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Copies on USB drives', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                    Text('No internet needed · same folders as on Pi Cloud', style: TextStyle(color: Colors.grey, fontSize: 12)),
                  ]),
                ),
                IconButton(tooltip: 'Check drives', onPressed: u.running ? null : u.check, icon: const Icon(Icons.refresh_rounded)),
                PopupMenuButton<String>(
                  onSelected: (_) => u.setShowFree(!u.showFree),
                  itemBuilder: (_) => [
                    CheckedPopupMenuItem(value: 'free', checked: u.showFree, child: const Text('Show “Free up space”')),
                  ],
                ),
              ]),
              const SizedBox(height: 8),
              if (u.drives.isEmpty)
                const Text('Plug a USB drive (or SD card) into the phone, tap Add drive and pick the drive — or a folder on it. '
                    'Add more drives to keep several copies.', style: TextStyle(fontSize: 13)),
              for (final d in u.drives)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(d.connected ? Icons.check_circle_rounded : Icons.usb_off_rounded, color: d.connected ? Colors.green : Colors.grey),
                  title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${d.connected ? 'Plugged in' : 'Not plugged in'}'
                      '${d.lastRun > 0 ? ' · last full copy ${DateTime.fromMillisecondsSinceEpoch(d.lastRun).toString().substring(0, 16)}' : ' · not copied yet'}'),
                  trailing: u.running ? null : IconButton(tooltip: 'Remove from the list', icon: const Icon(Icons.close_rounded), onPressed: () => _forget(d)),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(onPressed: u.running ? null : u.addDrive, icon: const Icon(Icons.add_rounded), label: const Text('Add drive')),
              ),
              const Text('Copy', style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 6, children: chips),
              if (u.running) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: u.total > 0 ? u.processed / u.total : null, minHeight: 6, borderRadius: BorderRadius.circular(4)),
                const SizedBox(height: 6),
                Text(u.status),
                if (u.current.isNotEmpty) Text(u.current, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                Text('Copied ${u.copied} (${fmtSize(u.bytes)}) · already there ${u.skipped}${u.failed > 0 ? ' · failed ${u.failed}' : ''}', style: const TextStyle(fontSize: 12)),
                if (u.fast == true) const Text('⚡ Fast mode: writing straight to the drive', style: TextStyle(fontSize: 12, color: Colors.green)),
              ] else if (u.status.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(u.status, style: const TextStyle(fontSize: 13)),
              ],
              if (!u.running && u.fast == false)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text('Tip: allow “All files access” (Documents & Downloads below) — then copying to the drive is much faster.',
                      style: TextStyle(fontSize: 12, color: Colors.orange)),
                ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: u.running
                    ? OutlinedButton.icon(onPressed: u.stop, icon: const Icon(Icons.stop), label: const Text('Stop'))
                    : FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: Brand.orange),
                        onPressed: u.drives.isEmpty ? u.addDrive : u.run,
                        icon: const Icon(Icons.copy_all_rounded),
                        label: Text(u.drives.isEmpty
                            ? 'Add drive'
                            : u.plugged.length > 1 ? 'Copy to ${u.plugged.length} drives now' : 'Copy to USB now'),
                      ),
              ),
              if (!u.running && u.drives.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(children: [
                  if (u.showFree) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                        onPressed: _free,
                        icon: const Icon(Icons.cleaning_services_rounded),
                        label: const Text('Free up space'),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _import,
                      icon: const Icon(Icons.sd_card_rounded),
                      label: const Text('From card / camera'),
                    ),
                  ),
                ]),
              ],
            ]),
          ),
        );
      },
    );
  }
}
