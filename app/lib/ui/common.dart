import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import '../app_model.dart';

/// 把 [AppModel] 传给整棵界面树，它一变就重建用到它的部件。
class Scope extends InheritedNotifier<AppModel> {
  const Scope({super.key, required AppModel model, required super.child}) : super(notifier: model);

  static AppModel of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Scope>()!.notifier!;

  /// 只取用、不订阅。回调里用。
  static AppModel read(BuildContext context) => context.getInheritedWidgetOfExactType<Scope>()!.notifier!;
}

const _spaceSeeds = [Color(0xFF2F6F4F), Color(0xFF3D5A99), Color(0xFFB0562B), Color(0xFF7B4FA3), Color(0xFF8A7A1F), Color(0xFF1F7A8C)];

/// 空间的代表色，跟着明暗主题走。
Color spaceColor(BuildContext context, Space? space) {
  if (space == null) return Theme.of(context).colorScheme.outline;
  return ColorScheme.fromSeed(seedColor: _spaceSeeds[space.color % _spaceSeeds.length], brightness: Theme.of(context).brightness).primary;
}

const bucketIcons = {
  Bucket.inbox: Icons.inbox_outlined,
  Bucket.next: Icons.bolt_outlined,
  Bucket.waiting: Icons.hourglass_empty,
  Bucket.calendar: Icons.event_outlined,
  Bucket.someday: Icons.nights_stay_outlined,
  Bucket.reference: Icons.bookmark_outline,
  Bucket.trash: Icons.delete_outline,
};

void toast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), behavior: SnackBarBehavior.floating));
}

/// 问一行字。取消返回 null。
Future<String?> askText(BuildContext context, {required String title, String initial = '', String? hint, String action = '确定'}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        key: const Key('ask-text'),
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder()),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: Text(action)),
      ],
    ),
  );
}

/// 教它认一个空间或项目：一行一个例子。[name] 是分类的名字，[count] 是已经有几个例子。返回新写的例子。
Future<List<String>> askExamples(BuildContext context, {required String name, required int count}) async {
  final controller = TextEditingController();
  final text = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('教它认「$name」'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('写几句属于「$name」的话，一行一句，三句起，越多越准。平时把任务放进来也算例子，现在有 $count 个。'),
          const SizedBox(height: 12),
          TextField(key: const Key('teach-text'), controller: controller, autofocus: true, minLines: 4, maxLines: 8, decoration: const InputDecoration(border: OutlineInputBorder())),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(key: const Key('teach-save'), onPressed: () => Navigator.pop(context, controller.text), child: const Text('教给它')),
      ],
    ),
  );
  return [for (final line in (text ?? '').split('\n')) if (line.trim().isNotEmpty) line.trim()];
}

Future<bool> confirm(BuildContext context, {required String title, String? body, String action = '确定'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: body == null ? null : Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    ) ??
    false;

/// 空状态：一个图标一句话。
class EmptyHint extends StatelessWidget {
  const EmptyHint({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: scheme.outline),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

/// 小标签：图标加一小段字。任务卡片上用。
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.icon, this.color});
  final String text;
  final IconData? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[Icon(icon, size: 14, color: c), const SizedBox(width: 3)],
        Flexible(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: c)),
        ),
      ],
    );
  }
}
