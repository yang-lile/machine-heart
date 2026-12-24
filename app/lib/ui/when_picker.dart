import 'package:heart_core/heart_core.dart';
import 'package:material_ui/material_ui.dart';

/// 选的是哪一种时间。
enum WhenKind {
  /// 时间块：几点到几点，或者整天。进日历的就是它。
  block('时间块', '几点到几点做，会进日历'),

  /// 截止：最晚什么时候。
  due('截止', '最晚什么时候'),

  /// 计划：打算哪天做。只有日期。
  plan('计划', '打算哪天做'),

  /// 等别人的事，哪天去问一下。
  followUp('回访', '哪天去问一下');

  const WhenKind(this.label, this.hint);
  final String label, hint;
}

/// 选完的结果。[start] 为 null 表示清除。
typedef WhenChoice = ({String? start, String? end});

const _commonTimes = [TimeOfDay(hour: 9, minute: 0), TimeOfDay(hour: 10, minute: 0), TimeOfDay(hour: 14, minute: 0), TimeOfDay(hour: 15, minute: 0), TimeOfDay(hour: 19, minute: 0), TimeOfDay(hour: 20, minute: 30)];
const _durations = [(30, '30 分钟'), (60, '1 小时'), (90, '1.5 小时'), (120, '2 小时')];

String _hm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// 直接选时间：快捷日期、月历、常用钟点、时长。语言解析出来的时间只是预填，在这里改。
/// 取消返回 null。
Future<WhenChoice?> pickWhen(BuildContext context, {required WhenKind kind, String? start, String? end, required DateTime now}) => showModalBottomSheet<WhenChoice>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 560),
  builder: (context) => _WhenSheet(kind: kind, start: start, end: end, now: now),
);

class _WhenSheet extends StatefulWidget {
  const _WhenSheet({required this.kind, this.start, this.end, required this.now});
  final WhenKind kind;
  final String? start, end;
  final DateTime now;

  @override
  State<_WhenSheet> createState() => _WhenSheetState();
}

class _WhenSheetState extends State<_WhenSheet> {
  late DateTime _day;
  TimeOfDay? _time;
  int _minutes = 60;

  /// 整天且跨多天时的最后一天。
  DateTime? _lastDay;

  bool get _isBlock => widget.kind == WhenKind.block;
  bool get _allowTime => widget.kind == WhenKind.block || widget.kind == WhenKind.due;
  DateTime get _today => DateTime(widget.now.year, widget.now.month, widget.now.day);

  @override
  void initState() {
    super.initState();
    final start = When.parse(widget.start), end = When.parse(widget.end);
    _day = start == null ? _today : DateTime(start.year, start.month, start.day);
    if (start != null && When.hasTime(widget.start!) && _allowTime) {
      _time = TimeOfDay(hour: start.hour, minute: start.minute);
      if (end != null && end.isAfter(start)) _minutes = end.difference(start).inMinutes;
    } else if (start == null && _isBlock) {
      // 新建时间块默认下一个整点，比默认「整天」更接近多数人要的。
      final next = widget.now.add(const Duration(hours: 1));
      _time = TimeOfDay(hour: next.hour, minute: 0);
      if (next.day != widget.now.day) _day = DateTime(next.year, next.month, next.day);
    }
    if (start != null && end != null && _time == null && _isBlock) _lastDay = DateTime(end.year, end.month, end.day);
  }

  WhenChoice get _choice {
    final time = _time;
    if (time == null) {
      final last = _lastDay;
      return (start: When.date(_day), end: _isBlock && last != null && last.isAfter(_day) ? When.date(last) : null);
    }
    final from = DateTime(_day.year, _day.month, _day.day, time.hour, time.minute);
    return (start: When.dateTime(from), end: _isBlock ? When.dateTime(from.add(Duration(minutes: _minutes))) : null);
  }

  void _setDay(DateTime d) => setState(() {
    _day = DateTime(d.year, d.month, d.day);
    if (_lastDay != null && !_lastDay!.isAfter(_day)) _lastDay = null;
  });

  Future<void> _otherTime() async {
    final t = await showTimePicker(context: context, initialTime: _time ?? const TimeOfDay(hour: 9, minute: 0), helpText: '几点');
    if (t != null) setState(() => _time = t);
  }

  Future<void> _customEnd() async {
    final start = _time!;
    final guess = DateTime(2000, 1, 1, start.hour, start.minute).add(Duration(minutes: _minutes));
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: guess.hour, minute: guess.minute), helpText: '到几点');
    if (t == null) return;
    var minutes = (t.hour * 60 + t.minute) - (start.hour * 60 + start.minute);
    if (minutes <= 0) minutes += 24 * 60; // 结束钟点比开始早，就是到第二天
    setState(() => _minutes = minutes);
  }

  Future<void> _pickLastDay() async {
    final d = await showDatePicker(context: context, initialDate: _lastDay ?? _day, firstDate: _day, lastDate: _day.add(const Duration(days: 366)), helpText: '到哪天');
    if (d != null) setState(() => _lastDay = d.isAfter(_day) ? d : null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), today = _today;
    final saturday = today.add(Duration(days: (DateTime.saturday - today.weekday) % 7));
    final monday = today.add(Duration(days: 8 - today.weekday));
    final quick = [('今天', today), ('明天', today.add(const Duration(days: 1))), ('后天', today.add(const Duration(days: 2))), ('本周六', saturday), ('下周一', monday)];
    final choice = _choice;
    final customMinutes = !_durations.any((d) => d.$1 == _minutes);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.kind.label, style: theme.textTheme.titleLarge),
            Text(widget.kind.hint, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (label, day) in quick) ChoiceChip(key: Key('quick-$label'), label: Text(label), selected: day == _day, onSelected: (_) => _setDay(day)),
              ],
            ),
            CalendarDatePicker(
              key: ValueKey(_day),
              initialDate: _day,
              firstDate: DateTime(today.year - 2),
              lastDate: DateTime(today.year + 6),
              currentDate: today,
              onDateChanged: _setDay,
            ),
            if (_allowTime) ...[
              Text('钟点', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ChoiceChip(key: const Key('time-none'), label: Text(_isBlock ? '整天' : '不限钟点'), selected: _time == null, onSelected: (_) => setState(() => _time = null)),
                  for (final t in _commonTimes) ChoiceChip(key: Key('time-${_hm(t)}'), label: Text(_hm(t)), selected: _time == t, onSelected: (_) => setState(() => _time = t)),
                  ActionChip(
                    key: const Key('time-other'),
                    avatar: const Icon(Icons.schedule, size: 18),
                    label: Text(_time != null && !_commonTimes.contains(_time) ? _hm(_time!) : '其他'),
                    onPressed: _otherTime,
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (_isBlock && _time != null) ...[
              Text('多长', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final (m, label) in _durations) ChoiceChip(key: Key('len-$m'), label: Text(label), selected: _minutes == m, onSelected: (_) => setState(() => _minutes = m)),
                  ActionChip(
                    avatar: const Icon(Icons.more_time, size: 18),
                    label: Text(customMinutes ? '到 ${choice.end!.substring(11)}' : '到几点'),
                    onPressed: _customEnd,
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (_isBlock && _time == null) ...[
              ActionChip(
                avatar: const Icon(Icons.date_range, size: 18),
                label: Text(_lastDay == null ? '不止一天' : '到 ${When.human(When.date(_lastDay!), widget.now)}'),
                onPressed: _pickLastDay,
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                if (widget.start != null) TextButton(key: const Key('when-clear'), onPressed: () => Navigator.pop(context, (start: null, end: null)), child: const Text('清除')),
                const Spacer(),
                FilledButton(key: const Key('when-ok'), onPressed: () => Navigator.pop(context, choice), child: Text(When.span(choice.start!, choice.end, widget.now))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
