import 'models.dart';
import 'when.dart';
import 'workspace.dart';

/// 草稿是什么性质的。
enum DraftKind {
  /// 新任务，落进某个盒子。
  task,

  /// 一步做不完的事，建成项目。
  project,

  /// 对已有任务的操作：完成、取消、改期。
  action,

  /// 提问。答案是 [Draft.matches] 里列出的任务。
  query,
}

/// 模型拆出来的一条，等用户确认后才落库。确认前字段都可以改。
class Draft {
  Draft(this.kind, this.fields, {this.intent = 'add', this.target, this.matches = const [], this.confidence = 1, this.trail = const [], this.item = const {}, this.guessedSpace});

  DraftKind kind;

  /// 任务或项目的字段，和库里的字段名一致。
  final Map<String, Object?> fields;
  final String intent;

  /// [DraftKind.action] 要操作的那条任务。没找到就是 null。
  Task? target;
  final List<Task> matches;
  final double confidence;

  /// 模型是怎么分到这个盒子的。
  final List<String> trail;

  /// 模型的原始输出。用户确认时拿它和最后的结果比，记成经验。
  Map<String, Object?> item;

  /// 没有经验可参考时会归到的空间。
  final String? guessedSpace;

  /// 哪几处用了以前的经验，给人看的。
  final List<String> learned = [];

  String get title => (fields['title'] ?? fields['name'] ?? '') as String;
}

const _familyWords = ['妈', '爸', '老婆', '老公', '媳妇', '孩子', '儿子', '女儿', '宝宝', '爷爷', '奶奶', '外公', '外婆', '姥', '家里', '家长会', '幼儿园', '全家', '亲戚', '物业', '房东'];

/// 这句话归哪个空间：记住的人 > 家庭常用词 > 模型判断的领域。
String guessSpace(Workspace ws, String text, {String? domain, String? fallback}) {
  final known = ws.spaceHintIn(text);
  if (known != null) return known;
  String pick(String id) => ws.space(id) != null ? id : (fallback ?? ws.spaces.firstOrNull?.id ?? id);
  if (_familyWords.any(text.contains)) return pick(Spaces.family);
  if (domain == 'work') return pick(Spaces.work);
  if (domain == 'life') return pick(Spaces.personal);
  return fallback ?? pick(Spaces.personal);
}

Set<String> _bigrams(String s) {
  final cs = s.replaceAll(RegExp(r'[\s，,。.！!？?、的了把]'), '').runes.map(String.fromCharCode).toList();
  if (cs.length < 2) return {cs.join()};
  return {for (var i = 0; i + 1 < cs.length; i++) cs[i] + cs[i + 1]};
}

/// 在没做完的任务里找「说的是哪件事」。按两字片段的重合度，过半才算找到。
Task? findTask(Workspace ws, String said) {
  final want = _bigrams(said);
  if (want.isEmpty || want.first.isEmpty) return null;
  Task? best;
  var bestScore = 0.0;
  for (final t in ws.tasks.where((t) => t.open)) {
    final have = _bigrams(t.title);
    final score = want.intersection(have).length / (want.length < have.length ? want.length : have.length);
    if (score > bestScore || (score == bestScore && best != null && t.created.compareTo(best.created) > 0)) {
      best = t;
      bestScore = score;
    }
  }
  return bestScore >= 0.5 ? best : null;
}

/// 把模型输出的一个条目变成草稿。[item] 的字段名见 intake_core 的 Analyzer。
/// [space] 是当前正在看的空间，拿不准时用它。[original] 是按经验改过之前的模型输出。
Draft draftFromItem(Workspace ws, Map<String, Object?> item, {String? space, Map<String, Object?>? original}) {
  original ??= item;
  final raw = (item['原话'] ?? '') as String;
  final title = (item['标题'] ?? raw) as String;
  final intent = (item['意图'] ?? 'add') as String;
  final confidence = (item['置信度'] as num?)?.toDouble() ?? 1;
  final trail = [...?(item['依据'] as List?)?.cast<String>()];

  switch (intent) {
    case 'done' || 'cancel':
      return Draft(DraftKind.action, {'title': title}, intent: intent, target: findTask(ws, title), confidence: confidence, item: original);
    case 'reschedule':
      return Draft(DraftKind.action, {'title': title, 'when': item['新时间']}, intent: intent, target: findTask(ws, title), confidence: confidence, item: original);
    case 'query':
      final asked = item['问的时间'];
      final day = asked is String && When.parse(asked) != null ? When.dayOf(asked) : When.date(ws.now);
      final hits = ws.agenda().where((t) => When.dayOf(t.anchor!).compareTo(day) <= 0).toList();
      return Draft(DraftKind.query, {'title': raw, 'day': day}, intent: intent, matches: hits, confidence: confidence, item: original);
  }

  final guessed = guessSpace(ws, raw, domain: item['领域'] as String?, fallback: space);
  var bucket = (item['分区'] ?? Bucket.inbox) as String;
  if (bucket == 'project') {
    return Draft(DraftKind.project, {'name': title, 'space': guessed, 'raw': raw}, confidence: confidence, trail: trail, item: original, guessedSpace: guessed);
  }
  if (!Bucket.all.contains(bucket)) bucket = Bucket.inbox;
  final when = item['时间'] as String?;
  final estimate = (item['预估分钟'] as num?)?.toInt();
  final fields = <String, Object?>{
    'title': title,
    'raw': raw,
    'bucket': bucket,
    'space': guessed,
    'context': item['情境'] == '无' ? null : item['情境'],
    'estimate': estimate,
    'importance': item['重要度'] == 'normal' ? null : item['重要度'],
    'location': item['地点'],
    'waitingFor': item['等谁'],
    'followUp': item['什么时候确认'],
    'url': item['链接'],
  };
  if (when != null) {
    if (bucket == Bucket.calendar) {
      // 说了具体时刻的是时间块，长度先按模型估的时长；只说了哪天的是整天。
      fields['start'] = when;
      if (When.hasTime(when)) fields['end'] = When.dateTime(When.parse(when)!.add(Duration(minutes: estimate == null || estimate < 15 ? 60 : estimate)));
    } else {
      fields['due'] = when;
    }
  }
  fields.removeWhere((_, v) => v == null);
  return Draft(DraftKind.task, fields, intent: intent, confidence: confidence, trail: trail, item: original, guessedSpace: guessed);
}

/// 模型拿不准的草稿改放收集箱，等人来分。
const lowConfidence = 0.6;

/// 确认一条草稿，落库。返回一句给人看的结果。
String commitDraft(Workspace ws, Draft d) {
  switch (d.kind) {
    case DraftKind.task:
      ws.addTask(d.fields);
      return '「${d.title}」放进了${Bucket.labels[d.fields['bucket']] ?? '收集箱'}';
    case DraftKind.project:
      ws.addProject({'name': d.title, 'space': d.fields['space']});
      return '建了项目「${d.title}」';
    case DraftKind.action:
      final t = d.target;
      if (t == null) return '没找到「${d.title}」说的是哪件事';
      switch (d.intent) {
        case 'done':
          ws.updateTask(t.id, {'status': Status.done});
          return '「${t.title}」标成完成了';
        case 'cancel':
          ws.updateTask(t.id, {'bucket': Bucket.trash});
          return '「${t.title}」放进了回收箱';
        default:
          final when = d.fields['when'] as String?;
          if (when == null) return '没听出「${t.title}」要改到什么时候';
          if (t.start != null) {
            final from = When.parse(t.start!), to = When.parse(t.end ?? ''), next = When.parse(when)!;
            final keepLength = from != null && to != null && When.hasTime(when) && When.hasTime(t.start!);
            ws.updateTask(t.id, {'start': when, 'end': keepLength ? When.dateTime(next.add(to.difference(from))) : null});
          } else {
            ws.updateTask(t.id, {'due': when});
          }
          return '「${t.title}」改到了 ${When.human(when, ws.now)}';
      }
    case DraftKind.query:
      return d.matches.isEmpty ? '那天没有安排' : '找到 ${d.matches.length} 件';
  }
}
