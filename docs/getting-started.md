# 在本機執行與驗證

[回到作品首頁](../README.md) · [設計與除錯紀錄](engineering.md)

## 先看 Demo

公開副本以 Flutter 3.50.1 驗證，Dart SDK 需求見 [pubspec.yaml](../smart_helmet_app/pubspec.yaml)。準備 Flutter SDK 與一部可供 Flutter 執行的裝置。Android 建置環境使用 JDK 21 與 Android SDK 37，Apple 平台需要 macOS、Xcode 與 CocoaPods。

從專案根目錄執行下列指令。

```sh
cd smart_helmet_app
flutter pub get
flutter devices
flutter run
```

全新設定預設使用 Demo。先在儀表板開啟「專注騎乘」，再從手機「我的」切換至「感測」觀察三軸資料及傾角。介面標示 Demo 時，數字來自模擬器。沒有連接實體安全帽也可以瀏覽這些功能。

公開副本排除了私人簽署、地圖金鑰與 Shorebird 發佈設定。部分線上地圖功能需要自行設定服務。iOS 真機需使用自己的簽署團隊與主程式、Widget Bundle ID。一般 Flutter 建置可以執行測試，不會取得原專案的 OTA 更新。

## 依視窗大小操作

- 手機底部有首頁、導航、紀錄、我的四個入口。點「我的」後可從頂端切換設定、感測及安全。主帽或副帽出現緊急警報時，第四個入口直接開啟安全頁。
- 平板視窗寬度達 840 個邏輯像素時會改用六個側欄入口。縮小分割視窗時仍停留在原頁。
- Mac 視窗寬度達 1100 個邏輯像素時，儀表右側可直接查看姿態與 OLED。縮窄後展開「安全帽詳細資訊」即可查看鏡像。

## 查看 GPS 即時診斷

在「我的 → 感測」點右上角衛星圖示，或從「導航 → 地圖選項」選擇「GPS 即時診斷」。診斷頁每秒讀取目前資料，不另外要求定位。要比較兩種來源，可在安全帽已連線且手機定位啟用時由地圖進入。來源距離只是兩個讀值的差距，無法直接判定哪一個更準。Demo 模式不讀取手機位置。

## 試用軌跡回放

Demo 模式下開啟「紀錄」，點右上角的播放圖示。範例有兩段共 12 個模擬定位點，不存入騎乘紀錄。實際紀錄至少有兩個定位點才會顯示「回放」。可以拖曳、逐點移動及重播。進入背景會暫停。

新紀錄用右上角選單切換 1×、4×、16× 或 60×。時間軸從第一個有效定位點開始。感測值缺失時顯示「—」，鏡像未收到時不補畫。舊版與同步至其他裝置的純座標紀錄沿用定位點順序播放。

## 啟用 OLED 智慧模式

開啟「我的 → 設定 → 安全帽顯示 → OLED 智慧模式」。預設關閉，僅作用於當次主帽連線。手動選擇顯示模式會關閉自動切換，關閉後保留目前顯示。斷線或換主帽時需要重新啟用。

- 速度連續達 10 km/h 以上 3 秒，切換大字速度。
- 速度連續在 3 km/h 以下 8 秒，支援時鐘且 GPS 時間有效時顯示台灣時間，否則顯示標準 HUD。
- 速度無效時回到標準 HUD。指令至少間隔 8 秒，資料中斷超過 3 秒重新計時。導航與警報期間不下自動切換指令。

## 重現自動化測試

在 macOS 或 Linux 的儲存庫根目錄執行 `bash tools/verify.sh`，即可依序跑完韌體核心、[四組警報情境](hardware.md)、中繼分析、Flutter 分析與測試。已快取相依套件時可用 `bash tools/verify.sh --offline`。腳本遇到錯誤會停止。

### 分開執行主要檢查

從專案根目錄執行。請保留 App 與中繼伺服器的相對路徑，整合測試會啟動本機回環連線。

```sh
dart analyze relay_server/bin/relay_server.dart
cd smart_helmet_app
flutter pub get
flutter analyze
flutter test -r compact
cd ..
c++ -std=c++17 -Ifirmware/SmartHelmet_HUD_BLE_v4 firmware/tests/test_firmware_v4.cpp -o /tmp/helmet-core-test
/tmp/helmet-core-test
```

macOS 上的完整 Flutter 測試共 144 項。其他作業系統會略過 Mac 專用案例。C++ 測試在主機執行，不需燒錄安全帽。

如已安裝 Kotlin CLI，可在專案根目錄單獨驗證 Android 探索佇列。

```sh
cd smart_helmet_app
kotlinc android/app/src/main/kotlin/tw/smarthelmet/smart_helmet_hud/SerialResolver.kt scripts/tests/SerialResolverTest.kt -include-runtime -d /tmp/helmet-resolver.jar
java -jar /tmp/helmet-resolver.jar
```

## Android 公開測試版

在 App 目錄執行，不加入個人地圖金鑰。此設定使用測試簽署，正式發佈需要自己的簽章。

```sh
SMART_HELMET_PUBLIC_BUILD=1 flutter build apk --release --target-platform android-arm64 --dart-define=NATIVE_MAPS_ENABLED=true
```

## 硬體與中繼

安全帽端採用 ESP32-S3、MPU6050、GPS、128 × 64 OLED、蜂鳴器及實體取消鍵。韌體入口為 [SmartHelmet_HUD_BLE_v4.ino](../firmware/SmartHelmet_HUD_BLE_v4/SmartHelmet_HUD_BLE_v4.ino)，使用 Arduino ESP32、TinyGPSPlus、Adafruit GFX 及 SSD1306 等函式庫。板型與接線須先對照 [config.h](../firmware/SmartHelmet_HUD_BLE_v4/config.h) 和主程式。

同一區網可直接探索，不必啟動中繼。若要在受控測試網路驗證中繼，從根目錄執行下列指令。

```sh
dart run relay_server/bin/relay_server.dart --port 8788
```

預設監聽所有 IPv4 介面，WebSocket 路徑為 `/ws`，健康檢查路徑為 `/health`。測試結束後以 Ctrl+C 停止。對外部署需另外設定 TLS、流量限制與存取管理。
