import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'main.dart' show FolderPicker;
import 'props.dart';

/// Tools in the side menu: Drive compare, Copy / Backup (clone, from → to), Speed test, newest app.

Future<String?> _pick(BuildContext context, String title) =>
    showDialog<String>(context: context, builder: (_) => FolderPicker(start: '', title: title));

void _toast(BuildContext context, String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

/// Drive compare: pick two drives / folders → counts, what is already there, what is missing (+ copy them)
Future<void> compareTool(BuildContext context) async {
  final a = await _pick(context, 'Compare — first drive or folder');
  if (a == null || a.isEmpty || !context.mounted) return;
  final b = await _pick(context, '…with which drive or folder?');
  if (b == null || b.isEmpty || !context.mounted) return;
  if (a == b) return _toast(context, 'Pick two different folders');
  Navigator.push(context, MaterialPageRoute(builder: (_) => PropsScreen(path: a, compareWith: b)));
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
