import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:heart_core/heart_core.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'engine.dart';
import 'learning.dart';
import 'platform/device_calendar.dart';
import 'platform/reload.dart';
import 'platform/store.dart';

/// 编译时指定的服务器地址。网页端不指定时用页面自己的来源（同一台服务器既发网页也提供接口）。
const _fixedApi = String.fromEnvironment('INTAKE_API');

enum SyncState { off, idle, syncing, failed }

/// 应用的全部状态：库、模型、当前看的空间、同步。界面只读它、调它的方法。
class AppModel extends ChangeNotifier {
  AppModel({required this.ws, required SharedPreferences prefs, Future<IntakeEngine>? engine, http.Client? client, DeviceCalendars? calendars, this.autoSync = true, this.accountRequired = kIsWeb})
    : _prefs = prefs,
      _client = client ?? http.Client(),
      calendars = calendars ?? createDeviceCalendars(),
      learner = Learner(ws, background: autoSync) {
    learner.addListener(notifyListeners);
    _space = prefs.getString('space');
    if (_space != null && ws.space(_space) == null) _space = null;
    ws.addListener(_onChange);
    engine?.then(
      (e) async {
        await learner.attach(e);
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
  final Learner learner;

  /// 不登录就不能用。网页端是这样：它的数据只在服务器上。
  final bool accountRequired;
  bool get mustSignIn => accountRequired && !signedIn;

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

  /// 登录的用户名；没登录时是上次用过的，方便重新登录。
  String get account => _prefs.getString('account') ?? '';
  bool get signedIn => token.isNotEmpty;
  bool get syncOn => serverUrl.isNotEmpty && signedIn;

  SyncState syncState = SyncState.off;
  String? syncError;
  DateTime? lastSync;
  Timer? _timer, _debounce;
  Future<void>? _running;
  bool _again = false;

  /// 订阅地址：填进日历软件的「按网址订阅」里。[space] 传 null 是全部空间。
  /// 里面带的是只能读日程的订阅密钥，不是登录令牌。
  String feedUrl({String? space}) =>
      Uri.parse('$serverUrl/api/calendar.ics').replace(queryParameters: {'key': _prefs.getString('feed') ?? '', 'space': ?space}).toString();

  static String _normalize(String url) {
    url = url.trim().replaceFirst(RegExp(r'/+$'), '');
    return url.isNotEmpty && !url.contains('://') ? 'http://$url' : url;
  }

  Future<(int, Map<String, Object?>)> _call(String base, String path, Map<String, Object?> body, {String? bearer}) async {
    final res = await _client
        .post(Uri.parse('$base/api/$path'), headers: {'content-type': 'application/json', if (bearer != null) 'authorization': 'Bearer $bearer'}, body: jsonEncode(body))
        .timeout(const Duration(seconds: 20));
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(res.bodyBytes));
    } on FormatException {
      decoded = null;
    }
    return (res.statusCode, decoded is Map<String, Object?> ? decoded : const <String, Object?>{});
  }

  static String _reason(Object e) => switch (e) {
    FormatException(:final message) => message,
    TimeoutException() => '连接超时',
    _ => '连不上服务器',
  };

  Future<void> _signedIn(String url, Map<String, Object?> reply) async {
    if (!serverFixed) await _prefs.setString('server', url);
    await _prefs.setString('token', reply['token'] as String);
    await _prefs.setString('account', reply['name'] as String);
    await _prefs.setString('feed', reply['feed'] as String);
  }

  /// 登录，[register] 为真时是注册。成功返回 null，否则返回可以直接给用户看的原因。
  ///
  /// 登录后这台设备上已有的内容会并入这个账号（全量推一遍，再把账号里的拉下来）。
  Future<String?> signIn({required String url, required String name, required String password, bool register = false, String invite = ''}) async {
    url = serverFixed ? serverUrl : _normalize(url);
    if (url.isEmpty) return '先填服务器地址';
    if (name.trim().isEmpty || password.isEmpty) return '用户名和密码都要填';
    try {
      final (status, reply) = await _call(url, register ? 'register' : 'login', {
        'name': name.trim(),
        'password': password,
        'device': defaultTargetPlatform.name,
        if (register && invite.trim().isNotEmpty) 'invite': invite.trim(),
      });
      if (status != 200 || reply['token'] is! String) return reply['error'] as String? ?? '服务器返回 $status';
      await _signedIn(url, reply);
    } catch (e) {
      return _reason(e);
    }
    resetSync(ws);
    syncError = null;
    syncState = SyncState.idle;
    _timer?.cancel();
    if (autoSync) _timer = Timer.periodic(const Duration(seconds: 20), (_) => sync());
    notifyListeners();
    await sync();
    return null;
  }

  /// 改密码。其他设备会被退出，订阅地址也会换。成功返回 null。
  Future<String?> changePassword(String oldPassword, String newPassword) async {
    try {
      final (status, reply) = await _call(serverUrl, 'password', {'name': account, 'password': oldPassword, 'new': newPassword, 'device': defaultTargetPlatform.name});
      if (status != 200 || reply['token'] is! String) return reply['error'] as String? ?? '服务器返回 $status';
      await _signedIn(serverUrl, reply);
      notifyListeners();
      return null;
    } catch (e) {
      return _reason(e);
    }
  }

  void _stopSync({String? error}) {
    _timer?.cancel();
    _debounce?.cancel();
    _timer = null;
    _prefs.remove('token');
    _prefs.remove('feed');
    syncState = error == null ? SyncState.off : SyncState.failed;
    syncError = error;
  }

  /// 退出这台设备。原生平台本机的数据留着；网页端数据只在内存里，重新加载页面清掉。
  Future<void> signOut() async {
    final old = token;
    try {
      await _call(serverUrl, 'logout', const {}, bearer: old).timeout(const Duration(seconds: 5));
    } catch (_) {
      // 连不上也照样退出：本机的令牌删掉就不会再同步了。
    }
    _stopSync();
    notifyListeners();
    if (kIsWeb) reloadPage();
  }

  // ── 系统日历 ──

  Timer? _calendarTimer;
  bool _calendarBusy = false;
  String? calendarError;

  /// 和系统日历双向同步一次。
  Future<CalendarChanges> syncCalendars() async {
    if (_calendarBusy) return (pushed: 0, pulled: 0);
    _calendarBusy = true;
    try {
      final r = await calendars.sync(ws);
      calendarError = null;
      return r;
    } catch (e) {
      calendarError = '$e';
      rethrow;
    } finally {
      _calendarBusy = false;
      notifyListeners();
    }
  }

  /// 有权限、也选过日历时，过一会儿自动同步。应用回到前台、或者数据变了之后调用。
  void syncCalendarsSoon() {
    if (!autoSync || !calendars.supported || _calendarBusy || ws.calendarLinks.isEmpty) return;
    _calendarTimer?.cancel();
    _calendarTimer = Timer(const Duration(seconds: 3), () async {
      try {
        if (await calendars.granted()) await syncCalendars();
      } catch (_) {
        // 原因记在 calendarError，设置页里看得到。
      }
    });
  }

  void _onChange() {
    notifyListeners();
    syncCalendarsSoon();
    if (!syncOn || !autoSync) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 800), sync);
  }

  Future<Map<String, Object?>> _post(Map<String, Object?> request) async {
    final (status, reply) = await _call(serverUrl, 'sync', request, bearer: token);
    if (status == 401) throw const _SignedOut();
    if (status != 200) throw FormatException(reply['error'] as String? ?? '服务器返回 $status');
    return reply;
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
        if (e is _SignedOut) {
          // 在别处改了密码，或者服务器换了库：令牌作废，回到登录。
          _stopSync(error: '登录已失效，请重新登录');
        } else {
          syncState = SyncState.failed;
          syncError = _reason(e);
        }
        _again = false;
      }
      notifyListeners();
    } while (_again);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _debounce?.cancel();
    _calendarTimer?.cancel();
    ws.removeListener(_onChange);
    learner.dispose();
    super.dispose();
  }
}

class _SignedOut implements Exception {
  const _SignedOut();
}
