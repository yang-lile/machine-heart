import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_core/heart_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intake_core/intake_core.dart' show PersonalHeads, TrainResult;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:machine_heart/app_model.dart';
import 'package:machine_heart/engine.dart';
import 'package:machine_heart/main.dart';

final _now = DateTime(2026, 12, 24, 10);

/// 假模型：按逗号切开，每段按写死的表返回条目。界面测试不关心模型准不准。
class _FakeEngine implements IntakeEngine {
  @override
  String get label => '测试用';

  @override
  String get modelVersion => version;
  String version = '1';

  static const _known = <String, Map<String, Object>>{
    '明天下午三点跟张总过预算': {'意图': 'add', '标题': '跟张总过预算', '时间': '2026-12-25T15:00', '预估分钟': 60, '领域': 'work', '情境': '无', '重要度': 'normal', '分区': 'calendar', '置信度': 0.95},
    '买牛奶': {'意图': 'add', '标题': '买牛奶', '领域': 'life', '情境': '外出', '重要度': 'normal', '分区': 'next', '置信度': 0.9},
    '给妈妈打电话': {'意图': 'add', '标题': '给妈妈打电话', '领域': 'life', '情境': '电话', '重要度': 'normal', '分区': 'next', '置信度': 0.9},
    '筹备年会': {'意图': 'add', '标题': '筹备年会', '领域': 'work', '分区': 'project', '置信度': 0.9},
    '含糊的一句': {'意图': 'add', '标题': '含糊的一句', '领域': 'life', '分区': 'next', '置信度': 0.3},
    '牛奶买好了': {'意图': 'done', '标题': '牛奶买', '置信度': 0.9},
  };

  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now, List<int>? cuts, String? intent, bool plain = false, bool detail = false}) async {
    final starts = cuts ?? [0, for (var i = 0; i < text.length; i++) if (text[i] == '，') i + 1];
    return [
      for (final (i, from) in starts.indexed)
        () {
          final piece = text.substring(from, i + 1 < starts.length ? starts[i + 1] : text.length).replaceAll(RegExp(r'^，|，$'), '');
          return <String, Object>{
            '原话': piece,
            '标题': piece,
            '分区': 'next',
            '置信度': 0.9,
            ...?_known[piece],
            '意图': intent ?? _known[piece]?['意图'] ?? 'add',
            if (detail) ...{'起点': from, '向量': _vector(piece)},
          };
        }(),
    ];
  }

  // 按用了哪些字算向量：共用的字越多越近，够测试用。
  static List<int> _vector(String text) {
    final v = List.filled(128, 0.0);
    for (final c in text.codeUnits) {
      v[c % 128] += 1;
    }
    final n = sqrt(v.map((x) => x * x).reduce((a, b) => a + b));
    return [for (final x in v) (x / n * 127).round()];
  }

  @override
  Future<List<List<int>>> embed(List<String> texts) async => [for (final t in texts) _vector(t)];

  @override
  bool get canTrain => true;

  PersonalHeads? personal;
  List<TrainText>? trainedOn;

  @override
  Future<void> usePersonal(PersonalHeads? heads) async => personal = heads;

  @override
  Future<TrainResult> train(List<TrainText> rows, {void Function(double done)? onProgress}) async {
    trainedOn = rows;
    onProgress?.call(1);
    return (heads: PersonalHeads({'act': Float32List(3 * 257)}), report: [(name: 'act', samples: rows.length, fixed: 9, broken: 1, adopted: true)]);
  }
}

Future<AppModel> _model({http.Client? client, Map<String, Object> prefs = const {}, bool engine = true, bool accountRequired = false}) async {
  SharedPreferences.setMockInitialValues(prefs);
  return AppModel(
    ws: Workspace(MemoryCellStore(), node: 'test', now: () => _now),
    prefs: await SharedPreferences.getInstance(),
    engine: engine ? Future.value(_FakeEngine()) : null,
    client: client,
    autoSync: false,
    accountRequired: accountRequired,
  );
}

// 假服务器：一个账号 lile / correct horse，注册要邀请码 come-in。往 calls 里加 'revoke' 会让令牌失效。
(http.Client, MemoryHub, List<String>) _server() {
  final hub = MemoryHub(), calls = <String>[];
  http.Response reply(int status, Object body) => http.Response.bytes(utf8.encode(jsonEncode(body)), status);
  final client = MockClient((request) async {
    expect(request.url.origin, 'http://example.test:8080');
    final path = request.url.path.substring('/api/'.length);
    calls.add(path);
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    switch (path) {
      case 'login':
        if (body['name'] != 'lile' || body['password'] != 'correct horse') return reply(401, {'error': '用户名或密码不对'});
        return reply(200, {'token': 't0k', 'name': 'lile', 'feed': 'feed-key'});
      case 'register':
        if (body['invite'] != 'come-in') return reply(403, {'error': '邀请码不对'});
        return reply(200, {'token': 't0k', 'name': body['name'], 'feed': 'feed-key'});
      case 'sync':
        if (request.headers['authorization'] != 'Bearer t0k' || calls.contains('revoke')) return reply(401, {'error': '没有登录，或者登录已经失效'});
        return reply(200, serveSync(hub, body));
      case 'logout':
        return reply(200, {});
    }
    return reply(404, {'error': '没有这个接口'});
  });
  return (client, hub, calls);
}

Future<void> _open(WidgetTester tester, AppModel model, {Size size = const Size(420, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(HeartApp(model: Future.value(model)));
  await tester.pumpAndSettle();
}

Future<void> _capture(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('input')), text);
  await tester.tap(find.byKey(const Key('analyze')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('一句话拆成几条草稿，确认后各自进盒子、项目和空间', (tester) async {
    final model = await _model();
    await _open(tester, model);
    await _capture(tester, '明天下午三点跟张总过预算，买牛奶，给妈妈打电话，筹备年会');
    expect(find.textContaining('拆成了 4 件事'), findsOneWidget);
    expect(model.ws.tasks, isEmpty, reason: '确认前不落库');

    await tester.tap(find.byKey(const Key('commit-all')));
    await tester.pumpAndSettle();
    final ws = model.ws;
    final meeting = ws.inBucket(Bucket.calendar).single;
    expect((meeting.title, meeting.start, meeting.end, meeting.space), ('跟张总过预算', '2026-12-25T15:00', '2026-12-25T16:00', Spaces.work));
    expect(ws.inBucket(Bucket.next).map((t) => (t.title, t.space)).toSet(), {('买牛奶', Spaces.personal), ('给妈妈打电话', Spaces.family)});
    expect(ws.projects.single.name, '筹备年会');
    expect(find.byKey(const Key('status')), findsNothing, reason: '放完后草稿清空');
  });

  testWidgets('模型拿不准的先放收集箱；「原样收下」不经过模型', (tester) async {
    final model = await _model();
    await _open(tester, model);
    await _capture(tester, '含糊的一句');
    expect(find.text('模型把握不大，先放收集箱'), findsOneWidget);
    await tester.tap(find.byKey(const Key('draft-ok-含糊的一句')));
    await tester.pumpAndSettle();
    expect(model.ws.inBucket(Bucket.inbox).single.title, '含糊的一句');

    await tester.enterText(find.byKey(const Key('input')), '随手记一下');
    await tester.tap(find.byKey(const Key('keep-raw')));
    await tester.pumpAndSettle();
    expect(model.ws.inBucket(Bucket.inbox).map((t) => t.title), containsAll(['含糊的一句', '随手记一下']));
    expect(find.text('收集箱 · 2'), findsOneWidget);
  });

  testWidgets('说「买好了」会找到那条任务并标成完成', (tester) async {
    final model = await _model();
    final id = model.ws.addTask({'title': '买牛奶', 'bucket': Bucket.next});
    await _open(tester, model);
    await _capture(tester, '牛奶买好了');
    expect(find.text('「买牛奶」标成完成'), findsOneWidget);
    await tester.tap(find.text('照做'));
    await tester.pumpAndSettle();
    expect(model.ws.task(id)!.done, isTrue);
  });

  testWidgets('草稿可以先改：直接选时间块，不靠语言描述', (tester) async {
    final model = await _model();
    await _open(tester, model);
    await _capture(tester, '买牛奶');
    await tester.tap(find.byKey(const Key('draft-edit-买牛奶')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('when-block')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('quick-明天')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('time-19:00')));
    await tester.tap(find.byKey(const Key('time-19:00')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('len-30')));
    await tester.tap(find.byKey(const Key('len-30')));
    await tester.pump();
    expect(find.text('明天 19:00–19:30'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('when-ok')));
    await tester.tap(find.byKey(const Key('when-ok')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('space-family')));
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('draft-ok-买牛奶')));
    await tester.pumpAndSettle();
    final t = model.ws.tasks.single;
    expect((t.start, t.end, t.space, t.bucket), ('2026-12-25T19:00', '2026-12-25T19:30', Spaces.family, Bucket.calendar), reason: '有了时间块就进日程');
  });

  testWidgets('窄屏看板：一列一页，用菜单移到别的盒子；空间筛选生效', (tester) async {
    final model = await _model();
    final milk = model.ws.addTask({'title': '买牛奶', 'bucket': Bucket.next, 'space': Spaces.family});
    model.ws.addTask({'title': '写周报', 'bucket': Bucket.next, 'space': Spaces.work});
    await _open(tester, model);
    await tester.tap(find.byKey(const Key('nav-看板')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tab-next')));
    await tester.pumpAndSettle();
    expect(find.text('买牛奶'), findsOneWidget);
    expect(find.text('写周报'), findsOneWidget);

    await tester.tap(find.byKey(const Key('filter-family')));
    await tester.pumpAndSettle();
    expect(find.text('写周报'), findsNothing);
    await tester.tap(find.byTooltip('移到'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移到等待'));
    await tester.pumpAndSettle();
    expect(model.ws.task(milk)!.bucket, Bucket.waiting);
  });

  testWidgets('宽屏看板：把卡片拖到另一列', (tester) async {
    final model = await _model();
    final id = model.ws.addTask({'title': '买牛奶', 'bucket': Bucket.inbox});
    await _open(tester, model, size: const Size(2200, 900));
    await tester.tap(find.text('看板').first);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    final from = tester.getCenter(find.text('买牛奶').last), to = tester.getCenter(find.byKey(const Key('column-next')));
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(from + const Offset(20, 0));
    await tester.pump();
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(model.ws.task(id)!.bucket, Bucket.next);
  });

  testWidgets('项目：建项目、加任务、项目看板里推进，列表显示下一步或卡住', (tester) async {
    final model = await _model();
    await _open(tester, model);
    await tester.tap(find.byKey(const Key('nav-项目')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-project')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('ask-text')), '装修');
    await tester.tap(find.text('建立'));
    await tester.pumpAndSettle();
    expect(find.text('没有下一步，卡住了'), findsOneWidget);

    await tester.tap(find.byKey(const Key('project-装修')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-project-task')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-title')), '约设计师');
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    final project = model.ws.projects.single, task = model.ws.tasks.single;
    expect((task.title, task.project, task.bucket), ('约设计师', project.id, Bucket.next));
    expect(model.ws.nextAction(project.id)!.id, task.id);

    await tester.tap(find.byTooltip('移到'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移到进行中'));
    await tester.pumpAndSettle();
    expect(model.ws.task(task.id)!.status, Status.doing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('下一步：约设计师'), findsOneWidget);
  });

  testWidgets('日程按天分组，过期的单列；没开同步时不显示订阅地址', (tester) async {
    final model = await _model();
    model.ws.addTask({'title': '过预算', 'bucket': Bucket.calendar, 'start': '2026-12-25T15:00', 'end': '2026-12-25T16:00'});
    model.ws.addTask({'title': '交报销', 'bucket': Bucket.next, 'due': '2026-12-20'});
    model.ws.addTask({'title': '没时间的事', 'bucket': Bucket.next});
    await _open(tester, model);
    await tester.tap(find.byKey(const Key('nav-日程')));
    await tester.pumpAndSettle();
    expect(find.text('已经过了'), findsOneWidget);
    expect(find.text('明天　12月25日'), findsOneWidget);
    expect(find.text('明天 15:00–16:00'), findsOneWidget);
    expect(find.text('没时间的事'), findsNothing);
    expect(find.byKey(const Key('feed')), findsNothing);
    expect(find.byKey(const Key('export-ics')), findsOneWidget);
  });

  testWidgets('设置里登录：密码不对时报错，登录后推上去、拉下来，退出后不再同步', (tester) async {
    final (client, hub, calls) = _server();
    final other = Workspace(MemoryCellStore(), node: 'other', now: () => _now)..addTask({'title': '别的设备上的事', 'bucket': Bucket.next});
    await syncOnce(other, (r) async => serveSync(hub, r));
    final model = await _model(client: client);
    model.ws.addTask({'title': '这台设备上的事', 'bucket': Bucket.next});
    await _open(tester, model);
    await tester.tap(find.byKey(const Key('nav-设置')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('server-url')), 'example.test:8080/');
    await tester.enterText(find.byKey(const Key('account-name')), 'lile');
    await tester.enterText(find.byKey(const Key('account-password')), 'wrong horse');
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(find.text('用户名或密码不对'), findsOneWidget);
    expect(model.signedIn, isFalse);

    await tester.enterText(find.byKey(const Key('account-password')), 'correct horse');
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('account-current')), findsOneWidget);
    expect(model.syncState, SyncState.idle);
    expect(model.ws.tasks.map((t) => t.title).toSet(), {'这台设备上的事', '别的设备上的事'});
    await syncOnce(other, (r) async => serveSync(hub, r));
    expect(other.tasks.map((t) => t.title).toSet(), {'这台设备上的事', '别的设备上的事'});
    expect(model.feedUrl(space: Spaces.work), 'http://example.test:8080/api/calendar.ics?key=feed-key&space=work');

    await tester.tap(find.byKey(const Key('sign-out')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出'));
    await tester.pumpAndSettle();
    expect(calls, contains('logout'));
    expect(model.signedIn, isFalse);
    expect(model.syncState, SyncState.off);
    expect(model.ws.tasks, hasLength(2), reason: '本机的数据留着');
    expect(find.byKey(const Key('account-submit')), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('account-name'))).controller!.text, 'lile', reason: '记得上次的用户名');
  });

  testWidgets('注册要带邀请码；令牌失效后回到登录', (tester) async {
    final (client, _, calls) = _server();
    final model = await _model(client: client);
    await _open(tester, model);
    await tester.tap(find.byKey(const Key('nav-设置')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('注册'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('server-url')), 'http://example.test:8080');
    await tester.enterText(find.byKey(const Key('account-name')), 'mom');
    await tester.enterText(find.byKey(const Key('account-password')), 'battery staple');
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(find.text('邀请码不对'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('account-invite')), 'come-in');
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(model.account, 'mom');
    expect(model.syncState, SyncState.idle);

    calls.add('revoke');
    await model.sync();
    await tester.pumpAndSettle();
    expect(model.signedIn, isFalse);
    expect(find.text('登录已失效，请重新登录'), findsOneWidget);
    expect(find.byKey(const Key('account-submit')), findsOneWidget);
  });

  testWidgets('网页端那样必须登录时：先是登录页，登录后才进主界面', (tester) async {
    final (client, hub, _) = _server();
    final other = Workspace(MemoryCellStore(), node: 'other', now: () => _now)..addTask({'title': '服务器上的事', 'bucket': Bucket.next});
    await syncOnce(other, (r) async => serveSync(hub, r));
    final model = await _model(client: client, prefs: {'server': 'http://example.test:8080'}, accountRequired: true);
    await _open(tester, model);
    expect(find.byKey(const Key('nav-录入')), findsNothing);
    await tester.enterText(find.byKey(const Key('account-name')), 'lile');
    await tester.enterText(find.byKey(const Key('account-password')), 'correct horse');
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nav-录入')), findsOneWidget);
    expect(model.ws.tasks.map((t) => t.title), ['服务器上的事']);
  });

  testWidgets('模型没加载好时也能用：按钮停用，仍可原样收下', (tester) async {
    final model = await _model(engine: false);
    await _open(tester, model);
    expect(find.text('模型加载中'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const Key('analyze'))).onPressed, isNull);
    await tester.enterText(find.byKey(const Key('input')), '先记下');
    await tester.tap(find.byKey(const Key('keep-raw')));
    await tester.pumpAndSettle();
    expect(model.ws.tasks.single.title, '先记下');
  });

  testWidgets('改过一次就记住：下次同样的话照改，并说明是照以前的习惯', (tester) async {
    final model = await _model();
    await _open(tester, model);
    await _capture(tester, '买牛奶');
    await tester.tap(find.byKey(const Key('draft-edit-买牛奶')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('bucket-someday')));
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('draft-ok-买牛奶')));
    await tester.pumpAndSettle();
    expect(model.ws.lessons.single.corrected, isTrue);

    await _capture(tester, '买牛奶');
    expect(find.text('照你以前的习惯定了盒子'), findsOneWidget);
    await tester.tap(find.byKey(const Key('draft-ok-买牛奶')));
    await tester.pumpAndSettle();
    expect(model.ws.tasks.map((t) => t.bucket), ['someday', 'someday']);
    expect(model.ws.lessons.single.corrected, isTrue, reason: '照着经验来的结果不能把经验冲掉');
  });

  testWidgets('理解错了可以指定意思，下次直接按那个意思', (tester) async {
    final model = await _model();
    model.ws.addTask({'title': '搬家', 'bucket': Bucket.next});
    await _open(tester, model);
    await _capture(tester, '搬家妥了');
    await tester.tap(find.byKey(const Key('draft-meaning-搬家妥了')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('说某件事做完了'));
    await tester.pumpAndSettle();
    expect(find.text('「搬家」标成完成'), findsOneWidget);
    await tester.tap(find.text('照做'));
    await tester.pumpAndSettle();
    expect(model.ws.tasks.single.done, isTrue);
    final l = model.ws.lessons.single;
    expect((l.intent, l.wasIntent), ('done', 'add'));

    model.ws.updateTask(model.ws.tasks.single.id, {'status': Status.todo});
    await _capture(tester, '搬家妥了');
    expect(find.text('「搬家」标成完成'), findsOneWidget);
    expect(find.text('照你以前的习惯定了意思'), findsOneWidget);
  });

  testWidgets('切得不对：点字重切，下次同一句话照这个切法', (tester) async {
    final model = await _model();
    await _open(tester, model);
    await _capture(tester, '买牛奶，给妈妈打电话');
    await tester.tap(find.byKey(const Key('recut')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cut-4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cut-ok')));
    await tester.pumpAndSettle();
    expect(find.text('按你的切法，1 件事'), findsOneWidget);
    await tester.tap(find.byKey(const Key('draft-ok-买牛奶，给妈妈打电话')));
    await tester.pumpAndSettle();
    expect(model.ws.cutLessons.single.starts, [0]);
    await _capture(tester, '买牛奶，给妈妈打电话');
    expect(find.textContaining('拆成了 1 件事'), findsOneWidget);
  });

  testWidgets('教几句话就能认自己加的空间；没关系的话不受影响', (tester) async {
    final model = await _model();
    final id = model.ws.addSpace('副业');
    await _open(tester, model, size: const Size(420, 2400));
    await tester.tap(find.byKey(const Key('nav-设置')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('space-teach-副业')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('teach-text')), '给小店上架杯子\n给小店拍杯子照片\n\n小店杯子补货\n小店改杯子价格');
    await tester.tap(find.byKey(const Key('teach-save')));
    await tester.pumpAndSettle();
    expect(model.ws.lessons, hasLength(4));
    final near = await model.learner.read('小店杯子打折');
    expect(near.drafts.single.fields['space'], id);
    expect(near.drafts.single.learned, ['空间']);
    final far = await model.learner.read('买牛奶');
    expect(far.drafts.single.fields['space'], Spaces.personal);
  });

  testWidgets('设置里重训：够数才能点，训完换上并记下结果；全部忘掉变回出厂', (tester) async {
    final model = await _model();
    for (var i = 0; i < 29; i++) {
      model.ws.rememberDraft(draftFromItem(model.ws, {'原话': '第 $i 件事', '意图': 'add', '标题': '第 $i 件事', '分区': 'next', '预估分钟': 30, '情境': '无', '重要度': 'normal'}));
    }
    await _open(tester, model, size: const Size(420, 2400));
    await tester.tap(find.byKey(const Key('nav-设置')));
    await tester.pumpAndSettle();
    expect(find.text('再记 1 句就可以重训模型。'), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(find.byKey(const Key('learn-train'))).enabled, isFalse);
    model.ws.teach('只有归属没有别的', space: Spaces.work);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('learn-train')));
    await tester.pumpAndSettle();
    final engine = model.engine! as _FakeEngine;
    expect(engine.trainedOn, hasLength(29), reason: '只教了归属的句子给不出这些头的答案');
    expect(engine.trainedOn!.first.labels, containsPair('act', 0));
    expect(engine.personal!.weights.keys, ['act']);
    expect(find.textContaining('要做的事还是资料（验证时多对 8 句）'), findsOneWidget);

    // 重新打开应用，训好的还在
    final again = AppModel(ws: Workspace(model.ws.store, node: 'test', now: () => _now), prefs: await SharedPreferences.getInstance(), engine: Future.value(_FakeEngine()), autoSync: false);
    await tester.pumpAndSettle();
    expect((again.engine! as _FakeEngine).personal!.weights.keys, ['act']);
    expect(again.learner.last!.lessons, 30);

    await tester.tap(find.byKey(const Key('learn-forget')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘掉'));
    await tester.pumpAndSettle();
    expect(engine.personal, isNull);
    expect(model.ws.lessons, isEmpty);
    expect(find.text('再记 30 句就可以重训模型。'), findsOneWidget);
  });

  testWidgets('换了模型版本：旧的输出头不用了，标记要重训；纠正能导出成训练数据', (tester) async {
    final model = await _model();
    model.ws.rememberDraft(draftFromItem(model.ws, {'原话': '周末去公园', '意图': 'add', '标题': '去公园', '分区': 'next', '情境': '外出', '重要度': 'normal', '预估分钟': 60}));
    model.ws.rememberCuts('买菜做饭', [0, 2], was: [0]);
    await tester.pumpAndSettle();
    await model.learner.train();
    expect(model.learner.outdated, isFalse);

    final newer = _FakeEngine()..version = '2';
    final again = AppModel(ws: Workspace(model.ws.store, node: 'test', now: () => _now), prefs: await SharedPreferences.getInstance(), engine: Future.value(newer), autoSync: false);
    await tester.pumpAndSettle();
    expect(newer.personal, isNull);
    expect(again.learner.outdated, isTrue);

    final lines = [for (final l in again.learner.exportLessons().trim().split('\n')) jsonDecode(l) as Map<String, dynamic>];
    final one = lines.firstWhere((l) => l['text'] == '周末去公园'), cut = lines.firstWhere((l) => l['text'] == '买菜做饭');
    expect(one['labels'], containsPair('intent', 'add'));
    expect(one['spans'], [[2, 5, 'TITLE']]);
    expect(cut['seg'], [0, 2]);
  });

  testWidgets('给日程设每周重复；在日程里做完一次，下一次还在', (tester) async {
    final model = await _model();
    model.ws.addTask({'title': '组会', 'bucket': Bucket.calendar, 'start': '2026-12-24T15:00', 'end': '2026-12-24T16:00'});
    await _open(tester, model, size: const Size(420, 1600));
    await tester.tap(find.byKey(const Key('nav-日程')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('组会'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('不重复'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每周').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    expect(find.text('今天 15:00–16:00'), findsOneWidget);
    await tester.tap(find.byKey(const Key('done-组会')));
    await tester.pumpAndSettle();
    expect(find.text('12月31日 15:00–16:00'), findsOneWidget);
    // 点开编辑的是原来那条，不会把整个系列挪到下一次
    await tester.tap(find.text('组会'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    expect(model.ws.tasks.single.start, '2026-12-24T15:00');
  });
}
