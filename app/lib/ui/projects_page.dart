import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import 'board_page.dart';
import 'common.dart';
import 'task_editor.dart';

Future<void> _addProject(BuildContext context, {String? parent}) async {
  final model = Scope.read(context);
  final name = await askText(context, title: parent == null ? '新项目' : '新子项目', hint: '做成什么事', action: '建立');
  if (name == null || name.isEmpty) return;
  model.ws.addProject({'name': name, 'parent': ?parent, 'space': model.ws.project(parent)?.space ?? model.space ?? model.ws.spaces.firstOrNull?.id});
}

/// 项目：一步做不完的事。每个项目亮出它的下一步，没有下一步的标出来。
class ProjectsPage extends StatelessWidget {
  const ProjectsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), ws = model.ws;
    final tops = ws.childProjects(null, space: model.space);
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(key: const Key('add-project'), heroTag: 'add-project', onPressed: () => _addProject(context), icon: const Icon(Icons.add), label: const Text('项目')),
      body: tops.isEmpty
          ? const EmptyHint(icon: Icons.folder_outlined, text: '还没有项目。\n录入时说到一步做不完的事，会建议建成项目。')
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                for (final p in tops) ...[
                  _ProjectTile(p),
                  for (final c in ws.childProjects(p.id)) Padding(padding: const EdgeInsets.only(left: 28), child: _ProjectTile(c)),
                ],
              ],
            ),
    );
  }
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile(this.project);
  final Project project;

  @override
  Widget build(BuildContext context) {
    final ws = Scope.of(context).ws, theme = Theme.of(context), scheme = theme.colorScheme;
    final tasks = ws.tasksUnder(project.id), done = tasks.where((t) => t.done).length;
    final next = ws.nextAction(project.id), space = ws.space(project.space);
    final active = project.status == ProjectStatus.active;
    return Card.outlined(
      key: Key('project-${project.name}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ProjectPage(project.id))),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.circle, size: 12, color: spaceColor(context, space)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(project.name, style: theme.textTheme.titleMedium)),
                  if (!active) Tag(ProjectStatus.labels[project.status]!),
                  if (tasks.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 8), child: Text('$done/${tasks.length}', style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant))),
                ],
              ),
              if (tasks.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: LinearProgressIndicator(value: done / tasks.length, borderRadius: BorderRadius.circular(4))),
              const SizedBox(height: 10),
              if (next != null)
                Tag('下一步：${next.title}', icon: Icons.bolt_outlined, color: scheme.primary)
              else if (active)
                Tag(tasks.length == done && tasks.isNotEmpty ? '都做完了，可以收尾' : '没有下一步，卡住了', icon: Icons.error_outline, color: scheme.error),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个项目里面：子项目，加上按「待办 / 进行中 / 完成」分列的任务看板。
class ProjectPage extends StatelessWidget {
  const ProjectPage(this.id, {super.key});
  final String id;

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), ws = model.ws, p = ws.project(id);
    if (p == null) return Scaffold(appBar: AppBar(), body: const EmptyHint(icon: Icons.folder_off_outlined, text: '这个项目已经删掉了'));
    final theme = Theme.of(context), tasks = ws.tasksIn(id), children = ws.childProjects(id);
    return Scaffold(
      appBar: AppBar(
        title: Text(p.name),
        actions: [
          PopupMenuButton<String>(
            key: const Key('project-menu'),
            onSelected: (action) async {
              switch (action) {
                case 'rename':
                  final name = await askText(context, title: '改名', initial: p.name);
                  if (name != null && name.isNotEmpty) ws.updateProject(id, {'name': name});
                case 'outcome':
                  final outcome = await askText(context, title: '做成什么样算完', initial: p.outcome ?? '');
                  if (outcome != null) ws.updateProject(id, {'outcome': outcome.isEmpty ? null : outcome});
                case 'teach':
                  final examples = await askExamples(context, name: p.name, count: ws.lessons.where((l) => l.project == id).length);
                  for (final e in examples) {
                    ws.teach(e, project: id, space: p.space);
                  }
                  if (examples.isNotEmpty && context.mounted) toast(context, '记住了 ${examples.length} 个例子');
                case 'sub':
                  await _addProject(context, parent: id);
                case 'delete':
                  if (await confirm(context, title: '删除「${p.name}」？', body: '里面的任务和子项目不会删，会上移一层。', action: '删除')) {
                    ws.deleteProject(id);
                    if (context.mounted) Navigator.pop(context);
                  }
                default:
                  ws.updateProject(id, {'status': action});
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(value: 'rename', child: Text('改名')),
              const PopupMenuItem(value: 'outcome', child: Text('写下做成什么样算完')),
              const PopupMenuItem(key: Key('project-teach'), value: 'teach', child: Text('教它认这个项目')),
              if (ws.canHaveChildren(id)) const PopupMenuItem(value: 'sub', child: Text('加子项目')),
              const PopupMenuDivider(),
              for (final s in ProjectStatus.labels.entries)
                if (s.key != p.status) PopupMenuItem(value: s.key, child: Text('标为${s.value}')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'delete', child: Text('删除项目')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(key: const Key('add-project-task'), heroTag: 'add-project-task', onPressed: () => newTask(context, defaults: {'project': id, 'space': p.space}), icon: const Icon(Icons.add), label: const Text('任务')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (p.outcome != null || ws.project(p.parent) != null || children.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (ws.project(p.parent) case final up?) Tag('属于 ${up.name}', icon: Icons.subdirectory_arrow_right),
                  if (p.outcome != null) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text('做成：${p.outcome}', style: theme.textTheme.bodyLarge)),
                  if (children.isNotEmpty)
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final c in children)
                          ActionChip(
                            avatar: const Icon(Icons.folder_outlined, size: 18),
                            label: Text('${c.name} · ${ws.tasksUnder(c.id).where((t) => !t.done).length}'),
                            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ProjectPage(c.id))),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          Expanded(
            child: tasks.isEmpty
                ? const EmptyHint(icon: Icons.checklist, text: '这个项目里还没有任务。\n先写下第一步。')
                : Board(
                    showProject: false,
                    showBucket: true,
                    columns: [for (final s in Status.all) (id: s, label: Status.labels[s]!, icon: null, tasks: tasks.where((t) => t.status == s).toList())],
                    onMove: (t, status) => ws.updateTask(t.id, {'status': status}),
                    onAdd: (status) => newTask(context, defaults: {'project': id, 'space': p.space, 'status': status}),
                  ),
          ),
        ],
      ),
    );
  }
}
