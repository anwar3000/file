import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'home.dart' show Favorites;
import 'drivebrowser.dart';
import 'localdrive.dart';
import 'theme.dart';

/// "Places": quick shortcuts on the left — Pi Cloud drives (USB disks on the server in orange), favourites,
/// and this phone's storage + any USB drive / SD card plugged into the phone (found automatically).
class PlacesList extends StatefulWidget {
  final void Function(String path) openCloud; // open a Pi Cloud folder in Files
  final String current; // path open in Files right now (highlighted)
  /// slim icon column inside the side rail; tap the top button (or long-press any icon) for the full list
  final bool compact;
  final VoidCallback? onExpand;
  const PlacesList({super.key, required this.openCloud, this.current = '', this.compact = false, this.onExpand});
  @override
  State<PlacesList> createState() => _PlacesListState();
}

class _PlacesListState extends State<PlacesList> with WidgetsBindingObserver {
  List<CloudItem> drives = [];
  List<PhoneVol> vols = [];
  Timer? _t;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Favorites.I.load();
    _load();
    // drives come and go (plugged / unplugged): look again every few seconds while this is shown
    _t = Timer.periodic(const Duration(seconds: 6), (_) => _vols());
  }

  @override
  void dispose() {
    _t?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) _load(); }

  Future<void> _load() async {
    _vols();
    try {
      final l = (await Api.I.list('')).where((d) => d.isDrive).toList();
      if (mounted) setState(() => drives = l);
    } catch (_) {}
  }

  Future<void> _vols() async {
    final v = await PhoneVol.list();
    if (mounted && (v.length != vols.length || v.map((x) => x.path).join() != vols.map((x) => x.path).join())) {
      setState(() => vols = v);
      // a USB disk plugged into the server shows up in the drives list too
      try {
        final l = (await Api.I.list('')).where((d) => d.isDrive).toList();
        if (mounted) setState(() => drives = l);
      } catch (_) {}
    } else if (mounted) {
      setState(() => vols = v);
    }
  }

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: .8, color: Colors.grey)),
      );

  Widget _tile({required IconData icon, required Color color, required String title, String? sub, bool on = false, required VoidCallback onTap}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: ListTile(
          dense: true,
          visualDensity: const VisualDensity(vertical: -2),
          selected: on,
          selectedTileColor: Brand.gold.withOpacity(.14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          leading: Icon(icon, color: color, size: 22),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: sub == null ? null : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
          onTap: onTap,
        ),
      );

  void _openVol(PhoneVol v) => Navigator.push(context, MaterialPageRoute(
      builder: (_) => v.primary ? LocalDriveScreen(name: 'Phone storage', root: v.path) : DriveBrowser(name: v.name, root: v.path))).then((_) => _vols());

  /// One slim rail item: coloured icon + short name; long-press opens the full list
  Widget _mini({required IconData icon, required Color color, required String label, required String tip, bool on = false, required VoidCallback onTap}) =>
      Tooltip(
        message: tip,
        waitDuration: const Duration(milliseconds: 400),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          onLongPress: widget.onExpand,
          child: Container(
            width: 60,
            padding: const EdgeInsets.symmetric(vertical: 5),
            decoration: on ? BoxDecoration(color: Brand.gold.withOpacity(.16), borderRadius: BorderRadius.circular(12)) : null,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(height: 2),
              Text(label, maxLines: 1, overflow: TextOverflow.clip, style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );

  String _short(String s) => s.length <= 7 ? s : '${s.substring(0, 6)}…';

  Widget _compact(String cur) {
    bool under(String p) => cur == p || cur.startsWith('$p/');
    return SingleChildScrollView(
      child: Column(children: [
        IconButton(tooltip: 'Places', icon: const Icon(Icons.menu_open_rounded), onPressed: widget.onExpand),
        _mini(icon: Icons.home_rounded, color: Brand.gold, label: 'Home', tip: 'Home', on: cur.isEmpty, onTap: () => widget.openCloud('')),
        for (final d in drives)
          _mini(
            icon: d.kind == 'usb' ? Icons.usb_rounded : Icons.storage_rounded,
            color: !d.ok ? Colors.red : d.kind == 'usb' ? const Color(0xFFF97316) : const Color(0xFF10B981),
            label: _short(d.name),
            tip: '${d.name} · ${d.ok ? '${fmtSize(d.free)} free' : 'not available'}',
            on: under(d.path),
            onTap: () => widget.openCloud(d.path),
          ),
        for (final p in Favorites.I.paths.take(4))
          _mini(icon: Icons.star_rounded, color: Brand.gold, label: _short(p.split('/').last), tip: p, on: cur == p, onTap: () => widget.openCloud(p)),
        const Padding(padding: EdgeInsets.symmetric(vertical: 4), child: SizedBox(width: 36, child: Divider(height: 1))),
        for (final v in vols)
          _mini(
            icon: v.primary ? Icons.smartphone_rounded : Icons.usb_rounded,
            color: v.primary ? Colors.blueGrey : const Color(0xFFF97316),
            label: v.primary ? 'Phone' : _short(v.name),
            tip: '${v.primary ? 'Phone storage' : v.name} · ${fmtSize(v.free)} free',
            onTap: () => _openVol(v),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cur = widget.current;
    if (widget.compact) return ListenableBuilder(listenable: Favorites.I, builder: (_, __) => _compact(cur));
    bool under(String p) => cur == p || cur.startsWith('$p/');
    return ListenableBuilder(
      listenable: Favorites.I,
      builder: (context, _) => ListView(padding: const EdgeInsets.only(bottom: 16), children: [
        _head('Pi Cloud'),
        _tile(icon: Icons.home_rounded, color: Brand.gold, title: 'Home', on: cur.isEmpty, onTap: () => widget.openCloud('')),
        for (final d in drives)
          _tile(
            icon: d.kind == 'usb' ? Icons.usb_rounded : Icons.storage_rounded,
            color: !d.ok ? Colors.red : d.kind == 'usb' ? const Color(0xFFF97316) : const Color(0xFF10B981),
            title: d.name,
            sub: d.ok ? '${fmtSize(d.free)} free' : 'not available',
            on: under(d.path),
            onTap: () => widget.openCloud(d.path),
          ),
        if (Favorites.I.paths.isNotEmpty) _head('Favourites'),
        for (final p in Favorites.I.paths)
          _tile(icon: Icons.star_rounded, color: Brand.gold, title: p.split('/').last, sub: p.split('/').first, on: cur == p, onTap: () => widget.openCloud(p)),
        _head('On this phone'),
        for (final v in vols)
          _tile(
            icon: v.primary ? Icons.smartphone_rounded : Icons.usb_rounded,
            color: v.primary ? Colors.blueGrey : const Color(0xFFF97316),
            title: v.primary ? 'Phone storage' : v.name,
            sub: '${fmtSize(v.free)} free of ${fmtSize(v.total)}${v.readOnly ? ' · read only' : ''}',
            // USB drive / SD card: Photos · Videos · Albums · Files (offline). Phone storage: files (the phone's Gallery shows its photos)
            onTap: () => _openVol(v),
          ),
        if (vols.where((v) => !v.primary).isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 2, 16, 0),
            child: Text('Plug in a USB drive or SD card — it appears here.', style: TextStyle(fontSize: 11, color: Colors.grey)),
          ),
      ]),
    );
  }
}
