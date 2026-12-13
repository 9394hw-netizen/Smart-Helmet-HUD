import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/protocol/helmet_protocol.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';

/// Apple MapKit 原生服務橋接（支援 iOS 與 macOS：免 API Key 呼叫 MKLocalSearch、MKDirections 與外部 Apple 地圖）
class AppleMapKitService {
  static const MethodChannel _channel =
      MethodChannel('tw.smarthelmet.hud/apple_mapkit_service');

  /// 執行期是否可呼叫原生 Apple MapKit MethodChannel（iOS 與 macOS 實機／桌面環境）
  static bool get isSupported =>
      !kIsWeb &&
      (Platform.isIOS || Platform.isMacOS) &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  /// 目前目標平台是否支援內嵌 Apple 地圖引擎切換（iOS 與 macOS 皆支援，並可供 Widget 測試驗證）
  static bool get supportsPlatformEngine =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  /// 使用 iOS 原生 MKLocalSearch 搜尋地點（免 API Key、原生繁體中文台灣地址與地標）
  Future<List<PlaceSearchResult>> searchPlaces({
    required String query,
    GeoPoint? biasLocation,
  }) async {
    if (!isSupported || query.trim().isEmpty) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('searchPlaces', {
        'query': query.trim(),
        if (biasLocation != null) 'lat': biasLocation.lat,
        if (biasLocation != null) 'lng': biasLocation.lng,
      });
      if (raw == null) return const [];
      return raw.map((item) {
        final m = Map<String, dynamic>.from(item as Map);
        return PlaceSearchResult(
          placeId: (m['id'] as String?) ?? query,
          name: (m['name'] as String?) ?? query,
          address: (m['address'] as String?) ?? '',
          location: GeoPoint(
            ((m['lat'] as num?) ?? 0).toDouble(),
            ((m['lng'] as num?) ?? 0).toDouble(),
          ),
          isDemo: false,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 使用 iOS 原生 MKDirections 規劃真實道路轉向路線（可直接同步箭頭至安全帽 OLED）
  Future<NavRoute?> computeRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
    String travelMode = 'TWO_WHEELER',
  }) async {
    if (!isSupported) return null;
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('computeRoute', {
        'originLat': origin.lat,
        'originLng': origin.lng,
        'destLat': destination.lat,
        'destLng': destination.lng,
      });
      if (raw == null) return null;

      final data = Map<String, dynamic>.from(raw);
      final totalDist = ((data['distanceMeters'] as num?) ?? 0).toDouble();
      final totalDur = ((data['durationSeconds'] as num?) ?? 0).toInt();

      List<GeoPoint> parsePoints(dynamic list) {
        if (list is! List) return const [];
        return list.map((pair) {
          final p = pair as List;
          return GeoPoint((p[0] as num).toDouble(), (p[1] as num).toDouble());
        }).toList();
      }

      final overview = parsePoints(data['overviewPoints']);
      final rawSteps = (data['steps'] as List<dynamic>?) ?? const [];
      final steps = <RouteStep>[];

      for (int i = 0; i < rawSteps.length; i++) {
        final s = Map<String, dynamic>.from(rawSteps[i] as Map);
        final instr = (s['instructions'] as String? ?? '').trim();
        final dist = ((s['distanceMeters'] as num?) ?? 0).toDouble();
        final pts = parsePoints(s['points']);
        if (pts.isEmpty && dist <= 0 && instr.isEmpty) continue;

        final isLast = i == rawSteps.length - 1;
        final maneuver = _parseAppleInstructionManeuver(instr, isLast: isLast);
        final start = pts.isNotEmpty ? pts.first : origin;
        final end = pts.isNotEmpty ? pts.last : destination;
        final durSec = (totalDist > 0 && totalDur > 0)
            ? (totalDur * (dist / totalDist)).round().clamp(5, 3600)
            : (dist / 8.5).round().clamp(5, 3600);

        final asciiHint = HelmetProtocol.sanitizeAsciiForOled(
          instr,
          maxLen: 20,
        );

        steps.add(RouteStep(
          instruction: instr.isNotEmpty ? instr : '依路線${maneuver.labelZh}',
          roadHintAscii: asciiHint.length >= 3 ? asciiHint.toUpperCase() : maneuver.asciiLabel,
          maneuver: maneuver,
          distanceMeters: dist,
          durationSeconds: durSec,
          startLocation: start,
          endLocation: end,
          polyline: pts.isNotEmpty ? pts : [start, end],
        ));
      }

      if (steps.isEmpty) return null;

      return NavRoute(
        destinationName: destinationName,
        origin: origin,
        destination: destination,
        totalDistanceMeters: totalDist,
        totalDurationSeconds: totalDur,
        travelMode: 'DRIVE',
        overviewPolyline: overview.length >= 2 ? overview : [origin, destination],
        steps: steps,
        isDemoRoute: false,
        complianceMode: RouteComplianceMode.automobileFallbackUnverified,
        providerLabel: 'Apple MapKit (汽車引擎)',
        complianceWarning:
            '此路線由 Apple MapKit 汽車引擎規劃（非專用機車路線），請依現場禁行機車與兩段式左轉標誌行駛。',
        computedAt: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  /// 一鍵開啟外部 Apple 地圖 App（外部模式：依 iOS 系統限制無法回傳轉向資料至安全帽 OLED）
  Future<bool> openExternalAppleMaps({
    required GeoPoint destination,
    GeoPoint? origin,
    String? destinationName,
    bool startNavigation = true,
  }) async {
    final daddr = '${destination.lat.toStringAsFixed(6)},${destination.lng.toStringAsFixed(6)}';
    final params = <String, String>{
      'daddr': daddr,
      if (origin != null)
        'saddr': '${origin.lat.toStringAsFixed(6)},${origin.lng.toStringAsFixed(6)}',
      if (startNavigation) 'dirflg': 'd',
      if (destinationName != null && destinationName.trim().isNotEmpty)
        'q': destinationName.trim(),
    };

    if (Platform.isIOS || Platform.isMacOS) {
      final appleAppUri = Uri(scheme: 'maps', path: '', queryParameters: params);
      if (await canLaunchUrl(appleAppUri)) {
        return launchUrl(appleAppUri, mode: LaunchMode.externalApplication);
      }
    }
    final webUri = Uri.https('maps.apple.com', '/', params);
    return launchUrl(webUri, mode: LaunchMode.externalApplication);
  }

  static NavManeuver _parseAppleInstructionManeuver(
    String raw, {
    required bool isLast,
  }) {
    final text = raw.toLowerCase();
    if (isLast && (text.contains('抵達') || text.contains('arrive') || text.contains('目的地'))) {
      return NavManeuver.arrive;
    }
    if (text.contains('迴轉') || text.contains('掉頭') || text.contains('u-turn') || text.contains('make a u')) {
      return NavManeuver.uTurn;
    }
    if (text.contains('微左') || text.contains('靠左') || text.contains('左側') || text.contains('slight left') || text.contains('keep left') || text.contains('bear left')) {
      return NavManeuver.slightLeft;
    }
    if (text.contains('微右') || text.contains('靠右') || text.contains('右側') || text.contains('slight right') || text.contains('keep right') || text.contains('bear right')) {
      return NavManeuver.slightRight;
    }
    if (text.contains('急左') || text.contains('左轉') || text.contains('向左') || text.contains('turn left') || text.contains('sharp left')) {
      return NavManeuver.left;
    }
    if (text.contains('急右') || text.contains('右轉') || text.contains('向右') || text.contains('turn right') || text.contains('sharp right')) {
      return NavManeuver.right;
    }
    if (text.contains('抵達') || text.contains('arrive')) {
      return NavManeuver.arrive;
    }
    return NavManeuver.straight;
  }
}
