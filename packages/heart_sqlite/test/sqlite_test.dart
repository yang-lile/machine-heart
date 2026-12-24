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

  test('两台设备经服务端库同步，服务端重启后接着用', () async {
    final path = '${dir.path}/hub.db';
    var accounts = Accounts(path, iterations: 10);
    accounts.register('lile', 'correct horse');
    var hub = accounts.hub(1);
    SyncTransport via() => (request) async => serveSync(hub, request);
    final a = Workspace(SqliteCellStore(null), node: 'a'), b = Workspace(SqliteCellStore(null), node: 'b');
    final id = a.addTask({'title': '买牛奶'});
    await syncOnce(a, via());
    await syncOnce(b, via());
    b.updateTask(id, {'bucket': Bucket.next});
    await syncOnce(b, via());
    accounts.close();

    accounts = Accounts(path, iterations: 10);
    hub = accounts.hub(1);
    final (pushed, pulled) = await syncOnce(a, via());
    expect((pushed, pulled), (0, 1));
    expect(a.task(id)!.bucket, Bucket.next);
    expect(hub.exchange(0, const []).cells.length, hub.all().length);
    // 旧戳推上来不会盖掉新的，也不占序号。
    final before = hub.exchange(0, const []).cursor;
    final stale = hub.exchange(before, [Cell('task', id, 'bucket', Bucket.trash, Hlc.seed)]);
    expect(stale.cells, isEmpty);
    expect(stale.cursor, before);
    accounts.close();
  });

  test('账号：注册、登录、退出、改密码', () {
    final accounts = Accounts(null, iterations: 10);
    final first = accounts.register(' Lile ', 'correct horse', device: '手机');
    expect(first.name, 'Lile');
    expect(accounts.userOf(first.token)!.name, 'Lile');
    expect(accounts.userOf('瞎编的'), isNull);
    expect(accounts.userOfFeed(first.feed), 1);
    expect(accounts.userOfFeed(first.token), isNull, reason: '登录令牌不能当订阅密钥用');
    expect(() => accounts.register('lile', 'another one'), throwsA(isA<AccountError>()), reason: '用户名不分大小写');
    expect(() => accounts.register('a', 'long enough'), throwsA(isA<AccountError>()));
    expect(() => accounts.register('has space', 'long enough'), throwsA(isA<AccountError>()));
    expect(() => accounts.register('mom', 'short'), throwsA(isA<AccountError>()));

    expect(accounts.login('lile', 'wrong horse'), isNull);
    expect(accounts.login('nobody', 'correct horse'), isNull);
    final second = accounts.login('LILE', 'correct horse')!;
    expect(second.token, isNot(first.token));
    expect(second.feed, first.feed);
    accounts.logout(first.token);
    expect(accounts.userOf(first.token), isNull);
    expect(accounts.userOf(second.token), isNotNull, reason: '只退出那一台设备');

    expect(accounts.changePassword('lile', 'wrong horse', 'battery staple'), isNull);
    final changed = accounts.changePassword('lile', 'correct horse', 'battery staple')!;
    expect(accounts.userOf(second.token), isNull, reason: '改密码后其他设备都得重新登录');
    expect(accounts.userOf(changed.token), isNotNull);
    expect(changed.feed, isNot(first.feed));
    expect(accounts.userOfFeed(first.feed), isNull);
    expect(accounts.login('lile', 'correct horse'), isNull);
    expect(accounts.login('lile', 'battery staple'), isNotNull);
    accounts.close();
  });

  test('各账号的数据互相看不见，序号也各算各的进度', () async {
    final accounts = Accounts(null, iterations: 10);
    accounts.register('lile', 'correct horse');
    accounts.register('mom', 'battery staple');
    final mine = accounts.hub(1), hers = accounts.hub(2);
    final a = Workspace(MemoryCellStore(), node: 'a'), b = Workspace(MemoryCellStore(), node: 'b');
    a.addTask({'title': '写周报'});
    b.addTask({'title': '买菜'});
    await syncOnce(a, (r) async => serveSync(mine, r));
    await syncOnce(b, (r) async => serveSync(hers, r));
    await syncOnce(a, (r) async => serveSync(mine, r));
    expect(a.tasks.map((t) => t.title), ['写周报']);
    expect(b.tasks.map((t) => t.title), ['买菜']);
    expect(mine.all().where((c) => c.field == 'title' && c.kind == 'task').map((c) => c.value), ['写周报']);
    // 同一个编号的格子，两个账号各有一份。
    final c = Cell('task', 'same', 'title', '我的', '1800000000000:0000:a');
    mine.exchange(0, [c]);
    hers.exchange(0, [Cell('task', 'same', 'title', '她的', '1800000000000:0000:b')]);
    expect(mine.all().firstWhere((x) => x.id == 'same').value, '我的');
    expect(hers.all().firstWhere((x) => x.id == 'same').value, '她的');
    accounts.close();
  });
}
