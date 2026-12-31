/**
 * @file motion_ble_guard.h
 * @brief Event-driven motion validation and fail-closed BLE guard for hive monitors.
 *
 * Designed for ESP32-S3-MINI-1U nodes paired with an MPU6050 accelerometer:
 *   MPU6050 wake interrupt -> ~500 ms power stabilization -> I2C gust/drift filtering
 *   -> on sustained motion, enforces fail-closed authorization (legacy static-key
 *      scan disabled per SEC-FW-02; only cryptographic 0xBEE5 TOTP in ble_comm.h unlocks).
 */

#pragma once

#include <Arduino.h>
#include <Wire.h>
#include <Preferences.h>
#include <NimBLEDevice.h>
#include <math.h>

/**
 * @brief Resting gravity reference vector (in g) used to filter slow drift vs. real motion.
 */
struct MotionBaseline {
  float ax = 0.0f;    ///< Baseline X-axis acceleration in g
  float ay = 0.0f;    ///< Baseline Y-axis acceleration in g
  float az = 1.0f;    ///< Baseline Z-axis acceleration in g (1 g when upright at rest)
  bool valid = false; ///< True once an initial reference sample has been captured
};

/**
 * @brief Decision returned after evaluating an MPU6050 wake-up interrupt.
 */
enum class GuardResult {
  FALSE_ALARM_SLEEP,      ///< Wind gust, slow drift, or invalid I2C read -> return to sleep without BLE
  AUTHORIZED_OK,          ///< Real motion + authorized BLE key verified -> report "all clear" to server
  UNAUTHORIZED_ALARM      ///< Real motion + no authorized key -> send tamper alarm to server
};

/**
 * @brief Stateless utility class implementing MPU6050 motion validation and BLE key helpers.
 */
class MotionBleGuard {
 public:
  static constexpr uint8_t MPU_ADDR = 0x68;            ///< Default I2C address of MPU6050 (AD0 = LOW)
  static constexpr uint32_t WAKE_STABILIZE_MS = 500;   ///< ~0.5 s power/capacitor settling delay before I2C
  static constexpr int SAMPLE_COUNT = 8;               ///< Number of accelerometer verification samples (~800 ms)
  static constexpr int SAMPLE_DELAY_MS = 100;          ///< Delay between consecutive I2C samples in ms
  static constexpr int MIN_HITS_FOR_MOTION = 4;        ///< Minimum samples (4/8) above threshold to confirm motion
  static constexpr float MOTION_DELTA_G = 0.14f;       ///< Motion deadband threshold in g
  static constexpr float DRIFT_ALPHA = 0.08f;          ///< Exponential moving-average factor for slow drift tracking
  static constexpr uint32_t BLE_SCAN_SEC = 4;          ///< Short BLE scan window duration in seconds

  /**
   * @brief Persists a static BLE key string into NVS Preferences ("hive_guard").
   * @param key Key string received from configuration (ignored if shorter than 6 chars).
   */
  static void saveStaticBleKey(const String& key) {
    String clean = key;
    clean.trim();
    if (clean.length() < 6) return;
    Preferences prefs;
    prefs.begin("hive_guard", false);
    prefs.putString("ble_key", clean);
    prefs.end();
  }

  /**
   * @brief Disabled legacy static BLE key loader (SEC-FW-02).
   * @return Always returns an empty string (fail-closed) since plaintext keyword scanning is retired.
   */
  static String loadStaticBleKey() {
    // SEC-FW-02: Plaintext BLE keyword scanning retired (fail-closed)
    return String("");
  }

  /**
   * @brief Reads 3-axis acceleration from the MPU6050 over I2C in g units
   *        (assumes +-2g full-scale range -> 16384 LSB/g).
   * @param[out] ax X-axis acceleration in g.
   * @param[out] ay Y-axis acceleration in g.
   * @param[out] az Z-axis acceleration in g.
   * @return true if all 6 accelerometer registers were read successfully.
   */
  static bool readAccelG(float& ax, float& ay, float& az) {
    Wire.beginTransmission(MPU_ADDR);
    Wire.write(0x3B);  // ACCEL_XOUT_H starting register
    if (Wire.endTransmission(false) != 0) return false;
    if (Wire.requestFrom(MPU_ADDR, (uint8_t)6, (uint8_t)true) != 6) return false;

    // Combine big-endian high/low register bytes into signed 16-bit raw counts
    int16_t rawX = (Wire.read() << 8) | Wire.read();
    int16_t rawY = (Wire.read() << 8) | Wire.read();
    int16_t rawZ = (Wire.read() << 8) | Wire.read();

    ax = rawX / 16384.0f;
    ay = rawY / 16384.0f;
    az = rawZ / 16384.0f;
    return true;
  }

  /**
   * @brief Executes the full wake-up evaluation pipeline after an MPU6050 interrupt.
   * @param[in,out] baseline Persistent resting reference vector; initialized or drift-adjusted in place.
   * @return GuardResult indicating false alarm, authorized movement, or unauthorized tamper alarm.
   */
  static GuardResult evaluateWakeupEvent(MotionBaseline& baseline) {
    // 1. Gradual wake-up: wait ~500 ms with radios off so power rails and decoupling caps settle
    delay(WAKE_STABILIZE_MS);

    // Bootstrap baseline on first valid read instead of alarming immediately
    float ax = 0, ay = 0, az = 1;
    if (!baseline.valid) {
      if (readAccelG(ax, ay, az)) {
        baseline.ax = ax;
        baseline.ay = ay;
        baseline.az = az;
        baseline.valid = true;
      }
      return GuardResult::FALSE_ALARM_SLEEP;
    }

    // 2. I2C motion & gust/drift filtering across SAMPLE_COUNT spaced readings
    int hits = 0;
    float sumX = 0, sumY = 0, sumZ = 0;
    int validReads = 0;

    for (int i = 0; i < SAMPLE_COUNT; ++i) {
      if (readAccelG(ax, ay, az)) {
        float dx = ax - baseline.ax;
        float dy = ay - baseline.ay;
        float dz = az - baseline.az;
        float delta = sqrtf(dx * dx + dy * dy + dz * dz);

        if (delta > MOTION_DELTA_G) {
          hits++;
        }
        sumX += ax;
        sumY += ay;
        sumZ += az;
        validReads++;
      }
      delay(SAMPLE_DELAY_MS);
    }

    // Treat complete I2C read failure as non-actionable to avoid spurious alarms
    if (validReads == 0) {
      return GuardResult::FALSE_ALARM_SLEEP;
    }

    float avgX = sumX / validReads;
    float avgY = sumY / validReads;
    float avgZ = sumZ / validReads;

    // If motion was transient (wind gust or slow thermal/mechanical drift), slowly adapt baseline
    if (hits < MIN_HITS_FOR_MOTION) {
      baseline.ax = baseline.ax * (1.0f - DRIFT_ALPHA) + avgX * DRIFT_ALPHA;
      baseline.ay = baseline.ay * (1.0f - DRIFT_ALPHA) + avgY * DRIFT_ALPHA;
      baseline.az = baseline.az * (1.0f - DRIFT_ALPHA) + avgZ * DRIFT_ALPHA;
      return GuardResult::FALSE_ALARM_SLEEP;
    }

    // 3. Sustained real motion -> fail-closed here; only cryptographic 0xBEE5 TOTP beacon (ble_comm.h) can authorize!
    const bool authorized = false;

    // Update resting reference vector to the post-motion orientation
    baseline.ax = avgX;
    baseline.ay = avgY;
    baseline.az = avgZ;

    return authorized ? GuardResult::AUTHORIZED_OK
                      : GuardResult::UNAUTHORIZED_ALARM;
  }

 private:
  /**
   * @brief Legacy helper that actively scanned BLE names/manufacturer data for a static substring.
   * @param expectedKey Substring to match (minimum 6 characters).
   * @return true if any nearby advertiser contained expectedKey.
   */
  static bool scanForStaticBleKey(const String& expectedKey) {
    if (expectedKey.length() < 6) return false;

    // Spin up NimBLE transiently for a short active scan window
    NimBLEDevice::init("");
    NimBLEScan* scan = NimBLEDevice::getScan();
    scan->setActiveScan(true);
    scan->setInterval(100);
    scan->setWindow(80);

    bool found = false;
    NimBLEScanResults results = scan->getResults(BLE_SCAN_SEC * 1000, false);

    // Check advertised device name and raw manufacturer data for the key substring
    for (int i = 0; i < results.getCount(); ++i) {
      const NimBLEAdvertisedDevice* dev = results.getDevice(i);
      if (!dev) continue;

      String advName = dev->getName().c_str();
      String mfgData = dev->getManufacturerData().c_str();

      if (advName.indexOf(expectedKey) >= 0 || mfgData.indexOf(expectedKey) >= 0) {
        found = true;
        break;
      }
    }

    scan->clearResults();
    NimBLEDevice::deinit(true);  // Tear down BLE immediately at the end of the short scan window
    return found;
  }
};
