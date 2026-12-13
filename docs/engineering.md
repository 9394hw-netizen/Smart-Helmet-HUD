# 從斷線、資料量與錯誤操作看系統設計

[回到作品首頁](../README.md) · [執行測試](getting-started.md)

## 01　什麼功能應該留在安全帽上？

地圖與導航需要較多運算和網路資源，交由手機處理。傾倒倒數和取消警報有另一個限制，即使手機關機，騎士仍需要操作。因此 ESP32-S3 自行讀取感測器、管理警報狀態，並直接連接實體按鍵、蜂鳴器與 OLED。

這個分工也帶來資料有效期的問題。如果手機在路口前中斷，繼續顯示最後一個轉向箭頭可能造成誤解。韌體會依連線狀態與導航訊息有效期清除舊提示。

- [狀態機與按鍵處理](../firmware/SmartHelmet_HUD_BLE_v4/FallAlarm.h)
- [韌體主程式](../firmware/SmartHelmet_HUD_BLE_v4/SmartHelmet_HUD_BLE_v4.ino)
- [C++ 狀態與通訊測試](../firmware/tests/test_firmware_v4.cpp)

## 02　如何防止一台裝置拖住整個探索流程？

Android 的區網服務探索採用串行解析。如果第一筆沒有回呼，後面的裝置就會一直排隊。加入逾時後，還要處理另一種情況，即過期的成功回呼可能比下一筆結果更晚抵達。

| 時間順序 | 測試操作 | 預期結果 |
|---|---|---|
| 1 | 依序加入 A、B、C | 先處理 A |
| 2 | A 逾時，B 同步拋出例外 | 嘗試 C |
| 3 | A 的舊結果抵達 | 拒絕舊結果，保留 C 的計時器 |
| 4 | C 解析成功 | 只交付 C 一次，釋放計時器 |

實作以每筆工作的計時器物件辨識目前工作，使用 6 秒逾時、32 筆等候上限。測試可直接觸發計時器，避免每次等待真實網路逾時。

[串行解析器](../smart_helmet_app/android/app/src/main/kotlin/tw/smarthelmet/smart_helmet_hud/SerialResolver.kt) · [Kotlin 回歸測試](../smart_helmet_app/scripts/tests/SerialResolverTest.kt)

## 03　長途騎乘為什麼要分段儲存？

將整趟路線反覆寫成單一 JSON，寫入成本會隨行程增加。錄製端改以 250 點為分片門檻，將已寫入的路線與尚未完成的草稿分開管理。啟動時會核對草稿與實際落盤的點數。

歷史紀錄也可能一次載入多趟路線。軌跡 JSON 合計達 65,536 個 UTF-16 碼元時，由 Dart Isolate 處理解碼。回歸測試用 3,200 點軌跡及一筆破損 JSON 檢查順序、分段與摘要是否保留。

[騎乘控制器](../smart_helmet_app/lib/providers/helmet_app_provider.dart) · [資料庫測試](../smart_helmet_app/test/local_database_sync_test.dart) · [大量軌跡測試](../smart_helmet_app/test/system_runtime_test.dart)

## 下一輪實驗

固定同一組硬體、電量與錄製時間，分別測試前景導航、鎖屏錄製、長時間待機三種情境。每次記錄耗電、記憶體峰值、斷線次數與重新取得有效資料所需時間。另需透過可控的台架實驗區分一般傾斜、緩慢放下與異常衝擊，才能評估誤報率。
