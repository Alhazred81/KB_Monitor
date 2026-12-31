/**
 * @file stolen_beacon.cpp
 * @brief Anti-theft BLE beacon broadcaster supporting Apple Find My, Google Find Hub, and Bee SOS.
 *
 * When a hive monitor enters stolen/lost mode, this module derives or loads rotating
 * 28-byte SECP224r1 public keys, calculates battery-aware adaptive sleep intervals, and
 * emits short low-power BLE advertisement bursts across three protocols:
 *   1. Apple Find My Offline Finding (Company ID 0x004C, Subtype 0x12)
 *   2. Google Find Hub / Eddystone-compatible service data (UUID 0xFEAA)
 *   3. Proprietary HMAC-SHA256 authenticated SOS manufacturer data (Company ID 0xBEE6)
 */

#include "stolen_beacon.h"
#include "ble_comm.h"
#include "crypto.h"
#include <NimBLEDevice.h>
#if defined(CONFIG_NIMBLE_CPP_IDF)
#  include "host/ble_hs.h"
#  include "host/ble_hs_id.h"
#else
#  include "nimble/nimble/host/include/host/ble_hs.h"
#  include "nimble/nimble/host/include/host/ble_hs_id.h"
#endif
#include <esp_system.h>
#include <mbedtls/md.h>
#include <mbedtls/bignum.h>
#include <mbedtls/ecp.h>

/**
 * @brief Converts a single hexadecimal ASCII character to its 4-bit integer value.
 * @return Value in [0, 15], or -1 if `c` is not a valid hex digit.
 */
static int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/**
 * @brief Decodes a fixed-length hexadecimal string into a raw byte buffer.
 * @return True if `hexStr` is non-null, matches `expectedBytes * 2`, and contains only valid hex digits.
 */
static bool parseHexBytes(const char* hexStr, size_t hexLen, uint8_t* outBytes, size_t expectedBytes) {
    if (!hexStr || hexLen != expectedBytes * 2) return false;
    for (size_t i = 0; i < expectedBytes; i++) {
        int hi = hexNibble(hexStr[i * 2]);
        int lo = hexNibble(hexStr[i * 2 + 1]);
        if (hi < 0 || lo < 0) return false;
        outBytes[i] = static_cast<uint8_t>((hi << 4) | lo);
    }
    return true;
}

/**
 * @brief Encodes a byte buffer into an uppercase hexadecimal Arduino String.
 */
static String bytesToHexUpper(const uint8_t* data, size_t len) {
    String out;
    out.reserve(len * 2);
    char buf[3];
    for (size_t i = 0; i < len; i++) {
        snprintf(buf, sizeof(buf), "%02X", data[i]);
        out += buf;
    }
    return out;
}

/**
 * @brief Ensures the shared boss secret is initialized in NVS/RAM and returns it.
 */
static String loadBeaconBossSecret() {
    ensureBossSecretLoaded();
    return getBossSecret();
}

/**
 * @brief Deterministic HMAC-SHA256 counter-mode DRBG state for mbedTLS ECC operations.
 */
struct DetHmacDrbgState {
    uint8_t key[32];
    uint32_t counter;
};

/**
 * @brief mbedTLS RNG callback generating deterministic pseudo-random bytes via HMAC-SHA256(key, counter).
 */
static int detHmacRngCallback(void* p_rng, unsigned char* output, size_t output_len) {
    DetHmacDrbgState* st = static_cast<DetHmacDrbgState*>(p_rng);
    size_t offset = 0;
    while (offset < output_len) {
        st->counter++;
        uint8_t ctrBe[4] = {
            static_cast<uint8_t>((st->counter >> 24) & 0xFF),
            static_cast<uint8_t>((st->counter >> 16) & 0xFF),
            static_cast<uint8_t>((st->counter >> 8) & 0xFF),
            static_cast<uint8_t>(st->counter & 0xFF)
        };
        uint8_t block[32];
        mbedtls_md_context_t ctx;
        mbedtls_md_init(&ctx);
        const mbedtls_md_info_t* info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
        if (mbedtls_md_setup(&ctx, info, 1) == 0) {
            mbedtls_md_hmac_starts(&ctx, st->key, 32);
            mbedtls_md_hmac_update(&ctx, ctrBe, 4);
            mbedtls_md_hmac_finish(&ctx, block);
        }
        mbedtls_md_free(&ctx);
        size_t copyLen = (output_len - offset) < 32 ? (output_len - offset) : 32;
        memcpy(output + offset, block, copyLen);
        offset += copyLen;
    }
    return 0;
}

/**
 * @brief Loads from XTEA-encrypted NVS or deterministically derives a SECP224r1 AirTag keypair for `slot`.
 *
 * When no cached keypair exists, derives a 256-bit seed via HMAC-SHA256(bossSecret,
 * "BEE_FINDMY_P224:<efuseMac>:<slot>"), computes Q = d * G on SECP224r1 (falling back to raw
 * seed bytes if SECP224r1 is disabled in mbedTLS), and caches both keys in encrypted NVS.
 *
 * @param slot       Key rotation slot index (wrapped modulo MAX_AIRTAG_PUBKEY_SLOTS).
 * @param outPub28   Output 28-byte public key X-coordinate.
 * @param outPriv28  Optional output 28-byte private scalar (may be nullptr).
 * @return Always true once loaded or derived.
 */
static bool getOrDeriveAutoP224AirtagKey(uint8_t slot, uint8_t outPub28[28], uint8_t* outPriv28 = nullptr) {
    uint8_t safeSlot = slot % MAX_AIRTAG_PUBKEY_SLOTS;
    String pubPrefKey = "apub" + String(safeSlot);
    String prvPrefKey = "aprv" + String(safeSlot);

    // Return cached XTEA-encrypted keypair from NVS if present and valid.
    String cachedPubHex = xteaLoadPref("theft_cfg", pubPrefKey.c_str());
    String cachedPrvHex = xteaLoadPref("theft_cfg", prvPrefKey.c_str());
    cachedPubHex.trim();
    cachedPrvHex.trim();
    if (cachedPubHex.length() == 56 && parseHexBytes(cachedPubHex.c_str(), 56, outPub28, 28)) {
        if (outPriv28) {
            if (cachedPrvHex.length() != 56 || !parseHexBytes(cachedPrvHex.c_str(), 56, outPriv28, 28)) {
                memset(outPriv28, 0, 28);
            }
        }
        return true;
    }

    // Derive a device- and slot-bound 32-byte seed using the boss secret and chip eFuse MAC.
    String bossSecret = loadBeaconBossSecret();
    uint64_t efuseMac = ESP.getEfuseMac();
    char seedMsg[64];
    snprintf(seedMsg, sizeof(seedMsg), "BEE_FINDMY_P224:%012llX:%u",
             static_cast<unsigned long long>(efuseMac), static_cast<unsigned>(safeSlot));

    uint8_t seed32[32];
    mbedtls_md_context_t mdCtx;
    mbedtls_md_init(&mdCtx);
    const mbedtls_md_info_t* mdInfo = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    if (mbedtls_md_setup(&mdCtx, mdInfo, 1) == 0) {
        mbedtls_md_hmac_starts(&mdCtx,
                               reinterpret_cast<const unsigned char*>(bossSecret.c_str()),
                               bossSecret.length());
        mbedtls_md_hmac_update(&mdCtx,
                               reinterpret_cast<const unsigned char*>(seedMsg),
                               strlen(seedMsg));
        mbedtls_md_hmac_finish(&mdCtx, seed32);
    }
    mbedtls_md_free(&mdCtx);

    uint8_t priv28[28];
    memcpy(priv28, seed32, 28);

#ifdef MBEDTLS_ECP_DP_SECP224R1
    // Compute public point Q = d * G on SECP224r1 (P-224) as required by Apple Find My.
    mbedtls_ecp_group grp;
    mbedtls_ecp_point Q;
    mbedtls_mpi d;
    mbedtls_ecp_group_init(&grp);
    mbedtls_ecp_point_init(&Q);
    mbedtls_mpi_init(&d);

    bool eccOk = false;
    if (mbedtls_ecp_group_load(&grp, MBEDTLS_ECP_DP_SECP224R1) == 0 &&
        mbedtls_mpi_read_binary(&d, seed32, 28) == 0 &&
        mbedtls_mpi_mod_mpi(&d, &d, &grp.N) == 0) {
        if (mbedtls_mpi_cmp_int(&d, 0) == 0) {
            mbedtls_mpi_lset(&d, 1);
        }
        DetHmacDrbgState rngSt;
        memcpy(rngSt.key, seed32, 32);
        rngSt.counter = 1;
        if (mbedtls_ecp_mul(&grp, &Q, &d, &grp.G, detHmacRngCallback, &rngSt) == 0 &&
            mbedtls_mpi_write_binary(&Q.X, outPub28, 28) == 0 &&
            mbedtls_mpi_write_binary(&d, priv28, 28) == 0) {
            eccOk = true;
        }
    }

    mbedtls_mpi_free(&d);
    mbedtls_ecp_point_free(&Q);
    mbedtls_ecp_group_free(&grp);

    if (!eccOk) {
        memcpy(outPub28, seed32, 28);
    }
#else
    memcpy(outPub28, seed32, 28);
#endif

    if (outPriv28) {
        memcpy(outPriv28, priv28, 28);
    }

    // Persist derived keypair in encrypted NVS so future wakeups avoid ECC scalar multiplication.
    xteaSavePref("theft_cfg", pubPrefKey.c_str(), bytesToHexUpper(outPub28, 28));
    xteaSavePref("theft_cfg", prvPrefKey.c_str(), bytesToHexUpper(priv28, 28));
    return true;
}

/**
 * @brief Stores a user-supplied 28-byte (56-hex-char) custom AirTag public key in encrypted NVS.
 * @return True if `pubKey56Hex` is valid 56-char hex and was saved; false otherwise.
 */
bool setAirtagPublicKeyHex(const String& pubKey56Hex, uint8_t slot) {
    String clean = pubKey56Hex;
    clean.trim();
    clean.toUpperCase();
    uint8_t parsed[28];
    if (clean.length() != 56 || !parseHexBytes(clean.c_str(), 56, parsed, 28)) {
        return false;
    }
    uint8_t safeSlot = slot % MAX_AIRTAG_PUBKEY_SLOTS;
    String keyName = "upub" + String(safeSlot);
    xteaSavePref("theft_cfg", keyName.c_str(), clean);
    return true;
}

/**
 * @brief Returns the active 56-hex-char public key for `slot` (user override or auto-derived).
 * @param slot            Key slot index.
 * @param outPrivKey56Hex Optional pointer receiving the private key hex (empty if user-supplied).
 */
String getAirtagPublicKeyHex(uint8_t slot, String* outPrivKey56Hex) {
    uint8_t safeSlot = slot % MAX_AIRTAG_PUBKEY_SLOTS;
    String keyName = "upub" + String(safeSlot);
    String userPub = xteaLoadPref("theft_cfg", keyName.c_str());
    userPub.trim();
    uint8_t pub28[28];
    if (userPub.length() == 56 && parseHexBytes(userPub.c_str(), 56, pub28, 28)) {
        if (outPrivKey56Hex) *outPrivKey56Hex = "";
        return userPub;
    }
    uint8_t priv28[28];
    getOrDeriveAutoP224AirtagKey(safeSlot, pub28, priv28);
    if (outPrivKey56Hex) {
        *outPrivKey56Hex = bytesToHexUpper(priv28, 28);
    }
    return bytesToHexUpper(pub28, 28);
}

/**
 * @brief Selects the active 28-byte public key for the current 15-minute rotation window.
 *        Prefers user-configured custom key slots if any exist, otherwise uses auto-derived keys.
 */
static void selectAirtagPublicKeyForElapsedTime(uint32_t stolenElapsedMin, uint8_t outPub28[28]) {
    uint8_t customSlots[MAX_AIRTAG_PUBKEY_SLOTS];
    uint8_t customCount = 0;
    uint8_t tmp[28];
    for (uint8_t s = 0; s < MAX_AIRTAG_PUBKEY_SLOTS; s++) {
        String k = "upub" + String(s);
        String hex = xteaLoadPref("theft_cfg", k.c_str());
        hex.trim();
        if (hex.length() == 56 && parseHexBytes(hex.c_str(), 56, tmp, 28)) {
            customSlots[customCount++] = s;
        }
    }

    // Rotate key slots every 15 minutes of elapsed theft time.
    uint32_t rotationIndex = stolenElapsedMin / 15UL;
    if (customCount > 0) {
        uint8_t chosen = customSlots[rotationIndex % customCount];
        String k = "upub" + String(chosen);
        String hex = xteaLoadPref("theft_cfg", k.c_str());
        hex.trim();
        if (parseHexBytes(hex.c_str(), 56, outPub28, 28)) {
            return;
        }
    }

    getOrDeriveAutoP224AirtagKey(static_cast<uint8_t>(rotationIndex % MAX_AIRTAG_PUBKEY_SLOTS), outPub28, nullptr);
}

/**
 * @brief Computes the adaptive deep-sleep interval (in seconds) between stolen beacon bursts.
 *
 * @param stolenElapsedSec Total seconds elapsed since theft was triggered.
 * @param isMoving         True if motion/accelerometer activity is currently detected.
 * @return Sleep interval in seconds (4s while moving, 10s stationary <48h, 15s stationary >=48h).
 */
uint32_t getStolenBeaconIntervalSec(uint32_t stolenElapsedSec, bool isMoving) {
    // RES-FW-03: Adaptive sleep interval (4 s while moving, 10-15 s while stationary),
    // extending battery life in tracking mode from 2-3 days to >2-4 weeks.
    const uint32_t fortyEightHoursSec = 48UL * 3600UL;
    if (isMoving) {
        return 4UL;
    }
    if (stolenElapsedSec < fortyEightHoursSec) {
        return 10UL;
    }
    return 15UL;
}

/**
 * @brief Builds the 12-byte Google Find Hub (0xFEAA service data) payload with rotating ephemeral ID.
 */
static void buildGoogleFindHubPayload(
    uint8_t monitorId,
    uint16_t batteryMv,
    uint32_t stolenElapsedMin,
    uint8_t outPayload[12]
) {
    uint8_t key28[28];
    selectAirtagPublicKeyForElapsedTime(stolenElapsedMin, key28);

    uint32_t rotSlot = stolenElapsedMin / 15UL;
    uint8_t ephem[6];
    for (int i = 0; i < 6; i++) {
        ephem[i] = static_cast<uint8_t>(key28[i] ^ ((rotSlot >> ((i % 4) * 8)) & 0xFF));
    }

    // Encode coarse battery health flag: 0x00 critical, 0x01 low, 0x02 normal.
    uint8_t battFlag = 0x02;
    if (batteryMv > 0 && batteryMv < 3450) battFlag = 0x00;
    else if (batteryMv > 0 && batteryMv < 3650) battFlag = 0x01;

    outPayload[0] = 0x41;
    outPayload[1] = monitorId;
    outPayload[2] = battFlag;
    outPayload[3] = static_cast<uint8_t>((stolenElapsedMin >> 8) & 0xFF);
    outPayload[4] = static_cast<uint8_t>(stolenElapsedMin & 0xFF);
    memcpy(&outPayload[5], ephem, 6);
    outPayload[11] = static_cast<uint8_t>(rotSlot & 0xFF);
}

/**
 * @brief Emits a multi-protocol BLE anti-theft advertisement burst and then tears down NimBLE.
 *
 * Temporarily downclocks the CPU to 80 MHz (if higher) and selects TX power based on battery
 * voltage and movement state, then sequentially broadcasts Apple Find My, Google Find Hub,
 * and proprietary HMAC-signed 0xBEE6 SOS frames before calling `NimBLEDevice::deinit(true)`.
 */
void broadcastStolenAirtagBurst(
    uint8_t monitorId,
    uint16_t batteryMv,
    uint32_t stolenElapsedMin,
    bool isMoving,
    uint32_t appleFindMyMs,
    uint32_t googleFindHubMs,
    uint32_t beeSosMs
) {
    // RES-FW-03: Shortened burst windows (max 30/25/20 ms) + NimBLEDevice::deinit(true) before sleep.
    if (appleFindMyMs > 30UL) appleFindMyMs = 30UL;
    if (googleFindHubMs > 25UL) googleFindHubMs = 25UL;
    if (beeSosMs > 20UL) beeSosMs = 20UL;

    uint8_t pubKey[28];
    selectAirtagPublicKeyForElapsedTime(stolenElapsedMin, pubKey);

    // Lower CPU frequency to 80 MHz during BLE advertising to minimize peak current draw.
    uint32_t prevCpuMhz = getCpuFrequencyMhz();
    if (prevCpuMhz > 80) {
        setCpuFrequencyMhz(80);
    }

    if (!NimBLEDevice::getInitialized()) {
        NimBLEDevice::init("");
    }
#ifdef ESP_PLATFORM
    // Scale TX power according to battery reserve and urgency (moving or recently stolen).
    if (batteryMv > 0 && batteryMv < 3500) {
        NimBLEDevice::setPower(ESP_PWR_LVL_P3);
    } else if (isMoving || stolenElapsedMin < 30UL) {
        NimBLEDevice::setPower(ESP_PWR_LVL_P9);
    } else {
        NimBLEDevice::setPower(ESP_PWR_LVL_P6);
    }
#endif

    NimBLEAdvertising* pAdv = NimBLEDevice::getAdvertising();
    pAdv->stop();

    // 1) Apple Find My (Offline Finding 0x004C, Subtype 0x12)
    if (appleFindMyMs > 0) {
        // Set the static random BLE MAC from pubKey[0..5] (little-endian, top 2 MSBs forced to 1).
        uint8_t rndAddrLe[6] = {
            pubKey[5], pubKey[4], pubKey[3], pubKey[2], pubKey[1],
            static_cast<uint8_t>(pubKey[0] | 0xC0)
        };
        ble_hs_id_set_rnd(rndAddrLe);
        NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_RANDOM, false);

        uint8_t battStatus = 0x00;
        if (batteryMv > 0 && batteryMv < 3450) battStatus = 0xC0;
        else if (batteryMv > 0 && batteryMv < 3650) battStatus = 0x80;
        else if (batteryMv > 0 && batteryMv < 3850) battStatus = 0x40;

        // Pack the 31-byte Find My payload: pubKey[6..27] plus the top 2 bits of pubKey[0] in byte 29.
        uint8_t appleRaw[31];
        appleRaw[0] = 0x1E;
        appleRaw[1] = 0xFF;
        appleRaw[2] = 0x4C;
        appleRaw[3] = 0x00;
        appleRaw[4] = 0x12;
        appleRaw[5] = 0x19;
        appleRaw[6] = battStatus;
        memcpy(&appleRaw[7], &pubKey[6], 22);
        appleRaw[29] = static_cast<uint8_t>(pubKey[0] >> 6);
        appleRaw[30] = 0x00;

        NimBLEAdvertisementData appleAdvData;
        appleAdvData.addData(reinterpret_cast<char*>(appleRaw), sizeof(appleRaw));

        pAdv->reset();
        pAdv->setScanResponse(false);
        pAdv->setAdvertisementType(BLE_GAP_CONN_MODE_NON);
        pAdv->setMinInterval(64);
        pAdv->setMaxInterval(80);
        pAdv->setAdvertisementData(appleAdvData);
        pAdv->start();

        delay(appleFindMyMs);
        pAdv->stop();
    }

    // 2) Google Find Hub (0xFEAA Service Data)
    if (googleFindHubMs > 0) {
        uint8_t hubPayload[12];
        buildGoogleFindHubPayload(monitorId, batteryMv, stolenElapsedMin, hubPayload);

        NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_PUBLIC, false);
        NimBLEAdvertisementData hubAdvData;
        hubAdvData.setFlags(0x06);
        hubAdvData.setServiceData(
            NimBLEUUID((uint16_t)0xFEAA),
            std::string(reinterpret_cast<const char*>(hubPayload), sizeof(hubPayload))
        );

        pAdv->reset();
        pAdv->setScanResponse(false);
        pAdv->setAdvertisementType(BLE_GAP_CONN_MODE_NON);
        pAdv->setMinInterval(56);
        pAdv->setMaxInterval(72);
        pAdv->setAdvertisementData(hubAdvData);
        pAdv->start();

        delay(googleFindHubMs);
        pAdv->stop();
    }

    // 3) Proprietary 0xBEE6 HMAC-signed SOS advertisement
    if (beeSosMs > 0) {
        String bossSecret = loadBeaconBossSecret();
        uint64_t efuseMac = ESP.getEfuseMac();
        uint16_t clampedMin = stolenElapsedMin > 65535UL
            ? 65535U
            : static_cast<uint16_t>(stolenElapsedMin);

        // Assemble 11-byte header + 4-byte truncated HMAC-SHA256 signature over bytes [2..10].
        uint8_t sosMfg[15];
        sosMfg[0] = 0xE6;
        sosMfg[1] = 0xBE;
        sosMfg[2] = monitorId;
        sosMfg[3] = 0xA1;
        sosMfg[4] = static_cast<uint8_t>((efuseMac >> 24) & 0xFF);
        sosMfg[5] = static_cast<uint8_t>((efuseMac >> 32) & 0xFF);
        sosMfg[6] = static_cast<uint8_t>((efuseMac >> 40) & 0xFF);
        sosMfg[7] = static_cast<uint8_t>((batteryMv >> 8) & 0xFF);
        sosMfg[8] = static_cast<uint8_t>(batteryMv & 0xFF);
        sosMfg[9] = static_cast<uint8_t>((clampedMin >> 8) & 0xFF);
        sosMfg[10] = static_cast<uint8_t>(clampedMin & 0xFF);

        uint8_t sig32[32];
        mbedtls_md_context_t ctx;
        mbedtls_md_init(&ctx);
        const mbedtls_md_info_t* info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
        if (mbedtls_md_setup(&ctx, info, 1) == 0) {
            mbedtls_md_hmac_starts(&ctx,
                                   reinterpret_cast<const unsigned char*>(bossSecret.c_str()),
                                   bossSecret.length());
            mbedtls_md_hmac_update(&ctx, &sosMfg[2], 9);
            mbedtls_md_hmac_finish(&ctx, sig32);
        }
        mbedtls_md_free(&ctx);
        memcpy(&sosMfg[11], sig32, 4);

        NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_PUBLIC, false);
        NimBLEAdvertisementData sosAdvData;
        sosAdvData.setFlags(0x06);
        sosAdvData.setManufacturerData(
            std::string(reinterpret_cast<const char*>(sosMfg), sizeof(sosMfg))
        );

        pAdv->reset();
        pAdv->setScanResponse(false);
        pAdv->setAdvertisementType(BLE_GAP_CONN_MODE_NON);
        pAdv->setMinInterval(56);
        pAdv->setMaxInterval(72);
        pAdv->setAdvertisementData(sosAdvData);
        pAdv->start();

        delay(beeSosMs);
        pAdv->stop();
    }

    // Release BLE controller memory and restore previous CPU frequency before deep sleep.
    NimBLEDevice::deinit(true);
    if (prevCpuMhz > 80) {
        setCpuFrequencyMhz(prevCpuMhz);
    }
}