import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'settings.dart';

/// Videos picked for the TV (Firestick). The TV page only shows these.
class TvScreen extends StatefulWidget {
  const TvScreen({super.key});
  @override
  State<TvScreen> createState() => _TvScreenState();
}

class _TvScreenState extends State<TvScreen> {
  List items = [];
  bool pin = false;
  bool dlna = false;
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await Api.I.tvList();
      if (mounted) setState(() { items = j['items']; pin = j['pin'] == true; dlna = j['dlna'] == true; loading = false; });
    } catch (e) {
      if (mounted) { setState(() => loading = false); _toast('$e'); }
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  String get _tvUrl => '${Api.I.server.replaceFirst(RegExp(r'^https?://'), '')}/tv';
  String get _vlcUrl => '${Api.I.server}/api.php?action=tv_m3u&u=${Api.I.user}&p=YOUR-TV-PIN';

  Future<void> _setPin() async {
    final c = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('TV PIN'),
        content: TextField(controller: c, autofocus: true, keyboardType: TextInputType.number, maxLength: 8,
            decoration: const InputDecoration(hintText: '4–8 digits')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v == null || v.isEmpty) return;
    try {
      await Api.I.tvPin(v);
      _toast('TV PIN saved. TVs using the old PIN are signed out.');
      _load();
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _remove(Map it) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove from TV?'),
        content: Text('"${it['name']}" is only removed from the TV list — the file stays in Pi Cloud.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try { await Api.I.tvRemove([it['path']]); _load(); } catch (e) { _toast('$e'); }
  }

  Widget _copyRow(String label, String text) => ListTile(
        dense: true,
        title: Text(label),
        subtitle: SelectableText(text, style: const TextStyle(fontWeight: FontWeight.bold)),
        trailing: IconButton(icon: const Icon(Icons.copy), onPressed: () {
          Clipboard.setData(ClipboardData(text: text));
          _toast('Copied');
        }),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('📺 TV videos'), actions: const [TopActions(color: null)]),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(12), children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ListTile(
                  leading: Icon(pin ? Icons.check_circle : Icons.pin, color: pin ? Colors.green : Colors.orange),
                  title: Text(pin ? 'TV PIN is set' : 'Set a TV PIN first'),
                  trailing: FilledButton.tonal(onPressed: _setPin, child: Text(pin ? 'Change' : 'Set PIN')),
                ),
                _copyRow('On the Firestick: open Silk browser at', _tvUrl),
                _copyRow('Or in VLC → Browsing → New stream', _vlcUrl),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text('Sign in on the TV with your username + TV PIN. Only the videos below show on the TV. '
                      'Add videos by selecting them in a folder → TV button.', style: TextStyle(color: Colors.grey, fontSize: 12)),
                ),
              ]),
            ),
          ),
          if (dlna)
            Card(
              color: Colors.green.withOpacity(0.12),
              child: const ListTile(
                leading: Icon(Icons.cast_connected, color: Colors.green),
                title: Text('Easiest at home: no PIN, no links'),
                subtitle: Text('On the Firestick open VLC → Local Network → "Pi Cloud TV" → your TV folder. '
                    'Kodi: Videos → Files → Add source → Browse → UPnP devices → Pi Cloud TV. '
                    'Smart TVs show "Pi Cloud TV" in their media player. Only the videos below appear.'),
              ),
            ),
          const SizedBox(height: 8),
          if (loading) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
          if (!loading && items.isEmpty)
            const Padding(padding: EdgeInsets.all(24), child: Text('No videos on TV yet.', textAlign: TextAlign.center)),
          for (final it in items)
            Card(
              child: ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(Api.I.url(it['thumb']), width: 64, height: 40, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox(width: 64, height: 40, child: Icon(Icons.movie))),
                ),
                title: Text(it['name'], maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${fmtSize(it['size'])} · /${it['path']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: IconButton(icon: const Icon(Icons.remove_circle_outline, color: Colors.red), onPressed: () => _remove(it)),
              ),
            ),
        ]),
      ),
    );
  }
}
