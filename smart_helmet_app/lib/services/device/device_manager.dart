import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/ride_models.dart';

/// 定位來源切換偏好
enum GpsSourcePreference {
  auto('智慧切換（依 GPS 品質）'),
  preferHelmet('優先安全帽 NEO-6M'),
  preferPhone('優先手機 GPS');

  final String labelZh;
  const GpsSourcePreference(this.labelZh);

  static GpsSourcePreference fromName(String? raw) {
    return GpsSourcePreference.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => GpsSourcePreference.auto,
    );
  }
}

/// 本機裝置偏好設定、授權 Token、緊急聯絡人與金鑰管理（API Key 絕不提交至 Git）
class DeviceSettingsState {
  final ThemeMode themeMode;
  final bool demoMode;
  final bool autoReconnect;
  final bool usePhoneGpsFallback;
  final GpsSourcePreference gpsSourcePreference;
  final bool backgroundSessionEnabled;
  final bool roadSafetyAdvisorEnabled;
  final bool avoidHighwaysForTwoWheeler;
  final bool autoSaveParkingSpot;
  final String? lastDeviceId;
  final String? lastDeviceName;
  final List<String> savedDeviceIds;
  final Map<String, String> savedDeviceNames;
  final Map<String, int> deviceAuthTokens;
  final EmergencyContact emergencyContact;
  final String googleApiKey;
  final String routeTravelMode; // TWO_WHEELER / DRIVE
  final List<String> diagnosticLogs;

  const DeviceSettingsState({
    this.themeMode = ThemeMode.light,
    this.demoMode = true,
    this.autoReconnect = true,
    this.usePhoneGpsFallback = true,
    this.gpsSourcePreference = GpsSourcePreference.auto,
    this.backgroundSessionEnabled = true,
    this.roadSafetyAdvisorEnabled = true,
    this.avoidHighwaysForTwoWheeler = true,
    this.autoSaveParkingSpot = true,
    this.lastDeviceId,
    this.lastDeviceName,
    this.savedDeviceIds = const [],
    this.savedDeviceNames = const {},
    this.deviceAuthTokens = const {},
    this.emergencyContact = const EmergencyContact(),
    this.googleApiKey = '',
    this.routeTravelMode = 'TWO_WHEELER',
    this.diagnosticLogs = const [],
  });

  bool get hasGoogleApiKey => googleApiKey.trim().isNotEmpty;

  DeviceSettingsState copyWith({
    ThemeMode? themeMode,
    bool? demoMode,
    bool? autoReconnect,
    bool? usePhoneGpsFallback,
    GpsSourcePreference? gpsSourcePreference,
    bool? backgroundSessionEnabled,
    bool? roadSafetyAdvisorEnabled,
    bool? avoidHighwaysForTwoWheeler,
    bool? autoSaveParkingSpot,
    String? lastDeviceId,
    String? lastDeviceName,
    List<String>? savedDeviceIds,
    Map<String, String>? savedDeviceNames,
    Map<String, int>? deviceAuthTokens,
    EmergencyContact? emergencyContact,
    String? googleApiKey,
    String? routeTravelMode,
    List<String>? diagnosticLogs,
  }) {
    return DeviceSettingsState(
      themeMode: themeMode ?? this.themeMode,
      demoMode: demoMode ?? this.demoMode,
      autoReconnect: autoReconnect ?? this.autoReconnect,
      usePhoneGpsFallback: usePhoneGpsFallback ?? this.usePhoneGpsFallback,
      gpsSourcePreference: gpsSourcePreference ?? this.gpsSourcePreference,
      backgroundSessionEnabled:
          backgroundSessionEnabled ?? this.backgroundSessionEnabled,
      roadSafetyAdvisorEnabled:
          roadSafetyAdvisorEnabled ?? this.roadSafetyAdvisorEnabled,
      avoidHighwaysForTwoWheeler:
          avoidHighwaysForTwoWheeler ?? this.avoidHighwaysForTwoWheeler,
      autoSaveParkingSpot: autoSaveParkingSpot ?? this.autoSaveParkingSpot,
      lastDeviceId: lastDeviceId ?? this.lastDeviceId,
      lastDeviceName: lastDeviceName ?? this.lastDeviceName,
      savedDeviceIds: savedDeviceIds ?? this.savedDeviceIds,
      savedDeviceNames: savedDeviceNames ?? this.savedDeviceNames,
      deviceAuthTokens: deviceAuthTokens ?? this.deviceAuthTokens,
      emergencyContact: emergencyContact ?? this.emergencyContact,
      googleApiKey: googleApiKey ?? this.googleApiKey,
      routeTravelMode: routeTravelMode ?? this.routeTravelMode,
      diagnosticLogs: diagnosticLogs ?? this.diagnosticLogs,
    );
  }
}

class DeviceManager {
  // Older builds used a dark default. Start the new appearance in light mode
  // and use this key for subsequent choices.
  static const _kThemeMode = 'appearance_mode';
  static const _kDemoMode = 'demo_mode';
  static const _kAutoReconnect = 'auto_reconnect';
  static const _kPhoneGpsFallback = 'phone_gps_fallback';
  static const _kGpsSourcePref = 'gps_source_preference';
  static const _kBgSessionEnabled = 'background_session_enabled';
  static const _kRoadSafetyEnabled = 'road_safety_advisor_enabled';
  static const _kAvoidHighways = 'avoid_highways_two_wheeler';
  static const _kAutoSaveParking = 'auto_save_parking_spot';
  static const _kLastDeviceId = 'last_device_id';
  static const _kLastDeviceName = 'last_device_name';
  static const _kSavedDevicesJson = 'saved_ble_devices_json';
  static const _kDeviceAuthTokens = 'device_auth_tokens_json';
  static const _kEmergencyContact = 'emergency_contact_json';
  static const _kGoogleApiKey = 'google_api_key_local';
  static const _kTravelMode = 'route_travel_mode';

  /// 編譯期透過 `--dart-define=GOOGLE_MAPS_API_KEY=...` 注入之限制型金鑰
  static const String compileTimeGoogleApiKey =
      String.fromEnvironment('GOOGLE_MAPS_API_KEY', defaultValue: '');

  /// 編譯期指示原生 Android/iOS Maps SDK 是否已設定合法金鑰
  static const bool _compileTimeNativeMapsConfigured =
      bool.fromEnvironment('NATIVE_MAPS_ENABLED', defaultValue: false);

  /// 執行期由原生層回報 Info.plist / AndroidManifest 是否已注入合法 Google Maps 金鑰（不暴露金鑰本體）
  static bool _runtimeNativeMapsConfigured = false;

  static void setRuntimeNativeMapsSdkConfigured(bool configured) {
    _runtimeNativeMapsConfigured = configured;
  }

  static bool get nativeMapsSdkConfigured =>
      _runtimeNativeMapsConfigured ||
      (defaultTargetPlatform != TargetPlatform.android &&
          _compileTimeNativeMapsConfigured);

  Future<DeviceSettingsState> load() async {
    final prefs = await SharedPreferences.getInstance();
    final themeMode = switch (prefs.getString(_kThemeMode)) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };

    EmergencyContact contact = const EmergencyContact();
    final contactJson = prefs.getString(_kEmergencyContact);
    if (contactJson != null && contactJson.isNotEmpty) {
      try {
        contact = EmergencyContact.fromJson(
          Map<String, dynamic>.from(jsonDecode(contactJson) as Map),
        );
      } catch (_) {}
    }

    final tokens = <String, int>{};
    final tokensJson = prefs.getString(_kDeviceAuthTokens);
    if (tokensJson != null && tokensJson.isNotEmpty) {
      try {
        final decoded = Map<String, dynamic>.from(jsonDecode(tokensJson) as Map);
        for (final entry in decoded.entries) {
          if (entry.value is num) {
            tokens[entry.key] = (entry.value as num).toInt();
          }
        }
      } catch (_) {}
    }

    final savedKey = prefs.getString(_kGoogleApiKey) ?? '';
    final effectiveKey =
        savedKey.isNotEmpty ? savedKey : compileTimeGoogleApiKey;
    final lastId = prefs.getString(_kLastDeviceId);
    final lastName = prefs.getString(_kLastDeviceName);
    final savedIds = <String>[];
    final savedNames = <String, String>{};
    final savedRaw = prefs.getString(_kSavedDevicesJson);
    if (savedRaw != null && savedRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(savedRaw);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is Map && entry['id'] is String) {
              final id = (entry['id'] as String).trim();
              if (id.isEmpty || savedIds.contains(id)) continue;
              savedIds.add(id);
              final name = entry['name'];
              if (name is String && name.trim().isNotEmpty) {
                savedNames[id] = name.trim();
              }
            }
          }
        }
      } catch (_) {}
    }
    if (lastId != null && lastId.isNotEmpty && !savedIds.contains(lastId)) {
      savedIds.insert(0, lastId);
      if (lastName != null && lastName.isNotEmpty) {
        savedNames.putIfAbsent(lastId, () => lastName);
      }
    }

    return DeviceSettingsState(
      themeMode: themeMode,
      demoMode: prefs.getBool(_kDemoMode) ?? true,
      autoReconnect: prefs.getBool(_kAutoReconnect) ?? true,
      usePhoneGpsFallback: prefs.getBool(_kPhoneGpsFallback) ?? true,
      gpsSourcePreference:
          GpsSourcePreference.fromName(prefs.getString(_kGpsSourcePref)),
      backgroundSessionEnabled: prefs.getBool(_kBgSessionEnabled) ?? true,
      roadSafetyAdvisorEnabled: prefs.getBool(_kRoadSafetyEnabled) ?? true,
      avoidHighwaysForTwoWheeler: prefs.getBool(_kAvoidHighways) ?? true,
      autoSaveParkingSpot: prefs.getBool(_kAutoSaveParking) ?? true,
      lastDeviceId: lastId ?? (savedIds.isNotEmpty ? savedIds.first : null),
      lastDeviceName: lastName ??
          (savedIds.isNotEmpty ? savedNames[savedIds.first] : null),
      savedDeviceIds: List.unmodifiable(savedIds),
      savedDeviceNames: Map.unmodifiable(savedNames),
      deviceAuthTokens: tokens,
      emergencyContact: contact,
      googleApiKey: effectiveKey,
      routeTravelMode: prefs.getString(_kTravelMode) ?? 'TWO_WHEELER',
    );
  }

  Future<void> saveThemeMode(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kThemeMode, mode.name);
  }

  Future<void> saveDemoMode(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDemoMode, value);
  }

  Future<void> saveAutoReconnect(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoReconnect, value);
  }

  Future<void> saveUsePhoneGpsFallback(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPhoneGpsFallback, value);
  }

  Future<void> saveGpsSourcePreference(GpsSourcePreference pref) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kGpsSourcePref, pref.name);
  }

  Future<void> saveBackgroundSessionEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBgSessionEnabled, value);
  }

  Future<void> saveRoadSafetyAdvisorEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kRoadSafetyEnabled, value);
  }

  Future<void> saveAvoidHighways(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAvoidHighways, value);
  }

  Future<void> saveAutoSaveParkingSpot(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoSaveParking, value);
  }

  Future<void> saveLastDevice(String id, String name) async {
    final prefs = await SharedPreferences.getInstance();
    final prevLegacyId = prefs.getString(_kLastDeviceId);
    final prevLegacyName = prefs.getString(_kLastDeviceName);
    await prefs.setString(_kLastDeviceId, id);
    await prefs.setString(_kLastDeviceName, name);

    final list = <Map<String, String>>[];
    final raw = prefs.getString(_kSavedDevicesJson);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map && item['id'] is String && item['id'] != id) {
              list.add({
                'id': item['id'] as String,
                'name': (item['name'] as String?) ?? '',
              });
            }
          }
        }
      } catch (_) {}
    } else if (prevLegacyId != null &&
        prevLegacyId.isNotEmpty &&
        prevLegacyId != id) {
      // 向下相容舊版單裝置升級：保留原本已記憶的第一台安全帽
      list.add({
        'id': prevLegacyId,
        'name': prevLegacyName ?? '',
      });
    }
    list.insert(0, {'id': id, 'name': name});
    if (list.length > 6) list.removeRange(6, list.length);
    await prefs.setString(_kSavedDevicesJson, jsonEncode(list));
  }

  Future<void> removeRememberedDevice(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final list = <Map<String, String>>[];
    final raw = prefs.getString(_kSavedDevicesJson);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map && item['id'] is String && item['id'] != id) {
              list.add({
                'id': item['id'] as String,
                'name': (item['name'] as String?) ?? '',
              });
            }
          }
        }
      } catch (_) {}
    }
    await prefs.setString(_kSavedDevicesJson, jsonEncode(list));
    if (prefs.getString(_kLastDeviceId) == id) {
      if (list.isNotEmpty) {
        await prefs.setString(_kLastDeviceId, list.first['id']!);
        await prefs.setString(_kLastDeviceName, list.first['name']!);
      } else {
        await prefs.remove(_kLastDeviceId);
        await prefs.remove(_kLastDeviceName);
      }
    }
  }

  Future<void> saveDeviceAuthToken(String deviceId, int token) async {
    final prefs = await SharedPreferences.getInstance();
    final map = <String, int>{};
    final raw = prefs.getString(_kDeviceAuthTokens);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        for (final e in decoded.entries) {
          if (e.value is num) map[e.key] = (e.value as num).toInt();
        }
      } catch (_) {}
    }
    map[deviceId] = token;
    await prefs.setString(_kDeviceAuthTokens, jsonEncode(map));
  }

  Future<void> saveEmergencyContact(EmergencyContact contact) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kEmergencyContact, jsonEncode(contact.toJson()));
  }

  Future<void> saveGoogleApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kGoogleApiKey, key.trim());
  }

  Future<void> saveTravelMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTravelMode, mode);
  }
}
