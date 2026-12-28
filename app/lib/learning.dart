import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:heart_core/heart_core.dart';
import 'package:intake_core/intake_core.dart' hide lowConfidence;

import 'engine.dart';

/// 一句话读出来的结果：在哪儿切开、拆成了哪几条草稿。
class Reading {
  Reading(this.text, this.starts, this.modelStarts, this.drafts);
  final String text;

  /// 每件事从第几个字开始。
  final List<int> starts;

  /// 模型自己是怎么切的。
  final List<int> modelStarts;
  final List<Draft> drafts;
}

/// 上一次重训的情况。
typedef Training = ({DateTime at, int lessons, List<HeadReport> report});

// 普通的日常事，认自定义分类时当反例：没有它们，随便一句话都会被认成已有的某一类。
const _commonThings = [
  '图书馆借两本书', '下周去理发', '把垃圾倒了', '把技术方案写完', '去药店买药', '收拾车库', '和发小吃饭', '把周报填了', '点个外卖', '和奶奶逛街', //
  '去医院复查', '给狗买狗粮', '去打印店打印照片', '调研报告更新一下', '给前端回个电话', '约个体检', '把会议纪要写完', '预约维修师傅', '晾衣服', '升级依赖', //
  '重构流水线', '买牛奶', '取快递', '开组会', '给妈妈打电话', '交电费', '订机票', '回复客户邮件', '报销差旅费', '看牙医', '洗车', '买菜做饭', '修电脑', '带孩子去公园', '续签护照', '准备生日礼物',
];

const _headsKey = 'learn.heads';

/// 从用户的纠正里学。三件事，由快到慢：
///
/// 1. 记住：确认草稿时记下「模型怎么判的、最后定成什么」，下次遇到相近的句子、又犯同样的错，就照改。
/// 2. 认新分类：用某个空间或项目里已有的几句话当例子，现场训一个小分类器。
/// 3. 重训：攒够以后，用全部纠正重训模型的输出头，有把握变好的才换上。只在原生应用里有。
class Learner extends ChangeNotifier {
  Learner(this.ws, {this.background = true}) {
    ws.addListener(_onChange);
    final saved = _saved;
    if (saved != null) {
      last = (
        at: DateTime.tryParse('${saved['at']}') ?? DateTime(2000),
        lessons: saved['lessons'] as int? ?? 0,
        report: [
          for (final r in saved['report'] as List? ?? const [])
            (name: r['n'] as String, samples: r['s'] as int, fixed: r['f'] as int, broken: r['b'] as int, adopted: r['a'] as bool),
        ],
      );
    }
  }

  final Workspace ws;

  /// 攒够了自动重训，空闲时补算句向量。测试里关掉。
  final bool background;
  IntakeEngine? _engine;
  final _vectors = <String, Float32List>{};
  bool _stale = true;
  Timer? _autoTimer;

  Training? last;

  /// 正在重训时是 0 到 1，否则 null。
  double? progress;
  String? trainError;

  /// 至少有这么多句才重训，之后每多这么多句再来一次。
  static const firstTraining = 30, nextTraining = 20;

  bool get canTrain => _engine?.canTrain ?? false;
  int get known => ws.lessons.length;
  int get corrected => ws.lessons.where((l) => l.corrected).length + ws.cutLessons.where((l) => l.corrected).length;
  int get sinceTraining => known - (last?.lessons ?? 0);

  Map<String, dynamic>? get _saved {
    final raw = ws.store.meta(_headsKey);
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  /// 换了模型版本：旧的输出头是照旧模型训的，不能接着用，得用同样的纠正重训一次。
  bool get outdated => _saved != null && _engine != null && _saved!['model'] != _engine!.modelVersion;

  Future<void> attach(IntakeEngine engine) async {
    _engine = engine;
    final heads = outdated ? null : _saved?['heads'];
    if (heads is Map && engine.canTrain) await engine.usePersonal(PersonalHeads.fromJson(heads.cast<String, Object?>()));
    if (background) unawaited(_warm().then((_) => _maybeTrain()).catchError((Object _) {}));
  }

  void _onChange() => _stale = true;

  // ── 句向量 ──

  static Float32List _unpack(List<int> v) => Float32List.fromList([for (final x in v) x / 127]);

  // 补算还没有向量的句子。向量只由句子和模型决定，存在本机，不同步。
  Future<void> _warm() async {
    final engine = _engine;
    if (engine == null) return;
    final want = <String>{..._commonThings, for (final l in ws.lessons) l.text, for (final s in ws.spaces) s.name, for (final p in ws.projects) p.name};
    final missing = <String>[];
    for (final t in want) {
      final id = lessonId(t);
      if (_vectors.containsKey(id)) continue;
      // 存的时候带上模型版本，换了模型就重算。
      final saved = (ws.store.meta('vec.$id') ?? '').split('|');
      saved.length == 2 && saved[0] == engine.modelVersion ? _vectors[id] = _unpack(Int8List.sublistView(base64.decode(saved[1]))) : missing.add(t);
    }
    for (var i = 0; i < missing.length; i += 16) {
      final part = missing.sublist(i, i + 16 > missing.length ? missing.length : i + 16);
      final vectors = await engine.embed(part);
      for (final (n, t) in part.indexed) {
        final id = lessonId(t);
        _vectors[id] = _unpack(vectors[n]);
        ws.store.setMeta('vec.$id', '${engine.modelVersion}|${base64.encode(Uint8List.sublistView(Int8List.fromList(vectors[n])))}');
      }
    }
    if (missing.isNotEmpty) _stale = true;
  }

  // ── 认分类 ──

  FewShot? _spaces, _projects;

  /// 有这么多例子才开始认。
  static const minExamples = 3;

  FewShot? _fit(Map<String, String> names, String? Function(Lesson) of, {required bool worthIt}) {
    final count = <String, int>{};
    final lessons = ws.lessons..sort((a, b) => b.updated.compareTo(a.updated));
    for (final l in lessons) {
      final id = of(l);
      if (id != null && names.containsKey(id)) count.update(id, (n) => n + 1, ifAbsent: () => 1);
    }
    final classes = {for (final e in count.entries) if (e.value >= minExamples) e.key};
    if (classes.isEmpty || !worthIt) return null;
    return FewShot.fit([
      for (final t in _commonThings) if (_vectors[lessonId(t)] case final v?) (v, null),
      // 分类的名字本身也是一个例子
      for (final id in classes) if (_vectors[lessonId(names[id]!)] case final v?) (v, id),
      for (final l in lessons.take(400))
        if (_vectors[l.id] case final v?) (v, classes.contains(of(l)) ? of(l) : null),
    ]);
  }

  void _refit() {
    if (!_stale) return;
    _stale = false;
    const builtIn = {Spaces.personal, Spaces.work, Spaces.family};
    // 内置的三个空间模型和规则本来就会判；没有自己加的空间、也没改过归属，就不用另外训。
    final worth = ws.lessons.any((l) => l.space != null && (!builtIn.contains(l.space) || (l.str('wasSpace') != null && l.str('wasSpace') != l.space)));
    _spaces = _fit({for (final s in ws.spaces) s.id: s.name}, (l) => l.space, worthIt: worth);
    _projects = _fit({for (final p in ws.projects) if (p.status == ProjectStatus.active) p.id: p.name}, (l) => l.project, worthIt: true);
  }

  // ── 读一句话 ──

  // 最相近的一条经验：同一句话优先，否则要够像、意图也一样。
  Lesson? _nearest(String text, String intent, Float32List? v) {
    final same = ws.lessonFor(text);
    if (same != null) return same;
    if (v == null) return null;
    Lesson? best;
    var top = nearEnough;
    for (final l in ws.lessons) {
      final u = _vectors[l.id];
      if (u == null || (l.intent != null && l.intent != intent)) continue;
      final s = similarity(u, v);
      if (s >= top) (top, best) = (s, l);
    }
    return best;
  }

  Future<Draft> _draft(IntakeEngine engine, Map<String, Object?> item, {String? space, String? forced}) async {
    final raw = item['原话'] as String, said = item['意图'] as String;
    final vector = item['向量'] is List ? _unpack((item['向量'] as List).cast<int>()) : null;
    var seen = item;
    final same = ws.lessonFor(raw)?.intent;
    if (forced == null && same != null && same != said) {
      // 这句话上次就判错了意思，直接按用户说的意思重读。
      seen = (await engine.analyze(raw, now: ws.now, cuts: const [0], intent: same, detail: true)).single;
    }
    final original = {...seen, '意图': said};
    final near = forced == null ? _nearest(raw, seen['意图'] as String, vector) : null;
    final (fixed, changed) = near == null ? (seen, const <String>[]) : applyLesson(seen, near);
    final d = draftFromItem(ws, fixed, space: space, original: original);
    if (seen != item) d.learned.add('意思');
    d.learned.addAll(changed);
    if (d.kind != DraftKind.task && d.kind != DraftKind.project) return d;

    _refit();
    String? home = near?.space, project = near?.project;
    final was = near?.str('wasSpace');
    if (home != null && was != null && was != d.guessedSpace) home = null;
    if (home == null && _spaces != null && vector != null && ws.spaceHintIn(raw) == null) {
      final (id, sure) = _spaces!.classify(vector);
      // 内置空间原来就有规则在判，要更有把握才推翻它。
      if (id != null && sure >= (const {Spaces.personal, Spaces.work, Spaces.family}.contains(id) ? 0.7 : 0.5)) home = id;
    }
    if (project == null && _projects != null && vector != null && d.kind == DraftKind.task) {
      final (id, sure) = _projects!.classify(vector);
      if (id != null && sure >= 0.5) project = id;
    }
    if (home != null && home != d.fields['space'] && ws.space(home) != null) {
      d.fields['space'] = home;
      d.learned.add('空间');
    }
    if (project != null && d.kind == DraftKind.task && ws.project(project) != null) {
      d.fields['project'] = project;
      d.learned.add('项目');
    }
    return d;
  }

  /// 读一句话，用上以前的经验。[cuts] 是用户指定的切法；[was] 是改切法之前的那次结果。
  Future<Reading> read(String text, {String? space, List<int>? cuts, Reading? was}) async {
    final engine = _engine!;
    await _warm();
    final known = cuts == null ? ws.cutLessonFor(text) : null;
    final use = cuts ?? (known != null && known.corrected ? known.starts : null);
    final items = await engine.analyze(text, now: ws.now, cuts: use, detail: true);
    final starts = use ?? [for (final it in items) it['起点'] as int? ?? 0];
    final modelStarts = was?.modelStarts ?? (use == null ? starts : [for (final s in (known?.str('was') ?? '0').split(',')) int.parse(s)]);
    final drafts = <Draft>[];
    for (final item in items) {
      final d = await _draft(engine, item, space: space);
      // 模型拿不准的先放收集箱，不替人做决定。
      if (d.kind == DraftKind.task && d.confidence < lowConfidence) d.fields['bucket'] = Bucket.inbox;
      drafts.add(d);
    }
    return Reading(text, starts, modelStarts, drafts);
  }

  /// 用户说「不对，这其实是……」：按指定的意思重读一条。[bucket] 只在意图是新增时有用，`project` 表示建成项目。
  Future<Draft> reread(Draft d, String intent, {String? bucket, String? space}) async {
    final raw = d.item['原话'] as String;
    final item = <String, Object?>{...(await _engine!.analyze(raw, now: ws.now, cuts: const [0], intent: intent, detail: true)).single};
    final modelBucket = d.item['分区'] ?? item['分区'];
    if (bucket == 'project' || (bucket != null && item['分区'] == 'project')) item['分区'] = bucket;
    item['置信度'] = 1.0;
    return draftFromItem(ws, item, space: space, original: {...item, '意图': d.item['意图'], '分区': ?modelBucket});
  }

  // ── 记 ──

  /// 确认了 [drafts] 里这几条。
  void remember(Reading reading, List<Draft> drafts) {
    if (reading.starts.length > 1 || reading.modelStarts.length > 1) ws.rememberCuts(reading.text, reading.starts, was: reading.modelStarts);
    drafts.forEach(ws.rememberDraft);
    if (background) {
      _autoTimer?.cancel();
      _autoTimer = Timer(const Duration(seconds: 5), () => _warm().then((_) => _maybeTrain()).catchError((Object _) {}));
    }
  }

  // ── 重训 ──

  bool get auto => ws.store.meta('learn.auto') != 'off';
  set auto(bool on) {
    ws.store.setMeta('learn.auto', on ? null : 'off');
    notifyListeners();
  }

  void _maybeTrain() {
    if (!auto || !canTrain || progress != null || known < firstTraining || (sinceTraining < nextTraining && !outdated)) return;
    unawaited(train());
  }

  /// 拿来重训的样本：最近的 800 句，加上切分。[all] 时不限条数。
  List<TrainText> trainingRows({bool all = false}) {
    final rows = <TrainText>[];
    final lessons = ws.lessons..sort((a, b) => b.updated.compareTo(a.updated));
    for (final l in lessons.take(all ? lessons.length : 800)) {
      final labels = lessonLabels(l, intents: intents, contexts: contexts, estimates: estimates, importances: importances);
      if (labels.isEmpty) continue;
      final at = l.title == null ? -1 : l.text.indexOf(l.title!);
      final from = at < 0 ? 0 : l.text.substring(0, at).runes.length;
      rows.add((text: l.text, labels: labels, title: at < 0 ? null : (from, from + l.title!.runes.length), starts: const [0]));
    }
    for (final c in ws.cutLessons.take(all ? ws.cutLessons.length : 400)) {
      // 整句当一件事的，上面已经有一条同样的了。
      if (c.starts.length > 1) rows.add((text: c.text, labels: const {}, title: null, starts: c.starts));
    }
    return rows;
  }

  /// 导出成训练数据的格式（一行一条 JSON），可以直接交给 `train.py --extra`。
  String exportLessons() => [
    for (final r in trainingRows(all: true))
      jsonEncode({
        'text': r.text,
        'labels': {...r.labels, if (r.labels['intent'] case final i?) 'intent': intents[i]},
        'spans': [if (r.title case (final a, final b)?) [a, b, 'TITLE']],
        'seg': r.starts ?? const [0],
        // 时间、人、地点没有逐字的纠正，训练时跳过，别当成「没有」。
        'no_ent': true,
        if (r.title == null) 'has_title': false,
      }),
  ].map((l) => '$l\n').join();

  Future<void> train() async {
    final engine = _engine;
    if (engine == null || !engine.canTrain || progress != null) return;
    progress = 0;
    trainError = null;
    notifyListeners();
    try {
      final count = known;
      final result = await engine.train(
        trainingRows(),
        onProgress: (p) {
          progress = p;
          notifyListeners();
        },
      );
      final at = ws.now;
      ws.store.setMeta(
        _headsKey,
        jsonEncode({
          'model': engine.modelVersion,
          'at': at.toIso8601String(),
          'lessons': count,
          'heads': result.heads.toJson(),
          'report': [for (final r in result.report) {'n': r.name, 's': r.samples, 'f': r.fixed, 'b': r.broken, 'a': r.adopted}],
        }),
      );
      await engine.usePersonal(result.heads);
      last = (at: at, lessons: count, report: result.report);
    } catch (e) {
      trainError = '$e';
    } finally {
      progress = null;
      notifyListeners();
    }
  }

  /// 忘掉学过的一切，变回出厂的样子。空间和项目里的任务不受影响。
  Future<void> forget() async {
    ws.forgetLessons();
    ws.store.setMeta(_headsKey, null);
    last = null;
    await _engine?.usePersonal(null);
    notifyListeners();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    ws.removeListener(_onChange);
    super.dispose();
  }
}
