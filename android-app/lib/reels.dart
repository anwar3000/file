import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';

import 'api.dart';
import 'backup.dart';
import 'bg.dart';
import 'netimg.dart';
import 'settings.dart';
import 'theme.dart';
import 'uploads.dart';
import 'videoplayer.dart';

const _reelColor = Color(0xFFE11D48);

/// Follows reels being made on the server (even when you leave the Reels tab) and alerts when ready.
class ReelWatch extends ChangeNotifier {
  static final ReelWatch I = ReelWatch._();
  ReelWatch._();
  final Map<String, Map<String, dynamic>> live = {};
  static const _ch = MethodChannel('picloud/bg');

  Future<void> watch(String id, String title) async {
    if (live.containsKey(id)) return;
    live[id] = {'title': title, 'progress': 0.0, 'phase': 'Starting…'};
    notifyListeners();
    await BgService.start('Making reel “$title”');
    var misses = 0;
    while (true) {
      await Future.delayed(const Duration(seconds: 3));
      Map<String, dynamic> r;
      try {
        r = (await Api.I.get('reel_get', {'id': id}))['reel'];
        misses = 0;
      } catch (_) {
        if (++misses > 40) break;
        continue;
      }
      live[id] = r;
      notifyListeners();
      final p = ((r['progress'] ?? 0) as num).toDouble();
      BgService.update('Making reel “$title”', '${r['phase'] ?? ''}', (p * 100).round());
      if (r['rendering'] != 1 && r['rendering'] != true) {
        final ok = (r['out'] ?? '') != '';
        await BgService.stop(title: ok ? '🎬 Reel ready: $title' : 'Reel not made: $title',
            text: ok ? 'Open Pi Cloud → Reels to watch, save or share it' : '${r['error'] ?? ''}');
        try { await _ch.invokeMethod('notify', {'title': ok ? '🎬 Reel ready: $title' : 'Reel not made', 'text': ok ? 'Tap Reels in Pi Cloud to watch, save or share' : '${r['error'] ?? ''}'}); } catch (_) {}
        break;
      }
    }
    live.remove(id);
    notifyListeners();
  }
}

// =====================================================================================
// The Reels tab: say what you want, it makes it
// =====================================================================================
class ReelsPage extends StatefulWidget {
  const ReelsPage({super.key});
  @override
  State<ReelsPage> createState() => _ReelsPageState();
}

class _ReelsPageState extends State<ReelsPage> {
  Map<String, dynamic>? st;
  String? error;
  final desc = TextEditingController();
  int? len; // null = from the description
  String format = '9:16';
  bool planning = false;
  Timer? _t;

  static const _examples = [
    '30s cinematic drone shots, calm, with music',
    '15s energetic car and drone shots, music',
    '1 min of my August trip, original sound',
    'Sunset drone, slow, mix music and sound, title "Golden hour"',
  ];

  @override
  void initState() {
    super.initState();
    _load();
    ReelWatch.I.addListener(_onWatch);
    _t = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || !TickerMode.of(context)) return;
      final s = st;
      if (s != null && ((s['study']?['running'] == true) || ReelWatch.I.live.isNotEmpty)) _load();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    ReelWatch.I.removeListener(_onWatch);
    super.dispose();
  }

  int _liveCount = 0;
  void _onWatch() {
    if (ReelWatch.I.live.length != _liveCount) { _liveCount = ReelWatch.I.live.length; _load(); }
    else if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final j = await Api.I.get('reel_status');
      if (mounted) setState(() { st = j; error = null; });
      // keep following reels that are still being made (e.g. after the app was closed)
      for (final r in (j['reels'] is List ? j['reels'] as List : const []).cast<Map>()) {
        if ((r['rendering'] == 1 || r['rendering'] == true) && !ReelWatch.I.live.containsKey(r['id'])) ReelWatch.I.watch('${r['id']}', '${r['title']}');
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _make() async {
    final d = desc.text.trim();
    if (d.isEmpty) { _snack('Describe the reel first, e.g. “30s drone shots with music”'); return; }
    FocusScope.of(context).unfocus();
    setState(() => planning = true);
    try {
      final j = await Api.I.post('reel_plan', {'desc': d, if (len != null) 'len': '$len', 'format': format});
      if (!mounted) return;
      final r = Map<String, dynamic>.from(j['reel']);
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ReelEditor(reel: r)));
      _load();
    } on ApiError catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('$e');
    } finally {
      if (mounted) setState(() => planning = false);
    }
  }

  Future<void> _study() async {
    try { await Api.I.post('reel_study', {}); _load(); } on ApiError catch (e) { _snack(e.message); }
  }

  Future<void> _stopStudy() async { await Api.I.get('reel_study_stop'); _load(); }

  /// videos from the phone gallery or a USB drive: sent to Pi Cloud (Reels/Sources), then studied
  Future<void> _addVideos() async {
    final how = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Add videos for reels', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
              subtitle: Text('They are copied to Pi Cloud (Reels / Sources) and studied there. Reels are made on the server.')),
          ListTile(leading: const Icon(Icons.photo_library_rounded, color: _reelColor), title: const Text('From the phone gallery'),
              onTap: () => Navigator.pop(c, 'gallery')),
          ListTile(leading: const Icon(Icons.usb_rounded, color: Color(0xFFF97316)), title: const Text('From a USB drive / files'),
              subtitle: const Text('Pick videos on a drive plugged into the phone'), onTap: () => Navigator.pop(c, 'files')),
          ListTile(leading: const Icon(Icons.cloud_rounded, color: Brand.blue), title: const Text('Already on Pi Cloud (incl. server USB disks)'),
              subtitle: const Text('Nothing to copy — “Study my videos” finds them'), onTap: () => Navigator.pop(c, 'cloud')),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (how == null || !mounted) return;
    if (how == 'cloud') { _study(); return; }
    final drive = await BackupService.I.targetDrive();
    if (drive == null || !mounted) return;
    final now = DateTime.now();
    final folder = '$drive/Reels/Sources/${now.year}-${now.month.toString().padLeft(2, '0')}';
    List<UpItem> jobs = [];
    if (how == 'gallery') {
      final picked = await Navigator.push<List>(context, MaterialPageRoute(builder: (_) => MediaPicker(title: 'Videos for reels', isOnCloud: BackupService.I.isDone)));
      if (picked == null || picked.isEmpty) return;
      final vids = picked.cast<AssetEntity>().where((a) => a.type == AssetType.video).toList();
      if (vids.isEmpty) { _snack('Pick videos (photos are not used for reels yet)'); return; }
      jobs = await itemsFromAssets(vids, (_) => folder);
    } else {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.video);
      if (r == null) return;
      jobs = [for (final f in r.files.where((f) => f.path != null)) UpItem(File(f.path!), f.name, folder)];
    }
    if (jobs.isEmpty) return;
    UploadCenter.I.addFiles(jobs);
    _snack('Sending ${jobs.length} videos to Pi Cloud — they are studied when the upload is done');
    // when these uploads finish: study that folder
    while (jobs.any((j) => !j.done && !j.failed)) { await Future.delayed(const Duration(seconds: 3)); }
    try { await Api.I.post('reel_study', {'paths': [folder]}); } catch (_) {}
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = st;
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: GradientHeader(
              child: Row(children: [
                Container(
                  width: 34, height: 34,
                  decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFF43F5E), Color(0xFFF59E0B)]), borderRadius: BorderRadius.circular(10)),
                  child: const Icon(Icons.movie_filter_rounded, color: Colors.white, size: 20),
                ),
                const SizedBox(width: 10),
                const Expanded(child: Text('Reels', style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold))),
                const TopActions(),
              ]),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 100),
            sliver: SliverList.list(children: [
              if (error != null && s == null) Padding(padding: const EdgeInsets.all(20), child: Text(error!)),
              if (s == null && error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
              if (s != null) ...[
                if (s['ffmpeg'] == false)
                  const Card(color: Color(0xFFFFF7ED), child: Padding(padding: EdgeInsets.all(12),
                      child: Text('The server needs ffmpeg: run  sudo bash pi-setup/install.sh', style: TextStyle(color: Color(0xFF9A3412))))),
                _command(s),
                _aiCard(),
                _studyCard(s),
                _reels(s),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  // ---------- "what should I make?" ----------
  Widget _command(Map<String, dynamic> s) {
    final tg = s['tags'];
    final tags = (tg is Map ? tg.keys.map((k) => '$k') : const <String>[]).where((t) => !RegExp(r'^\d').hasMatch(t)).take(18).toList();
    final ready = ((s['videos'] ?? 0) as num) > 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(colors: [Color(0xFF1E1B4B), Color(0xFF4C1D95), Color(0xFF9D174D)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('What should I make?', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 2),
        const Text('Say what you want — length, mood, what is in it, when, music, a title in quotes.', style: TextStyle(color: Colors.white70, fontSize: 12.5)),
        const SizedBox(height: 10),
        TextField(
          controller: desc,
          minLines: 2,
          maxLines: 4,
          style: const TextStyle(color: Colors.white, fontSize: 15),
          cursorColor: Brand.gold,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _make(),
          decoration: InputDecoration(
            hintText: 'e.g. 30s energetic drone and car shots from August with music, title "Weekend Ride"',
            hintStyle: const TextStyle(color: Colors.white38, fontSize: 13.5),
            filled: true,
            fillColor: Colors.white.withOpacity(.10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
            suffixIcon: desc.text.isEmpty ? null : IconButton(icon: const Icon(Icons.clear_rounded, color: Colors.white54), onPressed: () => setState(desc.clear)),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 34,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final e in _examples)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(
                  visualDensity: VisualDensity.compact,
                  backgroundColor: Colors.white.withOpacity(.12),
                  side: BorderSide.none,
                  label: Text(e, style: const TextStyle(color: Colors.white, fontSize: 12)),
                  onPressed: () => setState(() => desc.text = e),
                ),
              ),
          ]),
        ),
        if (tags.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text('Found in your videos — tap to add', style: TextStyle(color: Colors.white60, fontSize: 11.5)),
          const SizedBox(height: 4),
          Wrap(spacing: 5, runSpacing: 5, children: [
            for (final t in tags)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() { desc.text = '${desc.text.trim()} $t'.trim(); }),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(border: Border.all(color: Colors.white24), borderRadius: BorderRadius.circular(12)),
                  child: Text('#$t', style: const TextStyle(color: Colors.white, fontSize: 12)),
                ),
              ),
          ]),
        ],
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _pillMenu<int?>(Icons.timer_outlined, len == null ? 'Length: auto' : '${len}s', len, const [null, 15, 30, 60, 90],
              (v) => v == null ? 'Auto (from text)' : '$v seconds', (v) => setState(() => len = v)),
          _pillMenu<String>(Icons.crop_portrait_rounded, format == '9:16' ? 'Reel 9:16' : format == '16:9' ? 'Wide 16:9' : 'Square', format,
              const ['9:16', '16:9', '1:1'], (v) => v == '9:16' ? 'Reel / Shorts 9:16' : v == '16:9' ? 'Wide 16:9 (YouTube)' : 'Square 1:1', (v) => setState(() => format = v)),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Colors.black, padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12)),
            onPressed: planning || !ready ? null : _make,
            icon: planning ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome_rounded),
            label: Text(ready ? 'Make it' : 'Study videos first', style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ]),
      ]),
    );
  }

  Widget _pillMenu<T>(IconData ic, String label, T cur, List<T> values, String Function(T) name, void Function(T) pick) => PopupMenuButton<int>(
        onSelected: (i) => pick(values[i]),
        itemBuilder: (_) => [for (var i = 0; i < values.length; i++) CheckedPopupMenuItem(value: i, checked: values[i] == cur, child: Text(name(values[i])))],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(color: Colors.white.withOpacity(.12), borderRadius: BorderRadius.circular(20)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(ic, size: 16, color: Colors.white),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            const Icon(Icons.arrow_drop_down_rounded, color: Colors.white70),
          ]),
        ),
      );

  // ---------- study ----------
  // ---------- AI vision ----------
  Map<String, dynamic>? ai;
  Future<void> _aiLoad() async { try { final j = await Api.I.get('ai_get'); if (mounted) setState(() => ai = j); } catch (_) {} }

  Future<void> _aiSetup() async {
    final key = TextEditingController();
    var on = ai?['on'] == true || ai?['hasKey'] != true;
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, ss) => AlertDialog(
      title: const Text('AI vision'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('With AI vision, Pi Cloud looks at a few frames of every video (what is in it: car, drone, beach, people, food …, and which moments look best), '
            'and an AI editor reads your description and picks the moments.\n\n'
            'It needs your own Anthropic API key (console.anthropic.com → API keys). Only small preview frames and the video list are sent — never whole videos. '
            'Anthropic charges a small amount per request (see console.anthropic.com for prices and usage).'),
        const SizedBox(height: 12),
        TextField(controller: key, obscureText: true, decoration: InputDecoration(
            labelText: ai?['hasKey'] == true ? 'New key (ends …${ai?['keyEnd']}; empty = keep)' : 'API key (sk-ant-…)', border: const OutlineInputBorder(), isDense: true)),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: on, onChanged: (v) => ss(() => on = v), title: const Text('Use AI vision')),
      ])),
      actions: [
        if (ai?['hasKey'] == true) TextButton(onPressed: () async {
          final sure = await showDialog<bool>(context: c, builder: (d) => AlertDialog(title: const Text('Remove the AI key?'), content: const Text('AI vision stops until you add a key again. What was already learned stays.'),
              actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove'))]));
          if (sure == true) { try { await Api.I.post('ai_set', {'forget': '1', 'on': '0'}); } catch (_) {} if (c.mounted) Navigator.pop(c, false); _aiLoad(); }
        }, child: const Text('Remove key')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save & test')),
      ],
    )));
    if (ok != true) return;
    try {
      await Api.I.post('ai_set', {'key': key.text.trim(), 'on': on ? '1' : '0', 'test': '1'}, const Duration(seconds: 60));
      _snack(on ? 'AI vision is on — tap “Re-check for new videos” to let it look at your videos' : 'Saved');
    } on ApiError catch (e) { _snack(e.message); } catch (e) { _snack('$e'); }
    _aiLoad();
  }

  Widget _aiCard() {
    if (ai == null) { _aiLoad(); return const SizedBox.shrink(); }
    final on = ai!['on'] == true && ai!['hasKey'] == true;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: Icon(Icons.auto_awesome_rounded, color: on ? Colors.amber : Colors.grey),
        title: Text(on ? 'AI vision is on' : 'AI vision is off', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(on
            ? 'Sees what is in your videos and picks the moments for your description · ${ai!['calls']} requests so far (see usage at console.anthropic.com)'
            : 'Turn on to let AI see what is in your videos (car, drone, beach, people …) and edit the reel from your description.'),
        trailing: ai!['admin'] == true ? TextButton(onPressed: _aiSetup, child: Text(on ? 'Settings' : 'Turn on')) : null,
      ),
    );
  }

  Widget _studyCard(Map<String, dynamic> s) {
    final j = s['study'] is Map ? Map<String, dynamic>.from(s['study']) : <String, dynamic>{};
    final running = j['running'] == true;
    final n = ((s['videos'] ?? 0) as num).toInt();
    final total = ((j['total'] ?? 0) as num).toInt(), done = ((j['done'] ?? 0) as num).toInt();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(running ? Icons.psychology_rounded : n > 0 ? Icons.check_circle_rounded : Icons.school_rounded,
                color: running ? Colors.deepPurple : n > 0 ? Colors.green : Colors.orange),
            const SizedBox(width: 10),
            Expanded(
              child: Text(running ? 'Studying your videos…' : n > 0 ? '$n videos studied · ${s['hours']} h · ${s['music']} music tracks' : 'First, let me study your videos',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          ]),
          const SizedBox(height: 6),
          if (running) ...[
            LinearProgressIndicator(value: total > 0 ? done / total : null, minHeight: 6, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 4),
            Text('$done of $total${(j['current'] ?? '') != '' ? ' · ${j['current']}' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const Text('Runs on the server at low priority — you can close the app.', style: TextStyle(fontSize: 11.5, color: Colors.grey)),
          ] else
            Text(n > 0
                ? 'Scenes, movement, light, colours, time, camera (drone / phone / action cam) and folder names are known. New videos: tap Re-check.'
                : 'Pi Cloud looks through every video once (scenes, movement, light, colours, camera, folders) so it can pick the best moments when you describe a reel.',
                style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            if (running)
              OutlinedButton.icon(onPressed: _stopStudy, icon: const Icon(Icons.stop_rounded), label: const Text('Stop'))
            else
              FilledButton.tonalIcon(onPressed: _study, icon: Icon(n > 0 ? Icons.refresh_rounded : Icons.play_arrow_rounded), label: Text(n > 0 ? 'Re-check for new videos' : 'Study my videos')),
            OutlinedButton.icon(onPressed: _addVideos, icon: const Icon(Icons.add_rounded), label: const Text('Add videos from phone / USB')),
          ]),
        ]),
      ),
    );
  }

  // ---------- my reels ----------
  Widget _reels(Map<String, dynamic> s) {
    final list = (s['reels'] is List ? s['reels'] as List : const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    if (list.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(child: Text('Your reels appear here.', style: TextStyle(color: Colors.grey))),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(padding: EdgeInsets.fromLTRB(4, 8, 4, 8), child: Text('MY REELS', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1, fontSize: 12, color: Colors.grey))),
      for (final r in list) _reelCard(ReelWatch.I.live[r['id']] != null ? {...r, ...ReelWatch.I.live[r['id']]!} : r),
    ]);
  }

  Widget _reelCard(Map<String, dynamic> r) {
    final making = r['rendering'] == 1 || r['rendering'] == true || ReelWatch.I.live.containsKey(r['id']);
    final ready = !making && (r['out'] ?? '') != '';
    final failed = !making && (r['error'] ?? '') != '';
    final p = ((r['progress'] ?? 0) as num).toDouble();
    final fmt = r['format'] ?? '9:16';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: ready ? () => _play(r) : () => _edit(r),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 64, height: fmt == '16:9' ? 40 : fmt == '1:1' ? 64 : 110,
                child: ready && r['poster'] != null
                    ? Stack(fit: StackFit.expand, children: [
                        RetryImage(Api.I.url(r['poster']), fallback: () => Container(color: Colors.black12)),
                        const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 30)),
                      ])
                    : Container(
                        decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF4C1D95), Color(0xFF9D174D)])),
                        child: Icon(making ? Icons.hourglass_top_rounded : Icons.movie_creation_outlined, color: Colors.white),
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${r['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                Text([
                  fmt,
                  if (ready) '${r['outLen']} s',
                  if (ready && r['outSize'] != null) fmtSize(r['outSize']),
                  if (!ready && !making) '${r['clipCount'] ?? 0} clips · draft',
                ].join(' · '), style: const TextStyle(fontSize: 12, color: Colors.grey)),
                if ((r['desc'] ?? '') != '') Text('“${r['desc']}”', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic)),
                const SizedBox(height: 6),
                if (making) ...[
                  LinearProgressIndicator(value: p > 0 ? p : null, minHeight: 6, color: _reelColor, borderRadius: BorderRadius.circular(4)),
                  const SizedBox(height: 3),
                  Row(children: [
                    Expanded(child: Text('Making… ${r['phase'] ?? ''}', style: const TextStyle(fontSize: 12))),
                    TextButton(onPressed: () => Api.I.get('reel_stop', {'id': '${r['id']}'}), child: const Text('Stop')),
                  ]),
                ] else if (failed)
                  Text('⚠ ${r['error']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.red, fontSize: 12)),
                if (!making)
                  Wrap(spacing: 0, children: [
                    if (ready) IconButton(tooltip: 'Play', icon: const Icon(Icons.play_arrow_rounded), onPressed: () => _play(r)),
                    if (ready) IconButton(tooltip: 'Save to phone', icon: const Icon(Icons.download_rounded), onPressed: () => _save(r, share: false)),
                    if (ready) IconButton(tooltip: 'Share (Instagram, WhatsApp…)', icon: const Icon(Icons.share_rounded), onPressed: () => _save(r, share: true)),
                    IconButton(tooltip: ready ? 'Edit & make again' : 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () => _edit(r)),
                    if (!ready)
                      IconButton(tooltip: 'Make it', icon: const Icon(Icons.movie_creation_rounded, color: _reelColor), onPressed: () async {
                        try { await Api.I.post('reel_render', {'id': '${r['id']}'}); ReelWatch.I.watch('${r['id']}', '${r['title']}'); } on ApiError catch (e) { _snack(e.message); }
                      }),
                    IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline_rounded, color: Colors.red), onPressed: () => _delete(r)),
                  ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _edit(Map<String, dynamic> r) async {
    try {
      final j = await Api.I.get('reel_get', {'id': '${r['id']}'});
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ReelEditor(reel: Map<String, dynamic>.from(j['reel']))));
      _load();
    } on ApiError catch (e) {
      _snack(e.message);
    }
  }

  void _play(Map<String, dynamic> r) {
    if (r['seen'] != 1) Api.I.get('reel_seen', {'id': '${r['id']}'}).catchError((_) => <String, dynamic>{});
    VideoScreen.open(context, '${Api.I.url(r['url'])}&inline=1', '${r['title']}');
  }

  /// download the MP4 into the phone's gallery (Movies / Pi Cloud Reels); then optionally share it
  Future<void> _save(Map<String, dynamic> r, {required bool share}) async {
    final name = '${r['out']}'.split('/').last;
    final tmp = File('${(await getTemporaryDirectory()).path}/$name');
    Transfer.I.begin('Downloading $name');
    int last = 0;
    try {
      if (!await tmp.exists() || await tmp.length() != (r['outSize'] ?? -1)) {
        await Api.I.download('${r['out']}', tmp, onProgress: (g, t) { Transfer.I.addBytes(g - last); last = g; });
      }
      if (share) {
        await Share.shareXFiles([XFile(tmp.path, mimeType: 'video/mp4')], text: '${r['title']}');
      } else {
        final a = await PhotoManager.editor.saveVideo(tmp, title: name, relativePath: 'Movies/Pi Cloud Reels');
        if (mounted) _snack(a != null ? 'Saved to the phone gallery (Movies / Pi Cloud Reels)' : 'Could not save to the gallery');
      }
    } catch (e) {
      if (mounted) _snack('$e');
    } finally {
      Transfer.I.end();
    }
  }

  Future<void> _delete(Map<String, dynamic> r) async {
    bool file = false;
    final hasFile = (r['out'] ?? '') != '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Delete “${r['title']}”?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('It is removed from your reels list. Your original videos are never touched.'),
            if (hasFile)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: file,
                onChanged: (v) => set(() => file = v == true),
                title: const Text('Also delete the finished MP4'),
                subtitle: Text('${r['out']}', style: const TextStyle(fontSize: 11)),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try { await Api.I.post('reel_delete', {'id': '${r['id']}', 'file': file ? '1' : '0'}); } on ApiError catch (e) { _snack(e.message); }
    _load();
  }
}

// =====================================================================================
// Editor: the clips the planner picked — trim, reorder, add, music, title; then make it
// =====================================================================================
class ReelEditor extends StatefulWidget {
  final Map<String, dynamic> reel;
  const ReelEditor({super.key, required this.reel});
  @override
  State<ReelEditor> createState() => _ReelEditorState();
}

class _ReelEditorState extends State<ReelEditor> {
  late Map<String, dynamic> r = Map<String, dynamic>.from(widget.reel);
  late List<Map<String, dynamic>> clips = [for (final c in (r['clips'] as List? ?? [])) Map<String, dynamic>.from(c)];
  late final title = TextEditingController(text: '${r['title'] ?? ''}');
  late final overlay = TextEditingController(text: '${r['titleText'] ?? ''}');
  List<Map<String, dynamic>> music = [];
  bool changed = false, busy = false;

  @override
  void initState() {
    super.initState();
    changed = (r['id'] ?? '') == ''; // a new plan is not saved yet
    Api.I.get('reel_music').then((j) { if (mounted) setState(() => music = (j['music'] as List).cast<Map<String, dynamic>>()); }).catchError((_) {});
  }

  double get total => clips.fold(0.0, (a, c) => a + ((c['len'] as num).toDouble() / ((c['speed'] ?? 1) as num).toDouble()));
  void _set(VoidCallback f) => setState(() { f(); changed = true; });
  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Map<String, dynamic> _body() => {
        ...r,
        'title': title.text.trim().isEmpty ? 'Reel' : title.text.trim(),
        'titleText': overlay.text.trim(),
        'clips': [for (final c in clips) {'rel': c['rel'], 'start': c['start'], 'len': c['len'], 'speed': c['speed'] ?? 1, 'th': c['th'] ?? '', 'dur': c['dur'] ?? 0, 'when': c['when'] ?? 0}],
      };

  Future<bool> _saveIt({bool render = false}) async {
    if (clips.isEmpty) { _snack('Add at least one clip'); return false; }
    setState(() => busy = true);
    try {
      final j = await Api.I.post('reel_save', {'reel': jsonEncode(_body()), 'render': render ? '1' : '0'});
      final saved = Map<String, dynamic>.from(j['reel']);
      setState(() { r['id'] = saved['id']; changed = false; });
      if (render) ReelWatch.I.watch('${saved['id']}', '${saved['title']}');
      return true;
    } on ApiError catch (e) {
      _snack(e.message);
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _makeIt() async {
    if (await _saveIt(render: true) && mounted) {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Making your reel on the server — you get a notification when it is ready')));
    }
  }

  Future<void> _trim(int i) async {
    final c = clips[i];
    final dur = ((c['dur'] ?? 0) as num).toDouble();
    final maxEnd = dur > 0 ? dur : (c['start'] as num).toDouble() + (c['len'] as num).toDouble() + 10;
    var range = RangeValues((c['start'] as num).toDouble().clamp(0.0, maxEnd - 0.5).toDouble(), ((c['start'] as num) + (c['len'] as num)).toDouble().clamp(0.5, maxEnd).toDouble());
    var speed = ((c['speed'] ?? 1) as num).toDouble();
    final res = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${c['name'] ?? '${c['rel']}'.split('/').last}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text('Use ${range.start.toStringAsFixed(1)} s → ${range.end.toStringAsFixed(1)} s  ·  ${(range.end - range.start).toStringAsFixed(1)} s of ${maxEnd.toStringAsFixed(1)} s'),
              RangeSlider(
                values: range,
                min: 0, max: maxEnd,
                divisions: (maxEnd * 10).round().clamp(1, 6000),
                onChanged: (v) { if (v.end - v.start >= 0.5 && v.end - v.start <= 30) set(() => range = v); },
              ),
              const Text('Speed', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              SegmentedButton<double>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 0.5, label: Text('0.5×')),
                  ButtonSegment(value: 1, label: Text('1×')),
                  ButtonSegment(value: 1.5, label: Text('1.5×')),
                  ButtonSegment(value: 2, label: Text('2×')),
                ],
                selected: {speed},
                onSelectionChanged: (v) => set(() => speed = v.first),
              ),
              const SizedBox(height: 12),
              Row(children: [
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  onPressed: () => Navigator.pop(ctx, 'remove'),
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Remove clip'),
                ),
                const Spacer(),
                FilledButton(onPressed: () => Navigator.pop(ctx, 'ok'), child: const Text('Done')),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (res == 'ok') {
      _set(() { c['start'] = double.parse(range.start.toStringAsFixed(2)); c['len'] = double.parse((range.end - range.start).toStringAsFixed(2)); c['speed'] = speed; });
    } else if (res == 'remove' && mounted) {
      final ok = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
        title: const Text('Remove this clip from the reel?'),
        content: const Text('Only the clip is taken out of this reel — the video stays on Pi Cloud.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove')),
        ],
      ));
      if (ok == true) _set(() => clips.removeAt(i));
    }
  }

  Future<void> _addClips() async {
    final add = await Navigator.push<List<Map<String, dynamic>>>(context, MaterialPageRoute(builder: (_) => const ClipPicker()));
    if (add != null && add.isNotEmpty) _set(() => clips.addAll(add));
  }

  Future<bool> _leave() async {
    if (!changed || clips.isEmpty) return true;
    final a = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      title: const Text('Keep this reel?'),
      content: const Text('Save it as a draft to finish later, or discard the changes.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, 'drop'), child: const Text('Discard')),
        FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('Save draft')),
      ],
    ));
    if (a == 'save') return _saveIt();
    return a == 'drop';
  }

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
        child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1, color: Colors.grey)),
      );

  @override
  Widget build(BuildContext context) {
    final fmt = '${r['format'] ?? '9:16'}';
    final origVol = ((r['origVol'] ?? 1) as num).toDouble();
    final musicVol = ((r['musicVol'] ?? 0.9) as num).toDouble();
    final mus = '${r['music'] ?? ''}';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) async { if (!did && await _leave() && context.mounted) Navigator.pop(context); },
      child: Scaffold(
        appBar: AppBar(
          title: Text((r['id'] ?? '') == '' ? 'New reel' : 'Edit reel'),
          actions: [
            TextButton.icon(onPressed: busy ? null : () => _saveIt(), icon: const Icon(Icons.save_outlined), label: const Text('Save')),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: _reelColor, padding: const EdgeInsets.symmetric(vertical: 15)),
              onPressed: busy || clips.isEmpty ? null : _makeIt,
              icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.movie_creation_rounded),
              label: Text('Make reel · ${total.toStringAsFixed(1)} s', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
          ),
        ),
        body: ReorderableListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
          buildDefaultDragHandles: false,
          header: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if ((r['desc'] ?? '') != '')
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Text('“${r['desc']}”', style: const TextStyle(fontStyle: FontStyle.italic, color: Colors.grey)),
              ),
            if ((r['note'] ?? '') != '')
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(r['ai'] == 1 ? Icons.auto_awesome_rounded : Icons.info_outline_rounded, size: 16, color: Colors.amber),
                  const SizedBox(width: 6),
                  Expanded(child: Text('${r['note']}', style: const TextStyle(fontSize: 12.5))),
                ]),
              ),
            if (r['ai'] != 1 && (r['looked'] as List? ?? []).isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                child: Text('Looked for: ${(r['looked'] as List).join(', ')}  ·  mood ${r['mood']}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ),
            const SizedBox(height: 10),
            TextField(controller: title, onChanged: (_) => changed = true,
                decoration: const InputDecoration(labelText: 'Name (file name)', border: OutlineInputBorder(), isDense: true)),
            const SizedBox(height: 10),
            TextField(controller: overlay, onChanged: (_) => changed = true, maxLength: 40,
                decoration: const InputDecoration(labelText: 'Title on the video (first 3 s) — empty = none', border: OutlineInputBorder(), isDense: true)),
            _section('Look'),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [
                seg1('9:16', 'Reel 9:16', icon: Icons.crop_portrait_rounded),
                seg1('1:1', '1:1', icon: Icons.crop_square_rounded),
                seg1('16:9', '16:9', icon: Icons.crop_landscape_rounded),
              ],
              selected: {fmt},
              onSelectionChanged: (v) => _set(() => r['format'] = v.first),
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: r['fit'] != 'crop',
              onChanged: (v) => _set(() => r['fit'] = v ? 'blur' : 'crop'),
              title: const Text('Keep the whole picture'),
              subtitle: const Text('On: wide drone shots get a blurred background. Off: fill the screen (sides are cut).'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: r['fade'] == true,
              onChanged: (v) => _set(() => r['fade'] = v),
              title: const Text('Soft fades between clips'),
            ),
            _section('Sound'),
            DropdownButtonFormField<String>(
              isExpanded: true,
              value: music.any((m) => m['rel'] == mus) || mus.isEmpty ? mus : null,
              decoration: const InputDecoration(labelText: 'Music', border: OutlineInputBorder(), isDense: true, prefixIcon: Icon(Icons.music_note_rounded)),
              items: [
                const DropdownMenuItem(value: '', child: Text('No music — original sound')),
                for (final m in music) DropdownMenuItem(value: '${m['rel']}', child: Text('${m['name']}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) => _set(() {
                r['music'] = v ?? '';
                if ((v ?? '') != '' && musicVol == 0) r['musicVol'] = 0.9;
                if ((v ?? '') != '' && origVol >= 1) r['origVol'] = 0.4;
                if ((v ?? '') == '') r['origVol'] = 1.0;
              }),
            ),
            if (music.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 4, left: 4),
                child: Text('No music found yet: put MP3 / M4A files in a folder on Pi Cloud (e.g. Main/Music), then Re-check.', style: TextStyle(fontSize: 11.5, color: Colors.grey)),
              ),
            Row(children: [
              const SizedBox(width: 4),
              const Icon(Icons.videocam_rounded, size: 18),
              const SizedBox(width: 6),
              const SizedBox(width: 92, child: Text('Video sound')),
              Expanded(child: Slider(value: origVol.clamp(0.0, 1.5).toDouble(), max: 1.5, divisions: 15, label: '${(origVol * 100).round()}%', onChanged: (v) => _set(() => r['origVol'] = v))),
            ]),
            if (mus.isNotEmpty)
              Row(children: [
                const SizedBox(width: 4),
                const Icon(Icons.music_note_rounded, size: 18),
                const SizedBox(width: 6),
                const SizedBox(width: 92, child: Text('Music')),
                Expanded(child: Slider(value: musicVol.clamp(0.0, 1.5).toDouble(), max: 1.5, divisions: 15, label: '${(musicVol * 100).round()}%', onChanged: (v) => _set(() => r['musicVol'] = v))),
              ]),
            _section('Clips · ${clips.length} · ${total.toStringAsFixed(1)} s'),
            const Text('Tap a clip to trim it or change speed · hold ☰ to move it', style: TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 6),
          ]),
          footer: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: OutlinedButton.icon(onPressed: _addClips, icon: const Icon(Icons.add_rounded), label: const Text('Add clips')),
          ),
          itemCount: clips.length,
          onReorder: (a, b) => _set(() => clips.insert(b > a ? b - 1 : b, clips.removeAt(a))),
          itemBuilder: (_, i) {
            final c = clips[i];
            final name = '${c['name'] ?? '${c['rel']}'.split('/').last}';
            final sp = ((c['speed'] ?? 1) as num).toDouble();
            return Card(
              key: ObjectKey(c),
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
                onTap: () => _trim(i),
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(width: 64, height: 44, child: c['thumb'] != null
                      ? RetryImage(Api.I.url(c['thumb']), fallback: () => Container(color: Colors.black12, child: const Icon(Icons.movie_rounded)))
                      : Container(color: Colors.black12, child: const Icon(Icons.movie_rounded))),
                ),
                title: Text('${i + 1}. $name', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                subtitle: Text('from ${(c['start'] as num).toStringAsFixed(1)} s · ${(c['len'] as num).toStringAsFixed(1)} s${sp != 1 ? ' · ${sp}×' : ''}',
                    style: const TextStyle(fontSize: 12)),
                trailing: ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.drag_handle_rounded))),
              ),
            );
          },
        ),
      ),
    );
  }
}

// =====================================================================================
// Pick moments from studied videos
// =====================================================================================
class ClipPicker extends StatefulWidget {
  const ClipPicker({super.key});
  @override
  State<ClipPicker> createState() => _ClipPickerState();
}

class _ClipPickerState extends State<ClipPicker> {
  final q = TextEditingController();
  List<Map<String, dynamic>> vids = [];
  final picked = <Map<String, dynamic>>[];
  bool loading = true;
  Timer? _deb;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      final j = await Api.I.get('reel_videos', {'q': q.text});
      if (mounted) setState(() => vids = (j['videos'] as List).cast<Map<String, dynamic>>());
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  bool _has(String rel, double s) => picked.any((p) => p['rel'] == rel && (p['start'] as double) == s);

  void _toggle(Map<String, dynamic> v, double s, double e, String? th, String? thumb) {
    final start = double.parse((s + 0.1).toStringAsFixed(2));
    setState(() {
      if (_has(v['rel'], start)) {
        picked.removeWhere((p) => p['rel'] == v['rel'] && p['start'] == start);
      } else {
        picked.add({'rel': v['rel'], 'name': v['name'], 'start': start, 'len': double.parse(((e - s - 0.2).clamp(0.8, 3.0)).toStringAsFixed(2)),
            'speed': 1, 'th': th ?? '', 'thumb': thumb, 'dur': v['dur'], 'when': v['when']});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: q,
          decoration: const InputDecoration(hintText: 'Search: drone, car, august, sunset…', border: InputBorder.none),
          onChanged: (_) { _deb?.cancel(); _deb = Timer(const Duration(milliseconds: 400), _load); },
        ),
        actions: [
          FilledButton(onPressed: picked.isEmpty ? null : () => Navigator.pop(context, picked), child: Text('Add ${picked.length}')),
          const SizedBox(width: 8),
        ],
      ),
      body: loading && vids.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : vids.isEmpty
              ? const Center(child: Text('No studied videos match'))
              : ListView.builder(
                  padding: const EdgeInsets.all(10),
                  itemCount: vids.length,
                  itemBuilder: (_, i) {
                    final v = vids[i];
                    final segs = (v['segs'] as List).cast<Map<String, dynamic>>();
                    final when = DateTime.fromMillisecondsSinceEpoch(((v['when'] ?? 0) as num).toInt() * 1000);
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${v['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                          Text('${(v['dur'] as num).toStringAsFixed(0)} s · ${when.toString().substring(0, 10)} · ${(v['tags'] as List).take(6).map((t) => '#$t').join(' ')}',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                          const SizedBox(height: 6),
                          SizedBox(
                            height: 74,
                            child: ListView(scrollDirection: Axis.horizontal, children: [
                              for (final s in segs)
                                Builder(builder: (_) {
                                  final st = double.parse((((s['s'] as num).toDouble()) + 0.1).toStringAsFixed(2));
                                  final on = _has(v['rel'], st);
                                  return GestureDetector(
                                    onTap: () => _toggle(v, (s['s'] as num).toDouble(), (s['e'] as num).toDouble(), s['th'], s['thumb']),
                                    child: Container(
                                      margin: const EdgeInsets.only(right: 6),
                                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(9), border: Border.all(color: on ? _reelColor : Colors.transparent, width: 3)),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: Stack(children: [
                                          SizedBox(width: 104, height: 68, child: RetryImage(Api.I.url(s['thumb']), fallback: () => Container(color: Colors.black12))),
                                          Positioned(right: 3, bottom: 3, child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                            color: Colors.black54,
                                            child: Text('${(s['s'] as num).toStringAsFixed(0)}s', style: const TextStyle(color: Colors.white, fontSize: 10)),
                                          )),
                                          if (on) const Positioned(left: 3, top: 3, child: Icon(Icons.check_circle, color: Colors.white, size: 18)),
                                        ]),
                                      ),
                                    ),
                                  );
                                }),
                            ]),
                          ),
                        ]),
                      ),
                    );
                  },
                ),
    );
  }
}
