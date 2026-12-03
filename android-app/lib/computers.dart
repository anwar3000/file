import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';

/// Computer backup card (admin): MacBook / PC folders → Pi Cloud with Syncthing, backup only.
/// Shows Pi Cloud's ID, computers asking to connect (Accept), and each computer's folders.
class ComputersCard extends StatefulWidget {
  const ComputersCard({super.key});
  @override
  State<ComputersCard> createState() => _ComputersCardState();
}

class _ComputersCardState extends State<ComputersCard> {
  Map<String, dynamic>? j;
  bool busy = false;
  bool steps = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('computers');
      if (mounted) setState(() => j = r);
    } catch (_) {}
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _accept(Map p) async {
    final ctl = TextEditingController(text: (p['name'] ?? '').toString().isEmpty ? 'MacBook' : p['name']);
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Back up this computer?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${p['address'] ?? ''}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 8),
          TextField(controller: ctl, decoration: const InputDecoration(labelText: 'Name (its folder in Pi Cloud)', border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Accept')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    setState(() => busy = true);
    try {
      await Api.I.post('computer_accept', {'id': p['id'], 'name': name});
      _toast('$name added — now share folders from the computer');
    } catch (e) { _toast('$e'); }
    if (mounted) setState(() => busy = false);
    _load();
  }

  Future<void> _remove(Map c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Stop backing up ${c['name']}?'),
        content: const Text('The computer is disconnected. Everything already backed up stays in Pi Cloud — no files are deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(d, true), child: const Text('Stop backup')),
        ],
      ),
    );
    if (ok != true) return;
    try { await Api.I.post('computer_remove', {'id': c['id']}); } catch (e) { _toast('$e'); }
    _load();
  }

  String _ago(int t) {
    if (t <= 0) return 'never';
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t * 1000));
    if (d.inMinutes < 2) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }

  @override
  Widget build(BuildContext context) {
    final x = j;
    if (x == null) return const SizedBox.shrink();
    final installed = x['installed'] == true;
    final pending = ((x['pending'] as List?) ?? []).cast<Map>();
    final comps = ((x['computers'] as List?) ?? []).cast<Map>();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(color: Colors.indigo.withOpacity(.15), borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.laptop_mac_rounded, color: Colors.indigo),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Computer backup', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                Text(installed ? 'MacBook / PC folders → ${x['drive'] ?? ''} / Computers · backup only' : 'MacBook / PC folders → Pi Cloud',
                    style: const TextStyle(color: Colors.grey, fontSize: 12)),
              ]),
            ),
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
          ]),
          const SizedBox(height: 8),
          if (!installed) ...[
            const Text('Not set up yet. Run once on the server:', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 4),
            const SelectableText('cd ~/pi-cloud && git pull && sudo bash pi-setup/syncthing.sh',
                style: TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ] else if (x['running'] != true) ...[
            Text('The backup service is not answering: ${x['error'] ?? ''}', style: const TextStyle(color: Colors.red, fontSize: 13)),
            const SelectableText('sudo systemctl restart picloud-syncthing', style: TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ] else ...[
            // Pi Cloud's ID: the computer needs it once
            const Text('Pi Cloud’s ID', style: TextStyle(fontSize: 12, color: Colors.grey)),
            Row(children: [
              Expanded(child: SelectableText('${x['myId']}', style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5))),
              IconButton(
                tooltip: 'Copy',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () { Clipboard.setData(ClipboardData(text: '${x['myId']}')); _toast('ID copied'); },
              ),
            ]),
            for (final p in pending)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Colors.amber.withOpacity(.15), borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  const Icon(Icons.laptop_rounded),
                  const SizedBox(width: 8),
                  Expanded(child: Text('“${p['name']}” wants to back up here', style: const TextStyle(fontWeight: FontWeight.w600))),
                  FilledButton(onPressed: busy ? null : () => _accept(p), child: const Text('Accept')),
                ]),
              ),
            for (final c in comps) ...[
              const Divider(height: 20),
              Row(children: [
                Icon(Icons.circle, size: 10, color: c['connected'] == true ? Colors.green : Colors.grey),
                const SizedBox(width: 8),
                Expanded(child: Text('${c['name']}', style: const TextStyle(fontWeight: FontWeight.w700))),
                Text(c['connected'] == true ? 'connected' : 'last seen ${_ago((c['lastSeen'] as num?)?.toInt() ?? 0)}',
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
                PopupMenuButton<String>(
                  onSelected: (v) => _remove(c),
                  itemBuilder: (_) => const [PopupMenuItem(value: 'rm', child: Text('Stop backing up…', style: TextStyle(color: Colors.red)))],
                ),
              ]),
              if (((c['folders'] as List?) ?? []).isEmpty)
                const Text('No folders yet — on the computer, share a folder with “Pi Cloud” (Folder Type: Send Only).',
                    style: TextStyle(fontSize: 12, color: Colors.grey)),
              for (final f in ((c['folders'] as List?) ?? []).cast<Map>())
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    (f['need'] ?? 0) > 0 ? Icons.sync_rounded : Icons.check_circle_rounded,
                    color: (f['need'] ?? 0) > 0 ? Colors.orange : Colors.green,
                  ),
                  title: Text('${f['label']}  ·  ${fmtSize((f['bytes'] ?? 0) as num)} · ${f['files']} files'),
                  subtitle: Text((f['need'] ?? 0) > 0
                      ? 'Receiving ${fmtSize(f['need'] as num)}…  ·  /${f['path']}'
                      : '${(f['lastFile'] ?? '') != '' ? 'Last: ${f['lastFile']} ${_ago((f['lastAt'] as num?)?.toInt() ?? 0)}  ·  ' : ''}/${f['path']}',
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
            ],
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () => setState(() => steps = !steps),
              icon: Icon(steps ? Icons.expand_less_rounded : Icons.expand_more_rounded),
              label: Text(comps.isEmpty ? 'How to add your MacBook' : 'Add another computer / folder'),
            ),
            if (steps || (comps.isEmpty && pending.isEmpty)) ...[
              _step(1, 'On the Mac, install Syncthing (the macOS app, it sits in the menu bar).'),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => launchUrl(Uri.parse('https://syncthing.net/downloads/'), mode: LaunchMode.externalApplication),
                  child: const Text('syncthing.net/downloads'),
                ),
              ),
              _step(2, 'In Syncthing on the Mac: “Add Remote Device”, paste Pi Cloud’s ID (copy it above), name it “Pi Cloud”, Save.'),
              _step(3, 'Within a minute the Mac appears here as “wants to back up” — tap Accept.'),
              _step(4, 'On the Mac, for each folder (up to 3–4): “Add Folder” → pick the folder → Folder Type: “Send Only” → Sharing: tick “Pi Cloud” → Save. It appears here and starts copying.'),
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Deleting files on the Mac never deletes them here. Changed files replace the copy here; the old version is kept 30 days (hidden .stversions folder).',
                    style: TextStyle(fontSize: 12, color: Colors.grey)),
              ),
            ],
          ],
        ]),
      ),
    );
  }

  Widget _step(int n, String t) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(radius: 11, backgroundColor: Colors.indigo, child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 12))),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: const TextStyle(fontSize: 13))),
        ]),
      );
}
