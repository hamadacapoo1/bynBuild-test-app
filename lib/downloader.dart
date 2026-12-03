import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'extractor.dart';

enum DlStatus { waiting, downloading, done, error, canceled }

class _Fail implements Exception {
  final String m;
  _Fail(this.m);
}

String fmtBytes(num b) {
  if (b < 1024) return '${b.toStringAsFixed(0)} B';
  const u = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : (v >= 10 ? 1 : 2))} ${u[i]}';
}

String fmtDur(num sec) {
  final s = sec.isFinite ? sec.round() : 0;
  String two(int n) => n.toString().padLeft(2, '0');
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, ss = s % 60;
  return h > 0 ? '$h:${two(m)}:${two(ss)}' : '${two(m)}:${two(ss)}';
}

class DownloadTask extends ChangeNotifier {
  DownloadTask(
      {required this.title, required this.quality, required this.referer});

  final String title;
  final VideoQuality quality;
  final String referer;

  DlStatus status = DlStatus.waiting;
  String? error;
  String fileName = '';
  String? savedPath;
  String? galleryNote;
  int total = 0;
  int received = 0;
  int segTotal = 0;
  int segDone = 0;
  double speed = 0;
  DateTime startedAt = DateTime.now();
  final Stopwatch clock = Stopwatch();

  File? _file;
  bool _cancel = false;
  http.Client? _client;
  int _lastBytes = 0;
  int _lastMs = 0;
  int _lastNotify = 0;

  int get estTotal {
    if (quality.hls) {
      return (segTotal > 0 && segDone > 0) ? (received * segTotal / segDone).round() : 0;
    }
    return total;
  }

  double? get progress {
    if (quality.hls) {
      return segTotal > 0 ? (segDone / segTotal).clamp(0.0, 1.0) : null;
    }
    return total > 0 ? (received / total).clamp(0.0, 1.0) : null;
  }

  double get avgSpeed {
    final s = clock.elapsedMilliseconds / 1000;
    return s > 0 ? received / s : 0;
  }

  double? get etaSeconds {
    final t = estTotal;
    final sp = speed > 0 ? speed : avgSpeed;
    if (t <= 0 || sp <= 0 || t <= received) return null;
    return (t - received) / sp;
  }

  Map<String, String> get _headers => {
        'User-Agent': kUserAgent,
        'Accept': '*/*',
        if (referer.isNotEmpty) 'Referer': referer,
      };

  void _tick({bool force = false}) {
    final ms = clock.elapsedMilliseconds;
    if (ms - _lastMs >= 700) {
      final inst = (received - _lastBytes) * 1000 / (ms - _lastMs);
      speed = speed == 0 ? inst : speed * 0.6 + inst * 0.4;
      _lastBytes = received;
      _lastMs = ms;
    }
    if (force || ms - _lastNotify >= 250) {
      _lastNotify = ms;
      notifyListeners();
    }
  }

  void cancel() {
    _cancel = true;
    _client?.close();
  }

  String _safe(String s) {
    var t = s.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]+'), ' ');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.length > 60) t = t.substring(0, 60).trim();
    return t.isEmpty ? 'video' : t;
  }

  Future<File> _newFile(String ext) async {
    final base = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/videos');
    await dir.create(recursive: true);
    final name = '${_safe(title)}_${_safe(quality.label)}';
    var f = File('${dir.path}/$name.$ext');
    var n = 1;
    while (await f.exists()) {
      f = File('${dir.path}/$name ($n).$ext');
      n++;
    }
    fileName = f.path.split('/').last;
    _file = f;
    return f;
  }

  Future<void> start() async {
    status = DlStatus.downloading;
    startedAt = DateTime.now();
    clock
      ..reset()
      ..start();
    notifyListeners();
    _client = http.Client();
    File? file;
    try {
      if (quality.hls) {
        file = await _hls();
      } else {
        file = await _newFile(quality.ext);
        await _direct(file);
      }
      if (_cancel) {
        status = DlStatus.canceled;
        await _deleteQuiet(_file);
      } else {
        savedPath = file?.path;
        status = DlStatus.done;
        if (file != null) await _saveGallery(file);
      }
    } catch (e) {
      if (_cancel) {
        status = DlStatus.canceled;
      } else {
        status = DlStatus.error;
        error = e is _Fail
            ? e.m
            : e is SocketException
                ? 'انقطع الاتصال بالإنترنت'
                : e is TimeoutException
                    ? 'انتهت مهلة الاتصال'
                    : e is http.ClientException
                        ? 'تعذّر الاتصال بالخادم'
                        : 'خطأ غير متوقع: $e';
      }
      await _deleteQuiet(_file);
    } finally {
      clock.stop();
      _client?.close();
      _client = null;
      notifyListeners();
    }
  }

  Future<void> _deleteQuiet(File? f) async {
    try {
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _direct(File file) async {
    final req = http.Request('GET', Uri.parse(quality.url))
      ..headers.addAll(_headers);
    final res = await _client!.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      throw _Fail('الخادم رد بالحالة ${res.statusCode}');
    }
    final ct = (res.headers['content-type'] ?? '').toLowerCase();
    if (ct.startsWith('text/')) {
      throw _Fail('الرابط لا يشير إلى ملف فيديو (النوع: $ct)');
    }
    total = res.contentLength ?? 0;
    notifyListeners();
    final sink = file.openWrite();
    try {
      await for (final chunk in res.stream) {
        if (_cancel) break;
        sink.add(chunk);
        received += chunk.length;
        _tick();
      }
    } finally {
      await sink.close();
    }
    if (_cancel) return;
    if (total > 0 && received != total) {
      throw _Fail('الملف غير مكتمل ($received من $total بايت)');
    }
    _tick(force: true);
  }

  Future<String> _text(Uri u) async {
    final req = http.Request('GET', u)..headers.addAll(_headers);
    final res = await _client!.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      throw _Fail('تعذّر قراءة قائمة التشغيل (${res.statusCode})');
    }
    return utf8.decode(await res.stream.toBytes(), allowMalformed: true);
  }

  Future<File> _hls() async {
    final pl = Uri.parse(quality.url);
    final text = await _text(pl);
    if (text.contains('#EXT-X-STREAM-INF')) {
      throw _Fail('قائمة التشغيل تحتوي على جودات متعددة، أعد الاستخراج');
    }
    if (RegExp(r'#EXT-X-KEY:METHOD=(?!NONE)').hasMatch(text)) {
      throw _Fail('الفيديو مشفّر ولا يمكن تحميله');
    }
    String? mapUri;
    final segs = <String>[];
    for (final raw in const LineSplitter().convert(text)) {
      final l = raw.trim();
      if (l.isEmpty) continue;
      if (l.startsWith('#EXT-X-MAP')) {
        final m = RegExp(r'URI="([^"]+)"').firstMatch(l);
        if (m != null) mapUri = pl.resolve(m.group(1)!).toString();
      } else if (!l.startsWith('#')) {
        segs.add(pl.resolve(l).toString());
      }
    }
    if (segs.isEmpty) throw _Fail('قائمة التشغيل فارغة');

    segTotal = segs.length;
    final file = await _newFile(mapUri != null ? 'mp4' : 'ts');
    notifyListeners();
    final sink = file.openWrite();
    try {
      if (mapUri != null) await _segment(mapUri, sink);
      for (final s in segs) {
        if (_cancel) break;
        await _segment(s, sink);
        segDone++;
        _tick(force: true);
      }
    } finally {
      await sink.close();
    }
    return file;
  }

  Future<void> _segment(String url, IOSink sink) async {
    for (var attempt = 1;; attempt++) {
      try {
        final req = http.Request('GET', Uri.parse(url))
          ..headers.addAll(_headers);
        final res =
            await _client!.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) {
          throw _Fail('جزء من الفيديو رد بالحالة ${res.statusCode}');
        }
        final bb = BytesBuilder(copy: false);
        await for (final c in res.stream) {
          if (_cancel) return;
          bb.add(c);
        }
        final bytes = bb.takeBytes();
        sink.add(bytes);
        received += bytes.length;
        _tick();
        return;
      } catch (e) {
        if (_cancel) return;
        if (attempt >= 3) rethrow;
        await Future.delayed(const Duration(seconds: 1));
      }
    }
  }

  Future<void> _saveGallery(File file) async {
    try {
      if (!await Gal.hasAccess()) {
        if (!await Gal.requestAccess()) {
          galleryNote = 'لم يتم السماح بالحفظ في المعرض، الملف في مجلد التطبيق';
          return;
        }
      }
      await Gal.putVideo(file.path);
      galleryNote = 'تم الحفظ في معرض الفيديو';
    } catch (_) {
      galleryNote = 'تعذّر الحفظ في المعرض، الملف في مجلد التطبيق';
    }
  }
}

class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager I = DownloadManager._();

  final List<DownloadTask> tasks = [];

  void add(DownloadTask t) {
    tasks.insert(0, t);
    t.addListener(notifyListeners);
    notifyListeners();
    unawaited(t.start());
  }

  void remove(DownloadTask t) {
    t.removeListener(notifyListeners);
    tasks.remove(t);
    notifyListeners();
  }
}
