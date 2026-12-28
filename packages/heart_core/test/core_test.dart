import 'dart:convert';

import 'package:heart_core/heart_core.dart';
import 'package:test/test.dart';

final _fixedNow = DateTime(2026, 12, 24, 10);

Workspace _ws(String node, {CellStore? store, int Function()? clock}) => Workspace(store ?? MemoryCellStore(), node: node, clock: clock, now: () => _fixedNow);

SyncTransport _via(SyncHub hub) => (request) async => serveSync(hub, request);

void main() {
  group('时钟', () {
    test('同一毫秒内的戳仍然递增，看到别人的戳后会追上去', () {
      final h = Hlc('a', clock: () => 1000);
      final first = h.next(), second = h.next();
      expect(second.compareTo(first), greaterThan(0));
      h.observe('0000000009000:0003:b');
      expect(h.next().compareTo('0000000009000:0003:b'), greaterThan(0));
      expect(Hlc.seed.compareTo(first), lessThan(0));
    });
  });

  group('盒子', () {
    test('内置三个空间，任务默认进收集箱', () {
      final ws = _ws('a');
      expect(ws.spaces.map((s) => s.name), ['个人', '公司', '家庭']);
      final id = ws.addTask({'title': '买牛奶'});
      expect(ws.inBucket(Bucket.inbox).single.id, id);
      ws.updateTask(id, {'bucket': Bucket.next, 'space': Spaces.family});
      expect(ws.inBucket(Bucket.inbox), isEmpty);
      expect(ws.inBucket(Bucket.next, space: Spaces.family).single.title, '买牛奶');
      expect(ws.inBucket(Bucket.next, space: Spaces.work), isEmpty);
    });

    test('完成会记下时间，撤销会清掉；做完的不再出现在盒子里', () {
      final ws = _ws('a');
      final id = ws.addTask({'title': '交周报', 'bucket': Bucket.next});
      ws.updateTask(id, {'status': Status.done});
      expect(ws.task(id)!.doneAt, '2026-12-24T10:00');
      expect(ws.inBucket(Bucket.next), isEmpty);
      ws.updateTask(id, {'status': Status.todo});
      expect(ws.task(id)!.doneAt, isNull);
    });

    test('没变的字段不产生待同步的格子', () {
      final store = MemoryCellStore();
      final ws = _ws('a', store: store);
      final id = ws.addTask({'title': '买牛奶'});
      store.markClean(store.dirty());
      ws.updateTask(id, {'title': '买牛奶', 'notes': null});
      expect(store.dirty(), isEmpty);
    });

    test('重新打开后数据还在', () {
      final store = MemoryCellStore();
      final id = _ws('a', store: store).addTask({'title': '买牛奶'});
      expect(_ws('a', store: store).task(id)!.title, '买牛奶');
    });
  });

  group('项目', () {
    test('最多两层项目，下一步取正在做的或「下一步」里最早的', () {
      final ws = _ws('a');
      final top = ws.addProject({'name': '装修', 'space': Spaces.family});
      final sub = ws.addProject({'name': '厨房', 'parent': top});
      expect(ws.depthOf(top), 1);
      expect(ws.depthOf(sub), 2);
      expect(ws.canHaveChildren(top), isTrue);
      expect(ws.canHaveChildren(sub), isFalse);
      expect(ws.childProjects(null, space: Spaces.family).single.id, top);
      expect(ws.childProjects(null, space: Spaces.work), isEmpty);
      expect(ws.nextAction(top), isNull);

      ws.addTask({'title': '想想风格', 'project': top, 'bucket': Bucket.someday});
      expect(ws.nextAction(top), isNull, reason: '将来也许里的不算下一步');
      final b = ws.addTask({'title': '量橱柜尺寸', 'project': sub, 'bucket': Bucket.next, 'due': '2026-12-30'});
      final a = ws.addTask({'title': '约设计师', 'project': top, 'bucket': Bucket.next, 'due': '2026-12-26'});
      expect(ws.nextAction(top)!.id, a);
      ws.updateTask(b, {'status': Status.doing});
      expect(ws.nextAction(top)!.id, b);
      expect(ws.tasksUnder(top), hasLength(3));
    });

    test('删项目时里面的东西上移一层', () {
      final ws = _ws('a');
      final top = ws.addProject({'name': '装修'});
      final sub = ws.addProject({'name': '厨房', 'parent': top});
      final t = ws.addTask({'title': '量尺寸', 'project': sub});
      ws.deleteProject(sub);
      expect(ws.task(t)!.project, top);
      ws.deleteProject(top);
      expect(ws.task(t)!.project, isNull);
      expect(ws.projects, isEmpty);
    });
  });

  group('同步', () {
    test('两台设备各改各的，同步后一致', () async {
      final hub = MemoryHub();
      final a = _ws('a'), b = _ws('b');
      final milk = a.addTask({'title': '买牛奶', 'bucket': Bucket.next});
      final report = b.addTask({'title': '写周报', 'space': Spaces.work});
      await syncOnce(a, _via(hub));
      await syncOnce(b, _via(hub));
      await syncOnce(a, _via(hub));
      expect(a.tasks.map((t) => t.title).toSet(), {'买牛奶', '写周报'});
      expect(b.task(milk)!.bucket, Bucket.next);
      expect(a.task(report)!.space, Spaces.work);
    });

    test('同一条任务改了不同字段，两边的修改都留下', () async {
      final hub = MemoryHub();
      final a = _ws('a'), b = _ws('b');
      final id = a.addTask({'title': '买牛奶'});
      await syncOnce(a, _via(hub));
      await syncOnce(b, _via(hub));
      a.updateTask(id, {'title': '买两盒牛奶'});
      b.updateTask(id, {'due': '2026-12-25'});
      await syncOnce(a, _via(hub));
      await syncOnce(b, _via(hub));
      await syncOnce(a, _via(hub));
      for (final ws in [a, b]) {
        expect(ws.task(id)!.title, '买两盒牛奶');
        expect(ws.task(id)!.due, '2026-12-25');
      }
    });

    test('同一个字段都改了，后写的赢，和谁先同步无关', () async {
      final hub = MemoryHub();
      var clockA = 1000, clockB = 1000;
      final a = _ws('a', clock: () => clockA), b = _ws('b', clock: () => clockB);
      final id = a.addTask({'title': '买牛奶'});
      await syncOnce(a, _via(hub));
      await syncOnce(b, _via(hub));
      clockB = 5000;
      b.updateTask(id, {'title': '后改的'});
      clockA = 3000;
      a.updateTask(id, {'title': '先改的'});
      await syncOnce(b, _via(hub));
      await syncOnce(a, _via(hub)); // 先改的后到，不能盖掉后改的
      await syncOnce(b, _via(hub));
      expect(a.task(id)!.title, '后改的');
      expect(b.task(id)!.title, '后改的');
    });

    test('删除会传到别的设备', () async {
      final hub = MemoryHub();
      final a = _ws('a'), b = _ws('b');
      final id = a.addTask({'title': '买牛奶'});
      await syncOnce(a, _via(hub));
      await syncOnce(b, _via(hub));
      b.deleteTask(id);
      await syncOnce(b, _via(hub));
      await syncOnce(a, _via(hub));
      expect(a.task(id), isNull);
    });

    test('请求失败时什么都不丢，下次接着推', () async {
      final hub = MemoryHub();
      final a = _ws('a'), b = _ws('b');
      a.addTask({'title': '买牛奶'});
      await expectLater(syncOnce(a, (_) async => throw StateError('断网')), throwsStateError);
      expect(a.store.dirty(), isNotEmpty);
      await syncOnce(a, _via(hub));
      expect(a.store.dirty(), isEmpty);
      await syncOnce(b, _via(hub));
      expect(b.tasks.single.title, '买牛奶');
    });

    test('同步途中又改了的字段留到下一轮', () async {
      final hub = MemoryHub();
      final a = _ws('a');
      final id = a.addTask({'title': '买牛奶'});
      await syncOnce(a, (request) async {
        final reply = serveSync(hub, request);
        a.updateTask(id, {'title': '买酸奶'});
        return reply;
      });
      expect(a.store.dirty().map((c) => c.value), ['买酸奶']);
    });

    test('第二轮只拉新的；换服务器后重新全量推', () async {
      final hub = MemoryHub();
      final a = _ws('a');
      a.addTask({'title': '买牛奶'});
      await syncOnce(a, _via(hub));
      final (pushed, pulled) = await syncOnce(a, _via(hub));
      expect((pushed, pulled), (0, 0));
      final fresh = MemoryHub();
      resetSync(a);
      await syncOnce(a, _via(fresh));
      final b = _ws('b');
      await syncOnce(b, _via(fresh));
      expect(b.tasks.single.title, '买牛奶');
    });

    test('格式不对的请求被拒绝', () {
      expect(() => serveSync(MemoryHub(), {'since': 0}), throwsFormatException);
      expect(() => serveSync(MemoryHub(), {'since': 0, 'cells': [{'k': 'task'}]}), throwsFormatException);
      expect(() => serveSync(MemoryHub(), {'since': 0, 'cells': [{'k': 'task', 'i': '1', 'f': 't', 's': 'x', 'v': {}}]}), throwsFormatException);
    });
  });

  group('日历文件', () {
    test('时间块导出成事件，截止导出成「截止：」，没时间的不导出', () {
      final ws = _ws('a');
      ws.addTask({'title': '跟张总过预算', 'bucket': Bucket.calendar, 'start': '2026-12-25T15:00', 'end': '2026-12-25T16:30', 'location': '3 号会议室', 'space': Spaces.work});
      ws.addTask({'title': '写竞品分析', 'bucket': Bucket.next, 'due': '2026-12-26'});
      ws.addTask({'title': '团建', 'bucket': Bucket.calendar, 'start': '2026-12-28', 'end': '2026-12-29'});
      ws.addTask({'title': '买牛奶', 'bucket': Bucket.next});
      final ics = exportIcs(ws);
      expect(ics, contains('BEGIN:VCALENDAR\r\nVERSION:2.0\r\n'));
      expect(ics, contains('DTSTART:20261225T150000\r\nDTEND:20261225T163000\r\nSUMMARY:跟张总过预算\r\nLOCATION:3 号会议室'));
      expect(ics, contains('CATEGORIES:公司'));
      expect(ics, contains('DTSTART;VALUE=DATE:20261226\r\nDTEND;VALUE=DATE:20261227\r\nSUMMARY:截止：写竞品分析'));
      expect(ics, contains('DTSTART;VALUE=DATE:20261228\r\nDTEND;VALUE=DATE:20261230\r\nSUMMARY:团建'));
      expect(ics, isNot(contains('买牛奶')));
      expect(ics, isNot(contains('VTODO')));
      expect('BEGIN:VEVENT'.allMatches(ics), hasLength(3));
      expect('BEGIN:VEVENT'.allMatches(exportIcs(ws, space: Spaces.work)), hasLength(1));
    });

    test('每行不超过 75 字节，特殊字符转义后能原样导回', () {
      final ws = _ws('a');
      final title = '很长的标题，带逗号;分号\\反斜杠${'很长' * 30}';
      final id = ws.addTask({'title': title, 'start': '2026-12-25T09:00', 'end': '2026-12-25T10:00', 'notes': '第一行\n第二行'});
      final ics = exportIcs(ws);
      for (final line in ics.split('\r\n')) {
        expect(utf8.encode(line).length, lessThanOrEqualTo(75), reason: line);
      }
      final other = _ws('b');
      final r = importIcs(other, ics);
      expect(r.added, 1);
      final t = other.tasks.single;
      expect(t.title, title);
      expect(t.notes, '第一行\n第二行');
      expect(t.uid, ws.task(id)!.uid);
    });

    test('自己导出的再导回来不会重复，改过的时间会更新', () {
      final ws = _ws('a');
      final meet = ws.addTask({'title': '过预算', 'bucket': Bucket.calendar, 'start': '2026-12-25T15:00', 'end': '2026-12-25T16:00'});
      final write = ws.addTask({'title': '写分析', 'due': '2026-12-26'});
      final ics = exportIcs(ws);
      final same = importIcs(ws, ics);
      expect((same.added, same.updated), (0, 0));
      final moved = importIcs(ws, ics.replaceAll('20261225T150000', '20261225T170000').replaceAll('20261225T160000', '20261225T180000').replaceAll('VALUE=DATE:20261226', 'VALUE=DATE:20261231'));
      expect((moved.added, moved.updated), (0, 2));
      expect(ws.task(meet)!.start, '2026-12-25T17:00');
      expect(ws.task(write)!.due, '2026-12-31');
      expect(ws.tasks, hasLength(2));
    });

    test('别的日历导出的文件：折行、世界时、时区参数、整天、重复事件、提醒', () {
      const ics = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Google Inc//Google Calendar 70.9054//EN\r\n'
          'BEGIN:VEVENT\r\nDTSTART;TZID=Asia/Shanghai:20261229T140000\r\nDTEND;TZID=Asia/Shanghai:20261229T150000\r\n'
          'UID:abc123@google.com\r\nSUMMARY:季度复盘\\, 带\r\n 上数据\r\nLOCATION:线上\r\nDESCRIPTION:会议说明\r\n'
          'BEGIN:VALARM\r\nACTION:DISPLAY\r\nDESCRIPTION:This is an event reminder\r\nTRIGGER:-P0DT0H10M0S\r\nEND:VALARM\r\nEND:VEVENT\r\n'
          'BEGIN:VEVENT\r\nDTSTART;VALUE=DATE:20270101\r\nDTEND;VALUE=DATE:20270102\r\nUID:holiday@apple\r\nSUMMARY:元旦\r\nEND:VEVENT\r\n'
          'BEGIN:VEVENT\r\nDTSTART:20261230T010000Z\r\nDTEND:20261230T020000Z\r\nRRULE:FREQ=WEEKLY\r\nUID:weekly@outlook\r\nSUMMARY:周会\r\nEND:VEVENT\r\n'
          'BEGIN:VEVENT\r\nUID:broken\r\nSUMMARY:没有时间\r\nEND:VEVENT\r\n'
          'END:VCALENDAR\r\n';
      final ws = _ws('a');
      final r = importIcs(ws, ics, space: Spaces.work);
      expect((r.added, r.updated, r.skipped), (3, 0, 1));
      expect(ws.tasks.firstWhere((t) => t.title == '周会').rrule, startsWith('FREQ='));
      final review = ws.tasks.firstWhere((t) => t.title.startsWith('季度'));
      expect(review.title, '季度复盘, 带上数据');
      expect((review.start, review.end, review.location, review.notes), ('2026-12-29T14:00', '2026-12-29T15:00', '线上', '会议说明'));
      expect((review.bucket, review.space), (Bucket.calendar, Spaces.work));
      final holiday = ws.tasks.firstWhere((t) => t.title == '元旦');
      expect((holiday.start, holiday.end), ('2027-01-01', null));
      final weekly = ws.tasks.firstWhere((t) => t.title == '周会');
      expect(weekly.start, When.dateTime(DateTime.utc(2026, 12, 30, 1).toLocal()));

      // 再导一次不重复；另一台设备导入同一份文件，得到同样的任务编号。
      final again = importIcs(ws, ics);
      expect((again.added, again.updated), (0, 0));
      final other = _ws('b');
      importIcs(other, ics);
      expect(other.tasks.map((t) => t.id).toSet(), ws.tasks.map((t) => t.id).toSet());
    });
  });

  group('入盒', () {
    test('有具体时刻的进日程并带上时间块，只有截止的进下一步', () {
      final ws = _ws('a');
      final meet = draftFromItem(ws, {'原话': '明天下午三点跟张总过一下Q1预算', '意图': 'add', '标题': '跟张总过一下Q1预算', '时间': '2026-12-25T15:00', '预估分钟': 30, '领域': 'work', '情境': '无', '重要度': 'normal', '分区': 'calendar', '置信度': 0.9});
      expect(meet.kind, DraftKind.task);
      expect(meet.fields, {'title': '跟张总过一下Q1预算', 'raw': '明天下午三点跟张总过一下Q1预算', 'bucket': 'calendar', 'space': 'work', 'estimate': 30, 'start': '2026-12-25T15:00', 'end': '2026-12-25T15:30'});
      final write = draftFromItem(ws, {'原话': '周五前把竞品分析写完', '意图': 'add', '标题': '把竞品分析写完', '时间': '2026-12-25', '领域': 'work', '分区': 'next'});
      expect((write.fields['due'], write.fields['start']), ('2026-12-25', null));
      expect(commitDraft(ws, meet), '「跟张总过一下Q1预算」放进了日程');
      expect(ws.inBucket(Bucket.calendar).single.start, '2026-12-25T15:00');
    });

    test('空间：家庭常用词、模型的领域、记住的人，依次优先', () {
      final ws = _ws('a');
      expect(guessSpace(ws, '给妈妈打电话', domain: 'work'), Spaces.family);
      expect(guessSpace(ws, '写周报', domain: 'work'), Spaces.work);
      expect(guessSpace(ws, '买牛奶', domain: 'life'), Spaces.personal);
      expect(guessSpace(ws, '找小周要设计稿', domain: 'life'), Spaces.personal);
      ws.learnPerson('小周', Spaces.work);
      expect(guessSpace(ws, '找小周要设计稿', domain: 'life'), Spaces.work);
      expect(guessSpace(ws, '随便记一下', fallback: Spaces.family), Spaces.family);
    });

    test('一步做不完的建成项目；等别人的带上等谁和回访时间', () {
      final ws = _ws('a');
      final p = draftFromItem(ws, {'原话': '筹备年会', '意图': 'add', '标题': '筹备年会', '领域': 'work', '分区': 'project'});
      expect(p.kind, DraftKind.project);
      commitDraft(ws, p);
      expect(ws.projects.single.name, '筹备年会');
      final w = draftFromItem(ws, {'原话': '设计稿已经催过小周了，她说周五给', '意图': 'add', '标题': '设计稿', '等谁': '小周', '什么时候确认': '2026-12-25', '领域': 'work', '分区': 'waiting'});
      expect((w.fields['waitingFor'], w.fields['followUp'], w.fields['due']), ('小周', '2026-12-25', null));
    });

    test('完成、取消、改期落到已有的任务上；找不到时说明白', () {
      final ws = _ws('a');
      final report = ws.addTask({'title': '写周报', 'bucket': Bucket.next});
      final meeting = ws.addTask({'title': '周会', 'bucket': Bucket.calendar, 'start': '2026-12-24T14:00', 'end': '2026-12-24T15:00'});
      final milk = ws.addTask({'title': '买牛奶', 'bucket': Bucket.next});
      final done = draftFromItem(ws, {'原话': '周报已经发了', '意图': 'done', '标题': '周报'});
      expect(done.target!.id, report);
      commitDraft(ws, done);
      expect(ws.task(report)!.done, isTrue);
      final moved = draftFromItem(ws, {'原话': '周会改到明天上午十点', '意图': 'reschedule', '标题': '周会', '新时间': '2026-12-25T10:00'});
      expect(commitDraft(ws, moved), '「周会」改到了 明天 10:00');
      expect((ws.task(meeting)!.start, ws.task(meeting)!.end), ('2026-12-25T10:00', '2026-12-25T11:00'));
      commitDraft(ws, draftFromItem(ws, {'原话': '牛奶不买了', '意图': 'cancel', '标题': '牛奶不买'}));
      expect(ws.task(milk)!.bucket, Bucket.trash);
      final missing = draftFromItem(ws, {'原话': '护照办好了', '意图': 'done', '标题': '护照'});
      expect(missing.target, isNull);
      expect(commitDraft(ws, missing), '没找到「护照」说的是哪件事');
    });

    test('提问：列出到那天为止还没做的', () {
      final ws = _ws('a');
      ws.addTask({'title': '交报销', 'due': '2026-12-24'});
      ws.addTask({'title': '拖了很久的事', 'due': '2026-12-20'});
      ws.addTask({'title': '下周的事', 'due': '2026-12-30'});
      final q = draftFromItem(ws, {'原话': '今天还有啥要做的', '意图': 'query', '标题': '今天还有啥要做的', '问的时间': '2026-12-24'});
      expect(q.matches.map((t) => t.title), ['拖了很久的事', '交报销']);
    });
  });

  test('时间的写法', () {
    expect(When.human('2026-12-24T15:00', _fixedNow), '今天 15:00');
    expect(When.human('2026-12-25', _fixedNow), '明天');
    expect(When.human('2026-12-28T09:30', _fixedNow), '周一 09:30');
    expect(When.human('2026-12-31', _fixedNow), '12月31日');
    expect(When.human('2027-01-03', _fixedNow), '2027年1月3日');
    expect(When.span('2026-12-25T15:00', '2026-12-25T16:00', _fixedNow), '明天 15:00–16:00');
    expect(When.span('2026-12-28', '2026-12-29', _fixedNow), '周一 – 周二');
  });
}
