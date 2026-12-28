import 'package:flutter_test/flutter_test.dart';
import 'package:heart_core/heart_core.dart';
import 'package:machine_heart/platform/calendar_merge.dart';

/// 内存里的系统日历。
class _Port implements CalendarPort {
  final all = <String, (String, CalendarEvent)>{};
  var _next = 0, writes = 0;

  @override
  Future<List<CalendarEvent>> events(String calendar, DateTime from, DateTime to) async => [for (final (c, e) in all.values) if (c == calendar) e];
  @override
  Future<CalendarEvent?> find(String id) async => all[id]?.$2;
  @override
  Future<String> create(String calendar, CalendarEvent e) async {
    writes++;
    final id = 'e${_next++}';
    all[id] = (calendar, _at(e, id));
    return id;
  }

  @override
  Future<String> update(String calendar, CalendarEvent old, CalendarEvent e) async {
    writes++;
    all[old.id] = (calendar, _at(e, old.id));
    return old.id;
  }

  @override
  Future<void> delete(CalendarEvent e) async {
    writes++;
    all.remove(e.id);
  }

  void edit(String id, {String? title, String? start, String? end}) {
    final (c, e) = all[id]!;
    all[id] = (c, (id: id, title: title ?? e.title, start: start ?? e.start, end: end ?? e.end, location: e.location, notes: e.notes, rrule: e.rrule));
  }

  static CalendarEvent _at(CalendarEvent e, String id) => (id: id, title: e.title, start: e.start, end: e.end, location: e.location, notes: e.notes, rrule: e.rrule);
}

void main() {
  late Workspace ws;
  late _Port port;
  var links = {Spaces.work: (calendar: 'W', adopt: false)};
  Future<({int pushed, int pulled})> sync() => mergeCalendars(ws, links, port);
  setUp(() {
    ws = Workspace(MemoryCellStore(), node: 'a', now: () => DateTime(2026, 12, 28, 10));
    port = _Port();
    links = {Spaces.work: (calendar: 'W', adopt: false)};
  });
  String add(String title, {String space = Spaces.work, String? start = '2026-12-29T15:00', String? end}) => ws.addTask({'title': title, 'bucket': Bucket.calendar, 'space': space, 'start': start, 'end': end});

  test('写过去；没变化时一次都不写；没选日历的空间不管', () async {
    add('开会');
    add('家长会', space: Spaces.family);
    expect(await sync(), (pushed: 1, pulled: 0));
    expect(port.all.values.single.$2.end, '2026-12-29T16:00');
    final writes = port.writes;
    expect(await sync(), (pushed: 0, pulled: 0));
    expect(port.writes, writes);
  });

  test('哪边改了听哪边；两边都改了听任务的', () async {
    final id = add('开会');
    await sync();
    port.edit('e0', title: '改到四点', start: '2026-12-29T16:00', end: '2026-12-29T17:30');
    expect(await sync(), (pushed: 0, pulled: 1));
    expect((ws.task(id)!.title, ws.task(id)!.start, ws.task(id)!.end), ('改到四点', '2026-12-29T16:00', '2026-12-29T17:30'));
    ws.updateTask(id, {'title': '周会'});
    expect(await sync(), (pushed: 1, pulled: 0));
    expect(port.all['e0']!.$2.title, '周会');
    port.edit('e0', title: '日历里的名字');
    ws.updateTask(id, {'title': '任务里的名字'});
    await sync();
    expect(port.all['e0']!.$2.title, '任务里的名字');
    expect(await sync(), (pushed: 0, pulled: 0));
  });

  test('日历里删了，任务进回收箱；任务删了、换了空间，事件跟着拿掉；做完的留着', () async {
    final a = add('甲'), b = add('乙'), c = add('丙'), d = add('丁');
    await sync();
    port.all.remove('e0');
    ws.deleteTask(b);
    ws.updateTask(c, {'space': Spaces.family});
    ws.updateTask(d, {'status': Status.done});
    await sync();
    expect(ws.task(a)!.bucket, Bucket.trash);
    expect(port.all.values.map((e) => e.$2.title), ['丁']);
  });

  test('另一台设备已经写过的认下来，不写第二份；勾了收进来的才收日历里原有的', () async {
    port.all['x'] = ('W', (id: 'x', title: '开会', start: '2026-12-29T15:00', end: '2026-12-29T16:00', location: null, notes: '', rrule: null));
    port.all['y'] = ('W', (id: 'y', title: '元旦', start: '2027-01-01', end: '2027-01-01', location: '', notes: null, rrule: null));
    add('开会');
    expect(await sync(), (pushed: 0, pulled: 0));
    expect(ws.tasks, hasLength(1));
    links = {Spaces.work: (calendar: 'W', adopt: true)};
    expect(await sync(), (pushed: 0, pulled: 1));
    final t = ws.tasks.firstWhere((t) => t.title == '元旦');
    expect((t.start, t.end, t.space, t.bucket), ('2027-01-01', null, Spaces.work, Bucket.calendar));
    expect(await sync(), (pushed: 0, pulled: 0));
  });

  test('系统把重复规则写得更啰嗦，不算改过', () async {
    ws.addTask({'title': '组会', 'bucket': Bucket.calendar, 'space': Spaces.work, 'start': '2026-12-29T15:00', 'rrule': 'FREQ=WEEKLY'});
    await sync();
    final (c, e) = port.all['e0']!;
    port.all['e0'] = (c, (id: 'e0', title: e.title, start: e.start, end: e.end, location: e.location, notes: e.notes, rrule: 'FREQ=WEEKLY;INTERVAL=1;BYDAY=TU;WKST=MO'));
    expect(await sync(), (pushed: 0, pulled: 0));
  });
}
