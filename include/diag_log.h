/**
 * @file diag_log.h
 * @brief Thread-safe, fixed-size diagnostic ring buffer for serial and WebUI logging.
 *
 * Uses a static 30-entry circular buffer protected by a FreeRTOS spinlock
 * (portMUX_TYPE) so Core 0 (NimBLE/Wi-Fi) and Core 1 (loopTask) can append
 * diagnostic messages safely without heap fragmentation or race conditions.
 */

#pragma once
#include <Arduino.h>

/**
 * @brief Prints a diagnostic line to Serial with "[DIAG] " prefix and appends it
 *        to the fixed-size circular ring buffer (truncating at 159 chars).
 * @param line Diagnostic message text to record.
 */
void diagAdd(const String& line);

/**
 * @brief Takes a spinlock-protected snapshot of the ring buffer and returns all
 *        stored diagnostic lines concatenated in chronological order.
 * @return Newline-delimited diagnostic log string.
 */
String diagDump();