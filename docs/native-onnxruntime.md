# 备选：用 ONNX Runtime 原生库跑模型

应用默认用纯 Dart 的运行时（见 `app/lib/engine_local.dart`）。如果想要更快，可以换成 ONNX Runtime 原生库。下面是我们实测过的对比和做法。

## 对比

两种方式在 242 句自检上都和 Python 版逐字段一致。

| | 纯 Dart（默认） | ONNX Runtime 原生库 |
| --- | --- | --- |
| macOS（Apple M2）平均每句 | 18 毫秒 | 3.4 毫秒 |
| Android 真机（arm64，调试构建）平均每句 | 50 毫秒 | 17 毫秒 |
| iOS 模拟器平均每句 | 27 毫秒 | 4.8 毫秒 |
| 安装包多出来的体积 | 无 | 每种 CPU 架构约 20–35 MB（arm64 的 Android 库 28.6 MB；通用 APK 165 MB） |
| 系统要求 | Flutter 默认 | iOS 16 以上、macOS 14 以上 |
| Windows / Linux 构建 | 普通的 Flutter 构建 | 构建时联网下载预编译库；我们没有验证过 |

## 做法

1. `cd app && flutter pub add flutter_onnxruntime`。
2. 按[插件说明](https://pub.dev/packages/flutter_onnxruntime)设置平台要求：iOS 最低 16.0、macOS 最低 14.0；Android 在 `android/app/proguard-rules.pro` 里加 `-keep class ai.onnxruntime.** { *; }`。
3. 把 `app/lib/engine_local.dart` 换成下面的内容。

```dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:intake_core/intake_core.dart';

import 'engine.dart';

// 文件名带版本号：插件会把模型解到缓存目录并按文件名复用，换模型时改名才会重新解。
const _modelAsset = 'assets/model/intake-v1.onnx';
const _vocabAsset = 'assets/model/vocab.json';

Future<IntakeEngine> createEngine() async {
  final vocab = (jsonDecode(await rootBundle.loadString(_vocabAsset)) as List).cast<String>();
  // 模型很小，单线程就是亚毫秒级；多线程反而要付调度的代价。
  final session = await OnnxRuntime().createSessionFromAsset(_modelAsset, options: OrtSessionOptions(intraOpNumThreads: 1));
  return _LocalEngine(Analyzer.fromVocabList(vocab, (ids) => _run(session, ids)));
}

Future<ModelOutput> _run(OrtSession session, List<int> ids) async {
  final shape = [1, ids.length];
  final inputs = {
    'input_ids': await OrtValue.fromList(Int64List.fromList(ids), shape),
    'attention_mask': await OrtValue.fromList(Int64List(ids.length)..fillRange(0, ids.length, 1), shape),
  };
  Map<String, OrtValue> outputs = const {};
  try {
    outputs = await session.run(inputs);
    List<double> read(List<dynamic> raw) => [for (final x in raw) (x as num).toDouble()];
    return ModelOutput(read(await outputs['cls']!.asFlattenedList()), read(await outputs['tok']!.asFlattenedList()));
  } finally {
    for (final v in [...inputs.values, ...outputs.values]) {
      await v.dispose();
    }
  }
}

class _LocalEngine implements IntakeEngine {
  _LocalEngine(this._analyzer);
  final Analyzer _analyzer;

  @override
  String get label => '本机运行';

  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now}) => _analyzer.analyze(text, now: now);
}
```

插件会把模型解到缓存目录并按文件名复用，所以换模型时要改文件名。
