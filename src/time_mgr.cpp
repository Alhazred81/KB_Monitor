// time_mgr.cpp
#include <Arduino.h>
#include <sys/time.h>
#include <time.h>
#include "time_mgr.h"
#include "modem_mgr.h" // A gModem.ready eléréséhez

extern ModemState gModem;

TimeState gTime;

String formatLocalTime() {
  struct tm tmInfo;
  // Kiolvassuk az ESP32 belső RTC-jét
  if(!getLocalTime(&tmInfo, 20)) return "-";

  char buf[32];
  strftime(buf, sizeof(buf), "%Y-%m-%d %H:%M:%S", &tmInfo);
  return String(buf);
}

void ntpStart() {
  Serial.println(F("[TIME] Időszinkronizáció indítása (Wi-Fi NTP + Modem fallback)..."));
  gTime.started = true;
  gTime.synced = false;
  gTime.lastCheck = 0;

  // Beállítjuk az ESP32 saját SNTP kliensét és a hazai időzónát (CET/CEST)
  configTime(3600, 3600, "pool.ntp.org", "time.nist.gov", "time.google.com");
  setenv("TZ", "CET-1CEST,M3.5.0,M10.5.0/3", 1);
  tzset();
}

void ntpLoop() {
  if(!gTime.started) return;

  // Ha már megtörtént a szinkron, másodpercenként csak a szöveges változót frissítjük az RTC-ből
  if (gTime.synced) {
    if(millis() - gTime.lastCheck > 1000UL) {
      gTime.lastCheck = millis();
      String now = formatLocalTime();
      if(now != "-") gTime.localTime = now;
    }
    return;
  }

  // 1. Elsődleges próbálkozás: ESP32 beépített SNTP (ha van aktív Wi-Fi / internet)
  struct tm tmInfo;
  if (getLocalTime(&tmInfo, 5)) {
    gTime.synced = true;
    gTime.localTime = formatLocalTime();
    Serial.println("[TIME] Időszinkron OK (Wi-Fi NTP-ről): " + gTime.localTime);
    return;
  }

  // 2. Másodlagos próbálkozás: Modem hálózati ideje (AT+CCLK), ha a modem kész van
  if (!gModem.ready) return;

  // Szinkronizáció előtt 10 másodpercenként próbálkozunk a modemmel
  if(millis() - gTime.lastCheck < 10000UL) return;
  gTime.lastCheck = millis();

  // Lekérjük a mobilhálózat idejét
  String resp = modemAtQuery("AT+CCLK?", 1500);
  
  // Parse: +CCLK: "26/08/27,07:43:54+08"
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

    // A +CCLK válasz végén szereplő negyedórás időzóna-eltolás figyelembevétele (pl. +08 = +2 óra UTC-hez képest),
    // hogy az ESP32 RTC valódi UTC epoch-ra álljon (pontos 0xBEE5 BLE TOTP ellenőrzés!).
    int tzOffsetSec = 0;
    if (cclk.length() >= 20) {
      char signChar = cclk.charAt(17);
      if (signChar == '+' || signChar == '-') {
        int quarters = cclk.substring(18, 20).toInt();
        tzOffsetSec = quarters * 900 * (signChar == '+' ? 1 : -1);
      }
    }

    // UTC epoch számítása (időzóna-független civil-from-days formula)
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
    if (utcEpoch > 1704067200L) {
      struct timeval tv = { .tv_sec = utcEpoch, .tv_usec = 0 };
      settimeofday(&tv, NULL);

      gTime.synced = true;
      gTime.localTime = formatLocalTime();
      Serial.println("[TIME] Időszinkron OK (Modemről, UTC korrigálva): " + gTime.localTime);
    }
  }
}