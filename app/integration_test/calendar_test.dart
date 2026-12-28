// 真的系统日历：建一个日历，双向同步，最后删掉。只在 Android、iOS 上跑，第一次会要日历权限。
//   fvm flutter test integration_test/calendar_test.dart -d <手机>
import 'package:device_calendar_plus/device_calendar_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_core/heart_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:machine_heart/platform/device_calendar.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final mobile = !kIsWeb && (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android);

  testWidgets('和系统日历双向同步', (tester) async {
    final plugin = DeviceCalendar.instance, calendars = createDeviceCalendars();
    final ws = Workspace(MemoryCellStore(), node: 'it');
    final now = DateTime.now(), day = DateTime(now.year, now.month, now.day + 1);
    String at(int h, [int days = 0]) => When.dateTime(DateTime(day.year, day.month, day.day + days, h));
    final calendar = await calendars.create('机心 · 自动测试');
    addTearDown(() => plugin.deleteCalendar(calendar));
    ws.linkCalendar(Spaces.work, (calendar: calendar, adopt: true));
    String add(String title, Map<String, Object?> f) => ws.addTask({'title': title, 'bucket': Bucket.calendar, 'space': Spaces.work, ...f});
    final timed = add('开会', {'start': at(15), 'end': at(16), 'location': '三楼'});
    final days = add('出差', {'start': When.date(day), 'end': When.date(day.add(const Duration(days: 2)))});
    final one = add('元旦', {'start': When.date(day)});
    final weekly = add('组会', {'start': at(9), 'end': at(10), 'rrule': 'FREQ=WEEKLY'});
    Future<List<Event>> events() async => plugin.listEvents(day.subtract(const Duration(days: 1)), day.add(const Duration(days: 20)), calendarIds: [calendar]);
    Future<Event> event(String title) async => (await events()).firstWhere((e) => e.title == title);

    expect(await calendars.sync(ws), (pushed: 4, pulled: 0));
    expect(await calendars.sync(ws), (pushed: 0, pulled: 0), reason: '写进去再读出来应当一致');
    expect((await events()).where((e) => e.title == '组会').length, greaterThanOrEqualTo(3), reason: '重复事件由系统展开');

    // 在日历里改时间、删一条、新建一条
    final meeting = await event('开会');
    await plugin.updateEvent(instanceId: meeting.instanceId, title: '开会（改）', startDate: When.parse(at(17))!, endDate: When.parse(at(18))!);
    await plugin.deleteEvent(instanceId: (await event('元旦')).instanceId);
    await plugin.createEvent(calendarId: calendar, title: '日历里新建的', startDate: When.parse(at(11))!, endDate: When.parse(at(12))!);
    expect(await calendars.sync(ws), (pushed: 0, pulled: 3));
    expect((ws.task(timed)!.title, ws.task(timed)!.start, ws.task(timed)!.end, ws.task(timed)!.location), ('开会（改）', at(17), at(18), '三楼'));
    expect(ws.task(one)!.bucket, Bucket.trash);
    expect(ws.task(days)!.end, When.date(day.add(const Duration(days: 2))));
    expect(ws.tasks.where((t) => t.title == '日历里新建的' && t.space == Spaces.work && t.start == at(11)), hasLength(1));

    // 在应用里改：普通的、重复的、删掉的
    ws.updateTask(timed, {'start': at(8), 'end': at(9), 'location': null});
    ws.updateTask(weekly, {'title': '周会', 'start': at(10), 'end': at(11)});
    ws.deleteTask(days);
    expect(await calendars.sync(ws), (pushed: 3, pulled: 0));
    expect(await calendars.sync(ws), (pushed: 0, pulled: 0));
    final after = await events();
    expect(after.map((e) => e.title).toSet(), {'开会（改）', '日历里新建的', '周会'});
    expect((await event('开会（改）')).startDate, When.parse(at(8)));
    expect(after.where((e) => e.title == '周会').every((e) => e.startDate.hour == 10), isTrue);
  }, skip: !mobile);
}
