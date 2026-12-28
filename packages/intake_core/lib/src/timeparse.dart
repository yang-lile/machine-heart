/// 把模型圈出来的时间片段换算成具体时间（规则，不用模型）。
///
/// `parseTime('明天下午三点', now)` → `2026-12-25T15:00`；只有日期返回 `YYYY-MM-DD`；说不清的返回 null。
library;

const _dig = {'零': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9};
const _num = r'(\d+|[零一二两三四五六七八九十]+)';
const _wd = {'一': 0, '二': 1, '三': 2, '四': 3, '五': 4, '六': 5, '日': 6, '天': 6};
const _pm = {'下午', '晚上', '傍晚', '今晚', '明晚', '晚'};
const _part = '(上午|下午|晚上|早上|中午|傍晚|凌晨|今晚|明晚|明早|今早)';

final _digits = RegExp(r'^\d+$');
final _reYear = RegExp(r'明年|来年|后年|(20\d\d)年');
final _reMonthOnly = RegExp('$_num\\s*月(份?底)?');
final _reMonthEdge = RegExp('$_num\\s*月份?(初|底)');
final _reMonthDay = RegExp('$_num\\s*[月./]\\s*$_num[号日]?');
final _reNextMonthDay = RegExp('下个?月$_num[号日]');
final _reNextMonthStart = RegExp('下个?月初');
final _reDay = RegExp('$_num[号日](?!后)');
final _reWeekday = RegExp('(下下|下|这|本)?个?(?:周|星期|礼拜)([一二三四五六日天])');
final _reWeekend = RegExp('(下|这|本)?个?周末');
final _reDaysLater = RegExp('$_num\\s*天(?:以)?后');
final _reWeeksLater = RegExp('$_num\\s*(?:周|个星期|星期)(?:以)?后');
final _reOnlyPart = RegExp(r'^\s*(上午|下午|晚上|早上|中午|傍晚)\s*$');
final _rePart = RegExp(_part);
final _reHm = RegExp(r'(\d{1,2})[:：](\d{2})');
final _reClock = RegExp('$_num\\s*点\\s*(半|一刻|三刻|钟|整|$_num分?)?');
final _reRelative = RegExp('(半|$_num)\\s*个?\\s*(小时|分钟)(?:以)?后');
final _reTrailingFen = RegExp(r'分+$');

int _n(String s) {
  if (_digits.hasMatch(s)) return int.parse(s);
  final k = s.indexOf('十');
  if (k >= 0) {
    final a = s.substring(0, k), b = s.substring(k + 1);
    return (a.isEmpty ? 1 : _dig[a]!) * 10 + (b.isEmpty ? 0 : _dig[b]!);
  }
  var n = 0;
  for (final r in s.runes) {
    n = n * 10 + _dig[String.fromCharCode(r)]!;
  }
  return n;
}

// 日期一律用 UTC 的 DateTime 表示（只借它做年月日运算），避免时区和夏令时干扰。
DateTime _add(DateTime d, int days) => d.add(Duration(days: days));
int _weekday(DateTime d) => d.weekday - 1; // 周一 = 0
String _two(int n) => n.toString().padLeft(2, '0');
String _iso(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

DateTime? _safe(int y, int m, int d) {
  final dt = DateTime.utc(y, m, d);
  return dt.month == m && dt.day == d ? dt : null;
}

// 已经知道是哪一年：几月几号、几月初 / 底、年初 / 底。只说了年份返回 null。
DateTime? _yearDate(int y, String s) {
  var m = _reMonthDay.firstMatch(s);
  if (m != null) return _safe(y, _n(m[1]!), _n(m[2]!));
  m = _reMonthOnly.firstMatch(s);
  if (m != null) {
    final mo = _n(m[1]!);
    if (mo < 1 || mo > 12) return null;
    return m[2] != null ? DateTime.utc(y, mo + 1, 0) : DateTime.utc(y, mo, 1);
  }
  if (s.contains('底')) return DateTime.utc(y, 12, 31);
  if (s.contains('初') || s.contains('元旦')) return DateTime.utc(y, 1, 1);
  return null;
}

/// 找到了日期模式就返回（日期可能因不合法而为 null）；没有任何模式命中返回 `(false, null)`。
(bool, DateTime?) _date(String s, DateTime today) {
  final y = today.year, mo = today.month, d = today.day;
  final (ny, nm) = mo < 12 ? (y, mo + 1) : (y + 1, 1);
  var m = _reYear.firstMatch(s);
  if (m != null) return (true, _yearDate(m[1] != null ? int.parse(m[1]!) : y + (m[0] == '后年' ? 2 : 1), s.replaceRange(m.start, m.end, '')));
  m = _reMonthEdge.firstMatch(s);
  if (m != null) {
    final a = _n(m[1]!);
    if (a >= 1 && a <= 12) {
      for (final year in [y, y + 1]) {
        final t = m[2] == '初' ? DateTime.utc(year, a, 1) : DateTime.utc(year, a + 1, 0);
        if (!t.isBefore(today)) return (true, t);
      }
    }
  }
  m = _reMonthDay.firstMatch(s);
  if (m != null) {
    final a = _n(m[1]!), b = _n(m[2]!);
    if (a >= 1 && a <= 12 && b >= 1 && b <= 31) {
      return (true, _safe(a > mo || (a == mo && b >= d) ? y : y + 1, a, b));
    }
  }
  m = _reNextMonthDay.firstMatch(s);
  if (m != null) return (true, _safe(ny, nm, _n(m[1]!)));
  if (_reNextMonthStart.hasMatch(s)) return (true, _safe(ny, nm, 1));
  m = _reDay.firstMatch(s);
  if (m != null) {
    final b = _n(m[1]!);
    if (b >= 1 && b <= 31) return (true, b >= d ? _safe(y, mo, b) : _safe(ny, nm, b));
  }
  const words = [('大后天', 3), ('后天', 2), ('明天', 1), ('明早', 1), ('明晚', 1), ('明儿', 1), ('今天', 0), ('今晚', 0), ('今早', 0), ('今儿', 0)];
  for (final (word, off) in words) {
    if (s.contains(word)) return (true, _add(today, off));
  }
  m = _reWeekday.firstMatch(s);
  if (m != null) {
    final w = _wd[m[2]!]!, monday = _add(today, -_weekday(today));
    return (
      true,
      switch (m[1]) {
        '这' || '本' => _add(monday, w),
        '下' => _add(monday, 7 + w),
        '下下' => _add(monday, 14 + w),
        _ => _add(today, (w - _weekday(today)) % 7),
      }
    );
  }
  m = _reWeekend.firstMatch(s);
  if (m != null) return (true, _add(today, (5 - _weekday(today)) % 7 + (m[1] == '下' ? 7 : 0)));
  if (s.contains('月底')) return (true, DateTime.utc(y, mo + 1, 0));
  if (s.contains('年底')) return (true, DateTime.utc(y, 12, 31));
  if (s.contains('元旦')) return (true, DateTime.utc(y + 1, 1, 1));
  m = _reDaysLater.firstMatch(s);
  if (m != null) return (true, _add(today, _n(m[1]!)));
  if (s.contains('过两天')) return (true, _add(today, 2));
  m = _reWeeksLater.firstMatch(s);
  if (m != null) return (true, _add(today, 7 * _n(m[1]!)));
  if (_reOnlyPart.hasMatch(s)) return (true, today);
  return (false, null);
}

(int, int)? _clock(String s) {
  final part = _rePart.firstMatch(s)?[1] ?? '';
  int h, mi;
  final hm = _reHm.firstMatch(s);
  if (hm != null) {
    h = int.parse(hm[1]!);
    mi = int.parse(hm[2]!);
  } else {
    final m = _reClock.firstMatch(s);
    if (m == null) return null;
    h = _n(m[1]!);
    final tail = m[2] ?? '';
    mi = switch (tail) {
      '半' => 30,
      '一刻' => 15,
      '三刻' => 45,
      '' || '钟' || '整' => 0,
      _ => _n(tail.replaceFirst(_reTrailingFen, '')),
    };
    if (part.isEmpty && h >= 1 && h <= 6) h += 12; // 没说上下午的「四点半」按下午算
  }
  if (_pm.contains(part) && h < 12) h += 12;
  if (part == '中午' && h < 11) h += 12;
  return h > 23 || mi > 59 ? null : (h, mi);
}

/// [now] 只取它的年月日时分字段（本地时间）。
String? parseTime(String text, DateTime now) {
  final s = text.trim();
  final today = DateTime.utc(now.year, now.month, now.day);
  final rel = _reRelative.firstMatch(s);
  if (rel != null) {
    final minutes = rel[1] == '半' ? 30 : _n(rel[2]!) * (rel[3] == '小时' ? 60 : 1);
    final half = rel[1] == '半' && rel[3] == '分钟';
    final t = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute).add(half ? const Duration(seconds: 30) : Duration(minutes: minutes));
    return '${_iso(t)}T${_two(t.hour)}:${_two(t.minute)}';
  }
  var (_, d) = _date(s, today);
  final c = _clock(s);
  if (c != null) {
    if (d == null) {
      d = today;
      if (c.$1 < now.hour || (c.$1 == now.hour && c.$2 < now.minute)) d = _add(d, 1);
    }
    return '${_iso(d)}T${_two(c.$1)}:${_two(c.$2)}';
  }
  if (d == null && _rePart.hasMatch(s)) d = today;
  return d == null ? null : _iso(d);
}
