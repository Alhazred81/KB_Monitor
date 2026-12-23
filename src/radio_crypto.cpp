#include "radio_crypto.h"
#include <Preferences.h>
#include <mbedtls/gcm.h>
#include <mbedtls/sha256.h>
#include <esp_system.h>
#include <string.h>

namespace {

static const uint8_t kMagic[RADIO_CRYPTO_MAGIC_LEN] = {'K', 'B', 'R', '1'};
static const char* kNvsNs = "rk_cfg";
static const char* kNvsKey = "mk";
static const char* kNvsBootCnt = "bc";

static uint8_t s_masterKey[32] = {0};
static bool s_initialized = false;
static bool s_isCustomKey = false;

// Monoton (bootEpoch, txSeq) nonce — deep sleep és áramkimaradás után sem ismétlődik!
RTC_DATA_ATTR static uint32_t s_rtcBootEpoch = 0;
RTC_DATA_ATTR static uint32_t s_rtcTxSeq = 0;

struct ReplayEntry {
    bool used;
    uint8_t mac[6];
    uint32_t bootSalt;
    uint32_t lastSeq;
    uint32_t lastSeenMs;
};

static constexpr int kReplaySlots = 16;
static ReplayEntry s_replay[kReplaySlots] = {};

static void deriveBootstrapKey(uint8_t outKey[32]) {
    // Domain-szeparált ideiglenes kulcs: biztosítja a kompatibilis titkosított indulást
    // amíg a felhasználó be nem állít egyedi 256-bites kulcsot (rkey <64hex> / rkey gen).
    const char* seed = "KB_SIM7000G_RADIO_BOOTSTRAP_AEAD_V1";
    mbedtls_sha256(reinterpret_cast<const uint8_t*>(seed), strlen(seed), outKey, 0);
}

static bool hexToBytes(const String& hex, uint8_t* out, size_t expectedBytes) {
    String clean = hex;
    clean.trim();
    if (clean.length() != expectedBytes * 2) return false;
    for (size_t i = 0; i < expectedBytes; i++) {
        char hi = clean[i * 2];
        char lo = clean[i * 2 + 1];
        auto nib = [](char c) -> int {
            if (c >= '0' && c <= '9') return c - '0';
            if (c >= 'A' && c <= 'F') return c - 'A' + 10;
            if (c >= 'a' && c <= 'f') return c - 'a' + 10;
            return -1;
        };
        int h = nib(hi);
        int l = nib(lo);
        if (h < 0 || l < 0) return false;
        out[i] = static_cast<uint8_t>((h << 4) | l);
    }
    return true;
}

static void buildGcmIv(const uint8_t nonce8[RADIO_CRYPTO_NONCE_LEN], uint8_t iv12[12]) {
    memset(iv12, 0, 12);
    memcpy(iv12, nonce8, RADIO_CRYPTO_NONCE_LEN);
}

static bool checkAndRecordReplay(const uint8_t* senderMac, uint32_t bootEpoch, uint32_t seq) {
    if (!senderMac) return true;
    uint32_t now = millis();
    int freeIdx = -1;
    int oldestIdx = 0;
    uint32_t oldestMs = 0xFFFFFFFFUL;

    for (int i = 0; i < kReplaySlots; i++) {
        if (s_replay[i].used && memcmp(s_replay[i].mac, senderMac, 6) == 0) {
            // Szigorúan növekvő (bootEpoch, seq) — véd az azonos és korábbi boot replay ellen is!
            if (bootEpoch < s_replay[i].bootSalt ||
                (bootEpoch == s_replay[i].bootSalt && seq <= s_replay[i].lastSeq)) {
                return false;
            }
            s_replay[i].bootSalt = bootEpoch;
            s_replay[i].lastSeq = seq;
            s_replay[i].lastSeenMs = now;
            return true;
        }
        if (!s_replay[i].used && freeIdx < 0) {
            freeIdx = i;
        }
        if (s_replay[i].used && s_replay[i].lastSeenMs < oldestMs) {
            oldestMs = s_replay[i].lastSeenMs;
            oldestIdx = i;
        }
    }

    int slot = (freeIdx >= 0) ? freeIdx : oldestIdx;
    s_replay[slot].used = true;
    memcpy(s_replay[slot].mac, senderMac, 6);
    s_replay[slot].bootSalt = bootEpoch;
    s_replay[slot].lastSeq = seq;
    s_replay[slot].lastSeenMs = now;
    return true;
}

static void initMonotonicBootEpoch() {
    if (s_rtcBootEpoch != 0) return; // Deep-sleep ébredés: megtartjuk az RTC számlálót
    Preferences prefs;
    uint32_t bc = 1;
    if (prefs.begin(kNvsNs, false)) {
        bc = prefs.getUInt(kNvsBootCnt, 0) + 1U;
        if (bc == 0) bc = 1;
        prefs.putUInt(kNvsBootCnt, bc);
        prefs.end();
    }
    s_rtcBootEpoch = bc;
    s_rtcTxSeq = 0;
}

} // namespace

void radioCryptoInit() {
    if (s_initialized) return;
    initMonotonicBootEpoch();

    Preferences prefs;
    if (prefs.begin(kNvsNs, true)) {
        size_t got = prefs.getBytesLength(kNvsKey);
        if (got == 32 && prefs.getBytes(kNvsKey, s_masterKey, 32) == 32) {
            s_isCustomKey = true;
        }
        prefs.end();
    }

    if (!s_isCustomKey) {
        deriveBootstrapKey(s_masterKey);
        Serial.println("[RCRYPT] Figyelem: ideiglenes alap radio kulcs aktiv! Egyedi kulcshoz: rkey gen / rkey <64hex>");
    } else {
        Serial.printf("[RCRYPT] Egyedi AES-256-GCM radio kulcs aktiv (ujjlenyomat: %s)\n",
                      radioCryptoGetKeyFingerprint().c_str());
    }
    s_initialized = true;
}

bool radioCryptoIsCustomKey() {
    if (!s_initialized) radioCryptoInit();
    return s_isCustomKey;
}

bool radioCryptoSetKeyHex(const String& hex64) {
    uint8_t candidate[32];
    if (!hexToBytes(hex64, candidate, 32)) {
        return false;
    }
    Preferences prefs;
    if (!prefs.begin(kNvsNs, false)) {
        return false;
    }
    size_t written = prefs.putBytes(kNvsKey, candidate, 32);
    prefs.end();
    if (written != 32) return false;

    memcpy(s_masterKey, candidate, 32);
    s_isCustomKey = true;
    s_initialized = true;
    memset(s_replay, 0, sizeof(s_replay));
    s_rtcBootEpoch = 0;
    initMonotonicBootEpoch();
    return true;
}

String radioCryptoGetKeyFingerprint() {
    if (!s_initialized) radioCryptoInit();
    uint8_t digest[32];
    mbedtls_sha256(s_masterKey, 32, digest, 0);
    char buf[13];
    snprintf(buf, sizeof(buf), "%02X%02X%02X%02X%02X%02X",
             digest[0], digest[1], digest[2], digest[3], digest[4], digest[5]);
    return String(buf);
}

String radioCryptoGenerateRandomKeyHex() {
    uint8_t key[32];
    for (int i = 0; i < 32; i += 4) {
        uint32_t r = esp_random();
        memcpy(key + i, &r, 4);
    }
    char out[65];
    for (int i = 0; i < 32; i++) {
        snprintf(out + i * 2, 3, "%02X", key[i]);
    }
    out[64] = '\0';
    return String(out);
}

bool radioCryptoIsEnvelope(const uint8_t* buf, size_t len) {
    return (buf != nullptr && len >= RADIO_CRYPTO_OVERHEAD &&
            memcmp(buf, kMagic, RADIO_CRYPTO_MAGIC_LEN) == 0);
}

size_t radioCryptoSeal(
    const uint8_t* plain,
    size_t plainLen,
    uint8_t* outBuf,
    size_t outCap
) {
    if (!s_initialized) radioCryptoInit();
    if (!plain || !outBuf || plainLen == 0) return 0;
    const size_t totalLen = plainLen + RADIO_CRYPTO_OVERHEAD;
    if (outCap < totalLen) return 0;

    s_rtcTxSeq++;
    uint8_t nonce8[RADIO_CRYPTO_NONCE_LEN];
    memcpy(nonce8, &s_rtcBootEpoch, 4);
    memcpy(nonce8 + 4, &s_rtcTxSeq, 4);

    uint8_t iv12[12];
    buildGcmIv(nonce8, iv12);

    memcpy(outBuf, kMagic, RADIO_CRYPTO_MAGIC_LEN);
    memcpy(outBuf + RADIO_CRYPTO_MAGIC_LEN, nonce8, RADIO_CRYPTO_NONCE_LEN);

    uint8_t* cipherPtr = outBuf + RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_NONCE_LEN;
    uint8_t tagFull[16] = {0};

    mbedtls_gcm_context gcm;
    mbedtls_gcm_init(&gcm);
    int rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, s_masterKey, 256);
    if (rc == 0) {
        rc = mbedtls_gcm_crypt_and_tag(
            &gcm,
            MBEDTLS_GCM_ENCRYPT,
            plainLen,
            iv12, sizeof(iv12),
            outBuf, RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_NONCE_LEN, // AAD = magic + nonce
            plain,
            cipherPtr,
            sizeof(tagFull), tagFull
        );
    }
    mbedtls_gcm_free(&gcm);
    if (rc != 0) return 0;

    memcpy(cipherPtr + plainLen, tagFull, RADIO_CRYPTO_TAG_LEN);
    return totalLen;
}

size_t radioCryptoOpen(
    const uint8_t* senderMac,
    const uint8_t* inBuf,
    size_t inLen,
    uint8_t* outPlain,
    size_t outCap
) {
    if (!s_initialized) radioCryptoInit();
    if (!radioCryptoIsEnvelope(inBuf, inLen) || !outPlain) return 0;

    const size_t plainLen = inLen - RADIO_CRYPTO_OVERHEAD;
    if (plainLen == 0 || outCap < plainLen) return 0;

    const uint8_t* nonce8 = inBuf + RADIO_CRYPTO_MAGIC_LEN;
    const uint8_t* cipherPtr = inBuf + RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_NONCE_LEN;
    const uint8_t* tagPtr = cipherPtr + plainLen;

    uint32_t rxBootSalt = 0;
    uint32_t rxSeq = 0;
    memcpy(&rxBootSalt, nonce8, 4);
    memcpy(&rxSeq, nonce8 + 4, 4);

    uint8_t iv12[12];
    buildGcmIv(nonce8, iv12);

    // mbedtls_gcm_auth_decrypt a teljes 16B taget várja, ezért a 8B csonkolt taget manuálisan
    // időkonstans módon hasonlítjuk össze decrypted taggel.
    uint8_t expectedTagFull[16] = {0};
    mbedtls_gcm_context gcm;
    mbedtls_gcm_init(&gcm);
    int rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, s_masterKey, 256);
    if (rc == 0) {
        rc = mbedtls_gcm_crypt_and_tag(
            &gcm,
            MBEDTLS_GCM_DECRYPT,
            plainLen,
            iv12, sizeof(iv12),
            inBuf, RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_NONCE_LEN, // AAD = magic + nonce
            cipherPtr,
            outPlain,
            sizeof(expectedTagFull), expectedTagFull
        );
    }
    mbedtls_gcm_free(&gcm);
    if (rc != 0) return 0;

    // Időkonstans 8B tag ellenőrzés
    uint8_t diff = 0;
    for (size_t i = 0; i < RADIO_CRYPTO_TAG_LEN; i++) {
        diff |= static_cast<uint8_t>(expectedTagFull[i] ^ tagPtr[i]);
    }
    if (diff != 0) {
        memset(outPlain, 0, plainLen);
        return 0;
    }

    if (!checkAndRecordReplay(senderMac, rxBootSalt, rxSeq)) {
        memset(outPlain, 0, plainLen);
        return 0;
    }

    return plainLen;
}

bool radioCryptoCheckReplayForEnvelope(
    const uint8_t senderMac[6],
    const uint8_t* inBuf,
    size_t inLen
) {
    if (!senderMac || !radioCryptoIsEnvelope(inBuf, inLen)) return true;
    const uint8_t* nonce8 = inBuf + RADIO_CRYPTO_MAGIC_LEN;
    uint32_t rxBootEpoch = 0;
    uint32_t rxSeq = 0;
    memcpy(&rxBootEpoch, nonce8, 4);
    memcpy(&rxSeq, nonce8 + 4, 4);
    return checkAndRecordReplay(senderMac, rxBootEpoch, rxSeq);
}
