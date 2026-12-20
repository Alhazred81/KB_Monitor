#pragma once
#include <Arduino.h>

// ─── TÖMÖR 14 BÁJTOS SZENZORREKORD (RTC RAM + LittleFS FIFO körpuffer) ─────
#pragma pack(push, 1)
struct SensorLogRecord {
    uint32_t timestampSec;  // Epoch mp (vagy uptime mp, ha nincs szinkronizált idő)
    int16_t  tempDeciC;     // Hőmérséklet * 10 (°C)
    uint8_t  humidityPct;   // Relatív páratartalom (0..100%)
    uint16_t weightDeciKg;  // Súly * 10 (kg)
    uint16_t zcrHz;         // Akusztikai ZCR (Hz)
    uint16_t batteryMv;     // Akkufeszültség (mV)
    uint8_t  flags;         // bit0: idő szinkronizált, bit1: riasztás aktív
};
#pragma pack(pop)

static_assert(sizeof(SensorLogRecord) == 14, "SensorLogRecord meretnek 14 bajtnak kell lennie");

constexpr uint16_t SENSOR_RING_RTC_CAPACITY   = 24;    // 24 mérés RTC RAM-ban (~336 B, 0 flash kopás)
constexpr uint32_t SENSOR_RING_FLASH_CAPACITY = 7000;  // 7000 mérés LittleFS-ben (~98 KB, ~9 hó óránkénti)

void sensorRingInit();
void sensorRingPush(
    float tempC,
    float humidityPct,
    float weightKg,
    float zcrHz,
    uint16_t batteryMv,
    uint32_t epochSec,
    uint8_t flags = 0
);
bool sensorRingFlushToFlash();
uint32_t sensorRingCount();
bool sensorRingReadRecent(uint32_t offsetFromOldest, SensorLogRecord& out);
String sensorRingExportJsonChunk(uint32_t offsetFromOldest, uint16_t maxRecords);
bool sensorRingClear();
