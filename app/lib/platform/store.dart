import 'package:heart_core/heart_core.dart';

import 'store_native.dart' if (dart.library.js_interop) 'store_web.dart' as impl;

/// 打开本机的库。原生平台是应用数据目录下的 SQLite 文件；网页端没有本地库，数据在内存里、以服务器为准。
Future<CellStore> openStore() => impl.openStore();
