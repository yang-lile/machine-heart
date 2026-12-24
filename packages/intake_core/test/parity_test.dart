import 'dart:convert';
import 'dart:io';

import 'package:intake_core/intake_core.dart';
import 'package:test/test.dart';

/// 置信度是浮点数，两边四舍五入可能差 0.01，不参与逐字段比较。
List<Map<String, Object?>> _comparable(List<dynamic> items) => [
  for (final it in items)
    {
      for (final e in (it as Map).entries)
        if (e.key != '置信度' && e.key != '提示') e.key as String: e.value,
    },
];

void main() {
  final fixture = jsonDecode(File('test/fixture.json').readAsStringSync()) as Map<String, dynamic>;
  final calls = fixture['calls'] as Map<String, dynamic>;
  final now = DateTime.parse(fixture['now'] as String);
  final vocab = (jsonDecode(File('../../app/assets/model/vocab.json').readAsStringSync()) as List).cast<String>();
  final analyzer = Analyzer.fromVocabList(vocab, (ids) async {
    final hit = calls[ids.join(' ')] as Map<String, dynamic>?;
    if (hit == null) throw StateError('夹具里没有这串词编号：分词结果和 Python 版不一致');
    List<double> f(String k) => [for (final x in hit[k] as List) (x as num).toDouble()];
    return ModelOutput(f('cls'), f('tok'));
  });

  test('和 Python 版逐字段一致', () async {
    final rows = fixture['rows'] as List;
    final bad = <String>[];
    for (final row in rows) {
      final text = row['text'] as String;
      try {
        final got = await analyzer.analyze(text, now: now);
        final a = jsonEncode(_comparable(got)), b = jsonEncode(_comparable(row['items'] as List));
        if (a != b) bad.add('$text\n  期望 $b\n  得到 $a');
        for (var i = 0; a == b && i < got.length; i++) {
          expect((got[i]['置信度'] as num) - (row['items'][i]['置信度'] as num), closeTo(0, 0.011), reason: text);
        }
      } catch (e) {
        bad.add('$text\n  $e');
      }
    }
    expect(bad, isEmpty, reason: '${bad.length}/${rows.length} 句不一致：\n${bad.take(10).join('\n')}');
    expect(rows.length, greaterThan(200));
  });

  group('时间换算', () {
    final thu = DateTime(2026, 12, 24, 10, 0); // 周四
    for (final (text, want) in const [
      ('明天下午三点', '2026-12-25T15:00'),
      ('周五', '2026-12-25'),
      ('下周二下午四点', '2026-12-29T16:00'),
      ('这周日', '2026-12-27'),
      ('四点', '2026-12-24T16:00'),
      ('九点', '2026-12-25T09:00'),
      ('月底', '2026-12-31'),
      ('元旦', '2027-01-01'),
      ('3号', '2027-01-03'),
      ('2月30号', null),
      ('半小时后', '2026-12-24T10:30'),
      ('三天后', '2026-12-27'),
      ('晚上7:30', '2026-12-24T19:30'),
      ('明年', null),
    ]) {
      test(text, () => expect(parseTime(text, thu), want));
    }
  });
}
