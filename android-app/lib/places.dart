import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'backup.dart';
import 'drivebrowser.dart';
import 'home.dart' show Favorites;
import 'liveload.dart';
import 'localdrive.dart';
import 'main.dart' show signOut;
import 'perf.dart';
import 'sharelinks.dart';
import 'settings.dart';
import 'theme.dart';
import 'usbdisks.dart' show UsbActions;

/// The one side menu: Browse · Pi Cloud drives · This phone · Manage.
/// [compact] = slim rail of icons (big screen); otherwise the full menu with names (drawer / extra-wide screen).
class SideNav extends StatefulWidget {
  final bool compact;
  final bool inDrawer; // close the drawer before doing anything
  final int tab; // 0 Files · 1 Photos · 2 Server · 3 TV
  final void Function(int tab) onTab;
  final void Function(String path) openCloud;
  final String current; // folder open in Files (highlighted)
  final VoidCallback? onExpand;
  final VoidCallback? onHide; // big screen: tuck the side menu away
  const SideNav({
    super.key,
    required this.compact,
    this.inDrawer = false,
    required this.tab,
    required this.onTab,
    required this.openCloud,
    this.current = '',
    this.onExpand,
    this.onHide,
  });
  @override
  State<SideNav> createState() => _SideNavState();
}

class _SideNavState extends State<SideNav> with WidgetsBindingObserver {
  List<CloudItem> drives = [];
  List<PhoneVol> vols = [];
  Timer? _t;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Favorites.I.load();
    _load();
    _t = Timer.periodic(const Duration(seconds: 6), (_) => _vols()); // drives plugged / unplugged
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
    final changed = v.map((x) => x.path).join() != vols.map((x) => x.path).join();
    if (!mounted) return;
    setState(() => vols = v);
    if (changed) {
      try {
        final l = (await Api.I.list('')).where((d) => d.isDrive).toList();
        if (mounted) setState(() => drives = l);
      } catch (_) {}
    }
  }

  // ---- actions (close the drawer first) ----
  void _do(VoidCallback f) {
    if (widget.inDrawer) Navigator.of(context).pop();
    f();
  }

  void _push(Widget Function() page) {
    final nav = Navigator.of(context);
    if (widget.inDrawer) nav.pop();
    nav.push(MaterialPageRoute(builder: (_) => page())).then((_) => _vols());
  }

  void _openVol(PhoneVol v) => _push(() => v.primary ? LocalDriveScreen(name: 'Phone storage', root: v.path) : DriveBrowser(name: v.name, root: v.path));

  // ---- one item, two looks ----
  Widget _item({required IconData icon, required Color color, required String label, String? sub, bool on = false,
      required VoidCallback onTap, Widget? trailing}) {
    final sel = Brand.gold.withOpacity(.18);
    if (widget.compact) {
      return Tooltip(
        message: sub == null ? label : '$label · $sub',
        waitDuration: const Duration(milliseconds: 400),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          // slim bar: the first tap opens the full menu, you pick there
          onTap: widget.onExpand ?? onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 48, height: 30,
                decoration: BoxDecoration(color: on ? sel : Colors.transparent, borderRadius: BorderRadius.circular(15)),
                child: Icon(icon, color: color, size: 21),
              ),
              const SizedBox(height: 2),
              SizedBox(
                width: 70,
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 10, fontWeight: on ? FontWeight.w800 : FontWeight.w600)),
              ),
            ]),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -2),
        selected: on,
        selectedTileColor: sel,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: Container(
          width: 34, height: 34,
          decoration: BoxDecoration(color: color.withOpacity(.14), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: color, size: 19),
        ),
        title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        subtitle: sub == null ? null : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }

  Widget _section(String t) => widget.compact
      ? Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
          child: Row(children: [
            const Expanded(child: Divider(height: 1)),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 7.5, letterSpacing: .6, color: Colors.grey))),
            const Expanded(child: Divider(height: 1)),
          ]),
        )
      : Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 16, 4),
          child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: .9, color: Colors.grey)),
        );

  String _short(String s) => s.length <= 9 ? s : '${s.substring(0, 8)}…';

  void _perf() {
    if (widget.inDrawer) Navigator.of(context).pop();
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PerfScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final cur = widget.current;
    final t = widget.tab;
    bool under(String p) => t == 0 && (cur == p || cur.startsWith('$p/'));
    final usb = vols.where((v) => !v.primary).toList();
    const green = Color(0xFF10B981), orange = Color(0xFFF97316);

    final head = widget.compact
        // the Menu button: on top, easy to find
        ? Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Column(children: [
              Material(
                color: Brand.gold.withOpacity(.16),
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: widget.onExpand,
                  child: const SizedBox(width: 56, height: 44, child: Icon(Icons.menu_rounded, color: Brand.gold, size: 26)),
                ),
              ),
              const SizedBox(height: 2),
              const Text('Menu', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Brand.gold)),
            ]),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 8, 4),
            child: Column(children: [
              Row(children: [
                // tap the logo: who is signed in, performance, sign out
                Expanded(
                  child: PopupMenuButton<String>(
                    tooltip: 'Account',
                    position: PopupMenuPosition.under,
                    onSelected: (v) {
                      if (v == 'out') signOut(context);
                      if (v == 'perf') _perf();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(enabled: false, child: Text('Signed in as ${Api.I.user}', style: const TextStyle(fontWeight: FontWeight.w700))),
                      const PopupMenuItem(value: 'perf', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.speed_rounded), title: Text('Server performance'))),
                      const PopupMenuItem(value: 'out', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.logout_rounded), title: Text('Sign out'))),
                    ],
                    child: const Row(children: [
                      O2Logo(size: 36),
                      SizedBox(width: 10),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Pi Cloud', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                          Text('by Oxygen IoT', style: TextStyle(color: Brand.gold, fontSize: 11)),
                        ]),
                      ),
                    ]),
                  ),
                ),
                if (widget.inDrawer) IconButton(tooltip: 'Close', icon: const Icon(Icons.menu_open_rounded), onPressed: () => Navigator.of(context).pop()),
                if (!widget.inDrawer && widget.onHide != null)
                  IconButton(tooltip: 'Hide the menu', icon: const Icon(Icons.chevron_left_rounded), onPressed: widget.onHide),
              ]),
              // server load: tap for the performance page
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _perf,
                child: const Padding(padding: EdgeInsets.only(top: 8, right: 8), child: StripLoad()),
              ),
            ]),
          );

    final list = ListenableBuilder(
      listenable: Favorites.I,
      builder: (context, _) => ListView(padding: EdgeInsets.zero, children: [
        // ---- anything plugged in comes first ----
        if (usb.isNotEmpty || drives.any((d) => d.kind == 'usb')) ...[
          _section('Plugged in'),
          for (final v in usb)
            _item(
              icon: Icons.usb_rounded,
              color: orange,
              label: widget.compact ? _short(v.name) : v.name,
              sub: 'On this phone · ${fmtSize(v.free)} free of ${fmtSize(v.total)}',
              onTap: () => _openVol(v),
              trailing: IconButton(tooltip: 'Eject', icon: const Icon(Icons.eject_rounded, color: orange), onPressed: () => ejectDrive(context, v.name)),
            ),
          for (final d in drives.where((d) => d.kind == 'usb'))
            _item(
              icon: Icons.settings_input_hdmi_rounded,
              color: orange,
              label: widget.compact ? _short(d.name) : d.name,
              sub: 'On the server · ${d.ok ? '${fmtSize(d.free)} free' : 'not available'}',
              on: under(d.path),
              onTap: () => _do(() => widget.openCloud(d.path)),
              trailing: IconButton(
                tooltip: 'Eject (safely remove from the server)',
                icon: const Icon(Icons.eject_rounded, color: orange),
                onPressed: () async { if (await UsbActions.eject(context, {'name': d.name})) _load(); },
              ),
            ),
          if (usb.length > 1)
            _item(icon: Icons.swap_horiz_rounded, color: orange, label: widget.compact ? 'Transfer' : 'Drives & transfer',
                sub: '${usb.length} plugged in · camera → drive', onTap: () => _push(() => const DrivesScreen())),
          if (usb.isNotEmpty && widget.compact)
            _item(icon: Icons.eject_rounded, color: orange, label: 'Eject', sub: 'Safely remove a USB drive',
                onTap: () => ejectDrive(context, usb.length == 1 ? usb.first.name : 'the drive')),
        ],
        _section('Browse'),
        _item(icon: Icons.home_rounded, color: Brand.gold, label: 'Home', on: t == 0 && cur.isEmpty, onTap: () => _do(() => widget.openCloud(''))),
        _item(icon: Icons.photo_library_rounded, color: const Color(0xFFEC4899), label: 'Photos', on: t == 1, onTap: () => _do(() => widget.onTab(1))),
        _item(icon: Icons.movie_filter_rounded, color: const Color(0xFFE11D48), label: 'Reels', sub: 'Describe it, it makes it', on: t == 2, onTap: () => _do(() => widget.onTab(2))),
        _item(icon: Icons.tv_rounded, color: const Color(0xFF8B5CF6), label: 'TV', on: t == 3, onTap: () => _do(() => widget.onTab(3))),
        _item(icon: Icons.sd_card_rounded, color: orange, label: 'Import', sub: 'Camera / SD card → drive / Pi Cloud', on: t == 4, onTap: () => _do(() => widget.onTab(4))),
        _section('Pi Cloud'),
        for (final d in drives.where((d) => d.kind != 'usb'))
          _item(
            icon: Icons.storage_rounded,
            color: !d.ok ? Colors.red : green,
            label: widget.compact ? _short(d.name) : d.name,
            sub: d.ok ? '${fmtSize(d.free)} free' : 'not available',
            on: under(d.path),
            onTap: () => _do(() => widget.openCloud(d.path)),
          ),
        for (final p in Favorites.I.paths.take(widget.compact ? 4 : 20))
          _item(icon: Icons.star_rounded, color: Brand.gold, label: widget.compact ? _short(p.split('/').last) : p.split('/').last,
              sub: p.split('/').first, on: t == 0 && cur == p, onTap: () => _do(() => widget.openCloud(p))),
        _section('This phone'),
        for (final v in vols.where((v) => v.primary))
          _item(icon: Icons.smartphone_rounded, color: Colors.blueGrey, label: widget.compact ? 'Phone' : 'Phone storage',
              sub: '${fmtSize(v.free)} free of ${fmtSize(v.total)}', onTap: () => _openVol(v)),
        _item(icon: Icons.cloud_upload_rounded, color: const Color(0xFF3B82F6), label: 'Backup', sub: 'Phone → Pi Cloud / USB',
            onTap: () => _push(() => const BackupScreen())),
        if (usb.isEmpty && !widget.compact)
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 2, 16, 0),
            child: Text('Plug in a USB drive, SD card or camera — it appears at the top.', style: TextStyle(fontSize: 11, color: Colors.grey)),
          ),
        _section('App'),
        _item(icon: Icons.link_rounded, color: Colors.indigo, label: 'Share links', sub: 'Shared by link · copy, send, remove',
            onTap: () => _push(() => const ShareLinksScreen())),
        _item(icon: Icons.settings_rounded, color: Colors.teal, label: 'Settings', sub: 'Server, connection, update, disks…',
            onTap: () => _push(() => const SettingsScreen())),
        const SizedBox(height: 8),
      ]),
    );

    final col = Column(children: [
      head,
      Expanded(child: list),
      // server load + sign out
      // (full menu: load and sign out are at the top, under the logo)
      if (widget.compact)
        (MediaQuery.sizeOf(context).height > 560 ? const Padding(padding: EdgeInsets.only(top: 6), child: RailLoad()) : const SizedBox.shrink()),
      if (widget.compact)
        IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout_rounded, size: 20), onPressed: widget.onExpand ?? () => signOut(context)),
    ]);
    // slim bar: a tap anywhere on it (gaps, gauges) opens the full menu
    return widget.compact && widget.onExpand != null
        ? GestureDetector(behavior: HitTestBehavior.translucent, onTap: widget.onExpand, child: col)
        : col;
  }
}
