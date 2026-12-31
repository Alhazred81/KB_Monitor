/**
 * @file server_comm.h
 * @brief Hive Monitor (`ROLE_MONITOR`) radio communication, deep-sleep orchestration, and anti-theft state machine.
 *
 * Handles KBR2-encrypted ESP-NOW server discovery across Wi-Fi channels 1..13, telemetry
 * transmission with `comm_ack` synchronization (sleep cadence, lock state, RTC time, BLE keyring),
 * accelerometer drift/gust filtering, Hall/BLE local disarm, and transition into low-power
 * stolen AirTag/Find Hub/SOS beacon mode.
 */
// server_comm.h

#pragma once
#include <Arduino.h>
#include "config.h"
#include "hive_msg.h"

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR

extern bool serverFound;                      ///< True if a paired/discovered server MAC and channel exist in NVS.
extern volatile unsigned long lastSyncTimeMillis; ///< `millis()` timestamp of the last server time sync.
extern volatile bool timeSynchronized;        ///< True once system RTC has been synced from a server `comm_ack`.
extern String currentRadioMode;               ///< Active radio transport mode from NVS (`"espnow"` or `"lora"`).

/**
 * @brief Initializes monitor radio state from NVS (`kaptar`), restores stolen-mode NVS latch on cold boot,
 *        and preloads cached BLE keys and boss secret.
 */
void initServerComm();

/**
 * @brief Scans Wi-Fi channels 1..13 using encrypted `server_ping` frames to locate and sync with the server.
 *
 * Side effects: updates `serverMac`, `serverChannel`, `serverFound`, NVS (`kaptar`) on change,
 * and `gPairingSuccess` (set to false if no server responds).
 */
void scanAndSyncServer();

/**
 * @brief Sends a KBR2-encrypted telemetry or tilt-alarm JSON packet to the server and waits for `comm_ack`.
 *
 * Reads battery voltage (`PIN_BAT_ADC`) and optional ultrasonic feeder level (`HAS_ULTRASONIC`),
 * discovers the server if `serverFound` is false, transmits over ESP-NOW (up to 2 attempts, 180 ms wait each),
 * and processes any `comm_ack` (updating sleep interval, lock state, RTC epoch, and BLE keys).
 *
 * @param reason Wakeup cause (e.g., WAKE_TIMER, WAKE_ALARM_TILT, WAKE_STOLEN_BEACON).
 * @param temp Internal hive temperature (°C).
 * @param hum Relative humidity (%).
 * @param pres Barometric pressure (hPa; currently unused in JSON payload).
 * @param zcr Acoustic zero-crossing rate (Hz; omitted when <= 0).
 * @param state Hive state code (currently unused in JSON payload).
 * @param bands 8-band acoustic spectrum (currently unused in JSON payload).
 * @param isTilted True if movement/tilt triggered an alarm (`comm_type` becomes `"tilt_alarm"` unless disarmed).
 * @param tiltDeg Measured tilt angle in degrees.
 * @param disarmBossTag Identifier of the local disarm source (`"hall_magnet"` or authorized BLE phone), if disarmed.
 * @param stolenRecovered True when reporting recovery back to the home server after stolen mode.
 * @return True if a valid KBR2 `comm_ack` was received from the server.
 */
bool sendTelemetry(
    WakeupReason reason,
    float temp,
    float hum,
    float pres,
    float zcr,
    uint8_t state,
    double bands[8],
    bool isTilted = false,
    float tiltDeg = 0.0f,
    const String& disarmBossTag = "",
    bool stolenRecovered = false
);

/**
 * @brief Powers down Wi-Fi/I2C/sensor rail (`PIN_SENSOR_EN`), arms wake sources (when not stolen), and enters deep sleep.
 *
 * In normal mode, switches the MPU6050 to ~20 uA Cycle Mode motion watch and configures EXT0/EXT1/GPIO wakeup.
 * In stolen AirTag mode, keeps all external sensors and I2C strictly disabled to maximize battery life.
 *
 * @param sleepTimeSeconds Deep-sleep duration in seconds (clamped to minimum 1 s).
 */
void goToDeepSleepSeconds(uint64_t sleepTimeSeconds);

/**
 * @brief Convenience wrapper that enters deep sleep for @p sleepTimeMinutes minutes.
 * @param sleepTimeMinutes Deep-sleep duration in minutes.
 */
void goToDeepSleep(uint64_t sleepTimeMinutes);

// Complete Hive Monitor wake-up and anti-theft (Sleeping AirTag) state machine
/**
 * @brief Executes one full Hive Monitor wake cycle from boot/wake until returning to deep sleep.
 *
 * Handles:
 *  - Active stolen beacon mode: periodic single-channel server recovery check (every 30 min when >= 3.5 V),
 *    BLE Find My / Find Hub / 0xBEE6 SOS micro-bursts, and adaptive sleep scheduling.
 *  - Normal / motion-wake mode: MPU6050 multi-sample gust/drift filtering, Hall/BLE local disarm check,
 *    AHT20/BMP280/ultrasonic sensing, `sensorRingPush()`, ESP-NOW telemetry + 13-channel fallback,
 *    and transition to stolen AirTag mode when movement + no disarm + no server occur together.
 */
void runMonitorWakeCycle();

/**
 * @brief Returns true if the monitor is currently latched in stolen AirTag tracking mode.
 */
bool isStolenAirtagModeActive();

#endif // ROLE_MONITOR
