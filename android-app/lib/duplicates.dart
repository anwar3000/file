import 'package:flutter/material.dart';

import 'api.dart';
import 'theme.dart';
import 'uploads.dart';

/// Finds identical files (same content) and lets you delete the extra copies.
class DuplicatesScreen extends StatefulWidget {
  final String path; // '' = all drives
  const DuplicatesScreen({super.key, this.path = ''});
  @override
  State<DuplicatesScreen> createState() => _DuplicatesScreenState();
}

class _DuplicatesScreenState extends State<DuplicatesScreen> {
  bool scanning = true;
  String? error;
  List groups = [];
  int scanned = 0, wasted = 0;
  bool partial = false;
  final Set<String> del = {};

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() { scanning = true; error = null; del.clear(); });
    try {
      final j = await Transfer.track('Scanning for duplicates…', () => Api.I.get('duplicates', {'path': widget.path}, const Duration(seconds: 120)));
      groups = j['groups'] as List;
      scanned = (j['scanned'] as num).toInt();
      wasted = (j['wasted'] as num).toInt();
      partial = j['partial'] == true;
      // keep the oldest copy of each group, tick the others for deletion
      for (final g in groups) {
        final files = g['files'] as List;
        for (var i = 1; i < files.length; i++) {
          del.add(files[i]['path']);
        }
      }
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => scanning = false);
  }

  int get _selBytes {
    int b = 0;
    for (final g in groups) {
      for (final f in g['files'] as List) {
        if (del.contains(f['path'])) b += (f['size'] as num).toInt();
      }
    }
    return b;
  }

  bool _keepsOne(Map g) => (g['files'] as List).any((f) => !del.contains(f['path']));

  Future<void> _delete() async {
    if (groups.any((g) => !_keepsOne(g))) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Keep at least one copy in every group')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.delete_sweep_rounded, color: Colors.red, size: 36),
        title: Text('Delete ${del.length} duplicate${del.length == 1 ? '' : 's'}?'),
        content: Text('Frees ${fmtSize(_selBytes)}. One copy of every file is kept. Deleted files cannot be recovered.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final list = del.toList();
      for (var i = 0; i < list.length; i += 100) {
        await Transfer.track('Deleting duplicates…', () => Api.I.delete(list.sublist(i, i + 100 > list.length ? list.length : i + 100)));
      }
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Deleted ${list.length} duplicates')));
      _scan();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Duplicate files'),
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: scanning ? null : _scan)],
      ),
      bottomNavigationBar: del.isEmpty || scanning
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.red, minimumSize: const Size.fromHeight(52)),
                  onPressed: _delete,
                  icon: const Icon(Icons.delete_sweep_rounded),
                  label: Text('Delete ${del.length} selected · ${fmtSize(_selBytes)}'),
                ),
              ),
            ),
      body: Column(children: [
        const LoadStrip(),
        Expanded(
          child: scanning
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text('Comparing files on ${widget.path.isEmpty ? 'all drives' : widget.path}…'),
                    const Text('Big drives can take a minute', style: TextStyle(color: Colors.grey)),
                  ]),
                )
              : error != null
                  ? Center(child: Text(error!))
                  : ListView(padding: const EdgeInsets.all(12), children: [
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: groups.isEmpty ? [Brand.green, const Color(0xFF059669)] : [Brand.orange, const Color(0xFFEF4444)]),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(children: [
                          Icon(groups.isEmpty ? Icons.verified_rounded : Icons.content_copy_rounded, color: Colors.white, size: 40),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(groups.isEmpty ? 'No duplicates found' : '${groups.length} files have copies',
                                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                              Text(groups.isEmpty ? 'Checked $scanned files' : '${fmtSize(wasted)} can be freed · checked $scanned files',
                                  style: const TextStyle(color: Colors.white70)),
                              if (partial) const Text('Large drive: showing the first part. Run again after deleting.', style: TextStyle(color: Colors.white70, fontSize: 12)),
                            ]),
                          ),
                        ]),
                      ),
                      if (groups.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                          child: Text('The oldest copy is kept. Ticked copies will be deleted — tap to change.',
                              style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12)),
                        ),
                      for (final g in groups) _group(g as Map, cs),
                      const SizedBox(height: 80),
                    ]),
        ),
      ]),
    );
  }

  Widget _group(Map g, ColorScheme cs) {
    final files = g['files'] as List;
    final f0 = files.first as Map;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: f0['thumb'] != null
                  ? Image.network(Api.I.url(f0['thumb']), width: 48, height: 48, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => FileTypeIcon(name: f0['name'], type: 'file', kind: f0['kind'], size: 48))
                  : FileTypeIcon(name: f0['name'], type: 'file', kind: f0['kind'], size: 48),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(f0['name'], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text('${files.length} copies · ${fmtSize((g['size'] as num).toInt())} each', style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12)),
              ]),
            ),
          ]),
          for (final f in files)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: Colors.red,
              value: del.contains(f['path']),
              onChanged: (v) => setState(() => v == true ? del.add(f['path']) : del.remove(f['path'])),
              title: Text('/${f['path']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
              subtitle: Text(del.contains(f['path']) ? 'Delete' : 'Keep',
                  style: TextStyle(color: del.contains(f['path']) ? Colors.red : Brand.green, fontWeight: FontWeight.w600, fontSize: 12)),
            ),
        ]),
      ),
    );
  }
}
