/**
 * @file can_comm.cpp
 * @brief Wired CAN (ESP32 TWAI) bus and TJA1043T/1 transceiver power management.
 *
 * Implements initialization, wake-up pulse (WUP) transmission, telemetry polling,
 * frame reception, and bus-off recovery over a 125 kbps wired CAN bus. Supports
 * both server-side telemetry aggregation into the RAM node cache and client-side
 * hardware power-down via the TJA1043 INH pin.
 */

#include "can_comm.h"
#include "connections.h"
#include "diag_log.h"

// ─── TJA1043T/1 Mode Control ────────────────────────────────

/**
 * @brief Switches the TJA1043T/1 CAN transceiver into Normal operating mode.
 *
 * Sets PIN_CAN_EN and PIN_CAN_STB HIGH so the transceiver drives its INH output
 * active (keeping the board voltage regulator enabled) and waits 100 us to stabilize.
 */
void tja1043SetNormalMode() {
    pinMode(PIN_CAN_EN, OUTPUT);
    pinMode(PIN_CAN_STB, OUTPUT);
    
    // Normal Mode: EN = HIGH, STB_N = HIGH -> TJA1043 enables the INH output (power stays on).
    digitalWrite(PIN_CAN_EN, HIGH);
    digitalWrite(PIN_CAN_STB, HIGH);
    delayMicroseconds(100); // Transceiver stabilization delay
}

/**
 * @brief Commands the TJA1043T/1 into Go-to-Sleep mode to power off the ESP32.
 *
 * Stops and uninstalls the TWAI driver, forces the TXD line recessive (HIGH),
 * and pulls STB_N LOW while EN remains HIGH. After >= 50 us the transceiver enters
 * Sleep mode and drops INH, cutting power to the MCU; this function never returns.
 */
void tja1043PowerDownEsp() {
    Serial.println("[CAN] TJA1043 Go-to-Sleep parancs: ESP32 táp lekapcsolása...");
    Serial.flush();

    // Stop and uninstall TWAI so the peripheral does not drive TXD during shutdown.
    twai_stop();
    twai_driver_uninstall();

    // Ensure the TXD pin is held recessive (HIGH) before entering sleep.
    pinMode(PIN_CAN_TX, OUTPUT);
    digitalWrite(PIN_CAN_TX, HIGH);

    // Go-to-Sleep Mode: STB_N = LOW, EN = HIGH.
    // After min. 50 us the TJA1043 enters Sleep mode and drops INH (cutting ESP power).
    digitalWrite(PIN_CAN_EN, HIGH);
    digitalWrite(PIN_CAN_STB, LOW);

    // Spin until decoupling capacitors discharge and hardware power collapses.
    while (true) {
        delay(100);
    }
}

// ─── TWAI (CAN) Initialization ──────────────────────────────

/**
 * @brief Initializes the TJA1043T/1 transceiver and starts the ESP32 TWAI controller at 125 kbps.
 *
 * First latches the transceiver into Normal mode to preserve INH power, then installs
 * and starts the TWAI driver accepting all standard/extended identifiers.
 */
void initCanBus() {
    // 1. Immediately switch TJA1043 to Normal mode so INH (board power) remains latched.
    tja1043SetNormalMode();

    // 2. Configure TWAI at 125 kbps (well suited for longer wired buses and WUP wake-ups).
    twai_general_config_t g_config = TWAI_GENERAL_CONFIG_DEFAULT(
        (gpio_num_t)PIN_CAN_TX, 
        (gpio_num_t)PIN_CAN_RX, 
        TWAI_MODE_NORMAL
    );
    twai_timing_config_t t_config = TWAI_TIMING_CONFIG_125KBITS();
    twai_filter_config_t f_config = TWAI_FILTER_CONFIG_ACCEPT_ALL();

    if (twai_driver_install(&g_config, &t_config, &f_config) != ESP_OK) {
        diagAdd("[CAN] HIBA: TWAI driver telepítés sikertelen!");
        return;
    }

    if (twai_start() != ESP_OK) {
        diagAdd("[CAN] HIBA: TWAI indítás sikertelen!");
        return;
    }

    diagAdd("[CAN] TJA1043T/1 Normal módban, vezetékes CAN busz (125 kbps) aktív.");
}

// ─── Message Transmission and Wake-Up (Server Side) ─────────

/**
 * @brief Transmits a standard 11-bit CAN frame on the TWAI bus.
 *
 * @param id   11-bit CAN message identifier.
 * @param data Pointer to payload bytes (may be nullptr when len == 0).
 * @param len  Number of payload bytes (clamped to a maximum of 8).
 * @return true if the frame was queued/transmitted within 50 ms, false otherwise.
 */
bool sendCanFrame(uint32_t id, const uint8_t* data, uint8_t len) {
    twai_message_t msg = {};
    msg.identifier = id;
    msg.extd = 0;
    msg.rtr = 0;
    msg.data_length_code = (len > 8) ? 8 : len;
    if (data && len > 0) {
        memcpy(msg.data, data, msg.data_length_code);
    }
    return (twai_transmit(&msg, pdMS_TO_TICKS(50)) == ESP_OK);
}

/**
 * @brief Sends two all-zero Wake-Up Pattern (WUP) frames to wake sleeping CAN clients.
 *
 * All-zero payloads guarantee sufficient dominant bits for TJA1043 wake detection,
 * followed by a 150 ms settle delay while client nodes boot and enable their transceivers.
 */
void sendCanWakeupPulse() {
    diagAdd("[CAN] Ébresztő keretek (WUP) küldése a buszra...");
    
    // All-zero frame guarantees the dominant bit transitions required by TJA1043 WUP detection.
    uint8_t wakePayload[8] = {0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00};
    
    // Send a double pulse for reliable wake-up across all bus nodes.
    sendCanFrame(CAN_ID_WAKEUP, wakePayload, 8);
    delay(20);
    sendCanFrame(CAN_ID_WAKEUP, wakePayload, 8);

    // Wait for sleeping clients to power up and finish booting.
    delay(150);
    diagAdd("[CAN] Kliensek felébredtek, parancs küldhető.");
}

/**
 * @brief Wakes wired CAN client nodes and broadcasts a telemetry poll command.
 */
void requestCanNodesTelemetry() {
    sendCanWakeupPulse();
    uint8_t cmd = 0x01; // 0x01 = Start measurement / telemetry request
    sendCanFrame(CAN_ID_CMD_POLL, &cmd, 1);
}

// ─── Main Loop (Incoming Frame Processing) ──────────────────

/**
 * @brief Drains pending CAN RX frames and monitors the TWAI controller for Bus-Off faults.
 *
 * On ROLE_SERVER, decodes 8-byte telemetry frames from wired nodes (IDs in
 * [CAN_ID_TELEMETRY, CAN_ID_TELEMETRY + 100)) and updates the shared RAM cache.
 * On client roles, listens for CAN_ID_SLEEP_CMD and powers down via tja1043PowerDownEsp().
 * Also triggers automatic TWAI recovery if a Bus-Off alert is raised.
 */
void canBusLoop() {
    twai_message_t rxMsg;

    // Drain all currently queued non-RTR frames without blocking.
    while (twai_receive(&rxMsg, 0) == ESP_OK) {
        if (rxMsg.rtr) continue;

        #if CURRENT_DEVICE_ROLE == ROLE_SERVER
            // SERVER SIDE: Receive big-endian packed telemetry from wired CAN nodes.
            if (rxMsg.identifier >= CAN_ID_TELEMETRY && rxMsg.identifier < (CAN_ID_TELEMETRY + 100)) {
                if (rxMsg.data_length_code < 8) continue;
                uint8_t nodeId = rxMsg.identifier - CAN_ID_TELEMETRY;
                
                int16_t rawTemp = (rxMsg.data[0] << 8) | rxMsg.data[1];
                uint16_t rawHum = (rxMsg.data[2] << 8) | rxMsg.data[3];
                uint16_t rawWeight = (rxMsg.data[4] << 8) | rxMsg.data[5];
                uint16_t vbatMv = (rxMsg.data[6] << 8) | rxMsg.data[7];

                float temp = rawTemp / 100.0f;
                float hum = rawHum / 100.0f;
                float weight = rawWeight / 100.0f;
                float vbat = vbatMv / 1000.0f;

                String virtualMac = "CAN_NODE_" + String(nodeId);
                diagAdd("[CAN RX] Node #" + String(nodeId) + " | Hő: " + String(temp, 1) + "°C, Súly: " + String(weight, 1) + "kg");
                
                // Store in the server RAM cache for downstream Supabase sync.
                updateNodeRamCache(virtualMac, temp, hum, vbat);
            }
        #else
            // CLIENT SIDE (weather station, scale, etc.):
            if (rxMsg.identifier == CAN_ID_SLEEP_CMD) {
                // Server commanded sleep: immediately cut our own board power.
                tja1043PowerDownEsp();
            }
        #endif
    }

    // Monitor TWAI alerts and initiate automatic Bus-Off recovery when needed.
    uint32_t alerts;
    if (twai_read_alerts(&alerts, 0) == ESP_OK) {
        if (alerts & TWAI_ALERT_BUS_OFF) {
            diagAdd("[CAN] Bus-Off hiba észlelve, busz helyreállítása...");
            twai_initiate_recovery();
        }
    }
}