/// 一句话 → 若干条目：模型负责分类和圈片段，时间换算和分区走规则。
///
/// 和 Python 版（train.predict + pipeline.py）、JavaScript 版（web/intake.js）逐步对应，
/// 改这里之后要跑 `dart test`，它会拿 Python 版在同一批句子上的输出逐字段对拍。
library;

import 'dart:math' as math;

import 'timeparse.dart';
import 'tokenizer.dart';

const intents = ['add', 'done', 'cancel', 'reschedule', 'query', 'mark'];
const acts = ['actionable', 'reference', 'someday'];
const contexts = ['无', '电脑', '电话', '外出', '家里'];
const estimates = [2, 10, 30, 60, 120, 240];
const domains = ['work', 'life'];
const importances = ['low', 'normal', 'high'];

const _heads = [('intent', 6), ('act', 3), ('single', 2), ('two', 2), ('mine', 2), ('spec', 2), ('ctx', 5), ('est', 6), ('domain', 2), ('imp', 3)];

/// 句级输出的宽度（各分类头拼在一起）。
const clsWidth = 33;

/// 字级输出每个词的宽度：标题 BIO 3 + 实体 BIO 7 + 是否一件事的起点 2。
const tokWidth = 12;
const _nTitle = 3, _nEnt = 7;
const _entTypes = ['TIME', 'PER', 'LOC'];

/// 置信度低于它的条目会带一条「把握不大」的提示。
const lowConfidence = 0.6;

/// 模型一次前向的输出：[cls] 长 [clsWidth]，[tok] 长 `词数 × tokWidth`。
class ModelOutput {
  const ModelOutput(this.cls, this.tok);
  final List<double> cls;
  final List<double> tok;
}

/// 跑一次模型。[ids] 是含 [CLS]、[SEP] 的词编号，注意力掩码全 1。
typedef Infer = Future<ModelOutput> Function(List<int> ids);

typedef _Span = (int, int, String);

class _Prediction {
  _Prediction(this.chars, this.labels, this.conf, this.spans, this.seg);
  final List<String> chars;
  final Map<String, int> labels;
  final Map<String, double> conf;
  final List<_Span> spans;
  final List<int> seg;
}

int _argmax(List<double> a, int from, int n) {
  var best = 0;
  for (var k = 1; k < n; k++) {
    if (a[from + k] > a[from + best]) best = k;
  }
  return best;
}

double _softmaxMax(List<double> a, int from, int n) {
  var m = double.negativeInfinity;
  for (var k = 0; k < n; k++) {
    m = math.max(m, a[from + k]);
  }
  var sum = 0.0;
  for (var k = 0; k < n; k++) {
    sum += math.exp(a[from + k] - m);
  }
  return 1 / sum;
}

List<_Span> _spansFromBio(List<int> tags, List<(int, int)> offsets, List<String> types) {
  final out = <_Span>[];
  (int, int, String)? cur;
  for (var i = 0; i < tags.length; i++) {
    final (a, b) = offsets[i];
    if (a == b) continue;
    final t = tags[i];
    final ty = t > 0 ? types[(t - 1) ~/ 2] : null;
    final begin = t > 0 && (t - 1).isEven;
    if (cur != null && (ty != cur.$3 || begin)) {
      out.add(cur);
      cur = null;
    }
    if (ty != null) cur = cur == null ? (a, b, ty) : (cur.$1, b, ty);
  }
  if (cur != null) out.add(cur);
  return out;
}

// 切开多件事之后，每段首尾要去掉的连接词和标点
final _edge = RegExp(r'^(?:[\s，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了|完了|再(?=[^见]))+|(?:[\s，,。；;、！!~…]|然后|还有|另外|顺便|以及|同时|对了还要|对了|还要|完了|再|面完)+$');
final _lead = RegExp(r'^(?:嗯+|那个|对了|哦对了|呃|诶|话说|帮我记一下|记一下|提醒我|记得|别忘了|待办[:：]?|todo)[\s，,：:]*', caseSensitive: false);
final _url = RegExp(r'https?://\S+');

String _strip(String s, String set) {
  final cs = [for (final r in s.runes) String.fromCharCode(r)];
  var a = 0, b = cs.length;
  while (a < b && set.contains(cs[a])) {
    a++;
  }
  while (b > a && set.contains(cs[b - 1])) {
    b--;
  }
  return cs.sublist(a, b).join();
}

/// 五问 → 分区。按 GTD 五问的顺序。
(String, List<String>) clarify({
  required bool actionable,
  String? nonActionable,
  bool single = false,
  bool two = false,
  bool mine = true,
  String? waitingFor,
  bool spec = false,
  String? due,
}) {
  if (!actionable) return (nonActionable!, ['① 不可行动 → $nonActionable']);
  final trail = ['① 可行动'];
  if (!single) return ('project', [...trail, '② 一步搞不定 → 项目清单']);
  trail.add('② 一步能搞定');
  if (two) return ('next', [...trail, '③ 2 分钟内能搞定 → 立即做']);
  trail.add('③ 超过 2 分钟');
  if (!mine) return ('waiting', [...trail, '④ 不该我做（${waitingFor ?? '对方'}）→ 等待清单']);
  trail.add('④ 我来做');
  if (spec) {
    if (due != null) return ('calendar', [...trail, '⑤ 有特定时间 → 日历']);
    return ('next', [...trail, '⑤ 说有特定时间但没给出时间，先放执行清单']);
  }
  return ('next', [...trail, '⑤ 没有特定时间 → 执行清单']);
}

class Analyzer {
  Analyzer(this.vocab, this.infer);

  /// 词 → 编号。
  final Map<String, int> vocab;
  final Infer infer;

  /// 由词表列表（下标即编号）构造。
  factory Analyzer.fromVocabList(List<String> list, Infer infer) => Analyzer({for (var i = 0; i < list.length; i++) list[i]: i}, infer);

  Future<_Prediction> _predict(String text) async {
    final enc = tokenize(text, vocab);
    final out = await infer(enc.ids);
    final n = enc.ids.length;
    if (out.cls.length != clsWidth || out.tok.length != n * tokWidth) {
      throw StateError('模型输出形状不对：cls ${out.cls.length}，tok ${out.tok.length}，词数 $n');
    }
    final labels = <String, int>{}, conf = <String, double>{};
    var at = 0;
    for (final (name, width) in _heads) {
      labels[name] = _argmax(out.cls, at, width);
      conf[name] = _softmaxMax(out.cls, at, width);
      at += width;
    }
    final title = <int>[], ent = <int>[], seg = <int>[];
    for (var i = 0; i < n; i++) {
      title.add(_argmax(out.tok, i * tokWidth, _nTitle));
      ent.add(_argmax(out.tok, i * tokWidth + _nTitle, _nEnt));
      seg.add(_argmax(out.tok, i * tokWidth + _nTitle + _nEnt, 2));
    }
    var ts = _spansFromBio(title, enc.offsets, const ['TITLE']);
    if (ts.length > 1) {
      // 标题被打断成几截时，取首尾合成一段
      ts = [(ts.map((s) => s.$1).reduce(math.min), ts.map((s) => s.$2).reduce(math.max), 'TITLE')];
    }
    final starts = <int>{0};
    for (var i = 0; i < n; i++) {
      final (a, b) = enc.offsets[i];
      if (a != b && seg[i] == 1) starts.add(a);
    }
    return _Prediction(enc.chars, labels, conf, [...ts, ..._spansFromBio(ent, enc.offsets, _entTypes)], starts.toList()..sort());
  }

  String _title(List<String> chars, List<_Span> spans) {
    final times = spans.where((s) => s.$3 == 'TIME').toList();
    bool inTime(int i) => times.any((s) => s.$1 <= i && i < s.$2);
    final titles = spans.where((s) => s.$3 == 'TITLE').toList();
    if (titles.isNotEmpty) {
      var best = titles.first;
      for (final s in titles) {
        if (s.$2 - s.$1 > best.$2 - best.$1) best = s;
      }
      final t = _strip([for (var i = best.$1; i < best.$2; i++) if (!inTime(i)) chars[i]].join(), ' ，,');
      if (t.runes.length >= 2) return t;
    }
    final rest = [for (var i = 0; i < chars.length; i++) if (!inTime(i)) chars[i]].join();
    final t = _strip(rest.replaceFirst(_lead, ''), ' ，,。前之');
    return t.isEmpty ? chars.join() : t;
  }

  Map<String, Object> _item(_Prediction p, DateTime now) {
    final chars = p.chars, lab = p.labels;
    final text = chars.join();
    final sorted = [...p.spans]..sort((x, y) => x.$1 != y.$1 ? x.$1 - y.$1 : x.$2 - y.$2);
    String? first(String ty) {
      for (final s in sorted) {
        if (s.$3 == ty) return chars.sublist(s.$1, s.$2).join();
      }
      return null;
    }

    final intent = intents[lab['intent']!];
    final timeText = first('TIME');
    final due = timeText == null ? null : parseTime(timeText, now);
    final item = <String, Object?>{'原话': text, '意图': intent, '标题': _title(chars, p.spans)};
    final used = ['intent'];
    switch (intent) {
      case 'done':
        item['操作'] = '找到这件事，标成完成';
      case 'cancel':
        item['操作'] = '找到这件事，放进回收箱';
      case 'reschedule':
        item.addAll({'操作': '找到这件事，改时间', '新时间': due, '时间原文': timeText});
      case 'query':
        item['操作'] = '这是提问，交给大模型回答';
        if (timeText != null) item['问的时间'] = due ?? timeText;
      default:
        final act = intent == 'add' ? acts[lab['act']!] : (!text.contains('http') && lab['act'] == 1 ? 'reference' : 'someday');
        used.add('act');
        if (intent == 'mark') {
          item['收藏'] = true;
          final m = _url.firstMatch(text);
          if (m != null) item['链接'] = m[0];
        }
        String bucket;
        List<String> trail;
        if (act != 'actionable') {
          (bucket, trail) = clarify(actionable: false, nonActionable: act);
        } else {
          final mine = lab['mine'] == 1;
          final who = mine ? null : first('PER');
          final single = lab['single'] == 1, two = single && lab['two'] == 1, spec = lab['spec'] == 1;
          used.addAll(['single', 'two', 'mine', 'spec', 'ctx', 'est', 'domain']);
          (bucket, trail) = clarify(actionable: true, single: single, two: two, mine: mine, waitingFor: who, spec: spec && mine, due: due);
          item.addAll({
            '时间': mine ? due : null,
            '时间原文': timeText,
            '情境': contexts[lab['ctx']!],
            '预估分钟': estimates[lab['est']!],
            '领域': domains[lab['domain']!],
            '重要度': importances[lab['imp']!],
          });
          if (!mine) item.addAll({'等谁': who ?? '对方', '什么时候确认': due});
          final loc = first('LOC');
          if (loc != null) item['地点'] = loc;
        }
        item.addAll({'分区': bucket, '依据': trail});
    }
    final conf = used.map((h) => p.conf[h]!).reduce(math.min);
    item['置信度'] = (conf * 100).round() / 100;
    if (conf < lowConfidence) item['提示'] = '把握不大，建议交给大模型或留在收集箱';
    return {
      for (final e in item.entries)
        if (e.value != null) e.key: e.value!,
    };
  }

  /// 分析一句话。返回的每个条目是有序的「字段名 → 值」，字段名和 Python 版一致。
  /// [now] 用来换算「明天」「周五」这类相对时间，不传取当前本地时间。
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now}) async {
    now ??= DateTime.now();
    final first = await _predict(text);
    final cuts = [...first.seg, first.chars.length];
    if (cuts.length == 2) return [_item(first, now)];
    final out = <Map<String, Object>>[];
    for (var i = 0; i + 1 < cuts.length; i++) {
      final piece = first.chars.sublist(cuts[i], cuts[i + 1]).join().replaceAll(_edge, '');
      if (piece.isNotEmpty) out.add(_item(await _predict(piece), now));
    }
    return out;
  }
}
