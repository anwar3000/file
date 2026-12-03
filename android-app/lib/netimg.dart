import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// At most 6 connections to the server at a time.
class LimitedHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..maxConnectionsPerHost = 6..idleTimeout = const Duration(seconds: 20);
}

/// Previews kept on the phone, like the gallery app does:
/// - stored on disk under a key WITHOUT the hourly signature and WITHOUT the server address,
///   so they survive app restarts and are shared between home Wi-Fi and the internet address
/// - loaded newest-request-first: when you fling through the timeline, what you stop on loads first,
///   and photos you scrolled past (no longer on screen) are skipped
/// - "server busy" (503) is retried quietly inside the loader, no flicker
class ThumbCache {
  static Future<Directory>? _dir;
  static const _maxBytes = 600 * 1024 * 1024; // trimmed back to ~450 MB, oldest first
  static final _http = HttpClient()
    ..maxConnectionsPerHost = 6
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30);

  static Future<Directory> dir() => _dir ??= () async {
        final d = Directory('${(await getTemporaryDirectory()).path}/thumbs');
        await d.create(recursive: true);
        unawaited(_trim(d));
        return d;
      }();

  /// Stable name for a preview URL: drop host, signature, expiry and retry counters.
  static String keyOf(String url) {
    final u = Uri.parse(url);
    final q = Map.of(u.queryParameters)..removeWhere((k, _) => k == 'e' || k == 's' || k == 'r');
    final keys = q.keys.toList()..sort();
    return '${u.path.split('/').last}?${keys.map((k) => '$k=${q[k]}').join('&')}';
  }

  static Future<void> _trim(Directory d) async {
    try {
      final files = <(File, FileStat)>[];
      var total = 0;
      await for (final e in d.list()) {
        if (e is File) {
          final st = await e.stat();
          files.add((e, st));
          total += st.size;
        }
      }
      if (total < _maxBytes) return;
      files.sort((a, b) => a.$2.accessed.compareTo(b.$2.accessed));
      for (final f in files) {
        if (total < _maxBytes * 3 ~/ 4) break;
        total -= f.$2.size;
        try { await f.$1.delete(); } catch (_) {}
      }
    } catch (_) {}
  }

  // ----- newest-first loading queue -----
  static int _running = 0;
  static const _parallel = 6;
  static final _waiting = Queue<Completer<void>>();
  static Future<void> _slot() async {
    if (_running < _parallel) { _running++; return; }
    final c = Completer<void>();
    _waiting.addLast(c);
    await c.future; // the slot is handed over directly by _free()
  }
  static void _free() {
    if (_waiting.isNotEmpty) { _waiting.removeLast().complete(); } else { _running--; }
  }

  /// Keys of previews currently on screen (a counter per key: the same photo can be shown twice)
  static final Map<String, int> _wanted = {};
  static void want(String k) => _wanted[k] = (_wanted[k] ?? 0) + 1;
  static void unwant(String k) {
    final n = (_wanted[k] ?? 1) - 1;
    n <= 0 ? _wanted.remove(k) : _wanted[k] = n;
  }

  static Future<Uint8List> load(String url, String key) async {
    final d = await dir();
    final f = File('${d.path}/${sha1.convert(utf8.encode(key))}.jpg');
    if (await f.exists()) {
      try {
        final b = await f.readAsBytes();
        if (b.isNotEmpty) return b;
      } catch (_) {}
    }
    await _slot();
    try {
      // scrolled away while waiting? don't spend bandwidth on it (it loads again if you come back)
      if (!_wanted.containsKey(key)) throw const _Skipped();
      for (var attempt = 0;; attempt++) {
        final req = await _http.getUrl(Uri.parse(url));
        final res = await req.close().timeout(const Duration(seconds: 40));
        if (res.statusCode == 200) {
          final b = await consolidateHttpClientResponseBytes(res);
          if (b.isEmpty) throw const _NoPreview();
          final tmp = File('${f.path}.part');
          await tmp.writeAsBytes(b, flush: false);
          await tmp.rename(f.path);
          return b;
        }
        await res.drain<void>();
        if (res.statusCode == 204) throw const _NoPreview(); // the server can't make one (unknown format)
        if (res.statusCode == 503 && attempt < 12) {
          final ra = int.tryParse(res.headers.value('retry-after') ?? '') ?? 2;
          await Future.delayed(Duration(seconds: ra.clamp(1, 6)));
          if (!_wanted.containsKey(key)) throw const _Skipped();
          continue;
        }
        throw HttpException('HTTP ${res.statusCode}');
      }
    } finally {
      _free();
    }
  }
}

class _Skipped implements Exception { const _Skipped(); }
class _NoPreview implements Exception { const _NoPreview(); }

/// ImageProvider backed by [ThumbCache]. Equal when the stable key is equal, so Flutter's memory
/// cache keeps working even when the signed URL changes every hour.
class CloudImageProvider extends ImageProvider<CloudImageProvider> {
  final String url;
  final String key;
  CloudImageProvider(this.url) : key = ThumbCache.keyOf(url);

  @override
  Future<CloudImageProvider> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(CloudImageProvider key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode), informationCollector: () => [DiagnosticsProperty('url', url)]);

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final bytes = await ThumbCache.load(url, key);
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    final frame = await codec.getNextFrame();
    return ImageInfo(image: frame.image);
  }

  @override
  bool operator ==(Object other) => other is CloudImageProvider && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

/// Photo / video preview from the server: kept on the phone, fades in softly, never flickers.
/// (Name kept from the earlier version so every screen uses it.)
class RetryImage extends StatefulWidget {
  final String url;
  final BoxFit fit;
  final double? width, height;
  final int? cacheWidth;
  final Widget Function() fallback;
  const RetryImage(this.url, {super.key, this.fit = BoxFit.cover, this.width, this.height, this.cacheWidth, required this.fallback, int tries = 6});
  @override
  State<RetryImage> createState() => _RetryImageState();
}

class _RetryImageState extends State<RetryImage> {
  late CloudImageProvider _p = CloudImageProvider(widget.url);
  int _retry = 0; // after "skipped" (scrolled away and back) — make a fresh attempt
  Timer? _t;

  @override
  void initState() {
    super.initState();
    ThumbCache.want(_p.key);
  }

  @override
  void didUpdateWidget(RetryImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      final n = CloudImageProvider(widget.url);
      if (n.key != _p.key) {
        ThumbCache.unwant(_p.key);
        ThumbCache.want(n.key);
      }
      _p = n;
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    ThumbCache.unwant(_p.key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surfaceContainerHighest;
    ImageProvider img = _p;
    if (widget.cacheWidth != null) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      img = ResizeImage(_p, width: (widget.cacheWidth! * (dpr > 2 ? 1.3 : 1)).round(), policy: ResizeImagePolicy.fit);
    }
    return Image(
      key: ValueKey('${_p.key}#$_retry'),
      image: img,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder: (_, child, frame, sync) {
        if (sync) return child; // already in memory: show at once, no animation
        return ColoredBox(
          color: frame == null ? bg : Colors.transparent,
          child: AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 160), curve: Curves.easeOut, child: child),
        );
      },
      errorBuilder: (_, e, __) {
        if (e is! _NoPreview && _retry < 4 && (_t == null || !_t!.isActive)) {
          _t = Timer(Duration(seconds: e is _Skipped ? 0 : 3 * (_retry + 1)), () { if (mounted) setState(() => _retry++); });
        }
        return e is _Skipped ? ColoredBox(color: bg, child: SizedBox(width: widget.width, height: widget.height)) : widget.fallback();
      },
    );
  }
}
