import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:intake_core/intake_core.dart';

import 'engine.dart';

/// 服务地址。默认和网页同源（由 server/ 一起托管）；开发时可以
/// `--dart-define=INTAKE_API=http://localhost:8080` 指到别处。
const _apiBase = String.fromEnvironment('INTAKE_API');

Future<IntakeEngine> createEngine() async {
  final base = _apiBase.isEmpty ? Uri.base : Uri.parse(_apiBase);
  final engine = _RemoteEngine(base);
  final health = await http.get(base.resolve('/api/health')).timeout(const Duration(seconds: 10));
  if (health.statusCode != 200) throw Exception('服务器没有响应（${health.statusCode}）');
  engine.modelVersion = (jsonDecode(utf8.decode(health.bodyBytes)) as Map)['model'] as String? ?? '未知';
  return engine;
}

String _two(int n) => n.toString().padLeft(2, '0');

class _RemoteEngine implements IntakeEngine {
  _RemoteEngine(this._base);
  final Uri _base;
  @override
  String modelVersion = '未知';

  @override
  String get label => '服务器运行';

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> request) async {
    final res = await http
        .post(_base.resolve(path), headers: const {'content-type': 'application/json'}, body: jsonEncode(request))
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) throw Exception(body['error'] ?? '服务器出错（${res.statusCode}）');
    return body;
  }

  // plain 不用传：服务器上本来就只有出厂的输出头。
  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now, List<int>? cuts, String? intent, bool plain = false, bool detail = false}) async {
    now ??= DateTime.now();
    // 「明天」「周五」要按用户这边的时间算，所以把本地时间带给服务器。
    final stamp = '${now.year.toString().padLeft(4, '0')}-${_two(now.month)}-${_two(now.day)}T${_two(now.hour)}:${_two(now.minute)}';
    final body = await _post('/api/analyze', {'text': text, 'now': stamp, 'cuts': ?cuts, 'intent': ?intent, if (detail) 'detail': true});
    return [for (final it in body['items'] as List) (it as Map).cast<String, Object>()];
  }

  @override
  Future<List<List<int>>> embed(List<String> texts) async => [for (final v in (await _post('/api/embed', {'texts': texts}))['vectors'] as List) (v as List).cast<int>()];

  @override
  bool get canTrain => false;

  @override
  Future<void> usePersonal(PersonalHeads? heads) async {}

  @override
  Future<TrainResult> train(List<TrainText> rows, {void Function(double done)? onProgress}) => throw UnsupportedError('网页端不能重训');
}
