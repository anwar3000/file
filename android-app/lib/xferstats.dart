import 'package:flutter/material.dart';

import 'api.dart';

/// "99.6 MB/s · 797 Mbps"
String fmtSpeed(num bytesPerSec) {
  if (bytesPerSec <= 0) return '—';
  final mbps = bytesPerSec * 8 / 1e6;
  return '${fmtSize(bytesPerSec)}/s · ${mbps.toStringAsFixed(mbps >= 100 ? 0 : 1)} Mbps';
}

/// 1h 05m · 12m 30s · 45s
String fmtDur(num secs) {
  final s = secs.round();
  if (s <= 0) return '—';
  final h = s ~/ 3600, m = s % 3600 ~/ 60, x = s % 60;
  return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m' : m > 0 ? '${m}m ${x.toString().padLeft(2, '0')}s' : '${x}s';
}

/// The four numbers every copy shows: size, time taken, time left, speed.
class XferStats extends StatelessWidget {
  final int done, total; // bytes
  final num elapsed, left, speed; // seconds, seconds, bytes/s
  final bool dark;
  const XferStats({super.key, required this.done, required this.total, required this.elapsed, required this.left, required this.speed, this.dark = true});

  @override
  Widget build(BuildContext context) {
    final fg = dark ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final sub = dark ? Colors.white60 : Theme.of(context).hintColor;
    Widget box(String label, String value, [String? value2]) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: dark ? Colors.white.withOpacity(.08) : Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(.6),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(color: sub, fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: .3)),
              const SizedBox(height: 2),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                  child: Text(value, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w800))),
              if (value2 != null)
                FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value2, style: TextStyle(color: sub, fontSize: 11))),
            ]),
          ),
        );
    final mbps = speed * 8 / 1e6;
    return Row(children: [
      box('SIZE', total > 0 ? fmtSize(total) : fmtSize(done), total > 0 ? '${fmtSize(done)} done' : null),
      const SizedBox(width: 6),
      box('TIME TAKEN', fmtDur(elapsed)),
      const SizedBox(width: 6),
      box('TIME LEFT', left > 0 ? fmtDur(left) : (total > 0 && done >= total ? 'done' : '—')),
      const SizedBox(width: 6),
      box('SPEED', speed > 0 ? '${fmtSize(speed)}/s' : '—', speed > 0 ? '${mbps.toStringAsFixed(mbps >= 100 ? 0 : 1)} Mbps' : null),
    ]);
  }
}
