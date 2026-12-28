import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import 'common.dart';
import 'when_picker.dart';

/// 编辑的结果。
sealed class EditResult {}

class Saved extends EditResult {
  Saved(this.fields);
  final Map<String, Object?> fields;
}

class Deleted extends EditResult {}

/// 打开编辑面板，改一份字段表。草稿和已有任务共用。取消返回 null。
Future<EditResult?> editFields(BuildContext context, Map<String, Object?> fields, {required String heading, bool existing = false}) => showModalBottomSheet<EditResult>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 640),
  builder: (_) => _Editor(fields: fields, heading: heading, existing: existing),
);

// 用户手动改了空间，就记住「这个人属于这个空间」，下次提到他自动归过去。
void _learn(Workspace ws, Map<String, Object?> before, Map<String, Object?> after) {
  final person = after['waitingFor'], space = after['space'];
  if (person is String && person.isNotEmpty && space is String && space != before['space']) ws.learnPerson(person, space);
}

/// 编辑一条已有的任务并落库。
Future<void> editTask(BuildContext context, Task task) async {
  final ws = Scope.read(context).ws;
  task = ws.task(task.id) ?? task; // 重复的事在日程里显示的是某一次，要改的是原来那条
  final result = await editFields(context, task.fields, heading: '任务', existing: true);
  switch (result) {
    case Saved(:final fields):
      _learn(ws, task.fields, fields);
      ws.rememberEdit(task, fields);
      ws.updateTask(task.id, fields);
    case Deleted():
      ws.deleteTask(task.id);
    case null:
  }
}

/// 手动新建一条任务。[defaults] 是预填的字段，比如所在的盒子、项目。
Future<void> newTask(BuildContext context, {Map<String, Object?> defaults = const {}}) async {
  final model = Scope.read(context);
  final result = await editFields(context, {'bucket': Bucket.next, 'space': ?model.space, ...defaults}, heading: '新任务');
  if (result is Saved && (result.fields['title'] as String? ?? '').isNotEmpty) {
    _learn(model.ws, const {}, result.fields);
    model.ws.addTask(result.fields);
    // 手写的任务没经过模型，但它归哪个空间、项目，也是一个例子。
    final space = result.fields['space'], project = result.fields['project'];
    if (space != null || project != null) model.ws.teach(result.fields['title'] as String, space: space as String?, project: project as String?);
  }
}

class _Editor extends StatefulWidget {
  const _Editor({required this.fields, required this.heading, required this.existing});
  final Map<String, Object?> fields;
  final String heading;
  final bool existing;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final Map<String, Object?> _f = {...widget.fields};
  late final _title = TextEditingController(text: _s('title'));
  late final _waiting = TextEditingController(text: _s('waitingFor'));
  late final _location = TextEditingController(text: _s('location'));
  late final _notes = TextEditingController(text: _s('notes'));

  String? _s(String k) => _f[k] is String && (_f[k] as String).isNotEmpty ? _f[k] as String : null;

  void _save() {
    String? text(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    _f.addAll({'title': _title.text.trim(), 'waitingFor': text(_waiting), 'location': text(_location), 'notes': text(_notes)});
    // 有了时间块还留在收集箱或下一步，就是该进日程了；反过来从日程里拿掉时间块，回到下一步。
    if (_f['start'] != null && (_f['bucket'] == Bucket.inbox || _f['bucket'] == Bucket.next)) _f['bucket'] = Bucket.calendar;
    if (_f['start'] == null) _f['rrule'] = null;
    if (_f['start'] == null && _f['bucket'] == Bucket.calendar && widget.fields['start'] != null) _f['bucket'] = Bucket.next;
    Navigator.pop(context, Saved(_f));
  }

  Future<void> _pick(WhenKind kind, String startKey, [String? endKey]) async {
    final choice = await pickWhen(context, kind: kind, start: _s(startKey), end: endKey == null ? null : _s(endKey), now: Scope.read(context).ws.now);
    if (choice == null) return;
    setState(() {
      _f[startKey] = choice.start;
      if (endKey != null) _f[endKey] = choice.end;
    });
  }

  Widget _whenRow(WhenKind kind, IconData icon, String startKey, [String? endKey]) {
    final now = Scope.of(context).ws.now, value = _s(startKey), scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: Key('when-${kind.name}'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(icon, color: value == null ? scheme.outline : scheme.primary),
      title: Text(value == null ? kind.label : '${kind.label}　${When.span(value, endKey == null ? null : _s(endKey), now)}'),
      subtitle: value == null ? Text(kind.hint) : null,
      trailing: value == null
          ? const Icon(Icons.chevron_right)
          : IconButton(
              tooltip: '清除',
              icon: const Icon(Icons.close),
              onPressed: () => setState(() {
                _f[startKey] = null;
                if (endKey != null) _f[endKey] = null;
              }),
            ),
      onTap: () => _pick(kind, startKey, endKey),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 6),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
  );

  @override
  Widget build(BuildContext context) {
    final ws = Scope.of(context).ws, theme = Theme.of(context);
    final bucket = _s('bucket') ?? Bucket.inbox;
    final projects = <(Project, int)>[];
    void walk(String? parent, int depth) {
      for (final p in ws.childProjects(parent)) {
        projects.add((p, depth));
        walk(p.id, depth + 1);
      }
    }

    walk(null, 0);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: Text(widget.heading, style: theme.textTheme.titleLarge)),
                if (widget.existing) IconButton(key: const Key('edit-delete'), tooltip: '删除', icon: const Icon(Icons.delete_outline), onPressed: () => Navigator.pop(context, Deleted())),
                FilledButton(key: const Key('edit-save'), onPressed: _save, child: const Text('保存')),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('edit-title'),
              controller: _title,
              autofocus: !widget.existing && _title.text.isEmpty,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '要做什么', border: OutlineInputBorder()),
            ),
            if (_s('raw') != null && _s('raw') != _title.text) Padding(padding: const EdgeInsets.only(top: 6), child: Tag('原话：${_s('raw')}', icon: Icons.format_quote)),
            if (widget.existing) ...[
              _label('做到哪了'),
              SegmentedButton<String>(
                segments: [for (final s in Status.all) ButtonSegment(value: s, label: Text(Status.labels[s]!))],
                selected: {_s('status') ?? Status.todo},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _f['status'] = s.first),
              ),
            ],
            _label('盒子'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final b in Bucket.all)
                  ChoiceChip(
                    key: Key('bucket-$b'),
                    avatar: Icon(bucketIcons[b], size: 18),
                    label: Text(Bucket.labels[b]!),
                    selected: bucket == b,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _f['bucket'] = b),
                  ),
              ],
            ),
            _label('空间'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final s in ws.spaces)
                  ChoiceChip(
                    key: Key('space-${s.id}'),
                    avatar: Icon(Icons.circle, size: 12, color: spaceColor(context, s)),
                    label: Text(s.name),
                    selected: _f['space'] == s.id,
                    showCheckmark: false,
                    onSelected: (on) => setState(() => _f['space'] = on ? s.id : null),
                  ),
              ],
            ),
            _label('时间'),
            _whenRow(WhenKind.block, Icons.event_outlined, 'start', 'end'),
            if (_s('start') != null)
              ListTile(
                key: const Key('edit-repeat'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(Icons.repeat, color: _s('rrule') == null ? theme.colorScheme.outline : theme.colorScheme.primary),
                title: const Text('重复'),
                trailing: DropdownButton<String?>(
                  value: _s('rrule'),
                  underline: const SizedBox.shrink(),
                  onChanged: (rule) => setState(() => _f['rrule'] = rule),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('不重复')),
                    for (final e in commonRules.entries) DropdownMenuItem(value: e.value, child: Text(e.key)),
                    if (_s('rrule') case final r? when !commonRules.containsValue(r)) DropdownMenuItem(value: r, child: Text(Recurrence.parse(r)?.label ?? '自定义')),
                  ],
                ),
              ),
            _whenRow(WhenKind.due, Icons.flag_outlined, 'due'),
            _whenRow(WhenKind.plan, Icons.today_outlined, 'plan'),
            if (bucket == Bucket.waiting || _s('waitingFor') != null) ...[
              _label('等谁'),
              TextField(key: const Key('edit-waiting'), controller: _waiting, decoration: const InputDecoration(hintText: '在等谁的回复', border: OutlineInputBorder(), isDense: true)),
              _whenRow(WhenKind.followUp, Icons.hourglass_empty, 'followUp'),
            ],
            if (projects.isNotEmpty) ...[
              _label('项目'),
              DropdownMenu<String?>(
                key: const Key('edit-project'),
                initialSelection: ws.project(_s('project'))?.id,
                expandedInsets: EdgeInsets.zero,
                leadingIcon: const Icon(Icons.folder_outlined),
                onSelected: (id) => setState(() => _f['project'] = id),
                dropdownMenuEntries: [
                  const DropdownMenuEntry(value: null, label: '不属于项目'),
                  for (final (p, depth) in projects) DropdownMenuEntry(value: p.id, label: '${'　' * depth}${p.name}'),
                ],
              ),
            ],
            _label('要多久'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (m, label) in const [(2, '2 分钟'), (10, '10 分钟'), (30, '半小时'), (60, '1 小时'), (120, '2 小时'), (240, '半天')])
                  ChoiceChip(label: Text(label), selected: _f['estimate'] == m, showCheckmark: false, onSelected: (on) => setState(() => _f['estimate'] = on ? m : null)),
              ],
            ),
            _label('其他'),
            TextField(controller: _location, decoration: const InputDecoration(labelText: '地点', border: OutlineInputBorder(), isDense: true, prefixIcon: Icon(Icons.place_outlined))),
            const SizedBox(height: 12),
            TextField(controller: _notes, minLines: 2, maxLines: 6, decoration: const InputDecoration(labelText: '备注', border: OutlineInputBorder(), alignLabelWithHint: true)),
          ],
        ),
      ),
    );
  }
}
