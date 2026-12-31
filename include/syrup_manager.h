/**
 * @file syrup_manager.h
 * @brief Automated syrup-feeder refill controller, collision-avoidance (SZTOJ), and pump-safety interlock manager.
 *
 * Tracks monitor-to-tank pairings persisted in LittleFS (`/syrup_pairs.json`), enforces
 * single-refill collision queuing (SZTOJ), verifies ultrasonic level rise during pumping,
 * prevents dry/closed-valve pumping via hardware/software `SYRUP_BLINKING_RED` interlocks,
 * and sends `ntfy` notifications on auto-pairing or emergency stops.
 */
#pragma once
#include <Arduino.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include "config.h"
#include "ultrasonic_feeder.h"

// ─── Syrup States (Green - Yellow - Orange - Red - Blinking Red) ───────────
/**
 * @brief Operational and safety state of a syrup feeder monitor or supply tank.
 */
enum SyrupState : uint8_t {
    SYRUP_GREEN = 0,         ///< Normal / sufficient syrup level (>=50%), system ready.
    SYRUP_YELLOW = 1,        ///< Warning level (20..49%), syrup depleting.
    SYRUP_ORANGE = 2,        ///< Low level (<20%), refill active, or queued in SZTOJ wait.
    SYRUP_RED = 3,           ///< Empty (0..5%) / normal stop.
    SYRUP_BLINKING_RED = 4   ///< EMERGENCY STOP: rise timeout or no open valve! Pump INTERLOCKED.
};

#define MAX_SYRUP_ENTRIES 10         ///< Maximum tracked monitor-to-tank pairing slots.
#define SYRUP_SZTOJ_DURATION_SEC 300 ///< Mandatory 5-minute SZTOJ backoff on refill collision.
#define SYRUP_REFILL_TIMEOUT_SEC  60 ///< 60 s rolling window for expected syrup level rise.
#define SYRUP_MAX_REFILL_SEC     300 ///< Hard 5-minute max refill duration to prevent runaway pumping.
#define SYRUP_MIN_RISE_MM          4 ///< Minimum required distance drop (level rise) per 60 s window.

/**
 * @brief Per-monitor syrup pairing, valve, refill timing, and safety interlock record.
 */
struct SyrupPairingEntry {
    char monitorId[24];         ///< Hive / monitor ID (e.g., 17-char MAC `"AA:BB:CC:DD:EE:01"`).
    char tankId[24];            ///< Paired syrup supply tank ID (e.g., `"ABC"`).
    SyrupState state;           ///< Current operational or emergency state.
    bool isAutoPaired;          ///< True once confirmed via ultrasonic level rise during refill.
    bool isRefilling;           ///< True while a refill pump cycle is actively running.
    bool isValveOpen;           ///< True while the hive feeder valve is reported open.
    uint32_t refillStartTime;   ///< `millis()` timestamp when current refill started.
    uint32_t lastRiseCheckTime; ///< `millis()` timestamp of the last rolling rise check.
    uint16_t initialDistanceMm; ///< Ultrasonic distance (mm) when refill began.
    uint16_t lastRiseDistanceMm;///< Ultrasonic distance (mm) at the previous 60 s rise check.
    uint16_t currentDistanceMm; ///< Most recently reported ultrasonic distance (mm).
    uint32_t sztojUntilTime;    ///< `millis()` deadline until which SZTOJ wait remains active.
    bool isSztojActive;         ///< `millis()` rollover-safe SZTOJ active flag.
    bool isPumpInterlocked;     ///< Blinking-red safety latch blocking pump startup until reset.
    char errorMessage[48];      ///< Human-readable fault reason (e.g., rise timeout / no open valve).
};

// ─── Public API ────────────────────────────────────────────────────────────
/**
 * @brief Loads persisted monitor-tank pairings and interlock states from `/syrup_pairs.json`.
 */
void syrupManagerInit();

/**
 * @brief Periodic 1-second supervisor checking active refills for closed valves, full level,
 *        5-minute max runtime, and 60-second ultrasonic rise confirmation.
 */
void syrupManagerLoop();

/**
 * @brief Processes a refill request from a feeder monitor, handling interlocks and multi-hive collisions.
 *
 * Rejects if interlocked (`SYRUP_BLINKING_RED`) or in SZTOJ backoff. If another monitor is already
 * refilling, places @p monitorId into a 5-minute SZTOJ wait (`SYRUP_ORANGE`) and sends an `ntfy` notice.
 * Otherwise opens the refill session and starts rise monitoring.
 *
 * @param monitorId Requesting hive/monitor identifier.
 * @param preferredTankId Optional tank ID override (defaults to existing pairing or `"ABC"`).
 * @return True if refilling was authorized and started; false if blocked or queued in SZTOJ.
 */
bool syrupRequestRefill(const char* monitorId, const char* preferredTankId = nullptr);

/**
 * @brief Updates the feeder's latest ultrasonic distance (mm) and derives level state or stops on full.
 * @param monitorId Monitor identifier.
 * @param distanceMm Measured distance from sensor to syrup surface (smaller = fuller).
 */
void syrupReportFeederLevel(const char* monitorId, uint16_t distanceMm);

/**
 * @brief Updates a monitor's valve state; triggers emergency pump stop if all valves on its tank close mid-refill.
 * @param monitorId Monitor identifier.
 * @param isOpen True if the feeder valve is open.
 */
void syrupReportValveState(const char* monitorId, bool isOpen);

/**
 * @brief Checks a pump's running state and triggers `syrupEmergencyStopPumpNoValve()` if running with no open valve.
 * @param tankId Supply tank identifier.
 * @param isRunning True if the pump is currently energized.
 */
void syrupReportPumpRunningState(const char* tankId, bool isRunning);

/**
 * @brief Returns true if at least one monitor paired to @p tankId (or any monitor if empty) has an open valve.
 */
bool syrupHasAnyOpenValveForTank(const char* tankId);

/**
 * @brief Latches `SYRUP_BLINKING_RED` interlock on @p tankId due to closed valves, persists to FS, and sends high-priority `ntfy`.
 * @param tankId Supply tank identifier (defaults to `"ABC"` if null/empty).
 * @param reason Optional fault description stored in `errorMessage`.
 * @return Always true once emergency state is recorded.
 */
bool syrupEmergencyStopPumpNoValve(const char* tankId, const char* reason = nullptr);

/**
 * @brief Stops an active refill cleanly (`SYRUP_GREEN`) or latches emergency interlock (`SYRUP_BLINKING_RED`) on timeout.
 * @param monitorId Monitor identifier.
 * @param emergencyTimeout True on rise/max-time fault (latches interlock and sends high-priority `ntfy`).
 * @param reason Optional fault description stored when @p emergencyTimeout is true.
 */
void syrupStopRefill(const char* monitorId, bool emergencyTimeout = false, const char* reason = nullptr);

/**
 * @brief Clears `isPumpInterlocked` and resets state to `SYRUP_GREEN` for all entries matching @p tankOrMonitorId.
 *
 * Persists the cleared state to LittleFS and sends an informational `ntfy` alert when at least one entry matched.
 *
 * @param tankOrMonitorId Monitor ID or Tank ID to unlock.
 * @return True if one or more matching entries were unlocked.
 */
bool syrupResetInterlock(const char* tankOrMonitorId);

// --- Query Helpers ---
SyrupState syrupGetMonitorState(const char* monitorId); ///< Returns the state of @p monitorId (or `SYRUP_GREEN` if unknown).
SyrupState syrupGetTankState(const char* tankId);       ///< Returns `SYRUP_BLINKING_RED` if any monitor on @p tankId is interlocked.
bool syrupIsPumpAllowed(const char* tankId);            ///< Fail-closed check: false if @p tankId is empty or any paired entry is interlocked.
const char* syrupGetPairedTank(const char* monitorId);  ///< Returns the paired tank ID string (or `""` if unknown).

/**
 * @brief Checks whether @p monitorId is currently in an active SZTOJ backoff window.
 * @param monitorId Monitor identifier.
 * @param remainingSec Optional output receiving remaining SZTOJ seconds when active.
 * @return True if SZTOJ backoff has not yet expired.
 */
bool syrupIsMonitorInSztoj(const char* monitorId, uint32_t* remainingSec = nullptr);

/**
 * @brief Serializes all tracked syrup pairing entries into a JSON array for the web UI and REST API.
 */
String syrupGetStatusJson();
