// server_comm.h

#pragma once
#include <Arduino.h>
#include "config.h"
#include "hive_msg.h"

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR

extern bool serverFound;
extern volatile unsigned long lastSyncTimeMillis;
extern volatile bool timeSynchronized;
extern String currentRadioMode;

void initServerComm();
void scanAndSyncServer();
bool sendTelemetry(
    WakeupReason reason,
    float temp,
    float hum,
    float pres,
    float zcr,
    uint8_t state,
    double bands[8],
    bool isTilted = false,
    float tiltDeg = 0.0f,
    const String& disarmBossTag = "",
    bool stolenRecovered = false
);
void goToDeepSleepSeconds(uint64_t sleepTimeSeconds);
void goToDeepSleep(uint64_t sleepTimeMinutes);

// Teljes Kaptármonitor ébredési és lopásvédelmi (Alvó AirTag) állapotgép
void runMonitorWakeCycle();
bool isStolenAirtagModeActive();

#endif // ROLE_MONITOR
