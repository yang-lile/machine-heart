import 'dart:math' as math;
import 'dart:typed_data';

import 'softmax.dart';

/// 两个单位句向量的相似度，1 是一模一样。
double similarity(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

/// 相似到这个程度，才当成「说的是差不多的事」。留一法量出来的：再低的话，照着近邻判还不如模型自己准。
const nearEnough = 0.75;

/// 用几个例子认一种新分类：在句向量上现场训一个小分类器，「哪类都不是」也是其中一类。
class FewShot {
  FewShot._(this._labels, this._w, this._dim);
  final List<String?> _labels;
  final Float64List _w;
  final int _dim;

  static const _scale = 4.0, _pull = 0.003;

  /// [examples] 是（句向量，类名），类名 null 表示不属于任何一类；这样的反例不能少，否则什么都会被认成已有的类。
  factory FewShot.fit(List<(Float32List, String?)> examples) {
    final labels = {for (final (_, l) in examples) l}.toList(), dim = examples.first.$1.length;
    final x = Float32List(examples.length * dim), y = Int32List(examples.length), count = List.filled(labels.length, 0);
    for (final (i, (v, l)) in examples.indexed) {
      for (var d = 0; d < dim; d++) {
        x[i * dim + d] = v[d] * _scale;
      }
      count[y[i] = labels.indexOf(l)]++;
    }
    // 例子多的类不至于把例子少的淹没，也不完全拉平
    final weight = Float64List.fromList([for (final k in y) 1 / math.sqrt(count[k])]);
    final sum = weight.reduce((a, b) => a + b);
    for (var i = 0; i < weight.length; i++) {
      weight[i] /= sum;
    }
    final w = fitSoftmax(SoftmaxData(dim, x, y, weight), labels.length, start: Float64List(labels.length * (dim + 1)), pull: _pull, steps: 60);
    return FewShot._(labels, w, dim);
  }

  /// 最像哪一类、有多大把握。
  (String?, double) classify(Float32List v) {
    final z = [
      for (var k = 0; k < _labels.length; k++)
        () {
          var s = _w[k * (_dim + 1) + _dim];
          for (var d = 0; d < _dim; d++) {
            s += _w[k * (_dim + 1) + d] * v[d] * _scale;
          }
          return s;
        }(),
    ];
    final top = z.reduce(math.max);
    final sum = z.map((s) => math.exp(s - top)).reduce((a, b) => a + b);
    return (_labels[z.indexOf(top)], 1 / sum);
  }
}
