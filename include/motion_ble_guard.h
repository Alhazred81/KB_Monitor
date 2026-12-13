#pragma once

#include <Arduino.h>
#include <Wire.h>
#include <Preferences.h>
#include <NimBLEDevice.h>
#include <math.h>

// Kaptármonitor (ESP32-S3-MINI-1U + MPU6050) eseményvezérelt mozgás- és BLE-ellenőrző modul
// Lánc: MPU6050 interrupt -> ~500 ms tápstabilizáció -> I2C drift/széllökés szűrés
//       -> csak valós mozgásnál rövid BLE ablak -> fix kulcs ellenőrzés -> "semmi gond" vagy riasztás

struct MotionBaseline {
  float ax = 0.0f;
  float ay = 0.0f;
  float az = 1.0f;
  bool valid = false;
};

enum class GuardResult {
  FALSE_ALARM_SLEEP,      // Széllökés vagy drift -> vissza alvásba, BLE nem indult
  AUTHORIZED_OK,          // Valós mozgás + fix BLE kulcs megvan -> "semmi gond" a szervernek
  UNAUTHORIZED_ALARM      // Valós mozgás + nincs engedélyezett kulcs -> riasztás a szervernek
};

class MotionBleGuard {
 public:
  static constexpr uint8_t MPU_ADDR = 0x68;
  static constexpr uint32_t WAKE_STABILIZE_MS = 500;   // ~0,5 mp kondi/táp stabilizáció
  static constexpr int SAMPLE_COUNT = 8;               // Ellenőrző minták száma (~800 ms)
  static constexpr int SAMPLE_DELAY_MS = 100;
  static constexpr int MIN_HITS_FOR_MOTION = 4;        // Legalább 4/8 minta legyen küszöb felett
  static constexpr float MOTION_DELTA_G = 0.14f;       // Holt-sáv / mozgási küszöb (g)
  static constexpr float DRIFT_ALPHA = 0.08f;          // Lassú baseline követés drift ellen
  static constexpr uint32_t BLE_SCAN_SEC = 4;          // Rövid BLE ablak (mp)

  // A szervertől kapott fix BLE kulcs mentése NVS-be (Preferences)
  static void saveStaticBleKey(const String& key) {
    String clean = key;
    clean.trim();
    if (clean.length() < 6) return;
    Preferences prefs;
    prefs.begin("hive_guard", false);
    prefs.putString("ble_key", clean);
    prefs.end();
  }

  static String loadStaticBleKey() {
    Preferences prefs;
    prefs.begin("hive_guard", true);
    String key = prefs.getString("ble_key", "KB_FONI_2026_SECRET");
    prefs.end();
    return key;
  }

  // MPU6050 gyorsulásmérő olvasása I2C-n (g egységben, +-2g skála -> 16384 LSB/g)
  static bool readAccelG(float& ax, float& ay, float& az) {
    Wire.beginTransmission(MPU_ADDR);
    Wire.write(0x3B);  // ACCEL_XOUT_H
    if (Wire.endTransmission(false) != 0) return false;
    if (Wire.requestFrom(MPU_ADDR, (uint8_t)6, (uint8_t)true) != 6) return false;

    int16_t rawX = (Wire.read() << 8) | Wire.read();
    int16_t rawY = (Wire.read() << 8) | Wire.read();
    int16_t rawZ = (Wire.read() << 8) | Wire.read();

    ax = rawX / 16384.0f;
    ay = rawY / 16384.0f;
    az = rawZ / 16384.0f;
    return true;
  }

  // Teljes ellenőrzési ciklus MPU6050 interrupt ébredés után
  static GuardResult evaluateWakeupEvent(MotionBaseline& baseline) {
    // 1. Fokozatos ébredés: ~500 ms várakozás rádió nélkül, hogy a táp és a kondik beálljanak
    delay(WAKE_STABILIZE_MS);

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

    // 2. I2C mozgás- és driftszűrés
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

    if (validReads == 0) {
      return GuardResult::FALSE_ALARM_SLEEP;
    }

    float avgX = sumX / validReads;
    float avgY = sumY / validReads;
    float avgZ = sumZ / validReads;

    // Ha nem volt tartós mozgás (széllökés / lassú drift), lassan utána húzzuk a baseline-t
    if (hits < MIN_HITS_FOR_MOTION) {
      baseline.ax = baseline.ax * (1.0f - DRIFT_ALPHA) + avgX * DRIFT_ALPHA;
      baseline.ay = baseline.ay * (1.0f - DRIFT_ALPHA) + avgY * DRIFT_ALPHA;
      baseline.az = baseline.az * (1.0f - DRIFT_ALPHA) + avgZ * DRIFT_ALPHA;
      return GuardResult::FALSE_ALARM_SLEEP;
    }

    // 3. Valós mozgás -> rövid BLE ablak a fix kulcs ellenőrzésére (párosítás nélkül)
    const bool authorized = scanForStaticBleKey(loadStaticBleKey());

    // Új nyugalmi referencia beállítása a mozgás után
    baseline.ax = avgX;
    baseline.ay = avgY;
    baseline.az = avgZ;

    return authorized ? GuardResult::AUTHORIZED_OK
                      : GuardResult::UNAUTHORIZED_ALARM;
  }

 private:
  static bool scanForStaticBleKey(const String& expectedKey) {
    if (expectedKey.length() < 6) return false;

    NimBLEDevice::init("");
    NimBLEScan* scan = NimBLEDevice::getScan();
    scan->setActiveScan(true);
    scan->setInterval(100);
    scan->setWindow(80);

    bool found = false;
    NimBLEScanResults results = scan->getResults(BLE_SCAN_SEC * 1000, false);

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
    NimBLEDevice::deinit(true);  // BLE azonnali leállítása a rövid ablak végén
    return found;
  }
};
