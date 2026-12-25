import 'dart:convert';
import 'dart:typed_data';

import 'analyzer.dart';

/// 一个输出头：一组互斥的选项。[at] 是它在 cls 或 tok 输出里的起始列。
class Head {
  const Head(this.name, this.at, this.width, {this.perToken = false});
  final String name;
  final int at, width;

  /// 逐字给标签（tok），还是整句一个标签（cls）。
  final bool perToken;
}

const clsHeads = [
  Head('intent', 0, 6),
  Head('act', 6, 3),
  Head('single', 9, 2),
  Head('two', 11, 2),
  Head('mine', 13, 2),
  Head('spec', 15, 2),
  Head('ctx', 17, 5),
  Head('est', 22, 6),
  Head('domain', 28, 2),
  Head('imp', 30, 3),
];

/// 标题 BIO、时间 / 人 / 地点 BIO、是否一件事的起点。
const titleHead = Head('title', 0, 3, perToken: true);
const entHead = Head('ent', 3, 7, perToken: true);
const segHead = Head('seg', 10, 2, perToken: true);
const allHeads = [...clsHeads, titleHead, entHead, segHead];

/// 重训过的输出头。每个头是 `选项数 × (hiddenWidth + 1)` 个数，每行最后一个是偏置。
class PersonalHeads {
  PersonalHeads(this.weights);
  final Map<String, Float32List> weights;

  /// 用重训过的头重算对应的那几列，其余列原样保留。
  ModelOutput apply(ModelOutput out, int tokens) {
    final pool = out.pool, hid = out.hid;
    if (weights.isEmpty || pool == null || hid == null) return out;
    final cls = Float32List.fromList(out.cls), tok = Float32List.fromList(out.tok);
    for (final h in allHeads) {
      final w = weights[h.name];
      if (w == null) continue;
      final rows = h.perToken ? tokens : 1, x = h.perToken ? hid : pool, y = h.perToken ? tok : cls, stride = h.perToken ? tokWidth : clsWidth;
      for (var i = 0; i < rows; i++) {
        for (var k = 0; k < h.width; k++) {
          final row = k * (hiddenWidth + 1);
          var sum = w[row + hiddenWidth].toDouble();
          for (var d = 0; d < hiddenWidth; d++) {
            sum += w[row + d] * x[i * hiddenWidth + d];
          }
          y[i * stride + h.at + k] = sum;
        }
      }
    }
    return ModelOutput(cls, tok, emb: out.emb, pool: pool, hid: hid);
  }

  Map<String, Object?> toJson() => {for (final e in weights.entries) e.key: base64.encode(e.value.buffer.asUint8List(e.value.offsetInBytes, e.value.lengthInBytes))};

  /// 名字或长度对不上的头直接丢掉（比如换过模型），用出厂的。
  factory PersonalHeads.fromJson(Map<String, Object?> json) {
    final out = <String, Float32List>{};
    for (final h in allHeads) {
      final raw = json[h.name];
      if (raw is! String) continue;
      final bytes = Uint8List.fromList(base64.decode(raw));
      if (bytes.length == h.width * (hiddenWidth + 1) * 4) out[h.name] = bytes.buffer.asFloat32List();
    }
    return PersonalHeads(out);
  }
}
