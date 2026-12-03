import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'drivebrowser.dart';

/// Red banner on top while the phone has no internet or the server can't be reached.
/// Checks again every 10 s and disappears by itself when the server answers.
class OfflineFrame extends StatefulWidget {
  final Widget child;
  const OfflineFrame({super.key, required this.child});
  @override
  State<OfflineFrame> createState() => _OfflineFrameState();
}

class _OfflineFrameState extends State<OfflineFrame> {
  StreamSubscription? _net;
  Timer? _retry;
  bool noNetwork = false, checking = false;

  @override
  void initState() {
    super.initState();
    Connectivity().checkConnectivity().then(_onNet);
    _net = Connectivity().onConnectivityChanged.listen(_onNet);
    Api.I.offline.addListener(_onOffline);
  }

  @override
  void dispose() {
    _net?.cancel();
    _retry?.cancel();
    Api.I.offline.removeListener(_onOffline);
    super.dispose();
  }

  void _onNet(List<ConnectivityResult> r) {
    final none = r.isEmpty || r.every((x) => x == ConnectivityResult.none);
    if (!mounted) return;
    setState(() => noNetwork = none);
    if (!none) _check(); // network is back: see if the server answers
  }

  void _onOffline() {
    if (!mounted) return;
    setState(() {});
    _retry?.cancel();
    if (Api.I.offline.value != null) _retry = Timer.periodic(const Duration(seconds: 10), (_) => _check());
  }

  Future<void> _check() async {
    if (checking || Api.I.server.isEmpty) return;
    setState(() => checking = true);
    try {
      await Api.I.get('info', null, const Duration(seconds: 8));
    } catch (_) {}
    if (mounted) setState(() => checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final msg = noNetwork ? 'No internet on this phone' : Api.I.offline.value;
    if (msg == null) return widget.child;
    final top = MediaQuery.paddingOf(context).top;
    return Column(children: [
      Material(
        color: const Color(0xFFDC2626),
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, top + 6, 6, 6),
          child: Row(children: [
            Icon(noNetwork ? Icons.wifi_off_rounded : Icons.cloud_off_rounded, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(msg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                Text(
                  noNetwork
                      ? 'Turn on Wi-Fi or mobile data'
                      : Api.I.usingLocal
                          ? 'Using home address ${Api.I.localServer} — is the server on?'
                          : 'Via ${Api.I.server.replaceFirst(RegExp(r'^https?://'), '')} — retrying every 10 s',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ]),
            ),
            // offline: the USB drive plugged into this phone still works
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 8)),
              onPressed: () => openUsbDrive(context),
              icon: const Icon(Icons.usb_rounded, size: 18),
              label: const Text('USB drive'),
            ),
            if (!noNetwork)
              checking
                  ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)))
                  : TextButton(onPressed: _check, child: const Text('Retry', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
          ]),
        ),
      ),
      Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: widget.child)),
    ]);
  }
}
