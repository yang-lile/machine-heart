import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import '../learning.dart';
import 'common.dart';
import 'task_card.dart';
import 'task_editor.dart';

const examples = [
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

/// 录入：写一句话，模型拆成几条草稿，看一眼、改一改，确认后各自进盒子。下面是收集箱。
class CapturePage extends StatefulWidget {
  const CapturePage({super.key, this.initialText});
  final String? initialText;

  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  final _input = TextEditingController();
  var _drafts = <Draft>[];
  Reading? _reading;
  var _busy = false;
  String? _status;
  bool _ranInitial = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 网页端 `?q=一句话`：模型就绪后自动分析一次。
    final text = widget.initialText;
    if (!_ranInitial && text != null && text.isNotEmpty && Scope.of(context).engine != null) {
      _ranInitial = true;
      _input.text = text;
      WidgetsBinding.instance.addPostFrameCallback((_) => _analyze());
    }
  }

  // [cuts] 是用户指定的切法，不传就由模型来切。
  Future<void> _analyze({List<int>? cuts}) async {
    final model = Scope.read(context), text = cuts == null ? _input.text.trim() : _reading!.text;
    if (text.isEmpty || model.engine == null || _busy) return;
    setState(() => _busy = true);
    try {
      final watch = Stopwatch()..start();
      final reading = await model.learner.read(text, space: model.space, cuts: cuts, was: cuts == null ? null : _reading);
      if (!mounted) return;
      setState(() {
        _reading = reading;
        _drafts = [...reading.drafts];
        _status = cuts == null ? '拆成了 ${reading.drafts.length} 件事，用了 ${watch.elapsedMilliseconds} 毫秒' : '按你的切法，${reading.drafts.length} 件事';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '没分析成：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recut() async {
    final reading = _reading;
    if (reading == null) return;
    final cuts = await showDialog<List<int>>(context: context, builder: (_) => _CutDialog(reading.text, reading.starts));
    if (cuts != null && mounted) await _analyze(cuts: cuts);
  }

  // 用户说「不对，这其实是……」
  Future<void> _reread(Draft d, String intent, String? bucket) async {
    final model = Scope.read(context);
    try {
      final next = await model.learner.reread(d, intent, bucket: bucket, space: model.space);
      final at = _drafts.indexOf(d);
      if (mounted && at >= 0) setState(() => _drafts[at] = next);
    } catch (e) {
      if (mounted) toast(context, '没改成：$e');
    }
  }

  // 不经过模型，原样放进收集箱。模型没加载好或者不想让它猜的时候用。
  void _keepRaw() {
    final model = Scope.read(context), text = _input.text.trim();
    if (text.isEmpty) return;
    model.ws.addTask({'title': text, 'raw': text, 'bucket': Bucket.inbox, 'space': ?model.space});
    _input.clear();
    setState(() {
      _drafts = [];
      _status = null;
    });
    toast(context, '放进了收集箱');
  }

  void _commit(List<Draft> drafts) {
    final model = Scope.read(context), ws = model.ws;
    final results = [for (final d in drafts) commitDraft(ws, d)];
    if (_reading case final reading?) model.learner.remember(reading, drafts);
    setState(() {
      _drafts.removeWhere(drafts.contains);
      if (_drafts.isEmpty) {
        _input.clear();
        _status = null;
      }
    });
    toast(context, results.length == 1 ? results.single : '处理了 ${results.length} 件');
  }

  Future<void> _edit(Draft d) async {
    final result = await editFields(context, d.fields, heading: '放进盒子前改一改');
    if (result is! Saved || !mounted) return;
    final ws = Scope.read(context).ws;
    final person = result.fields['waitingFor'], space = result.fields['space'];
    if (person is String && person.isNotEmpty && space is String && space != d.fields['space']) ws.learnPerson(person, space);
    setState(() {
      d.fields
        ..clear()
        ..addAll(result.fields);
    });
  }

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), theme = Theme.of(context), scheme = theme.colorScheme;
    final inbox = model.ws.inBucket(Bucket.inbox, space: model.space);
    final committable = _drafts.where((d) => d.kind != DraftKind.query && (d.kind != DraftKind.action || d.target != null)).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      children: [
        TextField(
          key: const Key('input'),
          controller: _input,
          minLines: 2,
          maxLines: 5,
          textInputAction: TextInputAction.newline,
          decoration: const InputDecoration(hintText: '随便写一句，比如：明天下午三点跟张总过预算，顺便把周报交了', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.icon(
              key: const Key('analyze'),
              onPressed: model.engine == null || _busy ? null : _analyze,
              icon: _busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome),
              label: Text(model.engine != null ? '拆开' : (model.engineError == null ? '模型加载中' : '模型不可用')),
            ),
            const SizedBox(width: 8),
            TextButton(key: const Key('keep-raw'), onPressed: _keepRaw, child: const Text('原样收下')),
          ],
        ),
        if (model.engineError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('模型没能加载：${model.engineError}。仍然可以「原样收下」，之后手动分。', style: TextStyle(color: scheme.error)),
          ),
        const SizedBox(height: 8),
        SizedBox(
          height: 40,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: examples.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, i) => ActionChip(
              label: Text(examples[i]),
              onPressed: () {
                _input.text = examples[i];
                _analyze();
              },
            ),
          ),
        ),
        if (_status != null)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 4),
            child: Row(
              children: [
                Expanded(child: Text(_status!, key: const Key('status'), style: theme.textTheme.titleSmall)),
                if (_reading != null && _drafts.isNotEmpty) TextButton(key: const Key('recut'), onPressed: _busy ? null : _recut, child: const Text('切得不对')),
                if (committable.length > 1) FilledButton.tonal(key: const Key('commit-all'), onPressed: () => _commit(committable), child: const Text('全部放进盒子')),
              ],
            ),
          ),
        for (final d in _drafts)
          _DraftCard(d, onCommit: () => _commit([d]), onEdit: () => _edit(d), onReread: (intent, bucket) => _reread(d, intent, bucket), onDrop: () => setState(() => _drafts.remove(d))),
        Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 4),
          child: Text('收集箱${inbox.isEmpty ? '' : ' · ${inbox.length}'}', style: theme.textTheme.titleMedium),
        ),
        if (inbox.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('空的。拿不准放哪的东西会先落在这里。', style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
        for (final t in inbox)
          TaskCard(
            t,
            key: ValueKey(t.id),
            showSpace: model.space == null,
            trailing: MoveMenu(current: t.bucket, options: Bucket.all, labels: Bucket.labels, icons: bucketIcons, onMove: (b) {
              model.ws.rememberEdit(t, {'bucket': b});
              model.ws.updateTask(t.id, {'bucket': b});
            }),
          ),
      ],
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard(this.draft, {required this.onCommit, required this.onEdit, required this.onDrop, required this.onReread});
  final Draft draft;
  final VoidCallback onCommit, onEdit, onDrop;
  final void Function(String intent, String? bucket) onReread;

  static const _meanings = [
    ('add', Bucket.next, '一件要做的事'),
    ('add', 'project', '一个要分几步的项目'),
    ('done', null, '说某件事做完了'),
    ('cancel', null, '说某件事不做了'),
    ('reschedule', null, '给某件事改时间'),
    ('query', null, '在提问'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, d = draft, now = Scope.of(context).ws.now;
    final String headline;
    final List<Widget> body;
    var canCommit = true;
    switch (d.kind) {
      case DraftKind.task:
        headline = d.title;
        body = [Wrap(spacing: 10, runSpacing: 2, children: fieldTags(context, d.fields, showBucket: true))];
      case DraftKind.project:
        headline = d.title;
        body = [
          Wrap(
            spacing: 10,
            children: [
              const Tag('一步做不完，建成项目', icon: Icons.folder_outlined),
              if (Scope.of(context).ws.space(d.fields['space'] as String?) case final s?) Tag(s.name, icon: Icons.circle, color: spaceColor(context, s)),
            ],
          ),
        ];
      case DraftKind.action:
        final verb = switch (d.intent) { 'done' => '标成完成', 'cancel' => '放进回收箱', _ => '改到 ${d.fields['when'] == null ? '？' : When.human(d.fields['when'] as String, now)}' };
        canCommit = d.target != null && (d.intent != 'reschedule' || d.fields['when'] != null);
        headline = d.target == null ? '没找到「${d.title}」说的是哪件事' : '「${d.target!.title}」$verb';
        body = [Tag(d.target == null ? '盒子里没有对得上的任务' : '对已有任务的操作', icon: d.target == null ? Icons.search_off : Icons.edit_outlined)];
      case DraftKind.query:
        canCommit = false;
        headline = d.matches.isEmpty ? '那天没有安排' : '到 ${When.human(d.fields['day'] as String, now)}为止还有 ${d.matches.length} 件';
        body = [for (final t in d.matches) TaskCard(t, key: ValueKey(t.id), showBucket: true)];
    }
    return Card.filled(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(headline, style: theme.textTheme.titleMedium)),
                PopupMenuButton<int>(
                  key: Key('draft-meaning-${d.title}'),
                  tooltip: '理解错了',
                  icon: const Icon(Icons.more_vert, size: 20),
                  itemBuilder: (_) => [
                    const PopupMenuItem(enabled: false, height: 32, child: Text('理解错了，这其实是……')),
                    for (final (i, m) in _meanings.indexed) PopupMenuItem(value: i, child: Text(m.$3)),
                  ],
                  onSelected: (i) => onReread(_meanings[i].$1, _meanings[i].$2),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ...body,
            if (d.confidence < lowConfidence && d.kind == DraftKind.task)
              Padding(padding: const EdgeInsets.only(top: 6), child: Tag('模型把握不大，先放收集箱', icon: Icons.help_outline, color: scheme.tertiary)),
            if (d.learned.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Tag('照你以前的习惯定了${d.learned.toSet().join('、')}', icon: Icons.school_outlined, color: scheme.primary)),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onDrop, child: Text(d.kind == DraftKind.query ? '知道了' : '不要')),
                if (d.kind == DraftKind.task) TextButton(key: Key('draft-edit-${d.title}'), onPressed: onEdit, child: const Text('改一改')),
                if (canCommit) FilledButton.tonal(key: Key('draft-ok-${d.title}'), onPressed: onCommit, child: Text(d.kind == DraftKind.action ? '照做' : '放进去')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 改切法：点一个字，就从那个字开始算另一件事；再点一次并回去。
class _CutDialog extends StatefulWidget {
  const _CutDialog(this.text, this.starts);
  final String text;
  final List<int> starts;

  @override
  State<_CutDialog> createState() => _CutDialogState();
}

class _CutDialogState extends State<_CutDialog> {
  late final _starts = {...widget.starts};

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = [(scheme.primaryContainer, scheme.onPrimaryContainer), (scheme.tertiaryContainer, scheme.onTertiaryContainer)];
    final chars = [for (final r in widget.text.runes) String.fromCharCode(r)];
    var piece = -1;
    return AlertDialog(
      title: const Text('在哪儿切开'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('点一个字，从它开始算另一件事；再点一次就并回前一件。'),
            const SizedBox(height: 16),
            Wrap(
              runSpacing: 6,
              children: [
                for (final (i, c) in chars.indexed)
                  () {
                    final start = i == 0 || _starts.contains(i);
                    if (start) piece++;
                    final (back, fore) = colors[piece % 2];
                    return Padding(
                      padding: EdgeInsets.only(left: start && i > 0 ? 8 : 0),
                      child: InkWell(
                        key: Key('cut-$i'),
                        onTap: i == 0 ? null : () => setState(() => _starts.contains(i) ? _starts.remove(i) : _starts.add(i)),
                        child: Container(
                          color: back,
                          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
                          child: Text(c, style: TextStyle(fontSize: 18, color: fore)),
                        ),
                      ),
                    );
                  }(),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(key: const Key('cut-ok'), onPressed: () => Navigator.pop(context, ({0, ..._starts}.toList()..sort())), child: const Text('就这么切')),
      ],
    );
  }
}
