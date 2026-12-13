import 'package:shorebird_code_push/shorebird_code_push.dart';

/// 遠端熱更新檢查結果（抽象層，利於測試與跨平台隔離）
enum CodePushCheckResult {
  upToDate,
  outdated,
  restartRequired,
  unavailable,
}

/// 遠端熱更新引擎客戶端介面
abstract class CodePushClient {
  bool get isAvailable;

  Future<int?> readCurrentPatchNumber();

  Future<int?> readNextPatchNumber();

  Future<CodePushCheckResult> checkForUpdate();

  Future<void> downloadUpdate();
}

/// Shorebird 官方 v2 (`ShorebirdUpdater`) 實作
class ShorebirdCodePushClient implements CodePushClient {
  ShorebirdCodePushClient({ShorebirdUpdater? updater})
    : _updater = updater ?? ShorebirdUpdater();

  final ShorebirdUpdater _updater;

  @override
  bool get isAvailable {
    try {
      return _updater.isAvailable;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<int?> readCurrentPatchNumber() async {
    if (!isAvailable) return null;
    try {
      final patch = await _updater.readCurrentPatch();
      return patch?.number;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<int?> readNextPatchNumber() async {
    if (!isAvailable) return null;
    try {
      final patch = await _updater.readNextPatch();
      return patch?.number;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<CodePushCheckResult> checkForUpdate() async {
    if (!isAvailable) return CodePushCheckResult.unavailable;
    final status = await _updater.checkForUpdate();
    return switch (status) {
      UpdateStatus.upToDate => CodePushCheckResult.upToDate,
      UpdateStatus.outdated => CodePushCheckResult.outdated,
      UpdateStatus.restartRequired => CodePushCheckResult.restartRequired,
      UpdateStatus.unavailable => CodePushCheckResult.unavailable,
    };
  }

  @override
  Future<void> downloadUpdate() async {
    if (!isAvailable) {
      throw StateError('目前建置未啟用 Shorebird 熱更新引擎。');
    }
    await _updater.update();
  }
}
