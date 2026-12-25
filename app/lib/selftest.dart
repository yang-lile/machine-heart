import 'dart:convert';

import 'package:flutter/services.dart';

import 'engine.dart';

/// 自检结果：用内置的一批句子跑一遍，和 Python 版的参考输出逐字段比对。
class SelfTestResult {
  SelfTestResult(this.total, this.mismatches, this.elapsed);
  final int total;

  /// 不一致的句子（原话）。
  final List<String> mismatches;
  final Duration elapsed;

  bool get passed => mismatches.isEmpty;
  double get msPerSentence => elapsed.inMicroseconds / 1000 / total;
}

// 置信度是浮点数，各平台四舍五入可能差 0.01，不参与逐字段比较。
String _comparable(List<dynamic> items) => jsonEncode([
  for (final it in items)
    {
      for (final e in (it as Map).entries)
        if (e.key != '置信度' && e.key != '提示') e.key: e.value,
    },
]);

Future<SelfTestResult> runSelfTest(IntakeEngine engine, {void Function(int done, int total)? onProgress}) async {
  final ref = jsonDecode(await rootBundle.loadString('assets/selftest.json')) as Map<String, dynamic>;
  final now = DateTime.parse(ref['now'] as String);
  final rows = ref['rows'] as List;
  final bad = <String>[];
  final watch = Stopwatch()..start();
  for (var i = 0; i < rows.length; i++) {
    final text = rows[i]['text'] as String;
    try {
      final got = await engine.analyze(text, now: now, plain: true);
      if (_comparable(got) != _comparable(rows[i]['items'] as List)) bad.add(text);
    } catch (e) {
      bad.add('$text（$e）');
    }
    if (i % 10 == 9) onProgress?.call(i + 1, rows.length);
  }
  return SelfTestResult(rows.length, bad, watch.elapsed);
}
