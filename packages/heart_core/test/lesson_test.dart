import 'package:heart_core/heart_core.dart';
import 'package:test/test.dart';

final _now = DateTime(2026, 12, 24, 10);
Workspace _ws(String node) => Workspace(MemoryCellStore(), node: node, now: () => _now);

Map<String, Object?> _item(String text, {String bucket = 'next', int estimate = 30, String context = '无', String domain = 'work', double sure = 0.9, String? when}) => {
  '原话': text,
  '意图': 'add',
  '标题': text,
  '时间': ?when,
  '情境': context,
  '预估分钟': estimate,
  '领域': domain,
  '重要度': 'normal',
  '分区': bucket,
  '置信度': sure,
};

void main() {
  test('改过的草稿记成经验；同样的错再犯时改过来，没犯就不动', () {
    final ws = _ws('a');
    final d = draftFromItem(ws, _item('给小周发合同', bucket: 'next', estimate: 30, context: '电脑'));
    d.fields.addAll({'bucket': Bucket.someday, 'estimate': 10});
    ws.rememberDraft(d);
    final l = ws.lessons.single;
    expect(l.corrected, isTrue);
    expect((l.bucket, l.fields['wasBucket'], l.estimate, l.context), ('someday', 'next', 10, '电脑'));

    final (again, changed) = applyLesson(_item('把合同发给小周', bucket: 'next', estimate: 30, context: '电脑', sure: 0.5), l);
    expect((again['分区'], again['预估分钟'], again['情境']), ('someday', 10, '电脑'));
    expect(changed, ['盒子', '时长']);
    expect(again['置信度'], 1.0, reason: '有以前的决定撑腰，不该再落进收集箱');
    expect((again['依据'] as List).last, contains('盒子、时长'));

    // 句子很像，但模型这次的判断不一样，说明不是同一种情况
    final (other, none) = applyLesson(_item('等小周发合同', bucket: 'waiting', estimate: 10), l);
    expect(other['分区'], 'waiting');
    expect(none, isEmpty);
    // 意图不同的不套用
    expect(applyLesson({'原话': '合同发给小周了', '意图': 'done', '标题': '合同'}, l).$2, isEmpty);
  });

  test('没说时间的事不会被改进日程；标题只在同一句话时沿用', () {
    final ws = _ws('a');
    final d = draftFromItem(ws, _item('牙医洗牙', when: '2026-12-26'));
    d.fields.addAll({'bucket': Bucket.calendar, 'title': '洗牙'});
    ws.rememberDraft(d);
    final l = ws.lessons.single;
    expect(applyLesson(_item('去洗牙'), l).$1['分区'], 'next');
    expect(applyLesson(_item('去洗牙', when: '2026-12-30'), l).$1['分区'], 'calendar');
    expect(applyLesson(_item('去洗牙'), l).$1['标题'], '去洗牙');
    expect(applyLesson(_item('牙医洗牙。'), l).$1['标题'], '洗牙');
  });

  test('没改过的也记，但不算纠正；留在收集箱的不算表态', () {
    final ws = _ws('a');
    ws.rememberDraft(draftFromItem(ws, _item('买牛奶')));
    expect(ws.lessons.single.corrected, isFalse);
    final d = draftFromItem(ws, _item('那个东西', sure: 0.4))..fields['bucket'] = Bucket.inbox;
    ws.rememberDraft(d);
    expect(ws.lessonFor('那个东西')!.bucket, isNull);
    // 之后从收集箱分出去，才算
    final id = ws.addTask(d.fields);
    ws.rememberEdit(ws.task(id)!, {'bucket': Bucket.reference});
    expect(ws.lessonFor('那个东西')!.bucket, Bucket.reference);
    // 从「下一步」挪到「等待」是事情有了进展，不是纠正
    final milk = ws.addTask({'title': '买牛奶', 'raw': '买牛奶', 'bucket': Bucket.next});
    ws.rememberEdit(ws.task(milk)!, {'bucket': Bucket.waiting});
    expect(ws.lessonFor('买牛奶')!.bucket, Bucket.next);
  });

  test('改成项目时，只算改了盒子：项目没有情境、时长，不当成清掉了', () {
    final ws = _ws('a');
    final item = _item('办年会', context: '外出');
    ws.rememberDraft(draftFromItem(ws, {...item, '分区': 'project'}, original: item));
    final l = ws.lessons.single;
    expect((l.bucket, l.context, l.estimate, l.importance), ('project', null, null, null));
    expect(applyLesson(item, l).$2, ['盒子']);
  });

  test('同一句话只有一条，后一次覆盖前一次；跟着同步走；能全部忘掉', () async {
    final hub = MemoryHub(), a = _ws('a'), b = _ws('b');
    final id = a.addSpace('副业');
    a.teach('给小店上架新杯子', space: Spaces.personal);
    a.teach('给小店上架新杯子！', space: id);
    a.rememberCuts('买牛奶取快递', [0, 3], was: [0]);
    expect(a.lessons.single.space, id);
    await syncOnce(a, (r) async => serveSync(hub, r));
    await syncOnce(b, (r) async => serveSync(hub, r));
    expect(b.lessons.single.space, id);
    expect(b.cutLessons.single.starts, [0, 3]);
    expect(b.cutLessons.single.corrected, isTrue);
    b.forgetLessons();
    expect([...b.lessons, ...b.cutLessons], isEmpty);
    b.teach('给小店上架新杯子', space: id);
    expect(b.lessons, hasLength(1), reason: '忘掉以后还能重新教');
  });

  test('换算成训练标签', () {
    final ws = _ws('a');
    Map<String, int> labels(String text, Map<String, Object?> change, {String? intent}) {
      final d = draftFromItem(ws, _item(text, estimate: 2));
      d.fields.addAll(change);
      ws.rememberDraft(d);
      return lessonLabels(
        ws.lessonFor(text)!,
        intents: const ['add', 'done', 'cancel', 'reschedule', 'query', 'mark'],
        contexts: const ['无', '电脑', '电话', '外出', '家里'],
        estimates: const [2, 10, 30, 60, 120, 240],
        importances: const ['low', 'normal', 'high'],
      );
    }

    expect(labels('甲甲', {'context': '电话', 'space': Spaces.family}), {'intent': 0, 'act': 0, 'single': 1, 'mine': 1, 'spec': 0, 'est': 0, 'two': 1, 'ctx': 2, 'imp': 1, 'domain': 1});
    expect(labels('乙乙', {'bucket': Bucket.reference}), {'intent': 0, 'act': 1});
    expect(labels('丙丙', {'bucket': Bucket.waiting, 'estimate': 10})['mine'], 0);
    expect(labels('丁丁', {'bucket': Bucket.inbox}), {'intent': 0});
  });
}
