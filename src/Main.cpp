/**
 * @file Main.cpp
 * @brief Application entry point and main scheduler for the KB SIM7000G / ESP32-S3 controller.
 *
 * Initializes hardware buses, persistent settings, radio/CAN transport, BLE,
 * Supabase sync, and syrup pump management. On ROLE_SERVER, spawns a dedicated
 * FreeRTOS background worker (`modem_worker` on Core 0) for blocking SIM7000G
 * AT/HTTPS/GNSS operations so the main `loop()` remains responsive for time-critical
 * ESP-NOW security alerts and pump safety timers. On ROLE_MONITOR (wireless),
 * delegates immediately to `runMonitorWakeCycle()` and returns to deep sleep.
 */

#include <Arduino.h>
#include <Wire.h>
#include <WiFi.h>
#include <esp_wifi.h>
#include <EEPROM.h>
#include <LittleFS.h>
#include "config.h"
#include "crypto.h"
#include "diag_log.h"
#include "gnss_mgr.h"
#include "modem_mgr.h"
#include "NtfyClient.h"
#include "sensors.h"
#include "supabase_sync.h"
#include "connections.h"
#include "time_mgr.h"
#include "wifi_sta.h"
#include "syrup_manager.h"
#include "ble_comm.h"
#include "radio_crypto.h"

#if IS_WIRED_CAN
#include "can_comm.h"
#endif

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR
#include "server_comm.h"
#endif

// ─── External Declarations ──────────────────────────────────
extern void monitorCall();
extern void updateModemStats();
extern int gSmsInboxLimit;
extern bool gNtfyStartupMsg;

// ─── Global State Instances ─────────────────────────────────
HardwareSerial modemSerial(1);
TinyGsm        modem(modemSerial);
bool           gStartupNtfySent = false;
bool           gDelayedWifiStarted = false;

NtfyClient     ntfy(modemSerial, "kb_sim7000g_balazs", "ntfy.sh");

ModemState      gModem;
LedConfig       gLed;
GnssState       gGnss;
DataConnState   gData;
WindSpeedState  gWindSpeed;
WindDirState    gWindDir;
ShtSensorState  gSht;
RainSensorState gRain;
Mpu6050State    gMpu;
Ltr390State     gLtr;

int            gRadioMode = 0; // 0: ESP-NOW, 1: LoRa
uint8_t        gApChannel = DEFAULT_CHANNEL;
unsigned long  gLastSms   = 0;

bool           gModemInitRequested = false;

bool           gSmsSendRequested  = false;
String         gSmsPendingNum     = "";
String         gSmsPendingText    = "";
bool           gSmsSendInProgress = false;
bool           gSmsSendDone       = false;
String         gSmsSendResult     = "";

// ─── IP5306 Power Management (T-SIM7000G Board Specific) ────
#define IP5306_ADDR         0x75
#define IP5306_REG_SYS_CTL0 0x00

/**
 * @brief Configures the IP5306 PMIC boost keep-on bit over I2C.
 *
 * Prevents the T-SIM7000G battery boost converter from shutting off during
 * low-current periods when running on Li-Ion battery power.
 *
 * @param en true to keep boost output enabled, false to allow auto-shutdown.
 * @return true if the I2C register write succeeded.
 */
bool setPowerBoostKeepOn(bool en) {
  Wire.beginTransmission(IP5306_ADDR);
  Wire.write(IP5306_REG_SYS_CTL0);
  Wire.write(en ? 0x37 : 0x35);
  return Wire.endTransmission() == 0;
}

// ─── Helper Functions ───────────────────────────────────────

/**
 * @brief Loads the SMS inbox retention limit from EEPROM, applying default if unset.
 */
void loadSmsInboxLimit() {
  gSmsInboxLimit = EEPROM.read(ADDR_SMS_INBOX_LIMIT);
  if (gSmsInboxLimit == 0 || gSmsInboxLimit == 255) {
    gSmsInboxLimit = SMS_INBOX_DEFAULT_LIMIT;
  }
}

// ─── Status LED State Machine ────────────────────────────────
enum class LedPhase {
  NET_ON, NET_GAP1, NET_GAP2, NET_OFF_PAUSE,
  GNSS_ON, GNSS_GAP1, GNSS_GAP2, GNSS_OFF_PAUSE,
  LONG_PAUSE
};
static LedPhase ledPhase = LedPhase::NET_ON;
static unsigned long ledPhaseStart = 0;

/**
 * @brief Drives the status LED blink pattern reflecting cellular and GNSS state.
 *
 * Respects `LED_MODE_AT_NETLIGHT` (hardware-driven) and `gLed.manualOverride`.
 * Blinks rapidly if the modem is unpowered/unresponsive; otherwise cycles through
 * two pulse groups: network registration (1 long or 2 short pulses) followed by
 * GNSS fix status (1 long or 2 short pulses).
 */
void updateLED() {
  if (gLed.mode == LED_MODE_AT_NETLIGHT) return;

  int pin = currentLedGpio();
  if (pin < 0) return;

  if (gLed.manualOverride) {
    digitalWrite(pin, gLed.triggerOn ? HIGH : LOW);
    return;
  }

  if (!gModem.powered || (gModem.initAttempts > 0 && !gModem.uartResponding)) {
    unsigned long now = millis();
    static unsigned long fallbackT = 0;
    static bool fallbackS = false;
    if (now - fallbackT >= 150) {
      fallbackS = !fallbackS;
      digitalWrite(pin, fallbackS);
      fallbackT = now;
    }
    return;
  }

  bool netOk  = gModem.ready && gModem.registered;
  bool gnssOk = gGnss.enabled && gGnss.fix;

  unsigned long now = millis();
  unsigned long elapsed = now - ledPhaseStart;
  auto nextPhase = [&](LedPhase p) { ledPhase = p; ledPhaseStart = now; };

  switch (ledPhase) {
    case LedPhase::NET_ON:
      digitalWrite(pin, HIGH);
      if (elapsed >= 150) {
        digitalWrite(pin, LOW);
        nextPhase(netOk ? LedPhase::NET_OFF_PAUSE : LedPhase::NET_GAP1);
      }
      break;
    case LedPhase::NET_GAP1:
      if (elapsed >= 120) nextPhase(LedPhase::NET_GAP2);
      break;
    case LedPhase::NET_GAP2:
      digitalWrite(pin, HIGH);
      if (elapsed >= 270) {
        digitalWrite(pin, LOW);
        nextPhase(LedPhase::NET_OFF_PAUSE);
      }
      break;
    case LedPhase::NET_OFF_PAUSE:
      if (elapsed >= 300) nextPhase(LedPhase::GNSS_ON);
      break;

    case LedPhase::GNSS_ON:
      digitalWrite(pin, HIGH);
      if (elapsed >= 150) {
        digitalWrite(pin, LOW);
        nextPhase(gnssOk ? LedPhase::GNSS_OFF_PAUSE : LedPhase::GNSS_GAP1);
      }
      break;
    case LedPhase::GNSS_GAP1:
      if (elapsed >= 120) nextPhase(LedPhase::GNSS_GAP2);
      break;
    case LedPhase::GNSS_GAP2:
      digitalWrite(pin, HIGH);
      if (elapsed >= 270) {
        digitalWrite(pin, LOW);
        nextPhase(LedPhase::GNSS_OFF_PAUSE);
      }
      break;
    case LedPhase::GNSS_OFF_PAUSE:
      if (elapsed >= 300) nextPhase(LedPhase::LONG_PAUSE);
      break;

    case LedPhase::LONG_PAUSE:
      if (elapsed >= 1000) nextPhase(LedPhase::NET_ON);
      break;
  }
}

// ─── Serial Console Command Handler ─────────────────────────

/**
 * @brief Parses and executes diagnostic and provisioning commands from USB Serial.
 *
 * Redacts sensitive arguments (`rkey`, `gwtoken`) in console echo. Supports
 * status inspection, modem re-initialization, diagnostic log dump, BLE pairing
 * window activation, raw AT passthrough (server only), Supabase gateway token
 * provisioning, and AES-256-GCM radio key management.
 */
void handleSerial() {
  if (!Serial.available()) return;
  Serial.setTimeout(50);
  String cmd = Serial.readStringUntil('\n');
  cmd.trim();
  if (cmd.length() == 0) return;
  // Redact secret provisioning commands before echoing to Serial.
  if (cmd.startsWith("rkey ") || cmd.startsWith("gwtoken ")) {
    int sp = cmd.indexOf(' ');
    Serial.println(">> " + cmd.substring(0, sp) + " [REDACTED]");
  } else {
    Serial.println(">> " + cmd);
  }

  if (cmd == "status") {
    Serial.println("Modem ready:   " + String(gModem.ready));
    Serial.println("Registered:    " + String(gModem.registered));
    Serial.println("Operator:      " + gModem.operatorName);
    Serial.println("Signal:        " + String(gModem.signalQuality));
    Serial.println("NetType:       " + gModem.netType);
    Serial.println("CCID:          " + gModem.simCCID);
    Serial.println("IMEI:          " + gModem.simIMEI);
    Serial.println("Ido/NTP:       " + String(gTime.synced ? "OK " : "nincs ") + gTime.localTime);
    Serial.println("MAC:           " + WiFi.macAddress());
    Serial.println("ESP-NOW CH:    " + String(WiFi.channel()));
    if (gSta.mode == NetMode::STA_CONNECTED) {
      Serial.println("STA SSID:      " + gSta.targetSSID);
      Serial.println("STA IP:        " + WiFi.localIP().toString());
    }
    Serial.println("Free heap:     " + String(ESP.getFreeHeap()));
    Serial.println("Uptime:        " + String(millis() / 1000) + "s");
  }
  else if (cmd == "reinit") {
    Serial.println("Modem ujraindit...");
    gModemInitRequested = true;
  }
  else if (cmd == "diag") {
    Serial.println("=== DIAG LOG ===");
    Serial.print(diagDump());
    Serial.println("================");
  }
  else if (cmd == "ble") {
    startBlePairingMode(180);
    Serial.println("BLE ablak megnyitva (180 mp).");
  }
#if CURRENT_DEVICE_ROLE == ROLE_SERVER
  else if (cmd.startsWith("at ")) {
    if (lockModemBus(3000UL)) {
      String atcmd = cmd.substring(3);
      modemSerial.println("AT" + atcmd);
      delay(500);
      while (modemSerial.available()) Serial.write(modemSerial.read());
      Serial.println();
      unlockModemBus();
    } else {
      Serial.println("Modem foglalt, probald ujra!");
    }
  }
  else if (cmd == "gwtoken") {
    Serial.println(gGatewaySecret.length() >= 16
        ? "Gateway token: KONFIGURALVA (" + String(gGatewaySecret.length()) + " kar)"
        : "Gateway token: NINCS BEALLITVA (hasznald: gwtoken <min_16_karakteres_titok>)");
  }
  else if (cmd.startsWith("gwtoken ")) {
    String tok = cmd.substring(8);
    tok.trim();
    if (tok.length() >= 16) {
      saveGatewayToken(tok);
      Serial.println("[SUPABASE] Gateway token elmentve (XTEA NVS)!");
    } else {
      Serial.println("[SUPABASE] Hiba: legalabb 16 karakteres gateway_secret szukseges!");
    }
  }
#endif
  else if (cmd == "rkey") {
    Serial.print("Rádió kulcs státusz: ");
    Serial.println(radioCryptoIsCustomKey() ? "EGYEDI (szigorú AES-256-GCM)" : "IDEIGLENES ALAP (figyelem!)");
    Serial.println("Ujjlenyomat (SHA-256): " + radioCryptoGetKeyFingerprint());
  }
  else if (cmd == "rkey gen") {
    String gen = radioCryptoGenerateRandomKeyHex();
    if (radioCryptoSetKeyHex(gen)) {
      Serial.println("[RCRYPT] Új 256-bites rádió kulcs generálva és NVS-be mentve!");
      Serial.println("Másold be a monitorokon (rkey <kulcs>): " + gen);
      Serial.println("Ujjlenyomat: " + radioCryptoGetKeyFingerprint());
    } else {
      Serial.println("[RCRYPT] Hiba a kulcs mentésekor!");
    }
  }
  else if (cmd.startsWith("rkey ")) {
    String hex = cmd.substring(5);
    hex.trim();
    if (radioCryptoSetKeyHex(hex)) {
      Serial.println("[RCRYPT] Közös rádió kulcs elmentve! Szigorú AES-256-GCM mód aktív.");
      Serial.println("Ujjlenyomat: " + radioCryptoGetKeyFingerprint());
    } else {
      Serial.println("[RCRYPT] Hiba: pontosan 64 hexadecimális karakter kell!");
    }
  }
  else if (cmd == "help") {
    Serial.println("Parancsok:");
    Serial.println("  status   - modem/halozat allapot");
    Serial.println("  reinit   - modem ujraindit");
    Serial.println("  diag     - esemenynaplo");
    Serial.println("  ble      - BLE ablak nyitasa (180s)");
    Serial.println("  rkey     - radio AES-256-GCM kulcs allapot (rkey gen / rkey <64hex>)");
    Serial.println("  gwtoken  - Supabase Gateway token beallitasa (gwtoken <titok>)");
    Serial.println("  at <cmd> - AT parancs kuldese (pl: at +CSQ)");
    Serial.println("  help     - ez a lista");
  }
  else {
    Serial.println("Ismeretlen parancs. Ird: help");
  }
}

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
// STAB-FW-02 & RES-FW-01: Dedicated background FreeRTOS task for slow SIM7000G AT/HTTPS/GNSS
// operations so the main loop() (60s syrup pump safety cutoff + ESP-NOW theft alarms) never stalls.
// On modem failure, modemPowerOff() cuts SIM7000G power with exponential backoff (5/15/60 min);
// after a good GPS fix (hdop < 2.5) or 180 s timeout, gnssStop() powers down the ~45 mA GNSS+LNA circuit.
static TaskHandle_t sModemWorkerHandle = nullptr;

/**
 * @brief Core 0 FreeRTOS worker managing cellular modem lifecycle, GNSS, NTP, SMS, and Supabase sync.
 *
 * @param param Unused FreeRTOS task parameter.
 */
static void modemWorkerTask(void* param) {
  (void)param;
  bool startupPhaseDone = false;
  uint8_t modemFailCount = 0;
  unsigned long nextModemRetryAtMs = 0;
  bool retryScheduled = false;

  for (;;) {
    unsigned long now = millis();

    // Trigger initial modem/network search 2.5 s after boot.
    if (!startupPhaseDone && (now - gModem.bootTime > 2500UL)) {
      startupPhaseDone = true;
      diagAdd("SIM7000G halozatkereses inditasa (hatter task)...");
      gModemInitRequested = true;
    }

    if (retryScheduled && (long)(now - nextModemRetryAtMs) >= 0) {
      retryScheduled = false;
      gModemInitRequested = true;
    }

    if (gModemInitRequested) {
      gModemInitRequested = false;
      if (lockModemBus(30000UL)) {
        if (!gModem.powered) {
          modemPowerOn();
        }
        bool ok = modemInit();
        diagAdd(ok ? "Modem init OK" : "Modem init HIBA: " + gModem.lastError);
        if (ok) {
          modemFailCount = 0;
          retryScheduled = false;
          gnssStart();
          dataConnEnable();
        } else {
          // RES-FW-01: Power off the modem on failed network registration (~80-300 mA savings)
          // and schedule exponential backoff (5 min -> 15 min -> 60 min).
          modemPowerOff();
          if (modemFailCount < 4) modemFailCount++;
          unsigned long backoffMin = (modemFailCount == 1) ? 5UL : (modemFailCount == 2 ? 15UL : 60UL);
          nextModemRetryAtMs = millis() + backoffMin * 60000UL;
          retryScheduled = true;
          diagAdd("[ENERGIA] SIM7000G kikapcsolva, ujraproba " + String(backoffMin) + " perc mulva.");
        }
        unlockModemBus();
      }
    }

    if (gModem.ready && lockModemBus(5000UL)) {
      monitorCall();
      updateModemStats();
      gnssLoop();
      // RES-FW-01: On a fixed-site server, stop GNSS+LNA once a stable fix (or 3 min timeout) is reached.
      if (gGnss.enabled) {
        bool goodFix = (gGnss.fix && gGnss.hdop > 0.0f && gGnss.hdop < 2.5f);
        bool timedOut = (millis() - gGnss.startedAt > 180000UL);
        if (goodFix || timedOut) {
          if (goodFix) {
            gnssSaveAssist(gGnss.lat, gGnss.lon, gGnss.hdop);
          }
          gnssStop();
        }
      }
      ntpLoop();
      smsInboxLoop();

      // Send one-time boot notification via Ntfy once NTP time and cellular data are ready.
      if (!gStartupNtfySent && gTime.synced && gData.active) {
        gStartupNtfySent = true;
        if (gNtfyStartupMsg) {
          bool sent = ntfy.send("A szerver elindult es az ido szinkronizalva van!", "Rendszer Start", NtfyPriority::Default);
          diagAdd(sent ? "Ntfy boot uzenet elkuldve." : "Ntfy kuldesi hiba.");
        }
      }

      // Process queued outbound SMS requests serially while holding the modem bus lock.
      if (gSmsSendRequested) {
        gSmsSendRequested = false;
        gSmsSendInProgress = true;
        gSmsSendDone = false;
        String err = sendSMS(gSmsPendingNum, gSmsPendingText);
        gSmsSendResult = err;
        gSmsSendDone = true;
        gSmsSendInProgress = false;
        if (err.length() == 0) {
          gLastSms = millis();
          diagAdd("SMS OK -> " + gSmsPendingNum + " (" + String(gSmsPendingText.length()) + " kar)");
        } else {
          diagAdd("SMS HIBA -> " + gSmsPendingNum + ": " + err);
        }
      }
      unlockModemBus();
    }

    supabaseSyncLoop();
    vTaskDelay(pdMS_TO_TICKS(50));
  }
}
#endif

// ─── Arduino Setup & Main Loop ──────────────────────────────

/**
 * @brief Initializes peripherals, storage, Wi-Fi/ESP-NOW or CAN, and role-specific subsystems.
 *
 * Wireless ROLE_MONITOR builds execute a single wake cycle (`runMonitorWakeCycle`)
 * and return immediately to deep sleep. Server builds start the modem worker task
 * on Core 0, BLE GATT server, Supabase sync, and syrup pump manager.
 */
void setup() {
  Serial.begin(115200);

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR && !IS_WIRED_CAN
  delay(40);
  Serial.println(F("\n=== KB Kaptarmonitor (ROLE_MONITOR) ebredes ==="));
  EEPROM.begin(EEPROM_SIZE);
  runMonitorWakeCycle();
  return;
#endif

  delay(500);
  Serial.println(F("\n=== KB Szerver indul (Headless) ==="));

  Wire.begin(SENS_I2C1_SDA_DEFAULT, SENS_I2C1_SCL_DEFAULT);
  delay(50);
  if (setPowerBoostKeepOn(true)) {
    Serial.println("IP5306 Boost engedelyezve.");
  }

  modemSerial.setRxBufferSize(1024);

  if (!LittleFS.begin(true)) Serial.println("LittleFS MOUNT HIBA");
  else Serial.println("LittleFS OK");

  EEPROM.begin(EEPROM_SIZE);

  loadLedConfig();
  ledPinReinit();
  gnssLoadAssist();
  loadSmsInboxLimit();
  loadSensorConfig();
  sensorsApplyEnabled();
  loadNtfyConfig();

  gApChannel = EEPROM.read(ADDR_CHANNEL);
  if (gApChannel < 1 || gApChannel > 13) gApChannel = DEFAULT_CHANNEL;

  WiFi.disconnect(true, true);
  WiFi.mode(WIFI_STA);
  esp_wifi_set_ps(WIFI_PS_MIN_MODEM); // RES-FW-01: Unconditional Wi-Fi modem-sleep power saving.
  esp_wifi_set_channel(gApChannel, WIFI_SECOND_CHAN_NONE);

#if IS_WIRED_CAN
  initCanBus();
  Serial.println("[COMM] Vezetekes CAN busz (TJA1043) inicializalva.");
#else
  initServerEspNow();
#endif

  ntfy.setDebugStream(&Serial);
  ntpStart();

  gModem.bootTime = millis();

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
  modemPowerOn();
  initSupabaseSync();
  initBleServer();
  syrupManagerInit();
  xTaskCreatePinnedToCore(
    modemWorkerTask,
    "modem_worker",
    8192,
    nullptr,
    1,
    &sModemWorkerHandle,
    0
  );
#elif CURRENT_DEVICE_ROLE == ROLE_WEATHER_STATION
  Serial.println("[ROLE] Kulonallo idojaras-allomas inditva.");
#elif CURRENT_DEVICE_ROLE == ROLE_SCALE
  Serial.println("[ROLE] Merleg szerepkor inditva.");
#endif

  diagAdd("Rendszer elindult (Headless).");
  Serial.println(F("=== Kesz. Ird 'help' a serial parancsokhoz. ==="));
}

/**
 * @brief Main Core 1 loop handling low-latency radio/CAN RX, LEDs, serial CLI, sensors, BLE, and syrup safety.
 */
void loop() {
#if IS_WIRED_CAN
  canBusLoop();
#endif

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
  processEspNowQueue();
  // Defer Wi-Fi STA auto-connect by 7.5 s to avoid peak current overlap with modem boot.
  if (!gDelayedWifiStarted && (millis() - gModem.bootTime > 7500UL)) {
    gDelayedWifiStarted = true;
    esp_wifi_set_ps(WIFI_PS_MIN_MODEM);
    wifiStaTryAutoConnect();
  }
#endif

  updateLED();
  handleSerial();
  wifiStaLoop();
  wifiStaWatchdog();
  sensorsLoop();
#if CURRENT_DEVICE_ROLE == ROLE_SERVER
  bleLoop();
  syrupManagerLoop();
#endif

  delay(2);
}