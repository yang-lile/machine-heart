import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import 'load.dart';

void main() {
  test('模型文件和版本说明对得上，这一版有成绩单', () {
    final info = jsonDecode(File('$modelDir/model.json').readAsStringSync()) as Map<String, dynamic>;
    expect(sha256.convert(File('$modelDir/${info['file']}').readAsBytesSync()).toString(), info['sha256'], reason: '模型换了却没走 tools/release_model.py，版本号没更新');
    final card = File('../../docs/models/${info['version']}.md').readAsStringSync();
    expect(card, contains('明显变差'));
  });
}
