/// 机心的服务端：给网页端跑模型，给所有设备做同步，给日历软件提供订阅地址。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:heart_core/heart_core.dart';
import 'package:intake_core/intake_core.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart_io.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

/// 一次请求最多接受的字符数。模型本身只看前 128 个词，再长也没有意义。
const maxTextLength = 2000;
const _maxBodyBytes = 16 * 1024;
// 一次同步最多这么大。新设备第一次全量推送时最大，几万条任务也到不了。
const _maxSyncBytes = 32 * 1024 * 1024;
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

class _TooLarge implements Exception {}

Future<Object?> _readJson(Request request, int limit) async {
  final declared = request.contentLength;
  if (declared != null && declared > limit) throw _TooLarge();
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in request.read()) {
    bytes.add(chunk);
    if (bytes.length > limit) throw _TooLarge();
  }
  return jsonDecode(utf8.decode(bytes.takeBytes()));
}

// 逐字符比完再下结论，免得从响应时间里猜出口令的前几位。
bool _sameToken(String given, String expected) {
  var diff = given.length ^ expected.length;
  for (var i = 0; i < given.length; i++) {
    diff |= given.codeUnitAt(i) ^ expected.codeUnitAt(i % expected.length);
  }
  return diff == 0;
}

/// 接口：
/// - `POST /api/analyze`：一句话 → 条目，模型在服务器上跑。
/// - `POST /api/sync`：设备推拉数据，需要 [hub]。
/// - `GET /api/calendar.ics`：日历订阅地址，可带 `space=空间编号`，需要 [hub]。
/// - `GET /api/health`
///
/// 设了 [token] 后，同步要带 `Authorization: Bearer <口令>`；日历软件带不了请求头，订阅地址改用 `?token=<口令>`。
/// 其余路径交给 [webDir] 里的静态页面（没有就 404）。
Handler buildHandler(Analyzer analyzer, {String? webDir, SyncHub? hub, String? token}) {
  final static = webDir != null && Directory(webDir).existsSync() ? createStaticHandler(webDir, defaultDocument: 'index.html') : null;
  if (token != null && token.isEmpty) token = null;

  bool allowed(Request request, {bool query = false}) {
    if (token == null) return true;
    final header = request.headers['authorization'];
    final given = header != null && header.startsWith('Bearer ') ? header.substring(7) : (query ? request.url.queryParameters['token'] : null);
    return given != null && _sameToken(given, token);
  }

  Future<Response> sync(Request request) async {
    if (hub == null) return _error(404, '这台服务器没有开同步');
    if (!allowed(request)) return _error(401, '口令不对');
    try {
      return Response.ok(jsonEncode(serveSync(hub, await _readJson(request, _maxSyncBytes))), headers: _json);
    } on _TooLarge {
      return _error(413, '请求太大');
    } on FormatException catch (e) {
      return _error(400, '请求格式不对：${e.message}');
    }
  }

  Response calendar(Request request) {
    if (hub == null) return _error(404, '这台服务器没有开同步');
    if (!allowed(request, query: true)) return _error(401, '口令不对');
    final view = Workspace(MemoryCellStore()..write(hub.all(), dirty: false), node: 'server');
    final space = request.url.queryParameters['space'];
    if (space != null && view.space(space) == null) return _error(404, '没有这个空间');
    final name = space == null ? '机心' : '机心 · ${view.space(space)!.name}';
    return Response.ok(exportIcs(view, space: space, calendarName: name), headers: {'content-type': 'text/calendar; charset=utf-8', 'cache-control': 'no-cache'});
  }

  Future<Response> analyze(Request request) async {
    final Object? body;
    try {
      body = await _readJson(request, _maxBodyBytes);
    } on _TooLarge {
      return _error(413, '请求太大');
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
    if (path == 'api/health') return Response.ok(jsonEncode({'ok': true, 'sync': hub != null, 'auth': token != null}), headers: _json);
    if (path == 'api/sync') return request.method == 'POST' ? sync(request) : _error(405, '只接受 POST');
    if (path == 'api/calendar.ics') return request.method == 'GET' ? calendar(request) : _error(405, '只接受 GET');
    if (path == 'api/analyze') {
      if (request.method != 'POST') return _error(405, '只接受 POST');
      return analyze(request);
    }
    if (path.startsWith('api/')) return _error(404, '没有这个接口');
    return static == null ? Response.notFound('没有找到网页文件，先在 app/ 下执行 flutter build web') : static(request);
  };
}
