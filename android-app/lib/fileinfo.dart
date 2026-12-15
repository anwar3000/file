import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'theme.dart';

/// Info for any file or folder: size, dates (taken / created / modified), camera, lens, exposure,
/// video & audio format, and where it was taken — on a map, with Open in Maps and Navigate.
Future<void> showFileInfo(BuildContext context, CloudItem it) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .72,
        maxChildSize: .95,
        builder: (c, sc) => _InfoBody(it: it, scroll: sc),
      ),
    );

class _InfoBody extends StatelessWidget {
  final CloudItem it;
  final ScrollController scroll;
  const _InfoBody({required this.it, required this.scroll});

  String _date(num? t) {
    if (t == null || t == 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000);
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]} ${d.year}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return FutureBuilder<Map<String, dynamic>>(
      future: Api.I.get('item_info', {'path': it.path}, const Duration(seconds: 90)),
      builder: (context, s) {
        Widget head = Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Row(children: [
            FileTypeIcon(name: it.name, type: it.type, kind: it.kind, size: 40),
            const SizedBox(width: 12),
            Expanded(child: Text(it.name, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          ]),
        );
        if (s.hasError) return ListView(controller: scroll, children: [head, Padding(padding: const EdgeInsets.all(20), child: Text('${s.error}'))]);
        if (!s.hasData) {
          return ListView(controller: scroll, children: [
            head,
            Padding(
              padding: const EdgeInsets.all(20),
              child: Row(children: [
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 12),
                Text(it.isDir ? 'Adding up the folder…' : 'Reading the details…'),
              ]),
            ),
          ]);
        }
        final j = s.data!;
        final size = (j['size'] ?? 0) as num;
        final gps = (j['gps'] as List?)?.map((e) => (e as num).toDouble()).toList();
        final meta = ((j['meta'] as List?) ?? const []).map((e) => (e as List).map((x) => '$x').toList()).toList();
        Widget row(String k, String v, {IconData? icon}) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 26, child: icon == null ? null : Icon(icon, size: 18, color: cs.onSurfaceVariant)),
                SizedBox(width: 104, child: Text(k, style: TextStyle(color: cs.onSurfaceVariant))),
                Expanded(child: SelectableText(v, style: const TextStyle(fontWeight: FontWeight.w600))),
              ]),
            );
        Widget group(String title, List<Widget> rows) => rows.isEmpty
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary)),
                      const SizedBox(height: 2),
                      ...rows,
                    ]),
                  ),
                ),
              );
        final iconFor = {'Camera': Icons.photo_camera_rounded, 'Lens': Icons.camera_rounded, 'Exposure': Icons.exposure_rounded, 'Flash': Icons.flash_on_rounded,
            'Dimensions': Icons.aspect_ratio_rounded, 'Duration': Icons.timer_rounded, 'Video': Icons.movie_rounded, 'Audio': Icons.graphic_eq_rounded,
            'Bit rate': Icons.speed_rounded, 'Software': Icons.memory_rounded};
        return ListView(controller: scroll, padding: const EdgeInsets.only(bottom: 24), children: [
          head,
          if (gps != null) _MapCard(lat: gps[0], lon: gps[1], place: j['place'] as String?, name: it.name),
          group('Dates', [
            if (j['taken'] != null) row('Taken', _date(j['taken']), icon: Icons.photo_camera_back_rounded),
            if (j['created'] != null) row('Created', _date(j['created']), icon: Icons.add_circle_outline_rounded),
            row('Modified', _date(j['mtime']), icon: Icons.edit_calendar_rounded),
          ]),
          group('File', [
            row('Size', '${fmtSize(size)}${size >= 1024 ? '  (${size.round()} bytes)' : ''}${j['partial'] == true ? ' so far' : ''}', icon: Icons.save_rounded),
            if (j['type'] != 'file') row('Contains', '${j['files']} files, ${j['folders']} folders', icon: Icons.folder_rounded),
            if (j['type'] == 'drive') row('Disk', '${fmtSize(j['free'])} free of ${fmtSize(j['total'])}', icon: Icons.storage_rounded),
            if (j['mime'] != null) row('Type', '${j['mime']}', icon: Icons.description_rounded),
            row('Folder', '/${'${j['path']}'.contains('/') ? '${j['path']}'.substring(0, '${j['path']}'.lastIndexOf('/')) : j['path']}', icon: Icons.folder_open_rounded),
          ]),
          group(it.kind == 'video' ? 'Video' : it.kind == 'audio' ? 'Audio' : 'Camera', [for (final m in meta) row(m[0], m[1], icon: iconFor[m[0]])]),
          if (gps == null && (it.kind == 'image' || it.kind == 'video'))
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
              child: Text('No location saved in this file.', style: TextStyle(color: cs.onSurfaceVariant)),
            ),
        ]);
      },
    );
  }
}

/// a small map (OpenStreetMap) with a pin, the place name, and Open in Maps / Navigate
class _MapCard extends StatelessWidget {
  final double lat, lon;
  final String? place, name;
  const _MapCard({required this.lat, required this.lon, this.place, this.name});

  Future<void> _open(BuildContext context, bool navigate) async {
    final label = Uri.encodeComponent(name ?? 'Photo');
    final tries = navigate
        ? [Uri.parse('google.navigation:q=$lat,$lon'), Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lon')]
        : [Uri.parse('geo:$lat,$lon?q=$lat,$lon($label)'), Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lon')];
    for (final u in tries) {
      try {
        if (await launchUrl(u, mode: LaunchMode.externalApplication)) return;
      } catch (_) {}
    }
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No maps app found')));
  }

  @override
  Widget build(BuildContext context) {
    const z = 15;
    final n = math.pow(2, z).toDouble();
    final px = (lon + 180) / 360 * n * 256;
    final r = lat * math.pi / 180;
    final py = (1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * n * 256;
    final tx = (px / 256).floor(), ty = (py / 256).floor();
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            height: 190,
            child: LayoutBuilder(builder: (context, c) {
              final w = c.maxWidth, h = c.maxHeight;
              // tiles around the point, placed so the point sits in the middle
              final ox = w / 2 - (px - tx * 256), oy = h / 2 - (py - ty * 256);
              return GestureDetector(
                onTap: () => _open(context, false),
                child: Stack(clipBehavior: Clip.hardEdge, children: [
                  Positioned.fill(child: Container(color: const Color(0xFFE8E4DA))),
                  for (var dx = -2; dx <= 2; dx++)
                    for (var dy = -1; dy <= 1; dy++)
                      Positioned(
                        left: ox + dx * 256,
                        top: oy + dy * 256,
                        width: 256,
                        height: 256,
                        child: Image.network(
                          'https://tile.openstreetmap.org/$z/${tx + dx}/${ty + dy}.png',
                          headers: const {'User-Agent': 'PiCloud/1.9 (Oxygen IoT photo app)'},
                          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      ),
                  Positioned(left: w / 2 - 18, top: h / 2 - 36, child: const Icon(Icons.location_on_rounded, size: 36, color: Color(0xFFD1452B), shadows: [Shadow(blurRadius: 6)])),
                  Positioned(
                    right: 6, bottom: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      color: Colors.white70,
                      child: const Text('© OpenStreetMap', style: TextStyle(fontSize: 9.5, color: Colors.black87)),
                    ),
                  ),
                ]),
              );
            }),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
            child: Row(children: [
              Icon(Icons.place_rounded, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(place ?? 'Location', style: const TextStyle(fontWeight: FontWeight.w700)),
                SelectableText('${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              ])),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: Row(children: [
              Expanded(child: OutlinedButton.icon(onPressed: () => _open(context, false), icon: const Icon(Icons.map_rounded), label: const Text('Open in Maps'))),
              const SizedBox(width: 8),
              Expanded(child: FilledButton.icon(onPressed: () => _open(context, true), icon: const Icon(Icons.directions_rounded), label: const Text('Navigate'))),
            ]),
          ),
        ]),
      ),
    );
  }
}


// ======================= Info for a photo / video / file on the phone or a USB drive =======================
const _bg = MethodChannel('picloud/bg');

/// The text a video carries in its header (MP4 / MOV "moov" box): make, model (e.g. DJI Neo), location,
/// software, and any XMP (drone-dji …). Works on USB drives too (reads through File / RandomAccessFile).
Future<Map<String, String>> mp4Tags(String path) async {
  final out = <String, String>{};
  RandomAccessFile? f;
  try {
    f = await File(path).open();
    final len = await f.length();
    // find moov among the top-level boxes
    var pos = 0, moovAt = -1, moovLen = 0;
    while (pos + 8 <= len) {
      await f.setPosition(pos);
      final h = await f.read(16);
      if (h.length < 8) break;
      var size = (h[0] << 24) | (h[1] << 16) | (h[2] << 8) | h[3];
      final type = String.fromCharCodes(h.sublist(4, 8));
      var hdr = 8;
      if (size == 1 && h.length >= 16) { size = 0; for (var i = 8; i < 16; i++) { size = size * 256 + h[i]; } hdr = 16; }
      if (size == 0) size = len - pos;
      if (size < hdr) break;
      if (type == 'moov') { moovAt = pos + hdr; moovLen = size - hdr; break; }
      pos += size;
    }
    if (moovAt < 0) return out;
    await f.setPosition(moovAt);
    final b = await f.read(math.min(moovLen, 8 << 20));
    String txt(List<int> x) => utf8.decode(x, allowMalformed: true).replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f]'), '').trim();
    int u32(int i) => (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
    final keys = <String>[];
    void walk(int a, int z, String parent) {
      var i = a;
      while (i + 8 <= z) {
        final size = u32(i);
        if (size < 8 || i + size > z) break;
        final type = String.fromCharCodes(b.sublist(i + 4, i + 8));
        final body = i + 8, end = i + size;
        if (const {'udta', 'trak', 'mdia', 'minf', 'ilst'}.contains(type)) {
          walk(body, end, type);
        } else if (type == 'meta') {
          // ISO meta has 4 bytes version/flags first; QuickTime meta does not
          final iso = end - body >= 12 && String.fromCharCodes(b.sublist(body + 8, body + 12)) != 'hdlr' && String.fromCharCodes(b.sublist(body + 4, body + 8)) != 'hdlr';
          walk(iso ? body + 4 : body, end, 'meta');
        } else if (type == 'keys' && end - body > 8) {
          var k = body + 8;
          while (k + 8 <= end) { final ks = u32(k); if (ks < 8) break; keys.add(String.fromCharCodes(b.sublist(k + 8, math.min(k + ks, end)))); k += ks; }
        } else if (parent == 'ilst') {
          // item: index into keys (or a 4-char tag), with a 'data' child
          var k = body;
          while (k + 16 <= end) {
            final ds = u32(k);
            if (ds < 16) break;
            if (String.fromCharCodes(b.sublist(k + 4, k + 8)) == 'data') {
              final idx = u32(i + 4);
              final name = idx >= 1 && idx <= keys.length ? keys[idx - 1] : type;
              final v = txt(b.sublist(k + 16, math.min(k + ds, end)));
              if (v.isNotEmpty) out[name] = v;
            }
            k += ds;
          }
        } else if (parent == 'udta' && end - body > 0) {
          // QuickTime text atoms: ©mak ©mdl ©xyz ©swr … ([len][lang] text), and other short text boxes
          var v = '';
          if (type.codeUnitAt(0) == 0xA9 && end - body > 4) { v = txt(b.sublist(body + 4, end)); } else if (end - body < 300) { v = txt(b.sublist(body, end)); }
          if (v.isNotEmpty && RegExp(r'^[\x20-\x7e]+$').hasMatch(v)) out[type.replaceFirst(String.fromCharCode(0xA9), '©')] = v;
        }
        i = end;
      }
    }
    walk(0, b.length, 'moov');
    final t = latin1.decode(b, allowInvalid: true);
    final xa = t.indexOf('<x:xmpmeta'), xz = t.indexOf('</x:xmpmeta>');
    if (xa >= 0 && xz > xa) {
      for (final m in RegExp(r'(?:drone-dji|GPano|tiff|exif|xmp|aux):(\w+)\s*=\s*"([^"]*)"').allMatches(t.substring(xa, xz))) { out['xmp:${m[1]}'] = m[2]!; }
    }
  } catch (_) {
  } finally {
    await f?.close();
  }
  return out;
}

/// how it was shot (drone / camera mode): the folder DJI saves it in, the file name, XMP, the frame rate
String shotMode(String path, Map<String, String> xmp, double fps) {
  final p = path.toLowerCase();
  const names = {'hyperlapse': 'Hyperlapse', 'panorama': 'Panorama', 'pano': 'Panorama', 'quickshot': 'QuickShots', 'mastershot': 'MasterShots',
    'timelapse': 'Timelapse', 'slow': 'Slow motion', 'night': 'Night', 'burst': 'Burst', 'aeb': 'AEB (bracketing)', 'hdr': 'HDR',
    'dronie': 'QuickShots: Dronie', 'rocket': 'QuickShots: Rocket', 'circle': 'QuickShots: Circle', 'helix': 'QuickShots: Helix',
    'boomerang': 'QuickShots: Boomerang', 'asteroid': 'QuickShots: Asteroid'};
  for (final e in names.entries) {
    if (RegExp('(^|[/_ -])${e.key}').hasMatch(p)) return e.value;
  }
  for (final e in xmp.entries) {
    final k = e.key.toLowerCase();
    if (k.contains('mode') && !k.contains('flash') && !k.contains('metering') && !k.contains('white') && !k.contains('exposure') && e.value.isNotEmpty) return e.value;
  }
  if (xmp['ProjectionType'] == 'equirectangular') return '360° / Panorama';
  if (fps >= 100) return 'Slow motion (${fps.round()} fps)';
  return '';
}

Future<void> showLocalInfo(BuildContext context, String path) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .72,
        maxChildSize: .95,
        builder: (c, sc) => _LocalInfo(path: path, scroll: sc),
      ),
    );

class _LocalInfo extends StatelessWidget {
  final String path;
  final ScrollController scroll;
  const _LocalInfo({required this.path, required this.scroll});

  static const _vid = {'mp4', 'mov', 'm4v', '3gp', 'mkv', 'insv', 'mts', 'm2ts', 'avi', 'webm', 'lrf'};
  static const _img = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif', 'dng', 'insp', 'gif', 'bmp', 'arw', 'cr2', 'nef'};

  Future<Map<String, dynamic>> _read() async {
    final f = File(path);
    final st = await f.stat();
    final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
    final out = <String, dynamic>{'size': st.size, 'mtime': st.modified, 'video': _vid.contains(ext), 'media': _vid.contains(ext) || _img.contains(ext)};
    if (!out['media']) return out;
    try { out['m'] = Map<String, dynamic>.from(await _bg.invokeMethod<Map>('meta', {'path': path}) ?? {}); } catch (_) {}
    // XMP (DJI: height, gimbal, heading, speed; 360 projection …) in the first part of the file
    final xmp = <String, String>{};
    if (!out['video']) {
      try {
        final b = <int>[];
        await for (final c in f.openRead(0, math.min(st.size, 512 * 1024))) { b.addAll(c); }
        final t = latin1.decode(b, allowInvalid: true);
        final a = t.indexOf('<x:xmpmeta'), z = t.indexOf('</x:xmpmeta>');
        if (a >= 0 && z > a) {
          for (final m in RegExp(r'(?:drone-dji|GPano|drone|crs|xmp|tiff|exif|aux):(\w+)\s*=\s*"([^"]*)"').allMatches(t.substring(a, z))) { xmp[m[1]!] = m[2]!; }
          for (final m in RegExp(r'<(?:drone-dji|GPano|aux):(\w+)>([^<]*)</').allMatches(t.substring(a, z))) { xmp[m[1]!] = m[2]!; }
        }
      } catch (_) {}
    }
    if (out['video']) {
      final tags = await mp4Tags(path);
      out['tags'] = tags;
      tags.forEach((k, v) { if (k.startsWith('xmp:')) xmp[k.substring(4)] = v; });
    }
    out['xmp'] = xmp;
    // a DJI drone video: its .SRT log next to it
    if (out['video']) {
      final base = path.substring(0, path.lastIndexOf('.'));
      for (final x in ['.SRT', '.srt']) {
        final s = File('$base$x');
        try {
          if (!await s.exists()) continue;
          final b = <int>[];
          await for (final c in s.openRead(0, 4000)) { b.addAll(c); }
          final t = latin1.decode(b, allowInvalid: true);
          final srt = <String, String>{};
          for (final m in RegExp(r'\[\s*([a-z_]+)\s*:\s*([^\]]+?)\s*\]', caseSensitive: false).allMatches(t)) { srt[m[1]!.toLowerCase()] = m[2]!; }
          final q = RegExp(r'rel_alt:\s*([-\d.]+)\s*abs_alt:\s*([-\d.]+)').firstMatch(t);
          if (q != null) { srt['rel_alt'] = q[1]!; srt['abs_alt'] = q[2]!; }
          out['srt'] = srt;
          out['srtName'] = s.path.split('/').last;
          break;
        } catch (_) {}
      }
    }
    return out;
  }

  double? _n(String? v) {
    if (v == null || v.isEmpty) return null;
    if (v.contains('/')) { final p = v.split('/'); final b = double.tryParse(p[1]) ?? 0; return b == 0 ? null : (double.tryParse(p[0]) ?? 0) / b; }
    return double.tryParse(v);
  }

  String _date(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]} ${d.year}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final name = path.split('/').last;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Row(children: [
        FileTypeIcon(name: name, type: 'file', size: 40),
        const SizedBox(width: 12),
        Expanded(child: Text(name, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
      ]),
    );
    return FutureBuilder<Map<String, dynamic>>(
      future: _read(),
      builder: (context, s) {
        if (s.hasError) return ListView(controller: scroll, children: [head, Padding(padding: const EdgeInsets.all(20), child: Text('${s.error}'))]);
        if (!s.hasData) {
          return ListView(controller: scroll, children: [head, const Padding(padding: EdgeInsets.all(20), child: LinearProgressIndicator())]);
        }
        final j = s.data!;
        final m = (j['m'] as Map<String, dynamic>?) ?? const {};
        final xmp = (j['xmp'] as Map<String, String>?) ?? const {};
        final srt = (j['srt'] as Map<String, String>?) ?? const {};
        final tags = (j['tags'] as Map<String, String>?) ?? const {};
        String? tg(List<String> ks) { for (final k in ks) { for (final e in tags.entries) { if (e.key.toLowerCase() == k.toLowerCase() && e.value.isNotEmpty) return e.value; } } return null; }
        final video = j['video'] == true;
        String? g(String k) { final v = m[k]; return v == null || '$v'.trim().isEmpty ? null : '$v'.trim(); }
        final cam = <List<String>>[];
        void add(String k, String? v) { if (v != null && v.trim().isNotEmpty) cam.add([k, v.trim()]); }

        // where
        double? lat = (m['lat'] as num?)?.toDouble(), lon = (m['lon'] as num?)?.toDouble();
        final loc = g('location') ?? tg(['©xyz', 'com.apple.quicktime.location.ISO6709', 'location']);
        if (lat == null && loc != null) {
          final q = RegExp(r'([+-]\d+\.\d+)([+-]\d+\.\d+)').firstMatch(loc);
          if (q != null) { lat = double.parse(q[1]!); lon = double.parse(q[2]!); }
        }
        if (lat == null && srt['latitude'] != null) { lat = double.tryParse(srt['latitude']!); lon = double.tryParse(srt['longitude'] ?? ''); }
        if (lat != null && lon != null && lat.abs() < 0.0001 && lon.abs() < 0.0001) { lat = null; lon = null; }

        // camera
        final make = g('Make') ?? tg(['©mak', 'com.apple.quicktime.make', 'com.android.manufacturer', 'make']) ?? '';
        var model = g('Model') ?? tg(['©mdl', 'com.apple.quicktime.model', 'com.android.model', 'model']) ?? '';
        final enc = tg(['©enc', '©too', 'encoder', 'com.apple.quicktime.software', '©swr']) ?? '';
        // DJI writes its model into the encoder / tool name ("DJI Neo", "DJIMini4Pro", "DJI NEO 1.0.0")
        if (model.isEmpty && enc.toLowerCase().contains('dji')) model = enc;
        if (model.isEmpty && make.isEmpty && name.toLowerCase().startsWith('dji')) model = 'DJI (drone, model not saved in this copy)';
        add('Camera', make.isEmpty || model.toLowerCase().startsWith(make.toLowerCase()) ? model : '$make $model');
        if (enc.isNotEmpty && enc != model) add('Software', enc);
        add('Lens', g('LensModel') ?? g('LensMake'));
        double fps = double.tryParse(g('fps') ?? '') ?? 0;
        if (video) {
          final d = (int.tryParse(g('duration') ?? '') ?? 0) ~/ 1000;
          if (d > 0) add('Duration', '${d >= 3600 ? '${d ~/ 3600}:' : ''}${(d ~/ 60 % 60).toString().padLeft(2, '0')}:${(d % 60).toString().padLeft(2, '0')}');
          if (fps == 0) {
            final fr = int.tryParse(g('frames') ?? '') ?? 0;
            if (fr > 0 && d > 0) fps = fr / ((int.tryParse(g('duration') ?? '') ?? 1) / 1000);
          }
          final w = g('width'), h = g('height');
          if (w != null) add('Video', '$w × $h${fps > 0 ? ', ${fps.round()} fps' : ''}${g('rotation') != null && g('rotation') != '0' ? ', turned ${g('rotation')}°' : ''}');
          final br = int.tryParse(g('bitrate') ?? '') ?? 0;
          if (br > 0) add('Bit rate', '${(br / 1e6).toStringAsFixed(1)} Mbps');
          if (srt.isNotEmpty) {
            final exp = <String>[];
            final fn = double.tryParse(srt['fnum'] ?? '');
            if (fn != null) exp.add('f/${fn > 20 ? fn / 100 : fn}');
            if (srt['shutter'] != null) exp.add('${srt['shutter']!.replaceAll(RegExp(r'\.0+$'), '')} s');
            if (srt['iso'] != null) exp.add('ISO ${srt['iso']}');
            final fl = double.tryParse(srt['focal_len'] ?? '');
            if (fl != null) exp.add('${fl > 100 ? fl / 10 : fl} mm');
            add('Exposure', exp.join(', '));
            add('Colour', srt['color_md']);
          }
        } else {
          final exp = <String>[];
          final f = _n(g('FNumber')), et = _n(g('ExposureTime')), fl = _n(g('FocalLength'));
          final iso = g('PhotographicSensitivity') ?? g('ISOSpeedRatings');
          if (f != null) exp.add('f/${f.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}');
          if (et != null && et > 0) exp.add(et < 1 ? '1/${(1 / et).round()} s' : '${et.toStringAsFixed(1)} s');
          if (iso != null) exp.add('ISO $iso');
          if (fl != null) exp.add('${fl.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} mm');
          add('Exposure', exp.join(', '));
          add('35 mm equiv.', g('FocalLengthIn35mmFilm') == null || g('FocalLengthIn35mmFilm') == '0' ? null : '${g('FocalLengthIn35mmFilm')} mm');
          const prog = ['', 'Manual', 'Program', 'Aperture priority', 'Shutter priority', 'Creative', 'Action', 'Portrait', 'Landscape'];
          final pi = int.tryParse(g('ExposureProgram') ?? '') ?? 0;
          if (pi > 0 && pi < prog.length) add('Program', prog[pi]);
          if (g('ExposureMode') == '2') add('Exposure mode', 'Auto bracketing');
          if (g('ExposureMode') == '1') add('Exposure mode', 'Manual');
          const scene = ['', 'Landscape', 'Portrait', 'Night'];
          final sc = int.tryParse(g('SceneCaptureType') ?? '') ?? 0;
          if (sc > 0 && sc < scene.length) add('Scene', scene[sc]);
          final ev = _n(g('ExposureBiasValue'));
          if (ev != null && ev != 0) add('EV', '${ev > 0 ? '+' : ''}${ev.toStringAsFixed(1)}');
          final z = _n(g('DigitalZoomRatio'));
          if (z != null && z > 1) add('Zoom', '${z.toStringAsFixed(1)}×');
          if (g('Flash') != null) add('Flash', ((int.tryParse(g('Flash')!) ?? 0) & 1) == 1 ? 'Fired' : 'Off');
          final w = g('PixelXDimension') ?? g('ImageWidth'), h = g('PixelYDimension') ?? g('ImageLength');
          if (w != null && h != null && w != '0') add('Dimensions', '$w × $h (${((int.tryParse(w) ?? 0) * (int.tryParse(h) ?? 0) / 1e6).toStringAsFixed(1)} MP)');
          add('Software', g('Software'));
        }
        // drone
        final drone = <List<String>>[];
        void dr(String k, String? v) { if (v != null && v.isNotEmpty) drone.add([k, v]); }
        final rel = double.tryParse(xmp['RelativeAltitude'] ?? srt['rel_alt'] ?? '');
        final abs = double.tryParse(xmp['AbsoluteAltitude'] ?? srt['abs_alt'] ?? '');
        if (rel != null) dr('Height', '${rel.toStringAsFixed(1)} m above take-off${abs != null ? ' · ${abs.round()} m above sea' : ''}');
        final gp = double.tryParse(xmp['GimbalPitchDegree'] ?? ''), yaw = double.tryParse(xmp['FlightYawDegree'] ?? xmp['GimbalYawDegree'] ?? '');
        if (gp != null) dr('Gimbal', 'pitch ${gp.toStringAsFixed(1)}°${yaw != null ? ' · heading ${((yaw + 360) % 360).round()}°' : ''}');
        final vx = double.tryParse(xmp['FlightXSpeed'] ?? ''), vy = double.tryParse(xmp['FlightYSpeed'] ?? ''), vz = double.tryParse(xmp['FlightZSpeed'] ?? '');
        if (vx != null) { final sp = math.sqrt(vx * vx + (vy ?? 0) * (vy ?? 0) + (vz ?? 0) * (vz ?? 0)) * 3.6; if (sp > 0.5) dr('Speed', '${sp.toStringAsFixed(1)} km/h'); }
        if (j['srtName'] != null) dr('Drone log', '${j['srtName']}');
        final mode = shotMode(path, xmp, fps);

        Widget row(String k, String v, {IconData? icon}) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 26, child: icon == null ? null : Icon(icon, size: 18, color: cs.onSurfaceVariant)),
                SizedBox(width: 110, child: Text(k, style: TextStyle(color: cs.onSurfaceVariant))),
                Expanded(child: SelectableText(v, style: const TextStyle(fontWeight: FontWeight.w600))),
              ]),
            );
        Widget group(String title, List<Widget> rows) => rows.isEmpty
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary)),
                      const SizedBox(height: 2),
                      ...rows,
                    ]),
                  ),
                ),
              );
        const iconFor = {'Camera': Icons.photo_camera_rounded, 'Lens': Icons.camera_rounded, 'Exposure': Icons.exposure_rounded, 'Flash': Icons.flash_on_rounded,
            'Dimensions': Icons.aspect_ratio_rounded, 'Duration': Icons.timer_rounded, 'Video': Icons.movie_rounded, 'Bit rate': Icons.speed_rounded,
            'Software': Icons.memory_rounded, 'Program': Icons.tune_rounded, 'Height': Icons.height_rounded, 'Gimbal': Icons.threesixty_rounded,
            'Speed': Icons.air_rounded, 'Drone log': Icons.subtitles_rounded};
        DateTime? taken;
        final dto = g('DateTimeOriginal') ?? g('DateTime');
        if (dto != null && dto.length >= 19) taken = DateTime.tryParse('${dto.substring(0, 10).replaceAll(':', '-')}T${dto.substring(11, 19)}');
        final vd = g('date');
        if (taken == null && vd != null && vd.length >= 15) taken = DateTime.tryParse('${vd.substring(0, 8)}T${vd.substring(9, 15)}Z')?.toLocal();
        final size = j['size'] as int;
        return ListView(controller: scroll, padding: const EdgeInsets.only(bottom: 24), children: [
          head,
          if (mode.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Row(children: [
                Chip(avatar: const Icon(Icons.camera_enhance_rounded, size: 18), label: Text('Mode: $mode', style: const TextStyle(fontWeight: FontWeight.w700))),
              ]),
            ),
          if (lat != null && lon != null) _MapCard(lat: lat, lon: lon!, name: name),
          group('Dates', [
            if (taken != null && taken.year > 1990) row('Taken', _date(taken), icon: Icons.photo_camera_back_rounded),
            row('Modified', _date(j['mtime'] as DateTime), icon: Icons.edit_calendar_rounded),
          ]),
          group(video ? 'Video' : 'Camera', [for (final r in cam) row(r[0], r[1], icon: iconFor[r[0]])]),
          group('Drone', [for (final r in drone) row(r[0], r[1], icon: iconFor[r[0]])]),
          group('More from the file', [
            for (final e in tags.entries)
              if (!e.key.startsWith('xmp:') && !const {'©mak', '©mdl', '©xyz', '©enc', '©too', '©swr'}.contains(e.key) && e.value.length < 200)
                row(e.key.replaceFirst('com.apple.quicktime.', '').replaceFirst('com.android.', ''), e.value),
          ]),
          group('File', [
            row('Size', '${fmtSize(size)}${size >= 1024 ? '  ($size bytes)' : ''}', icon: Icons.save_rounded),
            row('Folder', path.substring(0, path.lastIndexOf('/')).replaceFirst(RegExp(r'^/storage/emulated/0'), 'Phone').replaceFirst(RegExp(r'^/(saf|storage)/[^/]+'), 'USB drive'),
                icon: Icons.folder_open_rounded),
          ]),
          if (j['media'] == true && lat == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
              child: Text('No location saved in this file.', style: TextStyle(color: cs.onSurfaceVariant)),
            ),
        ]);
      },
    );
  }
}
