import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:intake_core/intake_core.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart.dart';

import 'engine.dart';

const _infoAsset = 'assets/model/model.json';
const _modelAsset = 'assets/model/intake.onnx';
const _vocabAsset = 'assets/model/vocab.json';
const _headsAsset = 'assets/model/heads.bin';
const _replayAsset = 'assets/model/replay.json';

/// 在本机跑模型。用纯 Dart 的 ONNX 运行时，不带原生库；推理放在后台 isolate 里，不占界面线程。
Future<IntakeEngine> createEngine() async {
  final vocabJson = await rootBundle.loadString(_vocabAsset);
  final model = await rootBundle.load(_modelAsset);
  final info = jsonDecode(await rootBundle.loadString(_infoAsset)) as Map<String, dynamic>;
  final engine = _LocalEngine(info['version'] as String);
  await engine._start(model.buffer.asUint8List(model.offsetInBytes, model.lengthInBytes), vocabJson);
  return engine;
}

/// 交给后台做的一件事。它在后台 isolate 里被调用，所以不能捕获界面这边的对象。
typedef _Job = Future<Object?> Function(Analyzer analyzer);

class _LocalEngine implements IntakeEngine {
  _LocalEngine(this.modelVersion);
  @override
  final String modelVersion;

  final _fromWorker = ReceivePort();
  final _pending = <int, Completer<Object?>>{};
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
        case (int id, Object? result, String? error):
          final waiting = _pending.remove(id);
          error == null ? waiting?.complete(result) : waiting?.completeError(Exception(error));
      }
    });
    await Isolate.spawn(_worker, (_fromWorker.sendPort, TransferableTypedData.fromList([model]), vocabJson), debugName: 'intake');
    _toWorker = await ready.future;
  }

  Future<T> _do<T>(_Job job) async {
    final id = _nextId++;
    final done = _pending[id] = Completer<Object?>();
    _toWorker.send((id, job));
    return await done.future as T;
  }

  @override
  String get label => '本机运行';

  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now, List<int>? cuts, String? intent, bool plain = false, bool detail = false}) =>
      _do(_analyzeJob(text, now, cuts, intent, plain, detail));

  @override
  Future<List<List<int>>> embed(List<String> texts) => _do(_embedJob(texts));

  @override
  bool get canTrain => true;

  @override
  Future<void> usePersonal(PersonalHeads? heads) => _do(_personalJob(heads));

  @override
  Future<TrainResult> train(List<TrainText> rows, {void Function(double done)? onProgress}) async {
    final base = readBaseHeads(await rootBundle.load(_headsAsset));
    final replay = [
      for (final r in jsonDecode(await rootBundle.loadString(_replayAsset)) as List)
        (
          text: r['x'] as String,
          labels: ((r['c'] ?? const <String, int>{}) as Map).cast<String, int>(),
          title: r['t'] == null ? null : (r['t'][0] as int, r['t'][1] as int),
          starts: (r['s'] as List).cast<int>(),
        ),
    ];
    final total = rows.length + replay.length;
    var done = 0;
    // 一句一句地算，中间插得进别的请求，训练时照样能录入。
    Future<List<TrainRow>> prepare(List<TrainText> rows) async {
      final out = <TrainRow>[];
      for (final r in rows) {
        out.add(TrainRow(r.text, await _do(_featuresJob(r.text)), labels: r.labels, title: r.title, starts: r.starts));
        if (++done % 10 == 0) onProgress?.call(done / total);
      }
      return out;
    }

    final mine = await prepare(rows), old = await prepare(replay);
    onProgress?.call(1);
    return _fit(base, mine, old);
  }
}

// 这几个写成顶层函数，闭包里就只有参数，能发给别的 isolate。
_Job _analyzeJob(String text, DateTime? now, List<int>? cuts, String? intent, bool plain, bool detail) =>
    (a) => a.analyze(text, now: now, cuts: cuts, intent: intent, plain: plain, detail: detail);
_Job _embedJob(List<String> texts) => (a) async => [
  for (final t in texts) [for (final x in await a.embed(t)) (x * 127).round()],
];
_Job _featuresJob(String text) =>
    (a) => a.features(text);
_Job _personalJob(PersonalHeads? heads) => (a) async {
  a.personal = heads;
  return null;
};
Future<TrainResult> _fit(Map<String, Float64List> base, List<TrainRow> mine, List<TrainRow> replay) =>
    Isolate.run(() => trainHeads(base: base, mine: mine, replay: replay), debugName: 'train');

/// 后台 isolate：加载模型，然后逐件处理 `(编号, 要做的事)`，回 `(编号, 结果, 错误)`。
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
      }, modelOutputs);
      final [cls, tok, emb, pool, hid] = [for (final name in modelOutputs) result[name]!.asFloatList()];
      return ModelOutput(cls, tok, emb: emb, pool: pool, hid: hid);
    });
  } catch (e) {
    out.send('$e');
    return;
  }
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  await for (final message in inbox) {
    final (id, job) = message as (int, _Job);
    try {
      out.send((id, await job(analyzer), null));
    } catch (e) {
      out.send((id, null, '$e'));
    }
  }
}
