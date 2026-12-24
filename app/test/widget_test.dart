import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:todo_intake/engine.dart';
import 'package:todo_intake/main.dart';

class _FakeEngine implements IntakeEngine {
  @override
  String get label => '假引擎';

  @override
  Future<List<Map<String, Object>>> analyze(String text, {DateTime? now}) async {
    if (text.contains('出错')) throw Exception('坏了');
    return [
      {'原话': '买牛奶', '意图': 'add', '标题': '买牛奶', '情境': '外出', '预估分钟': 30, '分区': 'next', '依据': ['① 可行动', '⑤ 没有特定时间 → 执行清单'], '置信度': 0.96},
      {'原话': '周会改到明天', '意图': 'reschedule', '标题': '周会', '新时间': '2026-12-25T10:00', '置信度': 0.5, '提示': '把握不大，建议交给大模型或留在收集箱'},
    ];
  }
}

void main() {
  testWidgets('输入一句话，展示拆出来的条目', (tester) async {
    await tester.pumpWidget(IntakeApp(engine: Future.value(_FakeEngine())));
    expect(find.text('正在加载模型…'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('假引擎'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('input')), '买牛奶，周会改到明天');
    await tester.tap(find.byKey(const Key('analyze')));
    await tester.pumpAndSettle();

    expect(find.textContaining('2 件事'), findsOneWidget);
    expect(find.text('新增 → 执行清单'), findsOneWidget);
    expect(find.text('改期'), findsOneWidget);
    expect(find.text('2026-12-25 10:00'), findsOneWidget);
    expect(find.text('把握不大，建议交给大模型或留在收集箱'), findsOneWidget);
    expect(find.text('① 可行动；⑤ 没有特定时间 → 执行清单'), findsOneWidget);
  });

  testWidgets('分析出错时把原因告诉用户', (tester) async {
    await tester.pumpWidget(IntakeApp(engine: Future.value(_FakeEngine())));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('input')), '这句会出错');
    await tester.tap(find.byKey(const Key('analyze')));
    await tester.pumpAndSettle();
    expect(find.textContaining('分析失败'), findsOneWidget);
  });

  testWidgets('模型加载失败时显示原因', (tester) async {
    final loading = Completer<IntakeEngine>();
    await tester.pumpWidget(IntakeApp(engine: loading.future));
    loading.completeError('找不到模型文件');
    await tester.pumpAndSettle();
    expect(find.textContaining('找不到模型文件'), findsOneWidget);
  });
}
