import 'package:flutter/material.dart';

/// Drawn pictures of the things photos move between: a phone, an SD card, a USB stick, an external disk,
/// a camera, a drone, Pi Cloud. Shaded like the real object, so "from" and "to" are seen at a glance.
enum Dev { phone, sdCard, usbStick, externalDisk, camera, drone, cloud }

/// what a plugged-in drive most likely is, from its name, size and folders
Dev guessDev(String name, {int total = 0, bool hasDcim = false}) {
  final n = name.toLowerCase();
  if (RegExp(r'dji|mavic|mini ?\d|avata|air ?\d|phantom|drone').hasMatch(n)) return Dev.drone;
  if (RegExp(r'gopro|insta|canon|nikon|sony|fuji|osmo|camera|eos|lumix').hasMatch(n)) return Dev.camera;
  if (RegExp(r'\bsd\b|sdxc|sdhc|card|micro').hasMatch(n)) return Dev.sdCard;
  if (hasDcim && (total == 0 || total <= 512e9)) return Dev.sdCard;
  if (RegExp(r'nvme|ssd|hdd|disk|realtek|jmicron|asmedia|seagate|wd|western|toshiba|samsung t\d|sandisk extreme|lacie|ugreen|orico').hasMatch(n)) return Dev.externalDisk;
  if (total > 0 && total <= 300e9) return Dev.usbStick;
  return Dev.externalDisk;
}

class DeviceArt extends StatelessWidget {
  final Dev dev;
  final double size;
  const DeviceArt(this.dev, {super.key, this.size = 96});
  @override
  Widget build(BuildContext context) => SizedBox(width: size, height: size, child: CustomPaint(painter: _P(dev)));
}

class _P extends CustomPainter {
  final Dev d;
  _P(this.d);

  Paint _g(Rect r, List<Color> c, {Alignment b = Alignment.topLeft, Alignment e = Alignment.bottomRight}) =>
      Paint()..shader = LinearGradient(colors: c, begin: b, end: e).createShader(r);
  void _shadow(Canvas c, RRect r) => c.drawRRect(r.shift(const Offset(0, 3)), Paint()..color = Colors.black.withOpacity(.28)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));

  @override
  void paint(Canvas c, Size s) {
    final w = s.width, h = s.height;
    switch (d) {
      case Dev.phone:
        final body = RRect.fromRectAndRadius(Rect.fromLTWH(w * .26, h * .04, w * .48, h * .92), Radius.circular(w * .09));
        _shadow(c, body);
        c.drawRRect(body, _g(body.outerRect, const [Color(0xFF3F4652), Color(0xFF111418)]));
        final scr = RRect.fromRectAndRadius(Rect.fromLTWH(w * .29, h * .08, w * .42, h * .84), Radius.circular(w * .065));
        c.drawRRect(scr, _g(scr.outerRect, const [Color(0xFF38BDF8), Color(0xFF6366F1), Color(0xFFA855F7)]));
        // a photo on the screen
        final ph = Rect.fromLTWH(w * .34, h * .36, w * .32, h * .26);
        c.drawRRect(RRect.fromRectAndRadius(ph, Radius.circular(w * .03)), Paint()..color = Colors.white.withOpacity(.9));
        c.drawPath(Path()..moveTo(ph.left + 3, ph.bottom - 3)..lineTo(ph.left + ph.width * .4, ph.top + ph.height * .45)..lineTo(ph.left + ph.width * .62, ph.bottom - ph.height * .3)
          ..lineTo(ph.left + ph.width * .75, ph.top + ph.height * .55)..lineTo(ph.right - 3, ph.bottom - 3)..close(), Paint()..color = const Color(0xFF22C55E));
        c.drawCircle(Offset(ph.left + ph.width * .78, ph.top + ph.height * .28), w * .03, Paint()..color = const Color(0xFFFBBF24));
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(w * .5, h * .12), width: w * .1, height: h * .025), const Radius.circular(9)), Paint()..color = Colors.black);
        c.drawLine(Offset(w * .74, h * .25), Offset(w * .74, h * .36), Paint()..color = const Color(0xFF6B7280)..strokeWidth = w * .015);
      case Dev.sdCard:
        final p = Path()..moveTo(w * .22, h * .1)..lineTo(w * .62, h * .1)..lineTo(w * .78, h * .26)..lineTo(w * .78, h * .9)..lineTo(w * .22, h * .9)..close();
        c.drawShadow(p, Colors.black, 4, false);
        c.drawPath(p, _g(p.getBounds(), const [Color(0xFF334155), Color(0xFF0F172A)]));
        for (var i = 0; i < 5; i++) {
          c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * (.27 + i * .085), h * .14, w * .055, h * .14), const Radius.circular(2)), _g(Rect.fromLTWH(0, 0, w, h * .3), const [Color(0xFFFDE68A), Color(0xFFB45309)]));
        }
        final lab = Rect.fromLTWH(w * .27, h * .42, w * .46, h * .38);
        c.drawRRect(RRect.fromRectAndRadius(lab, Radius.circular(w * .03)), _g(lab, const [Color(0xFFEF4444), Color(0xFFB91C1C)]));
        _text(c, 'SD', Offset(w * .5, h * .53), w * .17, Colors.white);
        _text(c, 'XC', Offset(w * .5, h * .69), w * .1, Colors.white70);
        c.drawRect(Rect.fromLTWH(w * .19, h * .34, w * .03, h * .1), Paint()..color = const Color(0xFF94A3B8));
      case Dev.usbStick:
        final plug = Rect.fromLTWH(w * .38, h * .06, w * .24, h * .24);
        c.drawRect(plug, _g(plug, const [Color(0xFFE5E7EB), Color(0xFF9CA3AF)], b: Alignment.centerLeft, e: Alignment.centerRight));
        c.drawRect(Rect.fromLTWH(w * .43, h * .11, w * .05, h * .05), Paint()..color = const Color(0xFF374151));
        c.drawRect(Rect.fromLTWH(w * .52, h * .11, w * .05, h * .05), Paint()..color = const Color(0xFF374151));
        final body = RRect.fromRectAndRadius(Rect.fromLTWH(w * .32, h * .28, w * .36, h * .64), Radius.circular(w * .08));
        _shadow(c, body);
        c.drawRRect(body, _g(body.outerRect, const [Color(0xFFF97316), Color(0xFFC2410C)], b: Alignment.centerLeft, e: Alignment.centerRight));
        c.drawCircle(Offset(w * .5, h * .82), w * .035, Paint()..color = const Color(0xFF431407));
        _usbMark(c, Offset(w * .5, h * .55), w * .16, Colors.white.withOpacity(.9));
      case Dev.externalDisk:
        final body = RRect.fromRectAndRadius(Rect.fromLTWH(w * .1, h * .24, w * .8, h * .56), Radius.circular(w * .1));
        _shadow(c, body);
        c.drawRRect(body, _g(body.outerRect, const [Color(0xFF52525B), Color(0xFF18181B)]));
        final top = RRect.fromRectAndRadius(Rect.fromLTWH(w * .13, h * .27, w * .74, h * .18), Radius.circular(w * .08));
        c.drawRRect(top, Paint()..color = Colors.white.withOpacity(.08));
        for (var i = 0; i < 6; i++) { c.drawLine(Offset(w * (.2 + i * .05), h * .55), Offset(w * (.2 + i * .05), h * .7), Paint()..color = Colors.white.withOpacity(.12)..strokeWidth = 1.5); }
        c.drawCircle(Offset(w * .78, h * .68), w * .035, Paint()..color = const Color(0xFF22D3EE));
        c.drawCircle(Offset(w * .78, h * .68), w * .07, Paint()..color = const Color(0xFF22D3EE).withOpacity(.25));
        _text(c, 'SSD', Offset(w * .62, h * .55), w * .11, Colors.white70);
        // cable
        c.drawPath(Path()..moveTo(w * .1, h * .5)..cubicTo(w * .0, h * .5, w * .02, h * .9, w * .2, h * .92),
            Paint()..color = const Color(0xFF71717A)..strokeWidth = w * .035..style = PaintingStyle.stroke..strokeCap = StrokeCap.round);
      case Dev.camera:
        final body = RRect.fromRectAndRadius(Rect.fromLTWH(w * .08, h * .3, w * .84, h * .52), Radius.circular(w * .08));
        _shadow(c, body);
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * .3, h * .2, w * .3, h * .14), Radius.circular(w * .04)), Paint()..color = const Color(0xFF27272A));
        c.drawRRect(body, _g(body.outerRect, const [Color(0xFF3F3F46), Color(0xFF09090B)]));
        c.drawRect(Rect.fromLTWH(w * .08, h * .44, w * .84, h * .08), Paint()..color = Colors.white.withOpacity(.06));
        c.drawCircle(Offset(w * .5, h * .56), w * .2, _g(Rect.fromCircle(center: Offset(w * .5, h * .56), radius: w * .2), const [Color(0xFF71717A), Color(0xFF18181B)]));
        c.drawCircle(Offset(w * .5, h * .56), w * .13, _g(Rect.fromCircle(center: Offset(w * .5, h * .56), radius: w * .13), const [Color(0xFF1E3A8A), Color(0xFF020617)]));
        c.drawCircle(Offset(w * .45, h * .51), w * .04, Paint()..color = Colors.white.withOpacity(.55));
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * .72, h * .25, w * .12, h * .06), const Radius.circular(3)), Paint()..color = const Color(0xFFDC2626));
      case Dev.drone:
        final arm = Paint()..color = const Color(0xFF4B5563)..strokeWidth = w * .06..strokeCap = StrokeCap.round;
        for (final o in [Offset(w * .2, h * .3), Offset(w * .8, h * .3), Offset(w * .2, h * .72), Offset(w * .8, h * .72)]) {
          c.drawLine(Offset(w * .5, h * .51), o, arm);
          c.drawOval(Rect.fromCenter(center: o, width: w * .34, height: h * .07), Paint()..color = Colors.white.withOpacity(.35));
          c.drawCircle(o, w * .04, Paint()..color = const Color(0xFF111827));
        }
        final body = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(w * .5, h * .5), width: w * .32, height: h * .26), Radius.circular(w * .08));
        _shadow(c, body);
        c.drawRRect(body, _g(body.outerRect, const [Color(0xFF9CA3AF), Color(0xFF374151)]));
        c.drawCircle(Offset(w * .5, h * .66), w * .06, Paint()..color = const Color(0xFF111827));
        c.drawCircle(Offset(w * .49, h * .65), w * .02, Paint()..color = Colors.white.withOpacity(.6));
      case Dev.cloud:
        final p = Path()
          ..addOval(Rect.fromCircle(center: Offset(w * .36, h * .56), radius: w * .19))
          ..addOval(Rect.fromCircle(center: Offset(w * .56, h * .44), radius: w * .24))
          ..addOval(Rect.fromCircle(center: Offset(w * .74, h * .6), radius: w * .16))
          ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * .17, h * .56, w * .73, h * .2), Radius.circular(w * .1)));
        c.drawShadow(p, Colors.black, 4, false);
        c.drawPath(p, _g(p.getBounds(), const [Color(0xFF6EE7B7), Color(0xFF059669)], b: Alignment.topCenter, e: Alignment.bottomCenter));
        _text(c, 'π', Offset(w * .53, h * .55), w * .22, Colors.white);
    }
  }

  void _usbMark(Canvas c, Offset o, double r, Color col) {
    final p = Paint()..color = col..strokeWidth = r * .14..style = PaintingStyle.stroke..strokeCap = StrokeCap.round;
    c.drawLine(o.translate(0, r * .9), o.translate(0, -r * .8), p);
    c.drawLine(o.translate(0, r * .2), o.translate(-r * .5, -r * .2), p);
    c.drawLine(o.translate(0, r * .45), o.translate(r * .5, 0), p);
    c.drawCircle(o.translate(0, r * .9), r * .18, Paint()..color = col);
    c.drawPath(Path()..moveTo(o.dx, o.dy - r)..lineTo(o.dx - r * .2, o.dy - r * .65)..lineTo(o.dx + r * .2, o.dy - r * .65)..close(), Paint()..color = col);
    c.drawCircle(o.translate(-r * .5, -r * .25), r * .13, Paint()..color = col);
    c.drawRect(Rect.fromCenter(center: o.translate(r * .5, -r * .05), width: r * .26, height: r * .26), Paint()..color = col);
  }

  void _text(Canvas c, String t, Offset center, double size, Color col) {
    final tp = TextPainter(text: TextSpan(text: t, style: TextStyle(color: col, fontSize: size, fontWeight: FontWeight.w900)), textDirection: TextDirection.ltr)..layout();
    tp.paint(c, center - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _P o) => o.d != d;
}
