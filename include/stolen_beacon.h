/**
 * @file stolen_beacon.h
 * @brief Multi-network BLE anti-theft beacon generator (Apple Find My, Google Find Hub, 0xBEE6 SOS).
 *
 * Manages P-224 public-key slots (user-provisioned or deterministically derived from eFuse MAC
 * and boss secret in encrypted NVS `theft_cfg`), computes adaptive sleep intervals, and emits
 * low-power 80 MHz BLE advertising bursts when a hive monitor is in stolen mode.
 */
#pragma once

#include <Arduino.h>

#ifndef MAX_AIRTAG_PUBKEY_SLOTS
/**
 * @brief Maximum number of rotating 28-byte (56-hex-char) P-224 public-key slots.
 */
#define MAX_AIRTAG_PUBKEY_SLOTS 4
#endif

/**
 * @brief Validates and saves a user-supplied 28-byte (56 hex chars) AirTag/Find My public key to NVS (`theft_cfg`).
 * @param pubKey56Hex 56-character hexadecimal public key (X coordinate).
 * @param slot Key slot index (wrapped modulo `MAX_AIRTAG_PUBKEY_SLOTS`).
 * @return True if @p pubKey56Hex is valid 56-char hex and persisted; false otherwise.
 */
bool setAirtagPublicKeyHex(const String& pubKey56Hex, uint8_t slot = 0);

/**
 * @brief Retrieves the 56-hex-char public key for @p slot (user-set or deterministic SECP224R1 auto-derived).
 *
 * When returning an auto-derived key and @p outPrivKey56Hex is non-null, writes its matching
 * 56-hex-char private key; for user-supplied public keys, sets `*outPrivKey56Hex` to `""`.
 *
 * @param slot Key slot index (wrapped modulo `MAX_AIRTAG_PUBKEY_SLOTS`).
 * @param outPrivKey56Hex Optional output string receiving the derived private key hex if available.
 * @return Uppercase 56-character hexadecimal public key.
 */
String getAirtagPublicKeyHex(uint8_t slot = 0, String* outPrivKey56Hex = nullptr);

/**
 * @brief Computes the adaptive deep-sleep interval (seconds) between stolen beacon bursts.
 * @param stolenElapsedSec Total elapsed seconds since entering stolen mode.
 * @param isMoving True while movement is still recent (returns 4 s); stationary returns 10 s (<48 h) or 15 s (>=48 h).
 * @return Recommended sleep duration in seconds.
 */
uint32_t getStolenBeaconIntervalSec(uint32_t stolenElapsedSec, bool isMoving);

/**
 * @brief Emits sequential BLE advertisements across Apple Find My (0x004C), Google Find Hub (0xFEAA),
 *        and proprietary HMAC-SHA256-signed 0xBEE6 SOS frames, then tears down NimBLE.
 *
 * Temporarily lowers CPU frequency to 80 MHz during transmission, rotates keys every 15 minutes
 * of @p stolenElapsedMin, adjusts TX power based on battery voltage/motion, and clamps individual
 * burst windows to at most 30 ms / 25 ms / 20 ms for battery preservation.
 *
 * @param monitorId Numeric hive monitor identifier embedded in Find Hub and 0xBEE6 payloads.
 * @param batteryMv Current battery voltage (mV) encoded in battery status flags/fields.
 * @param stolenElapsedMin Elapsed minutes in stolen mode (controls 15-minute key rotation).
 * @param isMoving True if recent motion was detected (elevates TX power when battery permits).
 * @param appleFindMyMs Apple Find My (0x004C subtype 0x12) TX duration in ms (0 disables; capped at 30 ms).
 * @param googleFindHubMs Google Find Hub (0xFEAA) TX duration in ms (0 disables; capped at 25 ms).
 * @param beeSosMs Custom 0xBEE6 HMAC-signed SOS TX duration in ms (0 disables; capped at 20 ms).
 */
void broadcastStolenAirtagBurst(
    uint8_t monitorId,
    uint16_t batteryMv,
    uint32_t stolenElapsedMin,
    bool isMoving = false,
    uint32_t appleFindMyMs = 260,
    uint32_t googleFindHubMs = 180,
    uint32_t beeSosMs = 100
);