import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'api.dart';
import 'localdrive.dart' show PhoneVol, LocalFolderPicker;
import 'main.dart' show FolderPicker;
import 'uploads.dart';
import 'theme.dart';

/// Properties of a drive or folder on Pi Cloud: how many files / photos / videos, size, dates,
/// whether this disk was here before (and what was copied from it), and — compared with another folder —
/// what is already there and what is still to copy.
Future<void> showFolderProps(BuildContext context, String path, {String? phoneRoot}) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => PropsScreen(path: path, phoneRoot: phoneRoot)));

/// Rename a disk (one name on phone and server) or set / change the Pi Cloud folder that belongs to it.
/// Returns the disk record from the server, or null.
Future<Map<String, dynamic>?> editDisk(BuildContext context, String key, {bool folder = false, String alias = ''}) async {
  Map<String, dynamic> body = {'key': key};
  if (folder) {
    final p = await showDialog<String>(context: context, builder: (_) => const FolderPicker(start: '', title: 'Pi Cloud folder for this disk'));
    if (p == null || p.isEmpty) return null;
    body['home'] = p;
  } else {
    final ctl = TextEditingController(text: alias);
    final n = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Name this disk'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(helperText: 'The same name on the phone and on the server', border: OutlineInputBorder())),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save'))],
      ),
    );
    if (n == null || n.isEmpty) return null;
    body['alias'] = n;
  }
  try {
    return ((await Api.I.post('disk_set', body))['disk'] as Map).cast<String, dynamic>();
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    return null;
  }
}

class PropsScreen extends StatefulWidget {
  final String path;
  final String? phoneRoot; // opened from a drive on the phone: compare that drive with this folder straight away
  final String? compareWith; // Tools → Drive compare: the other folder, compared at once
  const PropsScreen({super.key, required this.path, this.phoneRoot, this.compareWith});
  @override
  State<PropsScreen> createState() => _PropsScreenState();
}

class _PropsScreenState extends State<PropsScreen> {
  Map<String, dynamic>? r;        // the answer: props, history, disk, suggest
  String compare = '';
  bool askedSuggest = false;
  String? err;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    if (widget.phoneRoot != null) { phone = widget.phoneRoot; askedSuggest = true; }
    if (widget.compareWith != null) { compare = widget.compareWith!; askedSuggest = true; }
    _load().then((_) { if (widget.phoneRoot != null && mounted) _comparePhone(); });
  }
  @override
  void dispose() { _t?.cancel(); super.dispose(); }

  Future<void> _load({bool again = false}) async {
    _t?.cancel();
    try {
      final j = await Api.I.get('props', {'path': widget.path, if (compare.isNotEmpty) 'compare': compare, if (again) 'again': '1'});
      if (!mounted) return;
      setState(() { r = j; err = null; });
      // first time: compare with where it was copied to before
      if (!askedSuggest && compare.isEmpty && (j['suggest'] ?? '') != '') {
        askedSuggest = true;
        compare = '${j['suggest']}';
        return _load();
      }
      askedSuggest = true;
      if ((j['props'] as Map?)?['running'] == 1) _t = Timer(const Duration(seconds: 2), _load);
    } catch (e) {
      if (mounted) setState(() => err = '$e');
    }
  }

  Future<void> _pickCompare() async {
    // a Pi Cloud drive / folder, or a drive plugged into this phone (NVMe, SD card, camera)
    final vols = (await PhoneVol.list()).where((v) => !v.primary).toList();
    if (!mounted) return;
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Compare with', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          ListTile(leading: const Icon(Icons.dns_rounded, color: Brand.blue), title: const Text('A Pi Cloud drive or folder'),
              subtitle: const Text('BIG1, Main, a USB disk on the server…'), onTap: () => Navigator.pop(c, 'cloud')),
          for (final v in vols)
            ListTile(leading: const Icon(Icons.usb_rounded, color: Color(0xFFF97316)), title: Text('${v.name} — on this phone'),
                subtitle: Text('${fmtSize(v.total - v.free)} used · tap to pick it or a folder in it'), onTap: () => Navigator.pop(c, 'p:${v.path}')),
          if (vols.isEmpty)
            const ListTile(leading: Icon(Icons.usb_off_rounded), title: Text('No drive plugged into this phone'),
                subtitle: Text('Plug the NVMe / card into the phone (or into the server: then it is a Pi Cloud drive)')),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    if (pick == 'cloud') {
      final p = await showDialog<String>(context: context, builder: (_) => const FolderPicker(start: '', title: 'Compare with which folder?'));
      if (p == null || p.isEmpty || p == widget.path) return;
      setState(() { compare = p; phone = null; local = null; });
      _load();
      return;
    }
    final root = pick.substring(2);
    final f = await showDialog<String>(context: context, builder: (_) => LocalFolderPicker(title: 'The whole drive, or a folder in it', start: root));
    if (f == null || !mounted) return;
    setState(() { phone = f; compare = ''; local = null; });
    _comparePhone();
  }

  // ---- comparing with a drive on this phone (the phone reads its drive, the server sends its list)
  String? phone;                   // folder on the phone drive
  Map<String, num>? local;         // counts
  String localPhase = '';
  List<(File, String)> toCopy = []; // phone files not on Pi Cloud (+ folder inside the drive)

  Future<void> _comparePhone() async {
    final root = phone!;
    setState(() { local = null; localPhase = 'Getting the file list of /${widget.path} from Pi Cloud (big folders: up to a minute)…'; toCopy = []; });
    try {
      final txt = await Api.I.getText('name_sizes', {'path': widget.path});
      final cloud = <String>{};
      for (final l in const LineSplitter().convert(txt)) { if (l.isNotEmpty) cloud.add(l); }
      if (!mounted) return;
      setState(() => localPhase = 'Reading the phone drive…');
      final seen = <String>{};
      num files = 0, there = 0, miss = 0, mbytes = 0, mp = 0, mv = 0, mo = 0;
      final copy = <(File, String)>[];
      final skip = RegExp(r'/(\.|System Volume Information|\$RECYCLE\.BIN|LOST\.DIR|lost\+found)');
      await for (final e in Directory(root).list(recursive: true, followLinks: false).handleError((_) {})) {
        if (e is! File) continue;
        final rel = e.path.substring(root.length);
        if (skip.hasMatch(rel)) continue;
        int size;
        try { size = await e.length(); } catch (_) { continue; }
        final name = e.path.split('/').last;
        final key = '${name.toLowerCase()}|$size';
        files++;
        seen.add(key);
        if (cloud.contains(key)) { there++; } else {
          miss++; mbytes += size;
          final x = name.toLowerCase().split('.').last;
          if (const ['jpg', 'jpeg', 'png', 'heic', 'heif', 'webp', 'dng', 'arw', 'cr2', 'cr3', 'nef', 'insp', 'gif'].contains(x)) { mp++; }
          else if (const ['mp4', 'mov', 'mkv', 'm4v', 'avi', 'mts', 'm2ts', '3gp', 'insv', 'ts', 'webm'].contains(x)) { mv++; }
          else { mo++; }
          final dir = rel.contains('/') ? rel.substring(1, rel.lastIndexOf('/')) : '';
          copy.add((e, dir));
        }
        if (files % 500 == 0 && mounted) setState(() => localPhase = 'Reading the phone drive… ${files.toInt()} files');
      }
      final onlyCloud = cloud.where((k) => !seen.contains(k)).length;
      if (!mounted) return;
      setState(() {
        toCopy = copy;
        localPhase = '';
        local = {'files': files, 'there': there, 'missing': miss, 'mbytes': mbytes, 'mphotos': mp, 'mvideos': mv, 'mothers': mo, 'cloud': cloud.length, 'onlyCloud': onlyCloud};
      });
    } catch (e) {
      if (mounted) setState(() => localPhase = 'Could not compare: $e');
    }
  }

  Future<void> _uploadMissing() async {
    final n = toCopy.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Upload the $n missing files?'),
        content: Text('From the phone drive to /${widget.path}, keeping their folders. Files already there are skipped; nothing is deleted.\n\n'
            'Keep the drive plugged in. If it drops out, the upload waits and carries on when it is back.'),
        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Upload'))],
      ),
    );
    if (ok != true) return;
    UploadCenter.I.addFiles([
      for (final (f, dir) in toCopy) UpItem(f, f.path.split('/').last, dir.isEmpty ? widget.path : '${widget.path}/$dir'),
    ]);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Uploading $n files — see the upload bar')));
  }

  Widget _phoneResult() {
    final l = local;
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (localPhase.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 10), child: Row(children: [
          if (l == null && !localPhase.startsWith('Could')) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Expanded(child: Text(localPhase)),
        ])),
      if (l != null) ...[
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _big('Already on Pi Cloud', l['there']!, const Color(0xFF22C55E))),
          const SizedBox(width: 10),
          Expanded(child: _big('Only on the phone drive', l['missing']!, l['missing']! > 0 ? const Color(0xFFF97316) : const Color(0xFF22C55E))),
        ]),
        const SizedBox(height: 8),
        if (l['missing']! > 0) ...[
          Text('${_n(l['mphotos']!)} pictures · ${_n(l['mvideos']!)} videos · ${_n(l['mothers']!)} other · ${fmtSize(l['mbytes']!)}'),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(onPressed: _uploadMissing, icon: const Icon(Icons.cloud_upload_rounded), label: Text('Upload the ${_n(l['missing']!)} missing files here')),
          ),
        ] else
          const Text('✓ Everything on the phone drive is already here.', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text('Phone drive: ${_n(l['files']!)} files · here: ${_n(l['cloud']!)} · ${_n(l['onlyCloud']!)} are only here (not on the phone drive)',
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
      ],
    ]);
  }

  Future<void> _copyMissing(Map c) async {
    final n = (c['missing'] as num).toInt();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Copy the $n missing files?'),
        content: Text('From /${widget.path}\nto /$compare\n\nFolders are kept as they are. Files already there are skipped, nothing is deleted. '
            'It runs on the server — you can close the app.'),
        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Copy'))],
      ),
    );
    if (ok != true) return;
    try {
      await Api.I.post('d2d_start', {'from': widget.path, 'to': compare, 'both': '0'});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copying on the server — see Import / Activity')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  String _ago(int t) {
    if (t <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]} ${d.year}';
  }
  String _n(num v) {
    final s = v.toInt().toString();
    return s.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  }

  Widget _card({required Widget child, List<Color>? g}) => Container(
        margin: const EdgeInsets.fromLTRB(14, 6, 14, 6),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: g == null ? Theme.of(context).colorScheme.surfaceContainerLow : null,
          gradient: g == null ? null : LinearGradient(colors: g, begin: Alignment.topLeft, end: Alignment.bottomRight),
          border: g == null ? Border.all(color: Theme.of(context).dividerColor.withOpacity(.4)) : null,
        ),
        child: child,
      );

  Widget _stat(IconData ic, Color c, String label, num n, num bytes) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Container(width: 34, height: 34, decoration: BoxDecoration(color: c.withOpacity(.18), borderRadius: BorderRadius.circular(10)), child: Icon(ic, color: c, size: 19)),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600))),
          Text(_n(n), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          SizedBox(width: 86, child: Text(fmtSize(bytes), textAlign: TextAlign.right, style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12.5))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final p = (r?['props'] as Map?)?.cast<String, dynamic>();
    final running = p?['running'] == 1;
    final disk = (r?['disk'] as Map?)?.cast<String, dynamic>();
    final hist = ((r?['history'] as List?) ?? const []).cast<Map>();
    final cmp = (p?['cmp'] as Map?)?.cast<String, dynamic>();
    final name = widget.path.split('/').last;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(name),
        actions: [IconButton(tooltip: 'Count again', icon: const Icon(Icons.refresh_rounded), onPressed: running ? null : () => _load(again: true))],
      ),
      body: r == null
          ? Center(child: err == null ? const CircularProgressIndicator() : Padding(padding: const EdgeInsets.all(24), child: Text(err!)))
          : ListView(padding: const EdgeInsets.only(bottom: 30), children: [
              // ---- this disk: seen before?
              if (disk != null)
                _card(
                  g: const [Color(0xFFEA580C), Color(0xFF9A3412)],
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Icon(Icons.usb_rounded, color: Colors.white),
                      const SizedBox(width: 8),
                      Expanded(child: Text('${disk['alias'] ?? disk['label']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 17))),
                      IconButton(
                        tooltip: 'Rename this disk',
                        icon: const Icon(Icons.edit_rounded, color: Colors.white70, size: 20),
                        onPressed: () async {
                          final d = await editDisk(context, '${disk['key']}', alias: '${disk['alias'] ?? ''}');
                          if (d != null && mounted) setState(() => r!['disk'] = d);
                        },
                      ),
                    ]),
                    Text('${disk['device'] ?? ''}${(disk['model'] ?? '') != '' ? ' · ${disk['model']}' : ''} · ID ${disk['uuid'] ?? disk['key']}',
                        style: const TextStyle(color: Colors.white70, fontSize: 12)),
                    const SizedBox(height: 6),
                    Row(children: [
                      const Icon(Icons.folder_rounded, color: Colors.white, size: 18),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          disk['home'] is Map
                              ? 'Pi Cloud folder: /${disk['home']['path']}${disk['home']['how'] == 'name' ? '  (found by its name — check it)' : ''}'
                              : 'No Pi Cloud folder set for this disk yet',
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: Colors.white),
                        onPressed: () async {
                          final d = await editDisk(context, '${disk['key']}', folder: true);
                          if (d == null || !mounted) return;
                          setState(() { r!['disk'] = d; compare = '${(d['home'] as Map?)?['path'] ?? ''}'; phone = null; local = null; });
                          _load();
                        },
                        child: Text(disk['home'] is Map ? 'Change' : 'Choose'),
                      ),
                    ]),
                    const SizedBox(height: 6),
                    Text(
                      [
                        disk['known'] == true
                            ? 'Known disk — first seen ${_ago((disk['first'] as num).toInt())}'
                                '${(disk['seen'] ?? 0) > 1 ? ', on the server ${disk['seen']} times' : ''}'
                                '${(disk['prevSeen'] ?? 0) > 0 ? ', last time ${_ago((disk['prevSeen'] as num).toInt())}' : ''}.'
                            : 'New disk — first time on this server.',
                        if ((disk['phone'] ?? 0) > 0) 'Also plugged into the phone (last ${_ago((disk['phone'] as num).toInt())}).',
                      ].join(' '),
                      style: const TextStyle(color: Colors.white),
                    ),
                    for (final c in ((disk['copies'] as List?) ?? const []).reversed.take(4).cast<Map>())
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('• ${_ago((c['t'] as num).toInt())}: ${_n(c['files'] ?? 0)} files (${fmtSize(c['bytes'] ?? 0)}) → ${c['to']}${c['ok'] == 1 ? '' : '  ⚠ not finished'}',
                            style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
                      ),
                    if (((disk['copies'] as List?) ?? const []).isEmpty && disk['known'] == true)
                      const Padding(padding: EdgeInsets.only(top: 4), child: Text('Nothing was copied from it yet.', style: TextStyle(color: Colors.white70, fontSize: 12.5))),
                  ]),
                ),
              // ---- what is in it
              _card(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('/${widget.path}', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5), maxLines: 2, overflow: TextOverflow.ellipsis)),
                    if (running) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  ]),
                  if (running) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${p?['phase'] ?? 'Counting…'}', style: TextStyle(color: cs.primary, fontSize: 12.5))),
                  const SizedBox(height: 8),
                  Text(p == null ? '…' : '${_n(p['files'] ?? 0)} files · ${fmtSize(p['bytes'] ?? 0)}',
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  Text('${_n(p?['folders'] ?? 0)} folders'
                      '${(p?['oldest'] ?? 0) > 0 ? ' · ${_ago((p!['oldest'] as num).toInt())} – ${_ago((p['newest'] as num).toInt())}' : ''}',
                      style: TextStyle(color: cs.onSurfaceVariant)),
                  const SizedBox(height: 8),
                  _stat(Icons.photo_rounded, const Color(0xFF60A5FA), 'Pictures', p?['photos'] ?? 0, p?['pbytes'] ?? 0),
                  _stat(Icons.videocam_rounded, const Color(0xFFC084FC), 'Videos', p?['videos'] ?? 0, p?['vbytes'] ?? 0),
                  _stat(Icons.insert_drive_file_rounded, const Color(0xFFFBBF24), 'Other files', p?['others'] ?? 0, p?['obytes'] ?? 0),
                  if (p?['types'] is Map && (p!['types'] as Map).isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final e in (p['types'] as Map).entries)
                        Chip(visualDensity: VisualDensity.compact, label: Text('.${e.key}  ${_n(e.value)}', style: const TextStyle(fontSize: 12))),
                    ]),
                  ],
                ]),
              ),
              // ---- compare: what is still to copy
              _card(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Compare with another drive or folder', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                  const SizedBox(height: 4),
                  Text('A file counts as copied when the other side has the same name and size (anywhere in it).',
                      style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: running ? null : _pickCompare,
                    icon: const Icon(Icons.compare_arrows_rounded),
                    label: Text(phone != null ? '📱 $phone' : compare.isEmpty ? 'Pick a drive or folder' : '/$compare', overflow: TextOverflow.ellipsis),
                  ),
                  if (phone != null) _phoneResult(),
                  if (compare.isNotEmpty && (r?['suggest'] ?? '') == compare)
                    Padding(padding: const EdgeInsets.only(top: 4), child: Text('Where it was copied to last time', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12))),
                  if (p?['cmpError'] != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${p!['cmpError']}', style: const TextStyle(color: Colors.red))),
                  if (cmp != null && phone == null) ...[
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(child: _big('Already there', cmp['there'] ?? 0, const Color(0xFF22C55E))),
                      const SizedBox(width: 10),
                      Expanded(child: _big('Still to copy', cmp['missing'] ?? 0, (cmp['missing'] ?? 0) > 0 ? const Color(0xFFF97316) : const Color(0xFF22C55E))),
                    ]),
                    if ((cmp['missing'] ?? 0) > 0) ...[
                      const SizedBox(height: 8),
                      Text('${_n(cmp['mphotos'] ?? 0)} pictures · ${_n(cmp['mvideos'] ?? 0)} videos · ${_n(cmp['mothers'] ?? 0)} other · ${fmtSize(cmp['mbytes'] ?? 0)}'),
                      const SizedBox(height: 8),
                      if (cmp['byFolder'] is Map)
                        for (final e in (cmp['byFolder'] as Map).entries.take(10))
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(children: [
                              const Icon(Icons.folder_rounded, size: 18, color: Brand.gold),
                              const SizedBox(width: 8),
                              Expanded(child: Text('${e.key}', overflow: TextOverflow.ellipsis)),
                              Text(_n(e.value), style: const TextStyle(fontWeight: FontWeight.w700)),
                            ]),
                          ),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Some of the missing files', style: TextStyle(fontSize: 13.5)),
                        children: [
                          for (final s in ((cmp['sample'] as List?) ?? const []))
                            Align(alignment: Alignment.centerLeft, child: Text('$s', style: const TextStyle(fontSize: 12))),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () => _copyMissing(cmp),
                          icon: const Icon(Icons.copy_all_rounded),
                          label: Text('Copy the ${_n(cmp['missing'])} missing files'),
                        ),
                      ),
                    ] else
                      const Padding(padding: EdgeInsets.only(top: 8), child: Text('✓ Everything here is already there.', style: TextStyle(fontWeight: FontWeight.w700))),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('The other side has ${_n(cmp['files'] ?? 0)} files.', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
                    ),
                  ],
                ]),
              ),
              // ---- earlier copies
              if (hist.isNotEmpty)
                _card(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Copied before', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    const SizedBox(height: 6),
                    for (final h in hist)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Icon(h['ok'] == 1 ? Icons.check_circle_rounded : Icons.warning_amber_rounded, size: 18, color: h['ok'] == 1 ? Colors.green : Colors.orange),
                          const SizedBox(width: 8),
                          Expanded(child: Text('${_ago((h['t'] as num).toInt())} · ${_n(h['files'] ?? 0)} files (${fmtSize(h['bytes'] ?? 0)})\n${h['from']} → ${h['to']}',
                              style: const TextStyle(fontSize: 12.5))),
                        ]),
                      ),
                  ]),
                ),
            ]),
    );
  }

  Widget _big(String t, num n, Color c) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: c.withOpacity(.14), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_n(n), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: c)),
          Text(t, style: const TextStyle(fontSize: 12.5)),
        ]),
      );
}
