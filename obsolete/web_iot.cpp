#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_SERVER

#include <Arduino.h>
#include <ESPAsyncWebServer.h>
#include <Preferences.h>
#include "web_iot.h"
#include "web_common.h"
#include "web_theme.h"
#include "NtfyClient.h"
#include "modem_mgr.h"
#include "syrup_manager.h"
#include "ble_comm.h"

extern AsyncWebServer server;
extern NtfyClient ntfy;
extern ModemState gModem;
extern String modemBusyReason();

String gReportTimes = "";
bool gNtfySendDone = false;
String gNtfySendResult = "";

// Riasztási beállítások
bool gWeatherAlert = true; 
int gWindAlertThreshold = 60; // km/h
int gRainAlertThreshold = 20; // mm/h
int gWeatherAlertPrio = 5;    // Ntfy prioritás vihar esetén

String loadReportConfig() {
    gReportTimes = "19:00"; 
    
    Preferences prefs;
    prefs.begin("iot_cfg", true);
    gWeatherAlert = prefs.getBool("weather_alert", true);
    gWindAlertThreshold = prefs.getInt("wind_th", 60);
    gRainAlertThreshold = prefs.getInt("rain_th", 20);
    gWeatherAlertPrio = prefs.getInt("weather_prio", 5);
    prefs.end();
    
    return gReportTimes;
}

void checkAndSendScheduledReport() {}

void handleIot(AsyncWebServerRequest *request) {
    if (!checkPinGuard(request)) return;
    String html = htmlHead("IoT", "3");

    html += "<style>";
    html += ".switch { position: relative; display: inline-block; width: 60px; height: 34px; }";
    html += ".switch input { opacity: 0; width: 0; height: 0; }";
    html += ".slider { position: absolute; cursor: pointer; top: 0; left: 0; right: 0; bottom: 0; background-color: #dc2626; transition: .4s; border-radius: 34px; }";
    html += ".slider:before { position: absolute; content: \"\"; height: 26px; width: 26px; left: 4px; bottom: 4px; background-color: white; transition: .4s; border-radius: 50%; }";
    html += "input:checked + .slider { background-color: #16a34a; }"; 
    html += "input:checked + .slider:before { transform: translateX(26px); }";
    html += ".thresh-row { display: flex; align-items: center; justify-content: space-between; margin-top: 10px; }";
    html += ".thresh-input { width: 80px; padding: 5px; text-align: center; }";
    html += "</style>";

    html += R"script(<script>
    function sendAjaxNtfy(type) {
        var isStorm = (type === 'storm');
        var btnId = isStorm ? 'stormBtn' : 'ntfyBtn';
        var resId = isStorm ? 'stormResult' : 'ntfyResult';
        var prioVal = isStorm ? document.getElementById('weatherPrio').value : 3;
        
        var customMsg = '';
        if (!isStorm) {
            var inputEl = document.getElementById('customNtfyMsg');
            if (inputEl) customMsg = inputEl.value;
        } else {
            customMsg = document.getElementById('customStormMsg').value;
        }
        
        var btn = document.getElementById(btnId);
        var res = document.getElementById(resId);
        
        btn.disabled = true;
        res.style.display = 'block';
        res.innerHTML = '<span style="color:var(--txt2)">⏳ Küldés folyamatban...</span>';
        
        window.currentNtfyBtn = btn;
        window.currentNtfyRes = res;
        
        var formData = new FormData();
        formData.append('prio', prioVal);
        if (isStorm) formData.append('storm', '1');
        formData.append('msg', customMsg);

        fetch('/ntfysend', {
            method: 'POST',
            body: formData
        })
        .then(function(r){ return r.json(); })
        .then(function(d){
            if(d.error) {
                res.innerHTML = '<span style="color:var(--err)">' + d.error + '</span>';
                btn.disabled = false;
            } else {
                ntfyPoll(); 
            }
        }).catch(function(e){
            res.innerHTML = '<span style="color:var(--err)">Hálózati hiba!</span>';
            btn.disabled = false;
        });
    }
    
    function ntfyPoll(){
        fetch('/ntfypoll')
        .then(function(r){ return r.json(); })
        .then(function(d){
            if(!d.done){
                setTimeout(ntfyPoll, 1000);
                return;
            }
            var res = window.currentNtfyRes;
            var btn = window.currentNtfyBtn;
            if(btn) btn.disabled = false;
            if(d.ok){
                res.innerHTML = '<span style="color:var(--ok)">✓ Üzenet sikeresen elküldve!</span>';
            } else {
                res.innerHTML = '<span style="color:var(--err)">✕ Hiba: ' + d.error + '</span>';
            }
        }).catch(function(){ setTimeout(ntfyPoll, 1500); });
    }
    </script>)script";

    // --- IDŐJÁRÁS RIASZTÁSOK CSEMPE ---
    html += "<div class='card wide'><h2>🌩️ Időjárás Riasztások</h2>";
    html += "<p class='hint'>Lokális szenzoradatok alapján indított azonnali értesítések.</p>";
    html += "<form action='/api/save_iot' method='POST'>";
    
    html += "<div style='display:flex; align-items:center; margin-bottom: 15px;'>";
    html += "<label class='switch'>";
    html += "<input type='checkbox' name='weather_alert' value='1'" + String(gWeatherAlert ? " checked" : "") + ">";
    html += "<span class='slider'></span>";
    html += "</label>";
    html += "<span style='margin-left: 10px; font-weight: bold;'>Riasztások engedélyezése</span>";
    html += "</div>";

    html += "<div class='thresh-row'>";
    html += "<label>Széllökés küszöb (km/h):</label>";
    html += "<input type='number' name='wind_th' class='thresh-input' value='" + String(gWindAlertThreshold) + "' min='0' max='150'>";
    html += "</div>";

    html += "<div class='thresh-row'>";
    html += "<label>Eső intenzitás (mm/h):</label>";
    html += "<input type='number' name='rain_th' class='thresh-input' value='" + String(gRainAlertThreshold) + "' min='0' max='100'>";
    html += "</div>";

    // Prioritás kiválasztó a viharriasztáshoz
    html += "<div class='thresh-row' style='margin-bottom: 20px; align-items: flex-start;'>";
    html += "<label style='margin-top:8px;'>Ntfy prioritás:</label>";
    html += "<select name='weather_prio' id='weatherPrio' class='sec' style='width:auto; padding:5px;'>";
    html += "<option value='3'" + String(gWeatherAlertPrio == 3 ? " selected" : "") + ">3 - Normál</option>";
    html += "<option value='4'" + String(gWeatherAlertPrio == 4 ? " selected" : "") + ">4 - Magas</option>";
    html += "<option value='5'" + String(gWeatherAlertPrio == 5 ? " selected" : "") + ">5 - Max (DND áttörés)</option>";
    html += "</select>";
    html += "</div>";

    html += "<button type='submit' class='pri' style='width:100%; padding:10px;'>💾 Beállítások Mentése</button>";
    html += "</form>";

    // Viharriasztás teszt gomb és egyedi üzenet mező
    html += "<hr style='margin: 20px 0; border: 0; border-top: 1px solid var(--bg2);'>";
    html += "<label>Egyedi viharriasztás szöveg:</label>";
    html += "<input type='text' id='customStormMsg' value='⚠️⛈️⚡⚡ Vihar közeledik a kaptárakhoz! ⚡⚡⛈️' style='width:100%; margin-bottom:10px;'>";
    html += "<button id='stormBtn' type='button' class='sec' style='width:100%; padding:10px; border-color:#ca8a04; color:#ca8a04; font-weight:bold;' onclick=\"sendAjaxNtfy('storm')\">⛈️ Viharriasztás Teszt Küldése</button>";
    html += "<div id='stormResult' style='margin-top:10px; font-weight:bold; display:none;'></div>";
    
    html += "</div>";

    // --- ALAP NTFY TESZT CSEMPE ---
    html += "<div class='card wide'><h2>ntfy.sh Értesítések</h2>";
    html += "<p class='hint'>Írd be az alábbi mezőbe az egyedi üzenetet, amit tesztként el szeretnél küldeni:</p>";
    html += "<label>Tesztüzenet szövege:</label>";
    html += "<input type='text' id='customNtfyMsg' value='Sikeres szerver tesztüzenet!' style='width:100%; margin-bottom:10px;'>";
    html += "<button id='ntfyBtn' type='button' class='sec' onclick=\"sendAjaxNtfy('normal')\">📱 Egyedi Tesztüzenet Küldése</button>";
    html += "<div id='ntfyResult' style='margin-top:10px; font-weight:bold; display:none;'></div>";
    html += "</div>";
    
    html += htmlFoot();
    request->send(200, "text/html", html);
}

void handleSaveIot(AsyncWebServerRequest *request) {
    gWeatherAlert = request->hasParam("weather_alert", true);
    
    if (request->hasParam("wind_th", true)) {
        gWindAlertThreshold = request->getParam("wind_th", true)->value().toInt();
    }
    if (request->hasParam("rain_th", true)) {
        gRainAlertThreshold = request->getParam("rain_th", true)->value().toInt();
    }
    if (request->hasParam("weather_prio", true)) {
        gWeatherAlertPrio = request->getParam("weather_prio", true)->value().toInt();
    }
    
    Preferences prefs;
    prefs.begin("iot_cfg", false);
    prefs.putBool("weather_alert", gWeatherAlert);
    prefs.putInt("wind_th", gWindAlertThreshold);
    prefs.putInt("rain_th", gRainAlertThreshold);
    prefs.putInt("weather_prio", gWeatherAlertPrio);
    prefs.end();
    
    request->redirect("/iot");
}

void handleSaveNtfy(AsyncWebServerRequest *request) {
    request->redirect("/iot");
}

void handleSaveReport(AsyncWebServerRequest *request) {
    request->redirect("/iot");
}

void handleNtfySend(AsyncWebServerRequest *request) {
    Serial.println("[WEBSERVER] /ntfysend végpont meghívva!");

    if(modemBusyReason().length() > 0) {
        Serial.println("[WEBSERVER] Modem foglalt: " + modemBusyReason());
        request->send(200, "application/json", "{\"error\":\"" + modemBusyReason() + "\"}");
        return;
    }

    bool isStorm = request->hasParam("storm", true);
    int prioVal = 3; 
    
    if (request->hasParam("prio", true)) {
        prioVal = request->getParam("prio", true)->value().toInt();
        if (prioVal < 1) prioVal = 1;
        if (prioVal > 5) prioVal = 5;
    }

    String customMsg = "";
    if (request->hasParam("msg", true)) {
        customMsg = request->getParam("msg", true)->value();
    }

    gNtfySendDone = false;
    gNtfySendResult = "";
    
    String title = isStorm ? "VIHAR RIASZTAS TESZT" : "Teszt Riport";
    String msg = customMsg.length() > 0 ? customMsg : (isStorm ? "⚠️⛈️⚡⚡ Vihar közeledik a kaptárakhoz! ⚡⚡⛈️" : "Sikeres szerver tesztüzenet!");
    
    Serial.println("[WEBSERVER] ntfy.send indítása (Prioritás: " + String(prioVal) + ")...");
    
    bool ok = ntfy.send(msg.c_str(), title.c_str(), (NtfyPriority)prioVal);
    
    Serial.println("[WEBSERVER] ntfy.send visszatérési értéke: " + String(ok ? "SIKER" : "HIBA"));
    
    gNtfySendDone = true;
    if (ok) {
        diagAdd("Teszt ntfy elküldve.");
        request->send(200, "application/json", "{\"error\":\"\",\"started\":true}");
    } else {
        gNtfySendResult = "ntfy küldési hiba";
        diagAdd("Hiba a teszt ntfy küldésekor.");
        request->send(200, "application/json", "{\"error\":\"Nem sikerült elküldeni az értesítést.\"}");
    }
}

void handleNtfyPoll(AsyncWebServerRequest *request) {
    String json = "{";
    json += "\"done\":" + String(gNtfySendDone ? "true" : "false") + ",";
    json += "\"ok\":" + String(gNtfySendDone && gNtfySendResult.length()==0 ? "true" : "false") + ",";
    json += "\"error\":\"" + gNtfySendResult + "\"";
    json += "}";
    request->send(200, "application/json", json);
}

void handleTestReport(AsyncWebServerRequest *request) {
    if (!checkPinGuard(request)) return;
    bool sent = ntfy.send("Ez egy manuális tesztriport a rendszertől.", "Teszt Riport", (NtfyPriority)3);
    if (sent) {
        request->send(200, "text/plain", "Tesztriport sikeresen elküldve!");
    } else {
        request->send(500, "text/plain", "Az ntfy küldés nem sikerült.");
    }
}

// ─── SZIRUP API VÉGPONTOK (AUTO-PÁROSÍTÁS, RETESZ, ÁLLAPOT) ───
void handleSyrupStatus(AsyncWebServerRequest *request) {
    String json = syrupGetStatusJson();
    request->send(200, "application/json", json);
}

void handleSyrupRefillReq(AsyncWebServerRequest *request) {
    if (!request->hasParam("monitor_id", true)) {
        request->send(400, "application/json", "{\"error\":\"Hiányzó monitor_id paraméter\"}");
        return;
    }
    String mId = request->getParam("monitor_id", true)->value();
    String tId = request->hasParam("tank_id", true) ? request->getParam("tank_id", true)->value() : "ABC";
    
    bool ok = syrupRequestRefill(mId.c_str(), tId.c_str());
    String resp = "{\"success\":";
    resp += ok ? "true" : "false";
    resp += ",\"monitor_id\":\"" + mId + "\",\"tank_id\":\"" + tId + "\"}";
    request->send(ok ? 200 : 409, "application/json", resp);
}

void handleSyrupReset(AsyncWebServerRequest *request) {
    String target = "ABC";
    if (request->hasParam("target", true)) {
        target = request->getParam("target", true)->value();
    }
    bool ok = syrupResetInterlock(target.c_str());
    request->send(ok ? 200 : 404, "application/json", ok ? "{\"reset\":true}" : "{\"error\":\"Nem található reteszelt egység\"}");
}

// ─── FŐNI AZONOSÍTÁS & ADAT-ÖSZVÉR HTTP VÉGPONTOK (192.168.4.1 Wi-Fi AP) ───
void handleBossChallenge(AsyncWebServerRequest *request) {
    String json = "{";
    json += "\"status\":\"ok\",";
    json += "\"server\":\"" + getBleServerName() + "\",";
    json += "\"nonce\":\"" + getCurrentBossNonce() + "\",";
    json += "\"boss_present\":" + String(isBossMaintenanceActive() ? "true" : "false") + ",";
    json += "\"remaining_sec\":" + String(getBossMaintenanceRemainingSec());
    json += "}";
    request->send(200, "application/json", json);
}

void handleBossAuthHttp(AsyncWebServerRequest *request) {
    String nonce = request->hasParam("nonce", true) ? request->getParam("nonce", true)->value() : "";
    String hmac = request->hasParam("hmac", true) ? request->getParam("hmac", true)->value() : "";
    uint32_t durMin = request->hasParam("duration_min", true)
        ? (uint32_t)request->getParam("duration_min", true)->value().toInt()
        : 30;
    if (durMin == 0) durMin = 30;

    bool ok = verifyAndActivateBossAuth(nonce, hmac, durMin * 60UL, "wifi_ap_verified");
    String json = "{";
    json += "\"status\":\"" + String(ok ? "ok" : "denied") + "\",";
    json += "\"boss_present\":" + String(isBossMaintenanceActive() ? "true" : "false") + ",";
    json += "\"remaining_sec\":" + String(getBossMaintenanceRemainingSec()) + ",";
    json += "\"nonce\":\"" + getCurrentBossNonce() + "\"";
    json += "}";
    request->send(ok ? 200 : 403, "application/json", json);
}

void handleBossMuleHttp(AsyncWebServerRequest *request) {
    if (!isBossMaintenanceActive() && !checkPinGuard(request)) return;
    request->send(200, "application/json", buildDataMuleJson());
}

void initIotRoutes() {
    server.on("/iot", HTTP_GET, handleIot);
    server.on("/api/save_iot", HTTP_POST, handleSaveIot);
    server.on("/ntfysend", HTTP_POST, handleNtfySend);
    server.on("/ntfypoll", HTTP_GET, handleNtfyPoll);
    server.on("/testreport", HTTP_GET, handleTestReport);

    // Szirup API
    server.on("/api/syrup/status", HTTP_GET, handleSyrupStatus);
    server.on("/api/syrup/refill", HTTP_POST, handleSyrupRefillReq);
    server.on("/api/syrup/reset", HTTP_POST, handleSyrupReset);

    // Főni Jelenlét & Adat-öszvér API (térerő nélküli Wi-Fi AP szinkronhoz is)
    server.on("/api/boss/challenge", HTTP_GET, handleBossChallenge);
    server.on("/api/boss/auth", HTTP_POST, handleBossAuthHttp);
    server.on("/api/boss/mule", HTTP_GET, handleBossMuleHttp);
}

#endif // ROLE_SERVER