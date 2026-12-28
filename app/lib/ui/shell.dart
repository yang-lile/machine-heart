import 'package:material_ui/material_ui.dart';

import '../app_model.dart';
import 'agenda_page.dart';
import 'board_page.dart';
import 'capture_page.dart';
import 'account_form.dart';
import 'common.dart';
import 'projects_page.dart';
import 'settings_page.dart';

const _destinations = [
  ('录入', Icons.edit_note_outlined, Icons.edit_note),
  ('看板', Icons.view_kanban_outlined, Icons.view_kanban),
  ('项目', Icons.folder_outlined, Icons.folder),
  ('日程', Icons.event_outlined, Icons.event),
  ('设置', Icons.settings_outlined, Icons.settings),
];

/// 外壳：窄屏底部导航栏，宽屏左侧导航栏；顶上是空间筛选和同步状态。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.initialText});
  final String? initialText;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late final _lifecycle = AppLifecycleListener(onResume: _catchUp);

  @override
  void initState() {
    super.initState();
    _lifecycle; // 开始监听
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _catchUp() : null);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  // 刚打开、或者从别的应用切回来：可能在系统日历或别的设备上改过东西。
  void _catchUp() {
    final model = Scope.read(context);
    if (model.syncOn && model.autoSync) model.sync();
    model.syncCalendarsSoon();
  }

  var _index = 0;

  @override
  Widget build(BuildContext context) {
    final model = Scope.of(context), scheme = Theme.of(context).colorScheme;
    if (model.mustSignIn) return const SignInPage();
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final (IconData syncIcon, Color syncColor, String syncTip) = switch (model.syncState) {
      SyncState.off => (Icons.cloud_off_outlined, scheme.outline, '没有开同步'),
      SyncState.syncing => (Icons.cloud_sync_outlined, scheme.primary, '同步中'),
      SyncState.failed => (Icons.cloud_off, scheme.error, '同步失败：${model.syncError}'),
      SyncState.idle => (Icons.cloud_done_outlined, scheme.primary, '已同步'),
    };
    final page = IndexedStack(
      index: _index,
      children: [CapturePage(initialText: widget.initialText), const BoardPage(), const ProjectsPage(), const AgendaPage(), const SettingsPage()],
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(_index == 0 ? '机心' : _destinations[_index].$1),
        actions: [
          IconButton(
            key: const Key('sync-button'),
            tooltip: syncTip,
            icon: Icon(syncIcon, color: syncColor),
            onPressed: () => model.syncOn ? model.sync() : setState(() => _index = 4),
          ),
          const SizedBox(width: 4),
        ],
        bottom: _index == 4
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(key: const Key('filter-all'), label: const Text('全部'), selected: model.space == null, showCheckmark: false, onSelected: (_) => model.space = null),
                      ),
                      for (final s in model.ws.spaces)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            key: Key('filter-${s.id}'),
                            avatar: Icon(Icons.circle, size: 12, color: spaceColor(context, s)),
                            label: Text(s.name),
                            selected: model.space == s.id,
                            showCheckmark: false,
                            onSelected: (_) => model.space = s.id,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
      ),
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _index,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (i) => setState(() => _index = i),
                  destinations: [for (final (label, icon, selected) in _destinations) NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: Text(label))],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: page),
              ],
            )
          : page,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              destinations: [for (final (label, icon, selected) in _destinations) NavigationDestination(key: Key('nav-$label'), icon: Icon(icon), selectedIcon: Icon(selected), label: label)],
            ),
    );
  }
}
