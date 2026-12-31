/**
 * @file ultrasonic_feeder.cpp
 * @brief Ultrasonic syrup feeder level sensor driver and EEPROM calibration storage.
 *
 * Interfaces with a JSN-SR04T / RCWL-1601 / HC-SR04 ultrasonic rangefinder mounted above
 * the top feeder tank, averages 3 echo pulses to reject liquid surface ripples, converts
 * distance to fill percentage, and persists empty/full calibration distances in EEPROM.
 */

#include "ultrasonic_feeder.h"

/// Calibrated distance (mm) from sensor to empty tank bottom.
static uint16_t s_emptyMm = FEEDER_DEFAULT_EMPTY_MM;
/// Calibrated distance (mm) from sensor to full syrup surface.
static uint16_t s_fullMm = FEEDER_DEFAULT_FULL_MM;

/// EEPROM offsets storing the magic flag (0xA5) and 16-bit big-endian empty/full distances.
#define ADDR_FEEDER_CALIB_FLAG 316
#define ADDR_FEEDER_EMPTY_MM   317
#define ADDR_FEEDER_FULL_MM    319

/**
 * @brief Configures ultrasonic trigger/echo GPIO pins and loads persisted calibration from EEPROM.
 */
void ultrasonicFeederInit() {
    pinMode(PIN_FEEDER_TRIG, OUTPUT);
    pinMode(PIN_FEEDER_ECHO, INPUT);
    digitalWrite(PIN_FEEDER_TRIG, LOW);
    ultrasonicLoadCalibration();
}

/**
 * @brief Measures distance in millimeters from the sensor to the syrup surface.
 *
 * Fires up to 3 ultrasonic bursts, discards pulses <= 100 us (~1.7 cm deadzone) or timed-out
 * readings, averages the valid echo durations, and converts round-trip time to mm.
 * Falls back to `s_emptyMm` if all 3 measurements time out.
 */
uint16_t ultrasonicReadDistanceMm() {
    // Take 3 samples and average valid echoes to filter out liquid surface ripples.
    long durations[3];
    int validCount = 0;

    for (int i = 0; i < 3; i++) {
        digitalWrite(PIN_FEEDER_TRIG, LOW);
        delayMicroseconds(2);
        digitalWrite(PIN_FEEDER_TRIG, HIGH);
        delayMicroseconds(10);
        digitalWrite(PIN_FEEDER_TRIG, LOW);

        // Max 30 ms timeout (~5 m round-trip range).
        long duration = pulseIn(PIN_FEEDER_ECHO, HIGH, 30000);
        if (duration > 100) { // Reject spurious echoes closer than ~1.7 cm
            durations[validCount++] = duration;
        }
        delay(15);
    }

    if (validCount == 0) {
        return s_emptyMm; // Assume empty tank distance if all echo reads timed out
    }

    // Average the valid echo durations.
    long sum = 0;
    for (int i = 0; i < validCount; i++) {
        sum += durations[i];
    }
    long avgDuration = sum / validCount;

    // Speed of sound: ~343 m/s = 0.343 mm/us; divide by 2 for one-way distance.
    uint16_t distanceMm = (uint16_t)((avgDuration * 0.343) / 2.0);
    return distanceMm;
}

/**
 * @brief Reads the ultrasonic sensor and maps the measured distance to a 0-100% fill level.
 */
uint8_t ultrasonicGetLevelPercent() {
    uint16_t currentMm = ultrasonicReadDistanceMm();

    if (s_emptyMm <= s_fullMm) {
        return 0;
    }

    if (currentMm >= s_emptyMm) {
        return 0; // Liquid at or below empty bottom level
    }
    if (currentMm <= s_fullMm) {
        return 100; // Tank full
    }

    // Linear interpolation: smaller sensor-to-surface distance corresponds to higher syrup level.
    float percent = ((float)(s_emptyMm - currentMm) / (float)(s_emptyMm - s_fullMm)) * 100.0f;
    if (percent < 0.0f) percent = 0.0f;
    if (percent > 100.0f) percent = 100.0f;

    return (uint8_t)(percent + 0.5f);
}

/**
 * @brief Measures the current distance and saves it as the empty (0%) calibration reference.
 * @return True if the reading is within [20, 1000] mm and saved; false otherwise.
 */
bool ultrasonicCalibrateEmpty() {
    uint16_t measured = ultrasonicReadDistanceMm();
    if (measured < 20 || measured > 1000) {
        return false; // Out-of-range measurement
    }
    s_emptyMm = measured;
    ultrasonicSaveCalibration();
    return true;
}

/**
 * @brief Measures the current distance and saves it as the full (100%) calibration reference.
 * @return True if the reading is within [15, 1000] mm and saved; false otherwise.
 */
bool ultrasonicCalibrateFull() {
    uint16_t measured = ultrasonicReadDistanceMm();
    if (measured < 15 || measured > 1000) {
        return false; // Out-of-range measurement
    }
    s_fullMm = measured;
    ultrasonicSaveCalibration();
    return true;
}

/**
 * @brief Explicitly sets both empty and full calibration thresholds (mm) and commits to EEPROM.
 */
void ultrasonicSetCalibration(uint16_t emptyMm, uint16_t fullMm) {
    s_emptyMm = emptyMm;
    s_fullMm = fullMm;
    ultrasonicSaveCalibration();
}

/**
 * @brief Returns the currently active empty-tank calibration distance in millimeters.
 */
uint16_t ultrasonicGetCalibEmptyMm() {
    return s_emptyMm;
}

/**
 * @brief Returns the currently active full-tank calibration distance in millimeters.
 */
uint16_t ultrasonicGetCalibFullMm() {
    return s_fullMm;
}

/**
 * @brief Writes the `0xA5` calibration signature and big-endian empty/full thresholds to EEPROM.
 */
void ultrasonicSaveCalibration() {
    EEPROM.write(ADDR_FEEDER_CALIB_FLAG, 0xA5);
    EEPROM.write(ADDR_FEEDER_EMPTY_MM, (s_emptyMm >> 8) & 0xFF);
    EEPROM.write(ADDR_FEEDER_EMPTY_MM + 1, s_emptyMm & 0xFF);
    EEPROM.write(ADDR_FEEDER_FULL_MM, (s_fullMm >> 8) & 0xFF);
    EEPROM.write(ADDR_FEEDER_FULL_MM + 1, s_fullMm & 0xFF);
    EEPROM.commit();
}

/**
 * @brief Loads feeder calibration thresholds from EEPROM, or falls back to compile-time defaults.
 */
void ultrasonicLoadCalibration() {
    if (EEPROM.read(ADDR_FEEDER_CALIB_FLAG) == 0xA5) {
        s_emptyMm = (EEPROM.read(ADDR_FEEDER_EMPTY_MM) << 8) | EEPROM.read(ADDR_FEEDER_EMPTY_MM + 1);
        s_fullMm = (EEPROM.read(ADDR_FEEDER_FULL_MM) << 8) | EEPROM.read(ADDR_FEEDER_FULL_MM + 1);
        if (s_emptyMm == 0 || s_emptyMm == 0xFFFF) s_emptyMm = FEEDER_DEFAULT_EMPTY_MM;
        if (s_fullMm == 0 || s_fullMm == 0xFFFF) s_fullMm = FEEDER_DEFAULT_FULL_MM;
    } else {
        s_emptyMm = FEEDER_DEFAULT_EMPTY_MM;
        s_fullMm = FEEDER_DEFAULT_FULL_MM;
    }
}
