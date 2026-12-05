import 'dart:math' as math;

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
