/// 机心的 SQLite 存储。
library;

import 'dart:convert';

import 'package:heart_core/heart_core.dart';
import 'package:sqlite3/sqlite3.dart';

Cell _cell(Row r) => Cell(r['kind'] as String, r['id'] as String, r['field'] as String, jsonDecode(r['value'] as String), r['stamp'] as String);

Database _open(String? path) {
  final db = path == null ? sqlite3.openInMemory() : sqlite3.open(path);
  // 写前日志：读写互不阻塞，断电时最多丢最后一次提交，不会坏库。
  if (path != null) db.execute('PRAGMA journal_mode = WAL');
  return db;
}

/// 设备上的库。[path] 传 null 开在内存里（测试用）。
class SqliteCellStore implements CellStore {
  SqliteCellStore(String? path) : _db = _open(path) {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cells (
        kind TEXT NOT NULL, id TEXT NOT NULL, field TEXT NOT NULL,
        value TEXT NOT NULL, stamp TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (kind, id, field)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS cells_dirty ON cells (dirty) WHERE dirty = 1;
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
    ''');
  }

  final Database _db;

  void _transaction(void Function() body) {
    _db.execute('BEGIN');
    try {
      body();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  List<Cell> load() => _db.select('SELECT * FROM cells').map(_cell).toList();

  @override
  void write(List<Cell> cells, {required bool dirty}) {
    final put = _db.prepare('INSERT OR REPLACE INTO cells (kind, id, field, value, stamp, dirty) VALUES (?, ?, ?, ?, ?, ?)');
    try {
      _transaction(() {
        for (final c in cells) {
          put.execute([c.kind, c.id, c.field, jsonEncode(c.value), c.stamp, dirty ? 1 : 0]);
        }
      });
    } finally {
      put.close();
    }
  }

  @override
  List<Cell> dirty() => _db.select('SELECT * FROM cells WHERE dirty = 1').map(_cell).toList();

  @override
  void markClean(List<Cell> cells) {
    final clean = _db.prepare('UPDATE cells SET dirty = 0 WHERE kind = ? AND id = ? AND field = ? AND stamp = ?');
    try {
      _transaction(() {
        for (final c in cells) {
          clean.execute([c.kind, c.id, c.field, c.stamp]);
        }
      });
    } finally {
      clean.close();
    }
  }

  @override
  String? meta(String key) => _db.select('SELECT value FROM meta WHERE key = ?', [key]).firstOrNull?['value'] as String?;

  @override
  void setMeta(String key, String? value) => value == null
      ? _db.execute('DELETE FROM meta WHERE key = ?', [key])
      : _db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', [key, value]);

  void close() => _db.close();
}

/// 服务端的库：每个被采纳的格子有一个递增的序号。[path] 传 null 开在内存里。
class SqliteHub implements SyncHub {
  SqliteHub(String? path) : _db = _open(path) {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cells (
        kind TEXT NOT NULL, id TEXT NOT NULL, field TEXT NOT NULL,
        value TEXT NOT NULL, stamp TEXT NOT NULL, seq INTEGER NOT NULL,
        PRIMARY KEY (kind, id, field)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS cells_seq ON cells (seq);
    ''');
  }

  final Database _db;

  @override
  SyncReply exchange(int since, List<Cell> cells) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      var seq = _db.select('SELECT COALESCE(MAX(seq), 0) AS seq FROM cells').first['seq'] as int;
      if (cells.isNotEmpty) {
        final have = _db.prepare('SELECT stamp FROM cells WHERE kind = ? AND id = ? AND field = ?');
        final put = _db.prepare('INSERT OR REPLACE INTO cells (kind, id, field, value, stamp, seq) VALUES (?, ?, ?, ?, ?, ?)');
        try {
          for (final c in cells) {
            final old = have.select([c.kind, c.id, c.field]).firstOrNull?['stamp'] as String?;
            if (old == null || old.compareTo(c.stamp) < 0) put.execute([c.kind, c.id, c.field, jsonEncode(c.value), c.stamp, ++seq]);
          }
        } finally {
          have.close();
          put.close();
        }
      }
      final out = _db.select('SELECT * FROM cells WHERE seq > ? ORDER BY seq', [since]).map(_cell).toList();
      _db.execute('COMMIT');
      return SyncReply(out, seq);
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  List<Cell> all() => _db.select('SELECT * FROM cells').map(_cell).toList();

  void close() => _db.close();
}
