import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'theme.dart';

/// Network share: open the Pi Cloud drives from a Mac (Finder) or Windows PC (File Explorer) at home.
class SmbScreen extends StatefulWidget {
  const SmbScreen({super.key});
  @override
  State<SmbScreen> createState() => _SmbScreenState();
}

class _SmbScreenState extends State<SmbScreen> {
  Map<String, dynamic>? info;
  String? error;
  final pw = TextEditingController(), pw2 = TextEditingController();
  bool show = false, busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await Api.I.get('smb_info');
      if (mounted) setState(() { info = j; error = null; });
    } on ApiError catch (e) {
      if (mounted) setState(() => error = e.message.contains('Unknown') ? 'Update the server first: cd ~/pi-cloud && git pull && sudo bash pi-setup/install.sh' : e.message);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _set() async {
    if (pw.text.length < 8) { _snack('Use at least 8 characters'); return; }
    if (pw.text != pw2.text) { _snack('The two passwords are not the same'); return; }
    setState(() => busy = true);
    try {
      await Api.I.post('smb_set', {'password': pw.text});
      pw.clear(); pw2.clear();
      _snack('Network share is on');
      await _load();
    } on ApiError catch (e) {
      _snack(e.message);
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _off() async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Turn off the network share?'),
      content: const Text('Your Mac / PC can no longer open the Pi Cloud drives over the network. No files are deleted.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('Turn off')),
      ],
    ));
    if (ok != true) return;
    setState(() => busy = true);
    try { await Api.I.post('smb_off', {}); await _load(); } on ApiError catch (e) { _snack(e.message); }
    if (mounted) setState(() => busy = false);
  }

  Widget _addr(String label, String a) => ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label, style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
        subtitle: SelectableText(a, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'monospace')),
        trailing: IconButton(icon: const Icon(Icons.copy_rounded), tooltip: 'Copy',
            onPressed: () { Clipboard.setData(ClipboardData(text: a)); _snack('Copied'); }),
      );

  @override
  Widget build(BuildContext context) {
    final j = info;
    final on = j?['enabled'] == true;
    final ip = '${j?['ip'] ?? ''}'.isEmpty ? '192.168.10.251' : '${j?['ip']}';
    final user = '${j?['user'] ?? Api.I.user}';
    return Scaffold(
      appBar: AppBar(title: const Text('Network share (Mac / Windows)')),
      body: j == null
          ? Center(child: error == null ? const CircularProgressIndicator() : Padding(padding: const EdgeInsets.all(24), child: SelectableText(error!)))
          : ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 30), children: [
              Card(
                color: on ? const Color(0xFF064E3B) : null,
                child: ListTile(
                  leading: Icon(on ? Icons.lan_rounded : Icons.lan_outlined, color: on ? Colors.greenAccent : Colors.grey, size: 34),
                  title: Text(on ? 'On — your drives are shared at home' : 'Off', style: TextStyle(fontWeight: FontWeight.w800, color: on ? Colors.white : null)),
                  subtitle: Text(
                      on ? 'Sign in on the Mac / PC as  $user  with your network password.' : 'Open the Pi Cloud drives in Finder or File Explorer like a normal disk — at home only.',
                      style: TextStyle(color: on ? Colors.white70 : null)),
                ),
              ),
              if (j['ready'] != true)
                const Card(
                  color: Color(0xFFFFF7ED),
                  child: Padding(padding: EdgeInsets.all(12), child: Text('The server needs the update first:\ncd ~/pi-cloud && git pull && sudo bash pi-setup/install.sh',
                      style: TextStyle(color: Color(0xFF9A3412)))),
                ),
              const SizedBox(height: 10),
              Text(on ? 'Change the network password' : 'Choose a network password', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(height: 4),
              const Text('A separate password just for the Mac / PC (at least 8 characters). Your Pi Cloud login stays the same.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey)),
              const SizedBox(height: 10),
              TextField(controller: pw, obscureText: !show, decoration: InputDecoration(labelText: 'Network password', border: const OutlineInputBorder(), isDense: true,
                  suffixIcon: IconButton(icon: Icon(show ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => show = !show)))),
              const SizedBox(height: 8),
              TextField(controller: pw2, obscureText: !show, decoration: const InputDecoration(labelText: 'Same again', border: OutlineInputBorder(), isDense: true)),
              const SizedBox(height: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                onPressed: busy || j['ready'] != true ? null : _set,
                icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.lan_rounded),
                label: Text(on ? 'Change password' : 'Turn on'),
              ),
              if (on) ...[
                const SizedBox(height: 22),
                const Text('How to open it', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Row(children: [Icon(Icons.laptop_mac_rounded), SizedBox(width: 8), Text('Mac', style: TextStyle(fontWeight: FontWeight.w800))]),
                      const SizedBox(height: 6),
                      const Text('Finder → Go → Connect to Server (⌘K) → type the address → Connect → “Registered User” → your name and network password. '
                          'Tick “Remember this password”. It also shows under Network in the Finder sidebar.', style: TextStyle(fontSize: 13)),
                      _addr('Address', 'smb://$ip'),
                    ]),
                  ),
                ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Row(children: [Icon(Icons.desktop_windows_rounded), SizedBox(width: 8), Text('Windows', style: TextStyle(fontWeight: FontWeight.w800))]),
                      const SizedBox(height: 6),
                      const Text('File Explorer → click the address bar → type the address → Enter → your name and network password (tick “Remember”). '
                          'To keep a drive letter: right-click a share → Map network drive.', style: TextStyle(fontSize: 13)),
                      _addr('Address', '\\\\$ip'),
                    ]),
                  ),
                ),
                const SizedBox(height: 8),
                Text('Shared drives (${(j['shares'] as List).length})', style: const TextStyle(fontWeight: FontWeight.w800)),
                for (final s in (j['shares'] as List))
                  ListTile(dense: true, leading: const Icon(Icons.folder_shared_rounded, color: Brand.gold), title: Text('$s'),
                      subtitle: Text('smb://$ip/${Uri.encodeComponent('$s')}', style: const TextStyle(fontSize: 11.5))),
                const SizedBox(height: 6),
                const Text('Works on the home network only (not over the internet). Files you add show up in Pi Cloud straight away.',
                    style: TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                  onPressed: busy ? null : _off,
                  icon: const Icon(Icons.lan_outlined),
                  label: const Text('Turn off the network share'),
                ),
              ],
            ]),
    );
  }
}
