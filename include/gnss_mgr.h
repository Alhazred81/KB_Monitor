/**
 * @file gnss_mgr.h
 * @brief SIM7000G GNSS positioning, A-GPS assistance, and hive-survey averaging.
 *
 * Controls the modem's multi-constellation GNSS receiver (GPS/GLONASS/BDS/GAL),
 * manages active antenna LNA power (+SGPIO), polls position/satellite/antenna
 * telemetry via AT commands, persists last-known coordinates for assisted starts,
 * and supports a 30-second high-precision hive-placement survey.
 */

//gnss_mgr.h

#ifndef GNSS_MGR_H
#define GNSS_MGR_H

#include <Arduino.h>
#include <EEPROM.h>

/**
 * @brief Live GNSS receiver state, fix coordinates, satellite counts, and poll timestamps.
 */
struct GnssState {
  bool enabled = false;           ///< True while GNSS receiver and antenna LNA are powered on
  bool fix = false;               ///< True when AT+CGNSINF reports fixStatus == 1
  int runStatus = 0;              ///< GNSS run status from CGNSINF field 0 (1 = running)
  int fixStatus = 0;              ///< GNSS fix status from CGNSINF field 1 (1 = valid fix)
  float lat = 0.0;                ///< Latitude in decimal degrees
  float lon = 0.0;                ///< Longitude in decimal degrees
  float alt = 0.0;                ///< Altitude above MSL in meters
  float speed = 0.0;              ///< Ground speed in km/h
  float course = 0.0;             ///< Course over ground in degrees (0..360)
  float hdop = 99.9;              ///< Horizontal dilution of precision (lower is better)
  int satGpsInView = 0;           ///< GPS satellites in view (CGNSINF field 14)
  int satUsed = 0;                ///< Satellites used in fix solution (CGNSINF field 15)
  int satGPS = 0;                 ///< GPS satellites reported by AT+CGNSSINFO
  int satGLO = 0;                 ///< GLONASS satellites reported by AT+CGNSSINFO
  int satBDS = 0;                 ///< BeiDou satellites reported by AT+CGNSSINFO
  int satGAL = 0;                 ///< Galileo satellites (currently unused / -1)
  int satTotalView = 0;           ///< Sum of visible GPS + GLONASS + BeiDou satellites
  int antStatus = -1;             ///< Active antenna status from AT+CGNSANT (-1 = unknown)
  String dateStr = "";            ///< Formatted UTC date ("DD.MM.YYYY")
  String timeStr = "";            ///< Formatted UTC time ("HH:MM:SS")
  String rawCgnsinf = "";         ///< Last raw +CGNSINF payload for diagnostics
  String rawCgnssinfo = "";       ///< Last raw +CGNSSINFO payload for diagnostics
  String lastError = "";          ///< Last GNSS AT error or parse failure message
  
  float assistLat = 0.0;          ///< Stored A-GPS assistance latitude
  float assistLon = 0.0;          ///< Stored A-GPS assistance longitude
  
  unsigned long startedAt = 0;        ///< millis() when GNSS was enabled
  unsigned long lastGoodFix = 0;      ///< millis() of most recent valid fix
  unsigned long lastPoll = 0;         ///< millis() of most recent GNSS loop poll step
  unsigned long lastPositionPoll = 0; ///< millis() of last AT+CGNSINF poll
  unsigned long lastExtendedPoll = 0; ///< millis() of last AT+CGNSSINFO poll
  unsigned long lastAntennaPoll = 0;  ///< millis() of last AT+CGNSANT poll
};

/// Global GNSS state instance
extern GnssState gGnss;
/// Timestamp (millis()) of the previous GNSS poll cycle
extern unsigned long gLastGnssPoll;
/// Configured periodic position reporting interval in days (stored in EEPROM)
extern uint8_t gPosReportDays;

/** @brief Loads persisted A-GPS assistance coordinates from EEPROM (falling back to defaults if invalid). */
void gnssLoadAssist();

/**
 * @brief Saves initial fix coordinates to EEPROM once per boot for faster future TTFF.
 * @param lat Fix latitude in degrees.
 * @param lon Fix longitude in degrees.
 * @param hdop Fix HDOP logged for diagnostics.
 */
void gnssSaveAssist(float lat, float lon, float hdop);

/** @brief Returns a human-readable receiver status summary string. */
String gnssReceiverStatusText();

/**
 * @brief Converts a numeric heading (0..360 deg) into an 8-point compass direction label.
 * @param course Heading angle in degrees.
 * @return Localized 8-wind compass direction string.
 */
String gnssCompassDir(float course);

/**
 * @brief Enables active antenna LNA power (+SGPIO), powers on the SIM7000G GNSS engine,
 *        selects GPS+GLONASS+BDS+GALILEO constellations, and injects A-GPS assistance coordinates.
 */
void gnssStart();

/**
 * @brief Powers off the GNSS receiver (+CGNSPWR=0) and disables the active antenna LNA
 *        (+SGPIO=0,4,1,0) to save ~45 mA of current.
 */
void gnssStop();

/** @brief Queries AT+CGNSINF and parses fix, coordinates, HDOP, satellites, and UTC timestamp. */
void gnssPollPosition();

/** @brief Queries AT+CGNSSINFO and updates per-constellation visible satellite counts. */
void gnssPollExtendedSats();

/** @brief Queries AT+CGNSANT to read the GNSS antenna status code. */
void gnssPollAntenna();

/**
 * @brief Main GNSS loop handler; advances any active precise survey and cycles through
 *        position, extended satellite, and antenna polls at GNSS_POLL_INTERVAL_MS.
 */
void gnssLoop();

/**
 * @brief Updates and persists the periodic position report interval (in days) to EEPROM.
 * @param days Reporting interval in days.
 */
void gnssSaveConfig(uint8_t days);

/**
 * @brief Logs updated assistance coordinates when the fix moves significantly or HDOP >= 2.0.
 * @param lat Current latitude.
 * @param lon Current longitude.
 * @param hdop Current HDOP.
 */
void updateGnssAssist(float lat, float lon, float hdop);

/**
 * @brief Logs significant coordinate changes when HDOP >= 2.5 or movement exceeds ~0.00002 deg.
 * @param lat Current latitude.
 * @param lon Current longitude.
 * @param hdop Current HDOP.
 */
void logGnssPosition(float lat, float lon, float hdop);

// ─── Precise Hive Placement Survey Structures ───────────────────────────────

/**
 * @brief Accumulates GNSS fixes over a fixed window (default 30 s) to compute an averaged position.
 */
struct PreciseSurvey {
  bool active = false;             ///< True while a 30-second survey is in progress
  unsigned long startTime = 0;     ///< millis() when the survey started
  unsigned long durationMs = 30000UL; ///< Averaging window duration in milliseconds
  int sampleCount = 0;             ///< Number of distinct valid fixes accumulated
  double latSum = 0.0;             ///< Running sum of latitude samples
  double lonSum = 0.0;             ///< Running sum of longitude samples
  float bestHdop = 99.9;           ///< Best (lowest) HDOP observed during the survey
  double finalLat = 0.0;           ///< Averaged latitude once survey completes
  double finalLon = 0.0;           ///< Averaged longitude once survey completes
};

/// Global precise-survey state instance
extern PreciseSurvey gSurvey;

/** @brief Resets survey accumulators, powers on GNSS (+CGNSPWR=1), and starts a 30-second survey. */
void startPreciseSurvey();

/** @brief Collects new fixes during an active survey and computes finalLat/finalLon when durationMs elapses. */
void preciseSurveyLoop();

#endif // GNSS_MGR_H