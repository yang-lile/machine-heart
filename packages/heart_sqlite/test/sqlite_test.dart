import 'dart:io';

import 'package:heart_core/heart_core.dart';
import 'package:heart_sqlite/heart_sqlite.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('heart_sqlite'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('关掉再打开：数据、待同步标记、本机配置都还在', () {
    final path = '${dir.path}/heart.db';
    var store = SqliteCellStore(path);
    var ws = Workspace(store, node: 'a');
    final id = ws.addTask({'title': '买牛奶', 'estimate': 10, 'notes': '带"引号"和\n换行'});
    store.setMeta('k', 'v');
    final dirtyBefore = store.dirty().length;
    expect(dirtyBefore, greaterThan(0));
    store.close();

    store = SqliteCellStore(path);
    ws = Workspace(store, node: 'a');
    final t = ws.task(id)!;
    expect((t.title, t.estimate, t.notes), ('买牛奶', 10, '带"引号"和\n换行'));
    expect(ws.spaces, hasLength(3));
    expect(store.dirty(), hasLength(dirtyBefore));
    expect(store.meta('k'), 'v');
    store.setMeta('k', null);
    expect(store.meta('k'), isNull);
    store.close();
  });

  test('只有戳没变的格子才标成已同步', () {
    final store = SqliteCellStore(null);
    final ws = Workspace(store, node: 'a');
    final id = ws.addTask({'title': '买牛奶'});
    final sent = store.dirty();
    ws.updateTask(id, {'title': '买酸奶'});
    store.markClean(sent);
    expect(store.dirty().single.value, '买酸奶');
  });

  test('两台设备经 SQLite 的服务端库同步，服务端重启后接着用', () async {
    final path = '${dir.path}/hub.db';
    var hub = SqliteHub(path);
    SyncTransport via() => (request) async => serveSync(hub, request);
    final a = Workspace(SqliteCellStore(null), node: 'a'), b = Workspace(SqliteCellStore(null), node: 'b');
    final id = a.addTask({'title': '买牛奶'});
    await syncOnce(a, via());
    await syncOnce(b, via());
    b.updateTask(id, {'bucket': Bucket.next});
    await syncOnce(b, via());
    hub.close();

    hub = SqliteHub(path);
    final (pushed, pulled) = await syncOnce(a, via());
    expect((pushed, pulled), (0, 1));
    expect(a.task(id)!.bucket, Bucket.next);
    expect(hub.exchange(0, const []).cells.length, hub.all().length);
    // 旧戳推上来不会盖掉新的，也不占序号。
    final before = hub.exchange(0, const []).cursor;
    final stale = hub.exchange(before, [Cell('task', id, 'bucket', Bucket.trash, Hlc.seed)]);
    expect(stale.cells, isEmpty);
    expect(stale.cursor, before);
    hub.close();
  });
}
