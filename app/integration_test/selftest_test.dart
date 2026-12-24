// 在真实设备 / 桌面上验证：打进安装包的模型能加载，且对内置的一批句子给出和 Python 版逐字段一致的结果。
// 运行：flutter test integration_test -d <设备>
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:todo_intake/engine.dart';
import 'package:todo_intake/main.dart';
import 'package:todo_intake/selftest.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('本机模型的结果和参考输出一致', (tester) async {
    final engine = await createEngine();
    final result = await runSelfTest(engine);
    // ignore: avoid_print
    print('自检：${result.total} 句，不一致 ${result.mismatches.length} 句，平均每句 ${result.msPerSentence.toStringAsFixed(2)} 毫秒（${engine.label}）');
    expect(result.mismatches, isEmpty);
    expect(result.total, greaterThan(200));
  });

  testWidgets('界面上输入一句话能看到结果', (tester) async {
    await tester.pumpWidget(IntakeApp(engine: createEngine()));
    await tester.pumpAndSettle(const Duration(seconds: 1));
    await tester.enterText(find.byKey(const Key('input')), '买牛奶，取快递，给妈妈打电话');
    await tester.tap(find.byKey(const Key('analyze')));
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.textContaining('3 件事'), findsOneWidget);
    expect(find.text('买牛奶'), findsWidgets); // 后面的卡片可能在屏幕外，列表是懒加载的
  });
}
