import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

import 'downloader.dart';
import 'extractor.dart';

class LinkTab extends StatefulWidget {
  const LinkTab({super.key});

  @override
  State<LinkTab> createState() => _LinkTabState();
}

class _LinkTabState extends State<LinkTab> {
  final _ctrl = TextEditingController();
  bool _loading = false;
  String? _error;
  ExtractResult? _result;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _msg(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final t = d?.text?.trim();
    if (t != null && t.isNotEmpty) setState(() => _ctrl.text = t);
  }

  Future<void> _extract() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _result = null;
    });
    try {
      final r = await Extractor.extract(_ctrl.text);
      if (mounted) setState(() => _result = r);
    } on ExtractException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'حدث خطأ أثناء تحليل الرابط');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    _msg('تم نسخ الرابط المباشر');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = _result;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _ctrl,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _loading ? null : _extract(),
            decoration: InputDecoration(
              labelText: 'رابط صفحة الفيديو',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: 'لصق',
                icon: const Icon(Icons.content_paste),
                onPressed: _paste,
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _loading ? null : _extract,
            icon: const Icon(Icons.link),
            label: const Text('استخراج الرابط المباشر'),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(_error!, style: TextStyle(color: cs.error)),
            ),
          if (r != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text('اختر الجودة لبدء التحميل',
                        style: TextStyle(color: cs.onSurfaceVariant)),
                    const SizedBox(height: 10),
                    for (final q in r.qualities)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            FilledButton.icon(
                              onPressed: () => DownloadManager.I.add(
                                  DownloadTask(
                                      title: r.title,
                                      quality: q,
                                      referer: r.pageUrl)),
                              icon: const Icon(Icons.download, size: 18),
                              label: Text('${q.label} • ${q.typeTag}'),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                q.url,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textDirection: TextDirection.ltr,
                                style: TextStyle(
                                    fontSize: 11, color: cs.onSurfaceVariant),
                              ),
                            ),
                            IconButton(
                              tooltip: 'نسخ الرابط المباشر',
                              icon: const Icon(Icons.copy, size: 20),
                              onPressed: () => _copy(q.url),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          ListenableBuilder(
            listenable: DownloadManager.I,
            builder: (context, _) {
              final tasks = DownloadManager.I.tasks;
              if (tasks.isEmpty) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 20),
                  const Text('التحميلات',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  for (final t in tasks)
                    _TaskCard(
                      key: ObjectKey(t),
                      task: t,
                      onCopy: _copy,
                      onMsg: _msg,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  const _TaskCard(
      {super.key,
      required this.task,
      required this.onCopy,
      required this.onMsg});

  final DownloadTask task;
  final Future<void> Function(String) onCopy;
  final void Function(String) onMsg;

  static String _statusText(DlStatus s) {
    switch (s) {
      case DlStatus.waiting:
        return 'في الانتظار';
      case DlStatus.downloading:
        return 'جاري التحميل';
      case DlStatus.done:
        return 'اكتمل';
      case DlStatus.error:
        return 'فشل';
      case DlStatus.canceled:
        return 'أُلغي';
    }
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  Widget _row(BuildContext c, String k, String v, {bool ltr = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 105,
            child: Text(k,
                style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(c).colorScheme.onSurfaceVariant)),
          ),
          Expanded(
            child: SelectableText(
              v,
              style: const TextStyle(fontSize: 12.5),
              textDirection: ltr ? TextDirection.ltr : null,
              textAlign: ltr ? TextAlign.left : TextAlign.start,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: task,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final t = task;
        final active = t.status == DlStatus.downloading;
        final p = t.progress;
        final est = t.estTotal;
        final approx = t.quality.hls ? '≈ ' : '';
        final started = t.startedAt;
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    Text(_statusText(t.status),
                        style: TextStyle(
                            color: t.status == DlStatus.error
                                ? cs.error
                                : cs.primary,
                            fontWeight: FontWeight.bold)),
                  ],
                ),
                if (active || t.status == DlStatus.waiting) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: p),
                ],
                const SizedBox(height: 8),
                _row(context, 'الجودة',
                    '${t.quality.label} (${t.quality.typeTag})'),
                if (t.fileName.isNotEmpty)
                  _row(context, 'اسم الملف', t.fileName, ltr: true),
                _row(context, 'الحجم الكلي',
                    est > 0 ? '$approx${fmtBytes(est)}' : 'غير معروف'),
                _row(
                    context,
                    'تم تحميله',
                    '${fmtBytes(t.received)}'
                        '${p != null ? '  (${(p * 100).toStringAsFixed(1)}%)' : ''}'),
                if (t.quality.hls)
                  _row(context, 'الأجزاء', '${t.segDone} / ${t.segTotal}'),
                if (active)
                  _row(context, 'السرعة الحالية', '${fmtBytes(t.speed)}/ث'),
                _row(context, 'متوسط السرعة', '${fmtBytes(t.avgSpeed)}/ث'),
                _row(context, 'الوقت المنقضي', fmtDur(t.clock.elapsed.inSeconds)),
                if (active)
                  _row(
                      context,
                      'الوقت المتبقي',
                      t.etaSeconds != null
                          ? fmtDur(t.etaSeconds!)
                          : 'جاري الحساب...'),
                _row(context, 'بدأ في',
                    '${_two(started.hour)}:${_two(started.minute)}:${_two(started.second)}'),
                _row(context, 'الرابط المباشر', t.quality.url, ltr: true),
                if (t.savedPath != null)
                  _row(context, 'مكان الملف', t.savedPath!, ltr: true),
                if (t.galleryNote != null)
                  _row(context, 'الحفظ', t.galleryNote!),
                if (t.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(t.error!, style: TextStyle(color: cs.error)),
                  ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (active)
                      OutlinedButton.icon(
                        onPressed: t.cancel,
                        icon: const Icon(Icons.close, size: 18),
                        label: const Text('إلغاء'),
                      ),
                    if (t.status == DlStatus.done && t.savedPath != null)
                      FilledButton.icon(
                        onPressed: () async {
                          final r = await OpenFilex.open(t.savedPath!);
                          if (r.type != ResultType.done) {
                            onMsg('تعذّر فتح الملف');
                          }
                        },
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: const Text('فتح'),
                      ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'نسخ الرابط المباشر',
                      icon: const Icon(Icons.copy, size: 20),
                      onPressed: () => onCopy(t.quality.url),
                    ),
                    const Spacer(),
                    if (!active && t.status != DlStatus.waiting)
                      IconButton(
                        tooltip: 'إزالة من القائمة',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => DownloadManager.I.remove(t),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
