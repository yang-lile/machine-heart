import 'dart:convert';

import 'intake.dart';
import 'models.dart';
import 'when.dart';
import 'workspace.dart';

/// 一条经验：这句话模型原来怎么判（was 开头的字段）、用户最后定成什么。
///
/// 存成普通记录，跟着账号同步，所以在一台设备上纠正过，别的设备也会。
class Lesson extends Record {
  Lesson(super.id, super.fields);

  String get text => str('text') ?? '';
  String? get intent => str('intent');
  String? get wasIntent => str('wasIntent');

  /// 盒子的编号，或者 `project`（建成项目）。留在收集箱的不算表过态，为 null。
  String? get bucket => str('bucket');
  String? get space => str('space');
  String? get project => str('project');
  String? get title => str('title');
  int? get estimate => (fields['estimate'] as num?)?.toInt();
  String? get context => str('context');
  String? get importance => str('importance');
  String get updated => str('updated') ?? '';

  /// 用户的决定和模型的判断有出入。
  bool get corrected => [for (final f in _compared) fields[f] != null && fields[_was(f)] != null && fields[f] != fields[_was(f)]].contains(true);
}

/// 一句话该在哪儿切开。[starts] 是每件事从第几个字开始。
class CutLesson extends Record {
  CutLesson(super.id, super.fields);
  String get text => str('text') ?? '';
  List<int> get starts => [for (final s in (str('starts') ?? '0').split(',')) ?int.tryParse(s)];
  bool get corrected => str('was') != null && str('was') != str('starts');
}

const _compared = ['intent', 'bucket', 'space', 'title', 'estimate', 'context', 'importance'];
String _was(String f) => 'was${f[0].toUpperCase()}${f.substring(1)}';

final _noise = RegExp(r'[\s\p{P}\p{S}]', unicode: true);

/// 去掉空白和标点、统一小写。两句话这样处理后相同，就当是同一句。
String lessonKey(String text) => text.toLowerCase().replaceAll(_noise, '');

/// 由内容算出的编号：各设备上同一句话得到同一条记录，后一次的决定覆盖前一次。
String lessonId(String text) {
  var h1 = 0x1234567, h2 = 0x7654321;
  for (final b in utf8.encode(lessonKey(text))) {
    // 每步都不超过 2^53，网页端的整数也算得准。
    h1 = (h1 * 16777 + b + 1) % 0xfffffffb;
    h2 = (h2 * 65599 + b * 31 + 7) % 0xffffffef;
  }
  return h1.toRadixString(16).padLeft(8, '0') + h2.toRadixString(16).padLeft(8, '0');
}

extension Lessons on Workspace {
  List<Lesson> get lessons => all('lesson', Lesson.new).where((l) => l.text.isNotEmpty).toList();
  List<CutLesson> get cutLessons => all('cut', CutLesson.new).where((l) => l.text.isNotEmpty).toList();
  Lesson? lessonFor(String text) => one('lesson', lessonId(text), Lesson.new);
  CutLesson? cutLessonFor(String text) => one('cut', lessonId(text), CutLesson.new);

  void _write(String kind, String text, Map<String, Object?> fields) {
    if (lessonKey(text).isEmpty) return;
    set(kind, lessonId(text), {'text': text, 'updated': When.dateTime(now), 'deleted': null, ...fields});
  }

  /// 用户确认了一条草稿（改过或没改过都算），记下来。
  void rememberDraft(Draft d) {
    final item = d.item, raw = item['原话'];
    if (raw is! String) return;
    final f = d.fields, kept = d.kind == DraftKind.task || d.kind == DraftKind.project;
    // 项目没有时长、情境这些字段，空着不代表用户把它们清掉了。
    final task = d.kind == DraftKind.task;
    final bucket = d.kind == DraftKind.project ? 'project' : f['bucket'];
    final title = d.title;
    _write('lesson', raw, {
      'intent': d.intent,
      'wasIntent': item['意图'],
      'bucket': kept && bucket != Bucket.inbox ? bucket : null,
      'wasBucket': item['分区'],
      'space': kept ? f['space'] : null,
      'wasSpace': d.guessedSpace,
      'project': f['project'],
      'title': title.isEmpty ? null : title,
      'wasTitle': item['标题'],
      // 没有预估、情境的，是用户清掉了或模型没给，不算一个答案。
      'estimate': task ? f['estimate'] : null,
      'wasEstimate': item['预估分钟'],
      'context': task && item['情境'] != null ? f['context'] ?? '无' : null,
      'wasContext': item['情境'],
      'importance': task && item['重要度'] != null ? f['importance'] ?? 'normal' : null,
      'wasImportance': item['重要度'],
    });
  }

  /// 用户后来又改了这条任务。
  ///
  /// 归属（空间、项目）、预估这些随时改都算纠正；盒子只有「从收集箱分出去」才算，
  /// 因为别的移动多半是事情有了进展，不是当初判错了。
  void rememberEdit(Task before, Map<String, Object?> after) {
    final text = before.raw ?? before.title;
    final f = <String, Object?>{
      for (final k in const ['space', 'project', 'estimate', 'context', 'importance', 'title'])
        if (after.containsKey(k) && after[k] != before.fields[k] && after[k] != null) k: after[k],
    };
    final bucket = after['bucket'];
    if (before.bucket == Bucket.inbox && bucket is String && bucket != Bucket.inbox && bucket != Bucket.trash) f['bucket'] = bucket;
    if (f.isEmpty) return;
    // 「原样收下」没问过模型；用户既然把它分了类，就是一件新记的事。
    if (lessonFor(text)?.intent == null) f['intent'] = 'add';
    _write('lesson', text, f);
  }

  /// 直接教：这句话属于这个空间或项目。
  void teach(String text, {String? space, String? project}) => _write('lesson', text, {'space': ?space, 'project': ?project});

  void rememberCuts(String text, List<int> starts, {required List<int> was}) => _write('cut', text, {'starts': starts.join(','), 'was': was.join(',')});

  /// 忘掉全部经验。
  void forgetLessons() {
    for (final kind in const ['lesson', 'cut']) {
      for (final r in kind == 'lesson' ? lessons : cutLessons) {
        set(kind, r.id, {'deleted': true});
      }
    }
  }
}

const _itemKeys = {'bucket': '分区', 'estimate': '预估分钟', 'context': '情境', 'importance': '重要度'};
const _names = {'bucket': '盒子', 'estimate': '时长', 'context': '情境', 'importance': '重要度', 'space': '空间', 'project': '项目'};

/// 按一条相近的经验改模型的输出，返回改过的副本和改了哪几项。
///
/// 只纠正同一种错：上次模型判成 A、用户改成 B，这次模型又判成 A，才改成 B。
/// 「给小周发合同」和「等小周发合同」句子很像、盒子却不同，靠这一条分得开。
(Map<String, Object?>, List<String>) applyLesson(Map<String, Object?> item, Lesson l) {
  final out = {...item}, changed = <String>[];
  if (item['意图'] != (l.intent ?? item['意图'])) return (out, changed);
  for (final MapEntry(key: field, value: key) in _itemKeys.entries) {
    final want = l.fields[field], was = l.fields[_was(field)];
    if (want == null || was == null || want == was || item[key] != was) continue;
    // 没说时间的事进不了日程。
    if (want == Bucket.calendar && item['时间'] == null) continue;
    out[key] = want;
    changed.add(_names[field]!);
  }
  if (lessonKey('${item['原话']}') == lessonKey(l.text) && l.title != null && l.title != item['标题']) {
    out['标题'] = l.title;
    changed.add('标题');
  }
  // 盒子有以前的决定撑腰，就不算拿不准了。
  if (l.bucket != null && out['分区'] == l.bucket) out['置信度'] = 1.0;
  if (changed.isNotEmpty) out['依据'] = [...?(item['依据'] as List?), '按你以前的改法调整了${changed.join('、')}'];
  return (out, changed);
}

/// 重训输出头时，一条经验能给出哪些头的标准答案（头的名字 → 选项编号）。选项的顺序由 intake_core 定，这里传进来。
Map<String, int> lessonLabels(
  Lesson l, {
  required List<String> intents,
  required List<String> contexts,
  required List<int> estimates,
  required List<String> importances,
}) {
  final out = <String, int>{};
  void put(String head, int i) {
    if (i >= 0) out[head] = i;
  }

  if (l.intent != null) put('intent', intents.indexOf(l.intent!));
  final b = l.bucket;
  // 意图不是新增时（完成、取消、提问），后面这些问题没有意义。
  if (l.intent != 'add' || b == null || b == Bucket.trash) return out;
  if (b == Bucket.reference || b == Bucket.someday) {
    out['act'] = b == Bucket.reference ? 1 : 2;
    return out;
  }
  out['act'] = 0;
  out['single'] = b == 'project' ? 0 : 1;
  if (b != 'project') {
    out['mine'] = b == Bucket.waiting ? 0 : 1;
    out['spec'] = b == Bucket.calendar ? 1 : 0;
    if (l.estimate != null) {
      put('est', estimates.indexOf(l.estimate!));
      if (b != Bucket.waiting) out['two'] = l.estimate! <= 2 ? 1 : 0;
    }
    if (l.context != null) put('ctx', contexts.indexOf(l.context!));
  }
  if (l.importance != null) put('imp', importances.indexOf(l.importance!));
  // 自己加的空间说不准是工作还是生活，不拿来教。
  if (l.space == Spaces.work) out['domain'] = 0;
  if (l.space == Spaces.personal || l.space == Spaces.family) out['domain'] = 1;
  return out;
}
