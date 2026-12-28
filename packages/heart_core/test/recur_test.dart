import 'package:heart_core/heart_core.dart';
import 'package:test/test.dart';

List<String> _take(String rule, String start, int n, {Set<String> except = const {}}) => Recurrence.parse(rule)!.from(start, except: except).take(n).toList();

void main() {
  test('按规则展开', () {
    expect(_take('FREQ=DAILY', '2026-12-30T09:00', 3), ['2026-12-30T09:00', '2026-12-31T09:00', '2027-01-01T09:00']);
    expect(_take('FREQ=WEEKLY;INTERVAL=2', '2026-12-28', 3), ['2026-12-28', '2027-01-11', '2027-01-25']);
    // 周三开始，每周一三五
    expect(_take('FREQ=WEEKLY;BYDAY=MO,WE,FR', '2026-12-30T10:00', 4), ['2026-12-30T10:00', '2027-01-01T10:00', '2027-01-04T10:00', '2027-01-06T10:00']);
    // 31 号每月：没有 31 号的月份跳过
    expect(_take('FREQ=MONTHLY', '2027-01-31', 3), ['2027-01-31', '2027-03-31', '2027-05-31']);
    expect(_take('FREQ=MONTHLY;BYMONTHDAY=-1', '2027-01-31', 3), ['2027-01-31', '2027-02-28', '2027-03-31']);
    // 每月第二个周二、最后一个周五
    expect(_take('FREQ=MONTHLY;BYDAY=2TU', '2027-01-12', 3), ['2027-01-12', '2027-02-09', '2027-03-09']);
    expect(_take('FREQ=MONTHLY;BYDAY=-1FR', '2027-01-29', 3), ['2027-01-29', '2027-02-26', '2027-03-26']);
    expect(_take('FREQ=YEARLY', '2024-02-29', 2), ['2024-02-29', '2028-02-29']);
    expect(_take('FREQ=DAILY;COUNT=2', '2026-12-30', 9), ['2026-12-30', '2026-12-31']);
    expect(_take('FREQ=DAILY;UNTIL=20270101', '2026-12-30T09:00', 9), ['2026-12-30T09:00', '2026-12-31T09:00', '2027-01-01T09:00']);
    expect(_take('FREQ=DAILY', '2026-12-30', 2, except: {'2026-12-31'}), ['2026-12-30', '2027-01-01']);
    // 第一次不在规则里也算一次
    expect(_take('FREQ=WEEKLY;BYDAY=FR', '2026-12-30', 2), ['2026-12-30', '2027-01-01']);
    expect(_take('FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30', '2027-01-01', 9), isEmpty, reason: '永远不会命中的规则要停得下来');
    expect(Recurrence.parse('FREQ=HOURLY'), isNull);
    expect([for (final r in commonRules.values) Recurrence.parse(r)!.label], ['每天', '每个工作日', '每周', '每 2 周', '每月', '每年']);
  });

  test('重复的事：日程里列接下来那一次，做完一次滚到下一次，最后一次才算整件做完', () {
    var now = DateTime(2026, 12, 28, 10);
    final ws = Workspace(MemoryCellStore(), node: 'a', now: () => now);
    final id = ws.addTask({'title': '组会', 'bucket': Bucket.calendar, 'start': '2026-12-21T09:30', 'end': '2026-12-21T10:00', 'rrule': 'FREQ=WEEKLY;COUNT=3'});
    expect((ws.agenda().single.start, ws.agenda().single.end), ('2026-12-28T09:30', '2026-12-28T10:00'));
    ws.updateTask(id, {'status': Status.done});
    expect(ws.agenda().single.start, '2027-01-04T09:30');
    expect(ws.inBucket(Bucket.calendar).single.start, '2027-01-04T09:30');
    expect(ws.task(id)!.start, '2026-12-21T09:30', reason: '原来那条不动');
    now = DateTime(2027, 1, 4, 12);
    ws.updateTask(id, {'status': Status.done});
    expect(ws.task(id)!.done, isTrue);
    expect(ws.agenda(), isEmpty);
  });

  test('重复事件和时区：导出再导入不变，夏令时换算对', () {
    final ws = Workspace(MemoryCellStore(), node: 'a', now: () => DateTime(2026, 12, 28, 10));
    ws.addTask({'title': '组会', 'bucket': Bucket.calendar, 'start': '2026-12-28T09:30', 'end': '2026-12-28T10:00', 'rrule': 'FREQ=WEEKLY', 'exdate': '2027-01-04T09:30'});
    final text = exportIcs(ws);
    expect(text, contains('RRULE:FREQ=WEEKLY'));
    expect(text, contains('EXDATE:20270104T093000'));
    final other = Workspace(MemoryCellStore(), node: 'b', now: () => DateTime(2026, 12, 29, 10));
    expect(importIcs(other, text).added, 1);
    expect(other.agenda().single.start, '2027-01-11T09:30');

    const ny = 'BEGIN:VCALENDAR\r\nBEGIN:VTIMEZONE\r\nTZID:NY\r\nBEGIN:DAYLIGHT\r\nTZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\nDTSTART:20070311T020000\r\nRRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU\r\nEND:DAYLIGHT\r\nBEGIN:STANDARD\r\nTZOFFSETFROM:-0400\r\nTZOFFSETTO:-0500\r\nDTSTART:20071104T020000\r\nRRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n';
    String event(String uid, String at) => 'BEGIN:VEVENT\r\nUID:$uid\r\nSUMMARY:$uid\r\nDTSTART;TZID=NY:$at\r\nEND:VEVENT\r\n';
    importIcs(other, '$ny${event('夏', '20270701T090000')}${event('冬', '20270115T090000')}END:VCALENDAR\r\n');
    String utc(String title) => When.parse(other.tasks.firstWhere((t) => t.title == title).start!)!.toUtc().toIso8601String().substring(0, 16);
    expect(utc('夏'), '2027-07-01T13:00');
    expect(utc('冬'), '2027-01-15T14:00');
  });
}
