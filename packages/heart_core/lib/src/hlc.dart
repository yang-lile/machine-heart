/// 混合逻辑时钟：给每次修改盖一个可以直接按字符串比较大小的戳。
///
/// 戳的形状是 `毫秒(13 位):计数(4 位十六进制):设备号`。同一毫秒内多次修改靠计数区分，
/// 两台设备碰巧同一毫秒同一计数时靠设备号分出先后，所以任意两个戳都能比出大小。
class Hlc {
  Hlc(this.node, {int Function()? clock}) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 设备号，不能含冒号。
  final String node;
  final int Function() _clock;
  int _ms = 0;
  int _count = 0;

  /// 比任何真实修改都小的戳，给内置的初始数据用：用户一改就会盖过它。
  static const seed = '0000000000000:0000:seed';

  String next() {
    final now = _clock();
    if (now > _ms) {
      _ms = now;
      _count = 0;
    } else {
      _count++;
    }
    return '${_ms.toString().padLeft(13, '0')}:${_count.toRadixString(16).padLeft(4, '0')}:$node';
  }

  /// 看到别的设备的戳后把自己的时钟推到它之后，保证之后本机的修改一定更新。
  void observe(String stamp) {
    final parts = stamp.split(':');
    if (parts.length < 3) return;
    final ms = int.tryParse(parts[0]), count = int.tryParse(parts[1], radix: 16);
    if (ms == null || count == null) return;
    if (ms > _ms || (ms == _ms && count > _count)) {
      _ms = ms;
      _count = count;
    }
  }
}
