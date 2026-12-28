import 'package:intake_core/intake_core.dart';

import 'engine_local.dart' if (dart.library.js_interop) 'engine_remote.dart' as impl;

/// 「一句话 → 若干条目」的执行者。原生平台在本机跑模型；网页端把文本发给服务器，模型留在服务器上。
abstract class IntakeEngine {
  /// 给人看的一句说明，比如「本机运行」。
  String get label;

  /// 模型版本，见 assets/model/model.json。
  String get modelVersion;

  /// 每个条目是有序的「字段名 → 值」。[now] 用来换算相对时间，不传取当前本地时间。
  /// 其余参数的含义见 [Analyzer.analyze]。
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now, List<int>? cuts, String? intent, bool plain = false, bool detail = false});

  /// 句向量，每个数乘了 127 取整。
  Future<List<List<int>>> embed(List<String> texts);

  /// 能不能在这里重训输出头。网页端不能：模型在服务器上，是所有人共用的。
  bool get canTrain;

  /// 换上重训过的输出头，null 是换回出厂的。
  Future<void> usePersonal(PersonalHeads? heads);

  /// 重训输出头。[rows] 里的特征留空，由引擎来算。[onProgress] 报告准备到了几成。
  Future<TrainResult> train(List<TrainText> rows, {void Function(double done)? onProgress});
}

/// 一条还没算特征的训练样本，字段含义见 [TrainRow]。
typedef TrainText = ({String text, Map<String, int> labels, (int, int)? title, List<int>? starts});

Future<IntakeEngine> createEngine() => impl.createEngine();
