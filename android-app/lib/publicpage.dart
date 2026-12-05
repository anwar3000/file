import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';

/// PUBLIC PAGE: what anyone sees at the web address without signing in.
/// Admin: switch on/off, which folder is open, upload passcode. Everyone: what they put on it (remove with confirmation).
class PublicPageScreen extends StatefulWidget {
  const PublicPageScreen({super.key});
  @override
  State<PublicPageScreen> createState() => _PublicPageScreenState();
}

class _PublicPageScreenState extends State<PublicPageScreen> {
  Map<String, dynamic>? j;
  String? err;
  bool busy = false, on = false, upload = true, showApp = true;
  final path = TextEditingController(), title = TextEditingController(), pass = TextEditingController(), addr = TextEditingController();
  List<Map<String, String>> links = [];
  bool showPass = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('pub_get');
      setState(() {
        j = r; err = null;
        on = r['on'] == true; upload = r['upload'] != false; showApp = r['showApp'] != false;
        addr.text = r['url'] ?? '';
        links = ((r['links'] as List?) ?? const []).map((e) => (e as Map).map((k, v) => MapEntry('$k', '$v'))).toList();
        path.text = (r['path'] ?? '') == '' ? 'Main/Public' : r['path'];
        title.text = r['title'] ?? 'Pi Cloud';
      });
    } catch (e) { setState(() => err = '$e'); }
  }

  Future<void> _save() async {
    setState(() => busy = true);
    try {
      await Api.I.post('pub_set', {'on': on ? '1' : '0', 'upload': upload ? '1' : '0', 'path': path.text.trim(), 'title': title.text.trim(), 'pass': pass.text,
        'url': addr.text.trim(), 'showApp': showApp ? '1' : '0', 'links': jsonEncode(links)});
      pass.clear();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved')));
      await _load();
    } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _editLink(int i) async {
    final l = i >= 0 ? links[i] : <String, String>{};
    final t = TextEditingController(text: l['title'] ?? ''), u = TextEditingController(text: l['url'] ?? ''), n = TextEditingController(text: l['note'] ?? '');
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: Text(i >= 0 ? 'Edit link' : 'Add app or link'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: t, decoration: const InputDecoration(labelText: 'Name, e.g. NEXORA app')),
        TextField(controller: u, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Link (https://…, .apk = Download button)')),
        TextField(controller: n, decoration: const InputDecoration(labelText: 'Short note (optional)')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('OK')),
      ],
    ));
    if (ok != true || t.text.trim().isEmpty || !RegExp(r'^https?://').hasMatch(u.text.trim())) {
      if (ok == true && mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Needs a name and a link starting with http:// or https://')));
      return;
    }
    final v = {'title': t.text.trim(), 'url': u.text.trim(), 'note': n.text.trim()};
    setState(() { if (i >= 0) { links[i] = v; } else { links.add(v); } });
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tap Save to publish')));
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
                const SizedBox(height: 6),
                TextField(controller: title, decoration: const InputDecoration(labelText: 'Page title', border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 10),
                TextField(controller: path, decoration: const InputDecoration(labelText: 'Open folder (drive/folder)', helperText: 'Created if missing, e.g. Main/Public', border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 6),
                SwitchListTile(value: upload, onChanged: (v) => setState(() => upload = v), title: const Text('Allow uploads with passcode'),
                    subtitle: const Text('Into the open folder only · 10 wrong tries = 15 min lock')),
                TextField(
                  controller: pass, obscureText: !showPass,
                  decoration: InputDecoration(
                    labelText: j!['hasPass'] == true ? 'New upload passcode (leave empty to keep)' : 'Upload passcode (not set yet)',
                    border: const OutlineInputBorder(), isDense: true,
                    suffixIcon: IconButton(icon: Icon(showPass ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => showPass = !showPass)),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(controller: addr, keyboardType: TextInputType.url, onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Public address (optional)', helperText: 'e.g. https://share.thepetals.cc — Cloudflare → http://localhost:8088',
                        border: OutlineInputBorder(), isDense: true)),
                const SizedBox(height: 14),
                Text('Apps & links on the page', style: Theme.of(context).textTheme.titleSmall),
                SwitchListTile(value: showApp, onChanged: (v) => setState(() => showApp = v), title: const Text('Pi Cloud app (always the newest APK)'), dense: true),
                for (var i = 0; i < links.length; i++)
                  Card(child: ListTile(
                    dense: true, leading: const Icon(Icons.link_rounded),
                    title: Text(links[i]['title'] ?? ''), subtitle: Text(links[i]['url'] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => _editLink(i),
                    trailing: IconButton(icon: const Icon(Icons.remove_circle_outline), onPressed: () => _removeLink(i)),
                  )),
                Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => _editLink(-1), icon: const Icon(Icons.add_link_rounded), label: const Text('Add app or link'))),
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
