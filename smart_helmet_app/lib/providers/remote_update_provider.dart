import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/update/remote_update_service.dart';

/// App 目前版本與建置號（對齊 pubspec.yaml）
const String kAppVersionLabel = 'V4.5.2 (23)';

enum RemoteUpdatePhase {
  idle,
  unavailable,
  checking,
  upToDate,
  available,
  downloading,
  restartRequired,
  error,
}

class RemoteUpdateState {
  final bool initialized;
  final bool isEngineAvailable;
  final bool autoCheckEnabled;
  final RemoteUpdatePhase phase;
  final int? currentPatchNumber;
  final int? nextPatchNumber;
  final DateTime? lastCheckedAt;
  final String statusDetail;
  final String? errorMessage;

  const RemoteUpdateState({
    this.initialized = false,
    this.isEngineAvailable = false,
    this.autoCheckEnabled = true,
    this.phase = RemoteUpdatePhase.idle,
    this.currentPatchNumber,
    this.nextPatchNumber,
    this.lastCheckedAt,
    this.statusDetail = '尚未檢查遠端更新',
    this.errorMessage,
  });

  bool get isBusy =>
      phase == RemoteUpdatePhase.checking ||
      phase == RemoteUpdatePhase.downloading;

  /// 是否需要在首頁顯示輕量不打擾的更新提醒卡
  bool get shouldShowDashboardBanner =>
      phase == RemoteUpdatePhase.available ||
      phase == RemoteUpdatePhase.restartRequired;

  String get currentPatchLabel =>
      currentPatchNumber != null ? 'Patch #$currentPatchNumber' : '基準版';

  String get statusLabelZh => switch (phase) {
    RemoteUpdatePhase.idle => initialized ? '可檢查更新' : '準備中…',
    RemoteUpdatePhase.unavailable =>
      isEngineAvailable ? '更新暫時無法使用' : '一般建置',
    RemoteUpdatePhase.checking => '檢查中…',
    RemoteUpdatePhase.upToDate => '已是最新',
    RemoteUpdatePhase.available => '有新版本',
    RemoteUpdatePhase.downloading => '下載中…',
    RemoteUpdatePhase.restartRequired => '待重啟套用',
    RemoteUpdatePhase.error => '更新失敗',
  };

  RemoteUpdateState copyWith({
    bool? initialized,
    bool? isEngineAvailable,
    bool? autoCheckEnabled,
    RemoteUpdatePhase? phase,
    int? currentPatchNumber,
    bool clearCurrentPatch = false,
    int? nextPatchNumber,
    bool clearNextPatch = false,
    DateTime? lastCheckedAt,
    String? statusDetail,
    String? errorMessage,
    bool clearError = false,
  }) {
    return RemoteUpdateState(
      initialized: initialized ?? this.initialized,
      isEngineAvailable: isEngineAvailable ?? this.isEngineAvailable,
      autoCheckEnabled: autoCheckEnabled ?? this.autoCheckEnabled,
      phase: phase ?? this.phase,
      currentPatchNumber: clearCurrentPatch
          ? null
          : (currentPatchNumber ?? this.currentPatchNumber),
      nextPatchNumber: clearNextPatch
          ? null
          : (nextPatchNumber ?? this.nextPatchNumber),
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      statusDetail: statusDetail ?? this.statusDetail,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

final codePushClientProvider = Provider<CodePushClient>(
  (ref) => ShorebirdCodePushClient(),
);

final remoteUpdateProvider =
    NotifierProvider<RemoteUpdateController, RemoteUpdateState>(
      RemoteUpdateController.new,
    );

class RemoteUpdateController extends Notifier<RemoteUpdateState> {
  static const _autoCheckKey = 'remote_update_auto_check';
  static const _autoCheckInterval = Duration(minutes: 2);
  late Future<void> _initialization;
  Future<void> _preferenceWrite = Future.value();
  Timer? _startupTimer;
  int _generation = 0;
  int _autoPreferenceRevision = 0;

  @override
  RemoteUpdateState build() {
    final generation = ++_generation;
    ref.onDispose(() {
      _generation++;
      _startupTimer?.cancel();
    });
    _initialization = Future<void>.microtask(() => _initialize(generation));
    return const RemoteUpdateState();
  }

  bool _isCurrent(int generation) => generation == _generation && ref.mounted;

  Future<void> _initialize(int generation) async {
    if (!_isCurrent(generation)) return;
    final client = ref.read(codePushClientProvider);
    var autoCheck = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      autoCheck = prefs.getBool(_autoCheckKey) ?? true;
    } catch (_) {
      // Keep the default if preferences cannot be read.
    }
    if (!_isCurrent(generation)) return;

    final available = client.isAvailable;
    int? currentPatch;
    int? nextPatch;
    try {
      if (available) {
        currentPatch = await client.readCurrentPatchNumber();
        nextPatch = await client.readNextPatchNumber();
      }
    } catch (_) {
      // The updater can still be queried manually if the local read failed.
    }
    if (!_isCurrent(generation)) return;
    final pendingRestart = nextPatch != null && nextPatch != currentPatch;

    state = RemoteUpdateState(
      initialized: true,
      isEngineAvailable: available,
      autoCheckEnabled: autoCheck,
      currentPatchNumber: currentPatch,
      nextPatchNumber: nextPatch,
      phase: !available
          ? RemoteUpdatePhase.unavailable
          : pendingRestart
          ? RemoteUpdatePhase.restartRequired
          : RemoteUpdatePhase.idle,
      statusDetail: !available
          ? '安裝支援遠端更新的版本後即可使用。'
          : pendingRestart
          ? '關閉並重開 App 即可套用。'
          : '可檢查最新更新。',
    );

    if (available && autoCheck && !pendingRestart) {
      _startupTimer = Timer(
        const Duration(milliseconds: 1200),
        () => unawaited(checkAutomatically()),
      );
    }
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    final generation = _generation;
    await _initialization;
    if (!_isCurrent(generation)) return;
    _autoPreferenceRevision++;
    if (!enabled) _startupTimer?.cancel();
    state = state.copyWith(autoCheckEnabled: enabled);

    _preferenceWrite = _preferenceWrite.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_autoCheckKey, enabled);
      } catch (_) {
        // The choice still applies to the current session.
      }
    });
    await _preferenceWrite;
  }

  Future<void> checkAutomatically() => _checkForUpdate(automatic: true);

  Future<void> checkForUpdate() => _checkForUpdate(automatic: false);

  Future<void> _checkForUpdate({required bool automatic}) async {
    final generation = _generation;
    await _initialization;
    if (!_isCurrent(generation) || state.isBusy || !state.isEngineAvailable) {
      return;
    }
    final lastCheckedAt = state.lastCheckedAt;
    if (automatic &&
        (!state.autoCheckEnabled ||
            state.phase == RemoteUpdatePhase.restartRequired ||
            (lastCheckedAt != null &&
                DateTime.now().difference(lastCheckedAt) <
                    _autoCheckInterval))) {
      return;
    }
    _startupTimer?.cancel();
    final preferenceRevision = _autoPreferenceRevision;
    final client = ref.read(codePushClientProvider);
    state = state.copyWith(
      phase: RemoteUpdatePhase.checking,
      statusDetail: '正在檢查更新…',
      clearError: true,
    );

    try {
      final result = await client.checkForUpdate();
      if (!_isCurrent(generation)) return;
      final currentPatch = await client.readCurrentPatchNumber();
      final nextPatch = await client.readNextPatchNumber();
      if (!_isCurrent(generation)) return;

      final (phase, detail) = switch (result) {
        CodePushCheckResult.upToDate => (
          RemoteUpdatePhase.upToDate,
          '目前已是最新版本。',
        ),
        CodePushCheckResult.outdated => (
          RemoteUpdatePhase.available,
          '有新版可下載。',
        ),
        CodePushCheckResult.restartRequired => (
          RemoteUpdatePhase.restartRequired,
          '關閉並重開 App 即可套用。',
        ),
        CodePushCheckResult.unavailable => (
          RemoteUpdatePhase.unavailable,
          '更新服務暫時無法使用。',
        ),
      };

      state = state.copyWith(
        phase: phase,
        statusDetail: detail,
        currentPatchNumber: currentPatch,
        clearCurrentPatch: currentPatch == null,
        nextPatchNumber: nextPatch,
        clearNextPatch: nextPatch == null,
        lastCheckedAt: DateTime.now(),
      );
      if (phase == RemoteUpdatePhase.available &&
          automatic &&
          state.autoCheckEnabled &&
          preferenceRevision == _autoPreferenceRevision) {
        await _download(generation, client);
      }
    } catch (error) {
      if (!_isCurrent(generation)) return;
      state = state.copyWith(
        phase: RemoteUpdatePhase.error,
        lastCheckedAt: DateTime.now(),
        statusDetail: '檢查失敗，請確認網路連線後重試。',
        errorMessage: error.toString(),
      );
    }
  }

  Future<void> downloadUpdate() async {
    final generation = _generation;
    await _initialization;
    if (!_isCurrent(generation)) return;
    await _download(generation, ref.read(codePushClientProvider));
  }

  Future<void> _download(int generation, CodePushClient client) async {
    if (state.phase != RemoteUpdatePhase.available) return;
    state = state.copyWith(
      phase: RemoteUpdatePhase.downloading,
      statusDetail: '正在下載，可繼續使用 App。',
      clearError: true,
    );

    try {
      await client.downloadUpdate();
      if (!_isCurrent(generation)) return;
      final nextPatch = await client.readNextPatchNumber();
      if (!_isCurrent(generation)) return;
      state = state.copyWith(
        phase: RemoteUpdatePhase.restartRequired,
        nextPatchNumber: nextPatch,
        clearNextPatch: nextPatch == null,
        lastCheckedAt: DateTime.now(),
        statusDetail: '關閉並重開 App 即可套用。',
      );
    } catch (error) {
      if (!_isCurrent(generation)) return;
      state = state.copyWith(
        phase: RemoteUpdatePhase.error,
        lastCheckedAt: DateTime.now(),
        statusDetail: '下載失敗，請稍後重試。',
        errorMessage: error.toString(),
      );
    }
  }
}
