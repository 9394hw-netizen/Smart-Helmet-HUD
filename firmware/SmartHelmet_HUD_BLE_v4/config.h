#pragma once
#include <stdint.h>

// ==================== Smart Helmet HUD V4 硬體組態 ====================
// 僅放置硬體差異設定（本實體板實測 OLED 為 0.96 吋 128x64，蜂鳴器為有源型）
constexpr bool SIMULATION = false;
constexpr int OLED_HEIGHT = 64;
// true: 有源蜂鳴器（直流電位控制）；false: 無源壓電蜂鳴器（2000 Hz 方波）
constexpr bool BUZZER_ACTIVE = true;

// BLE 裝置廣播名稱（維持 Helmet-S3 以確保與舊版 App 搜尋完全相容）
constexpr char BLE_DEVICE_NAME[] = "Helmet-S3";

// 韌體版本號（v4.4.0：支援兩台 BLE 裝置同時連線）
constexpr uint8_t FW_VERSION_MAJOR = 4;
constexpr uint8_t FW_VERSION_MINOR = 4;
constexpr uint8_t FW_VERSION_PATCH = 0;

// ==================== 硬體擴充開關（強制預設停用，不得影響現有安全帽） ====================
// 目前硬體尚未配置電池分壓 ADC 電路，絕不虛構電量百分比
constexpr bool HAS_BATTERY_ADC = false;
// ESP32-S3-CAM 相機與 Wi-Fi 擴充模組預設停用，避免搶佔 PSRAM / GPIO / 電力
constexpr bool ENABLE_HW_EXPANSION_CAMERA = false;
constexpr bool ENABLE_HW_EXPANSION_WIFI = false;
constexpr bool ENABLE_HW_EXPANSION_EXTERNAL_BRAKE_LED = false;
