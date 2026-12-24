import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:intake_core/intake_core.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart.dart';

import 'engine.dart';

const _modelAsset = 'assets/model/intake-v1.onnx';
const _vocabAsset = 'assets/model/vocab.json';

typedef _Items = List<Map<String, Object>>;

/// 在本机跑模型。用纯 Dart 的 ONNX 运行时，不带原生库；推理放在后台 isolate 里，不占界面线程。
Future<IntakeEngine> createEngine() async {
  final vocabJson = await rootBundle.loadString(_vocabAsset);
  final model = await rootBundle.load(_modelAsset);
  final engine = _LocalEngine();
  await engine._start(model.buffer.asUint8List(model.offsetInBytes, model.lengthInBytes), vocabJson);
  return engine;
}

class _LocalEngine implements IntakeEngine {
  final _fromWorker = ReceivePort();
  final _pending = <int, Completer<_Items>>{};
  late final SendPort _toWorker;
  var _nextId = 0;

  Future<void> _start(Uint8List model, String vocabJson) async {
    final ready = Completer<SendPort>();
    _fromWorker.listen((message) {
      switch (message) {
        case SendPort port:
          ready.complete(port);
        case String loadError:
          ready.completeError(Exception(loadError));
        case (int id, _Items? items, String? error):
          final waiting = _pending.remove(id);
          if (items != null) {
            waiting?.complete(items);
          } else {
            waiting?.completeError(Exception(error));
          }
      }
    });
    await Isolate.spawn(_worker, (_fromWorker.sendPort, TransferableTypedData.fromList([model]), vocabJson), debugName: 'intake');
    _toWorker = await ready.future;
  }

  @override
  String get label => '本机运行';

  @override
  Future<_Items> analyze(String text, {DateTime? now}) {
    final id = _nextId++;
    final done = _pending[id] = Completer<_Items>();
    _toWorker.send((id, text, now));
    return done.future;
  }
}

/// 后台 isolate：加载模型，然后逐条处理 `(编号, 文本, 时间)`，回 `(编号, 条目, 错误)`。
Future<void> _worker((SendPort, TransferableTypedData, String) boot) async {
  final (out, modelData, vocabJson) = boot;
  final Analyzer analyzer;
  try {
    final model = OnnxModel.fromBytes(modelData.materialize().asUint8List());
    final vocab = (jsonDecode(vocabJson) as List).cast<String>();
    analyzer = Analyzer.fromVocabList(vocab, (ids) async {
      final shape = [1, ids.length];
      final result = model.run({
        'input_ids': Tensor.int64(Int64List.fromList(ids), shape),
        'attention_mask': Tensor.int64(Int64List(ids.length)..fillRange(0, ids.length, 1), shape),
      }, const ['cls', 'tok']);
      return ModelOutput(result['cls']!.asFloatList(), result['tok']!.asFloatList());
    });
  } catch (e) {
    out.send('$e');
    return;
  }
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  await for (final message in inbox) {
    final (id, text, now) = message as (int, String, DateTime?);
    try {
      out.send((id, await analyzer.analyze(text, now: now), null));
    } catch (e) {
      out.send((id, null, '$e'));
    }
  }
}
