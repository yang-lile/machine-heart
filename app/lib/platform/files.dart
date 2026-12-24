import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';

const _ics = XTypeGroup(label: '日历文件', extensions: ['ics'], mimeTypes: ['text/calendar'], uniformTypeIdentifiers: ['com.apple.ical.ics', 'public.calendar-event']);

bool get _desktop =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.linux);

/// 把一份 .ics 交给用户：桌面弹保存对话框，手机走系统分享（可以直接选日历应用打开），网页是下载。
/// 返回一句结果；用户取消返回 null。
Future<String?> saveIcs(String content, {String name = 'machine-heart.ics'}) async {
  final file = XFile.fromData(Uint8List.fromList(utf8.encode(content)), mimeType: 'text/calendar', name: name);
  if (_desktop) {
    final where = await getSaveLocation(suggestedName: name, acceptedTypeGroups: const [_ics]);
    if (where == null) return null;
    await file.saveTo(where.path);
    return '已保存到 ${where.path}';
  }
  final result = await SharePlus.instance.share(ShareParams(files: [file], fileNameOverrides: [name]));
  return result.status == ShareResultStatus.dismissed ? null : '已导出 $name';
}

/// 让用户选一份 .ics，返回内容；取消返回 null。
Future<String?> pickIcs() async {
  // Android 上很多文件管理器不认 text/calendar，过滤后会一个都选不了，所以那里不过滤。
  final groups = !kIsWeb && defaultTargetPlatform == TargetPlatform.android ? const <XTypeGroup>[] : const [_ics];
  final file = await openFile(acceptedTypeGroups: groups);
  if (file == null) return null;
  return utf8.decode(await file.readAsBytes(), allowMalformed: true);
}
