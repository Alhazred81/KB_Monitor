#include "sensor_ring_buffer.h"
#include <LittleFS.h>
#include <ArduinoJson.h>

static const char* FILE_SENSOR_RING = "/sensor_ring.bin";
static constexpr uint32_t RING_MAGIC = 0x4B424C47UL; // "KBLG"
static constexpr uint16_t RING_VERSION = 1;

#pragma pack(push, 1)
struct SensorRingHeader {
    uint32_t magic;
    uint16_t version;
    uint16_t reserved;
    uint32_t capacity;
    uint32_t head;   // Következő írási index (0..capacity-1)
    uint32_t count;  // Flashben tárolt érvényes rekordok száma (0..capacity)
};
#pragma pack(pop)

// RTC RAM átmeneti puffer: deep sleep ciklusok között megmarad nulla flash kopással
RTC_DATA_ATTR static SensorLogRecord s_rtcBuf[SENSOR_RING_RTC_CAPACITY];
RTC_DATA_ATTR static uint16_t s_rtcCount = 0;

static bool ensureLittleFsReady() {
    static bool mounted = false;
    if (mounted) return true;
    mounted = LittleFS.begin(true);
    return mounted;
}

static bool readHeader(File& f, SensorRingHeader& hdr) {
    if (!f || f.size() < sizeof(SensorRingHeader)) return false;
    f.seek(0, SeekSet);
    if (f.read(reinterpret_cast<uint8_t*>(&hdr), sizeof(hdr)) != sizeof(hdr)) {
        return false;
    }
    return (hdr.magic == RING_MAGIC &&
            hdr.version == RING_VERSION &&
            hdr.capacity == SENSOR_RING_FLASH_CAPACITY &&
            hdr.head < hdr.capacity &&
            hdr.count <= hdr.capacity);
}

static bool writeHeader(File& f, const SensorRingHeader& hdr) {
    if (!f) return false;
    f.seek(0, SeekSet);
    return f.write(reinterpret_cast<const uint8_t*>(&hdr), sizeof(hdr)) == sizeof(hdr);
}

static SensorRingHeader defaultHeader() {
    SensorRingHeader hdr{};
    hdr.magic = RING_MAGIC;
    hdr.version = RING_VERSION;
    hdr.reserved = 0;
    hdr.capacity = SENSOR_RING_FLASH_CAPACITY;
    hdr.head = 0;
    hdr.count = 0;
    return hdr;
}

void sensorRingInit() {
    if (s_rtcCount > SENSOR_RING_RTC_CAPACITY) {
        s_rtcCount = 0;
    }
    if (!ensureLittleFsReady()) return;

    if (!LittleFS.exists(FILE_SENSOR_RING)) {
        File f = LittleFS.open(FILE_SENSOR_RING, FILE_WRITE);
        if (f) {
            SensorRingHeader hdr = defaultHeader();
            writeHeader(f, hdr);
            f.close();
        }
    }
}

bool sensorRingFlushToFlash() {
    if (s_rtcCount == 0) return true;
    if (!ensureLittleFsReady()) return false;

    File f = LittleFS.open(FILE_SENSOR_RING, LittleFS.exists(FILE_SENSOR_RING) ? "r+" : "w+");
    if (!f) return false;

    SensorRingHeader hdr;
    if (!readHeader(f, hdr)) {
        hdr = defaultHeader();
    }

    for (uint16_t i = 0; i < s_rtcCount; i++) {
        const size_t pos = sizeof(SensorRingHeader) + static_cast<size_t>(hdr.head) * sizeof(SensorLogRecord);
        if (!f.seek(pos, SeekSet) ||
            f.write(reinterpret_cast<const uint8_t*>(&s_rtcBuf[i]), sizeof(SensorLogRecord)) != sizeof(SensorLogRecord)) {
            f.close();
            return false;
        }
        hdr.head = (hdr.head + 1) % hdr.capacity;
        if (hdr.count < hdr.capacity) {
            hdr.count++;
        }
    }

    const bool ok = writeHeader(f, hdr);
    f.close();
    if (ok) {
        s_rtcCount = 0;
    }
    return ok;
}

void sensorRingPush(
    float tempC,
    float humidityPct,
    float weightKg,
    float zcrHz,
    uint16_t batteryMv,
    uint32_t epochSec,
    uint8_t flags
) {
    SensorLogRecord rec{};
    rec.timestampSec = (epochSec > 0) ? epochSec : (millis() / 1000UL);
    const float clampedTemp = constrain(tempC, -40.0f, 85.0f);
    rec.tempDeciC = static_cast<int16_t>(roundf(clampedTemp * 10.0f));
    rec.humidityPct = static_cast<uint8_t>(constrain(roundf(humidityPct), 0.0f, 100.0f));
    rec.weightDeciKg = static_cast<uint16_t>(constrain(roundf(weightKg * 10.0f), 0.0f, 6500.0f));
    rec.zcrHz = static_cast<uint16_t>(constrain(roundf(zcrHz), 0.0f, 65535.0f));
    rec.batteryMv = batteryMv;
    rec.flags = flags;
    if (epochSec > 1700000000UL) {
        rec.flags |= 0x01; // érvényes szinkronizált időbélyeg
    }

    if (s_rtcCount >= SENSOR_RING_RTC_CAPACITY) {
        if (!sensorRingFlushToFlash()) {
            // Ha a flash írás nem sikerült, a legrégebbi RTC elemet dobjuk, ne az új mérést
            memmove(&s_rtcBuf[0], &s_rtcBuf[1], sizeof(SensorLogRecord) * (SENSOR_RING_RTC_CAPACITY - 1));
            s_rtcCount = SENSOR_RING_RTC_CAPACITY - 1;
        }
    }
    if (s_rtcCount < SENSOR_RING_RTC_CAPACITY) {
        s_rtcBuf[s_rtcCount++] = rec;
    }
}

static uint32_t readFlashCount() {
    if (!ensureLittleFsReady() || !LittleFS.exists(FILE_SENSOR_RING)) return 0;
    File f = LittleFS.open(FILE_SENSOR_RING, FILE_READ);
    if (!f) return 0;
    SensorRingHeader hdr;
    const bool valid = readHeader(f, hdr);
    f.close();
    return valid ? hdr.count : 0;
}

uint32_t sensorRingCount() {
    return readFlashCount() + s_rtcCount;
}

bool sensorRingReadRecent(uint32_t offsetFromOldest, SensorLogRecord& out) {
    uint32_t flashCount = 0;
    if (ensureLittleFsReady() && LittleFS.exists(FILE_SENSOR_RING)) {
        File f = LittleFS.open(FILE_SENSOR_RING, FILE_READ);
        if (f) {
            SensorRingHeader hdr;
            if (readHeader(f, hdr)) {
                flashCount = hdr.count;
                if (offsetFromOldest < hdr.count) {
                    const uint32_t oldest = (hdr.count == hdr.capacity) ? hdr.head : 0;
                    const uint32_t idx = (oldest + offsetFromOldest) % hdr.capacity;
                    const size_t pos = sizeof(SensorRingHeader) + static_cast<size_t>(idx) * sizeof(SensorLogRecord);
                    f.seek(pos, SeekSet);
                    const bool ok = f.read(reinterpret_cast<uint8_t*>(&out), sizeof(SensorLogRecord)) == sizeof(SensorLogRecord);
                    f.close();
                    return ok;
                }
            }
            f.close();
        }
    }

    const uint32_t rtcIdx = offsetFromOldest - flashCount;
    if (rtcIdx < s_rtcCount) {
        out = s_rtcBuf[rtcIdx];
        return true;
    }
    return false;
}

String sensorRingExportJsonChunk(uint32_t offsetFromOldest, uint16_t maxRecords) {
    if (maxRecords == 0) maxRecords = 24;
    if (maxRecords > 64) maxRecords = 64;

    const uint32_t total = sensorRingCount();
    JsonDocument doc;
    doc["total"] = total;
    doc["offset"] = offsetFromOldest;
    JsonArray arr = doc["records"].to<JsonArray>();

    SensorLogRecord rec{};
    uint16_t added = 0;
    for (uint32_t i = offsetFromOldest; i < total && added < maxRecords; i++) {
        if (!sensorRingReadRecent(i, rec)) break;
        JsonObject obj = arr.add<JsonObject>();
        obj["ts"] = rec.timestampSec;
        obj["t"] = rec.tempDeciC / 10.0f;
        obj["h"] = rec.humidityPct;
        obj["w"] = rec.weightDeciKg / 10.0f;
        obj["z"] = rec.zcrHz;
        obj["b"] = rec.batteryMv;
        obj["f"] = rec.flags;
        added++;
    }

    String out;
    serializeJson(doc, out);
    return out;
}

bool sensorRingClear() {
    s_rtcCount = 0;
    if (!ensureLittleFsReady()) return false;
    File f = LittleFS.open(FILE_SENSOR_RING, FILE_WRITE);
    if (!f) return false;
    SensorRingHeader hdr = defaultHeader();
    const bool ok = writeHeader(f, hdr);
    f.close();
    return ok;
}
