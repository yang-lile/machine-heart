import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intake_core/intake_core.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart.dart';
import 'package:onnx_runtime_dart/onnx_runtime_dart_io.dart';

/// 用应用里的那份模型。测试专用：核心包本身不依赖推理库。
const modelDir = '../../app/assets/model';

Analyzer loadAnalyzer() {
  final model = loadOnnxModel('$modelDir/intake.onnx');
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
