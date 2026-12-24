import 'package:flutter/services.dart';
import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/files.dart';
import 'common.dart';
import 'task_card.dart';
import 'task_editor.dart';

/// 日程：所有有时间的事按天排开。日历的导入、导出、写入系统日历、订阅地址都在这里。
class AgendaPage extends StatelessWidget {
  const AgendaPage({super.key});

  Future<void> _export(BuildContext context) async {
    final model = Scope.read(context);
    final name = model.space == null ? '机心' : '机心 · ${model.ws.space(model.space)!.name}';
    try {
      final result = await saveIcs(exportIcs(model.ws, space: model.space, calendarName: name));
      if (result != null && context.mounted) toast(context, result);
    } catch (e) {
      if (context.mounted) toast(context, '导出失败：$e');
    }
  }

  Future<void> _import(BuildContext context) async {
    final model = Scope.read(context);
    try {
      final text = await pickIcs();
      if (text == null || !context.mounted) return;
      if (!text.contains('BEGIN:VCALENDAR')) return toast(context, '这不是日历文件（.ics）');
      final r = importIcs(model.ws, text, space: model.space ?? model.ws.spaces.firstOrNull?.id);
      toast(context, [
        '新增 ${r.added} 条，更新 ${r.updated} 条',
        if (r.recurring.isNotEmpty) '${r.recurring.length} 个重复事件只取了第一次',
        if (r.skipped > 0) '${r.skipped} 个没有时间的跳过了',
      ].join('；'));
    } catch (e) {
      if (context.mounted) toast(context, '导入失败：$e');
    }
  }

  Future<void> _push(BuildContext context) async {
    final model = Scope.read(context);
    if (!model.ws.spaces.any((s) => s.calendar != null)) return toast(context, '先到「设置 → 空间」里给空间选一个系统日历');
    try {
      final n = await model.calendars.push(model.ws);
      if (context.mounted) toast(context, n == 0 ? '系统日历已经是最新的' : '系统日历里更新了 $n 个事件');
    } catch (e) {
      if (context.mounted) toast(context, '$e');
    }
  }

  void _feed(BuildContext context) {
    final model = Scope.read(context);
    final url = model.feedUrl(space: model.space);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('订阅地址'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('把这个地址填进日历软件的「按网址订阅」里，苹果、Google、Outlook 都支持。订阅是只读的，多久刷新一次由日历软件决定，Google 可能要几个小时。'),
            const SizedBox(height: 12),
            SelectableText(url, key: const Key('feed-url')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
          FilledButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: url));
              Navigator.pop(context);
            },
            child: const Text('复制'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), ws = model.ws, theme = Theme.of(context), scheme = theme.colorScheme;
    final today = When.date(ws.now);
    final groups = <String, List<Task>>{};
    for (final t in ws.agenda(space: model.space)) {
      final day = When.dayOf(t.anchor!);
      (groups[day.compareTo(today) < 0 ? '' : day] ??= []).add(t);
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(key: const Key('add-event'), heroTag: 'add-event', onPressed: () => newTask(context, defaults: {'bucket': Bucket.calendar}), icon: const Icon(Icons.add), label: const Text('日程')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 8,
              children: [
                OutlinedButton.icon(key: const Key('export-ics'), onPressed: () => _export(context), icon: const Icon(Icons.ios_share, size: 18), label: const Text('导出 .ics')),
                OutlinedButton.icon(key: const Key('import-ics'), onPressed: () => _import(context), icon: const Icon(Icons.file_open_outlined, size: 18), label: const Text('导入 .ics')),
                if (model.calendars.supported) OutlinedButton.icon(key: const Key('push-calendar'), onPressed: () => _push(context), icon: const Icon(Icons.event_available, size: 18), label: const Text('写入系统日历')),
                if (model.syncOn) OutlinedButton.icon(key: const Key('feed'), onPressed: () => _feed(context), icon: const Icon(Icons.rss_feed, size: 18), label: const Text('订阅地址')),
              ],
            ),
          ),
          if (groups.isEmpty) const Padding(padding: EdgeInsets.only(top: 48), child: EmptyHint(icon: Icons.event_outlined, text: '没有带时间的事。\n给任务加上时间块、截止或计划，它就会出现在这里。')),
          for (final MapEntry(key: day, value: tasks) in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 20, bottom: 4),
              child: Text(
                day.isEmpty ? '已经过了' : '${When.human(day, ws.now)}${day == today || When.parse(day)!.difference(When.parse(today)!).inDays > 6 ? '' : '　${When.parse(day)!.month}月${When.parse(day)!.day}日'}',
                style: theme.textTheme.titleMedium?.copyWith(color: day.isEmpty ? scheme.error : (day == today ? scheme.primary : null)),
              ),
            ),
            for (final t in tasks) TaskCard(t, key: ValueKey(t.id), showSpace: model.space == null, showBucket: true),
          ],
        ],
      ),
    );
  }
}
