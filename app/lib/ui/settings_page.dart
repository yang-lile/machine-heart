import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

import '../app_model.dart';
import '../learning.dart';
import '../selftest.dart';
import 'account_form.dart';
import 'common.dart';
import '../platform/device_calendar.dart';
import '../platform/files.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String? _selfTest;
  var _testing = false;
  List<({String id, String name})>? _calendars;

  Future<void> _runSelfTest() async {
    final engine = Scope.read(context).engine;
    if (engine == null) return;
    setState(() {
      _testing = true;
      _selfTest = '自检中…';
    });
    final r = await runSelfTest(engine, onProgress: (done, total) => mounted ? setState(() => _selfTest = '自检中 $done/$total') : null);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _selfTest = r.passed
          ? '自检通过：${r.total} 句都和参考结果一致，平均每句 ${r.msPerSentence.toStringAsFixed(1)} 毫秒'
          : '自检发现 ${r.mismatches.length}/${r.total} 句不一致，例如：${r.mismatches.take(3).join('；')}';
    });
  }

  Future<void> _changePassword(BuildContext context) async {
    final model = Scope.read(context);
    final old = TextEditingController(), next = TextEditingController();
    String? error;
    final done = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('改密码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(key: const Key('password-old'), controller: old, obscureText: true, decoration: const InputDecoration(labelText: '现在的密码')),
              TextField(key: const Key('password-new'), controller: next, obscureText: true, decoration: const InputDecoration(labelText: '新密码（至少 8 位）')),
              const SizedBox(height: 12),
              Text(error ?? '改完后其他设备要重新登录，日历订阅地址也会换。', style: TextStyle(color: error == null ? null : Theme.of(context).colorScheme.error)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
            FilledButton(
              key: const Key('password-save'),
              onPressed: () async {
                final e = await model.changePassword(old.text, next.text);
                if (!context.mounted) return;
                e == null ? Navigator.pop(context, true) : setState(() => error = e);
              },
              child: const Text('改'),
            ),
          ],
        ),
      ),
    );
    if (done == true && context.mounted) toast(context, '密码改好了');
  }

  Future<void> _loadCalendars() async {
    final model = Scope.read(context);
    try {
      final list = await model.calendars.list();
      if (mounted) setState(() => _calendars = list);
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  Future<void> _chooseCalendar(Space space) async {
    final model = Scope.read(context);
    if (_calendars == null) await _loadCalendars();
    final calendars = _calendars, link = model.ws.calendarLinks[space.id];
    if (calendars == null || !mounted) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('「${space.name}」的日程写进哪个日历'),
        children: [
          for (final c in calendars)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, c.id),
              child: Row(children: [Icon(link?.calendar == c.id ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 20), const SizedBox(width: 12), Expanded(child: Text(c.name))]),
            ),
          SimpleDialogOption(key: const Key('calendar-new'), onPressed: () => Navigator.pop(context, '+'), child: const Row(children: [Icon(Icons.add, size: 20), SizedBox(width: 12), Text('新建一个日历')])),
          if (link != null) SimpleDialogOption(onPressed: () => Navigator.pop(context, '-'), child: const Row(children: [Icon(Icons.block, size: 20), SizedBox(width: 12), Text('不写入系统日历')])),
        ],
      ),
    );
    if (picked == null) return;
    try {
      if (picked == '-') {
        model.ws.linkCalendar(space.id, null);
      } else if (picked == '+') {
        model.ws.linkCalendar(space.id, (calendar: await model.calendars.create('机心 · ${space.name}'), adopt: true));
      } else {
        // 原有的日历里可能有几百条日程，要不要收进来得问一声。
        final adopt = mounted && await confirm(context, title: '把这个日历里的日程也收进来？', body: '选「收进来」，里面原有的、以后在那里新建的日程，都会出现在机心的「${space.name}」里。选「取消」就只把机心的日程写过去，并跟踪写过去的这些。', action: '收进来');
        model.ws.linkCalendar(space.id, (calendar: picked, adopt: adopt));
      }
      if (mounted) setState(() {});
      model.syncCalendarsSoon();
      if (picked == '+') await _loadCalendars();
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), ws = model.ws, theme = Theme.of(context), scheme = theme.colorScheme;
    Widget heading(String text) => Padding(padding: const EdgeInsets.only(top: 24, bottom: 8), child: Text(text, style: theme.textTheme.titleMedium));
    final syncLine = switch (model.syncState) {
      SyncState.off => '没有开同步，数据只在这台设备上',
      SyncState.syncing => '同步中…',
      SyncState.failed => '同步失败：${model.syncError}',
      SyncState.idle => model.lastSync == null ? '已连接' : '已同步，${When.human(When.dateTime(model.lastSync!), DateTime.now())}',
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 48),
      children: [
        heading('账号和同步'),
        if (!model.signedIn) ...[
          Text(
            model.syncState == SyncState.failed ? model.syncError! : '自己部署一台服务器，各设备登录同一个账号就能同步。不登录也能用，数据只在本机。登录后，这台设备上已有的内容会并入该账号。',
            key: const Key('sync-line'),
            style: TextStyle(color: model.syncState == SyncState.failed ? scheme.error : scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          const AccountForm(),
        ] else ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.account_circle_outlined),
            title: Text(model.account, key: const Key('account-current')),
            subtitle: Text(model.serverUrl),
          ),
          Text(syncLine, key: const Key('sync-line'), style: TextStyle(color: model.syncState == SyncState.failed ? scheme.error : scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(key: const Key('sync-now'), onPressed: model.sync, child: const Text('立即同步')),
              OutlinedButton(key: const Key('change-password'), onPressed: () => _changePassword(context), child: const Text('改密码')),
              OutlinedButton(
                key: const Key('sign-out'),
                onPressed: () async {
                  if (await confirm(context, title: '退出登录？', body: model.serverFixed ? '退出后要重新登录才能看到数据。' : '这台设备上的数据会留着，只是不再同步。', action: '退出')) await model.signOut();
                },
                child: const Text('退出登录'),
              ),
            ],
          ),
        ],
        if (model.signedIn) ...[
          heading('在日历应用里使用'),
          Text('iPhone、iPad 和 Mac 自带的日历能直接连机心，两边随时互通：在系统「设置 → 日历 → 账户 → 添加账户 → 其他 → CalDAV」里填下面这些。Android 用 DAVx⁵ 连，小米日历、Google 日历就都能看到。', style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          SelectableText('服务器　${Uri.tryParse(model.serverUrl)?.authority ?? model.serverUrl}\n用户名　${model.account}\n密码　　机心的登录密码', key: const Key('caldav-info')),
          if (ws.calendarLinks.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('这台手机上已经让机心直接写系统日历了。再加 CalDAV 账户，同一件事会出现两份，二选一就好。', style: TextStyle(color: scheme.error))),
        ],
        heading('空间'),
        Text('这件事是以什么身份做的。上面的筛选、日历的去向都按它分。', style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 4),
        for (final s in ws.spaces)
          ListTile(
            key: Key('space-row-${s.name}'),
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.circle, color: spaceColor(context, s)),
            title: Text(s.name),
            subtitle: !model.calendars.supported
                ? null
                : Text(ws.calendarLinks[s.id] == null ? '不同步系统日历' : '系统日历：${_calendars?.where((c) => c.id == ws.calendarLinks[s.id]!.calendar).firstOrNull?.name ?? '已选择'}'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (model.calendars.supported) IconButton(key: Key('space-calendar-${s.name}'), tooltip: '选系统日历', icon: const Icon(Icons.event_outlined), onPressed: () => _chooseCalendar(s)),
                IconButton(
                  key: Key('space-teach-${s.name}'),
                  tooltip: '教它认',
                  icon: const Icon(Icons.school_outlined),
                  onPressed: () async {
                    final examples = await askExamples(context, name: s.name, count: ws.lessons.where((l) => l.space == s.id).length);
                    for (final e in examples) {
                      ws.teach(e, space: s.id);
                    }
                    if (examples.isNotEmpty && context.mounted) toast(context, '记住了 ${examples.length} 个例子');
                  },
                ),
                IconButton(
                  tooltip: '改名',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () async {
                    final name = await askText(context, title: '空间改名', initial: s.name);
                    if (name != null && name.isNotEmpty) ws.set('space', s.id, {'name': name});
                  },
                ),
                IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (!await confirm(context, title: '删除空间「${s.name}」？', body: '里面的任务和项目不会删，只是不再属于任何空间。', action: '删除')) return;
                    if (model.space == s.id) model.space = null;
                    ws.deleteSpace(s.id);
                  },
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('add-space'),
            icon: const Icon(Icons.add),
            label: const Text('加一个空间'),
            onPressed: () async {
              final name = await askText(context, title: '新空间', hint: '比如：副业、社团', action: '添加');
              if (name != null && name.isNotEmpty) ws.addSpace(name);
            },
          ),
        ),
        heading('越用越准'),
        const _LearningPanel(),
        heading('模型'),
        Text(
          model.engine == null ? (model.engineError == null ? '加载中…' : '没能加载：${model.engineError}') : '${model.engine!.label}，模型 ${model.engine!.modelVersion}。拆句子、分盒子、认时间和人的是一个 880 万参数的小模型。',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(key: const Key('selftest'), onPressed: model.engine == null || _testing ? null : _runSelfTest, icon: const Icon(Icons.fact_check_outlined, size: 18), label: const Text('自检')),
        ),
        if (_selfTest != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_selfTest!, key: const Key('selftest-result'))),
        heading('关于'),
        Text(
          '机心 · machine heart\n「有机械者必有机事，有机事者必有机心。」——《庄子·天地》\n取巧的心思本是贬义，这个应用就是那条捷径本身。',
          style: TextStyle(color: scheme.onSurfaceVariant, height: 1.6),
        ),
      ],
    );
  }
}

const _headNames = {
  'intent': '意思',
  'act': '要做的事还是资料',
  'single': '一步能不能做完',
  'two': '两分钟内能不能做完',
  'mine': '该谁做',
  'spec': '有没有约定时间',
  'ctx': '情境',
  'est': '时长',
  'domain': '工作还是生活',
  'imp': '重要度',
  'title': '标题',
  'seg': '切分',
};

/// 学了多少、上次重训的结果，以及重训和忘掉的入口。
class _LearningPanel extends StatelessWidget {
  const _LearningPanel();

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), l = model.learner, scheme = Theme.of(context).colorScheme, muted = TextStyle(color: scheme.onSurfaceVariant);
    final last = l.last, adopted = [for (final r in last?.report ?? const []) if (r.adopted) r];
    final String training;
    if (l.progress case final p?) {
      training = p < 1 ? '重训中，准备样本 ${(p * 100).round()}%…' : '重训中，正在计算…';
    } else if (l.trainError != null) {
      training = '重训没成功：${l.trainError}';
    } else if (last != null) {
      training = '${When.human(When.dateTime(last.at), model.ws.now)}用 ${last.lessons} 句重训过。${adopted.isEmpty ? '没有哪一项明显变好，所以还用出厂的。' : '变准后换上的：${adopted.map((r) => '${_headNames[r.name]}（验证时多对 ${r.fixed - r.broken} 句）').join('、')}。'}';
    } else {
      training = l.known < Learner.firstTraining ? '再记 ${Learner.firstTraining - l.known} 句就可以重训模型。' : '还没有重训过。';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('记住了 ${l.known} 句，其中你纠正过 ${l.corrected} 处。遇到差不多的句子、又犯同样的错时，会照你的改法来。', key: const Key('learn-count'), style: muted),
        if (l.canTrain) ...[
          const SizedBox(height: 8),
          Text(training, key: const Key('learn-training'), style: l.trainError == null ? muted : TextStyle(color: scheme.error)),
          if (l.progress case final p?) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: LinearProgressIndicator(value: p < 1 ? p : null)),
          SwitchListTile(
            key: const Key('learn-auto'),
            contentPadding: EdgeInsets.zero,
            title: const Text('自动重训'),
            subtitle: const Text('每多记 ${Learner.nextTraining} 句，在后台重训一次'),
            value: l.auto,
            onChanged: (on) => l.auto = on,
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            if (l.canTrain) FilledButton.tonal(key: const Key('learn-train'), onPressed: l.progress != null || l.known < Learner.firstTraining ? null : l.train, child: const Text('现在重训')),
            OutlinedButton(
              key: const Key('learn-export'),
              onPressed: l.known == 0
                  ? null
                  : () async {
                      try {
                        final where = await saveText(l.exportLessons(), name: 'machine-heart-lessons.jsonl', mimeType: 'application/x-ndjson');
                        if (where != null && context.mounted) toast(context, where);
                      } catch (e) {
                        if (context.mounted) toast(context, '导出失败：$e');
                      }
                    },
              child: const Text('导出'),
            ),
            OutlinedButton(
              key: const Key('learn-forget'),
              onPressed: l.known == 0 || l.progress != null
                  ? null
                  : () async {
                      if (await confirm(context, title: '忘掉学过的一切？', body: '判断会变回出厂的样子，已有的任务不受影响。登录了账号的话，其他设备也会一起忘掉。', action: '忘掉')) await l.forget();
                    },
              child: const Text('全部忘掉'),
            ),
          ],
        ),
      ],
    );
  }
}
