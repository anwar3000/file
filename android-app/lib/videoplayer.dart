import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'theme.dart';

/// Plays a video inside Pi Cloud (streamed, seeks without downloading the whole file).
class VideoScreen extends StatefulWidget {
  final String url, title;
  final File? file; // a video on the phone / a USB drive (offline)
  const VideoScreen({super.key, required this.url, required this.title, this.file});

  static Future<void> open(BuildContext context, String url, String title) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => VideoScreen(url: url, title: title)));
  static Future<void> openFile(BuildContext context, File f) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => VideoScreen(url: '', title: f.path.split('/').last, file: f)));

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  late final VideoPlayerController c =
      widget.file != null ? VideoPlayerController.file(widget.file!) : VideoPlayerController.networkUrl(Uri.parse(widget.url));
  bool ready = false, controls = true, landscape = false;
  String? error;
  Timer? hide;
  double speed = 1;

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    c.addListener(_tick);
    c.initialize().then((_) {
      if (!mounted) return;
      setState(() => ready = true);
      c.play();
      _autoHide();
    }).catchError((e) {
      if (mounted) setState(() => error = '$e');
    });
  }

  void _tick() {
    if (!mounted) return;
    if (c.value.hasError && error == null) setState(() => error = c.value.errorDescription ?? 'Cannot play this video');
    setState(() {});
  }

  @override
  void dispose() {
    hide?.cancel();
    c.removeListener(_tick);
    c.dispose();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations([]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _autoHide() {
    hide?.cancel();
    hide = Timer(const Duration(seconds: 3), () { if (mounted && c.value.isPlaying) setState(() => controls = false); });
  }

  void _toggleControls() {
    setState(() => controls = !controls);
    if (controls) _autoHide();
  }

  void _seekBy(int s) {
    final d = c.value.duration, p = c.value.position + Duration(seconds: s);
    c.seekTo(p < Duration.zero ? Duration.zero : (p > d ? d : p));
    _autoHide();
  }

  Future<void> _rotate() async {
    landscape = !landscape;
    await SystemChrome.setPreferredOrientations(landscape
        ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : [DeviceOrientation.portraitUp]);
    await SystemChrome.setEnabledSystemUIMode(landscape ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    setState(() {});
  }

  String _t(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    final v = c.value;
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleControls,
        onDoubleTapDown: (d) => _seekBy(d.localPosition.dx < MediaQuery.sizeOf(context).width / 2 ? -10 : 10),
        onDoubleTap: () {},
        child: Stack(fit: StackFit.expand, children: [
          Center(
            child: error != null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.error_outline_rounded, color: Colors.white54, size: 56),
                      const SizedBox(height: 10),
                      const Text('This video format cannot be played inside the app.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white)),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.navy),
                        onPressed: () => launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication),
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: const Text('Open in another player (VLC…)'),
                      ),
                    ]),
                  )
                : !ready
                    ? const CircularProgressIndicator(color: Colors.white)
                    : AspectRatio(aspectRatio: v.aspectRatio == 0 ? 16 / 9 : v.aspectRatio, child: VideoPlayer(c)),
          ),
          if (ready && v.isBuffering) const Center(child: CircularProgressIndicator(color: Colors.white54)),
          // controls overlay
          AnimatedOpacity(
            opacity: controls || error != null || !ready ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: IgnorePointer(
              ignoring: !(controls || error != null || !ready),
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                      colors: [Colors.black54, Colors.transparent, Colors.transparent, Colors.black87], stops: [0, .2, .7, 1]),
                ),
                child: SafeArea(
                  child: Column(children: [
                    Row(children: [
                      const BackButton(color: Colors.white),
                      Expanded(child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 15))),
                      PopupMenuButton<double>(
                        tooltip: 'Speed',
                        icon: Text('${speed}x', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        onSelected: (s) { setState(() => speed = s); c.setPlaybackSpeed(s); },
                        itemBuilder: (_) => [for (final s in [0.5, 1.0, 1.25, 1.5, 2.0]) PopupMenuItem(value: s, child: Text('${s}x'))],
                      ),
                      IconButton(
                        tooltip: 'Open in another app',
                        icon: const Icon(Icons.open_in_new_rounded, color: Colors.white),
                        onPressed: () { c.pause(); launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication); },
                      ),
                    ]),
                    const Spacer(),
                    if (ready && error == null)
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        IconButton(iconSize: 40, color: Colors.white, icon: const Icon(Icons.replay_10_rounded), onPressed: () => _seekBy(-10)),
                        const SizedBox(width: 24),
                        IconButton(
                          iconSize: 64,
                          color: Colors.white,
                          icon: Icon(v.isPlaying ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded),
                          onPressed: () { v.isPlaying ? c.pause() : c.play(); _autoHide(); },
                        ),
                        const SizedBox(width: 24),
                        IconButton(iconSize: 40, color: Colors.white, icon: const Icon(Icons.forward_10_rounded), onPressed: () => _seekBy(10)),
                      ]),
                    const Spacer(),
                    if (ready && error == null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                        child: Row(children: [
                          Text(_t(v.position), style: const TextStyle(color: Colors.white, fontSize: 12)),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: VideoProgressIndicator(c, allowScrubbing: true, padding: const EdgeInsets.symmetric(vertical: 12),
                                  colors: const VideoProgressColors(playedColor: Brand.gold, bufferedColor: Colors.white38, backgroundColor: Colors.white12)),
                            ),
                          ),
                          Text(_t(v.duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
                          IconButton(
                            tooltip: landscape ? 'Portrait' : 'Full screen',
                            icon: Icon(landscape ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded, color: Colors.white),
                            onPressed: _rotate,
                          ),
                        ]),
                      ),
                  ]),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
