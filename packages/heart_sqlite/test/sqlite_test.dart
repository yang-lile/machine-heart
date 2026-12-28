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
}
