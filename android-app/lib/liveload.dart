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
        // small ring gauges: green → amber → red as the server gets busy
        Widget ring(String label, int? v, {String? inner}) {
          final c = LiveLoad.color(v);
          return Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              width: 30, height: 30,
              child: Stack(alignment: Alignment.center, children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(end: ((v ?? 0).clamp(0, 100)) / 100),
                  duration: const Duration(milliseconds: 600),
                  builder: (_, x, __) => SizedBox.expand(
                    child: CircularProgressIndicator(value: x, strokeWidth: 3.2, color: c, backgroundColor: c.withOpacity(.16), strokeCap: StrokeCap.round),
                  ),
                ),
                Text(inner ?? (v == null ? '–' : '$v'), style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: c)),
              ]),
            ),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 8.5, letterSpacing: .3, color: Theme.of(context).hintColor)),
          ]);
        }
        final t = l.temp;
        final tc = t == null ? Theme.of(context).hintColor : t >= 80 ? const Color(0xFFEF4444) : t >= 65 ? const Color(0xFFF59E0B) : const Color(0xFF10B981);
        return Tooltip(
          message: 'Server  CPU ${l.cpu ?? '–'}% · RAM ${l.mem ?? '–'}%${t != null ? ' · $t°C' : ''}${l.load != null ? ' · load ${l.load}' : ''}',
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [ring('CPU', l.cpu), const SizedBox(width: 6), ring('RAM', l.mem)]),
            if (t != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text('$t°C', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: tc)),
              ),
          ]),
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
