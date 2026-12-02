import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'theme.dart';

/// Live server CPU / RAM for the side rail (polls every 10 s, paused in background).
class LiveLoad extends ChangeNotifier with WidgetsBindingObserver {
  static final LiveLoad I = LiveLoad._();
  LiveLoad._();

  int? cpu, mem, temp;
  double? load;
  Timer? _t;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _resume();
  }

  void _resume() {
    _t?.cancel();
    _poll();
    _t = Timer.periodic(const Duration(seconds: 10), (_) => _poll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) {
      _resume();
    } else if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) {
      _t?.cancel(); // no polling while the app is in the background
    }
  }

  Future<void> _poll() async {
    try {
      final j = await Api.I.get('load', null, const Duration(seconds: 8));
      cpu = (j['cpu'] as num?)?.toInt();
      mem = (j['mem'] as num?)?.toInt();
      temp = (j['temp'] as num?)?.toInt();
      load = (j['load'] as num?)?.toDouble();
      notifyListeners();
    } catch (_) {}
  }

  static Color color(int? v) => v == null ? Colors.grey : v >= 85 ? Colors.redAccent : v >= 60 ? Brand.orange : Brand.green;
}

/// Vertical CPU + RAM bars for the navigation rail.
class RailLoad extends StatelessWidget {
  const RailLoad({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: LiveLoad.I,
      builder: (context, _) {
        final l = LiveLoad.I;
        Widget bar(String label, int? v) => Column(mainAxisSize: MainAxisSize.min, children: [
              Text(v == null ? '–' : '$v', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: LiveLoad.color(v))),
              const SizedBox(height: 3),
              Container(
                width: 12,
                height: 120,
                decoration: BoxDecoration(color: LiveLoad.color(v).withOpacity(0.15), borderRadius: BorderRadius.circular(6)),
                alignment: Alignment.bottomCenter,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 600),
                  width: 12,
                  height: 120 * ((v ?? 0).clamp(0, 100)) / 100,
                  decoration: BoxDecoration(color: LiveLoad.color(v), borderRadius: BorderRadius.circular(6)),
                ),
              ),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(fontSize: 10, color: Theme.of(context).hintColor)),
            ]);
        return Tooltip(
          message: 'Server  CPU ${l.cpu ?? '–'}% · RAM ${l.mem ?? '–'}%${l.temp != null ? ' · ${l.temp}°C' : ''}${l.load != null ? ' · load ${l.load}' : ''}',
          child: Row(mainAxisSize: MainAxisSize.min, children: [bar('CPU', l.cpu), const SizedBox(width: 10), bar('RAM', l.mem)]),
        );
      },
    );
  }
}

/// Slim horizontal CPU + RAM strip for the narrow (cover) screen, above the bottom tabs.
class StripLoad extends StatelessWidget {
  const StripLoad({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: LiveLoad.I,
      builder: (context, _) {
        final l = LiveLoad.I;
        Widget seg(String label, int? v) => Expanded(
              child: Row(children: [
                Text('$label ', style: TextStyle(fontSize: 10, color: Theme.of(context).hintColor)),
                Expanded(child: Meter((v ?? 0).toDouble(), height: 5, color: LiveLoad.color(v))),
                SizedBox(width: 34, child: Text(v == null ? ' –' : ' $v%', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: LiveLoad.color(v)))),
              ]),
            );
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
          child: Row(children: [seg('CPU', l.cpu), const SizedBox(width: 12), seg('RAM', l.mem)]),
        );
      },
    );
  }
}
