import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'netimg.dart';
import 'theme.dart';
import 'main.dart' show FolderPicker;
import 'usbdisks.dart' show kUsbColor;

/// Two-way sync between a USB disk plugged into the server and Pi Cloud (both: Camera Backup/…).
/// New files go both ways, moves are repeated, deletions are listed here for you to decide.
class SyncScreen extends StatefulWidget {
  final String usb; // drive name, e.g. "USB Photos"
  const SyncScreen({super.key, required this.usb});
  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  Map<String, dynamic>? info;
  Map<String, dynamic>? job;
  String? error;
  String? dest;
  String pair = 'photos'; // 'photos' = Camera Backup, otherwise a folder pair id
  Timer? _poll;
  final selDrive = <String>{}; // deleted on the USB disk (copies still in Pi Cloud)
  final selCloud = <String>{}; // deleted in Pi Cloud (copies still on the USB disk)
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool get running => job?['running'] == true;

  Future<void> _load() async {
    try {
      final j = await Api.I.get('sync_info', {'name': widget.usb, 'pair': pair, if (dest != null && pair == 'photos') 'dest': dest!});
      if (!mounted) return;
      setState(() {
        info = j;
        if (pair == 'photos') dest = j['dest'];
        job = (j['job'] as Map?)?.cast<String, dynamic>();
        error = null;
        selDrive..clear()..addAll(((j['goneDrive']['items'] as List)).map((e) => e['rel'] as String));
        selCloud..clear()..addAll(((j['goneCloud']['items'] as List)).map((e) => e['rel'] as String));
      });
      if (running) _startPoll();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      try {
        final s = await Api.I.get('sync_status');
        if (!mounted) return;
        setState(() => job = s);
        if (s['running'] != true) {
          _poll?.cancel();
          _load();
        }
      } catch (_) {}
    });
  }

  Future<void> _start() async {
    try {
      await Api.I.post('sync_start', {'name': widget.usb, 'dest': dest ?? '', 'pair': pair});
      setState(() => job = {'running': true, 'phase': 'Starting…'});
      _startPoll();
    } catch (e) {
      _toast('$e');
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  /// side: "drive" = deleted on the USB disk, "cloud" = deleted in Pi Cloud
  Future<void> _resolve(String side, bool delete) async {
    final sel = side == 'drive' ? selDrive : selCloud;
    if (sel.isEmpty) return;
    final where = side == 'drive' ? 'Pi Cloud' : 'the USB disk';
    if (delete) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.delete_forever_rounded, color: Colors.red, size: 36),
          title: Text('Delete ${sel.length} from $where?'),
          content: Text(side == 'drive'
              ? 'You deleted these on the USB disk. Their copies in Pi Cloud will be deleted too. This cannot be undone.'
              : 'These were deleted in Pi Cloud. Their copies on the USB disk will be deleted too. This cannot be undone.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => busy = true);
    try {
      final j = await Api.I.post('sync_resolve', {'name': widget.usb, 'dest': dest ?? '', 'pair': pair, 'side': side, 'do': delete ? 'delete' : 'restore', 'paths': sel.toList()});
      _toast(delete ? '${j['done']} deleted from $where' : '${j['done']} will be copied back — syncing now');
      if (!delete) {
        await _start();
      }
    } catch (e) {
      _toast('$e');
    }
    if (mounted) setState(() => busy = false);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final i = info;
    return Scaffold(
      appBar: AppBar(title: Text('Sync ${widget.usb}')),
      body: error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!, textAlign: TextAlign.center)))
          : i == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.all(12), children: [
                    _pairs(i),
                    _header(i),
                    _review('drive', 'Deleted on the USB disk', 'Still in Pi Cloud. Delete them there too, or copy them back to the USB disk?',
                        i['goneDrive'], selDrive, 'Delete from Pi Cloud too', 'Copy back to USB'),
                    _review('cloud', 'Deleted in Pi Cloud', 'Still on the USB disk. Delete them there too, or copy them back to Pi Cloud?',
                        i['goneCloud'], selCloud, 'Delete from USB too', 'Copy back to Pi Cloud'),
                  ]),
                ),
    );
  }

  Future<void> _addPair() async {
    final usbPick = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: widget.usb, title: 'Folder on the USB disk'));
    if (usbPick == null || !mounted) return;
    if (usbPick != widget.usb && !usbPick.startsWith('${widget.usb}/')) return _toast('Pick a folder on ${widget.usb}');
    final usbRel = usbPick == widget.usb ? '' : usbPick.substring(widget.usb.length + 1);
    final cloudPick = await showDialog<String>(context: context, builder: (_) => FolderPicker(start: dest ?? '', title: 'Pi Cloud folder to keep in sync'));
    if (cloudPick == null || !mounted) return;
    try {
      final j = await Api.I.post('sync_pair_add', {'name': widget.usb, 'usb': usbRel, 'cloud': cloudPick});
      setState(() => pair = j['id']);
      _load();
    } catch (e) { _toast('$e'); }
  }

  Future<void> _removePair(Map p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Stop syncing this folder?'),
        content: Text('/${widget.usb}/${p['usb']}  ⇄  /${p['cloud']}\n\nNo files are deleted — both folders stay as they are.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Stop syncing')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.I.post('sync_pair_remove', {'name': widget.usb, 'pair': p['id']});
      setState(() => pair = 'photos');
      _load();
    } catch (e) { _toast('$e'); }
  }

  Widget _pairs(Map<String, dynamic> i) {
    final pairs = ((i['pairs'] as List?) ?? []).cast<Map>();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        ChoiceChip(
          avatar: const Icon(Icons.photo_library_rounded, size: 18),
          label: const Text('Photos'),
          selected: pair == 'photos',
          onSelected: running ? null : (_) { setState(() => pair = 'photos'); _load(); },
        ),
        for (final p in pairs)
          InputChip(
            avatar: const Icon(Icons.folder_rounded, size: 18),
            label: Text('${p['usb'] == '' ? '(whole disk)' : p['usb'].toString().split('/').last} ⇄ ${p['cloud'].toString().split('/').last}'),
            selected: pair == p['id'],
            onSelected: running ? null : (_) { setState(() => pair = p['id']); _load(); },
            onDeleted: running ? null : () => _removePair(p),
            deleteIcon: const Icon(Icons.close_rounded, size: 16),
          ),
        ActionChip(
          avatar: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Folder pair'),
          onPressed: running ? null : _addPair,
        ),
      ]),
    );
  }

  Widget _header(Map<String, dynamic> i) {
    final r = (i['result'] as Map?)?.cast<String, dynamic>();
    final last = (i['last'] as num?)?.toInt() ?? 0;
    final j = job;
    final dests = ((i['dests'] as List?) ?? []).cast<String>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.usb_rounded, color: kUsbColor),
            const SizedBox(width: 6),
            Flexible(child: Text('${i['label']}', style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Icon(Icons.sync_alt_rounded)),
            const Icon(Icons.storage_rounded, color: Brand.gold),
            const SizedBox(width: 6),
            if (pair == 'photos')
              DropdownButton<String>(
                value: dests.contains(dest) ? dest : null,
                underline: const SizedBox(),
                items: [for (final d in dests) DropdownMenuItem(value: d, child: Text(d, style: const TextStyle(fontWeight: FontWeight.w700)))],
                onChanged: running ? null : (v) { setState(() => dest = v); _load(); },
              )
            else
              Flexible(child: Text('${i['cloudRel']}', style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
          ]),
          Text(pair == 'photos'
              ? '“Camera Backup” on both sides: new photos are copied both ways, moves to other albums are repeated, '
                  'nothing is deleted unless you choose it below.'
              : '/${widget.usb}/${i['usbRel']}  ⇄  /${i['cloudRel']}: new files are copied both ways, moves are repeated, '
                  'nothing is deleted unless you choose it below.',
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 12),
          if (running && j != null) ...[
            LinearProgressIndicator(
                value: (j['bytes'] ?? 0) > 0 ? ((j['doneBytes'] ?? 0) / j['bytes']).clamp(0.0, 1.0).toDouble() : null,
                minHeight: 6, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 6),
            Text('${j['phase']}  ·  ${j['done'] ?? 0} of ${j['files'] ?? 0} files  ·  ${fmtSize((j['doneBytes'] ?? 0) as num)}'
                '${(j['speed'] ?? 0) > 0 ? '  ·  ${fmtSize(j['speed'] as num)}/s' : ''}'),
            if ((j['current'] ?? '') != '')
              Text('${j['current']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async { await Api.I.post('sync_stop', {}); _toast('Stopping after the current file…'); },
              icon: const Icon(Icons.stop),
              label: const Text('Stop'),
            ),
          ] else ...[
            if (last > 0 && r != null)
              Text('Last sync ${_ago(last)}: ${r['toCloud']} to Pi Cloud · ${r['toDrive']} to USB'
                  '${(r['moved'] ?? 0) > 0 ? ' · ${r['moved']} moved' : ''}'
                  '${(r['skipped'] ?? 0) > 0 ? ' · ${r['skipped']} already in Pi Cloud' : ''}'
                  '${(r['errors'] ?? 0) > 0 ? ' · ${r['errors']} failed' : ''}',
                  style: const TextStyle(fontSize: 13))
            else
              const Text('Not synced yet. The first sync copies everything that is missing on either side.', style: TextStyle(fontSize: 13)),
            if (j != null && (j['finished'] ?? 0) != 0 && !(j['phase'] ?? '').toString().startsWith('Finished'))
              Text('${j['phase']}', style: const TextStyle(color: Colors.red, fontSize: 12)),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: kUsbColor),
                onPressed: busy ? null : _start,
                icon: const Icon(Icons.sync_rounded),
                label: const Text('Sync now'),
              ),
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Sync automatically when plugged in'),
            subtitle: const Text('Photos and every folder pair. Deletions still wait for you here'),
            value: i['auto'] == true,
            onChanged: (v) async {
              try {
                await Api.I.post('sync_auto', {'name': widget.usb, 'dest': dest ?? '', 'auto': v ? '1' : '0'});
                setState(() => i['auto'] = v);
              } catch (e) { _toast('$e'); }
            },
          ),
        ]),
      ),
    );
  }

  Widget _review(String side, String title, String hint, Map g, Set<String> sel, String delLabel, String keepLabel) {
    final count = (g['count'] as num?)?.toInt() ?? 0;
    if (count == 0) return const SizedBox.shrink();
    final items = (g['items'] as List).cast<Map>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(side == 'drive' ? Icons.usb_off_rounded : Icons.cloud_off_rounded, color: Colors.red),
            const SizedBox(width: 8),
            Expanded(child: Text('$title ($count)', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
            TextButton(
              onPressed: () => setState(() => sel.length == items.length ? sel.clear() : sel.addAll(items.map((e) => e['rel'] as String))),
              child: Text(sel.length == items.length ? 'None' : 'All'),
            ),
          ]),
          Text(hint, style: const TextStyle(fontSize: 12, color: Colors.grey)),
          if (count > items.length)
            Text('Showing the first ${items.length}; the rest appear after you decide on these.', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 10),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: items.length,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 96, mainAxisSpacing: 4, crossAxisSpacing: 4),
            itemBuilder: (_, k) {
              final it = items[k];
              final rel = it['rel'] as String;
              final on = sel.contains(rel);
              final ph = Container(color: Colors.grey.withOpacity(.2), child: const Icon(Icons.insert_drive_file_outlined, color: Colors.grey));
              return GestureDetector(
                onTap: () => setState(() => on ? sel.remove(rel) : sel.add(rel)),
                child: Tooltip(
                  message: rel,
                  child: Stack(fit: StackFit.expand, children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Opacity(
                        opacity: on ? 1 : .35,
                        child: it['thumb'] != null ? RetryImage(Api.I.url(it['thumb']), cacheWidth: 200, fallback: () => ph) : ph,
                      ),
                    ),
                    if (it['kind'] == 'video') const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white70)),
                    Positioned(top: 3, right: 3,
                        child: Icon(on ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            color: on ? Colors.red : Colors.white, size: 20, shadows: const [Shadow(blurRadius: 4)])),
                  ]),
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: busy || running || sel.isEmpty ? null : () => _resolve(side, true),
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text('$delLabel (${sel.length})'),
            ),
            OutlinedButton.icon(
              onPressed: busy || running || sel.isEmpty ? null : () => _resolve(side, false),
              icon: const Icon(Icons.restore_rounded),
              label: Text('$keepLabel (${sel.length})'),
            ),
          ]),
        ]),
      ),
    );
  }

  String _ago(int t) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t * 1000));
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }
}
