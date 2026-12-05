import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'usbdisks.dart' show DisksScreen, UsbActions;
import 'xferstats.dart';

/// MOVE A DRIVE (admin): copy a whole Pi Cloud drive (e.g. "WD 01") into a folder on a bigger drive,
/// check every file, then switch the drive name over so albums, favourites and backups keep working.
/// The old disk is released afterwards and can be formatted in Disks & format.
class MoveDriveScreen extends StatefulWidget {
  const MoveDriveScreen({super.key});
  @override
  State<MoveDriveScreen> createState() => _MoveDriveScreenState();
}

class _MoveDriveScreenState extends State<MoveDriveScreen> {
  List<CloudItem> drives = [];
  bool usbWaiting = false;
  List<CloudItem> usbs = []; // a USB disk is plugged in but not kept as a drive yet
  String? from, to;
  Map<String, dynamic> job = {};
  Timer? t;
  bool busy = false;
  String? err;

  @override
  void initState() {
    super.initState();
    _load();
    t = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  @override
  void dispose() { t?.cancel(); super.dispose(); }

  Future<void> _load() async {
    try {
      final all = (await Api.I.list('')).where((d) => d.isDrive).toList();
      setState(() {
        drives = all.where((d) => d.kind != 'usb' && d.ok).toList();
        usbWaiting = all.any((d) => d.kind == 'usb');
        usbs = all.where((d) => d.kind == 'usb').toList();
        to ??= drives.isEmpty ? null : (drives.toList()..sort((a, b) => b.total.compareTo(a.total))).first.name;
      });
    } catch (e) { setState(() => err = '$e'); }
    _poll();
  }

  Future<void> _poll() async {
    try { final j = await Api.I.get('usb_import_status'); if (mounted) setState(() => job = j); } catch (_) {}
  }

  bool get _isMove => job['layout'] == 'drive';
  bool get _running => _isMove && job['running'] == true;

  Future<void> _start() async {
    if (from == null || to == null || from == to) return;
    final src = drives.firstWhere((d) => d.name == from), dst = drives.firstWhere((d) => d.name == to);
    final used = src.total - src.free;
    if (used > dst.free) {
      _msg('Not enough space on $to: needs ${fmtSize(used)}, free ${fmtSize(dst.free)}');
      return;
    }
    setState(() { busy = true; err = null; });
    try {
      await Api.I.post('drive_move', {'from': from, 'to': to});
      await _poll();
    } catch (e) { setState(() => err = '$e'); }
    setState(() => busy = false);
  }

  Future<void> _switch() async {
    final name = job['moveFrom'] as String? ?? '';
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, ss) => AlertDialog(
      title: Text('Switch "$name" over?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('"$name" will open the checked copy on ${job['moveTo']}. Albums, favourites and backups keep working.\n\n'
            'The old disk is then unmounted and no longer used — nothing on it is deleted. You can format it afterwards in Disks & format.\n\n'
            'Type the drive name to confirm:'),
        const SizedBox(height: 8),
        TextField(controller: ctl, autofocus: true, onChanged: (_) => ss(() {}), decoration: InputDecoration(hintText: name, border: const OutlineInputBorder(), isDense: true)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: ctl.text == name ? () => Navigator.pop(c, true) : null, child: const Text('Switch over')),
      ],
    )));
    if (ok != true) return;
    setState(() => busy = true);
    try {
      final r = await Api.I.post('drive_switch', {'name': name, 'confirm': ctl.text}, const Duration(minutes: 3));
      if (!mounted) return;
      await showDialog(context: context, builder: (c) => AlertDialog(
        title: const Text('Done'),
        content: Text('"$name" now opens ${r['new']}.\n\n${r['note'] ?? ''}\n\n'
            'If Jellyfin or the media server used the old disk, run on the server:\n'
            'sudo bash pi-setup/install.sh  (and jellyfin.sh if you use it)'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK')),
          FilledButton(onPressed: () { Navigator.pop(c); Navigator.push(context, MaterialPageRoute(builder: (_) => const DisksScreen())); },
              child: const Text('Disks & format')),
        ],
      ));
      _load();
    } catch (e) { _msg('$e'); }
    if (mounted) setState(() => busy = false);
  }

  void _msg(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Widget _picker(String label, String? value, void Function(String?) on, {String? exclude}) => DropdownButtonFormField<String>(
        value: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
        items: [
          for (final d in drives)
            if (d.name != exclude)
              DropdownMenuItem(value: d.name, child: Text('${d.name}  ·  ${fmtSize(d.total - d.free)} used, ${fmtSize(d.free)} free', overflow: TextOverflow.ellipsis)),
        ],
        onChanged: _running ? null : on,
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final v = (job['verified'] as Map?)?.cast<String, dynamic>();
    final finished = _isMove && (job['finished'] ?? 0) != 0;
    final total = (job['bytes'] ?? 0) as num, done = (job['doneBytes'] ?? 0) as num;
    return Scaffold(
      appBar: AppBar(title: const Text('Move a drive')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(14), children: [
          Text('Copies a whole drive into a folder on another drive, checks every file, then the drive name opens the copy. '
              'Albums, favourites and backup settings keep working.', style: TextStyle(color: cs.onSurfaceVariant)),
          if (usbWaiting) ...[
            const SizedBox(height: 10),
            Card(color: cs.tertiaryContainer, child: Column(children: [
              const ListTile(leading: Icon(Icons.usb_rounded), title: Text('Disk plugged in, not a Pi Cloud drive yet'),
                  subtitle: Text('Tap Keep as drive and give it a name (e.g. Big1) — it is then mounted at every start. Nothing on it is changed.')),
              for (final u in usbs)
                ListTile(
                  dense: true,
                  title: Text(u.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('${fmtSize(u.total)} · ${fmtSize(u.free)} free'),
                  trailing: FilledButton.icon(
                    onPressed: () async { if (await UsbActions.keep(context, {'name': u.name})) _load(); },
                    icon: const Icon(Icons.push_pin_rounded, size: 18), label: const Text('Keep as drive')),
                ),
            ])),
          ],
          const SizedBox(height: 14),
          _picker('Move this drive', from, (s) => setState(() => from = s), exclude: to),
          const SizedBox(height: 6),
          const Center(child: Icon(Icons.arrow_downward_rounded)),
          const SizedBox(height: 6),
          _picker('Into this drive', to, (s) => setState(() => to = s), exclude: from),
          if (from != null && to != null)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('Goes to: $to/$from/…', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12))),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: busy || _running || from == null || to == null ? null : _start,
            icon: const Icon(Icons.drive_file_move_rounded),
            label: const Text('Start copy & check'),
          ),
          if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: TextStyle(color: cs.error))),
          if (_isMove) ...[
            const SizedBox(height: 18),
            Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${job['moveFrom']}  →  ${job['dest']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(height: 4),
              Text('${job['phase'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
              if (_running && (job['from'] ?? '') != '')
                Padding(padding: const EdgeInsets.only(top: 4), child: Text('${job['from']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: total > 0 ? (done / total).clamp(0, 1).toDouble() : null),
              const SizedBox(height: 6),
              Text('${job['done'] ?? 0} of ${job['files'] ?? 0} files · copied ${job['copied'] ?? 0} · already there ${job['skipped'] ?? 0} · errors ${job['errors'] ?? 0}',
                  style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              XferStats(done: done.toInt(), total: total.toInt(), elapsed: job['elapsed'] ?? 0, left: job['eta'] ?? 0, speed: job['speed'] ?? 0, dark: Theme.of(context).brightness == Brightness.dark),
              if (_running) Row(children: [
                TextButton.icon(onPressed: () => Api.I.post('job_ctl', {'kind': 'import', 'do': (job['paused'] == true || job['paused'] == 1) ? 'resume' : 'pause'}),
                    icon: Icon((job['paused'] == true || job['paused'] == 1) ? Icons.play_arrow_rounded : Icons.pause_rounded), label: Text((job['paused'] == true || job['paused'] == 1) ? 'Resume' : 'Pause')),
                TextButton.icon(onPressed: () => Api.I.post('usb_import_stop', {}), icon: const Icon(Icons.stop_rounded), label: const Text('Stop')),
              ]),
              if (finished && v != null) ...[
                const SizedBox(height: 10),
                Row(children: [
                  Icon(v['ok'] == true ? Icons.verified_rounded : Icons.error_rounded, color: v['ok'] == true ? Colors.green : cs.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text(v['ok'] == true ? 'All ${v['files']} files checked — safe to switch' : '${v['missing']} files differ — run Start again to fix them',
                      style: const TextStyle(fontWeight: FontWeight.w700))),
                ]),
                for (final e in (v['examples'] as List? ?? const []).take(5)) Text('· $e', style: const TextStyle(fontSize: 12)),
              ],
              if (finished && v == null && (job['errors'] ?? 0) != 0)
                const Padding(padding: EdgeInsets.only(top: 8), child: Text('Some files failed to copy — run Start again; files already copied are skipped.')),
              if (finished && v?['ok'] == true) ...[
                const SizedBox(height: 10),
                FilledButton.icon(onPressed: busy ? null : _switch, icon: const Icon(Icons.swap_horiz_rounded), label: Text('Switch "${job['moveFrom']}" over')),
              ],
            ]))),
          ],
          const SizedBox(height: 18),
          Text('Nothing is deleted. After switching, the old disk is just no longer used, so you can format it (e.g. as ext4) and use it as a second copy.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }
}
