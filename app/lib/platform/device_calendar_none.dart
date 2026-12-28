import 'package:heart_core/heart_core.dart';

import 'device_calendar.dart';

DeviceCalendars create() => _None();

class _None implements DeviceCalendars {
  @override
  bool get supported => false;

  @override
  Future<bool> granted() async => false;

  @override
  Future<List<({String id, String name})>> list() async => const [];

  @override
  Future<String> create(String name) => throw UnsupportedError('这个平台没有系统日历');

  @override
  Future<CalendarChanges> sync(Workspace ws) async => (pushed: 0, pulled: 0);
}
