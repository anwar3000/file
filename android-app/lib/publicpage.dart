import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';

/// is the public page switched on? ("Show on public page" in file menus only appears when it is)
final publicPageOn = ValueNotifier<bool>(false);
/// "Show on public page" can be locked for a while (no accidental sharing); the page itself stays as it is
final publicSharing = ValueNotifier<bool>(true);
Future<void> refreshPublicPage() async {
  try {
    final r = await Api.I.get('pub_get');
    publicPageOn.value = r['on'] == true;
    publicSharing.value = r['sharing'] != false;
  } catch (_) {}
}

/// PUBLIC PAGE: what anyone sees at the web address without signing in.
/// Admin: switch on/off, which folder is open, who can send files (name + password each). Everyone: what they put on it (remove with confirmation).
class PublicPageScreen extends StatefulWidget {
  const PublicPageScreen({super.key});
  @override
  State<PublicPageScreen> createState() => _PublicPageScreenState();
}

class _PublicPageScreenState extends State<PublicPageScreen> {
  Map<String, dynamic>? j;
  String? err;
  bool busy = false, on = false, upload = true, showApp = true;
  final path = TextEditingController(), title = TextEditingController(), addr = TextEditingController();
  List<Map<String, dynamic>> senders = [];
  List<Map<String, String>> links = [];

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('pub_get');
      setState(() {
        j = r; err = null;
        on = r['on'] == true; upload = r['upload'] != false; showApp = r['showApp'] != false;
        publicPageOn.value = on;
        publicSharing.value = r['sharing'] != false;
        addr.text = r['url'] ?? '';
        senders = ((r['senders'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        links = ((r['links'] as List?) ?? const []).map((e) => (e as Map).map((k, v) => MapEntry('$k', '$v'))).toList();
        path.text = (r['path'] ?? '') == '' ? 'Main/Public' : r['path'];
        title.text = r['title'] ?? 'Pi Cloud';
      });
    } catch (e) { setState(() => err = '$e'); }
  }

  Future<void> _save() async {
    setState(() => busy = true);
    try {
      await Api.I.post('pub_set', {'on': on ? '1' : '0', 'upload': upload ? '1' : '0', 'path': path.text.trim(), 'title': title.text.trim(),
        'url': addr.text.trim(), 'showApp': showApp ? '1' : '0', 'links': jsonEncode(links)});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved')));
      await _load();
    } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
    if (mounted) setState(() => busy = false);
  }

  String _when(int t) {
    if (t <= 0) return 'never';
    final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]} ${d.year}';
  }

  String _newPassword() {
    const a = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return List.generate(10, (_) => a[r.nextInt(a.length)]).join();
  }

  /// add a sender (name + password) or give one a new password
  Future<void> _editSender(Map<String, dynamic>? s) async {
    final name = TextEditingController(text: s?['name'] ?? ''), pw = TextEditingController(), note = TextEditingController(text: s?['note'] ?? '');
    var show = true;
    String? msg;
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, ss) => AlertDialog(
      title: Text(s == null ? 'Add someone who can open the page' : 'Change ${s['name']}'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, enabled: s == null, autofocus: s == null,
            decoration: const InputDecoration(labelText: 'Name (they type this)', helperText: 'e.g. ahmed or site-team', border: OutlineInputBorder(), isDense: true)),
        const SizedBox(height: 10),
        TextField(controller: pw, obscureText: !show,
            decoration: InputDecoration(labelText: s == null ? 'Password (8 or more)' : 'New password (empty = keep)', border: const OutlineInputBorder(), isDense: true,
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: 'Make one', icon: const Icon(Icons.casino_outlined), onPressed: () => ss(() { pw.text = _newPassword(); show = true; })),
                IconButton(icon: Icon(show ? Icons.visibility_off : Icons.visibility), onPressed: () => ss(() => show = !show)),
              ]))),
        const SizedBox(height: 10),
        TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (optional)', helperText: 'Who it is, e.g. supplier ABC', border: OutlineInputBorder(), isDense: true)),
        if (msg != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(msg!, style: TextStyle(color: Theme.of(c).colorScheme.error))),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          final n = name.text.trim(), p = pw.text;
          if (n.length < 2) { ss(() => msg = 'Give a name'); return; }
          if (s == null && p.length < 8) { ss(() => msg = 'Password: at least 8 characters'); return; }
          if (s != null && p.isNotEmpty && p.length < 8) { ss(() => msg = 'Password: at least 8 characters'); return; }
          try {
            await Api.I.post('pub_sender_set', {'name': n, 'pass': p, 'note': note.text.trim()});
            if (c.mounted) Navigator.pop(c, true);
          } catch (e) { ss(() => msg = '$e'); }
        }, child: const Text('Save')),
      ],
    )));
    if (ok != true || !mounted) return;
    final n = name.text.trim(), p = pw.text;
    await _load();
    if (!mounted || p.isEmpty) return;
    // show once so it can be sent to the person (it is never shown again)
    final link = addr.text.trim();
    final text = 'Files${link.isEmpty ? '' : ': $link'}\nName: $n\nPassword: $p';
    await showDialog(context: context, builder: (c) => AlertDialog(
      title: const Text('Saved'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Send these to the person now. The password is not shown again.'),
        const SizedBox(height: 10),
        SelectableText(text, style: const TextStyle(fontFamily: 'monospace')),
      ]),
      actions: [
        TextButton(onPressed: () { Clipboard.setData(ClipboardData(text: text)); Navigator.pop(c); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied'))); }, child: const Text('Copy')),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
      ],
    ));
  }

  Future<void> _removeSender(Map<String, dynamic> s) async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: Text('Remove ${s['name']}?'),
      content: const Text('They will be signed out and can no longer open the public page. Files they already sent stay.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error), onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
      ],
    ));
    if (ok != true) return;
    try { await Api.I.post('pub_sender_del', {'name': s['name']}); await _load(); }
    catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
  }

  Future<void> _editLink(int i) async {
    final l = i >= 0 ? links[i] : <String, String>{};
    final t = TextEditingController(text: l['title'] ?? ''), u = TextEditingController(text: l['url'] ?? ''), n = TextEditingController(text: l['note'] ?? '');
    String file = l['file'] ?? '', owner = l['owner'] ?? '';
    String? upMsg;
    double? upP;
    var uploading = false;
    final ok = await showDialog<bool>(context: context, barrierDismissible: false, builder: (c) => StatefulBuilder(builder: (c, ss) {
      // upload an APK / EXE / any installer from this phone; it is kept on Pi Cloud and downloaded from the public page
      Future<void> pickUpload() async {
        final r = await FilePicker.platform.pickFiles();
        final f = r?.files.firstOrNull;
        if (f?.path == null) return;
        final drive = (path.text.trim().isEmpty ? 'Main' : path.text.trim()).split('/').first;
        final folder = '$drive/Public apps';
        ss(() { uploading = true; upP = 0; upMsg = 'Uploading ${f!.name}…'; });
        try {
          try { await Api.I.post('mkdir', {'path': drive, 'name': 'Public apps'}); } catch (_) {}
          final saved = await Api.I.upload(File(f!.path!), folder, onProgress: (a, b) => ss(() => upP = b > 0 ? a / b : null));
          file = '$folder/$saved'; owner = '';
          if (t.text.trim().isEmpty) t.text = saved.replaceAll(RegExp(r'\.[^.]+$'), '');
          u.clear();
          ss(() { uploading = false; upP = null; upMsg = 'Uploaded: $saved (${fmtSize(f.size)})'; });
        } catch (e) {
          ss(() { uploading = false; upP = null; upMsg = 'Upload failed: $e'; });
        }
      }

      return AlertDialog(
        title: Text(i >= 0 ? 'Edit app or link' : 'Add app or link'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(controller: t, decoration: const InputDecoration(labelText: 'Name, e.g. NEXORA app')),
          const SizedBox(height: 12),
          // either a file kept on Pi Cloud …
          OutlinedButton.icon(
            onPressed: uploading ? null : pickUpload,
            icon: const Icon(Icons.upload_file_rounded),
            label: Text(file.isEmpty ? 'Upload a file (APK, EXE …)' : 'Replace the file'),
          ),
          if (upP != null || uploading) Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(value: upP)),
          if (upMsg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(upMsg!, style: const TextStyle(fontSize: 12.5))),
          if (file.isNotEmpty && upMsg == null)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('File: /$file', style: const TextStyle(fontSize: 12.5))),
          // … or a web link
          if (file.isEmpty) ...[
            const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('or', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey))),
            TextField(controller: u, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Web link (https://…)')),
          ],
          TextField(controller: n, decoration: const InputDecoration(labelText: 'Short note (optional), e.g. for Windows')),
        ])),
        actions: [
          TextButton(onPressed: uploading ? null : () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: uploading ? null : () => Navigator.pop(c, true), child: const Text('OK')),
        ],
      );
    }));
    if (ok != true) return;
    if (t.text.trim().isEmpty || (file.isEmpty && !RegExp(r'^https?://').hasMatch(u.text.trim()))) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Needs a name, and a file or a link starting with https://')));
      return;
    }
    final v = <String, String>{'title': t.text.trim(), 'note': n.text.trim(), if (file.isNotEmpty) 'file': file, if (file.isNotEmpty && owner.isNotEmpty) 'owner': owner, if (file.isEmpty) 'url': u.text.trim()};
    setState(() { if (i >= 0) { links[i] = v; } else { links.add(v); } });
    await _save(); // publish straight away
  }

  Future<void> _removeLink(int i) async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Remove this link?'),
      content: Text('"${links[i]['title']}" will disappear from the public page after you tap Save.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
      ],
    ));
    if (ok == true) setState(() => links.removeAt(i));
  }

  Future<void> _remove(Map it) async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Remove from public page?'),
      content: Text('"${it['name']}" will no longer be visible without signing in. The file itself is not deleted.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
      ],
    ));
    if (ok != true) return;
    try { await Api.I.post('pub_remove', {'id': it['id']}); _load(); } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final admin = Api.I.admin;
    final lan = Uri.tryParse(Api.I.base)?.host ?? '';
    final link = addr.text.trim().isNotEmpty ? addr.text.trim() : (lan.isEmpty ? 'http://<server>:8088' : 'http://$lan:8088');
    final items = ((j?['items'] as List?) ?? const []).cast<Map>();
    return Scaffold(
      appBar: AppBar(title: const Text('Public page')),
      body: j == null
          ? Center(child: err == null ? const CircularProgressIndicator() : Text(err!))
          : ListView(padding: const EdgeInsets.all(14), children: [
              Text('A separate address (port 8088) with no sign-in at all: one open folder, apps & links, and the files your team put on it. '
                  'The normal Pi Cloud address stays sign-in only.', style: TextStyle(color: cs.onSurfaceVariant)),
              const SizedBox(height: 8),
              Card(child: ListTile(
                leading: const Icon(Icons.public_rounded),
                title: Text(link, style: const TextStyle(fontSize: 13)),
                subtitle: Text(on ? 'On' : 'Off — the page says "closed"'),
                trailing: IconButton(icon: const Icon(Icons.copy_rounded), onPressed: () {
                  Clipboard.setData(ClipboardData(text: link));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Address copied')));
                }),
              )),
              if (admin) ...[
                const SizedBox(height: 8),
                SwitchListTile(value: on, onChanged: (v) => setState(() => on = v), title: const Text('Public page on')),
                ValueListenableBuilder<bool>(
                  valueListenable: publicSharing,
                  builder: (_, sh, __) => SwitchListTile(
                    value: sh,
                    secondary: Icon(sh ? Icons.lock_open_rounded : Icons.lock_rounded, color: sh ? null : Colors.orange),
                    title: const Text('“Show on public page” in file menus'),
                    subtitle: Text(sh
                        ? 'On: anyone signed in can add files to the page from Files'
                        : 'Locked: nothing new can be added (stops accidental sharing). What is on the page stays.'),
                    onChanged: (v) async {
                      try {
                        await Api.I.post('pub_sharing', {'on': v ? '1' : '0'});
                        publicSharing.value = v;
                        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(v ? 'Sharing to the public page is on' : 'Sharing locked — the page still shows its files')));
                      } catch (e) {
                        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
                      }
                    },
                  ),
                ),
                const SizedBox(height: 6),
                TextField(controller: title, decoration: const InputDecoration(labelText: 'Page title', border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 10),
                TextField(controller: path, decoration: const InputDecoration(labelText: 'Open folder (drive/folder)', helperText: 'Created if missing, e.g. Main/Public', border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 6),
                SwitchListTile(value: upload, onChanged: (v) => setState(() => upload = v), title: const Text('Signed-in people can also send files'),
                    subtitle: const Text('Into the open folder only')),
                ...[
                  Padding(padding: const EdgeInsets.fromLTRB(4, 8, 4, 0), child: Text('Who can open the page', style: Theme.of(context).textTheme.titleSmall)),
                  const Padding(padding: EdgeInsets.fromLTRB(4, 2, 4, 6), child: Text('Nothing opens without a name + password: no list, no preview, no download. 10 wrong tries = 15 min lock.',
                      style: TextStyle(fontSize: 12.5))),
                  if (senders.isEmpty)
                    const Padding(padding: EdgeInsets.fromLTRB(4, 0, 4, 6), child: Text('Nobody yet, so nobody can open the page. Add a person below.')),
                  for (final x in senders)
                    Card(child: ListTile(
                      dense: true, leading: const Icon(Icons.person_outline_rounded),
                      title: Text('${x['name']}'),
                      subtitle: Text([if ('${x['note'] ?? ''}'.isNotEmpty) '${x['note']}', 'last signed in: ${_when((x['seen'] ?? 0) as int)}', if (((x['count'] ?? 0) as int) > 0) '${x['count']} files sent'].join(' · '),
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => _editSender(x),
                      trailing: IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _removeSender(x)),
                    )),
                  Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => _editSender(null), icon: const Icon(Icons.person_add_alt_1_rounded), label: const Text('Add a person'))),
                ],
                const SizedBox(height: 10),
                TextField(controller: addr, keyboardType: TextInputType.url, onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Public address (optional)', helperText: 'e.g. https://share.thepetals.cc — Cloudflare → http://localhost:8088',
                        border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 14),
                Text('Apps & links on the page', style: Theme.of(context).textTheme.titleSmall),
                SwitchListTile(value: showApp, onChanged: (v) => setState(() => showApp = v), title: const Text('Pi Cloud app (always the newest APK)'), dense: true),
                for (var i = 0; i < links.length; i++)
                  Card(child: ListTile(
                    dense: true, leading: Icon((links[i]['file'] ?? '').isNotEmpty ? Icons.install_mobile_rounded : Icons.link_rounded),
                    title: Text(links[i]['title'] ?? ''), subtitle: Text((links[i]['file'] ?? '').isNotEmpty ? '/${links[i]['file']}' : (links[i]['url'] ?? ''), maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => _editLink(i),
                    trailing: IconButton(icon: const Icon(Icons.remove_circle_outline), onPressed: () => _removeLink(i)),
                  )),
                Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => _editLink(-1), icon: const Icon(Icons.add_link_rounded), label: const Text('Add app, installer or link'))),
                const SizedBox(height: 8),
                FilledButton.icon(onPressed: busy ? null : _save, icon: const Icon(Icons.save_rounded), label: const Text('Save')),
              ],
              const SizedBox(height: 18),
              Text('Shared on the public page', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text('Add more from any file or folder: long-press → Show on public page.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              if (items.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('Nothing yet.')),
              for (final it in items)
                Card(child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.push_pin_rounded),
                  title: Text('${it['name']}'),
                  subtitle: Text('/${it['path']} · ${it['user']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: (it['mine'] == true || admin) ? IconButton(icon: const Icon(Icons.remove_circle_outline), onPressed: () => _remove(it)) : null,
                )),
            ]),
    );
  }
}
