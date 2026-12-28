import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import 'common.dart';
import 'task_editor.dart';

/// 任务身上的小标签：时间、等谁、项目、空间等。草稿卡片和任务卡片共用，所以吃的是字段表。
List<Widget> fieldTags(BuildContext context, Map<String, Object?> f, {bool showSpace = true, bool showProject = true, bool showBucket = false}) {
  final model = Scope.of(context), ws = model.ws, now = ws.now, scheme = Theme.of(context).colorScheme;
  String? s(String k) => f[k] is String && (f[k] as String).isNotEmpty ? f[k] as String : null;
  final done = f['status'] == Status.done;
  bool late(String when) => !done && (When.hasTime(when) ? when.compareTo(When.dateTime(now)) < 0 : when.compareTo(When.date(now)) < 0);
  final space = ws.space(s('space')), project = ws.project(s('project'));
  return [
    if (showBucket) Tag(Bucket.labels[s('bucket')] ?? '收集箱', icon: bucketIcons[s('bucket') ?? Bucket.inbox]),
    if (s('start') != null) Tag(When.span(s('start')!, s('end'), now), icon: Icons.event_outlined, color: late(s('end') ?? s('start')!) ? scheme.error : scheme.primary),
    if (Recurrence.parse(s('rrule')) case final r?) Tag(r.label, icon: Icons.repeat),
    if (s('due') != null) Tag('截止 ${When.human(s('due')!, now)}', icon: Icons.flag_outlined, color: late(s('due')!) ? scheme.error : null),
    if (s('plan') != null) Tag('计划 ${When.human(s('plan')!, now)}', icon: Icons.today_outlined),
    if (s('waitingFor') != null) Tag('等 ${s('waitingFor')}${s('followUp') == null ? '' : '，${When.human(s('followUp')!, now)}问'}', icon: Icons.hourglass_empty),
    if (s('location') != null) Tag(s('location')!, icon: Icons.place_outlined),
    if (s('context') != null) Tag(s('context')!, icon: Icons.label_outline),
    if (f['estimate'] is num) Tag((f['estimate'] as num) >= 60 ? '${(f['estimate'] as num) / 60 % 1 == 0 ? (f['estimate'] as num) ~/ 60 : (f['estimate'] as num) / 60} 小时' : '${f['estimate']} 分钟', icon: Icons.timelapse),
    if (s('importance') == 'high') Tag('重要', icon: Icons.priority_high, color: scheme.error),
    if (showProject && project != null) Tag(project.name, icon: Icons.folder_outlined),
    if (showSpace && space != null) Tag(space.name, icon: Icons.circle, color: spaceColor(context, space)),
  ];
}

/// 看板、清单、日程里的一张任务卡。点开编辑，左边的圈是完成。
class TaskCard extends StatelessWidget {
  const TaskCard(this.task, {super.key, this.showSpace = true, this.showProject = true, this.showBucket = false, this.trailing});
  final Task task;
  final bool showSpace, showProject, showBucket;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final tags = fieldTags(context, task.fields, showSpace: showSpace, showProject: showProject, showBucket: showBucket);
    return Card.outlined(
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => editTask(context, task),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconButton(
                key: Key('done-${task.title}'),
                tooltip: task.done ? '改回没做完' : '完成',
                visualDensity: VisualDensity.compact,
                icon: Icon(task.done ? Icons.check_circle : Icons.radio_button_unchecked, color: task.done ? scheme.primary : scheme.outline),
                onPressed: () => Scope.read(context).ws.updateTask(task.id, {'status': task.done ? Status.todo : Status.done}),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 7, bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title.isEmpty ? '（没有标题）' : task.title,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          decoration: task.done ? TextDecoration.lineThrough : null,
                          color: task.done ? scheme.onSurfaceVariant : null,
                        ),
                      ),
                      if (tags.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Wrap(spacing: 10, runSpacing: 2, children: tags)),
                    ],
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}

/// 「移到…」菜单：窄屏上代替拖拽。
class MoveMenu extends StatelessWidget {
  const MoveMenu({super.key, required this.current, required this.options, required this.labels, required this.onMove, this.icons});
  final String current;
  final List<String> options;
  final Map<String, String> labels;
  final Map<String, IconData>? icons;
  final void Function(String) onMove;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: '移到',
    icon: const Icon(Icons.more_vert),
    onSelected: onMove,
    itemBuilder: (context) => [
      for (final o in options)
        if (o != current)
          PopupMenuItem(
            value: o,
            child: Row(children: [if (icons != null) ...[Icon(icons![o], size: 20), const SizedBox(width: 12)], Text('移到${labels[o]}')]),
          ),
    ],
  );
}
