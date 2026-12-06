import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'bg.dart';
import 'docs.dart';
import 'usb.dart';
import 'sortalbums.dart';
import 'uploads.dart';

/// Backs up the phone's photos & videos to the Pi:
///   Camera Backup/<phone name>/<album>/YYYY-MM/<file>   (album = the phone's folder: Camera, Screenshots, DJI Album, WhatsApp Images …)
///   or, with albums off:  Camera Backup/<phone name>/Photos|Videos/YYYY-MM/<file>
/// Keeps a local record of what's done, double-checks the server so a reinstall
/// doesn't upload everything again, and resumes interrupted uploads.
class BackupService extends ChangeNotifier {
  static final BackupService I = BackupService._();
  BackupService._();

  // settings
  bool auto = true;
  bool wifiOnly = true;
  bool videos = true;
  bool byAlbum = true; // keep the phone's albums (Camera, Screenshots, DJI …) as folders
  String phoneName = 'My Phone';
  String drive = ''; // empty = the drive marked for photo backup on the server
  Set<String> skip = {}; // phone folders (albums) NOT backed up, e.g. WhatsApp Images; empty = every folder

  // state
  bool running = false;
  String status = '';
  int pending = 0;
  int doneCount = 0;
  int failed = 0;
  int bytesSent = 0;
  double fileProgress = 0;
  String currentName = '';
  DateTime? lastRun;
  bool _stop = false;
  bool _transfer = false;
  Set<String> _done = {};

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    auto = p.getBool('bk_auto') ?? true;
    wifiOnly = p.getBool('bk_wifi') ?? true;
    videos = p.getBool('bk_videos') ?? true;
    byAlbum = p.getBool('bk_album') ?? true;
    phoneName = p.getString('bk_name') ?? 'My Phone';
    drive = p.getString('bk_drive') ?? '';
    skip = (p.getStringList('bk_skip') ?? const []).toSet();
    final lr = p.getInt('bk_last');
    lastRun = lr == null ? null : DateTime.fromMillisecondsSinceEpoch(lr);
    try {
      final f = await _doneFile();
      if (await f.exists()) _done = (jsonDecode(await f.readAsString()) as List).cast<String>().toSet();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> saveSettings() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('bk_auto', auto);
    await p.setBool('bk_wifi', wifiOnly);
    await p.setBool('bk_videos', videos);
    await p.setBool('bk_album', byAlbum);
    await p.setString('bk_name', phoneName.trim().isEmpty ? 'My Phone' : phoneName.trim());
    await p.setString('bk_drive', drive);
    await p.setStringList('bk_skip', skip.toList());
    notifyListeners();
  }

  Future<File> _doneFile() async => File('${(await getApplicationSupportDirectory()).path}/backed_up.json');
  Future<void> _saveDone() async => (await _doneFile()).writeAsString(jsonEncode(_done.toList()));

  void stop() {
    _stop = true;
    status = 'Stopping…';
    notifyListeners();
  }

  void _set(String s) {
    status = s;
    notifyListeners();
  }

  /// Wi-Fi only setting respected (also used by the Documents backup)
  Future<bool> networkOk() => _networkOk();

  Future<bool> _networkOk() async {
    if (!wifiOnly) return true;
    final c = await Connectivity().checkConnectivity();
    return c.contains(ConnectivityResult.wifi) || c.contains(ConnectivityResult.ethernet);
  }

  String _key(AssetEntity a) => '${a.id}|${a.createDateSecond}';

  /// Already backed up (by this app's backup or a manual upload)?
  bool isDone(AssetEntity a) => _done.contains(_key(a)) || _done.contains(a.id);
  void markDone(String assetId) {
    _done.add(assetId);
    _saveDoneSoon();
  }

  Timer? _saveT;
  void _saveDoneSoon() {
    _saveT?.cancel();
    _saveT = Timer(const Duration(seconds: 2), _saveDone);
  }

  /// Drive used for backups (the user's choice, else the server's backup drive)
  Future<String?> targetDrive() async {
    try { await Api.I.me(); } catch (_) {}
    final ds = Api.I.drives.where((d) => d.ok).toList();
    if (ds.isEmpty) return null;
    return ds.firstWhere((d) => d.name == drive, orElse: () => ds.firstWhere((d) => d.backup, orElse: () => ds.first)).name;
  }

  String folderFor(String driveName, AssetEntity a) => '$driveName/${relFolder(a)}';

  /// "Camera Backup/<phone>/<album>/YYYY-MM" — the same layout on the server and on a USB drive.
  String relFolder(AssetEntity a) {
    final d = a.createDateTime;
    final kind = a.type == AssetType.video ? 'Videos' : 'Photos'; // photos and videos kept apart automatically
    final group = byAlbum ? (albumOf(a) ?? kind) : kind;
    return 'Camera Backup/${phoneName.replaceAll('/', '-')}/$group/${d.year}-${d.month.toString().padLeft(2, '0')}';
  }

  /// The phone album (folder) a photo or video is in: "Camera", "Screenshots", "DJI Album", "WhatsApp Images" …
  /// null when the phone doesn't say.
  static String? albumOf(AssetEntity a) {
    final rp = a.relativePath;
    if (rp == null) return null;
    final parts = rp.split('/').map((x) => x.trim()).where((x) => x.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    var name = parts.last;
    // ".../WhatsApp Images/Sent", ".../Telegram Video/Private" -> "WhatsApp Images Sent"
    if (parts.length > 1 && ['sent', 'private'].contains(name.toLowerCase())) name = '${parts[parts.length - 2]} $name';
    // phone root folders on their own aren't albums
    if (['dcim', 'pictures', 'movies', 'download', 'downloads'].contains(name.toLowerCase()) && parts.length == 1) {
      name = name.toLowerCase() == 'dcim' ? 'Camera' : name[0].toUpperCase() + name.substring(1).toLowerCase();
    }
    name = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-').replaceAll(RegExp(r'^\.+'), '');
    return name.isEmpty ? null : name;
  }

  Future<void> run({bool fromAuto = false}) async {
    if (running) return;
    running = true;
    _stop = false;
    failed = 0;
    doneCount = 0;
    bytesSent = 0;
    _set('Checking…');
    try {
      final perm = await PhotoManager.requestPermissionExtend(
        requestOption: PermissionRequestOption(
          androidPermission: AndroidPermission(type: RequestType.common, mediaLocation: true),
        ),
      );
      if (!perm.hasAccess) {
        _set('Allow access to Photos & Videos to back them up.');
        return;
      }
      if (!await _networkOk()) {
        _set('Waiting for Wi-Fi (Wi-Fi only is on).');
        return;
      }
      // Which drive to back up to
      try { await Api.I.me(); } catch (_) {}
      final ds = Api.I.drives.where((d) => d.ok).toList();
      if (ds.isEmpty) {
        _set('No drive available on the server.');
        return;
      }
      final target = ds.firstWhere((d) => d.name == drive,
          orElse: () => ds.firstWhere((d) => d.backup, orElse: () => ds.first));
      await WakelockPlus.enable();
      Transfer.I.begin('Backing up photos & videos');
      _transfer = true;

      // every folder, or only the phone folders you picked (Camera, DJI Album … but not WhatsApp, say)
      final albums = await PhotoManager.getAssetPathList(
        type: videos ? RequestType.common : RequestType.image,
        onlyAll: skip.isEmpty,
      );
      final paths = skip.isEmpty ? albums : albums.where((p) => !p.isAll && !skip.contains(p.name)).toList();
      if (paths.isEmpty) {
        _set('No photos found.');
        return;
      }

      // Collect everything not yet backed up
      final todo = <AssetEntity>[];
      final seenIds = <String>{};
      for (final path in paths) {
        final count = await path.assetCountAsync;
        for (var page = 0; page * 500 < count; page++) {
          final list = await path.getAssetListPaged(page: page, size: 500);
          for (final a in list) {
            if (a.type != AssetType.image && a.type != AssetType.video) continue;
            if (!seenIds.add(a.id)) continue;
            if (!isDone(a)) todo.add(a);
          }
        }
      }
      pending = todo.length;
      if (todo.isEmpty) {
        _set('All photos & videos are backed up ✓');
        await _finish();
        return;
      }

      // Oldest first so months complete in order
      todo.sort((a, b) => (a.createDateSecond ?? 0).compareTo(b.createDateSecond ?? 0));

      for (var i = 0; i < todo.length; i += 40) {
        if (_stop) break;
        if (!await _networkOk()) {
          _set('Paused: Wi-Fi disconnected.');
          break;
        }
        final batch = todo.sublist(i, i + 40 > todo.length ? todo.length : i + 40);

        // Resolve files and ask the server which ones it already has (handles reinstall)
        final infos = <_Item>[];
        for (final a in batch) {
          final f = await a.originFile;
          if (f == null) continue;
          final t = (await a.titleAsync).trim();
          final name = t.isEmpty ? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}' : t;
          final folder = folderFor(target.name, a);
          infos.add(_Item(a, f, name, await f.length(), folder));
        }
        final byFolder = <String, List<_Item>>{};
        for (final it in infos) {
          byFolder.putIfAbsent(it.folder, () => []).add(it);
        }
        for (final e in byFolder.entries) {
          try {
            final have = await Api.I.existing(e.key, e.value.map((x) => {'name': x.name, 'size': x.size}).toList());
            for (final x in e.value) {
              if (have.contains(x.name)) {
                _done.add(_key(x.asset));
                x.skip = true;
                doneCount++;
                pending--;
              }
            }
          } catch (_) {}
        }
        // Same content anywhere on the server (even renamed / in another folder)? Skip it.
        try {
          final fps = <String, _Item>{};
          for (final x in infos.where((x) => !x.skip)) {
            fps[await fingerprint(x.file)] = x;
          }
          if (fps.isNotEmpty) {
            final found = ((await Api.I.post('exists_fp', {'fps': fps.keys.toList()}))['found'] as Map);
            for (final e in fps.entries) {
              if (found.containsKey(e.key)) {
                _done.add(_key(e.value.asset));
                e.value.skip = true;
                doneCount++;
                pending--;
              }
            }
          }
        } catch (_) {}
        await _saveDone();
        notifyListeners();

        // Several files at once: over the internet each request waits on the tunnel, so parallel files
        // fill the line much better (3 via Cloudflare, 2 at home).
        String? halt; // set when the whole backup must stop (signed out / connection gone)
        final queue = infos.where((x) => !x.skip).toList();
        Future<void> worker() async {
          while (queue.isNotEmpty && !_stop && halt == null) {
            final it = queue.removeAt(0);
            currentName = it.name;
            fileProgress = 0;
            var last = 0;
            _set('Backing up ${doneCount + 1} of ${doneCount + pending}');
            try {
              await Api.I.upload(
                it.file,
                it.folder,
                name: it.name,
                id: Api.hashId('${it.asset.id}|${it.size}'),
                skipDuplicate: true,
                mtime: it.asset.createDateSecond,
                cancelled: () => _stop || halt != null,
                onProgress: (s, t) {
                  Transfer.I.addBytes(s - last > 0 ? s - last : 0);
                  last = s;
                  Transfer.I.label = 'Backing up ${it.name}';
                  currentName = it.name;
                  fileProgress = t == 0 ? 1 : s / t;
                  notifyListeners();
                },
              );
              bytesSent += it.size;
              _done.add(_key(it.asset));
              doneCount++;
              pending--;
              if (doneCount % 5 == 0) await _saveDone();
            } on ApiError catch (e) {
              if (e.status == -1) return; // stopped
              if (e.status == 401) { halt = 'Signed out — please sign in again.'; return; }
              failed++;
              if (e.status == 0) { halt = 'Connection lost. Will resume next time.'; return; }
            }
          }
        }
        await Future.wait(List.generate(Api.I.usingLocal ? 2 : 3, (_) => worker()));
        if (halt != null) {
          _set(halt!);
          await _saveDone();
          return;
        }
        if (_stop) break;
      }
      await _saveDone();
      if (_stop) {
        _set('Stopped. $pending left.');
      } else if (pending <= 0) {
        _set('All photos & videos are backed up ✓');
      } else {
        _set('Done for now. $pending left${failed > 0 ? ', $failed failed (will retry)' : ''}.');
      }
      await _finish();
    } catch (e) {
      _set('Backup error: $e');
    } finally {
      running = false;
      if (_transfer) { _transfer = false; Transfer.I.end(); }
      currentName = '';
      fileProgress = 0;
      await WakelockPlus.disable();
      notifyListeners();
    }
  }

  Future<void> _finish() async {
    lastRun = DateTime.now();
    final p = await SharedPreferences.getInstance();
    await p.setInt('bk_last', lastRun!.millisecondsSinceEpoch);
  }

  Future<void> resetRecord() async {
    _done.clear();
    await _saveDone();
    _set('Record cleared. Next backup re-checks everything with the server (no duplicates are uploaded).');
  }
}

class _Item {
  final AssetEntity asset;
  final File file;
  final String name;
  final int size;
  final String folder;
  bool skip = false;
  _Item(this.asset, this.file, this.name, this.size, this.folder);
}

class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});
  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  final b = BackupService.I;
  late final TextEditingController nameCtl = TextEditingController(text: b.phoneName);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Photos & Videos backup')),
      body: ListenableBuilder(
        listenable: b,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(b.running ? Icons.cloud_upload : Icons.cloud_done,
                        size: 36, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Text(b.status.isEmpty ? 'Ready' : b.status,
                            style: Theme.of(context).textTheme.titleMedium)),
                  ]),
                  if (b.running && b.currentName.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(b.currentName, maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(value: b.fileProgress),
                  ],
                  const SizedBox(height: 12),
                  Text('Uploaded this run: ${b.doneCount}  ·  ${fmtSize(b.bytesSent)}'
                      '${b.pending > 0 ? '  ·  Left: ${b.pending}' : ''}'),
                  if (b.lastRun != null)
                    Text('Last finished: ${b.lastRun.toString().substring(0, 16)}',
                        style: const TextStyle(color: Colors.grey)),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: b.running
                        ? OutlinedButton.icon(onPressed: b.stop, icon: const Icon(Icons.stop), label: const Text('Stop'))
                        : FilledButton.icon(
                            onPressed: () => b.run(),
                            icon: const Icon(Icons.backup),
                            label: const Text('Back up now')),
                  ),
                  const SizedBox(height: 6),
                  const Text('Backup only runs when you tap Back up now. It keeps going if you switch apps; the notification shows progress.',
                      style: TextStyle(color: Colors.grey, fontSize: 12)),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            const UsbCard(),
            const SizedBox(height: 8),
            const DocsCard(),
            const SizedBox(height: 8),
            SwitchListTile(
              title: const Text('Wi-Fi only'),
              subtitle: const Text('Don\'t use mobile data'),
              value: b.wifiOnly,
              onChanged: (v) {
                b.wifiOnly = v;
                b.saveSettings();
              },
            ),
            SwitchListTile(
              title: const Text('Include videos'),
              value: b.videos,
              onChanged: (v) {
                b.videos = v;
                b.saveSettings();
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_copy_rounded),
              title: const Text('Phone folders to back up'),
              subtitle: Text(b.skip.isEmpty ? 'All folders' : 'All except: ${b.skip.join(', ')}', maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: b.running ? null : () => pickBackupFolders(context),
            ),
            SwitchListTile(
              title: const Text('Keep phone albums as folders'),
              subtitle: Text(b.byAlbum
                  ? 'Camera, Screenshots, DJI Album, WhatsApp … each get their own folder (by month inside)'
                  : 'Everything goes into Photos and Videos (by month)'),
              value: b.byAlbum,
              onChanged: b.running
                  ? null
                  : (v) {
                      b.byAlbum = v;
                      b.saveSettings();
                    },
            ),
            FutureBuilder<bool>(
              future: BgService.batteryOk(),
              builder: (_, s) => s.data == false
                  ? ListTile(
                      leading: const Icon(Icons.battery_alert_rounded, color: Colors.orange),
                      title: const Text('Allow running in the background'),
                      subtitle: const Text('Android is limiting Pi Cloud: uploads slow down or stop when you leave the app. Tap and choose “Allow”.'),
                      onTap: () => BgService.askBattery(),
                    )
                  : const SizedBox.shrink(),
            ),
            if (b.byAlbum)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.drive_file_move_rounded),
                    label: const Text('Sort earlier backups into albums…'),
                    onPressed: b.running ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SortAlbumsScreen())),
                  ),
                ),
              ),
            if (Api.I.drives.length > 1)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: DropdownButtonFormField<String>(
                  value: Api.I.drives.any((d) => d.name == b.drive) ? b.drive : '',
                  decoration: const InputDecoration(labelText: 'Back up to drive', border: OutlineInputBorder()),
                  items: [
                    DropdownMenuItem(
                        value: '',
                        child: Text('Default (${Api.I.drives.firstWhere((d) => d.backup, orElse: () => Api.I.drives.first).name})')),
                    for (final d in Api.I.drives)
                      DropdownMenuItem(value: d.name, child: Text('${d.name}  ·  ${fmtSize(d.free)} free')),
                  ],
                  onChanged: b.running
                      ? null
                      : (v) {
                          b.drive = v ?? '';
                          b.saveSettings();
                        },
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: TextField(
                controller: nameCtl,
                enabled: !b.running,
                decoration: const InputDecoration(
                    labelText: 'Phone name (backup folder)',
                    helperText: 'Saved to: <drive> / Camera Backup / <phone name> / <album> / YYYY-MM',
                    border: OutlineInputBorder()),
                onSubmitted: (v) {
                  b.phoneName = v;
                  b.saveSettings();
                },
                onChanged: (v) => b.phoneName = v,
                onEditingComplete: () => b.saveSettings(),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: b.running
                  ? null
                  : () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: const Text('Re-check all photos?'),
                          content: const Text(
                              'Clears this phone\'s backup record. The next backup checks every photo with the server again — files already there are skipped, nothing on the Pi is deleted.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Re-check')),
                          ],
                        ),
                      );
                      if (ok == true) b.resetRecord();
                    },
              child: const Text('Re-check everything'),
            ),
          ],
        ),
      ),
    );
  }
}


/// Choose which phone folders (Camera, Screenshots, DJI Album, WhatsApp Images …) are backed up.
Future<void> pickBackupFolders(BuildContext context) async {
  final b = BackupService.I;
  final ps = await PhotoManager.requestPermissionExtend();
  if (!ps.hasAccess) return;
  final albums = (await PhotoManager.getAssetPathList(type: b.videos ? RequestType.common : RequestType.image, onlyAll: false))
      .where((p) => !p.isAll)
      .toList();
  final counts = <String, int>{};
  for (final a in albums) {
    counts[a.name] = (counts[a.name] ?? 0) + await a.assetCountAsync;
  }
  final names = counts.keys.toList()..sort((x, y) => counts[y]!.compareTo(counts[x]!));
  if (!context.mounted) return;
  final skip = {...b.skip};
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => StatefulBuilder(
      builder: (c, ss) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text('Phone folders to back up', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 6), child: Text('Ticked folders are backed up when you tap Back up now. Nothing already on Pi Cloud is touched.')),
            Row(children: [
              const SizedBox(width: 12),
              TextButton(onPressed: () => ss(skip.clear), child: const Text('Tick all')),
              TextButton(onPressed: () => ss(() => skip.addAll(names)), child: const Text('Untick all')),
            ]),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final n in names)
                  CheckboxListTile(
                    value: !skip.contains(n),
                    title: Text(n),
                    subtitle: Text('${counts[n]} ${b.videos ? 'photos & videos' : 'photos'}'),
                    secondary: Icon(n.toLowerCase().contains('whatsapp') ? Icons.forum_rounded : n.toLowerCase().contains('screenshot') ? Icons.screenshot_rounded : n.toLowerCase().contains('dji') ? Icons.flight_rounded : Icons.photo_library_rounded),
                    onChanged: (v) => ss(() => v == true ? skip.remove(n) : skip.add(n)),
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: skip.length == names.length ? null : () { Navigator.pop(c); },
                  child: Text(skip.isEmpty ? 'Back up every folder' : 'Back up ${names.length - skip.length} of ${names.length} folders'),
                ),
              ),
            ),
          ]),
        ),
      ),
    ),
  );
  if (skip.length == names.length && names.isNotEmpty) return; // nothing ticked: keep the old choice
  b.skip = skip;
  await b.saveSettings();
}
