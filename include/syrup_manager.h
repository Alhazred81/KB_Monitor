#pragma once
#include <Arduino.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include "config.h"
#include "ultrasonic_feeder.h"

// ─── SZIRUP ÁLLAPOTOK (ZÖLD - SÁRGA - NARANCS - PIROS - VILLOGÓ PIROS) ───────
enum SyrupState : uint8_t {
    SYRUP_GREEN = 0,         // Normál / Elégséges szint (>50%), rendszer OK
    SYRUP_YELLOW = 1,        // Figyelmeztetés (20-50%), szint csökken
    SYRUP_ORANGE = 2,        // Alacsony (<20%) / Utántöltésre vár / SZTOJ várakozó
    SYRUP_RED = 3,           // Üres (0-5%) / Normál leállítás
    SYRUP_BLINKING_RED = 4   // VÉSZLEÁLLÍTÁS: Szintemelkedési timeout! Szivattyú TILTVA!
};

#define MAX_SYRUP_ENTRIES 10
#define SYRUP_SZTOJ_DURATION_SEC 300 // 5 perc kötelező várakozás ütközés esetén
#define SYRUP_REFILL_TIMEOUT_SEC  60 // 60 mp timeout szintemelkedés elmaradása esetén
#define SYRUP_MAX_REFILL_SEC     300 // Abszolút max 5 perc töltési idő (végtelen szivattyúzás ellen)
#define SYRUP_MIN_RISE_MM          4 // Legalább 4 mm szintemelkedés szükséges a timeout alatt

struct SyrupPairingEntry {
    char monitorId[24];      // Kaptár / Monitor azonosító (pl. 17 char MAC "AA:BB:CC:DD:EE:01")
    char tankId[24];         // Párosított sziruptartály (pl. "ABC")
    SyrupState state;        // Aktuális állapot
    bool isAutoPaired;       // Automatikusan összerendelt-e a szerver által
    bool isRefilling;        // Éppen folyamatban van-e a szivattyúzás
    bool isValveOpen;        // Nyitva van-e a kaptár szirupszelepe
    uint32_t refillStartTime; // Szivattyúzás kezdetének időbélyege (millis)
    uint32_t lastRiseCheckTime; // Utolsó gördülő szintemelkedés-ellenőrzés ideje (millis)
    uint16_t initialDistanceMm; // Kezdeti távolság mm-ben (szintfigyeléshez)
    uint16_t lastRiseDistanceMm; // Utolsó gördülő ellenőrzésnél mért távolság mm-ben
    uint16_t currentDistanceMm; // Legutóbb mért távolság mm-ben
    uint32_t sztojUntilTime; // Időbélyeg (millis), ameddig SZTOJ-ban van
    bool isSztojActive;      // millis() átfordulás-biztos SZTOJ jelző
    bool isPumpInterlocked;  // Villogó piros retesz (szivattyúindítás tiltása)
    char errorMessage[48];   // Hiba oka (pl. "Szintemelkedési timeout")
};

// ─── FÜGGVÉNYEK ─────────────────────────────────────────────────────────────
void syrupManagerInit();
void syrupManagerLoop();

// Adagoló monitor utántöltési kérelme (auto-párosítás és ütközéskezelés)
bool syrupRequestRefill(const char* monitorId, const char* preferredTankId = nullptr);

// Szint jelentése a monitortól (távolság mm-ben)
void syrupReportFeederLevel(const char* monitorId, uint16_t distanceMm);

// Szelep állapotának jelentése a monitortól (nyitva / zárva)
void syrupReportValveState(const char* monitorId, bool isOpen);

// Szivattyú futásának jelentése; ha nincs egyetlen nyitott szelep sem, azonnali vészleállás + P4 riasztás
void syrupReportPumpRunningState(const char* tankId, bool isRunning);

// Van-e legalább egy nyitott szelep az adott tartályhoz?
bool syrupHasAnyOpenValveForTank(const char* tankId);

// Vészleállítás nyitott szelep hiánya miatt (SYRUP_BLINKING_RED + NtfyPriority::High)
bool syrupEmergencyStopPumpNoValve(const char* tankId, const char* reason = nullptr);

// Szivattyúzás leállítása (kézi vagy automatikus)
void syrupStopRefill(const char* monitorId, bool emergencyTimeout = false, const char* reason = nullptr);

// Vészleállítás / Villogó piros retesz feloldása a gazda által
bool syrupResetInterlock(const char* tankOrMonitorId);

// Lekérdező függvények
SyrupState syrupGetMonitorState(const char* monitorId);
SyrupState syrupGetTankState(const char* tankId);
bool syrupIsPumpAllowed(const char* tankId);
const char* syrupGetPairedTank(const char* monitorId);
bool syrupIsMonitorInSztoj(const char* monitorId, uint32_t* remainingSec = nullptr);

// JSON formátumú állapot a webes felülethez / REST API-hoz
String syrupGetStatusJson();
