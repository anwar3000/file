import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import 'api.dart';
import 'backup.dart';
import 'theme.dart';

/// Sort photos that were backed up before albums existed:
///   Camera Backup/<phone>/Photos|Videos/YYYY-MM/x   ->   Camera Backup/<phone>/<album>/YYYY-MM/x
/// The phone knows each photo's album; the server is asked first (trial run) which photos it really has.
/// You choose which albums (and which single photos) move, and can rename each album's folder.
class SortAlbumsScreen extends StatefulWidget {
  const SortAlbumsScreen({super.key});
  @override
  State<SortAlbumsScreen> createState() => _SortAlbumsScreenState();
}

class _Entry {
  final AssetEntity a;
  final String name, month, kind;
  bool on = true;
  _Entry(this.a, this.name, this.month, this.kind);
  Map<String, dynamic> json(String to) => {'name': name, 'month': month, 'kind': kind, 'to': to};
}

class _Album {
  final String phoneName; // album name on the phone
  String folder; // folder it goes to on the server (editable)
  bool on = true;
  final List<_Entry> items = [];
  _Album(this.phoneName) : folder = phoneName;
  int get chosen => on ? items.where((e) => e.on).length : 0;
}

class _SortAlbumsScreenState extends State<SortAlbumsScreen> {
  String status = 'Reading your phone’s albums…';
  double? progress;
  bool busy = true;
  String? base; // "<drive>/Camera Backup/<phone>"
  String? drive; // where the old backups are (default: the backup drive)
  final List<_Album> albums = [];
  final Map<String, Future<Uint8List?>> _thumbs = {};

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.hasAccess) return _stopWith('Allow access to Photos & Videos first.');
      final d = drive ?? await BackupService.I.targetDrive();
      if (d == null) return _stopWith('No drive available on the server.');
      drive = d;
      base = '$d/Camera Backup/${BackupService.I.phoneName.replaceAll('/', '-')}';
      final paths = await PhotoManager.getAssetPathList(type: RequestType.common, onlyAll: true);
      if (paths.isEmpty) return _stopWith('No photos on this phone.');
      final all = paths.first;
      final count = await all.assetCountAsync;
      final entries = <_Entry>[];
      final albumOf = <_Entry, String>{};
      for (var page = 0; page * 500 < count; page++) {
        for (final a in await all.getAssetListPaged(page: page, size: 500)) {
          if (a.type != AssetType.image && a.type != AssetType.video) continue;
          final al = BackupService.albumOf(a);
          if (al == null) continue; // phone doesn't say -> stays where it is
          final t = (await a.titleAsync).trim();
          final name = t.isEmpty ? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}' : t;
          final dt = a.createDateTime;
          final e = _Entry(a, name, '${dt.year}-${dt.month.toString().padLeft(2, '0')}', a.type == AssetType.video ? 'Videos' : 'Photos');
          entries.add(e);
          albumOf[e] = al;
        }
        if (mounted) setState(() { progress = count == 0 ? null : (page + 1) * 500 / count / 2; status = 'Reading your phone’s albums… ${entries.length}'; });
      }
      // Trial run: which of these does the server have in the old Photos / Videos folders?
      final byName = <String, _Album>{};
      for (var i = 0; i < entries.length; i += 400) {
        final part = entries.sublist(i, i + 400 > entries.length ? entries.length : i + 400);
        final j = await Api.I.post('sort_albums', {
          'base': base, 'dry': '1',
          'items': [for (final e in part) e.json(albumOf[e]!)],
        }, const Duration(seconds: 90));
        for (final k in (j['foundIdx'] as List? ?? [])) {
          final e = part[(k as num).toInt()];
          byName.putIfAbsent(albumOf[e]!, () => _Album(albumOf[e]!)).items.add(e);
        }
        if (mounted) setState(() { progress = .5 + (i + part.length) / entries.length / 2; status = 'Checking the server… ${i + part.length} of ${entries.length}'; });
      }
      albums
        ..clear()
        ..addAll(byName.values.toList()..sort((a, b) => b.items.length.compareTo(a.items.length)));
      _stopWith(albums.isEmpty ? 'Nothing to sort — your backups are already in album folders ✓' : '');
    } catch (e) {
      _stopWith('Could not check: $e');
    }
  }

  void _stopWith(String s) {
    if (!mounted) return;
    setState(() { busy = false; status = s; progress = null; });
  }

  int get _total => albums.fold(0, (n, a) => n + a.chosen);
  int get _folders => albums.where((a) => a.chosen > 0).map((a) => a.folder.toLowerCase()).toSet().length;

  Future<void> _rename(_Album al) async {
    final ctl = TextEditingController(text: al.folder);
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Folder for “${al.phoneName}”'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Folder name', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          const Text('Tip: give two albums the same name to put them together.', style: TextStyle(fontSize: 12, color: Colors.grey)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    final n = (v ?? '').replaceAll(RegExp(r'[\\/:*?"<>|]'), '-').trim().replaceAll(RegExp(r'^\.+'), '');
    if (n.isNotEmpty && n.toLowerCase() != 'photos' && n.toLowerCase() != 'videos') setState(() => al.folder = n);
  }

  Future<void> _pick(_Album al) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => _AlbumItems(al: al, thumbs: _thumbs)));
    setState(() {});
  }

  Future<void> _go() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Sort into albums?'),
        content: Text('Moves $_total backed-up file${_total == 1 ? '' : 's'} into $_folders album folder${_folders == 1 ? '' : 's'} inside\n/$base\n\n'
            'Nothing is deleted and nothing is uploaded again. Photos you unticked stay where they are.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Move')),
        ],
      ),
    );
    if (ok != true) return;
    final todo = [for (final al in albums) if (al.on) for (final e in al.items) if (e.on) e.json(al.folder)];
    setState(() { busy = true; progress = 0; status = 'Moving…'; });
    var moved = 0, missing = 0;
    try {
      for (var i = 0; i < todo.length; i += 200) {
        final part = todo.sublist(i, i + 200 > todo.length ? todo.length : i + 200);
        final j = await Api.I.post('sort_albums', {'base': base, 'dry': '0', 'items': part}, const Duration(seconds: 120));
        moved += ((j['moved'] ?? 0) as num).toInt() + ((j['already'] ?? 0) as num).toInt();
        missing += ((j['missing'] ?? 0) as num).toInt();
        if (mounted) setState(() { progress = (i + part.length) / todo.length; status = 'Moving… ${i + part.length} of ${todo.length}'; });
      }
      if (!mounted) return;
      albums.removeWhere((al) => al.on && al.items.every((e) => e.on));
      for (final al in albums) { if (al.on) al.items.removeWhere((e) => e.on); }
      _stopWith('✓ Sorted $moved file${moved == 1 ? '' : 's'} into albums${missing > 0 ? ' · $missing no longer found' : ''}');
    } catch (e) {
      _stopWith('Stopped: $e  (already moved files stay sorted — run again to finish)');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sort backups into albums'), actions: [
        if (!busy && Api.I.drives.length > 1)
          PopupMenuButton<String>(
            tooltip: 'Drive with the old backups',
            icon: const Icon(Icons.storage_rounded),
            onSelected: (v) { setState(() { drive = v; busy = true; albums.clear(); status = 'Reading your phone’s albums…'; }); _scan(); },
            itemBuilder: (_) => [
              for (final d in Api.I.drives.where((d) => d.ok))
                CheckedPopupMenuItem(value: d.name, checked: d.name == drive, child: Text(d.name)),
            ],
          ),
      ]),
      body: Column(children: [
        if (base != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('Drive: $drive (tap the disk icon to change). Photos backed up from this phone into Photos / Videos folders, grouped by the album they are in on the phone. '
                'Untick what should stay, tap ✎ to change a folder name, tap an album to pick single photos.',
                style: const TextStyle(fontSize: 13, color: Colors.grey)),
          ),
        if (busy || status.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              if (busy) LinearProgressIndicator(value: progress, minHeight: 6, borderRadius: BorderRadius.circular(4)),
              if (busy) const SizedBox(height: 8),
              Text(status, textAlign: TextAlign.center),
            ]),
          ),
        Expanded(
          child: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
            for (final al in albums)
              ListTile(
                enabled: !busy,
                leading: Checkbox(value: al.on, onChanged: busy ? null : (v) => setState(() => al.on = v ?? false)),
                title: Text(al.phoneName, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${al.on ? al.items.where((e) => e.on).length : 0} of ${al.items.length} → /${al.folder}/YYYY-MM',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: IconButton(tooltip: 'Change folder name', icon: const Icon(Icons.edit_rounded), onPressed: busy ? null : () => _rename(al)),
                onTap: busy ? null : () => _pick(al),
              ),
          ]),
        ),
      ]),
      floatingActionButton: !busy && _total > 0
          ? FloatingActionButton.extended(
              onPressed: _go,
              backgroundColor: Brand.gold,
              foregroundColor: Colors.black,
              icon: const Icon(Icons.drive_file_move_rounded),
              label: Text('Move $_total'),
            )
          : null,
    );
  }
}

/// One album's photos: untick the ones that should stay where they are.
class _AlbumItems extends StatefulWidget {
  final _Album al;
  final Map<String, Future<Uint8List?>> thumbs;
  const _AlbumItems({required this.al, required this.thumbs});
  @override
  State<_AlbumItems> createState() => _AlbumItemsState();
}

class _AlbumItemsState extends State<_AlbumItems> {
  @override
  Widget build(BuildContext context) {
    final al = widget.al;
    final n = al.items.where((e) => e.on).length;
    return Scaffold(
      appBar: AppBar(
        title: Text('${al.phoneName} · $n of ${al.items.length}'),
        actions: [
          TextButton(
            onPressed: () => setState(() { final all = n < al.items.length; for (final e in al.items) { e.on = all; } }),
            child: Text(n < al.items.length ? 'Select all' : 'Select none'),
          ),
        ],
      ),
      body: GridView.builder(
        padding: const EdgeInsets.all(4),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 120, mainAxisSpacing: 4, crossAxisSpacing: 4),
        itemCount: al.items.length,
        itemBuilder: (_, i) {
          final e = al.items[i];
          return GestureDetector(
            onTap: () => setState(() => e.on = !e.on),
            child: Stack(fit: StackFit.expand, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: FutureBuilder<Uint8List?>(
                  future: widget.thumbs[e.a.id] ??= e.a.thumbnailDataWithSize(const ThumbnailSize(240, 240)),
                  builder: (_, s) => s.data == null
                      ? Container(color: Colors.grey.withOpacity(.2))
                      : Opacity(opacity: e.on ? 1 : .35, child: Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true)),
                ),
              ),
              if (e.a.type == AssetType.video) const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white70)),
              Positioned(
                top: 4, right: 4,
                child: Icon(e.on ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    color: e.on ? Brand.gold : Colors.white, shadows: const [Shadow(blurRadius: 4)]),
              ),
            ]),
          );
        },
      ),
    );
  }
}
