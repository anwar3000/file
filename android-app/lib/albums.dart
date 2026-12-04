import 'package:flutter/material.dart';

import 'api.dart';
import 'netimg.dart';
import 'photos.dart';
import 'sharefiles.dart';
import 'theme.dart';

/// Albums: named collections that point at photos/videos (nothing is copied, no extra space).
class Albums {
  static Future<List<Map<String, dynamic>>> list() async =>
      ((await Api.I.get('albums'))['albums'] as List).cast<Map<String, dynamic>>();

  /// "Add to album" sheet: pick an album or create a new one.
  static Future<void> addTo(BuildContext context, List<String> paths) async {
    if (paths.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    List<Map<String, dynamic>> albums = [];
    try { albums = await list(); } catch (_) {}
    if (!context.mounted) return;
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Add ${paths.length} item${paths.length == 1 ? '' : 's'} to album', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            ListTile(
              leading: Container(width: 48, height: 48, decoration: BoxDecoration(gradient: const LinearGradient(colors: [Brand.gold, Brand.orange]), borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.add_rounded, color: Colors.white)),
              title: const Text('New album', style: TextStyle(fontWeight: FontWeight.w600)),
              onTap: () => Navigator.pop(c, '+new'),
            ),
            for (final a in albums.where((a) => a['auto'] != true))
              ListTile(
                leading: _Cover(a, size: 48),
                title: Text(a['name']),
                subtitle: Text('${a['count']} items'),
                onTap: () => Navigator.pop(c, a['id']),
              ),
          ]),
        ),
      ),
    );
    if (pick == null || !context.mounted) return;
    try {
      if (pick == '+new') {
        final name = await askName(context, 'New album', '');
        if (name == null) return;
        await Api.I.post('album_create', {'name': name, 'paths': paths});
        messenger.showSnackBar(SnackBar(content: Text('Album "$name" created with ${paths.length} item(s)')));
      } else {
        final j = await Api.I.post('album_add', {'id': pick, 'paths': paths});
        final name = albums.firstWhere((a) => a['id'] == pick)['name'];
        messenger.showSnackBar(SnackBar(content: Text('${j['added']} added to "$name"')));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  static Future<String?> askName(BuildContext context, String title, String value) {
    final c = TextEditingController(text: value);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'e.g. Family trip, Car, Site photos'),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim().isEmpty ? null : v.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim().isEmpty ? null : c.text.trim()), child: const Text('Save')),
        ],
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  final Map a;
  final double size;
  const _Cover(this.a, {this.size = 48});
  @override
  Widget build(BuildContext context) {
    final g = Brand.gradientFor(a['name'] ?? '');
    final ph = Container(width: size, height: size, decoration: BoxDecoration(gradient: LinearGradient(colors: g), borderRadius: BorderRadius.circular(12)),
        child: Icon(Icons.photo_album_rounded, color: Colors.white, size: size * 0.5));
    if (a['cover'] == null) return ph;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: RetryImage(Api.I.url(a['cover']), width: size, height: size, cacheWidth: 400, fallback: () => ph),
    );
  }
}

/// Grid of albums (shown in the Photos tab).
class AlbumsGrid extends StatefulWidget {
  const AlbumsGrid({super.key});
  @override
  State<AlbumsGrid> createState() => AlbumsGridState();
}

class AlbumsGridState extends State<AlbumsGrid> {
  List<Map<String, dynamic>>? albums;
  int hidden = 0;
  String? error;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    try {
      final j = await Api.I.get('albums');
      if (mounted) setState(() { albums = (j['albums'] as List).cast<Map<String, dynamic>>(); hidden = (j['hiddenCount'] as num?)?.toInt() ?? 0; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> _new() async {
    final n = await Albums.askName(context, 'New album', '');
    if (n == null) return;
    try { await Api.I.post('album_create', {'name': n}); reload(); } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) return Padding(padding: const EdgeInsets.all(24), child: Text(error!));
    if (albums == null) return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
    final cards = <Widget>[
      InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: _new,
        child: Container(
          decoration: BoxDecoration(border: Border.all(color: Brand.gold, width: 2), borderRadius: BorderRadius.circular(18)),
          child: const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.add_photo_alternate_rounded, color: Brand.gold, size: 40),
            SizedBox(height: 6),
            Text('New album', style: TextStyle(fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
      for (final a in albums!)
        InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => AlbumScreen(id: a['id'], name: a['name']))).then((_) => reload()),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: LayoutBuilder(builder: (_, c) => Stack(children: [
              _Cover(a, size: c.maxWidth),
              if (a['auto'] == true)
                Positioned(
                  left: 8, bottom: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(color: Colors.black.withOpacity(.55), borderRadius: BorderRadius.circular(10)),
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.phone_android_rounded, size: 12, color: Colors.white),
                      SizedBox(width: 3),
                      Text('From phone', style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
            ]))),
            const SizedBox(height: 6),
            Text(a['name'], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('${a['count']} items', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          ]),
        ),
    ];
    void arrange() => Navigator.push(context, MaterialPageRoute(builder: (_) => const ArrangeAlbumsScreen())).then((_) => reload());
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text('${albums!.length} albums', style: TextStyle(color: Theme.of(context).hintColor)),
          if (hidden > 0)
            TextButton.icon(onPressed: arrange, icon: const Icon(Icons.visibility_off_rounded, size: 16), label: Text('$hidden hidden')),
          const Spacer(),
          FilledButton.tonalIcon(onPressed: arrange, icon: const Icon(Icons.swap_vert_rounded, size: 18), label: const Text('Arrange & hide')),
        ]),
        const SizedBox(height: 10),
        GridView.count(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisCount: (MediaQuery.sizeOf(context).width / 190).floor().clamp(2, 6),
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 0.78,
        children: cards,
      ),
      ]),
    );
  }
}

/// One album: its photos/videos, select to remove/share, rename or delete the album.
class AlbumScreen extends StatefulWidget {
  final String id, name;
  const AlbumScreen({super.key, required this.id, required this.name});
  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  late String name = widget.name;
  List<CloudItem> items = [];
  bool loading = true;
  final sel = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await Api.I.get('album_items', {'id': widget.id});
      items = (j['items'] as List).map((e) => CloudItem.fromJson(e)).toList();
      name = j['album']['name'];
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => loading = false);
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<bool> _confirm(String t, String b, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(t), content: Text(b), actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ]),
      ) ==
      true;

  /// Move the selected photos to another album.
  /// Into a phone album ("From phone"): the files move into that album's folder (same drive, phone and month).
  /// Into one of your own albums: they're added there (and taken out of this one if it's yours too).
  Future<void> _moveSelected() async {
    List<Map<String, dynamic>> albums = [];
    try { albums = await Albums.list(); } catch (_) {}
    if (!mounted) return;
    final others = albums.where((a) => a['id'] != widget.id).toList();
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.75),
          child: ListView(shrinkWrap: true, children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Move ${sel.length} to album', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            ListTile(
              leading: Container(width: 48, height: 48, decoration: BoxDecoration(gradient: const LinearGradient(colors: [Brand.gold, Brand.orange]), borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.add_rounded, color: Colors.white)),
              title: const Text('New album', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(_auto ? 'A new phone album folder' : 'A new album of your own'),
              onTap: () => Navigator.pop(c, '+new'),
            ),
            for (final a in others)
              ListTile(
                leading: _Cover(a, size: 48),
                title: Text(a['name']),
                subtitle: Text('${a['count']} items${a['auto'] == true ? ' · from phone (moves the files)' : ''}'),
                onTap: () => Navigator.pop(c, a['id']),
              ),
          ]),
        ),
      ),
    );
    if (pick == null || !mounted) return;
    var to = pick;
    var toName = '';
    if (pick == '+new') {
      final ctl = TextEditingController();
      final n = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('New album'),
          content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Album name', border: OutlineInputBorder())),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Create')),
          ],
        ),
      );
      if (n == null || n.isEmpty) return;
      to = _auto ? 'newauto:$n' : 'new:$n';
      toName = n;
    } else {
      toName = others.firstWhere((a) => a['id'] == pick)['name'];
    }
    final filesMove = to.startsWith('auto-') || to.startsWith('newauto:');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Move ${sel.length} to “$toName”?'),
        content: Text(filesMove
            ? 'The files move into the “$toName” folder of the phone backup (same phone and month). Nothing is copied or deleted.'
            : _auto
                ? 'They are added to “$toName”. The files stay in their phone album folder, so they also stay in “$name”.'
                : 'They move from “$name” to “$toName”. The files themselves stay where they are.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Move')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final j = await Api.I.post('album_move', {'from': widget.id, 'to': to, 'paths': sel.toList()});
      setState(sel.clear);
      _toast('${j['moved']} moved to “$toName”');
      _load();
    } catch (e) { _toast('$e'); }
  }

  Future<void> _removeSelected() async {
    if (!await _confirm('Remove ${sel.length} from album?', 'They are only taken out of "$name". The photos and videos stay in Pi Cloud.', 'Remove')) return;
    try {
      await Api.I.post('album_remove', {'id': widget.id, 'paths': sel.toList()});
      setState(sel.clear);
      _load();
    } catch (e) { _toast('$e'); }
  }

  Future<void> _toTv(List<CloudItem> list) async {
    final vids = list.where((i) => i.kind == 'video').map((i) => i.path).toList();
    if (vids.isEmpty) { _toast('No videos selected — only videos can go to the TV'); return; }
    try {
      final j = await Api.I.tvAdd(vids);
      setState(sel.clear);
      _toast('${j['added']} added to TV (${j['total']} on TV)');
    } catch (e) { _toast('$e'); }
  }

  Future<void> _menu(String v) async {
    if (v == 'tv') return _toTv(items);
    if (v == 'rename') {
      final n = await Albums.askName(context, 'Rename album', name);
      if (n == null) return;
      try { await Api.I.post('album_rename', {'id': widget.id, 'name': n}); setState(() => name = n); } catch (e) { _toast('$e'); }
    } else if (v == 'delete') {
      if (!await _confirm('Delete album "$name"?', 'Only the album is deleted. All its photos and videos stay in Pi Cloud.', 'Delete album')) return;
      try { await Api.I.post('album_delete', {'id': widget.id}); if (mounted) Navigator.pop(context); } catch (e) { _toast('$e'); }
    } else if (v == 'share' && items.isNotEmpty) {
      ShareFiles.share(context, items);
    }
  }

  /// Made automatically from a phone album folder in the backups (follows the folders)
  bool get _auto => widget.id.startsWith('auto-');

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: sel.isEmpty,
      onPopInvokedWithResult: (did, _) { if (!did) setState(sel.clear); },
      child: Scaffold(
        appBar: sel.isNotEmpty
            ? AppBar(
                leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(sel.clear)),
                title: Text('${sel.length} selected'),
                actions: [
                  if (items.any((i) => i.kind == 'video' && sel.contains(i.path)))
                    IconButton(tooltip: 'Add to TV', icon: const Icon(Icons.tv_rounded),
                        onPressed: () => _toTv(items.where((i) => sel.contains(i.path)).toList())),
                  IconButton(tooltip: 'Share', icon: const Icon(Icons.share_rounded),
                      onPressed: () => ShareFiles.share(context, items.where((i) => sel.contains(i.path)).toList())),
                  IconButton(tooltip: 'Move to album', icon: const Icon(Icons.drive_file_move_rounded), onPressed: _moveSelected),
                  IconButton(tooltip: 'Also add to album', icon: const Icon(Icons.library_add_rounded),
                      onPressed: () async { await Albums.addTo(context, sel.toList()); if (mounted) setState(sel.clear); }),
                  if (sel.length == 1 && !_auto)
                    IconButton(tooltip: 'Use as cover', icon: const Icon(Icons.wallpaper_rounded), onPressed: () async {
                      await Api.I.post('album_cover', {'id': widget.id, 'path': sel.first});
                      setState(sel.clear);
                      _toast('Cover updated');
                    }),
                  if (!_auto)
                    IconButton(tooltip: 'Remove from album', icon: const Icon(Icons.playlist_remove_rounded, color: Colors.red), onPressed: _removeSelected),
                ],
              )
            : AppBar(
                title: Text(name),
                actions: [
                  PopupMenuButton<String>(
                    onSelected: _menu,
                    itemBuilder: (_) => [
                      if (items.any((i) => i.kind == 'video')) PopupMenuItem(value: 'tv', child: Text('Add all ${items.where((i) => i.kind == 'video').length} videos to TV')),
                      const PopupMenuItem(value: 'share', child: Text('Share all to an app')),
                      if (!_auto) const PopupMenuItem(value: 'rename', child: Text('Rename album')),
                      if (!_auto) const PopupMenuItem(value: 'delete', child: Text('Delete album', style: TextStyle(color: Colors.red))),
                    ],
                  ),
                ],
              ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : items.isEmpty
                ? const Center(child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('This album is empty.\nIn Photos or Files, long-press photos and choose "Add to album".', textAlign: TextAlign.center)))
                : GridView.builder(
                    cacheExtent: 1600,
                    padding: const EdgeInsets.all(3),
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: Screen.wide(context) ? 150 : 120, mainAxisSpacing: 3, crossAxisSpacing: 3),
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final it = items[i];
                      final s = sel.contains(it.path);
                      return GestureDetector(
                        onTap: () {
                          if (sel.isNotEmpty) { setState(() => s ? sel.remove(it.path) : sel.add(it.path)); return; }
                          Navigator.push(context, MaterialPageRoute(builder: (_) => MediaViewer(items: items, index: i))).then((_) { if (mounted) setState(() {}); });
                        },
                        onLongPress: () => setState(() => sel.add(it.path)),
                        child: Stack(fit: StackFit.expand, children: [
                          Container(color: Theme.of(context).colorScheme.surfaceContainerHighest),
                          if (it.thumb != null)
                            RetryImage(Api.I.url(it.thumb!), cacheWidth: 300, fallback: () => Center(child: FileTypeIcon(name: it.name, type: 'file', kind: it.kind, size: 40))),
                          if (it.kind == 'video') const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white)),
                          if (s) Container(color: Brand.blue.withOpacity(0.35), child: const Center(child: Icon(Icons.check_circle_rounded, color: Colors.white, size: 32))),
                        ]),
                      );
                    },
                  ),
      ),
    );
  }
}


/// Put albums in the order you like (drag, or "Move to top") and hide the ones you don't want to see.
/// Hiding only hides the album tile — its photos are not moved or deleted.
class ArrangeAlbumsScreen extends StatefulWidget {
  const ArrangeAlbumsScreen({super.key});
  @override
  State<ArrangeAlbumsScreen> createState() => _ArrangeAlbumsScreenState();
}

class _ArrangeAlbumsScreenState extends State<ArrangeAlbumsScreen> {
  List<Map<String, dynamic>>? list;
  final hidden = <String>{};
  bool changed = false, saving = false;

  @override
  void initState() {
    super.initState();
    Api.I.get('albums', {'all': '1'}).then((j) {
      final l = (j['albums'] as List).cast<Map<String, dynamic>>();
      if (mounted) setState(() { list = l; hidden.addAll([for (final a in l) if (a['hidden'] == true) '${a['id']}']); });
    }).catchError((e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); });
  }

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      await Api.I.post('album_arrange', {'order': [for (final a in list!) '${a['id']}'], 'hidden': hidden.toList()});
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) { setState(() => saving = false); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
    }
  }

  Future<bool> _leave() async {
    if (!changed) return true;
    final r = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      title: const Text('Save the new order?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, 'drop'), child: const Text('Discard')),
        FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('Save')),
      ],
    ));
    if (r == 'save') { await _save(); return false; }
    return r == 'drop';
  }

  void _move(int from, int to) => setState(() { list!.insert(to, list!.removeAt(from)); changed = true; });

  @override
  Widget build(BuildContext context) {
    final l = list;
    return PopScope(
      canPop: !changed,
      onPopInvokedWithResult: (did, _) async { if (!did && await _leave() && context.mounted) { changed = false; Navigator.pop(context); } },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Arrange albums'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.icon(
                onPressed: l == null || saving ? null : _save,
                icon: saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_rounded),
                label: const Text('Save'),
              ),
            ),
          ],
        ),
        body: l == null
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: Text('Hold ☰ and drag to reorder — the top ones show first. Tap 👁 to hide an album (its photos stay; you can show it again here).',
                      style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.only(bottom: 40),
                    itemCount: l.length,
                    onReorder: (a, b) => _move(a, b > a ? b - 1 : b),
                    itemBuilder: (_, i) {
                      final a = l[i];
                      final id = '${a['id']}';
                      final off = hidden.contains(id);
                      return Opacity(
                        key: ValueKey(id),
                        opacity: off ? .45 : 1,
                        child: ListTile(
                          leading: ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(width: 52, height: 52, child: _Cover(a, size: 52))),
                          title: Text('${a['name']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w600, decoration: off ? TextDecoration.lineThrough : null)),
                          subtitle: Text('${a['count']} items${a['auto'] == true ? ' · from phone' : ''}${off ? ' · hidden' : ''}'),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              tooltip: off ? 'Show' : 'Hide',
                              icon: Icon(off ? Icons.visibility_off_rounded : Icons.visibility_rounded, color: off ? Colors.grey : Brand.gold),
                              onPressed: () => setState(() { off ? hidden.remove(id) : hidden.add(id); changed = true; }),
                            ),
                            PopupMenuButton<String>(
                              onSelected: (v) => _move(i, v == 'top' ? 0 : l.length - 1),
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 'top', child: Text('Move to top')),
                                PopupMenuItem(value: 'end', child: Text('Move to bottom')),
                              ],
                            ),
                            ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded))),
                          ]),
                        ),
                      );
                    },
                  ),
                ),
              ]),
      ),
    );
  }
}
