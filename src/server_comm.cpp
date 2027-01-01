/**
 * @file server_comm.cpp
 * @brief Monitor-side ESP-NOW server discovery, encrypted telemetry, deep sleep, and anti-theft state machine.
 *
 * Runs exclusively on `ROLE_MONITOR` nodes. Coordinates KBR2-encrypted ESP-NOW server
 * discovery and `comm_ack` synchronization (time, sleep interval, BLE keyring chunks),
 * multi-sample MPU6050 tilt/wind-gust filtering, local Hall/BLE disarm verification,
 * deep-sleep scheduling, and persistent RTC/NVS stolen AirTag/Find-Hub/SOS beacon mode.
 */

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
#include <driver/gpio.h>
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

// ─── ESP-NOW comm_ack Receive Synchronization State ───────────────────────
static volatile bool     sAckReceived = false;
static volatile bool     sAckBossPresent = false;
RTC_DATA_ATTR static uint32_t sAckSleepSec = 300;
RTC_DATA_ATTR static bool     sRtcHiveLocked = false;
RTC_DATA_ATTR static uint16_t sRtcAcousticMin = 60;
static volatile uint8_t  sDiscoveredServerMac[6] = {0};
static volatile bool     sDiscoveredMacValid = false;

// ─── Theft / AirTag State Machine Persisted Across Deep Sleep (RTC + NVS) ────
RTC_DATA_ATTR static bool     sRtcStolenAirtagActive   = false;
RTC_DATA_ATTR static bool     sRtcPendingTiltWatchdog  = false;
RTC_DATA_ATTR static uint8_t  sRtcWatchdogChecksCount  = 0;
RTC_DATA_ATTR static uint32_t sRtcStolenCycleCount     = 0;
RTC_DATA_ATTR static uint32_t sRtcStolenElapsedSec     = 0;
RTC_DATA_ATTR static uint32_t sRtcStillSeconds         = 0;
RTC_DATA_ATTR static uint32_t sRtcLastServerPingSec    = 0;
RTC_DATA_ATTR static uint32_t sRtcLastBleDisarmScanSec = 0;
RTC_DATA_ATTR static uint16_t sRtcLastBattMv           = 3900;
RTC_DATA_ATTR static uint16_t sRtcMotionPingSeq        = 0;
RTC_DATA_ATTR static bool     sRtcRecoveredNeedReport  = false;
RTC_DATA_ATTR static bool     sRtcHasBaselineAccel     = false;
RTC_DATA_ATTR static float    sRtcBaseAx = 0.0f;
RTC_DATA_ATTR static float    sRtcBaseAy = 0.0f;
RTC_DATA_ATTR static float    sRtcBaseAz = 1.0f;

/**
 * @brief Legacy packed pairing payload layout.
 */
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

/**
 * @brief Persists the stolen-mode latch to NVS so power-cycling the battery cannot clear it.
 */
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

/**
 * @brief Reads the persisted stolen-mode latch from NVS.
 */
static bool loadStolenLatchFromNvs() {
    Preferences p;
    bool active = false;
    if (p.begin("theft_cfg", true)) {
        active = p.getBool("stolen", false);
        p.end();
    }
    return active;
}

/**
 * @brief Returns true if the monitor is currently in stolen-beacon mode.
 */
bool isStolenAirtagModeActive() {
    return sRtcStolenAirtagActive;
}

/**
 * @brief Samples the monitor battery voltage in millivolts using a trimmed-mean filter.
 *
 * Performs 4 warm-up reads for the high-impedance divider S&H capacitor, collects 32
 * eFuse-calibrated mV samples, discards the 6 lowest and 6 highest outliers, scales the
 * 1:2 voltage divider by 2, and falls back to `sRtcLastBattMv` on out-of-range readings.
 */
static uint16_t readMonitorBatteryMv() {
#ifdef PIN_BAT_ADC
    // Field-hardened trimmed-mean battery measurement:
    // - 4 warm-up reads to settle the high-impedance voltage divider S&H capacitor
    // - 32 eFuse-calibrated mV samples (~64 ms)
    // - In-place sort and discard top/bottom 6 outliers to reject RF spikes
    // - Average middle 20 samples x2 (1:2 divider) with plausibility check & RTC fallback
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

    // Simple in-place selection sort (32 elements -> negligible CPU overhead).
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

    // Accept only plausible Li-ion / LiFePO4 pack voltages.
    if (mv >= 2500UL && mv <= 4500UL) {
        return static_cast<uint16_t>(mv);
    }
    // Reject floating/glitch readings by keeping the last valid RTC measurement.
    if (sRtcLastBattMv >= 2500U && sRtcLastBattMv <= 4500U) {
        return sRtcLastBattMv;
    }
#endif
    return (sRtcLastBattMv >= 2500U && sRtcLastBattMv <= 4500U) ? sRtcLastBattMv : 4100;
}

// STAB-FW-01: The Wi-Fi ESP-NOW callback performs ONLY raw byte copying.
// AES-GCM decryption, JSON parsing, settimeofday(), and NVS writes execute on loopTask
// so esp_deep_sleep_start() can never interrupt an in-flight NVS flash write.
static uint8_t sPendingRxMac[6] = {0};
static uint8_t sPendingRxBuf[250] = {0};
static volatile uint16_t sPendingRxLen = 0;
static volatile bool sPendingRxReady = false;

/**
 * @brief ESP-NOW receive ISR/Wi-Fi callback that stages one raw packet for `processPendingMonitorRx()`.
 */
void onReceive(const uint8_t *mac_addr, const uint8_t *data, int data_len) {
    if (!mac_addr || !data || data_len <= 0 || data_len > 250) return;
    if (sPendingRxReady) return;
    memcpy(sPendingRxMac, mac_addr, 6);
    memcpy(sPendingRxBuf, data, static_cast<size_t>(data_len));
    sPendingRxLen = static_cast<uint16_t>(data_len);
    sPendingRxReady = true;
}

/**
 * @brief Decrypts, authenticates, and applies a staged ESP-NOW server ACK on `loopTask`.
 *
 * Rejects unencrypted or replayed frames, extracts server MAC, boss presence flag,
 * sleep interval, hive lock state, acoustic interval, Unix timestamp, and BLE keyring chunks.
 */
static void processPendingMonitorRx() {
    if (!sPendingRxReady) return;

    uint8_t mac_addr[6];
    uint8_t data[250];
    int data_len = static_cast<int>(sPendingRxLen);
    memcpy(mac_addr, sPendingRxMac, 6);
    memcpy(data, sPendingRxBuf, static_cast<size_t>(data_len));
    sPendingRxReady = false;

    if (!radioCryptoIsEnvelope(data, static_cast<size_t>(data_len))) {
        Serial.println("[RCRYPT] Titkosítatlan (nem-KBR2) szerver válasz elutasítva!");
        return;
    }

    uint8_t openedBuf[250];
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
    const uint8_t* activeData = openedBuf;
    int activeLen = static_cast<int>(decLen);

    // Parse JSON comm_ack / knock_ack from the server safely on the loopTask stack.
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

                uint32_t srvTs = ackDoc["timestamp"] | 0;
                if (srvTs > 1704067200UL) {
                    struct timeval tv = { .tv_sec = static_cast<time_t>(srvTs), .tv_usec = 0 };
                    settimeofday(&tv, NULL);
                    lastSyncTimeMillis = millis();
                    timeSynchronized = true;
                }

                if (ackDoc["k"].is<JsonArray>()) {
                    ingestMonitorBleKeyChunkJson(ackStr);
                }

                // Signal completion last, after all fields and NVS updates are committed.
                sAckReceived = true;
            }
        }
    }
}

/**
 * @brief Loads persisted server MAC/channel, monitor ID, theft latch, and BLE keys on wakeup.
 */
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

    // Restore stolen-beacon mode from NVS if a thief power-cycled the battery (cold boot).
    if (!sRtcStolenAirtagActive && loadStolenLatchFromNvs()) {
        sRtcStolenAirtagActive = true;
    }
    ensureBleKeyringLoaded();
    ensureBossSecretLoaded();
}

/**
 * @brief Scans Wi-Fi channels 1..13 using KBR2-encrypted `server_ping` frames to locate the server.
 *
 * Updates `serverMac`, `serverChannel`, and NVS only when the server address or channel changes.
 *
 * @return true if a valid `comm_ack` was received from the server on any channel.
 */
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
            processPendingMonitorRx();
            if (sAckReceived) break;
            delay(4);
        }

        esp_now_del_peer(targetPeer);

        if (sAckReceived) {
            uint8_t prevMac[6];
            memcpy(prevMac, serverMac, 6);
            uint32_t prevChan = serverChannel;
            if (sDiscoveredMacValid) {
                for (int i = 0; i < 6; i++) {
                    serverMac[i] = sDiscoveredServerMac[i];
                }
            }
            serverChannel = ch;
            serverFound = true;

            // RES-FW-04: Persist to NVS only when server MAC or channel actually changed.
            if (memcmp(prevMac, serverMac, 6) != 0 || prevChan != serverChannel) {
                serverPrefs.begin("kaptar", false);
                serverPrefs.putBytes("srvMac", serverMac, 6);
                serverPrefs.putUInt("channel", serverChannel);
                serverPrefs.end();
            }

            esp_now_deinit();
            Serial.printf("[SYNC] Szerver megtalálva a(z) %u. csatornán!\n", static_cast<unsigned>(ch));
            return true;
        }
    }

    esp_now_deinit();
    return false;
}

/**
 * @brief Public wrapper to scan all 13 channels for the server and update pairing status.
 */
void scanAndSyncServer() {
    if (probeServerAcrossAllChannels()) {
        return;
    }
    gPairingSuccess = false;
}

/**
 * @brief Performs a fast (~48 ms) single-channel server heartbeat check during stolen mode.
 *
 * @return true if the known server replied with a valid KBR2 `comm_ack`.
 */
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
                processPendingMonitorRx();
                if (sAckReceived) break;
                delay(3);
            }
        }
    }

    esp_now_deinit();
    WiFi.mode(WIFI_OFF);
    return sAckReceived;
}

/**
 * @brief Seals and transmits monitor telemetry or a tilt alarm via ESP-NOW, awaiting `comm_ack`.
 *
 * Discovers the server channel first if unknown, optionally reads the ultrasonic feeder,
 * packages sensor readings into JSON, encrypts with KBR2 AES-256-GCM, and retries up to
 * twice waiting 180 ms per attempt for an authenticated server ACK.
 *
 * @return true if an authenticated `comm_ack` was received from the server.
 */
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
            sPendingRxReady = false;
            if (esp_now_send(serverMac, sealedTel, sealedTelLen) == ESP_OK) {
                unsigned long waitStart = millis();
                while ((millis() - waitStart) < 180UL) {
                    processPendingMonitorRx();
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

/**
 * @brief Step 1 movement verification: validates an MPU6050 wake interrupt via multi-sample I2C filtering.
 *
 * On hardware motion wakes, waits 500 ms for rail stabilization, takes 8 samples 100 ms apart,
 * and requires at least 4 samples exceeding delta-G (0.14 g), tilt angle (15 deg), or magnitude
 * thresholds. Sub-threshold disturbances are folded into the resting gravity baseline via EMA
 * drift smoothing without triggering BLE or theft alarms.
 *
 * @param outTiltDeg Optional output receiving peak measured tilt angle in degrees.
 * @param skipI2cIfTimerWake If true, skips I2C polling on timer wakes when baseline already exists.
 * @param outWasHwWake Optional output set to true if awakened by EXT0/EXT1/GPIO motion pin.
 * @return true if sustained movement or tilt was confirmed.
 */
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

    // Staged wake: wait ~0.5 s before radio/BLE so power rails and decoupling caps settle.
    if (hwMotionWake) {
        delay(500);
    }

    gMpu.enabled = true;
    (void)isKnockDetected(); // Read and clear the latched INT status register.

    // Capture an initial resting gravity baseline if none is stored in RTC RAM yet.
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

    // Multi-sample I2C filter to reject transient wind gusts and slow thermal drift.
    constexpr int kSampleCount = 8;        // ~800 ms window (8 x 100 ms)
    constexpr int kSampleDelayMs = 100;
    constexpr int kMinHits = 4;            // Require >= 4/8 samples above threshold.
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
        // Fold slow sensor drift into the resting baseline via EMA; skip BLE scan.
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

/**
 * @brief Step 2 alarm verification: checks for local authorization via Hall magnet or BLE phone.
 *
 * Accepts a >= 1.0 s Hall-sensor magnet hold (if `PIN_HALL` is defined) or an authenticated
 * 0xBEE5 boss/helper BLE beacon within RSSI >= -78 dBm.
 *
 * @param bleScanMs BLE scan window duration in milliseconds.
 * @param outDisarmWho Optional output populated with `"hall_magnet"` or matched BLE identity.
 * @return true if an authorized local disarm source was verified.
 */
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

/**
 * @brief Updates the RTC resting gravity baseline from the latest valid MPU6050 reading.
 */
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

/**
 * @brief Shuts down radios/peripherals, arms wakeup sources, and enters ESP32 deep sleep.
 *
 * Cuts `PIN_SENSOR_EN` with GPIO hold, configures timer wakeup, and in normal mode arms
 * the MPU6050 in 5 Hz low-power motion watch plus EXT0/EXT1/GPIO wakeup pins. In stolen
 * mode, external sensors and motion interrupts stay disabled to conserve power.
 *
 * @param sleepTimeSeconds Sleep duration in seconds (minimum 1).
 */
void goToDeepSleepSeconds(uint64_t sleepTimeSeconds) {
    if (sleepTimeSeconds < 1ULL) sleepTimeSeconds = 1ULL;
    unsigned long activeTime = millis() - sWakeStartTimeMs;
    Serial.printf("[SLEEP] Alvás %llu mp-re (Aktív ciklus: %lu ms, AirTag lopott mód: %s)\n",
                  sleepTimeSeconds, activeTime, sRtcStolenAirtagActive ? "IGEN" : "NEM");

    WiFi.mode(WIFI_OFF);
    Wire1.end();
#ifdef PIN_SENSOR_EN
    gpio_hold_dis(static_cast<gpio_num_t>(PIN_SENSOR_EN));
    pinMode(PIN_SENSOR_EN, OUTPUT);
    digitalWrite(PIN_SENSOR_EN, LOW);
    gpio_hold_en(static_cast<gpio_num_t>(PIN_SENSOR_EN));
#endif
    esp_sleep_enable_timer_wakeup(sleepTimeSeconds * 1000000ULL);

    // In stolen mode, keep I2C, MPU6050, and external peripherals completely powered down.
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

/**
 * @brief Convenience wrapper entering deep sleep for `sleepTimeMinutes` minutes.
 */
void goToDeepSleep(uint64_t sleepTimeMinutes) {
    goToDeepSleepSeconds(sleepTimeMinutes * 60ULL);
}

// ============================================================================
// HIVE MONITOR MAIN WAKEUP AND ANTI-THEFT STATE MACHINE
// ============================================================================

/**
 * @brief Executes one complete wakeup-to-sleep cycle for a `ROLE_MONITOR` node.
 *
 * State A (Stolen Beacon Mode): keeps external sensors off, broadcasts Apple Find My /
 * Google Find Hub / 0xBEE6 SOS BLE micro-bursts on a 2 s / 5 s schedule, and exits stolen
 * mode only if the known base server responds to a periodic 30-minute ping.
 *
 * State B (Normal / Motion Wake): filters wind gusts/drift via MPU6050, scans for local
 * Hall/BLE disarm on confirmed motion, polls environmental sensors, appends to the local
 * ring buffer, and sends encrypted telemetry to the server.
 *
 * State C (Decision Gate): transitions into Stolen Beacon Mode when confirmed movement
 * occurs without local disarm and without server reachability; otherwise arms the tilt
 * watchdog (if server reachable) or returns to normal deep sleep.
 */
void runMonitorWakeCycle() {
    initServerComm();

    // ─── A) ACTIVE STOLEN BEACON MODE ────────────────────────────────────────
    // External peripherals (I2C, load cell, 5 V switch) remain strictly off.
    // Nearby phones cannot disarm stolen mode; only reaching the known server restores normal mode.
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

        // 1. Every 30 minutes (if battery >= 3.5 V), send a single-channel ping to check if returned to base.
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

                // Normal operation restored: re-initialize I2C, re-anchor baseline, and notify server.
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

        // 2. Transmit 80 MHz BLE micro-burst (Apple Find My + Google Find Hub + 0xBEE6 SOS).
        uint32_t elapsedMin = sRtcStolenElapsedSec / 60UL;
        bool isMovingNow = (sRtcStillSeconds < 120UL);
        bool includeHubAndSos = isMovingNow || ((sRtcStolenCycleCount % 2UL) == 0UL);
        broadcastStolenAirtagBurst(
            gMonitorId,
            battMv,
            elapsedMin,
            isMovingNow,
            25,
            includeHubAndSos ? 20 : 0,
            includeHubAndSos ? 15 : 0
        );

        // 3. Two-tier beacon interval (2 s moving / 5 s stationary or low battery).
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

    // Normal operation: initialize primary I2C bus for MPU6050 evaluation.
    Wire.begin(SENS_I2C1_SDA_DEFAULT, SENS_I2C1_SCL_DEFAULT);

    float tiltDeg = 0.0f;
    bool wasHwMotionWake = false;
    bool accelTriggered = checkAccelerometerMovementOrTilt(&tiltDeg, false, &wasHwMotionWake);

    // If awakened by MPU interrupt but I2C filtering classified it as a wind gust/drift, sleep immediately without radio.
    if (wasHwMotionWake && !accelTriggered && !sRtcPendingTiltWatchdog) {
        Serial.println("[MPU-SZŰRŐ] Széllökés vagy drift kiszűrve -> BLE nem indult, vissza mélyalvásba.");
        goToDeepSleepSeconds(sAckSleepSec);
        return;
    }
    sRtcLastBattMv = readMonitorBatteryMv();
    uint16_t battMv = sRtcLastBattMv;

    // ─── B) NORMAL OR CONFIRMED MOTION-ALARM WAKEUP ───────────────────────────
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
            // Notify nearby authorized phones via 0xBEE7 BLE burst which hive MAC moved,
            // allowing the app to scream immediately if a non-migrating hive was lifted.
            ++sRtcMotionPingSeq;
            if (sRtcMotionPingSeq == 0) sRtcMotionPingSeq = 1;
            broadcastAuthorizedMotionPingBle(tiltDeg, sRtcMotionPingSeq, 380);
        }
    }

    double bands[8] = {0};
    float zcr = 0.0f;
    if (!movementPending) {
#ifdef PIN_SENSOR_EN
        gpio_hold_dis(static_cast<gpio_num_t>(PIN_SENSOR_EN));
        pinMode(PIN_SENSOR_EN, OUTPUT);
        digitalWrite(PIN_SENSOR_EN, HIGH);
        delay(12);
#endif
        ultrasonicFeederInit();
        i2c2Init();
        gAht20.enabled = true;
        gBmp280.enabled = true;
        aht20Poll();
        bmp280Poll();
    }
    float tempC = gAht20.lastReadOk ? gAht20.tempC : (gMpu.lastReadOk ? gMpu.tempC : 34.0f);
    float humPct = gAht20.lastReadOk ? gAht20.humidityPct : 58.0f;
    float presHpa = gBmp280.lastReadOk ? gBmp280.pressureHpa : 1013.0f;

    // Append sample to local two-tier ring buffer (RTC RAM -> LittleFS every 24 records).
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
        // Fallback: sweep all 13 channels in case the server switched Wi-Fi channels.
        Serial.println("[ELLENŐRZÉS] Nincs comm_ack a mentett csatornán -> 1..13 csatorna ellenőrzése...");
        serverReachable = probeServerAcrossAllChannels();
        if (serverReachable && sAckBossPresent) {
            alarmDisarmed = true;
        }
    }

    // ─── C) EVALUATE THE 3 THEFT CONDITIONS ──────────────────────────────────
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

    // If movement occurred while still in range of the server, recheck every 15 s up to 8 cycles before re-anchoring.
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