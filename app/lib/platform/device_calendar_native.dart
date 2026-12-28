import 'package:device_calendar_plus/device_calendar_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:heart_core/heart_core.dart';

import 'calendar_merge.dart';
import 'device_calendar.dart';
import 'device_calendar_none.dart' as none;

DeviceCalendars create() => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS ? _Native() : none.create();

class _Native implements DeviceCalendars, CalendarPort {
  final _plugin = DeviceCalendar.instance;

  @override
  bool get supported => true;

  @override
  Future<bool> granted() async => await _plugin.hasPermissions() == CalendarPermissionStatus.granted;

  Future<void> _permit() async {
    if (await granted()) return;
    if (await _plugin.requestPermissions() != CalendarPermissionStatus.granted) throw CalendarDenied();
  }

  @override
  Future<List<({String id, String name})>> list() async {
    await _permit();
    return [
      for (final c in await _plugin.listCalendars())
        if (!c.readOnly) (id: c.id, name: [c.name.isEmpty ? '未命名' : c.name, if ((c.accountName ?? '').isNotEmpty && c.accountName != c.name) c.accountName!].join(' · ')),
    ];
  }

  @override
  Future<String> create(String nameOrCalendar, [CalendarEvent? event]) async {
    await _permit();
    if (event == null) return _plugin.createCalendar(name: nameOrCalendar);
    final (start, end, allDay) = _times(event);
    return _plugin.createEvent(
      calendarId: nameOrCalendar,
      title: event.title,
      startDate: start,
      endDate: end,
      isAllDay: allDay,
      location: event.location,
      description: event.notes,
      recurrenceRule: event.rrule == null ? null : RecurrenceRule.fromRruleString(event.rrule!),
    );
  }

  @override
  Future<CalendarChanges> sync(Workspace ws) async {
    await _permit();
    return mergeCalendars(ws, ws.calendarLinks, this);
  }

  // 插件要的整天事件，结束给「最后一天的后一天」。
  static (DateTime, DateTime, bool) _times(CalendarEvent e) {
    final start = When.parse(e.start)!, end = When.parse(e.end!)!;
    return When.hasTime(e.start) ? (start, end, false) : (start, DateTime(end.year, end.month, end.day + 1), true);
  }

  static CalendarEvent _read(Event e) {
    String write(DateTime d) => e.isAllDay ? When.date(d) : When.dateTime(d.toLocal());
    // 整天事件的结束，有的系统给最后一天的 23:59，有的给第二天零点；往回退一秒就都落在最后一天。
    final last = e.isAllDay && e.endDate.isAfter(e.startDate) ? e.endDate.subtract(const Duration(seconds: 1)) : e.endDate;
    return (id: e.eventId, title: e.title, start: write(e.startDate), end: write(last), location: e.location, notes: e.description, rrule: e.recurrenceRule?.toRruleString());
  }

  @override
  Future<List<CalendarEvent>> events(String calendar, DateTime from, DateTime to) async {
    final out = <String, CalendarEvent>{};
    for (final e in await _plugin.listEvents(from, to, calendarIds: [calendar])) {
      if (out.containsKey(e.eventId)) continue;
      // 列表里重复事件给的是某一次，整个系列要按编号另取。
      final series = e.isRecurring ? await _plugin.getEvent(e.eventId) : null;
      out[e.eventId] = _read(series ?? e);
    }
    return out.values.toList();
  }

  @override
  Future<CalendarEvent?> find(String id) async {
    final e = await _plugin.getEvent(id);
    return e == null ? null : _read(e);
  }

  @override
  Future<String> update(String calendar, CalendarEvent old, CalendarEvent event) async {
    final (start, end, allDay) = _times(event);
    final location = event.location == null ? const Patch<String>.clear() : Patch.set(event.location!);
    final notes = event.notes == null ? const Patch<String>.clear() : Patch.set(event.notes!);
    if (old.rrule == null && event.rrule == null) {
      await _plugin.updateEvent(instanceId: old.id, title: event.title, startDate: start, endDate: end, isAllDay: allDay, location: location, description: notes);
      return old.id;
    }
    // 规则没变时在原来的系列上改，用户设的提醒才留得住；其余情况系统不一定肯，删了重建。
    if (old.rrule == event.rrule) {
      try {
        return await _plugin.updateRecurring(old.id, EventSpan.allEvents, title: event.title, start: start, duration: end.difference(start), isAllDay: allDay, location: location, description: notes);
      } on DeviceCalendarException catch (_) {}
    }
    await delete(old);
    return create(calendar, event);
  }

  @override
  Future<void> delete(CalendarEvent event) async {
    try {
      event.rrule == null ? await _plugin.deleteEvent(instanceId: event.id) : await _plugin.deleteRecurring(event.id, EventSpan.allEvents);
    } on DeviceCalendarException catch (e) {
      if (e.errorCode != DeviceCalendarError.notFound) rethrow;
    }
  }
}
