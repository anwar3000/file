import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Talks to the Android foreground service (native/TransferService.kt) that keeps uploads, backups
/// and copies running at full speed when the app is in the background or the screen is off.
class BgService {
  static const _ch = MethodChannel('picloud/bg');
  static bool _on = false;
  static DateTime _last = DateTime(2000);

  static Future<void> start(String title) async {
    if (!Platform.isAndroid || _on) return;
    try {
      await _ch.invokeMethod('start', {'title': title, 'text': 'Starting…'});
      _on = true;
    } catch (_) {} // Android may refuse when the app is already in the background: the transfer still runs
  }

  /// Progress notification; called often, sent at most once a second.
  static void update(String title, String text, int progress) {
    if (!_on) return;
    final now = DateTime.now();
    if (now.difference(_last).inMilliseconds < 1000) return;
    _last = now;
    _ch.invokeMethod('update', {'title': title, 'text': text, 'progress': progress}).catchError((_) => null);
  }

  /// Stop; with a [title] a "finished" notification stays (useful when the app is in the background).
  static Future<void> stop({String? title, String? text}) async {
    if (!_on) return;
    _on = false;
    try { await _ch.invokeMethod('stop', {'title': title ?? '', 'text': text ?? ''}); } catch (_) {}
  }

  /// Once: let Pi Cloud show its progress notification and keep running in the background.
  static Future<void> askOnce(BuildContext context) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('askNotify');
      final p = await SharedPreferences.getInstance();
      if (p.getBool('bg_asked') == true) return;
      final ok = await _ch.invokeMethod<bool>('batteryOk') ?? true;
      if (ok || !context.mounted) return;
      await p.setBool('bg_asked', true);
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Keep uploading in the background?'),
          content: const Text('So backups and uploads keep full speed when you switch to another app or the screen turns off, '
              'allow Pi Cloud to run without battery restrictions.\n\nOn the next screen choose “Allow”.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continue')),
          ],
        ),
      );
      if (go == true) await _ch.invokeMethod('askBattery');
    } catch (_) {}
  }

  static Future<bool> batteryOk() async {
    if (!Platform.isAndroid) return true;
    try { return await _ch.invokeMethod<bool>('batteryOk') ?? true; } catch (_) { return true; }
  }

  static Future<void> askBattery() async {
    try { await _ch.invokeMethod('askBattery'); } catch (_) {}
  }
}
