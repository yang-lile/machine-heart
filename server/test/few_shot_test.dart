import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:intake_core/intake_core.dart';
import 'package:intake_server/intake_server.dart';
import 'package:test/test.dart';

void main() {
  test('给几个例子就能认自定义分类：例子越多认出越多，普通事很少被误认', () async {
    final analyzer = loadAnalyzer('../app/assets/model');
    final data = jsonDecode(File('test/few_shot.json').readAsStringSync()) as Map<String, dynamic>;
    final classes = (data['classes'] as Map).cast<String, List<dynamic>>();
    final vec = <String, Float32List>{};
    for (final t in [...classes.keys, ...classes.values.expand((v) => v), ...data['other'] as List]) {
      vec[t as String] = await analyzer.embed(t);
    }
    final random = Random(0);
    final hits = <double>[];
    for (final shots in [3, 9]) {
      var right = 0, wrong = 0, asked = 0, mistaken = 0, others = 0;
      for (var trial = 0; trial < 10; trial++) {
        final shuffled = {for (final c in classes.entries) c.key: [...c.value]..shuffle(random)};
        final other = [...data['other'] as List]..shuffle(random);
        final model = FewShot.fit([
          for (final c in shuffled.entries) ...[(vec[c.key]!, c.key), for (final t in c.value.take(shots)) (vec[t]!, c.key)],
          for (final t in other.take(40)) (vec[t]!, null),
        ]);
        for (final c in shuffled.entries) {
          for (final t in c.value.skip(shots)) {
            final (label, p) = model.classify(vec[t]!);
            asked++;
            if (p >= 0.5 && label != null) label == c.key ? right++ : wrong++;
          }
        }
        for (final t in other.skip(40)) {
          final (label, p) = model.classify(vec[t]!);
          others++;
          if (p >= 0.5 && label != null) mistaken++;
        }
      }
      print('每类 $shots 个例子：认对 ${(100 * right / asked).round()}%，认成别的类 ${(100 * wrong / asked).round()}%，普通事被误认 ${(100 * mistaken / others).round()}%');
      expect(right, greaterThan(wrong * 2));
      expect(mistaken / others, lessThan(0.12));
      hits.add(right / asked);
    }
    expect(hits[1], greaterThan(hits[0]));
    expect(hits[1], greaterThan(0.35));
  });
}
