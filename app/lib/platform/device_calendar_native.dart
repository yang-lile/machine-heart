import 'dart:convert';

import 'package:device_calendar/device_calendar.dart';
import 'package:flutter/foundation.dart';
import 'package:heart_core/heart_core.dart';
import 'package:timezone/timezone.dart' as tz;

import 'device_calendar.dart';
import 'device_calendar_none.dart' as none;

DeviceCalendars create() =>
    defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS ? _Native() : none.create();

// 记在本机、不同步：每条任务在系统日历里对应哪个事件。事件编号是每台手机各自的。
const _mapKey = 'devcal.events';

class _Native implements DeviceCalendars {
  final _plugin = DeviceCalendarPlugin();

  @override
  bool get supported => true;

  Future<void> _permit() async {
    final has = await _plugin.hasPermissions();
    if (has.data == true) return;
    final asked = await _plugin.requestPermissions();
    if (asked.data != true) throw CalendarDenied();
  }

  @override
  Future<List<({String id, String name})>> list() async {
    await _permit();
    final result = await _plugin.retrieveCalendars();
    return [
      for (final c in result.data ?? const <Calendar>[])
        if (c.id != null && c.isReadOnly != true) (id: c.id!, name: [c.name ?? '未命名', if ((c.accountName ?? '').isNotEmpty) c.accountName!].join(' · ')),
    ];
  }

  @override
  Future<String> create(String name) async {
    await _permit();
    final result = await _plugin.createCalendar(name, localAccountName: name);
    final id = result.data;
    if (id == null) throw StateError('新建日历失败：${result.errors.map((e) => e.errorMessage).join('；')}');
    return id;
  }

  // 系统日历按「时刻」存事件，这里把库里的本地时间换成世界时的同一时刻交给它；
  // 整天的事件按规范用世界时零点。
  tz.TZDateTime _at(String when, {int addDays = 0}) {
    final d = When.parse(when)!;
    if (!When.hasTime(when)) return tz.TZDateTime.utc(d.year, d.month, d.day + addDays);
    return tz.TZDateTime.from(d, tz.UTC);
  }

  @override
  Future<int> push(Workspace ws) async {
    await _permit();
    final known = (jsonDecode(ws.store.meta(_mapKey) ?? '{}') as Map).cast<String, dynamic>();
    final wanted = <String, (String calendar, Task task, String signature)>{};
    for (final t in ws.tasks) {
      final calendar = ws.space(t.space)?.calendar;
      if (calendar == null || t.start == null || !t.open) continue;
      wanted[t.id] = (calendar, t, [t.title, t.start, t.end, t.location, t.notes].join('\u0001'));
    }
    var changed = 0;
    for (final id in known.keys.toList()) {
      final [calendar as String, event as String, signature as String] = known[id] as List;
      final want = wanted[id];
      if (want != null && want.$1 == calendar && want.$3 == signature) {
        wanted.remove(id);
      } else if (want == null || want.$1 != calendar) {
        await _plugin.deleteEvent(calendar, event);
        known.remove(id);
        changed++;
      }
    }
    for (final MapEntry(key: id, value: (calendar, t, signature)) in wanted.entries) {
      final allDay = !When.hasTime(t.start!);
      final start = _at(t.start!);
      final tz.TZDateTime end;
      if (allDay) {
        end = _at(t.end ?? t.start!);
      } else {
        final given = t.end != null && When.hasTime(t.end!) ? _at(t.end!) : null;
        end = given != null && given.isAfter(start) ? given : start.add(const Duration(hours: 1));
      }
      final event = Event(calendar, eventId: (known[id] as List?)?[1] as String?, title: t.title, start: start, end: end, allDay: allDay, location: t.location, description: t.notes);
      final result = await _plugin.createOrUpdateEvent(event);
      final eventId = result?.data;
      if (eventId == null || eventId.isEmpty) throw StateError('写入「${t.title}」失败：${result?.errors.map((e) => e.errorMessage).join('；') ?? '没有返回'}');
      known[id] = [calendar, eventId, signature];
      changed++;
    }
    ws.store.setMeta(_mapKey, jsonEncode(known));
    return changed;
  }
}
