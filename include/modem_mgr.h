/**
 * @file modem_mgr.h
 * @brief SIM7000G cellular modem manager for LTE/GSM, SMS, voice calls, data, and LEDs.
 *
 * Orchestrates TinyGSM initialization, SIM PIN/CCID handling, manual/automatic
 * carrier selection, AT diagnostics, GPRS/CNACT packet data, ICMP ping,
 * HTTPS Ntfy alerts, UCS2-capable SMS inbox polling, alert voice calls, and
 * hardware/AT status LED control.
 */

//modem_mgr.h

#pragma once
#include <Arduino.h>
#include "config.h"
#include "crypto.h"
#include "modem_utils.h"
#include "modem_types.h"
#include "NtfyClient.h" 
#include "time_mgr.h"

/// TinyGSM target modem driver selection and UART receive buffer size
#define TINY_GSM_MODEM_SIM7000
#define TINY_GSM_RX_BUFFER 1024
/// Default number of received SMS messages retained in the circular inbox
#define SMS_INBOX_DEFAULT_LIMIT 10

#include <TinyGsmClient.h>

/// UART peripheral connected to the SIM7000G modem
extern HardwareSerial modemSerial;
/// Global TinyGSM modem instance bound to modemSerial
extern TinyGsm modem;

/// Async flags coordinating SMS sending and modem re-initialization across tasks/UI
extern bool gSmsSendRequested;
extern bool gSmsSendInProgress;
extern bool gModemInitRequested;

/// Global cellular modem runtime and diagnostic state
extern ModemState gModem;
/// Saved numeric PLMN code for manual operator lock (empty = automatic)
extern String gManualNetCode;

// ─── AT Status & Snapshot State ─────────────────────────────────────────────
extern bool gAtStatusInProgress;
extern String gAtStatusSnapshot;
extern unsigned long gAtStatusSnapshotAt;

/// Forward declaration of the diagnostic ring-buffer logger
extern void diagAdd(const String& msg);

// ─── Serial Logging & Polling Constants ─────────────────────────────────────
#define MLOG(x)   Serial.println(F("[MODEM] " x))
#define MLOGv(x)  Serial.println("[MODEM] " + String(x))
#define SMS_POLL_INTERVAL_MS 30000UL

// ─── Modem Power, Initialization & Network Selection ────────────────────────

/** @brief Checks UART responsiveness and pulses MODEM_PWRKEY if needed to power on the SIM7000G. */
void modemPowerOn();

/** @brief Issues TinyGSM poweroff and clears powered/ready/registered state flags. */
void modemPowerOff();

/** @brief Queries AT+CNSMOD? and returns a human-readable radio access technology string (GSM/LTE-M/NB-IoT). */
String getNetType();

/** @brief Queries AT+CCLK? and formats the modem's network clock as "YYYY-MM-DD HH:MM:SS". */
String modemGetTime();

/** @brief Returns the best available timestamp string (NTP local time if synced, else modem CCLK). */
String bestAvailableTimestamp();

/** @brief Refreshes signal quality (CSQ), registration, operator name, and netType every 15 s when idle. */
void updateModemStats();

/**
 * @brief Runs the 5-phase SIM7000G initialization sequence (UART, TinyGSM init/restart,
 *        SIM/PIN unlock, IMEI/CCID read, and manual or automatic network registration).
 * @return true if the modem initialized and registered on the cellular network.
 */
bool modemInit();

/** @brief Loads the saved manual PLMN operator code from LittleFS (/net.cfg). */
void loadNetConfig();

/** @brief Persists the manual PLMN operator code (or empty string for auto) to LittleFS (/net.cfg). */
void saveNetConfig(const String& netCode);

/** @brief Locks onto a specific numeric operator code via AT+COPS=1,2 and saves on success. */
String setManualNetwork(const String& code, int act);

/** @brief Restores automatic operator selection via AT+COPS=0 and clears saved manual code. */
String setAutoNetwork();

/** @brief Runs AT+COPS=? (up to 45 s timeout) and returns the raw available networks list. */
String scanAvailableNetworks();

/** @brief Overload/redeclaration: sets manual numeric network operator with default RAT. */
String setManualNetwork(const String& numericCode, int act = 7);

/** @brief Restores automatic network selection via AT+COPS=0. */
String setAutoNetwork();

// ─── AT Communication & Diagnostics ─────────────────────────────────────────

/**
 * @brief Drains stale UART bytes, sends an AT command, and waits for a final response.
 * @param cmd Full AT command line.
 * @param timeoutMs Maximum wait time in milliseconds.
 * @return Trimmed modem response, or "(ures valasz / timeout)" if empty.
 */
String modemAtQuery(const String& cmd, unsigned long timeoutMs = 1200);

/** @brief Queries ~30 standard AT status commands and formats them into gAtStatusSnapshot. */
void refreshAtStatusSnapshot();

/**
 * @brief Packet data connection and ICMP ping state shared with the WebUI.
 */
struct DataConnState {
  bool active = false;         ///< True when PDP/CNACT bearer is active
  String ip = "";              ///< Assigned local IP address
  String lastError = "";       ///< Most recent connection/disconnection error
  bool inProgress = false;     ///< True while connect/disconnect is executing

  bool pingInProgress = false; ///< True while AT+SNPING4 is running
  String pingTarget = "";      ///< Target IP or hostname being pinged
  String pingResult = "";      ///< Formatted latency or failure message
  bool pingOk = false;         ///< True if the ping succeeded
};

/**
 * @brief Applies advanced RF/LTE radio configuration (+CNMP, +CGSMS, +CBANDCFG, +CMNB)
 *        across a +CFUN=0/+CFUN=1 radio reset and returns a command log.
 */
String modemApplyExpertConfig(const String& cnmp, const String& cgsms, const String& bands, const String& cmnb);

/** @brief Resets LTE/GSM expert parameters (+CNMP=38, +CGSMS=1, +CMNB=1, CAT-M bands 3,8,20) to defaults. */
void modemResetExpertConfig();

/// Global packet data connection state
extern DataConnState gData;

/**
 * @brief Represents one received SMS stored in the circular inbox buffer.
 */
struct ReceivedSms {
  String sender;              ///< Decoded sender phone number
  String timestamp;           ///< SMSC timestamp reported in +CMGL header
  String ourTimestamp;        ///< Local/modem timestamp captured upon receipt
  String text;                ///< Decoded SMS message body
  unsigned long receivedAt;   ///< millis() when the message was added
};

/// Circular SMS inbox storage
extern ReceivedSms gSmsInbox[SMS_INBOX_HARD_MAX];

extern int gSmsInboxCount;
extern int gSmsInboxHead;
extern int gSmsInboxLimit;
extern unsigned long gSmsTotalReceived;

extern unsigned long gLastSmsPoll;

/**
 * @brief Status LED hardware mapping and manual override state.
 */
struct LedConfig {
  uint8_t mode = DEFAULT_LED_MODE;     ///< LED mode enum (V1.0, V1.1, custom GPIO, or AT netlight)
  uint8_t customPin = DEFAULT_CUSTOM_PIN; ///< User-configured GPIO pin when mode is custom
  bool triggerOn = false;              ///< Current manual test output state
  bool manualOverride = false;         ///< True when manual test override suppresses auto blink
};

/// Global LED configuration instance
extern LedConfig gLed;

// ─── SIM, SMS, Voice Call & Data Operations ─────────────────────────────────

/** @brief Changes the SIM PIN via AT+CPWD="SC" and updates encrypted PIN storage. */
String changeSIMPin(const String& oldPin, const String& newPin);

/** @brief Reads the SMS Service Center (SMSC) number via AT+CSCA?. */
String getSmsc();

/** @brief Configures the SMS Service Center (SMSC) number via AT+CSCA=. */
String setSmsc(const String& number);

/** @brief Sends an SMS message to the target number and returns an empty string on success or error text. */
String sendSMS(const String& number, const String& text);

/** @brief Initiates a voice alert call to the specified number and tracks ring/hangup state. */
String startCall(const String& number);

/** @brief Terminates an active voice call (ATH) and resets call tracking flags. */
void hangUp();

/** @brief Monitors active voice calls for RING count (>=3), NO CARRIER/BUSY, answered +CLCC, or 60 s timeout. */
void monitorCall();

/** @brief Brings up GPRS/LTE data bearer ("internet" APN + AT+CNACT=1,1) and updates gData. */
String dataConnEnable();

/** @brief Tears down the active data bearer via AT+CNACT=1,0 and clears gData. */
String dataConnDisable();

/** @brief Runs an ICMP ping to targetIp via AT+SNPING4 and updates gData ping status. */
String dataConnPing(const String& targetIp);

/**
 * @brief Sends a notification message over HTTPS using the modem's native AT+SH* stack
 *        with TLS certificate verification (fallback/helper for Ntfy alerts).
 * @param message Plaintext alert body to POST to the configured Ntfy topic.
 * @return true if HTTP 200 was received.
 */
bool sendNtfyAlert(const String& message);

// ─── SMS Inbox Management & UCS2 Decoding ───────────────────────────────────

/** @brief Saves the circular SMS inbox capacity limit to EEPROM. */
void saveSmsInboxLimit(int limit);

/** @brief Loads the circular SMS inbox capacity limit from EEPROM. */
void loadSmsInboxLimit();

/** @brief Appends a decoded SMS entry into the circular gSmsInbox buffer. */
void smsInboxAdd(
    const String& sender,
    const String& timestamp,
    const String& text);

/** @brief Returns true if string s is a non-empty multiple-of-4 hex string (UCS2 candidate). */
bool looksLikeUcs2Hex(const String& s);

/** @brief Decodes a big-endian UCS2 hex string into UTF-8. */
String decodeUcs2Hex(const String& hex);

/** @brief Decodes UCS2 hex payloads to UTF-8 if detected, otherwise returns raw text unchanged. */
String autoDecodeSmsText(const String& raw);

/** @brief Polls unread SMS messages via AT+CMGL="REC UNREAD", stores them, and deletes read slots. */
void pollIncomingSms();

/** @brief Periodically triggers pollIncomingSms() every 30 s when the modem is ready and idle. */
void smsInboxLoop();

// ─── LED Configuration & Control ────────────────────────────────────────────

/** @brief Saves gLed.mode and gLed.customPin to EEPROM. */
void saveLedConfig();

/** @brief Loads gLed.mode and gLed.customPin from EEPROM with range validation. */
void loadLedConfig();

/** @brief Resolves the active GPIO pin number for the current LedConfig mode (-1 for AT netlight). */
int currentLedGpio();

/** @brief Configures the active LED GPIO pin as OUTPUT LOW if applicable. */
void ledPinReinit();

/** @brief Controls the SIM7000G onboard network LED via AT+CNETLIGHT. */
void setNetLightAT(bool on);

/** @brief Toggles the status LED manually and enables manualOverride mode. */
void ledTrigger();

/** @brief Clears manualOverride so automatic status blinking resumes. */
void ledSetAuto();