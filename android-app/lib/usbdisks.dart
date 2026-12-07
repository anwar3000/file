import 'package:flutter/material.dart';

import 'api.dart';
import 'theme.dart';
import 'main.dart' show FolderPicker;

/// Colour used everywhere for plugged-in (USB / extra) disks.
const kUsbColor = Color(0xFFF97316);
const kUsbGradient = [Color(0xFFFB923C), Color(0xFFEA580C)];

String fmtDur(int s) {
  final h = s ~/ 3600, m = s % 3600 ~/ 60, x = s % 60;
  return h > 0 ? '${h}h ${m}m' : m > 0 ? '${m}m ${x}s' : '${x}s';
}

void _toast(BuildContext c, String m) => ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

class UsbActions {
  /// Copy photos & videos (or everything) from the USB disk / camera into a Pi Cloud drive — done on the server.
  static Future<void> import(BuildContext context, Map d, List drives) async {
    Map<String, dynamic> info;
    try {
      info = await Api.I.get('usb_info', {'name': d['name']});
    } catch (e) {
      return _toast(context, '$e');
    }
    if (!context.mounted) return;
    String target = '${info['target'] ?? ''}';
    bool all = false, auto = info['auto'] == true;
    final remembered = info['remembered'] == true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          icon: const Icon(Icons.download_for_offline_rounded, color: kUsbColor, size: 36),
          title: Text('Import from ${d['name']}'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                Chip(label: Text('${info['device']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    backgroundColor: kUsbColor, visualDensity: VisualDensity.compact),
                Text(remembered ? 'Same folder as last time' : 'Detected', style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ]),
              const SizedBox(height: 8),
              const Text('Copy into', style: TextStyle(fontSize: 12, color: Colors.grey)),
              Row(children: [
                Expanded(child: Text(target.isEmpty ? 'Pick a folder' : '/$target', style: const TextStyle(fontWeight: FontWeight.w600))),
                TextButton(
                  onPressed: () async {
                    final p = await showDialog<String>(context: c, builder: (_) => FolderPicker(start: target.contains('/') ? target.substring(0, target.lastIndexOf('/')) : target, title: 'Import into'));
                    if (p != null && p.isNotEmpty) set(() => target = p);
                  },
                  child: const Text('Change…'),
                ),
              ]),
              const Text('Inside it: Photos / Videos / month. Only new files are copied; nothing is deleted from the camera.',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: all,
                onChanged: (v) => set(() => all = v == true),
                title: const Text('Copy all files'),
                subtitle: const Text('Off = only photos & videos (incl. 360 .insv / .insp, RAW)'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: auto,
                onChanged: (v) => set(() => auto = v),
                title: const Text('Import automatically next time'),
                subtitle: const Text('When this device is plugged in, new files are copied here by themselves'),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: target.isEmpty ? null : () => Navigator.pop(c, true), child: const Text('Start import')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await Api.I.post('usb_import', {'name': d['name'], 'target': target, 'all': all ? '1' : '0', 'auto': auto ? '1' : '0'});
      if (context.mounted) _toast(context, 'Import started — progress is shown on the Server screen');
    } catch (e) {
      if (context.mounted) _toast(context, '$e');
    }
  }

  /// eject several disks of one device (e.g. a camera's memory + its SD card) with one question
  static Future<bool> ejectAll(BuildContext context, String title, List<String> names) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Eject $title?'),
        content: Text('${names.length > 1 ? 'All ${names.length} parts (${names.join(', ')}) are' : 'It is'} unmounted safely so you can unplug it. Nothing is deleted. Stop any copy from it first.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Eject')),
        ],
      ),
    );
    if (ok != true) return false;
    try {
      for (final n in names) { await Api.I.post('drive_eject', {'name': n}); }
      if (context.mounted) _toast(context, 'Ejected — you can unplug it now');
      return true;
    } catch (e) {
      if (context.mounted) _toast(context, '$e');
      return false;
    }
  }

  static Future<bool> eject(BuildContext context, Map d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Eject ${d['name']}?'),
        content: const Text('Unmounts it safely so you can unplug it. Nothing is deleted. Stop any import from it first.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Eject')),
        ],
      ),
    );
    if (ok != true) return false;
    try {
      await Api.I.post('drive_eject', {'name': d['name']});
      if (context.mounted) _toast(context, 'Ejected — you can unplug it now');
      return true;
    } catch (e) {
      if (context.mounted) _toast(context, '$e');
      return false;
    }
  }

  /// Make it a permanent drive: mounted at every start, normal colour, can be the backup drive.
  static Future<bool> keep(BuildContext context, Map d) async {
    final c = TextEditingController(text: (d['name'] as String).replaceFirst('USB ', ''));
    final name = await showDialog<String>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('Keep as a Pi Cloud drive'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('This disk will be mounted every time the server starts and stays in your drives list. Nothing on it is changed.'),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Drive name')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(x, c.text.trim()), child: const Text('Keep')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return false;
    try {
      await Api.I.post('disk_keep', {'name': d['name'], 'newname': name});
      if (context.mounted) _toast(context, '"$name" added to your drives');
      return true;
    } catch (e) {
      if (context.mounted) _toast(context, '$e');
      return false;
    }
  }
}

/// Live progress of a USB / camera import (from status['import']).
class ImportCard extends StatelessWidget {
  final Map<String, dynamic> j;
  final VoidCallback onChanged;
  const ImportCard(this.j, {super.key, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final running = j['running'] == true;
    final files = (j['files'] as num? ?? 0).toInt(), done = (j['done'] as num? ?? 0).toInt();
    final bytes = (j['bytes'] as num? ?? 0), doneB = (j['doneBytes'] as num? ?? 0);
    final p = bytes > 0 ? (doneB / bytes).clamp(0.0, 1.0).toDouble() : 0.0;
    return Card(
      color: kUsbColor.withOpacity(0.10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(running ? Icons.downloading_rounded : Icons.check_circle_rounded, color: kUsbColor),
            const SizedBox(width: 8),
            Expanded(child: Text('Import: ${j['src']} → ${j['dest']}', style: const TextStyle(fontWeight: FontWeight.bold))),
            if (running)
              TextButton(
                onPressed: () async { await Api.I.get('usb_import_stop'); onChanged(); },
                child: const Text('Stop'),
              ),
          ]),
          const SizedBox(height: 6),
          if (running) ...[
            ClipRRect(borderRadius: BorderRadius.circular(5),
                child: LinearProgressIndicator(value: files == 0 ? null : p, minHeight: 8, color: kUsbColor, backgroundColor: kUsbColor.withOpacity(0.15))),
            const SizedBox(height: 6),
          ],
          Text(
            running && files == 0
                ? '${j['phase']}'
                : '${running ? '${(p * 100).toStringAsFixed(0)}% · ' : '${j['phase']} · '}$done of $files files · ${fmtSize(doneB)} of ${fmtSize(bytes)}\n'
                    '${j['copied']} copied · ${j['skipped']} already in Pi Cloud${(j['errors'] ?? 0) > 0 ? ' · ${j['errors']} errors' : ''}',
            style: const TextStyle(fontSize: 12),
          ),
          if (files > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${fmtSize((j['speed'] as num? ?? 0).toInt())}/s ${running ? 'speed' : 'average'} · ${fmtDur((j['elapsed'] as num? ?? 0).toInt())} ${running ? 'elapsed' : 'taken'}'
                '${running && (j['eta'] as num? ?? 0) > 0 ? ' · ~${fmtDur((j['eta'] as num).toInt())} left' : ''}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kUsbColor),
              ),
            ),
          if (running && (j['current'] ?? '') != '')
            Text('${j['current']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        ]),
      ),
    );
  }
}

/// Every disk except the system disk: see partitions, format (erases!).
class DisksScreen extends StatefulWidget {
  const DisksScreen({super.key});
  @override
  State<DisksScreen> createState() => _DisksScreenState();
}

class _DisksScreenState extends State<DisksScreen> {
  List disks = [];
  Map<String, String> usbAt = {}; // mount folder → its "USB …" drive name (not kept yet)
  bool loading = true;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { loading = true; error = null; });
    try {
      disks = (await Api.I.get('disks'))['disks'] as List;
      try {
        usbAt = {for (final d in (await Api.I.list('')).where((d) => d.isDrive && d.kind == 'usb')) if ((d.mount ?? '') != '') d.mount!: d.name};
      } catch (_) {}
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _format(String dev, String what, bool fixed) async {
    if (fixed) {
      // was a fixed drive: once no Pi Cloud drive uses it, stop mounting it at start-up, then it can be formatted
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Release this disk first?'),
          content: Text('$what is set up to mount at every start (it was a fixed drive). To format it, Pi Cloud stops mounting it.\n\n'
              'Nothing is erased yet — you are asked again before formatting.'),
          actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Release'))],
        ),
      );
      if (ok != true) return;
      try {
        await Api.I.post('disk_release', {'dev': dev}, const Duration(minutes: 2));
        if (mounted) _toast(context, 'Released — now choose how to format it');
        await _load();
      } catch (e) {
        if (mounted) _toast(context, '$e');
        return;
      }
      if (!mounted) return;
    }
    String fs = 'ext4';
    final label = TextEditingController(text: 'PiCloud');
    final typed = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 40),
          title: Text('Format $what?'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('EVERYTHING on it will be erased permanently. This cannot be undone.',
                  style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'ext4', label: Text('ext4'), tooltip: 'Best for a disk that stays on the server'),
                  ButtonSegment(value: 'exfat', label: Text('exFAT'), tooltip: 'Also readable on Windows / Mac'),
                ],
                selected: {fs},
                onSelectionChanged: (v) => set(() => fs = v.first),
              ),
              Text(fs == 'ext4' ? 'ext4: fastest and most reliable for the server' : 'exFAT: can also be plugged into Windows / Mac',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              TextField(controller: label, maxLength: 11, decoration: const InputDecoration(labelText: 'Disk name (label)')),
              Text('Type  $dev  to confirm:'),
              TextField(controller: typed, onChanged: (_) => set(() {}), decoration: InputDecoration(hintText: dev)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: typed.text.trim() == dev ? () => Navigator.pop(c, true) : null,
              child: const Text('Erase & format'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      _toast(context, 'Formatting… this can take a minute');
      // a big disk can take minutes; wait for it (and never send this twice)
      final r = await Api.I.post('disk_format', {'dev': dev, 'fs': fs, 'label': label.text.trim(), 'confirm': typed.text.trim()}, const Duration(minutes: 15));
      if (mounted) _toast(context, 'Formatted. It now shows as a USB drive${r['mount'] != null ? ' (${r['mount']})' : ''} — tap "Keep as drive" to make it permanent.');
    } catch (e) {
      if (mounted) _toast(context, '$e');
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Disks')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(12), children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text('Disks plugged into the server (the system disk is hidden). New disks are mounted automatically and show in orange in Drives.',
                style: TextStyle(color: Colors.grey, fontSize: 12)),
          ),
          if (loading) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
          if (error != null) Padding(padding: const EdgeInsets.all(12), child: Text(error!)),
          if (!loading && error == null && disks.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('No other disks found.', textAlign: TextAlign.center)),
          for (final d in disks)
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                child: Column(children: [
                  ListTile(
                    leading: Icon(d['tran'] == 'usb' ? Icons.usb_rounded : Icons.storage_rounded, color: kUsbColor, size: 32),
                    title: Text('${d['model'] == '' ? d['name'] : d['model']}  ·  ${fmtSize(d['size'])}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text('/dev/${d['name']}${d['tran'] != '' ? ' · ${(d['tran'] as String).toUpperCase()}' : ''}'),
                    trailing: TextButton(
                      style: TextButton.styleFrom(foregroundColor: Colors.red),
                      onPressed: () => _format(d['name'], 'the whole disk ${d['name']}', (d['parts'] as List).any((p) => p['fixed'] == true)),
                      child: const Text('Format disk'),
                    ),
                  ),
                  for (final p in (d['parts'] as List))
                    ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.only(left: 56, right: 8),
                      title: Text('${p['name']} · ${fmtSize(p['size'])} · ${p['fs'] == '' ? 'not formatted' : p['fs']}${p['label'] != '' ? ' · ${p['label']}' : ''}'),
                      subtitle: Text(p['fixed'] == true ? 'Fixed drive · ${p['mount']}' : (p['mount'] == '' ? 'Not mounted' : 'Mounted at ${p['mount']}')),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (usbAt[p['mount']] != null)
                          FilledButton.tonalIcon(
                            onPressed: () async { if (await UsbActions.keep(context, {'name': usbAt[p['mount']]})) _load(); },
                            icon: const Icon(Icons.push_pin_rounded, size: 18),
                            label: const Text('Keep as drive'),
                          ),
                        if (p['name'] != d['name'])
                          IconButton(
                            tooltip: 'Format this partition',
                            icon: const Icon(Icons.cleaning_services_rounded, color: Colors.red),
                            onPressed: () => _format(p['name'], 'partition ${p['name']}', p['fixed'] == true),
                          ),
                      ]),
                    ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}
