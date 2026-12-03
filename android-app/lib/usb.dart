import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'backup.dart';
import 'theme.dart';
import 'uploads.dart';

/// Second copy on the go: phone photos & videos → a USB drive (or SD card) plugged into the phone,
/// in the same folders as on Pi Cloud:  Camera Backup/<phone>/<album>/YYYY-MM/<file>.
/// Works without any network. Files already on the drive (same name and size) are skipped.
/// Copying is done natively (native/UsbCopy.kt) through Android's folder permission.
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

  String? uri; // the folder the user picked (document tree)
  String name = '';
  bool connected = false;
  bool running = false;
  bool _stop = false;
  String status = '';
  String current = '';
  int total = 0, copied = 0, skipped = 0, failed = 0, bytes = 0;
  int _fileBytes = 0;
  String? lastError;
  DateTime? lastRun;
  bool? fast; // writing straight to the drive (needs "All files access"), instead of Android's slower folder access

  int get processed => copied + skipped + failed;

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    uri = p.getString('usb_uri');
    name = p.getString('usb_name') ?? '';
    final l = p.getInt('usb_last');
    if (l != null) lastRun = DateTime.fromMillisecondsSinceEpoch(l);
    await check();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    if (uri != null) await p.setString('usb_uri', uri!);
    await p.setString('usb_name', name);
    if (lastRun != null) await p.setInt('usb_last', lastRun!.millisecondsSinceEpoch);
  }

  /// Is the drive plugged in (and still allowed)?
  Future<void> check() async {
    if (!Platform.isAndroid || uri == null) { connected = false; notifyListeners(); return; }
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('usbOk', {'uri': uri});
      connected = r?['ok'] == true;
      if (connected && (r?['name'] ?? '').toString().isNotEmpty) name = r!['name'];
    } catch (_) {
      connected = false;
    }
    notifyListeners();
  }

  Future<void> pick() async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('usbPick');
      if (r == null) return;
      uri = r['uri'];
      name = r['name'] ?? 'USB drive';
      connected = true;
      status = '';
      await _save();
      notifyListeners();
    } catch (e) {
      status = 'Could not open the drive: $e';
      notifyListeners();
    }
  }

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

  Future<void> run() async {
    if (running || uri == null) return;
    await check();
    if (!connected) return _set('USB drive not found — plug it in, or choose it again.');
    final perm = await PhotoManager.requestPermissionExtend();
    if (!perm.hasAccess) return _set('Allow access to Photos & Videos first.');
    final b = BackupService.I;
    running = true;
    _stop = false;
    total = copied = skipped = failed = bytes = 0;
    lastError = null;
    _set('Finding photos…');
    await _ch.invokeMethod('usbStart');
    try { fast = await _ch.invokeMethod<bool>('usbDirect', {'uri': uri}); } catch (_) { fast = null; }
    Transfer.I.begin('Copying to $name');
    Transfer.I.stopAction = () async => stop();
    var ended = false;
    try {
      final paths = await PhotoManager.getAssetPathList(type: b.videos ? RequestType.common : RequestType.image, onlyAll: true);
      if (paths.isEmpty) return _set('No photos on this phone.');
      final all = paths.first;
      total = await all.assetCountAsync;
      outer:
      for (var page = 0; page * 200 < total; page++) {
        for (final a in await all.getAssetListPaged(page: page, size: 200)) {
          if (_stop) break outer;
          if (a.type != AssetType.image && a.type != AssetType.video) { total--; continue; }
          final src = await a.getMediaUrl();
          if (src == null) { failed++; continue; }
          final t = (await a.titleAsync).trim();
          final fname = t.isEmpty ? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}' : t;
          current = fname;
          _fileBytes = 0;
          Transfer.I.label = 'Copying to $name: $fname';
          _set('Copying ${processed + 1} of $total');
          final r = await _ch.invokeMethod<String>('usbCopy', {'uri': uri, 'rel': b.relFolder(a), 'name': fname, 'src': src, 'mtime': a.createDateSecond ?? 0}) ?? 'error:no answer';
          if (r.startsWith('copied:')) {
            copied++;
            bytes += int.tryParse(r.substring(7)) ?? 0;
          } else if (r == 'skipped') {
            skipped++;
          } else if (r == 'stopped') {
            break outer;
          } else if (r == 'gone') {
            connected = false;
            ended = true;
            _set('USB drive was unplugged. Copied $copied so far — plug it in and tap Copy again to continue.');
            break outer;
          } else {
            failed++;
            lastError = r.startsWith('error:') ? r.substring(6) : r;
            if (lastError == 'USB drive is full') {
              ended = true;
              _set('USB drive is full. Copied $copied files.');
              break outer;
            }
          }
          notifyListeners();
        }
      }
      if (!ended) {
        _set(_stop
            ? 'Stopped. Copied $copied this time.'
            : '✓ Done · $copied copied (${fmtSize(bytes)}) · $skipped already on the drive${failed > 0 ? ' · $failed failed' : ''}');
      }
      if (!_stop && !ended) lastRun = DateTime.now();
    } catch (e) {
      _set('Copy error: $e');
    } finally {
      running = false;
      current = '';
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

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) => Card(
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
                  Text('Second copy on a USB drive', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  Text('No internet needed · same folders as on Pi Cloud', style: TextStyle(color: Colors.grey, fontSize: 12)),
                ]),
              ),
            ]),
            const SizedBox(height: 12),
            if (u.uri == null)
              const Text('Plug a USB drive (or SD card) into the phone, tap Choose drive and pick the drive — or a folder on it.',
                  style: TextStyle(fontSize: 13))
            else
              Row(children: [
                Icon(u.connected ? Icons.check_circle_rounded : Icons.cancel_rounded, size: 18, color: u.connected ? Colors.green : Colors.grey),
                const SizedBox(width: 6),
                Expanded(child: Text(u.connected ? u.name : '${u.name} — not plugged in', style: const TextStyle(fontWeight: FontWeight.w600))),
                if (!u.running) TextButton(onPressed: u.pick, child: const Text('Change')),
              ]),
            if (u.running) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: u.total > 0 ? u.processed / u.total : null, minHeight: 6, borderRadius: BorderRadius.circular(4)),
              const SizedBox(height: 6),
              Text(u.status),
              if (u.current.isNotEmpty) Text(u.current, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.grey, fontSize: 12)),
              Text('Copied ${u.copied} (${fmtSize(u.bytes)}) · already there ${u.skipped}${u.failed > 0 ? ' · failed ${u.failed}' : ''}',
                  style: const TextStyle(fontSize: 12)),
            ] else if (u.status.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(u.status),
              if (u.lastError != null) Text('Last problem: ${u.lastError}', style: const TextStyle(color: Colors.red, fontSize: 12)),
            ],
            if (u.fast == false)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Tip: allow “All files access” (Documents & Downloads below) — then copying to the drive is much faster.',
                    style: TextStyle(fontSize: 12, color: Colors.orange)),
              ),
            if (u.running && u.fast == true)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('⚡ Fast mode: writing straight to the drive', style: TextStyle(fontSize: 12, color: Colors.green)),
              ),
            if (!u.running && u.lastRun != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Last full copy: ${u.lastRun.toString().substring(0, 16)}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: u.running
                  ? OutlinedButton.icon(onPressed: u.stop, icon: const Icon(Icons.stop), label: const Text('Stop'))
                  : u.uri == null || !u.connected
                      ? FilledButton.tonalIcon(
                          onPressed: u.uri == null ? u.pick : () async { await u.check(); if (!u.connected) await u.pick(); },
                          icon: const Icon(Icons.usb_rounded),
                          label: Text(u.uri == null ? 'Choose drive' : 'Check again / choose drive'))
                      : FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: Brand.orange),
                          onPressed: u.run,
                          icon: const Icon(Icons.copy_all_rounded),
                          label: const Text('Copy to USB now')),
            ),
          ]),
        ),
      ),
    );
  }
}
