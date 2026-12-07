import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import 'api.dart';
import 'theme.dart';

/// Performance graphs: live (every 2 s) or recorded history (1 h … 7 days).
class PerfScreen extends StatefulWidget {
  const PerfScreen({super.key});
  @override
  State<PerfScreen> createState() => _PerfScreenState();
}

class _Spec {
  final String k, title, unit;
  final List<String> keys, names;
  final List<Color> colors;
  final double? max;
  const _Spec(this.k, this.title, this.unit, this.keys, this.names, this.colors, [this.max]);
}

const _specs = [
  _Spec('cpu', 'CPU', '%', ['cpu'], ['CPU'], [Color(0xFF6366F1)], 100),
  _Spec('mem', 'Memory (RAM)', '%', ['mem'], ['RAM'], [Color(0xFFEC4899)], 100),
  _Spec('net', 'Network', 'B/s', ['rx', 'tx'], ['Download (in)', 'Upload (out)'], [Color(0xFF06B6D4), Color(0xFFF59E0B)]),
  _Spec('disk', 'Disk activity', 'B/s', ['rd', 'wr'], ['Read', 'Write'], [Color(0xFF10B981), Color(0xFFE11D48)]),
  _Spec('temp', 'Temperature', '°C', ['temp'], ['Temp'], [Color(0xFFF97316)], 90),
  _Spec('load', 'Load (1 min)', '', ['load'], ['Load'], [Color(0xFF8B5CF6)]),
];

class _PerfScreenState extends State<PerfScreen> {
  String range = 'live';
  List<Map<String, dynamic>> pts = [], live = [];
  Map<String, dynamic>? lastCnt;
  Timer? timer;
  String? note;

  @override
  void initState() {
    super.initState();
    _setRange('live');
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  void _setRange(String r) {
    timer?.cancel();
    setState(() { range = r; note = null; if (r != 'live') pts = []; });
    if (r == 'live') {
      _live();
      timer = Timer.periodic(const Duration(seconds: 2), (_) => _live());
    } else {
      _hist();
      timer = Timer.periodic(const Duration(seconds: 60), (_) => _hist());
    }
  }

  Future<void> _live() async {
    try {
      final j = await Api.I.get('load', null, const Duration(seconds: 8));
      setTLim(j['tlim']);
      final p = <String, dynamic>{'t': DateTime.now().millisecondsSinceEpoch / 1000, 'cpu': j['cpu'], 'mem': j['mem'], 'temp': j['temp'], 'load': j['load']};
      if (j['net'] != null && lastCnt != null) {
        final dt = max(0.5, ((j['t'] as num) - (lastCnt!['t'] as num)).toDouble());
        double d(String k, int i) => max(0, ((j[k][i] as num) - (lastCnt![k][i] as num)) / dt).toDouble();
        p['rx'] = d('net', 0); p['tx'] = d('net', 1); p['rd'] = d('disk', 0); p['wr'] = d('disk', 1);
      }
      if (j['net'] != null) lastCnt = j;
      live.add(p);
      if (live.length > 150) live.removeAt(0);
      if (mounted && range == 'live') setState(() => pts = List.of(live));
    } catch (_) {}
  }

  Future<void> _hist() async {
    try {
      final j = await Api.I.get('perf_history', {'range': range});
      final list = (j['points'] as List).cast<Map<String, dynamic>>();
      if (mounted && range != 'live') {
        setState(() {
          pts = list;
          note = list.isEmpty ? 'No history yet — the server records one point per minute after updating it (install.sh). Use Live meanwhile.' : null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => note = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 700;
    return Scaffold(
      appBar: AppBar(title: const Text('Performance')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'live', label: Text('Live')),
              ButtonSegment(value: '1h', label: Text('1 h')),
              ButtonSegment(value: '6h', label: Text('6 h')),
              ButtonSegment(value: '24h', label: Text('24 h')),
              ButtonSegment(value: '7d', label: Text('7 d')),
            ],
            selected: {range},
            showSelectedIcon: false,
            onSelectionChanged: (v) => _setRange(v.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
          child: Text(note ?? (range == 'live' ? 'Live: every 2 seconds, last 5 minutes' : 'Recorded every minute on the server (kept 7 days)'),
              style: const TextStyle(color: Colors.grey, fontSize: 12)),
        ),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final s in _specs)
            SizedBox(
              width: wide ? (MediaQuery.sizeOf(context).width - 34) / 2 : double.infinity,
              child: _ChartCard(spec: s, pts: pts, live: range == 'live'),
            ),
        ]),
      ]),
    );
  }
}

String _fmt(num? v, String unit) {
  if (v == null) return '–';
  if (unit == 'B/s') return '${fmtSize(v.round())}/s';
  final r = (v * 10).round() / 10;
  return unit == '%' ? '$r%' : unit.isEmpty ? '$r' : '$r $unit';
}

class _ChartCard extends StatelessWidget {
  final _Spec spec;
  final List<Map<String, dynamic>> pts;
  final bool live;
  const _ChartCard({required this.spec, required this.pts, required this.live});

  num? _last(String k) {
    for (var i = pts.length - 1; i >= 0; i--) {
      if (pts[i][k] != null) return pts[i][k] as num;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: Text(spec.title.toUpperCase(), style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600, letterSpacing: .5))),
            for (var i = 0; i < spec.keys.length; i++) ...[
              if (i > 0) const Text(' / ', style: TextStyle(color: Colors.grey)),
              Text(_fmt(_last(spec.keys[i]), spec.unit),
                  style: TextStyle(fontSize: spec.keys.length > 1 ? 16 : 22, fontWeight: FontWeight.w800, color: spec.keys.length > 1 ? spec.colors[i] : null)),
            ],
          ]),
          if (spec.keys.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(spacing: 12, children: [
                for (var i = 0; i < spec.keys.length; i++)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(width: 10, height: 10, decoration: BoxDecoration(color: spec.colors[i], borderRadius: BorderRadius.circular(3))),
                    const SizedBox(width: 4),
                    Text(spec.names[i], style: const TextStyle(fontSize: 11, color: Colors.grey)),
                  ]),
              ]),
            ),
          const SizedBox(height: 8),
          SizedBox(
            height: 140,
            child: CustomPaint(
              size: Size.infinite,
              painter: _LinePainter(spec, pts, live, Theme.of(context).dividerColor, Theme.of(context).hintColor),
            ),
          ),
        ]),
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  final _Spec spec;
  final List<Map<String, dynamic>> pts;
  final bool live;
  final Color grid, label;
  _LinePainter(this.spec, this.pts, this.live, this.grid, this.label);

  void _text(Canvas c, String s, Offset o, {TextAlign align = TextAlign.left}) {
    final tp = TextPainter(text: TextSpan(text: s, style: TextStyle(fontSize: 10, color: label)), textDirection: TextDirection.ltr)..layout();
    final dx = align == TextAlign.right ? o.dx - tp.width : o.dx;
    tp.paint(c, Offset(dx, o.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    const l = 46.0, b = 16.0, t = 4.0;
    final w = size.width, h = size.height;
    final vals = <double>[];
    for (final p in pts) {
      for (final k in spec.keys) {
        if (p[k] != null) vals.add((p[k] as num).toDouble());
      }
    }
    if (pts.length < 2 || vals.isEmpty) {
      _text(canvas, 'Waiting for data…', Offset(w / 2 - 40, h / 2));
      return;
    }
    double mx = spec.k == 'temp' ? tLim['max']!.toDouble() + 5 : spec.max ?? max(vals.reduce(max) * 1.15, 1.0);
    if (spec.max == null && spec.unit == 'B/s') {
      const steps = [1e3, 1e4, 1e5, 1e6, 5e6, 1e7, 2.5e7, 5e7, 1e8, 2.5e8, 5e8, 1e9];
      mx = steps.firstWhere((s) => s >= mx, orElse: () => mx);
    }
    final t0 = (pts.first['t'] as num).toDouble(), t1 = (pts.last['t'] as num).toDouble(), span = max(1.0, t1 - t0);
    double x(double tt) => l + (tt - t0) / span * (w - l - 4);
    double y(double v) => t + (1 - min(1.0, v / mx)) * (h - t - b);
    final gp = Paint()..color = grid..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final v = mx * i / 4, yy = y(v);
      canvas.drawLine(Offset(l, yy), Offset(w - 4, yy), gp);
      _text(canvas, spec.unit == 'B/s' ? fmtSize(v.round()).replaceAll(' ', '') : (mx <= 5 ? v.toStringAsFixed(1) : '${v.round()}${spec.unit == '%' ? '%' : ''}'),
          Offset(l - 6, yy), align: TextAlign.right);
    }
    // temperature: busy line, "hot but normal" band and the chip's limit
    if (spec.k == 'temp') {
      final yw = y(tLim['warm']!.toDouble()), yh = y(tLim['hot']!.toDouble()), ym = y(tLim['max']!.toDouble());
      canvas.drawRect(Rect.fromLTRB(l, ym, w - 4, yh), Paint()..color = const Color(0xFFF59E0B).withOpacity(.12));
      canvas.drawLine(Offset(l, yw), Offset(w - 4, yw), Paint()..color = const Color(0xFF10B981).withOpacity(.7)..strokeWidth = 1);
      canvas.drawLine(Offset(l, ym), Offset(w - 4, ym), Paint()..color = const Color(0xFFEF4444)..strokeWidth = 1.2);
      _text(canvas, 'limit ${tLim['max']}° (normal up to here)', Offset(w - 6, ym - 7), align: TextAlign.right);
      _text(canvas, 'busy ${tLim['warm']}°', Offset(w - 6, yw - 7), align: TextAlign.right);
    }
    String tf(double s) {
      final d = DateTime.fromMillisecondsSinceEpoch((s * 1000).round());
      String two(int n) => n.toString().padLeft(2, '0');
      return span > 129600 ? '${['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday - 1]} ${two(d.hour)}:${two(d.minute)}'
          : live ? '${two(d.hour)}:${two(d.minute)}:${two(d.second)}' : '${two(d.hour)}:${two(d.minute)}';
    }
    _text(canvas, tf(t0), Offset(l, h - 6));
    _text(canvas, tf(t1), Offset(w - 4, h - 6), align: TextAlign.right);
    for (var i = 0; i < spec.keys.length; i++) {
      final k = spec.keys[i];
      final path = Path(), fill = Path();
      var first = true;
      double? fx, lx;
      for (final p in pts) {
        if (p[k] == null) continue;
        final px = x((p['t'] as num).toDouble()), py = y((p[k] as num).toDouble());
        if (first) { path.moveTo(px, py); fill.moveTo(px, h - b); fill.lineTo(px, py); fx = px; first = false; }
        else { path.lineTo(px, py); fill.lineTo(px, py); }
        lx = px;
      }
      if (fx == null || lx == null) continue;
      fill..lineTo(lx, h - b)..close();
      canvas.drawPath(fill, Paint()
        ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [spec.colors[i].withOpacity(.35), spec.colors[i].withOpacity(0)])
            .createShader(Rect.fromLTWH(0, t, w, h - t - b)));
      canvas.drawPath(path, Paint()..color = spec.colors[i]..strokeWidth = 2..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round);
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) => true;
}
