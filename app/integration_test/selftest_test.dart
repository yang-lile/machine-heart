// 在真机 / 模拟器 / 桌面上跑：真模型、真 SQLite。
//   fvm flutter test integration_test -d <设备>
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_core/heart_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:todo_intake/app_model.dart';
import 'package:todo_intake/main.dart';
import 'package:todo_intake/platform/store.dart';
import 'package:todo_intake/selftest.dart';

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
}
