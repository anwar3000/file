import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'theme.dart';

/// Copy everything from Google Drive to the server (runs on the server with rclone:
/// Google → server directly, not through the phone or Cloudflare). Nothing is deleted.
class GDriveScreen extends StatefulWidget {
  const GDriveScreen({super.key});
  @override
  State<GDriveScreen> createState() => _GDriveScreenState();
}

class _GDriveScreenState extends State<GDriveScreen> {
  Map<String, dynamic>? st;
  String? error;
  Timer? timer;
  final code = TextEditingController();
  final folder = TextEditingController(text: 'Google Drive');
  String? drive;
  bool shared = false, nightly = false, busy = false, initDone = false;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 3), (_) { if (mounted && TickerMode.of(context)) _load(); });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await Api.I.get('gdrive_status');
      if (!mounted) return;
      setState(() {
        st = s;
        error = null;
        if (!initDone) {
          final job = (s['job'] as Map?) ?? {};
          if (job['folder'] != null) folder.text = job['folder'];
          drive = job['drive'];
          shared = job['shared'] == true;
          nightly = job['nightly'] == true;
          initDone = true;
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _do(Future<void> Function() fn, [String? ok]) async {
    setState(() => busy = true);
    try {
      await fn();
      if (ok != null) _toast(ok);
    } catch (e) {
      _toast('$e');
    }
    if (mounted) setState(() => busy = false);
    _load();
  }

  Future<bool> _confirm(String t, String b, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(t), content: Text(b), actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ]),
      ) ==
      true;

  @override
  Widget build(BuildContext context) {
    final s = st;
    final drives = Api.I.drives;
    drive ??= (drives.where((d) => d.backup && !d.sd).firstOrNull ?? drives.where((d) => !d.sd).firstOrNull ?? drives.firstOrNull)?.name;
    return Scaffold(
      appBar: AppBar(title: const Text('Google Drive import')),
      body: s == null
          ? Center(child: error != null ? Padding(padding: const EdgeInsets.all(24), child: Text(error!)) : const CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(14), children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF4285F4), Color(0xFF34A853)]), borderRadius: BorderRadius.circular(20)),
                child: const Row(children: [
                  Icon(Icons.add_to_drive_rounded, color: Colors.white, size: 40),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text('Copy all your Google Drive files to your own server. They stay here even if you delete them on Google.',
                        style: TextStyle(color: Colors.white)),
                  ),
                ]),
              ),
              if (s['installed'] != true)
                const Card(child: ListTile(leading: Icon(Icons.warning_amber, color: Colors.orange),
                    title: Text('rclone is not installed on the server'), subtitle: Text('On the Pi run: sudo bash pi-setup/install.sh'))),
              const SizedBox(height: 8),
              _step1(s),
              _step2(s, drives),
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text('Google Photos is separate from Google Drive and is not included. Keep using phone backup for photos.',
                    style: TextStyle(color: Colors.grey, fontSize: 12)),
              ),
            ]),
    );
  }

  Widget _step1(Map<String, dynamic> s) {
    final connected = s['connected'] == true;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('1 · Google account', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          if (connected)
            Row(children: [
              const Icon(Icons.check_circle, color: Brand.green),
              const SizedBox(width: 8),
              const Expanded(child: Text('Connected')),
              TextButton(
                onPressed: busy ? null : () async {
                  if (await _confirm('Disconnect Google account?', 'Pi Cloud forgets the sign-in. Files already copied are kept.', 'Disconnect')) {
                    _do(() => Api.I.post('gdrive_disconnect', {}));
                  }
                },
                child: const Text('Disconnect', style: TextStyle(color: Colors.red)),
              ),
            ])
          else ...[
            FilledButton.icon(
              icon: const Icon(Icons.login_rounded),
              label: const Text('Connect Google account'),
              onPressed: busy
                  ? null
                  : () => _do(() async {
                        final j = await Api.I.get('gdrive_auth_start', null, const Duration(seconds: 30));
                        await launchUrl(Uri.parse(j['url']), mode: LaunchMode.externalApplication);
                      }),
            ),
            const SizedBox(height: 10),
            const Text('After you allow access, the browser shows "This site can\'t be reached". That\'s expected. '
                'Copy the whole address from the browser (it starts with http://127.0.0.1:53682/?state=) and paste it here:',
                style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: TextField(controller: code, decoration: const InputDecoration(hintText: 'http://127.0.0.1:53682/?state=…', border: OutlineInputBorder(), isDense: true))),
              IconButton(icon: const Icon(Icons.content_paste_rounded), onPressed: () async {
                final c = await Clipboard.getData('text/plain');
                if (c?.text != null) code.text = c!.text!;
              }),
            ]),
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: busy ? null : () => _do(() => Api.I.post('gdrive_auth_finish', {'code': code.text.trim()}), 'Google Drive connected'),
              child: const Text('Finish'),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _step2(Map<String, dynamic> s, List<CloudItem> drives) {
    final running = s['running'] == true;
    final stats = s['stats'] as Map?;
    final job = (s['job'] as Map?) ?? {};
    final errors = ((s['errors'] as List?) ?? []).cast<String>();
    final bytes = (stats?['bytes'] as num?) ?? 0, total = (stats?['totalBytes'] as num?) ?? 0;
    final eta = (stats?['eta'] as num?)?.toInt();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('2 · Copy to the server', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 4),
          const Text('Google Docs, Sheets and Slides are saved as Word, Excel and PowerPoint. Running it again only fetches new or changed files.',
              style: TextStyle(color: Colors.grey, fontSize: 12)),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            value: drives.any((d) => d.name == drive) ? drive : null,
            decoration: const InputDecoration(labelText: 'Drive', border: OutlineInputBorder(), isDense: true),
            items: [for (final d in drives) DropdownMenuItem(value: d.name, child: Text('${d.name} · ${fmtSize(d.free)} free${d.sd ? ' (SD card)' : ''}'))],
            onChanged: running ? null : (v) => setState(() => drive = v),
          ),
          const SizedBox(height: 10),
          TextField(controller: folder, enabled: !running, decoration: const InputDecoration(labelText: 'Folder', border: OutlineInputBorder(), isDense: true)),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: shared, onChanged: running ? null : (v) => setState(() => shared = v ?? false),
              title: const Text('Also copy "Shared with me"')),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: nightly, title: const Text('Repeat every night'), subtitle: const Text('3:30 AM, new files only'),
              onChanged: (v) { setState(() => nightly = v); Api.I.post('gdrive_nightly', {'on': v ? '1' : '0'}); }),
          if (stats != null || running) ...[
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: Text(running ? 'Copying…' : (job['finished'] != null && job['finished'] != 0 ? 'Finished ✓' : 'Stopped'),
                  style: const TextStyle(fontWeight: FontWeight.w600))),
              if (stats != null) Text('${fmtSize((stats['speed'] as num?) ?? 0)}/s${eta != null && running ? ' · ${eta ~/ 3600}h ${eta % 3600 ~/ 60}m left' : ''}',
                  style: const TextStyle(fontSize: 12)),
            ]),
            const SizedBox(height: 6),
            Meter(total > 0 ? bytes / total * 100 : 0, color: Brand.blue),
            const SizedBox(height: 4),
            if (stats != null)
              Text('${fmtSize(bytes)} of ${fmtSize(total)} · ${stats['transfers']} of ${stats['totalTransfers']} files${(stats['errors'] ?? 0) != 0 ? ' · ⚠ ${stats['errors']} errors' : ''}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
            for (final e in errors) Text(e, style: const TextStyle(fontSize: 11, color: Colors.red), maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
          const SizedBox(height: 10),
          Row(children: [
            FilledButton.icon(
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Start copy'),
              onPressed: busy || running || s['connected'] != true || drive == null
                  ? null
                  : () => _do(() => Api.I.post('gdrive_start', {'drive': drive, 'folder': folder.text.trim(), 'shared': shared ? '1' : '0', 'nightly': nightly ? '1' : '0'}), 'Copy started'),
            ),
            const SizedBox(width: 10),
            if (running)
              OutlinedButton.icon(
                icon: const Icon(Icons.stop_rounded, color: Colors.red),
                label: const Text('Stop', style: TextStyle(color: Colors.red)),
                onPressed: () async {
                  if (await _confirm('Stop the copy?', 'Files copied so far are kept. Start again later to continue.', 'Stop')) {
                    _do(() => Api.I.post('gdrive_stop', {}));
                  }
                },
              ),
          ]),
        ]),
      ),
    );
  }
}
