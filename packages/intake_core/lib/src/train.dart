/// 在设备上用这个人的纠正重训输出头。
///
/// 编码器不动，只训最后的线性层：实验里把编码器一起训并没有更好，还会忘掉切分；
/// 只训线性层是凸问题，几百条样本几秒钟就能算完。每个头各训各的、各自把关：
/// 交叉验证里修好的显著多于弄坏的才换上，否则留着出厂的。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'analyzer.dart';
import 'heads.dart';
import 'softmax.dart';

/// 一条训练样本。没有标注的部分留空，不参与对应头的训练。
class TrainRow {
  const TrainRow(this.text, this.features, {this.labels = const {}, this.title, this.starts});
  final String text;
  final SentenceFeatures features;

  /// 句级头的名字 → 选项编号。
  final Map<String, int> labels;

  /// 标题在原话里的 [起, 止)，按码点。`(0, 0)` 表示这句话没有标题。
  final (int, int)? title;

  /// 每件事从第几个字开始。
  final List<int>? starts;
}

/// 一个头这次的结果。[fixed]、[broken] 是交叉验证里从错变对、从对变错的条数。
typedef HeadReport = ({String name, int samples, int fixed, int broken, bool adopted});
typedef TrainResult = ({PersonalHeads heads, List<HeadReport> report});

const _folds = 4;
// 离出厂权重越远罚得越重：纠正不多的时候，新头和出厂的差不多。
const _pull = 0.003;
// 出厂模型判错、用户改过来的句子更要紧，一句顶几句。
const _correctionWeight = 4.0;
// 回放样本里最多允许新错这么多。
const _mayForget = 0.01;

/// 读出厂的输出头（tools/dump_training.py 写的）：cls 权重、cls 偏置、tok 权重、tok 偏置。
Map<String, Float64List> readBaseHeads(ByteData data) {
  final want = ((clsWidth + tokWidth) * (hiddenWidth + 1)) * 4;
  if (data.lengthInBytes != want) throw FormatException('输出头文件长度不对：${data.lengthInBytes}，应为 $want');
  double at(int i) => data.getFloat32(i * 4, Endian.little);
  const tokBase = clsWidth * (hiddenWidth + 1);
  return {
    for (final h in allHeads)
      h.name: Float64List.fromList([
        for (var k = h.at; k < h.at + h.width; k++) ...[
          for (var d = 0; d < hiddenWidth; d++) at((h.perToken ? tokBase : 0) + k * hiddenWidth + d),
          at((h.perToken ? tokBase + tokWidth * hiddenWidth : clsWidth * hiddenWidth) + k),
        ],
      ]),
  };
}

// 一句话对某个头的标签：句级头一个，字级头每个词一个（-1 是不算）。没标注返回 null。
List<int>? _target(TrainRow r, Head h) {
  if (!h.perToken) {
    final y = r.labels[h.name];
    return y == null ? null : [y];
  }
  final offsets = r.features.offsets;
  if (h.name == 'seg') {
    final starts = r.starts;
    return starts == null ? null : [for (final (a, b) in offsets) a == b ? -1 : (starts.contains(a) ? 1 : 0)];
  }
  final title = r.title;
  if (h.name != 'title' || title == null) return null;
  final (s, e) = title;
  return [for (final (a, b) in offsets) a == b ? -1 : (a < e && b > s ? (a <= s ? 1 : 2) : 0)];
}

SoftmaxData _data(List<TrainRow> mine, List<TrainRow> replay, Head h, Float64List old) {
  final xs = <(Float32List, int)>[], ys = <int>[], groups = [0.0, 0.0], from = <(int, double)>[];
  for (final (g, rows) in [mine, replay].indexed) {
    for (final r in rows) {
      final t = _target(r, h);
      if (t == null) continue;
      final weight = g == 0 && !_right(r, h, old, t) ? _correctionWeight : 1.0;
      for (final (i, y) in t.indexed) {
        if (y < 0) continue;
        xs.add((h.perToken ? r.features.hid : r.features.pool, i));
        ys.add(y);
        from.add((g, weight));
        groups[g] += weight;
      }
    }
  }
  final x = Float32List(xs.length * hiddenWidth);
  for (final (n, (source, i)) in xs.indexed) {
    x.setRange(n * hiddenWidth, (n + 1) * hiddenWidth, source, i * hiddenWidth);
  }
  // 纠正和回放各占一半分量，不管各有多少条。
  return SoftmaxData(hiddenWidth, x, Int32List.fromList(ys), Float64List.fromList([for (final (g, w) in from) w / groups[g]]));
}

int _answer(TrainRow r, Head h, Float64List w) => [for (var k = 0; k < h.width; k++) k].firstWhere((k) => _right(r, h, w, [k]));

/// 用户的习惯和出厂约定相反的那些类：至少三次把它改成别的，而且改掉的比留着的多。
/// 出厂的回放样本里这些类和他矛盾，拿来训练只会互相打架，也不该算「忘了」。
Set<int> _overruled(List<TrainRow> mine, Head h, Float64List old) {
  if (h.perToken) return const {};
  final changed = <int, int>{}, kept = <int, int>{};
  for (final r in mine) {
    final want = r.labels[h.name]!, was = _answer(r, h, old);
    kept.update(want, (n) => n + 1, ifAbsent: () => 1);
    if (was != want) changed.update(was, (n) => n + 1, ifAbsent: () => 1);
  }
  return {for (final MapEntry(key: k, value: n) in changed.entries) if (n >= 3 && n > (kept[k] ?? 0)) k};
}

bool _right(TrainRow r, Head h, Float64List w, List<int> target) {
  final x = h.perToken ? r.features.hid : r.features.pool;
  for (final (i, y) in target.indexed) {
    if (y < 0) continue;
    var best = 0, top = double.negativeInfinity;
    for (var k = 0; k < h.width; k++) {
      final row = k * (hiddenWidth + 1);
      var s = w[row + hiddenWidth];
      for (var d = 0; d < hiddenWidth; d++) {
        s += w[row + d] * x[i * hiddenWidth + d];
      }
      if (s > top) {
        top = s;
        best = k;
      }
    }
    if (best != y) return false;
  }
  return true;
}

/// [mine] 是这个人的纠正，[replay] 是出厂带的回放样本，[base] 是出厂的输出头。
/// 纯计算，放到后台 isolate 里跑。[only] 限定训哪些头，测试用。
TrainResult trainHeads({required Map<String, Float64List> base, required List<TrainRow> mine, required List<TrainRow> replay, Set<String>? only}) {
  final adopted = <String, Float32List>{};
  final report = <HeadReport>[];
  for (final h in allHeads) {
    if (h.name == 'ent' || (only != null && !only.contains(h.name))) continue; // 时间、人、地点没有逐字的纠正来源
    final rows = mine.where((r) => _target(r, h) != null).toList();
    final old = base[h.name]!;
    // 出厂的头已经全对，或者样本太少，训了也没有依据判断好坏。
    final wrong = rows.where((r) => !_right(r, h, old, _target(r, h)!)).length;
    if (rows.length < _folds * 2 || wrong < 3) {
      report.add((name: h.name, samples: rows.length, fixed: 0, broken: 0, adopted: false));
      continue;
    }
    final overruled = _overruled(rows, h, old);
    final replayed = overruled.isEmpty ? replay : [for (final r in replay) if (!overruled.contains(r.labels[h.name])) r];
    // 切分按「一件事」「几件事」分开计：只看总数的话，改好前者、弄坏后者也会显得进步了。
    final fixed = [0, 0], broken = [0, 0];
    var forgot = 0;
    for (var f = 0; f < _folds; f++) {
      List<TrainRow> keep(List<TrainRow> all, bool test) => [for (final (i, r) in all.indexed) if ((i % _folds == f) == test) r];
      final w = fitSoftmax(_data(keep(rows, false), keep(replayed, false), h, old), h.width, start: old, pull: _pull);
      for (final r in keep(rows, true)) {
        final t = _target(r, h)!, was = _right(r, h, old, t), now = _right(r, h, w, t);
        final group = h.name == 'seg' && r.starts!.length > 1 ? 1 : 0;
        if (was != now) (now ? fixed : broken)[group]++;
      }
      for (final r in keep(replayed, true)) {
        final t = _target(r, h);
        if (t == null) continue;
        final was = _right(r, h, old, t), now = _right(r, h, w, t);
        if (was != now) forgot += now ? -1 : 1;
      }
    }
    final up = fixed[0] + fixed[1], down = broken[0] + broken[1];
    // McNemar 检验：修好和弄坏的差距要大到不像碰运气（约 93% 把握），9 比 4 这种不算。
    final ok = up > down && (up - down) * (up - down) > 3 * (up + down) && fixed[0] >= broken[0] && fixed[1] >= broken[1] && forgot <= math.max(1, replay.length * _mayForget);
    report.add((name: h.name, samples: rows.length, fixed: up, broken: down, adopted: ok));
    if (ok) adopted[h.name] = Float32List.fromList(fitSoftmax(_data(rows, replayed, h, old), h.width, start: old, pull: _pull));
  }
  return (heads: PersonalHeads(adopted), report: report);
}
