import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intake_core/intake_core.dart';
import 'package:intake_server/intake_server.dart';
import 'package:test/test.dart';

const _model = '../app/assets/model';

void main() {
  late Analyzer analyzer;
  late Map<String, Float64List> base;
  setUpAll(() {
    analyzer = loadAnalyzer(_model);
    base = readBaseHeads(ByteData.sublistView(File('$_model/heads-v1.bin').readAsBytesSync()));
  });

  Future<List<TrainRow>> rows(List<dynamic> json) async => [
    for (final r in json)
      TrainRow(
        r['x'] as String,
        await analyzer.features(r['x'] as String),
        labels: ((r['c'] ?? const <String, int>{}) as Map).cast<String, int>(),
        title: r['t'] == null ? null : ((r['t'] as List)[0] as int, (r['t'] as List)[1] as int),
        starts: (r['s'] as List).cast<int>(),
      ),
  ];

  test('出厂输出头的文件和模型里的一致：整套换上去，结果不变', () async {
    analyzer.personal = PersonalHeads({for (final e in base.entries) e.key: Float32List.fromList(e.value)});
    for (final text in ['明天下午三点跟张总过一下Q1预算', '买牛奶，取快递，给妈妈打电话', '公司wifi密码是 abcd1234', '周会改到明天上午十点']) {
      final now = DateTime(2026, 12, 24, 10);
      expect(await analyzer.analyze(text, now: now), await analyzer.analyze(text, now: now, plain: true), reason: text);
    }
    analyzer.personal = null;
  });

  test('句向量：说的是一回事就近，不相干就远；乘 127 取整后够用', () async {
    double sim(Float32List a, Float32List b) => [for (var i = 0; i < a.length; i++) a[i] * b[i]].reduce((x, y) => x + y);
    final a = await analyzer.embed('给妈妈打电话'), b = await analyzer.embed('打个电话给妈'), c = await analyzer.embed('约瓷砖师傅来量尺寸');
    expect(sim(a, a), closeTo(1, 1e-3));
    expect(sim(a, b), greaterThan(0.75));
    expect(sim(a, c), lessThan(0.6));
    final item = (await analyzer.analyze('给妈妈打电话', detail: true)).single;
    expect(item['起点'], 0);
    expect(item['向量'], hasLength(embWidth));
    expect((await analyzer.analyze('给妈妈打电话')).single.containsKey('向量'), isFalse);
  });

  test('用户指定切分和意图', () async {
    final whole = await analyzer.analyze('买牛奶，取快递，给妈妈打电话', cuts: const [0]);
    expect(whole, hasLength(1));
    final two = await analyzer.analyze('买牛奶，取快递，给妈妈打电话', cuts: const [0, 4], detail: true);
    expect([for (final it in two) (it['原话'], it['起点'])], [('买牛奶', 0), ('取快递，给妈妈打电话', 4)]);
    final done = await analyzer.analyze('周报', intent: 'done');
    expect(done.single['意图'], 'done');
    expect(done.single.containsKey('分区'), isFalse);
  });

  test('重训：三折合计，没见过的句子判得更准，原来会的没忘', () async {
    final replay = await rows(jsonDecode(File('$_model/replay.json').readAsStringSync()) as List);
    final all = await rows(jsonDecode(File('test/lessons.json').readAsStringSync()) as List);
    int right(List<TrainRow> rows, Head h, List<double> w) {
      var ok = 0;
      for (final r in rows) {
        final y = r.labels[h.name];
        if (y == null) continue;
        var best = 0, top = double.negativeInfinity;
        for (var k = 0; k < h.width; k++) {
          var s = w[k * 257 + 256];
          for (var d = 0; d < hiddenWidth; d++) {
            s += w[k * 257 + d] * r.features.pool[d];
          }
          if (s > top) (top, best) = (s, k);
        }
        if (best == y) ok++;
      }
      return ok;
    }

    final watch = Stopwatch()..start();
    final before = <String, int>{}, after = <String, int>{};
    late TrainResult last;
    for (var fold = 0; fold < 3; fold++) {
      final unseen = [for (final (i, r) in all.indexed) if (i % 3 == fold) r], mine = [for (final (i, r) in all.indexed) if (i % 3 != fold) r];
      last = trainHeads(base: base, mine: mine, replay: replay, only: {for (final h in clsHeads) h.name});
      for (final h in clsHeads) {
        final now = last.heads.weights[h.name] ?? base[h.name]!;
        before.update(h.name, (n) => n + right(unseen, h, base[h.name]!), ifAbsent: () => right(unseen, h, base[h.name]!));
        after.update(h.name, (n) => n + right(unseen, h, now), ifAbsent: () => right(unseen, h, now));
        expect(right(replay, h, now), greaterThanOrEqualTo(right(replay, h, base[h.name]!) - 6), reason: '${h.name} 忘得太多');
      }
    }
    print('三次重训共 ${watch.elapsedMilliseconds} 毫秒；没见过的句子答对：${[for (final h in before.keys) '$h ${before[h]}→${after[h]}'].join('，')}');
    for (final h in before.keys) {
      expect(after[h], greaterThanOrEqualTo(before[h]!), reason: h);
    }
    expect(after['act']! - before['act']!, greaterThanOrEqualTo(10));

    // 存下来再读回来，结果一样
    final again = PersonalHeads.fromJson((jsonDecode(jsonEncode(last.heads.toJson())) as Map).cast<String, Object?>());
    expect(again.weights, last.heads.weights);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('纠正太少或者都和模型一致时，什么都不换', () async {
    final replay = (await rows((jsonDecode(File('$_model/replay.json').readAsStringSync()) as List).sublist(0, 60)));
    final result = trainHeads(base: base, mine: replay.sublist(0, 5), replay: replay);
    expect(result.heads.weights, isEmpty);
    expect(result.report.every((r) => !r.adopted), isTrue);
  });
}
