/**
 * @file sensors.h
 * @brief Unified sensor driver interface for RS485/Modbus RTU weather sensors, I2C buses,
 *        ADC battery temperature, and MPU6050 secret-knock detection.
 *
 * Manages state structures, enable bitmasks, EEPROM configuration persistence, round-robin
 * polling (`sensorsLoop`), diagnostics (`sensTestRun`, `performI2cScan`), and low-power
 * MPU6050 motion-watch sleep configuration.
 */
#pragma once
#include <Arduino.h>
#include <Wire.h>
#include <EEPROM.h>
#include "config.h"

// --- Secret-Knock / Motion-Interrupt Prototypes ---
/**
 * @brief Reads and clears the MPU6050 `INT_STATUS` register (0x3A) and checks bit 6 (`MOT_INT`).
 * @return True if a motion/knock interrupt was latched since the previous read.
 */
bool isKnockDetected();

/**
 * @brief Polls MPU6050 knock events every 50 ms to drive 7-second unlock windows and 10-second learning mode.
 */
void knockLoop();

/**
 * @brief Returns true if the target secret knock count was matched in the current session.
 */
bool isSecretKnockUnlocked();

/**
 * @brief Resets `gSecretKnockUnlocked` to false.
 */
void clearSecretKnock();

/**
 * @brief Starts a 10-second learning window to record a new target knock count (`gTargetKnockCount`).
 */
void startKnockLearning(); // New: Start knock-pattern learning

extern int gTargetKnockCount; ///< Configured target knock count for secret-knock unlock (default 3).
extern bool gIsLearning;      ///< True while 10-second knock-learning mode is active.
extern int gKnockCount;       ///< Knock count accumulated within the active learning or detection window.

// --- Sensor State Structures ---

/**
 * @brief Runtime state for the RS485/Modbus wind speed sensor.
 */
struct WindSpeedState {
  bool      enabled     = false;                 ///< Sensor polling enabled via `gSensEnableMask`.
  bool      lastReadOk  = false;                 ///< True if the latest Modbus read succeeded.
  float     speedMs     = 0;                     ///< Wind speed in meters per second (m/s).
  uint8_t   modbusAddr  = SJ57_SLAVE_ID_DEFAULT; ///< Modbus RTU slave address (1..247).
  unsigned long lastPoll = 0;                    ///< `millis()` timestamp of the last poll attempt.
  unsigned long lastGoodRead = 0;                ///< `millis()` timestamp of the last valid reading.
  String    lastError   = "";                    ///< Human-readable error message from the last failed read.
  String    rawHex      = "";                    ///< Raw hex dump of the most recent Modbus response frame.
};

/**
 * @brief Runtime state for the RS485/Modbus wind direction sensor.
 */
struct WindDirState {
  bool      enabled     = false;                 ///< Sensor polling enabled via `gSensEnableMask`.
  bool      lastReadOk  = false;                 ///< True if the latest Modbus read succeeded.
  float     directionDeg= 0;                     ///< Wind azimuth in degrees (0..360°).
  uint8_t   modbusAddr  = SJ57_SLAVE_ID_DEFAULT; ///< Modbus RTU slave address (1..247).
  unsigned long lastPoll = 0;                    ///< `millis()` timestamp of the last poll attempt.
  unsigned long lastGoodRead = 0;                ///< `millis()` timestamp of the last valid reading.
  String    lastError   = "";                    ///< Last Modbus/communication error description.
  String    rawHex      = "";                    ///< Raw hex dump of the most recent Modbus response frame.
};

/**
 * @brief Runtime state for the RS485/Modbus temperature and humidity (SHT) sensor.
 */
struct ShtSensorState {
  bool      enabled     = false;                 ///< Sensor polling enabled via `gSensEnableMask`.
  bool      lastReadOk  = false;                 ///< True if the latest Modbus read succeeded.
  float     tempC       = 0;                     ///< Ambient temperature (°C).
  float     humidityPct = 0;                     ///< Relative humidity (%).
  uint8_t   modbusAddr  = SJ57_SLAVE_ID_DEFAULT; ///< Modbus RTU slave address (1..247).
  unsigned long lastPoll = 0;                    ///< `millis()` timestamp of the last poll attempt.
  unsigned long lastGoodRead = 0;                ///< `millis()` timestamp of the last valid reading.
  String    lastError   = "";                    ///< Last Modbus/communication error description.
  String    rawHex      = "";                    ///< Raw hex dump of the most recent Modbus response frame.
};

/**
 * @brief Runtime state for the rain sensor (Modbus SJ57 register or analog ADC fallback).
 */
struct RainSensorState {
  bool      enabled     = false;                 ///< Sensor polling enabled via `gSensEnableMask`.
  int       rawValue    = 0;                     ///< Raw register or 12-bit ADC value.
  int       percentWet  = 0;                     ///< Wetness percentage (0..100%).
  float     rainMm      = 0.0f;                  ///< Rainfall accumulation/intensity in mm (Modbus `raw * 0.1`).
  bool      isRaining   = false;                 ///< True when rain threshold is exceeded.
  bool      isModbus    = true;                  ///< True for RS485 Modbus mode; false for analog pin mode.
  uint8_t   modbusAddr  = SJ57_SLAVE_ID_DEFAULT; ///< Modbus RTU slave address when `isModbus` is true.
  unsigned long lastPoll = 0;                    ///< `millis()` timestamp of the last poll attempt.
  String    lastError   = "";                    ///< Last error description (cleared on success).
  String    rawHex      = "";                    ///< Raw hex dump of the most recent Modbus response frame.
};

/**
 * @brief Runtime state for the MPU6050 6-axis IMU on I2C1 (`0x68`).
 */
struct Mpu6050State {
  bool      enabled     = false; ///< Sensor polling enabled via `gSensEnableMask` or wake logic.
  bool      lastReadOk  = false; ///< True if the latest 14-byte I2C burst read succeeded.
  float     accelX = 0, accelY = 0, accelZ = 0; ///< Linear acceleration along X/Y/Z axes (g, +/-2g scale).
  float     gyroX = 0, gyroY = 0, gyroZ = 0;    ///< Angular velocity around X/Y/Z axes (°/s, +/-250°/s scale).
  float     tempC = 0;           ///< Internal IMU die temperature (°C).
  unsigned long lastPoll = 0;    ///< `millis()` timestamp of the last poll attempt.
  unsigned long lastGoodRead = 0;///< `millis()` timestamp of the last valid reading.
  String    lastError = "";      ///< Error message on I2C failure.
};

/**
 * @brief Runtime state for the AHT20 temperature & humidity sensor on I2C2 (`0x38`).
 */
struct Aht20State {
  bool      enabled = false;     ///< Sensor polling enabled.
  bool      lastReadOk = false;  ///< True if the latest I2C measurement succeeded.
  float     tempC = 0;           ///< Measured temperature (°C).
  float     humidityPct = 0;     ///< Measured relative humidity (%).
  unsigned long lastPoll = 0;    ///< `millis()` timestamp of the last poll attempt.
  unsigned long lastGoodRead = 0;///< `millis()` timestamp of the last valid reading.
  String    lastError = "";      ///< Error message on I2C failure.
};

/**
 * @brief Runtime state for the BMP280 barometric pressure & temperature sensor on I2C2 (`0x77`).
 */
struct Bmp280State {
  bool      enabled = false;     ///< Sensor polling enabled.
  bool      lastReadOk = false;  ///< True if calibration + compensated readout succeeded.
  float     tempC = 0;           ///< Compensated temperature (°C).
  float     pressureHpa = 0;     ///< Compensated atmospheric pressure (hPa).
  unsigned long lastPoll = 0;    ///< `millis()` timestamp of the last poll attempt.
  unsigned long lastGoodRead = 0;///< `millis()` timestamp of the last valid reading.
  String    lastError = "";      ///< Error message on I2C failure.
};

/**
 * @brief Runtime state for the LTR-390 ambient light and UV sensor on I2C2 (`0x53`).
 */
struct Ltr390State {
    bool enabled;                ///< Sensor polling enabled.
    bool lastReadOk;             ///< True if ALS and UV register reads succeeded.
    unsigned long lastPoll;      ///< `millis()` timestamp of the last poll attempt.
    unsigned long lastGoodRead;  ///< `millis()` timestamp of the last valid reading.
    String lastError;            ///< Error message on I2C failure.
    uint32_t uvRaw;              ///< Raw 20-bit UV count from registers 0x10..0x12.
    float uvIndex;               ///< Estimated UV index (`uvRaw / 2300.0f`).
    float lux;                   ///< Estimated ambient illuminance in lux (`0.6f * alsRaw / 3.0f`).
};

// --- Battery Temperature (Server IO21 ADC with Linear Calibration) ---
/**
 * @brief Runtime state and calibration parameters for the ADC battery temperature sensor.
 */
struct BatTempSensorState {
    bool          enabled      = true;                    ///< Periodic ADC battery temperature polling enabled.
    bool          lastReadOk   = false;                   ///< True if ADC pin is valid and last read succeeded.
    int           rawAdc       = 0;                       ///< 10-sample averaged 12-bit ADC count (0..4095).
    float         voltageMv    = 0.0f;                    ///< Computed pin voltage in mV (3.3 V reference).
    float         tempC        = 0.0f;                    ///< Calibrated temperature: `(rawAdc * gain) + offset`.
    float         gain         = DEFAULT_BAT_TEMP_GAIN;   ///< Linear ADC slope factor.
    float         offset       = DEFAULT_BAT_TEMP_OFFSET; ///< Linear ADC offset (°C).
    unsigned long lastPoll     = 0;                       ///< `millis()` timestamp of the last poll attempt.
    unsigned long lastGoodRead = 0;                       ///< `millis()` timestamp of the last valid reading.
    String        lastError    = "";                      ///< Error message if pin conflicts or is unsupported.
};

// --- Global Sensor Instances & Bus State ---
extern WindSpeedState   gWindSpeed;
extern WindDirState     gWindDir;
extern ShtSensorState   gSht;
extern RainSensorState  gRain;
extern Mpu6050State     gMpu;
extern Aht20State       gAht20;
extern Bmp280State      gBmp280;
extern Ltr390State      gLtr;
extern BatTempSensorState gBatTemp;

extern uint8_t gSensEnableMask;      ///< Bitmask of enabled sensors (`SENS_BIT_*`).
extern uint32_t gSensRs485Baud;      ///< RS485 Modbus baud rate (default `SENS_RS485_BAUD_DEFAULT`).
extern unsigned long gLastSensorPoll;///< Timestamp of the previous `sensorsLoop()` poll step.
extern uint8_t gSensorPollStep;      ///< Round-robin step index (0..7) in `sensorsLoop()`.
extern HardwareSerial rs485Serial;   ///< UART2 instance dedicated to the RS485 transceiver.
extern bool gRs485Initialized;       ///< True after `rs485Init()` configures UART2 and DE/RE pin.
extern bool gI2c1Initialized;        ///< True after I2C1 (`Wire`, MPU6050) has been initialized.
extern bool gI2c2Initialized;        ///< True after I2C2 (`Wire1`, AHT20/BMP280/LTR390) has been initialized.
extern String gLastSensTestResult;   ///< Human-readable result from the last `sensTestRun()` call.
extern bool   gLastSensTestOk;       ///< True if the last `sensTestRun()` check succeeded.
extern String gLastSensTestRaw;      ///< Raw hex/ADC details captured during `sensTestRun()`.

// --- Enable Mask & EEPROM Configuration ---
/**
 * @brief Checks whether sensor bit @p bit is enabled in `gSensEnableMask`.
 */
bool sensEnabled(uint8_t bit);

/**
 * @brief Sets or clears sensor enable bit @p bit in `gSensEnableMask`.
 */
void sensSetEnabled(uint8_t bit, bool en);

/**
 * @brief Persists sensor enable mask, RS485 baud/addresses, rain mode, and battery temp calibration to EEPROM.
 */
void saveSensorConfig();

/**
 * @brief Loads sensor configuration and battery temperature calibration from EEPROM (or applies defaults).
 */
void loadSensorConfig();

// --- RS485 / Modbus RTU Layer ---
/**
 * @brief Computes standard Modbus RTU CRC-16 (polynomial 0xA001, initial value 0xFFFF).
 * @param data Pointer to frame bytes.
 * @param len Number of bytes to checksum.
 * @return 16-bit CRC value (transmitted little-endian).
 */
uint16_t modbusCrc16(const uint8_t* data, size_t len);

/**
 * @brief Initializes UART2 (`rs485Serial`) and sets the MAX3485 DE/RE pin to receive mode (LOW).
 */
void rs485Init();

/**
 * @brief Switches the MAX3485 transceiver between transmit (HIGH) and receive (LOW) with 50 us guard delays.
 */
void rs485SetDirection(bool transmit);

/**
 * @brief Executes a Modbus RTU Function 0x03 (Read Holding Registers) request over RS485.
 * @param slaveAddr Target Modbus slave ID.
 * @param startReg Starting register address.
 * @param count Number of 16-bit registers to read (1..28).
 * @param outValues Output array of length >= @p count populated in host byte order.
 * @param rawHexOut Receives space-separated hex bytes of the response frame.
 * @param errOut Receives a diagnostic error message on timeout, header mismatch, or CRC failure.
 * @return True if @p count registers were read and CRC-verified within 250 ms.
 */
bool modbusReadHoldingRegisters(uint8_t slaveAddr, uint16_t startReg, uint8_t count,
                                   uint16_t* outValues, String& rawHexOut, String& errOut);

// --- Individual & Unified Sensor Polling ---
void windSpeedPoll();  ///< Polls wind speed register on `gWindSpeed.modbusAddr`.
void windDirPoll();    ///< Polls wind direction register on `gWindDir.modbusAddr`.
void shtSensorPoll();  ///< Polls humidity and temperature registers on `gSht.modbusAddr`.
void rainSensorPoll(); ///< Polls rain sensor via Modbus or analog ADC (`SENS_RAIN_PIN_DEFAULT`).

/**
 * @brief Atomically reads the 6-register SJ57 weather-station block and updates wind, rain, and SHT states.
 * @param slaveId Modbus slave ID of the unified SJ57 unit.
 * @return True if the block read succeeded; updates error fields on enabled sensors otherwise.
 */
bool pollSj57SensorBlock(uint8_t slaveId = SJ57_SLAVE_ID_DEFAULT);

// --- I2C1 (MPU6050) & I2C2 (Environmental) Drivers ---
/**
 * @brief Writes a single register on the MPU6050 (`0x68`) via I2C1 (`Wire`).
 * @return True if the I2C transmission succeeded (`endTransmission() == 0`).
 */
bool mpu6050WriteReg(uint8_t reg, uint8_t val);

/**
 * @brief Initializes I2C1, wakes the MPU6050, and configures latched high-pass motion-interrupt detection.
 */
void mpu6050Init();

/**
 * @brief Reads 14 bytes (accel, temp, gyro) from the MPU6050; wakes from Cycle Mode on `ROLE_MONITOR`.
 */
void mpu6050Poll();

/**
 * @brief Places the MPU6050 into ~20 uA 5 Hz Cycle Mode with gyros/temp disabled and latched motion INT armed.
 */
void mpu6050EnterLowPowerMotionWatch();

/**
 * @brief Initializes I2C2 (`Wire1`) and sends startup configuration commands to AHT20, BMP280, and LTR390.
 */
void i2c2Init();
void aht20Poll();  ///< Triggers and reads AHT20 temperature/humidity on I2C2.
void bmp280Poll(); ///< Reads BMP280 calibration coefficients and computes compensated temp/pressure on I2C2.
void ltr390Poll(); ///< Reads LTR390 ambient light (lux) and UV index on I2C2.

// --- Battery Temperature (ADC IO21) ---
/**
 * @brief Samples `PIN_BAT_TEMP_ADC` (10x average) and updates `gBatTemp` with calibrated temperature (°C).
 */
float readBatteryTemperature();
void batTempPoll(); ///< Wrapper calling `readBatteryTemperature()`.

/**
 * @brief Sets linear calibration (`gain`, `offset`) for battery temperature and optionally saves to EEPROM.
 */
void setBatTempCalibration(float gain, float offset, bool saveToEeprom = true);

/**
 * @brief Retrieves the active battery temperature calibration parameters (`outGain`, `outOffset`).
 */
void getBatTempCalibration(float& outGain, float& outOffset);

// --- Runtime Lifecycle & Diagnostics ---
/**
 * @brief Initializes required buses (RS485, I2C1, I2C2) and syncs individual `enabled` flags from `gSensEnableMask`.
 */
void sensorsApplyEnabled();

/**
 * @brief Runs an on-demand diagnostic test for @p which (`"sj57"`, `"windspeed"`, `"mpu"`, `"bat_temp"`, etc.).
 */
void sensTestRun(const String& which);

/**
 * @brief Non-blocking periodic loop updating battery temp (every 5 s) and round-robin sensor polling.
 */
void sensorsLoop();

/**
 * @brief Scans I2C1 (`Wire`) and I2C2 (`Wire1`) addresses 1..126 and returns a formatted diagnostic report.
 */
String performI2cScan();

bool isKnockDetected();
/**
 * @brief Legacy knock-counting declaration (prefer non-blocking `knockLoop()`).
 */
int countKnocks(int timeoutMs);

// --- Secret-Knock / Game Mode ---
void knockLoop();
bool isSecretKnockUnlocked();
void clearSecretKnock();

