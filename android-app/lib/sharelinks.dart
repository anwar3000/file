import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'api.dart';

/// My share links: every file / folder shared by link — copy, send, or remove (asks first).
class ShareLinksScreen extends StatefulWidget {
  const ShareLinksScreen({super.key});
  @override
  State<ShareLinksScreen> createState() => _ShareLinksScreenState();
}

class _ShareLinksScreenState extends State<ShareLinksScreen> {
  List<Map<String, dynamic>>? links;
  String? err;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final j = await Api.I.get('share_list');
      final l = ((j['shares'] as List?) ?? const []).map((e) => (e as Map).cast<String, dynamic>()).toList()
        ..sort((a, b) => ((b['created'] ?? 0) as num).compareTo((a['created'] ?? 0) as num));
      if (mounted) setState(() { links = l; err = null; });
    } catch (e) {
      if (mounted) setState(() => err = '$e');
    }
  }

  String _day(num t) { final d = DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000); return '${d.day}/${d.month}/${d.year}'; }

  Future<void> _remove(Map<String, dynamic> s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove this share link?'),
        content: Text('/${s['path']}\n\nPeople who have the link can no longer open it. The file itself stays.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Remove'))],
      ),
    );
    if (ok != true) return;
    try {
      await Api.I.post('share_delete', {'token': s['token']});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link removed')));
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('My share links'), actions: [IconButton(icon: const Icon(Icons.refresh_rounded), onPressed: _load)]),
      body: links == null
          ? Center(child: err == null ? const CircularProgressIndicator() : Padding(padding: const EdgeInsets.all(24), child: Text(err!)))
          : links!.isEmpty
              ? const Center(child: Padding(padding: EdgeInsets.all(30), child: Text('No share links yet.\n\nIn Files, long-press a file or folder → Copy share link.', textAlign: TextAlign.center)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 30),
                    itemCount: links!.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final s = links![i];
                      final url = Api.I.publicUrl('${s['url']}');
                      final exp = (s['exp'] ?? 0) as num;
                      final expired = exp > 0 && exp < DateTime.now().millisecondsSinceEpoch / 1000;
                      final name = '${s['path']}'.split('/').last;
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 6, 6),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              const Icon(Icons.link_rounded),
                              const SizedBox(width: 8),
                              Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis)),
                            ]),
                            Text('/${s['path']}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant), maxLines: 2, overflow: TextOverflow.ellipsis),
                            Text('Made ${_day((s['created'] ?? 0) as num)} · ${exp == 0 ? 'never expires' : expired ? 'expired ${_day(exp)}' : 'until ${_day(exp)}'}',
                                style: TextStyle(fontSize: 12, color: expired ? Colors.red : cs.onSurfaceVariant)),
                            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                              TextButton.icon(
                                onPressed: () async {
                                  await Clipboard.setData(ClipboardData(text: url));
                                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied')));
                                },
                                icon: const Icon(Icons.copy_rounded, size: 18), label: const Text('Copy'),
                              ),
                              TextButton.icon(onPressed: () => Share.share(url, subject: name), icon: const Icon(Icons.share_rounded, size: 18), label: const Text('Send')),
                              TextButton.icon(
                                style: TextButton.styleFrom(foregroundColor: Colors.red),
                                onPressed: () => _remove(s), icon: const Icon(Icons.link_off_rounded, size: 18), label: const Text('Remove'),
                              ),
                            ]),
                          ]),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
