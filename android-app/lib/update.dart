import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

/// In-app updates: checks the latest GitHub release, downloads the APK and opens Android's installer.
class Updater {
  static const repo = 'anwar3000/file';

  /// {version: '1.5.0', build: 15, url: <apk>, notes: '...'} or null
  static Future<Map<String, dynamic>?> latest() async {
    final r = await http
        .get(Uri.parse('https://api.github.com/repos/$repo/releases/latest'), headers: {'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) return null;
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final m = RegExp(r'v?(\d+\.\d+\.\d+)(?:-build(\d+))?').firstMatch(j['tag_name'] ?? '');
    if (m == null) return null;
    final asset = (j['assets'] as List).cast<Map>().firstWhere((a) => a['name'] == 'PiCloud.apk', orElse: () => {});
    if (asset['browser_download_url'] == null) return null;
    return {
      'version': m.group(1)!,
      'build': int.tryParse(m.group(2) ?? '') ?? 0,
      'url': asset['browser_download_url'],
      'size': asset['size'] ?? 0,
      'notes': j['body'] ?? '',
    };
  }

  static bool newer(String a, String b) {
    final x = a.split('.').map(int.parse).toList(), y = b.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (x[i] != y[i]) return x[i] > y[i];
    }
    return false;
  }

  /// Quiet check at start-up (at most every 6 hours) → shows a banner if a newer version exists.
  static Future<void> autoCheck(BuildContext context, String current) async {
    try {
      final p = await SharedPreferences.getInstance();
      final last = p.getInt('upd_last') ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - last < 6 * 3600 * 1000) return;
      await p.setInt('upd_last', DateTime.now().millisecondsSinceEpoch);
      final rel = await latest();
      if (rel == null || !newer(rel['version'], current) || !context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 12),
        content: Text('Pi Cloud ${rel['version']} is available'),
        action: SnackBarAction(label: 'Update', onPressed: () => install(context, rel)),
      ));
    } catch (_) {}
  }

  /// Manual check (Server screen → App).
  static Future<void> check(BuildContext context, String current) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final rel = await latest();
      if (!context.mounted) return;
      if (rel == null) {
        messenger.showSnackBar(const SnackBar(content: Text('Could not check for updates')));
        return;
      }
      final isNew = newer(rel['version'], current);
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(isNew ? Icons.system_update_rounded : Icons.verified_rounded, color: isNew ? Brand.blue : Brand.green, size: 36),
          title: Text(isNew ? 'Update to ${rel['version']}?' : 'You have the latest version'),
          content: Text(isNew
              ? 'Installed: $current\nNew: ${rel['version']} (${fmt(rel['size'])})\n\nThe update downloads now and Android asks you to confirm the install.'
              : 'Pi Cloud $current is up to date. You can reinstall it if something looks wrong.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Close')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(isNew ? 'Update' : 'Reinstall')),
          ],
        ),
      );
      if (go == true && context.mounted) await install(context, rel);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not check for updates: $e')));
    }
  }

  static String fmt(dynamic b) => '${((b as num) / 1048576).toStringAsFixed(1)} MB';

  static Future<void> install(BuildContext context, Map<String, dynamic> rel) async {
    final progress = ValueNotifier<double>(0);
    final nav = Navigator.of(context, rootNavigator: true);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text('Downloading ${rel['version']}…'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v == 0 ? null : v),
            const SizedBox(height: 8),
            Text(v == 0 ? '' : '${(v * 100).toStringAsFixed(0)}%'),
          ]),
        ),
      ),
    );
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/PiCloud-update.apk');
      final res = await http.Client().send(http.Request('GET', Uri.parse(rel['url'])));
      if (res.statusCode != 200) throw 'Download failed (${res.statusCode})';
      final total = res.contentLength ?? (rel['size'] as num).toInt();
      final sink = f.openWrite();
      int got = 0;
      await for (final c in res.stream) {
        sink.add(c);
        got += c.length;
        if (total > 0) progress.value = got / total;
      }
      await sink.close();
      nav.pop();
      // Opens Android's installer (first time: allow "Install unknown apps" for Pi Cloud)
      final r = await OpenFilex.open(f.path, type: 'application/vnd.android.package-archive');
      if (r.type != ResultType.done && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open installer: ${r.message}')));
      }
    } catch (e) {
      nav.pop();
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }
}
