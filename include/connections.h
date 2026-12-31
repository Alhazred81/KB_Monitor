/**
 * @file connections.h
 * @brief Server-side radio node RAM cache and ESP-NOW transport initialization.
 *
 * Maintains an in-memory table of discovered field monitors (ESP-NOW, LoRa, CAN)
 * to avoid flash wear from frequent LittleFS writes (RES-FW-04) and exposes the
 * server's ESP-NOW initialization and FreeRTOS RX queue drain routines.
 */

#pragma once
#include <Arduino.h>
#include <esp_now.h>
#include "hive_msg.h"

/// Maximum number of field monitor nodes tracked simultaneously in RAM
#define MAX_RADIO_NODES 20

/**
 * @brief Cached latest telemetry and BLE keyring sync state for a single field node.
 */
struct RadioNodeState {
  String macAddress;        ///< Canonical uppercase MAC address (or "CAN_NODE_<id>")
  float tempInt;            ///< Internal hive temperature in degrees Celsius
  float humidity;           ///< Relative humidity in percent
  float vbat;               ///< Battery voltage in Volts
  float weightKg;           ///< Hive scale weight in kg
  float audioZcr;           ///< Audio zero-crossing rate in Hz
  unsigned long lastSeen;   ///< millis() timestamp of last received packet
  uint32_t knownBleKeyVer;  ///< Latest BLE keyring version acknowledged by the node
  uint8_t nextKeyChunkPage; ///< Next keyring page index to send in comm_ack
};

/// Global RAM cache of active radio nodes
extern RadioNodeState gRadioNodes[MAX_RADIO_NODES];
/// Current count of populated entries in gRadioNodes (up to MAX_RADIO_NODES)
extern int gRadioNodeCount;

/**
 * @brief Inserts or updates a field node's telemetry in the RAM cache without touching flash.
 * @param mac Node MAC address or virtual CAN identifier.
 * @param temp Temperature in °C (updated only if finite).
 * @param hum Humidity in % (updated only if finite).
 * @param vbat Battery voltage in V (updated only if finite).
 * @param reportedKeyVer Keyring version reported by the node (ignored if 0).
 * @param weightKg Scale weight in kg (ignored if negative or non-finite).
 * @param audioZcr Audio ZCR in Hz (ignored if negative or non-finite).
 */
void updateNodeRamCache(
  const String& mac,
  float temp,
  float hum,
  float vbat,
  uint32_t reportedKeyVer = 0,
  float weightKg = -1.0f,
  float audioZcr = -1.0f
);

// ─── Server ESP-NOW Initialization & Queue Processing ───────────────────────

/**
 * @brief Initializes radio cryptography, creates the ESP-NOW RX FreeRTOS queue,
 *        locks the Wi-Fi channel to gApChannel, and registers the receive callback.
 */
void initServerEspNow();

/**
 * @brief Drains queued raw ESP-NOW packets from the Wi-Fi RX callback in the main
 *        loop context, decrypting KBR2 envelopes and dispatching telemetry/ACKs.
 */
void processEspNowQueue();
