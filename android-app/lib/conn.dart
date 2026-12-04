import 'package:flutter/material.dart';

import 'api.dart';
import 'drivebrowser.dart';
import 'theme.dart';

/// Top-bar chip: shows how the app talks to the server and switches Auto / Home / Cloud in one tap.
class ConnChip extends StatelessWidget {
  final bool onDark;
  final bool? compact; // null: icon only on phone-width screens
  const ConnChip({super.key, this.onDark = true, this.compact});

  static IconData icon(bool local) => local ? Icons.home_rounded : Icons.cloud_rounded;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Api.I.connection,
      builder: (context, _) {
        final local = Api.I.usingLocal;
        final m = Api.I.mode.value;
        final label = local ? 'Home' : 'Cloud';
        final fg = onDark ? Colors.white : Theme.of(context).colorScheme.onSurface;
        final small = compact ?? MediaQuery.sizeOf(context).width < 600;
        return InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => showConnSheet(context),
          child: Container(
            padding: small ? const EdgeInsets.all(6) : const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: local ? Brand.green.withOpacity(0.25) : Colors.white.withOpacity(onDark ? 0.12 : 0.0),
              border: Border.all(color: local ? Brand.green : fg.withOpacity(0.35)),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon(local), size: small ? 18 : 16, color: local ? Brand.gold : fg),
              if (!small) ...[
                const SizedBox(width: 4),
                Text(m == 'auto' ? '$label · Auto' : label, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ]),
          ),
        );
      },
    );
  }
}

Future<void> showConnSheet(BuildContext context) => showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true, // tall sheet: scrolls instead of being cut off
      useSafeArea: true,
      builder: (c) => const _ConnSheet(),
    );

class _ConnSheet extends StatefulWidget {
  const _ConnSheet();
  @override
  State<_ConnSheet> createState() => _ConnSheetState();
}

class _ConnSheetState extends State<_ConnSheet> {
  late final ctl = TextEditingController(text: Api.I.localServer.isEmpty ? 'http://192.168.10.250:4046' : Api.I.localServer);
  late final web = TextEditingController(text: Api.I.server);
  bool checking = false;

  Future<void> _saveAddr() async {
    FocusScope.of(context).unfocus();
    setState(() => checking = true);
    if (web.text.trim().isNotEmpty && web.text.trim() != Api.I.server) await Api.I.setServer(web.text);
    await Api.I.setLocalServer(ctl.text);
    if (!mounted) return;
    setState(() => checking = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Api.I.onLocal.value ? 'Saved · home address answers ✓' : 'Saved · home address not answering (not on home Wi-Fi?)')));
  }

  Future<void> _pick(String m) async {
    if (m != 'cloud' && ctl.text.trim() != Api.I.localServer) await Api.I.setLocalServer(ctl.text);
    setState(() => checking = true);
    await Api.I.setMode(m);
    if (mounted) setState(() => checking = false);
    if (m == 'local' && !Api.I.onLocal.value && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Home address is not answering — are you on the home Wi-Fi?')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: ListenableBuilder(
          listenable: Api.I.connection,
          builder: (context, _) {
            final m = Api.I.mode.value;
            Widget opt(String v, IconData ic, String t, String sub) => Card(
                  color: m == v ? Theme.of(context).colorScheme.primaryContainer : null,
                  child: ListTile(
                    leading: Icon(ic, color: m == v ? Brand.blue : null),
                    title: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(sub),
                    trailing: m == v ? const Icon(Icons.check_circle, color: Brand.blue) : null,
                    onTap: () => _pick(v),
                  ),
                );
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(child: Text('Connection', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
                if (checking) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                if (!checking)
                  Text(Api.I.usingLocal ? '🏠 Using home network' : '☁ Using Cloudflare', style: const TextStyle(fontSize: 12)),
              ]),
              const SizedBox(height: 8),
              opt('auto', Icons.autorenew_rounded, 'Auto (recommended)', 'Home network when available, otherwise Cloudflare'),
              opt('local', Icons.home_rounded, 'Home network', 'Direct to the server: fastest, home Wi-Fi only'),
              opt('cloud', Icons.cloud_rounded, 'Cloud', 'Always through ${Api.I.server.replaceFirst(RegExp(r'^https?://'), '')}'),
              // no internet? the drive plugged into this phone, same Photos / Albums / Files
              Card(
                child: ListTile(
                  leading: const Icon(Icons.usb_rounded, color: Color(0xFFF97316)),
                  title: const Text('USB drive (offline)', style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text('Photos, videos, albums & files on a drive plugged into this phone — no internet needed'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () { final nav = Navigator.of(context); nav.pop(); openUsbDrive(nav.context); },
                ),
              ),
              const SizedBox(height: 14),
              const Text('Server addresses', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              TextField(
                controller: ctl,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'Home network address', hintText: 'http://192.168.10.251:4046',
                    prefixIcon: Icon(Icons.home_rounded), border: OutlineInputBorder(), isDense: true),
                onSubmitted: (_) => _saveAddr(),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: web,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'Internet address (Cloudflare)', hintText: 'https://file.thepetals.cc',
                    prefixIcon: Icon(Icons.public_rounded), border: OutlineInputBorder(), isDense: true),
                onSubmitted: (_) => _saveAddr(),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(onPressed: checking ? null : _saveAddr, icon: const Icon(Icons.save_rounded), label: const Text('Save addresses')),
              ),
            ]);
          },
        ),
      ),
    );
  }
}
