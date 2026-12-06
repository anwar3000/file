import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'main.dart' show FolderPicker;
import 'fileinfo.dart';
import 'albums.dart';
import 'organize.dart';
import 'photonav.dart';
import 'backup.dart';
import 'conn.dart';
import 'netimg.dart';
import 'sharefiles.dart';
import 'videoplayer.dart';
import 'sortalbums.dart';
import 'settings.dart';
import 'viewer360.dart';
import 'theme.dart';
import 'uploads.dart';

/// Photos tab: backup status + one-tap upload + timeline of everything on the cloud.
class PhotosPage extends StatefulWidget {
  const PhotosPage({super.key});
  @override
  State<PhotosPage> createState() => _PhotosPageState();
}

IconData _devIcon(String d) {
  final l = d.toLowerCase();
  if (l.contains('dji') || l.contains('osmo') || l.contains('gopro') || l.contains('insta360') || l.contains('canon') || l.contains('nikon') || l.contains('sony')) return Icons.videocam_rounded;
  if (l == 'unknown') return Icons.help_outline_rounded;
  return Icons.smartphone_rounded;
}

class _PhotosPageState extends State<PhotosPage> {
  final List<CloudItem> items = [];
  int total = 0;
  bool loading = false, allDrives = false;
  String device = '';                    // '' = every phone / camera
  String cat = 'camera';                 // camera · screenshot · received · other · '' (all)
  Map<String, int> cats = {};
  String when = '';                      // '' · month · lastmonth · year · lastyear · custom
  DateTimeRange? range;
  Map<String, int> devices = {};         // phone / camera → number of photos
  String kind = 'image'; // tab: 'image' = Photos, 'video' = Videos, '360' = 360° photos & videos, 'albums' = Albums
  // search: words in any order — folder / album / camera names, dates (aug 2026, 2026-08, last month), photos / videos
  bool searching = false;
  String query = '';
  List places = []; // [[name, count], …] where photos were taken
  Map<String, dynamic>? placeStatus;
  Future<void> _loadPlaces() async {
    try {
      final j = await Api.I.get('places');
      if (mounted) setState(() { places = j['top'] as List; placeStatus = (j['status'] as Map).cast<String, dynamic>(); });
    } catch (_) {}
  }
  final qCtl = TextEditingController();
  Timer? _deb;
  final sel = <String>{};   // long-press selection in the timeline
  String? scope; // e.g. "HDD/Camera Backup"
  String? error;

  @override
  void initState() {
    super.initState();
    _reload();
    _loadPlaces();
    UploadCenter.I.addListener(_onUploads);
    PhotoNav.I.addListener(_onNav);
    PhotoNav.side.addListener(_onSide);
    PhotoNav.I.onFolders = _photoFolders;
    PhotoNav.I.onCat = (k) { cat = k; device = ''; _reload(); };
  }

  void _onSide() { if (mounted) setState(() {}); }

  /// the typed search — not used while something is picked in the Photos browser (the words then only narrow the lists on the left)
  String get _q => PhotoNav.I.any ? '' : query;

  // the Photos browser (left side / Browse sheet) picked a place, date or phone → show only those
  String _navWas = '';
  void _onNav() {
    final k = PhotoNav.I.params().toString();
    if (k == _navWas) return;
    _navWas = k;
    if (kind == 'albums') kind = 'image';
    _reload();
  }

  @override
  void dispose() {
    UploadCenter.I.removeListener(_onUploads);
    PhotoNav.I.removeListener(_onNav);
    PhotoNav.side.removeListener(_onSide);
    PhotoNav.I.onCat = null;
    PhotoNav.I.onFolders = null;
    super.dispose();
  }

  bool _wasRunning = false;
  void _onUploads() {
    final r = UploadCenter.I.running;
    if (_wasRunning && !r) _reload();
    _wasRunning = r;
  }

  Future<void> _reload() async {
    sel.clear();
    if (kind == 'albums' && query.isEmpty) { setState(() {}); return; }
    // "Camera backup" = every phone's backup and every camera import, on every drive; a search looks through everything
    scope = allDrives || _q.isNotEmpty ? '' : '*backups';
    items.clear();
    total = 0;
    await _more(fresh: true);
  }

  int _gen = 0; // a newer search wins over a slower older one
  Future<void> _more({bool fresh = false}) async {
    if (loading && !fresh) return;
    if (fresh) _gen++;
    final g = _gen;
    setState(() { loading = true; error = null; });
    try {
      final nav = PhotoNav.I.params();
      final j = await Api.I.get('media', {
        'path': scope ?? '',
        if (fresh) 'facets': '1',
        'kind': kind == 'albums' ? '' : kind,
        if (_q.isNotEmpty) 'q': _q,
        if (allDrives) 'every': '1',
        if (device.isNotEmpty) 'device': device,
        if (_q.isEmpty) 'cat': cat,
        if (_from != null && !nav.containsKey('from')) 'from': '${_from!.millisecondsSinceEpoch ~/ 1000}',
        if (_to != null && !nav.containsKey('to')) 'to': '${_to!.millisecondsSinceEpoch ~/ 1000}',
        ...nav,
        'offset': '${items.length}',
        'limit': '150',
      }, const Duration(seconds: 90));
      if (g != _gen) return;
      total = (j['total'] as num).toInt();
      items.addAll((j['items'] as List).map((e) => CloudItem.fromJson(e)));
      if (fresh && j['devices'] is Map && device.isEmpty) devices = (j['devices'] as Map).map((k, v) => MapEntry('$k', (v as num).toInt()));
      if (fresh && j['facets'] is Map) PhotoNav.I.setFacets((j['facets'] as Map).cast<String, dynamic>(), j['aka'] is Map ? j['aka'] as Map : null);
      if (fresh && j['cats'] is Map) cats = (j['cats'] as Map).map((k, v) => MapEntry('$k', (v as num).toInt()));
      if (fresh && _q.isEmpty) PhotoNav.I.setCats(cats, cat);
    } on ApiError catch (e) {
      error = e.status == 404 ? 'No backups yet — tap “Back up now”.' : e.message;
    } catch (e) {
      if (g == _gen) error = '$e';
    }
    if (mounted && g == _gen) setState(() => loading = false);
  }

  Future<void> _uploadFromGallery() async {
    final picked = await Navigator.push<List>(context,
        MaterialPageRoute(builder: (_) => MediaPicker(title: 'Upload to cloud', isOnCloud: BackupService.I.isDone)));
    if (picked == null || picked.isEmpty) return;
    final d = await BackupService.I.targetDrive();
    if (d == null) return;
    final jobs = await itemsFromAssets(picked.cast<AssetEntity>(), (a) => BackupService.I.folderFor(d, a));
    UploadCenter.I.addFiles(jobs);
  }

  int get _nFilters => (device.isNotEmpty ? 1 : 0) + (when.isNotEmpty ? 1 : 0) + (allDrives ? 1 : 0);
  String _n(int n) => n >= 1000 ? '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k' : '$n';
  DateTime? get _from {
    final n = DateTime.now();
    switch (when) {
      case 'month': return DateTime(n.year, n.month);
      case 'lastmonth': return DateTime(n.year, n.month - 1);
      case 'year': return DateTime(n.year);
      case 'lastyear': return DateTime(n.year - 1);
      case 'custom': return range?.start;
    }
    return null;
  }
  DateTime? get _to {
    final n = DateTime.now();
    switch (when) {
      case 'lastmonth': return DateTime(n.year, n.month).subtract(const Duration(seconds: 1));
      case 'lastyear': return DateTime(n.year).subtract(const Duration(seconds: 1));
      case 'custom': return range == null ? null : range!.end.add(const Duration(days: 1)).subtract(const Duration(seconds: 1));
    }
    return null;
  }
  String _whenLabel() {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    String d(DateTime x) => '${x.day} ${m[x.month - 1]} ${x.year}';
    final n = DateTime.now();
    switch (when) {
      case 'month': return 'This month';
      case 'lastmonth': return 'Last month';
      case 'year': return '${n.year}';
      case 'lastyear': return '${n.year - 1}';
      case 'custom': return range == null ? 'Dates' : '${d(range!.start)} – ${d(range!.end)}';
    }
    return '';
  }

  /// Filter: taken with (phone / camera), when, where (place), which drives
  Future<void> _filterSheet() async {
    await showModalBottomSheet(context: context, isScrollControlled: true, showDragHandle: true, builder: (c) => StatefulBuilder(builder: (c, ss) {
      void set(void Function() f) { f(); ss(() {}); _reload(); }
      Widget title(String t) => Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 6), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)));
      return SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .85),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Row(children: [
            const Expanded(child: Text('Filter photos', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800))),
            if (_nFilters > 0) TextButton(onPressed: () => set(() { device = ''; when = ''; range = null; allDrives = false; }), child: const Text('Clear all')),
          ]),
          title('Taken with'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            ChoiceChip(label: const Text('Any phone or camera'), selected: device.isEmpty, onSelected: (_) => set(() => device = '')),
            for (final e in devices.entries)
              ChoiceChip(avatar: Icon(_devIcon(e.key), size: 16), label: Text('${e.key} · ${_n(e.value)}'), selected: device == e.key,
                  onSelected: (_) => set(() => device = device == e.key ? '' : e.key)),
          ]),
          title('When'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (k, t) in [('', 'Any time'), ('month', 'This month'), ('lastmonth', 'Last month'), ('year', '${DateTime.now().year}'), ('lastyear', '${DateTime.now().year - 1}')])
              ChoiceChip(label: Text(t), selected: when == k, onSelected: (_) => set(() { when = k; range = null; })),
            ChoiceChip(
              avatar: const Icon(Icons.date_range_rounded, size: 16),
              label: Text(when == 'custom' ? _whenLabel() : 'Pick dates…'),
              selected: when == 'custom',
              onSelected: (_) async {
                final r = await showDateRangePicker(context: c, firstDate: DateTime(1990), lastDate: DateTime.now(), initialDateRange: range);
                if (r != null) set(() { when = 'custom'; range = r; });
              },
            ),
          ]),
          title('Where'),
          if (places.isEmpty)
            Text('Places appear once Pi Cloud has read the GPS in your photos.', style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant))
          else
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final p in places.take(24))
                ActionChip(avatar: const Icon(Icons.place_rounded, size: 16, color: Colors.redAccent), label: Text('${p[0]} · ${p[1]}'),
                    onPressed: () { Navigator.pop(c); setState(() { searching = true; qCtl.text = '${p[0]}'; query = '${p[0]}'; }); _reload(); }),
            ]),
          title('Look in'),
          Wrap(spacing: 6, children: [
            ChoiceChip(label: const Text('My photos (phone & camera folders)'), selected: !allDrives, onSelected: (_) => set(() => allDrives = false)),
            ChoiceChip(label: const Text('All drives'), selected: allDrives, onSelected: (_) => set(() => allDrives = true)),
          ]),
          const SizedBox(height: 16),
          FilledButton(onPressed: () => Navigator.pop(c), child: Text('Show ${_n(total)} ${kind == 'video' ? 'videos' : 'items'}')),
        ]),
      ));
    }));
  }

  /// which folders Photos shows: found automatically (DCIM, Pictures, WhatsApp …) + the ones you added
  Future<void> _photoFolders() async {
    Map<String, dynamic> j;
    try { j = await Api.I.get('photo_folders'); } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); return; }
    if (!mounted) return;
    var all = ((j['all'] as List?) ?? const []).map((e) => '$e').toList();
    var mine = ((j['mine'] as List?) ?? const []).map((e) => '$e').toSet();
    var drives = ((j['drives'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    var only = ((j['only'] as List?) ?? const []).map((e) => '$e').toSet();
    var changed = false;
    await showModalBottomSheet(context: context, isScrollControlled: true, showDragHandle: true, builder: (c) => StatefulBuilder(builder: (c, ss) {
      Future<void> post(Map<String, dynamic> body) async {
        try {
          final r = await Api.I.post('photo_folders', body);
          ss(() {
            all = ((r['all'] as List?) ?? const []).map((e) => '$e').toList();
            mine = ((r['mine'] as List?) ?? const []).map((e) => '$e').toSet();
            only = ((r['only'] as List?) ?? const []).map((e) => '$e').toSet();
          });
          changed = true;
        } catch (e) { if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text('$e'))); }
      }
      return SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .8),
        child: ListView(shrinkWrap: true, children: [
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text('Photo folders', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('“My photos” and the albums show these folders. Phone and camera folders (DCIM, Pictures, WhatsApp, Camera Backup …) are found by themselves.')),
          // which drives are the photo library (e.g. only BIG1; add BIG2 later)
          const Padding(padding: EdgeInsets.fromLTRB(20, 4, 20, 0), child: Text('Drives in the photo library', style: TextStyle(fontWeight: FontWeight.w800))),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Wrap(spacing: 6, runSpacing: 4, children: [
              ChoiceChip(label: const Text('All drives'), selected: only.isEmpty, onSelected: (_) => post({'setDrives': '1', 'drives': <String>[]})),
              for (final d in drives)
                FilterChip(
                  avatar: Icon(d['mounted'] == true ? Icons.storage_rounded : Icons.link_off_rounded, size: 16),
                  label: Text('${d['name']}'),
                  selected: only.contains(d['name']),
                  onSelected: (v) {
                    final n = {...only};
                    v ? n.add('${d['name']}') : n.remove('${d['name']}');
                    post({'setDrives': '1', 'drives': n.toList()});
                  },
                ),
            ]),
          ),
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 6), child: Text('My photos, albums, Organise library and the Immich folder list only use these drives.', style: TextStyle(fontSize: 12, color: Colors.grey))),
          const Divider(),
          for (final f in all)
            ListTile(
              dense: true,
              leading: Icon(mine.contains(f) ? Icons.push_pin_rounded : Icons.auto_awesome_rounded, size: 20),
              title: Text(f.split('/').last), subtitle: Text('/$f'),
              trailing: mine.contains(f)
                  ? IconButton(tooltip: 'Take out of Photos', icon: const Icon(Icons.remove_circle_outline), onPressed: () async {
                      final ok = await showDialog<bool>(context: c, builder: (d) => AlertDialog(
                        title: const Text('Take this folder out of Photos?'),
                        content: Text('/$f will no longer show in My photos. Nothing is deleted.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Take out'))],
                      ));
                      if (ok == true) post({'remove': f});
                    })
                  : const Text('found', style: TextStyle(fontSize: 12, color: Colors.grey)),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.icon(
              icon: const Icon(Icons.create_new_folder_rounded),
              label: const Text('Add a folder…'),
              onPressed: () async {
                final f = await showDialog<String>(context: c, builder: (_) => const FolderPicker(start: '', title: 'Show this folder in Photos'));
                if (f != null && f.isNotEmpty) post({'add': f});
              },
            ),
          ),
        ]),
      ));
    }));
    if (changed) _reload();
  }

  Future<void> _organize() async {
    final d = await BackupService.I.targetDrive();
    if (d == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Sort old backups?'),
        content: Text('Moves photos and videos already in "$d / Camera Backup / <phone> / YYYY-MM" into the Photos and Videos folders. '
            'Nothing is deleted. Identical copies are merged.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sort now')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final j = await Transfer.track('Sorting backups into Photos / Videos…',
          () => Api.I.post('organize_backup', {'path': '$d/Camera Backup'}));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sorted ${j['moved']} files into Photos / Videos')));
      _reload();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  String _month(int ts) {
    const m = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${m[d.month - 1]} ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    // group by month
    final groups = <String, List<int>>{};
    for (var i = 0; i < items.length; i++) {
      groups.putIfAbsent(_month(items[i].taken), () => []).add(i);
    }
    final wide = Screen.wide(context);
    return Scaffold(
      bottomNavigationBar: sel.isEmpty
          ? null
          : SafeArea(
              child: Material(
                color: Theme.of(context).colorScheme.primaryContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(children: [
                    IconButton(icon: const Icon(Icons.close), onPressed: () => setState(sel.clear)),
                    Expanded(child: Text('${sel.length} selected', style: const TextStyle(fontWeight: FontWeight.bold))),
                    TextButton.icon(
                      icon: const Icon(Icons.photo_album_rounded),
                      label: const Text('Add to album'),
                      onPressed: () async { await Albums.addTo(context, sel.toList()); if (mounted) setState(sel.clear); },
                    ),
                    if (items.any((i) => i.kind == 'video' && sel.contains(i.path)))
                      IconButton(tooltip: 'Add to TV', icon: const Icon(Icons.tv_rounded), onPressed: () async {
                        final vids = items.where((i) => i.kind == 'video' && sel.contains(i.path)).map((i) => i.path).toList();
                        try {
                          final j = await Api.I.tvAdd(vids);
                          if (!mounted) return;
                          setState(sel.clear);
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${j['added']} added to TV (${j['total']} on TV)')));
                        } catch (e) {
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
                        }
                      }),
                    IconButton(tooltip: 'Share', icon: const Icon(Icons.share_rounded),
                        onPressed: () => ShareFiles.share(context, items.where((i) => sel.contains(i.path)).toList())),
                    IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_rounded, color: Colors.red),
                        onPressed: () async {
                          final list = items.where((i) => sel.contains(i.path)).toList();
                          if (await confirmDeleteMedia(context, list) && mounted) {
                            setState(() { items.removeWhere((i) => sel.contains(i.path)); total -= list.length; sel.clear(); });
                          }
                        }),
                  ]),
                ),
              ),
            ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (!loading && items.length < total && n.metrics.pixels > n.metrics.maxScrollExtent - 800) _more();
          return false;
        },
        child: RefreshIndicator(
          onRefresh: _reload,
          child: CustomScrollView(cacheExtent: 1600, slivers: [
            SliverToBoxAdapter(child: _header(wide)),
            // Photos | Videos tabs
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact, padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4))),
                  segments: [
                    seg1('image', 'Photos', icon: Icons.photo_rounded),
                    seg1('video', 'Videos', icon: Icons.videocam_rounded),
                    seg1('360', '360', icon: Icons.threesixty_rounded),
                    seg1('albums', 'Albums', icon: Icons.photo_album_rounded),
                  ],
                  selected: {kind},
                  onSelectionChanged: (v) { kind = v.first; _reload(); },
                ),
              ),
            ),
            if (query.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                  child: Text(loading && items.isEmpty ? 'Searching all drives for “$query”…' : '$total found for “$query” on all drives',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
            if (kind == 'albums' && query.isEmpty) const SliverToBoxAdapter(child: AlbumsGrid()),
            if ((kind != 'albums' || query.isNotEmpty) && !loading && error == null && items.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(query.isNotEmpty
                          ? 'Nothing found for “$query”.\nTry a folder, album or camera name (fold7, dji, screenshots), a month (aug 2026) or “videos”.'
                          : kind == 'video' ? 'No videos here yet' : kind == '360' ? 'No 360° photos or videos yet (Insta360 .insv / .insp, or a folder named 360)' : 'No photos here yet',
                      textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
                ),
              ),
            if (error != null) SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!, textAlign: TextAlign.center))),
            if (kind != 'albums')
            for (final e in groups.entries) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  child: Text(e.key, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: wide ? 150 : 120, mainAxisSpacing: 3, crossAxisSpacing: 3),
                  delegate: SliverChildBuilderDelegate((_, k) => _tile(e.value[k]), childCount: e.value.length),
                ),
              ),
            ],
            if (loading) const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))),
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
          ]),
        ),
      ),
    );
  }

  Widget _tile(int i) {
    final it = items[i];
    final picked = sel.contains(it.path);
    return GestureDetector(
      onTap: () {
        if (sel.isNotEmpty) { setState(() => picked ? sel.remove(it.path) : sel.add(it.path)); return; }
        final before = items.length;
        Navigator.push(context, MaterialPageRoute(builder: (_) => MediaViewer(items: items, index: i)))
            .then((_) { if (mounted) setState(() => total -= before - items.length); });
      },
      onLongPress: () => setState(() => sel.add(it.path)),
      child: Stack(fit: StackFit.expand, children: [
        Container(color: Theme.of(context).colorScheme.surfaceContainerHighest),
        if (it.thumb != null)
          RetryImage(Api.I.url(it.thumb!), cacheWidth: 300,
              fallback: () => Center(child: FileTypeIcon(name: it.name, type: 'file', kind: it.kind, size: 40))),
        if (it.kind == 'video') const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, shadows: [Shadow(blurRadius: 4)])),
        if (picked) Container(color: Brand.blue.withOpacity(0.35), child: const Center(child: Icon(Icons.check_circle_rounded, color: Colors.white, size: 32))),
      ]),
    );
  }

  Widget _header(bool wide) {
    return GradientHeader(
      child: ListenableBuilder(
        listenable: BackupService.I,
        builder: (context, _) {
          final b = BackupService.I;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const O2Logo(size: 30),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('Photos', maxLines: 1, softWrap: false, overflow: TextOverflow.fade,
                    style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
              ),
              IconButton(
                tooltip: 'Search photos',
                visualDensity: VisualDensity.compact,
                icon: Icon(searching ? Icons.search_off_rounded : Icons.search_rounded, color: Colors.white),
                onPressed: () {
                  setState(() => searching = !searching);
                  if (searching) _loadPlaces();
                  if (!searching && query.isNotEmpty) { qCtl.clear(); query = ''; PhotoNav.I.setQuery(''); _reload(); }
                },
              ),
              // phone / side menu hidden: the Photos browser as a sheet
              ValueListenableBuilder<bool>(
                valueListenable: PhotoNav.side,
                builder: (_, side, __) => side
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: 'Browse: places, dates, phones, albums',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.account_tree_rounded, color: Colors.white),
                        onPressed: () => showPhotoNav(context),
                      ),
              ),
              IconButton(
                tooltip: 'Filter: taken with, when, where',
                visualDensity: VisualDensity.compact,
                onPressed: _filterSheet,
                icon: Badge(
                  isLabelVisible: _nFilters > 0, label: Text('$_nFilters'), backgroundColor: Brand.gold, textColor: Brand.navy,
                  child: const Icon(Icons.tune_rounded, color: Colors.white),
                ),
              ),
              const ConnChip(),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                padding: EdgeInsets.zero,
                onSelected: (v) => v == 'pick'
                    ? _uploadFromGallery()
                    : v == 'backupnow'
                    ? BackupService.I.run()
                    : v == 'folders'
                    ? _photoFolders()
                    : v == 'organize'
                    ? Navigator.push(context, MaterialPageRoute(builder: (_) => const OrganizeScreen())).then((_) => _reload())
                    : v == 'albums'
                    ? Navigator.push(context, MaterialPageRoute(builder: (_) => const SortAlbumsScreen())).then((_) => _reload())
                    : v == 'set'
                        ? Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen())).then((_) => _reload())
                        : _organize(),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'backupnow', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.backup_rounded), title: Text('Back up this phone now'))),
                  PopupMenuItem(value: 'pick', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.add_photo_alternate_rounded), title: Text('Pick & upload'))),
                  PopupMenuItem(value: 'folders', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.folder_special_rounded), title: Text('Photo folders'))),
                  PopupMenuItem(value: 'set', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.tune_rounded), title: Text('Backup & settings'))),
                  PopupMenuItem(value: 'albums', child: Text('Sort old backups into albums…')),
                  PopupMenuItem(value: 'organize', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.auto_fix_high_rounded), title: Text('Organise library…'))),
                ],
              ),
              const TopActions(),
            ]),
            if (searching) ...[
              const SizedBox(height: 8),
              TextField(
                controller: qCtl,
                autofocus: true,
                textInputAction: TextInputAction.search,
                style: const TextStyle(color: Colors.white),
                cursorColor: Brand.gold,
                decoration: InputDecoration(
                  hintText: 'dubai, kerala, drone, fold7, aug 2026, videos…',
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 14),
                  prefixIcon: const Icon(Icons.search_rounded, color: Colors.white70),
                  suffixIcon: qCtl.text.isEmpty
                      ? null
                      : IconButton(icon: const Icon(Icons.close_rounded, color: Colors.white70), onPressed: () { qCtl.clear(); query = ''; PhotoNav.I.setQuery(''); _reload(); }),
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white.withOpacity(.12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
                onChanged: (v) {
                  PhotoNav.I.setQuery(v.trim());
                  _deb?.cancel();
                  _deb = Timer(const Duration(milliseconds: 600), () { if (query != v.trim()) { query = v.trim(); _reload(); } });
                  setState(() {});
                },
                onSubmitted: (v) { _deb?.cancel(); query = v.trim(); PhotoNav.I.setQuery(query); _reload(); },
              ),
              // places the photos were taken — tap one
              if (places.isNotEmpty && !PhotoNav.side.value) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 32,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (final p in places)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: Colors.white.withOpacity(.12),
                          side: BorderSide.none,
                          avatar: const Icon(Icons.place_rounded, size: 16, color: Colors.redAccent),
                          label: Text('${p[0]} · ${p[1]}', style: const TextStyle(color: Colors.white, fontSize: 12)),
                          onPressed: () { qCtl.text = '${p[0]}'; query = '${p[0]}'; _reload(); },
                        ),
                      ),
                  ]),
                ),
              ],
              if (placeStatus != null && (placeStatus!['files'] == null || placeStatus!['running'] == true))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    const Icon(Icons.place_outlined, size: 16, color: Colors.white70),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(placeStatus!['running'] == true ? 'Reading where your photos were taken… ${placeStatus!['done'] ?? 0} looked at' : 'Search by place: Pi Cloud reads the GPS in your photos once.',
                          style: const TextStyle(color: Colors.white70, fontSize: 12)),
                    ),
                    if (placeStatus!['running'] != true)
                      TextButton(
                        onPressed: () async { try { await Api.I.post('places_scan', {}); } catch (_) {} await Future.delayed(const Duration(seconds: 2)); _loadPlaces(); },
                        child: const Text('Start', style: TextStyle(color: Brand.gold)),
                      ),
                  ]),
                ),
            ],
            // backup running: one slim line (Back up / Pick & upload live in ⋮ and Backup)
            if (b.running) ...[
              const SizedBox(height: 6),
              Row(children: [
                const Icon(Icons.cloud_sync_rounded, color: Brand.gold, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text(b.status.isEmpty ? 'Backing up…' : b.status, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12.5))),
                TextButton(onPressed: b.stop, child: const Text('Stop', style: TextStyle(color: Brand.gold))),
              ]),
              Meter(b.fileProgress * 100, height: 4, color: Brand.gold),
            ],
            const SizedBox(height: 8),
            // what kind of pictures
            if (query.isEmpty && !PhotoNav.side.value)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final (k, ic, t) in const [
                    ('camera', Icons.photo_camera_rounded, 'Camera'),
                    ('screenshot', Icons.screenshot_rounded, 'Screenshots'),
                    ('received', Icons.forum_rounded, 'WhatsApp & apps'),
                    ('other', Icons.image_rounded, 'Other'),
                    ('', Icons.apps_rounded, 'Everything'),
                  ])
                    if (k == '' || k == cat || (cats[k] ?? 0) > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(ic, size: 16),
                          label: Text(k == '' ? t : '$t · ${_n(cats[k] ?? 0)}'),
                          selected: cat == k,
                          onSelected: (_) { cat = k; device = ''; _reload(); },
                        ),
                      ),
                ]),
              ),
            // picked in the Photos browser (left side / Browse)
            ListenableBuilder(
              listenable: PhotoNav.I,
              builder: (_, __) => !PhotoNav.I.any
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          visualDensity: VisualDensity.compact,
                          avatar: const Icon(Icons.account_tree_rounded, size: 16),
                          label: Text(PhotoNav.I.label),
                          onPressed: () => showPhotoNav(context),
                          onDeleted: PhotoNav.I.clear,
                        ),
                      ),
                    ),
            ),
            // filters in use: tap ✕ to clear one
            if (_nFilters > 0) ...[
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 4, children: [
                if (device.isNotEmpty) InputChip(visualDensity: VisualDensity.compact, avatar: Icon(_devIcon(device), size: 16), label: Text(device), onDeleted: () { device = ''; _reload(); }),
                if (when.isNotEmpty) InputChip(visualDensity: VisualDensity.compact, avatar: const Icon(Icons.event_rounded, size: 16), label: Text(_whenLabel()), onDeleted: () { when = ''; range = null; _reload(); }),
                if (allDrives) InputChip(visualDensity: VisualDensity.compact, avatar: const Icon(Icons.storage_rounded, size: 16), label: const Text('All drives'), onDeleted: () { allDrives = false; _reload(); }),
              ]),
            ],
          ]);
        },
      ),
    );
  }
}

/// Full-screen photo viewer (swipe) — videos open in the phone's player (streamed).
class MediaViewer extends StatefulWidget {
  final List<CloudItem> items;
  final int index;
  const MediaViewer({super.key, required this.items, required this.index});
  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final PageController pc = PageController(initialPage: widget.index);
  late int i = widget.index;
  final urls = <String, String>{};
  final places = <String, Map<String, dynamic>?>{}; // where each photo was taken (GPS), once asked

  Future<String> _url(CloudItem it) async => urls[it.path] ??= '${await Api.I.downloadUrl(it.path)}&inline=1';

  void _place(CloudItem it) {
    if (places.containsKey(it.path)) return;
    places[it.path] = null;
    Api.I.get('place', {'path': it.path}).then((j) {
      if (mounted && j['none'] != true) setState(() => places[it.path] = j);
    }).catchError((_) => <String, dynamic>{});
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.items[i];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(it.name, style: const TextStyle(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(_takenLine(it), style: const TextStyle(fontSize: 12, color: Colors.white70), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
        actions: [
          IconButton(icon: const Icon(Icons.info_outline_rounded), tooltip: 'Info: date, camera, place', onPressed: () => showFileInfo(context, it)),
          IconButton(icon: const Icon(Icons.share_rounded), tooltip: 'Share to an app (edit, send…)', onPressed: () => ShareFiles.share(context, [it])),
          IconButton(icon: const Icon(Icons.open_in_new_rounded), tooltip: 'Open with…', onPressed: () => ShareFiles.openWith(context, it)),
          IconButton(icon: const Icon(Icons.photo_album_rounded), tooltip: 'Add to album', onPressed: () => Albums.addTo(context, [it.path])),
          if (it.kind == 'video')
            IconButton(icon: const Icon(Icons.tv_rounded), tooltip: 'Add to TV', onPressed: () async {
              await Api.I.tvAdd([it.path]);
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Added to TV')));
            }),
          IconButton(icon: const Icon(Icons.delete_rounded, color: Colors.redAccent), tooltip: 'Delete', onPressed: () async {
            if (!await confirmDeleteMedia(context, [it]) || !mounted) return;
            widget.items.removeAt(i);
            if (widget.items.isEmpty) { Navigator.pop(context); return; }
            setState(() { if (i >= widget.items.length) i = widget.items.length - 1; });
            pc.jumpToPage(i);
          }),
          IconButton(icon: const Icon(Icons.link_rounded), tooltip: 'Copy share link', onPressed: () async {
            final l = await Api.I.shareLink(it.path);
            await Clipboard.setData(ClipboardData(text: l));
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Share link copied')));
          }),
        ],
      ),
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        Builder(builder: (_) {
          _place(it);
          final p = places[it.path];
          if (p == null) return const SizedBox.shrink();
          final name = [p['town'], p['state'], p['country']].where((x) => x != null && '$x'.isNotEmpty).toSet().join(', ');
          return Material(
            color: Colors.black,
            child: InkWell(
              onTap: () => launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=${p['lat']},${p['lon']}'), mode: LaunchMode.externalApplication),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                child: Row(children: [
                  const Icon(Icons.place_rounded, color: Colors.redAccent, size: 20),
                  const SizedBox(width: 6),
                  Expanded(child: Text(name.isEmpty ? '${p['lat']}, ${p['lon']}' : name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white))),
                  const Text('Map', style: TextStyle(color: Colors.white54, fontSize: 12)),
                  const Icon(Icons.chevron_right_rounded, color: Colors.white54),
                ]),
              ),
            ),
          );
        }),
        const LoadStrip(),
      ]),
      // One photo at a time: no swiping to the next one, so pinch / pan / double-tap zoom have full control
      body: PageView.builder(
        controller: pc,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: widget.items.length,
        onPageChanged: (p) => setState(() => i = p),
        itemBuilder: (_, p) {
          final x = widget.items[p];
          final thumb = x.thumb != null ? RetryImage(Api.I.url(x.thumb!), fit: BoxFit.contain, fallback: () => const SizedBox()) : const SizedBox(); // grid preview from the phone's cache: the viewer opens instantly
          if (is360File(x.name)) {
            return Stack(alignment: Alignment.center, children: [
              Positioned.fill(child: thumb),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.navy, padding: const EdgeInsets.all(18)),
                onPressed: () => View360Screen.open(context, x.path, x.name),
                icon: const Icon(Icons.threesixty_rounded, size: 30),
                label: Text(x.kind == 'video' ? 'Play 360°' : 'View 360°'),
              ),
            ]);
          }
          if (x.kind == 'video' || x.name.toLowerCase().endsWith('.heic')) {
            return Stack(alignment: Alignment.center, children: [
              Positioned.fill(child: thumb),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.navy, padding: const EdgeInsets.all(18)),
                onPressed: () async {
                  final u = await _url(x);
                  if (!context.mounted) return;
                  if (x.kind == 'video') { VideoScreen.open(context, u, x.name); } else { launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication); }
                },
                icon: const Icon(Icons.play_arrow_rounded, size: 30),
                label: Text(x.kind == 'video' ? 'Play' : 'Open'),
              ),
            ]);
          }
          // Screen-size preview from the server (fast, even for 50-200 MP camera photos); "Original" loads the full file
          final preview = x.thumb != null ? '${Api.I.url(x.thumb!)}&size=1600' : null;
          return _PhotoPage(item: x, preview: preview, thumb: thumb, original: () => _url(x));
        },
      ),
    );
  }
}

class _PhotoPage extends StatefulWidget {
  final CloudItem item;
  final String? preview;
  final Widget thumb;
  final Future<String> Function() original;
  const _PhotoPage({required this.item, required this.preview, required this.thumb, required this.original});
  @override
  State<_PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<_PhotoPage> {
  String? url;
  bool full = false;
  int retries = 0;
  bool _waiting = false;
  final tc = TransformationController();
  double scale = 1;
  TapDownDetails? _tap;

  @override
  void dispose() { tc.dispose(); super.dispose(); }

  void _setScale(double z, [Offset? at]) {
    z = z.clamp(1.0, 10.0);
    final size = context.size ?? MediaQuery.sizeOf(context);
    final c = at ?? Offset(size.width / 2, size.height / 2);
    // keep the point under the finger (or the screen centre) in place
    final scene = tc.toScene(c);
    tc.value = Matrix4.identity()
      ..translate(c.dx - scene.dx * z, c.dy - scene.dy * z)
      ..scale(z);
    if (z == 1) tc.value = Matrix4.identity();
    _changed();
  }

  void _changed() {
    final z = tc.value.getMaxScaleOnAxis();
    if ((z - scale).abs() > 0.01 && mounted) setState(() => scale = z);
    // zoomed in on the screen preview: fetch the full-resolution original so details stay sharp
    if (z > 2 && !full && widget.preview != null && !_loadingOrig) { _loadingOrig = true; _loadOriginal(); }
  }
  bool _loadingOrig = false;

  @override
  void initState() {
    super.initState();
    if (widget.preview != null) {
      url = widget.preview;
    } else {
      _loadOriginal();
    }
  }

  Future<void> _loadOriginal() async {
    final u = await widget.original();
    if (mounted) setState(() { url = u; full = true; });
  }

  @override
  Widget build(BuildContext context) {
    final w = (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context) * 1.5).round();
    return Stack(children: [
      Positioned.fill(
        child: url == null
            ? Center(child: widget.thumb)
            : GestureDetector(
                onDoubleTapDown: (d) => _tap = d,
                onDoubleTap: () => _setScale(scale > 1.2 ? 1 : 3, _tap?.localPosition),
                child: InteractiveViewer(
                transformationController: tc,
                minScale: 1,
                maxScale: 10,
                onInteractionUpdate: (_) => _changed(),
                onInteractionEnd: (_) => _changed(),
                child: Center(
                  child: Image.network(
                    url!,
                    fit: BoxFit.contain,
                    // decode at screen resolution: huge originals no longer fail to show
                    cacheWidth: full ? w.clamp(1200, 4000) : null,
                    gaplessPlayback: true,
                    loadingBuilder: (_, child, prog) => prog == null
                        ? child
                        : full // original loading over the preview: keep showing the preview (no jump while zoomed)
                            ? Stack(alignment: Alignment.center, children: [child, const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))])
                            : Stack(alignment: Alignment.center, children: [widget.thumb, const CircularProgressIndicator(color: Colors.white)]),
                    errorBuilder: (_, e, __) {
                      // server busy making previews: try again a few times before giving up
                      if (!full && retries < 5) {
                        if (!_waiting) { _waiting = true; Future.delayed(Duration(seconds: 3 + retries * 2), () {
                          if (mounted) setState(() { _waiting = false; retries++; url = '${widget.preview}&r=$retries'; });
                        }); }
                        return Stack(alignment: Alignment.center, children: [widget.thumb, const CircularProgressIndicator(color: Colors.white)]);
                      }
                      return Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.broken_image_rounded, color: Colors.white54, size: 56),
                      const SizedBox(height: 8),
                      Text(full ? 'Could not show this photo' : 'No preview available', style: const TextStyle(color: Colors.white70)),
                      if (!full) TextButton(onPressed: _loadOriginal, child: const Text('Load original')),
                    ]);
                    },
                  ),
                ),
              ),
              ),
      ),
      // zoom controls: −  150%  +  fit
      if (url != null)
        Positioned(
          left: 12,
          bottom: 16,
          child: Material(
            color: Colors.black54,
            borderRadius: BorderRadius.circular(28),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(color: Colors.white, tooltip: 'Zoom out', icon: const Icon(Icons.zoom_out_rounded), onPressed: scale <= 1 ? null : () => _setScale(scale / 1.5)),
              Text('${(scale * 100).round()}%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              IconButton(color: Colors.white, tooltip: 'Zoom in', icon: const Icon(Icons.zoom_in_rounded), onPressed: scale >= 10 ? null : () => _setScale(scale * 1.5)),
              IconButton(color: Colors.white, tooltip: 'Fit to screen', icon: const Icon(Icons.fit_screen_rounded), onPressed: scale == 1 ? null : () => _setScale(1)),
            ]),
          ),
        ),
      if (!full && widget.preview != null)
        Positioned(
          right: 12,
          bottom: 16,
          child: FilledButton.tonalIcon(
            onPressed: _loadOriginal,
            icon: const Icon(Icons.hd_rounded),
            label: Text('HD · ${fmtSize(widget.item.size)}'),
          ),
        ),
    ]);
  }
}


/// Asks first, then deletes the given photos/videos from Pi Cloud (the copies on the phone are not touched).
Future<bool> confirmDeleteMedia(BuildContext context, List<CloudItem> list) async {
  if (list.isEmpty) return false;
  final what = list.length == 1 ? '"${list.first.name}"' : '${list.length} items';
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.delete_forever_rounded, color: Colors.red, size: 36),
      title: Text('Delete $what?'),
      content: const Text('They are deleted from Pi Cloud (and removed from albums and the TV list). '
          'Photos still on your phone are not touched and will not be backed up again.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
      ],
    ),
  );
  if (ok != true) return false;
  try {
    await Api.I.delete(list.map((e) => e.path).toList());
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Deleted $what')));
    return true;
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    return false;
  }
}

/// "29 Nov 2026, 14:44 · Samsung Galaxy Z Fold7"
String _takenLine(CloudItem it) {
  final d = DateTime.fromMillisecondsSinceEpoch(it.taken * 1000);
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final t = '${d.day} ${m[d.month - 1]} ${d.year}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  return (it.device ?? '').isEmpty || it.device == 'Unknown' ? t : '$t · ${it.device}';
}
