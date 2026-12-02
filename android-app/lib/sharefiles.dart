import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'api.dart';
import 'uploads.dart';

/// Downloads the original file(s) to the phone (temporary) and hands them to other apps:
///   share  → Android share sheet (Snapseed, Lightroom, WhatsApp, Gmail…)
///   open   → "Open with" an installed app (gallery, editor, PDF reader…)
class ShareFiles {
  static Future<List<File>> _fetch(BuildContext context, List<CloudItem> items) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/shared');
    await dir.create(recursive: true);
    final out = <File>[];
    Transfer.I.begin('Preparing ${items.length == 1 ? items.first.name : '${items.length} files'}…');
    try {
      for (final it in items) {
        final f = File('${dir.path}/${it.name}');
        // already downloaded with the same size? reuse it
        if (await f.exists() && await f.length() == it.size) { out.add(f); continue; }
        int last = 0;
        await Api.I.download(it.path, f, onProgress: (g, t) { Transfer.I.addBytes(g - last); last = g; });
        out.add(f);
      }
    } finally {
      Transfer.I.end();
    }
    return out;
  }

  static Future<void> share(BuildContext context, List<CloudItem> items) async {
    final files = items.where((i) => !i.isDir).toList();
    if (files.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final got = await _fetch(context, files);
      await Share.shareXFiles([for (final f in got) XFile(f.path)]);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not share: $e')));
    }
  }

  static Future<void> openWith(BuildContext context, CloudItem item) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final got = await _fetch(context, [item]);
      final r = await OpenFilex.open(got.first.path);
      if (r.type != ResultType.done) messenger.showSnackBar(SnackBar(content: Text('No app can open this file: ${r.message}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not open: $e')));
    }
  }
}
