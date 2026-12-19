#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_SERVER

#include "supabase_sync.h"
#include "modem_mgr.h"
#include "diag_log.h"
#include "crypto.h"
#include "ble_comm.h"
#include "connections.h"
#include <Preferences.h>
#include <ArduinoJson.h>

String gSupabaseUrl = "nlpfnnkinesxgxfxndnx.supabase.co";
String gSupabaseKey = "";
unsigned long gLastSupabaseSync = 0;

void initSupabaseSync() {
    Preferences prefs;
    prefs.begin("supabase_cfg", true);
    gSupabaseUrl = prefs.getString("url", "nlpfnnkinesxgxfxndnx.supabase.co");
    prefs.end();

    // Titkosított kulcs betöltése és visszafejtése
    gSupabaseKey = xteaLoadPref("supabase_cfg", "key_enc");

    diagAdd("[SUPABASE] Modul inicializálva. Host: " + gSupabaseUrl + (gSupabaseKey.length() > 0 ? " (Titkosított kulcs OK)" : " (Nincs kulcs)"));
}

void saveSupabaseConfig(const String& url, const String& key) {
    String cleanUrl = url;
    cleanUrl.trim();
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
    prefs.remove("key"); // Korábbi titkosítatlan kulcs törlése, ha volt
    prefs.end();

    if (key.length() > 0) {
        gSupabaseKey = key;
        gSupabaseKey.trim();
        // Mentés XTEA titkosítással
        xteaSavePref("supabase_cfg", "key_enc", gSupabaseKey);
    }

    diagAdd("[SUPABASE] Konfiguráció mentve (API kulcs XTEA-titkosítva). Host: " + gSupabaseUrl);
}

bool sendTelemetryToSupabase(const char* monitorMac, float temp, float humidity, float pressure, float zcr, float weight) {
    if (!gData.active) {
        diagAdd("[SUPABASE] Nincs aktív GPRS adatkapcsolat a küldéshez.");
        return false;
    }
    if (gSupabaseUrl.length() == 0 || gSupabaseKey.length() == 0) {
        diagAdd("[SUPABASE] Hiányzó URL vagy API kulcs! Állítsd be az IoT oldalon.");
        return false;
    }

    String payload = "{";
    payload += "\"monitor_mac\":\"" + String(monitorMac) + "\",";
    payload += "\"inner_temp\":" + String(temp, 2) + ",";
    payload += "\"humidity\":" + String(humidity, 1) + ",";
    if (pressure > 0.0f) {
        payload += "\"pressure\":" + String(pressure, 1) + ",";
    }
    payload += "\"noise\":" + String(zcr, 1) + ",";
    payload += "\"weight\":" + String(weight, 2);
    payload += "}";

    String baseUrl = "https://" + gSupabaseUrl;
    String path = "/rest/v1/hive_meters";

    diagAdd("[SUPABASE] Adatok küldése: " + baseUrl + path);
    modemDrain(20);

    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(1000);

    modemSerial.println("AT+CSSLCFG=\"sslversion\",1,4");
    modemReadUntilFinal(1000);
    modemSerial.println("AT+CSSLCFG=\"authmode\",1,0");
    modemReadUntilFinal(1000);

    modemSerial.println("AT+SHCONF=\"URL\",\"" + baseUrl + "\"");
    modemReadUntilFinal(1500);
    modemSerial.println("AT+SHCONF=\"BODYLEN\",1024");
    modemReadUntilFinal(1000);
    modemSerial.println("AT+SHCONF=\"HEADERLEN\",500");
    modemReadUntilFinal(1000);
    modemSerial.println("AT+SHCONF=\"SSLPAR\",1");
    modemReadUntilFinal(1000);

    modemSerial.println("AT+SHCONN");
    String rConn = modemReadUntilFinal(6000);
    if (rConn.indexOf("OK") < 0) {
        diagAdd("[SUPABASE] SHCONN hiba a csatlakozáskor.");
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHCHEAD");
    modemReadUntilFinal(500);
    modemSerial.println("AT+SHAHEAD=\"apikey\",\"" + gSupabaseKey + "\"");
    modemReadUntilFinal(500);
    modemSerial.println("AT+SHAHEAD=\"Authorization\",\"Bearer " + gSupabaseKey + "\"");
    modemReadUntilFinal(500);
    modemSerial.println("AT+SHAHEAD=\"Content-Type\",\"application/json\"");
    modemReadUntilFinal(500);
    modemSerial.println("AT+SHAHEAD=\"Prefer\",\"return=minimal\"");
    modemReadUntilFinal(500);

    int len = payload.length();
    modemSerial.print("AT+SHDATA=");
    modemSerial.print(len);
    modemSerial.println(",10000");

    unsigned long start = millis();
    bool promptFound = false;
    while (millis() - start < 3000) {
        if (modemSerial.available()) {
            String line = modemSerial.readStringUntil('\n');
            if (line.indexOf("DOWNLOAD") >= 0) {
                promptFound = true;
                break;
            }
        }
        yield();
    }

    if (!promptFound) {
        diagAdd("[SUPABASE] SHDATA prompt időtúllépés.");
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.print(payload);
    delay(200);
    modemReadUntilFinal(2000);

    modemSerial.println("AT+SHREQ=\"" + path + "\",3");
    String actionResp = modemReadUntilFinal(10000);

    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(1500);

    bool success = (actionResp.indexOf(",201,") >= 0 || actionResp.indexOf(",200,") >= 0 || actionResp.indexOf(",204,") >= 0);

    if (success) {
        diagAdd("[SUPABASE] Telemetria sikeresen felküldve!");
    } else {
        diagAdd("[SUPABASE] Hiba a felküldéskor. Válasz: " + actionResp);
    }

    return success;
}

bool checkSupabaseBossPresence(bool* outLocalVerified) {
    if (outLocalVerified) *outLocalVerified = false;
    if (!gData.active || gSupabaseUrl.length() == 0 || gSupabaseKey.length() == 0) {
        return false;
    }

    String baseUrl = "https://" + gSupabaseUrl;
    String path = "/rest/v1/rpc/is_boss_present";
    String payload = "{\"max_distance_m\":5000}";

    modemDrain(20);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    modemSerial.println("AT+CSSLCFG=\"sslversion\",1,4");
    modemReadUntilFinal(600);
    modemSerial.println("AT+CSSLCFG=\"authmode\",1,0");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONF=\"URL\",\"" + baseUrl + "\"");
    modemReadUntilFinal(1000);
    modemSerial.println("AT+SHCONF=\"BODYLEN\",512");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"HEADERLEN\",500");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"SSLPAR\",1");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONN");
    String rConn = modemReadUntilFinal(5000);
    if (rConn.indexOf("OK") < 0) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHCHEAD");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"apikey\",\"" + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Authorization\",\"Bearer " + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Content-Type\",\"application/json\"");
    modemReadUntilFinal(400);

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
        yield();
    }
    if (!promptFound) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.print(payload);
    delay(150);
    modemReadUntilFinal(1500);

    modemSerial.println("AT+SHREQ=\"" + path + "\",3");
    String actionResp = modemReadUntilFinal(6000);
    if (actionResp.indexOf(",200,") < 0) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHREAD=0,256");
    String bodyResp = modemReadUntilFinal(2500);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    bool present = (bodyResp.indexOf("\"present\":true") >= 0 || bodyResp.indexOf("\"present\": true") >= 0);
    if (present && outLocalVerified) {
        *outLocalVerified = (bodyResp.indexOf("\"local_verified\":true") >= 0 || bodyResp.indexOf("\"local_verified\": true") >= 0);
    }
    return present;
}

bool syncAuthorizedBleKeysFromSupabase() {
    if (!gData.active || gSupabaseUrl.length() == 0 || gSupabaseKey.length() == 0) {
        return false;
    }

    String baseUrl = "https://" + gSupabaseUrl;
    String path = "/rest/v1/rpc/get_active_ble_keys";
    String payload = "{\"client_ver\":" + String(getAuthorizedBleKeysVersion()) + "}";

    modemDrain(20);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    modemSerial.println("AT+CSSLCFG=\"sslversion\",1,4");
    modemReadUntilFinal(600);
    modemSerial.println("AT+CSSLCFG=\"authmode\",1,0");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONF=\"URL\",\"" + baseUrl + "\"");
    modemReadUntilFinal(1000);
    modemSerial.println("AT+SHCONF=\"BODYLEN\",1024");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"HEADERLEN\",500");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"SSLPAR\",1");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONN");
    String rConn = modemReadUntilFinal(5000);
    if (rConn.indexOf("OK") < 0) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHCHEAD");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"apikey\",\"" + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Authorization\",\"Bearer " + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Content-Type\",\"application/json\"");
    modemReadUntilFinal(400);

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
        yield();
    }
    if (!promptFound) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.print(payload);
    delay(150);
    modemReadUntilFinal(1500);

    modemSerial.println("AT+SHREQ=\"" + path + "\",3");
    String actionResp = modemReadUntilFinal(6000);
    if (actionResp.indexOf(",200,") < 0) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHREAD=0,1024");
    String bodyResp = modemReadUntilFinal(3000);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    return applyAuthorizedBleKeysJsonPayload(bodyResp);
}

bool syncStaticBleKeyFromSupabase() {
    if (!gData.active || gSupabaseUrl.length() == 0 || gSupabaseKey.length() == 0) {
        return false;
    }

    String baseUrl = "https://" + gSupabaseUrl;
    String path = "/rest/v1/apiary_presence?device_id=eq.STATIC_BLE_KEY&select=owner_label&limit=1";

    modemDrain(20);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    modemSerial.println("AT+CSSLCFG=\"sslversion\",1,4");
    modemReadUntilFinal(600);
    modemSerial.println("AT+CSSLCFG=\"authmode\",1,0");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONF=\"URL\",\"" + baseUrl + "\"");
    modemReadUntilFinal(1000);
    modemSerial.println("AT+SHCONF=\"BODYLEN\",512");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"HEADERLEN\",500");
    modemReadUntilFinal(600);
    modemSerial.println("AT+SHCONF=\"SSLPAR\",1");
    modemReadUntilFinal(600);

    modemSerial.println("AT+SHCONN");
    String rConn = modemReadUntilFinal(5000);
    if (rConn.indexOf("OK") < 0) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHCHEAD");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"apikey\",\"" + gSupabaseKey + "\"");
    modemReadUntilFinal(400);
    modemSerial.println("AT+SHAHEAD=\"Authorization\",\"Bearer " + gSupabaseKey + "\"");
    modemReadUntilFinal(400);

    // HTTP GET (1)
    modemSerial.println("AT+SHREQ=\"" + path + "\",1");
    String actionResp = modemReadUntilFinal(6000);
    if (actionResp.indexOf(",200,") < 0) {
        modemSerial.println("AT+SHDISC");
        return false;
    }

    modemSerial.println("AT+SHREAD=0,512");
    String bodyResp = modemReadUntilFinal(2500);
    modemSerial.println("AT+SHDISC");
    modemReadUntilFinal(800);

    int jsonStart = bodyResp.indexOf('[');
    int jsonEnd = bodyResp.lastIndexOf(']');
    if (jsonStart < 0 || jsonEnd <= jsonStart) {
        return false;
    }

    String jsonPayload = bodyResp.substring(jsonStart, jsonEnd + 1);
    JsonDocument doc;
    if (deserializeJson(doc, jsonPayload) == DeserializationError::Ok &&
        doc.is<JsonArray>() && doc.size() > 0) {
        String remoteKey = doc[0]["owner_label"] | "";
        remoteKey.trim();
        if (remoteKey.length() >= 6) {
            if (remoteKey != getBossSecret()) {
                saveBossSecret(remoteKey);
                diagAdd("[SUPABASE] Friss fix BLE kulcs szinkronizálva a monitorokhoz.");
            }
            return true;
        }
    }
    return false;
}

void supabaseSyncLoop() {
    static bool sInitialKeysSynced = false;
    static unsigned long sLastUploadedNodeSeen[MAX_RADIO_NODES] = {0};
    if (!gData.active) return;

    if (!sInitialKeysSynced) {
        sInitialKeysSynced = true;
        gLastSupabaseSync = millis();
        syncStaticBleKeyFromSupabase();
        syncAuthorizedBleKeysFromSupabase();
        return;
    }

    if (millis() - gLastSupabaseSync < 300000UL) return; 
    gLastSupabaseSync = millis();

    // Szokásos jelentéskor lerántjuk a kézzel frissíthető fix BLE kulcsot és a kulcslistát a Supabase-ből,
    // hogy a következő monitor-jelentéseknél (comm_ack) minden kaptármonitor megkapja!
    syncStaticBleKeyFromSupabase();
    syncAuthorizedBleKeysFromSupabase();

    // KIZÁRÓLAG a ténylegesen bejelentkezett, valós kaptármonitorok friss méréseit küldjük fel
    // (nincs beégetett "AA:BB:CC:DD:EE:01" mű-telemetria feltöltés!).
    for (int i = 0; i < gRadioNodeCount && i < MAX_RADIO_NODES; i++) {
        const RadioNodeState& node = gRadioNodes[i];
        if (node.macAddress.length() == 0 || node.lastSeen == 0) continue;
        if (node.lastSeen == sLastUploadedNodeSeen[i]) continue;

        if (sendTelemetryToSupabase(node.macAddress.c_str(),
                                    node.tempInt,
                                    node.humidity,
                                    0.0f,
                                    0.0f,
                                    0.0f)) {
            sLastUploadedNodeSeen[i] = node.lastSeen;
        }
    }
}

#endif