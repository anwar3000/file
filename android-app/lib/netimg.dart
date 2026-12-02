import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

/// At most 6 connections to the server at a time (a 1 GB Pi can't serve 50 photo previews at once).
class LimitedHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..maxConnectionsPerHost = 6..idleTimeout = const Duration(seconds: 20);
}

/// Network image that quietly retries when the server says "busy, try again" (it makes previews one by one).
class RetryImage extends StatefulWidget {
  final String url;
  final BoxFit fit;
  final double? width, height;
  final int? cacheWidth;
  final Widget Function() fallback;
  final int tries;
  const RetryImage(this.url, {super.key, this.fit = BoxFit.cover, this.width, this.height, this.cacheWidth, required this.fallback, this.tries = 6});
  @override
  State<RetryImage> createState() => _RetryImageState();
}

class _RetryImageState extends State<RetryImage> {
  int attempt = 0;
  Timer? _t;

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final u = attempt == 0 ? widget.url : '${widget.url}&r=$attempt';
    return Image.network(
      u,
      key: ValueKey(u),
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) {
        if (attempt < widget.tries && (_t == null || !_t!.isActive)) {
          // back off: 3, 6, 9 … seconds
          _t = Timer(Duration(seconds: 3 * (attempt + 1)), () { if (mounted) setState(() => attempt++); });
        }
        return widget.fallback();
      },
    );
  }
}
