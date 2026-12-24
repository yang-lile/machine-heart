import 'package:material_ui/material_ui.dart';

import 'engine.dart';
import 'selftest.dart';

// 网页端支持 `?q=一句话`：打开就分析，方便分享链接。原生平台的 Uri.base 没有查询参数，不受影响。
void main() {
  // 读资源要用到绑定，得先于 createEngine 初始化；否则发布构建里会空指针。
  WidgetsFlutterBinding.ensureInitialized();
  runApp(IntakeApp(engine: createEngine(), initialText: Uri.base.queryParameters['q']));
}

const _examples = [
  '明天下午三点跟张总过一下Q1预算',
  '买牛奶，取快递，给妈妈打电话',
  '周五前把竞品分析写完，老板催了',
  '设计稿已经催过小周了，她说周五给',
  '周报已经发了',
  '周会改到明天上午十点',
  '公司wifi密码是 abcd1234',
  '以后有机会想学一下冲浪',
  '今天还有啥要做的',
];
const _buckets = {'next': '执行清单', 'calendar': '日历', 'waiting': '等待', 'project': '项目', 'someday': '将来也许', 'reference': '资料', 'trash': '回收箱'};
const _intents = {'add': '新增', 'done': '完成', 'cancel': '取消', 'reschedule': '改期', 'query': '提问', 'mark': '收藏'};
const _hiddenFields = {'原话', '意图', '标题', '分区', '依据', '提示', '收藏'};

class IntakeApp extends StatelessWidget {
  const IntakeApp({super.key, required this.engine, this.initialText});
  final Future<IntakeEngine> engine;

  /// 启动后直接分析的一句话。
  final String? initialText;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2F6F4F);
    return MaterialApp(
      title: '一句话录入',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.light),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark),
      home: FutureBuilder<IntakeEngine>(
        future: engine,
        builder: (context, snap) {
          if (snap.hasError) return _Message(icon: Icons.error_outline, text: '模型没能加载：${snap.error}');
          if (!snap.hasData) return const _Message(text: '正在加载模型…');
          return IntakePage(engine: snap.data!, initialText: initialText);
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({this.icon, required this.text});
  final IconData? icon;
  final String text;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon == null) const CircularProgressIndicator() else Icon(icon, size: 40, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );
}

class IntakePage extends StatefulWidget {
  const IntakePage({super.key, required this.engine, this.initialText});
  final IntakeEngine engine;
  final String? initialText;

  @override
  State<IntakePage> createState() => _IntakePageState();
}

class _IntakePageState extends State<IntakePage> {
  final _input = TextEditingController();
  List<Map<String, Object>> _items = const [];
  String _status = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final text = widget.initialText?.trim() ?? '';
    if (text.isNotEmpty) _analyze(text);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _analyze([String? example]) async {
    if (example != null) _input.text = example;
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    final watch = Stopwatch()..start();
    try {
      final items = await widget.engine.analyze(text);
      final ms = watch.elapsedMicroseconds / 1000;
      if (!mounted) return;
      setState(() {
        _items = items;
        _status = '${items.length} 件事，用时 ${ms < 10 ? ms.toStringAsFixed(1) : ms.round()} 毫秒';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '分析失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selfTest() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '自检中…';
    });
    try {
      final r = await runSelfTest(widget.engine, onProgress: (done, total) => mounted ? setState(() => _status = '自检中… $done/$total') : null);
      if (!mounted) return;
      setState(() {
        _status = r.passed
            ? '自检通过：${r.total} 句都和参考结果一致，平均每句 ${r.msPerSentence.toStringAsFixed(1)} 毫秒'
            : '自检未通过：${r.total} 句里有 ${r.mismatches.length} 句和参考结果不一致，例如「${r.mismatches.first}」';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '自检失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('一句话录入'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Chip(label: Text(widget.engine.label), visualDensity: VisualDensity.compact),
          ),
          IconButton(key: const Key('selftest'), tooltip: '自检', onPressed: _busy ? null : _selfTest, icon: const Icon(Icons.fact_check_outlined)),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                TextField(
                  key: const Key('input'),
                  controller: _input,
                  minLines: 3,
                  maxLines: 6,
                  textInputAction: TextInputAction.newline,
                  decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '随便写一句，比如：明天下午三点跟张总过预算，顺便把周报交了'),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton(key: const Key('analyze'), onPressed: _busy ? null : _analyze, child: const Text('分析')),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _examples.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => ActionChip(label: Text(_examples[i]), onPressed: _busy ? null : () => _analyze(_examples[i])),
                  ),
                ),
                if (_status.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_status, key: const Key('status'), style: TextStyle(color: scheme.onSurfaceVariant)),
                  ),
                for (final item in _items) _ItemCard(item: item, showOriginal: _items.length > 1),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.item, required this.showOriginal});
  final Map<String, Object> item;
  final bool showOriginal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bucket = item['分区'] as String?;
    final tag = '${_intents[item['意图']] ?? item['意图']}${bucket == null ? '' : ' → ${_buckets[bucket] ?? bucket}'}';
    final fields = [
      for (final e in item.entries)
        if (!_hiddenFields.contains(e.key)) (e.key, e.value is String ? (e.value as String).replaceFirst('T', ' ') : '${e.value}'),
      if (showOriginal) ('原话', item['原话'] as String),
    ];
    final dim = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(999)),
                  child: Text(tag, style: theme.textTheme.labelMedium?.copyWith(color: scheme.onPrimaryContainer)),
                ),
                Text('${item['标题']}', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 8),
            Table(
              columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
              children: [
                for (final (k, v) in fields)
                  TableRow(
                    children: [
                      Padding(padding: const EdgeInsets.only(right: 12, bottom: 2), child: Text(k, style: dim)),
                      Padding(padding: const EdgeInsets.only(bottom: 2), child: Text(v, style: theme.textTheme.bodyMedium)),
                    ],
                  ),
              ],
            ),
            if (item['依据'] case final List trail) Padding(padding: const EdgeInsets.only(top: 6), child: Text(trail.join('；'), style: dim)),
            if (item['提示'] case final String hint)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text(hint, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error))),
          ],
        ),
      ),
    );
  }
}
