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

Future<Response> _get(Handler handler, String path) async => handler(Request('GET', Uri.parse('http://localhost/$path')));

void main() {
  test('两台设备经接口同步；订阅地址给出全部日程，也能只给一个空间', () async {
    final handler = buildHandler(_analyzer, hub: SqliteHub(null));
    final phone = Workspace(MemoryCellStore(), node: 'phone'), laptop = Workspace(MemoryCellStore(), node: 'laptop');
    final id = phone.addTask({'title': '跟张总过预算', 'bucket': Bucket.calendar, 'start': '2026-12-25T15:00', 'end': '2026-12-25T16:00', 'space': Spaces.work});
    phone.addTask({'title': '家长会', 'bucket': Bucket.calendar, 'start': '2026-12-26T09:00', 'space': Spaces.family});
    await syncOnce(phone, _via(handler));
    await syncOnce(laptop, _via(handler));
    expect(laptop.tasks.map((t) => t.title).toSet(), {'跟张总过预算', '家长会'});
    laptop.updateTask(id, {'start': '2026-12-25T17:00', 'end': '2026-12-25T18:00'});
    await syncOnce(laptop, _via(handler));
    await syncOnce(phone, _via(handler));
    expect(phone.task(id)!.start, '2026-12-25T17:00');

    final all = await _get(handler, 'api/calendar.ics');
    expect(all.statusCode, 200);
    expect(all.headers['content-type'], startsWith('text/calendar'));
    final ics = await all.readAsString();
    expect(ics, contains('DTSTART:20261225T170000'));
    expect(ics, contains('SUMMARY:家长会'));
    final work = await (await _get(handler, 'api/calendar.ics?space=work')).readAsString();
    expect(work, contains('X-WR-CALNAME:机心 · 公司'));
    expect(work, isNot(contains('家长会')));
    expect((await _get(handler, 'api/calendar.ics?space=nope')).statusCode, 404);
  });

  test('设了口令后，同步要带请求头，订阅地址要带 token 参数', () async {
    final handler = buildHandler(_analyzer, hub: SqliteHub(null), token: 's3cret');
    final ws = Workspace(MemoryCellStore(), node: 'a');
    ws.addTask({'title': '买牛奶', 'due': '2026-12-25'});
    await expectLater(syncOnce(ws, _via(handler)), throwsStateError);
    await expectLater(syncOnce(ws, _via(handler, token: 'wrong!')), throwsStateError);
    await expectLater(syncOnce(ws, _via(handler, token: 's3cret-and-more')), throwsStateError);
    expect(ws.store.dirty(), isNotEmpty);
    await syncOnce(ws, _via(handler, token: 's3cret'));
    expect(ws.store.dirty(), isEmpty);
    expect((await _get(handler, 'api/calendar.ics')).statusCode, 401);
    expect((await _get(handler, 'api/calendar.ics?token=nope')).statusCode, 401);
    expect((await _get(handler, 'api/calendar.ics?token=s3cret')).statusCode, 200);
    final health = jsonDecode(await (await _get(handler, 'api/health')).readAsString());
    expect(health, {'ok': true, 'sync': true, 'auth': true});
  });

  test('坏请求和没开同步的情况', () async {
    final handler = buildHandler(_analyzer, hub: SqliteHub(null));
    Future<int> post(String body) async => (await handler(Request('POST', Uri.parse('http://localhost/api/sync'), body: body))).statusCode;
    expect(await post('不是 json'), 400);
    expect(await post('{"since":0}'), 400);
    expect(await post('{"since":0,"cells":[{"k":"task"}]}'), 400);
    expect((await _get(handler, 'api/sync')).statusCode, 405);
    final off = buildHandler(_analyzer);
    expect((await off(Request('POST', Uri.parse('http://localhost/api/sync'), body: '{"since":0,"cells":[]}'))).statusCode, 404);
    expect((await _get(off, 'api/calendar.ics')).statusCode, 404);
  });
}
