/**
 * @file sensors.cpp
 * @brief RS-485/Modbus RTU, I2C (MPU6050, AHT20, BMP280, LTR-390), and ADC sensor drivers.
 *
 * Implements EEPROM configuration persistence, Modbus RTU CRC-16 and holding-register
 * polling (including unified SJ57 weather-station block reads), dual-bus I2C drivers,
 * MPU6050 low-power motion-interrupt wake setup, secret-knock pattern recognition,
 * calibrated battery-temperature ADC reading, and non-blocking round-robin sensor polling.
 */

#include "sensors.h"

// ─── Global Sensor State Definitions ────────────────────────
uint8_t gSensEnableMask = 0;
uint32_t gSensRs485Baud = SENS_RS485_BAUD_DEFAULT;
unsigned long gLastSensorPoll = 0;
uint8_t gSensorPollStep = 0;

HardwareSerial rs485Serial(2); // UART2 (UART1 is reserved for the cellular modem).
bool gRs485Initialized = false;

bool gI2c1Initialized = false;
bool gI2c2Initialized = false;

String gLastSensTestResult = "";
bool   gLastSensTestOk     = false;
String gLastSensTestRaw    = "";

// ─── Secret-Knock Detection State ───────────────────────────
unsigned long gKnockWindowStart = 0;
int gKnockCount = 0;
unsigned long gLastKnockTime = 0;
bool gSecretKnockUnlocked = false;
unsigned long gLastKnockPoll = 0;

// Knock pattern learning state
int gTargetKnockCount = 3; // Default pattern: 3 knocks
bool gIsLearning = false;
unsigned long gLearningStartTime = 0;

// ─── I2C Device Addresses ───────────────────────────────────
#define MPU6050_ADDR 0x68
#define AHT20_ADDR   0x38
#define BMP280_ADDR  0x77
#define LTR390_ADDR  0x53

Aht20State  gAht20;
Bmp280State gBmp280;
BatTempSensorState gBatTemp;

// ─── Sensor Configuration & Enable Helpers ──────────────────

/**
 * @brief Checks whether the sensor at bit index `bit` is enabled in `gSensEnableMask`.
 */
bool sensEnabled(uint8_t bit) { 
  return (gSensEnableMask >> bit) & 1; 
}

/**
 * @brief Sets or clears the enable bit for a sensor in `gSensEnableMask`.
 */
void sensSetEnabled(uint8_t bit, bool en) {
  if(en) gSensEnableMask |= (1 << bit);
  else   gSensEnableMask &= ~(1 << bit);
}

/**
 * @brief Persists sensor enable mask, RS-485 baud/addresses, rain mode, and battery temp calibration to EEPROM.
 */
void saveSensorConfig() {
  EEPROM.write(ADDR_SENS_FLAG, MAGIC_BYTE);
  EEPROM.write(ADDR_SENS_ENABLE_MASK, gSensEnableMask);
  EEPROM.put(ADDR_SENS_RS485_BAUD, gSensRs485Baud);
  EEPROM.write(ADDR_SENS_ADDR_WINDSPEED, gWindSpeed.modbusAddr);
  EEPROM.write(ADDR_SENS_ADDR_WINDDIR,   gWindDir.modbusAddr);
  EEPROM.write(ADDR_SENS_ADDR_SHT,       gSht.modbusAddr);
  EEPROM.write(ADDR_SENS_ADDR_RAIN,      gRain.modbusAddr);
  EEPROM.write(ADDR_SENS_RAIN_MODE,      gRain.isModbus ? 1 : 0);
  EEPROM.write(ADDR_BAT_TEMP_FLAG,       MAGIC_BYTE);
  EEPROM.put(ADDR_BAT_TEMP_GAIN,         gBatTemp.gain);
  EEPROM.put(ADDR_BAT_TEMP_OFFSET,       gBatTemp.offset);
  EEPROM.commit();
}

/**
 * @brief Loads sensor configuration and battery temperature calibration from EEPROM.
 */
void loadSensorConfig() {
  if(EEPROM.read(ADDR_SENS_FLAG) != MAGIC_BYTE) {
    gSensEnableMask = 0; 
    gSensRs485Baud = SENS_RS485_BAUD_DEFAULT;
  } else {
    gSensEnableMask = EEPROM.read(ADDR_SENS_ENABLE_MASK);
    EEPROM.get(ADDR_SENS_RS485_BAUD, gSensRs485Baud);
    if(gSensRs485Baud == 0 || gSensRs485Baud > 921600) gSensRs485Baud = SENS_RS485_BAUD_DEFAULT;

    uint8_t v;
    v = EEPROM.read(ADDR_SENS_ADDR_WINDSPEED); if(v >= 1 && v <= 247) gWindSpeed.modbusAddr = v;
    v = EEPROM.read(ADDR_SENS_ADDR_WINDDIR);   if(v >= 1 && v <= 247) gWindDir.modbusAddr = v;
    v = EEPROM.read(ADDR_SENS_ADDR_SHT);       if(v >= 1 && v <= 247) gSht.modbusAddr = v;
    v = EEPROM.read(ADDR_SENS_ADDR_RAIN);      if(v >= 1 && v <= 247) gRain.modbusAddr = v;
    gRain.isModbus = (EEPROM.read(ADDR_SENS_RAIN_MODE) == 1);
  }

  if(EEPROM.read(ADDR_BAT_TEMP_FLAG) == MAGIC_BYTE) {
    EEPROM.get(ADDR_BAT_TEMP_GAIN, gBatTemp.gain);
    EEPROM.get(ADDR_BAT_TEMP_OFFSET, gBatTemp.offset);
  } else {
    gBatTemp.gain = DEFAULT_BAT_TEMP_GAIN;
    gBatTemp.offset = DEFAULT_BAT_TEMP_OFFSET;
  }
}

/**
 * @brief Computes standard Modbus RTU CRC-16 (polynomial 0xA001, LSB-first).
 */
uint16_t modbusCrc16(const uint8_t* data, size_t len) {
  uint16_t crc = 0xFFFF;
  for(size_t i = 0; i < len; i++) {
    crc ^= data[i];
    for(int b = 0; b < 8; b++) {
      if(crc & 1) { crc >>= 1; crc ^= 0xA001; }
      else crc >>= 1;
    }
  }
  return crc;
}

/**
 * @brief Initializes UART2 and the MAX3485 DE/RE direction GPIO in receive mode.
 */
void rs485Init() {
  pinMode(SENS_RS485_DE_DEFAULT, OUTPUT);
  digitalWrite(SENS_RS485_DE_DEFAULT, LOW);
  rs485Serial.begin(gSensRs485Baud, SERIAL_8N1, SENS_RS485_RX_DEFAULT, SENS_RS485_TX_DEFAULT);
  gRs485Initialized = true;
}

/**
 * @brief Switches the RS-485 transceiver between transmit (DE HIGH) and receive (DE LOW).
 */
void rs485SetDirection(bool transmit) {
  if (transmit) {
    digitalWrite(SENS_RS485_DE_DEFAULT, HIGH);
    delayMicroseconds(50);
  } else {
    delayMicroseconds(50);
    digitalWrite(SENS_RS485_DE_DEFAULT, LOW);
  }
}

/**
 * @brief Reads one or more contiguous Modbus RTU holding registers (function 0x03).
 *
 * Handles DE/RE half-duplex switching, flushes RX beforehand, validates frame length,
 * slave address, byte count, and CRC-16, and formats raw bytes for diagnostics.
 *
 * @param slaveAddr Modbus slave ID (1..247).
 * @param startReg Starting register address.
 * @param count Number of 16-bit registers to read (1..28).
 * @param outValues Caller-allocated array receiving decoded 16-bit big-endian values.
 * @param rawHexOut Populated with hex-formatted response bytes.
 * @param errOut Populated with an error message on failure.
 * @return true if a valid CRC-checked response was received.
 */
bool modbusReadHoldingRegisters(uint8_t slaveAddr, uint16_t startReg, uint8_t count,
                                   uint16_t* outValues, String& rawHexOut, String& errOut) {
  if(!gRs485Initialized) rs485Init();
  if(count == 0 || count > 28) {
    errOut = "Ervenytelen regiszterszam: " + String(count);
    return false;
  }

  uint8_t req[8] = {
    slaveAddr,
    0x03, // Read Holding Registers
    static_cast<uint8_t>((startReg >> 8) & 0xFF),
    static_cast<uint8_t>(startReg & 0xFF),
    static_cast<uint8_t>((count >> 8) & 0xFF),
    static_cast<uint8_t>(count & 0xFF),
    0x00,
    0x00
  };
  uint16_t reqCrc = modbusCrc16(req, 6);
  req[6] = static_cast<uint8_t>(reqCrc & 0xFF);
  req[7] = static_cast<uint8_t>((reqCrc >> 8) & 0xFF);

  // Drain any stale RX bytes prior to transmitting the request frame.
  while(rs485Serial.available() > 0) {
    rs485Serial.read();
  }

  // Precise MAX3485 direction turn-around: DE HIGH + 50 us -> write + flush -> 50 us + DE LOW.
  digitalWrite(SENS_RS485_DE_DEFAULT, HIGH);
  delayMicroseconds(50);

  rs485Serial.write(req, sizeof(req));
  rs485Serial.flush();

  delayMicroseconds(50);
  digitalWrite(SENS_RS485_DE_DEFAULT, LOW);

  const size_t expectedLen = 5 + static_cast<size_t>(count) * 2;
  uint8_t resp[64] = {0};
  size_t respLen = 0;
  uint32_t startMs = millis();

  while((millis() - startMs) < 250 && respLen < expectedLen && respLen < sizeof(resp)) {
    while(rs485Serial.available() > 0 && respLen < expectedLen && respLen < sizeof(resp)) {
      resp[respLen++] = static_cast<uint8_t>(rs485Serial.read());
    }
    if(respLen < expectedLen) {
      delay(1);
    }
  }

  rawHexOut = "";
  for(size_t i = 0; i < respLen; i++) {
    if(resp[i] < 16) rawHexOut += "0";
    rawHexOut += String(resp[i], HEX);
    rawHexOut += " ";
  }

  if(respLen < expectedLen) {
    errOut = "Rovid/hianyos RS485 valasz (" + String(respLen) + " / " + String(expectedLen) + " bajt). "
             "Ellenorizd az A/B, DE/RE bekotest, a 9600 8N1 baudrate-et es a Slave ID-t (" + String(slaveAddr) + ").";
    return false;
  }
  if(resp[0] != slaveAddr || resp[1] != 0x03 || resp[2] != count * 2) {
    errOut = "Nem vart Modbus fejlec: " + rawHexOut;
    return false;
  }

  uint16_t calcCrc = modbusCrc16(resp, respLen - 2);
  uint16_t recvCrc = static_cast<uint16_t>(resp[respLen - 2]) |
                     (static_cast<uint16_t>(resp[respLen - 1]) << 8);
  if(calcCrc != recvCrc) {
    char crcBuf[64];
    snprintf(crcBuf, sizeof(crcBuf), "CRC hiba (kapott: %04X, szamolt: %04X)", recvCrc, calcCrc);
    errOut = String(crcBuf);
    return false;
  }

  for(uint8_t i = 0; i < count; i++) {
    size_t pos = 3 + static_cast<size_t>(i) * 2;
    outValues[i] = (static_cast<uint16_t>(resp[pos]) << 8) | static_cast<uint16_t>(resp[pos + 1]);
  }
  return true;
}

/**
 * @brief Performs an atomic 6-register block read on a combined SJ57 weather station.
 *
 * Updates wind speed, wind direction, rain, humidity, and temperature states together
 * from a single Modbus transaction (default Slave ID 3, 9600 8N1).
 *
 * @param slaveId Modbus slave ID of the SJ57 unit.
 * @return true if the block read succeeded.
 */
bool pollSj57SensorBlock(uint8_t slaveId) {
  uint16_t regs[SJ57_REG_COUNT] = {0};
  String rawHex, err;
  unsigned long nowMs = millis();

  bool ok = modbusReadHoldingRegisters(slaveId, SJ57_REG_START, SJ57_REG_COUNT, regs, rawHex, err);
  if(!ok) {
    if(gWindSpeed.enabled) { gWindSpeed.lastPoll = nowMs; gWindSpeed.lastReadOk = false; gWindSpeed.lastError = err; gWindSpeed.rawHex = rawHex; }
    if(gWindDir.enabled)   { gWindDir.lastPoll   = nowMs; gWindDir.lastReadOk   = false; gWindDir.lastError   = err; gWindDir.rawHex   = rawHex; }
    if(gSht.enabled)       { gSht.lastPoll       = nowMs; gSht.lastReadOk       = false; gSht.lastError       = err; gSht.rawHex       = rawHex; }
    if(gRain.enabled && gRain.isModbus) { gRain.lastPoll = nowMs; gRain.lastError = err; gRain.rawHex = rawHex; }
    return false;
  }

  uint16_t rawWindSpeed = regs[SJ57_IDX_WIND_SPEED];
  uint16_t rawWindDir   = regs[SJ57_IDX_WIND_DIR];
  uint16_t rawRain      = regs[SJ57_IDX_RAIN];
  uint16_t rawHumidity  = regs[SJ57_IDX_HUMIDITY];
  int16_t  rawTemp      = static_cast<int16_t>(regs[SJ57_IDX_TEMP]);

  float windSpeedMs = static_cast<float>(rawWindSpeed) * 0.1f;
  if(windSpeedMs < 0.0f)  windSpeedMs = 0.0f;
  if(windSpeedMs > 30.0f) windSpeedMs = 30.0f;

  float windDirDeg  = static_cast<float>(rawWindDir) * 1.0f;
  float rainMm      = static_cast<float>(rawRain) * 0.1f;
  float humidityPct = static_cast<float>(rawHumidity) * 0.1f;
  float tempC       = static_cast<float>(rawTemp) * 0.1f;

  if(gWindSpeed.enabled) {
    gWindSpeed.speedMs = windSpeedMs;
    gWindSpeed.rawHex = rawHex;
    gWindSpeed.lastPoll = nowMs;
    gWindSpeed.lastGoodRead = nowMs;
    gWindSpeed.lastReadOk = true;
    gWindSpeed.lastError = "";
  }
  if(gWindDir.enabled) {
    gWindDir.directionDeg = windDirDeg;
    gWindDir.rawHex = rawHex;
    gWindDir.lastPoll = nowMs;
    gWindDir.lastGoodRead = nowMs;
    gWindDir.lastReadOk = true;
    gWindDir.lastError = "";
  }
  if(gRain.enabled && gRain.isModbus) {
    gRain.rawValue = rawRain;
    gRain.rainMm = rainMm;
    gRain.percentWet = constrain(static_cast<int>(rawRain), 0, 100);
    gRain.isRaining = (rawRain > 0);
    gRain.rawHex = rawHex;
    gRain.lastPoll = nowMs;
    gRain.lastError = "";
  }
  if(gSht.enabled) {
    gSht.humidityPct = humidityPct;
    gSht.tempC = tempC;
    gSht.rawHex = rawHex;
    gSht.lastPoll = nowMs;
    gSht.lastGoodRead = nowMs;
    gSht.lastReadOk = true;
    gSht.lastError = "";
  }

  return true;
}

/**
 * @brief Polls standalone Modbus wind speed sensor into `gWindSpeed`.
 */
void windSpeedPoll() {
  if(!gWindSpeed.enabled) return;
  gWindSpeed.lastPoll = millis();

  uint16_t vals[1];
  String err;
  bool ok = modbusReadHoldingRegisters(gWindSpeed.modbusAddr, 0x0000, 1, vals, gWindSpeed.rawHex, err);

  if(!ok) {
    gWindSpeed.lastReadOk = false;
    gWindSpeed.lastError = err;
    return;
  }
  gWindSpeed.speedMs = vals[0] / 10.0f;
  gWindSpeed.lastReadOk = true;
  gWindSpeed.lastGoodRead = millis();
  gWindSpeed.lastError = "";
}

/**
 * @brief Polls standalone (or shared-SJ57) Modbus wind direction sensor into `gWindDir`.
 */
void windDirPoll() {
  if(!gWindDir.enabled) return;
  gWindDir.lastPoll = millis();

  uint16_t vals[1];
  String err;
  bool ok = modbusReadHoldingRegisters(gWindDir.modbusAddr,
                                       gWindDir.modbusAddr == gWindSpeed.modbusAddr ? SJ57_IDX_WIND_DIR : 0x0000,
                                       1, vals, gWindDir.rawHex, err);

  if(!ok) {
    gWindDir.lastReadOk = false;
    gWindDir.lastError = err;
    return;
  }
  gWindDir.directionDeg = (gWindDir.modbusAddr == gWindSpeed.modbusAddr)
                            ? static_cast<float>(vals[0])
                            : (vals[0] / 10.0f);
  gWindDir.lastReadOk = true;
  gWindDir.lastGoodRead = millis();
  gWindDir.lastError = "";
}

/**
 * @brief Polls Modbus temperature/humidity sensor into `gSht`.
 */
void shtSensorPoll() {
  if(!gSht.enabled) return;
  gSht.lastPoll = millis();

  uint16_t vals[2];
  String err;
  bool ok = modbusReadHoldingRegisters(gSht.modbusAddr,
                                       gSht.modbusAddr == gWindSpeed.modbusAddr ? SJ57_IDX_HUMIDITY : 0x0000,
                                       2, vals, gSht.rawHex, err);

  if(!ok) {
    gSht.lastReadOk = false;
    gSht.lastError = err;
    return;
  }
  gSht.humidityPct = vals[0] / 10.0f;
  gSht.tempC = static_cast<int16_t>(vals[1]) / 10.0f;
  gSht.lastReadOk = true;
  gSht.lastGoodRead = millis();
  gSht.lastError = "";
}

/**
 * @brief Polls rain sensor (via Modbus register or analog ADC fallback) into `gRain`.
 */
void rainSensorPoll() {
  if(!gRain.enabled) return;
  gRain.lastPoll = millis();

  if(gRain.isModbus) {
    uint16_t vals[1];
    String err;
    bool ok = modbusReadHoldingRegisters(gRain.modbusAddr,
                                         gRain.modbusAddr == gWindSpeed.modbusAddr ? SJ57_IDX_RAIN : 0x0000,
                                         1, vals, gRain.rawHex, err);
    if(!ok) {
      gRain.lastError = err;
      return;
    }
    gRain.rawValue = vals[0];
    gRain.rainMm = vals[0] * 0.1f;
    gRain.percentWet = constrain(vals[0], 0, 100);
    gRain.lastError = "";
    gRain.isRaining = vals[0] > 0;
    return;
  } else {
    gRain.rawValue = analogRead(SENS_RAIN_PIN_DEFAULT);
    gRain.percentWet = map(gRain.rawValue, 4095, 0, 0, 100);
    if(gRain.percentWet < 0) gRain.percentWet = 0;
    if(gRain.percentWet > 100) gRain.percentWet = 100;
  }
  gRain.isRaining = gRain.percentWet > 20; 
}

/**
 * @brief Writes a single register on the MPU6050 over I2C1 (`Wire`).
 */
bool mpu6050WriteReg(uint8_t reg, uint8_t val) {
  Wire.beginTransmission(MPU6050_ADDR);
  Wire.write(reg);
  Wire.write(val);
  return Wire.endTransmission() == 0;
}

/**
 * @brief Initializes I2C1 and configures the MPU6050 with latched motion-interrupt detection.
 */
void mpu6050Init() {
  Wire.begin(SENS_I2C1_SDA_DEFAULT, SENS_I2C1_SCL_DEFAULT);
  
  // Wake MPU6050 from sleep mode.
  mpu6050WriteReg(0x6B, 0x00); 
  
  // Configure hardware motion/knock interrupt calibration:
  // 5 Hz high-pass filter to remove static gravity DC offset.
  mpu6050WriteReg(0x1C, 0x01); 
  // Shock/motion threshold (1-255; 20 = medium sensitivity ~40 mg).
  mpu6050WriteReg(0x1F, 20);
  // Minimum motion duration (ms): short impulse triggers the interrupt.
  mpu6050WriteReg(0x20, 2); 
  // Accelerometer power-on delay + counter decrement (datasheet section 8.2).
  mpu6050WriteReg(0x69, 0x15);
  // INT pin: active HIGH, push-pull, LATCHED (0x20) until 0x3A is read so ESP32 deep-sleep EXT1 never misses short pulses.
  mpu6050WriteReg(0x37, 0x20);
  // Enable Motion Interrupt (MOT_EN).
  mpu6050WriteReg(0x38, 0x40);
}

/**
 * @brief Switches MPU6050 into ~20 uA 5 Hz Cycle Mode motion watch for ESP32 deep sleep.
 *
 * Disables all three gyroscopes and the temperature sensor, arms latched active-HIGH
 * motion interrupt, and clears INT_STATUS so the INT pin starts LOW before sleep.
 */
void mpu6050EnterLowPowerMotionWatch() {
  // Configure threshold and clear any latched INT while still in active mode.
  mpu6050WriteReg(0x6B, 0x00);
  mpu6050WriteReg(0x6C, 0x07); // Put X/Y/Z gyroscopes into standby immediately.
  mpu6050WriteReg(0x1C, 0x01); // 5 Hz HPF
  mpu6050WriteReg(0x1F, 20);   // MOT_THR
  mpu6050WriteReg(0x20, 2);    // MOT_DUR
  mpu6050WriteReg(0x69, 0x15); // MOT_DETECT_CTRL
  mpu6050WriteReg(0x37, 0x20); // LATCH_INT_EN = 1 (Active HIGH)
  mpu6050WriteReg(0x38, 0x40); // MOT_EN = 1
  (void)isKnockDetected();     // Read 0x3A so the INT pin is guaranteed LOW before sleeping.

  // LP_WAKE_CTRL = 01 (5 Hz sampling ~20 uA) + all gyro axes disabled (0x47).
  mpu6050WriteReg(0x6C, 0x47);
  // CYCLE = 1 (bit 5) + TEMP_DIS = 1 (bit 3) for ~20 uA standby power draw.
  mpu6050WriteReg(0x6B, 0x28);
}

/**
 * @brief Reads and clears MPU6050 INT_STATUS (0x3A), returning true if MOT_INT (bit 6) fired.
 */
bool isKnockDetected() {
  Wire.beginTransmission(MPU6050_ADDR);
  Wire.write(0x3A); // Reading INT_STATUS also clears the latched interrupt flag.
  Wire.endTransmission(false);
  Wire.requestFrom((int)MPU6050_ADDR, 1);
  if(Wire.available()) {
    uint8_t intStatus = Wire.read();
    return (intStatus & 0x40); // Bit 6 = MOT_INT
  }
  return false;
}

/**
 * @brief Reads 3-axis accelerometer, gyroscope, and die temperature from MPU6050 into `gMpu`.
 *
 * On monitor role, briefly exits Cycle Mode for 2 ms so fresh 3D gravity and temperature
 * registers are sampled.
 */
void mpu6050Poll() {
  if(!gMpu.enabled) return;
  gMpu.lastPoll = millis();

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR
  // If sleeping in Cycle Mode, wake briefly for 2 ms to capture fresh 3D gravity + temperature.
  mpu6050WriteReg(0x6B, 0x00);
  mpu6050WriteReg(0x6C, 0x07);
  delay(2);
#endif

  Wire.beginTransmission(MPU6050_ADDR);
  Wire.write(0x3B); 
  if(Wire.endTransmission(false) != 0) {
    gMpu.lastReadOk = false;
    gMpu.lastError = "I2C1 nem valaszol (nincs eszkoz a 0x68 cimen?).";
    return;
  }
  uint8_t n = Wire.requestFrom((int)MPU6050_ADDR, 14);
  if(n < 14) {
    gMpu.lastReadOk = false;
    gMpu.lastError = "Hianyos I2C1 valasz (" + String(n) + "/14 byte).";
    return;
  }

  int16_t ax = (Wire.read() << 8) | Wire.read();
  int16_t ay = (Wire.read() << 8) | Wire.read();
  int16_t az = (Wire.read() << 8) | Wire.read();
  int16_t temp = (Wire.read() << 8) | Wire.read();
  int16_t gx = (Wire.read() << 8) | Wire.read();
  int16_t gy = (Wire.read() << 8) | Wire.read();
  int16_t gz = (Wire.read() << 8) | Wire.read();

  gMpu.accelX = ax / 16384.0f; 
  gMpu.accelY = ay / 16384.0f;
  gMpu.accelZ = az / 16384.0f;
  gMpu.gyroX  = gx / 131.0f;   
  gMpu.gyroY  = gy / 131.0f;
  gMpu.gyroZ  = gz / 131.0f;
  gMpu.tempC  = temp / 340.0f + 36.53f;

  gMpu.lastReadOk = true;
  gMpu.lastGoodRead = millis();
  gMpu.lastError = "";
}

/**
 * @brief Initializes secondary I2C bus (`Wire1`) and sends init commands to AHT20, BMP280, and LTR-390.
 */
void i2c2Init() {
  Wire1.begin(SENS_I2C2_SDA_DEFAULT, SENS_I2C2_SCL_DEFAULT);
  
  // AHT20 init
  Wire1.beginTransmission(AHT20_ADDR);
  Wire1.write(0xBE); Wire1.write(0x08); Wire1.write(0x00);
  Wire1.endTransmission();
  delay(10);

  // BMP280 init
  Wire1.beginTransmission(BMP280_ADDR);
  Wire1.write(0xF4); Wire1.write(0x27); 
  Wire1.endTransmission();
  delay(10);

  // LTR390 init
  Wire1.beginTransmission(LTR390_ADDR);
  Wire1.write(0x00); Wire1.write(0x0A); 
  Wire1.endTransmission();
}

/**
 * @brief Triggers an AHT20 measurement over I2C2 and updates `gAht20` humidity and temperature.
 */
void aht20Poll() {
  if(!gAht20.enabled) return;
  gAht20.lastPoll = millis();

  Wire1.beginTransmission(AHT20_ADDR);
  Wire1.write(0xAC); Wire1.write(0x33); Wire1.write(0x00);
  if(Wire1.endTransmission() != 0) {
    gAht20.lastReadOk = false;
    gAht20.lastError = "AHT20 (0x38) nem válaszol I2C2-n.";
    return;
  }
  delay(80);

  uint8_t n = Wire1.requestFrom((int)AHT20_ADDR, 6);
  if(n < 6) {
    gAht20.lastReadOk = false;
    gAht20.lastError = "Hiányos AHT20 válasz.";
    return;
  }

  uint8_t d[6];
  for(int i = 0; i < 6; i++) d[i] = Wire1.read();
  uint32_t rawHum = ((uint32_t)d[1] << 12) | ((uint32_t)d[2] << 4) | (d[3] >> 4);
  uint32_t rawTemp = (((uint32_t)d[3] & 0x0F) << 16) | ((uint32_t)d[4] << 8) | d[5];

  gAht20.humidityPct = (rawHum / 1048576.0f) * 100.0f;
  gAht20.tempC = (rawTemp / 1048576.0f) * 200.0f - 50.0f;
  gAht20.lastReadOk = true;
  gAht20.lastGoodRead = millis();
  gAht20.lastError = "";
}

/**
 * @brief Reads BMP280 calibration coefficients, triggers pressure/temp conversion, and compensates values.
 */
void bmp280Poll() {
  if(!gBmp280.enabled) return;
  gBmp280.lastPoll = millis();

  // 1. Read 24-byte factory trimming calibration parameters from BMP280 (0x88..0x9F).
  Wire1.beginTransmission(BMP280_ADDR);
  Wire1.write(0x88);
  if(Wire1.endTransmission(false) != 0 || Wire1.requestFrom((int)BMP280_ADDR, 24) < 24) {
    gBmp280.lastReadOk = false;
    gBmp280.lastError = "BMP280 kalibráció olvasási hiba.";
    return;
  }

  uint16_t dig_T1 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_T2 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_T3 = Wire1.read() | (Wire1.read() << 8);

  uint16_t dig_P1 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P2 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P3 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P4 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P5 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P6 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P7 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P8 = Wire1.read() | (Wire1.read() << 8);
  int16_t  dig_P9 = Wire1.read() | (Wire1.read() << 8);

  // 2. Start measurement (Normal mode, temp x1, pressure x1).
  Wire1.beginTransmission(BMP280_ADDR);
  Wire1.write(0xF4); Wire1.write(0x27); 
  if(Wire1.endTransmission() != 0) {
    gBmp280.lastReadOk = false;
    gBmp280.lastError = "BMP280 nem válaszol.";
    return;
  }
  delay(20);

  // 3. Read 6 raw ADC bytes from 0xF7 (20-bit pressure + 20-bit temperature).
  Wire1.beginTransmission(BMP280_ADDR);
  Wire1.write(0xF7); 
  if(Wire1.endTransmission(false) != 0 || Wire1.requestFrom((int)BMP280_ADDR, 6) < 6) {
    gBmp280.lastReadOk = false;
    gBmp280.lastError = "BMP280 adatolvasási hiba.";
    return;
  }

  uint32_t adc_p = ((uint32_t)Wire1.read() << 12) | ((uint32_t)Wire1.read() << 4) | (Wire1.read() >> 4);
  int32_t  adc_t = ((int32_t)Wire1.read() << 12) | ((int32_t)Wire1.read() << 4) | (Wire1.read() >> 4);

  // 4. Bosch datasheet fixed-point temperature compensation formula.
  int32_t var1 = ((((adc_t >> 3) - ((int32_t)dig_T1 << 1))) * ((int32_t)dig_T2)) >> 11;
  int32_t var2 = (((((adc_t >> 4) - ((int32_t)dig_T1)) * ((adc_t >> 4) - ((int32_t)dig_T1))) >> 12) * ((int32_t)dig_T3)) >> 14;
  int32_t t_fine = var1 + var2;
  float tempC = (t_fine * 5 + 128) >> 8;
  gBmp280.tempC = tempC / 100.0f;

  // 5. Bosch datasheet 64-bit integer pressure compensation formula.
  int64_t p_var1, p_var2, p;
  p_var1 = ((int64_t)t_fine) - 128000;
  p_var2 = p_var1 * p_var1 * (int64_t)dig_P6;
  p_var2 = p_var2 + ((p_var1 * (int64_t)dig_P5) << 17);
  p_var2 = p_var2 + (((int64_t)dig_P4) << 35);
  p_var1 = ((p_var1 * p_var1 * (int64_t)dig_P3) >> 8) + ((p_var1 * (int64_t)dig_P2) << 12);
  p_var1 = (((int64_t)1 << 47) + p_var1) * ((int64_t)dig_P1) >> 33;
  
  if (p_var1 == 0) {
    gBmp280.pressureHpa = 0; // Guard against division by zero.
  } else {
    p = 1048576 - adc_p;
    p = (((p << 31) - p_var2) * 3125) / p_var1;
    p_var1 = (((int64_t)dig_P9) * (p >> 13) * (p >> 13)) >> 25;
    p_var2 = (((int64_t)dig_P8) * p) >> 19;
    p = ((p + p_var1 + p_var2) >> 8) + (((int64_t)dig_P7) << 4);
    gBmp280.pressureHpa = ((float)p / 256.0f) / 100.0f;
  }

  gBmp280.lastReadOk = true;
  gBmp280.lastGoodRead = millis();
  gBmp280.lastError = "";
}

/**
 * @brief Reads ambient light (ALS -> lux) and UV index sequentially from LTR-390 over I2C2.
 */
void ltr390Poll() {
  if(!gLtr.enabled) return;
  gLtr.lastPoll = millis();

  Wire1.beginTransmission(LTR390_ADDR);
  Wire1.write(0x00);
  Wire1.write(0x02);
  if(Wire1.endTransmission() != 0) {
    gLtr.lastReadOk = false;
    gLtr.lastError = "I2C2 nem valaszol (LTR-390 hiba).";
    return;
  }
  delay(100);

  Wire1.beginTransmission(LTR390_ADDR);
  Wire1.write(0x0D);
  Wire1.endTransmission();
  if(Wire1.requestFrom((int)LTR390_ADDR, 3) >= 3) {
    uint32_t b0 = Wire1.read(), b1 = Wire1.read(), b2 = Wire1.read();
    uint32_t alsRaw = (b2 << 16) | (b1 << 8) | b0;
    gLtr.lux = (0.6f * alsRaw) / 3.0f; 
  }

  Wire1.beginTransmission(LTR390_ADDR);
  Wire1.write(0x00);
  Wire1.write(0x0A);
  Wire1.endTransmission();
  delay(100);

  Wire1.beginTransmission(LTR390_ADDR);
  Wire1.write(0x10);
  Wire1.endTransmission();
  if(Wire1.requestFrom((int)LTR390_ADDR, 3) >= 3) {
    uint32_t uv0 = Wire1.read(), uv1 = Wire1.read(), uv2 = Wire1.read();
    gLtr.uvRaw = (uv2 << 16) | (uv1 << 8) | uv0;
    gLtr.uvIndex = gLtr.uvRaw / 2300.0f;
  }

  gLtr.lastReadOk = true;
  gLtr.lastGoodRead = millis();
  gLtr.lastError = "";
}

// ─── Battery Temperature ADC Sensor (Server IO21) ────────────

/**
 * @brief Updates linear gain/offset calibration for the battery temperature ADC channel.
 *
 * @param gain Scale factor multiplied against raw 12-bit ADC counts.
 * @param offset Additive temperature offset in degrees Celsius.
 * @param saveToEeprom When true, persists calibration immediately to EEPROM.
 */
void setBatTempCalibration(float gain, float offset, bool saveToEeprom) {
  gBatTemp.gain = gain;
  gBatTemp.offset = offset;
  if(saveToEeprom) {
    EEPROM.write(ADDR_BAT_TEMP_FLAG, MAGIC_BYTE);
    EEPROM.put(ADDR_BAT_TEMP_GAIN, gain);
    EEPROM.put(ADDR_BAT_TEMP_OFFSET, offset);
    EEPROM.commit();
  }
}

/**
 * @brief Returns the active gain and offset calibration constants for battery temperature.
 */
void getBatTempCalibration(float& outGain, float& outOffset) {
  outGain = gBatTemp.gain;
  outOffset = gBatTemp.offset;
}

/**
 * @brief Reads and averages 10 ADC samples from `PIN_BAT_TEMP_ADC` into `gBatTemp`.
 *
 * Guards against pin conflicts with I2C1 SDA/SCL or non-ADC pins before sampling.
 *
 * @return Calibrated temperature in degrees Celsius (or 0.0f on pin error/unsupported role).
 */
float readBatteryTemperature() {
#if defined(PIN_BAT_TEMP_ADC)
  if (PIN_BAT_TEMP_ADC == SENS_I2C1_SDA_DEFAULT ||
      PIN_BAT_TEMP_ADC == SENS_I2C1_SCL_DEFAULT ||
      digitalPinToAnalogChannel(PIN_BAT_TEMP_ADC) < 0) {
    gBatTemp.enabled = false;
    gBatTemp.lastReadOk = false;
    gBatTemp.lastError = "PIN_BAT_TEMP_ADC ütközik az I2C lábbal vagy nem ADC láb";
    return 0.0f;
  }
  // Average 10 consecutive samples to suppress analog front-end noise.
  uint32_t sum = 0;
  const int samples = 10;
  for (int i = 0; i < samples; i++) {
    sum += analogRead(PIN_BAT_TEMP_ADC);
    delayMicroseconds(50);
  }
  gBatTemp.rawAdc = (int)(sum / samples);
  gBatTemp.voltageMv = ((float)gBatTemp.rawAdc / 4095.0f) * 3300.0f;

  // Apply linear calibration: T (°C) = (raw_adc * gain) + offset.
  gBatTemp.tempC = ((float)gBatTemp.rawAdc * gBatTemp.gain) + gBatTemp.offset;

  gBatTemp.lastReadOk = true;
  gBatTemp.lastGoodRead = millis();
  gBatTemp.lastPoll = millis();
  gBatTemp.lastError = "";
  return gBatTemp.tempC;
#else
  gBatTemp.lastReadOk = false;
  gBatTemp.lastError = "PIN_BAT_TEMP_ADC nincs definiálva a jelenlegi szerepkörben";
  return 0.0f;
#endif
}

/**
 * @brief Wrapper polling battery temperature into `gBatTemp`.
 */
void batTempPoll() {
  readBatteryTemperature();
}

/**
 * @brief Applies `gSensEnableMask` to hardware buses (RS-485, I2C1, I2C2, ADC) and sensor flags.
 */
void sensorsApplyEnabled() {
#if defined(PIN_BAT_TEMP_ADC)
  if (PIN_BAT_TEMP_ADC != SENS_I2C1_SDA_DEFAULT &&
      PIN_BAT_TEMP_ADC != SENS_I2C1_SCL_DEFAULT &&
      digitalPinToAnalogChannel(PIN_BAT_TEMP_ADC) >= 0) {
    pinMode(PIN_BAT_TEMP_ADC, INPUT);
  } else {
    gBatTemp.enabled = false;
  }
#endif
  bool anyRs485 = sensEnabled(SENS_BIT_WINDSPEED) || sensEnabled(SENS_BIT_WINDDIR) ||
                  sensEnabled(SENS_BIT_SHT) || (sensEnabled(SENS_BIT_RAIN) && gRain.isModbus);
  if(anyRs485 && !gRs485Initialized) rs485Init();
  if(sensEnabled(SENS_BIT_MPU6050) && !gI2c1Initialized) { mpu6050Init(); gI2c1Initialized = true; }
  if((sensEnabled(SENS_BIT_AHT20) || sensEnabled(SENS_BIT_BMP280) || sensEnabled(SENS_BIT_LTR390)) && !gI2c2Initialized) {
    i2c2Init(); gI2c2Initialized = true;
  }
  gWindSpeed.enabled = sensEnabled(SENS_BIT_WINDSPEED);
  gWindDir.enabled   = sensEnabled(SENS_BIT_WINDDIR);
  gSht.enabled     = sensEnabled(SENS_BIT_SHT);
  gRain.enabled    = sensEnabled(SENS_BIT_RAIN);
  gMpu.enabled     = sensEnabled(SENS_BIT_MPU6050);
  gAht20.enabled   = sensEnabled(SENS_BIT_AHT20);
  gBmp280.enabled  = sensEnabled(SENS_BIT_BMP280);
  gLtr.enabled     = sensEnabled(SENS_BIT_LTR390);
}

/**
 * @brief Executes an on-demand diagnostic read for a named sensor and stores results globally.
 *
 * @param which Sensor identifier ("sj57", "windspeed", "winddir", "sht", "rain", "mpu",
 *              "aht20", "bmp280", "ltr", "bat_temp"/"batt_temp").
 */
void sensTestRun(const String& which) {
  gLastSensTestResult = "";
  gLastSensTestOk = false;
  gLastSensTestRaw = "";

  if(!gRs485Initialized) rs485Init();

  if(which == "sj57") {
    uint8_t addr = gWindSpeed.modbusAddr > 0 ? gWindSpeed.modbusAddr : SJ57_SLAVE_ID_DEFAULT;
    uint16_t regs[SJ57_REG_COUNT] = {0}; String err, raw;
    bool ok = modbusReadHoldingRegisters(addr, SJ57_REG_START, SJ57_REG_COUNT, regs, raw, err);
    gLastSensTestRaw = raw;
    if(ok) {
      gLastSensTestOk = true;
      float ws = constrain(regs[SJ57_IDX_WIND_SPEED] * 0.1f, 0.0f, 30.0f);
      float wd = regs[SJ57_IDX_WIND_DIR] * 1.0f;
      float rn = regs[SJ57_IDX_RAIN] * 0.1f;
      float hm = regs[SJ57_IDX_HUMIDITY] * 0.1f;
      float tp = static_cast<int16_t>(regs[SJ57_IDX_TEMP]) * 0.1f;
      gLastSensTestResult = "OK (SJ57 ID " + String(addr) + "): Szel " + String(ws, 1) + " m/s, Irany " +
                            String(wd, 0) + ", Eso " + String(rn, 1) + " mm, Hom " + String(tp, 1) +
                            " °C, Para " + String(hm, 1) + " %";
    } else {
      gLastSensTestResult = err;
    }
  }
  else if(which == "windspeed") {
    uint16_t vals[1]; String err, raw;
    bool ok = modbusReadHoldingRegisters(gWindSpeed.modbusAddr, 0x0000, 1, vals, raw, err);
    gLastSensTestRaw = raw;
    if(ok) { gLastSensTestOk = true; gLastSensTestResult = "OK: " + String(vals[0]/10.0f,1) + " m/s (cim " + String(gWindSpeed.modbusAddr) + ")"; }
    else   { gLastSensTestResult = err; }
  }
  else if(which == "winddir") {
    uint16_t reg = (gWindDir.modbusAddr == gWindSpeed.modbusAddr) ? SJ57_IDX_WIND_DIR : 0x0000;
    uint16_t vals[1]; String err, raw;
    bool ok = modbusReadHoldingRegisters(gWindDir.modbusAddr, reg, 1, vals, raw, err);
    gLastSensTestRaw = raw;
    float deg = (reg == SJ57_IDX_WIND_DIR) ? static_cast<float>(vals[0]) : (vals[0] / 10.0f);
    if(ok) { gLastSensTestOk = true; gLastSensTestResult = "OK: " + String(deg, 0) + " fok (cim " + String(gWindDir.modbusAddr) + ")"; }
    else   { gLastSensTestResult = err; }
  }
  else if(which == "sht") {
    uint16_t reg = (gSht.modbusAddr == gWindSpeed.modbusAddr) ? SJ57_IDX_HUMIDITY : 0x0000;
    uint16_t vals[2]; String err, raw;
    bool ok = modbusReadHoldingRegisters(gSht.modbusAddr, reg, 2, vals, raw, err);
    gLastSensTestRaw = raw;
    if(ok) { gLastSensTestOk = true; gLastSensTestResult = "OK: " + String(static_cast<int16_t>(vals[1])/10.0f,1) + " °C, " + String(vals[0]/10.0f,1) + "% RH (cím " + String(gSht.modbusAddr) + ")"; }
    else   { gLastSensTestResult = err; }
  }
  else if(which == "rain") {
    if(gRain.isModbus) {
      uint16_t reg = (gRain.modbusAddr == gWindSpeed.modbusAddr) ? SJ57_IDX_RAIN : 0x0000;
      uint16_t vals[1]; String err, raw;
      bool ok = modbusReadHoldingRegisters(gRain.modbusAddr, reg, 1, vals, raw, err);
      gLastSensTestRaw = raw;
      if(ok) { gLastSensTestOk = true; gLastSensTestResult = "OK: " + String(vals[0] * 0.1f, 1) + " mm [nyers: " + String(vals[0]) + "] (cim " + String(gRain.modbusAddr) + ")"; }
      else   { gLastSensTestResult = err; }
    } else {
      int raw = analogRead(SENS_RAIN_PIN_DEFAULT);
      gLastSensTestOk = true;
      gLastSensTestResult = "OK: analog nyers ertek " + String(raw) + " (GPIO" + String(SENS_RAIN_PIN_DEFAULT) + ")";
    }
  }
  else if(which == "mpu") {
    if(!gI2c1Initialized) { mpu6050Init(); gI2c1Initialized = true; }
    mpu6050Poll();
    gLastSensTestOk = gMpu.lastReadOk;
    gLastSensTestResult = gMpu.lastReadOk ? "OK (I2C1)" : gMpu.lastError;
  }
  else if(which == "aht20") {
    if(!gI2c2Initialized) { i2c2Init(); gI2c2Initialized = true; }
    aht20Poll();
    gLastSensTestOk = gAht20.lastReadOk;
    gLastSensTestResult = gAht20.lastReadOk ? "OK (I2C2)" : gAht20.lastError;
  }
  else if(which == "bmp280") {
    if(!gI2c2Initialized) { i2c2Init(); gI2c2Initialized = true; }
    bmp280Poll();
    gLastSensTestOk = gBmp280.lastReadOk;
    gLastSensTestResult = gBmp280.lastReadOk ? "OK (I2C2)" : gBmp280.lastError;
  }
  else if(which == "ltr") {
    if(!gI2c2Initialized) { i2c2Init(); gI2c2Initialized = true; }
    ltr390Poll();
    gLastSensTestOk = gLtr.lastReadOk;
    gLastSensTestResult = gLtr.lastReadOk ? "OK (I2C2)" : gLtr.lastError;
  }
  else if(which == "bat_temp" || which == "batt_temp") {
    readBatteryTemperature();
    gLastSensTestOk = gBatTemp.lastReadOk;
    gLastSensTestRaw = "ADC: " + String(gBatTemp.rawAdc) + " (" + String(gBatTemp.voltageMv, 1) + " mV)";
    gLastSensTestResult = gBatTemp.lastReadOk 
      ? ("OK: " + String(gBatTemp.tempC, 2) + " °C [Gain: " + String(gBatTemp.gain, 5) + ", Offset: " + String(gBatTemp.offset, 2) + "]")
      : gBatTemp.lastError;
  }
  else {
    gLastSensTestResult = "Ismeretlen szenzor: " + which;
  }
}

/**
 * @brief Non-blocking round-robin sensor scheduler invoked from the main loop.
 *
 * Refreshes battery temperature every 5 s and polls one enabled bus/sensor per
 * `SENS_POLL_INTERVAL_MS` tick (coalescing shared-address SJ57 RS-485 sensors into
 * one atomic block read).
 */
void sensorsLoop() {
  // Periodically refresh battery temperature every 5 seconds if enabled.
  if(gBatTemp.enabled && (millis() - gBatTemp.lastPoll >= 5000)) {
    readBatteryTemperature();
  }

  if(millis() - gLastSensorPoll < SENS_POLL_INTERVAL_MS) return;
  gLastSensorPoll = millis();

  // When RS-485 sensors share a unified SJ57 slave ID, read all 6 registers atomically in one transaction.
  const bool anyRs485Enabled = gWindSpeed.enabled || gWindDir.enabled || gSht.enabled || (gRain.enabled && gRain.isModbus);
  const bool unifiedSj57 = anyRs485Enabled &&
      (gWindSpeed.modbusAddr == gWindDir.modbusAddr) &&
      (gWindSpeed.modbusAddr == gSht.modbusAddr);

  for(uint8_t tries = 0; tries < 8; tries++) {
    uint8_t step = gSensorPollStep;
    gSensorPollStep = (gSensorPollStep + 1) % 8;

    if(unifiedSj57 && step <= 3) {
      gSensorPollStep = 4;
      pollSj57SensorBlock(gWindSpeed.modbusAddr);
      if(gRain.enabled && !gRain.isModbus) rainSensorPoll();
      return;
    }

    if(step == 0 && gWindSpeed.enabled) { windSpeedPoll(); return; }
    if(step == 1 && gWindDir.enabled)   { windDirPoll(); return; }
    if(step == 2 && gSht.enabled)       { shtSensorPoll(); return; }
    if(step == 3 && gRain.enabled)      { rainSensorPoll(); return; }
    if(step == 4 && gMpu.enabled)       { mpu6050Poll(); return; }
    if(step == 5 && gAht20.enabled)     { aht20Poll(); return; }
    if(step == 6 && gBmp280.enabled)    { bmp280Poll(); return; }
    if(step == 7 && gLtr.enabled)       { ltr390Poll(); return; }
  }
}

/**
 * @brief Scans both I2C1 (MPU6050) and I2C2 (environmental sensors) and returns a summary report.
 */
String performI2cScan() {
  String out = "";
  
  auto scanBus = [](TwoWire& w, const String& name, uint8_t sda, uint8_t scl, bool& initFlag) -> String {
    if(!initFlag) {
      w.begin(sda, scl);
      initFlag = true;
    }
    String res = "--- " + name + " (SDA: " + String(sda) + ", SCL: " + String(scl) + ") ---\n";
    int count = 0;
    for (byte i = 1; i < 127; i++) {
      w.beginTransmission(i);
      if (w.endTransmission() == 0) {
        res += "Eszköz található címen: 0x";
        if (i < 16) res += "0";
        res += String(i, HEX) + "\n";
        count++;
      }
    }
    if (count == 0) res += "Nincs I2C eszkoz a buszon.\n";
    return res + "\n";
  };

  out += scanBus(Wire, "I2C1 (MPU6050)", SENS_I2C1_SDA_DEFAULT, SENS_I2C1_SCL_DEFAULT, gI2c1Initialized);
  out += scanBus(Wire1, "I2C2 (Külső szenzorok)", SENS_I2C2_SDA_DEFAULT, SENS_I2C2_SCL_DEFAULT, gI2c2Initialized);
  
  return out;
}

/**
 * @brief Enters a 10-second knock-pattern learning window to record a new `gTargetKnockCount`.
 */
void startKnockLearning() {
  gIsLearning = true;
  gLearningStartTime = millis();
  gKnockCount = 0;
  gSecretKnockUnlocked = false;
}

/**
 * @brief Polls MPU6050 motion interrupts every 50 ms to learn or match secret-knock sequences.
 *
 * Debounces consecutive impacts by 300 ms and evaluates the knock count after a 7-second
 * recognition window (or updates `gTargetKnockCount` after a 10-second learning window).
 */
void knockLoop() {
  if (!gMpu.enabled && !gIsLearning) return;

  // Poll hardware motion latch at most once every 50 ms.
  if (millis() - gLastKnockPoll < 50) return;
  gLastKnockPoll = millis();

  bool knocked = isKnockDetected(); 

  if (gIsLearning) {
    // === LEARNING MODE ===
    if (millis() - gLearningStartTime > 10000) { 
      // 10 s learning window elapsed: save non-zero knock count as new target pattern.
      gIsLearning = false;
      if (gKnockCount > 0) {
        gTargetKnockCount = gKnockCount;
      }
      gKnockCount = 0; 
    } 
    else if (knocked && (millis() - gLastKnockTime > 300)) { 
      gKnockCount++;
      gLastKnockTime = millis();
    }
  } 
  else {
    // === NORMAL RECOGNITION MODE ===
    if (gKnockCount > 0) {
      if (millis() - gKnockWindowStart > 7000) { 
        // 7 s window ended: require an exact match against the target knock count.
        if (gKnockCount == gTargetKnockCount) { 
          gSecretKnockUnlocked = true;
        }
        gKnockCount = 0; // Reset window state.
      } 
      else if (knocked && (millis() - gLastKnockTime > 300)) { 
        gKnockCount++;
        gLastKnockTime = millis();
      }
    } 
    else {
      // Wait for initial knock to start the 7 s recognition window.
      if (knocked) {
        gKnockCount = 1;
        gKnockWindowStart = millis();
        gLastKnockTime = millis();
      }
    }
  }
}

/**
 * @brief Returns true if the secret-knock sequence has been matched and not yet cleared.
 */
bool isSecretKnockUnlocked() {
  return gSecretKnockUnlocked;
}

/**
 * @brief Resets the secret-knock unlock flag after handling.
 */
void clearSecretKnock() {
  gSecretKnockUnlocked = false;
}