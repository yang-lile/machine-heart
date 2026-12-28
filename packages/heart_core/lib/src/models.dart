import 'recur.dart';
import 'when.dart';

/// 盒子。收集箱是还没想清楚的东西，其余按 GTD 的分法。
abstract final class Bucket {
  static const inbox = 'inbox', next = 'next', waiting = 'waiting', calendar = 'calendar';
  static const someday = 'someday', reference = 'reference', trash = 'trash';

  /// 看板上从左到右的顺序。回收箱不上看板。
  static const board = [inbox, next, waiting, calendar, someday, reference];
  static const all = [...board, trash];
  static const labels = {inbox: '收集箱', next: '下一步', waiting: '等待', calendar: '日程', someday: '将来也许', reference: '资料', trash: '回收箱'};
}

/// 任务做到哪了。项目看板的三列。
abstract final class Status {
  static const todo = 'todo', doing = 'doing', done = 'done';
  static const all = [todo, doing, done];
  static const labels = {todo: '待办', doing: '进行中', done: '完成'};
}

abstract final class ProjectStatus {
  static const active = 'active', done = 'done', someday = 'someday';
  static const labels = {active: '进行中', done: '已完成', someday: '搁置'};
}

/// 一条记录的只读快照：字段名 → 值。
abstract class Record {
  Record(this.id, this.fields);
  final String id;
  final Map<String, Object?> fields;

  String? str(String f) {
    final v = fields[f];
    return v is String && v.isNotEmpty ? v : null;
  }

  bool flag(String f) => fields[f] == true;
  bool get deleted => flag('deleted');
  String get created => str('created') ?? '';
}

class Task extends Record {
  Task(super.id, super.fields);

  String get title => str('title') ?? '';

  /// 录入时的原话。
  String? get raw => str('raw');
  String get bucket => str('bucket') ?? Bucket.inbox;
  String get status => str('status') ?? Status.todo;
  bool get done => status == Status.done;
  String? get space => str('space');
  String? get project => str('project');

  /// 截止：最晚什么时候。
  String? get due => str('due');

  /// 计划：打算哪天做，只有日期。
  String? get plan => str('plan');

  /// 时间块的起止。有起点的任务才进日历。
  String? get start => str('start');
  String? get end => str('end');

  /// 重复规则，RRULE 的写法。[start] 是第一次的时间。
  String? get rrule => str('rrule');

  /// 重复的事做到哪一次了：那一次的开始时间。
  String? get doneThrough => str('doneThrough');
  Set<String> get skipped => {...?str('exdate')?.split(',')};

  /// 重复的事换成接下来要做的那一次：今天起、还没做过的第一次。不重复的原样返回；全部做完或过完了返回 null。
  Task? next(DateTime now) {
    final rule = Recurrence.parse(rrule), from = start;
    if (rule == null || from == null) return this;
    final today = When.date(now), length = end == null ? null : When.parse(end!)!.difference(When.parse(from)!);
    for (final when in rule.from(from, except: skipped)) {
      if (When.dayOf(when).compareTo(today) < 0 || (doneThrough != null && when.compareTo(doneThrough!) <= 0)) continue;
      final last = length == null ? null : When.parse(when)!.add(length);
      return Task(id, {...fields, 'start': when, if (last != null) 'end': When.hasTime(from) ? When.dateTime(last) : When.date(last)});
    }
    return null;
  }

  String? get waitingFor => str('waitingFor');

  /// 等别人的事，打算什么时候去确认。
  String? get followUp => str('followUp');
  String? get location => str('location');
  String? get context => str('context');
  int? get estimate => (fields['estimate'] as num?)?.toInt();
  String? get importance => str('importance');
  String? get url => str('url');
  String? get notes => str('notes');
  String? get doneAt => str('doneAt');

  /// 导出到日历时用的全局编号，重复导入导出靠它认出是同一件事。
  String get uid => str('uid') ?? '$id@machine-heart';

  /// 排序和「今天有什么」用的那个时间：时间块 > 截止 > 计划 > 回访。
  String? get anchor => start ?? due ?? plan ?? followUp;

  bool get open => !done && bucket != Bucket.trash;
}

class Project extends Record {
  Project(super.id, super.fields);

  String get name => str('name') ?? '';

  /// 做成什么样算完。
  String? get outcome => str('outcome');
  String? get parent => str('parent');
  String? get space => str('space');
  String get status => str('status') ?? ProjectStatus.active;
}

/// 空间：这件事是以什么身份做的。个人、公司、家庭，可以自己加。
class Space extends Record {
  Space(super.id, super.fields);

  String get name => str('name') ?? id;

  /// 调色板里的第几个颜色。
  int get color => (fields['color'] as num?)?.toInt() ?? 0;
  int get order => (fields['order'] as num?)?.toInt() ?? 0;
}

abstract final class Spaces {
  static const personal = 'personal', work = 'work', family = 'family';
}
