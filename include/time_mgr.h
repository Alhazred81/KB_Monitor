/**
 * @file time_mgr.h
 * @brief System RTC time synchronization via Wi-Fi SNTP with cellular modem (`AT+CCLK?`) fallback.
 *
 * Configures CET/CEST timezone rules, synchronizes the ESP32 RTC to accurate UTC epoch
 * (accounting for the quarter-hour timezone offset in `+CCLK` responses so `0xBEE5` BLE
 * TOTP verification stays accurate), and keeps a formatted local timestamp string updated.
 */
//time_mgr.h

#pragma once
#include <Arduino.h>
#include <WiFi.h>
#include <time.h>

/**
 * @brief Legacy declaration for syncing modem clock from system time (currently unimplemented).
 */
bool modemSetTimeFromSystem();

/**
 * @brief Runtime state for NTP / cellular network time synchronization.
 */
struct TimeState {
  bool started = false;          ///< True after `ntpStart()` has configured SNTP and timezone.
  bool synced = false;           ///< True once valid wall-clock time has been obtained.
  unsigned long lastCheck = 0;   ///< `millis()` timestamp of the last sync attempt or clock refresh.
  String localTime = "-";        ///< Cached formatted local time (`"YYYY-MM-DD HH:MM:SS"` or `"-"`).
};

extern TimeState gTime;          ///< Global time synchronization state instance.

/**
 * @brief Reads the ESP32 RTC and formats the current local time as `"YYYY-MM-DD HH:MM:SS"` (or `"-"` if unset).
 */
String formatLocalTime();

/**
 * @brief Initializes ESP32 SNTP clients (`pool.ntp.org`, `time.nist.gov`, `time.google.com`) and sets CET/CEST TZ.
 */
void ntpStart();

/**
 * @brief Non-blocking loop updating `gTime.localTime` once synced, or falling back to modem `AT+CCLK?` every 10 s.
 */
void ntpLoop();