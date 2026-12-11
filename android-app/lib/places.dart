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
import 'usbdisks.dart' show UsbActions, DisksScreen;
import 'duplicates.dart';
import 'gdrive.dart';
import 'jellyfin.dart';
import 'netsettings.dart';
import 'server.dart' show ServerScreen, kAppVersion;
import 'sidetools.dart';
import 'smb.dart';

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
  final VoidCallback? onUpload; // "Upload file": into the folder open in Files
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
    this.onUpload,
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

  // Tools / Settings open and close (kept while the app runs)
  static final _open = <String>{};
  /// run a tool from the menu. The drawer closes first, which ends this menu's context, so the tool gets the
  /// app's navigator context instead (it stays alive for the whole dialog → dialog → screen flow).
  void _tool(Future<void> Function(BuildContext) f) {
    final nav = Navigator.of(context);
    if (widget.inDrawer) nav.pop();
    f(nav.context);
  }
  Widget _group(String id, String title, IconData icon, List<Widget> items) {
    if (widget.compact) return _item(icon: icon, color: Colors.teal, label: title, onTap: () {});
    final open = _open.contains(id);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(
        onTap: () => setState(() => open ? _open.remove(id) : _open.add(id)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 18, 6),
          child: Row(children: [
            Expanded(child: Text(title.toUpperCase(), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.2, color: Theme.of(context).hintColor))),
            AnimatedRotation(turns: open ? .25 : 0, duration: const Duration(milliseconds: 150), child: Icon(Icons.chevron_right_rounded, size: 20, color: Theme.of(context).hintColor)),
          ]),
        ),
      ),
      if (open) ...items,
    ]);
  }
  Widget _subhead(String id, String title, IconData icon) => _item(
        icon: icon, color: const Color(0xFFF59E0B), label: title,
        trailing: Icon(_open.contains(id) ? Icons.expand_more_rounded : Icons.chevron_right_rounded),
        onTap: () => setState(() => _open.contains(id) ? _open.remove(id) : _open.add(id)),
      );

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
        // ---- Upload · Files · Photos ----
        _item(icon: Icons.upload_rounded, color: Brand.gold, label: widget.compact ? 'Upload' : 'Upload file', sub: 'Into the folder you are in',
            onTap: () => _do(() => widget.onUpload?.call())),
        _item(icon: Icons.folder_rounded, color: Brand.gold, label: 'Files', on: t == 0 && cur.isEmpty, onTap: () => _do(() => widget.openCloud(''))),
        _item(icon: Icons.photo_library_rounded, color: const Color(0xFFEC4899), label: 'Photos', on: t == 1, onTap: () => _do(() => widget.onTab(1))),
        // ---- Drives ----
        _section('Drives'),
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
        // ---- Tools ----
        _group('tools', 'Tools', Icons.handyman_rounded, [
          _item(icon: Icons.compare_arrows_rounded, color: const Color(0xFF0EA5E9), label: 'Drive compare', sub: 'What is already there, what is missing',
              onTap: () => _tool((c) => compareTool(c))),
          _subhead('copy', 'Copy / Backup', Icons.copy_all_rounded),
          if (_open.contains('copy')) ...[
            _item(icon: Icons.sd_card_rounded, color: orange, label: 'SD card / camera → HDD', sub: 'Photos & videos by month taken',
                onTap: () => _do(() => widget.onTab(4))),
            _item(icon: Icons.content_copy_rounded, color: orange, label: 'HDD → HDD clone', sub: 'A whole drive, same folders',
                onTap: () => _tool((c) => copyTool(c, clone: true))),
            _item(icon: Icons.east_rounded, color: orange, label: 'From → To', sub: 'Any folder to any folder',
                onTap: () => _tool((c) => copyTool(c, clone: false))),
          ],
          if (Api.I.admin)
            _item(icon: Icons.add_to_drive_rounded, color: const Color(0xFF4285F4), label: 'Google Drive sync', sub: 'Google Drive & Takeout import',
                onTap: () => _push(() => const GDriveScreen())),
        ]),
        // ---- Settings ----
        _group('set', 'Settings', Icons.settings_rounded, [
          _item(icon: Icons.speed_rounded, color: const Color(0xFF10B981), label: 'Speed test', sub: 'Phone ⇄ server', onTap: () => _push(() => const SpeedTestScreen())),
          if (Api.I.admin) ...[
            _item(icon: Icons.storage_rounded, color: green, label: 'Drives — edit / remove', sub: 'Add, rename, remove, photo backup drive',
                onTap: () => _push(() => const ServerScreen())),
            _item(icon: Icons.album_rounded, color: const Color(0xFFF97316), label: 'Disk format', sub: 'Disks plugged into the server',
                onTap: () => _push(() => const DisksScreen())),
            _item(icon: Icons.lan_rounded, color: const Color(0xFF2563EB), label: 'Network', sub: 'Server IP address', onTap: () => _push(() => const NetScreen())),
          ],
          _item(icon: Icons.folder_shared_rounded, color: const Color(0xFF8B5CF6), label: 'Network share', sub: 'Mac / Windows / iPhone Files app',
              onTap: () => _push(() => const SmbScreen())),
          if (Api.I.admin)
            _item(icon: Icons.live_tv_rounded, color: const Color(0xFF7C3AED), label: 'Jellyfin', sub: 'Videos on the TV',
                onTap: () => _push(() => Scaffold(appBar: AppBar(title: const Text('Jellyfin')), body: const Padding(padding: EdgeInsets.all(12), child: JellyfinCard())))),
          _item(icon: Icons.content_copy_rounded, color: const Color(0xFFEC4899), label: 'Duplicate finder', sub: 'Free space', onTap: () => _push(() => const DuplicatesScreen())),
          _item(icon: Icons.link_rounded, color: Colors.indigo, label: 'Share links', sub: 'Copy, send, remove', onTap: () => _push(() => const ShareLinksScreen())),
          _item(icon: Icons.show_chart_rounded, color: const Color(0xFF6366F1), label: 'Performance', sub: 'CPU, RAM, disks, temperature', onTap: () => _push(() => const PerfScreen())),
          _item(icon: Icons.system_update_rounded, color: Brand.gold, label: 'Apps — new version', sub: 'You have v$kAppVersion · download the newest',
              onTap: () => _tool((c) => openLatestApp(c))),
          _item(icon: Icons.tune_rounded, color: Colors.teal, label: 'All settings', sub: 'Server, connection, photos, public page…',
              onTap: () => _push(() => const SettingsScreen())),
        ]),
        // ---- TV · Performance · this phone ----
        const SizedBox(height: 6),
        _item(icon: Icons.tv_rounded, color: const Color(0xFF8B5CF6), label: 'TV videos', on: t == 3, onTap: () => _do(() => widget.onTab(3))),
        _item(icon: Icons.show_chart_rounded, color: const Color(0xFF6366F1), label: 'Performance', onTap: () => _push(() => const PerfScreen())),
        _item(icon: Icons.movie_filter_rounded, color: const Color(0xFFE11D48), label: 'Reels', sub: 'Describe it, it makes it', on: t == 2, onTap: () => _do(() => widget.onTab(2))),
        _section('This phone'),
        for (final v in vols.where((v) => v.primary))
          _item(icon: Icons.smartphone_rounded, color: Colors.blueGrey, label: widget.compact ? 'Phone' : 'Phone storage',
              sub: '${fmtSize(v.free)} free of ${fmtSize(v.total)}', onTap: () => _openVol(v)),
        _item(icon: Icons.cloud_upload_rounded, color: const Color(0xFF3B82F6), label: 'Phone backup', sub: 'Phone → Pi Cloud / USB',
            onTap: () => _push(() => const BackupScreen())),
        if (usb.isEmpty && !widget.compact)
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 2, 16, 0),
            child: Text('Plug in a USB drive, SD card or camera — it appears at the top.', style: TextStyle(fontSize: 11, color: Colors.grey)),
          ),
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
