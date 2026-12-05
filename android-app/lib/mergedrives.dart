import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'usbdisks.dart' show DisksScreen, UsbActions;
import 'xferstats.dart';

/// MERGE DRIVES (admin): Main, Disk 02, Disk 03, WD 01 … → one big drive, the SAME folder names, merged.
/// Same file twice = copied once; two different files with one name = both kept ("name (1)").
/// Every file is checked; then "Switch over": the big drive becomes Main, albums / shares / TV follow, old disks released.
class MergeDrivesScreen extends StatefulWidget {
  const MergeDrivesScreen({super.key});
  @override
  State<MergeDrivesScreen> createState() => _MergeDrivesScreenState();
}

class _MergeDrivesScreenState extends State<MergeDrivesScreen> {
  List<CloudItem> drives = [];
  bool usbWaiting = false;
  List<CloudItem> usbs = [];
  String? into;
  final pick = <String>{};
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
        if (into == null && drives.isNotEmpty) {
          into = (drives.toList()..sort((a, b) => b.total.compareTo(a.total))).first.name;
          pick..clear()..addAll(drives.where((d) => d.name != into).map((d) => d.name));
        }
      });
    } catch (e) { setState(() => err = '$e'); }
    _poll();
  }

  Future<void> _poll() async {
    try { final j = await Api.I.get('usb_import_status'); if (mounted) setState(() => job = j); } catch (_) {}
  }

  bool get _isMerge => job['layout'] == 'merge';
  bool get _running => _isMerge && job['running'] == true;
  bool get _paused => job['paused'] == true || job['paused'] == 1;

  int get _need => drives.where((d) => pick.contains(d.name)).fold(0, (a, d) => a + (d.total - d.free));
  CloudItem? get _target => drives.where((d) => d.name == into).firstOrNull;

  Future<void> _start() async {
    final tg = _target;
    if (tg == null || pick.isEmpty) return;
    if (_need > tg.free) {
      final ok = await _ask('Maybe not enough space',
          'The picked drives use about ${fmtSize(_need)} (whole partitions), $into has ${fmtSize(tg.free)} free. '
          'Files that are the same are copied once, so it may still fit — the copy stops by itself if space runs out. Start anyway?', 'Start');
      if (!ok) return;
    }
    setState(() { busy = true; err = null; });
    try {
      await Api.I.post('merge_start', {'sources': pick.toList(), 'to': into});
      await _poll();
    } catch (e) { setState(() => err = '$e'); }
    if (mounted) setState(() => busy = false);
  }

  Future<bool> _ask(String title, String body, String yes) async =>
      await showDialog<bool>(context: context, builder: (c) => AlertDialog(
        title: Text(title), content: Text(body),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes))],
      )) ?? false;

  Future<void> _switch() async {
    final srcs = ((job['sources'] as List?) ?? const []).join(', ');
    final newName = ((job['sources'] as List?) ?? const []).contains('Main') ? 'Main' : '${job['mergeInto']}';
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, ss) => AlertDialog(
      title: const Text('Switch over to the merged drive?'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('• ${job['mergeInto']} becomes "$newName" — all your folders in one place.\n'
            '• $srcs disappear from the drive list.\n'
            '• Albums, share links, the public page, TV and backup settings are pointed at the new place.\n'
            '• The old disks are unmounted (nothing on them is deleted) — format them later in Disks & format.\n'
            '• The NVMe copy of Main stays as it is (a spare).\n\nType MERGE to confirm:'),
        const SizedBox(height: 8),
        TextField(controller: ctl, autofocus: true, textCapitalization: TextCapitalization.characters, onChanged: (_) => ss(() {}),
            decoration: const InputDecoration(hintText: 'MERGE', border: OutlineInputBorder(), isDense: true)),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: ctl.text.trim() == 'MERGE' ? () => Navigator.pop(c, true) : null, child: const Text('Switch over')),
      ],
    )));
    if (ok != true) return;
    setState(() => busy = true);
    try {
      final r = await Api.I.post('merge_switch', {'confirm': 'MERGE'}, const Duration(minutes: 5));
      if (!mounted) return;
      final notes = ((r['notes'] as List?) ?? const []).join('\n');
      await showDialog(context: context, builder: (c) => AlertDialog(
        title: const Text('Merged'),
        content: Text('"${r['name']}" now holds everything (${r['path']}).\n'
            '${r['renamed'] ?? 0} files had a twin with the same name and were kept as "name (1)".\n\n$notes\n\n'
            'On the server run once:  sudo bash pi-setup/install.sh  (and jellyfin.sh if you use it).\n'
            'On the phone: check Phone backup → where it goes.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK')),
          FilledButton(onPressed: () { Navigator.pop(c); Navigator.push(context, MaterialPageRoute(builder: (_) => const DisksScreen())); }, child: const Text('Disks & format')),
        ],
      ));
      into = null;
      _load();
    } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final v = (job['verified'] as Map?)?.cast<String, dynamic>();
    final finished = _isMerge && (job['finished'] ?? 0) != 0;
    final total = (job['bytes'] ?? 0) as num, done = (job['doneBytes'] ?? 0) as num;
    return Scaffold(
      appBar: AppBar(title: const Text('Merge drives')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(14), children: [
          Text('All picked drives go into one drive with the same folder names — e.g. Photos from Main and Photos from Disk 02 become one Photos folder. '
              'The same file is copied once; two different files with the same name are both kept ("name (1)"). Nothing is deleted.',
              style: TextStyle(color: cs.onSurfaceVariant)),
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
          DropdownButtonFormField<String>(
            value: into, isExpanded: true,
            decoration: const InputDecoration(labelText: 'Merge everything into', border: OutlineInputBorder(), isDense: true),
            items: [for (final d in drives) DropdownMenuItem(value: d.name, child: Text('${d.name} · ${fmtSize(d.free)} free of ${fmtSize(d.total)}'))],
            onChanged: _running ? null : (s) => setState(() { into = s; pick.remove(s); }),
          ),
          const SizedBox(height: 10),
          Text('Drives to merge in', style: Theme.of(context).textTheme.titleSmall),
          for (final d in drives.where((d) => d.name != into))
            CheckboxListTile(
              dense: true, contentPadding: EdgeInsets.zero,
              value: pick.contains(d.name),
              onChanged: _running ? null : (x) => setState(() => x == true ? pick.add(d.name) : pick.remove(d.name)),
              title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('${fmtSize(d.total - d.free)} used'),
            ),
          if (pick.isNotEmpty && into != null)
            Text('Result: one drive "${pick.contains('Main') ? 'Main' : into}" with all folders · about ${fmtSize(_need)} to copy',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: busy || _running || pick.isEmpty || into == null ? null : _start,
            icon: const Icon(Icons.merge_rounded),
            label: const Text('Start merge & check'),
          ),
          if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: TextStyle(color: cs.error))),
          if (_isMerge) ...[
            const SizedBox(height: 18),
            Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${job['src']}  →  ${job['mergeInto']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(height: 4),
              Text('${job['phase'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
              if (_running && (job['from'] ?? '') != '')
                Padding(padding: const EdgeInsets.only(top: 4), child: Text('${job['from']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: total > 0 ? (done / total).clamp(0, 1).toDouble() : null),
              const SizedBox(height: 6),
              Text('${job['done'] ?? 0} of ${job['files'] ?? 0} files · copied ${job['copied'] ?? 0} · already there ${job['skipped'] ?? 0} · errors ${job['errors'] ?? 0}', style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              XferStats(done: done.toInt(), total: total.toInt(), elapsed: job['elapsed'] ?? 0, left: job['eta'] ?? 0, speed: job['speed'] ?? 0, dark: Theme.of(context).brightness == Brightness.dark),
              if (_running) Wrap(spacing: 4, children: [
                TextButton.icon(onPressed: () => Api.I.post('job_ctl', {'kind': 'import', 'do': _paused ? 'resume' : 'pause'}),
                    icon: Icon(_paused ? Icons.play_arrow_rounded : Icons.pause_rounded), label: Text(_paused ? 'Resume' : 'Pause')),
                TextButton.icon(onPressed: () => Api.I.post('job_ctl', {'kind': 'import', 'do': 'skipfile'}), icon: const Icon(Icons.skip_next_rounded), label: const Text('Skip file')),
                TextButton.icon(onPressed: () async { if (await _ask('Stop the merge?', 'Files copied so far stay. Start again later and it carries on (copied files are skipped).', 'Stop')) Api.I.get('usb_import_stop'); },
                    icon: const Icon(Icons.stop_rounded), label: const Text('Stop')),
              ]),
              if (finished && v != null) ...[
                const SizedBox(height: 10),
                Row(children: [
                  Icon(v['ok'] == true ? Icons.verified_rounded : Icons.error_rounded, color: v['ok'] == true ? Colors.green : cs.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text(v['ok'] == true ? 'All ${v['files']} files checked — safe to switch' : '${v['missing']} files differ — tap Start again to fix them',
                      style: const TextStyle(fontWeight: FontWeight.w700))),
                ]),
                for (final e in (v['examples'] as List? ?? const []).take(5)) Text('· $e', style: const TextStyle(fontSize: 12)),
              ],
              if (finished && v?['ok'] == true) ...[
                const SizedBox(height: 10),
                FilledButton.icon(onPressed: busy ? null : _switch, icon: const Icon(Icons.swap_horiz_rounded), label: const Text('Switch over')),
              ],
            ]))),
          ],
        ]),
      ),
    );
  }
}
