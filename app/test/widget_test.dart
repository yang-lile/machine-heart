import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_core/heart_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todo_intake/app_model.dart';
import 'package:todo_intake/engine.dart';
import 'package:todo_intake/main.dart';

final _now = DateTime(2026, 12, 24, 10);

/// 假模型：按逗号切开，每段按写死的表返回条目。界面测试不关心模型准不准。
class _FakeEngine implements IntakeEngine {
  @override
  String get label => '测试用';

  static const _known = <String, Map<String, Object>>{
    '明天下午三点跟张总过预算': {'意图': 'add', '标题': '跟张总过预算', '时间': '2026-12-25T15:00', '预估分钟': 60, '领域': 'work', '情境': '无', '重要度': 'normal', '分区': 'calendar', '置信度': 0.95},
    '买牛奶': {'意图': 'add', '标题': '买牛奶', '领域': 'life', '情境': '外出', '重要度': 'normal', '分区': 'next', '置信度': 0.9},
    '给妈妈打电话': {'意图': 'add', '标题': '给妈妈打电话', '领域': 'life', '情境': '电话', '重要度': 'normal', '分区': 'next', '置信度': 0.9},
    '筹备年会': {'意图': 'add', '标题': '筹备年会', '领域': 'work', '分区': 'project', '置信度': 0.9},
    '含糊的一句': {'意图': 'add', '标题': '含糊的一句', '领域': 'life', '分区': 'next', '置信度': 0.3},
    '牛奶买好了': {'意图': 'done', '标题': '牛奶买', '置信度': 0.9},
  };

  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now}) async => [
    for (final piece in text.split('，')) {'原话': piece, ...?_known[piece]},
  ];
}

Future<AppModel> _model({http.Client? client, Map<String, Object> prefs = const {}, bool engine = true}) async {
  SharedPreferences.setMockInitialValues(prefs);
  return AppModel(
    ws: Workspace(MemoryCellStore(), node: 'test', now: () => _now),
    prefs: await SharedPreferences.getInstance(),
    engine: engine ? Future.value(_FakeEngine()) : null,
    client: client,
    autoSync: false,
  );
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

  testWidgets('设置里填服务器：推上去、拉下来，口令不对时报错', (tester) async {
    final hub = MemoryHub();
    final other = Workspace(MemoryCellStore(), node: 'other', now: () => _now)..addTask({'title': '别的设备上的事', 'bucket': Bucket.next});
    await syncOnce(other, (r) async => serveSync(hub, r));
    final client = MockClient((request) async {
      expect(request.url.toString(), 'http://example.test:8080/api/sync');
      if (request.headers['authorization'] != 'Bearer s3cret') return http.Response('{}', 401);
      return http.Response.bytes(utf8.encode(jsonEncode(serveSync(hub, jsonDecode(request.body)))), 200);
    });
    final model = await _model(client: client);
    model.ws.addTask({'title': '这台设备上的事', 'bucket': Bucket.next});
    await _open(tester, model);
    await tester.tap(find.byKey(const Key('nav-设置')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('server-url')), 'example.test:8080/');
    await tester.enterText(find.byKey(const Key('server-token')), 'wrong');
    await tester.tap(find.byKey(const Key('sync-save')));
    await tester.pumpAndSettle();
    expect(find.text('同步失败：口令不对'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('server-token')), 's3cret');
    await tester.tap(find.byKey(const Key('sync-save')));
    await tester.pumpAndSettle();
    expect(model.syncState, SyncState.idle);
    expect(model.ws.tasks.map((t) => t.title).toSet(), {'这台设备上的事', '别的设备上的事'});
    await syncOnce(other, (r) async => serveSync(hub, r));
    expect(other.tasks.map((t) => t.title).toSet(), {'这台设备上的事', '别的设备上的事'});
    expect(model.feedUrl(space: Spaces.work), 'http://example.test:8080/api/calendar.ics?space=work&token=s3cret');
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
}
