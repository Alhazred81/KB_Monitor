/**
 * @file hive_msg.h
 * @brief Binary telemetry frame definition shared between hive monitors and the gateway.
 *
 * Defines the packed HiveDataMsg structure and WakeupReason enum carried inside
 * encrypted ESP-NOW payloads for low-overhead sensor, acoustic, and alarm reporting.
 */

//hive_msg.h

#pragma once
#include <stdint.h>

/**
 * @brief Identifies why a field hive monitor woke up to transmit a telemetry packet.
 */
enum WakeupReason : uint8_t {
    WAKE_TIMER = 0,         ///< Scheduled periodic telemetry wake-up
    WAKE_ALARM_WEIGHT = 1,  ///< Sudden hive weight change alarm
    WAKE_ALARM_TILT = 2,    ///< Accelerometer tilt/movement tamper alarm
    WAKE_ALARM_AUDIO = 3,   ///< Acoustic anomaly (e.g., swarming/robbing) trigger
    WAKE_STOLEN_BEACON = 4  ///< Stolen-hive distress beacon mode active
};

/**
 * @brief Packed binary telemetry packet sent from a hive monitor over ESP-NOW.
 *        Attribute `packed` eliminates padding so sizeof(HiveDataMsg) matches wire size.
 */
typedef struct __attribute__((packed)) {
    uint8_t monitor_id;          ///< Logical monitor node ID assigned to the hive
    WakeupReason reason;         ///< Trigger reason for this transmission
    
    // SHT40 / BMP280 environmental measurements
    float temp_c;                ///< Temperature in degrees Celsius
    float humidity_pct;          ///< Relative humidity in percent
    float pressure_hpa;          ///< Barometric pressure in hPa
    
    // SGP41 air quality indices
    uint16_t voc_index;          ///< Volatile Organic Compounds (VOC) index
    uint16_t nox_index;          ///< Nitrogen Oxides (NOx) index
    
    // Physical measurements (load cell scale and ultrasonic feeder sensor)
    float weight_kg;             ///< Measured hive weight in kilograms
    uint16_t feed_distance_mm;   ///< Ultrasonic distance to syrup surface in millimeters
    
    // Audio spectrum analysis results
    float audio_zcr;             ///< Zero-crossing rate in Hz
    uint8_t audio_state;         ///< Classified acoustic state code
    float audio_bands[8];        ///< 8-band frequency energy spectrum (32 bytes total)
    
    // System diagnostics
    uint16_t battery_mv;         ///< Battery voltage in millivolts
    uint32_t active_time_ms;     ///< Awake/measurement duration in milliseconds
} HiveDataMsg;