import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// A USB drive the phone keeps private to its own Files app (Android gives apps only /mnt/media_rw/ID, unreadable).
/// After "Allow Pi Cloud to open this drive" (Android's own screen, once per drive) it is read and written through
/// Android's document access, but every screen keeps using normal File / Directory objects: paths under /saf/<ID>/…
/// are served by [SafOverrides] (installed in main()).
const _ch = MethodChannel('picloud/bg');

bool isSaf(String p) => p.startsWith('/saf/');

class Saf {
  /// Android's "allow access" screen for the drive. Returns 'ok', 'sub' (a folder inside was picked) or null (cancelled)
  static Future<String?> ask(String uuid) async {
    final r = await _ch.invokeMethod<String>('safAsk', {'uuid': uuid});
    return r == null ? null : r == 'sub' ? 'sub' : 'ok';
  }

  // what we learned about each path (listings fill it), so the *Sync calls have an answer
  static final _known = <String, _Info>{};

  static Future<_Info?> stat(String p) async {
    final m = await _ch.invokeMethod<Map>('safStat', {'path': p});
    if (m == null) { _known.remove(p); return null; }
    return _known[p] = _Info.of(m);
  }

  static Future<List<(String, _Info)>?> list(String p) async {
    final l = await _ch.invokeMethod<List>('safList', {'path': p});
    if (l == null) return null;
    final base = p.endsWith('/') ? p.substring(0, p.length - 1) : p;
    return [
      for (final m in l.cast<Map>())
        () { final i = _Info.of(m); final c = '$base/${m['name']}'; _known[c] = i; return (c, i); }()
    ];
  }

  static Future<Uint8List> read(String p, int offset, int len) async =>
      (await _ch.invokeMethod<Uint8List>('safRead', {'path': p, 'offset': offset, 'len': len})) ?? Uint8List(0);
  static Future<bool> mkdirs(String p) async => (await _ch.invokeMethod<bool>('safMkdirs', {'path': p})) ?? false;
  static Future<bool> write(String p, List<int> b, bool append) async =>
      (await _ch.invokeMethod<bool>('safWrite', {'path': p, 'bytes': Uint8List.fromList(b), 'append': append})) ?? false;
  static Future<bool> delete(String p) async { _known.remove(p); return (await _ch.invokeMethod<bool>('safDelete', {'path': p})) ?? false; }
  static Future<bool> rename(String p, String name) async => (await _ch.invokeMethod<bool>('safRename', {'path': p, 'name': name})) ?? false;

  /// a real copy on the phone (video player, "Open with", Share need a normal file); kept until the app clears its cache
  static Future<String> realPath(String p) async {
    if (!isSaf(p)) return p;
    final d = Directory('${(await getTemporaryDirectory()).path}/saf_open');
    await d.create(recursive: true);
    final out = '${d.path}/${p.split('/').last}';
    final i = await stat(p);
    final f = File(out);
    if (await f.exists() && i != null && await f.length() == i.size) return out;
    final ok = (await _ch.invokeMethod<bool>('safCopyOut', {'path': p, 'dest': out})) ?? false;
    if (!ok) throw const FileSystemException('Could not read the file from the USB drive');
    return out;
  }
}

/// copy that also works when one side is on a private USB drive
Future<void> copyAnyFile(String src, String dst, {void Function(int done)? onProgress}) async {
  if (!isSaf(src) && !isSaf(dst)) {
    if (onProgress == null) { await File(src).copy(dst); return; }
    // in 8 MB pieces, telling how far it is (big videos)
    final i = await File(src).open(), o = await File(dst).open(mode: FileMode.write);
    try {
      var done = 0;
      while (true) {
        final b = await i.read(8 << 20);
        if (b.isEmpty) break;
        await o.writeFrom(b);
        done += b.length;
        onProgress(done);
      }
    } finally { await i.close(); await o.close(); }
    return;
  }
  if (isSaf(src) && !isSaf(dst)) {
    final ok = (await _ch.invokeMethod<bool>('safCopyOut', {'path': src, 'dest': dst})) ?? false;
    if (!ok) throw FileSystemException('Copy failed', src);
    return;
  }
  // into the drive: in pieces
  final raf = await File(src).open();
  try {
    var first = true, done = 0;
    while (true) {
      final b = await raf.read(4 << 20);
      if (b.isEmpty && !first) break;
      if (!await Saf.write(dst, b, !first)) throw FileSystemException('Could not write to the USB drive', dst);
      first = false;
      done += b.length;
      onProgress?.call(done);
      if (b.length < (4 << 20)) break;
    }
  } finally { await raf.close(); }
}

class _Info {
  final bool dir;
  final int size, mtime;
  _Info(this.dir, this.size, this.mtime);
  static _Info of(Map m) => _Info(m['dir'] == true, (m['size'] as num? ?? 0).toInt(), (m['mtime'] as num? ?? 0).toInt());
}

class _SafStat implements FileStat {
  final _Info? i;
  _SafStat(this.i);
  DateTime get _t => DateTime.fromMillisecondsSinceEpoch(i?.mtime ?? 0);
  @override DateTime get changed => _t;
  @override DateTime get modified => _t;
  @override DateTime get accessed => _t;
  @override FileSystemEntityType get type => i == null ? FileSystemEntityType.notFound : i!.dir ? FileSystemEntityType.directory : FileSystemEntityType.file;
  @override int get mode => 0x1b6;
  @override int get size => i?.size ?? -1;
  @override String modeString() => 'rw-rw-rw-';
}

String _parentOf(String p) { final i = p.lastIndexOf('/'); return i <= 0 ? '/' : p.substring(0, i); }

class SafFile implements File {
  @override final String path;
  SafFile(this.path);
  @override File get absolute => this;
  @override Uri get uri => Uri.file(path);
  @override bool get isAbsolute => true;
  @override Directory get parent => SafDirectory(_parentOf(path));
  @override Future<bool> exists() async => (await Saf.stat(path))?.dir == false;
  @override bool existsSync() => Saf._known[path]?.dir == false;
  @override Future<int> length() async { final i = await Saf.stat(path); if (i == null) throw FileSystemException('Not found', path); return i.size; }
  @override int lengthSync() => Saf._known[path]?.size ?? 0;
  @override Future<DateTime> lastModified() async => DateTime.fromMillisecondsSinceEpoch((await Saf.stat(path))?.mtime ?? 0);
  @override DateTime lastModifiedSync() => DateTime.fromMillisecondsSinceEpoch(Saf._known[path]?.mtime ?? 0);
  @override Future<FileStat> stat() async => _SafStat(await Saf.stat(path));
  @override FileStat statSync() => _SafStat(Saf._known[path]);
  @override Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async => _SafRaf(path, await length());
  @override Future<Uint8List> readAsBytes() async {
    final n = await length();
    final b = BytesBuilder(copy: false);
    for (var o = 0; o < n; o += 8 << 20) { b.add(await Saf.read(path, o, (n - o).clamp(0, 8 << 20))); }
    return b.takeBytes();
  }
  @override Future<String> readAsString({Encoding encoding = utf8}) async => encoding.decode(await readAsBytes());
  @override Stream<List<int>> openRead([int? start, int? end]) async* {
    final n = end ?? await length();
    for (var o = start ?? 0; o < n; o += 4 << 20) { yield await Saf.read(path, o, (n - o).clamp(0, 4 << 20)); }
  }
  @override Future<File> copy(String newPath) async { await copyAnyFile(path, newPath); return File(newPath); }
  @override Future<FileSystemEntity> delete({bool recursive = false}) async { await Saf.delete(path); return this; }
  @override Future<File> rename(String newPath) async {
    if (_parentOf(newPath) != _parentOf(path)) throw FileSystemException('Can only rename inside the same folder on this drive', path);
    if (!await Saf.rename(path, newPath.split('/').last)) throw FileSystemException('Rename failed', path);
    return SafFile(newPath);
  }
  @override Future<File> create({bool recursive = false, bool exclusive = false}) async { await Saf.write(path, const [], false); return this; }
  @override Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) async {
    if (!await Saf.write(path, bytes, mode == FileMode.append)) throw FileSystemException('Could not write', path);
    return this;
  }
  @override Future<File> writeAsString(String contents, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytes(encoding.encode(contents), mode: mode);
  @override IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) => IOSink(_SafConsumer(path, mode == FileMode.append));
  @override Future<File> setLastModified(DateTime time) async => this;   // the drive keeps the time it was written
  @override Future<String> resolveSymbolicLinks() async => path;
  @override Stream<FileSystemEvent> watch({int events = FileSystemEvent.all, bool recursive = false}) => const Stream.empty();
  @override dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Not available on this USB drive');
  @override String toString() => "File: '$path'";
}

class _SafConsumer implements StreamConsumer<List<int>> {
  final String path;
  bool append;
  _SafConsumer(this.path, this.append);
  @override
  Future addStream(Stream<List<int>> s) async {
    final b = BytesBuilder(copy: false);
    Future<void> flush() async {
      if (b.isEmpty && append) return;
      if (!await Saf.write(path, b.takeBytes(), append)) throw FileSystemException('Could not write to the USB drive', path);
      append = true;
    }
    await for (final c in s) { b.add(c); if (b.length >= 4 << 20) await flush(); }
    await flush();
  }
  @override Future close() async {}
}

class _SafRaf implements RandomAccessFile {
  @override final String path;
  final int _len;
  int _pos = 0;
  _SafRaf(this.path, this._len);
  @override Future<int> position() async => _pos;
  @override Future<RandomAccessFile> setPosition(int position) async { _pos = position; return this; }
  @override Future<int> length() async => _len;
  @override Future<Uint8List> read(int count) async {
    final n = (_len - _pos).clamp(0, count);
    if (n == 0) return Uint8List(0);
    final b = await Saf.read(path, _pos, n);
    _pos += b.length;
    return b;
  }
  @override Future<void> close() async {}
  @override dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Not available on this USB drive');
}

class SafDirectory implements Directory {
  @override final String path;
  SafDirectory(String p) : path = p.length > 1 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  @override Directory get absolute => this;
  @override Uri get uri => Uri.directory(path);
  @override bool get isAbsolute => true;
  @override Directory get parent => SafDirectory(_parentOf(path));
  bool get _isRoot => path.split('/').where((x) => x.isNotEmpty).length <= 2;   // /saf/<ID>
  @override Future<bool> exists() async => _isRoot ? (await Saf.list(path)) != null : (await Saf.stat(path))?.dir == true;
  @override bool existsSync() => _isRoot || Saf._known[path]?.dir == true;
  @override Future<FileStat> stat() async => _SafStat(_isRoot ? _Info(true, 0, 0) : await Saf.stat(path));
  @override FileStat statSync() => _SafStat(_isRoot ? _Info(true, 0, 0) : Saf._known[path]);
  @override Future<Directory> create({bool recursive = false}) async {
    if (!await Saf.mkdirs(path)) throw FileSystemException('Could not create the folder', path);
    Saf._known[path] = _Info(true, 0, 0);
    return this;
  }
  @override Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) async* {
    final l = await Saf.list(path);
    if (l == null) throw FileSystemException('Can not read this folder', path);
    for (final (p, i) in l) {
      if (i.dir) {
        yield SafDirectory(p);
        if (recursive) yield* SafDirectory(p).list(recursive: true).handleError((_) {});
      } else {
        yield SafFile(p);
      }
    }
  }
  @override Future<FileSystemEntity> delete({bool recursive = false}) async { await Saf.delete(path); return this; }
  @override Future<Directory> rename(String newPath) async {
    if (!await Saf.rename(path, newPath.split('/').last)) throw FileSystemException('Rename failed', path);
    return SafDirectory(newPath);
  }
  @override Future<String> resolveSymbolicLinks() async => path;
  @override Stream<FileSystemEvent> watch({int events = FileSystemEvent.all, bool recursive = false}) => const Stream.empty();
  @override dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Not available on this USB drive');
  @override String toString() => "Directory: '$path'";
}

/// File('/saf/…') and Directory('/saf/…') anywhere in the app → the classes above
class SafOverrides extends IOOverrides {
  @override
  File createFile(String path) => isSaf(path) ? SafFile(path) : super.createFile(path);
  @override
  Directory createDirectory(String path) => isSaf(path) ? SafDirectory(path) : super.createDirectory(path);
  @override
  Future<FileStat> stat(String path) => isSaf(path) ? SafFile(path).stat() : super.stat(path);
  @override
  FileStat statSync(String path) => isSaf(path) ? SafFile(path).statSync() : super.statSync(path);
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) async {
    if (!isSaf(path)) return super.fseGetType(path, followLinks);
    if (path.split('/').where((x) => x.isNotEmpty).length <= 2) return FileSystemEntityType.directory;
    final i = await Saf.stat(path);
    return i == null ? FileSystemEntityType.notFound : i.dir ? FileSystemEntityType.directory : FileSystemEntityType.file;
  }
  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    if (!isSaf(path)) return super.fseGetTypeSync(path, followLinks);
    if (path.split('/').where((x) => x.isNotEmpty).length <= 2) return FileSystemEntityType.directory;
    final i = Saf._known[path];
    return i == null ? FileSystemEntityType.notFound : i.dir ? FileSystemEntityType.directory : FileSystemEntityType.file;
  }
}

/// a photo from a private USB drive (Image.file reads the path natively, which Android refuses there)
class SafImage extends StatelessWidget {
  final String path;
  final BoxFit fit;
  final int? cacheWidth;
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;
  const SafImage(this.path, {super.key, this.fit = BoxFit.contain, this.cacheWidth, this.errorBuilder});
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
        future: SafFile(path).readAsBytes(),
        builder: (c, s) => s.hasData
            ? Image.memory(s.data!, fit: fit, cacheWidth: cacheWidth, errorBuilder: errorBuilder)
            : s.hasError
                ? (errorBuilder?.call(c, s.error!, null) ?? const Icon(Icons.broken_image_rounded))
                : const Center(child: CircularProgressIndicator()),
      );
}

/// small preview from Android's thumbnailer (works for private USB drives too)
class SafThumb extends StatelessWidget {
  final String path;
  final double size;
  const SafThumb(this.path, {super.key, this.size = 120});
  static final _cache = <String, Future<Uint8List?>>{};
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: _cache.putIfAbsent(path, () => _ch.invokeMethod<Uint8List>('thumb', {'path': path, 'size': 240})),
        builder: (_, s) => s.data != null
            ? Image.memory(s.data!, fit: BoxFit.cover, width: size, height: size, gaplessPlayback: true)
            : const Icon(Icons.image_rounded),
      );
}

/// ImageProvider for a photo on a private USB drive (FileImage reads the path natively, which Android refuses there)
class SafFileImage extends ImageProvider<SafFileImage> {
  final String path;
  const SafFileImage(this.path);
  @override
  Future<SafFileImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(SafFileImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1.0,
        debugLabel: path,
      );
  Future<ui.Codec> _load(ImageDecoderCallback decode) async => decode(await ui.ImmutableBuffer.fromUint8List(await SafFile(path).readAsBytes()));
  @override
  bool operator ==(Object other) => other is SafFileImage && other.path == path;
  @override
  int get hashCode => path.hashCode;
}

/// FileImage, or SafFileImage for /saf/… paths
ImageProvider anyFileImage(String path) => isSaf(path) ? SafFileImage(path) : FileImage(File(path));
