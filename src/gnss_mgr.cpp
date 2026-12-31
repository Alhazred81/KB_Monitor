/**
 * @file gnss_mgr.cpp
 * @brief SIM7000G multi-constellation GNSS receiver, assist-data, and survey manager.
 *
 * Controls GNSS power and active antenna LNA power (via +SGPIO/+CGNSPWR),
 * parses NMEA/AT position and satellite reports (+CGNSINF, +CGNSSINFO, +CGNSANT),
 * persists warm-start assistance coordinates to EEPROM, and runs a 30-second
 * sample-averaging precise survey mode for apiary placement.
 */

#include "gnss_mgr.h"
#include "time_mgr.h"
#include "modem_mgr.h"

// Concrete definition of the global precise survey state (declared extern in header).
PreciseSurvey gSurvey;

unsigned long gLastGnssPoll = 0;
uint8_t gGnssPollStep = 0;
uint8_t gPosReportDays = 0;

static float lastLoggedLat = 0.0;
static float lastLoggedLon = 0.0;

/**
 * @brief Loads previously saved GNSS warm-start assist coordinates from EEPROM.
 *
 * Validates latitude/longitude bounds and NaN states; falls back to
 * GNSS_DEFAULT_ASSIST_LAT / GNSS_DEFAULT_ASSIST_LON if stored data is invalid.
 */
void gnssLoadAssist() {
  if(EEPROM.read(ADDR_GNSS_ASSIST_FLAG) == MAGIC_BYTE) {
    EEPROM.get(ADDR_GNSS_ASSIST_LAT, gGnss.assistLat);
    EEPROM.get(ADDR_GNSS_ASSIST_LON, gGnss.assistLon);
    if(isnan(gGnss.assistLat) || isnan(gGnss.assistLon) ||
       gGnss.assistLat < -90 || gGnss.assistLat > 90 ||
       gGnss.assistLon < -180 || gGnss.assistLon > 180) {
      gGnss.assistLat = GNSS_DEFAULT_ASSIST_LAT;
      gGnss.assistLon = GNSS_DEFAULT_ASSIST_LON;
    }
  }
}

/**
 * @brief Persists a good GNSS fix as the warm-start assist coordinate once per boot.
 *
 * Uses a static per-boot latch to avoid redundant EEPROM flash wear during
 * continuous GNSS polling.
 *
 * @param lat  Latitude in decimal degrees.
 * @param lon  Longitude in decimal degrees.
 * @param hdop Horizontal dilution of precision (logged for diagnostics).
 */
void gnssSaveAssist(float lat, float lon, float hdop) {
  // Per-boot write latch: save only once per power cycle to protect EEPROM/flash endurance.
  static bool alreadySavedThisBoot = false;
  if (alreadySavedThisBoot) {
    return; // Already saved in this boot cycle; skip redundant flash write.
  }
  alreadySavedThisBoot = true;

  gGnss.assistLat = lat;
  gGnss.assistLon = lon;

  EEPROM.write(ADDR_GNSS_ASSIST_FLAG, MAGIC_BYTE);
  EEPROM.put(ADDR_GNSS_ASSIST_LAT, lat);
  EEPROM.put(ADDR_GNSS_ASSIST_LON, lon);
  EEPROM.commit();

  Serial.printf("[GNSS] Kiindulo koordinata mentve: %.6f, %.6f (HDOP: %.1f)\n", lat, lon, hdop);
}

/**
 * @brief Returns a human-readable Hungarian status string describing the GNSS receiver state.
 *
 * @return Status string reflecting enabled, fix, and runStatus flags in gGnss.
 */
String gnssReceiverStatusText() {
  if(!gGnss.enabled) return "Kikapcsolva";
  if(gGnss.fix) return "Bekapcsolva, fix van";
  if(gGnss.runStatus == 1) return "Bekapcsolva, keresi a fixet";
  return "Bekapcsolva, de a vevo nem fut";
}

/**
 * @brief Converts a bearing in degrees [0, 360) into an 8-point Hungarian compass direction.
 *
 * @param course Heading angle in degrees.
 * @return Compass sector string (e.g., "Eszak", "Del-kelet").
 */
String gnssCompassDir(float course) {
  const char* dirs[] = {"Eszak","Eszak-kelet","Kelet","Del-kelet","Del","Del-nyugat","Nyugat","Eszak-nyugat"};
  int idx = (int)((course + 22.5) / 45.0) % 8;
  if(idx < 0) idx += 8;
  return String(dirs[idx]);
}

/**
 * @brief Powers on the active GNSS antenna LNA and starts the SIM7000G GNSS engine.
 *
 * Enables GPIO4 LNA supply via +SGPIO, power-cycles +CGNSPWR, configures
 * GPS+GLONASS+BDS+GALILEO constellations (+CGNSMOD=1,1,1,1), and injects
 * stored assist coordinates (+CGNSGPS) when available for faster TTFF.
 */
void gnssStart() {
  // Enable active GPS antenna LNA bias power via modem GPIO4.
  modem.sendAT("+SGPIO=0,4,1,1"); 
  modem.waitResponse(1000L);
  
  // Cleanly cycle GNSS power before configuring constellations.
  modem.sendAT("+CGNSPWR=0"); modem.waitResponse(1000L); yield();
  delay(300); yield();
  modem.sendAT("+CGNSPWR=1"); modem.waitResponse(2000L); yield();
  delay(500); yield();
  
  // Enable all four GNSS constellations (GPS, GLONASS, BeiDou, Galileo).
  modem.sendAT("+CGNSMOD=1,1,1,1");
  modem.waitResponse(1000L);

  if (gTime.synced) {
    // Placeholder for optional NTP-assisted GNSS time injection.
  }
  
  // Inject last-known assist coordinates if valid to speed up cold/warm fix.
  if (!isnan(gGnss.assistLat) && !isnan(gGnss.assistLon)) {
    String assistCmd = "AT+CGNSGPS=1," + String(gGnss.assistLat, 6) + "," + String(gGnss.assistLon, 6) + ",0";
    modem.sendAT(assistCmd);
    modem.waitResponse(2000L);
  }

  gGnss.enabled = true;
  gGnss.startedAt = millis();
  gGnss.lastError = "";
  Serial.println(F("[GNSS] Inditva (GPS+GLONASS+BDS+GALILEO) + Antenna táp bekapcsolva."));
  Serial.println("[GNSS] Kiindulo koordinata: " + String(gGnss.assistLat, 6) + ", " + String(gGnss.assistLon, 6));
}

/**
 * @brief Powers down both the SIM7000G GNSS engine and the active antenna LNA.
 *
 * Cuts the +SGPIO=0,4,1,0 bias supply in addition to +CGNSPWR=0, saving ~45 mA
 * once a fixed base station has obtained its coordinates.
 */
void gnssStop() {
  modem.sendAT("+CGNSPWR=0");
  modem.waitResponse(1000L);
  // RES-FW-01: Also power off the active GPS antenna LNA (~45 mA power savings).
  modem.sendAT("+SGPIO=0,4,1,0");
  modem.waitResponse(800L);
  gGnss.enabled = false;
  Serial.println(F("[GNSS] Leallitva (vevo + LNA tap kikapcsolva)."));
}

/**
 * @brief Queries AT+CGNSINF and parses run/fix status, position, speed, HDOP, and UTC time.
 *
 * Updates `gGnss` fields in place and saves warm-start assist coordinates on valid fixes.
 * Requires the caller to hold the modem UART bus lock.
 */
void gnssPollPosition() {
  modem.sendAT("+CGNSINF");
  if(modem.waitResponse(800L, GF("+CGNSINF:")) != 1){
    modem.waitResponse(100L);
    gGnss.lastError = "CGNSINF nem adott valaszt 800 ms alatt";
    yield();
    return;
  }
  yield();
  String raw = modemSerial.readStringUntil('\n');
  raw.trim();
  gGnss.rawCgnsinf = raw;
  modem.waitResponse(100L);
  yield();

  // Split comma-separated +CGNSINF response into up to 21 fields.
  String f[21];
  int fi = 0, prev = 0;
  for(int i=0; i<=(int)raw.length() && fi<21; i++){
    if(i==(int)raw.length() || raw[i]==','){
      f[fi++] = raw.substring(prev, i);
      prev = i+1;
    }
  }
  if(fi < 17) {
    gGnss.lastError = "Hianyos CGNSINF valasz (" + String(fi) + " mezo): " + raw;
    return;
  }

  gGnss.runStatus = f[0].toInt();
  gGnss.fixStatus = f[1].toInt();
  gGnss.fix = (gGnss.fixStatus == 1);
  gGnss.lastError = "";

  gGnss.satGpsInView = f[14].length() ? f[14].toInt() : -1;

  if(gGnss.fix){
    gGnss.lat    = f[3].toFloat();
    gGnss.lon    = f[4].toFloat();
    gGnss.alt    = f[5].toFloat();
    gGnss.speed  = f[6].toFloat();
    gGnss.course = f[7].toFloat();
    gGnss.hdop   = f[10].toFloat();
    gGnss.satUsed = f[15].length() ? f[15].toInt() : 0;
    gGnss.lastGoodFix = millis();

    gnssSaveAssist(gGnss.lat, gGnss.lon, gGnss.hdop);

    String utc = f[2];
    if(utc.length() >= 14){
      gGnss.dateStr = utc.substring(6,8) + "." + utc.substring(4,6) + "." + utc.substring(0,4);
      gGnss.timeStr = utc.substring(8,10) + ":" + utc.substring(10,12) + ":" + utc.substring(12,14);
    }
  } else {
    gGnss.satUsed = 0;
  }
}

/**
 * @brief Logs assist coordinate updates to Serial when position shifts or HDOP degrades.
 *
 * @param lat  Current latitude in decimal degrees.
 * @param lon  Current longitude in decimal degrees.
 * @param hdop Current horizontal dilution of precision.
 */
void updateGnssAssist(float lat, float lon, float hdop) {
    bool isStable = (hdop < 2.0 && abs(lat - lastLoggedLat) < 0.00001 && abs(lon - lastLoggedLon) < 0.00001);
    
    if (!isStable) {
        Serial.printf("[GNSS] Kiindulo koordinata mentve: %.6f, %.6f\n", lat, lon);
        lastLoggedLat = lat;
        lastLoggedLon = lon;
    }
}

/**
 * @brief Conditionally logs a GNSS position update, suppressing jitter when HDOP is good.
 *
 * @param lat  Current latitude in decimal degrees.
 * @param lon  Current longitude in decimal degrees.
 * @param hdop Current horizontal dilution of precision.
 */
void logGnssPosition(float lat, float lon, float hdop) {
    float deltaLat = abs(lat - lastLoggedLat);
    float deltaLon = abs(lon - lastLoggedLon);
    
    if (hdop < 2.5 && deltaLat < 0.00002 && deltaLon < 0.00002) {
        return; 
    }

    Serial.printf("[GNSS] Kiindulo koordinata mentve: %.6f, %.6f (HDOP: %.1f)\n", lat, lon, hdop);
    lastLoggedLat = lat;
    lastLoggedLon = lon;
}

/**
 * @brief Queries AT+CGNSSINFO to extract per-constellation satellite counts (GPS/GLO/BDS).
 *
 * Updates `gGnss.satGPS`, `satGLO`, `satBDS`, and `satTotalView`.
 */
void gnssPollExtendedSats() {
  modem.sendAT("+CGNSSINFO");
  if(modem.waitResponse(700L, GF("+CGNSSINFO:")) != 1){
    modem.waitResponse(100L);
    yield();
    return;
  }
  yield();
  String raw = modemSerial.readStringUntil('\n');
  raw.trim();
  gGnss.rawCgnssinfo = raw;
  modem.waitResponse(100L);
  yield();

  String g[16];
  int gi = 0, pv = 0;
  for(int i=0; i<=(int)raw.length() && gi<16; i++){
    if(i==(int)raw.length() || raw[i]==','){
      g[gi++] = raw.substring(pv, i);
      pv = i+1;
    }
  }
  if(gi >= 4) {
    gGnss.satGPS = g[1].length() ? g[1].toInt() : -1;
    gGnss.satGLO = g[2].length() ? g[2].toInt() : -1;
    gGnss.satBDS = g[3].length() ? g[3].toInt() : -1;
    gGnss.satGAL = -1; 
    gGnss.satTotalView = (gGnss.satGPS>=0?gGnss.satGPS:0)
                        + (gGnss.satGLO>=0?gGnss.satGLO:0)
                        + (gGnss.satBDS>=0?gGnss.satBDS:0);
  } else {
    gGnss.lastError = "Hianyos CGNSSINFO valasz (" + String(gi) + " mezo): " + raw;
  }
}

/**
 * @brief Queries AT+CGNSANT to read the active GNSS antenna diagnostic status.
 */
void gnssPollAntenna() {
  modem.sendAT("+CGNSANT");
  if(modem.waitResponse(500L, GF("+CGNSANT:")) != 1){
    modem.waitResponse(100L);
    yield();
    gGnss.antStatus = -1;
    return;
  }
  yield();
  String raw = modemSerial.readStringUntil('\n');
  raw.trim();
  modem.waitResponse(100L);
  yield();
  gGnss.antStatus = raw.toInt();
}

/**
 * @brief Periodic GNSS task invoked by the modem worker when GNSS is enabled.
 *
 * Drives any active precise survey loop and rotates through position (+CGNSINF),
 * extended satellite (+CGNSSINFO), and antenna (+CGNSANT) polls every
 * GNSS_POLL_INTERVAL_MS (paused during active voice calls).
 */
void gnssLoop() {
  if(!gGnss.enabled) return;
  if(gModem.callActive) return;
  
  // Advance the 30-second precise survey averaging state machine if active.
  preciseSurveyLoop();

  if(millis() - gLastGnssPoll < GNSS_POLL_INTERVAL_MS) return;
  gLastGnssPoll = millis();
  gGnss.lastPoll = millis();

  // Round-robin through the three GNSS AT queries to keep UART transactions short.
  if(gGnssPollStep == 0) {
    gnssPollPosition();
    gGnss.lastPositionPoll = millis();
  } else if(gGnssPollStep == 1) {
    gnssPollExtendedSats();
    gGnss.lastExtendedPoll = millis();
  } else {
    gnssPollAntenna();
    gGnss.lastAntennaPoll = millis();
  }
  gGnssPollStep = (gGnssPollStep + 1) % 3;
}

/**
 * @brief Saves the periodic position-report interval (in days) to EEPROM.
 *
 * @param days Reporting period in days.
 */
void gnssSaveConfig(uint8_t days) {
  gPosReportDays = days;
  EEPROM.write(ADDR_POS_DAYS, days);
  EEPROM.commit();
}

/**
 * @brief Starts a 30-second sample-averaging precise GNSS coordinate survey.
 *
 * Resets accumulators in `gSurvey`, ensures the GNSS receiver is powered on,
 * and marks the survey active; samples are collected in preciseSurveyLoop().
 */
void startPreciseSurvey() {
  gSurvey.active = true;
  gSurvey.startTime = millis();
  gSurvey.sampleCount = 0;
  gSurvey.latSum = 0.0;
  gSurvey.lonSum = 0.0;
  gSurvey.bestHdop = 99.9;
  gSurvey.finalLat = 0.0;
  gSurvey.finalLon = 0.0;
  
  modem.sendAT("+CGNSPWR=1"); 
  modem.waitResponse(1000L);
  Serial.println("[GNSS] Precíziós kaptár-bemérés elindítva (30s átlagolás)...");
}

/**
 * @brief Advances the active precise survey by accumulating unique GNSS fix samples.
 *
 * Computes the arithmetic mean of collected latitude/longitude readings once
 * `gSurvey.durationMs` has elapsed and records the lowest observed HDOP.
 */
void preciseSurveyLoop() {
  if (!gSurvey.active) return;

  unsigned long elapsed = millis() - gSurvey.startTime;
  
  // Finalize and compute averaged coordinates once the survey window expires.
  if (elapsed > gSurvey.durationMs) {
    gSurvey.active = false;
    if (gSurvey.sampleCount > 0) {
      gSurvey.finalLat = gSurvey.latSum / gSurvey.sampleCount;
      gSurvey.finalLon = gSurvey.lonSum / gSurvey.sampleCount;
      Serial.printf("[GNSS] Bemérés kész! Pozíció: %.6f, %.6f (Minták: %d, HDOP: %.1f)\n", 
          gSurvey.finalLat, gSurvey.finalLon, gSurvey.sampleCount, gSurvey.bestHdop);
    } else {
      Serial.println("[GNSS] Bemérés sikertelen: nem érkezett érvényes fix.");
    }
    return;
  }

  // Accumulate each new distinct fix coordinate within the averaging window.
  if (gGnss.fix && gGnss.lat != 0.0 && gGnss.lat != gSurvey.finalLat) {
    static double lastAddedLat = 0.0;
    if (gSurvey.sampleCount == 0) lastAddedLat = 0.0;
    if (gGnss.lat != lastAddedLat) {
      gSurvey.latSum += gGnss.lat;
      gSurvey.lonSum += gGnss.lon;
      gSurvey.sampleCount++;
      lastAddedLat = gGnss.lat;
      
      if (gGnss.hdop < gSurvey.bestHdop) {
        gSurvey.bestHdop = gGnss.hdop;
      }
    }
  }
}