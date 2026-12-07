import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';

/// What is using the processor / memory right now, grouped into the apps you know
/// (Immich, Jellyfin, Pi Cloud jobs, previews, Cloudflare …). Refreshes every 3 s.
Future<void> showTopApps(BuildContext context, String by) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SizedBox(height: MediaQuery.of(context).size.height * .8, child: _TopApps(by: by)),
    );

class _TopApps extends StatefulWidget {
  final String by;
  const _TopApps({required this.by});
  @override
  State<_TopApps> createState() => _TopAppsState();
}

class _TopAppsState extends State<_TopApps> {
  Map<String, dynamic>? j;
  String? err;
  late String sort = widget.by;
  Timer? t;

  @override
  void initState() { super.initState(); _load(); t = Timer.periodic(const Duration(seconds: 3), (_) => _load()); }
  @override
  void dispose() { t?.cancel(); super.dispose(); }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('top');
      if (mounted) setState(() { j = r; err = null; });
    } catch (e) {
      if (mounted) setState(() => err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final apps = ((j?['apps'] as List?) ?? const []).cast<Map>().toList()
      ..sort((a, b) => sort == 'mem' ? (b['mem'] as num).compareTo(a['mem'] as num) : (b['cpu'] as num).compareTo(a['cpu'] as num));
    final top = apps.take(15).toList();
    final maxMem = top.isEmpty ? 1 : top.map((a) => (a['mem'] as num).toDouble()).reduce((x, y) => x > y ? x : y);
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Row(children: [
          Expanded(child: Text(sort == 'mem' ? 'What is using the memory' : 'What is using the processor', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          SegmentedButton<String>(
            segments: const [ButtonSegment(value: 'cpu', label: Text('CPU')), ButtonSegment(value: 'mem', label: Text('RAM'))],
            selected: {sort},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => sort = s.first),
          ),
        ]),
      ),
      Expanded(
        child: j == null
            ? Center(child: err == null ? const Text('Measuring for a second…') : Text(err!))
            : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 20), children: [
                for (final a in top)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text('${a['name']}', style: const TextStyle(fontWeight: FontWeight.w700))),
                        Text('${(a['cpu'] as num).toStringAsFixed(1)}% · ${fmtSize(a['mem'] as num)}${(a['n'] ?? 1) > 1 ? ' · ${a['n']} parts' : ''}',
                            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
                      ]),
                      const SizedBox(height: 4),
                      LinearProgressIndicator(
                        value: sort == 'mem' ? (a['mem'] as num) / maxMem : ((a['cpu'] as num) / 100).clamp(0.0, 1.0).toDouble(),
                        minHeight: 6,
                        borderRadius: BorderRadius.circular(4),
                        color: (a['cpu'] as num) >= 50 ? Colors.red : (a['cpu'] as num) >= 20 ? Colors.orange : Colors.green,
                      ),
                      for (final p in ((a['top'] as List?) ?? const []).cast<Map>())
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text('${p['pid']} · ${p['user']} · ${p['cpu']}% · ${p['cmd']}',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant, fontFamily: 'monospace')),
                        ),
                    ]),
                  ),
                Text('% of the whole processor (${j!['cores']} threads) · refreshes every 3 s', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ]),
      ),
    ]);
  }
}
