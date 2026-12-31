/**
 * @file modem_utils.cpp
 * @brief Low-level AT command UART helpers, error decoders, and signal diagnostics.
 *
 * Provides serial RX draining, bounded final-response parsing for AT commands,
 * 3GPP CMS error code translation, and CSQ signal quality human-readable hints.
 */

#include "modem_utils.h"
#include "modem_mgr.h"

/**
 * @brief Drains and discards any pending bytes on the modem UART for a fixed window.
 *
 * Used before issuing a new AT command to prevent stale URCs or leftover responses
 * from polluting the next command's response parsing.
 *
 * @param ms Duration in milliseconds to keep draining incoming bytes.
 */
void modemDrain(unsigned long ms) {
  unsigned long start = millis();
  while(millis() - start < ms) {
    while(modemSerial.available()) modemSerial.read();
    yield();
  }
}

/**
 * @brief Reads from the modem UART until a standard final AT result code or timeout.
 *
 * Caps buffered output at MAX_AT_RESP_LEN to guard heap memory against runaway
 * responses, and stops early on OK, ERROR, CME/CMS errors, call-termination tokens,
 * or optionally the '>' input prompt.
 *
 * @param timeoutMs Maximum time to wait for a final response in milliseconds.
 * @param stopAtPrompt If true, returns immediately when '>' is detected (e.g., SMS body entry).
 * @return Trimmed response string accumulated from the modem serial port.
 */
String modemReadUntilFinal(unsigned long timeoutMs, bool stopAtPrompt) {
  static constexpr size_t MAX_AT_RESP_LEN = 2048;
  String resp = "";
  resp.reserve(256);
  unsigned long start = millis();
  unsigned long lastByte = millis();
  while(millis() - start < timeoutMs) {
    while(modemSerial.available()) {
      char c = (char)modemSerial.read();
      if (resp.length() < MAX_AT_RESP_LEN) {
        resp += c;
      }
      lastByte = millis();
    }
    if(stopAtPrompt && resp.indexOf('>') >= 0) break;
    // Check for standard AT final result codes and call-state URCs.
    if(resp.indexOf("\r\nOK\r\n") >= 0 || resp.indexOf("\nOK\r\n") >= 0 ||
       resp.indexOf("\r\nERROR\r\n") >= 0 || resp.indexOf("\nERROR\r\n") >= 0 ||
       resp.indexOf("+CMS ERROR") >= 0 || resp.indexOf("+CME ERROR") >= 0 ||
       resp.indexOf("NO CARRIER") >= 0 || resp.indexOf("BUSY") >= 0 ||
       resp.indexOf("NO ANSWER") >= 0 || resp.indexOf("NO DIALTONE") >= 0) break;
    yield();
  }
  resp.trim();
  return resp;
}

/**
 * @brief Extracts the numeric error code following a "+CME ERROR" or "+CMS ERROR" token.
 *
 * @param resp Full AT response string.
 * @param token Error prefix to locate (e.g. "+CMS ERROR").
 * @return Parsed integer error code, or -1 if the token/colon is absent.
 */
int parseAtErrorCode(const String& resp, const String& token) {
  int p = resp.indexOf(token);
  if(p < 0) return -1;
  int c = resp.indexOf(':', p);
  if(c < 0) return -1;
  return resp.substring(c + 1).toInt();
}

/**
 * @brief Translates a 3GPP TS 27.005 +CMS ERROR numeric code into a diagnostic message.
 *
 * @param code Numeric CMS error code returned by the modem.
 * @return Human-readable Hungarian diagnostic explanation for the UI/logs.
 */
String cmsErrorText(int code) {
  switch(code) {
    case 8: return "Operator altal tiltott SMS kuldes.";
    case 21: return "Rovid uzenet atvitele elutasitva.";
    case 27: return "Celallomas nem mukodik vagy nem elerheto.";
    case 28: return "Ervenytelen vagy hibas telefonszam-formatum.";
    case 38: return "Halozati hiba.";
    case 41: return "Atmeneti halozati hiba.";
    case 42: return "Halozati torlodas.";
    case 50: return "A kert SMS szolgaltatas nincs elofizetve.";
    case 95: return "Ervenytelen uzenet.";
    case 96: return "Kotelezo informacio hianyzik.";
    case 111: return "Protokollhiba.";
    case 300: return "ME hiba: a modem nem tudta vegrehajtani a muveletet.";
    case 302: return "Muvelet nem engedelyezett.";
    case 304: return "Ervenytelen PDU parameter.";
    case 305: return "Ervenytelen szoveges mod parameter.";
    case 310: return "Nincs SIM kartya.";
    case 311: return "SIM PIN szukseges.";
    case 313: return "SIM hiba.";
    case 314: return "SIM foglalt.";
    case 316: return "SIM PUK szukseges.";
    case 320: return "Memoria hiba.";
    case 322: return "Memoria megtelt.";
    case 330: return "SMSC cim ismeretlen.";
    case 331: return "Nincs halozati szolgaltatas.";
    case 332: return "Halozati timeout.";
    case 500: return "Ismeretlen modemhiba (generikus CMS 500-as kod). Ez a gyakorlatban "
                      "leggyakrabban az SMSC (SMS-kozpont) szamaval fugg ossze - vagy hianyzik "
                      "a SIM-en, vagy hibas formatumu. Ellenorizd az SMSC szamot a SMS oldalon. "
                      "Telekom Domino eseten a hivatalos uzenetkozpont-szam: +36309888000.";
    case 512: return "SIM nincs kesz.";
    case 514: return "Ervenytelen telefonszam vagy parameter.";
    case 515: return "Modem foglalt.";
    default: return "Nem ismert CMS kod.";
  }
}

/**
 * @brief Queries modem CSQ signal quality, updates global state, and returns a status hint.
 *
 * @return Human-readable signal quality summary string.
 */
String signalHint() {
  int csq = modem.getSignalQuality();
  gModem.signalQuality = csq;

  if(csq == 99)
    return "Jelerosseg ismeretlen (CSQ=99).";

  if(csq <= 0)
    return "Nincs hasznalhato GSM jel (CSQ=" + String(csq) + ").";

  if(csq < 7)
    return "Gyenge GSM jel (CSQ=" + String(csq) + "/31).";

  return "GSM jel: CSQ=" + String(csq) + "/31.";
}