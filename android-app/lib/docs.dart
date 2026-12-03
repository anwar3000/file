import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'backup.dart';
import 'uploads.dart';

/// Phone Documents & Download → Pi Cloud (backup only):
///   <backup drive>/Phone Backup/<phone name>/Documents/…   and   …/Download/…
/// New files are uploaded, changed files replace the server copy (the old one is kept 30 days in
/// .picloud-versions). Files deleted on the phone are NOT deleted in Pi Cloud: they are listed for you
/// to delete there too (after confirming) or keep.
class DocsBackup extends ChangeNotifier {
  static final DocsBackup I = DocsBackup._();
  static const _ch = MethodChannel('picloud/bg');
  static const root = '/storage/emulated/0';
  static const folders = ['Documents', 'Download'];

  DocsBackup._() { _load(); }

  final Map<String, bool> enabled = {'Documents': true, 'Download': true};
  bool access = false;
  bool running = false;
  bool _stop = false;
  String status = '';
  String current = '';
  int total = 0, uploaded = 0, skipped = 0, failed = 0, bytes = 0;
  DateTime? lastRun;
  String base = ''; // "<drive>/Phone Backup/<phone>" the record belongs to
  Map<String, List<int>> files = {}; // "Documents/a/b.pdf" -> [size, mtime seconds] as on the server
  List<String> gone = []; // deleted on the phone, still in Pi Cloud: waiting for your decision

  Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/docs_backup.json');

  Future<void> _load() async {
    try {
      final j = jsonDecode(await (await _file()).readAsString());
      base = j['base'] ?? '';
      files = (j['files'] as Map).map((k, v) => MapEntry(k as String, (v as List).cast<int>()));
      gone = ((j['gone'] as List?) ?? []).cast<String>();
      (j['enabled'] as Map?)?.forEach((k, v) => enabled[k] = v == true);
      if (j['last'] != null) lastRun = DateTime.fromMillisecondsSinceEpoch(j['last']);
    } catch (_) {}
    await checkAccess();
  }

  Future<void> _save() async {
    try {
      await (await _file()).writeAsString(jsonEncode({
        'base': base, 'files': files, 'gone': gone, 'enabled': enabled, 'last': lastRun?.millisecondsSinceEpoch,
      }));
    } catch (_) {}
  }

  Future<void> setEnabled(String f, bool v) async { enabled[f] = v; notifyListeners(); await _save(); }

  Future<void> checkAccess() async {
    if (!Platform.isAndroid) return;
    try { access = await _ch.invokeMethod<bool>('filesOk') ?? false; } catch (_) { access = false; }
    notifyListeners();
  }

  Future<void> askAccess() async { try { await _ch.invokeMethod('askFiles'); } catch (_) {} }

  void stop() => _stop = true;
  void _set(String s) { status = s; notifyListeners(); }

  Future<void> run() async {
    if (running) return;
    await checkAccess();
    if (!access) return _set('Allow “All files access” first.');
    final b = BackupService.I;
    if (!await b.networkOk()) return _set('Waiting for Wi-Fi (Wi-Fi only is on in backup settings).');
    final drive = await b.targetDrive();
    if (drive == null) return _set('No drive available on the server.');
    final newBase = '$drive/Phone Backup/${b.phoneName.replaceAll('/', '-')}';
    if (newBase != base) { base = newBase; files = {}; gone = []; } // other drive / phone name: start a fresh record
    running = true;
    _stop = false;
    var began = false; // a progress notification was started (end it exactly once)
    total = uploaded = skipped = failed = bytes = 0;
    _set('Looking for files…');
    try {
      // 1) what is on the phone now
      final now = <String, (File, int, int)>{};
      for (final f in folders.where((f) => enabled[f] == true)) {
        final d = Directory('$root/$f');
        if (!await d.exists()) continue;
        await for (final e in d.list(recursive: true, followLinks: false).handleError((_) {})) {
          if (e is! File) continue;
          final rel = e.path.substring(root.length + 1);
          if (rel.split('/').any((p) => p.startsWith('.'))) continue; // hidden / unfinished downloads (.pending-…)
          try {
            final st = await e.stat();
            now[rel] = (e, st.size, st.modified.millisecondsSinceEpoch ~/ 1000);
          } catch (_) {}
        }
      }
      // 2) deleted on the phone since the last backup -> wait for your decision (never deleted automatically)
      for (final rel in files.keys) {
        final top = rel.split('/').first;
        if (enabled[top] == true && !now.containsKey(rel) && !gone.contains(rel)) gone.add(rel);
      }
      gone.removeWhere((r) => now.containsKey(r)); // came back
      // 3) new or changed
      final todo = now.entries.where((e) {
        final had = files[e.key];
        return had == null || had[0] != e.value.$2 || had[1] != e.value.$3;
      }).toList();
      total = todo.length;
      if (todo.isEmpty) {
        lastRun = DateTime.now();
        await _save();
        return _set(gone.isEmpty ? 'Everything is backed up ✓' : 'Everything is backed up ✓ · ${gone.length} deleted on the phone — see below');
      }
      Transfer.I.begin('Backing up documents');
      began = true;
      Transfer.I.stopAction = () async => stop();
      String? halt;
      Future<void> worker() async {
        while (todo.isNotEmpty && !_stop && halt == null) {
          final e = todo.removeAt(0);
          final rel = e.key;
          final (file, size, mtime) = e.value;
          current = rel;
          _set('Backing up ${uploaded + skipped + failed + 1} of $total');
          var last = 0;
          final dir = rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
          try {
            await Api.I.upload(file, '$base/$dir', name: rel.split('/').last, replace: true, mtime: mtime,
                id: Api.hashId('docs|$base|$rel|$size|$mtime'), cancelled: () => _stop || halt != null,
                onProgress: (s, t) {
                  Transfer.I.addBytes(s - last > 0 ? s - last : 0);
                  last = s;
                  Transfer.I.label = 'Backing up $rel';
                });
            files[rel] = [size, mtime];
            uploaded++;
            bytes += size;
            if (uploaded % 10 == 0) await _save();
          } on ApiError catch (e) {
            if (e.status == -1) return;
            if (e.status == 401) { halt = 'Signed out — please sign in again.'; return; }
            if (e.status == 0) { halt = 'Connection lost. Run it again to continue.'; return; }
            failed++;
          } catch (_) {
            failed++; // e.g. a file the phone won't let us read
          }
          notifyListeners();
        }
      }
      await Future.wait(List.generate(Api.I.usingLocal ? 2 : 3, (_) => worker()));
      if (halt != null) {
        _set(halt!);
      } else if (_stop) {
        _set('Stopped. ${total - uploaded - failed} left.');
      } else {
        lastRun = DateTime.now();
        _set('✓ $uploaded backed up (${fmtSize(bytes)})${failed > 0 ? ' · $failed failed' : ''}'
            '${gone.isNotEmpty ? ' · ${gone.length} deleted on the phone — see below' : ''}');
      }
    } catch (e) {
      _set('Backup error: $e');
    } finally {
      if (began) { Transfer.I.stopAction = null; Transfer.I.end(); }
      running = false;
      current = '';
      await _save();
      notifyListeners();
    }
  }

  /// Files deleted on the phone: delete their Pi Cloud copies too, or keep them there (forget them here).
  Future<int> resolve(List<String> rels, {required bool deleteInCloud}) async {
    if (deleteInCloud && rels.isNotEmpty) {
      await Api.I.post('delete', {'paths': rels.map((r) => '$base/$r').toList()});
    }
    for (final r in rels) { files.remove(r); gone.remove(r); }
    await _save();
    notifyListeners();
    return rels.length;
  }
}

/// Card in backup settings.
class DocsCard extends StatefulWidget {
  const DocsCard({super.key});
  @override
  State<DocsCard> createState() => _DocsCardState();
}

class _DocsCardState extends State<DocsCard> with WidgetsBindingObserver {
  final d = DocsBackup.I;
  final sel = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    d.checkAccess();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // back from Android settings: was access given?
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) d.checkAccess(); }

  Future<void> _decide(bool delete) async {
    final list = sel.isEmpty ? d.gone.toList() : sel.toList();
    if (delete) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.delete_forever_rounded, color: Colors.red, size: 36),
          title: Text('Delete ${list.length} from Pi Cloud?'),
          content: const Text('You deleted these on the phone. Their backup copies in Pi Cloud will be deleted too.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      final n = await d.resolve(list, deleteInCloud: delete);
      sel.clear();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(delete ? '$n deleted from Pi Cloud' : '$n kept in Pi Cloud')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(color: Colors.blue.withOpacity(.15), borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.description_rounded, color: Colors.blue),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Documents & Downloads', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  Text('Backup to Pi Cloud · Phone Backup / <phone>', style: TextStyle(color: Colors.grey, fontSize: 12)),
                ]),
              ),
            ]),
            const SizedBox(height: 8),
            if (!d.access) ...[
              const Text('Android only lets Pi Cloud read these folders with “All files access”. Tap below, then switch on “Allow access to manage all files”.',
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(onPressed: d.askAccess, icon: const Icon(Icons.folder_open_rounded), label: const Text('Allow file access')),
            ] else ...[
              for (final f in DocsBackup.folders)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: d.enabled[f] == true,
                  onChanged: d.running ? null : (v) => d.setEnabled(f, v == true),
                  title: Text(f),
                ),
              if (d.running) ...[
                LinearProgressIndicator(value: d.total > 0 ? (d.uploaded + d.failed) / d.total : null, minHeight: 6, borderRadius: BorderRadius.circular(4)),
                const SizedBox(height: 6),
                Text(d.status),
                if (d.current.isNotEmpty) Text(d.current, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ] else if (d.status.isNotEmpty)
                Text(d.status),
              if (!d.running && d.lastRun != null)
                Text('Last backup: ${d.lastRun.toString().substring(0, 16)}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: d.running
                    ? OutlinedButton.icon(onPressed: d.stop, icon: const Icon(Icons.stop), label: const Text('Stop'))
                    : FilledButton.icon(onPressed: d.run, icon: const Icon(Icons.backup_rounded), label: const Text('Back up documents now')),
              ),
              if (d.gone.isNotEmpty && !d.running) ...[
                const Divider(height: 24),
                Row(children: [
                  const Icon(Icons.phonelink_erase_rounded, color: Colors.red, size: 20),
                  const SizedBox(width: 6),
                  Expanded(child: Text('Deleted on this phone (${d.gone.length})', style: const TextStyle(fontWeight: FontWeight.w700))),
                ]),
                const Text('Still in Pi Cloud. Tick some, or decide for all.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                for (final r in d.gone.take(50))
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: sel.contains(r),
                    onChanged: (v) => setState(() => v == true ? sel.add(r) : sel.remove(r)),
                    title: Text(r.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(r, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
                  ),
                if (d.gone.length > 50) Text('… and ${d.gone.length - 50} more', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: Colors.red),
                    onPressed: () => _decide(true),
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: Text('Delete from Pi Cloud too (${sel.isEmpty ? d.gone.length : sel.length})'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _decide(false),
                    icon: const Icon(Icons.inventory_2_outlined),
                    label: Text('Keep in Pi Cloud (${sel.isEmpty ? d.gone.length : sel.length})'),
                  ),
                ]),
              ],
            ],
          ]),
        ),
      ),
    );
  }
}
