import 'dart:convert';
import 'dart:io';

import 'package:intake_server/intake_server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// 置信度是浮点数，两边四舍五入可能差 0.01，不参与逐字段比较。
String _comparable(List<dynamic> items) => jsonEncode([
  for (final it in items)
    {
      for (final e in (it as Map).entries)
        if (e.key != '置信度' && e.key != '提示') e.key: e.value,
    },
]);

void main() {
  final analyzer = loadAnalyzer('../app/assets/model');
  final handler = buildHandler(analyzer);
  Future<Response> post(Object? body, {String path = 'api/analyze'}) async =>
      handler(Request('POST', Uri.parse('http://localhost/$path'), body: body is String ? body : jsonEncode(body)));

  test('服务器上跑模型的结果和 Python 版逐字段一致', () async {
    final ref = jsonDecode(File('../app/assets/selftest.json').readAsStringSync()) as Map<String, dynamic>;
    final rows = ref['rows'] as List;
    final bad = <String>[];
    final watch = Stopwatch()..start();
    for (final row in rows) {
      final res = await post({'text': row['text'], 'now': ref['now']});
      expect(res.statusCode, 200);
      final got = (jsonDecode(await res.readAsString()) as Map)['items'] as List;
      if (_comparable(got) != _comparable(row['items'] as List)) bad.add(row['text'] as String);
    }
    printOnFailure(bad.join('\n'));
    expect(bad, isEmpty);
    print('${rows.length} 句，平均每句 ${(watch.elapsedMilliseconds / rows.length).toStringAsFixed(1)} 毫秒');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('指定切分和意图；句向量', () async {
    Future<Map> ok(Object body, [String path = 'api/analyze']) async {
      final res = await post(body, path: path);
      expect(res.statusCode, 200);
      return jsonDecode(await res.readAsString()) as Map;
    }

    final one = (await ok({'text': '买牛奶，取快递', 'cuts': [0], 'detail': true}))['items'] as List;
    expect(one.single['起点'], 0);
    final done = (await ok({'text': '周报', 'intent': 'done'}))['items'] as List;
    expect(done.single['意图'], 'done');
    final vectors = (await ok({'texts': ['买牛奶，取快递', '周报']}, 'api/embed'))['vectors'] as List;
    expect(vectors, hasLength(2));
    expect(vectors.first, one.single['向量']);
  });

  test('拒绝不合法的请求', () async {
    expect((await post({'text': '开会', 'cuts': '0'})).statusCode, 400);
    expect((await post({'text': '开会', 'intent': 'fly'})).statusCode, 400);
    expect((await post({'texts': '开会'}, path: 'api/embed')).statusCode, 400);
    expect((await post({'texts': List.filled(33, '开会')}, path: 'api/embed')).statusCode, 400);
    expect((await post('不是 json')).statusCode, 400);
    expect((await post({'txt': 'x'})).statusCode, 400);
    expect((await post({'text': '   '})).statusCode, 400);
    expect((await post({'text': '字' * 2001})).statusCode, 400);
    expect((await post({'text': '开会', 'now': '明天'})).statusCode, 400);
    expect((await post({'text': 'x' * 20000})).statusCode, 413);
    expect((await handler(Request('GET', Uri.parse('http://localhost/api/analyze')))).statusCode, 405);
    expect((await handler(Request('GET', Uri.parse('http://localhost/api/nope')))).statusCode, 404);
    expect((await handler(Request('GET', Uri.parse('http://localhost/api/health')))).statusCode, 200);
  });
}
