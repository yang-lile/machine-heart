/// 给网页端用的服务：模型留在服务器上，浏览器只发文本、收结果。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intake_core/intake_core.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart_io.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

/// 一次请求最多接受的字符数。模型本身只看前 128 个词，再长也没有意义。
const maxTextLength = 2000;
const _maxBodyBytes = 16 * 1024;
const _json = {'content-type': 'application/json; charset=utf-8'};

/// 从 [modelDir]（里面有 intake-v1.onnx 和 vocab.json）加载模型，返回可直接用的 [Analyzer]。
Analyzer loadAnalyzer(String modelDir) {
  final model = loadOnnxModel('$modelDir/intake-v1.onnx');
  final vocab = (jsonDecode(File('$modelDir/vocab.json').readAsStringSync()) as List).cast<String>();
  return Analyzer.fromVocabList(vocab, (ids) async {
    final shape = [1, ids.length];
    final out = model.run({
      'input_ids': Tensor.int64(Int64List.fromList(ids), shape),
      'attention_mask': Tensor.int64(Int64List(ids.length)..fillRange(0, ids.length, 1), shape),
    }, const ['cls', 'tok']);
    return ModelOutput(out['cls']!.asFloatList(), out['tok']!.asFloatList());
  });
}

Response _error(int status, String message) => Response(status, body: jsonEncode({'error': message}), headers: _json);

/// `POST /api/analyze`、`GET /api/health`，其余路径交给 [webDir] 里的静态页面（没有就 404）。
Handler buildHandler(Analyzer analyzer, {String? webDir}) {
  final static = webDir != null && Directory(webDir).existsSync() ? createStaticHandler(webDir, defaultDocument: 'index.html') : null;

  Future<Response> analyze(Request request) async {
    final declared = request.contentLength;
    if (declared != null && declared > _maxBodyBytes) return _error(413, '请求太大');
    final bytes = <int>[];
    await for (final chunk in request.read()) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBodyBytes) return _error(413, '请求太大');
    }
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return _error(400, '请求体不是合法的 JSON');
    }
    if (body is! Map || body['text'] is! String) return _error(400, '缺少 text 字段');
    final text = (body['text'] as String).trim();
    if (text.isEmpty) return _error(400, 'text 不能为空');
    if (text.runes.length > maxTextLength) return _error(400, 'text 太长，最多 $maxTextLength 个字');
    // 「明天」「周五」按用户那边的时间算，所以让浏览器把自己的本地时间带过来。
    DateTime? now;
    if (body['now'] != null) {
      now = body['now'] is String ? DateTime.tryParse(body['now'] as String) : null;
      if (now == null) return _error(400, 'now 要写成 2026-12-24T10:00 这样的本地时间');
    }
    final watch = Stopwatch()..start();
    final items = await analyzer.analyze(text, now: now);
    return Response.ok(jsonEncode({'items': items, 'ms': watch.elapsedMicroseconds / 1000}), headers: _json);
  }

  return (Request request) async {
    final path = request.url.path;
    if (path == 'api/health') return Response.ok(jsonEncode({'ok': true}), headers: _json);
    if (path == 'api/analyze') {
      if (request.method != 'POST') return _error(405, '只接受 POST');
      return analyze(request);
    }
    if (path.startsWith('api/')) return _error(404, '没有这个接口');
    return static == null ? Response.notFound('没有找到网页文件，先在 app/ 下执行 flutter build web') : static(request);
  };
}
