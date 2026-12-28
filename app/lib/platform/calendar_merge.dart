import 'package:heart_core/heart_core.dart';

/// 系统日历里的一个事件，时间写法和库里一致：整天的只有日期，结束日是最后一天。
typedef CalendarEvent = ({String id, String title, String start, String? end, String? location, String? notes, String? rrule});

/// 系统日历的几个基本动作。真正的实现是插件，测试里用内存版。
abstract class CalendarPort {
  /// 前后一段时间内的事件；重复事件只给一条，时间是第一次的。
  Future<List<CalendarEvent>> events(String calendar, DateTime from, DateTime to);
  Future<CalendarEvent?> find(String id);
  Future<String> create(String calendar, CalendarEvent event);

  /// 返回改完后的编号：重复事件有时只能删了重建。
  Future<String> update(String calendar, CalendarEvent old, CalendarEvent event);
  Future<void> delete(CalendarEvent event);
}

// 记在本机：每条任务对应哪个事件，以及上次同步完两边一致时的样子。
const _eventsKey = 'devcal.events';

String _end(String start, String? end) {
  if (!When.hasTime(start)) return end == null || end.compareTo(start) < 0 ? start : When.dayOf(end);
  if (end != null && When.hasTime(end) && end.compareTo(start) > 0) return end;
  return When.dateTime(When.parse(start)!.add(const Duration(hours: 1)));
}

// 各系统会把同一条规则写得不一样（补上默认的周几、一周从哪天开始），比之前先化成一样的。
String _rule(CalendarEvent e) {
  final start = When.parse(e.start)!, parts = <String>[];
  const days = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
  for (final p in (e.rrule ?? '').toUpperCase().split(';')) {
    if (p.isEmpty || p.startsWith('WKST=') || p == 'INTERVAL=1' || p == 'BYDAY=${days[start.weekday - 1]}' || p == 'BYMONTHDAY=${start.day}' || p == 'BYMONTH=${start.month}') continue;
    parts.add(p.startsWith('UNTIL=') ? p.substring(0, 14) : p);
  }
  return (parts..sort()).join(';');
}

/// 只比会写进日历的那几项。空串和没有算一样，没写结束时间的按写进去的样子算。
String signature(CalendarEvent e) => [e.title.trim(), e.start, _end(e.start, e.end), (e.location ?? '').trim(), (e.notes ?? '').trim(), _rule(e)].join('\u0001');

CalendarEvent eventOf(Task t, {String id = ''}) =>
    (id: id, title: t.title.isEmpty ? '（没有标题）' : t.title, start: t.start!, end: _end(t.start!, t.end), location: t.location, notes: t.notes, rrule: t.rrule);

Map<String, Object?> _fields(CalendarEvent e) => {
  'title': e.title.trim().isEmpty ? '（没有标题）' : e.title.trim(),
  'start': e.start,
  'end': !When.hasTime(e.start) && _end(e.start, e.end) == e.start ? null : _end(e.start, e.end),
  'location': (e.location ?? '').trim().isEmpty ? null : e.location!.trim(),
  'notes': (e.notes ?? '').trim().isEmpty ? null : e.notes!.trim(),
  'rrule': e.rrule,
};

/// 双向同步。[links] 是每个空间对应的日历。
Future<({int pushed, int pulled})> mergeCalendars(Workspace ws, Map<String, ({String calendar, bool adopt})> links, CalendarPort port) async {
  final now = ws.now, from = DateTime(now.year, now.month - 2, now.day), to = DateTime(now.year + 1, now.month + 2, now.day);
  final known = ws.readMetaMap(_eventsKey);
  final found = <String, Map<String, CalendarEvent>>{};
  for (final l in links.values) {
    found[l.calendar] ??= {for (final e in await port.events(l.calendar, from, to)) e.id: e};
  }
  var pushed = 0, pulled = 0;
  final taken = <String>{};

  for (final id in known.keys.toList()) {
    final [calendar as String, eventId as String, agreed as String] = known[id] as List;
    final t = ws.task(id), link = links[t?.space];
    final event = found[calendar]?[eventId] ?? await port.find(eventId);
    if (event != null) taken.add(eventId);
    final wanted = t != null && t.start != null && t.bucket != Bucket.trash && link?.calendar == calendar;
    if (!wanted) {
      // 任务删了、没有时间了，或者挪去了别的日历：旧事件拿掉，需要的话后面在新日历里重建。
      // 做完的还留着，日历是用来回头看的。
      if (event != null) {
        await port.delete(event);
        pushed++;
      }
      known.remove(id);
      continue;
    }
    final mine = signature(eventOf(t));
    if (event == null) {
      known.remove(id);
      if (mine != agreed) continue; // 日历里删了，但任务后来又改过：当作还要，重建
      ws.updateTask(id, {'bucket': Bucket.trash});
      pulled++;
      continue;
    }
    final theirs = signature(event);
    if (theirs == mine) {
      known[id] = [calendar, eventId, mine];
    } else if (mine == agreed) {
      ws.updateTask(id, _fields(event));
      known[id] = [calendar, eventId, signature(eventOf(ws.task(id)!))];
      pulled++;
    } else {
      final newId = await port.update(calendar, event, eventOf(t, id: eventId));
      taken.add(newId);
      known[id] = [calendar, newId, mine];
      pushed++;
    }
  }

  // 还没写进日历的任务。同一个日历里已经有一模一样的（另一台设备写的，经云端同步过来），认下来，不再写一份。
  for (final t in ws.tasks.toList()) {
    final link = links[t.space];
    if (link == null || t.start == null || !t.open || known.containsKey(t.id)) continue;
    final mine = signature(eventOf(t));
    final twin = found[link.calendar]!.values.where((e) => !taken.contains(e.id) && signature(e) == mine).firstOrNull;
    final eventId = twin?.id ?? await port.create(link.calendar, eventOf(t));
    if (twin == null) pushed++;
    taken.add(eventId);
    known[t.id] = [link.calendar, eventId, mine];
  }

  // 日历里新建的。
  for (final MapEntry(key: space, value: link) in links.entries) {
    if (!link.adopt) continue;
    for (final e in found[link.calendar]!.values) {
      if (!taken.add(e.id)) continue;
      final id = ws.addTask({..._fields(e), 'bucket': Bucket.calendar, 'space': space});
      known[id] = [link.calendar, e.id, signature(eventOf(ws.task(id)!))];
      pulled++;
    }
  }
  ws.writeMetaMap(_eventsKey, known);
  return (pushed: pushed, pulled: pulled);
}
