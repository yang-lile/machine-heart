// 启动：dart run bin/server.dart [--port 8080] [--host 0.0.0.0] [--model ../app/assets/model] [--web ../app/build/web]
import 'dart:io';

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
  final watch = Stopwatch()..start();
  final analyzer = loadAnalyzer(modelDir);
  await analyzer.analyze('预热一下');
  stdout.writeln('模型已加载（${watch.elapsedMilliseconds} 毫秒）：$modelDir');
  if (!Directory(webDir).existsSync()) stdout.writeln('提示：$webDir 不存在，只提供接口，不提供网页');
  final handler = const Pipeline().addMiddleware(logRequests()).addHandler(buildHandler(analyzer, webDir: webDir));
  final server = await io.serve(handler, host, port);
  stdout.writeln('已启动：http://${server.address.host}:${server.port}');
}
