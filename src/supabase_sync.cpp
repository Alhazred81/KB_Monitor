/**
 * @file supabase_sync.cpp
 * @brief Cellular HTTPS synchronization with Supabase backend for the gateway server role.
 *
 * Manages encrypted NVS credentials (`supabase_cfg`), provides a recursive FreeRTOS mutex
 * around the SIM7000G modem AT bus, uploads hive telemetry via PostgREST RPC/table inserts,
 * queries boss presence, and synchronizes authorized BLE key lists.
 */

#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_SERVER

#include "supabase_sync.h"
#include "modem_mgr.h"
#include "diag_log.h"
#include "crypto.h"
#include "ble_comm.h"
#include "connections.h"
#include "modem_tls.h"
#include <Preferences.h>
#include <ArduinoJson.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>
#include <math.h>

/// Supabase project hostname (without scheme or trailing path).
String gSupabaseUrl = "nlpfnnkinesxgxfxndnx.supabase.co";
/// Supabase anon/service API key (loaded from XTEA-encrypted NVS).
String gSupabaseKey = "";
/// Shared gateway secret required by hardened Supabase RPC functions.
String gGatewaySecret = "";
/// Timestamp (`millis()`) of the last periodic Supabase sync cycle.
unsigned long gLastSupabaseSync = 0;

/// Recursive mutex protecting concurrent access to the shared cellular modem AT UART.
static SemaphoreHandle_t sModemBusMutex = nullptr;

/**
 * @brief Lazily creates the recursive FreeRTOS mutex protecting the modem bus.
 */
static void ensureModemBusMutex() {
    if (!sModemBusMutex) {
        sModemBusMutex = xSemaphoreCreateRecursiveMutex();
    }
}

/**
 * @brief Acquires exclusive (recursive) access to the cellular modem AT bus.
 * @param timeoutMs Maximum wait time in milliseconds.
 * @return True if the lock was acquired (or mutex unavailable); false on timeout.
 */
bool lockModemBus(uint32_t timeoutMs) {
    ensureModemBusMutex();
    if (!sModemBusMutex) return true;
    return xSemaphoreTakeRecursive(sModemBusMutex, pdMS_TO_TICKS(timeoutMs)) == pdTRUE;
}

/**
 * @brief Releases one recursion level of the cellular modem bus mutex.
 */
void unlockModemBus() {
    if (sModemBusMutex) {
        xSemaphoreGiveRecursive(sModemBusMutex);
    }
}

/**
 * @brief Strips CR, LF, double quotes, and surrounding whitespace to prevent AT command injection.
 */
static String sanitizeAtSafe(const String& raw) {
    String out = raw;
    out.replace("\r", "");
    out.replace("\n", "");
    out.replace("\"", "");
    out.trim();
    return out;
}

/**
 * @brief Initializes the modem bus mutex and loads Supabase URL, API key, and gateway secret from NVS.
 */
void initSupabaseSync() {
    ensureModemBusMutex();
    Preferences prefs;
    prefs.begin("supabase_cfg", true);
    gSupabaseUrl = sanitizeAtSafe(prefs.getString("url", "nlpfnnkinesxgxfxndnx.supabase.co"));
    prefs.end();

    gSupabaseKey = sanitizeAtSafe(xteaLoadPref("supabase_cfg", "key_enc"));
    gGatewaySecret = sanitizeAtSafe(xteaLoadPref("supabase_cfg", "gw_tok_enc"));

    diagAdd("[SUPABASE] Modul inicializálva. Host: " + gSupabaseUrl +
            (gSupabaseKey.length() > 0 ? " (API kulcs OK" : " (Nincs API kulcs") +
            (gGatewaySecret.length() >= 16 ? ", Gateway token OK)" : ")"));
}

/**
 * @brief Saves a new gateway authentication token in RAM and XTEA-encrypted NVS.
 */
void saveGatewayToken(const String& token) {
    String clean = sanitizeAtSafe(token);
    gGatewaySecret = clean;
    xteaSavePref("supabase_cfg", "gw_tok_enc", gGatewaySecret);
    diagAdd("[SUPABASE] Gateway hitelesítő token frissítve (XTEA NVS).");
}

/**
 * @brief Persists the Supabase hostname and (if non-empty) XTEA-encrypted API key to NVS.
 *        Also removes any legacy plaintext `key` entry from `supabase_cfg`.
 */
void saveSupabaseConfig(const String& url, const String& key) {
    // Normalize URL to bare hostname without protocol prefix or path suffix.
    String cleanUrl = sanitizeAtSafe(url);
    cleanUrl.replace("https://", "");
    cleanUrl.replace("http://", "");
    int slashIdx = cleanUrl.indexOf('/');
    if (slashIdx > 0) {
        cleanUrl = cleanUrl.substring(0, slashIdx);
    }

    gSupabaseUrl = cleanUrl;

    Preferences prefs;
    prefs.begin("supabase_cfg", false);
    prefs.putString("url", gSupabaseUrl);
    prefs.remove("key");
    prefs.end();

    String cleanKey = sanitizeAtSafe(key);
    if (cleanKey.length() > 0) {
        gSupabaseKey = cleanKey;
        xteaSavePref("supabase_cfg", "key_enc", gSupabaseKey);
    }

    diagAdd("[SUPABASE] Konfiguráció mentve (API kulcs XTEA-titkosítva). Host: " + gSupabaseUrl);
}

/**
 * @brief Executes an HTTPS POST request to Supabase over the SIM7000G AT+SH* stack.
 *
 * Acquires the modem bus mutex, enforces Root CA TLS verification (failing closed if TLS
 * setup fails), uploads the JSON body via `AT+SHDATA`, triggers `AT+SHREQ`, parses the HTTP
 * status code, and optionally reads up to `maxReadBytes` of the response body.
 *
 * @return True if the request completed with an HTTP 2xx status code.
 */
static bool postJsonOverModemHttps(
    const String& path,
    const String& payload,
    uint16_t maxReadBytes,
    int* outStatusCode,
    String* outBody
) {
    if (outStatusCode) *outStatusCode = 0;
    if (outBody) *outBody = "";
    if (!gData.active || gSupabaseUrl.length() == 0 || gSupabaseKey.length() == 0) {
        return false;
    }
    if (!lockModemBus(20000UL)) {
        return false;
    }

    String baseUrl = "https://" + gSupabaseUrl;
    modemDrain(20);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    // SEC-FW-05: If TLS + Root CA setup fails, NEVER open a connection or transmit the API key!
    if (!modemTlsConfigureHttps(1)) {
        diagAdd("[SUPABASE] HTTPS kuldes megszakitva: TLS / Root CA hiba!");
        unlockModemBus();
        return false;
    }

    // Configure HTTP client parameters and bind SSL profile 1 before connecting.
    modemSerial.println("AT+SHCONF=\"URL\",\"" + baseUrl + "\"");
    modemReadUntilFinal(1200);
    modemSerial.println("AT+SHCONF=\"BODYLEN\",1024");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"HEADERLEN\",500");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"SSLPAR\",1");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONN");
    String rConn = modemReadUntilFinal(6000);
    if (rConn.indexOf("OK") < 0) {
        modemSerial.println("AT+SHDISC");
        unlockModemBus();
        return false;
    }

    // Set required Supabase REST headers (apikey, Bearer token, JSON content type).
    modemSerial.println("AT+SHCHEAD");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"apikey\",\"" + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Authorization\",\"Bearer " + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Content-Type\",\"application/json\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Prefer\",\"return=minimal\"");
    modemReadUntilFinal(400);

    // Initiate body upload and wait for the modem's DOWNLOAD prompt.
    modemSerial.print("AT+SHDATA=");
    modemSerial.print(payload.length());
    modemSerial.println(",5000");

    unsigned long start = millis();
    bool promptFound = false;
    while (millis() - start < 2500) {
        if (modemSerial.available()) {
            String line = modemSerial.readStringUntil('\n');
            if (line.indexOf("DOWNLOAD") >= 0) {
                promptFound = true;
                break;
            }
        }
        vTaskDelay(pdMS_TO_TICKS(5));
    }
    if (!promptFound) {
        modemSerial.println("AT+SHDISC");
        unlockModemBus();
        return false;
    }

    modemSerial.print(payload);
    vTaskDelay(pdMS_TO_TICKS(120));
    modemReadUntilFinal(1500);

    // Execute HTTP POST (method 3) and parse the "+SHREQ: \"POST\",<status>,<len>" response.
    modemSerial.println("AT+SHREQ=\"" + path + "\",3");
    String actionResp = modemReadUntilFinal(8000);

    int code = 0;
    int firstComma = actionResp.indexOf(',');
    if (firstComma >= 0) {
        int secondComma = actionResp.indexOf(',', firstComma + 1);
        if (secondComma > firstComma) {
            code = actionResp.substring(firstComma + 1, secondComma).toInt();
        }
    }
    if (outStatusCode) *outStatusCode = code;

    if (maxReadBytes > 0 && code >= 200 && code < 300) {
        modemSerial.printf("AT+SHREAD=0,%u\r\n", static_cast<unsigned>(maxReadBytes));
        String bodyResp = modemReadUntilFinal(3000);
        if (outBody) *outBody = bodyResp;
    }

    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);
    unlockModemBus();
    return (code >= 200 && code < 300);
}

/**
 * @brief Uploads a single hive monitor's telemetry measurement to Supabase.
 *
 * Sanitizes floating-point fields against NaN/Inf and out-of-range values, attempts the
 * gateway-authenticated RPC `insert_gateway_telemetry`, and falls back to a direct table
 * insert into `hive_meters` if the RPC returns HTTP 404.
 *
 * @return True if the backend accepted the telemetry record.
 */
bool sendTelemetryToSupabase(
    const char* monitorMac,
    float temp,
    float humidity,
    float pressure,
    float zcr,
    float weight,
    float batteryVoltage
) {
    if (!monitorMac || strlen(monitorMac) != 17) return false;
    float safeTemp = isfinite(temp) ? temp : 0.0f;
    float safeHum = isfinite(humidity) ? constrain(humidity, 0.0f, 100.0f) : 0.0f;
    float safePres = (isfinite(pressure) && pressure > 0.0f) ? pressure : 0.0f;
    float safeZcr = (isfinite(zcr) && zcr >= 0.0f) ? zcr : 0.0f;
    float safeWeight = (isfinite(weight) && weight >= 0.0f) ? weight : 0.0f;
    float safeVbat = (isfinite(batteryVoltage) && batteryVoltage > 0.5f) ? batteryVoltage : 0.0f;

    // 1. Gateway-secret authenticated RPC upload (SEC-SQL-05 & STAB-SYNC-02: real battery_voltage, weight_kg, audio_zcr).
    JsonDocument rpcDoc;
    rpcDoc["p_monitor_mac"] = monitorMac;
    rpcDoc["p_inner_temp"] = serialized(String(safeTemp, 2));
    rpcDoc["p_inner_hum"] = serialized(String(safeHum, 1));
    rpcDoc["p_pressure"] = serialized(String(safePres, 1));
    rpcDoc["p_audio_zcr"] = serialized(String(safeZcr, 1));
    rpcDoc["p_weight_kg"] = serialized(String(safeWeight, 2));
    rpcDoc["p_tilt_deg"] = 0;
    if (safeVbat > 0.5f) {
        rpcDoc["p_battery_voltage"] = serialized(String(safeVbat, 2));
    }
    if (gGatewaySecret.length() >= 16) {
        rpcDoc["p_gateway_secret"] = gGatewaySecret;
    }
    String rpcPayload;
    serializeJson(rpcDoc, rpcPayload);

    int statusCode = 0;
    if (postJsonOverModemHttps("/rest/v1/rpc/insert_gateway_telemetry", rpcPayload, 0, &statusCode, nullptr)) {
        return true;
    }

    // 2. Compatibility fallback when the insert_gateway_telemetry SQL migration is not yet deployed (HTTP 404).
    if (statusCode == 404) {
        JsonDocument rowDoc;
        rowDoc["monitor_mac"] = monitorMac;
        rowDoc["inner_temp"] = serialized(String(safeTemp, 2));
        rowDoc["inner_hum"] = serialized(String(safeHum, 1));
        if (safePres > 0.0f) rowDoc["pressure"] = serialized(String(safePres, 1));
        rowDoc["audio_zcr"] = serialized(String(safeZcr, 1));
        rowDoc["weight_kg"] = serialized(String(safeWeight, 2));
        if (safeVbat > 0.5f) rowDoc["battery_voltage"] = serialized(String(safeVbat, 2));
        String rowPayload;
        serializeJson(rowDoc, rowPayload);
        return postJsonOverModemHttps("/rest/v1/hive_meters", rowPayload, 0, &statusCode, nullptr);
    }

    return false;
}

/**
 * @brief Queries Supabase `is_boss_present` RPC to check whether the owner is within 5 km.
 * @param outLocalVerified Optional output flag set if the server also confirms local verification.
 * @return True if the boss is reported as present.
 */
bool checkSupabaseBossPresence(bool* outLocalVerified) {
    if (outLocalVerified) *outLocalVerified = false;
    JsonDocument doc;
    doc["max_distance_m"] = 5000;
    if (gGatewaySecret.length() >= 16) {
        doc["p_gateway_secret"] = gGatewaySecret;
    }
    String payload;
    serializeJson(doc, payload);

    int code = 0;
    String bodyResp;
    if (!postJsonOverModemHttps("/rest/v1/rpc/is_boss_present", payload, 256, &code, &bodyResp)) {
        return false;
    }

    bool present = (bodyResp.indexOf("\"present\":true") >= 0 || bodyResp.indexOf("\"present\": true") >= 0);
    if (present && outLocalVerified) {
        *outLocalVerified = (bodyResp.indexOf("\"local_verified\":true") >= 0 || bodyResp.indexOf("\"local_verified\": true") >= 0);
    }
    return present;
}

/**
 * @brief Fetches updated authorized BLE keys from Supabase (`get_active_ble_keys`) and applies them.
 * @return True if the HTTP request succeeded and the key payload was applied cleanly.
 */
bool syncAuthorizedBleKeysFromSupabase() {
    JsonDocument doc;
    doc["client_ver"] = getAuthorizedBleKeysVersion();
    if (gGatewaySecret.length() >= 16) {
        doc["p_gateway_secret"] = gGatewaySecret;
    }
    String payload;
    serializeJson(doc, payload);

    int code = 0;
    String bodyResp;
    if (!postJsonOverModemHttps("/rest/v1/rpc/get_active_ble_keys", payload, 1024, &code, &bodyResp)) {
        return false;
    }
    return applyAuthorizedBleKeysJsonPayload(bodyResp);
}

/**
 * @brief Deprecated legacy static BLE key sync stub; always returns false.
 */
bool syncStaticBleKeyFromSupabase() {
    // SEC-SQL-04 / SEC-FW-02: Plaintext STATIC_BLE_KEY removed from the apiary_presence table.
    return false;
}

/**
 * @brief Periodic loop handler that syncs authorized BLE keys and uploads dirty node telemetry.
 *
 * Performs an immediate key sync once cellular data becomes active, then runs every 60 seconds
 * uploading at most 2 updated nodes per cycle in round-robin order to avoid blocking on weak signal.
 */
void supabaseSyncLoop() {
    static bool sInitialKeysSynced = false;
    static unsigned long sLastUploadedNodeSeen[MAX_RADIO_NODES] = {0};
    static int sRoundRobinCursor = 0;
    if (!gData.active) return;

    if (!sInitialKeysSynced) {
        sInitialKeysSynced = true;
        gLastSupabaseSync = millis();
        syncAuthorizedBleKeysFromSupabase();
        return;
    }

    if (millis() - gLastSupabaseSync < 60000UL) return;
    gLastSupabaseSync = millis();

    syncAuthorizedBleKeysFromSupabase();

    // STAB-FW-02: Upload at most 2 nodes per cycle in round-robin order so a single sync step
    // does not stall the main loop under weak cellular signal.
    int uploadedInStep = 0;
    for (int step = 0; step < gRadioNodeCount && step < MAX_RADIO_NODES && uploadedInStep < 2; step++) {
        int i = (sRoundRobinCursor + step) % gRadioNodeCount;
        const RadioNodeState& node = gRadioNodes[i];
        if (node.macAddress.length() != 17 || node.lastSeen == 0) continue;
        if (node.lastSeen == sLastUploadedNodeSeen[i]) continue;

        if (sendTelemetryToSupabase(node.macAddress.c_str(),
                                    node.tempInt,
                                    node.humidity,
                                    0.0f,
                                    node.audioZcr,
                                    node.weightKg,
                                    node.vbat)) {
            sLastUploadedNodeSeen[i] = node.lastSeen;
            uploadedInStep++;
        }
    }
    if (gRadioNodeCount > 0) {
        sRoundRobinCursor = (sRoundRobinCursor + 2) % gRadioNodeCount;
    }
}

#endif
