/**
 * @file modem_utils.h
 * @brief Low-level AT serial stream helpers, error parsers, and signal diagnostics.
 *
 * Provides UART buffer draining, bounded AT response reading, +CMS/+CME error
 * code extraction, human-readable CMS error mapping, and CSQ signal hints.
 */

//modem_utils.h

#pragma once

#include <Arduino.h>

/**
 * @brief Discards any unread bytes arriving on modemSerial for the given duration.
 * @param ms Drain window in milliseconds (default 80 ms).
 */
void modemDrain(unsigned long ms = 80);

/**
 * @brief Reads from modemSerial (capped at 2048 bytes) until a final AT result
 *        token (OK, ERROR, +CMS/+CME ERROR, NO CARRIER, BUSY, etc.) or timeout.
 * @param timeoutMs Maximum time to wait in milliseconds.
 * @param stopAtPrompt If true, also stops immediately on '>' prompt (used for SMS/data input).
 * @return Trimmed AT response string.
 */
String modemReadUntilFinal(unsigned long timeoutMs, bool stopAtPrompt = false);

/**
 * @brief Extracts the numeric error code following a token (e.g., "+CMS ERROR").
 * @param resp Raw AT response text.
 * @param token Substring to locate before the ':' delimiter.
 * @return Parsed integer error code, or -1 if the token/colon is absent.
 */
int parseAtErrorCode(const String& resp, const String& token);

/**
 * @brief Maps a 3GPP +CMS ERROR numeric code to a descriptive diagnostic message.
 * @param code Numeric CMS error code.
 * @return Human-readable explanation string (including SMSC guidance for code 500).
 */
String cmsErrorText(int code);

/**
 * @brief Samples modem.getSignalQuality(), updates gModem.signalQuality, and returns
 *        a short textual summary of the current GSM/LTE signal level.
 * @return Signal quality description string.
 */
String signalHint();
