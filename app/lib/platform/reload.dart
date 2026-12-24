import 'reload_none.dart' if (dart.library.js_interop) 'reload_web.dart' as impl;

/// 网页端：重新加载页面，把内存里上一个账号的数据清干净。原生平台什么都不做。
void reloadPage() => impl.reloadPage();
