import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:heart_core/heart_core.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'engine.dart';
import 'platform/device_calendar.dart';
import 'platform/store.dart';

/// 编译时指定的服务器地址。网页端不指定时用页面自己的来源（同一台服务器既发网页也提供接口）。
const _fixedApi = String.fromEnvironment('INTAKE_API');

enum SyncState { off, idle, syncing, failed }

/// 应用的全部状态：库、模型、当前看的空间、同步。界面只读它、调它的方法。
class AppModel extends ChangeNotifier {
  AppModel({required this.ws, required SharedPreferences prefs, Future<IntakeEngine>? engine, http.Client? client, DeviceCalendars? calendars, this.autoSync = true})
    : _prefs = prefs,
      _client = client ?? http.Client(),
      calendars = calendars ?? createDeviceCalendars() {
    _space = prefs.getString('space');
    if (_space != null && ws.space(_space) == null) _space = null;
    ws.addListener(_onChange);
    engine?.then(
      (e) {
        this.engine = e;
        notifyListeners();
      },
      onError: (Object e) {
        engineError = e;
        notifyListeners();
      },
    );
    if (syncOn) {
      syncState = SyncState.idle;
      if (autoSync) {
        _timer = Timer.periodic(const Duration(seconds: 20), (_) => sync());
        unawaited(sync());
      }
    }
  }

  /// 启动：打开本机的库，读设置。模型在后台加载，不挡界面。
  static Future<AppModel> boot({Future<IntakeEngine>? engine}) async {
    final prefs = await SharedPreferences.getInstance();
    var node = prefs.getString('node');
    if (node == null) {
      // 设备号只要各设备不同就行，用首次启动的时刻加一点随机。
      node = (DateTime.now().microsecondsSinceEpoch ^ identityHashCode(prefs)).toRadixString(36);
      await prefs.setString('node', node);
    }
    return AppModel(ws: Workspace(await openStore(), node: node), prefs: prefs, engine: engine ?? createEngine());
  }

  final Workspace ws;
  final SharedPreferences _prefs;
  final http.Client _client;
  final DeviceCalendars calendars;

  /// 关掉后只在手动调用 [sync] 时同步。测试用。
  final bool autoSync;

  IntakeEngine? engine;
  Object? engineError;

  // ── 当前看的空间 ──

  String? _space;

  /// null 是「全部」。
  String? get space => _space;
  set space(String? id) {
    _space = id;
    id == null ? _prefs.remove('space') : _prefs.setString('space', id);
    notifyListeners();
  }

  // ── 同步 ──

  /// 网页端的数据只在服务器上，地址固定是页面的来源，不能改。
  bool get serverFixed => kIsWeb || _fixedApi.isNotEmpty;
  String get serverUrl {
    if (_fixedApi.isNotEmpty) return _fixedApi;
    if (kIsWeb) return Uri.base.origin;
    return _prefs.getString('server') ?? '';
  }

  String get token => _prefs.getString('token') ?? '';
  bool get syncOn => serverUrl.isNotEmpty;

  SyncState syncState = SyncState.off;
  String? syncError;
  DateTime? lastSync;
  Timer? _timer, _debounce;
  Future<void>? _running;
  bool _again = false;

  /// 订阅地址：填进日历软件的「按网址订阅」里。[space] 传 null 是全部空间。
  String feedUrl({String? space}) {
    final query = {'space': ?space, if (token.isNotEmpty) 'token': token};
    return Uri.parse('$serverUrl/api/calendar.ics').replace(queryParameters: query.isEmpty ? null : query).toString();
  }

  /// 改服务器地址或口令。换了地址会把本机数据重新全量推一遍。
  Future<void> configureSync(String url, String token) async {
    url = url.trim().replaceFirst(RegExp(r'/+$'), '');
    if (url.isNotEmpty && !url.contains('://')) url = 'http://$url';
    final moved = url != serverUrl;
    if (!serverFixed) await _prefs.setString('server', url);
    await _prefs.setString('token', token.trim());
    if (moved) resetSync(ws);
    _timer?.cancel();
    _timer = null;
    syncError = null;
    if (!syncOn) {
      syncState = SyncState.off;
      notifyListeners();
      return;
    }
    if (autoSync) _timer = Timer.periodic(const Duration(seconds: 20), (_) => sync());
    await sync();
  }

  void _onChange() {
    notifyListeners();
    if (!syncOn || !autoSync) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 800), sync);
  }

  Future<Map<String, Object?>> _post(Map<String, Object?> request) async {
    final res = await _client
        .post(
          Uri.parse('$serverUrl/api/sync'),
          headers: {'content-type': 'application/json', if (token.isNotEmpty) 'authorization': 'Bearer $token'},
          body: jsonEncode(request),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode == 401) throw const FormatException('口令不对');
    if (res.statusCode != 200) throw FormatException('服务器返回 ${res.statusCode}');
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, Object?>;
  }

  /// 同步一轮。正在同步时再调用，会等这一轮结束后再补一轮，不会并发。
  Future<void> sync() {
    if (!syncOn) return Future.value();
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = _syncLoop().whenComplete(() => _running = null);
  }

  Future<void> _syncLoop() async {
    do {
      _again = false;
      syncState = SyncState.syncing;
      notifyListeners();
      try {
        await syncOnce(ws, _post);
        syncState = SyncState.idle;
        syncError = null;
        lastSync = DateTime.now();
      } catch (e) {
        syncState = SyncState.failed;
        syncError = switch (e) {
          FormatException(:final message) => message,
          TimeoutException() => '连接超时',
          _ => '连不上服务器',
        };
        _again = false;
      }
      notifyListeners();
    } while (_again);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _debounce?.cancel();
    ws.removeListener(_onChange);
    super.dispose();
  }
}
