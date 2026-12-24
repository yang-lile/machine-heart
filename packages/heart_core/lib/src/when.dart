/// 时间在库里是本地时间的字符串：只有日期写 `2026-12-24`，带钟点写 `2026-12-24T15:00`。
/// 不带时区：说「明天三点」的人指的就是他手表上的三点。
abstract final class When {
  static String _pad(int n) => n.toString().padLeft(2, '0');

  static String date(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_pad(d.month)}-${_pad(d.day)}';
  static String dateTime(DateTime d) => '${date(d)}T${_pad(d.hour)}:${_pad(d.minute)}';

  static bool hasTime(String s) => s.length > 10;
  static String dayOf(String s) => s.substring(0, 10);

  /// 解析不了返回 null。
  static DateTime? parse(String? s) {
    if (s == null) return null;
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$').firstMatch(s);
    if (m == null) return null;
    return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4] ?? '0'), int.parse(m[5] ?? '0'));
  }

  static const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  /// 给人看的写法：今天 15:00、明天、周五 09:30、12月31日、2027年1月3日。
  static String human(String s, DateTime now) {
    final d = parse(s);
    if (d == null) return s;
    final today = DateTime(now.year, now.month, now.day);
    final diff = DateTime(d.year, d.month, d.day).difference(today).inHours / 24;
    final days = diff.round();
    final String day;
    if (days == 0) {
      day = '今天';
    } else if (days == 1) {
      day = '明天';
    } else if (days == -1) {
      day = '昨天';
    } else if (days == 2) {
      day = '后天';
    } else if (days > 2 && days < 7) {
      day = _weekdays[d.weekday - 1];
    } else if (d.year == now.year) {
      day = '${d.month}月${d.day}日';
    } else {
      day = '${d.year}年${d.month}月${d.day}日';
    }
    return hasTime(s) ? '$day ${_pad(d.hour)}:${_pad(d.minute)}' : day;
  }

  /// 时间块的写法：「明天 15:00–16:00」；跨天或没有结束时间时退回两端各写一遍。
  static String span(String start, String? end, DateTime now) {
    if (end == null || end == start) return human(start, now);
    if (dayOf(start) == dayOf(end) && hasTime(start) && hasTime(end)) return '${human(start, now)}–${end.substring(11)}';
    return '${human(start, now)} – ${human(end, now)}';
  }
}
