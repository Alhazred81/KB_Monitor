/**
 * @file NtfyClient.cpp
 * @brief Push notification and command-polling client over SIM7000G HTTP/HTTPS AT commands.
 *
 * Manages persisted Ntfy configuration in NVS Preferences, publishes alerts via HTTPS POST
 * (enforcing URL/topic sanitization and TLS certificate verification), and polls remote
 * JSON or raw command streams via HTTP GET.
 */

#include "NtfyClient.h"
#include "modem_tls.h"
#include <Preferences.h>

// Default Ntfy settings when NVS configuration is absent.
String gNtfyTopic = "KB_Teszt_20260813_666"; 
String gNtfyServer = "https://ntfy.sh"; 
String gNtfyNickname = ""; 
bool gNtfyStartupMsg = true;

/**
 * @brief Loads Ntfy server, topic, nickname, and startup-alert preferences from NVS.
 */
void loadNtfyConfig() {
  Preferences prefs;
  prefs.begin("ntfy_cfg", true);
  gNtfyServer = prefs.getString("server", "https://ntfy.sh");
  gNtfyTopic = prefs.getString("topic", "KB_Teszt_20260813_666");
  gNtfyNickname = prefs.getString("nickname", "");
  gNtfyStartupMsg = prefs.getBool("startup", true);
  prefs.end();
}

/**
 * @brief Updates global Ntfy settings and persists them to the NVS "ntfy_cfg" namespace.
 */
void saveNtfyConfig(const String& server, const String& topic, const String& nickname, bool startupMsg) {
  gNtfyServer = server;
  gNtfyTopic = topic;
  gNtfyNickname = nickname;
  gNtfyStartupMsg = startupMsg;
  
  Preferences prefs;
  prefs.begin("ntfy_cfg", false);
  prefs.putString("server", gNtfyServer);
  prefs.putString("topic", gNtfyTopic);
  prefs.putString("nickname", gNtfyNickname);
  prefs.putBool("startup", gNtfyStartupMsg);
  prefs.end();
}

/**
 * @brief Constructs an NtfyClient bound to the given modem serial stream.
 */
NtfyClient::NtfyClient(Stream& modemStream, const char* defaultTopic, const char* serverAddress)
    : _modem(modemStream), _lastHttpCode(0), _dbgStream(nullptr) {
}

/**
 * @brief Overrides the global active Ntfy topic when non-null.
 */
void NtfyClient::setTopic(const char* topic) {
    if (topic) {
        gNtfyTopic = topic;
    }
}

/**
 * @brief Writes a diagnostic trace line to the optional debug stream and hardware Serial.
 */
void NtfyClient::logDebug(const String& str) {
    if (_dbgStream) {
        _dbgStream->println("[NTFY] " + str);
    }
    Serial.println("[NTFY-RAW] " + str);
}

/**
 * @brief Discards any unread bytes pending in the modem RX buffer.
 */
void NtfyClient::flushInput() {
    while (_modem.available()) _modem.read();
}

/**
 * @brief Sends an AT command and waits for `expectedResponse`, "ERROR", or timeout.
 *
 * @param cmd AT command string (without trailing newline).
 * @param expectedResponse Substring indicating command success.
 * @param timeoutMs Maximum wait time in milliseconds.
 * @return true if `expectedResponse` was observed before timeout or ERROR.
 */
bool NtfyClient::sendCommand(const String& cmd, const char* expectedResponse, uint32_t timeoutMs) {
    flushInput();
    logDebug("CMD: " + cmd);
    _modem.println(cmd);

    uint32_t start = millis();
    String response = "";
    while (millis() - start < timeoutMs) {
        yield(); 
        while (_modem.available()) {
            char c = _modem.read();
            response += c;
            if (response.indexOf(expectedResponse) != -1) {
                logDebug("RESP OK: " + response);
                return true;
            }
            if (response.indexOf("ERROR") != -1) {
                logDebug("RESP ERR: " + response);
                return false;
            }
        }
        delay(10);
    }
    logDebug("TIMEOUT on: " + cmd);
    return false;
}

/**
 * @brief Sends an AT command that enters bulk data mode and waits for "DOWNLOAD" or '>'.
 *
 * @param cmd AT command string (e.g., AT+HTTPDATA=...).
 * @param timeoutMs Maximum wait time in milliseconds.
 * @return true when the modem signals readiness to receive payload bytes.
 */
bool NtfyClient::waitForPrompt(const String& cmd, uint32_t timeoutMs) {
    flushInput();
    logDebug("CMD (waiting for prompt): " + cmd);
    _modem.println(cmd);

    uint32_t start = millis();
    String response = "";
    while (millis() - start < timeoutMs) {
        yield(); 
        while (_modem.available()) {
            char c = _modem.read();
            response += c;
            if (response.indexOf("DOWNLOAD") != -1 || response.indexOf(">") != -1) {
                logDebug("Prompt received OK");
                return true;
            }
            if (response.indexOf("ERROR") != -1) {
                logDebug("Prompt ERROR received");
                return false;
            }
        }
        delay(10);
    }
    logDebug("Prompt TIMEOUT");
    return false;
}

/**
 * @brief Publishes a notification to the currently configured default Ntfy topic.
 */
bool NtfyClient::send(const char* message, const char* title, NtfyPriority priority) {
    return sendToTopic(gNtfyTopic.c_str(), message, false, title, priority);
}

/**
 * @brief Publishes a notification to a specific topic, optionally updating the default topic.
 */
bool NtfyClient::sendToTopic(const char* topic, const char* message, bool retainTopic, const char* title, NtfyPriority priority) {
    NtfyMessage msg;
    msg.topic = topic;
    msg.message = message;
    msg.title = title;
    msg.priority = priority;
    msg.updateDefaultTopic = retainTopic;
    return publish(msg);
}

/**
 * @brief Executes an HTTPS POST to Ntfy using the SIM7000G AT+HTTP* stack.
 *
 * Enforces HTTPS, strips CR/LF/quote characters to prevent AT command injection,
 * restricts topic characters, percent-encodes the optional title query parameter,
 * configures TLS verification, uploads the payload via AT+HTTPDATA, and parses
 * the +HTTPACTION response status code.
 *
 * @param msg Message descriptor (topic, body, optional title, priority).
 * @param timeoutMs Operation timeout parameter (unused; action waits up to 35 s).
 * @return true if the server returned an HTTP 2xx status code.
 */
bool NtfyClient::publish(const NtfyMessage& msg, uint32_t timeoutMs) {
    String activeTopic = (msg.topic && strlen(msg.topic) > 0) ? String(msg.topic) : gNtfyTopic;

    logDebug("--- NTFY KÜLDÉS INDUL ---");
    logDebug("Cél szerver: " + gNtfyServer);
    logDebug("Cél topic: " + activeTopic);
    logDebug("Üzenet hossza: " + String(msg.message ? strlen(msg.message) : 0) + " karakter");

    if (activeTopic.length() == 0 || !msg.message) {
        logDebug("Hiba: Hiányzik a topic vagy az üzenet!");
        return false;
    }

    if (msg.updateDefaultTopic && msg.topic && strlen(msg.topic) > 0) {
        gNtfyTopic = msg.topic;
    }

    _lastHttpCode = 0;

    String serverToUse = gNtfyServer.length() > 0 ? gNtfyServer : "https://ntfy.sh";
    // SEC-FW-04 & SEC-FW-05: Enforce HTTPS and strip CR/LF/quotes to prevent AT-command injection.
    serverToUse.replace("\r", "");
    serverToUse.replace("\n", "");
    serverToUse.replace("\"", "");
    if (serverToUse.startsWith("http://")) {
        serverToUse = "https://" + serverToUse.substring(7);
    } else if (!serverToUse.startsWith("https://")) {
        serverToUse = "https://" + serverToUse;
    }

    // Allow only alphanumeric, underscore, and hyphen characters in the topic path segment.
    String safeTopic;
    safeTopic.reserve(activeTopic.length());
    for (size_t i = 0; i < activeTopic.length(); i++) {
        char c = activeTopic[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '_' || c == '-') {
            safeTopic += c;
        }
    }
    if (safeTopic.length() == 0) return false;

    String url = serverToUse;
    if (!url.endsWith("/")) url += "/";
    url += safeTopic;

    // Append URL-encoded optional title and priority query parameters.
    bool firstParam = true;
    if (msg.title && strlen(msg.title) > 0) {
        String encodedTitle;
        for (const char* p = msg.title; *p != '\0'; ++p) {
            unsigned char c = static_cast<unsigned char>(*p);
            if (c == ' ') encodedTitle += '+';
            else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                     (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.') {
                encodedTitle += static_cast<char>(c);
            } else if (c >= 0x20 && c != '"' && c != '\\' && c != '&' && c != '#') {
                char hexBuf[4];
                snprintf(hexBuf, sizeof(hexBuf), "%%%02X", c);
                encodedTitle += hexBuf;
            }
        }
        url += (firstParam ? "?" : "&") + String("title=") + encodedTitle;
        firstParam = false;
    }

    if (msg.priority != NtfyPriority::Default) {
        url += (firstParam ? "?" : "&") + String("priority=") + String(static_cast<int>(msg.priority));
        firstParam = false;
    }

    // Reset any lingering HTTP session before initializing a fresh one.
    sendCommand("AT+HTTPTERM", "OK", 1000);

    if (!sendCommand("AT+HTTPINIT", "OK", 3000)) return false;

    sendCommand("AT+HTTPPARA=\"CID\",1", "OK", 2000);

    if (!modemTlsConfigureHttps(0)) {
        sendCommand("AT+HTTPTERM", "OK", 1000);
        return false;
    }
    sendCommand("AT+HTTPPARA=\"SSL\",1", "OK", 2000);
    
    if (!sendCommand("AT+HTTPPARA=\"URL\",\"" + url + "\"", "OK", 2000)) {
        sendCommand("AT+HTTPTERM", "OK", 1000);
        return false;
    }

    sendCommand("AT+HTTPPARA=\"CONTENT\",\"text/plain\"", "OK", 2000);

    // Stage the text body into the modem's HTTP buffer via AT+HTTPDATA.
    String textPayload = String(msg.message);
    size_t payloadLen = textPayload.length();
    
    flushInput();
    String dataCmd = "AT+HTTPDATA=" + String(payloadLen) + ",10000";

    if (!waitForPrompt(dataCmd, 5000)) {
        logDebug("HTTPDATA prompt not received");
        sendCommand("AT+HTTPTERM", "OK", 1000);
        return false;
    }

    delay(100);
    _modem.print(textPayload);
    _modem.flush();
    
    uint32_t dataStart = millis();
    bool dataOk = false;
    String dataResp = "";
    
    while (millis() - dataStart < 5000) {
        yield();
        while (_modem.available()) {
            char c = _modem.read();
            dataResp += c;
        }
        if (dataResp.indexOf("OK") != -1) {
            dataOk = true;
            break;
        }
        if (dataResp.indexOf("ERROR") != -1) {
            break;
        }
        delay(10);
    }
    
    if (!dataOk) {
        dataResp.replace("\r", "<CR>");
        dataResp.replace("\n", "<LF>");
        logDebug("Failed to ingest HTTPDATA. Modem resp: " + dataResp);
        sendCommand("AT+HTTPTERM", "OK", 1000);
        return false;
    }

    flushInput();
    logDebug("Executing AT+HTTPACTION=1 (POST)");
    _modem.println("AT+HTTPACTION=1");

    uint32_t start = millis();
    bool actionCompleted = false;
    uint32_t actionTimeout = 35000;

    while (millis() - start < actionTimeout) {
        delay(20); // Watchdog-friendly delay to prevent WDT resets while waiting for cellular I/O.
        if (_modem.available()) {
            String line = _modem.readStringUntil('\n');
            line.trim();
            if (line.length() > 0) logDebug("RESP: " + line);

            if (line.startsWith("+HTTPACTION:")) {
                int firstComma = line.indexOf(',');
                int secondComma = line.indexOf(',', firstComma + 1);
                if (firstComma != -1 && secondComma != -1) {
                    _lastHttpCode = line.substring(firstComma + 1, secondComma).toInt();
                }
                actionCompleted = true;
                break;
            }
        }
    }

    sendCommand("AT+HTTPTERM", "OK", 2000);

    if (actionCompleted && _lastHttpCode >= 200 && _lastHttpCode < 300) {
        logDebug("ntfy published successfully! HTTP Code: " + String(_lastHttpCode));
        return true;
    }

    logDebug("ntfy publish failed! HTTP Code: " + String(_lastHttpCode));
    return false;
}

/**
 * @brief Reads the HTTP response body from the modem following a completed AT+HTTPACTION.
 *
 * @param timeoutMs Maximum time to wait for the +HTTPREAD payload and final OK.
 * @return Response body lines joined by newline characters.
 */
String NtfyClient::readHttpResponseBody(uint32_t timeoutMs) {
    flushInput();
    logDebug("Executing AT+HTTPREAD");
    _modem.println("AT+HTTPREAD");

    uint32_t start = millis();
    String body = "";
    bool readingBody = false;

    while (millis() - start < timeoutMs) {
        yield();
        if (_modem.available()) {
            String line = _modem.readStringUntil('\n');
            line.trim();

            if (line.startsWith("+HTTPREAD:")) {
                readingBody = true;
                continue;
            }
            if (line == "OK") {
                break;
            }
            if (readingBody && line.length() > 0) {
                if (body.length() > 0) body += "\n";
                body += line;
            }
        }
        delay(10);
    }
    return body;
}

/**
 * @brief Polls an Ntfy topic using the `/json?poll=1` endpoint.
 *
 * @param since Optional Ntfy `since` filter (message ID, timestamp, or duration like "10m").
 * @param topic Topic override, or nullptr/empty to use `gNtfyTopic`.
 * @param timeoutMs Maximum time to wait for AT+HTTPACTION=0 completion.
 * @return Poll result containing success flag, HTTP status code, and raw NDJSON payload.
 */
NtfyPollResult NtfyClient::pollMessages(const char* since, const char* topic, uint32_t timeoutMs) {
    String activeTopic = (topic && strlen(topic) > 0) ? String(topic) : gNtfyTopic;
    NtfyPollResult result;

    if (activeTopic.length() == 0) return result;

    String serverToUse = gNtfyServer.length() > 0 ? gNtfyServer : "https://ntfy.sh";
    bool useSsl = serverToUse.startsWith("https://");

    sendCommand("AT+HTTPTERM", "OK", 1000);
    if (!sendCommand("AT+HTTPINIT", "OK", 3000)) return result;
    sendCommand("AT+HTTPPARA=\"CID\",1", "OK", 2000);
    if (useSsl) {
        modemTlsEnsureCaCert();
        sendCommand("AT+CSSLCFG=\"sslversion\",0,4", "OK", 1500);
        sendCommand("AT+CSSLCFG=\"authmode\",0,1", "OK", 1500);
    }
    sendCommand(useSsl ? "AT+HTTPPARA=\"SSL\",1" : "AT+HTTPPARA=\"SSL\",0", "OK", 2000);

    String url = serverToUse;
    if (!url.endsWith("/")) url += "/";
    url += activeTopic;
    url += "/json?poll=1";
    if (since && strlen(since) > 0) {
        url += "&since=";
        url += since;
    }

    if (!sendCommand("AT+HTTPPARA=\"URL\",\"" + url + "\"", "OK", 2000)) {
        sendCommand("AT+HTTPTERM", "OK", 1000);
        return result;
    }

    flushInput();
    _modem.println("AT+HTTPACTION=0");

    uint32_t start = millis();
    bool actionCompleted = false;
    int dataLen = 0;

    while (millis() - start < timeoutMs) {
        yield();
        if (_modem.available()) {
            String line = _modem.readStringUntil('\n');
            line.trim();

            if (line.startsWith("+HTTPACTION:")) {
                int firstComma = line.indexOf(',');
                int secondComma = line.indexOf(',', firstComma + 1);
                if (firstComma != -1 && secondComma != -1) {
                    _lastHttpCode = line.substring(firstComma + 1, secondComma).toInt();
                    dataLen = line.substring(secondComma + 1).toInt();
                }
                actionCompleted = true;
                break;
            }
        }
        delay(10);
    }

    result.httpCode = _lastHttpCode;
    if (actionCompleted && _lastHttpCode >= 200 && _lastHttpCode < 300) {
        if (dataLen > 0) {
            result.rawPayload = readHttpResponseBody(5000);
        }
        result.success = true;
    }

    sendCommand("AT+HTTPTERM", "OK", 2000);
    return result;
}

/**
 * @brief Polls an Ntfy topic using the `/raw?poll=1` endpoint for plain-text messages.
 *
 * @param since Optional Ntfy `since` filter.
 * @param topic Topic override, or nullptr/empty to use `gNtfyTopic`.
 * @param timeoutMs Maximum time to wait for AT+HTTPACTION=0 completion.
 * @return Poll result containing success flag, HTTP status code, and raw text body.
 */
NtfyPollResult NtfyClient::pollRaw(const char* since, const char* topic, uint32_t timeoutMs) {
    String activeTopic = (topic && strlen(topic) > 0) ? String(topic) : gNtfyTopic;
    NtfyPollResult result;

    if (activeTopic.length() == 0) return result;

    String serverToUse = gNtfyServer.length() > 0 ? gNtfyServer : "https://ntfy.sh";
    bool useSsl = serverToUse.startsWith("https://");

    sendCommand("AT+HTTPTERM", "OK", 1000);
    if (!sendCommand("AT+HTTPINIT", "OK", 3000)) return result;
    sendCommand("AT+HTTPPARA=\"CID\",1", "OK", 2000);
    if (useSsl) {
        modemTlsEnsureCaCert();
        sendCommand("AT+CSSLCFG=\"sslversion\",0,4", "OK", 1500);
        sendCommand("AT+CSSLCFG=\"authmode\",0,1", "OK", 1500);
    }
    sendCommand(useSsl ? "AT+HTTPPARA=\"SSL\",1" : "AT+HTTPPARA=\"SSL\",0", "OK", 2000);

    String url = serverToUse;
    if (!url.endsWith("/")) url += "/";
    url += activeTopic;
    url += "/raw?poll=1";
    if (since && strlen(since) > 0) {
        url += "&since=";
        url += since;
    }

    if (!sendCommand("AT+HTTPPARA=\"URL\",\"" + url + "\"", "OK", 2000)) {
        sendCommand("AT+HTTPTERM", "OK", 1000);
        return result;
    }

    flushInput();
    _modem.println("AT+HTTPACTION=0");

    uint32_t start = millis();
    bool actionCompleted = false;
    int dataLen = 0;

    while (millis() - start < timeoutMs) {
        yield();
        if (_modem.available()) {
            String line = _modem.readStringUntil('\n');
            line.trim();

            if (line.startsWith("+HTTPACTION:")) {
                int firstComma = line.indexOf(',');
                int secondComma = line.indexOf(',', firstComma + 1);
                if (firstComma != -1 && secondComma != -1) {
                    _lastHttpCode = line.substring(firstComma + 1, secondComma).toInt();
                    dataLen = line.substring(secondComma + 1).toInt();
                }
                actionCompleted = true;
                break;
            }
        }
        delay(10);
    }

    result.httpCode = _lastHttpCode;
    if (actionCompleted && _lastHttpCode >= 200 && _lastHttpCode < 300) {
        if (dataLen > 0) {
            result.rawPayload = readHttpResponseBody(5000);
        }
        result.success = true;
    }

    sendCommand("AT+HTTPTERM", "OK", 2000);
    return result;
}