#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR

#include "server_comm.h"
#include "hive_msg.h"
#include "ble_comm.h"
#include "radio_crypto.h"
#include "stolen_beacon.h"
#include "sensors.h"
#include "sensor_ring_buffer.h"
#include "spectrum_analysis.h"
#include "ultrasonic_feeder.h"
#include <ArduinoJson.h>
#include <Preferences.h>
#include <WiFi.h>
#include <Wire.h>
#include <esp_now.h>
#include <esp_sleep.h>
#include <esp_wifi.h>
#include <math.h>
#include <sys/time.h>

static unsigned long sWakeStartTimeMs = 0;

bool serverFound = false;
uint8_t serverMac[6] = {0};
uint8_t serverChannel = 1;
String currentRadioMode = "espnow";
volatile unsigned long lastSyncTimeMillis = 0;
volatile bool timeSynchronized = false;
Preferences serverPrefs;
volatile bool gPairingSuccess = false;
uint8_t gMonitorId = 1;

// ─── ESP-NOW comm_ack Vételi Szinkron Állapot ──────────────────────────────
static volatile bool     sAckReceived = false;
static volatile bool     sAckBossPresent = false;
RTC_DATA_ATTR static uint32_t sAckSleepSec = 300;
RTC_DATA_ATTR static bool     sRtcHiveLocked = false;
RTC_DATA_ATTR static uint16_t sRtcAcousticMin = 60;
static volatile uint8_t  sDiscoveredServerMac[6] = {0};
static volatile bool     sDiscoveredMacValid = false;

// ─── Deep-Sleep Ciklusokon Átívelő Lopás / AirTag Állapotgép (RTC + NVS) ────
RTC_DATA_ATTR static bool     sRtcStolenAirtagActive   = false;
RTC_DATA_ATTR static bool     sRtcPendingTiltWatchdog  = false;
RTC_DATA_ATTR static uint8_t  sRtcWatchdogChecksCount  = 0;
RTC_DATA_ATTR static uint32_t sRtcStolenCycleCount     = 0;
RTC_DATA_ATTR static uint32_t sRtcStolenElapsedSec     = 0;
RTC_DATA_ATTR static uint32_t sRtcStillSeconds         = 0;
RTC_DATA_ATTR static uint32_t sRtcLastServerPingSec    = 0;
RTC_DATA_ATTR static uint32_t sRtcLastBleDisarmScanSec = 0;
RTC_DATA_ATTR static uint16_t sRtcLastBattMv           = 3900;
RTC_DATA_ATTR static bool     sRtcRecoveredNeedReport  = false;
RTC_DATA_ATTR static bool     sRtcHasBaselineAccel     = false;
RTC_DATA_ATTR static float    sRtcBaseAx = 0.0f;
RTC_DATA_ATTR static float    sRtcBaseAy = 0.0f;
RTC_DATA_ATTR static float    sRtcBaseAz = 1.0f;

#pragma pack(push, 1)
struct PairingData {
    uint32_t magic;
    uint8_t  msgType;
    uint8_t  serverMac[6];
    char     ssid[32];
    char     password[32];
    uint32_t unixTime;
};
#pragma pack(pop)

static void saveStolenLatchToNvs(bool active) {
    Preferences p;
    if (p.begin("theft_cfg", false)) {
        bool prev = p.getBool("stolen", false);
        if (prev != active) {
            p.putBool("stolen", active);
        }
        p.end();
    }
}

static bool loadStolenLatchFromNvs() {
    Preferences p;
    bool active = false;
    if (p.begin("theft_cfg", true)) {
        active = p.getBool("stolen", false);
        p.end();
    }
    return active;
}

bool isStolenAirtagModeActive() {
    return sRtcStolenAirtagActive;
}

static uint16_t readMonitorBatteryMv() {
#ifdef PIN_BAT_ADC
    // Terepre optimalizált, tüskeszűrt (trimmed mean) akkufeszültség-mérés:
    // • Bemelegítő (eldobott) olvasások a nagyimpedanciás osztó S&H kondijának beállásához
    // • 32 gyári eFuse kalibrált mV mérés ~64 ms alatt (bőven belefér a 10–15 mp hallgatózásba)
    // • Sorba rendezés + alsó/felső 6 szélsőérték eldobása (RF tüske / kontakthiba szűrés)
    // • Középső 20 minta átlaga × 2 (1:2 osztó) + plauzibilitás-védelem RTC visszaeséssel
    pinMode(PIN_BAT_ADC, INPUT);
    analogSetPinAttenuation(PIN_BAT_ADC, ADC_11db);

    for (int i = 0; i < 4; i++) {
        (void)analogReadMilliVolts(PIN_BAT_ADC);
        delay(2);
    }

    constexpr int kSamples = 32;
    constexpr int kTrim = 6;
    uint32_t samples[kSamples];
    for (int i = 0; i < kSamples; i++) {
        samples[i] = analogReadMilliVolts(PIN_BAT_ADC);
        delay(2);
    }

    // Egyszerű helyben rendezés (32 elem -> elhanyagolható CPU idő)
    for (int i = 0; i < kSamples - 1; i++) {
        for (int j = i + 1; j < kSamples; j++) {
            if (samples[j] < samples[i]) {
                uint32_t tmp = samples[i];
                samples[i] = samples[j];
                samples[j] = tmp;
            }
        }
    }

    uint32_t sumMv = 0;
    for (int i = kTrim; i < kSamples - kTrim; i++) {
        sumMv += samples[i];
    }
    const uint32_t count = static_cast<uint32_t>(kSamples - 2 * kTrim);
    const uint32_t mv = ((sumMv + (count / 2)) / count) * 2UL;

    // Csak érvényes Li-ion / LiFePO4 tartományt fogadunk el
    if (mv >= 2500UL && mv <= 4500UL) {
        return static_cast<uint16_t>(mv);
    }
    // Ha hibás/lebegő mérést kapunk, ne okozzon fals riasztást: maradjunk az utolsó jó RTC értéknél
    if (sRtcLastBattMv >= 2500U && sRtcLastBattMv <= 4500U) {
        return sRtcLastBattMv;
    }
#endif
    return (sRtcLastBattMv >= 2500U && sRtcLastBattMv <= 4500U) ? sRtcLastBattMv : 4100;
}

void onReceive(const uint8_t *mac_addr, const uint8_t *data, int data_len) {
    if (!mac_addr || !data || data_len <= 0) return;

    uint8_t openedBuf[250];
    const uint8_t* activeData = data;
    int activeLen = data_len;
    if (radioCryptoIsEnvelope(data, static_cast<size_t>(data_len))) {
        size_t decLen = radioCryptoOpen(
            mac_addr,
            data,
            static_cast<size_t>(data_len),
            openedBuf,
            sizeof(openedBuf)
        );
        if (decLen == 0) {
            Serial.println("[RCRYPT] Elutasított/hamisított vagy replay szerver válasz!");
            return;
        }
        activeData = openedBuf;
        activeLen = static_cast<int>(decLen);
    } else if (radioCryptoIsCustomKey()) {
        Serial.println("[RCRYPT] Titkosítatlan szerver válasz elutasítva (egyedi kulcs aktív)!");
        return;
    }

    // 1. Hagyományos bináris PairingData csomag kezelése (csak egyedi rádiókulcs nélkül!)
    if (!radioCryptoIsCustomKey() &&
        activeLen == static_cast<int>(sizeof(PairingData)) && activeData[0] != '{') {
        const PairingData* packet = reinterpret_cast<const PairingData*>(activeData);
        if (packet->magic == 0x42454553 && packet->msgType == 0x01) {
            uint8_t primaryChan;
            wifi_second_chan_t secondChan;
            esp_wifi_get_channel(&primaryChan, &secondChan);

            serverPrefs.begin("kaptar", false);
            serverPrefs.putBytes("srvMac", packet->serverMac, 6);
            serverPrefs.putUInt("channel", primaryChan);
            serverPrefs.putString("ssid", packet->ssid);
            serverPrefs.putString("pass", packet->password);
            serverPrefs.end();

            memcpy(serverMac, packet->serverMac, 6);
            serverChannel = primaryChan;
            gPairingSuccess = true;
            sAckReceived = true;

            if (packet->unixTime > 1704067200UL) {
                struct timeval tv = { .tv_sec = static_cast<time_t>(packet->unixTime), .tv_usec = 0 };
                settimeofday(&tv, NULL);
                lastSyncTimeMillis = millis();
                timeSynchronized = true;
            }
        }
        return;
    }

    // 2. JSON comm_ack / knock_ack feldolgozása a Szervertől
    if (activeData[0] == '{') {
        String ackStr(reinterpret_cast<const char*>(activeData), static_cast<unsigned int>(activeLen));
        JsonDocument ackDoc;
        if (!deserializeJson(ackDoc, ackStr)) {
            String cType = ackDoc["comm_type"] | ackDoc["t"] | "";
            if (cType == "comm_ack" || cType == "knock_ack") {
                for (int i = 0; i < 6; i++) {
                    sDiscoveredServerMac[i] = mac_addr[i];
                }
                sDiscoveredMacValid = true;
                sAckReceived = true;
                gPairingSuccess = true;

                if (ackDoc["boss_present"] == true) {
                    sAckBossPresent = true;
                }
                uint32_t slp = ackDoc["sleep_sec"] | 0;
                if (slp >= 5 && slp <= 7200) {
                    sAckSleepSec = slp;
                }
                if (ackDoc["locked"].is<bool>()) {
                    sRtcHiveLocked = ackDoc["locked"].as<bool>();
                }
                uint16_t acMin = ackDoc["acoustic_min"] | 0;
                if (acMin > 0) {
                    sRtcAcousticMin = acMin;
                }

                // Valós UTC óra szinkronizálása a 0xBEE5 30 mp-es TOTP ellenőrzéshez
                uint32_t srvTs = ackDoc["timestamp"] | 0;
                if (srvTs > 1704067200UL) {
                    struct timeval tv = { .tv_sec = static_cast<time_t>(srvTs), .tv_usec = 0 };
                    settimeofday(&tv, NULL);
                    lastSyncTimeMillis = millis();
                    timeSynchronized = true;
                }

                // Ha a nyugta tartalmaz kézzel frissíthető fix BLE kulcsot, elmentjük NVS-be
                if (ackDoc["static_ble_key"].is<const char*>()) {
                    String newStaticKey = ackDoc["static_ble_key"].as<String>();
                    newStaticKey.trim();
                    if (newStaticKey.length() >= 6 && newStaticKey != getBossSecret()) {
                        saveBossSecret(newStaticKey);
                        Serial.println("[SYNC] Fix BLE kulcs frissítve a szervertől.");
                    }
                }

                // Ha a nyugta tartalmaz új Főni/Segítő BLE-kulcsszeletet (kv/kp/kt/k), befogadjuk NVS-be
                if (ackDoc["k"].is<JsonArray>()) {
                    ingestMonitorBleKeyChunkJson(ackStr);
                }
            }
        }
    }
}

void initServerComm() {
    sWakeStartTimeMs = millis();
    serverPrefs.begin("kaptar", true);
    currentRadioMode = serverPrefs.getString("radio", "espnow");
    gMonitorId = serverPrefs.getUInt("mon_id", 1);

    if (serverPrefs.getBytesLength("srvMac") == 6) {
        serverPrefs.getBytes("srvMac", serverMac, 6);
        serverChannel = serverPrefs.getUInt("channel", DEFAULT_CHANNEL);
        serverFound = true;
    } else {
        serverFound = false;
    }
    serverPrefs.end();

    // Ha a tolvaj kivette és visszadugta az akkut (hidegindítás), az NVS-ből visszaállítjuk a lopott módot
    if (!sRtcStolenAirtagActive && loadStolenLatchFromNvs()) {
        sRtcStolenAirtagActive = true;
    }
    ensureBleKeyringLoaded();
    ensureBossSecretLoaded();
}

// Gyors 13 csatornás élő-szerver keresés
static bool probeServerAcrossAllChannels() {
    static const uint8_t kBroadcastMac[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

    WiFi.mode(WIFI_STA);
    WiFi.disconnect();

    if (esp_now_init() != ESP_OK) {
        return false;
    }
    esp_now_register_recv_cb(onReceive);

    radioCryptoInit();
    String myMac = WiFi.macAddress();
    char pingPayload[96];
    snprintf(pingPayload, sizeof(pingPayload),
             "{\"t\":\"server_ping\",\"m\":\"%s\",\"kv\":%lu}",
             myMac.c_str(), static_cast<unsigned long>(getAuthorizedBleKeysVersion()));
    uint8_t sealedPing[250];
    size_t sealedPingLen = radioCryptoSeal(
        reinterpret_cast<const uint8_t*>(pingPayload),
        strlen(pingPayload),
        sealedPing,
        sizeof(sealedPing)
    );
    if (sealedPingLen == 0) {
        esp_now_deinit();
        return false;
    }

    for (uint8_t ch = 1; ch <= 13; ch++) {
        sAckReceived = false;
        sDiscoveredMacValid = false;

        esp_wifi_set_promiscuous(true);
        esp_wifi_set_channel(ch, WIFI_SECOND_CHAN_NONE);
        esp_wifi_set_promiscuous(false);

        const uint8_t* targetPeer = serverFound ? serverMac : kBroadcastMac;
        if (!esp_now_is_peer_exist(targetPeer)) {
            esp_now_peer_info_t p = {};
            memcpy(p.peer_addr, targetPeer, 6);
            p.channel = ch;
            p.encrypt = false;
            esp_now_add_peer(&p);
        }

        esp_now_send(targetPeer, sealedPing, sealedPingLen);

        unsigned long t0 = millis();
        while ((millis() - t0) < 55UL) {
            if (sAckReceived) break;
            delay(4);
        }

        esp_now_del_peer(targetPeer);

        if (sAckReceived) {
            if (sDiscoveredMacValid) {
                for (int i = 0; i < 6; i++) {
                    serverMac[i] = sDiscoveredServerMac[i];
                }
            }
            serverChannel = ch;
            serverFound = true;

            serverPrefs.begin("kaptar", false);
            serverPrefs.putBytes("srvMac", serverMac, 6);
            serverPrefs.putUInt("channel", serverChannel);
            serverPrefs.end();

            esp_now_deinit();
            Serial.printf("[SYNC] Szerver megtalálva a(z) %u. csatornán!\n", static_cast<unsigned>(ch));
            return true;
        }
    }

    esp_now_deinit();
    return false;
}

void scanAndSyncServer() {
    if (probeServerAcrossAllChannels()) {
        return;
    }
    gPairingSuccess = false;
}

// 1 csatornás (45 ms-os) gyors szerver-életjel ellenőrzés lopott módban
static bool quickSingleChannelServerCheck() {
    if (!serverFound) return false;

    WiFi.mode(WIFI_STA);
    esp_wifi_set_promiscuous(true);
    esp_wifi_set_channel(serverChannel, WIFI_SECOND_CHAN_NONE);
    esp_wifi_set_promiscuous(false);

    if (esp_now_init() != ESP_OK) {
        WiFi.mode(WIFI_OFF);
        return false;
    }
    esp_now_register_recv_cb(onReceive);

    esp_now_peer_info_t p = {};
    memcpy(p.peer_addr, serverMac, 6);
    p.channel = serverChannel;
    p.encrypt = false;

    sAckReceived = false;
    if (esp_now_add_peer(&p) == ESP_OK) {
        radioCryptoInit();
        String myMac = WiFi.macAddress();
        char pingPayload[96];
        snprintf(pingPayload, sizeof(pingPayload),
                 "{\"t\":\"server_ping\",\"m\":\"%s\",\"kv\":%lu}",
                 myMac.c_str(), static_cast<unsigned long>(getAuthorizedBleKeysVersion()));
        uint8_t sealedPing[250];
        size_t sealedPingLen = radioCryptoSeal(
            reinterpret_cast<const uint8_t*>(pingPayload),
            strlen(pingPayload),
            sealedPing,
            sizeof(sealedPing)
        );
        if (sealedPingLen > 0 && esp_now_send(serverMac, sealedPing, sealedPingLen) == ESP_OK) {
            unsigned long t0 = millis();
            while ((millis() - t0) < 48UL) {
                if (sAckReceived) break;
                delay(3);
            }
        }
    }

    esp_now_deinit();
    WiFi.mode(WIFI_OFF);
    return sAckReceived;
}

// Telemetria és riasztás küldése comm_ack visszaigazolás megvárásával
bool sendTelemetry(
    WakeupReason reason,
    float temp,
    float hum,
    float pres,
    float zcr,
    uint8_t state,
    double bands[8],
    bool isTilted,
    float tiltDeg,
    const String& disarmBossTag,
    bool stolenRecovered
) {
    (void)pres;
    (void)state;
    (void)bands;

    if (!serverFound) {
        if (!probeServerAcrossAllChannels()) {
            return false;
        }
    }

    uint16_t feedDistMm = 0;
#if HAS_ULTRASONIC
    feedDistMm = ultrasonicReadDistanceMm();
#endif
    uint16_t battMv = readMonitorBatteryMv();

    WiFi.mode(WIFI_STA);
    String myMac = WiFi.macAddress();

    JsonDocument doc;
    doc["t"] = (isTilted && disarmBossTag.length() == 0) ? "tilt_alarm" : "comm_tel";
    doc["m"] = myMac;
    doc["id"] = gMonitorId;
    doc["kv"] = getAuthorizedBleKeysVersion();
    doc["tp"] = serialized(String(temp, 1));
    doc["hm"] = serialized(String(hum, 1));
    doc["v"] = serialized(String(battMv / 1000.0f, 2));
    if (zcr > 0.0f) {
        doc["z"] = serialized(String(zcr, 0));
    }
    if (feedDistMm > 0) {
        doc["feed_mm"] = feedDistMm;
    }
    if (isTilted) {
        doc["is_tilted"] = true;
        doc["tilt_deg"] = serialized(String(tiltDeg, 1));
        doc["reason"] = "Gyorsulasmero elmozdulas/doles";
    }
    if (disarmBossTag.length() > 0) {
        doc["boss_tag"] = disarmBossTag;
        doc["status"] = "ok_authorized";
    }
    if (stolenRecovered) {
        doc["stolen_recovered"] = true;
    }

    String payload;
    serializeJson(doc, payload);

    if (currentRadioMode == "lora") {
        return false;
    }

    sAckReceived = false;
    sAckBossPresent = false;

    esp_wifi_set_promiscuous(true);
    esp_wifi_set_channel(serverChannel, WIFI_SECOND_CHAN_NONE);
    esp_wifi_set_promiscuous(false);

    if (esp_now_init() != ESP_OK) {
        return false;
    }
    esp_now_register_recv_cb(onReceive);

    esp_now_peer_info_t peerInfo = {};
    memcpy(peerInfo.peer_addr, serverMac, 6);
    peerInfo.channel = serverChannel;
    peerInfo.encrypt = false;

    bool gotAck = false;
    if (esp_now_add_peer(&peerInfo) == ESP_OK) {
        radioCryptoInit();
        uint8_t sealedTel[250];
        size_t sealedTelLen = radioCryptoSeal(
            reinterpret_cast<const uint8_t*>(payload.c_str()),
            payload.length(),
            sealedTel,
            sizeof(sealedTel)
        );
        if (sealedTelLen == 0) {
            Serial.println("[RCRYPT] Hiba a telemetria titkosításakor (túl nagy csomag?)!");
            esp_now_deinit();
            return false;
        }
        for (int attempt = 0; attempt < 2 && !gotAck; attempt++) {
            sAckReceived = false;
            if (esp_now_send(serverMac, sealedTel, sealedTelLen) == ESP_OK) {
                unsigned long waitStart = millis();
                while ((millis() - waitStart) < 180UL) {
                    if (sAckReceived) {
                        gotAck = true;
                        break;
                    }
                    delay(4);
                }
            }
        }
    }

    esp_now_deinit();
    return gotAck;
}

// 1. LÉPÉS: MPU6050 interrupt -> ~500 ms táp/kondi stabilizáció -> I2C drift- és széllökésszűrés
static bool checkAccelerometerMovementOrTilt(float* outTiltDeg, bool skipI2cIfTimerWake = false, bool* outWasHwWake = nullptr) {
    if (outTiltDeg) *outTiltDeg = 0.0f;

    esp_sleep_wakeup_cause_t cause = esp_sleep_get_wakeup_cause();
    bool hwMotionWake = (cause == ESP_SLEEP_WAKEUP_EXT0 ||
                         cause == ESP_SLEEP_WAKEUP_EXT1 ||
                         cause == ESP_SLEEP_WAKEUP_GPIO);
    if (outWasHwWake) *outWasHwWake = hwMotionWake;

    if (skipI2cIfTimerWake && !hwMotionWake && sRtcHasBaselineAccel) {
        return false;
    }

    // Fokozatos ébredés: ~0,5 mp várakozás rádió/BLE nélkül, hogy a táp és a kondik beálljanak
    if (hwMotionWake) {
        delay(500);
    }

    gMpu.enabled = true;
    (void)isKnockDetected(); // INT státusz regiszter kiolvasása / nyugtázása

    // Ha még nincs elmentett nyugalmi baseline, most felvesszük
    if (!sRtcHasBaselineAccel) {
        mpu6050Poll();
        if (gMpu.lastReadOk) {
            float mag = sqrtf(gMpu.accelX * gMpu.accelX +
                              gMpu.accelY * gMpu.accelY +
                              gMpu.accelZ * gMpu.accelZ);
            if (mag > 0.5f && mag < 1.5f) {
                sRtcBaseAx = gMpu.accelX;
                sRtcBaseAy = gMpu.accelY;
                sRtcBaseAz = gMpu.accelZ;
                sRtcHasBaselineAccel = true;
            }
        }
        return false;
    }

    // Többmintás I2C ellenőrzés: egyszeri széllökés vagy lassú hőmérsékleti drift kiszűrése
    constexpr int kSampleCount = 8;        // ~800 ms ablak (8 x 100 ms)
    constexpr int kSampleDelayMs = 100;
    constexpr int kMinHits = 4;            // Legalább 4/8 minta legyen küszöb felett
    constexpr float kDeltaGThreshold = 0.14f;
    constexpr float kTiltDegThreshold = 15.0f;
    constexpr float kDriftAlpha = 0.08f;

    int hits = 0;
    int validReads = 0;
    float sumAx = 0.0f, sumAy = 0.0f, sumAz = 0.0f;
    float maxTiltDeg = 0.0f;

    float baseMag = sqrtf(sRtcBaseAx * sRtcBaseAx +
                          sRtcBaseAy * sRtcBaseAy +
                          sRtcBaseAz * sRtcBaseAz);

    int samplesToTake = hwMotionWake ? kSampleCount : 1;
    for (int i = 0; i < samplesToTake; i++) {
        mpu6050Poll();
        if (gMpu.lastReadOk) {
            float ax = gMpu.accelX;
            float ay = gMpu.accelY;
            float az = gMpu.accelZ;
            float mag = sqrtf(ax * ax + ay * ay + az * az);

            float dx = ax - sRtcBaseAx;
            float dy = ay - sRtcBaseAy;
            float dz = az - sRtcBaseAz;
            float deltaG = sqrtf(dx * dx + dy * dy + dz * dz);

            float sampleTilt = 0.0f;
            if (mag > 0.25f && baseMag > 0.25f) {
                float cosAngle = (ax * sRtcBaseAx + ay * sRtcBaseAy + az * sRtcBaseAz) / (mag * baseMag);
                if (cosAngle > 1.0f) cosAngle = 1.0f;
                if (cosAngle < -1.0f) cosAngle = -1.0f;
                sampleTilt = acosf(cosAngle) * 57.2957795f;
            }
            if (sampleTilt > maxTiltDeg) maxTiltDeg = sampleTilt;

            if (deltaG >= kDeltaGThreshold || sampleTilt >= kTiltDegThreshold || fabsf(mag - 1.0f) >= 0.30f) {
                hits++;
            }

            sumAx += ax;
            sumAy += ay;
            sumAz += az;
            validReads++;
        }
        if (i + 1 < samplesToTake) {
            delay(kSampleDelayMs);
        }
    }

    if (outTiltDeg) *outTiltDeg = maxTiltDeg;
    if (validReads == 0) return false;

    float avgAx = sumAx / validReads;
    float avgAy = sumAy / validReads;
    float avgAz = sumAz / validReads;

    bool confirmedMotion = hwMotionWake ? (hits >= kMinHits) : (hits >= 1);
    if (!confirmedMotion) {
        // Lassú szenzordrift simítása a nyugalmi alapvonalba; BLE nem indul!
        float avgMag = sqrtf(avgAx * avgAx + avgAy * avgAy + avgAz * avgAz);
        if (avgMag > 0.5f && avgMag < 1.5f) {
            sRtcBaseAx = sRtcBaseAx * (1.0f - kDriftAlpha) + avgAx * kDriftAlpha;
            sRtcBaseAy = sRtcBaseAy * (1.0f - kDriftAlpha) + avgAy * kDriftAlpha;
            sRtcBaseAz = sRtcBaseAz * (1.0f - kDriftAlpha) + avgAz * kDriftAlpha;
        }
        return false;
    }

    return true;
}

// 2. LÉPÉS: Riasztás kiütésének ellenőrzése (Hall mágnes VAGY 0xBEE5 Főni/Segítő BLE telefon)
static bool checkLocalAlarmDisarm(uint32_t bleScanMs, String* outDisarmWho) {
    if (outDisarmWho) *outDisarmWho = "";

#ifdef PIN_HALL
    pinMode(PIN_HALL, INPUT_PULLUP);
    if (digitalRead(PIN_HALL) == LOW) {
        unsigned long t0 = millis();
        while (digitalRead(PIN_HALL) == LOW && (millis() - t0) < 1200UL) {
            delay(20);
        }
        if ((millis() - t0) >= 1000UL) {
            if (outDisarmWho) *outDisarmWho = "hall_magnet";
            return true;
        }
    }
#endif

    String matchedPhone;
    if (scanForAuthorizedBlePhone(bleScanMs, -78, &matchedPhone)) {
        if (outDisarmWho) *outDisarmWho = matchedPhone;
        return true;
    }
    return false;
}

static void reanchorAccelerometerBaseline() {
    if (gMpu.lastReadOk) {
        float mag = sqrtf(gMpu.accelX * gMpu.accelX +
                          gMpu.accelY * gMpu.accelY +
                          gMpu.accelZ * gMpu.accelZ);
        if (mag > 0.5f && mag < 1.5f) {
            sRtcBaseAx = gMpu.accelX;
            sRtcBaseAy = gMpu.accelY;
            sRtcBaseAz = gMpu.accelZ;
            sRtcHasBaselineAccel = true;
        }
    }
}

void goToDeepSleepSeconds(uint64_t sleepTimeSeconds) {
    if (sleepTimeSeconds < 1ULL) sleepTimeSeconds = 1ULL;
    unsigned long activeTime = millis() - sWakeStartTimeMs;
    Serial.printf("[SLEEP] Alvás %llu mp-re (Aktív ciklus: %lu ms, AirTag lopott mód: %s)\n",
                  sleepTimeSeconds, activeTime, sRtcStolenAirtagActive ? "IGEN" : "NEM");

    WiFi.mode(WIFI_OFF);
#ifdef PIN_SENSOR_EN
    pinMode(PIN_SENSOR_EN, OUTPUT);
    digitalWrite(PIN_SENSOR_EN, LOW);
#endif
    esp_sleep_enable_timer_wakeup(sleepTimeSeconds * 1000000ULL);

    // Lopásüzemben sem az I2C buszt, sem az MPU6050-et, sem külső perifériát nem kapcsolunk be.
    if (!sRtcStolenAirtagActive) {
        mpu6050EnterLowPowerMotionWatch();
#if CURRENT_MONITOR_TARGET == TARGET_ESP32_S3
        uint64_t wakeMask = (1ULL << WAKE_PIN);
        #ifdef PIN_MPU_INT
        if (PIN_MPU_INT >= 0 && PIN_MPU_INT <= 21) {
            wakeMask |= (1ULL << PIN_MPU_INT);
        }
        #endif
        esp_sleep_enable_ext1_wakeup(wakeMask, ESP_EXT1_WAKEUP_ANY_HIGH);
#elif CURRENT_MONITOR_TARGET == TARGET_ESP32_C3
        uint64_t c3Mask = 0;
        if (WAKE_PIN >= 0 && WAKE_PIN <= 5) c3Mask |= (1ULL << WAKE_PIN);
        #ifdef PIN_MPU_INT
        if (PIN_MPU_INT >= 0 && PIN_MPU_INT <= 5) c3Mask |= (1ULL << PIN_MPU_INT);
        #endif
        if (c3Mask != 0) {
            esp_deep_sleep_enable_gpio_wakeup(c3Mask, ESP_GPIO_WAKEUP_GPIO_HIGH);
        }
#else
        esp_sleep_enable_ext0_wakeup(static_cast<gpio_num_t>(WAKE_PIN), 1);
#endif
    }

    esp_deep_sleep_start();
}

void goToDeepSleep(uint64_t sleepTimeMinutes) {
    goToDeepSleepSeconds(sleepTimeMinutes * 60ULL);
}

// ============================================================================
// KAPTÁRMONITOR FŐ ÉBREDÉSI ÉS LOPÁSVÉDELMI CIKLUS
// ============================================================================
void runMonitorWakeCycle() {
    initServerComm();

    // ─── A) MÁR AKTÍV LOPOTT BEACON MÓD ───────────────────────────────────────
    // Perifériák (I2C, mérleg, 5V tápkapcsoló) szigorúan kikapcsolva maradnak!
    // Telefon közelsége NEM oldja fel a lopásüzemet – kizárólag az ismert
    // szerver / időjárás-állomás elérése állítja vissza normál üzembe.
    if (sRtcStolenAirtagActive) {
#ifdef PIN_SENSOR_EN
        pinMode(PIN_SENSOR_EN, OUTPUT);
        digitalWrite(PIN_SENSOR_EN, LOW);
#endif
        sRtcStolenCycleCount++;
        if ((sRtcStolenCycleCount % 8UL) == 0UL) {
            sRtcLastBattMv = readMonitorBatteryMv();
        }
        uint16_t battMv = sRtcLastBattMv;

        // 1. 30 percenként 1 db egycsatornás ellenőrzés az ismert szerver / időjárás-állomás felé
        if (battMv >= 3500 && (sRtcStolenElapsedSec - sRtcLastServerPingSec) >= 1800UL) {
            sRtcLastServerPingSec = sRtcStolenElapsedSec;
            if (quickSingleChannelServerCheck()) {
                Serial.println("[AIRTAG->HELYREÁLLT] Az ismert időjárás-állomás / szerver újra válaszolt, normál üzem visszaállítva!");
                sRtcStolenAirtagActive = false;
                sRtcPendingTiltWatchdog = false;
                sRtcWatchdogChecksCount = 0;
                sRtcStolenCycleCount = 0;
                sRtcStolenElapsedSec = 0;
                sRtcStillSeconds = 0;
                sRtcLastServerPingSec = 0;
                sRtcLastBleDisarmScanSec = 0;
                saveStolenLatchToNvs(false);

                // Normál üzem visszaállt -> I2C újra indítható
                Wire.begin(SENS_I2C1_SDA_DEFAULT, SENS_I2C1_SCL_DEFAULT);
                mpu6050Poll();
                reanchorAccelerometerBaseline();
                double zeroBands[8] = {0};
                sendTelemetry(WAKE_STOLEN_BEACON, gMpu.tempC, 55.0f, 1013.0f, 0.0f, 0,
                              zeroBands, false, 0.0f, "", true);
                goToDeepSleepSeconds(sAckSleepSec);
                return;
            }
        }

        // 2. 80 MHz-es BLE mikro-impulzus (Apple Find My + Google Find Hub + 0xBEE6 SOS)
        uint32_t elapsedMin = sRtcStolenElapsedSec / 60UL;
        bool isMovingNow = (sRtcStillSeconds < 120UL);
        bool includeHubAndSos = isMovingNow || ((sRtcStolenCycleCount % 2UL) == 0UL);
        broadcastStolenAirtagBurst(
            gMonitorId,
            battMv,
            elapsedMin,
            isMovingNow,
            260,
            includeHubAndSos ? 180 : 0,
            includeHubAndSos ? 100 : 0
        );

        // 3. Kétfokozatú (2 mp / 5 mp) ütemezés
        uint64_t nextSleepSec = static_cast<uint64_t>(
            getStolenBeaconIntervalSec(sRtcStolenElapsedSec, isMovingNow)
        );
        if (battMv > 0 && battMv < 3450 && nextSleepSec < 5ULL) {
            nextSleepSec = 5ULL;
        }

        sRtcStolenElapsedSec += static_cast<uint32_t>(nextSleepSec + 1ULL);
        sRtcStillSeconds += static_cast<uint32_t>(nextSleepSec + 1ULL);
        goToDeepSleepSeconds(nextSleepSec);
        return;
    }

    // Normál üzem: most inicializáljuk az I2C buszt
    Wire.begin(SENS_I2C1_SDA_DEFAULT, SENS_I2C1_SCL_DEFAULT);

    float tiltDeg = 0.0f;
    bool wasHwMotionWake = false;
    bool accelTriggered = checkAccelerometerMovementOrTilt(&tiltDeg, false, &wasHwMotionWake);

    // Ha MPU interrupt ébresztett, de az I2C-s szűrés széllökésnek/driftnek minősítette, vissza alvásba rádió nélkül!
    if (wasHwMotionWake && !accelTriggered && !sRtcPendingTiltWatchdog) {
        Serial.println("[MPU-SZŰRŐ] Széllökés vagy drift kiszűrve -> BLE nem indult, vissza mélyalvásba.");
        goToDeepSleepSeconds(sAckSleepSec);
        return;
    }
    sRtcLastBattMv = readMonitorBatteryMv();
    uint16_t battMv = sRtcLastBattMv;

    // ─── B) NORMÁL VAGY FRISS MOZGÁSRIASZTÁSI ÉBREDÉS ────────────────────────
    bool movementPending = accelTriggered || sRtcPendingTiltWatchdog;
    bool alarmDisarmed = false;
    String disarmWho;

    if (movementPending) {
        Serial.printf("[RIASZTÁS-ELLENŐRZÉS] Mozgás/dőlés (%.1f fok) -> Főni/Segítő BLE keresése...\n", tiltDeg);
        alarmDisarmed = checkLocalAlarmDisarm(2600, &disarmWho);
        if (alarmDisarmed) {
            Serial.println("[FELOLDVA] Főni/Segítő jelenléte igazolt: " + disarmWho);
            sRtcPendingTiltWatchdog = false;
            sRtcWatchdogChecksCount = 0;
            reanchorAccelerometerBaseline();
        }
    }

    double bands[8] = {0};
    float zcr = 0.0f;
    if (!movementPending) {
        i2c2Init();
        gAht20.enabled = true;
        gBmp280.enabled = true;
        aht20Poll();
        bmp280Poll();
    }
    float tempC = gAht20.lastReadOk ? gAht20.tempC : (gMpu.lastReadOk ? gMpu.tempC : 34.0f);
    float humPct = gAht20.lastReadOk ? gAht20.humidityPct : 58.0f;
    float presHpa = gBmp280.lastReadOk ? gBmp280.pressureHpa : 1013.0f;

    // Helyi körpuffer (RTC RAM -> 24 mérésenként LittleFS, ~7000 mérés / ~98 KB)
    sensorRingPush(
        tempC,
        humPct,
        0.0f,
        zcr,
        battMv,
        static_cast<uint32_t>(time(nullptr)),
        (movementPending && !alarmDisarmed) ? 0x02 : 0x00
    );

    WakeupReason wakeReason = movementPending ? WAKE_ALARM_TILT : WAKE_TIMER;
    bool serverReachable = sendTelemetry(
        wakeReason,
        tempC,
        humPct,
        presHpa,
        zcr,
        0,
        bands,
        movementPending && !alarmDisarmed,
        tiltDeg,
        disarmWho,
        sRtcRecoveredNeedReport
    );

    if (serverReachable) {
        sRtcRecoveredNeedReport = false;
        if (sAckBossPresent) {
            alarmDisarmed = true;
            sRtcPendingTiltWatchdog = false;
            sRtcWatchdogChecksCount = 0;
            reanchorAccelerometerBaseline();
        }
    } else if (movementPending && !alarmDisarmed) {
        Serial.println("[ELLENŐRZÉS] Nincs comm_ack a mentett csatornán -> 1..13 csatorna ellenőrzése...");
        serverReachable = probeServerAcrossAllChannels();
        if (serverReachable && sAckBossPresent) {
            alarmDisarmed = true;
        }
    }

    // ─── C) A 3 FELTÉTEL KIÉRTÉKELÉSE ────────────────────────────────────────
    if (movementPending && !alarmDisarmed && !serverReachable) {
        Serial.println("[LOPÁSRIASZTÁS -> BEACON BE] Mozgás + nincs kiütés + nincs szerver -> Find My / Find Hub / 0xBEE6 sugárzás indul!");
        sRtcStolenAirtagActive = true;
        sRtcPendingTiltWatchdog = false;
        sRtcWatchdogChecksCount = 0;
        sRtcStolenCycleCount = 1;
        sRtcStolenElapsedSec = 0;
        sRtcStillSeconds = 0;
        sRtcLastServerPingSec = 0;
        sRtcLastBleDisarmScanSec = 0;
        saveStolenLatchToNvs(true);

        broadcastStolenAirtagBurst(gMonitorId, battMv, 0, true, 260, 180, 100);
        uint64_t firstSleepSec = static_cast<uint64_t>(getStolenBeaconIntervalSec(0, true));
        sRtcStolenElapsedSec = static_cast<uint32_t>(firstSleepSec + 1ULL);
        goToDeepSleepSeconds(firstSleepSec);
        return;
    }

    if (movementPending && !alarmDisarmed && serverReachable) {
        sRtcPendingTiltWatchdog = true;
        sRtcWatchdogChecksCount++;
        if (!accelTriggered && sRtcWatchdogChecksCount >= 8) {
            sRtcPendingTiltWatchdog = false;
            sRtcWatchdogChecksCount = 0;
            reanchorAccelerometerBaseline();
            goToDeepSleepSeconds(sAckSleepSec);
            return;
        }
        goToDeepSleepSeconds(15);
        return;
    }

    goToDeepSleepSeconds(serverReachable ? sAckSleepSec : 300ULL);
}

#endif // ROLE_MONITOR