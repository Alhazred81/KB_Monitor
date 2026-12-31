/**
 * @file can_comm.h
 * @brief Wired CAN (ESP32 TWAI) bus interface and TJA1043T/1 transceiver power control.
 *
 * Provides 125 kbps CAN bus initialization, wake-up pulse (WUP) signaling,
 * server-side telemetry polling/ingestion, and client-side power-down control
 * via the TJA1043T/1 INH output.
 */

#pragma once

#include <Arduino.h>
#include <driver/twai.h>
#include "config.h"

// ─── CAN Bus Lifecycle & Main Loop ──────────────────────────────────────────

/**
 * @brief Switches the TJA1043T/1 transceiver to Normal mode and installs/starts
 *        the ESP32 TWAI driver at 125 kbps.
 */
void initCanBus();

/**
 * @brief Polls incoming CAN frames and handles bus-off recovery.
 *        On the server role, decodes node telemetry into the RAM cache;
 *        on client roles, executes sleep commands by cutting ESP32 power.
 */
void canBusLoop();

// ─── TJA1043T/1 Hardware Mode & Power Control ───────────────────────────────

/**
 * @brief Sets EN=HIGH and STB_N=HIGH so the TJA1043T/1 enters Normal mode and
 *        keeps its INH regulator-enable output active.
 */
void tja1043SetNormalMode();

/**
 * @brief Stops TWAI, drives TXD recessive (HIGH), and puts the TJA1043T/1 into
 *        Go-to-Sleep mode (EN=HIGH, STB_N=LOW), dropping INH to power down the ESP32.
 */
void tja1043PowerDownEsp();

// ─── Frame Transmission & Server Control Commands ───────────────────────────

/**
 * @brief Transmits a standard (11-bit ID) CAN data frame up to 8 bytes.
 * @param id Standard CAN identifier.
 * @param data Pointer to payload bytes (may be nullptr if len is 0).
 * @param len Payload length in bytes (clamped to 8).
 * @return true if queued/transmitted within 50 ms, false otherwise.
 */
bool sendCanFrame(uint32_t id, const uint8_t* data, uint8_t len);

/**
 * @brief Sends two zero-filled wake-up (WUP) CAN frames to provide dominant bits
 *        for sleeping TJA1043T/1 nodes and waits 150 ms for clients to boot.
 */
void sendCanWakeupPulse();

/**
 * @brief Wakes wired CAN nodes via WUP and broadcasts a telemetry poll command (0x01).
 */
void requestCanNodesTelemetry();