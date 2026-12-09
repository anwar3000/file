import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'backup.dart';
import 'main.dart' show FolderPicker;
import 'theme.dart';
import 'uploads.dart';

/// Upload: a default place (the folder used last), change it if needed, then Files / Photos / Videos.
class UpPlaces {
  static Future<List<String>> recent() async => (await SharedPreferences.getInstance()).getStringList('up_recent') ?? const [];
  static Future<void> remember(String p) async {
    final sp = await SharedPreferences.getInstance();
    final l = [p, ...(sp.getStringList('up_recent') ?? const <String>[]).where((x) => x != p)].take(6).toList();
    await sp.setStringList('up_recent', l);
  }
  /// last used folder · else the folder open now · else <photo backup drive>/Uploads
  static Future<String> byDefault([String current = '']) async {
    final r = await recent();
    if (r.isNotEmpty) return r.first;
    if (current.isNotEmpty) return current;
    final d = await BackupService.I.targetDrive();
    return d == null ? '' : '$d/Uploads';
  }
}

/// pick and upload one kind ('file' | 'photo' | 'video') into dest; then open that folder
Future<void> uploadKind(BuildContext context, String kind, String dest, void Function(String path) open) async {
  if (dest.isEmpty) return;
  List<UpItem> jobs = [];
  if (kind == 'file') {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (r == null) return;
    jobs = [for (final f in r.files.where((f) => f.path != null)) UpItem(File(f.path!), f.name, dest)];
  } else {
    if (!context.mounted) return;
    final picked = await Navigator.push<List>(context, MaterialPageRoute(builder: (_) => MediaPicker(
          title: kind == 'video' ? 'Choose videos' : 'Choose photos',
          type: kind == 'video' ? RequestType.video : RequestType.image,
          isOnCloud: BackupService.I.isDone,
        )));
    if (picked == null || picked.isEmpty) return;
    jobs = await itemsFromAssets(picked.cast<AssetEntity>(), (_) => dest);
  }
  if (jobs.isEmpty) return;
  // the folder may be new (e.g. BIG1/Uploads)
  final cut = dest.lastIndexOf('/');
  if (cut > 0) { try { await Api.I.post('mkdir', {'path': dest.substring(0, cut), 'name': dest.substring(cut + 1)}); } catch (_) {} }
  await UpPlaces.remember(dest);
  UploadCenter.I.addFiles(jobs);
  open(dest);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Uploading ${jobs.length} to /$dest — see the upload bar')));
  }
}

/// the Upload sheet (side menu "Upload file", home "change")
Future<void> showUploadSheet(BuildContext context, {String current = '', String? dest, required void Function(String path) open}) async {
  String to = dest ?? await UpPlaces.byDefault(current);
  final rec = (await UpPlaces.recent()).where((p) => p != to).take(5).toList();
  if (!context.mounted) return;
  final r = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) {
      Widget kind(String k, IconData ic, String t, List<Color> g) => Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => Navigator.pop(c, 'k:$k'),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 16),
                decoration: BoxDecoration(gradient: LinearGradient(colors: g), borderRadius: BorderRadius.circular(16)),
                child: Column(children: [Icon(ic, color: Colors.white, size: 30), const SizedBox(height: 6), Text(t, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))]),
              ),
            ),
          );
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Upload', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
              decoration: BoxDecoration(color: Theme.of(c).colorScheme.surfaceContainerHighest.withOpacity(.6), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                const Icon(Icons.folder_rounded, color: Brand.gold),
                const SizedBox(width: 8),
                Expanded(child: Text(to.isEmpty ? 'Choose a folder' : '/$to', style: const TextStyle(fontWeight: FontWeight.w700))),
                TextButton(onPressed: () => Navigator.pop(c, 'chg'), child: const Text('Change')),
              ]),
            ),
            if (rec.isNotEmpty) ...[
              const Padding(padding: EdgeInsets.fromLTRB(2, 12, 0, 6), child: Text('Last used', style: TextStyle(color: Colors.grey, fontSize: 12.5))),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final p in rec)
                  ActionChip(avatar: const Icon(Icons.history_rounded, size: 16), label: Text(p.split('/').last), tooltip: '/$p', onPressed: () => Navigator.pop(c, 'r:$p')),
              ]),
            ],
            const SizedBox(height: 14),
            Row(children: [
              kind('file', Icons.upload_file_rounded, 'Files', const [Color(0xFF60A5FA), Color(0xFF2563EB)]),
              const SizedBox(width: 10),
              kind('photo', Icons.photo_rounded, 'Photos', const [Color(0xFF34D399), Color(0xFF059669)]),
              const SizedBox(width: 10),
              kind('video', Icons.videocam_rounded, 'Videos', const [Color(0xFFC084FC), Color(0xFF7C3AED)]),
            ]),
          ]),
        ),
      );
    },
  );
  if (r == null || !context.mounted) return;
  if (r == 'chg') {
    final p = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: to, title: 'Upload into…'));
    if (!context.mounted) return;
    return showUploadSheet(context, current: current, dest: (p == null || p.isEmpty) ? to : p, open: open);
  }
  if (r.startsWith('r:')) return showUploadSheet(context, current: current, dest: r.substring(2), open: open);
  if (r.startsWith('k:')) return uploadKind(context, r.substring(2), to, open);
}

/// "Share → Pi Cloud" from the Gallery, the Files app, a browser…: the phone hands the files over,
/// the app asks where they go (the folder used last, or change it) and uploads them.
class ShareIn {
  static const _ch = MethodChannel('picloud/share');
  static BuildContext Function()? _ctx;
  static void Function(String)? _open;
  static bool _busy = false;

  static void start(BuildContext Function() ctx, void Function(String) open) {
    _ctx = ctx; _open = open;
    _ch.setMethodCallHandler((c) async { if (c.method == 'shared') check(); return null; });
    check();
  }

  static Future<void> check() async {
    if (_busy || _ctx == null) return;
    List list;
    try { list = (await _ch.invokeMethod<List>('sharedFiles')) ?? const []; } catch (_) { return; }
    if (list.isEmpty) return;
    _busy = true;
    try {
      final items = list.map((e) => (e as Map).cast<String, dynamic>()).toList();
      final ctx = _ctx!();
      if (ctx.mounted) await _sheet(ctx, items);
    } finally { _busy = false; }
  }

  static Future<void> _sheet(BuildContext context, List<Map<String, dynamic>> items, [String? dest]) async {
    String to = dest ?? await UpPlaces.byDefault();
    final rec = (await UpPlaces.recent()).where((p) => p != to).take(5).toList();
    if (!context.mounted) return;
    final total = items.fold<num>(0, (a, e) => a + ((e['size'] ?? 0) as num));
    final r = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Send ${items.length} ${items.length == 1 ? 'item' : 'items'} to Pi Cloud', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            Text(items.length == 1 ? '${items.first['name']} · ${fmtSize(total)}' : fmtSize(total), style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
              decoration: BoxDecoration(color: Theme.of(c).colorScheme.surfaceContainerHighest.withOpacity(.6), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                const Icon(Icons.folder_rounded, color: Brand.gold),
                const SizedBox(width: 8),
                Expanded(child: Text(to.isEmpty ? 'Choose a folder' : '/$to', style: const TextStyle(fontWeight: FontWeight.w700))),
                TextButton(onPressed: () => Navigator.pop(c, 'chg'), child: const Text('Change')),
              ]),
            ),
            if (rec.isNotEmpty) ...[
              const Padding(padding: EdgeInsets.fromLTRB(2, 12, 0, 6), child: Text('Last used', style: TextStyle(color: Colors.grey, fontSize: 12.5))),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final p in rec) ActionChip(avatar: const Icon(Icons.history_rounded, size: 16), label: Text(p.split('/').last), onPressed: () => Navigator.pop(c, 'r:$p')),
              ]),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: to.isEmpty ? null : () => Navigator.pop(c, 'go'),
                icon: const Icon(Icons.cloud_upload_rounded),
                label: Text('Upload ${items.length == 1 ? 'it' : 'them'} here'),
              ),
            ),
          ]),
        ),
      ),
    );
    if (r == null || !context.mounted) return;
    if (r == 'chg') {
      final p = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: to, title: 'Upload into…'));
      if (!context.mounted) return;
      return _sheet(context, items, (p == null || p.isEmpty) ? to : p);
    }
    if (r.startsWith('r:')) return _sheet(context, items, r.substring(2));
    if (r != 'go') return;
    final cut = to.lastIndexOf('/');
    if (cut > 0) { try { await Api.I.post('mkdir', {'path': to.substring(0, cut), 'name': to.substring(cut + 1)}); } catch (_) {} }
    await UpPlaces.remember(to);
    UploadCenter.I.addFiles([
      for (final e in items)
        UpItem(File('${e['path']}'), '${e['name']}', to, mtime: ((e['mtime'] ?? 0) as num) > 0 ? (e['mtime'] as num).toInt() : null),
    ]);
    _open?.call(to);
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Uploading ${items.length} to /$to — see the upload bar')));
  }
}
