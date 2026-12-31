/**
 * @file modem_types.h
 * @brief Shared runtime, SIM, call, and initialization state types for the SIM7000G modem.
 */

// modem_types.h
#pragma once

#include <Arduino.h>

/**
 * @brief Holds live operational status, SIM identity, initialization progress,
 *        and SMS diagnostics for the SIM7000G cellular modem.
 */
struct ModemState {
  // ─── Core Power, SIM, Registration & Call Flags ──────────────────────────
  bool    powered     = false;       ///< True after modem power-on sequence succeeds
  bool    ready       = false;       ///< True once modemInit() completes all phases
  bool    registered  = false;       ///< True when registered on cellular network
  bool    pinOk       = false;       ///< True if SIM is unlocked / PIN verified
  bool    callActive  = false;       ///< True while an outgoing voice alert call is in progress
  int     ringCount   = 0;           ///< Number of RING/ringback indications observed in current call
  unsigned long callStart = 0;       ///< millis() when the current call started (for 60 s timeout)
  String  simCCID     = "";          ///< SIM card ICCID identifier
  String  simIMEI     = "";          ///< Modem IMEI hardware identifier
  String  operatorName= "";          ///< Registered carrier name / MCC-MNC
  int     signalQuality = 0;         ///< CSQ signal strength (0..31, 99 = unknown)
  String  netType     = "";          ///< Active RAT label (GSM, GPRS, EGPRS, LTE-M, NB-IoT)
  String  lastError   = "";          ///< Last human-readable modem error description

  // ─── Boot & UART Diagnostics ─────────────────────────────────────────────
  unsigned long bootTime = 0;        ///< millis() timestamp recorded at modem boot
  int     initAttempts   = 0;        ///< Total modemInit() invocation count
  bool    uartResponding = false;    ///< True if modem replied to AT commands over UART

  // ─── Live Initialization Progress (displayed in WebUI across restarts) ───
  bool    initInProgress = false;    ///< True while modemInit() is actively running
  String  initPhase      = "";       ///< Text description of the current initialization step
  int     initPhaseNum   = 0;        ///< Numeric initialization step index (0..5)
  static const int INIT_PHASE_MAX = 5; ///< Total number of phases in modemInit()

  // ─── SMS Service Center Diagnostics ──────────────────────────────────────
  String  smscNumber     = "";       ///< Current AT+CSCA? result (empty if not yet queried)
  bool    smscChecked    = false;    ///< True once SMSC number has been queried
  unsigned long smscCheckedAt = 0;   ///< millis() timestamp of last SMSC query
};