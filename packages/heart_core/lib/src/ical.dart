import 'dart:convert';

import 'models.dart';
import 'when.dart';
import 'workspace.dart';

// iCalendar（RFC 5545）。只用 VEVENT：待办类型 VTODO 在 Google 日历里会被直接忽略。
// 时间写成不带时区的「浮动时间」，哪台设备打开就按哪台的本地时间显示，和库里的存法一致。

String _escape(String s) => s.replaceAll('\\', '\\\\').replaceAll(';', '\\;').replaceAll(',', '\\,').replaceAll('\r\n', '\\n').replaceAll('\n', '\\n');

String _unescape(String s) {
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (s[i] == '\\' && i + 1 < s.length) {
      final n = s[++i];
      out.write(n == 'n' || n == 'N' ? '\n' : n);
    } else {
      out.write(s[i]);
    }
  }
  return out.toString();
}

// 一行最多 75 个字节，超了折到下一行并以空格开头。按字节数算，所以中文三个字节一个字。
String _fold(String line) {
  final out = StringBuffer();
  var width = 0;
  for (final rune in line.runes) {
    final ch = String.fromCharCode(rune);
    final w = utf8.encode(ch).length;
    if (width + w > 75) {
      out.write('\r\n ');
      width = 1;
    }
    out.write(ch);
    width += w;
  }
  return out.toString();
}

String _compact(String when) => when.replaceAll('-', '').replaceAll(':', '') + (When.hasTime(when) ? '00' : '');

List<String> _times(String start, String? end) {
  if (When.hasTime(start)) {
    final from = When.parse(start)!;
    final parsedEnd = end != null && When.hasTime(end) ? When.parse(end) : null;
    final to = parsedEnd != null && parsedEnd.isAfter(from) ? parsedEnd : from.add(const Duration(hours: 1));
    return ['DTSTART:${_compact(start)}', 'DTEND:${_compact(When.dateTime(to))}'];
  }
  // 整天的事件，结束日期按规范是「最后一天的后一天」。
  final last = When.parse(end == null ? start : When.dayOf(end)) ?? When.parse(start)!;
  final after = DateTime(last.year, last.month, last.day + 1);
  return ['DTSTART;VALUE=DATE:${_compact(start)}', 'DTEND;VALUE=DATE:${_compact(When.date(after))}'];
}

const _dueSuffix = '-due';

/// 把有时间的任务导出成一份 .ics。时间块是事件本身；只有截止时间的，导出成一条「截止：…」。
/// [space] 传 null 导出全部空间。
String exportIcs(Workspace ws, {String? space, String calendarName = '机心'}) {
  final stamp = '${_compact(When.dateTime(ws.now.toUtc()))}Z';
  final lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//machine-heart//CN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH', 'X-WR-CALNAME:${_escape(calendarName)}'];
  void event(Task t, String uid, String summary, List<String> times) {
    final notes = [if (t.notes != null) t.notes!, if (t.waitingFor != null) '等：${t.waitingFor}', if (t.url != null) t.url!].join('\n');
    lines.addAll([
      'BEGIN:VEVENT',
      'UID:$uid',
      'DTSTAMP:$stamp',
      ...times,
      'SUMMARY:${_escape(summary)}',
      if (t.location != null) 'LOCATION:${_escape(t.location!)}',
      if (notes.isNotEmpty) 'DESCRIPTION:${_escape(notes)}',
      if (ws.space(t.space) != null) 'CATEGORIES:${_escape(ws.space(t.space)!.name)}',
      'END:VEVENT',
    ]);
  }

  for (final t in ws.agenda(space: space)) {
    if (t.start != null) {
      event(t, t.uid, t.title, _times(t.start!, t.end));
    } else if (t.due != null) {
      event(t, '${t.uid}$_dueSuffix', '截止：${t.title}', _times(t.due!, null));
    }
  }
  lines.add('END:VCALENDAR');
  return '${lines.map(_fold).join('\r\n')}\r\n';
}

/// 一次导入的结果。
class IcsImport {
  int added = 0, updated = 0;

  /// 重复事件只导入了第一次，这是它们的标题。
  final recurring = <String>[];

  /// 没有开始时间或看不懂的事件数。
  int skipped = 0;
}

// DTSTART 的三种写法：整天 `20261225`、浮动 `20261225T150000`、世界时 `20261225T070000Z`。
// 带 TZID 的按浮动时间处理：没有时区数据库，这里假定事件的时区就是本机时区。
String? _when(String value, Map<String, String> params) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$').firstMatch(value.trim());
  if (m == null) return null;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  if (m[4] == null || params['VALUE'] == 'DATE') return When.date(DateTime(y, mo, d));
  final h = int.parse(m[4]!), mi = int.parse(m[5]!);
  return When.dateTime(m[7] != null ? DateTime.utc(y, mo, d, h, mi).toLocal() : DateTime(y, mo, d, h, mi));
}

// 外来事件的任务编号由它的 UID 算出来：两台设备各自导入同一份文件，得到的是同一条任务。
String _idFor(String uid) {
  var h1 = 0x811c9dc5, h2 = 0x01000193;
  for (final b in utf8.encode(uid)) {
    h1 = ((h1 ^ b) * 0x01000193) & 0xffffffff;
    h2 = ((h2 + b) * 0x85ebca6b) & 0xffffffff;
  }
  return 'ics${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
}

/// 导入一份 .ics。认得出是自己导出过的（UID 对得上）就更新时间和标题，否则新建到「日程」里。
/// [space] 是新建任务放进的空间。
IcsImport importIcs(Workspace ws, String text, {String? space}) {
  final result = IcsImport();
  final lines = <String>[];
  for (final line in const LineSplitter().convert(text)) {
    if ((line.startsWith(' ') || line.startsWith('\t')) && lines.isNotEmpty) {
      lines.last += line.substring(1);
    } else {
      lines.add(line);
    }
  }
  final byUid = {for (final t in ws.tasks) t.uid: t};
  Map<String, (String, Map<String, String>)>? event;
  var nested = 0;
  for (final line in lines) {
    final upper = line.toUpperCase();
    if (upper == 'BEGIN:VEVENT') {
      event = {};
      continue;
    }
    if (event == null) continue;
    // 事件里嵌着的提醒（VALARM）有自己的 DESCRIPTION，不能当成事件的。
    if (upper.startsWith('BEGIN:')) {
      nested++;
      continue;
    }
    if (upper.startsWith('END:') && nested > 0) {
      nested--;
      continue;
    }
    if (upper == 'END:VEVENT') {
      _importEvent(ws, event, byUid, result, space);
      event = null;
      continue;
    }
    if (nested > 0) continue;
    final colon = _valueColon(line);
    if (colon < 0) continue;
    final head = line.substring(0, colon).split(';');
    final params = <String, String>{};
    for (final p in head.skip(1)) {
      final eq = p.indexOf('=');
      if (eq > 0) params[p.substring(0, eq).toUpperCase()] = p.substring(eq + 1);
    }
    event.putIfAbsent(head.first.toUpperCase(), () => (line.substring(colon + 1), params));
  }
  return result;
}

// 属性名和值之间的那个冒号。参数值可以用引号包住冒号，比如 TZID="a:b"，要跳过。
int _valueColon(String line) {
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    if (line[i] == '"') quoted = !quoted;
    if (line[i] == ':' && !quoted) return i;
  }
  return -1;
}

void _importEvent(Workspace ws, Map<String, (String, Map<String, String>)> e, Map<String, Task> byUid, IcsImport result, String? space) {
  final startProp = e['DTSTART'];
  final start = startProp == null ? null : _when(startProp.$1, startProp.$2);
  if (start == null) {
    result.skipped++;
    return;
  }
  String? end = e['DTEND'] == null ? null : _when(e['DTEND']!.$1, e['DTEND']!.$2);
  if (end != null && !When.hasTime(start)) {
    // 整天事件的结束日期是「后一天」，换回最后一天；只有一天的就不存结束。
    final last = When.parse(end)!.subtract(const Duration(days: 1));
    end = When.date(last).compareTo(start) > 0 ? When.date(last) : null;
  }
  final uid = e['UID']?.$1.trim() ?? '';
  var title = _unescape(e['SUMMARY']?.$1 ?? '').trim();
  if (title.isEmpty) title = '（没有标题）';
  if (e.containsKey('RRULE')) result.recurring.add(title);

  // 自己导出的「截止：…」再导回来，改的是那条任务的截止时间。
  if (uid.endsWith(_dueSuffix) && byUid[uid.substring(0, uid.length - _dueSuffix.length)] != null) {
    final t = byUid[uid.substring(0, uid.length - _dueSuffix.length)]!;
    if (t.due != start) {
      ws.updateTask(t.id, {'due': start});
      result.updated++;
    }
    return;
  }
  final fields = <String, Object?>{
    'title': title,
    'start': start,
    'end': end,
    'location': e['LOCATION'] == null ? null : _unescape(e['LOCATION']!.$1).trim(),
  };
  final known = byUid[uid];
  if (known != null) {
    final changed = fields.entries.any((f) => (known.fields[f.key] ?? '') != (f.value ?? ''));
    if (changed) {
      ws.updateTask(known.id, fields);
      result.updated++;
    }
    return;
  }
  final description = e['DESCRIPTION'] == null ? null : _unescape(e['DESCRIPTION']!.$1).trim();
  final id = uid.isEmpty ? ws.newId() : _idFor(uid);
  final existed = ws.task(id) != null;
  ws.addTask({...fields, 'bucket': Bucket.calendar, 'space': space, 'notes': description, if (uid.isNotEmpty) 'uid': uid}, id: id);
  existed ? result.updated++ : result.added++;
  if (uid.isNotEmpty && ws.task(id) != null) byUid[uid] = ws.task(id)!;
}
