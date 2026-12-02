import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';

/// Server network settings (admin): fixed or automatic address for cable and Wi-Fi.
class NetScreen extends StatefulWidget {
  const NetScreen({super.key});
  @override
  State<NetScreen> createState() => _NetScreenState();
}

class _NetScreenState extends State<NetScreen> {
  Map<String, dynamic>? d;
  String? error;
  Timer? t;

  @override
  void initState() {
    super.initState();
    _load();
    t = Timer.periodic(const Duration(seconds: 3), (_) { if (d?['pending'] != null) _load(); });
  }

  @override
  void dispose() {
    t?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final j = await Api.I.get('net_status');
      if (mounted) setState(() { d = j; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _change(Map n) async {
    String mode = n['mode'] == 'static' ? 'static' : 'dhcp';
    final ipc = TextEditingController(text: (n['fixed'] ?? '') != '' ? n['fixed'] : ((n['ips'] as List).isNotEmpty ? (n['ips'][0] as String).split('/')[0] : ''));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(n['type'] == 'wifi' ? 'Wi-Fi address' : 'Cable (Ethernet) address'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            RadioListTile<String>(contentPadding: EdgeInsets.zero, value: 'dhcp', groupValue: mode, onChanged: (v) => set(() => mode = v!), title: const Text('Automatic (router decides)')),
            RadioListTile<String>(contentPadding: EdgeInsets.zero, value: 'static', groupValue: mode, onChanged: (v) => set(() => mode = v!), title: const Text('Fixed address')),
            if (mode == 'static')
              TextField(controller: ipc, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Address', hintText: '192.168.10.251')),
            const SizedBox(height: 10),
            Text('Router: ${d?['gateway']}. After applying you have 2 minutes to press Keep — otherwise the old setting returns by itself.',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apply')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await Api.I.post('net_set', {'iface': n['name'], 'mode': mode, 'ip': ipc.text.trim()});
      _toast('Applying… press Keep when it appears');
      Future.delayed(const Duration(seconds: 4), _load);
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _wifi(bool on) async {
    if (!on) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Turn Wi-Fi off?'),
          content: const Text('All traffic then goes over the network cable (faster and steadier). Wi-Fi stays off after a restart until you turn it on here. Only possible while the cable is connected.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Turn off')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await Api.I.post('net_wifi', {'on': on ? '1' : '0'});
      _toast(on ? 'Wi-Fi on' : 'Wi-Fi off — using the cable');
      Future.delayed(const Duration(milliseconds: 1500), _load);
    } catch (e) {
      _toast('$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = d?['pending'];
    return Scaffold(
      appBar: AppBar(title: const Text('Network')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(12), children: [
          if (error != null) Padding(padding: const EdgeInsets.all(12), child: Text(error!)),
          if (d == null && error == null) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
          if (p != null)
            Card(
              color: Colors.orange.withOpacity(0.15),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('New network setting applied — keep it?', style: TextStyle(fontWeight: FontWeight.bold)),
                  Text('Old setting returns by itself in ${p['secondsLeft']} s unless you press Keep.'
                      '${p['mode'] == 'static' ? ' At home the server is now at ${p['ip']}.' : ''}', style: const TextStyle(fontSize: 12)),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () async { await Api.I.get('net_confirm'); _toast('Network setting kept'); _load(); },
                    child: const Text('Keep this setting'),
                  ),
                ]),
              ),
            ),
          for (final n in (d?['ifaces'] as List? ?? []))
            Card(
              child: ListTile(
                leading: Icon(n['type'] == 'wifi' ? Icons.wifi_rounded : Icons.settings_ethernet_rounded, size: 32,
                    color: n['up'] == true ? Colors.green : Colors.grey),
                title: Text('${n['type'] == 'wifi' ? 'Wi-Fi' : 'Cable (Ethernet)'} · ${n['mode'] == 'static' ? 'Fixed' : 'Automatic'}'),
                subtitle: Text('${(n['ips'] as List).isEmpty ? 'no address' : (n['ips'] as List).map((x) => (x as String).split('/')[0]).join(', ')}'
                    '${(n['ssid'] ?? '') != '' ? ' · ${n['ssid']}' : ''}${n['default'] == true ? ' · in use' : ''}${n['up'] == true ? '' : ' · not connected'}'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (n['type'] == 'wifi')
                    Switch(
                      value: d?['wifiOff'] != true,
                      onChanged: (on) => _wifi(on),
                    ),
                  TextButton(onPressed: () => _change(n), child: const Text('Change')),
                ]),
              ),
            ),
          if (d != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text('Router: ${d!['gateway']}. Tip: also reserve fixed addresses in your router so no other device gets them.',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
            ),
        ]),
      ),
    );
  }
}
