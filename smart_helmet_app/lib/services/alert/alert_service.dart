import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/helmet_telemetry.dart';
import '../../models/ride_models.dart';

/// 安全與警報服務
/// 合規原則：
/// 1. 僅將安全帽傾斜感測結果視為「疑似傾倒警示」，絕不直接判定為交通事故。
/// 2. 絕不未經使用者明確確認自動撥打緊急電話或發送求助訊息。
class AlertService {
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  static const _channelId = 'smart_helmet_safety_alerts';
  static const _channelName = '安全帽傾倒與安全警示';
  static const _channelDesc = '當安全帽偵測到異常持續傾斜倒數或警報鳴響時發出即時提醒';

  Future<void> init() async {
    if (_initialized || kIsWeb) return;
    try {
      const androidSettings = AndroidInitializationSettings(
        '@drawable/ic_stat_helmet',
      );
      const darwinSettings = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );
      const settings = InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
        macOS: darwinSettings,
      );
      await _notifications.initialize(settings: settings);
      if (Platform.isAndroid) {
        await Permission.notification.request();
      }
      _initialized = true;
    } catch (_) {
      // 測試環境或平台不支援時靜默跳過
    }
  }

  Future<void> notifyAlarmTransition({
    required HelmetAlarmState state,
    required int secondsLeft,
    required bool isDemo,
  }) async {
    if (!_initialized || kIsWeb) return;
    if (state != HelmetAlarmState.countdown && state != HelmetAlarmState.alarm) {
      return;
    }

    final prefix = isDemo ? 'Demo · ' : '';
    final title = state == HelmetAlarmState.countdown
        ? '$prefix疑似傾倒 · $secondsLeft 秒'
        : '$prefix傾倒警報';
    final body = state == HelmetAlarmState.countdown
        ? '可按安全帽取消鍵，或在 App 解除。'
        : '請確認騎士狀況，可按取消鍵解除。';

    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDesc,
        icon: '@drawable/ic_stat_helmet',
        color: Color(0xFFBE123C),
        category: AndroidNotificationCategory.alarm,
        importance: Importance.max,
        priority: Priority.high,
        enableVibration: true,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentSound: true,
        interruptionLevel: InterruptionLevel.timeSensitive,
      ),
      macOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
    );

    try {
      await _notifications.show(
        id: state == HelmetAlarmState.alarm ? 2002 : 2001,
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (_) {}
  }

  /// 組裝經使用者審閱確認後的位置分享文案
  String buildLocationShareMessage({
    required EmergencyContact contact,
    double? lat,
    double? lng,
    required bool isHelmetGps,
    required bool isDemo,
  }) {
    final greeting = contact.isConfigured ? '給 ${contact.name}：' : '';
    final demoTag = isDemo ? '【模擬模式測試訊息】\n' : '';
    final coordPart = (lat != null && lng != null)
        ? '目前位置（來源：${isHelmetGps ? "安全帽 NEO-6M GPS" : "手機定位"}）：\n'
            '緯度 ${lat.toStringAsFixed(6)}，經度 ${lng.toStringAsFixed(6)}\n'
            'Google Maps 連結：https://maps.google.com/?q=${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}'
        : '目前尚未取得有效 GPS 定位座標。';

    return '$demoTag$greeting我透過智慧安全帽 App 主動分享目前位置供安全確認。\n$coordPart';
  }

  /// 僅在使用者於確認對話框明確點選後才呼叫：開啟系統分享介面
  Future<void> shareLocationAfterUserConfirm(String message) async {
    await SharePlus.instance.share(
      ShareParams(
        text: message,
        subject: '智慧安全帽目前位置分享',
      ),
    );
  }

  /// 僅在使用者於確認對話框明確點選後才呼叫：開啟簡訊編輯畫面（仍須使用者在簡訊 App 手動按下傳送）
  Future<bool> openSmsComposerAfterUserConfirm({
    required String phoneNumber,
    required String message,
  }) async {
    final cleaned = phoneNumber.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.isEmpty) return false;
    final uri = Uri(
      scheme: 'sms',
      path: cleaned,
      queryParameters: {'body': message},
    );
    if (await canLaunchUrl(uri)) {
      return launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return false;
  }
}
