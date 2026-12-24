import 'dart:convert';

import 'package:heart_core/heart_core.dart';
import 'package:heart_sqlite/heart_sqlite.dart';
import 'package:intake_core/intake_core.dart';
import 'package:intake_server/intake_server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

// 这里不测模型，给一个不会被调用的。
final _analyzer = Analyzer.fromVocabList(const ['[PAD]', '[UNK]', '[CLS]', '[SEP]'], (_) => throw UnimplementedError());

SyncTransport _via(Handler handler, {String? token}) => (request) async {
  final res = await handler(
    Request('POST', Uri.parse('http://localhost/api/sync'), body: jsonEncode(request), headers: {if (token != null) 'authorization': 'Bearer $token'}),
  );
  if (res.statusCode != 200) throw StateError('${res.statusCode} ${await res.readAsString()}');
  return jsonDecode(await res.readAsString()) as Map<String, Object?>;
};

Future<Response> _get(Handler handler, String path, {String? token}) async =>
    handler(Request('GET', Uri.parse('http://localhost/$path'), headers: {if (token != null) 'authorization': 'Bearer $token'}));

Future<(int, Map<String, Object?>)> _post(Handler handler, String path, Object? body, {String? token}) async {
  final res = await handler(Request('POST', Uri.parse('http://localhost/$path'), body: jsonEncode(body), headers: {if (token != null) 'authorization': 'Bearer $token'}));
  return (res.statusCode, jsonDecode(await res.readAsString()) as Map<String, Object?>);
}

Accounts _accounts() => Accounts(null, iterations: 10);

void main() {
  test('注册后两台设备登录同一个账号同步；订阅地址给出全部日程，也能只给一个空间', () async {
    final handler = buildHandler(_analyzer, accounts: _accounts());
    final (status, me) = await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse', 'device': '手机'});
    expect(status, 200);
    final (_, other) = await _post(handler, 'api/login', {'name': 'lile', 'password': 'correct horse', 'device': '电脑'});
    final onPhone = _via(handler, token: me['token'] as String), onLaptop = _via(handler, token: other['token'] as String);
    final phone = Workspace(MemoryCellStore(), node: 'phone'), laptop = Workspace(MemoryCellStore(), node: 'laptop');
    final id = phone.addTask({'title': '跟张总过预算', 'bucket': Bucket.calendar, 'start': '2026-12-25T15:00', 'end': '2026-12-25T16:00', 'space': Spaces.work});
    phone.addTask({'title': '家长会', 'bucket': Bucket.calendar, 'start': '2026-12-26T09:00', 'space': Spaces.family});
    await syncOnce(phone, onPhone);
    await syncOnce(laptop, onLaptop);
    expect(laptop.tasks.map((t) => t.title).toSet(), {'跟张总过预算', '家长会'});
    laptop.updateTask(id, {'start': '2026-12-25T17:00', 'end': '2026-12-25T18:00'});
    await syncOnce(laptop, onLaptop);
    await syncOnce(phone, onPhone);
    expect(phone.task(id)!.start, '2026-12-25T17:00');

    final feed = me['feed'];
    final all = await _get(handler, 'api/calendar.ics?key=$feed');
    expect(all.statusCode, 200);
    expect(all.headers['content-type'], startsWith('text/calendar'));
    final ics = await all.readAsString();
    expect(ics, contains('DTSTART:20261225T170000'));
    expect(ics, contains('SUMMARY:家长会'));
    final work = await (await _get(handler, 'api/calendar.ics?key=$feed&space=work')).readAsString();
    expect(work, contains('X-WR-CALNAME:机心 · 公司'));
    expect(work, isNot(contains('家长会')));
    expect((await _get(handler, 'api/calendar.ics?key=$feed&space=nope')).statusCode, 404);
    expect((await _get(handler, 'api/calendar.ics')).statusCode, 401);
    expect((await _get(handler, 'api/calendar.ics?key=${me['token']}')).statusCode, 401, reason: '登录令牌不能当订阅密钥');
  });

  test('不登录不能同步；两个账号互相看不到；退出后令牌失效', () async {
    final handler = buildHandler(_analyzer, accounts: _accounts(), invite: 'come-in');
    final (_, lile) = await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse', 'invite': 'come-in'});
    final (_, mom) = await _post(handler, 'api/register', {'name': 'mom', 'password': 'battery staple', 'invite': 'come-in'});
    final mine = Workspace(MemoryCellStore(), node: 'a'), hers = Workspace(MemoryCellStore(), node: 'b');
    mine.addTask({'title': '写周报', 'bucket': Bucket.calendar, 'start': '2026-12-25'});
    hers.addTask({'title': '买菜'});
    await expectLater(syncOnce(mine, _via(handler)), throwsStateError);
    await expectLater(syncOnce(mine, _via(handler, token: 'made-up')), throwsStateError);
    expect(mine.store.dirty(), isNotEmpty);
    await syncOnce(mine, _via(handler, token: lile['token'] as String));
    await syncOnce(hers, _via(handler, token: mom['token'] as String));
    await syncOnce(mine, _via(handler, token: lile['token'] as String));
    expect(mine.tasks.map((t) => t.title), ['写周报']);
    expect(hers.tasks.map((t) => t.title), ['买菜']);
    expect(await (await _get(handler, 'api/calendar.ics?key=${mom['feed']}')).readAsString(), isNot(contains('写周报')));

    final me = await _get(handler, 'api/me', token: lile['token'] as String);
    expect(jsonDecode(await me.readAsString()), {'name': 'lile', 'feed': lile['feed']});
    expect((await _post(handler, 'api/logout', {}, token: lile['token'] as String)).$1, 200);
    expect((await _get(handler, 'api/me', token: lile['token'] as String)).statusCode, 401);
    await expectLater(syncOnce(mine, _via(handler, token: lile['token'] as String)), throwsStateError);
  });

  test('谁能注册：没设邀请码时只有第一个账号；设了就要带对', () async {
    var handler = buildHandler(_analyzer, accounts: _accounts());
    Future<Object?> signup() async => jsonDecode(await (await _get(handler, 'api/health')).readAsString())['signup'];
    expect(await signup(), 'open');
    expect((await _post(handler, 'api/register', {'name': 'lile', 'password': 'short'})).$1, 400);
    expect((await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse'})).$1, 200);
    expect(await signup(), 'closed');
    final (status, body) = await _post(handler, 'api/register', {'name': 'stranger', 'password': 'let me in please'});
    expect((status, body['error']), (403, '这台服务器不开放注册'));

    handler = buildHandler(_analyzer, accounts: _accounts(), invite: 'come-in');
    expect(await signup(), 'invite');
    expect((await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse'})).$1, 403);
    expect((await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse', 'invite': 'come-in-please'})).$1, 403);
    expect((await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse', 'invite': 'come-in'})).$1, 200);
    expect((await _post(handler, 'api/register', {'name': 'LILE', 'password': 'correct horse', 'invite': 'come-in'})).$1, 400);
  });

  test('密码连着输错五次锁一分钟，期间对的也不行；改密码后旧令牌失效', () async {
    var clock = DateTime(2026, 12, 24, 10);
    final handler = buildHandler(_analyzer, accounts: _accounts(), now: () => clock);
    final (_, first) = await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse'});
    for (var i = 0; i < 5; i++) {
      expect((await _post(handler, 'api/login', {'name': 'Lile', 'password': 'wrong $i'})).$1, 401);
    }
    expect((await _post(handler, 'api/login', {'name': 'lile', 'password': 'correct horse'})).$1, 429);
    clock = clock.add(const Duration(seconds: 61));
    expect((await _post(handler, 'api/login', {'name': 'lile', 'password': 'correct horse'})).$1, 200);

    final (status, changed) = await _post(handler, 'api/password', {'name': 'lile', 'password': 'correct horse', 'new': 'battery staple'});
    expect(status, 200);
    expect((await _get(handler, 'api/me', token: first['token'] as String)).statusCode, 401);
    expect((await _get(handler, 'api/me', token: changed['token'] as String)).statusCode, 200);
    expect((await _post(handler, 'api/login', {'name': 'lile', 'password': 'correct horse'})).$1, 401);
  });

  test('坏请求和没开同步的情况', () async {
    final handler = buildHandler(_analyzer, accounts: _accounts());
    final (_, me) = await _post(handler, 'api/register', {'name': 'lile', 'password': 'correct horse'});
    final auth = {'authorization': 'Bearer ${me['token']}'};
    Future<int> post(String body) async => (await handler(Request('POST', Uri.parse('http://localhost/api/sync'), body: body, headers: auth))).statusCode;
    expect(await post('不是 json'), 400);
    expect(await post('{"since":0}'), 400);
    expect(await post('{"since":0,"cells":[{"k":"task"}]}'), 400);
    expect((await _get(handler, 'api/sync')).statusCode, 405);
    expect((await _post(handler, 'api/login', {'name': 'lile'})).$1, 400);
    final off = buildHandler(_analyzer);
    expect((await off(Request('POST', Uri.parse('http://localhost/api/sync'), body: '{"since":0,"cells":[]}'))).statusCode, 404);
    expect((await _get(off, 'api/calendar.ics')).statusCode, 404);
    expect((await _post(off, 'api/login', {'name': 'lile', 'password': 'correct horse'})).$1, 404);
    expect(jsonDecode(await (await _get(off, 'api/health')).readAsString()), {'ok': true, 'sync': false});
  });
}
