import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';

/// Immich photo app next to Pi Cloud (admin): install steps, running / paused, Start, Pause, Remove,
/// and the photo folders to add in Immich as read-only "external libraries".
class ImmichScreen extends StatefulWidget {
  const ImmichScreen({super.key});
  @override
  State<ImmichScreen> createState() => _ImmichScreenState();
}

class _ImmichScreenState extends State<ImmichScreen> {
  Map<String, dynamic>? j;
  bool busy = false;
  String? err;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load([String? doIt]) async {
    try {
      final r = doIt == null ? await Api.I.get('immich', null, const Duration(seconds: 40)) : await Api.I.post('immich', {'do': doIt}, const Duration(seconds: 320));
      if (mounted) setState(() { j = r; err = null; });
    } catch (e) { if (mounted) setState(() => err = '$e'); }
  }

  Future<bool> _ask(String title, String body, String ok, {bool danger = false}) async =>
      await showDialog<bool>(context: context, builder: (c) => AlertDialog(title: Text(title), content: Text(body), actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(style: danger ? FilledButton.styleFrom(backgroundColor: Colors.red) : null, onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ])) == true;

  Future<void> _do(String d) async {
    if (d == 'remove' && !await _ask('Remove Immich?', 'Immich is stopped and removed from the server. Your photos are NOT touched, and its database stays in /srv/immich so it can come back later.', 'Remove', danger: true)) return;
    if (d == 'stop' && !await _ask('Pause Immich?', 'It stops and frees its memory and CPU. It stays paused after a restart until you press Start.', 'Pause')) return;
    setState(() => busy = true);
    await _load(d);
    if (mounted) setState(() => busy = false);
  }

  /// Link: paste an Immich API key once → Pi Cloud makes the "Pi Cloud" library with the BIG1 folders and scans it
  Future<void> _link() async {
    final ctl = TextEditingController();
    final key = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Link Pi Cloud with Immich'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('In Immich (web, signed in as the admin): click your picture top-right → Account Settings → API Keys → New API Key '
              '(all permissions) → copy it and paste here. It is kept only on the server.'),
          const SizedBox(height: 10),
          TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'API key', border: OutlineInputBorder())),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Link & add BIG1'))],
      ),
    );
    if (key == null || key.isEmpty) return;
    await _post({'do': 'link', 'key': key}, 'Linked — Immich is now reading your photo folders');
  }

  Future<void> _post(Map<String, dynamic> body, String ok) async {
    setState(() => busy = true);
    try {
      final r = await Api.I.post('immich', body, const Duration(seconds: 90));
      if (mounted) { setState(() { j = r; err = null; }); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok))); }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), duration: const Duration(seconds: 8)));
    }
    if (mounted) setState(() => busy = false);
  }

  Widget _libCard(ColorScheme cs) {
    final linked = j?['linked'] == true;
    final st = (j?['libStats'] as Map?) ?? const {};
    final paths = ((j?['libPaths'] as List?) ?? const []).map((e) => '$e').toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(linked ? Icons.link_rounded : Icons.link_off_rounded, color: linked ? Colors.green : Colors.orange),
            const SizedBox(width: 8),
            Expanded(child: Text(linked ? 'Pi Cloud library in Immich' : 'Your BIG1 photos are not in Immich yet',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5))),
          ]),
          const SizedBox(height: 6),
          if (!linked) ...[
            const Text('Immich only shows what the phone sent it until it is told about your Pi Cloud folders. '
                'Link once and Pi Cloud adds the BIG1 photo folders for you (read-only) and starts the scan.'),
            const SizedBox(height: 10),
            FilledButton.icon(onPressed: busy || j?['state'] != 'running' ? null : _link, icon: const Icon(Icons.link_rounded), label: const Text('Link with Immich')),
            if (j?['state'] != 'running') const Text('Start Immich first.', style: TextStyle(fontSize: 12, color: Colors.grey)),
          ] else ...[
            if (st.isNotEmpty)
              Text('${st['photos'] ?? 0} photos · ${st['videos'] ?? 0} videos found so far${(st['usage'] ?? 0) is num && (st['usage'] ?? 0) > 0 ? ' · ${fmtSize(st['usage'] as num)}' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            if (j?['libError'] != null) Text('${j!['libError']}', style: TextStyle(color: cs.error, fontSize: 12)),
            const SizedBox(height: 4),
            for (final p in paths) Text('• $p', style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            const SizedBox(height: 4),
            const Text('The first scan of a big drive takes hours (faces and smart search after that). Immich also re-scans every night by itself.',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
            Wrap(spacing: 6, children: [
              FilledButton.tonalIcon(onPressed: busy ? null : () => _post({'do': 'sync'}, 'Scanning again — new photos appear in Immich soon'),
                  icon: const Icon(Icons.sync_rounded), label: const Text('Update folders & scan now')),
              TextButton(onPressed: busy ? null : _link, child: const Text('New API key')),
            ]),
          ],
        ]),
      ),
    );
  }

  void _copy(String t) { Clipboard.setData(ClipboardData(text: t)); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copied: $t'))); }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final host = Uri.parse(Api.I.base).host;
    final url = 'http://$host:2283';
    final inst = j?['installed'] == true;
    final on = j?['state'] == 'running';
    final folders = ((j?['folders'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    Widget step(String n, String t, [Widget? extra]) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(radius: 12, backgroundColor: cs.primary, child: Text(n, style: TextStyle(fontSize: 12, color: cs.onPrimary, fontWeight: FontWeight.bold))),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(t), if (extra != null) extra])),
          ]),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('Immich photos')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Text('Immich is a Google-Photos-style app: faces, smart search ("car at sunset"), map, memories and shared albums. '
              'It shows your Pi Cloud photos read-only — it can never change or delete them.', style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(height: 12),
          if (j == null && err == null) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
          if (err != null) Text(err!, style: TextStyle(color: cs.error)),
          if (j != null && !inst) ...[
            Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Not installed yet', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(height: 6),
              const Text('Run this once on the server (SSH). It installs Docker if needed and takes about 10 minutes:'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
                child: Row(children: [
                  const Expanded(child: SelectableText('cd ~/pi-cloud && git pull && sudo bash pi-setup/immich.sh', style: TextStyle(fontFamily: 'monospace', fontSize: 13))),
                  IconButton(icon: const Icon(Icons.copy_rounded), onPressed: () => _copy('cd ~/pi-cloud && git pull && sudo bash pi-setup/immich.sh')),
                ]),
              ),
              const SizedBox(height: 6),
              TextButton.icon(onPressed: _load, icon: const Icon(Icons.refresh_rounded), label: const Text('Check again')),
            ]))),
          ],
          if (inst) Card(child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.photo_library_rounded, color: Color(0xFF4250AF), size: 30),
                const SizedBox(width: 12),
                const Expanded(child: Text('Immich', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                Chip(label: Text(on ? 'Running' : 'Paused', style: const TextStyle(color: Colors.white, fontSize: 12)), backgroundColor: on ? Colors.green : Colors.red, visualDensity: VisualDensity.compact),
              ]),
              if (on && (j!['mem'] ?? '') != '') Text('Using ${j!['mem']} memory', style: const TextStyle(fontSize: 12, color: Colors.grey)),
              Wrap(spacing: 4, children: [
                if (busy) const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                if (!busy && on) TextButton.icon(onPressed: () => _do('stop'), icon: const Icon(Icons.pause_rounded), label: const Text('Pause')),
                if (!busy && !on) FilledButton.icon(onPressed: () => _do('start'), icon: const Icon(Icons.play_arrow_rounded), label: const Text('Start')),
                if (!busy && on) TextButton.icon(onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication), icon: const Icon(Icons.open_in_new_rounded), label: const Text('Open')),
                if (!busy) TextButton.icon(style: TextButton.styleFrom(foregroundColor: Colors.red), onPressed: () => _do('remove'), icon: const Icon(Icons.delete_outline_rounded), label: const Text('Remove')),
              ]),
            ]),
          )),
          if (inst) ...[const SizedBox(height: 8), _libCard(cs)],
          if (inst) ...[
            const SizedBox(height: 12),
            Text('Set it up (by hand)', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            step('1', 'Open $url (at home) and create the admin account.'),
            step('2', 'Administration → External Libraries → Create library → Add path. Add each of these folders (tap to copy):',
                Column(children: [
                  for (final f in folders)
                    ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.folder_rounded, size: 20),
                        title: Text('${f['path']}', style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5)),
                        subtitle: Text('/${f['rel']}', style: const TextStyle(fontSize: 11.5)),
                        trailing: const Icon(Icons.copy_rounded, size: 18), onTap: () => _copy('${f['path']}')),
                  const Text('These come from your photo-library drives (Settings → Photos & videos → Drives & folders). Added BIG2 later? Add its folders here too.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                  const Text('Then "Scan". The first scan of a big library (faces, smart search) runs for hours at low priority.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                ])),
            step('3', 'Phone: install the Immich app (Play Store) and enter $url — or your Cloudflare address outside home. '
                'Leave its Backup OFF: Pi Cloud already backs up the phone to BIG1, Immich would keep a second copy.'),
            step('4', 'Outside home: Cloudflare → tunnel cloud.thepetals → Public hostname: photos.thepetals.cc → http://localhost:2283.'),
          ],
        ]),
      ),
    );
  }
}
