import 'dart:convert';

import 'package:http/http.dart' as http;

import 'engine.dart';

/// 服务地址。默认和网页同源（由 server/ 一起托管）；开发时可以
/// `--dart-define=INTAKE_API=http://localhost:8080` 指到别处。
const _apiBase = String.fromEnvironment('INTAKE_API');

Future<IntakeEngine> createEngine() async {
  final base = _apiBase.isEmpty ? Uri.base : Uri.parse(_apiBase);
  final engine = _RemoteEngine(base.resolve('/api/analyze'));
  final health = await http.get(base.resolve('/api/health')).timeout(const Duration(seconds: 10));
  if (health.statusCode != 200) throw Exception('服务器没有响应（${health.statusCode}）');
  return engine;
}

String _two(int n) => n.toString().padLeft(2, '0');

class _RemoteEngine implements IntakeEngine {
  _RemoteEngine(this._endpoint);
  final Uri _endpoint;

  @override
  String get label => '服务器运行';

  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now}) async {
    now ??= DateTime.now();
    // 「明天」「周五」要按用户这边的时间算，所以把本地时间带给服务器。
    final stamp = '${now.year.toString().padLeft(4, '0')}-${_two(now.month)}-${_two(now.day)}T${_two(now.hour)}:${_two(now.minute)}';
    final res = await http
        .post(_endpoint, headers: const {'content-type': 'application/json'}, body: jsonEncode({'text': text, 'now': stamp}))
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) throw Exception(body['error'] ?? '服务器出错（${res.statusCode}）');
    return [for (final it in body['items'] as List) (it as Map).cast<String, Object>()];
  }
}
