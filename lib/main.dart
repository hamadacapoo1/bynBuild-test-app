import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:ota_update/ota_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// بيتعبّى تلقائيًا أثناء البناء على GitHub باسم الريبو (user/repo).
const String kGithubRepo = 'REPO_PLACEHOLDER';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'تطبيق تجريبي',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _searchCtrl = TextEditingController();
  bool _busy = false;
  String _status = '';
  double? _progress; // null = غير محدد

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    q = q.trim();
    if (q.isEmpty) return;
    try {
      final ok = await launchUrl(
        Uri.https('www.google.com', '/search', {'q': q}),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) _msg('تعذّر فتح البحث');
    } catch (_) {
      _msg('تعذّر فتح البحث');
    }
  }

  void _msg(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  List<int> _parts(String v) =>
      v.split('+').first.split('.').map((e) => int.tryParse(e) ?? 0).toList();

  bool _isNewer(String remote, String local) {
    final r = _parts(remote), l = _parts(local);
    for (var i = 0; i < 3; i++) {
      final a = i < r.length ? r[i] : 0;
      final b = i < l.length ? l[i] : 0;
      if (a != b) return a > b;
    }
    return false;
  }

  Future<void> _checkUpdate() async {
    if (!kGithubRepo.contains('/')) {
      _msg('التحديث يعمل فقط في النسخة المبنية عبر GitHub Actions');
      return;
    }
    setState(() {
      _busy = true;
      _progress = null;
      _status = 'جاري البحث عن تحديث...';
    });
    try {
      final res = await http.get(
        Uri.parse('https://api.github.com/repos/$kGithubRepo/releases/latest'),
        headers: {'Accept': 'application/vnd.github+json'},
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode == 404) {
        _done('لا توجد إصدارات منشورة بعد');
        return;
      }
      if (res.statusCode != 200) {
        _fail('تعذّر جلب معلومات التحديث (${res.statusCode})');
        return;
      }
      final data =
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final remote =
          (data['tag_name'] ?? '').toString().replaceFirst(RegExp('^v'), '');
      String url = '';
      for (final a in (data['assets'] as List? ?? [])) {
        final n = (a['name'] ?? '').toString();
        if (n.endsWith('.apk')) {
          url = (a['browser_download_url'] ?? '').toString();
          break;
        }
      }
      final info = await PackageInfo.fromPlatform();

      if (remote.isEmpty || !url.startsWith('https://')) {
        _fail('الإصدار المنشور لا يحتوي على ملف APK');
        return;
      }
      if (!_isNewer(remote, info.version)) {
        _done('أنت على أحدث إصدار (${info.version})');
        return;
      }
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('تحديث جديد'),
          content: Text('الإصدار $remote متاح (الحالي ${info.version}). تحديث الآن؟'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('لاحقًا')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('تحديث')),
          ],
        ),
      );
      if (go != true) {
        _done('');
        return;
      }
      _download(url);
    } on SocketException {
      _fail('لا يوجد اتصال بالإنترنت');
    } on TimeoutException {
      _fail('انتهت مهلة الاتصال');
    } catch (_) {
      _fail('حدث خطأ أثناء التحقق من التحديث');
    }
  }

  void _download(String url) {
    setState(() {
      _status = 'جاري التحميل...';
      _progress = 0;
    });
    try {
      OtaUpdate()
          .execute(url, destinationFilename: 'update.apk')
          .listen((event) {
        switch (event.status) {
          case OtaStatus.DOWNLOADING:
            final p = double.tryParse(event.value ?? '') ?? 0;
            setState(() {
              _progress = p / 100;
              _status = 'جاري التحميل ${p.toStringAsFixed(0)}%';
            });
            break;
          case OtaStatus.INSTALLING:
            _done('جاري التثبيت...');
            break;
          case OtaStatus.ALREADY_RUNNING_ERROR:
            _fail('التحميل شغّال بالفعل');
            break;
          case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
            _fail('لم يتم منح صلاحية التثبيت');
            break;
          case OtaStatus.CHECKSUM_ERROR:
            _fail('الملف غير سليم');
            break;
          case OtaStatus.CANCELED:
            _fail('تم إلغاء التحديث');
            break;
          default:
            _fail('فشل تحميل أو تثبيت التحديث');
        }
      }, onError: (_) => _fail('فشل تحميل التحديث'));
    } catch (_) {
      _fail('فشل بدء التحميل');
    }
  }

  void _done(String text) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = null;
      _status = '';
    });
    if (text.isNotEmpty) _msg(text);
  }

  void _fail(String text) => _done(text);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: SearchBar(
                controller: _searchCtrl,
                hintText: 'ابحث...',
                leading: const Icon(Icons.search),
                textInputAction: TextInputAction.search,
                onSubmitted: _search,
                trailing: [
                  IconButton(
                    icon: const Icon(Icons.clear),
                    onPressed: _searchCtrl.clear,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : _checkUpdate,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 36, vertical: 18),
                        textStyle: const TextStyle(fontSize: 18),
                      ),
                      child: const Text('تحديث البرنامج'),
                    ),
                    if (_busy) ...[
                      const SizedBox(height: 24),
                      SizedBox(
                        width: 220,
                        child: LinearProgressIndicator(value: _progress),
                      ),
                      const SizedBox(height: 12),
                      Text(_status),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
