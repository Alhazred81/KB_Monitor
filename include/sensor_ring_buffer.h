/**
 * @file sensor_ring_buffer.h
 * @brief Two-tier (RTC RAM + LittleFS flash) circular buffer for offline hive telemetry logging.
 *
 * Buffers up to 24 compact 14-byte sensor records in RTC memory across deep-sleep cycles
 * with zero flash wear, flushing in batches to a 7,000-record LittleFS ring file
 * (`/sensor_ring.bin`, ~98 KB, ~9 months at hourly cadence).
 */
#pragma once
#include <Arduino.h>

// ─── Compact 14-Byte Sensor Record (RTC RAM + LittleFS FIFO Ring Buffer) ───
#pragma pack(push, 1)
/**
 * @brief Packed fixed-width telemetry sample stored in RTC RAM and `/sensor_ring.bin`.
 */
struct SensorLogRecord {
    uint32_t timestampSec;  ///< Unix epoch seconds (or uptime seconds if time is unsynchronized).
    int16_t  tempDeciC;     ///< Temperature in 0.1 °C units (clamped to -40.0..85.0 °C).
    uint8_t  humidityPct;   ///< Relative humidity (0..100%).
    uint16_t weightDeciKg;  ///< Scale weight in 0.1 kg units (clamped to 0.0..650.0 kg).
    uint16_t zcrHz;         ///< Acoustic zero-crossing rate (Hz).
    uint16_t batteryMv;     ///< Battery voltage in millivolts (mV).
    uint8_t  flags;         ///< Bitfield: bit0 = synchronized epoch (>1.7e9), bit1 = alarm active.
};
#pragma pack(pop)

static_assert(sizeof(SensorLogRecord) == 14, "SensorLogRecord meretnek 14 bajtnak kell lennie");

constexpr uint16_t SENSOR_RING_RTC_CAPACITY   = 24;    ///< 24 samples staged in RTC RAM (~336 B, zero flash wear).
constexpr uint32_t SENSOR_RING_FLASH_CAPACITY = 7000;  ///< 7000 samples in LittleFS (~98 KB, ~9 months hourly).

/**
 * @brief Validates the RTC staged count and creates `/sensor_ring.bin` with a default header if missing.
 */
void sensorRingInit();

/**
 * @brief Appends a quantized telemetry sample to the RTC ring buffer.
 *
 * Automatically sets flag bit0 when @p epochSec > 1700000000. When the 24-slot RTC buffer
 * is full, flushes all staged records to LittleFS; if flash flush fails, drops the oldest
 * RTC entry so the newest sample is preserved.
 *
 * @param tempC Internal temperature (°C).
 * @param humidityPct Relative humidity (%).
 * @param weightKg Hive weight (kg).
 * @param zcrHz Acoustic zero-crossing rate (Hz).
 * @param batteryMv Battery voltage (mV).
 * @param epochSec Unix epoch seconds (0 falls back to `millis() / 1000`).
 * @param flags Optional caller status bits (e.g., 0x02 for active tilt/theft alarm).
 */
void sensorRingPush(
    float tempC,
    float humidityPct,
    float weightKg,
    float zcrHz,
    uint16_t batteryMv,
    uint32_t epochSec,
    uint8_t flags = 0
);

/**
 * @brief Flushes all RTC-staged records into `/sensor_ring.bin` and resets the RTC count to zero.
 * @return True if no flush was needed or the flash write and header update succeeded.
 */
bool sensorRingFlushToFlash();

/**
 * @brief Returns the total number of stored records across LittleFS flash and RTC RAM.
 */
uint32_t sensorRingCount();

/**
 * @brief Reads a single record indexed chronologically from the oldest available entry.
 * @param offsetFromOldest Zero-based index from the oldest record (`0 .. sensorRingCount() - 1`).
 * @param out Output structure populated on success.
 * @return True if the record exists and was read successfully.
 */
bool sensorRingReadRecent(uint32_t offsetFromOldest, SensorLogRecord& out);

/**
 * @brief Serializes a slice of buffered records into a JSON chunk (`total`, `offset`, `records`).
 * @param offsetFromOldest Starting chronological index.
 * @param maxRecords Maximum records to include (0 defaults to 24; capped at 64).
 * @return Compact JSON string ready for HTTP/BLE/serial export.
 */
String sensorRingExportJsonChunk(uint32_t offsetFromOldest, uint16_t maxRecords);

/**
 * @brief Clears both RTC-staged records and the LittleFS ring file header (`count = 0`, `head = 0`).
 * @return True if LittleFS is ready and the reset header was written.
 */
bool sensorRingClear();
