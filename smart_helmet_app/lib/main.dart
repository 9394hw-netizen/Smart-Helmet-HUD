import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/constants/ble_constants.dart';
import 'widgets/compact_navigation.dart';
import 'core/theme/app_theme.dart';
import 'features/dashboard/dashboard_page.dart';
import 'features/navigation/navigation_page.dart';
import 'features/preflight/preflight_page.dart';
import 'features/rides/rides_page.dart';
import 'features/riding/focus_riding_page.dart';
import 'features/safety/safety_page.dart';
import 'features/sensors/sensors_page.dart';
import 'features/settings/settings_page.dart';
import 'features/settings/system_diagnostics_page.dart';
import 'features/sync/device_sync_page.dart';
import 'models/helmet_telemetry.dart';
import 'providers/cross_device_sync_provider.dart';
import 'providers/helmet_app_provider.dart';
import 'providers/map_provider.dart';
import 'providers/remote_update_provider.dart';
import 'providers/routing_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: SmartHelmetHudApp()));
}

class SmartHelmetHudApp extends ConsumerWidget {
  const SmartHelmetHudApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(
      helmetAppProvider.select((s) => s.settings.themeMode),
    );

    return MaterialApp(
      title: '智慧安全帽 HUD',
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      home: const _MainShell(),
    );
  }
}

class _MainShell extends ConsumerStatefulWidget {
  const _MainShell();

  @override
  ConsumerState<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<_MainShell>
    with WidgetsBindingObserver {
  int _index = 0;
  DateTime? _lastBackPressedAt;
  bool _shortcutsDialogOpen = false;
  final _focusSearchSignal = ValueNotifier<int>(0);
  final _recenterSignal = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 根頁面只建立連動控制器，不因同步開關變化重建整個頁面。
    ref.read(crossDeviceSyncProvider);
  }

  @override
  void dispose() {
    _focusSearchSignal.dispose();
    _recenterSignal.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _selectTab(int nextIndex) {
    if (_index == nextIndex) return;
    if (_index == 1) ref.read(routingProvider.notifier).clearSearch();
    setState(() {
      _index = nextIndex;
    });
    ref.read(helmetAppProvider.notifier).setSelectedTab(nextIndex);
  }

  void _openFocusMode() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const FocusRidingPage()),
    );
  }

  void _openPreflight() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreflightPage(
          onOpenSettings: () => _selectTab(5),
          onOpenSafety: () => _selectTab(4),
        ),
      ),
    );
  }

  void _openDiagnostics() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SystemDiagnosticsPage()),
    );
  }

  void _openDeviceSync() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const DeviceSyncPage()));
  }

  void _toggleThemeMode() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    unawaited(
      ref
          .read(helmetAppProvider.notifier)
          .setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark),
    );
  }

  void _toggleRideRecording() {
    final app = ref.read(helmetAppProvider);
    if (app.savingRide) return;
    final ctrl = ref.read(helmetAppProvider.notifier);
    if (app.activeRide != null) {
      unawaited(ctrl.stopAndSaveRideRecording());
    } else {
      ctrl.startRideRecording();
    }
  }

  Future<void> _showShortcutsDialog(BuildContext context) async {
    if (_shortcutsDialogOpen || !mounted) return;
    _shortcutsDialogOpen = true;
    const items = <(String, String)>[
      ('⌘1 ~ ⌘6', '切換儀表／導航／感測／紀錄／安全／設定'),
      ('⌘,', '開啟裝置與系統設定'),
      ('⌘F', '聚焦地圖搜尋列'),
      ('⌘L', '定位到目前位置'),
      ('⌘M', '切換地圖引擎（Google / Apple / OpenStreetMap）'),
      ('⌘R', '開始記錄或儲存目前騎乘'),
      ('⌘B', '搜尋並自動連線安全帽'),
      ('⌘D', '切換淺色／深色外觀'),
      ('⇧⌘F', '開啟全螢幕專注騎乘 HUD'),
      ('⇧⌘D', '開啟系統效能與診斷'),
      ('⇧⌘S', '開啟跨裝置連動中心（iOS / Android / macOS）'),
      ('⌘/', '顯示鍵盤快捷鍵說明'),
      ('Esc', '取消地圖搜尋與清除插針'),
    ];
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) {
          final scheme = Theme.of(dialogCtx).colorScheme;
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.keyboard_command_key_rounded, size: 20),
                SizedBox(width: 8),
                Text('macOS 鍵盤快捷鍵'),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int i = 0; i < items.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Container(
                              constraints: const BoxConstraints(minWidth: 74),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: scheme.outlineVariant,
                                ),
                              ),
                              child: Text(
                                items[i].$1,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                items[i].$2,
                                style: Theme.of(dialogCtx).textTheme.bodyMedium,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: const Text('關閉'),
              ),
            ],
          );
        },
      );
    } finally {
      _shortcutsDialogOpen = false;
    }
  }

  void _focusMapSearch() {
    if (_index != 1) {
      _selectTab(1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusSearchSignal.value++;
      });
    } else {
      _focusSearchSignal.value++;
    }
  }

  void _recenterMap() {
    if (_index != 1) {
      _selectTab(1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _recenterSignal.value++;
      });
    } else {
      _recenterSignal.value++;
    }
  }

  void _handleEscapeKey() {
    if (_index == 1) {
      FocusManager.instance.primaryFocus?.unfocus();
      ref.read(routingProvider.notifier).clearSearch();
      ref.read(mapProvider.notifier).clearPinnedPoint();
    }
  }

  /// App 進出背景時：未導航時立刻釋放定位與動態島；導航或騎乘錄製中則保留背景檢查點與同步
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref.read(helmetAppProvider.notifier).setLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(remoteUpdateProvider.notifier).checkAutomatically());
    }
  }

  /// Android 系統返回鍵與預測性返回手勢保護：
  /// 1. 非首頁分頁先返回「儀表」首頁；
  /// 2. 導航或騎乘錄製中按返回改縮至背景，避免誤殺前景保活服務；
  /// 3. 首頁待機時 2 秒內連按兩次才結束 App。
  void _handleSystemBack() {
    if (_index != 0) {
      _lastBackPressedAt = null;
      _selectTab(0);
      return;
    }

    final app = ref.read(helmetAppProvider);
    final isActiveTask = app.navigation.isNavigating || app.activeRide != null;
    if (isActiveTask) {
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(ref.read(helmetAppProvider.notifier).moveAppToBackground());
      } else if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('導航或騎乘錄製進行中，將持續於背景運作'),
              behavior: SnackBarBehavior.floating,
              margin: EdgeInsets.fromLTRB(16, 0, 16, 12),
              duration: Duration(milliseconds: 1800),
            ),
          );
      }
      return;
    }

    final now = DateTime.now();
    if (_lastBackPressedAt == null ||
        now.difference(_lastBackPressedAt!) > const Duration(seconds: 2)) {
      _lastBackPressedAt = now;
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('再按一次離開智慧安全帽 HUD'),
              behavior: SnackBarBehavior.floating,
              margin: EdgeInsets.fromLTRB(16, 0, 16, 12),
              duration: Duration(milliseconds: 1800),
            ),
          );
      }
      return;
    }
    unawaited(SystemNavigator.pop());
  }

  @override
  Widget build(BuildContext context) {
    // V4.1 效能優化：僅訂閱核心狀態，不再 8 Hz 重建整個 IndexedStack 與導覽列
    final shellState = ref.watch(
      helmetAppProvider.select(
        (s) => (
          alarm: s.telemetry?.alarmState,
          secondaryAlarm: s.secondaryUrgentAlarm,
          demo: s.isDemoMode,
          live: s.isLiveConnected,
          connectedCount: s.connectedHelmetCount,
          themeMode: s.settings.themeMode,
          activeRide: s.activeRide != null,
          savingRide: s.savingRide,
          demoLocked: s.savingRide || s.activeRide != null,
        ),
      ),
    );
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final systemOverlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    );

    ref.listen<String?>(helmetAppProvider.select((s) => s.bannerToast), (
      _,
      next,
    ) {
      if (next != null && next.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(next, maxLines: 2, overflow: TextOverflow.ellipsis),
              behavior: SnackBarBehavior.floating,
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              duration: const Duration(milliseconds: 2200),
            ),
          );
        ref.read(helmetAppProvider.notifier).clearToast();
      }
    });

    final hasPrimaryUrgent =
        shellState.alarm == HelmetAlarmState.countdown ||
        shellState.alarm == HelmetAlarmState.alarm;
    final hasSecondaryUrgent = shellState.secondaryAlarm != null;
    final hasUrgentAlert = hasPrimaryUrgent || hasSecondaryUrgent;

    final pages = [
      if (_index == 0)
        DashboardPage(
          onOpenNavigation: () => _selectTab(1),
          onOpenSafety: () => _selectTab(4),
          onOpenSettings: () => _selectTab(5),
        )
      else
        const SizedBox.shrink(),
      if (_index == 1)
        NavigationPage(
          onOpenSettings: () => _selectTab(5),
          focusSearchSignal: _focusSearchSignal,
          recenterSignal: _recenterSignal,
        )
      else
        const SizedBox.shrink(),
      if (_index == 2) const SensorsPage() else const SizedBox.shrink(),
      RidesPage(active: _index == 3, onOpenNavigation: () => _selectTab(1)),
      SafetyPage(active: _index == 4),
      SettingsPage(active: _index == 5),
    ];

    final destinations = <NavigationDestination>[
      const NavigationDestination(
        icon: Icon(Icons.speed_outlined),
        selectedIcon: Icon(Icons.speed),
        label: '儀表',
      ),
      const NavigationDestination(
        icon: Icon(Icons.map_outlined),
        selectedIcon: Icon(Icons.map),
        label: '導航',
      ),
      const NavigationDestination(
        icon: Icon(Icons.sensors_outlined),
        selectedIcon: Icon(Icons.sensors),
        label: '感測',
      ),
      const NavigationDestination(
        icon: Icon(Icons.route_outlined),
        selectedIcon: Icon(Icons.route),
        label: '紀錄',
      ),
      NavigationDestination(
        icon: Badge(
          isLabelVisible: hasUrgentAlert,
          backgroundColor: context.hudColors.danger,
          child: const Icon(Icons.shield_outlined),
        ),
        selectedIcon: Badge(
          isLabelVisible: hasUrgentAlert,
          backgroundColor: context.hudColors.danger,
          child: const Icon(Icons.shield),
        ),
        label: '安全',
      ),
      const NavigationDestination(
        icon: Icon(Icons.settings_outlined),
        selectedIcon: Icon(Icons.settings),
        label: '設定',
      ),
    ];
    final content = IndexedStack(index: _index, children: pages);

    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return _buildMacDesktopShell(
        context: context,
        destinations: destinations,
        content: content,
        isDemo: shellState.demo,
        isLiveConnected: shellState.live,
        connectedCount: shellState.connectedCount,
        hasPrimaryUrgent: hasPrimaryUrgent,
        hasSecondaryUrgent: hasSecondaryUrgent,
        activeRide: shellState.activeRide,
        savingRide: shellState.savingRide,
        demoLocked: shellState.demoLocked,
      );
    }

    final screenWidth = MediaQuery.sizeOf(context).width;
    final useTabletRail = screenWidth >= 840;
    final showSections = !useTabletRail && CompactNavigation.tools.containsKey(_index);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleSystemBack();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemOverlayStyle,
        child: Scaffold(
          body: Row(
            children: [
              if (useTabletRail) ...[
                NavigationRail(
                  extended: screenWidth >= 1120,
                  minExtendedWidth: 204,
                  minWidth: 76,
                  selectedIndex: _index,
                  onDestinationSelected: _selectTab,
                  labelType: screenWidth >= 1120
                      ? NavigationRailLabelType.none
                      : NavigationRailLabelType.all,
                  scrollable: true,
                  backgroundColor: Theme.of(context).colorScheme.surface,
                  destinations: [
                    for (final destination in destinations)
                      NavigationRailDestination(
                        icon: destination.icon,
                        selectedIcon: destination.selectedIcon,
                        label: Text(destination.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1, thickness: 1),
              ],
              Expanded(
                child: Column(
                  children: [
                    if (showSections)
                      DeviceSections(page: _index, selectPage: _selectTab),
                    Expanded(
                      child: MediaQuery.removePadding(
                        context: context,
                        removeTop: showSections,
                        child: content,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: useTabletRail
              ? null
              : DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(
                        color: Theme.of(
                          context,
                        ).dividerColor.withValues(alpha: 0.75),
                        width: 0.8,
                      ),
                    ),
                  ),
                  child: CompactNavigation(
                    page: _index,
                    urgent: hasUrgentAlert,
                    selectPage: _selectTab,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildMacDesktopShell({
    required BuildContext context,
    required List<NavigationDestination> destinations,
    required Widget content,
    required bool isDemo,
    required bool isLiveConnected,
    required int connectedCount,
    required bool hasPrimaryUrgent,
    required bool hasSecondaryUrgent,
    required bool activeRide,
    required bool savingRide,
    required bool demoLocked,
  }) {
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final mapState = ref.watch(mapProvider);
    final mapCtrl = ref.read(mapProvider.notifier);
    final appCtrl = ref.read(helmetAppProvider.notifier);
    final windowWidth = MediaQuery.sizeOf(context).width;
    final extendedSidebar = windowWidth >= 1040;
    final isTest = Platform.environment.containsKey('FLUTTER_TEST');
    final hasUrgentAlert = hasPrimaryUrgent || hasSecondaryUrgent;

    final (statusText, statusColor) = hasPrimaryUrgent
        ? ('警報中', colors.danger)
        : hasSecondaryUrgent
        ? ('副帽警報', colors.danger)
        : isDemo
        ? ('Demo 模式', colors.warning)
        : connectedCount >= 2
        ? ('已連 $connectedCount 台', colors.success)
        : isLiveConnected
        ? ('安全帽已連線', colors.success)
        : ('未連線', scheme.onSurfaceVariant);

    final body = CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.digit1, meta: true): () =>
            _selectTab(0),
        const SingleActivator(LogicalKeyboardKey.digit2, meta: true): () =>
            _selectTab(1),
        const SingleActivator(LogicalKeyboardKey.digit3, meta: true): () =>
            _selectTab(2),
        const SingleActivator(LogicalKeyboardKey.digit4, meta: true): () =>
            _selectTab(3),
        const SingleActivator(LogicalKeyboardKey.digit5, meta: true): () =>
            _selectTab(4),
        const SingleActivator(LogicalKeyboardKey.digit6, meta: true): () =>
            _selectTab(5),
        const SingleActivator(LogicalKeyboardKey.comma, meta: true): () =>
            _selectTab(5),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusMapSearch,
        const SingleActivator(LogicalKeyboardKey.keyL, meta: true):
            _recenterMap,
        const SingleActivator(LogicalKeyboardKey.keyM, meta: true): () =>
            mapCtrl.cycleEngine(),
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true):
            _toggleRideRecording,
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): () =>
            appCtrl.startBleScan(autoConnect: true),
        const SingleActivator(LogicalKeyboardKey.keyD, meta: true):
            _toggleThemeMode,
        const SingleActivator(
          LogicalKeyboardKey.keyD,
          meta: true,
          shift: true,
        ): _openDiagnostics,
        const SingleActivator(
          LogicalKeyboardKey.keyS,
          meta: true,
          shift: true,
        ): _openDeviceSync,
        const SingleActivator(
          LogicalKeyboardKey.keyF,
          meta: true,
          shift: true,
        ): _openFocusMode,
        const SingleActivator(LogicalKeyboardKey.slash, meta: true): () =>
            unawaited(_showShortcutsDialog(context)),
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscapeKey,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            children: [
              NavigationRail(
                extended: extendedSidebar,
                minExtendedWidth: 212,
                minWidth: 78,
                selectedIndex: _index,
                onDestinationSelected: _selectTab,
                labelType: extendedSidebar
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                scrollable: true,
                backgroundColor: scheme.surface,
                leading: Padding(
                  padding: EdgeInsets.fromLTRB(
                    extendedSidebar ? 14 : 8,
                    14,
                    extendedSidebar ? 14 : 8,
                    12,
                  ),
                  child: extendedSidebar
                      ? SizedBox(
                          width: 184,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                            Row(
                              children: [
                                Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        colors.heroStart,
                                        colors.heroEnd,
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    Icons.sports_motorsports_rounded,
                                    color: colors.onInfo,
                                    size: 19,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '智慧安全帽',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                            ),
                                      ),
                                      Text(
                                        'HUD Desktop',
                                        maxLines: 1,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Tooltip(
                              message: hasUrgentAlert
                                  ? '前往安全與警報頁處理'
                                  : '前往裝置與連線設定',
                              child: Material(
                                color: statusColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(
                                  AppRadii.pill,
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.pill,
                                  ),
                                  onTap: () =>
                                      _selectTab(hasUrgentAlert ? 4 : 5),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 7,
                                          height: 7,
                                          decoration: BoxDecoration(
                                            color: statusColor,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            statusText,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                              color: statusColor,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          ),
                        )
                      : Tooltip(
                          message: '智慧安全帽 HUD · $statusText',
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [colors.heroStart, colors.heroEnd],
                              ),
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: Icon(
                              Icons.sports_motorsports_rounded,
                              color: colors.onInfo,
                              size: 20,
                            ),
                          ),
                        ),
                ),
                trailing: extendedSidebar
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
                        child: SizedBox(
                          width: 184,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                            const Divider(height: 1),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: _openFocusMode,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 38),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                              ),
                              icon: const Icon(
                                Icons.fullscreen_rounded,
                                size: 17,
                              ),
                              label: const Text(
                                '專注騎乘',
                                style: TextStyle(fontSize: 12.5),
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextButton.icon(
                              onPressed: _openPreflight,
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 36),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                              ),
                              icon: const Icon(
                                Icons.fact_check_outlined,
                                size: 16,
                              ),
                              label: const Text(
                                '出發前檢查',
                                style: TextStyle(fontSize: 12.5),
                              ),
                            ),
                            const SizedBox(height: 4),
                            TextButton.icon(
                              onPressed: () =>
                                  unawaited(_showShortcutsDialog(context)),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 34),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                foregroundColor: scheme.onSurfaceVariant,
                              ),
                              icon: const Icon(
                                Icons.keyboard_command_key_rounded,
                                size: 15,
                              ),
                              label: const Text(
                                '快捷鍵 (⌘/)',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              kAppVersionLabel,
                              textAlign: TextAlign.center,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: scheme.onSurfaceVariant.withValues(
                                      alpha: 0.72,
                                    ),
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ],
                          ),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.only(top: 12, bottom: 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '全螢幕專注騎乘 (⇧⌘F)',
                              icon: Icon(
                                Icons.fullscreen_rounded,
                                color: colors.info,
                              ),
                              onPressed: _openFocusMode,
                            ),
                            IconButton(
                              tooltip: '鍵盤快捷鍵說明 (⌘/)',
                              icon: Icon(
                                Icons.keyboard_command_key_rounded,
                                size: 19,
                                color: scheme.onSurfaceVariant,
                              ),
                              onPressed: () =>
                                  unawaited(_showShortcutsDialog(context)),
                            ),
                          ],
                        ),
                      ),
                destinations: [
                  for (final destination in destinations)
                    NavigationRailDestination(
                      icon: destination.icon,
                      selectedIcon: destination.selectedIcon,
                      label: Text(destination.label),
                    ),
                ],
              ),
              const VerticalDivider(width: 1, thickness: 1),
              Expanded(child: content),
            ],
          ),
        ),
      ),
    );

    // 測試環境略過原生 PlatformMenuBar 避免跨平台測試綁定警告；實際 macOS App 完整啟用頂部選單列
    if (isTest) return body;

    return PlatformMenuBar(
      menus: [
        PlatformMenu(
          label: '智慧安全帽 HUD',
          menus: [
            PlatformMenuItemGroup(
              members: [
                if (PlatformProvidedMenuItem.hasMenu(
                  PlatformProvidedMenuItemType.about,
                ))
                  const PlatformProvidedMenuItem(
                    type: PlatformProvidedMenuItemType.about,
                  ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: '裝置與系統設定…',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.comma,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(5),
                ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                if (PlatformProvidedMenuItem.hasMenu(
                  PlatformProvidedMenuItemType.hide,
                ))
                  const PlatformProvidedMenuItem(
                    type: PlatformProvidedMenuItemType.hide,
                  ),
                if (PlatformProvidedMenuItem.hasMenu(
                  PlatformProvidedMenuItemType.quit,
                ))
                  const PlatformProvidedMenuItem(
                    type: PlatformProvidedMenuItemType.quit,
                  ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: '檢視',
          menus: [
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: '儀表板',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.digit1,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(0),
                ),
                PlatformMenuItem(
                  label: '地圖與導航',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.digit2,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(1),
                ),
                PlatformMenuItem(
                  label: '即時感測',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.digit3,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(2),
                ),
                PlatformMenuItem(
                  label: '騎乘紀錄',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.digit4,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(3),
                ),
                PlatformMenuItem(
                  label: '安全與警報',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.digit5,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(4),
                ),
                PlatformMenuItem(
                  label: '設定',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.digit6,
                    meta: true,
                  ),
                  onSelected: () => _selectTab(5),
                ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: '全螢幕專注騎乘',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyF,
                    meta: true,
                    shift: true,
                  ),
                  onSelected: _openFocusMode,
                ),
                PlatformMenuItem(
                  label: '出發前檢查',
                  onSelected: _openPreflight,
                ),
                PlatformMenuItem(
                  label: '系統效能與診斷',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyD,
                    meta: true,
                    shift: true,
                  ),
                  onSelected: _openDiagnostics,
                ),
                PlatformMenuItem(
                  label: '跨裝置連動（iOS / Android / macOS）',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyS,
                    meta: true,
                    shift: true,
                  ),
                  onSelected: _openDeviceSync,
                ),
                PlatformMenuItem(
                  label: '鍵盤快捷鍵說明',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.slash,
                    meta: true,
                  ),
                  onSelected: () => unawaited(_showShortcutsDialog(context)),
                ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: '切換淺色／深色外觀',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyD,
                    meta: true,
                  ),
                  onSelected: _toggleThemeMode,
                ),
                PlatformMenuItem(
                  label: '外觀：淺色',
                  onSelected: () => appCtrl.setThemeMode(ThemeMode.light),
                ),
                PlatformMenuItem(
                  label: '外觀：深色',
                  onSelected: () => appCtrl.setThemeMode(ThemeMode.dark),
                ),
                PlatformMenuItem(
                  label: '外觀：依系統',
                  onSelected: () => appCtrl.setThemeMode(ThemeMode.system),
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: '地圖與導航',
          menus: [
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: '搜尋目的地',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyF,
                    meta: true,
                  ),
                  onSelected: _focusMapSearch,
                ),
                PlatformMenuItem(
                  label: '定位到目前位置',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyL,
                    meta: true,
                  ),
                  onSelected: _recenterMap,
                ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: mapState.engine == NativeMapEngine.googleMaps
                      ? '✓ Google Maps'
                      : '切換至 Google Maps',
                  onSelected: () {
                    _selectTab(1);
                    mapCtrl.setEngine(NativeMapEngine.googleMaps);
                  },
                ),
                PlatformMenuItem(
                  label: mapState.engine == NativeMapEngine.appleMapKit
                      ? '✓ Apple 地圖'
                      : '切換至 Apple 地圖',
                  onSelected: () {
                    _selectTab(1);
                    mapCtrl.setEngine(NativeMapEngine.appleMapKit);
                  },
                ),
                PlatformMenuItem(
                  label: mapState.engine == NativeMapEngine.openStreetMap
                      ? '✓ OpenStreetMap'
                      : '切換至 OpenStreetMap',
                  onSelected: () {
                    _selectTab(1);
                    mapCtrl.setEngine(NativeMapEngine.openStreetMap);
                  },
                ),
                PlatformMenuItem(
                  label: '切換地圖引擎',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyM,
                    meta: true,
                  ),
                  onSelected: () {
                    _selectTab(1);
                    mapCtrl.cycleEngine();
                  },
                ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: mapState.layerStyle == MapLayerStyle.hybrid
                      ? '✓ 衛星混合圖'
                      : '衛星混合圖',
                  onSelected: mapCtrl.toggleLayerStyle,
                ),
                PlatformMenuItem(
                  label: mapState.showTraffic ? '✓ 即時路況' : '即時路況',
                  onSelected: mapCtrl.toggleTraffic,
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: '安全帽',
          menus: [
            PlatformMenuItem(
              label: '搜尋並連線安全帽',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyB,
                meta: true,
              ),
              onSelected: () => appCtrl.startBleScan(autoConnect: true),
            ),
            PlatformMenuItem(
              label: activeRide ? '結束並儲存騎乘紀錄' : '開始記錄騎乘',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyR,
                meta: true,
              ),
              onSelected: savingRide ? null : _toggleRideRecording,
            ),
            PlatformMenuItem(
              label: isDemo ? '切換至實體模式' : '切換至 Demo 模擬模式',
              onSelected: demoLocked
                  ? null
                  : () => appCtrl.setDemoMode(!isDemo),
            ),
            PlatformMenuItem(
              label: '解除安全帽警報',
              onSelected: () =>
                  appCtrl.sendHelmetCommand(BleConstants.cmdDismiss, 0),
            ),
          ],
        ),
      ],
      child: body,
    );
  }
}
