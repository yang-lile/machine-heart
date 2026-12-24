import 'dart:convert';

import 'package:device_calendar_plus/device_calendar_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:heart_core/heart_core.dart';

import 'device_calendar.dart';
import 'device_calendar_none.dart' as none;

DeviceCalendars create() =>
    defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS
    ? _Native()
    : none.create();

// 记在本机、不同步：每条任务在系统日历里对应哪个事件。事件编号是每台手机各自的。
const _mapKey = 'devcal.events';

class _Native implements DeviceCalendars {
  final _plugin = DeviceCalendar.instance;

  @override
  bool get supported => true;

  Future<void> _permit() async {
    if (await _plugin.hasPermissions() == CalendarPermissionStatus.granted) {
      return;
    }
    if (await _plugin.requestPermissions() != CalendarPermissionStatus.granted) {
      throw CalendarDenied();
    }
  }

  @override
  Future<List<({String id, String name})>> list() async {
    await _permit();
    return [
      for (final c in await _plugin.listCalendars())
        if (!c.readOnly)
          (
            id: c.id,
            name: [
              c.name.isEmpty ? '未命名' : c.name,
              if ((c.accountName ?? '').isNotEmpty && c.accountName != c.name)
                c.accountName!,
            ].join(' · '),
          ),
    ];
  }

  @override
  Future<String> create(String name) async {
    await _permit();
    return _plugin.createCalendar(name: name);
  }

  @override
  Future<int> push(Workspace ws) async {
    await _permit();
    final known = (jsonDecode(ws.store.meta(_mapKey) ?? '{}') as Map)
        .cast<String, dynamic>();
    final wanted = <String, (String calendar, Task task, String signature)>{};
    for (final t in ws.tasks) {
      final calendar = ws.space(t.space)?.calendar;
      if (calendar == null || t.start == null || !t.open) continue;
      wanted[t.id] = (
        calendar,
        t,
        [t.title, t.start, t.end, t.location, t.notes].join('\u0001'),
      );
    }
    var changed = 0;
    for (final id in known.keys.toList()) {
      final [calendar as String, event as String, signature as String] =
          known[id] as List;
      final want = wanted[id];
      if (want != null && want.$1 == calendar && want.$3 == signature) {
        wanted.remove(id);
      } else if (want == null || want.$1 != calendar) {
        try {
          await _plugin.deleteEvent(instanceId: event);
        } on DeviceCalendarException catch (e) {
          if (e.errorCode != DeviceCalendarError.notFound) rethrow;
        }
        known.remove(id);
        changed++;
      }
    }
    for (final MapEntry(key: id, value: (calendar, t, signature))
        in wanted.entries) {
      // 库里存的就是本地时间，插件要的也是本地时间。整天的事件，结束给「最后一天的后一天」。
      final allDay = !When.hasTime(t.start!);
      final start = When.parse(t.start!)!;
      final DateTime end;
      if (allDay) {
        final last = When.parse(t.end ?? t.start!)!;
        end = DateTime(last.year, last.month, last.day + 1);
      } else {
        final given = t.end != null && When.hasTime(t.end!)
            ? When.parse(t.end!)
            : null;
        end = given != null && given.isAfter(start)
            ? given
            : start.add(const Duration(hours: 1));
      }
      var eventId = (known[id] as List?)?[1] as String?;
      if (eventId != null) {
        try {
          await _plugin.updateEvent(
            instanceId: eventId,
            title: t.title,
            startDate: start,
            endDate: end,
            isAllDay: allDay,
            location: t.location == null
                ? const Patch.clear()
                : Patch.set(t.location!),
            description: t.notes == null
                ? const Patch.clear()
                : Patch.set(t.notes!),
          );
        } on DeviceCalendarException catch (e) {
          // 用户在日历里把它删了：重新建一个。
          if (e.errorCode != DeviceCalendarError.notFound) rethrow;
          eventId = null;
        }
      }
      eventId ??= await _plugin.createEvent(
        calendarId: calendar,
        title: t.title,
        startDate: start,
        endDate: end,
        isAllDay: allDay,
        location: t.location,
        description: t.notes,
      );
      known[id] = [calendar, eventId, signature];
      changed++;
    }
    ws.store.setMeta(_mapKey, jsonEncode(known));
    return changed;
  }
}
