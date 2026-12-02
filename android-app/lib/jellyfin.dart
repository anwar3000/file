import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';

/// Jellyfin media server card (admin): running / paused, Start, Pause, Remove. Hidden when not installed.
class JellyfinCard extends StatefulWidget {
  const JellyfinCard({super.key});
  @override
  State<JellyfinCard> createState() => _JellyfinCardState();
}

class _JellyfinCardState extends State<JellyfinCard> {
  Map<String, dynamic>? j;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load([String? doIt]) async {
    try {
      final r = doIt == null ? await Api.I.get('jellyfin') : await Api.I.post('jellyfin', {'do': doIt}, const Duration(seconds: 150));
      if (mounted) setState(() => j = r);
    } catch (e) {
      if (mounted && doIt != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<bool> _ask(String title, String body, String ok, {bool danger = false}) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(title), content: Text(body), actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: danger ? FilledButton.styleFrom(backgroundColor: Colors.red) : null, onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ]),
      ) ==
      true;

  Future<void> _do(String d) async {
    if (d == 'remove' && !await _ask('Remove Jellyfin?', 'Jellyfin is removed from the server. Your videos are NOT deleted, and its settings stay, so it can be installed again later.', 'Remove', danger: true)) return;
    if (d == 'stop' && !await _ask('Pause Jellyfin?', 'It stops and frees its memory. It stays paused after a restart until you press Start.', 'Pause')) return;
    setState(() => busy = true);
    await _load(d);
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    if (j == null || j!['installed'] != true) return const SizedBox.shrink();
    final on = j!['state'] == 'running';
    final host = Uri.parse(Api.I.base).host;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.movie_filter_rounded, color: Color(0xFF8B5CF6), size: 30),
            const SizedBox(width: 12),
            const Expanded(child: Text('Jellyfin media server', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
            Chip(
              label: Text(on ? 'Running' : 'Paused', style: const TextStyle(color: Colors.white, fontSize: 12)),
              backgroundColor: on ? Colors.green : Colors.red,
              visualDensity: VisualDensity.compact,
            ),
          ]),
          if (on) Text('Using ${j!['mem'] ?? '?'} memory', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          Wrap(spacing: 4, children: [
            if (busy) const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
            if (!busy && on) TextButton.icon(onPressed: () => _do('stop'), icon: const Icon(Icons.pause_rounded), label: const Text('Pause')),
            if (!busy && !on) FilledButton.icon(onPressed: () => _do('start'), icon: const Icon(Icons.play_arrow_rounded), label: const Text('Start')),
            if (!busy && on && Api.I.usingLocal)
              TextButton.icon(onPressed: () => launchUrl(Uri.parse('http://$host:8096'), mode: LaunchMode.externalApplication), icon: const Icon(Icons.open_in_new_rounded), label: const Text('Open')),
            if (!busy) TextButton.icon(style: TextButton.styleFrom(foregroundColor: Colors.red), onPressed: () => _do('remove'), icon: const Icon(Icons.delete_outline_rounded), label: const Text('Remove')),
          ]),
        ]),
      ),
    );
  }
}
