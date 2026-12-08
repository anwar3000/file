import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'backup.dart';
import 'drivebrowser.dart';
import 'duplicates.dart';
import 'import.dart';
import 'usbdisks.dart' show UsbActions;
import 'localdrive.dart';
import 'netimg.dart';
import 'perf.dart';
import 'photos.dart';
import 'theme.dart';
import 'tv.dart';
import 'uploadflow.dart';

String _ago(int secs) {
  if (secs <= 0) return 'never';
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(secs * 1000));
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  if (d.inDays == 1) return 'yesterday';
  return '${d.inDays} days ago';
}

String _pl(num n, String w) => '$n $w${n == 1 ? '' : 's'}';

String _dur(int s) => s >= 86400 ? '${s ~/ 86400}d ${s % 86400 ~/ 3600}h' : s >= 3600 ? '${s ~/ 3600}h ${s % 3600 ~/ 60}m' : '${s ~/ 60}m';

/// Favourite folders, saved on this phone (per server).
class Favorites extends ChangeNotifier {
  static final Favorites I = Favorites._();
  Favorites._();
  List<String> paths = [];
  String get _key => 'favs_${Api.I.server}';

  Future<void> load() async {
    paths = (await SharedPreferences.getInstance()).getStringList(_key) ?? [];
    notifyListeners();
  }

  bool has(String p) => paths.contains(p);

  Future<void> toggle(String p) async {
    has(p) ? paths.remove(p) : paths.insert(0, p);
    await (await SharedPreferences.getInstance()).setStringList(_key, paths);
    notifyListeners();
  }
}

/// The landing page: storage, quick actions, last 7 days, favourites, recently added.
class HomeDashboard extends StatefulWidget {
  final List<CloudItem> drives;
  final void Function(String path) open;
  final VoidCallback onSearch;
  const HomeDashboard({super.key, required this.drives, required this.open, required this.onSearch});
  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard> {
  Map<String, dynamic>? r;
  Map<String, dynamic>? load;
  List<PhoneVol> usb = [];
  Timer? _vt;

  @override
  void initState() {
    super.initState();
    Favorites.I.load();
    _refresh();
    _firstLook();
    _vt = Timer.periodic(const Duration(seconds: 6), (_) => _vols());
  }

  @override
  void dispose() {
    _vt?.cancel();
    super.dispose();
  }

  Future<void> _vols() async {
    final v = (await PhoneVol.list()).where((x) => !x.primary).toList();
    if (!mounted || v.map((x) => x.path).join() == usb.map((x) => x.path).join()) return;
    // something new plugged in (not on the first look): offer the Import page
    if (_looked) {
      for (final n in v.where((x) => !usb.any((o) => o.path == x.path))) { ImportScreen.offer(context, n.name); break; }
    }
    setState(() => usb = v);
  }
  bool _looked = false;
  Future<void> _firstLook() async {
    await _vols();
    _looked = true;
  }

  // ---------- USB drives plugged in (phone or server): always on top ----------
  Widget _plugged() {
    final srv = widget.drives.where((d) => d.isDrive && d.kind == 'usb').toList();
    if (usb.isEmpty && srv.isEmpty) return const SizedBox.shrink();
    Widget row(IconData ic, String name, String sub, VoidCallback open, {VoidCallback? eject}) => Material(
          color: Colors.white.withOpacity(.14),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: open,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Row(children: [
                Icon(ic, color: Colors.white),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                    Text(sub, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  ]),
                ),
                const Icon(Icons.chevron_right_rounded, color: Colors.white),
                if (eject != null) IconButton(tooltip: 'Eject', onPressed: eject, icon: const Icon(Icons.eject_rounded, color: Colors.white)),
              ]),
            ),
          ),
        );
    return _card(
      pad: const EdgeInsets.all(12),
      gradient: const LinearGradient(colors: [Color(0xFFF97316), Color(0xFF9A3412)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Padding(padding: EdgeInsets.only(left: 4), child: Text('PLUGGED IN', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, letterSpacing: 1.2, fontSize: 12))),
          const Spacer(),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF9A3412), visualDensity: VisualDensity.compact),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ImportScreen())),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Import / back up', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 6),
        for (final v in usb) ...[
          row(Icons.usb_rounded, v.name, 'On this phone · ${fmtSize(v.free)} free of ${fmtSize(v.total)}',
              () => Navigator.push(context, MaterialPageRoute(builder: (_) => DriveBrowser(name: v.name, root: v.path))),
              eject: () => ejectDrive(context, v.name)),
          const SizedBox(height: 6),
        ],
        for (final d in srv) ...[
          row(Icons.settings_input_hdmi_rounded, d.name, 'On the server${d.ok ? ' · ${fmtSize(d.free)} free' : ' · not available'}', () => widget.open(d.path),
              eject: () async { if (await UsbActions.eject(context, {'name': d.name})) _refresh(); }),
          const SizedBox(height: 6),
        ],
      ]),
    );
  }

  Future<void> _refresh() async {
    try {
      final a = await Api.I.get('recap');
      final b = await Api.I.get('load', null, const Duration(seconds: 8));
      if (mounted) setState(() { r = a; load = b; });
    } catch (_) {}
  }

  String get _greeting {
    final h = DateTime.now().hour;
    return h < 12 ? 'Good morning' : h < 17 ? 'Good afternoon' : 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 760;
    final left = [_plugged(), _hero(), _upload(), _storage(), _actions()];
    final right = [_recap(), _favorites(), _recent()];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(children: left)),
              const SizedBox(width: 12),
              Expanded(child: Column(children: right)),
            ])
          : Column(children: [...left, ...right]),
    );
  }

  Widget _card({required Widget child, EdgeInsets pad = const EdgeInsets.all(16), Gradient? gradient}) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: pad,
        decoration: BoxDecoration(
          color: gradient == null ? Theme.of(context).colorScheme.surfaceContainerLow : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(22),
          border: gradient == null ? Border.all(color: Theme.of(context).dividerColor.withOpacity(0.5)) : null,
        ),
        child: child,
      );

  Widget _title(String t, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          Expanded(child: Text(t, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: .2))),
          if (trailing != null) trailing,
        ]),
      );

  // ---------- hello + server status ----------
  Widget _hero() {
    final l = load;
    Widget chip(IconData i, String t) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: Colors.white.withOpacity(0.14), borderRadius: BorderRadius.circular(20)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(i, size: 14, color: Colors.white), const SizedBox(width: 5), Text(t, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600))]),
        );
    return _card(
      gradient: const LinearGradient(colors: [Color(0xFF0E1730), Color(0xFF13305C), Color(0xFF0A5C78)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$_greeting, ${Api.I.user}', style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Row(children: [
          Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFF34D399), shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text('Server online${r != null ? ' · up ${_dur((r!['uptime'] as num).toInt())}' : ''}', style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: [
          chip(Icons.memory_rounded, 'CPU ${l?['cpu'] ?? '–'}%'),
          chip(Icons.storage_rounded, 'RAM ${l?['mem'] ?? '–'}%'),
          if (l?['temp'] != null) chip(Icons.thermostat_rounded, '${l!['temp']}°C'),
          chip(Api.I.usingLocal ? Icons.home_rounded : Icons.cloud_rounded, Api.I.usingLocal ? 'Home network' : 'Via internet'),
        ]),
      ]),
    );
  }

  // ---------- upload: File / Photo / Video into the folder used last (tap "change" to pick another) ----------
  String _upTo = '';
  Widget _upload() {
    if (_upTo.isEmpty) UpPlaces.byDefault().then((d) { if (mounted && d != _upTo) setState(() => _upTo = d); });
    Widget b(String k, IconData ic, String t, Color c) => Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => uploadKind(context, k, _upTo, widget.open).then((_) => setState(() => _upTo = '')),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(color: c.withOpacity(.14), borderRadius: BorderRadius.circular(14)),
              child: Column(children: [Icon(ic, color: c), const SizedBox(height: 4), Text(t, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))]),
            ),
          ),
        );
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Upload', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const Spacer(),
          Flexible(
            child: InkWell(
              onTap: () => showUploadSheet(context, open: widget.open).then((_) => setState(() => _upTo = '')),
              child: Text(_upTo.isEmpty ? 'choose folder' : 'to /$_upTo · change', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          b('file', Icons.upload_file_rounded, 'File', const Color(0xFF2563EB)),
          const SizedBox(width: 8),
          b('photo', Icons.photo_rounded, 'Photo', const Color(0xFF059669)),
          const SizedBox(width: 8),
          b('video', Icons.videocam_rounded, 'Video', const Color(0xFF7C3AED)),
        ]),
      ]),
    );
  }

  // ---------- all drives in one card ----------
  Widget _storage() {
    final ds = widget.drives.where((d) => d.isDrive).toList();
    // count each physical disk once
    final seen = <String>{};
    num total = 0, free = 0;
    for (final d in ds) {
      if (!d.ok || d.kind == 'usb' || !seen.add(d.mount ?? d.name)) continue;
      total += d.total; free += d.free;
    }
    final used = total - free;
    final p = total > 0 ? used / total : 0.0;
    Color useC(double x) => x >= .9 ? const Color(0xFFEF4444) : x >= .75 ? const Color(0xFFF59E0B) : const Color(0xFF10B981);
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('Storage', trailing: Text('${fmtSize(free)} free', style: TextStyle(fontWeight: FontWeight.w700, color: useC(p.toDouble())))),
        Row(children: [
          SizedBox(
            width: 92, height: 92,
            child: Stack(alignment: Alignment.center, children: [
              SizedBox.expand(child: CircularProgressIndicator(value: p.toDouble(), strokeWidth: 10, strokeCap: StrokeCap.round, color: useC(p.toDouble()), backgroundColor: useC(p.toDouble()).withOpacity(.15))),
              Column(mainAxisSize: MainAxisSize.min, children: [
                Text('${(p * 100).round()}%', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const Text('used', style: TextStyle(fontSize: 11, color: Colors.grey)),
              ]),
            ]),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${fmtSize(used)} of ${fmtSize(total)}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              Text('${seen.length} disk${seen.length == 1 ? '' : 's'} · ${ds.length} drive${ds.length == 1 ? '' : 's'}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        for (final d in ds) _driveRow(d, useC),
      ]),
    );
  }

  Widget _driveRow(CloudItem d, Color Function(double) useC) {
    final usb = d.kind == 'usb';
    final used = d.total - d.free;
    final p = d.total > 0 ? used / d.total : 0.0;
    final c = usb ? const Color(0xFFF97316) : useC(p);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => widget.open(d.path),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
        child: Row(children: [
          Container(
            width: 36, height: 36,
            decoration: BoxDecoration(color: c.withOpacity(.14), borderRadius: BorderRadius.circular(10)),
            child: Icon(!d.ok ? Icons.warning_amber_rounded : usb ? Icons.usb_rounded : Icons.storage_rounded, color: !d.ok ? Colors.red : c, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
                if (d.backup) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.photo_camera_rounded, size: 14, color: Colors.grey)),
                const Spacer(),
                Text(d.ok ? '${fmtSize(d.free)} free' : 'not available', style: TextStyle(fontSize: 12, color: d.ok ? Colors.grey : Colors.red)),
              ]),
              const SizedBox(height: 5),
              ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: d.ok ? p.toDouble() : 0, minHeight: 6, color: c, backgroundColor: c.withOpacity(.12))),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded, color: Colors.grey),
        ]),
      ),
    );
  }

  // ---------- quick actions ----------
  Widget _actions() {
    Widget a(IconData i, String t, List<Color> g, VoidCallback onTap) => Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(children: [
                Container(
                  width: 52, height: 52,
                  decoration: BoxDecoration(gradient: LinearGradient(colors: g, begin: Alignment.topLeft, end: Alignment.bottomRight), borderRadius: BorderRadius.circular(16),
                      boxShadow: [BoxShadow(color: g.last.withOpacity(.3), blurRadius: 10, offset: const Offset(0, 4))]),
                  child: Icon(i, color: Colors.white),
                ),
                const SizedBox(height: 6),
                Text(t, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600), textAlign: TextAlign.center),
              ]),
            ),
          ),
        );
    return _card(
      pad: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      child: Row(children: [
        a(Icons.cloud_upload_rounded, 'Back up', const [Color(0xFF34D399), Color(0xFF059669)], () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen())).then((_) => _refresh())),
        a(Icons.search_rounded, 'Search', const [Color(0xFF60A5FA), Color(0xFF2563EB)], widget.onSearch),
        a(Icons.tv_rounded, 'TV list', const [Color(0xFFA78BFA), Color(0xFF7C3AED)], () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TvScreen()))),
        a(Icons.copy_all_rounded, 'Duplicates', const [Color(0xFFFBBF24), Color(0xFFD97706)], () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DuplicatesScreen()))),
        a(Icons.show_chart_rounded, 'Performance', const [Color(0xFFF472B6), Color(0xFFDB2777)], () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PerfScreen()))),
      ]),
    );
  }

  // ---------- last 7 days ----------
  Widget _recap() {
    final x = r;
    if (x == null) {
      return _card(child: const SizedBox(height: 120, child: Center(child: CircularProgressIndicator(strokeWidth: 2))));
    }
    final days = (x['days'] as List).cast<Map>();
    final t = x['totals'] as Map;
    final maxB = days.fold<num>(1, (m, d) => max(m, d['bytes'] as num));
    final bk = BackupService.I;
    final phoneLast = bk.lastRun;
    final errs = (x['errors'] as List).cast<Map>();
    Widget stat(IconData i, Color c, String big, String small) => Expanded(
          child: Row(children: [
            Container(width: 34, height: 34, decoration: BoxDecoration(color: c.withOpacity(.14), borderRadius: BorderRadius.circular(10)), child: Icon(i, size: 18, color: c)),
            const SizedBox(width: 8),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(big, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14), overflow: TextOverflow.ellipsis),
              Text(small, style: const TextStyle(fontSize: 11, color: Colors.grey), overflow: TextOverflow.ellipsis),
            ])),
          ]),
        );
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('Last 7 days', trailing: IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.refresh_rounded, size: 20), onPressed: _refresh)),
        // bar per day: data added
        SizedBox(
          height: 86,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final d in days)
              Expanded(
                child: Tooltip(
                  message: '${d['day']}: ${fmtSize((d['bytes'] as num).toInt())} · ${d['files']} files',
                  child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                    Container(
                      height: max(4, 60 * (d['bytes'] as num) / maxB).toDouble(),
                      margin: const EdgeInsets.symmetric(horizontal: 5),
                      decoration: BoxDecoration(
                        gradient: (d['bytes'] as num) > 0 ? const LinearGradient(colors: [Brand.gold2, Brand.gold], begin: Alignment.topCenter, end: Alignment.bottomCenter) : null,
                        color: (d['bytes'] as num) > 0 ? null : Colors.grey.withOpacity(.2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(wd[DateTime.parse(d['day']).weekday - 1], style: const TextStyle(fontSize: 10, color: Colors.grey)),
                  ]),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 14),
        Row(children: [
          stat(Icons.photo_library_rounded, const Color(0xFF10B981), '${_pl(t['backup']['photos'], 'photo')} · ${_pl(t['backup']['videos'], 'video')}', 'backed up · ${fmtSize((t['backup']['bytes'] as num).toInt())}'),
          stat(Icons.upload_rounded, const Color(0xFF3B82F6), _pl(t['upload']['files'], 'file'), 'uploaded · ${fmtSize((t['upload']['bytes'] as num).toInt())}'),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          stat(Icons.speed_rounded, const Color(0xFF8B5CF6), x['avgSpeed'] > 0 ? '${fmtSize((x['avgSpeed'] as num).toInt())}/s' : '–', 'average speed'),
          stat(Icons.usb_rounded, const Color(0xFFF97316), _pl(t['import']['files'], 'file'), 'imported from cameras'),
        ]),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(.6), borderRadius: BorderRadius.circular(14)),
          child: Row(children: [
            const Icon(Icons.phone_android_rounded, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text('This phone: last backup ${phoneLast == null ? 'never' : _ago(phoneLast.millisecondsSinceEpoch ~/ 1000)}'
                '${(x['lastBackup'] as num) > 0 ? ' · any device ${_ago((x['lastBackup'] as num).toInt())}' : ''}', style: const TextStyle(fontSize: 12.5))),
            TextButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupScreen())).then((_) => _refresh()), child: const Text('Back up')),
          ]),
        ),
        const SizedBox(height: 8),
        if (errs.isEmpty)
          const Row(children: [Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 18), SizedBox(width: 8), Text('No errors in the last 7 days', style: TextStyle(fontSize: 12.5))])
        else
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              leading: const Icon(Icons.error_rounded, color: Color(0xFFEF4444)),
              title: Text('${x['errorCount']} problem${x['errorCount'] == 1 ? '' : 's'} in the last 7 days', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFFEF4444))),
              children: [
                for (final e in errs)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${e['label']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${e['error']} · ${_ago((e['t'] as num).toInt())}', maxLines: 2, overflow: TextOverflow.ellipsis),
                  ),
              ],
            ),
          ),
      ]),
    );
  }

  // ---------- favourites ----------
  Widget _favorites() => ListenableBuilder(
        listenable: Favorites.I,
        builder: (context, _) => _card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _title('Favourites', trailing: const Icon(Icons.star_rounded, color: Brand.gold, size: 20)),
            if (Favorites.I.paths.isEmpty)
              const Text('Open a folder and tap ☆ at the top to pin it here.', style: TextStyle(color: Colors.grey, fontSize: 12.5))
            else
              for (final p in Favorites.I.paths)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const FileTypeIcon(name: 'f', type: 'dir', size: 36),
                  title: Text(p.split('/').last, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('/$p', maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => widget.open(p),
                  trailing: IconButton(
                    tooltip: 'Remove from favourites',
                    icon: const Icon(Icons.star_rounded, color: Brand.gold),
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: const Text('Remove from favourites?'),
                          content: Text('“${p.split('/').last}” is only removed from this list — the folder and its files stay.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
                          ],
                        ),
                      );
                      if (ok == true) Favorites.I.toggle(p);
                    },
                  ),
                ),
          ]),
        ),
      );

  // ---------- recently added ----------
  Widget _recent() {
    final items = ((r?['recent'] as List?) ?? []).map((e) => CloudItem.fromJson(Map<String, dynamic>.from(e))).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return _card(
      pad: const EdgeInsets.fromLTRB(16, 16, 0, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(right: 16), child: _title('Recently added')),
        SizedBox(
          height: 96,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: items.length,
            padding: const EdgeInsets.only(right: 16),
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final it = items[i];
              return GestureDetector(
                onTap: () {
                  final media = items.where((x) => x.kind == 'image' || x.kind == 'video').toList();
                  if (it.kind == 'image' || it.kind == 'video') {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => MediaViewer(items: media, index: media.indexOf(it))));
                  } else {
                    widget.open(it.path.substring(0, it.path.lastIndexOf('/')));
                  }
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 96,
                    child: Stack(fit: StackFit.expand, children: [
                      it.thumb != null
                          ? RetryImage(Api.I.url(it.thumb!), cacheWidth: 240, fallback: () => FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: 40))
                          : Container(color: Colors.grey.withOpacity(.15), child: Center(child: FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: 40))),
                      if (it.kind == 'video') const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white70, size: 30)),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
