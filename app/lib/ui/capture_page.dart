import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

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

  Future<void> _analyze() async {
    final model = Scope.read(context), text = _input.text.trim(), engine = model.engine;
    if (text.isEmpty || engine == null || _busy) return;
    setState(() => _busy = true);
    try {
      final watch = Stopwatch()..start();
      final items = await engine.analyze(text, now: model.ws.now);
      final drafts = [for (final item in items) draftFromItem(model.ws, item, space: model.space)];
      for (final d in drafts) {
        // 模型拿不准的先放收集箱，不替人做决定。
        if (d.kind == DraftKind.task && d.confidence < lowConfidence) d.fields['bucket'] = Bucket.inbox;
      }
      if (!mounted) return;
      setState(() {
        _drafts = drafts;
        _status = '拆成了 ${drafts.length} 件事，用了 ${watch.elapsedMilliseconds} 毫秒';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '没分析成：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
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
    final ws = Scope.read(context).ws;
    final results = [for (final d in drafts) commitDraft(ws, d)];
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
                if (committable.length > 1) FilledButton.tonal(key: const Key('commit-all'), onPressed: () => _commit(committable), child: const Text('全部放进盒子')),
              ],
            ),
          ),
        for (final d in _drafts)
          _DraftCard(d, onCommit: () => _commit([d]), onEdit: () => _edit(d), onDrop: () => setState(() => _drafts.remove(d))),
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
            trailing: MoveMenu(current: t.bucket, options: Bucket.all, labels: Bucket.labels, icons: bucketIcons, onMove: (b) => model.ws.updateTask(t.id, {'bucket': b})),
          ),
      ],
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard(this.draft, {required this.onCommit, required this.onEdit, required this.onDrop});
  final Draft draft;
  final VoidCallback onCommit, onEdit, onDrop;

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
            Text(headline, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            ...body,
            if (d.confidence < lowConfidence && d.kind == DraftKind.task)
              Padding(padding: const EdgeInsets.only(top: 6), child: Tag('模型把握不大，先放收集箱', icon: Icons.help_outline, color: scheme.tertiary)),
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
