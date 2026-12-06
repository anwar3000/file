import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';

/// ORGANISE LIBRARY: one tidy photo library — <drive>/Photos/<phone or camera>/<year>/<month>,
/// Screenshots / WhatsApp / Other apart, identical copies kept once (extras to "Duplicates (review)").
/// Step 1 plan (nothing moves) → step 2 move (after you confirm) → Undo puts everything back.
class OrganizeScreen extends StatefulWidget {
  const OrganizeScreen({super.key});
  @override
  State<OrganizeScreen> createState() => _OrganizeScreenState();
}

class _OrganizeScreenState extends State<OrganizeScreen> {
  Map<String, dynamic> j = {};
  List<CloudItem> drives = [];
  String? drive;
  Timer? t;
  String? err;

  @override
  void initState() {
    super.initState();
    _drives();
    _poll();
    t = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  @override
  void dispose() { t?.cancel(); super.dispose(); }

  Future<void> _drives() async {
    try {
      final all = (await Api.I.list('')).where((d) => d.isDrive && d.kind != 'usb' && d.ok).toList();
      setState(() {
        drives = all;
        drive ??= (all.where((d) => d.backup).firstOrNull ?? (all.toList()..sort((a, b) => b.free.compareTo(a.free))).firstOrNull)?.name;   // the backup drive (e.g. BIG1)
      });
    } catch (e) { setState(() => err = '$e'); }
  }

  Future<void> _poll() async {
    try { final r = await Api.I.get('org_status'); if (mounted) setState(() => j = r); } catch (_) {}
  }

  bool get running => j['running'] == true;
  Map<String, dynamic>? get plan => j['mode'] == 'plan' && j['running'] != true ? (j['plan'] as Map?)?.cast<String, dynamic>() : null;

  Future<void> _do(String action, [Map<String, dynamic> body = const {}]) async {
    setState(() => err = null);
    try { await Api.I.post(action, body); await Future.delayed(const Duration(milliseconds: 600)); _poll(); } catch (e) { setState(() => err = '$e'); }
  }

  Future<void> _run() async {
    final p = plan!;
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Move the files now?'),
      content: Text('${p['files']} files (${fmtSize(p['bytes'] ?? 0)}) are moved into /${p['dest']}, sorted by phone or camera and month. '
          '${p['dups'] ?? 0} identical copies go to "Duplicates (review)" — nothing is deleted. '
          'Albums and share links follow the files. You can undo it afterwards.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Move files')),
      ],
    ));
    if (ok == true) _do('org_run', {'confirm': 'yes'});
  }

  Future<void> _undo() async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Undo the tidy-up?'),
      content: const Text('Every file that was moved goes back to the folder it came from. Nothing is deleted.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Undo')),
      ],
    ));
    if (ok == true) _do('org_undo');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = plan;
    final pr = (j['progress'] as Map?)?.cast<String, dynamic>();
    final res = (j['result'] as Map?)?.cast<String, dynamic>();
    final groups = ((p?['groups'] as Map?) ?? const {}).cast<String, dynamic>();
    final albums = ((p?['albums'] as Map?) ?? const {}).cast<String, dynamic>();
    return Scaffold(
      appBar: AppBar(title: const Text('Organise photo library')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        // the picture: scattered folders → one library
        Card(child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            const Icon(Icons.folder_copy_rounded, size: 40, color: Colors.orange),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 10), child: Icon(Icons.arrow_forward_rounded)),
            const Icon(Icons.photo_library_rounded, size: 40, color: Colors.blue),
            const SizedBox(width: 14),
            Expanded(child: Text('Photos from every phone, camera and folder go into one library:\n/Photos / phone or camera / year / month\n'
                'Screenshots, WhatsApp and Other stay apart. Identical copies are kept once.', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13))),
          ]),
        )),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: drive,
          decoration: const InputDecoration(labelText: 'Put the library on', border: OutlineInputBorder(), isDense: true),
          items: [for (final d in drives) DropdownMenuItem(value: d.name, child: Text('${d.name} · ${fmtSize(d.free)} free'))],
          onChanged: running ? null : (v) => setState(() => drive = v),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: FilledButton.tonalIcon(
            onPressed: running || drive == null ? null : () => _do('org_plan', {'drive': drive}),
            icon: const Icon(Icons.preview_rounded), label: Text(p == null ? '1. Make a plan' : 'Make a new plan'),
          )),
          if (j['canUndo'] == true && !running) ...[
            const SizedBox(width: 8),
            OutlinedButton.icon(onPressed: _undo, icon: const Icon(Icons.undo_rounded), label: const Text('Undo last')),
          ],
        ]),
        if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: TextStyle(color: cs.error))),
        // working
        if (running) ...[
          const SizedBox(height: 16),
          Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${j['phase'] ?? 'Working…'}', style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: pr != null && (pr['total'] ?? 0) > 0 ? (pr['done'] / pr['total']).clamp(0.0, 1.0) : null),
            if (pr != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(
                '${pr['done']} of ${pr['total']} · moved ${pr['moved']}${(pr['failed'] ?? 0) > 0 ? ' · ${pr['failed']} could not be moved' : ''}'
                '${(pr['eta'] ?? 0) > 0 ? ' · ~${((pr['eta'] as num) / 60).ceil()} min left' : ''}', style: const TextStyle(fontSize: 12.5))),
            if (pr?['current'] != null) Text('${pr!['current']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: () => _do('org_stop'), icon: const Icon(Icons.stop_rounded), label: const Text('Stop'))),
          ]))),
        ],
        // the plan
        if (p != null) ...[
          const SizedBox(height: 16),
          Text('The plan — nothing has moved yet', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('${p['files']} files · ${fmtSize(p['bytes'] ?? 0)} → /${p['dest']}${(p['already'] ?? 0) > 0 ? ' · ${p['already']} already in place' : ''}',
              style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(height: 8),
          Card(child: Column(children: [
            for (final e in groups.entries)
              ListTile(
                dense: true,
                leading: Icon(e.key == 'Screenshots' ? Icons.screenshot_rounded
                    : e.key == 'Duplicates (review)' ? Icons.content_copy_rounded
                    : ['WhatsApp', 'Telegram', 'Instagram', 'Snapchat', 'Messenger', 'Facebook', 'Downloads', 'Received'].contains(e.key) ? Icons.forum_rounded
                    : e.key == 'Other' ? Icons.image_rounded : Icons.photo_camera_rounded,
                    color: e.key == 'Duplicates (review)' ? Colors.orange : null),
                title: Text(e.key == 'Duplicates (review)' ? 'Identical copies → Duplicates (review)' : e.key, style: const TextStyle(fontWeight: FontWeight.w600)),
                trailing: Text('${e.value['files']} · ${fmtSize(e.value['bytes'] ?? 0)}'),
              ),
          ])),
          if (albums.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Named folders kept as albums (${p['albumCount']})', style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 4, children: [for (final e in albums.entries) Chip(visualDensity: VisualDensity.compact, avatar: const Icon(Icons.photo_album_rounded, size: 16), label: Text('${e.key} · ${e.value}'))]),
          ],
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Examples', style: TextStyle(fontWeight: FontWeight.w600)),
            children: [
              for (final x in (p['examples'] as List? ?? const []))
                ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text('/${x[0]}', style: const TextStyle(fontSize: 12.5)), subtitle: Text('→ /${x[1]}', style: const TextStyle(fontSize: 12.5))),
            ],
          ),
          const SizedBox(height: 10),
          FilledButton.icon(onPressed: _run, icon: const Icon(Icons.drive_file_move_rounded), label: Text('2. Move ${p['files']} files')),
        ],
        // done
        if (!running && res != null && j['mode'] == 'run') ...[
          const SizedBox(height: 16),
          Card(child: ListTile(
            leading: Icon((res['failed'] ?? 0) == 0 ? Icons.check_circle_rounded : Icons.warning_amber_rounded, color: (res['failed'] ?? 0) == 0 ? Colors.green : Colors.orange),
            title: Text('${j['phase']}'),
            subtitle: Text('${res['albums'] ?? 0} albums made from named folders. Review "Duplicates (review)" when you like — delete it from Files if you do not need the extra copies.'),
          )),
        ],
        if (!running && j['mode'] == 'undo' && j['phase'] != null)
          Padding(padding: const EdgeInsets.only(top: 16), child: Card(child: ListTile(leading: const Icon(Icons.undo_rounded), title: Text('${j['phase']}')))),
      ]),
    );
  }
}
