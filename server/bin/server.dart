// 启动：dart run bin/server.dart [--port 8080] [--host 0.0.0.0] [--model ../app/assets/model] [--web ../app/build/web]
//       [--db heart.db] [--invite 邀请码]
// 每个参数也可以用同名的大写环境变量给，比如 INVITE=邀请码。
import 'dart:io';

import 'package:heart_sqlite/heart_sqlite.dart';
import 'package:intake_server/intake_server.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;

String _arg(List<String> args, String name, String fallback) {
  final i = args.indexOf('--$name');
  return i >= 0 && i + 1 < args.length ? args[i + 1] : (Platform.environment[name.toUpperCase()] ?? fallback);
}

Future<void> main(List<String> args) async {
  final port = int.parse(_arg(args, 'port', '8080'));
  final host = _arg(args, 'host', '0.0.0.0');
  final modelDir = _arg(args, 'model', '../app/assets/model');
  final webDir = _arg(args, 'web', '../app/build/web');
  final dbPath = _arg(args, 'db', 'heart.db');
  final invite = _arg(args, 'invite', '');
  final watch = Stopwatch()..start();
  final analyzer = loadAnalyzer(modelDir);
  await analyzer.analyze('预热一下');
  stdout.writeln('模型已加载（${watch.elapsedMilliseconds} 毫秒）：$modelDir');
  if (!Directory(webDir).existsSync()) stdout.writeln('提示：$webDir 不存在，只提供接口，不提供网页');
  final accounts = Accounts(dbPath);
  final handler = const Pipeline().addMiddleware(logRequests()).addHandler(buildHandler(analyzer, webDir: webDir, accounts: accounts, invite: invite));
  final signup = invite.isNotEmpty ? '凭邀请码注册' : (accounts.userCount == 0 ? '还没有账号，第一个注册的人就是主人，之后不再开放注册（要让别人也能注册，加 --invite 邀请码）' : '不开放注册');
  stdout.writeln('账号库：$dbPath，已有 ${accounts.userCount} 个账号；$signup');
  final server = await io.serve(handler, host, port);
  stdout.writeln('已启动：http://${server.address.host}:${server.port}');
}
