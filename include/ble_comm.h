/**
 * @file ble_comm.h
 * @brief BLE GATT communication, "Boss on Site" maintenance authentication,
 *        passive 0xBEE5 TOTP beacon scanning, and Data Mule offline sync.
 *
 * Manages the on-demand Nordic UART Service (NUS) server on the gateway,
 * Hall/reed magnet triggers, pre-alarm verification windows for hive movement,
 * and paginated synchronization of authorized BLE keyrings to field monitors.
 */

#pragma once

#include <Arduino.h>
#include "stolen_beacon.h"

// ─── Nordic UART Service (NUS) Standard UUIDs ───────────────────────────────
#define BLE_SERVICE_UUID           "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
#define BLE_CHARACTERISTIC_RX_UUID "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
#define BLE_CHARACTERISTIC_TX_UUID "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

// Security note (SEC-FW-02): No hardcoded default unlock secret; on first boot,
// a unique CSPRNG secret is generated and persisted in encrypted NVS.
#define DEFAULT_BOSS_HMAC_SECRET   ""

// Rolling BLE Boss/Helper presence beacon Manufacturer ID (0xBEE5 -> LE: 0xE5, 0xBE)
#define BOSS_BLE_MANUFACTURER_ID   0xBEE5
// Stolen hive distress / SOS beacon Manufacturer ID (0xBEE6 -> LE: 0xE6, 0xBE)
#define STOLEN_BLE_MANUFACTURER_ID 0xBEE6
// Authorized-presence hive movement BLE ping Manufacturer ID (0xBEE7 -> LE: 0xE7, 0xBE)
// Emitted only when an authorized 0xBEE5 phone was just verified nearby so the phone app
// can scream immediately if a non-migrating hive is lifted during pastoral loading.
#define MOTION_BLE_MANUFACTURER_ID 0xBEE7
// Maximum number of authorized phone keys stored in the local BLE keyring
#define MAX_AUTH_BLE_KEYS          12

/**
 * @brief Entry in the authorized phone BLE keyring used for 0xBEE5 TOTP verification.
 */
struct AuthBleKeyEntry {
    char     tagHex[9];      ///< 8-character uppercase hex tag + '\0' (e.g., "8F3A19C2")
    uint8_t  tagBytes[4];    ///< 4-byte binary identifier matched against adv payload
    uint8_t  secret[16];     ///< 16-byte (128-bit) shared HMAC-SHA256 secret
    char     role;           ///< 'F' = Boss (admin), 'S' = Helper
    char     name[16];       ///< Short display name for diagnostic logging
    uint32_t lastAcceptedStep; ///< Last accepted 30-second TOTP step for replay protection
};

// ─── BLE Server Lifecycle & Main Loop ───────────────────────────────────────

/**
 * @brief Initializes the NimBLE GATT server, NUS characteristics, RX queue,
 *        Hall sensor pin, boss HMAC secret, and NVS-backed BLE keyring.
 *        Keeps BLE advertising disabled until triggered.
 */
void initBleServer();

/**
 * @brief Periodic BLE service routine called from the main loop.
 *        Polls the magnet trigger, processes queued GATT commands, evaluates
 *        pending movement pre-alarms, enforces pairing timeouts, and streams live status.
 */
void bleLoop();

/**
 * @brief Starts BLE advertising in stealth/pairing mode for the given duration.
 * @param durationSec Advertising window length in seconds (extends if already active).
 */
void startBlePairingMode(uint32_t durationSec = 180);

/**
 * @brief Stops BLE advertising, disconnects any active client, and frees the
 *        2.4 GHz radio back to ESP-NOW.
 */
void stopBlePairingMode();

/** @brief Returns true while the BLE pairing/advertising window is active. */
bool isBleActive();

/** @brief Returns true if a BLE central client is currently connected. */
bool isBleConnected();

// ─── "Boss on Site" Maintenance Mode & HMAC-SHA256 Authentication ───────────

/** @brief Returns true if maintenance mode is currently active and unexpired. */
bool isBossMaintenanceActive();

/** @brief Returns remaining maintenance mode duration in seconds (0 if inactive). */
uint32_t getBossMaintenanceRemainingSec();

/** @brief Returns the authentication source tag (e.g., "hall_magnet", "ble_verified", or "none"). */
String getBossAuthSource();

/** @brief Returns the current random challenge nonce, generating one if unset. */
String getCurrentBossNonce();

/** @brief Returns the advertised BLE device name (e.g., "BeeServer_XXXX"). */
String getBleServerName();

/** @brief Loads the boss HMAC secret from XTEA-encrypted NVS or generates a new CSPRNG one. */
void ensureBossSecretLoaded();

/** @brief Returns the active boss HMAC secret, loading it first if needed. */
String getBossSecret();

/**
 * @brief Validates and persists a new boss HMAC secret into XTEA-encrypted NVS.
 * @param secret New secret string (must be at least 6 characters after trimming).
 */
void saveBossSecret(const String& secret);

/**
 * @brief Computes a lowercase 64-character hex HMAC-SHA256 digest using mbedTLS.
 * @param secret Shared HMAC key.
 * @param message Message payload (typically the challenge nonce).
 * @return Hex-encoded HMAC-SHA256 string.
 */
String computeHmacSha256Hex(const String& secret, const String& message);

/**
 * @brief Verifies a client's challenge-response HMAC signature in constant time
 *        and activates maintenance mode on success; rotates the nonce either way.
 * @param clientNonce Nonce echoed by the client.
 * @param clientHmacHex 64-char hex HMAC-SHA256 over the nonce.
 * @param durationSec Requested maintenance window in seconds (defaults to 1800 if 0).
 * @param sourceTag Diagnostic tag identifying the auth channel.
 * @return true if authentication succeeded, false otherwise.
 */
bool verifyAndActivateBossAuth(
    const String& clientNonce,
    const String& clientHmacHex,
    uint32_t durationSec,
    const String& sourceTag
);

/**
 * @brief Activates or extends maintenance mode (clamped to 60..14400 s) and clears
 *        any pending pre-alarm.
 * @param durationSec Maintenance duration in seconds.
 * @param sourceTag Source identifier for diagnostics.
 */
void activateBossMaintenanceMode(uint32_t durationSec, const String& sourceTag);

/** @brief Immediately terminates maintenance mode and restores armed tamper detection. */
void clearBossMaintenanceMode();

/**
 * @brief Handles a hive movement/tilt/tamper event from a field monitor.
 *        Suppresses the alarm if maintenance mode is active or a nearby 0xBEE5 beacon
 *        is detected; otherwise opens a ~5.5 s pre-alarm BLE search window before
 *        checking cloud presence and dispatching an alert.
 * @param monitorMac Source monitor MAC address.
 * @param alertReason Human-readable trigger reason.
 * @param tiltDeg Measured tilt angle in degrees.
 */
void triggerMonitorMovementAlert(
    const String& monitorMac,
    const String& alertReason,
    float tiltDeg = 0.0f
);

// ─── Data Mule Offline JSON Sync & Hive Configuration ───────────────────────

/**
 * @brief Serializes cached radio node telemetry and maintenance state into a
 *        "mule_bundle" JSON document for offline retrieval via BLE.
 */
String buildDataMuleJson();

/**
 * @brief Persists per-hive configuration received from the mobile app to LittleFS.
 * @param mac Target hive monitor MAC address.
 * @param locked Whether tamper lock is enabled.
 * @param acousticMin Acoustic sampling/reporting interval in minutes (defaults to 60 if 0).
 * @param feedingMode Feeding mode string stored in the hive config file.
 * @return true if written successfully.
 */
bool applyMuleHiveConfigJson(const String& mac, bool locked, uint16_t acousticMin, const String& feedingMode);

/**
 * @brief Loads previously synced per-hive configuration from LittleFS.
 * @param mac Target hive monitor MAC address.
 * @param outLocked Optional output for the locked flag.
 * @param outAcousticMin Optional output for the acoustic interval in minutes.
 * @return true if a valid config file existed and parsed cleanly.
 */
bool getMuleHiveConfig(const String& mac, bool* outLocked, uint16_t* outAcousticMin);

/**
 * @brief Sends a JSON payload over the BLE TX characteristic using MTU-safe chunking.
 * @param json JSON string to transmit via GATT notifications.
 */
void sendBleResponse(const String& json);

/**
 * @brief Polls the stealth Hall/reed magnet sensor (active LOW).
 *        Holding >1.5 s opens the BLE pairing window (180 s); holding >4 s or a
 *        double-tap within 4 s activates 30-minute Boss maintenance mode.
 */
void checkMagnetTrigger();

// ─── Authorized BLE Keyring Sync (Supabase -> Server -> Monitor) & 0xBEE5 Scan ─

/** @brief Returns the current version number of the authorized BLE keyring. */
uint32_t getAuthorizedBleKeysVersion();

/** @brief Returns the number of loaded authorized BLE key entries. */
int getAuthorizedBleKeyCount();

/**
 * @brief Parses a JSON keyring payload from cloud sync or NVS, updates the active
 *        keyring in RAM while preserving per-key replay steps, and saves to NVS.
 * @param jsonBody Raw JSON string containing "ver" and "keys" array (or "unchanged").
 * @return true if valid and applied/unchanged.
 */
bool applyAuthorizedBleKeysJsonPayload(const String& jsonBody);

/**
 * @brief Exports a single-key page of the BLE keyring as compact JSON sized to
 *        fit safely within the 250-byte ESP-NOW/LoRa frame limit.
 * @param clientKnownVer Keyring version currently held by the monitor.
 * @param pageIndex Zero-based page index to export.
 * @param outTotalPages Optional output receiving total page count (0 if up to date).
 * @return Compact JSON chunk, or empty string if no update is needed.
 */
String exportCompactBleKeyChunkJson(uint32_t clientKnownVer, uint8_t pageIndex, uint8_t* outTotalPages = nullptr);

/**
 * @brief Ingests a paginated BLE keyring chunk from a server comm_ack on the monitor.
 *        Stages pages in RTC RAM across deep-sleep cycles and commits to NVS once all pages arrive.
 * @param ackJson JSON ACK payload containing "kv", "kp", "kt", and "k".
 * @return true when all pages of the new version have been assembled and committed.
 */
bool ingestMonitorBleKeyChunkJson(const String& ackJson);

/** @brief Ensures the BLE keyring has been loaded from encrypted NVS into RAM. */
void ensureBleKeyringLoaded();

/**
 * @brief Performs a short active BLE scan for an authorized 0xBEE5 TOTP HMAC-SHA256
 *        phone beacon within RSSI range, enforcing replay and clock-window checks.
 * @param scanDurationMs Maximum scan duration in milliseconds.
 * @param minRssi Minimum RSSI threshold in dBm to accept proximity.
 * @param outMatchedWho Optional output receiving the matched key name and hex tag.
 * @return true if a valid, non-replayed authorized beacon was verified.
 */
bool scanForAuthorizedBlePhone(
    uint32_t scanDurationMs = 2600,
    int8_t minRssi = -75,
    String* outMatchedWho = nullptr
);

/**
 * @brief Emits a short (~380 ms) non-connectable 0xBEE7 BLE advertisement burst
 *        reporting that this monitor was physically moved while an authorized
 *        beekeeper phone was verified nearby.
 *
 * Allows the mobile app to sound an immediate wrong-hive siren if at least one
 * hive is selected for pastoral migration and a non-selected ("stay here") hive
 * is lifted by mistake.
 *
 * @param tiltDeg Peak measured tilt angle in degrees.
 * @param eventSeq Monotonic 16-bit sequence counter for client-side deduplication.
 * @param burstMs Advertisement burst duration in milliseconds (default 380 ms).
 */
void broadcastAuthorizedMotionPingBle(
    float tiltDeg,
    uint16_t eventSeq,
    uint32_t burstMs = 380
);