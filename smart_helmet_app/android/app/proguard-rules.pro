# 智慧安全帽 HUD — R8 / ProGuard 壓縮與保護規則（相容 Flutter + Shorebird OTA + BLE + Maps + 通知）

# Flutter 引擎與外掛
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**
-keep class io.flutter.embedding.** { *; }

# Shorebird 遠端熱更新引擎
-keep class dev.shorebird.** { *; }
-dontwarn dev.shorebird.**

# 本專案原生通道與前景服務
-keep class tw.smarthelmet.smart_helmet_hud.** { *; }

# flutter_local_notifications（防止排程／通知模型反序列化遭 R8 移除）
-keep class com.dexterous.** { *; }
-keep class com.google.gson.** { *; }
-keepattributes Signature
-keepattributes *Annotation*

# flutter_blue_plus 與 geolocator / sqflite / share_plus / url_launcher
-keep class com.jmx.flutter_blue_plus.** { *; }
-keep class com.baseflow.geolocator.** { *; }
-keep class com.tekartik.sqflite.** { *; }
-keep class dev.fluttercommunity.plus.share.** { *; }
-keep class io.flutter.plugins.urllauncher.** { *; }

# Google Play Services / Google Maps / Location
-keep class com.google.android.gms.maps.** { *; }
-keep class com.google.android.gms.location.** { *; }
-dontwarn com.google.android.gms.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
