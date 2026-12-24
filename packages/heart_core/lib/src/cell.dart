/// 一个格子：某条记录的某个字段在某一刻的值。所有数据都拆成格子存，合并时逐格比戳，后写的赢。
class Cell {
  const Cell(this.kind, this.id, this.field, this.value, this.stamp);

  /// 记录的种类：task、project、space、hint。
  final String kind;
  final String id;
  final String field;

  /// 能直接写成 JSON 的值：字符串、数字、布尔或 null。
  final Object? value;
  final String stamp;

  String get key => '$kind/$id/$field';

  Map<String, Object?> toJson() => {'k': kind, 'i': id, 'f': field, 'v': value, 's': stamp};

  static Cell? fromJson(Object? json) {
    if (json is! Map) return null;
    final k = json['k'], i = json['i'], f = json['f'], s = json['s'], v = json['v'];
    if (k is! String || i is! String || f is! String || s is! String) return null;
    if (v != null && v is! String && v is! num && v is! bool) return null;
    return Cell(k, i, f, v, s);
  }
}

/// 格子落盘的地方。原生平台和服务端是 SQLite，网页端和测试用内存。
abstract class CellStore {
  List<Cell> load();

  /// 覆盖写入。[dirty] 表示这些格子还没同步到服务器。
  void write(List<Cell> cells, {required bool dirty});

  /// 还没同步出去的格子。
  List<Cell> dirty();

  /// 同步成功后调用。只有戳没变的格子才算同步过：同步途中又改了的，留到下一轮。
  void markClean(List<Cell> cells);

  /// 只存在本机、不参与同步的小配置，比如同步游标、系统日历里的事件编号。
  String? meta(String key);
  void setMeta(String key, String? value);
}

class MemoryCellStore implements CellStore {
  final _cells = <String, Cell>{};
  final _dirty = <String>{};
  final _meta = <String, String>{};

  @override
  List<Cell> load() => _cells.values.toList();

  @override
  void write(List<Cell> cells, {required bool dirty}) {
    for (final c in cells) {
      _cells[c.key] = c;
      dirty ? _dirty.add(c.key) : _dirty.remove(c.key);
    }
  }

  @override
  List<Cell> dirty() => [for (final k in _dirty) _cells[k]!];

  @override
  void markClean(List<Cell> cells) {
    for (final c in cells) {
      if (_cells[c.key]?.stamp == c.stamp) _dirty.remove(c.key);
    }
  }

  @override
  String? meta(String key) => _meta[key];

  @override
  void setMeta(String key, String? value) => value == null ? _meta.remove(key) : _meta[key] = value;
}
