/**
 * @file ultrasonic_feeder.h
 * @brief Ultrasonic roof-feeder syrup level sensor driver (JSN-SR04T / RCWL-1601 / HC-SR04).
 *
 * Measures air-gap distance from the lid-mounted transducer to the syrup surface using
 * multi-sample pulse averaging, maps distance to fill percentage (0..100%), and stores
 * empty/full calibration endpoints in EEPROM.
 */
#pragma once
#include <Arduino.h>
#include <EEPROM.h>
#include "config.h"

// Ultrasonic Roof-Feeder Level Sensor (JSN-SR04T / RCWL-1601 / HC-SR04)
#ifndef PIN_FEEDER_TRIG
#define PIN_FEEDER_TRIG 47 ///< Default ultrasonic trigger GPIO pin.
#endif
#ifndef PIN_FEEDER_ECHO
#define PIN_FEEDER_ECHO 48 ///< Default ultrasonic echo input GPIO pin.
#endif

// Default calibration distances (sensor-to-liquid air gap in millimeters)
#define FEEDER_DEFAULT_EMPTY_MM 200 ///< 200 mm = bottom of empty feeder tank (0%).
#define FEEDER_DEFAULT_FULL_MM  30  ///< 30 mm = maximum full syrup level (100%).

/**
 * @brief Configures trigger/echo GPIO pins and loads persisted empty/full calibration from EEPROM.
 */
void ultrasonicFeederInit();

/**
 * @brief Performs 3 ultrasonic echo pings (30 ms timeout each), averages valid samples (>100 us),
 *        and converts time-of-flight (~343 m/s) to distance in millimeters.
 * @return Measured distance in mm, or the calibrated empty distance if all 3 pings time out.
 */
uint16_t ultrasonicReadDistanceMm();

/**
 * @brief Converts the current ultrasonic distance into a clamped fill level percentage (0..100%).
 * @return 0 when empty or misconfigured (`empty <= full`), 100 when at/above full level.
 */
uint8_t ultrasonicGetLevelPercent();

// Calibration operations based on the currently measured distance
/**
 * @brief Measures the current distance and saves it as the EMPTY (0%) reference if within 20..1000 mm.
 * @return True if the reading was valid and saved to EEPROM.
 */
bool ultrasonicCalibrateEmpty(); // Save current distance as EMPTY (0%)

/**
 * @brief Measures the current distance and saves it as the FULL (100%) reference if within 15..1000 mm.
 * @return True if the reading was valid and saved to EEPROM.
 */
bool ultrasonicCalibrateFull();  // Save current distance as FULL (100%)

/**
 * @brief Explicitly sets empty and full calibration distances (mm) and commits them to EEPROM.
 */
void ultrasonicSetCalibration(uint16_t emptyMm, uint16_t fullMm);
uint16_t ultrasonicGetCalibEmptyMm(); ///< Returns the active empty calibration distance (mm).
uint16_t ultrasonicGetCalibFullMm();  ///< Returns the active full calibration distance (mm).
void ultrasonicSaveCalibration();     ///< Writes magic byte (0xA5) and empty/full distances to EEPROM.
void ultrasonicLoadCalibration();     ///< Loads calibration from EEPROM, or restores defaults if unset.
