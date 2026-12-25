import 'dart:math' as math;
import 'dart:typed_data';

/// 一批训练样本：[x] 是 `条数 × dim` 的特征，[y] 是各条的类别，[weight] 是各条的权重。
class SoftmaxData {
  SoftmaxData(this.dim, this.x, this.y, this.weight) : assert(x.length == y.length * dim && weight.length == y.length);
  final int dim;
  final Float32List x;
  final Int32List y;
  final Float64List weight;
  int get length => y.length;
}

const _smooth = 0.05;

/// 带标签平滑的加权交叉熵，加上「别离 [anchor] 太远」的惩罚。给了 [grad] 就顺便写入梯度。
/// 参数是 `classes × (dim + 1)`，每行最后一个是偏置（偏置不受惩罚）。
double softmaxLoss(SoftmaxData data, int classes, Float64List w, Float64List anchor, double pull, [Float64List? grad]) {
  final dim = data.dim, row = dim + 1, x = data.x;
  final z = Float64List(classes);
  grad?.fillRange(0, grad.length, 0);
  var loss = 0.0;
  for (var i = 0; i < data.length; i++) {
    final base = i * dim, y = data.y[i], weight = data.weight[i];
    var top = double.negativeInfinity;
    for (var k = 0; k < classes; k++) {
      final r = k * row;
      var s = w[r + dim];
      for (var d = 0; d < dim; d++) {
        s += w[r + d] * x[base + d];
      }
      z[k] = s;
      if (s > top) top = s;
    }
    var sum = 0.0;
    for (var k = 0; k < classes; k++) {
      sum += math.exp(z[k] - top);
    }
    final logSum = math.log(sum) + top;
    for (var k = 0; k < classes; k++) {
      final target = (k == y ? 1 - _smooth : 0.0) + _smooth / classes;
      loss -= weight * target * (z[k] - logSum);
      if (grad == null) continue;
      final g = weight * (math.exp(z[k] - logSum) - target), r = k * row;
      for (var d = 0; d < dim; d++) {
        grad[r + d] += g * x[base + d];
      }
      grad[r + dim] += g;
    }
  }
  for (var k = 0; k < classes; k++) {
    for (var d = 0; d < dim; d++) {
      final i = k * row + d, off = w[i] - anchor[i];
      loss += pull * off * off;
      if (grad != null) grad[i] += 2 * pull * off;
    }
  }
  return loss;
}

double _dot(Float64List a, Float64List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

/// 从 [start] 出发用 L-BFGS 求最优的线性分类器。这是个凸问题，结果和起点、顺序无关，不用调学习率。
Float64List fitSoftmax(SoftmaxData data, int classes, {required Float64List start, required double pull, int steps = 30}) {
  const memory = 6;
  final n = start.length;
  var w = Float64List.fromList(start), g = Float64List(n);
  if (data.length == 0) return w;
  var loss = softmaxLoss(data, classes, w, start, pull, g);
  final history = <(Float64List s, Float64List y, double rho)>[];
  for (var step = 0; step < steps; step++) {
    final gg = _dot(g, g);
    if (gg < 1e-12) break;
    // 双循环递推，得到下降方向
    final d = Float64List.fromList(g);
    final alpha = List.filled(history.length, 0.0);
    for (var i = history.length - 1; i >= 0; i--) {
      final (s, y, rho) = history[i];
      final a = alpha[i] = rho * _dot(s, d);
      for (var j = 0; j < n; j++) {
        d[j] -= a * y[j];
      }
    }
    final scale = history.isEmpty ? 1 / math.sqrt(gg) : 1 / (history.last.$3 * _dot(history.last.$2, history.last.$2));
    for (var j = 0; j < n; j++) {
      d[j] *= scale;
    }
    for (var i = 0; i < history.length; i++) {
      final (s, y, rho) = history[i];
      final b = alpha[i] - rho * _dot(y, d);
      for (var j = 0; j < n; j++) {
        d[j] += b * s[j];
      }
    }
    final slope = _dot(g, d);
    // 走一步；没有降够就减半
    var t = 1.0;
    Float64List? next;
    final ng = Float64List(n);
    var nextLoss = loss;
    for (var tries = 0; tries < 12; tries++, t /= 2) {
      final candidate = Float64List(n);
      for (var j = 0; j < n; j++) {
        candidate[j] = w[j] - t * d[j];
      }
      nextLoss = softmaxLoss(data, classes, candidate, start, pull, ng);
      if (nextLoss <= loss - 1e-4 * t * slope) {
        next = candidate;
        break;
      }
    }
    if (next == null) break;
    final s = Float64List(n), y = Float64List(n);
    for (var j = 0; j < n; j++) {
      s[j] = next[j] - w[j];
      y[j] = ng[j] - g[j];
    }
    final sy = _dot(s, y);
    if (sy > 1e-12) {
      history.add((s, y, 1 / sy));
      if (history.length > memory) history.removeAt(0);
    }
    final gain = loss - nextLoss;
    w = next;
    g = ng;
    loss = nextLoss;
    if (gain < 1e-6 * loss.abs()) break;
  }
  return w;
}
