// 在真机 / 模拟器 / 桌面上跑：真模型、真 SQLite。
//   fvm flutter test integration_test -d <设备>
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_core/heart_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:machine_heart/app_model.dart';
import 'package:machine_heart/main.dart';
import 'package:machine_heart/platform/store.dart';
import 'package:machine_heart/selftest.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('模型在这个平台上的输出和 Python 版逐字段一致', (tester) async {
    final model = await AppModel.boot();
    for (var i = 0; i < 600 && model.engine == null && model.engineError == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(model.engineError, isNull);
    final r = await runSelfTest(model.engine!);
    // ignore: avoid_print
    print('自检：${r.total} 句，${r.mismatches.length} 句不一致，平均每句 ${r.msPerSentence.toStringAsFixed(1)} 毫秒');
    expect(r.mismatches, isEmpty);
    expect(r.total, greaterThan(200));
  });

  testWidgets('一句话 → 草稿 → 入盒，落进本机的库，重新打开还在', (tester) async {
    final model = await AppModel.boot();
    // 测试机上可能留着上一轮的数据，先清干净。
    for (final t in model.ws.tasks.toList()) {
      model.ws.deleteTask(t.id);
    }
    await tester.pumpWidget(HeartApp(model: Future.value(model)));
    await tester.pumpAndSettle();
    for (var i = 0; i < 600 && model.engine == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.enterText(find.byKey(const Key('input')), '买牛奶，取快递，给妈妈打电话');
    await tester.pump();
    await tester.tap(find.byKey(const Key('analyze')));
    for (var i = 0; i < 100 && find.byKey(const Key('status')).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('拆成了 3 件事'), findsOneWidget);
    await tester.tap(find.byKey(const Key('commit-all')));
    await tester.pumpAndSettle();
    expect(model.ws.tasks.map((t) => t.title).toSet(), {'买牛奶', '取快递', '给妈妈打电话'});
    expect(model.ws.tasks.firstWhere((t) => t.title == '给妈妈打电话').space, Spaces.family);

    // 另开一个连接读同一个库文件：数据是真的落盘了，不是只在内存里。
    final reopened = Workspace(await openStore(), node: 'check');
    expect(reopened.tasks.map((t) => t.title).toSet(), {'买牛奶', '取快递', '给妈妈打电话'});
  });

  testWidgets('在这台设备上重训：习惯不同的地方学得到，录入不受影响', (tester) async {
    final model = await AppModel.boot();
    final l = model.learner..auto = false;
    for (var i = 0; i < 600 && model.engine == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await l.forget();
    // 假想一个人：他把模型判成「资料」的都算「将来也许」。用自检的句子造出他的纠正。
    final ref = jsonDecode(await rootBundle.loadString('assets/selftest.json')) as Map<String, dynamic>;
    final items = [for (final r in ref['rows'] as List) if ((r['items'] as List).length == 1) ((r['items'] as List).single as Map).cast<String, Object?>()];
    for (final item in items) {
      final d = draftFromItem(model.ws, item);
      if (item['分区'] == Bucket.reference) d.fields['bucket'] = Bucket.someday;
      model.ws.rememberDraft(d);
    }
    final watch = Stopwatch()..start();
    final training = l.train();
    final during = await model.engine!.analyze('买牛奶，取快递');
    expect(during, hasLength(2));
    await training;
    expect(l.trainError, isNull);
    // ignore: avoid_print
    print('重训：${l.known} 句，用时 ${watch.elapsed.inMilliseconds} 毫秒，换上 ${[for (final r in l.last!.report) if (r.adopted) r.name]}');
    expect([for (final r in l.last!.report) if (r.adopted) r.name], contains('act'));
    // 没教过的一句，按他的习惯来；不用个人输出头时还是出厂的判断
    const unseen = '公司前台电话是 88886666';
    expect((await model.engine!.analyze(unseen, plain: true)).single['分区'], 'reference');
    expect((await model.engine!.analyze(unseen)).single['分区'], 'someday');
    await l.forget();
    expect((await model.engine!.analyze(unseen)).single['分区'], 'reference');
  });
}
