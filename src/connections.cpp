#include "connections.h"
#include "config.h"
#include <WiFi.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include <RadioLib.h>
#include <SPI.h>
#include <Preferences.h>
#include "web_common.h"
#include <esp_wifi.h>
#include "syrup_manager.h"
#include "ble_comm.h"

unsigned long currentServerTimestamp = 1787680000; 
extern uint8_t gApChannel;

// --- PÁROSÍTÁSHOZ SZÜKSÉGES GLOBÁLIS VÁLTOZÓK ---
volatile bool gPairingMode = false;
volatile uint8_t gNewlyPairedMonitorId = 0;
String gRegMacAddress = "";
// ------------------------------------------------

// ─── WEBES DIAGNOSZTIKA NAPLÓ ÉS RAM GYORSTÁR ───
static String gRadioLog = "";
RadioNodeState gRadioNodes[MAX_RADIO_NODES];
int gRadioNodeCount = 0;

String getRadioLog() { return gRadioLog; }
void clearRadioLog() { gRadioLog = ""; }

// ─── ESP-NOW DEDIKÁLT PUFFER A DIAG Csempéhez ───
#define MAX_ESP_NOW_LOGS 15
static String espNowLogs[MAX_ESP_NOW_LOGS];
static int espNowLogHead = 0;
static int espNowLogCount = 0;

uint8_t loadSavedEspNowChannel() {
    Preferences prefs;
    prefs.begin("wifi_cfg", true);
    uint8_t ch = prefs.getUChar("esp_channel", 1); 
    prefs.end();
    return ch;
}

void saveEspNowChannel(uint8_t ch) {
    Preferences prefs;
    prefs.begin("wifi_cfg", false);
    prefs.putUChar("esp_channel", ch);
    prefs.end();
}

void addEspNowLog(const String& mac, const String& info) {
    unsigned long uptimeSec = millis() / 1000;
    String line = "[" + String(uptimeSec) + "s] MAC: " + mac + " -> " + info;
    espNowLogs[espNowLogHead] = line;
    espNowLogHead = (espNowLogHead + 1) % MAX_ESP_NOW_LOGS;
    if (espNowLogCount < MAX_ESP_NOW_LOGS) espNowLogCount++;
}

String getEspNowLogsJson() {
    String json = "[";
    int start = (espNowLogCount < MAX_ESP_NOW_LOGS) ? 0 : espNowLogHead;
    for (int i = 0; i < espNowLogCount; i++) {
        if (i > 0) json += ",";
        int idx = (start + i) % MAX_ESP_NOW_LOGS;
        json += "\"" + jsEscape(espNowLogs[idx]) + "\"";
    }
    json += "]";
    return json;
}

void addLogEntry(const String& proto, const String& mac, const String& info) {
    unsigned long uptimeSec = millis() / 1000;
    String line = "[" + String(uptimeSec) + "s][" + proto + "] MAC: " + mac + " | " + info + "\n";
    Serial.print(line);
    gRadioLog = line + gRadioLog;
    if (gRadioLog.length() > 2000) gRadioLog = gRadioLog.substring(0, 2000);
}

// Gyorstár frissítő függvény
void updateNodeRamCache(const String& mac, float temp, float hum, float vbat) {
    for (int i = 0; i < gRadioNodeCount; i++) {
        if (gRadioNodes[i].macAddress == mac) {
            gRadioNodes[i].tempInt = temp;
            gRadioNodes[i].humidity = hum;
            gRadioNodes[i].vbat = vbat;
            gRadioNodes[i].lastSeen = millis();
            return;
        }
    }
    if (gRadioNodeCount < MAX_RADIO_NODES) {
        gRadioNodes[gRadioNodeCount].macAddress = mac;
        gRadioNodes[gRadioNodeCount].tempInt = temp;
        gRadioNodes[gRadioNodeCount].humidity = hum;
        gRadioNodes[gRadioNodeCount].vbat = vbat;
        gRadioNodes[gRadioNodeCount].lastSeen = millis();
        gRadioNodeCount++;
    }
}

SPIClass spiLoRa(FSPI); 
SX1262 radio = new Module(LORA_NSS, LORA_DIO1, LORA_RST, LORA_BUSY);
volatile bool loraReceivedFlag = false;

#if defined(ESP32)
  IRAM_ATTR
#endif
void setLoraFlag(void) { loraReceivedFlag = true; }

// ─── KÖZÖS JSON FELDOLGOZÓ ───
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

    String deviceMac = doc["device_mac"] | doc["m"] | fallbackMac;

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

    // Ha telemetriában érkezik dőlés / nyitás jelzés, szintén átfuttatjuk a Főni-ellenőrzőn!
    bool isTilted = doc["is_tilted"] | false;
    float tiltDeg = doc["tilt_deg"] | doc["tilt"] | 0.0f;
    if (isTilted || fabs(tiltDeg) >= 25.0f) {
        triggerMonitorMovementAlert(deviceMac, "Dőlés (" + String(tiltDeg, 0) + " fok)", tiltDeg);
    }

    String info = "";
    if (commType == "comm_tel") {
        float vbat = doc["sensors"]["power"]["battery_v"] | doc["v"] | 0.0;
        float temp = doc["sensors"]["sht40"]["temp_c"] | doc["tp"] | 0.0;
        float hum = doc["sensors"]["sht40"]["humidity_pct"] | doc["hm"] | 0.0;
        
        info = "Akku: " + String(vbat, 2) + "V, Belső Hő: " + String(temp, 1) + "°C";
        updateNodeRamCache(deviceMac, temp, hum, vbat);

        // Szirup szint (ultrahang) jelentés a syrup_managernek
        if (doc["sensors"].containsKey("feeder_distance_mm")) {
            uint16_t distMm = doc["sensors"]["feeder_distance_mm"];
            syrupReportFeederLevel(deviceMac.c_str(), distMm);
        } else if (doc.containsKey("feed_mm")) {
            uint16_t distMm = doc["feed_mm"];
            syrupReportFeederLevel(deviceMac.c_str(), distMm);
        }
    } else {
        float zcr = doc["audio"]["zcr_hz"] | doc["a"]["z"] | doc["z"] | 0.0;
        info = "Audio csomag érkezett (ZCR: " + String(zcr, 1) + " Hz)";
    }

    addLogEntry(protocol, deviceMac, info);

    String cleanMac = deviceMac;
    cleanMac.replace(":", "");
    String filename = "/" + commType + "_" + cleanMac + ".json";

    File file = LittleFS.open(filename, FILE_WRITE);
    if (!file) {
        Serial.println("[FS] Nem sikerült megnyitni a fájlt írásra!");
        return;
    }
    serializeJson(doc, file);
    file.close();
}

// ─── ESP-NOW LOGIKA ───
void sendEspNowAck(const uint8_t *mac_addr, int rssi) {
    char macStr[18];
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             mac_addr[0], mac_addr[1], mac_addr[2], mac_addr[3], mac_addr[4], mac_addr[5]);

    JsonDocument ackDoc;
    ackDoc["comm_type"] = "comm_ack";
    ackDoc["sleep_sec"] = random(5, 21);
    ackDoc["timestamp"] = currentServerTimestamp; 
    ackDoc["server_rssi"] = rssi;
    ackDoc["boss_present"] = isBossMaintenanceActive();

    bool cfgLocked = false;
    uint16_t cfgAcousticMin = 60;
    if (getMuleHiveConfig(String(macStr), &cfgLocked, &cfgAcousticMin)) {
        ackDoc["locked"] = cfgLocked;
        ackDoc["acoustic_min"] = cfgAcousticMin;
    } 

    // Ha a monitor SZTOJ üzemmódban van (ütközés miatt várakoztatva)
    uint32_t remSec = 0;
    if (syrupIsMonitorInSztoj(macStr, &remSec)) {
        ackDoc["cmd"] = "sztoj";
        ackDoc["sztoj"] = true;
        ackDoc["sleep_sec"] = remSec > 0 ? remSec : 300;
        Serial.printf("[ESP-NOW SZTOJ] Monitor %s várakoztatva (%ds alvás)\n", macStr, (int)ackDoc["sleep_sec"]);
    }

    String ackPayload;
    serializeJson(ackDoc, ackPayload);

    if (!esp_now_is_peer_exist(mac_addr)) {
        esp_now_peer_info_t peerInfo = {};
        memcpy(peerInfo.peer_addr, mac_addr, 6);
        peerInfo.channel = 0;
        peerInfo.encrypt = false;
        esp_now_add_peer(&peerInfo);
    }

    if (esp_now_send(mac_addr, (uint8_t *)ackPayload.c_str(), ackPayload.length()) != ESP_OK) {
        Serial.println("[ESP-NOW] Hiba a nyugta küldésekor!");
    } else {
        Serial.printf("[ESP-NOW] Válasz elküldve (Alvás: %ds)\n", (int)ackDoc["sleep_sec"]);
    }
}

// Kompatibilis ESP-NOW fogadó callback
void onEspNowReceive(const uint8_t *mac_addr, const uint8_t *incomingData, int len) {
    if (!mac_addr) return;

    char macStr[18];
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             mac_addr[0], mac_addr[1], mac_addr[2], mac_addr[3], mac_addr[4], mac_addr[5]);

    int rssi = -65; 
    String payload = String((char*)incomingData, len);

    // --- DIAGNOSZTIKA: Nyers bejövő csomag naplózása ---
    Serial.printf("[ESP-NOW DIAG] Bejövő tőle: %s | Tartalom: %s\n", macStr, payload.c_str());
    // ----------------------------------------------------

    addEspNowLog(String(macStr), "Méret: " + String(len) + "b");

    // --- PÁROSÍTÁS (KNOCK) ELKAPÁSA ---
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
                
                if (!esp_now_is_peer_exist(mac_addr)) {
                    esp_now_peer_info_t peerInfo = {};
                    memcpy(peerInfo.peer_addr, mac_addr, 6);
                    peerInfo.channel = 0;
                    peerInfo.encrypt = false;
                    esp_now_add_peer(&peerInfo);
                }
                
                esp_now_send(mac_addr, (uint8_t*)ackPayload.c_str(), ackPayload.length());
                
                gRegMacAddress = String(macStr);
                gNewlyPairedMonitorId = 99; 
                gPairingMode = false;      
                
                Serial.println("[ESP-NOW] Párosítás sikeres, knock_ack elküldve!");
            } else {
                // Szigorú megvezetés, ha a szerver nincs haverkodó üzemben
                Serial.printf("[ESP-NOW] na na na, so geht es aber nicht, du kleiner Drecksack (MAC: %s)\n", macStr);
            }
            return; 
        }
    }
    // ----------------------------------

    String logMsg = "ESP-NOW csomag érkezett (" + String(len) + " bájt) | Nyers: " + payload;
    addLogEntry("ESP-NOW", String(macStr), logMsg);

    processIncomingJson(payload, "ESP-NOW", String(macStr));
    sendEspNowAck(mac_addr, rssi);
}

void initServerEspNow() {
    Serial.printf("[WIFI/ESP-NOW] Indítás a szinkronizált %d. csatornán...\n", gApChannel);
    
    esp_wifi_set_channel(gApChannel, WIFI_SECOND_CHAN_NONE);

    if (esp_now_init() != ESP_OK) {
        Serial.println("ESP-NOW inicializálás HIBA a szerveren!");
        return;
    }
    
    esp_now_register_recv_cb((esp_now_recv_cb_t)onEspNowReceive);
    
    Serial.println("[ESP-NOW] Készen áll a rögzített csatornán.");
}

// ─── LORA (SX1262) LOGIKA ───
bool sendLoraAck(const String& targetMac, int rssi) {
    JsonDocument ackDoc;
    ackDoc["comm_type"] = "comm_ack";
    ackDoc["target_mac"] = targetMac;
    ackDoc["sleep_sec"] = random(5, 21);
    ackDoc["timestamp"] = currentServerTimestamp;
    ackDoc["server_rssi"] = rssi;
    ackDoc["boss_present"] = isBossMaintenanceActive();

    String ackPayload;
    serializeJson(ackDoc, ackPayload);

    int state = radio.transmit(ackPayload);
    radio.startReceive();

    if (state == RADIOLIB_ERR_NONE) {
        Serial.println("[LORA] Nyugta elküldve: " + targetMac);
        return true;
    }
    Serial.printf("[LORA] Hiba a nyugta küldésekor: %d\n", state);
    return false;
}

bool initServerLoRa() {
    if(!LittleFS.begin(true)){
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

void handleLoRaReceive() {
    if (loraReceivedFlag) {
        loraReceivedFlag = false;
        String payload;
        int state = radio.readData(payload);

        if (state == RADIOLIB_ERR_NONE) {
            JsonDocument tempDoc;
            if (!deserializeJson(tempDoc, payload)) {
                String deviceMac = tempDoc["device_mac"] | "UNKNOWN";
                int rssi = radio.getRSSI();
                processIncomingJson(payload, "LORA", deviceMac);
                if (deviceMac != "UNKNOWN") sendLoraAck(deviceMac, rssi);
            }
        } else if (state == RADIOLIB_ERR_CRC_MISMATCH) {
            addLogEntry("LORA", "UNKNOWN", "CRC hiba a bejövő csomagban.");
        }
        radio.startReceive();
    }
}