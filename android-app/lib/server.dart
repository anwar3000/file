import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'duplicates.dart';
import 'conn.dart';
import 'gdrive.dart';
import 'update.dart';
import 'theme.dart';
import 'uploads.dart';
import 'computers.dart';
import 'sync.dart';
import 'usbdisks.dart';
import 'perf.dart';
import 'netsettings.dart';
import 'jellyfin.dart';

const kAppVersion = '1.9.20';

/// Server dashboard: live Pi load, drives with free space, and (for admins)
/// add / edit / remove drives and users from the phone.
class ServerScreen extends StatefulWidget {
  const ServerScreen({super.key});
  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends State<ServerScreen> {
  Map<String, dynamic>? st;
  List<Map<String, dynamic>> users = [];
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load(full: true);
    // refresh every 5 s, only while this screen is visible
    timer = Timer.periodic(const Duration(seconds: 5), (_) { if (mounted && TickerMode.of(context)) _load(); });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool full = false}) async {
    try {
      final s = await Api.I.status();
      if (!mounted) return;
      setState(() { st = s; error = null; });
      if (full && s['admin'] == true) {
        final u = await Api.I.users();
        if (mounted) setState(() => users = u);
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<bool> _confirm(String title, String body, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red),
                onPressed: () => Navigator.pop(c, true), child: Text(ok)),
          ],
        ),
      ) ==
      true;

  // ---------- UI helpers ----------

  Widget _card(String label, String value, double? p, String sub, IconData ic, List<Color> g) => Container(
        margin: const EdgeInsets.all(3),
        padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: g, begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Row(children: [
            Icon(ic, color: Colors.white, size: 13),
            const SizedBox(width: 4),
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.clip, style: const TextStyle(color: Colors.white70, fontSize: 10.5, fontWeight: FontWeight.w600))),
          ]),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
              child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold))),
          if (p != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: (p / 100).clamp(0.0, 1.0).toDouble(), minHeight: 4, color: Colors.white, backgroundColor: Colors.white24),
            ),
        ]),
      );

  // ---- storage graphics ----
  static Color _useColor(double p) => p >= 90 ? const Color(0xFFEF4444) : p >= 75 ? const Color(0xFFF59E0B) : const Color(0xFF10B981);

  Widget _donut(double p, double size, {double stroke = 7, double font = 13}) => SizedBox(
        width: size,
        height: size,
        child: Stack(alignment: Alignment.center, children: [
          SizedBox.expand(
            child: CircularProgressIndicator(
              value: (p / 100).clamp(0.0, 1.0).toDouble(),
              strokeWidth: stroke,
              strokeCap: StrokeCap.round,
              color: _useColor(p),
              backgroundColor: _useColor(p).withOpacity(0.15),
            ),
          ),
          Text('${p.toStringAsFixed(0)}%', style: TextStyle(fontSize: font, fontWeight: FontWeight.bold)),
        ]),
      );

  /// Whole-storage summary: one ring for all disks together + a coloured bar per disk.
  Widget _storageSummary(List drives) {
    final disks = <String, Map>{};
    for (final d in drives) {
      if (d['ok'] == false || d['usb'] == true) continue; // plugged-in USB disks are shown separately
      disks.putIfAbsent('${d['mount'] ?? d['name']}', () => d as Map); // drives on the same disk counted once
    }
    num total = 0, free = 0;
    for (final d in disks.values) { total += d['total'] as num; free += d['free'] as num; }
    final used = total - free;
    final p = _pct(used, total);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          _donut(p, 86, stroke: 10, font: 18),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Storage', style: TextStyle(fontSize: 13, color: Colors.grey, fontWeight: FontWeight.w600)),
              Text('${fmtSize(free)} free', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: _useColor(p))),
              Text('${fmtSize(used)} used of ${fmtSize(total)}${disks.length > 1 ? ' · ${disks.length} disks' : ''}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 8),
              // used / free bar
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  height: 12,
                  child: Row(children: [
                    if (used > 0) Expanded(flex: (used / (total > 0 ? total : 1) * 1000).round().clamp(1, 1000), child: Container(color: _useColor(p))),
                    if (free > 0) Expanded(flex: (free / (total > 0 ? total : 1) * 1000).round().clamp(1, 1000), child: Container(color: _useColor(p).withOpacity(0.15))),
                  ]),
                ),
              ),
              const SizedBox(height: 4),
              Row(children: [
                _dot(_useColor(p)), const Text(' Used   ', style: TextStyle(fontSize: 11)),
                _dot(_useColor(p).withOpacity(0.25)), const Text(' Free', style: TextStyle(fontSize: 11)),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

  bool _showImport(dynamic j) {
    if (j is! Map || j['src'] == null) return false;
    if (j['running'] == true) return true;
    final f = (j['finished'] as num?)?.toInt() ?? 0;
    return f > 0 && DateTime.now().millisecondsSinceEpoch ~/ 1000 - f < 3600; // result stays for an hour
  }

  Widget _dot(Color c) => Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)));

  String _uptime(int s) {
    final d = s ~/ 86400, h = s % 86400 ~/ 3600, m = s % 3600 ~/ 60;
    return '${d > 0 ? '${d}d ' : ''}${h}h ${m}m';
  }

  double _pct(num a, num b) => b > 0 ? (a / b * 100).toDouble() : 0.0;

  @override
  Widget build(BuildContext context) {
    final s = st;
    final admin = s?['admin'] == true;
    return Scaffold(
      appBar: AppBar(title: Text(s == null ? 'Server' : 'Server · ${s['host']}'), actions: [
        TextButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PerfScreen())),
          icon: const Icon(Icons.show_chart_rounded),
          label: const Text('Performance'),
        ),
      ]),
      floatingActionButton: admin
          ? FloatingActionButton.extended(onPressed: () => _driveDialog(null), icon: const Icon(Icons.add), label: const Text('Add drive'))
          : null,
      body: s == null
          ? Center(child: error != null ? Text(error!) : const CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => _load(full: true),
              child: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
                // compact live tiles in one row (half the old height) — tap for graphs
                GestureDetector(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PerfScreen())),
                  child: SizedBox(
                  height: MediaQuery.of(context).size.width > 600 ? 84 : 74,
                  child: Row(children: [for (final c in _cards(s)) Expanded(child: c)]),
                )),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
                  child: Text('${s['model']} · up ${_uptime(s['uptime'] ?? 0)} · live',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.grey, fontSize: 11)),
                ),
                _storageSummary(s['drives'] as List),
                if (_showImport(s['import'])) ImportCard(Map<String, dynamic>.from(s['import']), onChanged: _load),
                const _Header('Drives'),
                for (final d in (s['drives'] as List)) _driveTile(d as Map<String, dynamic>, admin),
                if (((s['missing'] as List?) ?? []).isNotEmpty)
                  Card(
                    color: const Color(0xFFFFF7ED),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('⚠ Server check', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFB45309))),
                        for (final m in (s['missing'] as List)) SelectableText('• $m', style: const TextStyle(fontSize: 12, color: Color(0xFF7C2D12))),
                      ]),
                    ),
                  ),
                if ((s['throttled'] ?? '') != '' && s['throttled'] != 'throttled=0x0')
                  const Padding(
                    padding: EdgeInsets.all(4),
                    child: Text('⚠ The Pi is being throttled (power supply or heat).', style: TextStyle(color: Colors.orange)),
                  ),
                _connectionCard(),
                _appCard(),
                const _Header('Tools'),
                if (admin) const JellyfinCard(),
                if (admin) const ComputersCard(),
                Card(
                  child: ListTile(
                    leading: Container(width: 40, height: 40,
                        decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF6366F1), Color(0xFF06B6D4)]), borderRadius: BorderRadius.circular(11)),
                        child: const Icon(Icons.show_chart_rounded, color: Colors.white)),
                    title: const Text('Performance graphs'),
                    subtitle: const Text('CPU, RAM, network, disk, temperature: live and last 7 days'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PerfScreen())),
                  ),
                ),
                if (admin)
                  Card(
                    child: ListTile(
                      leading: Container(width: 40, height: 40,
                          decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF4285F4), Color(0xFF34A853)]), borderRadius: BorderRadius.circular(11)),
                          child: const Icon(Icons.add_to_drive_rounded, color: Colors.white)),
                      title: const Text('Google Drive & Photos import'),
                      subtitle: const Text('Copy Google Drive, and Google Photos via Takeout'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GDriveScreen())),
                    ),
                  ),
                if (admin)
                  Card(
                    child: ListTile(
                      leading: Container(width: 40, height: 40,
                          decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF0EA5E9), Color(0xFF2563EB)]), borderRadius: BorderRadius.circular(11)),
                          child: const Icon(Icons.lan_rounded, color: Colors.white)),
                      title: const Text('Network (fixed IP)'),
                      subtitle: const Text('Cable and Wi-Fi addresses of the server'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const NetScreen())),
                    ),
                  ),
                if (admin)
                  Card(
                    child: ListTile(
                      leading: const FileTypeIcon(name: 'disks', type: 'drive', kind: 'usb', size: 40),
                      title: const Text('Disks & format'),
                      subtitle: const Text('See every disk plugged into the server, format new ones'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DisksScreen())).then((_) => _load()),
                    ),
                  ),
                Card(
                  child: ListTile(
                    leading: const FileTypeIcon(name: 'dup', type: 'drive', size: 40),
                    title: const Text('Find duplicate files'),
                    subtitle: const Text('Free space by deleting extra copies'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DuplicatesScreen())).then((_) => _load()),
                  ),
                ),
                if (admin) ...[
                  _Header('Users', action: TextButton.icon(onPressed: () => _userDialog(null), icon: const Icon(Icons.person_add), label: const Text('Add'))),
                  for (final u in users) _userTile(u),
                ],
                const BrandFooter(kAppVersion),
              ]),
            ),
    );
  }

  Widget _connectionCard() => ListenableBuilder(
        listenable: Api.I.connection,
        builder: (context, _) {
          final local = Api.I.usingLocal;
          final m = Api.I.mode.value;
          return Card(
            child: ListTile(
              leading: Icon(local ? Icons.home_rounded : Icons.cloud_rounded, color: local ? Brand.green : Brand.blue, size: 30),
              title: Text('${local ? 'Home network: direct, fastest' : 'Internet via Cloudflare'}  ·  ${m == 'auto' ? 'Auto' : m == 'local' ? 'Home only' : 'Cloud only'}'),
              subtitle: Text(Api.I.localServer.isEmpty ? 'Tap to set your home address for faster transfers' : 'Home address: ${Api.I.localServer}'),
              trailing: const Icon(Icons.swap_horiz_rounded),
              onTap: () => showConnSheet(context),
            ),
          );
        },
      );

  Widget _appCard() => Card(
        child: Column(children: [
          ListTile(
            leading: const O2Logo(size: 40),
            title: const Text('Pi Cloud app  ·  v$kAppVersion'),
            subtitle: const Text('Check for a new version and install it'),
            trailing: const Icon(Icons.system_update_rounded),
            onTap: () => Updater.check(context, kAppVersion),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(children: [
              const Icon(Icons.palette_outlined, size: 20),
              const SizedBox(width: 10),
              const Expanded(child: Text('Theme')),
              ValueListenableBuilder<ThemeMode>(
                valueListenable: ThemeChoice.mode,
                builder: (_, m, __) => SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: ThemeMode.system, label: Text('Auto')),
                    ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                  ],
                  selected: {m},
                  onSelectionChanged: (v) => ThemeChoice.set(v.first),
                ),
              ),
            ]),
          ),
        ]),
      );

  List<Widget> _cards(Map<String, dynamic> s) {
    final cpu = (s['cpu'] as num?)?.toDouble();
    final load = (s['load'] as List).map((e) => (e as num).toDouble()).toList();
    final cores = (s['cores'] as num).toInt();
    final temp = (s['temp'] as num?)?.toDouble();
    final mem = s['mem'] as Map<String, dynamic>;
    final memP = _pct(mem['used'], mem['total']);
    return [
      _card('CPU', cpu == null ? '–' : '${cpu.toStringAsFixed(0)}%', cpu ?? 0, '$cores cores', Icons.memory_rounded, const [Color(0xFF6366F1), Color(0xFF8B5CF6)]),
      _card('Load', load[0].toStringAsFixed(2), (load[0] / cores * 100).clamp(0.0, 100.0).toDouble(), load.map((e) => e.toStringAsFixed(2)).join(' / '),
          Icons.speed_rounded, const [Color(0xFF06B6D4), Color(0xFF3B82F6)]),
      _card('Temp', temp == null ? '–' : '${temp.toStringAsFixed(1)} °C', temp == null ? 0 : temp / 85 * 100,
          temp == null ? 'no sensor' : (temp >= 80 ? '🔥 Too hot' : temp >= 70 ? 'Warm' : 'OK'), Icons.thermostat_rounded,
          temp != null && temp >= 70 ? const [Color(0xFFF59E0B), Color(0xFFEF4444)] : const [Color(0xFF10B981), Color(0xFF059669)]),
      _card('RAM', '${memP.toStringAsFixed(0)}%', memP, '${fmtSize(mem['used'])} of ${fmtSize(mem['total'])}', Icons.developer_board_rounded,
          const [Color(0xFFEC4899), Color(0xFF8B5CF6)]),
    ];
  }

  Widget _driveTile(Map<String, dynamic> d, bool admin) {
    final total = (d['total'] as num).toInt(), free = (d['free'] as num).toInt();
    final used = total - free;
    final ok = d['ok'] != false;
    final p = _pct(used, total);
    final usb = d['usb'] == true;
    return Card(
      color: usb ? kUsbColor.withOpacity(0.10) : null,
      shape: usb ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: kUsbColor, width: 1.5)) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            usb
                ? const FileTypeIcon(name: 'usb', type: 'drive', kind: 'usb', size: 48)
                : ok ? _donut(p, 48, stroke: 6, font: 11) : const Icon(Icons.warning_amber, color: Colors.red, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d['name'], style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                if (ok) Text('${fmtSize(free)} free', style: TextStyle(fontWeight: FontWeight.w600, color: _useColor(p))),
              ]),
            ),
            if (d['backup'] == true) const Chip(label: Text('📷 backup'), visualDensity: VisualDensity.compact),
            if (usb) const Chip(label: Text('USB', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), backgroundColor: kUsbColor, visualDensity: VisualDensity.compact),
            if (admin && !usb)
              PopupMenuButton<String>(
                onSelected: (v) => v == 'edit' ? _driveDialog(d) : _removeDrive(d['name']),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                  PopupMenuItem(value: 'del', child: Text('Remove', style: TextStyle(color: Colors.red))),
                ],
              ),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 6),
              Text(ok ? '${fmtSize(used)} used of ${fmtSize(total)}' : 'Not available — disk missing or not writable',
                  style: TextStyle(fontSize: 12, color: ok ? null : Colors.red)),
              if (d['dir'] != null) Text('${d['dir']}${d['mount'] != null ? '  ·  disk ${d['mount']}' : ''}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
              if (d['sd'] == true)
                const Text('⚠ On the SD card, not a separate disk — is the HDD mounted?', style: TextStyle(color: Colors.orange, fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              if (ok)
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: LinearProgressIndicator(value: (p / 100).clamp(0.0, 1.0).toDouble(), minHeight: 8,
                      color: usb ? kUsbColor : _useColor(p), backgroundColor: (usb ? kUsbColor : _useColor(p)).withOpacity(0.15)),
                ),
              if (usb) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: kUsbColor),
                    onPressed: () => UsbActions.import(context, d, (st?['drives'] as List?) ?? []).then((_) => _load()),
                    icon: const Icon(Icons.download_for_offline_rounded),
                    label: const Text('Import photos & videos'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: kUsbColor),
                    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SyncScreen(usb: d['name']))).then((_) => _load()),
                    icon: const Icon(Icons.sync_rounded),
                    label: const Text('Sync with Pi Cloud'),
                  ),
                  if (admin)
                    OutlinedButton.icon(
                      onPressed: () async { if (await UsbActions.keep(context, d)) _load(); },
                      icon: const Icon(Icons.push_pin_rounded),
                      label: const Text('Keep as drive'),
                    ),
                  if (admin)
                    OutlinedButton.icon(
                      onPressed: () async { if (await UsbActions.eject(context, d)) _load(); },
                      icon: const Icon(Icons.eject_rounded),
                      label: const Text('Eject'),
                    ),
                ]),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _userTile(Map<String, dynamic> u) {
    final drives = (u['drives'] as List).cast<String>();
    final me = u['name'] == Api.I.user;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.person),
        title: Text('${u['name']}${u['admin'] == true ? '  · admin' : ''}'),
        subtitle: Text('Drives: ${drives.isEmpty ? 'all' : drives.join(', ')}${(u['home'] ?? '') != '' ? ' · own folder /${u['home']}' : ''}'),
        trailing: PopupMenuButton<String>(
          onSelected: (v) async {
            if (v == 'edit') return _userDialog(u);
            if (await _confirm('Delete user "${u['name']}"?', 'They can no longer sign in. Their files are kept.', 'Delete')) {
              try { await Api.I.userDelete(u['name']); _toast('User deleted'); _load(full: true); } catch (e) { _toast('$e'); }
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'edit', child: Text('Edit')),
            if (!me) const PopupMenuItem(value: 'del', child: Text('Delete', style: TextStyle(color: Colors.red))),
          ],
        ),
      ),
    );
  }

  // ---------- actions ----------
  Future<void> _removeDrive(String name) async {
    if (!await _confirm('Remove drive "$name"?',
        'It disappears from Pi Cloud for everyone. Files on the disk are NOT deleted — you can add it back later.', 'Remove')) return;
    try { await Api.I.driveDelete(name); _toast('Drive removed'); _load(); } catch (e) { _toast('$e'); }
  }

  Future<void> _driveDialog(Map<String, dynamic>? d) async {
    final name = TextEditingController(text: d?['name'] ?? '');
    final dir = TextEditingController(text: d?['dir'] ?? '');
    bool backup = d?['backup'] == true;
    final res = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(d == null ? 'Add drive' : 'Edit drive'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Name in the app', hintText: 'USB Disk')),
              const SizedBox(height: 8),
              TextField(controller: dir, decoration: const InputDecoration(labelText: 'Folder on the Pi', hintText: '/mnt/usb/picloud')),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Browse the Pi…'),
                  onPressed: () async {
                    final p = await showDialog<String>(context: c, builder: (_) => const PiFolderPicker());
                    if (p != null) set(() => dir.text = p);
                  },
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: backup,
                onChanged: (v) => set(() => backup = v ?? false),
                title: const Text('Phone photo & video backup goes here'),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (res != true) return;
    try {
      await Api.I.driveSave({'orig': d?['name'] ?? '', 'name': name.text.trim(), 'dir': dir.text.trim(), 'backup': backup ? '1' : '0'});
      _toast('Drive saved');
      _load(full: true);
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _userDialog(Map<String, dynamic>? u) async {
    final name = TextEditingController(text: u?['name'] ?? '');
    final pass = TextEditingController();
    final home = TextEditingController(text: u?['home'] ?? '');
    final drives = <String>{...((u?['drives'] as List?)?.cast<String>() ?? [])};
    bool admin = u?['admin'] == true;
    final allDrives = ((st?['drives'] as List?) ?? []).map((d) => d['name'] as String).toList();
    final res = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(u == null ? 'Add user' : 'Edit ${u['name']}'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (u == null) TextField(controller: name, decoration: const InputDecoration(labelText: 'Username')),
              TextField(controller: pass, obscureText: true,
                  decoration: InputDecoration(labelText: u == null ? 'Password (min 6)' : 'New password (empty = keep)')),
              TextField(controller: home, decoration: const InputDecoration(labelText: 'Own folder (optional)')),
              const SizedBox(height: 10),
              const Text('Drives (none ticked = all)', style: TextStyle(color: Colors.grey)),
              for (final dn in allDrives)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero, dense: true, value: drives.contains(dn), title: Text(dn),
                  onChanged: (v) => set(() => v == true ? drives.add(dn) : drives.remove(dn)),
                ),
              SwitchListTile(contentPadding: EdgeInsets.zero, value: admin, onChanged: (v) => set(() => admin = v),
                  title: const Text('Admin'), subtitle: const Text('Can manage drives and users')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (res != true) return;
    try {
      await Api.I.userSave({'name': name.text.trim(), 'pass': pass.text, 'home': home.text.trim(), 'drives': drives.toList(), 'admin': admin ? '1' : '0'});
      _toast('User saved');
      _load(full: true);
    } catch (e) {
      _toast('$e');
    }
  }
}

class _Header extends StatelessWidget {
  final String text;
  final Widget? action;
  const _Header(this.text, {this.action});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
        child: Row(children: [
          Expanded(child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
          if (action != null) action!,
        ]),
      );
}

/// Browse folders on the Pi (only inside /mnt, /media, /srv, /home, /data) to pick a drive location.
class PiFolderPicker extends StatefulWidget {
  const PiFolderPicker({super.key});
  @override
  State<PiFolderPicker> createState() => _PiFolderPickerState();
}

class _PiFolderPickerState extends State<PiFolderPicker> {
  String path = '';
  Map<String, dynamic>? data;
  String? error;

  @override
  void initState() {
    super.initState();
    _go('');
  }

  Future<void> _go(String p) async {
    setState(() { data = null; error = null; });
    try {
      final j = await Api.I.fsBrowse(p);
      if (mounted) setState(() { data = j; path = j['path'] ?? ''; });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> _newFolder() async {
    final c = TextEditingController(text: 'picloud');
    final n = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New folder name'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
    if (n != null && n.isNotEmpty && mounted) Navigator.pop(context, '$path/${n.replaceAll('/', '')}');
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    final dirs = (d?['dirs'] as List?) ?? [];
    final disks = path.isEmpty ? ((d?['disks'] as List?) ?? []).where((x) => x['system'] != true).toList() : [];
    return AlertDialog(
      title: Text(path.isEmpty ? 'Choose a location' : path, style: const TextStyle(fontSize: 16)),
      content: SizedBox(
        width: double.maxFinite,
        height: 360,
        child: d == null
            ? Center(child: error != null ? Text(error!) : const CircularProgressIndicator())
            : ListView(children: [
                if (path.isNotEmpty) ...[
                  Text('${fmtSize(d['free'] ?? 0)} free of ${fmtSize(d['total'] ?? 0)}', style: const TextStyle(color: Colors.grey)),
                  ListTile(leading: const Icon(Icons.arrow_upward), title: const Text('Up'),
                      onTap: () => _go(path.substring(0, path.lastIndexOf('/')))),
                ],
                for (final k in disks)
                  ListTile(leading: const Icon(Icons.usb, color: Colors.indigo), title: Text(k['mount']),
                      subtitle: Text('${k['fs']} · ${fmtSize(k['free'])} free of ${fmtSize(k['total'])}'), onTap: () => _go(k['mount'])),
                for (final x in dirs)
                  ListTile(leading: const Icon(Icons.folder, color: Color(0xFFF59E0B)), title: Text(x['name']), onTap: () => _go(x['path'])),
                if (dirs.isEmpty && disks.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No folders here', style: TextStyle(color: Colors.grey))),
              ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (path.isNotEmpty) TextButton(onPressed: _newFolder, child: const Text('New folder')),
        if (path.isNotEmpty) FilledButton(onPressed: () => Navigator.pop(context, path), child: const Text('Use this')),
      ],
    );
  }
}
