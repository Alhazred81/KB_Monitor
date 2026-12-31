/**
 * @file diag_log.cpp
 * @brief Thread-safe, fixed-capacity diagnostic ring buffer.
 *
 * Provides a lock-protected, heap-free circular log buffer shared between
 * Core 0 (NimBLE/Wi-Fi/modem worker) and Core 1 (main loopTask) so that
 * diagnostic events can be recorded and dumped safely without race conditions
 * or dynamic memory fragmentation.
 */

#include "diag_log.h"
#include <freertos/FreeRTOS.h>
#include <freertos/portmacro.h>

#define DIAG_MAX 30
#define DIAG_LINE_CAP 160

// STAB-FW-03: Fixed-size, heap-allocation-free ring buffer guarded by a portMUX_TYPE
// spinlock to eliminate race conditions between Core 0 (NimBLE/Wi-Fi) and Core 1 (loopTask).
static char s_diagRing[DIAG_MAX][DIAG_LINE_CAP];
static int s_diagHead = 0;
static int s_diagCount = 0;
static portMUX_TYPE s_diagMux = portMUX_INITIALIZER_UNLOCKED;

/**
 * @brief Appends a diagnostic message to the circular buffer and prints it to Serial.
 *
 * Truncates lines exceeding DIAG_LINE_CAP - 1 characters and overwrites the oldest
 * entry once DIAG_MAX entries are stored. Thread-safe across FreeRTOS cores.
 *
 * @param line Diagnostic message to record.
 */
void diagAdd(const String& line) {
    Serial.println("[DIAG] " + line);
    portENTER_CRITICAL(&s_diagMux);
    strncpy(s_diagRing[s_diagHead], line.c_str(), DIAG_LINE_CAP - 1);
    s_diagRing[s_diagHead][DIAG_LINE_CAP - 1] = '\0';
    s_diagHead = (s_diagHead + 1) % DIAG_MAX;
    if (s_diagCount < DIAG_MAX) {
        s_diagCount++;
    }
    portEXIT_CRITICAL(&s_diagMux);
}

/**
 * @brief Returns all buffered diagnostic lines in chronological order.
 *
 * Takes a stack snapshot under the spinlock before assembling the output String
 * outside the critical section to minimize interrupt/scheduler latency.
 *
 * @return Newline-delimited diagnostic log text.
 */
String diagDump() {
    char snapshot[DIAG_MAX][DIAG_LINE_CAP];
    int count = 0;
    int start = 0;

    // Copy ring entries in oldest-to-newest order under the spinlock.
    portENTER_CRITICAL(&s_diagMux);
    count = s_diagCount;
    start = (s_diagCount < DIAG_MAX) ? 0 : s_diagHead;
    for (int i = 0; i < count; i++) {
        memcpy(snapshot[i], s_diagRing[(start + i) % DIAG_MAX], DIAG_LINE_CAP);
    }
    portEXIT_CRITICAL(&s_diagMux);

    // Build the combined log string outside the critical section.
    String out;
    out.reserve(count * 80 + 16);
    for (int i = 0; i < count; i++) {
        out += snapshot[i];
        out += '\n';
    }
    return out;
}
