/// 机心的服务端：给网页端跑模型，管账号，给每个账号的设备做同步，给日历软件提供订阅地址。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:heart_core/heart_core.dart';
import 'package:heart_sqlite/heart_sqlite.dart';
import 'package:intake_core/intake_core.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart_io.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

/// 一次请求最多接受的字符数。模型本身只看前 128 个词，再长也没有意义。
const maxTextLength = 2000;

/// 一次最多给多少句算句向量。
const maxEmbedTexts = 32;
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
    }, modelOutputs);
    final [cls, tok, emb, pool, hid] = [for (final name in modelOutputs) out[name]!.asFloatList()];
    return ModelOutput(cls, tok, emb: emb, pool: pool, hid: hid);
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

String? _bearer(Request request) {
  final header = request.headers['authorization'];
  return header != null && header.startsWith('Bearer ') ? header.substring(7) : null;
}

// 逐字符比完再下结论，免得从响应时间里猜出邀请码的前几位。
bool _sameSecret(String given, String expected) {
  var diff = given.length ^ expected.length;
  for (var i = 0; i < given.length; i++) {
    diff |= given.codeUnitAt(i) ^ expected.codeUnitAt(i % expected.length);
  }
  return diff == 0;
}

// 同一个用户名连着输错 [_maxFailures] 次，锁 [_lockFor]。记在内存里，重启就清零。
const _maxFailures = 5;
const _lockFor = Duration(minutes: 1);

/// 接口：
/// - `POST /api/analyze`：一句话 → 条目，模型在服务器上跑。不用登录。可带 `cuts`、`intent`、`detail`，含义见 [Analyzer.analyze]。
/// - `POST /api/embed`：`{texts}` → `{vectors}`，句向量乘 127 取整。不用登录。
/// - `POST /api/register`、`POST /api/login`：`{name, password, device?, invite?}` → `{token, name, feed}`。
/// - `GET /api/me`、`POST /api/logout`、`POST /api/password`：带 `Authorization: Bearer <token>`。
/// - `POST /api/sync`：设备推拉自己账号的数据，要登录。
/// - `GET /api/calendar.ics?key=<订阅密钥>`：日历订阅地址，可带 `space=空间编号`。
/// - `GET /api/health`
///
/// 谁能注册：设了 [invite] 就要带上它；没设时只有第一个账号能注册，之后关闭。
/// 其余路径交给 [webDir] 里的静态页面（没有就 404）。
Handler buildHandler(Analyzer analyzer, {String? webDir, Accounts? accounts, String? invite, DateTime Function() now = DateTime.now}) {
  final static = webDir != null && Directory(webDir).existsSync() ? createStaticHandler(webDir, defaultDocument: 'index.html') : null;
  if (invite != null && invite.isEmpty) invite = null;
  final failures = <String, (int count, DateTime? until)>{};

  String signup() => invite != null ? 'invite' : (accounts!.userCount == 0 ? 'open' : 'closed');

  Response session(Session s) => Response.ok(jsonEncode({'token': s.token, 'name': s.name, 'feed': s.feed}), headers: _json);

  Future<Response> credentials(Request request, Response Function(String name, String password, Map body) then) async {
    if (accounts == null) return _error(404, '这台服务器没有开同步');
    final Object? body;
    try {
      body = await _readJson(request, _maxBodyBytes);
    } on _TooLarge {
      return _error(413, '请求太大');
    } on FormatException {
      return _error(400, '请求体不是合法的 JSON');
    }
    if (body is! Map || body['name'] is! String || body['password'] is! String) return _error(400, '需要 name 和 password');
    try {
      return then(body['name'] as String, body['password'] as String, body);
    } on AccountError catch (e) {
      return _error(400, e.message);
    }
  }

  String device(Map body) => body['device'] is String ? (body['device'] as String).trim() : '';

  // 输错太多次就先不验了；验对了清零。
  Response guarded(String name, Session? Function() attempt) {
    final key = name.trim().toLowerCase();
    final (count, until) = failures[key] ?? (0, null);
    if (until != null && now().isBefore(until)) return _error(429, '输错次数太多，过一分钟再试');
    final s = attempt();
    if (s != null) {
      failures.remove(key);
      return session(s);
    }
    final next = (until == null ? count : 0) + 1;
    failures[key] = next >= _maxFailures ? (0, now().add(_lockFor)) : (next, null);
    if (failures.length > 10000) failures.clear();
    return _error(401, '用户名或密码不对');
  }

  Future<Response> register(Request request) => credentials(request, (name, password, body) {
    switch (signup()) {
      case 'closed':
        return _error(403, '这台服务器不开放注册');
      case 'invite':
        final given = body['invite'];
        if (given is! String || !_sameSecret(given, invite!)) return _error(403, '邀请码不对');
    }
    return session(accounts!.register(name, password, device: device(body)));
  });

  Future<Response> login(Request request) => credentials(request, (name, password, body) => guarded(name, () => accounts!.login(name, password, device: device(body))));

  Future<Response> password(Request request) => credentials(request, (name, password, body) {
    final next = body['new'];
    if (next is! String) return _error(400, '需要 new');
    return guarded(name, () => accounts!.changePassword(name, password, next, device: device(body)));
  });

  // 返回 (账号, 出错时的应答)，两者有且只有一个。
  (({int id, String name, String feed})?, Response?) signedIn(Request request) {
    if (accounts == null) return (null, _error(404, '这台服务器没有开同步'));
    final token = _bearer(request);
    final user = token == null ? null : accounts.userOf(token);
    return user == null ? (null, _error(401, '没有登录，或者登录已经失效')) : (user, null);
  }

  Future<Response> sync(Request request) async {
    final (user, denied) = signedIn(request);
    if (user == null) return denied!;
    try {
      return Response.ok(jsonEncode(serveSync(accounts!.hub(user.id), await _readJson(request, _maxSyncBytes))), headers: _json);
    } on _TooLarge {
      return _error(413, '请求太大');
    } on FormatException catch (e) {
      return _error(400, '请求格式不对：${e.message}');
    }
  }

  Response calendar(Request request) {
    if (accounts == null) return _error(404, '这台服务器没有开同步');
    final key = request.url.queryParameters['key'];
    final user = key == null ? null : accounts.userOfFeed(key);
    if (user == null) return _error(401, '订阅地址不对，或者已经换过了');
    final view = Workspace(MemoryCellStore()..write(accounts.hub(user).all(), dirty: false), node: 'server');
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
    final cuts = body['cuts'], intent = body['intent'];
    if (cuts != null && (cuts is! List || cuts.any((c) => c is! int))) return _error(400, 'cuts 要写成整数列表');
    if (intent != null && !intents.contains(intent)) return _error(400, 'intent 只能是 ${intents.join('、')}');
    final items = await analyzer.analyze(text, now: now, cuts: (cuts as List?)?.cast<int>(), intent: intent as String?, detail: body['detail'] == true);
    return Response.ok(jsonEncode({'items': items, 'ms': watch.elapsedMicroseconds / 1000}), headers: _json);
  }

  // 句向量：网页端拿来找相近的旧句子。
  Future<Response> embed(Request request) async {
    final Object? body;
    try {
      body = await _readJson(request, _maxBodyBytes * 4);
    } on _TooLarge {
      return _error(413, '请求太大');
    } on FormatException {
      return _error(400, '请求体不是合法的 JSON');
    }
    final texts = body is Map ? body['texts'] : null;
    if (texts is! List || texts.length > maxEmbedTexts || texts.any((t) => t is! String || t.runes.length > maxTextLength)) return _error(400, '需要 texts，最多 $maxEmbedTexts 句');
    return Response.ok(
      jsonEncode({
        'vectors': [
          for (final t in texts) [for (final x in await analyzer.embed(t as String)) (x * 127).round()],
        ],
      }),
      headers: _json,
    );
  }

  return (Request request) async {
    final path = request.url.path;
    Future<Response> post(Future<Response> Function(Request) handle) async => request.method == 'POST' ? handle(request) : _error(405, '只接受 POST');
    switch (path) {
      case 'api/health':
        return Response.ok(jsonEncode({'ok': true, 'sync': accounts != null, if (accounts != null) 'signup': signup()}), headers: _json);
      case 'api/register':
        return post(register);
      case 'api/login':
        return post(login);
      case 'api/password':
        return post(password);
      case 'api/logout':
        return post((request) async {
          final token = _bearer(request);
          if (accounts != null && token != null) accounts.logout(token);
          return Response.ok('{}', headers: _json);
        });
      case 'api/me':
        final (user, denied) = signedIn(request);
        return user == null ? denied! : Response.ok(jsonEncode({'name': user.name, 'feed': user.feed}), headers: _json);
      case 'api/sync':
        return post(sync);
      case 'api/calendar.ics':
        return request.method == 'GET' ? calendar(request) : _error(405, '只接受 GET');
      case 'api/analyze':
        return post(analyze);
      case 'api/embed':
        return post(embed);
    }
    if (path.startsWith('api/')) return _error(404, '没有这个接口');
    return static == null ? Response.notFound('没有找到网页文件，先在 app/ 下执行 flutter build web') : static(request);
  };
}
