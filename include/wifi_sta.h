/**
 * @file wifi_sta.h
 * @brief Wi-Fi Station (STA) connection manager, network scanner, ESP-NOW channel sync, and NVS network history.
 *
 * Handles asynchronous STA connection attempts, automatic fallback to pure ESP-NOW STA channel
 * listening on failure/disconnect, AP compatibility settings, and a 5-slot MRU saved Wi-Fi list
 * in NVS (`wifi_cfg` / `wifi_list`).
 */
#pragma once
#include <Arduino.h>
#include <WiFi.h>
#include "config.h"
#include "crypto.h"
#include "time_mgr.h"

/**
 * @brief Current Wi-Fi operating mode of the gateway station state machine.
 */
enum class NetMode {
  AP,             ///< Idle/fallback ESP-NOW STA mode on `gApChannel` (not associated with a router).
  STA_CONNECTING, ///< Asynchronous `WiFi.begin()` association in progress.
  STA_CONNECTED,  ///< Connected to a router with an assigned IPv4 address.
  STA_FAILED      ///< Connection timed out (`STA_CONNECT_TIMEOUT_MS`) and reverted to ESP-NOW STA.
};

/**
 * @brief Runtime state for Wi-Fi station association and diagnostics.
 */
struct WifiStaState {
  NetMode mode = NetMode::AP;       ///< Current network state.
  String  targetSSID  = "";         ///< SSID of the active or most recent connection attempt.
  String  targetPass  = "";         ///< Password of the active or most recent connection attempt.
  unsigned long connectStarted = 0; ///< `millis()` timestamp when `wifiStaConnect()` began.
  unsigned long lastAttempt    = 0; ///< `millis()` timestamp of the last failed connection attempt.
  String  lastError = "";           ///< Human-readable error message from timeout or disconnect.
  String  ip = "";                  ///< Assigned local IPv4 string when `STA_CONNECTED`.
};

extern WifiStaState gSta; ///< Global Wi-Fi station state.

/**
 * @brief Deduplicated entry describing a discovered Wi-Fi access point from `wifiScan()`.
 */
struct ScannedNet {
  String ssid;    ///< Network SSID (non-empty).
  int rssi;       ///< Strongest observed signal strength (dBm).
  bool secure;    ///< True if encryption != `WIFI_AUTH_OPEN`.
  int channel;    ///< RF channel of the strongest AP for this SSID.
};

#define MAX_SCAN_RESULTS 15
extern ScannedNet gScanResults[MAX_SCAN_RESULTS]; ///< Deduplicated scan result buffer.
extern int gScanCount;                            ///< Valid entries populated in `gScanResults`.
extern unsigned long gLastScan;                   ///< `millis()` timestamp of the last completed scan.

/**
 * @brief Performs a blocking Wi-Fi scan (including hidden networks), deduplicating SSIDs by strongest RSSI.
 */
void wifiScan();

/**
 * @brief Begins an asynchronous `WIFI_STA` connection to @p ssid / @p pass and sets mode to `STA_CONNECTING`.
 */
void wifiStaConnect(const String& ssid, const String& pass);

/**
 * @brief Polls connection progress while `STA_CONNECTING`: syncs `gApChannel`, re-inits ESP-NOW (`ROLE_SERVER`),
 *        starts NTP, and saves credentials on success; falls back to ESP-NOW STA on timeout.
 */
void wifiStaLoop();

/**
 * @brief Attempts automatic connection using stored STA credentials (`loadStaSSID()` / `loadStaPass()`).
 */
void wifiStaTryAutoConnect();

/**
 * @brief Suspends router STA association without erasing saved credentials and reverts to ESP-NOW STA mode.
 */
void wifiSuspendSta();

/**
 * @brief Clears stored STA credentials (`clearStaCreds()`) and suspends STA mode.
 */
void wifiStaDisconnect();

/**
 * @brief Checks `WiFi.status()` every 10 s while `STA_CONNECTED` and falls back to ESP-NOW STA if disconnected.
 */
void wifiStaWatchdog();

// --- AP & Saved Network List Management (NVS) ---
/**
 * @brief Loads the compatibility AP SSID from NVS (`wifi_cfg`), replacing legacy `"KB-teszt*"` defaults.
 */
String loadApSSID();
void saveApSSID(const String& ssid); ///< Persists the AP SSID to NVS (`wifi_cfg`).
void saveApConfig(const String& ssid, const String& pass, uint8_t channel, bool hide); ///< Saves AP SSID, pass, channel, and hidden flag to NVS.
bool loadApHide(); ///< Returns the persisted AP hidden-SSID flag from NVS (`wifi_cfg`).

/**
 * @brief Inserts or updates @p ssid / @p pass in the 5-entry MRU NVS list (`wifi_list`).
 */
void addSavedWifi(const String& ssid, const String& pass);

/**
 * @brief Returns saved Wi-Fi SSIDs from NVS (`wifi_list`) formatted as a JSON string array.
 */
String getSavedWifiJson();

/**
 * @brief Looks up the saved password for @p ssid in NVS (`wifi_list`), returning `""` if not found.
 */
String getSavedWifiPass(const String& ssid);