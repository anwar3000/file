import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'main.dart' show FolderPicker;
import 'props.dart';

/// Tools in the side menu: Drive compare, Copy / Backup (clone, from → to), Speed test, newest app.

Future<String?> _pick(BuildContext context, String title) =>
    showDialog<String>(context: context, builder: (_) => FolderPicker(start: '', title: title));

void _toast(BuildContext context, String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

/// Drive compare: a screen with two boxes (side by side, or one above the other on a phone).
/// Tap a box to choose its drive or folder, then Compare → counts, what is already there, what is missing (+ copy them)
Future<void> compareTool(BuildContext context) async {
  Navigator.push(context, MaterialPageRoute(builder: (_) => const CompareSetupScreen()));
}

class CompareSetupScreen extends StatefulWidget {
  const CompareSetupScreen({super.key});
  @override
  State<CompareSetupScreen> createState() => _CompareSetupScreenState();
}

class _CompareSetupScreenState extends State<CompareSetupScreen> {
  String a = '', b = '';

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) { if (mounted) setState(() { a = p.getString('cmp_a') ?? ''; b = p.getString('cmp_b') ?? ''; }); });
  }

  Future<void> _choose(bool first) async {
    final cur = first ? a : b;
    final r = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: cur, title: first ? 'Compare — this drive or folder' : '…with this drive or folder'));
    if (r == null || r.isEmpty || !mounted) return;
    setState(() { if (first) { a = r; } else { b = r; } });
    final p = await SharedPreferences.getInstance();
    await p.setString(first ? 'cmp_a' : 'cmp_b', r);
  }

  void _swap() async {
    setState(() { final t = a; a = b; b = t; });
    final p = await SharedPreferences.getInstance();
    await p.setString('cmp_a', a); await p.setString('cmp_b', b);
  }

  Widget _box(bool first) {
    final v = first ? a : b;
    final cs = Theme.of(context).colorScheme;
    final name = v.isEmpty ? '' : v.split('/').last;
    return Material(
      color: v.isEmpty ? cs.surfaceContainerHighest.withOpacity(.5) : cs.primaryContainer.withOpacity(.55),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _choose(first),
        child: Container(
          constraints: const BoxConstraints(minHeight: 150),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(18),
              border: Border.all(color: v.isEmpty ? cs.outline : cs.primary, width: v.isEmpty ? 1.2 : 2)),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(first ? 'Compare this' : 'With this', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13.5)),
            const SizedBox(height: 8),
            Icon(v.isEmpty ? Icons.add_circle_outline_rounded : (v.contains('/') ? Icons.folder_rounded : Icons.storage_rounded),
                size: 40, color: v.isEmpty ? cs.outline : cs.primary),
            const SizedBox(height: 8),
            Text(v.isEmpty ? 'Tap to choose a drive or folder' : name, textAlign: TextAlign.center,
                style: TextStyle(fontSize: v.isEmpty ? 15 : 18, fontWeight: v.isEmpty ? FontWeight.w400 : FontWeight.w600)),
            if (v.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('/$v', textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              Text('Tap to change', style: TextStyle(fontSize: 12.5, color: cs.primary)),
            ],
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = a.isNotEmpty && b.isNotEmpty;
    final same = ready && a == b;
    final swap = IconButton.filledTonal(tooltip: 'Swap', onPressed: (a.isEmpty && b.isEmpty) ? null : _swap, icon: const Icon(Icons.swap_vert_rounded));
    return Scaffold(
      appBar: AppBar(title: const Text('Drive compare')),
      body: SafeArea(child: LayoutBuilder(builder: (c, box) {
        final wide = box.maxWidth > 640;
        final boxes = wide
            ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                Expanded(child: _box(true)),
                Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: RotatedBox(quarterTurns: 1, child: swap)),
                Expanded(child: _box(false)),
              ])
            : Column(children: [_box(true), Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: swap), _box(false)]);
        return ListView(padding: const EdgeInsets.all(16), children: [
          boxes,
          const SizedBox(height: 18),
          if (same) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Pick two different folders', textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: ready && !same ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => PropsScreen(path: a, compareWith: b))) : null,
            icon: const Icon(Icons.compare_arrows_rounded), label: const Text('Compare'),
          ),
          const SizedBox(height: 10),
          Text('Shows how many files, pictures and videos each has, which are already in the second one and which are still missing — and lets you copy the missing ones. Nothing is deleted.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]);
      })),
    );
  }
}

/// Copy / Backup: clone a drive, or copy one folder to another — on the server, folders kept, nothing deleted
Future<void> copyTool(BuildContext context, {required bool clone}) async {
  final from = await _pick(context, clone ? 'Clone — which drive?' : 'Copy from…');
  if (from == null || from.isEmpty || !context.mounted) return;
  final to = await _pick(context, clone ? 'Clone /$from into…' : 'Copy /$from to…');
  if (to == null || to.isEmpty || !context.mounted) return;
  if (to == from || to.startsWith('$from/')) return _toast(context, 'The target cannot be inside the source');
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(clone ? 'Clone the drive?' : 'Copy?'),
      content: Text('Everything in /$from is copied to /$to with the same folders.\n\n'
          'Files already there are skipped. Nothing is deleted on either side. It runs on the server — you can close the app.'),
      actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Start'))],
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    await Api.I.post('d2d_start', {'from': from, 'to': to, 'both': '0'});
    if (context.mounted) _toast(context, 'Copying on the server — see Activity');
  } catch (e) {
    if (context.mounted) _toast(context, '$e');
  }
}

/// the newest Android app
Future<void> openLatestApp(BuildContext context) async {
  final ok = await launchUrl(Uri.parse('https://github.com/anwar3000/file/releases/latest/download/PiCloud.apk'), mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) _toast(context, 'Could not open the download');
}

/// network speed between this phone and the server
class SpeedTestScreen extends StatefulWidget {
  const SpeedTestScreen({super.key});
  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen> {
  double? down, up;
  String? err;
  bool busy = false;

  Future<void> _run() async {
    setState(() { busy = true; down = up = null; err = null; });
    try {
      final d = await Api.I.speedDown(20);
      if (mounted) setState(() => down = d);
      final u = await Api.I.speedUp(20);
      if (mounted) setState(() => up = u);
    } catch (e) {
      if (mounted) setState(() => err = '$e');
    }
    if (mounted) setState(() => busy = false);
  }

  Widget _big(String t, double? v, Color c) => Expanded(
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: c.withOpacity(.14), borderRadius: BorderRadius.circular(18)),
          child: Column(children: [
            Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(v == null ? (busy ? '…' : '–') : v.toStringAsFixed(1), style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, color: c)),
            Text('MB/s', style: TextStyle(color: Theme.of(context).hintColor)),
            if (v != null) Text('${(v * 8).toStringAsFixed(0)} Mbit/s', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Speed test')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Text('Between this phone and the server, ${Api.I.usingLocal ? 'at home (home address)' : 'through the internet (Cloudflare)'}.',
              style: TextStyle(color: Theme.of(context).hintColor)),
          const SizedBox(height: 16),
          Row(children: [_big('Download', down, const Color(0xFF10B981)), const SizedBox(width: 12), _big('Upload', up, const Color(0xFF3B82F6))]),
          if (err != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(err!, style: const TextStyle(color: Colors.red))),
          const SizedBox(height: 18),
          FilledButton.icon(onPressed: busy ? null : _run, icon: const Icon(Icons.speed_rounded), label: Text(busy ? 'Testing… (20 MB each way)' : 'Start')),
        ]),
      );
}
