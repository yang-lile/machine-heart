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

  /// 这个空间的日程写进手机上哪个系统日历。每台设备的日历编号不同，但同一账号下通常一致，所以也同步。
  String? get calendar => str('calendar');
}

abstract final class Spaces {
  static const personal = 'personal', work = 'work', family = 'family';
}
