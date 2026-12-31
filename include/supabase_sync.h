/**
 * @file supabase_sync.h
 * @brief Cellular HTTPS synchronization between the Gateway Server (`ROLE_SERVER`) and Supabase.
 *
 * Manages XTEA-encrypted NVS credentials (`supabase_cfg`), recursive mutex arbitration over
 * the shared SIM7000G modem UART bus, TLS-enforced REST/RPC telemetry uploads, boss-presence
 * checks, and authorized BLE key-ring synchronization.
 */
#pragma once
#include <Arduino.h>

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
extern String gSupabaseUrl;    ///< Supabase project hostname (e.g. `<ref>.supabase.co`), AT-sanitized.
extern String gSupabaseKey;    ///< Supabase API/anon key loaded via XTEA NVS storage.
extern String gGatewaySecret;  ///< Gateway shared secret (`>= 16` chars) passed to Supabase RPCs.

/**
 * @brief Acquires the recursive FreeRTOS mutex protecting the shared cellular modem UART bus.
 * @param timeoutMs Maximum wait time in milliseconds before failing.
 * @return True if the mutex was acquired (or not yet allocated), false on timeout.
 */
bool lockModemBus(uint32_t timeoutMs = 15000UL);

/**
 * @brief Releases the recursive modem bus mutex acquired via `lockModemBus()`.
 */
void unlockModemBus();

/**
 * @brief Initializes the modem bus mutex and loads sanitized Supabase host, API key, and gateway token from NVS.
 */
void initSupabaseSync();

/**
 * @brief Sanitizes and persists the Supabase hostname and XTEA-encrypted API key to NVS (`supabase_cfg`).
 * @param url Supabase URL or hostname (protocol and path are stripped).
 * @param key Supabase API key (only overwritten if non-empty after sanitization).
 */
void saveSupabaseConfig(const String& url, const String& key);

/**
 * @brief Sanitizes and persists the gateway authentication token using XTEA NVS encryption.
 * @param token Gateway shared secret string.
 */
void saveGatewayToken(const String& token);

/**
 * @brief Uploads one hive monitor's telemetry to Supabase via modem HTTPS (`AT+SH*` with TLS verification).
 *
 * Calls `/rest/v1/rpc/insert_gateway_telemetry` first and falls back to `/rest/v1/hive_meters`
 * if the RPC returns HTTP 404. Validates that @p monitorMac is 17 characters and sanitizes non-finite floats.
 *
 * @param monitorMac 17-character MAC string (`"AA:BB:CC:DD:EE:FF"`).
 * @param temp Internal hive temperature (°C).
 * @param humidity Relative humidity (clamped to 0..100%).
 * @param pressure Atmospheric pressure (hPa; 0 if unavailable).
 * @param zcr Acoustic zero-crossing rate (Hz).
 * @param weight Hive weight (kg).
 * @param batteryVoltage Battery voltage (V; omitted if <= 0.5 V).
 * @return True if Supabase responded with HTTP 2xx.
 */
bool sendTelemetryToSupabase(
    const char* monitorMac,
    float temp,
    float humidity,
    float pressure,
    float zcr,
    float weight,
    float batteryVoltage = 0.0f
);

/**
 * @brief Queries `/rest/v1/rpc/is_boss_present` (5000 m radius) to check if the beekeeper is on-site.
 * @param outLocalVerified Optional output set to true if the RPC confirms `local_verified:true`.
 * @return True if the RPC succeeded and reported `"present":true`.
 */
bool checkSupabaseBossPresence(bool* outLocalVerified = nullptr);

/**
 * @brief Fetches active authorized BLE phone keys from `/rest/v1/rpc/get_active_ble_keys` and applies updates.
 * @return True if the HTTPS RPC succeeded and the payload was accepted by `applyAuthorizedBleKeysJsonPayload()`.
 */
bool syncAuthorizedBleKeysFromSupabase();

/**
 * @brief Deprecated legacy stub; plaintext `STATIC_BLE_KEY` syncing has been removed for security.
 * @return Always false.
 */
bool syncStaticBleKeyFromSupabase();

/**
 * @brief Periodic 60-second sync loop run from the server main loop when cellular data (`gData.active`) is up.
 *
 * Performs initial BLE key sync on first active run, then refreshes BLE keys and uploads up to
 * 2 updated `gRadioNodes` entries per cycle in round-robin order to avoid blocking on weak signal.
 */
void supabaseSyncLoop();
#endif
