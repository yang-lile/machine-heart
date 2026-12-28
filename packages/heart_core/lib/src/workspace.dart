import 'dart:convert';
import 'dart:math';

import 'cell.dart';
import 'hlc.dart';
import 'models.dart';
import 'when.dart';

/// 全部数据在内存里的样子，以及所有修改的入口。
///
/// 每次修改都拆成格子、盖上戳、写进 [store]，并标记为待同步。
/// 别的设备传来的格子经 [merge] 进来，逐格比戳，后写的赢。
class Workspace {
  Workspace(this.store, {required String node, int Function()? clock, DateTime Function()? now})
    : hlc = Hlc(node, clock: clock),
      _now = now ?? DateTime.now {
    for (final c in store.load()) {
      _put(c);
      hlc.observe(c.stamp);
    }
    _seed();
  }

  final CellStore store;
  final Hlc hlc;
  final DateTime Function() _now;
  final _records = <String, Map<String, Map<String, Cell>>>{};
  final _listeners = <void Function()>[];
  final _random = Random.secure();

  DateTime get now => _now();

  void addListener(void Function() f) => _listeners.add(f);
  void removeListener(void Function() f) => _listeners.remove(f);
  void _notify() {
    for (final f in [..._listeners]) {
      f();
    }
  }

  void _put(Cell c) => ((_records[c.kind] ??= {})[c.id] ??= {})[c.field] = c;

  // 内置三个空间。编号固定，所以各设备各自初始化也不会重复；戳最小，用户改名后不会被盖回去。
  void _seed() {
    const seeds = [(Spaces.personal, '个人', 0), (Spaces.work, '公司', 1), (Spaces.family, '家庭', 2)];
    final missing = <Cell>[];
    for (final (id, name, n) in seeds) {
      if (_records['space']?[id] != null) continue;
      missing.addAll([Cell('space', id, 'name', name, Hlc.seed), Cell('space', id, 'color', n, Hlc.seed), Cell('space', id, 'order', n, Hlc.seed)]);
    }
    if (missing.isEmpty) return;
    missing.forEach(_put);
    store.write(missing, dirty: false);
  }

  /// 只记在本机、不同步的一张小表。
  Map<String, Object?> readMetaMap(String key) => switch (jsonDecode(store.meta(key) ?? '{}')) {
    final Map<String, Object?> m => m,
    _ => {},
  };
  void writeMetaMap(String key, Map<String, Object?> value) => store.setMeta(key, value.isEmpty ? null : jsonEncode(value));

  String newId() => List.generate(16, (_) => _random.nextInt(16).toRadixString(16)).join();

  Map<String, Object?> _fields(String kind, String id) => {for (final c in (_records[kind]?[id] ?? const <String, Cell>{}).values) c.field: c.value};

  /// 改一条记录的若干字段。值没变的字段不动，免得白白制造同步流量。
  void set(String kind, String id, Map<String, Object?> fields) {
    final old = _records[kind]?[id];
    final cells = <Cell>[
      for (final e in fields.entries)
        if (old?[e.key] == null ? e.value != null : old![e.key]!.value != e.value) Cell(kind, id, e.key, e.value, hlc.next()),
    ];
    if (cells.isEmpty) return;
    cells.forEach(_put);
    store.write(cells, dirty: true);
    _notify();
  }

  /// 合并别处来的格子，返回真正采纳了几个。
  int merge(Iterable<Cell> cells) {
    final accepted = <Cell>[];
    for (final c in cells) {
      hlc.observe(c.stamp);
      final mine = _records[c.kind]?[c.id]?[c.field];
      if (mine != null && mine.stamp.compareTo(c.stamp) >= 0) continue;
      _put(c);
      accepted.add(c);
    }
    if (accepted.isNotEmpty) {
      store.write(accepted, dirty: false);
      _notify();
    }
    return accepted.length;
  }

  /// 某一种记录的全部（不含删掉的）。
  Iterable<T> all<T extends Record>(String kind, T Function(String, Map<String, Object?>) make) sync* {
    for (final id in (_records[kind] ?? const <String, Map<String, Cell>>{}).keys) {
      final r = make(id, _fields(kind, id));
      if (!r.deleted) yield r;
    }
  }

  /// 按编号取一条，没有或删掉了返回 null。
  T? one<T extends Record>(String kind, String? id, T Function(String, Map<String, Object?>) make) {
    if (id == null || _records[kind]?[id] == null) return null;
    final r = make(id, _fields(kind, id));
    return r.deleted ? null : r;
  }

  // ── 空间 ──

  List<Space> get spaces => all('space', Space.new).toList()..sort((a, b) => a.order != b.order ? a.order - b.order : a.created.compareTo(b.created));
  Space? space(String? id) => one('space', id, Space.new);

  String addSpace(String name) {
    final id = newId();
    final all = spaces;
    final order = all.isEmpty ? 0 : all.last.order + 1;
    set('space', id, {'name': name, 'color': order, 'order': order, 'created': When.dateTime(now)});
    return id;
  }

  /// 删空间不删里面的东西：它们变成「没有空间」，仍然能在「全部」里看到。
  void deleteSpace(String id) => set('space', id, {'deleted': true});

  // ── 任务 ──

  Iterable<Task> get tasks => all('task', Task.new);
  Task? task(String? id) => one('task', id, Task.new);

  String addTask(Map<String, Object?> fields, {String? id}) {
    id ??= newId();
    set('task', id, {'bucket': Bucket.inbox, 'status': Status.todo, 'created': When.dateTime(now), ...fields});
    return id;
  }

  void updateTask(String id, Map<String, Object?> fields) {
    final f = {...fields};
    // 重复的事做完的是这一次，不是整件事；后面没有了才算整件做完。
    final t = task(id);
    if (f['status'] == Status.done && t?.rrule != null) {
      final current = t!.next(now);
      if (current != null) {
        f['doneThrough'] = current.start;
        if (Task(id, {...t.fields, 'doneThrough': current.start}).next(now) != null) f.remove('status');
      }
    }
    if (f.containsKey('status')) f['doneAt'] = f['status'] == Status.done ? When.dateTime(now) : null;
    set('task', id, f);
  }

  void deleteTask(String id) => set('task', id, {'deleted': true});

  int _byAnchor(Task a, Task b) {
    final x = a.anchor, y = b.anchor;
    if (x != null && y != null && x != y) return x.compareTo(y);
    if ((x == null) != (y == null)) return x == null ? 1 : -1;
    return a.created != b.created ? a.created.compareTo(b.created) : a.id.compareTo(b.id);
  }

  // 重复的事列接下来的那一次。它的时间是算出来的，要改原来那条请用 [task] 取。
  List<Task> _upcoming(Iterable<Task> all) => [for (final t in all) ?t.next(now)]..sort(_byAnchor);

  /// 某个盒子里没做完的事。[space] 传 null 看全部空间。
  List<Task> inBucket(String bucket, {String? space}) =>
      _upcoming(tasks.where((t) => t.bucket == bucket && !t.done && (space == null || t.space == space)));

  /// 有时间的、还没做完的事，按时间排。
  List<Task> agenda({String? space}) => _upcoming(tasks.where((t) => t.open && t.anchor != null && (space == null || t.space == space)));

  // ── 项目 ──

  /// 项目最多两层（项目 → 子项目），任务挂在任意一层，合起来三层。
  static const maxProjectDepth = 2;

  Iterable<Project> get projects => all('project', Project.new);
  Project? project(String? id) => one('project', id, Project.new);

  String addProject(Map<String, Object?> fields) {
    final id = newId();
    set('project', id, {'status': ProjectStatus.active, 'created': When.dateTime(now), ...fields});
    return id;
  }

  void updateProject(String id, Map<String, Object?> fields) => set('project', id, fields);

  /// 删项目时，子项目和任务上移一层，不跟着删。
  void deleteProject(String id) {
    final parent = project(id)?.parent;
    for (final p in childProjects(id)) {
      set('project', p.id, {'parent': parent});
    }
    for (final t in tasks.where((t) => t.project == id).toList()) {
      set('task', t.id, {'project': parent});
    }
    set('project', id, {'deleted': true});
  }

  /// 第几层：顶层项目是 1。上级被删了的按顶层算。
  int depthOf(String? id) {
    var depth = 0;
    final seen = <String>{};
    for (var p = project(id); p != null && seen.add(p.id); p = project(p.parent)) {
      depth++;
    }
    return depth;
  }

  bool canHaveChildren(String? id) => depthOf(id) < maxProjectDepth;

  /// [parent] 传 null 取顶层项目（包括上级已被删掉的）。
  List<Project> childProjects(String? parent, {String? space}) => projects.where((p) {
    final up = project(p.parent)?.id;
    return up == parent && (space == null || parent != null || p.space == space);
  }).toList()..sort((a, b) => a.created != b.created ? a.created.compareTo(b.created) : a.id.compareTo(b.id));

  /// 直接挂在这个项目下的任务（不含子项目的）。
  List<Task> tasksIn(String project) => tasks.where((t) => t.project == project && t.bucket != Bucket.trash).toList()..sort(_byAnchor);

  /// 这个项目连同子项目里的全部任务。
  List<Task> tasksUnder(String project) => [...tasksIn(project), for (final p in childProjects(project)) ...tasksUnder(p.id)];

  /// 项目的下一步：正在做的优先，其次是「下一步」盒子里最早的那件。没有就是卡住了。
  Task? nextAction(String project) {
    final open = tasksUnder(project).where((t) => !t.done && (t.status == Status.doing || t.bucket == Bucket.next || t.bucket == Bucket.calendar)).toList();
    if (open.isEmpty) return null;
    open.sort((a, b) => a.status != b.status ? (a.status == Status.doing ? -1 : 1) : _byAnchor(a, b));
    return open.first;
  }

  // ── 把人和空间对上 ──

  /// 记住「提到这个人就是这个空间」。来自用户手动改空间的那一下。
  void learnPerson(String person, String space) => set('hint', person, {'space': space});

  String? spaceOfPerson(String person) {
    final id = _records['hint']?[person]?['space']?.value;
    return id is String && space(id) != null ? id : null;
  }

  /// 这句话里提到的、已经记住归属的人对应的空间。
  String? spaceHintIn(String text) {
    for (final person in (_records['hint'] ?? const <String, Map<String, Cell>>{}).keys) {
      if (person.isNotEmpty && text.contains(person)) {
        final s = spaceOfPerson(person);
        if (s != null) return s;
      }
    }
    return null;
  }
}
