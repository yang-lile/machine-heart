import 'when.dart';

/// 重复规则（RFC 5545 的 RRULE）。支持日常用得到的部分：按天、周、月、年，间隔，次数，截止，
/// 每周的周几、每月的几号（-1 是最后一天）、每月第几个周几。看不懂的部分忽略，当成更简单的规则。
class Recurrence {
  Recurrence._(this.freq, this.interval, this.count, this.until, this._weekdays, this._monthDays, this._months);
  final String freq;
  final int interval;
  final int? count;

  /// 最后一次不晚于它，写法和库里的时间一样。
  final String? until;

  /// （第几个，周几）。第几个为 0 是每一个，周一是 1。
  final List<(int, int)> _weekdays;
  final List<int> _monthDays, _months;

  static const _days = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

  static Recurrence? parse(String? rule) {
    if (rule == null || rule.isEmpty) return null;
    final p = {
      for (final kv in rule.toUpperCase().split(';'))
        if (kv.contains('=')) kv.substring(0, kv.indexOf('=')): kv.substring(kv.indexOf('=') + 1),
    };
    final freq = p['FREQ'];
    if (!const {'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'}.contains(freq)) return null;
    List<int> ints(String? s) => [for (final x in (s ?? '').split(',')) ?int.tryParse(x)];
    final interval = int.tryParse(p['INTERVAL'] ?? '') ?? 1;
    return Recurrence._(freq!, interval < 1 ? 1 : interval, int.tryParse(p['COUNT'] ?? ''), _until(p['UNTIL']), [
      for (final m in RegExp(r'([+-]?\d+)?(MO|TU|WE|TH|FR|SA|SU)').allMatches(p['BYDAY'] ?? '')) (int.tryParse(m[1] ?? '') ?? 0, _days.indexOf(m[2]!) + 1),
    ], ints(p['BYMONTHDAY']), ints(p['BYMONTH']));
  }

  static String? _until(String? s) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})\d{2}(Z)?)?$').firstMatch(s ?? '');
    if (m == null) return null;
    final [y, mo, d] = [for (var i = 1; i < 4; i++) int.parse(m[i]!)];
    if (m[4] == null) return When.date(DateTime(y, mo, d));
    final h = int.parse(m[4]!), mi = int.parse(m[5]!);
    return When.dateTime(m[6] != null ? DateTime.utc(y, mo, d, h, mi).toLocal() : DateTime(y, mo, d, h, mi));
  }

  // 某年某月里符合规则的日子，从小到大。
  List<DateTime> _inMonth(int year, int month, DateTime first) {
    final last = DateTime(year, month + 1, 0).day;
    final days = <int>{
      for (final d in _monthDays) d < 0 ? last + 1 + d : d,
      for (final (nth, weekday) in _weekdays)
        for (var d = 1; d <= last; d++)
          if (DateTime(year, month, d).weekday == weekday && (nth == 0 || nth == (d + 6) ~/ 7 || nth == -((last - d) ~/ 7 + 1))) d,
      if (_monthDays.isEmpty && _weekdays.isEmpty) first.day,
    };
    return [for (final d in days.toList()..sort()) if (d >= 1 && d <= last) DateTime(year, month, d)];
  }

  // 第 [n] 个周期里的日子。
  Iterable<DateTime> _period(int n, DateTime first) {
    final step = n * interval;
    switch (freq) {
      case 'DAILY':
        final d = DateTime(first.year, first.month, first.day + step);
        return [if (_weekdays.isEmpty || _weekdays.any((w) => w.$2 == d.weekday)) d];
      case 'WEEKLY':
        final monday = DateTime(first.year, first.month, first.day - first.weekday + 1 + 7 * step);
        final days = _weekdays.isEmpty ? [first.weekday] : ([for (final (_, w) in _weekdays) w]..sort());
        return [for (final w in days) DateTime(monday.year, monday.month, monday.day + w - 1)];
      case 'MONTHLY':
        final m = DateTime(first.year, first.month + step);
        return _inMonth(m.year, m.month, first);
      default:
        final months = _months.isEmpty ? [first.month] : ([..._months]..sort());
        return [for (final m in months) ..._inMonth(first.year + step, m, first)];
    }
  }

  /// 从 [start] 起的每一次，按先后。[start] 本身总是第一次。[except] 是跳过的那些次。
  Iterable<String> from(String start, {Set<String> except = const {}}) sync* {
    final first = When.parse(start);
    if (first == null) return;
    String write(DateTime d) => When.hasTime(start) ? When.dateTime(DateTime(d.year, d.month, d.day, first.hour, first.minute)) : When.date(d);
    var made = 0;
    String? previous;
    // 上限只为挡住永远不会命中的规则（比如每年 2 月 30 日）。
    for (var n = 0, idle = 0; idle < 500; n++, idle++) {
      for (final d in _period(n, first)) {
        final when = write(d);
        if (made == 0 && when != start) {
          if (when.compareTo(start) < 0) continue;
          made++;
          if (!except.contains(start)) yield start;
          previous = start;
        }
        if (previous != null && when.compareTo(previous) <= 0) continue;
        if (count != null && made >= count!) return;
        if (until != null && (When.hasTime(until!) ? when : When.dayOf(when)).compareTo(until!) > 0) return;
        made++;
        idle = 0;
        previous = when;
        if (!except.contains(when)) yield when;
      }
    }
  }

  /// 给人看的一句话。
  String get label {
    final every = interval == 1 ? '每' : '每 $interval ';
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final base = switch (freq) {
      'DAILY' => '$every天',
      'WEEKLY' when interval == 1 && [for (final w in _weekdays) w.$2].join() == '12345' => '每个工作日',
      'WEEKLY' => '$every周${[for (final (_, w) in _weekdays) names[w - 1]].join('、')}',
      'MONTHLY' => '$every${interval == 1 ? '' : '个'}月',
      _ => '$every年',
    };
    return base + (count != null ? '，共 $count 次' : '') + (until != null ? '，到 ${When.dayOf(until!)}' : '');
  }
}

/// 常用的重复方式。
const commonRules = {'每天': 'FREQ=DAILY', '每个工作日': 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR', '每周': 'FREQ=WEEKLY', '每两周': 'FREQ=WEEKLY;INTERVAL=2', '每月': 'FREQ=MONTHLY', '每年': 'FREQ=YEARLY'};
