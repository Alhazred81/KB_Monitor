/**
 * @file wifi_sta.cpp
 * @brief Wi-Fi Station (STA) management, network scanning, ESP-NOW channel sync, and NVS credential storage.
 *
 * Handles asynchronous Wi-Fi STA connection attempts, automatic fallback to ESP-NOW STA mode
 * on timeout or link loss, periodic connection watchdog checks, AP configuration helpers,
 * and a 5-slot MRU saved Wi-Fi network list persisted in NVS Preferences.
 */

#include "wifi_sta.h"
#include "connections.h"
#include <Preferences.h>
#include <esp_wifi.h>

/// Global Wi-Fi STA connection state machine and IP/error status.
WifiStaState gSta;
/// Deduplicated results from the most recent Wi-Fi scan.
ScannedNet gScanResults[MAX_SCAN_RESULTS];
int gScanCount = 0;
unsigned long gLastScan = 0;
unsigned long gLastStaCheck = 0;

/// Active ESP-NOW / AP radio channel shared across wireless subsystems.
extern uint8_t gApChannel;

/**
 * @brief Tears down any STA association, pins the radio to `gApChannel`, and re-initializes ESP-NOW.
 */
static void fallbackToEspNowSta() {
  WiFi.disconnect(true);
  WiFi.mode(WIFI_STA);
  esp_wifi_set_channel(gApChannel, WIFI_SECOND_CHAN_NONE);
  #if CURRENT_DEVICE_ROLE == ROLE_SERVER
    initServerEspNow();
  #endif
}

/**
 * @brief Performs a blocking Wi-Fi scan (including hidden SSIDs) and deduplicates by SSID.
 *        When duplicate BSSIDs share an SSID, retains the entry with the strongest RSSI.
 */
void wifiScan() {
  Serial.println(F("[WIFISTA] Halozatok keresese..."));
  int n = WiFi.scanNetworks(false, true);
  gScanCount = 0;
  for (int i = 0; i < n && gScanCount < MAX_SCAN_RESULTS; i++) {
    String ssid = WiFi.SSID(i);
    if (ssid.length() == 0) continue;

    // Deduplicate mesh/repeater APs sharing the same SSID, keeping the strongest signal.
    bool dup = false;
    for (int j = 0; j < gScanCount; j++) {
      if (gScanResults[j].ssid == ssid) {
        dup = true;
        if (WiFi.RSSI(i) > gScanResults[j].rssi) {
          gScanResults[j].rssi = WiFi.RSSI(i);
          gScanResults[j].channel = WiFi.channel(i);
        }
        break;
      }
    }
    if (dup) continue;
    gScanResults[gScanCount].ssid    = ssid;
    gScanResults[gScanCount].rssi    = WiFi.RSSI(i);
    gScanResults[gScanCount].secure  = (WiFi.encryptionType(i) != WIFI_AUTH_OPEN);
    gScanResults[gScanCount].channel = WiFi.channel(i);
    gScanCount++;
  }
  WiFi.scanDelete();
  gLastScan = millis();
}

/**
 * @brief Initiates an asynchronous Wi-Fi STA connection attempt to the specified network.
 */
void wifiStaConnect(const String& ssid, const String& pass) {
  gSta.targetSSID = ssid;
  gSta.targetPass = pass;
  gSta.mode = NetMode::STA_CONNECTING;
  gSta.connectStarted = millis();
  gSta.lastError = "";

  WiFi.disconnect(false, true);
  delay(100);
  WiFi.mode(WIFI_STA);
  WiFi.begin(ssid.c_str(), pass.length() ? pass.c_str() : NULL);
}

/**
 * @brief Drives the `STA_CONNECTING` state machine from the main loop.
 *
 * On association success, synchronizes `gApChannel` and ESP-NOW to the router's channel,
 * starts SNTP time sync, and saves credentials. On timeout, falls back to ESP-NOW STA mode.
 */
void wifiStaLoop() {
  if (gSta.mode != NetMode::STA_CONNECTING) return;
  wl_status_t st = WiFi.status();

  if (st == WL_CONNECTED) {
    gSta.mode = NetMode::STA_CONNECTED;
    gSta.ip = WiFi.localIP().toString();
    Serial.println("\n[WIFISTA] >>> SIKERES CSATLAKOZAS! <<<");

    uint8_t currentChannel = WiFi.channel();
    Serial.printf("[WIFISTA] Aktiv kozos csatorna: %d\n", currentChannel);

    // Synchronize the ESP-NOW radio channel to match the connected router's channel.
    gApChannel = currentChannel;

    #if CURRENT_DEVICE_ROLE == ROLE_SERVER
      initServerEspNow();
    #endif

    ntpStart();
    saveStaCreds(gSta.targetSSID, gSta.targetPass);
    addSavedWifi(gSta.targetSSID, gSta.targetPass);
    return;
  }

  if (millis() - gSta.connectStarted > STA_CONNECT_TIMEOUT_MS) {
    Serial.println(F("[WIFISTA] Csatlakozas idotullepes, vissza ESP-NOW STA modba."));
    gSta.mode = NetMode::STA_FAILED;
    gSta.lastError = "Nem sikerult csatlakozni (" + gSta.targetSSID + ") - idotullepes vagy hibas jelszo.";
    gSta.lastAttempt = millis();

    fallbackToEspNowSta();
  }
}

/**
 * @brief Attempts to auto-connect using previously stored STA credentials from NVS, if present.
 */
void wifiStaTryAutoConnect() {
  String ssid = loadStaSSID();
  if (ssid.length() == 0) return;
  String pass = loadStaPass();
  wifiStaConnect(ssid, pass);
}

/**
 * @brief Temporarily suspends STA mode and restores ESP-NOW STA operation without erasing credentials.
 */
void wifiSuspendSta() {
  gSta.mode = NetMode::AP;
  gSta.ip = "";
  fallbackToEspNowSta();
}

/**
 * @brief Clears stored STA credentials and reverts to ESP-NOW STA operation.
 */
void wifiStaDisconnect() {
  clearStaCreds();
  wifiSuspendSta();
}

/**
 * @brief Periodically (every 10 s) verifies STA link health and falls back to ESP-NOW on disconnect.
 */
void wifiStaWatchdog() {
  if (gSta.mode != NetMode::STA_CONNECTED) return;
  if (millis() - gLastStaCheck < 10000) return;
  gLastStaCheck = millis();

  wl_status_t st = WiFi.status();
  if (st != WL_CONNECTED) {
    Serial.printf("\n[WIFISTA] KAPCSOLAT ELVESZETT! WiFi.status kod: %d\n", st);
    gSta.mode = NetMode::AP;
    gSta.ip = "";
    gSta.lastError = "A WiFi kapcsolat megszakadt (" + gSta.targetSSID + "). Hiba: " + String(st);

    fallbackToEspNowSta();
  }
}

// --- Compatibility AP configuration helpers (NVS) ---

/**
 * @brief Loads the SoftAP SSID from NVS, migrating empty or legacy `"KB-teszt*"` names to default.
 */
String loadApSSID() {
  Preferences prefs;
  prefs.begin("wifi_cfg", true);
  String ssid = prefs.getString("ap_ssid", "kaptarserver_AP");
  prefs.end();
  if (ssid.startsWith("KB-teszt") || ssid == "") {
    ssid = "kaptarserver_AP";
    saveApSSID(ssid);
  }
  return ssid;
}

/**
 * @brief Persists the SoftAP SSID to NVS (`wifi_cfg`).
 */
void saveApSSID(const String& ssid) {
  Preferences prefs;
  prefs.begin("wifi_cfg", false);
  prefs.putString("ap_ssid", ssid);
  prefs.end();
}

/**
 * @brief Persists full SoftAP settings (SSID, password, channel, hidden flag) to NVS (`wifi_cfg`).
 */
void saveApConfig(const String& ssid, const String& pass, uint8_t channel, bool apHide) {
  Preferences prefs;
  prefs.begin("wifi_cfg", false);
  prefs.putString("ap_ssid", ssid);
  prefs.putString("ap_pass", pass);
  prefs.putInt("ap_channel", channel);
  prefs.putBool("ap_hide", apHide);
  prefs.end();
}

/**
 * @brief Loads the SoftAP hidden-SSID flag from NVS (`wifi_cfg`).
 */
bool loadApHide() {
  Preferences prefs;
  prefs.begin("wifi_cfg", true);
  bool hide = prefs.getBool("ap_hide", false);
  prefs.end();
  return hide;
}

// --- Saved Networks List Management (5-slot NVS ring/MRU) ---

/**
 * @brief Adds or updates a Wi-Fi network in the 5-slot NVS saved list (`wifi_list`).
 *
 * Updates the password in place if `ssid` already exists; otherwise shifts entries down
 * and inserts the new network at slot 0.
 */
void addSavedWifi(const String& ssid, const String& pass) {
  if (ssid.isEmpty()) return;
  Preferences prefs;
  prefs.begin("wifi_list", false);

  bool found = false;
  for (int i = 0; i < 5; i++) {
    if (prefs.getString(("s" + String(i)).c_str(), "") == ssid) {
      if (pass.length() > 0) prefs.putString(("p" + String(i)).c_str(), pass);
      found = true;
      break;
    }
  }
  if (!found) {
    // Shift existing slots [0..3] down to [1..4] and store the newest network at slot 0.
    for (int i = 3; i >= 0; i--) {
      prefs.putString(("s" + String(i + 1)).c_str(), prefs.getString(("s" + String(i)).c_str(), ""));
      prefs.putString(("p" + String(i + 1)).c_str(), prefs.getString(("p" + String(i)).c_str(), ""));
    }
    prefs.putString("s0", ssid);
    prefs.putString("p0", pass);
  }
  prefs.end();
}

/**
 * @brief Returns a JSON array string containing all non-empty saved SSIDs from NVS.
 */
String getSavedWifiJson() {
  Preferences prefs;
  prefs.begin("wifi_list", true);
  String json = "[";
  bool first = true;
  for (int i = 0; i < 5; i++) {
    String s = prefs.getString(("s" + String(i)).c_str(), "");
    if (s.length() > 0) {
      if (!first) json += ",";
      json += "\"" + s + "\"";
      first = false;
    }
  }
  json += "]";
  prefs.end();
  return json;
}

/**
 * @brief Retrieves the saved password for `ssid` from NVS (`wifi_list`), or `""` if not found.
 */
String getSavedWifiPass(const String& ssid) {
  Preferences prefs;
  prefs.begin("wifi_list", true);
  String pass = "";
  for (int i = 0; i < 5; i++) {
    if (prefs.getString(("s" + String(i)).c_str(), "") == ssid) {
      pass = prefs.getString(("p" + String(i)).c_str(), "");
      break;
    }
  }
  prefs.end();
  return pass;
}