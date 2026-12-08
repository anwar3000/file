import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class ApiError implements Exception {
  final String message;
  final int status;
  final Map<String, dynamic> data;
  ApiError(this.message, this.status, [this.data = const {}]);
  @override
  String toString() => message;
}

class CloudItem {
  final String name, path, type;
  final int size, mtime;
  /// photos: when it was shot (camera / video date); else the file time
  final int taken;
  /// photos: the phone / camera that took it
  final String? device;
  final String? kind, thumb;
  final int free, total;
  final bool backup, ok, sd;
  final String? mount;
  final String? deviceId, deviceName; // USB disks on the server: parts of the same physical device share deviceId
  CloudItem.fromJson(Map<String, dynamic> j)
      : deviceId = j['device'] is Map ? '${j['device']['id']}' : null,
        deviceName = j['device'] is Map ? '${j['device']['name'] ?? ''}' : null,
        free = ((j['free'] ?? 0) as num).toInt(),
        total = ((j['total'] ?? 0) as num).toInt(),
        backup = j['backup'] == true,
        ok = j['ok'] != false,
        sd = j['sd'] == true,
        mount = j['mount'],
        name = j['name'],
        path = j['path'],
        type = j['type'],
        size = ((j['size'] ?? 0) as num).toInt(),
        mtime = ((j['mtime'] ?? 0) as num).toInt(),
        taken = ((j['taken'] ?? j['mtime'] ?? 0) as num).toInt(),
        device = j['device'] is String ? j['device'] as String : null,
        kind = j['kind'],
        thumb = j['thumb'];
  bool get isDir => type != 'file';
  bool get isDrive => type == 'drive';
}

/// Talks to the Pi Cloud server (api.php) on the Raspberry Pi.
class Api {
  static final Api I = Api._();
  Api._();

  final http.Client _client = http.Client();
  String server = ''; // e.g. https://cloud.thepetals.cc (through Cloudflare)
  // Home network: talk to the server directly (e.g. http://192.168.10.250:4045) — faster, no Cloudflare
  String localServer = '';
  final ValueNotifier<bool> onLocal = ValueNotifier(false); // home address answers right now
  /// Connection choice: 'auto' (home when reachable, else cloud), 'local' (always home), 'cloud' (always Cloudflare)
  final ValueNotifier<String> mode = ValueNotifier('auto');
  bool get usingLocal => localServer.isNotEmpty && (mode.value == 'local' || (mode.value == 'auto' && onLocal.value));
  Listenable get connection => Listenable.merge([onLocal, mode]);
  String get base => usingLocal ? localServer : server;

  Future<void> setMode(String m) async {
    mode.value = m;
    final p = await SharedPreferences.getInstance();
    await p.setString('connmode', m);
    if (m != 'cloud') await detectLocal();
  }

  /// Checks if the home address answers (call on start, resume and Wi-Fi changes).
  Future<bool> detectLocal() async {
    if (localServer.isEmpty) return onLocal.value = false;
    try {
      final r = await _client.get(Uri.parse('$localServer/api.php?action=info')).timeout(const Duration(milliseconds: 1500));
      onLocal.value = r.statusCode == 200 && r.body.contains('Pi Cloud');
    } catch (_) {
      onLocal.value = false;
    }
    return onLocal.value;
  }

  Future<void> setLocalServer(String v) async {
    v = v.trim().replaceAll(RegExp(r'/+$'), '');
    if (v.isNotEmpty && !v.startsWith('http')) v = 'http://$v';
    localServer = v;
    final p = await SharedPreferences.getInstance();
    await p.setString('local', v);
    await detectLocal();
  }
  /// internet address (Cloudflare), e.g. https://file.thepetals.cc — same login keeps working
  Future<void> setServer(String v) async {
    v = v.trim().replaceAll(RegExp(r'/+$'), '');
    if (v.isEmpty) return;
    if (!v.startsWith('http')) v = 'https://$v';
    server = v;
    await _save();
    await detectLocal();
  }
  String token = '';
  String user = '';
  bool admin = false;
  int chunk = 10 * 1024 * 1024;

  Future<bool> restore() async {
    final p = await SharedPreferences.getInstance();
    server = p.getString('server') ?? '';
    token = p.getString('token') ?? '';
    user = p.getString('user') ?? '';
    localServer = p.getString('local') ?? '';
    mode.value = p.getString('connmode') ?? 'auto';
    return server.isNotEmpty && token.isNotEmpty;
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('server', server);
    await p.setString('token', token);
    await p.setString('user', user);
  }

  Future<void> logout() async {
    token = '';
    final p = await SharedPreferences.getInstance();
    await p.remove('token');
  }

  String url(String rel) => '$base/$rel';
  /// links for other people: always the internet address (the home address only works at home)
  String publicUrl(String rel) => '${server.isNotEmpty ? server : base}/$rel';
  Uri _u(String action, [Map<String, String>? q]) =>
      Uri.parse('$base/api.php').replace(queryParameters: {'action': action, ...?q});
  Map<String, String> get _h => {if (token.isNotEmpty) 'Authorization': 'Bearer $token'};

  /// Set while the server can't be reached (shown as a red banner); null when all is fine.
  final ValueNotifier<String?> offline = ValueNotifier(null);
  void _ok() { if (offline.value != null) offline.value = null; }

  Future<Map<String, dynamic>> _handle(http.Response r) async {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(r.body) as Map<String, dynamic>;
    } catch (_) {
      j = {'error': 'Server error (${r.statusCode})'};
    }
    if (r.statusCode == 524) {
      // Cloudflare stops waiting after 100 s, but the server keeps working (big copy / move)
      throw ApiError('Still working on the server — it continues in the background. Pull down to refresh in a while.', 524, j);
    }
    if (r.statusCode >= 520 && r.statusCode <= 530) {
      // Cloudflare can't reach the server: try the home address in case we're at home
      if (!usingLocal && localServer.isNotEmpty) detectLocal();
      offline.value = 'Server offline — Cloudflare can\'t reach it (error ${r.statusCode})';
      throw ApiError('Can\'t reach the server through Cloudflare (${r.statusCode}). The Pi or its tunnel is offline — '
          'it usually comes back by itself in a minute. At home it works through the home address.', r.statusCode, j);
    }
    if (r.statusCode == 502 || r.statusCode == 503 && j['error'] == null || r.statusCode == 504) {
      offline.value = 'Server not responding (error ${r.statusCode})';
    } else {
      _ok(); // the server answered
    }
    if (r.statusCode >= 400) throw ApiError(j['error']?.toString() ?? 'Error ${r.statusCode}', r.statusCode, j);
    return j;
  }

  /// speed test: MB/s from the server (download) and to it (upload)
  Future<double> speedDown(int mb) async {
    final sw = Stopwatch()..start();
    final r = await _client.get(_u('speedtest', {'mb': '$mb'}), headers: _h).timeout(const Duration(minutes: 3));
    if (r.statusCode >= 400) throw ApiError('Speed test failed (${r.statusCode})', r.statusCode, const {});
    return r.bodyBytes.length / 1048576 / (sw.elapsedMilliseconds / 1000);
  }
  Future<double> speedUp(int mb) async {
    final body = Uint8List(mb * 1048576);
    final sw = Stopwatch()..start();
    final r = await _client.post(_u('speedtest'), headers: {..._h, 'Content-Type': 'application/octet-stream'}, body: body).timeout(const Duration(minutes: 3));
    if (r.statusCode >= 400) throw ApiError('Speed test failed (${r.statusCode})', r.statusCode, const {});
    return mb / (sw.elapsedMilliseconds / 1000);
  }

  /// plain-text answer (e.g. name_sizes: one line per file)
  Future<String> getText(String action, [Map<String, String>? q, Duration timeout = const Duration(minutes: 5)]) async {
    final r = await _client.get(_u(action, q), headers: _h).timeout(timeout);
    if (r.statusCode >= 400) { await _handle(r); }
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  }

  /// GET with automatic retries for flaky mobile connections.
  Future<Map<String, dynamic>> get(String action, [Map<String, String>? q, Duration timeout = const Duration(seconds: 30)]) => _retry(() async {
        final r = await _client.get(_u(action, q), headers: _h).timeout(timeout);
        return _handle(r);
      });

  // Long jobs (copy / move) are never retried automatically: a retry would start the job a second time.
  Future<Map<String, dynamic>> post(String action, Map<String, dynamic> body, [Duration timeout = const Duration(seconds: 60)]) => _retry(tries: timeout > const Duration(seconds: 60) ? 1 : 3, () async {
        final r = await _client
            .post(_u(action), headers: {..._h, 'Content-Type': 'application/json'}, body: jsonEncode(body))
            .timeout(timeout);
        return _handle(r);
      });

  Future<T> _retry<T>(Future<T> Function() fn, {int tries = 3}) async {
    for (var i = 0;; i++) {
      try {
        return await fn();
      } on ApiError {
        rethrow;
      } catch (e) {
        // Left home? fall back to the internet address straight away
        if (mode.value == 'auto' && onLocal.value) { onLocal.value = false; i--; continue; }
        if (i + 1 >= tries) {
          offline.value = 'No connection to the server';
          final why = '$e'.contains('Failed host lookup') ? ' (the address ${Uri.parse(base).host} was not found — check its spelling or the phone\'s DNS)'
              : '$e'.contains('Connection refused') ? ' (${Uri.parse(base).host} refused the connection — is Pi Cloud running?)'
              : '$e'.contains('TimeoutException') || '$e'.contains('timed out') ? ' (no answer from ${Uri.parse(base).host})' : '';
          throw ApiError('Cannot reach server$why.', 0);
        }
        await Future.delayed(Duration(seconds: 1 << i));
      }
    }
  }

  Future<void> login(String srv, String u, String p) async {
    server = srv.trim().replaceAll(RegExp(r'/+$'), '');
    if (!server.startsWith('http')) server = 'https://$server';
    // signing in resets the connection to Auto: an old "Home only" choice must not block the internet address
    if (mode.value != 'auto') await setMode('auto');
    Map<String, dynamic> j;
    try {
      j = await post('login', {'user': u, 'pass': p});
    } on ApiError catch (e) {
      // home address failed but we may be away (or it changed): try the internet address directly
      if (e.status != 0 || !usingLocal) rethrow;
      onLocal.value = false;
      j = await post('login', {'user': u, 'pass': p});
    }
    token = j['token'];
    user = j['user'];
    admin = j['admin'] == true;
    chunk = ((j['chunk'] ?? chunk) as num).toInt();
    await _save();
  }

  List<CloudItem> drives = [];

  Future<Map<String, dynamic>> me() async {
    final j = await get('me');
    chunk = ((j['chunk'] ?? chunk) as num).toInt();
    drives = ((j['drives'] ?? []) as List).map((e) => CloudItem.fromJson(e)).toList();
    admin = j['admin'] == true;
    return j;
  }

  Future<List<CloudItem>> list(String path) async {
    final j = await get('list', {'path': path});
    return (j['items'] as List).map((e) => CloudItem.fromJson(e)).toList();
  }

  Future<List<CloudItem>> search(String path, String q) async {
    final j = await get('search', {'path': path, 'q': q});
    return (j['items'] as List).map((e) => CloudItem.fromJson(e)).toList();
  }

  Future<void> mkdir(String path, String name) => post('mkdir', {'path': path, 'name': name});
  Future<void> rename(String path, String name) => post('rename', {'path': path, 'name': name});
  Future<void> delete(List<String> paths) => post('delete', {'paths': paths});
  Future<void> move(List<String> paths, String dest) => post('move', {'paths': paths, 'dest': dest}, const Duration(hours: 3));
  Future<void> copy(List<String> paths, String dest) => post('copy', {'paths': paths, 'dest': dest}, const Duration(hours: 3));

  Future<String> shareLink(String path) async {
    final j = await post('share_create', {'path': path});
    return publicUrl('${j['url']}');
  }

  Future<String> downloadUrl(String path) async {
    final j = await get('link', {'path': path});
    return url(j['url']);
  }

  // ----- server dashboard / admin -----
  Future<Map<String, dynamic>> status() => get('status');
  Future<Map<String, dynamic>> fsBrowse(String path) => get('fs_browse', {'path': path});
  Future<void> driveSave(Map<String, dynamic> d) => post('drive_save', d);
  Future<void> driveDelete(String name) => post('drive_delete', {'name': name});
  Future<List<Map<String, dynamic>>> users() async =>
      ((await get('users_list'))['users'] as List).cast<Map<String, dynamic>>();
  Future<void> userSave(Map<String, dynamic> u) => post('user_save', u);
  Future<void> userDelete(String name) => post('user_delete', {'name': name});

  // ----- TV -----
  Future<Map<String, dynamic>> tvList() => get('tv_list');
  Future<Map<String, dynamic>> tvAdd(List<String> paths) => post('tv_add', {'paths': paths});
  Future<void> tvRemove(List<String> paths) => post('tv_remove', {'paths': paths});
  Future<void> tvPin(String pin) => post('tv_pin', {'pin': pin});

  Future<Set<String>> existing(String path, List<Map<String, dynamic>> files) async {
    final j = await post('exists', {'path': path, 'files': files});
    return (j['exists'] as List).map((e) => e.toString()).toSet();
  }

  /// Resumable chunked upload. Survives network drops: asks the server how much it
  /// already has and continues from there. Returns the saved file name.
  Future<String> upload(
    File file,
    String folder, {
    String? name,
    String? id,
    bool skipDuplicate = false,
    bool replace = false, // changed file: replace the server copy (old one kept 30 days in .picloud-versions)
    int? mtime,
    String? album, // also put it into this Pi Cloud album (made if missing)
    void Function(int sent, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final size = await file.length();
    final fname = name ?? file.uri.pathSegments.last;
    final uploadId = (id ?? hashId('$folder|$fname|$size')).replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    int offset = 0;
    try {
      offset = (((await get('upload_status', {'id': uploadId}))['received'] ?? 0) as num).toInt();
    } catch (_) {}
    if (offset > size) offset = 0;
    final raf = await file.open();
    int fails = 0;
    try {
      while (true) {
        if (cancelled?.call() == true) throw ApiError('Cancelled', -1);
        final len = min(usingLocal ? 16 * 1024 * 1024 : min(chunk, 10 * 1024 * 1024), size - offset); // big pieces at home, small via Cloudflare
        await raf.setPosition(offset);
        final bytes = await raf.read(len);
        final req = http.MultipartRequest('POST', _u('upload'))
          ..headers.addAll(_h)
          ..fields.addAll({
            'path': folder,
            'name': fname,
            'id': uploadId,
            'offset': '$offset',
            'size': '$size',
            'mkdirs': '1',
            if (replace) 'dup': 'replace' else if (skipDuplicate) 'dup': 'skip',
            if (mtime != null) 'mtime': '$mtime',
            if (album != null && album.isNotEmpty) 'album': album,
          })
          ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'chunk'));
        try {
          final res = await http.Response.fromStream(
              await _client.send(req).timeout(const Duration(minutes: 3)));
          final j = await _handle(res);
          fails = 0;
          if (j['done'] == true) {
            onProgress?.call(size, size);
            return j['name']?.toString() ?? fname;
          }
          offset = (j['received'] as num).toInt();
          onProgress?.call(offset, size);
        } on ApiError catch (e) {
          if (e.status == 409 && e.data['received'] is num) {
            offset = (e.data['received'] as num).toInt();
            continue;
          }
          if (e.status == 401 || e.status == 404 || e.status == 400) rethrow;
          if (++fails > 6) rethrow;
          await Future.delayed(Duration(seconds: min(30, 1 << fails)));
        } catch (e) {
          // network drop / timeout: back off and resume (switch to the internet address if we left home)
          if (mode.value == 'auto' && onLocal.value) { onLocal.value = false; continue; }
          if (++fails > 6) throw ApiError('Upload interrupted. It will resume next time.', 0);
          await Future.delayed(Duration(seconds: min(30, 1 << fails)));
        }
      }
    } finally {
      await raf.close();
    }
  }

  /// Streams a file to disk with progress.
  Future<File> download(String path, File dest, {void Function(int got, int total)? onProgress}) async {
    final u = await downloadUrl(path);
    final res = await _client.send(http.Request('GET', Uri.parse(u)));
    if (res.statusCode != 200) throw ApiError('Download failed (${res.statusCode})', res.statusCode);
    final total = res.contentLength ?? 0;
    final tmp = File('${dest.path}.part');
    final sink = tmp.openWrite();
    int got = 0;
    await for (final c in res.stream) {
      sink.add(c);
      got += c.length;
      onProgress?.call(got, total);
    }
    await sink.close();
    if (await dest.exists()) await dest.delete();
    return tmp.rename(dest.path);
  }

  static String hashId(String s) {
    var h1 = 0x811c9dc5, h2 = 0;
    for (final c in s.codeUnits) {
      h1 = ((h1 ^ c) * 16777619) & 0xffffffff;
      h2 = (h2 * 31 + c) & 0x7fffffff;
    }
    return 'a${h1.toRadixString(36)}${h2.toRadixString(36)}';
  }
}

/// what temperature is normal for the server's processor (the server tells: Ryzen 5000 laptop / mini-PC chips → 95 °C limit)
Map<String, num> tLim = {'max': 95, 'warm': 75, 'hot': 90};
void setTLim(dynamic m) { if (m is Map && m['max'] is num) tLim = {'max': m['max'], 'warm': m['warm'] ?? 75, 'hot': m['hot'] ?? 90}; }
String tempWord(num? t) => t == null ? 'no sensor'
    : t >= tLim['max']! ? '🔥 At the limit' : t >= tLim['hot']! ? 'Hot — normal at full load' : t >= tLim['warm']! ? 'Warm — busy' : 'Cool';

String fmtSize(num b) {
  if (b <= 0) return '0 B';
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  double v = b.toDouble();
  int i = 0;
  while (v >= 1024 && i < 4) {
    v /= 1024;
    i++;
  }
  return '${i == 0 ? v.toInt() : v.toStringAsFixed(1)} ${u[i]}';
}
