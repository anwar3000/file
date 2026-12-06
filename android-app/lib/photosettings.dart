import 'package:flutter/material.dart';

import 'api.dart';
import 'backup.dart';
import 'immich.dart';
import 'main.dart' show FolderPicker;
import 'organize.dart';
import 'photonav.dart';
import 'server.dart' show kAppVersion;
import 'gdrive.dart';
import 'sortalbums.dart';
import 'theme.dart';

/// Settings → Photos & videos: everything about the photo library in one place.
class PhotoSettingsScreen extends StatelessWidget {
  const PhotoSettingsScreen({super.key});

  Widget _tile(BuildContext context, IconData icon, List<Color> colors, String title, String sub, VoidCallback onTap) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          width: 38, height: 38,
          decoration: BoxDecoration(gradient: LinearGradient(colors: colors), borderRadius: BorderRadius.circular(11)),
          child: Icon(icon, color: Colors.white, size: 21),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      );

  Widget _group(BuildContext context, String title, List<Widget> items) {
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
        child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
      ),
      Container(
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Theme.of(context).dividerColor.withOpacity(.4)),
        ),
        child: Column(children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 64),
            items[i],
          ],
        ]),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final admin = Api.I.admin;
    void go(Widget w) => Navigator.push(context, MaterialPageRoute(builder: (_) => w)).then((_) => PhotoNav.libChanged.value++);
    return Scaffold(
      appBar: AppBar(title: const Text('Photos & videos')),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 30), children: [
        // back up this phone: the button right here
        ListenableBuilder(
          listenable: BackupService.I,
          builder: (context, _) {
            final bk = BackupService.I;
            return Container(
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                gradient: const LinearGradient(colors: [Color(0xFF0E1730), Color(0xFF13305C), Color(0xFF0A5C78)], begin: Alignment.topLeft, end: Alignment.bottomRight),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(bk.running ? Icons.cloud_sync_rounded : Icons.cloud_done_rounded, color: Brand.gold, size: 30),
                  const SizedBox(width: 10),
                  Expanded(child: Text(bk.running ? (bk.status.isEmpty ? 'Backing up…' : bk.status) : 'Back up this phone',
                      style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800))),
                ]),
                const SizedBox(height: 4),
                Text(bk.skip.isEmpty ? 'Every phone folder · ${bk.videos ? 'photos & videos' : 'photos only'}' : 'All folders except ${bk.skip.join(', ')}',
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: bk.running
                        ? OutlinedButton.icon(onPressed: bk.stop, icon: const Icon(Icons.stop_rounded), label: const Text('Stop'),
                            style: OutlinedButton.styleFrom(foregroundColor: Colors.white))
                        : FilledButton.icon(onPressed: () => bk.run(), icon: const Icon(Icons.backup_rounded), label: const Text('Back up now'),
                            style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.navy)),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: bk.running ? null : () => pickBackupFolders(context),
                    icon: const Icon(Icons.folder_copy_rounded),
                    label: const Text('Folders'),
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                  ),
                ]),
              ]),
            );
          },
        ),
        _group(context, 'Library', [
          _tile(context, Icons.folder_special_rounded, const [Color(0xFFD4AF37), Color(0xFFF59E0B)], 'Drives & folders',
              'Which drives Photos shows (e.g. only BIG1) · extra folders', () => showPhotoFolders(context)),
          _tile(context, Icons.auto_fix_high_rounded, const [Color(0xFF8B5CF6), Color(0xFFEC4899)], 'Organise library',
              'Sort into Photos / Videos by date · extra copies to review · undo', () => go(const OrganizeScreen())),
          _tile(context, Icons.photo_album_rounded, const [Color(0xFF0EA5E9), Color(0xFF2563EB)], 'Sort old backups into albums',
              'Make albums from the folders of old backups', () => go(const SortAlbumsScreen())),
        ]),
        _group(context, 'Backup & import', [
          _tile(context, Icons.cloud_upload_rounded, const [Color(0xFF3B82F6), Color(0xFF6366F1)], 'Phone backup',
              'Photos and videos from this phone · what, where, Wi-Fi only, USB second copy', () => go(const BackupScreen())),
          if (admin)
            _tile(context, Icons.add_to_drive_rounded, const [Color(0xFF4285F4), Color(0xFF34A853)], 'Google Photos & Drive import',
                'Bring photos in from Google Takeout / Google Drive', () => go(const GDriveScreen())),
        ]),
        if (admin)
          _group(context, 'Apps', [
            _tile(context, Icons.photo_library_rounded, const [Color(0xFF4250AF), Color(0xFFFA2921)], 'Immich photos',
                'Faces, smart search, map — your photos read-only', () => go(const ImmichScreen())),
          ]),
        const SizedBox(height: 10),
        const BrandFooter(kAppVersion),
      ]),
    );
  }
}

Future<bool> showPhotoFolders(BuildContext context) async {
  Map<String, dynamic> j;
  try { j = await Api.I.get('photo_folders'); } catch (e) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); return false; }
  if (!context.mounted) return false;
  var all = ((j['all'] as List?) ?? const []).map((e) => '$e').toList();
  var mine = ((j['mine'] as List?) ?? const []).map((e) => '$e').toSet();
  var drives = ((j['drives'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  var only = ((j['only'] as List?) ?? const []).map((e) => '$e').toSet();
  var changed = false;
  await showModalBottomSheet(context: context, isScrollControlled: true, showDragHandle: true, builder: (c) => StatefulBuilder(builder: (c, ss) {
    Future<void> post(Map<String, dynamic> body) async {
      try {
        final r = await Api.I.post('photo_folders', body);
        ss(() {
          all = ((r['all'] as List?) ?? const []).map((e) => '$e').toList();
          mine = ((r['mine'] as List?) ?? const []).map((e) => '$e').toSet();
          only = ((r['only'] as List?) ?? const []).map((e) => '$e').toSet();
        });
        changed = true;
      } catch (e) { if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text('$e'))); }
    }
    return SafeArea(child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .8),
      child: ListView(shrinkWrap: true, children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text('Photo folders', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('“My photos” and the albums show these folders. Phone and camera folders (DCIM, Pictures, WhatsApp, Camera Backup …) are found by themselves.')),
        // which drives are the photo library (e.g. only BIG1; add BIG2 later)
        const Padding(padding: EdgeInsets.fromLTRB(20, 4, 20, 0), child: Text('Drives in the photo library', style: TextStyle(fontWeight: FontWeight.w800))),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Wrap(spacing: 6, runSpacing: 4, children: [
            ChoiceChip(label: const Text('All drives'), selected: only.isEmpty, onSelected: (_) => post({'setDrives': '1', 'drives': <String>[]})),
            for (final d in drives)
              FilterChip(
                avatar: Icon(d['mounted'] == true ? Icons.storage_rounded : Icons.link_off_rounded, size: 16),
                label: Text('${d['name']}'),
                selected: only.contains(d['name']),
                onSelected: (v) {
                  final n = {...only};
                  v ? n.add('${d['name']}') : n.remove('${d['name']}');
                  post({'setDrives': '1', 'drives': n.toList()});
                },
              ),
          ]),
        ),
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 6), child: Text('My photos, albums, Organise library and the Immich folder list only use these drives.', style: TextStyle(fontSize: 12, color: Colors.grey))),
        const Divider(),
        for (final f in all)
          ListTile(
            dense: true,
            leading: Icon(mine.contains(f) ? Icons.push_pin_rounded : Icons.auto_awesome_rounded, size: 20),
            title: Text(f.split('/').last), subtitle: Text('/$f'),
            trailing: mine.contains(f)
                ? IconButton(tooltip: 'Take out of Photos', icon: const Icon(Icons.remove_circle_outline), onPressed: () async {
                    final ok = await showDialog<bool>(context: c, builder: (d) => AlertDialog(
                      title: const Text('Take this folder out of Photos?'),
                      content: Text('/$f will no longer show in My photos. Nothing is deleted.'),
                      actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Take out'))],
                    ));
                    if (ok == true) post({'remove': f});
                  })
                : const Text('found', style: TextStyle(fontSize: 12, color: Colors.grey)),
          ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            icon: const Icon(Icons.create_new_folder_rounded),
            label: const Text('Add a folder…'),
            onPressed: () async {
              final f = await showDialog<String>(context: c, builder: (_) => const FolderPicker(start: '', title: 'Show this folder in Photos'));
              if (f != null && f.isNotEmpty) post({'add': f});
            },
          ),
        ),
      ]),
    ));
  }));
  if (changed) PhotoNav.libChanged.value++;
  return changed;
}

