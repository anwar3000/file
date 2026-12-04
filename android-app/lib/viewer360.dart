import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'api.dart';
import 'theme.dart';

bool is360File(String name) => RegExp(r'\.(insv|insp)$', caseSensitive: false).hasMatch(name);

/// Insta360 .insv / .insp in a 360° viewer: drag to look around, pinch to zoom, move the phone.
/// The first time, the server turns the two fisheye pictures into one panorama (kept for next time).
class View360Screen extends StatefulWidget {
  final String path, title;
  const View360Screen({super.key, required this.path, required this.title});
  static Future<void> open(BuildContext context, String path, String title) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => View360Screen(path: path, title: title)));
  @override
  State<View360Screen> createState() => _View360ScreenState();
}

class _View360ScreenState extends State<View360Screen> {
  Map<String, dynamic>? info;
  String? error;
  WebViewController? web;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    _check(start: true);
  }

  @override
  void dispose() {
    _t?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _check({bool start = false}) async {
    try {
      var j = await Api.I.get('v360', {'path': widget.path});
      if (start && (j['state'] == 'none' || j['state'] == 'failed')) j = await Api.I.post('v360_make', {'path': widget.path});
      if (!mounted) return;
      setState(() { info = j; error = null; });
      if (j['state'] == 'ready') {
        _open(j);
      } else if (j['state'] == 'working') {
        _t?.cancel();
        _t = Timer(const Duration(seconds: 2), _check);
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _open(Map<String, dynamic> j) {
    if (web != null) return;
    final src = Api.I.url('${j['url']}');
    final page = '${Api.I.url('v360.html')}#src=${Uri.encodeComponent(src)}&type=${j['type']}&title=${Uri.encodeComponent(widget.title)}';
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..loadRequest(Uri.parse(page));
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    setState(() => web = c);
  }

  @override
  Widget build(BuildContext context) {
    final j = info;
    final p = ((j?['progress'] ?? 0) as num).toDouble();
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: web != null
          ? null
          : AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: web != null
          ? Stack(children: [
              WebViewWidget(controller: web!),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: IconButton.filledTonal(
                    style: IconButton.styleFrom(backgroundColor: Colors.black45, foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                ),
              ),
            ])
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.threesixty_rounded, color: Brand.gold, size: 64),
                  const SizedBox(height: 14),
                  if (error != null) ...[
                    Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
                    const SizedBox(height: 14),
                    FilledButton(onPressed: () { setState(() => error = null); _check(start: true); }, child: const Text('Try again')),
                  ] else if (j == null)
                    const CircularProgressIndicator()
                  else if (j['state'] == 'failed') ...[
                    Text('${j['error']}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
                    const SizedBox(height: 14),
                    FilledButton(onPressed: () => _check(start: true), child: const Text('Try again')),
                  ] else ...[
                    const Text('Preparing the 360° view', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    const Text('The server joins the two lenses into one panorama — only the first time, then it opens at once.',
                        textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 13)),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: 260,
                      child: LinearProgressIndicator(value: p > 0 ? p : null, minHeight: 8, color: Brand.gold, backgroundColor: Colors.white12,
                          borderRadius: BorderRadius.circular(4)),
                    ),
                    const SizedBox(height: 6),
                    Text(p > 0 ? '${(p * 100).round()}%' : 'Starting…', style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 18),
                    TextButton(
                      onPressed: () async {
                        try { await Api.I.get('v360_stop', {'path': widget.path}); } catch (_) {}
                        if (context.mounted) Navigator.pop(context);
                      },
                      child: const Text('Stop'),
                    ),
                    const Text('You can also leave — it keeps going on the server.', style: TextStyle(color: Colors.white38, fontSize: 12)),
                  ],
                ]),
              ),
            ),
    );
  }
}
