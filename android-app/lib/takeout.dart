import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'main.dart' show FolderPicker;

/// Google Photos via Google Takeout: Google no longer lets apps read a Google Photos library, so you export it
/// once with Takeout ("Add to Drive"), the Google Drive copy brings the archives to the server, and this imports them:
///   <target>/<album>/<YYYY-MM>/<file>  with the original dates, duplicates and phone originals skipped.
class TakeoutCard extends StatefulWidget {
  const TakeoutCard({super.key});
  @override
  State<TakeoutCard> createState() => _TakeoutCardState();
}

class _TakeoutCardState extends State<TakeoutCard> {
  Map<String, dynamic>? job;
  Map<String, dynamic>? scan;
  String source = '';
  String target = '';
  bool skipPhone = true;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool get running => job?['running'] == true;

  Future<void> _init() async {
    try {
      final s = await Api.I.get('takeout_status');
      final g = await Api.I.get('takeout_suggest');
      if (!mounted) return;
      setState(() { job = s; source = g['path'] ?? ''; });
      if (source.isNotEmpty) await _scan();
      if (running) _startPoll();
    } catch (_) {}
  }

  Future<void> _scan() async {
    try {
      final r = await Api.I.get('takeout_scan', {'path': source});
      if (mounted) setState(() { scan = r; if (target.isEmpty) target = r['target'] ?? ''; });
    } catch (e) {
      if (mounted) setState(() => scan = {'error': '$e'});
    }
  }

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      try {
        final s = await Api.I.get('takeout_status');
        if (!mounted) return;
        setState(() => job = s);
        if (s['running'] != true) _poll?.cancel();
      } catch (_) {}
    });
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _start() async {
    try {
      await Api.I.post('takeout_start', {'source': source, 'target': target, 'skipPhone': skipPhone ? '1' : '0'});
      setState(() => job = {'running': true, 'phase': 'Starting…'});
      _startPoll();
    } catch (e) { _toast('$e'); }
  }

  Widget _step(int n, String t) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(radius: 11, backgroundColor: const Color(0xFFEA4335), child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 12))),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: const TextStyle(fontSize: 13))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final j = job;
    final sc = scan;
    final n = ((sc?['archives'] as List?) ?? []).length;
    final ready = sc != null && sc['error'] == null && (n > 0 || sc['unpacked'] == true) && target.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('3 · Google Photos (with Google Takeout)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 6),
          const Text('Google no longer lets apps read your Google Photos library. Export it once with Google Takeout, then import it here.',
              style: TextStyle(fontSize: 13)),
          _step(1, 'Open Google Takeout → “Deselect all” → tick only “Google Photos” → Next → Destination “Add to Drive”, file type .zip, size 50 GB → Create export.'),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => launchUrl(Uri.parse('https://takeout.google.com/'), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('takeout.google.com'),
            ),
          ),
          _step(2, 'When Google emails that the export is ready (hours to a few days), run the Google Drive copy above. The archives arrive in “My Drive / Takeout”.'),
          _step(3, 'Import them:'),
          const SizedBox(height: 8),
          // source
          Row(children: [
            const Icon(Icons.archive_outlined, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(source.isEmpty ? 'Pick the folder with the Takeout files' : '/$source', style: const TextStyle(fontWeight: FontWeight.w600)),
                if (sc != null)
                  Text(sc['error'] != null
                      ? '${sc['error']}'
                      : n > 0
                          ? '$n archive${n == 1 ? '' : 's'} · ${fmtSize((sc['bytes'] ?? 0) as num)}'
                          : sc['unpacked'] == true ? 'Unpacked Google Photos folder' : 'No Takeout files found here yet',
                      style: TextStyle(fontSize: 12, color: ready ? Colors.grey : Colors.orange)),
              ]),
            ),
            TextButton(
              onPressed: running ? null : () async {
                final p = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: source, title: 'Folder with the Takeout files'));
                if (p != null && p.isNotEmpty) { setState(() => source = p); _scan(); }
              },
              child: const Text('Change…'),
            ),
          ]),
          // target
          Row(children: [
            const Icon(Icons.photo_library_outlined, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(target.isEmpty ? 'Pick where the photos go' : '/$target', style: const TextStyle(fontWeight: FontWeight.w600)),
                const Text('Inside: album / month, with the original dates', style: TextStyle(fontSize: 12, color: Colors.grey)),
              ]),
            ),
            TextButton(
              onPressed: running ? null : () async {
                final start = target.contains('/') ? target.substring(0, target.lastIndexOf('/')) : target;
                final p = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: start, title: 'Put the Google Photos in'));
                if (p != null && p.isNotEmpty) setState(() => target = p);
              },
              child: const Text('Change…'),
            ),
          ]),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: skipPhone,
            onChanged: running ? null : (v) => setState(() => skipPhone = v == true),
            title: const Text('Skip photos already in my phone backups'),
            subtitle: const Text('Same file name. Your phone backups have the originals; Google’s copies may be compressed (“Storage saver”).'),
          ),
          if (running && j != null) ...[
            LinearProgressIndicator(
                value: (j['files'] ?? 0) > 0 ? ((j['done'] ?? 0) / j['files']).clamp(0.0, 1.0).toDouble() : null,
                minHeight: 6, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 6),
            Text('${j['phase']}  ·  ${j['done'] ?? 0} of ${j['files'] ?? 0}  ·  ${j['imported'] ?? 0} imported'),
            if ((j['current'] ?? '') != '')
              Text('${j['current']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async { await Api.I.post('takeout_stop', {}); _toast('Stopping…'); },
              icon: const Icon(Icons.stop),
              label: const Text('Stop'),
            ),
          ] else ...[
            if (j != null && (j['finished'] ?? 0) != 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  (j['phase'] ?? '').toString().startsWith('Finished')
                      ? '✓ Last import: ${j['imported']} imported · ${j['skipped']} already in Pi Cloud'
                          '${(j['phoneSkipped'] ?? 0) > 0 ? ' · ${j['phoneSkipped']} in phone backups' : ''}'
                          '${(j['errors'] ?? 0) > 0 ? ' · ${j['errors']} failed' : ''}'
                      : 'Last import: ${j['phase']}',
                  style: TextStyle(fontSize: 13, color: (j['phase'] ?? '').toString().startsWith('Finished') ? null : Colors.red),
                ),
              ),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEA4335)),
                onPressed: ready ? _start : null,
                icon: const Icon(Icons.download_rounded),
                label: const Text('Import Google Photos'),
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Safe to run again: anything already imported is skipped. The archives are kept — delete them in Files afterwards to free space.',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
            ),
          ],
        ]),
      ),
    );
  }
}
