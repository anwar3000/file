import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'theme.dart';
import 'uploads.dart';

String _dur(int s) {
  final h = s ~/ 3600, m = s % 3600 ~/ 60, x = s % 60;
  return h > 0 ? '${h}h ${m}m' : m > 0 ? '${m}m ${x}s' : '${x}s';
}

/// Everything running on the server (copies, moves, uploads, imports), checked every few seconds.
class Activity extends ChangeNotifier {
  static final Activity I = Activity._();
  Activity._();
  List<Map<String, dynamic>> items = [];
  Timer? _t;
  int _users = 0;

  void attach() { if (_users++ == 0) _tick(); }
  void detach() { if (--_users <= 0) { _users = 0; _t?.cancel(); } }

  Future<void> refresh() => _tick();

  Future<void> _tick() async {
    _t?.cancel();
    try {
      final j = await Api.I.get('activity', null, const Duration(seconds: 8));
      items = (j['items'] as List).cast<Map<String, dynamic>>();
      notifyListeners();
    } catch (_) {}
    if (_users > 0) _t = Timer(Duration(seconds: items.isEmpty ? 8 : 2), _tick);
  }

  List<Map<String, dynamic>> get heavy => items.where((a) => ['copy', 'move', 'import', 'gdrive', 'sync'].contains(a['kind'])).toList();

  /// Ask before starting another heavy job while one runs. Returns true to go ahead.
  static Future<bool> confirmIfBusy(BuildContext context) async {
    await I.refresh();
    final b = I.heavy;
    if (b.isEmpty || !context.mounted) return true;
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Something is already running'),
            content: Text('${b.map((a) => '• ${a['label']}').join('\n')}\n\nStarting another job at the same time makes both slower.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Start anyway')),
            ],
          ),
        ) ==
        true;
  }
}

/// Small bar "2 running on the server" — tap for details (progress, speed, time left).
class ActivityBar extends StatefulWidget {
  const ActivityBar({super.key});
  @override
  State<ActivityBar> createState() => _ActivityBarState();
}

class _ActivityBarState extends State<ActivityBar> {
  @override
  void initState() {
    super.initState();
    Activity.I.attach();
  }

  @override
  void dispose() {
    Activity.I.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([Activity.I, Transfer.I]),
      builder: (context, _) {
        // this phone's own uploads already show in the upload strip below — don't show them twice
        final it = Activity.I.items.where((a) => !(Transfer.I.active && a['kind'] == 'upload' && a['mine'] == true)).toList();
        if (it.isEmpty) return const SizedBox.shrink();
        final a = it.first;
        final p = (a['total'] ?? 0) > 0 ? ((a['done'] as num) / (a['total'] as num)).clamp(0.0, 1.0).toDouble() : null;
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
          child: Material(
            color: Brand.gold.withOpacity(0.18),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => showModalBottomSheet(context: context, showDragHandle: true, builder: (_) => const ActivitySheet()),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Brand.gold)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(it.length == 1 ? '${a['label']}' : '${it.length} jobs running on the server',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                    Text('${fmtSize((a['speed'] as num? ?? 0).toInt())}/s${a['eta'] != null ? ' · ~${_dur((a['eta'] as num).toInt())}' : ''}',
                        style: const TextStyle(fontSize: 12)),
                  ]),
                  if (p != null) Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(value: p, minHeight: 4, color: Brand.gold)),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

class ActivitySheet extends StatelessWidget {
  const ActivitySheet({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Activity.I,
      builder: (context, _) => ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
        const Text('Running on the server', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        if (Activity.I.items.isEmpty) const Text('Nothing running right now.'),
        for (final a in Activity.I.items) ...[
          const SizedBox(height: 10),
          Text('${a['label']}', style: const TextStyle(fontWeight: FontWeight.w600)),
          if ((a['total'] ?? 0) > 0) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: ((a['done'] as num) / (a['total'] as num)).clamp(0.0, 1.0).toDouble(), minHeight: 6, color: Brand.gold),
          ],
          const SizedBox(height: 4),
          Text(
            '${(a['total'] ?? 0) > 0 ? '${fmtSize((a['done'] as num).toInt())} of ${fmtSize((a['total'] as num).toInt())} · ' : ''}'
            '${fmtSize((a['speed'] as num? ?? 0).toInt())}/s · ${_dur((a['elapsed'] as num? ?? 0).toInt())} elapsed'
            '${a['eta'] != null ? ' · ~${_dur((a['eta'] as num).toInt())} left' : ''}${a['mine'] == true ? '' : ' · by ${a['user']}'}',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ]),
    );
  }
}
