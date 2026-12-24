import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'app_model.dart';
import 'ui/common.dart';
import 'ui/shell.dart';

// 网页端支持 `?q=一句话`：打开就分析，方便分享链接。原生平台的 Uri.base 没有查询参数，不受影响。
void main() {
  // 读资源、开数据库都要用到绑定，得先初始化；否则发布构建里会空指针。
  WidgetsFlutterBinding.ensureInitialized();
  runApp(HeartApp(model: AppModel.boot(), initialText: Uri.base.queryParameters['q']));
}

class HeartApp extends StatefulWidget {
  const HeartApp({super.key, required this.model, this.initialText});
  final Future<AppModel> model;
  final String? initialText;

  @override
  State<HeartApp> createState() => _HeartAppState();
}

class _HeartAppState extends State<HeartApp> {
  // 网页端的中文字体是用到哪些字才下载哪一块。字到了以后框架会重排正文，
  // 却不重算「固有宽度」（RenderParagraph 的 _textIntrinsicsCache），而 Chip 正是按固有宽度给标签定宽，
  // 结果标签只剩半截。这里在字体变化时换一个不存在的备用字体名，逼所有文字重新量一遍；看上去没有任何变化。
  int _fonts = 0;

  @override
  void initState() {
    super.initState();
    if (kIsWeb) PaintingBinding.instance.systemFonts.addListener(_refit);
  }

  @override
  void dispose() {
    if (kIsWeb) PaintingBinding.instance.systemFonts.removeListener(_refit);
    super.dispose();
  }

  void _refit() => setState(() => _fonts++);

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2F6F4F);
    final model = widget.model;
    final initialText = widget.initialText;
    final fallback = _fonts == 0 ? null : ['refit-$_fonts'];
    return FutureBuilder<AppModel>(
      future: model,
      builder: (context, snap) {
        final ready = snap.data;
        return MaterialApp(
          title: '机心',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.light, fontFamilyFallback: fallback),
          darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark, fontFamilyFallback: fallback),
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          // 状态放在导航器上面，弹出的面板和新开的页面才都拿得到。
          builder: (context, child) => ready == null ? child! : Scope(model: ready, child: child!),
          home: ready != null
              ? HomeShell(initialText: initialText)
              : Scaffold(
                  body: snap.hasError ? EmptyHint(icon: Icons.error_outline, text: '没能打开数据：${snap.error}') : const Center(child: CircularProgressIndicator()),
                ),
        );
      },
    );
  }
}
