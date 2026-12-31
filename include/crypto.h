/**
 * @file crypto.h
 * @brief Device-bound XTEA encryption helpers for EEPROM and NVS (Preferences) storage.
 *
 * Uses 32-round XTEA (64-bit blocks, 128-bit key derived from the ESP32 eFuse MAC)
 * to protect sensitive credentials (Wi-Fi AP/STA passwords, SIM PIN, API keys, and
 * BLE secrets) stored in non-volatile memory.
 */

//crypto.h

#pragma once

#include <Arduino.h>
#include <EEPROM.h>
#include "config.h"

/**
 * @brief Encrypts up to 8 characters with the device-specific XTEA key.
 * @param plain Plaintext input (truncated to 8 bytes, zero-padded).
 * @return 16-character lowercase hex representation of the 8-byte ciphertext.
 */
String xteaEncryptStr(const String& plain);

/**
 * @brief Decrypts a single 8-byte XTEA ciphertext block into a printable ASCII string.
 * @param raw 8-byte encrypted input buffer.
 * @return Decrypted string, or empty string if non-printable bytes are found.
 */
String xteaDecryptStr(const uint8_t raw[8]);

// ─── Wi-Fi AP Password (32-byte EEPROM block, 4 XTEA blocks) ───────────────

/** @brief Encrypts and saves the SoftAP password (up to 31 chars) to EEPROM. */
void saveApPass(const String& pass);

/** @brief Loads and decrypts the SoftAP password from EEPROM, falling back to DEFAULT_AP_PASS. */
String loadApPass();

// ─── SIM PIN Storage (8-byte EEPROM block) ──────────────────────────────────

/** @brief Encrypts and stores the SIM PIN (up to 8 chars) with a magic flag in EEPROM. */
void savePin(const String& pin);

/** @brief Loads, decrypts, and validates (4+ digits) the stored SIM PIN from EEPROM. */
String loadPin();

/** @brief Wipes the stored SIM PIN and clears its magic flag in EEPROM. */
void clearPin();

// ─── SIM CCID Storage (Plaintext 20-byte EEPROM slot) ───────────────────────

/** @brief Persists the SIM card CCID string (up to 19 chars) in EEPROM. */
void saveCCID(const String& ccid);

/** @brief Reads the saved SIM CCID from EEPROM, or returns empty string if unset. */
String loadCCID();

/** @brief Clears the stored SIM CCID and its magic flag in EEPROM. */
void clearCCID();

// ─── Generic Multi-Block EEPROM XTEA Helpers ────────────────────────────────

/**
 * @brief Encrypts and writes an arbitrary-length string into an EEPROM region.
 * @param addr Starting EEPROM byte address.
 * @param blockBytes Size of the EEPROM region in bytes (must be a multiple of 8).
 * @param plain Plaintext string to encrypt and commit.
 */
void xteaSaveBlock(int addr, int blockBytes, const String& plain);

/**
 * @brief Reads and decrypts a multi-block XTEA string from EEPROM.
 * @param addr Starting EEPROM byte address.
 * @param blockBytes Size of the EEPROM region in bytes.
 * @return Decrypted printable ASCII string, or empty string if uninitialized/corrupt.
 */
String xteaLoadBlock(int addr, int blockBytes);

// ─── Wi-Fi STA (Client) Credentials ────────────────────────────────────────

/** @brief Encrypts and saves the upstream Wi-Fi STA SSID and password to EEPROM. */
void saveStaCreds(const String& ssid, const String& pass);

/** @brief Loads the XTEA-encrypted Wi-Fi STA SSID from EEPROM. */
String loadStaSSID();

/** @brief Loads the XTEA-encrypted Wi-Fi STA password from EEPROM. */
String loadStaPass();

/** @brief Erases stored Wi-Fi STA credentials and clears their magic flag in EEPROM. */
void clearStaCreds();

// ─── XTEA-Encrypted Storage in ESP32 Preferences (NVS) ──────────────────────

/**
 * @brief Encrypts a plaintext string with XTEA (padded to 8-byte blocks) and stores
 *        it in NVS; removes the key if plain is empty.
 * @param ns Preferences namespace.
 * @param key Preferences key name.
 * @param plain Plaintext value (supports ASCII and UTF-8 bytes).
 */
void xteaSavePref(const char* ns, const char* key, const String& plain);

/**
 * @brief Loads and decrypts an XTEA-encrypted byte blob from NVS Preferences.
 * @param ns Preferences namespace.
 * @param key Preferences key name.
 * @return Decrypted string, or empty string if missing or invalid.
 */
String xteaLoadPref(const char* ns, const char* key);