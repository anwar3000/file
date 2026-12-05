import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Colour theme chosen in the app: system (Auto), light or dark. Saved on the phone.
class ThemeChoice {
  static final ValueNotifier<ThemeMode> mode = ValueNotifier(ThemeMode.system);
  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    mode.value = ThemeMode.values.firstWhere((m) => m.name == (p.getString('theme') ?? 'system'), orElse: () => ThemeMode.system);
  }
  static Future<void> set(ThemeMode m) async {
    mode.value = m;
    (await SharedPreferences.getInstance()).setString('theme', m.name);
  }
}

/// Oxygen IoT brand (O2 Monitor & Control, gold) + colourful theme for Pi Cloud.
class Brand {
  static const gold = Color(0xFFD4AF37);
  static const gold2 = Color(0xFFF5D76E);
  static const charcoal = Color(0xFF404040);
  static const navy = Color(0xFF0E1730);
  static const teal = Color(0xFF0A5C78);
  static const cyan = Color(0xFF06B6D4);
  static const violet = Color(0xFF7C3AED);
  static const pink = Color(0xFFEC4899);
  static const blue = Color(0xFF2563EB);
  static const green = Color(0xFF10B981);
  static const orange = Color(0xFFF59E0B);

  static const headerGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [navy, Color(0xFF13305A), teal],
  );

  /// A different bright gradient for each drive / card, picked by name.
  static const cardGradients = [
    [Color(0xFF6366F1), Color(0xFF8B5CF6)],
    [Color(0xFF06B6D4), Color(0xFF3B82F6)],
    [Color(0xFF10B981), Color(0xFF059669)],
    [Color(0xFFF59E0B), Color(0xFFEF4444)],
    [Color(0xFFEC4899), Color(0xFF8B5CF6)],
    [Color(0xFF14B8A6), Color(0xFF0EA5E9)],
  ];
  static List<Color> gradientFor(String key) => cardGradients[key.codeUnits.fold<int>(0, (a, b) => a + b) % cardGradients.length];

  static ThemeData theme(Brightness b) {
    final dark = b == Brightness.dark;
    final scheme = ColorScheme.fromSeed(seedColor: blue, brightness: b, primary: dark ? const Color(0xFF60A5FA) : blue, secondary: gold);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark ? const Color(0xFF0B1220) : const Color(0xFFF4F6FB),
      cardTheme: CardTheme(
        elevation: 0,
        color: dark ? const Color(0xFF131C2E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        margin: const EdgeInsets.symmetric(vertical: 5),
      ),
      appBarTheme: const AppBarTheme(centerTitle: false, elevation: 0, scrolledUnderElevation: 0),
      navigationBarTheme: NavigationBarThemeData(
        indicatorColor: gold.withOpacity(0.25),
        labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      ),
      navigationRailTheme: NavigationRailThemeData(indicatorColor: gold.withOpacity(0.25)),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(backgroundColor: gold, foregroundColor: navy),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}

/// O2 logo: assets/logo.png = app-icon tile, assets/logo_mark.png = full gold "O2 Monitor & Control" (transparent).
class O2Logo extends StatelessWidget {
  final double size;
  final bool tile; // with the dark gradient app-icon background
  const O2Logo({super.key, this.size = 40, this.tile = true});
  @override
  Widget build(BuildContext context) => Image.asset(
        tile ? 'assets/logo.png' : 'assets/logo_mark.png',
        width: size,
        height: size,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) => Icon(Icons.cloud, size: size, color: Brand.gold),
      );
}

/// Gradient header used at the top of pages.
class GradientHeader extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const GradientHeader({super.key, required this.child, this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 16)});
  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(
          gradient: Brand.headerGradient,
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
        ),
        padding: padding,
        child: SafeArea(bottom: false, child: child),
      );
}

/// "A product of Oxygen IoT" footer.
class BrandFooter extends StatelessWidget {
  final String version;
  const BrandFooter(this.version, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(12),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const O2Logo(size: 18),
          const SizedBox(width: 6),
          Text('A product of Oxygen IoT · v$version', style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
        ]),
      );
}

/// Colourful icon for a file type.
class FileTypeIcon extends StatelessWidget {
  final String name;
  final String type; // file | dir | drive
  final String? kind;
  final double size;
  const FileTypeIcon({super.key, required this.name, required this.type, this.kind, this.size = 44});

  static (IconData, List<Color>) style(String name, String type, String? kind) {
    final e = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (type == 'drive' && kind == 'usb') return (Icons.usb_rounded, const [Color(0xFFFB923C), Color(0xFFEA580C)]);
    if (type == 'drive') return (Icons.storage_rounded, Brand.gradientFor(name));
    if (type == 'dir') return (Icons.folder_rounded, const [Color(0xFFFBBF24), Color(0xFFF59E0B)]);
    if (kind == 'image') return (Icons.image_rounded, const [Color(0xFF34D399), Color(0xFF10B981)]);
    if (kind == 'video') return (Icons.movie_rounded, const [Color(0xFFA78BFA), Color(0xFF7C3AED)]);
    if (['mp3', 'wav', 'm4a', 'ogg', 'flac', 'aac'].contains(e)) return (Icons.music_note_rounded, const [Color(0xFFF472B6), Color(0xFFDB2777)]);
    if (e == 'pdf') return (Icons.picture_as_pdf_rounded, const [Color(0xFFF87171), Color(0xFFDC2626)]);
    if (['zip', 'rar', '7z', 'tar', 'gz'].contains(e)) return (Icons.archive_rounded, const [Color(0xFFD6A06B), Color(0xFF92400E)]);
    if (['doc', 'docx', 'txt', 'md', 'rtf', 'odt'].contains(e)) return (Icons.description_rounded, const [Color(0xFF60A5FA), Color(0xFF2563EB)]);
    if (['xls', 'xlsx', 'csv', 'ods'].contains(e)) return (Icons.table_chart_rounded, const [Color(0xFF4ADE80), Color(0xFF16A34A)]);
    if (['ppt', 'pptx', 'key'].contains(e)) return (Icons.slideshow_rounded, const [Color(0xFFFB923C), Color(0xFFEA580C)]);
    if (['apk'].contains(e)) return (Icons.android_rounded, const [Color(0xFF86EFAC), Color(0xFF22C55E)]);
    return (Icons.insert_drive_file_rounded, const [Color(0xFF94A3B8), Color(0xFF64748B)]);
  }

  @override
  Widget build(BuildContext context) {
    final (ic, g) = style(name, type, kind);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: g, begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(ic, color: Colors.white, size: size * 0.56),
    );
  }
}

/// Small coloured progress meter.
class Meter extends StatelessWidget {
  final double percent; // 0..100
  final double height;
  final Color? color;
  const Meter(this.percent, {super.key, this.height = 8, this.color});
  @override
  Widget build(BuildContext context) {
    final p = percent.clamp(0.0, 100.0).toDouble();
    final c = color ?? (p >= 90 ? Colors.redAccent : p >= 75 ? Brand.orange : Brand.green);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: LinearProgressIndicator(value: p / 100, minHeight: height, color: c, backgroundColor: c.withOpacity(0.15)),
    );
  }
}

/// Screen-size helper for Galaxy Z Fold (cover ≈ 400 dp, inner ≈ 840 dp wide).
class Screen {
  static bool wide(BuildContext c) => MediaQuery.sizeOf(c).width >= 600;
  static bool extraWide(BuildContext c) => MediaQuery.sizeOf(c).width >= 840;
}

/// a segmented-button choice that never wraps: icon + text on one line, shrunk if the screen is narrow
ButtonSegment<T> seg1<T>(T value, String text, {IconData? icon}) => ButtonSegment<T>(
      value: value,
      label: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 18), const SizedBox(width: 6)],
          Text(text, maxLines: 1, softWrap: false),
        ]),
      ),
    );
