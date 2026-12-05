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
  bool busy = false, on = false, upload = true;
  final path = TextEditingController(), title = TextEditingController(), pass = TextEditingController();
  bool showPass = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('pub_get');
      setState(() {
        j = r; err = null;
        on = r['on'] == true; upload = r['upload'] != false;
        path.text = (r['path'] ?? '') == '' ? 'Main/Public' : r['path'];
        title.text = r['title'] ?? 'Pi Cloud';
      });
    } catch (e) { setState(() => err = '$e'); }
  }

  Future<void> _save() async {
    setState(() => busy = true);
    try {
      await Api.I.post('pub_set', {'on': on ? '1' : '0', 'upload': upload ? '1' : '0', 'path': path.text.trim(), 'title': title.text.trim(), 'pass': pass.text});
      pass.clear();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved')));
      await _load();
    } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'))); }
    if (mounted) setState(() => busy = false);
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
    final link = Api.I.url('public.php');
    final items = ((j?['items'] as List?) ?? const []).cast<Map>();
    return Scaffold(
      appBar: AppBar(title: const Text('Public page')),
      body: j == null
          ? Center(child: err == null ? const CircularProgressIndicator() : Text(err!))
          : ListView(padding: const EdgeInsets.all(14), children: [
              Text('Anyone who opens the address sees one open folder plus the files your team put on the public page — no sign-in. '
                  'Sign-in is a small button for staff.', style: TextStyle(color: cs.onSurfaceVariant)),
              const SizedBox(height: 8),
              Card(child: ListTile(
                leading: const Icon(Icons.public_rounded),
                title: Text(link, style: const TextStyle(fontSize: 13)),
                subtitle: Text(on ? 'On' : 'Off — the address shows the sign-in page'),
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
                const SizedBox(height: 12),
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
