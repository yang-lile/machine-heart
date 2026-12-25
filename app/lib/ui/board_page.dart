import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import 'common.dart';
import 'task_card.dart';
import 'task_editor.dart';

/// 一列看板的定义：编号、标题、里面的任务。
typedef BoardColumn = ({String id, String label, IconData? icon, List<Task> tasks});

/// 看板：几列卡片，拖过去或用菜单移过去。宽屏并排，窄屏一列一页。
/// 分区看板和项目看板共用，区别只在列是什么、移动时改哪个字段。
class Board extends StatelessWidget {
  const Board({super.key, required this.columns, required this.onMove, required this.onAdd, this.showProject = true, this.showBucket = false});
  final List<BoardColumn> columns;

  /// 把任务移到某一列。
  final void Function(Task task, String column) onMove;

  /// 在某一列里新建。
  final void Function(String column) onAdd;
  final bool showProject, showBucket;

  @override
  Widget build(BuildContext context) {
    final labels = {for (final c in columns) c.id: c.label}, icons = {for (final c in columns) if (c.icon != null) c.id: c.icon!};
    Widget card(Task t) => TaskCard(
      t,
      showSpace: Scope.of(context).space == null,
      showProject: showProject,
      showBucket: showBucket,
      trailing: MoveMenu(current: columns.firstWhere((c) => c.tasks.any((x) => x.id == t.id)).id, options: [for (final c in columns) c.id], labels: labels, icons: icons.isEmpty ? null : icons, onMove: (to) => onMove(t, to)),
    );

    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 720) {
          return DefaultTabController(
            length: columns.length,
            child: Column(
              children: [
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [for (final c in columns) Tab(key: Key('tab-${c.id}'), text: c.tasks.isEmpty ? c.label : '${c.label} ${c.tasks.length}')],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      for (final c in columns)
                        c.tasks.isEmpty
                            ? EmptyHint(icon: c.icon ?? Icons.view_column_outlined, text: '「${c.label}」里没有东西')
                            : ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 96), children: [for (final t in c.tasks) KeyedSubtree(key: ValueKey(t.id), child: card(t))]),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        final width = ((box.maxWidth - 24) / columns.length).clamp(260.0, 360.0);
        return ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          children: [
            for (final c in columns)
              SizedBox(
                width: width,
                child: _Column(column: c, card: card, onDrop: (t) => onMove(t, c.id), onAdd: () => onAdd(c.id)),
              ),
          ],
        );
      },
    );
  }
}

class _Column extends StatelessWidget {
  const _Column({required this.column, required this.card, required this.onDrop, required this.onAdd});
  final BoardColumn column;
  final Widget Function(Task) card;
  final void Function(Task) onDrop;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return DragTarget<Task>(
      key: Key('column-${column.id}'),
      onWillAcceptWithDetails: (d) => !column.tasks.any((t) => t.id == d.data.id),
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) => Card.filled(
        margin: const EdgeInsets.symmetric(horizontal: 6),
        color: candidates.isNotEmpty ? scheme.secondaryContainer : scheme.surfaceContainerLow,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
              child: Row(
                children: [
                  if (column.icon != null) ...[Icon(column.icon, size: 20, color: scheme.onSurfaceVariant), const SizedBox(width: 8)],
                  Expanded(child: Text(column.label, style: theme.textTheme.titleMedium)),
                  Text('${column.tasks.length}', style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
                  IconButton(tooltip: '在这里新建', icon: const Icon(Icons.add), onPressed: onAdd),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                children: [
                  for (final t in column.tasks)
                    Draggable<Task>(
                      key: ValueKey(t.id),
                      data: t,
                      feedback: SizedBox(width: 280, child: Material(type: MaterialType.transparency, child: Opacity(opacity: 0.9, child: card(t)))),
                      childWhenDragging: Opacity(opacity: 0.35, child: card(t)),
                      child: card(t),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 按盒子分列的看板。
class BoardPage extends StatelessWidget {
  const BoardPage({super.key});

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), ws = model.ws;
    return Board(
      columns: [for (final b in Bucket.all) (id: b, label: Bucket.labels[b]!, icon: bucketIcons[b], tasks: ws.inBucket(b, space: model.space))],
      onMove: (t, bucket) {
        ws.rememberEdit(t, {'bucket': bucket});
        ws.updateTask(t.id, {'bucket': bucket});
      },
      onAdd: (bucket) => newTask(context, defaults: {'bucket': bucket}),
    );
  }
}
