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

static int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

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

static String loadBeaconBossSecret() {
    String stored = xteaLoadPref("boss_cfg", "secret_enc");
    stored.trim();
    if (stored.length() >= 6) {
        return stored;
    }
    return String(DEFAULT_BOSS_HMAC_SECRET);
}

struct DetHmacDrbgState {
    uint8_t key[32];
    uint32_t counter;
};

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

static bool getOrDeriveAutoP224AirtagKey(uint8_t slot, uint8_t outPub28[28], uint8_t* outPriv28 = nullptr) {
    uint8_t safeSlot = slot % MAX_AIRTAG_PUBKEY_SLOTS;
    String pubPrefKey = "apub" + String(safeSlot);
    String prvPrefKey = "aprv" + String(safeSlot);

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

    xteaSavePref("theft_cfg", pubPrefKey.c_str(), bytesToHexUpper(outPub28, 28));
    xteaSavePref("theft_cfg", prvPrefKey.c_str(), bytesToHexUpper(priv28, 28));
    return true;
}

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

uint32_t getStolenBeaconIntervalSec(uint32_t stolenElapsedSec, bool isMoving) {
    const uint32_t fortyEightHoursSec = 48UL * 3600UL;
    if (isMoving || stolenElapsedSec < fortyEightHoursSec) {
        return 2UL;
    }
    return 5UL;
}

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

void broadcastStolenAirtagBurst(
    uint8_t monitorId,
    uint16_t batteryMv,
    uint32_t stolenElapsedMin,
    bool isMoving,
    uint32_t appleFindMyMs,
    uint32_t googleFindHubMs,
    uint32_t beeSosMs
) {
    uint8_t pubKey[28];
    selectAirtagPublicKeyForElapsedTime(stolenElapsedMin, pubKey);

    uint32_t prevCpuMhz = getCpuFrequencyMhz();
    if (prevCpuMhz > 80) {
        setCpuFrequencyMhz(80);
    }

    if (!NimBLEDevice::getInitialized()) {
        NimBLEDevice::init("");
    }
#ifdef ESP_PLATFORM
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

    // 3) Saját 0xBEE6 HMAC-aláírt SOS hirdetés
    if (beeSosMs > 0) {
        String bossSecret = loadBeaconBossSecret();
        uint64_t efuseMac = ESP.getEfuseMac();
        uint16_t clampedMin = stolenElapsedMin > 65535UL
            ? 65535U
            : static_cast<uint16_t>(stolenElapsedMin);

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

    if (prevCpuMhz > 80) {
        setCpuFrequencyMhz(prevCpuMhz);
    }
}