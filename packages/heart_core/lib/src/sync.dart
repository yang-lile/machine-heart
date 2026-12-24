import 'cell.dart';
import 'workspace.dart';

/// 服务端那一侧：收下各设备推来的格子，给每个被采纳的格子编一个递增的序号。
/// 设备记住自己拉到了第几号，下次只要之后的。
abstract class SyncHub {
  /// 合并 [cells]，然后返回序号大于 [since] 的全部格子和当前最大序号。
  SyncReply exchange(int since, List<Cell> cells);

  /// 当前全部格子。导出日历订阅用。
  List<Cell> all();
}

class SyncReply {
  const SyncReply(this.cells, this.cursor);
  final List<Cell> cells;
  final int cursor;

  Map<String, Object?> toJson() => {'cells': [for (final c in cells) c.toJson()], 'cursor': cursor};
}

/// 内存里的 [SyncHub]，测试用；也是这套规则最短的参考实现。
class MemoryHub implements SyncHub {
  final _cells = <String, (Cell, int)>{};
  var _seq = 0;

  @override
  SyncReply exchange(int since, List<Cell> cells) {
    for (final c in cells) {
      final have = _cells[c.key];
      if (have == null || have.$1.stamp.compareTo(c.stamp) < 0) _cells[c.key] = (c, ++_seq);
    }
    return SyncReply([for (final (c, seq) in _cells.values) if (seq > since) c], _seq);
  }

  @override
  List<Cell> all() => [for (final (c, _) in _cells.values) c];
}

/// 把请求发到服务端、拿回应答。应用里是一次 HTTP POST，测试里直接调 [SyncHub]。
typedef SyncTransport = Future<Map<String, Object?>> Function(Map<String, Object?> request);

/// 请求体的形状，[SyncTransport] 的两端都按这个来。
Map<String, Object?> syncRequest(int since, List<Cell> cells) => {'since': since, 'cells': [for (final c in cells) c.toJson()]};

/// 服务端处理一次请求。格式不对抛 [FormatException]。
Map<String, Object?> serveSync(SyncHub hub, Object? request) {
  if (request is! Map || request['since'] is! int || request['cells'] is! List) throw const FormatException('需要 since 和 cells');
  final cells = <Cell>[];
  for (final raw in request['cells'] as List) {
    final c = Cell.fromJson(raw);
    if (c == null) throw const FormatException('cells 里有格式不对的项');
    cells.add(c);
  }
  return hub.exchange(request['since'] as int, cells).toJson();
}

const _cursorKey = 'sync.cursor';

/// 同步一轮：把没同步的推上去，把别人的拉下来。返回（推了几个，采纳了几个）。
///
/// 中途失败不会丢东西：推的格子只有在应答回来后才标成已同步，游标也是那时才前进。
Future<(int pushed, int pulled)> syncOnce(Workspace ws, SyncTransport transport) async {
  final store = ws.store;
  final outgoing = store.dirty();
  final since = int.tryParse(store.meta(_cursorKey) ?? '') ?? 0;
  final reply = await transport(syncRequest(since, outgoing));
  final incoming = [for (final raw in reply['cells'] as List) ?Cell.fromJson(raw)];
  final pulled = ws.merge(incoming);
  store.markClean(outgoing);
  store.setMeta(_cursorKey, '${reply['cursor']}');
  return (outgoing.length, pulled);
}

/// 换了服务器后调用：游标归零，并把本机全部数据重新标成待同步。
void resetSync(Workspace ws) {
  ws.store.setMeta(_cursorKey, null);
  ws.store.write(ws.store.load(), dirty: true);
}
