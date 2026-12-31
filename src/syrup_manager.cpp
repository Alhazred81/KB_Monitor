/**
 * @file syrup_manager.cpp
 * @brief Automated syrup feeder controller, tank auto-pairing, collision avoidance, and safety interlocks.
 *
 * Coordinates syrup refill requests from hive monitor nodes, enforces single-active-refill
 * collision protection via 5-minute SZTOJ holdoffs, monitors ultrasonic level rise to confirm
 * monitor-to-tank pairing, triggers fail-safe blinking-red pump interlocks on dry-run/timeout or
 * closed-valve anomalies, sends Ntfy push alerts, and persists pairing/interlock state in LittleFS.
 */

#include "syrup_manager.h"
#include "NtfyClient.h"
#include "diag_log.h"

extern NtfyClient ntfy;

/// Fixed-size registry of active monitor-to-tank pairings and refill states.
static SyrupPairingEntry s_entries[MAX_SYRUP_ENTRIES];
static int s_entryCount = 0;
static const char* FILE_SYRUP_PAIRS = "/syrup_pairs.json";

/**
 * @brief Looks up an existing pairing entry by `monitorId`, or allocates a new default entry.
 * @return Pointer to the matching or newly initialized entry, or nullptr if invalid/full.
 */
static SyrupPairingEntry* findOrCreateEntry(const char* monitorId) {
    if (!monitorId || strlen(monitorId) == 0) return nullptr;

    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].monitorId, monitorId) == 0) {
            return &s_entries[i];
        }
    }

    if (s_entryCount < MAX_SYRUP_ENTRIES) {
        SyrupPairingEntry* e = &s_entries[s_entryCount++];
        memset(e, 0, sizeof(SyrupPairingEntry));
        strncpy(e->monitorId, monitorId, sizeof(e->monitorId) - 1);
        strncpy(e->tankId, "ABC", sizeof(e->tankId) - 1); // Default primary tank
        e->state = SYRUP_GREEN;
        e->isAutoPaired = false;
        e->isRefilling = false;
        e->isValveOpen = false;
        e->isPumpInterlocked = false;
        return e;
    }

    return nullptr;
}

/**
 * @brief Loads persisted monitor-tank pairings and interlock flags from LittleFS (`/syrup_pairs.json`).
 */
static void loadPairsFromFs() {
    if (!LittleFS.exists(FILE_SYRUP_PAIRS)) return;

    File f = LittleFS.open(FILE_SYRUP_PAIRS, FILE_READ);
    if (!f) return;

    JsonDocument doc;
    DeserializationError err = deserializeJson(doc, f);
    f.close();

    if (!err && doc.is<JsonArray>()) {
        s_entryCount = 0;
        for (JsonObject obj : doc.as<JsonArray>()) {
            if (s_entryCount >= MAX_SYRUP_ENTRIES) break;
            SyrupPairingEntry* e = &s_entries[s_entryCount++];
            memset(e, 0, sizeof(SyrupPairingEntry));
            const char* mId = obj["monitor_id"] | "";
            const char* tId = obj["tank_id"] | "ABC";
            strncpy(e->monitorId, mId, sizeof(e->monitorId) - 1);
            strncpy(e->tankId, tId, sizeof(e->tankId) - 1);
            e->state = (SyrupState)(obj["state"] | (int)SYRUP_GREEN);
            e->isAutoPaired = obj["auto_paired"] | false;
            e->isPumpInterlocked = obj["interlocked"] | false;
        }
    }
}

/**
 * @brief Persists current monitor-tank pairings and interlock flags to LittleFS (`/syrup_pairs.json`).
 */
static void savePairsToFs() {
    File f = LittleFS.open(FILE_SYRUP_PAIRS, FILE_WRITE);
    if (!f) return;

    JsonDocument doc;
    JsonArray arr = doc.to<JsonArray>();

    for (int i = 0; i < s_entryCount; i++) {
        JsonObject obj = arr.add<JsonObject>();
        obj["monitor_id"] = s_entries[i].monitorId;
        obj["tank_id"] = s_entries[i].tankId;
        obj["state"] = (int)s_entries[i].state;
        obj["auto_paired"] = s_entries[i].isAutoPaired;
        obj["interlocked"] = s_entries[i].isPumpInterlocked;
    }

    serializeJson(doc, f);
    f.close();
}

/**
 * @brief Initializes the syrup manager by loading saved pairings and interlock states from Flash.
 */
void syrupManagerInit() {
    loadPairsFromFs();
    diagAdd("[SZIRUP] Szirupadagoló vezérlő és auto-párosító inicializálva.");
}

/**
 * @brief Handles a refill request from a hive monitor, enforcing interlocks and collision protection.
 *
 * Rejects requests if an emergency interlock is active, if the monitor is in a SZTOJ cooldown,
 * or if another monitor is currently refilling (triggering a 5-minute SZTOJ holdoff and Ntfy alert).
 *
 * @param monitorId       Unique identifier (e.g., MAC address) of the requesting monitor.
 * @param preferredTankId Optional tank identifier; preserves existing pairing or defaults to "ABC".
 * @return True if refill started immediately; false if blocked or queued in SZTOJ.
 */
bool syrupRequestRefill(const char* monitorId, const char* preferredTankId) {
    if (!monitorId) return false;

    SyrupPairingEntry* entry = findOrCreateEntry(monitorId);
    if (!entry) {
        diagAdd("[SZIRUP] Hiba: Nem sikerült bejegyzést létrehozni monitorhoz: " + String(monitorId));
        return false;
    }

    uint32_t now = millis();

    // 1. INTERLOCK CHECK: Under blinking-red emergency state, the pump MUST NEVER start.
    if (entry->isPumpInterlocked || entry->state == SYRUP_BLINKING_RED) {
        diagAdd("[SZIRUP BLOKKOLVA] " + String(monitorId) + " szivattyúzás TILTVA! Villogó piros vészretesz aktív.");
        return false;
    }

    // 2. SZTOJ COOLDOWN CHECK: Rollover-safe signed delta check on millis() deadline.
    if (entry->isSztojActive && (int32_t)(entry->sztojUntilTime - now) > 0) {
        uint32_t remSec = (entry->sztojUntilTime - now) / 1000;
        diagAdd("[SZIRUP SZTOJ] " + String(monitorId) + " még várakozóban (" + String(remSec) + " mp van hátra).");
        return false;
    } else if (entry->isSztojActive) {
        entry->isSztojActive = false;
    }

    // 3. COLLISION DETECTION:
    // If another monitor is currently refilling (auto-pairing or dosing in progress):
    for (int i = 0; i < s_entryCount; i++) {
        if (&s_entries[i] != entry && s_entries[i].isRefilling) {
            // Collision detected! Place the requesting monitor into a 5-minute SZTOJ holdoff.
            entry->sztojUntilTime = now + (SYRUP_SZTOJ_DURATION_SEC * 1000UL);
            entry->isSztojActive = true;
            entry->state = SYRUP_ORANGE; // Orange state: waiting for refill / queued
            strncpy(entry->errorMessage, "SZTOJ: Várakozás másik kaptár feltöltésére", sizeof(entry->errorMessage) - 1);
            entry->errorMessage[sizeof(entry->errorMessage) - 1] = '\0';

            diagAdd("[SZIRUP ÜTKÖZÉS] " + String(monitorId) + " kért töltést, de " +
                    String(s_entries[i].monitorId) + " éppen töltődik! SZTOJ küldve (5 perc).");

            // Send Ntfy notification about the collision and queueing.
            String ntfyMsg = "Ütközésvédelem: " + String(monitorId) + " kaptár várakozólistára (SZTOJ 5 perc) került, mert " +
                            String(s_entries[i].monitorId) + " töltése folyamatban van.";
            ntfy.send(ntfyMsg.c_str(), "Szirup SZTOJ Várakozó", NtfyPriority::Default);
            return false;
        }
    }

    // 4. NO COLLISION: Assign target tank (or keep existing pairing / default to "ABC").
    if (preferredTankId && strlen(preferredTankId) > 0) {
        strncpy(entry->tankId, preferredTankId, sizeof(entry->tankId) - 1);
        entry->tankId[sizeof(entry->tankId) - 1] = '\0';
    } else if (strlen(entry->tankId) == 0) {
        strncpy(entry->tankId, "ABC", sizeof(entry->tankId) - 1);
        entry->tankId[sizeof(entry->tankId) - 1] = '\0';
    }

    // 5. START PUMPING AND LEVEL-RISE MONITORING
    entry->isValveOpen = true;
    entry->isRefilling = true;
    entry->refillStartTime = now;
    entry->lastRiseCheckTime = now;
    entry->initialDistanceMm = (entry->currentDistanceMm > 0) ? entry->currentDistanceMm : FEEDER_DEFAULT_EMPTY_MM;
    entry->lastRiseDistanceMm = entry->initialDistanceMm;
    entry->state = SYRUP_ORANGE; // Orange = refill in progress
    entry->sztojUntilTime = 0;
    entry->isSztojActive = false;
    entry->errorMessage[0] = '\0';

    diagAdd("[SZIRUP START] " + String(monitorId) + " utántöltés elindult -> Tartály: " +
            String(entry->tankId) + " | Kezdeti UH táv: " + String(entry->initialDistanceMm) + " mm");

    return true;
}

/**
 * @brief Updates a monitor's latest ultrasonic distance reading and adjusts state or stops refill.
 *
 * Immediately stops active refills when the level reaches `FEEDER_DEFAULT_FULL_MM + 5` mm.
 * Otherwise, maps the remaining fill percentage to GREEN/YELLOW/ORANGE/RED when idle.
 */
void syrupReportFeederLevel(const char* monitorId, uint16_t distanceMm) {
    if (!monitorId) return;
    SyrupPairingEntry* entry = findOrCreateEntry(monitorId);
    if (!entry) return;

    entry->currentDistanceMm = distanceMm;

    // Compute fill percentage from calibrated empty vs full distance thresholds.
    uint16_t emptyMm = FEEDER_DEFAULT_EMPTY_MM;
    uint16_t fullMm = FEEDER_DEFAULT_FULL_MM;
    int pct = 0;
    if (emptyMm > fullMm) {
        if (distanceMm <= fullMm) pct = 100;
        else if (distanceMm >= emptyMm) pct = 0;
        else pct = (int)(((float)(emptyMm - distanceMm) / (float)(emptyMm - fullMm)) * 100.0f);
    }

    // If full threshold is reached during refilling, stop IMMEDIATELY (even within the first 60 s).
    if (entry->isRefilling && distanceMm > 0 && distanceMm <= (fullMm + 5)) {
        syrupStopRefill(monitorId, false);
        return;
    }

    // When neither interlocked, refilling, nor in SZTOJ, update state indicator from fill percentage.
    const bool sztojActive = entry->isSztojActive && ((int32_t)(entry->sztojUntilTime - millis()) > 0);
    if (!entry->isPumpInterlocked && !entry->isRefilling && !sztojActive) {
        entry->isSztojActive = false;
        if (pct >= 50) {
            entry->state = SYRUP_GREEN;
        } else if (pct >= 20) {
            entry->state = SYRUP_YELLOW;
        } else if (pct > 5) {
            entry->state = SYRUP_ORANGE;
        } else {
            entry->state = SYRUP_RED;
        }
    }
}

/**
 * @brief Records a monitor's valve state; triggers emergency pump interlock if all valves close mid-refill.
 */
void syrupReportValveState(const char* monitorId, bool isOpen) {
    if (!monitorId) return;
    SyrupPairingEntry* entry = findOrCreateEntry(monitorId);
    if (!entry) return;
    entry->isValveOpen = isOpen;
    if (!isOpen && entry->isRefilling && !syrupHasAnyOpenValveForTank(entry->tankId)) {
        syrupEmergencyStopPumpNoValve(entry->tankId, "Minden szelep zárva futó szivattyúnál");
    }
}

/**
 * @brief Checks whether at least one monitor associated with `tankId` currently has an open valve.
 */
bool syrupHasAnyOpenValveForTank(const char* tankId) {
    for (int i = 0; i < s_entryCount; i++) {
        const bool sameTank = (!tankId || strlen(tankId) == 0) ||
                              (strcmp(s_entries[i].tankId, tankId) == 0);
        if (sameTank && s_entries[i].isValveOpen) {
            return true;
        }
    }
    return false;
}

/**
 * @brief Immediately halts and interlocks (`SYRUP_BLINKING_RED`) all entries for `tankId` when
 *        the pump runs with no open valve, sends a high-priority Ntfy alert, and persists state.
 */
bool syrupEmergencyStopPumpNoValve(const char* tankId, const char* reason) {
    const char* safeTank = (tankId && strlen(tankId) > 0) ? tankId : "ABC";
    const char* err = (reason && strlen(reason) > 0)
        ? reason
        : "Szivattyu jar, de egyetlen szelep sincs nyitva!";

    bool updatedAny = false;
    for (int i = 0; i < s_entryCount; i++) {
        const bool sameTank = (!tankId || strlen(tankId) == 0) ||
                              (strcmp(s_entries[i].tankId, safeTank) == 0);
        if (sameTank) {
            s_entries[i].isRefilling = false;
            s_entries[i].isPumpInterlocked = true;
            s_entries[i].state = SYRUP_BLINKING_RED;
            strncpy(s_entries[i].errorMessage, err, sizeof(s_entries[i].errorMessage) - 1);
            s_entries[i].errorMessage[sizeof(s_entries[i].errorMessage) - 1] = '\0';
            updatedAny = true;
        }
    }

    // Ensure at least one interlocked record exists for the tank even if no monitors were paired yet.
    if (!updatedAny) {
        SyrupPairingEntry* e = findOrCreateEntry(safeTank);
        if (e) {
            strncpy(e->tankId, safeTank, sizeof(e->tankId) - 1);
            e->isRefilling = false;
            e->isPumpInterlocked = true;
            e->state = SYRUP_BLINKING_RED;
            strncpy(e->errorMessage, err, sizeof(e->errorMessage) - 1);
            e->errorMessage[sizeof(e->errorMessage) - 1] = '\0';
        }
    }

    diagAdd("[SZIRUP VÉSZLEÁLLÍTÁS - NINCS NYITOTT SZELEP] Tartály: " + String(safeTank) +
            " -> Szivattyú leállítva és reteszelve (VILLOGÓ PIROS).");

    String ntfyTitle = "SZIRUP VESZLEALLITAS: Nincs nyitott szelep";
    String ntfyBody = "VESZLEALLITAS! A szirupszivattyu (" + String(safeTank) +
                      ") ugy ment, hogy egyetlen kaptar szelepe sem volt nyitva! " +
                      "A szivattyu azonnal leallitva es VILLOGO PIROS retesszel letiltva.";
    ntfy.send(ntfyBody.c_str(), ntfyTitle.c_str(), NtfyPriority::High);

    savePairsToFs();
    return true;
}

/**
 * @brief Validates that a running pump has an open valve; triggers emergency stop if not.
 */
void syrupReportPumpRunningState(const char* tankId, bool isRunning) {
    if (!isRunning) return;
    if (!syrupHasAnyOpenValveForTank(tankId)) {
        syrupEmergencyStopPumpNoValve(tankId, "Szivattyu jar nyitott szelep nelkul");
    }
}

/**
 * @brief Stops an active refill for `monitorId` either normally or as an emergency timeout interlock.
 *
 * When `emergencyTimeout` is true, latches `SYRUP_BLINKING_RED` and `isPumpInterlocked`, records
 * `reason`, and dispatches a high-priority Ntfy alert to warn of potential pipe burst or leak.
 */
void syrupStopRefill(const char* monitorId, bool emergencyTimeout, const char* reason) {
    if (!monitorId) return;
    SyrupPairingEntry* entry = findOrCreateEntry(monitorId);
    if (!entry) return;

    entry->isRefilling = false;
    entry->isValveOpen = false;

    if (emergencyTimeout) {
        // EMERGENCY STOP (TIMEOUT): Transition to BLINKING RED interlock!
        entry->state = SYRUP_BLINKING_RED;
        entry->isPumpInterlocked = true; // PUMP COMPLETELY DISABLED!
        const char* err = reason ? reason : "Szintemelkedési timeout: nem emelkedik a szirup";
        strncpy(entry->errorMessage, err, sizeof(entry->errorMessage) - 1);
        entry->errorMessage[sizeof(entry->errorMessage) - 1] = '\0';

        diagAdd("[SZIRUP VÉSZLEÁLLÍTÁS] " + String(monitorId) + " leállítva! Ok: " + String(err) +
                " -> Szivattyú reteszelve (VILLOGÓ PIROS).");

        // Send high-priority Ntfy emergency alert.
        String ntfyTitle = "SZIRUP VÉSZLEÁLLÍTÁS: " + String(monitorId);
        String ntfyBody = "VÉSZLEÁLLÍTÁS! " + String(monitorId) + " kaptárnál a szivattyú (" +
                          String(entry->tankId) + ") jár, de a szirup szintje nem emelkedett (Timeout). " +
                          "A szivattyú leállítva és VILLOGÓ PIROS retesszel letiltva a csőtörés és szivárgás megelőzésére!";
        ntfy.send(ntfyBody.c_str(), ntfyTitle.c_str(), NtfyPriority::High);
    } else {
        // Normal completion or manual stop.
        entry->state = SYRUP_GREEN;
        diagAdd("[SZIRUP STOP] " + String(monitorId) + " utántöltés befejeződött (OK).");
    }

    savePairsToFs();
}

/**
 * @brief Clears the blinking-red pump interlock for all entries matching `tankOrMonitorId`.
 * @return True if at least one matching entry was found and reset.
 */
bool syrupResetInterlock(const char* tankOrMonitorId) {
    if (!tankOrMonitorId) return false;
    bool found = false;

    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].monitorId, tankOrMonitorId) == 0 ||
            strcmp(s_entries[i].tankId, tankOrMonitorId) == 0) {
            s_entries[i].isPumpInterlocked = false;
            s_entries[i].state = SYRUP_GREEN;
            s_entries[i].errorMessage[0] = '\0';
            found = true;
            diagAdd("[SZIRUP RETESZ FELOLDVA] " + String(s_entries[i].monitorId) + " / " +
                    String(s_entries[i].tankId) + " gazda által újra engedélyezve.");
        }
    }

    if (found) {
        savePairsToFs();
        ntfy.send("A szirup vészretesz (villogó piros) feloldva, a szivattyú újra üzemkész.",
                  "Szirup Retesz Törölve", NtfyPriority::Default);
    }
    return found;
}

/**
 * @brief Periodic 1 Hz state-machine supervisor for active refills.
 *
 * Enforces open-valve safety, immediate full-level shutoff, absolute `SYRUP_MAX_REFILL_SEC`
 * runtime limit, and rolling `SYRUP_REFILL_TIMEOUT_SEC` level-rise verification (which also
 * confirms automatic monitor-to-tank pairing on the first observed level rise).
 */
void syrupManagerLoop() {
    static unsigned long lastCheck = 0;
    unsigned long now = millis();
    if (now - lastCheck < 1000) return; // Execute at 1 Hz
    lastCheck = now;

    for (int i = 0; i < s_entryCount; i++) {
        SyrupPairingEntry* e = &s_entries[i];

        // 1. TIMEOUT, FULL-LEVEL, AND OPEN-VALVE SUPERVISION DURING ACTIVE REFILL
        if (e->isRefilling) {
            if (!syrupHasAnyOpenValveForTank(e->tankId)) {
                syrupEmergencyStopPumpNoValve(e->tankId, "Nincs nyitott szelep aktív szivattyúzáskor");
                continue;
            }
            // Immediate full-level shutoff (even within the first 60 seconds).
            if (e->currentDistanceMm > 0 && e->currentDistanceMm <= (FEEDER_DEFAULT_FULL_MM + 5)) {
                syrupStopRefill(e->monitorId, false);
                continue;
            }
            const unsigned long elapsedSec = (now - e->refillStartTime) / 1000;
            // Absolute maximum refill duration guard against runaway pumping.
            if (elapsedSec >= SYRUP_MAX_REFILL_SEC) {
                syrupStopRefill(e->monitorId, true, "Maximális töltési idő túllépve (5 perc)");
                continue;
            }
            // Rolling 60-second level-rise verification (decreasing ultrasonic distance = rising syrup).
            if ((now - e->lastRiseCheckTime) >= (SYRUP_REFILL_TIMEOUT_SEC * 1000UL)) {
                const int riseMm = (int)e->lastRiseDistanceMm - (int)e->currentDistanceMm;
                if (riseMm < SYRUP_MIN_RISE_MM) {
                    // SYRUP LEVEL DID NOT RISE -> EMERGENCY STOP!
                    syrupStopRefill(e->monitorId, true, "Nem emelkedik a szirup szintje (Timeout)");
                } else {
                    e->lastRiseCheckTime = now;
                    e->lastRiseDistanceMm = e->currentDistanceMm;
                    // LEVEL IS RISING -> Confirm automatic monitor-tank pairing.
                    if (!e->isAutoPaired) {
                        e->isAutoPaired = true;
                        diagAdd("[SZIRUP AUTO-PÁROSÍTÁS] " + String(e->monitorId) + " és " +
                                String(e->tankId) + " automatikusan összerendelve a szintemelkedés alapján!");
                        String msg = "Sikeres auto-párosítás: " + String(e->monitorId) + " kaptár <-> " +
                                     String(e->tankId) + " tartály összerendelve!";
                        ntfy.send(msg.c_str(), "Szirup Párosítás OK", NtfyPriority::Default);
                        savePairsToFs();
                    }
                }
            }
        }
    }
}

/**
 * @brief Returns the current `SyrupState` for `monitorId` (defaults to `SYRUP_GREEN` if unknown).
 */
SyrupState syrupGetMonitorState(const char* monitorId) {
    if (!monitorId) return SYRUP_GREEN;
    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].monitorId, monitorId) == 0) {
            return s_entries[i].state;
        }
    }
    return SYRUP_GREEN;
}

/**
 * @brief Returns `SYRUP_BLINKING_RED` if any monitor paired to `tankId` is interlocked; otherwise `SYRUP_GREEN`.
 */
SyrupState syrupGetTankState(const char* tankId) {
    if (!tankId) return SYRUP_GREEN;
    // If any monitor assigned to this tank is blinking red, the entire tank is interlocked.
    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].tankId, tankId) == 0) {
            if (s_entries[i].state == SYRUP_BLINKING_RED || s_entries[i].isPumpInterlocked) {
                return SYRUP_BLINKING_RED;
            }
        }
    }
    return SYRUP_GREEN;
}

/**
 * @brief Checks whether the pump for `tankId` is permitted to run (fail-closed if `tankId` is empty).
 */
bool syrupIsPumpAllowed(const char* tankId) {
    if (!tankId || tankId[0] == '\0') return false; // Fail-closed: disallow for unknown tank
    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].tankId, tankId) == 0) {
            if (s_entries[i].state == SYRUP_BLINKING_RED || s_entries[i].isPumpInterlocked) {
                return false; // Strictly prohibited while blinking-red interlock is active
            }
        }
    }
    return true;
}

/**
 * @brief Returns the tank ID paired with `monitorId`, or an empty string if not registered.
 */
const char* syrupGetPairedTank(const char* monitorId) {
    if (!monitorId) return "";
    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].monitorId, monitorId) == 0) {
            return s_entries[i].tankId;
        }
    }
    return "";
}

/**
 * @brief Checks whether `monitorId` is currently in a SZTOJ collision-avoidance cooldown.
 * @param remainingSec Optional pointer populated with remaining cooldown seconds if active.
 */
bool syrupIsMonitorInSztoj(const char* monitorId, uint32_t* remainingSec) {
    if (!monitorId) return false;
    uint32_t now = millis();
    for (int i = 0; i < s_entryCount; i++) {
        if (strcmp(s_entries[i].monitorId, monitorId) == 0) {
            if (s_entries[i].isSztojActive && (int32_t)(s_entries[i].sztojUntilTime - now) > 0) {
                if (remainingSec) {
                    *remainingSec = (s_entries[i].sztojUntilTime - now) / 1000;
                }
                return true;
            }
            s_entries[i].isSztojActive = false;
        }
    }
    return false;
}

/**
 * @brief Serializes all syrup pairing entries and live refill/SZTOJ states as a JSON array string.
 */
String syrupGetStatusJson() {
    JsonDocument doc;
    JsonArray arr = doc.to<JsonArray>();

    uint32_t now = millis();
    for (int i = 0; i < s_entryCount; i++) {
        JsonObject obj = arr.add<JsonObject>();
        obj["monitor_id"] = s_entries[i].monitorId;
        obj["tank_id"] = s_entries[i].tankId;
        obj["state"] = (int)s_entries[i].state;
        obj["is_refilling"] = s_entries[i].isRefilling;
        obj["valve_open"] = s_entries[i].isValveOpen;
        obj["auto_paired"] = s_entries[i].isAutoPaired;
        obj["interlocked"] = s_entries[i].isPumpInterlocked;
        const bool sztojNow = s_entries[i].isSztojActive &&
                              ((int32_t)(s_entries[i].sztojUntilTime - now) > 0);
        obj["sztoj_active"] = sztojNow;
        obj["sztoj_remaining_sec"] = sztojNow ? (s_entries[i].sztojUntilTime - now) / 1000 : 0;
        obj["error"] = s_entries[i].errorMessage;
    }

    String output;
    serializeJson(doc, output);
    return output;
}
