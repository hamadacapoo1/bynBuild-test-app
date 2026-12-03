import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

const String kUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

class VideoQuality {
  final String label;
  final int height; // 0 = غير معروف
  final String url;
  final bool hls;
  final int bandwidth;
  const VideoQuality({
    required this.label,
    required this.height,
    required this.url,
    required this.hls,
    this.bandwidth = 0,
  });

  String get ext {
    String path;
    try {
      path = Uri.parse(url).path.toLowerCase();
    } catch (_) {
      path = url.toLowerCase();
    }
    final m = RegExp(r'\.(mp4|webm|mkv|mov|m4v|3gp|flv)$').firstMatch(path);
    return m?.group(1) ?? 'mp4';
  }

  String get typeTag => hls ? 'HLS' : ext.toUpperCase();
}

class ExtractResult {
  final String title;
  final String pageUrl;
  final List<VideoQuality> qualities;
  const ExtractResult(
      {required this.title, required this.pageUrl, required this.qualities});
}

class ExtractException implements Exception {
  final String message;
  ExtractException(this.message);
}

class _Cand {
  final String url;
  final int score;
  final String group;
  final String label;
  final int height;
  final int order;
  _Cand(this.url, this.score, this.group, this.label, this.height, this.order);
}

class Extractor {
  static final _videoExt =
      RegExp(r'\.(mp4|webm|mkv|mov|m4v|3gp|flv)$', caseSensitive: false);
  static final _hlsExt = RegExp(r'\.m3u8$', caseSensitive: false);
  static final _heightRe = RegExp(
      r'(?:^|[^0-9a-zA-Z])(2160|1440|1080|720|480|360|240|144)p?(?![0-9a-zA-Z])');

  static String _pathOf(String url) {
    try {
      return Uri.parse(url).path;
    } catch (_) {
      return url;
    }
  }

  static bool _isHls(String url) => _hlsExt.hasMatch(_pathOf(url));
  static bool _isFile(String url) => _videoExt.hasMatch(_pathOf(url));
  static bool _isMedia(String url) => _isHls(url) || _isFile(url);

  static int? _heightFrom(String s) {
    final m = _heightRe.firstMatch(s);
    return m == null ? null : int.parse(m.group(1)!);
  }

  static String _base(String url) {
    var u = url.split('?').first.toLowerCase();
    u = u.replaceAll(
        RegExp(r'(?<![0-9a-z])(2160|1440|1080|720|480|360|240|144)p?(?![0-9a-z])'),
        '');
    u = u.replaceAll(
        RegExp(r'[_\-.](hd|sd|hq|lq|low|high|medium|mobile)(?=[_\-.])'), '');
    return u;
  }

  static String? _resolve(String raw, Uri base) {
    final r = raw.trim().replaceAll('&amp;', '&');
    if (r.isEmpty ||
        r.startsWith('blob:') ||
        r.startsWith('data:') ||
        r.startsWith('javascript:')) {
      return null;
    }
    try {
      final u = base.resolve(r);
      if (u.scheme != 'http' && u.scheme != 'https') return null;
      return u.toString();
    } catch (_) {
      return null;
    }
  }

  static String _nameOf(Uri uri) {
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return uri.host;
    var n = Uri.decodeComponent(segs.last);
    final dot = n.lastIndexOf('.');
    if (dot > 0) n = n.substring(0, dot);
    return n.isEmpty ? uri.host : n;
  }

  static Map<String, String> _headers(String referer) => {
        'User-Agent': kUserAgent,
        'Accept': '*/*',
        'Accept-Language': 'ar,en;q=0.8',
        if (referer.isNotEmpty) 'Referer': referer,
      };

  static Future<String> _getText(
      http.Client client, Uri uri, String referer) async {
    final req = http.Request('GET', uri)..headers.addAll(_headers(referer));
    final res = await client.send(req).timeout(const Duration(seconds: 20));
    if (res.statusCode >= 400) {
      throw ExtractException('تعذّر قراءة الملف (${res.statusCode})');
    }
    final bytes = await res.stream.toBytes().timeout(const Duration(seconds: 30));
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Future<ExtractResult> extract(String input) async {
    var text = input.trim();
    if (text.isEmpty) throw ExtractException('الصق الرابط أولًا');
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(text)) {
      text = 'https://$text';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) {
      throw ExtractException('الرابط غير صالح');
    }

    final client = http.Client();
    try {
      if (_isHls(uri.path)) {
        final qs = await hlsVariants(client, text, '');
        return ExtractResult(title: _nameOf(uri), pageUrl: text, qualities: qs);
      }
      if (_isFile(uri.path)) {
        return ExtractResult(
          title: _nameOf(uri),
          pageUrl: text,
          qualities: [
            VideoQuality(
                label: _heightFrom(text) != null
                    ? '${_heightFrom(text)}p'
                    : 'الأصلية',
                height: _heightFrom(text) ?? 0,
                url: text,
                hls: false)
          ],
        );
      }

      final req = http.Request('GET', uri)
        ..headers.addAll({
          'User-Agent': kUserAgent,
          'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
          'Accept-Language': 'ar,en;q=0.8',
        });
      final res = await client.send(req).timeout(const Duration(seconds: 20));
      if (res.statusCode >= 400) {
        throw ExtractException('الموقع رفض الطلب (${res.statusCode})');
      }
      final ctype = (res.headers['content-type'] ?? '').toLowerCase();
      if (ctype.startsWith('video/')) {
        return ExtractResult(
          title: _nameOf(uri),
          pageUrl: text,
          qualities: [
            VideoQuality(label: 'الأصلية', height: 0, url: text, hls: false)
          ],
        );
      }
      if (ctype.contains('mpegurl')) {
        final qs = await hlsVariants(client, text, '');
        return ExtractResult(title: _nameOf(uri), pageUrl: text, qualities: qs);
      }

      final bytes = BytesBuilder(copy: false);
      await for (final c in res.stream.timeout(const Duration(seconds: 25))) {
        bytes.add(c);
        if (bytes.length > 4 * 1024 * 1024) break;
      }
      final body = utf8.decode(bytes.takeBytes(), allowMalformed: true);
      return await _fromHtml(client, body, uri);
    } on ExtractException {
      rethrow;
    } on SocketException {
      throw ExtractException('لا يوجد اتصال بالإنترنت');
    } on TimeoutException {
      throw ExtractException('انتهت مهلة الاتصال بالموقع');
    } on http.ClientException {
      throw ExtractException('تعذّر الاتصال بالموقع');
    } finally {
      client.close();
    }
  }

  static void _walkLd(dynamic d, void Function(Map) onVideo) {
    if (d is List) {
      for (final e in d) {
        _walkLd(e, onVideo);
      }
    } else if (d is Map) {
      final t = d['@type'];
      if (t == 'VideoObject' || (t is List && t.contains('VideoObject'))) {
        onVideo(d);
      }
      for (final v in d.values) {
        if (v is Map || v is List) _walkLd(v, onVideo);
      }
    }
  }

  static Future<ExtractResult> _fromHtml(
      http.Client client, String body, Uri base) async {
    final doc = html_parser.parse(body);
    final cands = <_Cand>[];

    void add(String? raw, int score, String group,
        {String label = '', int height = 0}) {
      if (raw == null) return;
      final u = _resolve(raw, base);
      if (u == null) return;
      cands.add(_Cand(u, score, group, label, height, cands.length));
    }

    var ldTitle = '';
    for (final s in doc.querySelectorAll('script[type="application/ld+json"]')) {
      try {
        final data = jsonDecode(s.text);
        _walkLd(data, (m) {
          final n = m['name'];
          if (n is String && ldTitle.isEmpty) ldTitle = n;
          final cu = m['contentUrl'];
          if (cu is String) {
            add(cu, 100, 'ld');
          } else if (cu is List) {
            for (final x in cu) {
              if (x is String) add(x, 100, 'ld');
            }
          }
        });
      } catch (_) {}
    }

    for (final prop in [
      'og:video:secure_url',
      'og:video:url',
      'og:video',
      'twitter:player:stream'
    ]) {
      for (final sel in [
        'meta[property="$prop"]',
        'meta[name="$prop"]',
      ]) {
        for (final m in doc.querySelectorAll(sel)) {
          final c = m.attributes['content'];
          if (c != null) {
            final u = _resolve(c, base);
            if (u != null && _isMedia(u)) add(u, 90, 'meta');
          }
        }
      }
    }

    final videos = doc.querySelectorAll('video');
    for (var i = 0; i < videos.length; i++) {
      final v = videos[i];
      final g = 'video$i';
      final sc = 80 - (i > 4 ? 4 : i) * 5;
      add(v.attributes['src'], sc, g);
      for (final s in v.querySelectorAll('source')) {
        final a = s.attributes;
        final lab = a['label'] ?? a['title'] ?? a['data-res'] ?? a['res'] ?? a['size'] ?? '';
        final h = _heightFrom(lab) ?? _heightFrom(a['src'] ?? '') ?? 0;
        add(a['src'], sc, g, label: lab, height: h);
      }
    }

    final unesc = body
        .replaceAll(r'\/', '/')
        .replaceAll(r'\u002F', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll('&amp;', '&');
    final re = RegExp(
        r'''https?://[^\s"'<>\\]+?\.(?:mp4|m3u8|webm)(?:\?[^\s"'<>\\]*)?''',
        caseSensitive: false);
    var j = 0;
    for (final m in re.allMatches(unesc)) {
      add(m.group(0), 50 - (j > 20 ? 20 : j), 'rx');
      j++;
    }

    if (cands.isEmpty) {
      throw ExtractException(
          'لم أجد فيديو يمكن تحميله مباشرة في هذه الصفحة. المواقع التي تحمي الفيديو (يوتيوب، فيسبوك، إنستجرام...) غير مدعومة.');
    }

    cands.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.order.compareTo(b.order);
    });
    final top = cands.first;
    final List<_Cand> chosen;
    if (top.group.startsWith('video')) {
      chosen = cands.where((c) => c.group == top.group).toList();
    } else {
      final b = _base(top.url);
      chosen = cands.where((c) => _base(c.url) == b).toList();
    }

    final qs = <VideoQuality>[];
    final seen = <String>{};
    for (final c in chosen) {
      if (!seen.add(c.url)) continue;
      if (_isHls(c.url)) {
        try {
          qs.addAll(await hlsVariants(client, c.url, base.toString()));
        } catch (_) {}
      } else {
        final h = c.height > 0 ? c.height : (_heightFrom(c.url) ?? 0);
        final lab = h > 0 ? '${h}p' : (c.label.isNotEmpty ? c.label : 'الأصلية');
        qs.add(VideoQuality(label: lab, height: h, url: c.url, hls: false));
      }
    }
    if (qs.isEmpty) {
      throw ExtractException('وجدت فيديو لكن تعذّر قراءة قائمة الجودات منه');
    }
    qs.sort((a, b) => b.height.compareTo(a.height));

    var title = ldTitle.trim();
    if (title.isEmpty) {
      title = (doc.querySelector('meta[property="og:title"]')?.attributes['content'] ?? '').trim();
    }
    if (title.isEmpty) title = (doc.querySelector('title')?.text ?? '').trim();
    if (title.isEmpty) title = base.host;

    return ExtractResult(title: title, pageUrl: base.toString(), qualities: qs);
  }

  static Future<List<VideoQuality>> hlsVariants(
      http.Client client, String url, String referer) async {
    final text = await _getText(client, Uri.parse(url), referer);
    final single = [
      VideoQuality(label: 'تلقائي', height: 0, url: url, hls: true)
    ];
    if (!text.contains('#EXT-X-STREAM-INF')) return single;

    final lines = const LineSplitter().convert(text);
    final out = <VideoQuality>[];
    final seen = <String>{};
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i].trim();
      if (!l.startsWith('#EXT-X-STREAM-INF')) continue;
      final res = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(l);
      final bw = int.tryParse(
              RegExp(r'BANDWIDTH=(\d+)').firstMatch(l)?.group(1) ?? '') ??
          0;
      var k = i + 1;
      while (k < lines.length &&
          (lines[k].trim().isEmpty || lines[k].trim().startsWith('#'))) {
        k++;
      }
      if (k >= lines.length) break;
      final u = Uri.parse(url).resolve(lines[k].trim()).toString();
      if (!seen.add(u)) continue;
      final h = res != null ? int.parse(res.group(2)!) : 0;
      out.add(VideoQuality(
        label: h > 0 ? '${h}p' : (bw > 0 ? '${(bw / 1000).round()}kbps' : 'تلقائي'),
        height: h,
        url: u,
        hls: true,
        bandwidth: bw,
      ));
    }
    if (out.isEmpty) return single;
    out.sort((a, b) {
      final c = b.height.compareTo(a.height);
      return c != 0 ? c : b.bandwidth.compareTo(a.bandwidth);
    });
    return out;
  }
}
