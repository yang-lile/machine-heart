import 'engine_local.dart' if (dart.library.js_interop) 'engine_remote.dart' as impl;

/// 「一句话 → 若干条目」的执行者。原生平台在本机跑模型；网页端把文本发给服务器，模型留在服务器上。
abstract class IntakeEngine {
  /// 给人看的一句说明，比如「本机运行」。
  String get label;

  /// 每个条目是有序的「字段名 → 值」。[now] 用来换算相对时间，不传取当前本地时间。
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now});
}

Future<IntakeEngine> createEngine() => impl.createEngine();
