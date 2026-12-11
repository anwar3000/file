import 'package:flutter/material.dart';

import 'activity.dart' show TransferStatus;
import 'api.dart';
import 'backup.dart';
import 'computers.dart';
import 'conn.dart';
import 'duplicates.dart';
import 'jellyfin.dart';
import 'mergedrives.dart';
import 'movedrive.dart';
import 'publicpage.dart';
import 'main.dart' show signOut;
import 'netsettings.dart';
import 'perf.dart';
import 'photosettings.dart';
import 'sharelinks.dart';
import 'server.dart';
import 'smb.dart';
import 'theme.dart';
import 'update.dart';
import 'usbdisks.dart';

/// Top-right buttons on every main page: light / dark switch + Settings.
class TopActions extends StatelessWidget {
  final Color? color;
  const TopActions({super.key, this.color = Colors.white});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        TransferStatus(color: color),
        ThemeToggle(color: color),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Settings',
          icon: Icon(Icons.settings_rounded, color: color),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
        ),
      ]);
}

/// One tap: light ⇄ dark (long-press = follow the phone)
class ThemeToggle extends StatelessWidget {
  final Color? color;
  const ThemeToggle({super.key, this.color = Colors.white});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
        valueListenable: ThemeChoice.mode,
        builder: (context, m, _) {
          final dark = m == ThemeMode.dark || (m == ThemeMode.system && MediaQuery.platformBrightnessOf(context) == Brightness.dark);
          return GestureDetector(
            onLongPress: () {
              ThemeChoice.set(ThemeMode.system);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Theme follows the phone')));
            },
            child: IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: dark ? 'Light mode' : 'Dark mode',
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (c, a) => RotationTransition(turns: a, child: c),
                child: Icon(dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded, key: ValueKey(dark), color: color),
              ),
              onPressed: () => ThemeChoice.set(dark ? ThemeMode.light : ThemeMode.dark),
            ),
          );
        },
      );
}

/// Everything that is a setting, in one place.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  void initState() {
    super.initState();
    Api.I.me().then((_) { if (mounted) setState(() {}); }).catchError((_) => <String, dynamic>{});
  }

  void _go(Widget page) => Navigator.push(context, MaterialPageRoute(builder: (_) => page)).then((_) { if (mounted) setState(() {}); });

  Widget _group(String title, List<Widget> items) {
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
        child: Text(title.toUpperCase(), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1, color: cs.onSurfaceVariant)),
      ),
      Container(
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Theme.of(context).dividerColor.withOpacity(.4)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 64),
            items[i],
          ],
        ]),
      ),
    ]);
  }

  Widget _tile(IconData icon, List<Color> colors, String title, String sub, VoidCallback onTap, {Widget? trailing}) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          width: 38, height: 38,
          decoration: BoxDecoration(gradient: LinearGradient(colors: colors), borderRadius: BorderRadius.circular(11)),
          child: Icon(icon, color: Colors.white, size: 21),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        trailing: trailing ?? const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) {
    final admin = Api.I.admin;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), actions: const [ThemeToggle(color: null)]),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 30), children: [
        // who / where
        ListenableBuilder(
          listenable: Api.I.connection,
          builder: (context, _) {
            final local = Api.I.usingLocal;
            return Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                gradient: const LinearGradient(colors: [Color(0xFF0E1730), Color(0xFF13305C), Color(0xFF0A5C78)], begin: Alignment.topLeft, end: Alignment.bottomRight),
              ),
              child: Row(children: [
                const O2Logo(size: 46),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${Api.I.user}${admin ? '  · admin' : ''}', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(local ? '🏠 Home network · ${Api.I.localServer}' : '☁ Internet · ${Uri.tryParse(Api.I.server)?.host ?? Api.I.server}',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
                    Text('App v$kAppVersion', style: const TextStyle(color: Brand.gold, fontSize: 12)),
                  ]),
                ),
              ]),
            );
          },
        ),

        _group('Connection', [
          ListenableBuilder(
            listenable: Api.I.connection,
            builder: (context, _) {
              final m = Api.I.mode.value;
              return _tile(Icons.swap_horiz_rounded, const [Color(0xFF10B981), Color(0xFF0EA5E9)], 'Server & connection',
                  '${m == 'auto' ? 'Auto (home when on Wi-Fi)' : m == 'local' ? 'Home only' : 'Internet only'} · home address ${Api.I.localServer.isEmpty ? 'not set' : Api.I.localServer}',
                  () => showConnSheet(context));
            },
          ),
          if (admin)
            _tile(Icons.lan_rounded, const [Color(0xFF0EA5E9), Color(0xFF2563EB)], 'Server IP address', 'Fixed cable / Wi-Fi address of the server',
                () => _go(const NetScreen())),
          _tile(Icons.folder_shared_rounded, const [Color(0xFF8B5CF6), Color(0xFF2563EB)], 'Network share (Mac / Windows)',
              'Open the drives in Finder / File Explorer at home', () => _go(const SmbScreen())),
        ]),

        _group('App', [
          _tile(Icons.system_update_rounded, const [Color(0xFFD4AF37), Color(0xFFF59E0B)], 'Check for update', 'You have v$kAppVersion — download and install a newer APK',
              () => Updater.check(context, kAppVersion)),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            leading: Container(
              width: 38, height: 38,
              decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF6366F1), Color(0xFF0F172A)]), borderRadius: BorderRadius.circular(11)),
              child: const Icon(Icons.contrast_rounded, color: Colors.white, size: 21),
            ),
            title: const Text('Theme', style: TextStyle(fontWeight: FontWeight.w600)),
            trailing: ValueListenableBuilder<ThemeMode>(
              valueListenable: ThemeChoice.mode,
              builder: (_, m, __) => SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const [
                  ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_rounded, size: 18)),
                  ButtonSegment(value: ThemeMode.system, label: Text('Auto')),
                  ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_rounded, size: 18)),
                ],
                selected: {m},
                onSelectionChanged: (v) => ThemeChoice.set(v.first),
              ),
            ),
          ),
        ]),

        _group('Server', [
          _tile(Icons.dns_rounded, const [Color(0xFF14B8A6), Color(0xFF0D9488)], 'Server status & drives', admin ? 'Drives, USB disks on the server, users' : 'Drives and free space',
              () => _go(const ServerScreen())),
          _tile(Icons.show_chart_rounded, const [Color(0xFF6366F1), Color(0xFF06B6D4)], 'Performance graphs', 'CPU, RAM, network, disk, temperature — live and 7 days',
              () => _go(const PerfScreen())),
          if (admin)
            _tile(Icons.album_rounded, const [Color(0xFFF97316), Color(0xFFEA580C)], 'Disks & format', 'Every disk plugged into the server · format new ones',
                () => _go(const DisksScreen())),
          if (admin)
            _tile(Icons.merge_rounded, const [Color(0xFFF59E0B), Color(0xFFEF4444)], 'Merge drives', 'All drives into one big drive · same folder names · checked',
                () => _go(const MergeDrivesScreen())),
          if (admin)
            _tile(Icons.drive_file_move_rounded, const [Color(0xFF22C55E), Color(0xFF16A34A)], 'Move a drive', 'Copy an old drive onto a bigger disk, check it, switch over',
                () => _go(const MoveDriveScreen())),
          _tile(Icons.link_rounded, const [Color(0xFF6366F1), Color(0xFF0EA5E9)], 'My share links', 'Files and folders shared by link · copy, send or remove',
              () => _go(const ShareLinksScreen())),
          _tile(Icons.public_rounded, const [Color(0xFF0EA5E9), Color(0xFF2563EB)], 'Public page', 'One folder behind a name + password · who can open it · shared items',
              () => _go(const PublicPageScreen())),
          _tile(Icons.content_copy_rounded, const [Color(0xFF8B5CF6), Color(0xFFEC4899)], 'Find duplicate files', 'Free space by removing extra copies',
              () => _go(const DuplicatesScreen())),
        ]),

        if (admin) ...[
          _group('Media server', const [Padding(padding: EdgeInsets.all(4), child: JellyfinCard())]),
        ],

        _group('Photos & videos', [
          _tile(Icons.photo_library_rounded, const [Color(0xFFD4AF37), Color(0xFFEC4899)], 'Photos & videos',
              'Drives & folders · phone backup · organise · Google import · Immich', () => _go(const PhotoSettingsScreen())),
          _tile(Icons.cloud_upload_rounded, const [Color(0xFF3B82F6), Color(0xFF6366F1)], 'Phone backup', 'Photos and videos from this phone · what, where, USB second copy',
              () => _go(const BackupScreen())),
        ]),
        if (admin) _group('Computers', const [Padding(padding: EdgeInsets.all(4), child: ComputersCard())]),

        _group('Account', [
          _tile(Icons.logout_rounded, const [Color(0xFF64748B), Color(0xFF334155)], 'Sign out', 'Signed in as ${Api.I.user}', () => signOut(context),
              trailing: const SizedBox.shrink()),
        ]),
        const SizedBox(height: 10),
        const BrandFooter(kAppVersion),
      ]),
    );
  }
}
