/**
 * @file time_mgr.cpp
 * @brief System RTC time synchronization via Wi-Fi SNTP with cellular modem (`AT+CCLK?`) fallback.
 *
 * Configures the ESP32 SNTP client with CET/CEST daylight-saving rules and periodically polls
 * either SNTP or the SIM7000G cellular network clock until synchronized. Ensures the underlying
 * system epoch reflects true UTC so 0xBEE5 BLE TOTP verification remains timezone-accurate.
 */

#include <Arduino.h>
#include <sys/time.h>
#include <time.h>
#include "time_mgr.h"
#include "modem_mgr.h" // Access to gModem.ready

extern ModemState gModem;

/// Global time synchronization state and cached formatted local timestamp.
TimeState gTime;

/**
 * @brief Formats the current ESP32 RTC local time as `"YYYY-MM-DD HH:MM:SS"`.
 * @return Formatted timestamp string, or `"-"` if the RTC is not yet synchronized.
 */
String formatLocalTime() {
  struct tm tmInfo;
  // Read the ESP32 internal RTC with a 20 ms wait timeout.
  if(!getLocalTime(&tmInfo, 20)) return "-";

  char buf[32];
  strftime(buf, sizeof(buf), "%Y-%m-%d %H:%M:%S", &tmInfo);
  return String(buf);
}

/**
 * @brief Starts SNTP time synchronization and configures the Central European timezone (CET/CEST).
 */
void ntpStart() {
  Serial.println(F("[TIME] Időszinkronizáció indítása (Wi-Fi NTP + Modem fallback)..."));
  gTime.started = true;
  gTime.synced = false;
  gTime.lastCheck = 0;

  // Configure ESP32's built-in SNTP client and local timezone (CET/CEST DST transition rules).
  configTime(3600, 3600, "pool.ntp.org", "time.nist.gov", "time.google.com");
  setenv("TZ", "CET-1CEST,M3.5.0,M10.5.0/3", 1);
  tzset();
}

/**
 * @brief Non-blocking time synchronization state machine invoked from the main loop.
 *
 * Once synchronized, refreshes `gTime.localTime` once per second. Before synchronization,
 * checks Wi-Fi SNTP first and falls back to querying the cellular modem clock (`AT+CCLK?`)
 * every 10 seconds once `gModem.ready` is true.
 */
void ntpLoop() {
  if(!gTime.started) return;

  // Once synced, only refresh the cached human-readable timestamp from the RTC every 1 s.
  if (gTime.synced) {
    if(millis() - gTime.lastCheck > 1000UL) {
      gTime.lastCheck = millis();
      String now = formatLocalTime();
      if(now != "-") gTime.localTime = now;
    }
    return;
  }

  // 1. Primary source: ESP32 built-in SNTP (succeeds when Wi-Fi internet access is active).
  struct tm tmInfo;
  if (getLocalTime(&tmInfo, 5)) {
    gTime.synced = true;
    gTime.localTime = formatLocalTime();
    Serial.println("[TIME] Időszinkron OK (Wi-Fi NTP-ről): " + gTime.localTime);
    return;
  }

  // 2. Fallback source: Cellular network clock (AT+CCLK?) once the modem is initialized.
  if (!gModem.ready) return;

  // Throttle modem clock queries to once every 10 seconds while unsynced.
  if(millis() - gTime.lastCheck < 10000UL) return;
  gTime.lastCheck = millis();

  // Query the cellular network time via AT command.
  String resp = modemAtQuery("AT+CCLK?", 1500);
  
  // Expected response format: +CCLK: "26/08/27,07:43:54+08"
  int startIdx = resp.indexOf("\"");
  int endIdx = resp.lastIndexOf("\"");

  if (startIdx != -1 && endIdx != -1 && (endIdx - startIdx >= 17)) {
    String cclk = resp.substring(startIdx + 1, endIdx);

    struct tm t;
    memset(&t, 0, sizeof(struct tm));

    t.tm_year = (cclk.substring(0, 2).toInt() + 2000) - 1900;
    t.tm_mon  = cclk.substring(3, 5).toInt() - 1;
    t.tm_mday = cclk.substring(6, 8).toInt();
    t.tm_hour = cclk.substring(9, 11).toInt();
    t.tm_min  = cclk.substring(12, 14).toInt();
    t.tm_sec  = cclk.substring(15, 17).toInt();
    t.tm_isdst = 0;

    // Account for the trailing quarter-hour timezone offset in +CCLK (e.g., +08 = +2h vs UTC)
    // so the ESP32 RTC epoch is set to true UTC (required for accurate 0xBEE5 BLE TOTP checks).
    int tzOffsetSec = 0;
    if (cclk.length() >= 20) {
      char signChar = cclk.charAt(17);
      if (signChar == '+' || signChar == '-') {
        int quarters = cclk.substring(18, 20).toInt();
        tzOffsetSec = quarters * 900 * (signChar == '+' ? 1 : -1);
      }
    }

    // Compute UTC epoch using a timezone-independent civil-from-days formula (Howard Hinnant).
    int y = t.tm_year + 1900;
    int m = t.tm_mon + 1;
    int d = t.tm_mday;
    if (m <= 2) { y -= 1; m += 12; }
    long days = 365L * y + y / 4 - y / 100 + y / 400 + (153 * m - 457) / 5 + d - 719469L;
    time_t utcEpoch = static_cast<time_t>(days) * 86400L
                    + static_cast<time_t>(t.tm_hour) * 3600L
                    + static_cast<time_t>(t.tm_min) * 60L
                    + static_cast<time_t>(t.tm_sec)
                    - static_cast<time_t>(tzOffsetSec);
    // Sanity-check that epoch is after 2024-01-01 before updating the system clock.
    if (utcEpoch > 1704067200L) {
      struct timeval tv = { .tv_sec = utcEpoch, .tv_usec = 0 };
      settimeofday(&tv, NULL);

      gTime.synced = true;
      gTime.localTime = formatLocalTime();
      Serial.println("[TIME] Időszinkron OK (Modemről, UTC korrigálva): " + gTime.localTime);
    }
  }
}