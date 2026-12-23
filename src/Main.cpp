/*
 * KB SIM7000G / ESP32-S3 vezérlő (Headless – BLE / ESP-NOW / CAN / GSM)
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

// ─── Külső hivatkozások ─────────────────────────────────────
extern void monitorCall();
extern void updateModemStats();
extern int gSmsInboxLimit;
extern bool gNtfyStartupMsg;

// ─── Globális állapotok ─────────────────────────────────────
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

// ─── IP5306 Tápvezérlés (T-SIM7000G specifikus) ─────────────
#define IP5306_ADDR         0x75
#define IP5306_REG_SYS_CTL0 0x00

bool setPowerBoostKeepOn(bool en) {
  Wire.beginTransmission(IP5306_ADDR);
  Wire.write(IP5306_REG_SYS_CTL0);
  Wire.write(en ? 0x37 : 0x35);
  return Wire.endTransmission() == 0;
}

// ─── Segédfüggvények ────────────────────────────────────────
void loadSmsInboxLimit() {
  gSmsInboxLimit = EEPROM.read(ADDR_SMS_INBOX_LIMIT);
  if (gSmsInboxLimit == 0 || gSmsInboxLimit == 255) {
    gSmsInboxLimit = SMS_INBOX_DEFAULT_LIMIT;
  }
}

// ─── LED Kezelés ────────────────────────────────────────────
enum class LedPhase {
  NET_ON, NET_GAP1, NET_GAP2, NET_OFF_PAUSE,
  GNSS_ON, GNSS_GAP1, GNSS_GAP2, GNSS_OFF_PAUSE,
  LONG_PAUSE
};
static LedPhase ledPhase = LedPhase::NET_ON;
static unsigned long ledPhaseStart = 0;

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

// ─── Soros Port Parancsok ───────────────────────────────────
void handleSerial() {
  if (!Serial.available()) return;
  Serial.setTimeout(50);
  String cmd = Serial.readStringUntil('\n');
  cmd.trim();
  if (cmd.length() == 0) return;
  Serial.println(">> " + cmd);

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
  else if (cmd.startsWith("at ")) {
    String atcmd = cmd.substring(3);
    modemSerial.println("AT" + atcmd);
    delay(500);
    while (modemSerial.available()) Serial.write(modemSerial.read());
    Serial.println();
  }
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
    Serial.println("  at <cmd> - AT parancs kuldese (pl: at +CSQ)");
    Serial.println("  help     - ez a lista");
  }
  else {
    Serial.println("Ismeretlen parancs. Ird: help");
  }
}

// ─── Fő Ciklusok ────────────────────────────────────────────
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
#elif CURRENT_DEVICE_ROLE == ROLE_WEATHER_STATION
  Serial.println("[ROLE] Kulonallo idojaras-allomas inditva.");
#elif CURRENT_DEVICE_ROLE == ROLE_SCALE
  Serial.println("[ROLE] Merleg szerepkor inditva.");
#endif

  diagAdd("Rendszer elindult (Headless).");
  Serial.println(F("=== Kesz. Ird 'help' a serial parancsokhoz. ==="));
}

void loop() {
#if IS_WIRED_CAN
  canBusLoop();
#endif

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
  processEspNowQueue();
  if (!gDelayedWifiStarted && gModem.ready) {
    static unsigned long modemStableTime = 0;
    if (modemStableTime == 0) modemStableTime = millis();

    if (millis() - modemStableTime > 5000) {
      gDelayedWifiStarted = true;
      diagAdd("Hardver stabilizalodott. Mentett Wi-Fi (STA) keresese a hatterben...");
      esp_wifi_set_ps(WIFI_PS_MIN_MODEM);
      wifiStaTryAutoConnect();
    }
  }

  static bool startupPhaseDone = false;
  if (!startupPhaseDone && millis() - gModem.bootTime > 2500) {
    startupPhaseDone = true;
    diagAdd("SIM7000G halozatkereses inditasa...");
    gModemInitRequested = true;
  }

  if (gModemInitRequested) {
    gModemInitRequested = false;
    bool ok = modemInit();
    diagAdd(ok ? "Modem init OK" : "Modem init HIBA: " + gModem.lastError);
    if (ok) {
      gnssStart();
      dataConnEnable();
    }
  }

  monitorCall();
  updateModemStats();
  gnssLoop();
  ntpLoop();
  smsInboxLoop();

  if (!gStartupNtfySent && gTime.synced && gData.active) {
    gStartupNtfySent = true;
    if (gNtfyStartupMsg) {
      diagAdd("NTP szinkronizalva. Boot teszt uzenet kuldese...");
      bool sent = ntfy.send("A szerver elindult es az ido szinkronizalva van!", "Rendszer Start", NtfyPriority::Default);
      diagAdd(sent ? "Ntfy boot uzenet elkuldve." : "Ntfy kuldesi hiba.");
    }
  }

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

  supabaseSyncLoop();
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