# 智慧安全帽 HUD · Smart Helmet HUD

**如果騎到一半手機斷線，安全帽還能提醒騎士嗎？**

這個專題把傾倒監測、警報倒數和實體取消鍵放在安全帽內的 ESP32-S3 上。手機負責導航與騎乘紀錄，筆電可以同步查看狀態。即使藍牙中斷，安全帽仍可獨立監測，過期的轉向提示也會從 OLED 上清除。

[硬體訊號圖與警報實驗](docs/hardware.md)　·　[設計與除錯紀錄](docs/engineering.md)　·　[執行與測試](docs/getting-started.md)　·　[App](smart_helmet_app/lib)　·　[安全帽韌體](firmware/SmartHelmet_HUD_BLE_v4)　·　[中繼伺服器](relay_server/bin/relay_server.dart)

| 騎乘儀表板 | 專注騎乘 | 即時感測 | 安全與警報 |
|:---:|:---:|:---:|:---:|
| [![儀表板顯示速度、記錄按鈕與連線狀態](docs/images/dashboard.png)](docs/images/dashboard.png) | [![放大速度與傾角資訊](docs/images/focus.png)](docs/images/focus.png) | [![三軸加速度及左右傾角曲線](docs/images/sensors.png)](docs/images/sensors.png) | [![警報狀態、測試與姿態校正](docs/images/safety.png)](docs/images/safety.png) |
| 出發前確認狀態 | 放大關鍵數字 | 查看感測變化 | 檢查與校正 |

以上畫面由 Flutter Demo 模式渲染，使用模擬資料與測試字型。點選各圖可以放大。

## 同一套系統，兩種操作方式

手機把常用操作放在「首頁、導航、紀錄、我的」。從「我的」切換設定、感測與安全。主帽或副帽發出緊急警報時，第四格會改為「警報」，點一下就能進入安全頁。

Mac 寬視窗將姿態、更新頻率和 OLED 鏡像放在儀表旁邊，方便對照安全帽收到的資訊。下圖為 Flutter 測試環境渲染的 Demo 畫面，數值均為模擬資料。

[![Mac 儀表與即時監控](docs/images/mac.png)](docs/images/mac.png)

[手機導覽實作](smart_helmet_app/lib/widgets/compact_navigation.dart) · [Mac 儀表與鏡像](smart_helmet_app/lib/features/dashboard/dashboard_page.dart) · [介面測試](smart_helmet_app/test/ui_polish_and_accessibility_test.dart)

## 從定位到騎乘回放

| GPS 即時診斷 | 同步回放 | OLED 智慧模式 |
|:---:|:---:|:---:|
| [![GPS 來源與定位品質](docs/images/diagnostics.png)](docs/images/diagnostics.png) | [![移動游標、速度、姿態及 OLED 歷史畫面](docs/images/replay.png)](docs/images/replay.png) | [![安全帽智慧顯示開關](docs/images/smart.png)](docs/images/smart.png) |

以上為 Flutter Demo 模式與測試字型。診斷頁只讀現有定位。回放時，速度、姿態、加速度和可用的 OLED 畫面跟著定位點切換。智慧模式會在穩定行駛後放大速度，停等時依安全帽能力顯示時間或標準 HUD。

在 Demo 模式開啟「紀錄」，點右上角播放圖示。拖曳至第 6 點，再按「下一點」。游標會移到第二段的起點，但累積距離不會增加。這段空白代表沒有定位資料，直接連線會把未知路徑算入里程。

[回放程式](smart_helmet_app/lib/features/rides/track_replay.dart) · [定位與畫面逾時測試](smart_helmet_app/test/replay_freshness_test.dart)

## 系統如何分工

```mermaid
flowchart LR
    IMU["MPU6050 姿態感測"] --> MCU["ESP32-S3"]
    GPS["GPS 定位"] --> MCU
    BTN["實體取消鍵"] --> MCU
    MCU --> HUD["128 × 64 OLED"]
    MCU --> BUZ["蜂鳴器"]
    MCU <-->|BLE| APP["Flutter App"]
    APP --> DB[("SQLite 騎乘紀錄")]
    APP <-->|區網直連| MAC["其他手機或 Mac"]
    APP <-->|加密封包| R["選用的 Dart 中繼"]
    R <--> MAC
```

| 情境 | 設計選擇 | 核心程式 |
|---|---|---|
| 正常過彎也會傾斜 | 結合傾角持續時間、動態變化與靜止狀態，保留倒數及手動解除 | [感測融合](firmware/SmartHelmet_HUD_BLE_v4/ImuProcessor.h) · [警報狀態機](firmware/SmartHelmet_HUD_BLE_v4/FallAlarm.h) |
| GPS 突然跳到隔壁街道 | 先判斷定位品質與跳點，再進行路線匹配 | [GPS 品質](smart_helmet_app/lib/services/navigation/gps_quality_manager.dart) · [路線匹配](smart_helmet_app/lib/services/navigation/route_matcher.dart) |
| 長途錄製可能遭中斷 | 每累積 250 點分片寫入 SQLite，保留未完成的騎乘草稿 | [資料庫服務](smart_helmet_app/lib/services/database/local_database_service.dart) |
| 手機換網或筆電睡眠 | 重新探索裝置、建立通道並再次驗證身分，拒絕過期回呼 | [跨裝置連動](smart_helmet_app/lib/services/sync/cross_device_sync_service.dart) · [連線測試](smart_helmet_app/test/cross_device_sync_test.dart) |

## 如果按取消的瞬間，倒數剛好歸零？

在電腦上執行安全帽的警報程式，模擬持續傾斜。第 2.2 秒開始倒數，到了第 17.2 秒，兩組測試的結果分開了。

| 同一時刻收到的輸入 | 程式進入的狀態 |
|---|---|
| 倒數到期 | 啟動警報 |
| 倒數到期，同時收到按鍵訊號 | 優先取消，等待扶正 |

[看四組對照實驗與硬體訊號圖](docs/hardware.md) · [查看測試程式](firmware/tests/alarm_scenarios.cpp)

## 一個可以重現的改善

把手機縮到 **360 × 640**、字體放大至 **1.35 倍**，再模擬連接四頂名稱很長的安全帽，原先的裝置選單會向下溢出 **352 像素**。改用可捲動的安全區域後，測試會捲到第四頂、按下「設為主」，最後核對被選中的裝置 ID。這讓測試同時驗證畫面和操作結果。

[查看介面實作](smart_helmet_app/lib/features/dashboard/dashboard_page.dart) · [查看可執行的回歸測試](smart_helmet_app/test/runtime_lifecycle_test.dart)

## 驗證範圍

2026-12-14 加入 GPS 診斷、同步回放與智慧模式後，開發版及公開副本的 Flutter 測試均為 **144 / 144 通過**。公開副本兩項靜態分析皆為零問題，另通過 9 組韌體核心測試及 4 組警報模擬。

以下保留原版本的歷史基準。

App **4.5.2+23** · 韌體 **4.4.0** · 2026-12-12

| 檢查 | 結果 | 能說明的事 |
|---|---|---|
| Flutter 與 Dart 靜態分析 | 0 issues | App 與中繼程式通過分析 |
| Flutter 自動化測試 | 129 / 129 通過 | 涵蓋資料庫、定位、導航、通訊與 UI，含模擬裝置及本機回環測試 |
| C++ 核心測試 | 9 組通過 | 在電腦驗證韌體邏輯、封包與取消鍵優先權 |
| 平台建置 | Android、iOS、macOS | 開發版已完成三平台 Release 編譯，iOS 未簽署。公開副本另驗證 Android arm64 |

**仍待驗證**　實體四帽同時連線、長途道路測試、真實換網、鎖屏喚醒及持續耗電。此專題為輔助提醒原型，尚未取得事故辨識準確率或安全認證。位置分享與簡訊草稿需由使用者確認，汽車參考路線不代表機車合法通行。

本專題開發過程使用 AI 工具協助程式實作、除錯、測試與文件整理。公開內容保留程式與可重現的測試，排除個人金鑰、裝置簽署資訊、正式更新設定與實際騎乘紀錄。
