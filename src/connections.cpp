/**
 * @file connections.cpp
 * @brief Server-side radio transport (ESP-NOW and SX1262 LoRa) and telemetry routing.
 *
 * Handles authenticated/encrypted KBR2 packet reception over ESP-NOW (via a
 * non-blocking FreeRTOS RX queue) and 868 MHz LoRa, dispatches decoded JSON or
 * binary HiveDataMsg telemetry into the RAM node cache (`gRadioNodes`), forwards
 * movement/tilt alarms and syrup refill requests, and returns encrypted `comm_ack`
 * responses carrying synchronized time, SZTOJ pump-hold directives, and paginated
 * BLE keyring chunks.
 */

#include "connections.h"
#include "config.h"
#include "diag_log.h"
#include "syrup_manager.h"
#include "ble_comm.h"
#include "radio_crypto.h"
#include <WiFi.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include <RadioLib.h>
#include <SPI.h>
#include <Preferences.h>
#include <esp_wifi.h>
#include <time.h>

/**
 * @brief Returns the current Unix UTC timestamp if the system clock is synced (> 2024-01-01).
 *
 * @return Synchronized epoch seconds, or 0 if NTP/modem time has not synced yet.
 */
static uint32_t getCurrentSyncedUnixTimestamp() {
    time_t nowUtc = time(nullptr);
    return (nowUtc > 1704067200L) ? static_cast<uint32_t>(nowUtc) : 0U;
}

extern uint8_t gApChannel;

// ─── Global Variables Used During Monitor Pairing ───────────
volatile bool gPairingMode = false;
volatile uint8_t gNewlyPairedMonitorId = 0;
String gRegMacAddress = "";

// ─── Diagnostic Log and In-Memory Node Cache ────────────────
static String gRadioLog = "";
RadioNodeState gRadioNodes[MAX_RADIO_NODES];
int gRadioNodeCount = 0;

/**
 * @brief Returns the accumulated recent radio activity log string.
 */
String getRadioLog() { return gRadioLog; }

/**
 * @brief Clears the in-memory radio activity log buffer.
 */
void clearRadioLog() { gRadioLog = ""; }

// ─── Dedicated ESP-NOW Ring Buffer ──────────────────────────
#define MAX_ESP_NOW_LOGS 15
static String espNowLogs[MAX_ESP_NOW_LOGS];
static int espNowLogHead = 0;
static int espNowLogCount = 0;

/**
 * @brief Loads the persisted ESP-NOW Wi-Fi channel from NVS (`wifi_cfg`), defaulting to 1.
 *
 * @return Saved channel number (1-13).
 */
uint8_t loadSavedEspNowChannel() {
    Preferences prefs;
    prefs.begin("wifi_cfg", true);
    uint8_t ch = prefs.getUChar("esp_channel", 1);
    prefs.end();
    return ch;
}

/**
 * @brief Persists the active ESP-NOW Wi-Fi channel to NVS (`wifi_cfg`).
 *
 * @param ch Wi-Fi channel number to store.
 */
void saveEspNowChannel(uint8_t ch) {
    Preferences prefs;
    prefs.begin("wifi_cfg", false);
    prefs.putUChar("esp_channel", ch);
    prefs.end();
}

/**
 * @brief Appends a timestamped entry to the fixed-size ESP-NOW ring log.
 *
 * @param mac  Source node MAC address string.
 * @param info Summary text describing the received packet.
 */
void addEspNowLog(const String& mac, const String& info) {
    unsigned long uptimeSec = millis() / 1000;
    String line = "[" + String(uptimeSec) + "s] MAC: " + mac + " -> " + info;
    espNowLogs[espNowLogHead] = line;
    espNowLogHead = (espNowLogHead + 1) % MAX_ESP_NOW_LOGS;
    if (espNowLogCount < MAX_ESP_NOW_LOGS) espNowLogCount++;
}

/**
 * @brief Serializes the ESP-NOW ring log entries in chronological order as a JSON array.
 *
 * @return JSON array string containing formatted ESP-NOW log lines.
 */
String getEspNowLogsJson() {
    JsonDocument doc;
    JsonArray arr = doc.to<JsonArray>();
    int start = (espNowLogCount < MAX_ESP_NOW_LOGS) ? 0 : espNowLogHead;
    for (int i = 0; i < espNowLogCount; i++) {
        int idx = (start + i) % MAX_ESP_NOW_LOGS;
        arr.add(espNowLogs[idx]);
    }
    String json;
    serializeJson(doc, json);
    return json;
}

/**
 * @brief Prepends a formatted protocol event line to `gRadioLog` and prints it to Serial.
 *
 * Caps `gRadioLog` length to avoid unbounded heap growth.
 *
 * @param proto Radio protocol label (e.g., "ESP-NOW", "LORA").
 * @param mac   Source node MAC address (or error tag).
 * @param info  Event description.
 */
void addLogEntry(const String& proto, const String& mac, const String& info) {
    unsigned long uptimeSec = millis() / 1000;
    String line;
    line.reserve(96);
    line += "[";
    line += String(uptimeSec);
    line += "s][";
    line += proto;
    line += "] MAC: ";
    line += mac;
    line += " | ";
    line += info;
    line += "\n";
    Serial.print(line);
    if (gRadioLog.length() > 1800) {
        gRadioLog.remove(1500);
    }
    gRadioLog = line + gRadioLog;
}

/**
 * @brief Validates that a string strictly matches `XX:XX:XX:XX:XX:XX` hexadecimal MAC syntax.
 *
 * Prevents AT-command or JSON injection via malformed `device_mac` fields.
 *
 * @param s Candidate MAC string.
 * @return true if `s` is exactly 17 characters with colon separators and hex nibbles.
 */
static bool isValidStrictMacFormat(const String& s) {
    if (s.length() != 17) return false;
    for (int i = 0; i < 17; i++) {
        char c = s[i];
        if ((i % 3) == 2) {
            if (c != ':') return false;
        } else {
            bool hex = (c >= '0' && c <= '9') ||
                       (c >= 'A' && c <= 'F') ||
                       (c >= 'a' && c <= 'f');
            if (!hex) return false;
        }
    }
    return true;
}

/**
 * @brief Updates or inserts a node's latest telemetry in the RAM cache (`gRadioNodes`).
 *
 * RES-FW-04: Weight (`weightKg`) and acoustic zero-crossing rate (`audioZcr`) are
 * retained in RAM without LittleFS writes to eliminate flash wear.
 *
 * @param mac            Node MAC address (or virtual identifier like `CAN_NODE_N`).
 * @param temp           Internal temperature in deg C (ignored if non-finite).
 * @param hum            Relative humidity in % (ignored if non-finite).
 * @param vbat           Battery voltage in V (ignored if non-finite).
 * @param reportedKeyVer Last BLE keyring version acknowledged by the node (0 = unchanged).
 * @param weightKg       Hive weight in kg (ignored if negative or non-finite).
 * @param audioZcr       Audio zero-crossing rate in Hz (ignored if negative or non-finite).
 */
// Cache updater (RES-FW-04: keeps weightKg and audioZcr in RAM to avoid LittleFS wear).
void updateNodeRamCache(
    const String& mac,
    float temp,
    float hum,
    float vbat,
    uint32_t reportedKeyVer,
    float weightKg,
    float audioZcr
) {
    for (int i = 0; i < gRadioNodeCount; i++) {
        if (gRadioNodes[i].macAddress == mac) {
            if (isfinite(temp)) gRadioNodes[i].tempInt = temp;
            if (isfinite(hum)) gRadioNodes[i].humidity = hum;
            if (isfinite(vbat)) gRadioNodes[i].vbat = vbat;
            if (isfinite(weightKg) && weightKg >= 0.0f) gRadioNodes[i].weightKg = weightKg;
            if (isfinite(audioZcr) && audioZcr >= 0.0f) gRadioNodes[i].audioZcr = audioZcr;
            gRadioNodes[i].lastSeen = millis();
            if (reportedKeyVer > 0) {
                gRadioNodes[i].knownBleKeyVer = reportedKeyVer;
            }
            return;
        }
    }
    if (gRadioNodeCount < MAX_RADIO_NODES) {
        gRadioNodes[gRadioNodeCount].macAddress = mac;
        gRadioNodes[gRadioNodeCount].tempInt = isfinite(temp) ? temp : 0.0f;
        gRadioNodes[gRadioNodeCount].humidity = isfinite(hum) ? hum : 0.0f;
        gRadioNodes[gRadioNodeCount].vbat = isfinite(vbat) ? vbat : 0.0f;
        gRadioNodes[gRadioNodeCount].weightKg = (isfinite(weightKg) && weightKg >= 0.0f) ? weightKg : 0.0f;
        gRadioNodes[gRadioNodeCount].audioZcr = (isfinite(audioZcr) && audioZcr >= 0.0f) ? audioZcr : 0.0f;
        gRadioNodes[gRadioNodeCount].lastSeen = millis();
        gRadioNodes[gRadioNodeCount].knownBleKeyVer = reportedKeyVer;
        gRadioNodes[gRadioNodeCount].nextKeyChunkPage = 0;
        gRadioNodeCount++;
    }
}

/**
 * @brief Looks up an existing node entry in `gRadioNodes` by MAC address.
 *
 * @param mac Node MAC address string.
 * @return Pointer to matching RadioNodeState, or nullptr if not yet seen.
 */
static RadioNodeState* findNodeInRamCache(const String& mac) {
    for (int i = 0; i < gRadioNodeCount; i++) {
        if (gRadioNodes[i].macAddress == mac) return &gRadioNodes[i];
    }
    return nullptr;
}

SPIClass spiLoRa(FSPI);
SX1262 radio = new Module(LORA_NSS, LORA_DIO1, LORA_RST, LORA_BUSY);
volatile bool loraReceivedFlag = false;

/**
 * @brief DIO1 ISR callback signalling that the SX1262 LoRa radio has received a packet.
 */
#if defined(ESP32)
  IRAM_ATTR
#endif
void setLoraFlag(void) { loraReceivedFlag = true; }

// ─── Shared JSON Telemetry & Command Dispatcher ─────────────

/**
 * @brief Parses and routes an authenticated JSON payload from ESP-NOW or LoRa.
 *
 * Validates `device_mac`, tracks the node's reported BLE keyring version (`kv`),
 * handles local 0xBEE5 boss presence reports (`boss_tag`), syrup refill requests,
 * movement/tilt alarms, and updates `gRadioNodes` for `comm_tel` and `comm_aud` frames.
 *
 * @param payload     Decrypted JSON string.
 * @param protocol    Transport name for logging ("ESP-NOW" or "LORA").
 * @param fallbackMac Authenticated sender MAC used if `device_mac` is absent/invalid.
 */
void processIncomingJson(const String& payload, const String& protocol, const String& fallbackMac) {
    JsonDocument doc;
    DeserializationError error = deserializeJson(doc, payload);

    if (error) {
        addLogEntry(protocol, fallbackMac, "JSON hiba: " + String(error.c_str()));
        return;
    }

    String commType = doc["comm_type"] | doc["t"] | "unknown";
    if (commType == "aud") commType = "comm_aud";
    if (commType == "tel") commType = "comm_tel";

    String rawMac = doc["device_mac"] | doc["m"] | fallbackMac;
    rawMac.trim();
    rawMac.toUpperCase();
    // SEC-FW-04: Strict MAC validation to prevent AT-command and JSON injection.
    String deviceMac = isValidStrictMacFormat(rawMac)
        ? rawMac
        : (isValidStrictMacFormat(fallbackMac) ? fallbackMac : String(""));
    if (deviceMac.length() != 17) {
        addLogEntry(protocol, "INVALID_MAC", "Érvénytelen device_mac elutasítva!");
        return;
    }

    uint32_t reportedKv = doc["kv"] | 0;
    if (reportedKv > 0) {
        RadioNodeState* st = findNodeInRamCache(deviceMac);
        if (st) st->knownBleKeyVer = reportedKv;
    }

    // If a hive monitor detected an authorized 0xBEE5 boss/helper BLE beacon locally during tampering:
    if (doc["boss_tag"].is<const char*>()) {
        String who = doc["boss_tag"].as<String>();
        who.replace("\r", "");
        who.replace("\n", "");
        if (who.length() > 0 && !who.startsWith("static_key:")) {
            activateBossMaintenanceMode(1800, "monitor_ble:" + who);
            addLogEntry(protocol, deviceMac, "Semmi gond – jogosult 0xBEE5 BLE jelenlét a kaptárnál: " + who);
        }
    }

    if (commType == "motion_ok") {
        return;
    }

    // Handle recovery notification when a previously stolen/AirTag-mode monitor reconnects.
    if (doc["stolen_recovered"] == true) {
        addLogEntry(protocol, deviceMac, "VISSZAKERÜLT KAPTÁR! Lopott AirTag jeladó mód leállítva.");
    }

    if (commType == "server_ping") {
        return;
    }

    if (commType == "refill_req" || commType == "szirup_req") {
        String targetTank = doc["tank_id"] | "ABC";
        bool ok = syrupRequestRefill(deviceMac.c_str(), targetTank.c_str());
        addLogEntry(protocol, deviceMac, ok ? "Utántöltés elfogadva (ABC)" : "Utántöltés elutasítva / SZTOJ");
        return;
    }

    if (commType == "alarm" || commType == "tilt_alarm") {
        float tiltDeg = doc["tilt_deg"] | doc["tilt"] | 30.0f;
        String reason = doc["reason"] | "Kaptár elmozdulás / nyitás";
        triggerMonitorMovementAlert(deviceMac, reason, tiltDeg);
        return;
    }

    if (commType != "comm_tel" && commType != "comm_aud") {
        addLogEntry(protocol, deviceMac, "Ismeretlen comm_type: " + commType);
        return;
    }

    bool isTilted = doc["is_tilted"] | false;
    float tiltDeg = doc["tilt_deg"] | doc["tilt"] | 0.0f;
    if (isTilted || fabs(tiltDeg) >= 25.0f) {
        triggerMonitorMovementAlert(deviceMac, "Dőlés (" + String(tiltDeg, 0) + " fok)", tiltDeg);
    }

    String info = "";
    if (commType == "comm_tel") {
        float vbat = doc["sensors"]["power"]["battery_v"] | doc["v"] | 0.0f;
        float temp = doc["sensors"]["sht40"]["temp_c"] | doc["tp"] | 0.0f;
        float hum = doc["sensors"]["sht40"]["humidity_pct"] | doc["hm"] | 0.0f;
        float wt = doc["weight_kg"] | doc["w"] | -1.0f;
        float zcrVal = doc["audio_zcr"] | doc["z"] | -1.0f;

        info = "Akku: " + String(vbat, 2) + "V, Belső Hő: " + String(temp, 1) + "°C";
        updateNodeRamCache(deviceMac, temp, hum, vbat, reportedKv, wt, zcrVal);

        if (doc["sensors"]["feeder_distance_mm"].is<uint16_t>()) {
            uint16_t distMm = doc["sensors"]["feeder_distance_mm"];
            syrupReportFeederLevel(deviceMac.c_str(), distMm);
        } else if (doc["feed_mm"].is<uint16_t>()) {
            uint16_t distMm = doc["feed_mm"];
            syrupReportFeederLevel(deviceMac.c_str(), distMm);
        }
    } else {
        float zcr = doc["audio"]["zcr_hz"] | doc["a"]["z"] | doc["z"] | 0.0f;
        RadioNodeState* st = findNodeInRamCache(deviceMac);
        if (st && isfinite(zcr) && zcr >= 0.0f) {
            st->audioZcr = zcr;
            st->lastSeen = millis();
        }
        info = "Audio csomag érkezett (ZCR: " + String(zcr, 1) + " Hz)";
    }

    // RES-FW-04: All telemetry is kept in RAM (gRadioNodes) instead of >2.1M/yr LittleFS writes.
    addLogEntry(protocol, deviceMac, info);
}

// ─── ESP-NOW Protocol Logic ─────────────────────────────────

/**
 * @brief Builds, encrypts (KBR2), and sends an ESP-NOW `comm_ack` response to a monitor.
 *
 * Includes synchronized epoch time, server RSSI, boss maintenance flag, current BLE
 * keyring version, one paginated BLE key chunk (only when using a custom radio key and
 * node `kv` is stale), Data Mule hive config, and SZTOJ sleep override if applicable.
 * Enforces the 250-byte ESP-NOW frame limit by stripping optional fields if needed,
 * and evicts the oldest ESP-NOW peer when the 20-peer table approaches capacity.
 *
 * @param mac_addr 6-byte destination MAC address.
 * @param rssi     Estimated RSSI of the received uplink packet.
 */
void sendEspNowAck(const uint8_t *mac_addr, int rssi) {
    char macStr[18];
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             mac_addr[0], mac_addr[1], mac_addr[2], mac_addr[3], mac_addr[4], mac_addr[5]);

    JsonDocument ackDoc;
    ackDoc["t"] = "comm_ack";
    ackDoc["sleep_sec"] = 300;
    ackDoc["timestamp"] = getCurrentSyncedUnixTimestamp();
    ackDoc["server_rssi"] = rssi;
    ackDoc["boss_present"] = isBossMaintenanceActive();
    ackDoc["kv"] = getAuthorizedBleKeysVersion();

    // SEC-FW-05 / SEC-FW-02: Only push BLE keyring chunks when a unique AES-256-GCM radio
    // key is provisioned, and never transmit a plain/static BLE key over the air.
    RadioNodeState* nodeSt = findNodeInRamCache(String(macStr));
    uint32_t nodeKv = nodeSt ? nodeSt->knownBleKeyVer : 0;
    if (radioCryptoIsCustomKey() &&
        getAuthorizedBleKeysVersion() > 0 &&
        nodeKv != getAuthorizedBleKeysVersion()) {
        uint8_t page = nodeSt ? nodeSt->nextKeyChunkPage : 0;
        uint8_t totalPages = 0;
        String chunkStr = exportCompactBleKeyChunkJson(nodeKv, page, &totalPages);
        if (chunkStr.length() > 0) {
            JsonDocument chunkDoc;
            if (!deserializeJson(chunkDoc, chunkStr)) {
                ackDoc["kp"] = chunkDoc["kp"];
                ackDoc["kt"] = chunkDoc["kt"];
                ackDoc["k"] = chunkDoc["k"];
                if (nodeSt && totalPages > 0) {
                    nodeSt->nextKeyChunkPage = (page + 1) % totalPages;
                }
            }
        }
    }

    bool cfgLocked = false;
    uint16_t cfgAcousticMin = 60;
    if (getMuleHiveConfig(String(macStr), &cfgLocked, &cfgAcousticMin)) {
        ackDoc["locked"] = cfgLocked;
        ackDoc["acoustic_min"] = cfgAcousticMin;
    }

    uint32_t remSec = 0;
    if (syrupIsMonitorInSztoj(macStr, &remSec)) {
        ackDoc["cmd"] = "sztoj";
        ackDoc["sztoj"] = true;
        ackDoc["sleep_sec"] = remSec > 0 ? remSec : 300;
        Serial.printf("[ESP-NOW SZTOJ] Monitor %s várakoztatva (%ds alvás)\n", macStr, (int)ackDoc["sleep_sec"]);
    }

    String ackPayload;
    serializeJson(ackDoc, ackPayload);

    // Enforce the hard 250-byte ESP-NOW frame cap (leaving room for RADIO_CRYPTO_OVERHEAD).
    static constexpr size_t kMaxEspNowPlain = 250 - RADIO_CRYPTO_OVERHEAD;
    if (ackPayload.length() > kMaxEspNowPlain) {
        ackDoc.remove("static_ble_key");
        ackDoc.remove("locked");
        ackDoc.remove("acoustic_min");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }
    if (ackPayload.length() > kMaxEspNowPlain) {
        ackDoc.remove("k");
        ackDoc.remove("kp");
        ackDoc.remove("kt");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }

    // Register peer dynamically if missing, evicting an old peer near the ESP-NOW limit.
    if (!esp_now_is_peer_exist(mac_addr)) {
        esp_now_peer_num_t pn = {};
        if (esp_now_get_peer_num(&pn) == ESP_OK && pn.total_num >= 18) {
            esp_now_peer_info_t oldPeer = {};
            if (esp_now_fetch_peer(true, &oldPeer) == ESP_OK) {
                esp_now_del_peer(oldPeer.peer_addr);
            }
        }
        esp_now_peer_info_t peerInfo = {};
        memcpy(peerInfo.peer_addr, mac_addr, 6);
        peerInfo.channel = 0;
        peerInfo.encrypt = false;
        esp_now_add_peer(&peerInfo);
    }

    uint8_t sealed[250];
    size_t sealedLen = radioCryptoSeal(
        reinterpret_cast<const uint8_t*>(ackPayload.c_str()),
        ackPayload.length(),
        sealed,
        sizeof(sealed)
    );
    if (sealedLen == 0) {
        Serial.println("[RCRYPT] Hiba az ESP-NOW nyugta titkosításakor!");
        return;
    }

    if (esp_now_send(mac_addr, sealed, sealedLen) != ESP_OK) {
        Serial.println("[ESP-NOW] Hiba a nyugta küldésekor!");
    } else {
        Serial.printf("[ESP-NOW] Titkosított válasz elküldve (%uB, Alvás: %ds)\n",
                      static_cast<unsigned>(sealedLen), (int)ackDoc["sleep_sec"]);
    }
}

#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>

static constexpr size_t ESPNOW_MAX_FRAME_LEN = 250;
static constexpr UBaseType_t ESPNOW_RX_QUEUE_DEPTH = 32;

struct EspNowRxItem {
    uint8_t mac[6];
    uint16_t len;
    uint8_t data[ESPNOW_MAX_FRAME_LEN];
};

static QueueHandle_t sEspNowRxQueue = nullptr;

/**
 * @brief Validates, decrypts, and processes a single queued ESP-NOW frame on Core 1.
 *
 * Rejects unencrypted or forged/replayed frames, binds sender identity to the
 * authenticated MAC inside the KBR2 envelope, dispatches either fixed-size binary
 * `HiveDataMsg` structs or JSON (`knock` pairing / telemetry), and sends `comm_ack`.
 *
 * @param mac_addr     Link-layer 6-byte source MAC address.
 * @param incomingData Raw encrypted ESP-NOW frame bytes.
 * @param len          Frame length in bytes.
 */
static void handleEspNowPacket(const uint8_t *mac_addr, const uint8_t *incomingData, int len) {
    if (!mac_addr || !incomingData || len <= 0) return;

    char macStr[18];
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             mac_addr[0], mac_addr[1], mac_addr[2], mac_addr[3], mac_addr[4], mac_addr[5]);

    int rssi = -65;

    // Verify KBR2 cryptographic envelope and extract authenticated sender MAC.
    uint8_t openedBuf[ESPNOW_MAX_FRAME_LEN];
    if (!radioCryptoIsEnvelope(incomingData, static_cast<size_t>(len))) {
        Serial.printf("[RCRYPT] Titkosítatlan (nem-KBR2) ESP-NOW csomag elutasítva: %s\n", macStr);
        return;
    }
    uint8_t authMac[6] = {0};
    radioCryptoExtractSenderMac(incomingData, static_cast<size_t>(len), authMac);
    size_t decLen = radioCryptoOpen(
        mac_addr,
        incomingData,
        static_cast<size_t>(len),
        openedBuf,
        sizeof(openedBuf)
    );
    if (decLen == 0) {
        Serial.printf("[RCRYPT] Elutasított/hamisított vagy replay ESP-NOW csomag: %s\n", macStr);
        return;
    }
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             authMac[0], authMac[1], authMac[2], authMac[3], authMac[4], authMac[5]);
    const uint8_t* activeData = openedBuf;
    int activeLen = static_cast<int>(decLen);

    // Fast path: fixed-size binary HiveDataMsg telemetry frame.
    if (activeLen == sizeof(HiveDataMsg) && activeData[0] != '{') {
        HiveDataMsg bin;
        memcpy(&bin, activeData, sizeof(HiveDataMsg));
        float vbat = bin.battery_mv / 1000.0f;
        float safeTemp = isfinite(bin.temp_c) ? bin.temp_c : 0.0f;
        float safeHum = isfinite(bin.humidity_pct) ? bin.humidity_pct : 0.0f;
        updateNodeRamCache(String(macStr), safeTemp, safeHum, vbat);
        if (bin.feed_distance_mm > 0) {
            syrupReportFeederLevel(macStr, bin.feed_distance_mm);
        }
        if (bin.reason == WAKE_ALARM_TILT) {
            triggerMonitorMovementAlert(String(macStr), "Bináris dőlés/mozgás riasztás", 30.0f);
        }
        addLogEntry("ESP-NOW", String(macStr),
                    "Bináris telemetria (ID #" + String(bin.monitor_id) +
                    ", Hő: " + String(safeTemp, 1) + "°C, Akku: " + String(vbat, 2) + "V)");
        sendEspNowAck(mac_addr, rssi);
        return;
    }

    String payload = String((char*)activeData, activeLen);
    Serial.printf("[ESP-NOW DIAG] Bejövő tőle: %s | Tartalom: %s\n", macStr, payload.c_str());

    addEspNowLog(String(macStr), "Méret: " + String(activeLen) + "b");

    JsonDocument tempDoc;
    DeserializationError jsonErr = deserializeJson(tempDoc, payload);
    if (!jsonErr) {
        String commType = tempDoc["t"] | tempDoc["comm_type"] | "";
        if (commType == "knock") {
            if (gPairingMode) {
                Serial.printf("[ESP-NOW] Párosítási kérés érkezett: %s\n", macStr);

                JsonDocument ackDoc;
                ackDoc["t"] = "knock_ack";
                String ackPayload;
                serializeJson(ackDoc, ackPayload);

                // Register peer dynamically if missing, evicting an old peer near the ESP-NOW limit.
    if (!esp_now_is_peer_exist(mac_addr)) {
                    esp_now_peer_info_t peerInfo = {};
                    memcpy(peerInfo.peer_addr, mac_addr, 6);
                    peerInfo.channel = 0;
                    peerInfo.encrypt = false;
                    esp_now_add_peer(&peerInfo);
                }

                uint8_t sealedAck[250];
                size_t sealedAckLen = radioCryptoSeal(
                    reinterpret_cast<const uint8_t*>(ackPayload.c_str()),
                    ackPayload.length(),
                    sealedAck,
                    sizeof(sealedAck)
                );
                if (sealedAckLen > 0) {
                    esp_now_send(mac_addr, sealedAck, sealedAckLen);
                }

                gRegMacAddress = String(macStr);
                gNewlyPairedMonitorId = 99;
                gPairingMode = false;

                Serial.println("[ESP-NOW] Párosítás sikeres, knock_ack elküldve!");
            } else {
                Serial.printf("[ESP-NOW] Párosítás elutasítva, nincs aktív párosítási mód (MAC: %s)\n", macStr);
            }
            return;
        }
    }

    String logMsg = "ESP-NOW csomag érkezett (" + String(len) + " bájt) | Nyers: " + payload;
    addLogEntry("ESP-NOW", String(macStr), logMsg);

    processIncomingJson(payload, "ESP-NOW", String(macStr));
    sendEspNowAck(mac_addr, rssi);
}

// Perform only a memcpy and non-blocking queue push inside the Wi-Fi RX callback!
// All JSON parsing, LittleFS access, BLE scans, Ntfy calls, and ACKs run on the main loop() via processEspNowQueue().
/**
 * @brief ESP-NOW Wi-Fi receive callback executed in Wi-Fi task context.
 *
 * Copies valid frames into `sEspNowRxQueue` without blocking so the Wi-Fi driver
 * thread is never stalled by JSON parsing, crypto ACK transmission, or BLE/modem calls.
 *
 * @param mac_addr     Sender 6-byte MAC address.
 * @param incomingData Pointer to received frame payload.
 * @param len          Received frame length in bytes.
 */
void onEspNowReceive(const uint8_t *mac_addr, const uint8_t *incomingData, int len) {
    if (!mac_addr || !incomingData || len <= 0 || len > static_cast<int>(ESPNOW_MAX_FRAME_LEN)) {
        return;
    }
    if (!sEspNowRxQueue) return;

    EspNowRxItem item;
    memcpy(item.mac, mac_addr, 6);
    item.len = static_cast<uint16_t>(len);
    memcpy(item.data, incomingData, static_cast<size_t>(len));
    xQueueSend(sEspNowRxQueue, &item, 0);
}

/**
 * @brief Drains all pending ESP-NOW frames from `sEspNowRxQueue` in the main loop.
 */
void processEspNowQueue() {
    if (!sEspNowRxQueue) return;
    EspNowRxItem item;
    while (xQueueReceive(sEspNowRxQueue, &item, 0) == pdTRUE) {
        handleEspNowPacket(item.mac, item.data, static_cast<int>(item.len));
    }
}

/**
 * @brief Initializes radio crypto, the ESP-NOW RX queue, Wi-Fi channel, and ESP-NOW RX callback.
 */
void initServerEspNow() {
    radioCryptoInit();
    Serial.printf("[WIFI/ESP-NOW] Indítás a szinkronizált %d. csatornán...\n", gApChannel);

    if (!sEspNowRxQueue) {
        sEspNowRxQueue = xQueueCreate(ESPNOW_RX_QUEUE_DEPTH, sizeof(EspNowRxItem));
        if (!sEspNowRxQueue) {
            Serial.println("ESP-NOW RX queue létrehozási HIBA!");
        }
    }

    esp_wifi_set_channel(gApChannel, WIFI_SECOND_CHAN_NONE);

    if (esp_now_init() != ESP_OK) {
        Serial.println("ESP-NOW inicializálás HIBA a szerveren!");
        return;
    }

    esp_now_register_recv_cb((esp_now_recv_cb_t)onEspNowReceive);

    Serial.println("[ESP-NOW] Készen áll a rögzített csatornán.");
}

// ─── LoRa (SX1262) Protocol Logic ──────────────────────────

/**
 * @brief Builds, encrypts (KBR2), and transmits a LoRa `comm_ack` response, then resumes RX.
 *
 * Mirrors the ESP-NOW ACK fields (synced timestamp, RSSI, boss mode, paginated BLE
 * keyring chunk, Data Mule config, and SZTOJ hold) while respecting the 255-byte
 * SX1262 payload ceiling.
 *
 * @param targetMac Target monitor MAC address string.
 * @param rssi      Measured RSSI of the received uplink packet.
 * @return true if the encrypted LoRa packet transmitted successfully.
 */
bool sendLoraAck(const String& targetMac, int rssi) {
    JsonDocument ackDoc;
    ackDoc["comm_type"] = "comm_ack";
    ackDoc["target_mac"] = targetMac;
    ackDoc["sleep_sec"] = 300;
    ackDoc["timestamp"] = getCurrentSyncedUnixTimestamp();
    ackDoc["server_rssi"] = rssi;
    ackDoc["boss_present"] = isBossMaintenanceActive();
    ackDoc["kv"] = getAuthorizedBleKeysVersion();

    RadioNodeState* loraNodeSt = findNodeInRamCache(targetMac);
    uint32_t loraNodeKv = loraNodeSt ? loraNodeSt->knownBleKeyVer : 0;
    if (radioCryptoIsCustomKey() &&
        getAuthorizedBleKeysVersion() > 0 &&
        loraNodeKv != getAuthorizedBleKeysVersion()) {
        uint8_t page = loraNodeSt ? loraNodeSt->nextKeyChunkPage : 0;
        uint8_t totalPages = 0;
        String chunkStr = exportCompactBleKeyChunkJson(loraNodeKv, page, &totalPages);
        if (chunkStr.length() > 0) {
            JsonDocument chunkDoc;
            if (!deserializeJson(chunkDoc, chunkStr)) {
                ackDoc["kp"] = chunkDoc["kp"];
                ackDoc["kt"] = chunkDoc["kt"];
                ackDoc["k"] = chunkDoc["k"];
                if (loraNodeSt && totalPages > 0) {
                    loraNodeSt->nextKeyChunkPage = (page + 1) % totalPages;
                }
            }
        }
    }

    bool cfgLocked = false;
    uint16_t cfgAcousticMin = 60;
    if (getMuleHiveConfig(targetMac, &cfgLocked, &cfgAcousticMin)) {
        ackDoc["locked"] = cfgLocked;
        ackDoc["acoustic_min"] = cfgAcousticMin;
    }

    uint32_t remSec = 0;
    if (syrupIsMonitorInSztoj(targetMac.c_str(), &remSec)) {
        ackDoc["cmd"] = "sztoj";
        ackDoc["sztoj"] = true;
        ackDoc["sleep_sec"] = remSec > 0 ? remSec : 300;
    }

    String ackPayload;
    serializeJson(ackDoc, ackPayload);

    uint8_t sealedLora[255];
    static constexpr size_t kMaxLoraPlain = sizeof(sealedLora) - RADIO_CRYPTO_OVERHEAD;
    if (ackPayload.length() > kMaxLoraPlain) {
        ackDoc.remove("static_ble_key");
        ackDoc.remove("locked");
        ackDoc.remove("acoustic_min");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }
    if (ackPayload.length() > kMaxLoraPlain) {
        ackDoc.remove("k");
        ackDoc.remove("kp");
        ackDoc.remove("kt");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }

    size_t sealedLoraLen = radioCryptoSeal(
        reinterpret_cast<const uint8_t*>(ackPayload.c_str()),
        ackPayload.length(),
        sealedLora,
        sizeof(sealedLora)
    );
    if (sealedLoraLen == 0) {
        Serial.println("[RCRYPT] Hiba a LoRa nyugta titkosításakor!");
        return false;
    }

    int state = radio.transmit(sealedLora, sealedLoraLen);
    radio.startReceive();

    if (state == RADIOLIB_ERR_NONE) {
        Serial.println("[LORA] Nyugta elküldve: " + targetMac);
        return true;
    }
    Serial.printf("[LORA] Hiba a nyugta küldésekor: %d\n", state);
    return false;
}

/**
 * @brief Initializes radio crypto, LittleFS, SPI, and the 868 MHz SX1262 LoRa transceiver.
 *
 * Configures 868.0 MHz, 125 kHz BW, SF9, CR 4/7, RF switch pins, DIO1 interrupt,
 * and enters continuous receive mode.
 *
 * @return true if the SX1262 started receiving successfully.
 */
bool initServerLoRa() {
    radioCryptoInit();
    if (!LittleFS.begin(true)) {
        Serial.println("[FS] LittleFS hiba!");
    }

    spiLoRa.begin(LORA_SCK, LORA_MISO, LORA_MOSI, LORA_NSS);

    int state = radio.begin(868.0, 125.0, 9, 7, 0x12, 14, 8, 1.6, false);
    if (state != RADIOLIB_ERR_NONE) {
        Serial.printf("[LORA] Init hiba: %d\n", state);
        return false;
    }

    radio.setRfSwitchPins(LORA_RXEN, LORA_TXEN);
    radio.setDio1Action(setLoraFlag);

    state = radio.startReceive();
    if (state == RADIOLIB_ERR_NONE) {
        Serial.println(F("[LORA] Készen áll (868 MHz)."));
        return true;
    }
    return false;
}

/**
 * @brief Services incoming SX1262 LoRa packets when `loraReceivedFlag` is raised.
 *
 * Verifies the KBR2 cryptographic envelope, extracts the authenticated sender MAC,
 * decrypts and routes the JSON payload, sends a `comm_ack`, and restarts RX mode.
 */
void handleLoRaReceive() {
    if (loraReceivedFlag) {
        loraReceivedFlag = false;
        uint8_t rawLora[256];
        size_t rxLen = radio.getPacketLength();
        if (rxLen > sizeof(rawLora)) rxLen = sizeof(rawLora);
        int state = (rxLen > 0) ? radio.readData(rawLora, rxLen) : RADIOLIB_ERR_RX_TIMEOUT;

        if (state == RADIOLIB_ERR_NONE && rxLen > 0) {
            if (!radioCryptoIsEnvelope(rawLora, rxLen)) {
                Serial.println("[RCRYPT] Titkosítatlan (nem-KBR2) LoRa csomag elutasítva!");
                radio.startReceive();
                return;
            }
            uint8_t authMac[6] = {0};
            radioCryptoExtractSenderMac(rawLora, rxLen, authMac);
            char authMacStr[18];
            snprintf(authMacStr, sizeof(authMacStr), "%02X:%02X:%02X:%02X:%02X:%02X",
                     authMac[0], authMac[1], authMac[2], authMac[3], authMac[4], authMac[5]);

            uint8_t openedLora[256];
            size_t decLen = radioCryptoOpen(authMac, rawLora, rxLen, openedLora, sizeof(openedLora));
            if (decLen == 0) {
                Serial.println("[RCRYPT] Elutasított/hamisított vagy replay LoRa csomag!");
                radio.startReceive();
                return;
            }
            String payload(reinterpret_cast<const char*>(openedLora), decLen);
            int rssi = radio.getRSSI();
            String senderStr(authMacStr);
            processIncomingJson(payload, "LORA", senderStr);
            sendLoraAck(senderStr, rssi);
        } else if (state == RADIOLIB_ERR_CRC_MISMATCH) {
            addLogEntry("LORA", "UNKNOWN", "CRC hiba a bejövő csomagban.");
        }
        radio.startReceive();
    }
}