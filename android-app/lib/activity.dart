import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'xferstats.dart';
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
  /// the file a sync / import is copying right now (with from / to / progress), for the big banner
  List<Map<String, dynamic>> now = [];
  /// the last finished copy / sync / import: {label, t, ok, errors, error}
  Map<String, dynamic>? last;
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
      now = (j['now'] is List ? j['now'] as List : const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      last = j['last'] is Map ? Map<String, dynamic>.from(j['last'] as Map) : null;
      notifyListeners();
    } catch (_) {}
    if (_users > 0) _t = Timer(Duration(seconds: items.isEmpty && now.isEmpty ? 8 : 2), _tick);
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
        // a copy / import / sync already shows big at the top (CopyBanner) — not twice
        if (it.isEmpty || Activity.I.now.isNotEmpty) return const SizedBox.shrink();
        final a = it.first;
        final p = (a['total'] ?? 0) > 0 ? ((a['done'] as num) / (a['total'] as num)).clamp(0.0, 1.0).toDouble() : null;
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
          child: Material(
            color: Brand.gold.withOpacity(0.18),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => CopyActivityScreen.open(context),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Brand.gold)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(it.length == 1 ? '${a['label']}' : '${it.length} jobs running on the server',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                    Text('${fmtSpeed((a['speed'] as num? ?? 0).toInt())}${a['eta'] != null ? ' · ~${_dur((a['eta'] as num).toInt())} left' : ''}',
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
            '${fmtSpeed((a['speed'] as num? ?? 0).toInt())} · ${_dur((a['elapsed'] as num? ?? 0).toInt())} taken'
            '${a['eta'] != null ? ' · ~${_dur((a['eta'] as num).toInt())} left' : ''}${a['mine'] == true ? '' : ' · by ${a['user']}'}',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ]),
    );
  }
}


/// Big banner on top of every page while a sync / import copies: WHICH file, from where to where, how far —
/// with Pause / Resume, Skip this file, Skip this folder and Stop, so you can wait or step in.
class CopyBanner extends StatefulWidget {
  final bool inScreen; // on the activity page: always open, no "tap for details"
  const CopyBanner({super.key, this.inScreen = false});
  @override
  State<CopyBanner> createState() => _CopyBannerState();
}

class _CopyBannerState extends State<CopyBanner> {
  bool small = false; // tap the header to fold it to one line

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

  Future<void> _ctl(String kind, String what) async {
    if (what == 'stop') {
      final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
        title: const Text('Stop copying?'),
        content: const Text('What is already copied stays. Start again any time — it carries on with what is missing.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep going')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Stop')),
        ],
      ));
      if (ok != true) return;
    }
    try {
      await Api.I.post('job_ctl', {'kind': kind, 'do': what});
      await Activity.I.refresh();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Activity.I,
      builder: (context, _) {
        final list = Activity.I.now;
        if (list.isEmpty) return const SizedBox.shrink();
        return Column(mainAxisSize: MainAxisSize.min, children: [for (final n in list) _one(n)]);
      },
    );
  }

  Widget _one(Map<String, dynamic> n) {
    final kind = '${n['kind']}';
    final paused = n['paused'] == 1 || n['paused'] == true;
    final file = '${n['file'] ?? ''}';
    final up = n['dir'] == 'up';
    final c = up ? const Color(0xFF60A5FA) : const Color(0xFFFBBF24);
    num g(String k) => (n[k] ?? 0) as num;
    final size = g('curSize').toInt();
    final fileDone = (g('doneBytes') - g('curStart')).toInt().clamp(0, size > 0 ? size : 0);
    final bytes = g('bytes').toInt(), doneB = g('doneBytes').toInt(), speed = g('speed').toInt();
    final left = speed > 0 && bytes > doneB ? (bytes - doneB) ~/ speed : 0;
    final name = file.split('/').last;
    final folder = file.contains('/') ? file.substring(0, file.lastIndexOf('/')) : '';
    const w70 = TextStyle(color: Colors.white70, fontSize: 12.5);
    Widget btn(IconData ic, String t, VoidCallback f, {bool danger = false}) => OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
              foregroundColor: danger ? const Color(0xFFFCA5A5) : Colors.white,
              side: BorderSide(color: danger ? const Color(0x88FCA5A5) : Colors.white38),
              visualDensity: VisualDensity.compact),
          onPressed: f,
          icon: Icon(ic, size: 18),
          label: Text(t),
        );
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(colors: paused ? const [Color(0xFF3F3F46), Color(0xFF52525B)] : const [Color(0xFF0F172A), Color(0xFF1E3A8A)]),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 2))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: widget.inScreen ? null : () => CopyActivityScreen.open(context),
          child: Row(children: [
            Icon(paused ? Icons.pause_circle_rounded : (up ? Icons.cloud_upload_rounded : Icons.download_rounded), color: paused ? Colors.amber : c, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(paused ? 'PAUSED · ${n['what']}' : '${n['what']}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
            ),
            if (speed > 0 && !paused) Padding(padding: const EdgeInsets.only(right: 8), child: Text('${(speed * 8 / 1e6).toStringAsFixed(0)} Mbps', style: const TextStyle(color: Colors.white70, fontSize: 12))),
            if (bytes > 0) Text('${(doneB * 100 / bytes).floor()}%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
            if (!widget.inScreen)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: small ? 'Show more' : 'Make small',
                onPressed: () => setState(() => small = !small),
                icon: Icon(small ? Icons.expand_more_rounded : Icons.expand_less_rounded, color: Colors.white70),
              ),
          ]),
        ),
        if (!small || widget.inScreen) ...[
          const SizedBox(height: 6),
          if (file.isEmpty)
            Text(n['phase'] == 'Comparing…' ? 'Comparing both sides — listing the files…' : '${n['phase'] ?? 'Working…'}',
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700))
          else ...[
            // the file — big
            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800, height: 1.15)),
            if (folder.isNotEmpty || (n['folder'] ?? '') != '')
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                    '📁 ${(n['folder'] ?? '') != '' ? '${n['folder']}${(n['folders'] ?? 0) > 1 ? ' (folder ${n['folderIndex']} of ${n['folders']})' : ''}' : ''}${folder.isNotEmpty ? ' / $folder' : ''}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
              ),
            if (size > 0) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: fileDone / size, minHeight: 6, color: c, backgroundColor: Colors.white12, borderRadius: BorderRadius.circular(3)),
              const SizedBox(height: 2),
              Text('this file: ${fmtSize(fileDone)} of ${fmtSize(size)}', style: w70),
            ],
            const SizedBox(height: 4),
            Text('From  ${n['from'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: w70),
            Text('To      ${n['to'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: w70),
          ],
          const SizedBox(height: 8),
          if (bytes > 0) LinearProgressIndicator(value: doneB / bytes, minHeight: 6, color: const Color(0xFF10B981), backgroundColor: Colors.white12, borderRadius: BorderRadius.circular(3)),
          const SizedBox(height: 3),
          Text([
            '${n['done'] ?? 0} of ${n['files'] ?? 0} files',
            if (g('skippedByYou') > 0) '${n['skippedByYou']} skipped by you',
          ].join(' · '), style: w70),
          const SizedBox(height: 6),
          XferStats(
            done: doneB, total: bytes,
            elapsed: g('elapsed') > 0 ? g('elapsed') : (g('started') > 0 ? DateTime.now().millisecondsSinceEpoch / 1000 - g('started') : 0),
            left: paused ? 0 : (g('eta') > 0 ? g('eta') : left), speed: paused ? 0 : speed,
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            if (!widget.inScreen) btn(Icons.history_rounded, 'Details', () => CopyActivityScreen.open(context)),
            btn(paused ? Icons.play_arrow_rounded : Icons.pause_rounded, paused ? 'Resume' : 'Pause', () => _ctl(kind, paused ? 'resume' : 'pause')),
            if (file.isNotEmpty) btn(Icons.skip_next_rounded, 'Skip file', () => _ctl(kind, 'skipfile')),
            if (kind == 'sync') btn(Icons.fast_forward_rounded, 'Skip folder', () => _ctl(kind, 'skipfolder')),
            btn(Icons.stop_rounded, 'Stop', () => _ctl(kind, 'stop'), danger: true),
          ]),
        ],
      ]),
    );
  }
}


/// Tap a copy: the live copy (big, with controls), the files it just did, everything else running, and the history.
class CopyActivityScreen extends StatefulWidget {
  const CopyActivityScreen({super.key});
  static void open(BuildContext context) => Navigator.push(context, MaterialPageRoute(builder: (_) => const CopyActivityScreen()));
  @override
  State<CopyActivityScreen> createState() => _CopyActivityScreenState();
}

class _CopyActivityScreenState extends State<CopyActivityScreen> {
  List<Map<String, dynamic>>? hist;
  Map<String, dynamic>? health;

  @override
  void initState() {
    super.initState();
    Activity.I.attach();
    _hist();
  }

  @override
  void dispose() {
    Activity.I.detach();
    super.dispose();
  }

  Future<void> _hist() async {
    try { final h = await Api.I.get('transfer_health'); if (mounted) setState(() => health = h); } catch (_) {}
    try {
      final j = await Api.I.get('copy_history');
      if (mounted) setState(() => hist = (j['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList());
    } catch (_) {
      if (mounted) setState(() => hist = []);
    }
  }

  String _ago(int t) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t * 1000));
    if (d.inSeconds < 60) return '${d.inSeconds}s ago';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    final x = DateTime.fromMillisecondsSinceEpoch(t * 1000);
    return '${x.day}/${x.month} ${x.hour.toString().padLeft(2, '0')}:${x.minute.toString().padLeft(2, '0')}';
  }

  /// one glance: is anything copying, did the last one go well, what to do about it
  Widget _healthCard(bool runningNow) {
    final h = health!;
    final last = (h['last'] as Map?)?.cast<String, dynamic>();
    final ok = last?['ok'] == 1 || last?['ok'] == true;
    final advice = ((h['advice'] as List?) ?? const []).map((e) => (e as List).map((x) => '$x').toList()).toList();
    final fails = ((last?['failures'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final running = ((h['running'] as List?) ?? const []).map((e) => '$e').toList();
    final cs = Theme.of(context).colorScheme;
    final busy = runningNow || running.isNotEmpty;
    Color col(String k) => k == 'ok' ? Colors.green : k == 'bad' ? Colors.red : k == 'warn' ? Colors.orange : cs.primary;
    IconData ic(String k) => k == 'ok' ? Icons.check_circle_rounded : k == 'bad' ? Icons.error_rounded : k == 'warn' ? Icons.warning_amber_rounded : Icons.info_outline_rounded;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(busy ? Icons.sync_rounded : Icons.pause_circle_outline_rounded, color: busy ? Colors.blue : Colors.grey),
            const SizedBox(width: 8),
            Expanded(child: Text(busy ? 'Copying now${running.isEmpty ? '' : ': ${running.join(' · ')}'}' : 'Nothing is copying right now',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          ]),
          if (last != null) ...[
            const Divider(height: 22),
            Row(children: [
              Icon(ok ? Icons.verified_rounded : Icons.report_rounded, color: ok ? Colors.green : Colors.red),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Last: ${last['label'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text([
                  _ago(((last['t'] ?? 0) as num).toInt()),
                  ok ? 'no problems' : (last['error'] ?? 'had problems'),
                  if ((last['files'] ?? 0) != 0) '${last['files']} files',
                  if ((last['bytes'] ?? 0) != 0) fmtSize(((last['bytes'] ?? 0) as num).toInt()),
                  if ((last['errors'] ?? 0) != 0) '${last['errors']} failed',
                ].join(' · '), style: TextStyle(fontSize: 12.5, color: ok ? cs.onSurfaceVariant : Colors.red)),
              ])),
            ]),
            const SizedBox(height: 10),
            Text('What to do', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: .8, color: cs.onSurfaceVariant)),
            const SizedBox(height: 4),
            for (final a in advice)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(ic(a[0]), size: 18, color: col(a[0])),
                  const SizedBox(width: 8),
                  Expanded(child: Text(a[1], style: const TextStyle(fontSize: 13.5))),
                ]),
              ),
            if (fails.isNotEmpty)
              Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('Files that failed (${fails.length}${(last['errors'] ?? 0) > fails.length ? ' of ${last['errors']}' : ''})', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                  children: [
                    for (final f in fails)
                      ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.error_outline_rounded, color: Colors.red, size: 18),
                          title: Text('${f['f']}'.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${f['why']} · ${f['f']}', maxLines: 2, overflow: TextOverflow.ellipsis)),
                  ],
                ),
              ),
          ],
          if ((h['problems7d'] ?? 0) > 1)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('${h['problems7d']} copies with problems in the last 7 days — see the list below.',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
          if (h['temp'] != null)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('Server temperature: ${h['temp']} °C · ${tempWord(h['temp'] as num)}',
                style: TextStyle(fontSize: 12, color: ((h['temp'] as num) >= tLim['max']!) ? Colors.red : cs.onSurfaceVariant))),
        ]),
      ),
    );
  }

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
        child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1, color: Colors.grey)),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Copy activity'), actions: [
        IconButton(tooltip: 'Refresh', onPressed: () { Activity.I.refresh(); _hist(); }, icon: const Icon(Icons.refresh_rounded)),
      ]),
      body: RefreshIndicator(
        onRefresh: () async { await Activity.I.refresh(); await _hist(); },
        child: ListenableBuilder(
          listenable: Listenable.merge([Activity.I, Transfer.I]),
          builder: (context, _) {
            final now = Activity.I.now;
            final others = Activity.I.items;
            return ListView(padding: const EdgeInsets.only(bottom: 30), children: [
              if (health != null) _healthCard(now.isNotEmpty || Transfer.I.active),
              _section('Live'),
              if (now.isEmpty && others.isEmpty && !Transfer.I.active)
                const Padding(padding: EdgeInsets.symmetric(horizontal: 14), child: Text('Nothing is being copied right now.')),
              const CopyBanner(inScreen: true),
              // the files it just handled
              for (final n in now)
                if ((n['recent'] as List? ?? []).isNotEmpty) ...[
                  _section('Just done · ${n['what']}'),
                  for (final x in (n['recent'] as List).reversed.take(40))
                    ListTile(
                      dense: true,
                      leading: Icon(
                        x[4] == 'ok' ? Icons.check_circle_rounded : '${x[4]}'.startsWith('failed') || x[4] == 'disk full' ? Icons.error_rounded : Icons.skip_next_rounded,
                        color: x[4] == 'ok' ? Colors.green : '${x[4]}'.startsWith('failed') || x[4] == 'disk full' ? Colors.red : Colors.orange,
                      ),
                      title: Text('${x[2]}'.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${x[1] == 'up' ? '→ Pi Cloud' : '→ the drive'} · ${'${x[2]}'.contains('/') ? '${x[2]}'.substring(0, '${x[2]}'.lastIndexOf('/')) : ''}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(fmtSize((x[3] as num).toInt()), style: const TextStyle(fontSize: 12)),
                        Text(x[4] == 'ok' ? _ago((x[0] as num).toInt()) : '${x[4]}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                      ]),
                    ),
                ],
              // anything else running on the server (copies, uploads, Reels…)
              if (others.isNotEmpty) ...[
                _section('Also running on the server'),
                for (final a in others)
                  ListTile(
                    dense: true,
                    leading: const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    title: Text('${a['label']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: (a['total'] ?? 0) > 0
                        ? Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: LinearProgressIndicator(value: ((a['done'] as num) / (a['total'] as num)).clamp(0.0, 1.0).toDouble(), minHeight: 4),
                          )
                        : null,
                    trailing: Text(fmtSpeed((a['speed'] as num? ?? 0).toInt()), style: const TextStyle(fontSize: 12)),
                  ),
              ],
              if (Transfer.I.active) ...[
                _section('On this phone'),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.smartphone_rounded),
                  title: Text(Transfer.I.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: const Text('See the Import page or the upload strip for details'),
                ),
              ],
              _section('History (30 days)'),
              if (hist == null) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
              if (hist != null && hist!.isEmpty) const Padding(padding: EdgeInsets.symmetric(horizontal: 14), child: Text('No copies yet.')),
              for (final e in hist ?? const <Map<String, dynamic>>[])
                ListTile(
                  dense: true,
                  leading: Icon(e['ok'] == 1 || e['ok'] == true ? Icons.task_alt_rounded : Icons.warning_amber_rounded,
                      color: e['ok'] == 1 || e['ok'] == true ? Colors.green : Colors.orange),
                  title: Text('${e['label'] ?? e['kind']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text([
                    if ((e['files'] ?? 0) != 0) '${e['files']} files',
                    if ((e['bytes'] ?? 0) != 0) fmtSize((e['bytes'] as num).toInt()),
                    if ((e['secs'] ?? 0) != 0) 'took ${_dur((e['secs'] as num).toInt())}',
                    if ((e['error'] ?? '') != '') '${e['error']}',
                  ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: Text(_ago((e['t'] as num? ?? 0).toInt()), style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                ),
            ]);
          },
        ),
      ),
    );
  }
}


/// Top-bar status: spinning arrows (with %) while something copies · ⚠ if the last copy had problems · ✓ if all went well.
/// Tap = Copy activity (live file, history, what to do).
class TransferStatus extends StatefulWidget {
  final Color? color;
  const TransferStatus({super.key, this.color});
  @override
  State<TransferStatus> createState() => _TransferStatusState();
}

class _TransferStatusState extends State<TransferStatus> with SingleTickerProviderStateMixin {
  late final AnimationController spin = AnimationController(vsync: this, duration: const Duration(seconds: 2));
  @override
  void initState() { super.initState(); Activity.I.attach(); }
  @override
  void dispose() { spin.dispose(); Activity.I.detach(); super.dispose(); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Activity.I, Transfer.I]),
        builder: (context, _) {
          final now = Activity.I.now;
          final busy = now.isNotEmpty || Activity.I.heavy.isNotEmpty || Transfer.I.active;
          if (busy && !spin.isAnimating) spin.repeat();
          if (!busy && spin.isAnimating) spin.stop();
          final last = Activity.I.last;
          final bad = !busy && last != null && last['ok'] != true && last['ok'] != 1;
          String pct = '';
          if (now.isNotEmpty) {
            final b = ((now.first['bytes'] ?? 0) as num).toDouble(), d = ((now.first['doneBytes'] ?? 0) as num).toDouble();
            if (b > 0) pct = '${(d / b * 100).floor()}%';
          }
          final tip = busy ? 'Copying now — tap for details' : bad ? 'Last copy had problems — tap to see what to do' : last != null ? 'Last copy went well' : 'Copies & syncs';
          return Tooltip(
            message: tip,
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => CopyActivityScreen.open(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (busy)
                    RotationTransition(turns: spin, child: Icon(Icons.sync_rounded, color: Colors.lightBlueAccent.shade100))
                  else
                    Icon(bad ? Icons.report_rounded : Icons.cloud_done_rounded,
                        color: bad ? Colors.redAccent : (last != null ? Colors.greenAccent.shade400 : widget.color)),
                  if (pct.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 3), child: Text(pct, style: TextStyle(color: widget.color, fontWeight: FontWeight.w700, fontSize: 12.5))),
                ]),
              ),
            ),
          );
        },
      );
}
