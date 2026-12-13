import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme.dart';

/// 保留控制器原本的六頁索引，僅在手機呈現時分組。
class CompactNavigation extends StatelessWidget {
  final int page;
  final bool urgent;
  final ValueChanged<int> selectPage;

  const CompactNavigation({
    super.key,
    required this.page,
    required this.urgent,
    required this.selectPage,
  });

  static const primary = [0, 1, 3, 5];
  static const tools = {5: '設定', 2: '感測', 4: '安全'};

  @override
  Widget build(BuildContext context) {
    final danger = context.hudColors.danger;
    return NavigationBar(
      selectedIndex: tools.containsKey(page) ? 3 : primary.indexOf(page),
      onDestinationSelected: (index) =>
          selectPage(index == 3 && urgent ? 4 : primary[index]),
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home_rounded),
          label: '首頁',
        ),
        const NavigationDestination(
          icon: Icon(Icons.map_outlined),
          selectedIcon: Icon(Icons.map_rounded),
          label: '導航',
        ),
        const NavigationDestination(
          icon: Icon(Icons.route_outlined),
          selectedIcon: Icon(Icons.route_rounded),
          label: '紀錄',
        ),
        if (urgent)
          NavigationDestination(
            icon: Badge(
              backgroundColor: danger,
              child: Icon(Icons.shield_rounded, color: danger),
            ),
            label: '警報',
          )
        else
          const NavigationDestination(
            icon: Icon(Icons.person_outline_rounded),
            selectedIcon: Icon(Icons.person_rounded),
            label: '我的',
          ),
      ],
    );
  }
}

/// 在同一層切換裝置工具，不另外堆疊路由或啟動第二份感測訂閱。
class DeviceSections extends StatelessWidget {
  final int page;
  final ValueChanged<int> selectPage;
  const DeviceSections({
    super.key,
    required this.page,
    required this.selectPage,
  });
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: scheme.surfaceContainerLow,
            ),
            child: Row(
              children: [
                for (final entry in CompactNavigation.tools.entries)
                  Expanded(
                    child: Semantics(
                      selected: entry.key == page,
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 42),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(13),
                            ),
                            backgroundColor: entry.key == page
                                ? scheme.primaryContainer
                                : null,
                            foregroundColor: entry.key == page
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                          onPressed: () => selectPage(entry.key),
                          child: Text(entry.value),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
