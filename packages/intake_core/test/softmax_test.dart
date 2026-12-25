import 'dart:math';
import 'dart:typed_data';

import 'package:intake_core/intake_core.dart';
import 'package:test/test.dart';

void main() {
  final random = Random(1);
  // 三类，各绕一个中心撒点
  SoftmaxData blobs(int n) {
    final y = Int32List.fromList([for (var i = 0; i < n; i++) i % 3]);
    final x = Float32List.fromList([for (final k in y) for (var d = 0; d < 4; d++) (d == k ? 1.5 : 0) + random.nextDouble()]);
    return SoftmaxData(4, x, y, Float64List(n)..fillRange(0, n, 1 / n));
  }

  test('梯度和数值差分一致', () {
    final data = blobs(12), zero = Float64List(15);
    final w = Float64List.fromList([for (var i = 0; i < 15; i++) random.nextDouble() - 0.5]);
    final g = Float64List(15);
    softmaxLoss(data, 3, w, zero, 0.1, g);
    for (var i = 0; i < w.length; i++) {
      const h = 1e-5;
      final up = Float64List.fromList(w)..[i] += h, down = Float64List.fromList(w)..[i] -= h;
      expect((softmaxLoss(data, 3, up, zero, 0.1) - softmaxLoss(data, 3, down, zero, 0.1)) / (2 * h), closeTo(g[i], 1e-6));
    }
  });

  test('收敛到最优点：梯度接近零；惩罚越重离起点越近', () {
    final data = blobs(60), zero = Float64List(15);
    double norm(Float64List v) => sqrt(v.map((x) => x * x).reduce((a, b) => a + b));
    final w = fitSoftmax(data, 3, start: zero, pull: 0.01, steps: 200), g = Float64List(15);
    softmaxLoss(data, 3, w, zero, 0.01, g);
    expect(norm(g), lessThan(2e-3));
    expect(norm(fitSoftmax(data, 3, start: zero, pull: 1, steps: 200)), lessThan(norm(w)));
  });
}
