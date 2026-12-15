import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

import 'safdrive.dart';
import 'api.dart';
import 'docs.dart';
import 'fileinfo.dart' show showLocalInfo;
import 'drivebrowser.dart' show DriveBrowser;
import 'main.dart' show FolderPicker;
import 'theme.dart';
import 'uploads.dart';

/// A storage on the phone: internal storage, or a USB drive / SD card plugged in (found automatically).
class PhoneVol {
  final String name, path;
  final bool removable, primary, readOnly;
  final int free, total;
  /// the phone shows this drive only to its own Files app (apps can not read the folder)
  final bool hidden;
  final String uuid;
  PhoneVol(this.name, this.path, this.removable, this.primary, this.readOnly, this.free, this.total, {this.hidden = false, this.uuid = ''});

  /// open it in the phone's own Files app (from there: select → Share → Pi Cloud)
  static Future<bool> openInFiles(String uuid) async {
    try { return await _ch.invokeMethod<bool>('openInFiles', {'uuid': uuid}) ?? false; } catch (_) { return false; }
  }

  static const _ch = MethodChannel('picloud/bg');
  static Future<List<PhoneVol>> list() async {
    if (!Platform.isAndroid) return [];
    try {
      final r = ((await _ch.invokeMethod<List>('volumes')) ?? []).cast<Map>();
      return [
        for (final m in r)
          PhoneVol('${m['name']}', '${m['path']}', m['removable'] == true, m['primary'] == true, m['readOnly'] == true,
              (m['free'] as num).toInt(), (m['total'] as num).toInt(), hidden: m['hidden'] == true, uuid: '${m['uuid'] ?? ''}')
      ];
    } catch (_) {
      return [];
    }
  }
}

const _imgExt = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'bmp'];
String _ext(String p) => p.contains('.') ? p.split('.').last.toLowerCase() : '';
String _base(String p) => p.split('/').last;

/// File manager for a phone storage (USB drive, SD card or the phone itself).
/// Needs "All files access" (asked here if missing).
class LocalDriveScreen extends StatefulWidget {
  final String name, root;
  final bool embedded; // shown as the "Files" tab of the drive view
  const LocalDriveScreen({super.key, required this.name, required this.root, this.embedded = false});
  @override
  State<LocalDriveScreen> createState() => _LocalDriveScreenState();
}

class _LocalDriveScreenState extends State<LocalDriveScreen> with WidgetsBindingObserver {
  late String dir = widget.root;
  List<FileSystemEntity> items = [];
  final Map<String, FileStat> stats = {};
  final sel = <String>{};
  bool loading = true;
  String? error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) { DocsBackup.I.checkAccess().then((_) => _load()); }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      final list = await Directory(dir).list(followLinks: false).where((e) => !_base(e.path).startsWith('.')).toList();
      list.sort((a, b) {
        final da = a is Directory, db = b is Directory;
        if (da != db) return da ? -1 : 1;
        return _base(a.path).toLowerCase().compareTo(_base(b.path).toLowerCase());
      });
      stats.clear();
      for (final e in list) {
        try { stats[e.path] = await e.stat(); } catch (_) {}
      }
      if (!mounted) return;
      setState(() { items = list; error = null; loading = false; sel.clear(); });
    } catch (e) {
      if (!mounted) return;
      await DocsBackup.I.checkAccess();
      setState(() {
        loading = false;
        items = [];
        error = !DocsBackup.I.access ? 'access' : widget.root.startsWith('/mnt/media_rw/') ? 'hidden' : !Directory(widget.root).existsSync() ? 'gone' : '$e';
      });
    }
  }

  void _open(FileSystemEntity e) {
    if (sel.isNotEmpty) { setState(() => sel.contains(e.path) ? sel.remove(e.path) : sel.add(e.path)); return; }
    if (e is Directory) { dir = e.path; _load(); return; }
    Saf.realPath(e.path).then(OpenFilex.open).catchError((x) => _toast('$x'));
  }

  bool get _atRoot => dir == widget.root;
  void _up() { if (sel.isNotEmpty) { setState(sel.clear); return; } dir = Directory(dir).parent.path; _load(); }

  Future<String?> _ask(String title, String label, [String initial = '']) async {
    final ctl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: TextField(controller: ctl, autofocus: true, decoration: InputDecoration(labelText: label, border: const OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<void> _newFolder() async {
    final n = await _ask('New folder', 'Name');
    if (n == null || n.isEmpty) return;
    try { await Directory('$dir/$n').create(); _load(); } catch (e) { _toast('$e'); }
  }

  Future<void> _rename() async {
    final p = sel.first;
    final n = await _ask('Rename', 'New name', _base(p));
    if (n == null || n.isEmpty || n == _base(p)) return;
    final t = '${File(p).parent.path}/$n';
    if (FileSystemEntity.typeSync(t) != FileSystemEntityType.notFound) return _toast('“$n” already exists');
    try {
      await (FileSystemEntity.isDirectorySync(p) ? Directory(p).rename(t) : File(p).rename(t));
      _load();
    } catch (e) { _toast('$e'); }
  }

  Future<void> _delete() async {
    final what = sel.length == 1 ? '“${_base(sel.first)}”' : '${sel.length} items';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.delete_forever_rounded, color: Colors.red, size: 36),
        title: Text('Delete $what?'),
        content: Text('Deletes it from ${widget.name}. Folders are deleted with everything inside. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    var n = 0;
    await Transfer.track('Deleting…', () async {
      for (final p in sel.toList()) {
        try {
          if (FileSystemEntity.isDirectorySync(p)) { await Directory(p).delete(recursive: true); } else { await File(p).delete(); }
          n++;
        } catch (_) {}
      }
    });
    _toast('$n deleted');
    _load();
  }

  /// Copy or move the selection to another folder on any phone storage.
  Future<void> _copyMove(bool move) async {
    final dest = await showDialog<String>(context: context, builder: (_) => LocalFolderPicker(title: move ? 'Move to' : 'Copy to', start: dir));
    if (dest == null) return;
    final list = sel.toList();
    var n = 0, failed = 0;
    await Transfer.track(move ? 'Moving ${list.length} item(s)…' : 'Copying ${list.length} item(s)…', () async {
      Future<void> copyAny(String src, String dst) async {
        if (FileSystemEntity.isDirectorySync(src)) {
          await Directory(dst).create(recursive: true);
          await for (final e in Directory(src).list(followLinks: false)) { await copyAny(e.path, '$dst/${_base(e.path)}'); }
        } else {
          final f = File(src);
          final len = await f.length();
          Transfer.I.label = '${move ? 'Moving' : 'Copying'} ${_base(src)}';
          await copyAnyFile(src, dst);
          Transfer.I.addBytes(len);
          try { await File(dst).setLastModified(await f.lastModified()); } catch (_) {}
        }
      }
      for (final p in list) {
        var t = '$dest/${_base(p)}';
        if (t == p || dest.startsWith('$p/')) { failed++; continue; }
        var k = 1;
        while (FileSystemEntity.typeSync(t) != FileSystemEntityType.notFound) {
          final b = _base(p), dot = b.lastIndexOf('.');
          t = '$dest/${dot > 0 ? '${b.substring(0, dot)} ($k)${b.substring(dot)}' : '$b ($k)'}';
          k++;
        }
        try {
          if (move) {
            try {
              await (FileSystemEntity.isDirectorySync(p) ? Directory(p).rename(t) : File(p).rename(t)); // same drive: instant
            } catch (_) {
              await copyAny(p, t); // other drive: copy, then remove the original (it was moved)
              if (FileSystemEntity.isDirectorySync(p)) { await Directory(p).delete(recursive: true); } else { await File(p).delete(); }
            }
          } else {
            await copyAny(p, t);
          }
          n++;
        } catch (_) {
          failed++;
        }
      }
    });
    _toast('$n ${move ? 'moved' : 'copied'}${failed > 0 ? ', $failed failed' : ''}');
    _load();
  }

  /// Upload the selection to a Pi Cloud folder (folders keep their structure).
  Future<void> _upload() async {
    final dest = await showDialog<String>(context: context, builder: (_) => const FolderPicker(start: '', title: 'Upload to Pi Cloud folder'));
    if (dest == null || dest.isEmpty) return;
    final up = <UpItem>[];
    for (final p in sel) {
      if (FileSystemEntity.isDirectorySync(p)) {
        final base = _base(p);
        await for (final e in Directory(p).list(recursive: true, followLinks: false)) {
          if (e is! File || _base(e.path).startsWith('.')) continue;
          final rel = e.path.substring(p.length + 1);
          final sub = rel.contains('/') ? '/${rel.substring(0, rel.lastIndexOf('/'))}' : '';
          up.add(UpItem(e, _base(e.path), '$dest/$base$sub', mtime: (await e.lastModified()).millisecondsSinceEpoch ~/ 1000));
        }
      } else {
        final f = File(p);
        up.add(UpItem(f, _base(p), dest, mtime: (await f.lastModified()).millisecondsSinceEpoch ~/ 1000));
      }
    }
    if (up.isEmpty) return _toast('Nothing to upload');
    UploadCenter.I.addFiles(up);
    setState(sel.clear);
    _toast('${up.length} file(s) uploading to /$dest');
  }

  @override
  Widget build(BuildContext context) {
    final rel = dir.length > widget.root.length ? dir.substring(widget.root.length + 1) : '';
    return PopScope(
      canPop: _atRoot && sel.isEmpty,
      onPopInvokedWithResult: (did, _) { if (!did) _up(); },
      child: Scaffold(
        appBar: sel.isNotEmpty
            ? AppBar(
                primary: !widget.embedded,
                leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(sel.clear)),
                title: Text('${sel.length} selected'),
                actions: [
                  IconButton(tooltip: 'Upload to Pi Cloud', icon: const Icon(Icons.cloud_upload_rounded), onPressed: _upload),
                  IconButton(tooltip: 'Copy to…', icon: const Icon(Icons.copy_rounded), onPressed: () => _copyMove(false)),
                  IconButton(tooltip: 'Move to…', icon: const Icon(Icons.drive_file_move_rounded), onPressed: () => _copyMove(true)),
                  if (sel.length == 1 && !FileSystemEntity.isDirectorySync(sel.first))
                    IconButton(tooltip: 'Info', icon: const Icon(Icons.info_outline_rounded), onPressed: () => showLocalInfo(context, sel.first)),
                  if (sel.length == 1) IconButton(tooltip: 'Rename', icon: const Icon(Icons.edit_rounded), onPressed: _rename),
                  IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline_rounded, color: Colors.red), onPressed: _delete),
                ],
              )
            : AppBar(
                primary: !widget.embedded,
                automaticallyImplyLeading: !widget.embedded,
                leading: widget.embedded && !_atRoot ? IconButton(icon: const Icon(Icons.arrow_upward_rounded), tooltip: 'Up', onPressed: _up) : null,
                toolbarHeight: widget.embedded ? 48 : null,
                title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(rel.isEmpty ? widget.name : _base(dir), style: widget.embedded ? const TextStyle(fontSize: 16) : null),
                  if (rel.isNotEmpty) Text('${widget.name} / $rel', style: const TextStyle(fontSize: 12, color: Colors.grey), overflow: TextOverflow.ellipsis),
                ]),
                actions: [
                  IconButton(tooltip: 'Select all', icon: const Icon(Icons.select_all_rounded),
                      onPressed: items.isEmpty ? null : () => setState(() => sel.addAll(items.map((e) => e.path)))),
                  IconButton(tooltip: 'New folder', icon: const Icon(Icons.create_new_folder_rounded), onPressed: _newFolder),
                  IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh_rounded), onPressed: _load),
                ],
              ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : error == 'access'
                ? _msg(Icons.folder_off_rounded, 'Pi Cloud needs “All files access” to show this drive.',
                    FilledButton.icon(onPressed: DocsBackup.I.askAccess, icon: const Icon(Icons.lock_open_rounded), label: const Text('Allow file access')))
                : error == 'hidden'
                    ? HiddenDriveCard(root: widget.root)
                : error == 'gone'
                    ? _msg(Icons.usb_off_rounded, '${widget.name} is not plugged in any more.', null)
                    : error != null
                        ? _msg(Icons.error_outline_rounded, error!, null)
                        : items.isEmpty
                            ? _msg(Icons.folder_open_rounded, 'This folder is empty.', null)
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.builder(
                                  itemCount: items.length,
                                  itemBuilder: (_, i) {
                                    final e = items[i];
                                    final isDir = e is Directory;
                                    final st = stats[e.path];
                                    final on = sel.contains(e.path);
                                    final ext = _ext(e.path);
                                    return ListTile(
                                      selected: on,
                                      leading: SizedBox(
                                        width: 44, height: 44,
                                        child: on
                                            ? const Icon(Icons.check_circle_rounded, color: Brand.gold, size: 30)
                                            : isDir
                                                ? const Icon(Icons.folder_rounded, color: Brand.gold, size: 36)
                                                : _imgExt.contains(ext)
                                                    ? ClipRRect(
                                                        borderRadius: BorderRadius.circular(8),
                                                        child: isSaf(e.path)
                                                            ? SizedBox(width: 48, height: 48, child: SafThumb(e.path, size: 48))
                                                            : Image.file(File(e.path), fit: BoxFit.cover, cacheWidth: 120,
                                                                errorBuilder: (_, __, ___) => const Icon(Icons.image_rounded)))
                                                    : FileTypeIcon(name: _base(e.path), type: 'file', size: 40),
                                      ),
                                      title: Text(_base(e.path), maxLines: 1, overflow: TextOverflow.ellipsis),
                                      subtitle: st == null
                                          ? null
                                          : Text('${isDir ? 'Folder' : fmtSize(st.size)} · ${st.modified.toString().substring(0, 16)}',
                                              style: const TextStyle(fontSize: 12)),
                                      onTap: () => _open(e),
                                      onLongPress: () => setState(() => on ? sel.remove(e.path) : sel.add(e.path)),
                                    );
                                  },
                                ),
                              ),
      ),
    );
  }

  Widget _msg(IconData i, String t, Widget? action) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(i, size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            Text(t, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 14), action],
          ]),
        ),
      );
}

/// Pick a folder on any phone storage (internal, USB drive, SD card).
class LocalFolderPicker extends StatefulWidget {
  final String title, start;
  const LocalFolderPicker({super.key, required this.title, required this.start});
  @override
  State<LocalFolderPicker> createState() => _LocalFolderPickerState();
}

class _LocalFolderPickerState extends State<LocalFolderPicker> {
  List<PhoneVol> vols = [];
  String? at; // null = list of storages
  List<String> dirs = [];

  @override
  void initState() {
    super.initState();
    PhoneVol.list().then((v) { if (mounted) setState(() => vols = v); _go(widget.start); });
  }

  Future<void> _go(String? p) async {
    at = p;
    dirs = [];
    if (p != null) {
      try {
        dirs = (await Directory(p).list(followLinks: false).where((e) => e is Directory && !_base(e.path).startsWith('.')).map((e) => e.path).toList())
          ..sort((a, b) => _base(a).toLowerCase().compareTo(_base(b).toLowerCase()));
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final root = at == null ? null : vols.where((v) => at == v.path || at!.startsWith('${v.path}/')).firstOrNull;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (at != null)
            ListTile(
              dense: true,
              leading: const Icon(Icons.arrow_upward_rounded),
              title: Text(root == null ? at! : '${root.name}${at!.substring(root.path.length)}', maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => _go(root != null && at == root.path ? null : Directory(at!).parent.path),
            ),
          const Divider(height: 1),
          Expanded(
            child: ListView(children: [
              if (at == null)
                for (final v in vols)
                  ListTile(
                    leading: Icon(v.primary ? Icons.smartphone_rounded : Icons.usb_rounded, color: v.primary ? null : Colors.orange),
                    title: Text(v.name),
                    subtitle: Text('${fmtSize(v.free)} free'),
                    onTap: () => _go(v.path),
                  )
              else
                for (final d in dirs)
                  ListTile(dense: true, leading: const Icon(Icons.folder_rounded, color: Brand.gold), title: Text(_base(d)), onTap: () => _go(d)),
            ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: at == null ? null : () => Navigator.pop(context, at), child: const Text('Here')),
      ],
    );
  }
}


/// shown when the phone keeps a USB drive private to its own Files app (Android reports it at /mnt/media_rw/…, unreadable for apps).
/// "Allow Pi Cloud to open this drive" (once per drive) makes it work like any other drive (/saf/<ID>, see safdrive.dart).
class HiddenDriveCard extends StatelessWidget {
  final String root;
  const HiddenDriveCard({super.key, required this.root});

  Future<void> _allow(BuildContext context, String uuid) async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Allow Pi Cloud to open this drive'),
      content: const Text('Android now shows the drive. Do not open any folder: just tap “Use this folder” at the bottom, then “Allow”.\n\n'
          'You only do this once for this drive.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continue')),
      ],
    ));
    if (ok != true) return;
    final r = await Saf.ask(uuid);
    if (!context.mounted || r == null) return;
    if (r == 'sub') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please allow the whole drive: go back to its top level, then “Use this folder”.')));
      return;
    }
    final v = (await PhoneVol.list()).where((x) => x.path == '/saf/$uuid').firstOrNull;
    if (!context.mounted) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => DriveBrowser(name: v?.name ?? 'USB drive', root: '/saf/$uuid')));
  }

  @override
  Widget build(BuildContext context) {
    final uuid = root.split('/').where((x) => x.isNotEmpty).last;
    final cs = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.all(20), children: [
      Icon(Icons.lock_outline_rounded, size: 48, color: cs.primary),
      const SizedBox(height: 10),
      const Text('Allow Pi Cloud to open this drive', textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Text('This phone shows USB drives only to apps you allow. Your files are fine. Allow it once and the drive opens here with all its photos, videos and files.',
          textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
      const SizedBox(height: 18),
      FilledButton.icon(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        onPressed: () => _allow(context, uuid),
        icon: const Icon(Icons.lock_open_rounded), label: const Text('Allow Pi Cloud to open this drive')),
      const SizedBox(height: 10),
      TextButton.icon(
        onPressed: () async {
          final ok = await PhoneVol.openInFiles(uuid);
          if (!ok && context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Open the Files app yourself and pick the USB drive')));
        },
        icon: const Icon(Icons.folder_open_rounded), label: const Text('Or open it in the Files app')),
    ]);
  }
}
