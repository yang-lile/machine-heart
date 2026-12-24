import 'package:heart_core/heart_core.dart';

import 'device_calendar.dart';

DeviceCalendars create() => const _None();

class _None implements DeviceCalendars {
  const _None();
  @override
  bool get supported => false;
  @override
  Future<List<({String id, String name})>> list() async => const [];
  @override
  Future<String> create(String name) => throw UnsupportedError('这个平台没有系统日历接口');
  @override
  Future<int> push(Workspace ws) async => 0;
}
