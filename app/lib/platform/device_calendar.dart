import 'package:heart_core/heart_core.dart';

import 'device_calendar_native.dart' if (dart.library.js_interop) 'device_calendar_none.dart' as impl;

/// 一次同步动了多少：写进日历的、从日历收回来的。
typedef CalendarChanges = ({int pushed, int pulled});

/// 手机上的系统日历。只有 Android 和 iOS 有；其他平台用 CalDAV、.ics 文件或订阅地址。
///
/// 每个空间对应哪个日历只记在本机：日历编号是每台手机各自的，同步过去没有意义。
abstract class DeviceCalendars {
  bool get supported;

  /// 有没有拿到权限。不会弹窗，后台自动同步前用它判断。
  Future<bool> granted();

  /// 能写入的日历。第一次调用会向用户要日历权限，被拒绝时抛 [CalendarDenied]。
  Future<List<({String id, String name})>> list();

  /// 在手机上新建一个日历，返回它的编号。
  Future<String> create(String name);

  /// 双向同步：有时间块的任务写进各自空间选定的日历，日历里改过、删掉、新建的收回来。
  /// 两边都改了的，以任务为准。
  Future<CalendarChanges> sync(Workspace ws);
}

const _mapKey = 'devcal.spaces';

/// 空间写进哪个系统日历。[adopt] 是要不要把那个日历里原有的、以后在那里新建的日程也收进来。
typedef CalendarLink = ({String calendar, bool adopt});

extension CalendarLinks on Workspace {
  Map<String, CalendarLink> get calendarLinks => {
    for (final e in readMetaMap(_mapKey).entries)
      if (space(e.key) != null && e.value is List) e.key: (calendar: (e.value as List)[0] as String, adopt: (e.value as List)[1] as bool),
  };

  void linkCalendar(String space, CalendarLink? link) {
    final all = readMetaMap(_mapKey);
    link == null ? all.remove(space) : all[space] = [link.calendar, link.adopt];
    writeMetaMap(_mapKey, all);
  }
}

class CalendarDenied implements Exception {
  @override
  String toString() => '没有日历权限，请在系统设置里允许';
}

DeviceCalendars createDeviceCalendars() => impl.create();
