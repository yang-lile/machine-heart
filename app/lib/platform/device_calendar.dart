import 'package:heart_core/heart_core.dart';

import 'device_calendar_native.dart' if (dart.library.js_interop) 'device_calendar_none.dart' as impl;

/// 手机上的系统日历。只有 Android 和 iOS 有；其他平台用 .ics 文件或订阅地址。
abstract class DeviceCalendars {
  bool get supported;

  /// 能写入的日历。第一次调用会向用户要日历权限，被拒绝时抛 [CalendarDenied]。
  Future<List<({String id, String name})>> list();

  /// 在手机上新建一个本机日历，返回它的编号。
  Future<String> create(String name);

  /// 把有时间块的任务写进各自空间选定的日历：新的创建，改过的更新，做完或删掉的移除。返回动了几个事件。
  Future<int> push(Workspace ws);
}

class CalendarDenied implements Exception {
  @override
  String toString() => '没有日历权限，请在系统设置里允许';
}

DeviceCalendars createDeviceCalendars() => impl.create();
