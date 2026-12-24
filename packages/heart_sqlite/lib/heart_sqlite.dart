/// 机心的 SQLite 存储。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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

/// 登录成功后交给设备的东西。
typedef Session = ({String token, String name, String feed});

/// 注册或登录被拒绝。[message] 可以直接给用户看。
class AccountError implements Exception {
  const AccountError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 服务端的库：账号、登录会话，和每个账号各自的一份格子。[path] 传 null 开在内存里。
///
/// 密码只存加盐后反复散列的结果（PBKDF2-HMAC-SHA256）；会话令牌和订阅密钥是随机数，
/// 令牌在库里也只存散列，库泄露了也没法拿去登录。
class Accounts {
  Accounts(String? path, {this.iterations = 50000}) : _db = _open(path) {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        salt TEXT NOT NULL, hash TEXT NOT NULL, rounds INTEGER NOT NULL, feed TEXT NOT NULL UNIQUE, created TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS sessions (
        token TEXT PRIMARY KEY, user INTEGER NOT NULL, device TEXT NOT NULL, created TEXT NOT NULL
      ) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS user_cells (
        user INTEGER NOT NULL, kind TEXT NOT NULL, id TEXT NOT NULL, field TEXT NOT NULL,
        value TEXT NOT NULL, stamp TEXT NOT NULL, seq INTEGER NOT NULL,
        PRIMARY KEY (user, kind, id, field)
      ) WITHOUT ROWID;
      CREATE INDEX IF NOT EXISTS user_cells_seq ON user_cells (user, seq);
    ''');
  }

  final Database _db;

  /// 密码散列的轮数。纯 Dart 算 5 万轮约 0.35 秒，再多登录时会卡住服务端；测试里调小。
  final int iterations;
  final _random = Random.secure();

  String _randomKey() => base64Url.encode(List.generate(24, (_) => _random.nextInt(256)));

  static String _digest(String token) => sha256.convert(utf8.encode(token)).toString();

  static String _stretch(String password, List<int> salt, int rounds) {
    final mac = Hmac(sha256, utf8.encode(password));
    var u = mac.convert([...salt, 0, 0, 0, 1]).bytes;
    final out = Uint8List.fromList(u);
    for (var i = 1; i < rounds; i++) {
      u = mac.convert(u).bytes;
      for (var j = 0; j < out.length; j++) {
        out[j] ^= u[j];
      }
    }
    return base64.encode(out);
  }

  static bool _same(String a, String b) {
    var diff = a.length ^ b.length;
    for (var i = 0; i < a.length && i < b.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  int get userCount => _db.select('SELECT COUNT(*) AS n FROM users').first['n'] as int;

  Session _startSession(int user, String name, String feed, String device) {
    final token = _randomKey();
    _db.execute('INSERT INTO sessions (token, user, device, created) VALUES (?, ?, ?, ?)', [_digest(token), user, device, DateTime.now().toUtc().toIso8601String()]);
    return (token: token, name: name, feed: feed);
  }

  /// 新建账号并直接登录。用户名不分大小写，重名、太短或密码太短都抛 [AccountError]。
  Session register(String name, String password, {String device = ''}) {
    name = name.trim();
    if (name.runes.length < 2 || name.runes.length > 32 || RegExp(r'[\s\x00-\x1f/:@]').hasMatch(name)) {
      throw const AccountError('用户名要 2 到 32 个字，不能有空格和 / : @');
    }
    if (password.length < 8) throw const AccountError('密码至少 8 位');
    if (password.length > 200) throw const AccountError('密码太长');
    if (_db.select('SELECT 1 FROM users WHERE name = ?', [name]).isNotEmpty) throw const AccountError('这个用户名已经有人用了');
    final salt = List.generate(16, (_) => _random.nextInt(256));
    final feed = _randomKey();
    _db.execute('INSERT INTO users (name, salt, hash, rounds, feed, created) VALUES (?, ?, ?, ?, ?, ?)', [
      name,
      base64.encode(salt),
      _stretch(password, salt, iterations),
      iterations,
      feed,
      DateTime.now().toUtc().toIso8601String(),
    ]);
    return _startSession(_db.lastInsertRowId, name, feed, device);
  }

  /// 用户名或密码不对返回 null（不区分是哪个不对）。
  Session? login(String name, String password, {String device = ''}) {
    final row = _db.select('SELECT * FROM users WHERE name = ?', [name.trim()]).firstOrNull;
    if (password.length > 200) return null;
    // 没有这个用户也照样算一遍，免得从响应快慢里试出哪些用户名存在。
    final salt = row == null ? List.filled(16, 0) : base64.decode(row['salt'] as String);
    final hash = _stretch(password, salt, row == null ? iterations : row['rounds'] as int);
    if (row == null || !_same(hash, row['hash'] as String)) return null;
    return _startSession(row['id'] as int, row['name'] as String, row['feed'] as String, device);
  }

  /// 令牌对应的账号；令牌无效返回 null。
  ({int id, String name, String feed})? userOf(String token) {
    final row = _db.select('SELECT u.id, u.name, u.feed FROM sessions s JOIN users u ON u.id = s.user WHERE s.token = ?', [_digest(token)]).firstOrNull;
    return row == null ? null : (id: row['id'] as int, name: row['name'] as String, feed: row['feed'] as String);
  }

  /// 订阅密钥对应的账号。日历软件带不了请求头，订阅地址里放的是这个只能读日程的密钥，不是登录令牌。
  int? userOfFeed(String feed) => _db.select('SELECT id FROM users WHERE feed = ?', [feed]).firstOrNull?['id'] as int?;

  /// 退出这一台设备。
  void logout(String token) => _db.execute('DELETE FROM sessions WHERE token = ?', [_digest(token)]);

  /// 改密码：其他设备全部退出，订阅地址也换掉。返回这台设备的新会话；旧密码不对返回 null。
  Session? changePassword(String name, String oldPassword, String newPassword, {String device = ''}) {
    final session = login(name, oldPassword, device: device);
    if (session == null) return null;
    if (newPassword.length < 8) throw const AccountError('密码至少 8 位');
    if (newPassword.length > 200) throw const AccountError('密码太长');
    final user = userOf(session.token)!;
    final salt = List.generate(16, (_) => _random.nextInt(256));
    final feed = _randomKey();
    _db.execute('UPDATE users SET salt = ?, hash = ?, rounds = ?, feed = ? WHERE id = ?', [base64.encode(salt), _stretch(newPassword, salt, iterations), iterations, feed, user.id]);
    _db.execute('DELETE FROM sessions WHERE user = ? AND token != ?', [user.id, _digest(session.token)]);
    return (token: session.token, name: user.name, feed: feed);
  }

  /// 某个账号的那份数据。
  SyncHub hub(int user) => _UserHub(_db, user);

  void close() => _db.close();
}

// 每个被采纳的格子有一个递增的序号；序号全库共用一条，各账号只看得到自己的格子。
class _UserHub implements SyncHub {
  _UserHub(this._db, this._user);
  final Database _db;
  final int _user;

  @override
  SyncReply exchange(int since, List<Cell> cells) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      if (cells.isNotEmpty) {
        var seq = _db.select('SELECT COALESCE(MAX(seq), 0) AS seq FROM user_cells').first['seq'] as int;
        final have = _db.prepare('SELECT stamp FROM user_cells WHERE user = ? AND kind = ? AND id = ? AND field = ?');
        final put = _db.prepare('INSERT OR REPLACE INTO user_cells (user, kind, id, field, value, stamp, seq) VALUES (?, ?, ?, ?, ?, ?, ?)');
        try {
          for (final c in cells) {
            final old = have.select([_user, c.kind, c.id, c.field]).firstOrNull?['stamp'] as String?;
            if (old == null || old.compareTo(c.stamp) < 0) put.execute([_user, c.kind, c.id, c.field, jsonEncode(c.value), c.stamp, ++seq]);
          }
        } finally {
          have.close();
          put.close();
        }
      }
      final cursor = _db.select('SELECT COALESCE(MAX(seq), 0) AS seq FROM user_cells WHERE user = ?', [_user]).first['seq'] as int;
      final out = _db.select('SELECT * FROM user_cells WHERE user = ? AND seq > ? ORDER BY seq', [_user, since]).map(_cell).toList();
      _db.execute('COMMIT');
      return SyncReply(out, cursor);
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  List<Cell> all() => _db.select('SELECT * FROM user_cells WHERE user = ?', [_user]).map(_cell).toList();
}
