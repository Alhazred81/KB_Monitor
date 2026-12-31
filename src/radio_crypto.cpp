/**
 * @file radio_crypto.cpp
 * @brief Authenticated encryption (AES-256-GCM) and anti-replay protection for KBR2 radio packets.
 *
 * Implements per-sender subkey derivation via HMAC-SHA256, monotonic boot-epoch/sequence
 * nonces persisted across deep sleep and power cycles in RTC/NVS, constant-time tag
 * verification, and a 24-slot RTC-backed replay table for ESP-NOW / LoRa frames.
 */

#include "radio_crypto.h"
#include <Preferences.h>
#include <mbedtls/gcm.h>
#include <mbedtls/md.h>
#include <mbedtls/platform_util.h>
#include <mbedtls/sha256.h>
#include <esp_mac.h>
#include <esp_system.h>
#include <string.h>

namespace {

static const uint8_t kMagic[RADIO_CRYPTO_MAGIC_LEN] = {'K', 'B', 'R', '2'};
static const char* kNvsNs = "rk_cfg";
static const char* kNvsKey = "mk";
static const char* kNvsBootCnt = "bc";
/// Number of boot epochs reserved per NVS write to amortize flash wear on cold boots.
static constexpr uint32_t kBootEpochStride = 32U;

static uint8_t s_masterKey[32] = {0};
static uint8_t s_localMac[6] = {0};
static bool s_initialized = false;
static bool s_isCustomKey = false;

// Monotonic (bootEpoch, txSeq) nonce state: survives deep sleep and power loss without repeating.
RTC_DATA_ATTR static uint32_t s_rtcBootEpoch = 0;
RTC_DATA_ATTR static uint32_t s_rtcEpochCeiling = 0;
RTC_DATA_ATTR static uint32_t s_rtcTxSeq = 0;

/**
 * @brief Per-sender anti-replay watermark entry stored in RTC RAM.
 */
struct ReplayEntry {
    bool used;
    uint8_t mac[6];
    uint32_t bootSalt;
    uint32_t lastSeq;
    uint32_t lastSeenSeqOrder;
};

// SEC-FW-03: Kept in RTC_DATA_ATTR across deep-sleep cycles; 24 slots (> MAX_RADIO_NODES = 20)
// prevent an attacker from evicting legitimate active nodes from the replay cache.
static constexpr int kReplaySlots = 24;
RTC_DATA_ATTR static ReplayEntry s_replay[kReplaySlots] = {};
RTC_DATA_ATTR static uint32_t s_replayOrderCounter = 0;

/**
 * @brief Derives the default bootstrap key when no custom NVS master key is provisioned.
 */
static void deriveBootstrapKey(uint8_t outKey[32]) {
    const char* seed = "KB_SIM7000G_RADIO_BOOTSTRAP_AEAD_V1";
    mbedtls_sha256(reinterpret_cast<const uint8_t*>(seed), strlen(seed), outKey, 0);
}

// SEC-FW-01: Derive a unique 256-bit AES-GCM subkey per sender MAC via HMAC-SHA256
// so two distinct devices can never reuse the same (Key, IV) pair.
static bool deriveSenderSubkey(const uint8_t senderMac[6], uint8_t outSubkey[32]) {
    static const uint8_t kDomain[] = "KBR2-NODE-SUBKEY-V1:";
    mbedtls_md_context_t ctx;
    mbedtls_md_init(&ctx);
    const mbedtls_md_info_t* info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    int rc = mbedtls_md_setup(&ctx, info, 1);
    if (rc == 0) {
        rc = mbedtls_md_hmac_starts(&ctx, s_masterKey, sizeof(s_masterKey));
    }
    if (rc == 0) {
        rc = mbedtls_md_hmac_update(&ctx, kDomain, sizeof(kDomain) - 1);
    }
    if (rc == 0) {
        rc = mbedtls_md_hmac_update(&ctx, senderMac, 6);
    }
    if (rc == 0) {
        rc = mbedtls_md_hmac_finish(&ctx, outSubkey);
    }
    mbedtls_md_free(&ctx);
    return rc == 0;
}

/**
 * @brief Parses an exact-length hexadecimal string into a raw byte buffer.
 */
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

static void buildGcmIv(
    const uint8_t nonce8[RADIO_CRYPTO_NONCE_LEN],
    const uint8_t senderMac[6],
    uint8_t iv12[12]
) {
    memcpy(iv12, nonce8, RADIO_CRYPTO_NONCE_LEN);
    memcpy(iv12 + RADIO_CRYPTO_NONCE_LEN, senderMac + 2, 4);
}

/**
 * @brief Builds the 96-bit AES-GCM IV from the 8-byte nonce and lower 4 bytes of sender MAC.
 */
static void buildGcmIv(
    const uint8_t nonce8[RADIO_CRYPTO_NONCE_LEN],
    const uint8_t senderMac[6],
    uint8_t iv12[12]
) {
    memcpy(iv12, nonce8, RADIO_CRYPTO_NONCE_LEN);
    memcpy(iv12 + RADIO_CRYPTO_NONCE_LEN, senderMac + 2, 4);
}

/**
 * @brief Verifies strictly increasing (bootEpoch, seq) for a sender and updates the RTC cache.
 *
 * Uses LRU eviction based on `lastSeenSeqOrder` when all 24 slots are occupied.
 *
 * @return true if the packet is fresh and accepted; false if it is a replay or invalid MAC.
 */
static bool checkAndRecordReplay(const uint8_t* senderMac, uint32_t bootEpoch, uint32_t seq) {
    if (!senderMac) return false;
    uint32_t order = ++s_replayOrderCounter;
    int freeIdx = -1;
    int oldestIdx = 0;
    uint32_t oldestOrder = 0xFFFFFFFFUL;

    for (int i = 0; i < kReplaySlots; i++) {
        if (s_replay[i].used && memcmp(s_replay[i].mac, senderMac, 6) == 0) {
            if (bootEpoch < s_replay[i].bootSalt ||
                (bootEpoch == s_replay[i].bootSalt && seq <= s_replay[i].lastSeq)) {
                return false;
            }
            s_replay[i].bootSalt = bootEpoch;
            s_replay[i].lastSeq = seq;
            s_replay[i].lastSeenSeqOrder = order;
            return true;
        }
        if (!s_replay[i].used && freeIdx < 0) {
            freeIdx = i;
        }
        if (s_replay[i].used && s_replay[i].lastSeenSeqOrder < oldestOrder) {
            oldestOrder = s_replay[i].lastSeenSeqOrder;
            oldestIdx = i;
        }
    }

    int slot = (freeIdx >= 0) ? freeIdx : oldestIdx;
    s_replay[slot].used = true;
    memcpy(s_replay[slot].mac, senderMac, 6);
    s_replay[slot].bootSalt = bootEpoch;
    s_replay[slot].lastSeq = seq;
    s_replay[slot].lastSeenSeqOrder = order;
    return true;
}

/**
 * @brief Advances the persisted NVS boot-epoch block by kBootEpochStride and resets txSeq.
 *
 * Falls back to a high-bit random epoch if NVS cannot be written (e.g., brownout).
 */
static void advanceBootEpochBlock() {
    Preferences prefs;
    if (prefs.begin(kNvsNs, false)) {
        uint32_t stored = prefs.getUInt(kNvsBootCnt, 0);
        uint32_t nextBase = (stored >= s_rtcBootEpoch ? stored : s_rtcBootEpoch) + 1U;
        if (nextBase == 0) nextBase = 1U;
        uint32_t nextCeiling = nextBase + kBootEpochStride;
        if (nextCeiling < nextBase) nextCeiling = 0xFFFFFFFFUL;
        size_t w = prefs.putUInt(kNvsBootCnt, nextCeiling);
        prefs.end();
        if (w == sizeof(uint32_t)) {
            s_rtcBootEpoch = nextBase;
            s_rtcEpochCeiling = nextCeiling;
            s_rtcTxSeq = 0;
            return;
        }
    }
    // Brownout / NVS fallback: use high-bit random range to avoid colliding with prior NVS epochs.
    s_rtcBootEpoch = (esp_random() | 0x80000000UL);
    s_rtcEpochCeiling = s_rtcBootEpoch;
    s_rtcTxSeq = 0;
}

/**
 * @brief Ensures a non-zero monotonic boot epoch on cold boot while preserving RTC state on deep sleep.
 */
static void initMonotonicBootEpoch() {
    if (s_rtcBootEpoch != 0) return; // Deep-sleep wakeup: keep existing RTC counter.
    advanceBootEpochBlock();
}

} // namespace

/**
 * @brief Initializes the radio crypto subsystem, local MAC, boot epoch, and master key.
 *
 * Loads a 32-byte custom key from NVS if provisioned, otherwise derives the bootstrap key.
 * Idempotent after the first call.
 */
void radioCryptoInit() {
    if (s_initialized) return;
    esp_efuse_mac_get_default(s_localMac);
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
        Serial.printf("[RCRYPT] Egyedi KBR2 AES-256-GCM radio kulcs aktiv (ujjlenyomat: %s)\n",
                      radioCryptoGetKeyFingerprint().c_str());
    }
    s_initialized = true;
}

/**
 * @brief Reports whether a custom provisioned key (vs. default bootstrap key) is active.
 */
bool radioCryptoIsCustomKey() {
    if (!s_initialized) radioCryptoInit();
    return s_isCustomKey;
}

/**
 * @brief Validates, persists to NVS, and activates a new 256-bit master key from 64 hex chars.
 *
 * Resets the replay table and advances the boot epoch so subsequent packets use the new key.
 *
 * @param hex64 64-character hexadecimal key string.
 * @return true if the key was valid and saved to NVS.
 */
bool radioCryptoSetKeyHex(const String& hex64) {
    uint8_t candidate[32];
    if (!hexToBytes(hex64, candidate, 32)) {
        mbedtls_platform_zeroize(candidate, sizeof(candidate));
        return false;
    }
    Preferences prefs;
    if (!prefs.begin(kNvsNs, false)) {
        mbedtls_platform_zeroize(candidate, sizeof(candidate));
        return false;
    }
    size_t written = prefs.putBytes(kNvsKey, candidate, 32);
    prefs.end();
    if (written != 32) {
        mbedtls_platform_zeroize(candidate, sizeof(candidate));
        return false;
    }

    memcpy(s_masterKey, candidate, 32);
    mbedtls_platform_zeroize(candidate, sizeof(candidate));
    s_isCustomKey = true;
    s_initialized = true;
    memset(s_replay, 0, sizeof(s_replay));
    s_rtcBootEpoch = 0;
    initMonotonicBootEpoch();
    return true;
}

/**
 * @brief Returns a 12-hex-character SHA-256 fingerprint of the active master key.
 */
String radioCryptoGetKeyFingerprint() {
    if (!s_initialized) radioCryptoInit();
    uint8_t digest[32];
    mbedtls_sha256(s_masterKey, 32, digest, 0);
    char buf[13];
    snprintf(buf, sizeof(buf), "%02X%02X%02X%02X%02X%02X",
             digest[0], digest[1], digest[2], digest[3], digest[4], digest[5]);
    mbedtls_platform_zeroize(digest, sizeof(digest));
    return String(buf);
}

/**
 * @brief Generates a fresh random 256-bit key formatted as 64 uppercase hex characters.
 */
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
    mbedtls_platform_zeroize(key, sizeof(key));
    String res(out);
    mbedtls_platform_zeroize(out, sizeof(out));
    return res;
}

/**
 * @brief Checks whether a received buffer has minimum KBR2 envelope length and magic header.
 */
bool radioCryptoIsEnvelope(const uint8_t* buf, size_t len) {
    return (buf != nullptr && len >= RADIO_CRYPTO_OVERHEAD &&
            memcmp(buf, kMagic, RADIO_CRYPTO_MAGIC_LEN) == 0);
}

/**
 * @brief Copies the 6-byte sender MAC from a KBR2 envelope header into `outMac`.
 */
bool radioCryptoExtractSenderMac(
    const uint8_t* inBuf,
    size_t inLen,
    uint8_t outMac[6]
) {
    if (!outMac || !radioCryptoIsEnvelope(inBuf, inLen)) return false;
    memcpy(outMac, inBuf + RADIO_CRYPTO_MAGIC_LEN, RADIO_CRYPTO_MAC_LEN);
    return true;
}

/**
 * @brief Encrypts and authenticates a plaintext payload into a KBR2 AES-256-GCM envelope.
 *
 * Packet layout: [Magic(4) | SenderMAC(6) | Nonce8(8) | Ciphertext(N) | Tag(RADIO_CRYPTO_TAG_LEN)].
 * The 18-byte header is passed as AAD so any header tampering invalidates the GCM tag.
 *
 * @param plain Plaintext input buffer.
 * @param plainLen Length of plaintext in bytes (must be > 0).
 * @param outBuf Destination buffer for the sealed envelope.
 * @param outCap Capacity of `outBuf` in bytes.
 * @return Total envelope byte length on success, or 0 on error.
 */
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

    if (++s_rtcTxSeq == 0) {
        if (s_rtcBootEpoch < s_rtcEpochCeiling) {
            s_rtcBootEpoch++;
            s_rtcTxSeq = 1;
        } else {
            advanceBootEpochBlock();
            s_rtcTxSeq = 1;
        }
    }

    uint8_t nonce8[RADIO_CRYPTO_NONCE_LEN];
    memcpy(nonce8, &s_rtcBootEpoch, 4);
    memcpy(nonce8 + 4, &s_rtcTxSeq, 4);

    uint8_t subKey[32];
    if (!deriveSenderSubkey(s_localMac, subKey)) {
        mbedtls_platform_zeroize(subKey, sizeof(subKey));
        return 0;
    }

    uint8_t iv12[12];
    buildGcmIv(nonce8, s_localMac, iv12);

    memcpy(outBuf, kMagic, RADIO_CRYPTO_MAGIC_LEN);
    memcpy(outBuf + RADIO_CRYPTO_MAGIC_LEN, s_localMac, RADIO_CRYPTO_MAC_LEN);
    memcpy(outBuf + RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_MAC_LEN, nonce8, RADIO_CRYPTO_NONCE_LEN);

    uint8_t* cipherPtr = outBuf + RADIO_CRYPTO_HDR_LEN;
    uint8_t tagFull[16] = {0};

    mbedtls_gcm_context gcm;
    mbedtls_gcm_init(&gcm);
    int rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, subKey, 256);
    if (rc == 0) {
        rc = mbedtls_gcm_crypt_and_tag(
            &gcm,
            MBEDTLS_GCM_ENCRYPT,
            plainLen,
            iv12, sizeof(iv12),
            outBuf, RADIO_CRYPTO_HDR_LEN, // AAD = magic + senderMac + nonce
            plain,
            cipherPtr,
            sizeof(tagFull), tagFull
        );
    }
    mbedtls_gcm_free(&gcm);
    mbedtls_platform_zeroize(subKey, sizeof(subKey));
    if (rc != 0) return 0;

    memcpy(cipherPtr + plainLen, tagFull, RADIO_CRYPTO_TAG_LEN);
    return totalLen;
}

/**
 * @brief Decrypts, authenticates, and replay-checks a received KBR2 AES-256-GCM envelope.
 *
 * Derives the sender's subkey from the header MAC, verifies the truncated GCM tag in
 * constant time before trusting the payload, and enforces monotonic replay protection.
 * Plaintext output is zeroed if authentication or replay verification fails.
 *
 * @param senderMac Unused legacy parameter; sender identity is authenticated from the envelope AAD.
 * @param inBuf Received KBR2 envelope bytes.
 * @param inLen Envelope length in bytes.
 * @param outPlain Output buffer for decrypted plaintext.
 * @param outCap Capacity of `outPlain` in bytes.
 * @return Decrypted plaintext length on success, or 0 on failure.
 */
size_t radioCryptoOpen(
    const uint8_t* senderMac,
    const uint8_t* inBuf,
    size_t inLen,
    uint8_t* outPlain,
    size_t outCap
) {
    (void)senderMac;
    if (!s_initialized) radioCryptoInit();
    if (!radioCryptoIsEnvelope(inBuf, inLen) || !outPlain) return 0;

    const size_t plainLen = inLen - RADIO_CRYPTO_OVERHEAD;
    if (plainLen == 0 || outCap < plainLen) return 0;

    const uint8_t* envSenderMac = inBuf + RADIO_CRYPTO_MAGIC_LEN;
    const uint8_t* nonce8 = envSenderMac + RADIO_CRYPTO_MAC_LEN;
    const uint8_t* cipherPtr = inBuf + RADIO_CRYPTO_HDR_LEN;
    const uint8_t* tagPtr = cipherPtr + plainLen;

    uint32_t rxBootSalt = 0;
    uint32_t rxSeq = 0;
    memcpy(&rxBootSalt, nonce8, 4);
    memcpy(&rxSeq, nonce8 + 4, 4);

    uint8_t subKey[32];
    if (!deriveSenderSubkey(envSenderMac, subKey)) {
        mbedtls_platform_zeroize(subKey, sizeof(subKey));
        return 0;
    }

    uint8_t iv12[12];
    buildGcmIv(nonce8, envSenderMac, iv12);

    uint8_t expectedTagFull[16] = {0};
    mbedtls_gcm_context gcm;
    mbedtls_gcm_init(&gcm);
    int rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, subKey, 256);
    if (rc == 0) {
        rc = mbedtls_gcm_crypt_and_tag(
            &gcm,
            MBEDTLS_GCM_DECRYPT,
            plainLen,
            iv12, sizeof(iv12),
            inBuf, RADIO_CRYPTO_HDR_LEN, // AAD = magic + senderMac + nonce
            cipherPtr,
            outPlain,
            sizeof(expectedTagFull), expectedTagFull
        );
    }
    mbedtls_gcm_free(&gcm);
    mbedtls_platform_zeroize(subKey, sizeof(subKey));
    if (rc != 0) return 0;

    // Constant-time comparison of the truncated authentication tag.
    uint8_t diff = 0;
    for (size_t i = 0; i < RADIO_CRYPTO_TAG_LEN; i++) {
        diff |= static_cast<uint8_t>(expectedTagFull[i] ^ tagPtr[i]);
    }
    if (diff != 0) {
        memset(outPlain, 0, plainLen);
        return 0;
    }

    // Record (bootSalt, seq) only after GCM tag verification succeeds to prevent unauthenticated cache poisoning.
    if (!checkAndRecordReplay(envSenderMac, rxBootSalt, rxSeq)) {
        memset(outPlain, 0, plainLen);
        return 0;
    }

    return plainLen;
}

/**
 * @brief Legacy hook retained for compatibility; replay protection runs inside radioCryptoOpen().
 */
bool radioCryptoCheckReplayForEnvelope(
    const uint8_t senderMac[6],
    const uint8_t* inBuf,
    size_t inLen
) {
    (void)senderMac;
    (void)inBuf;
    (void)inLen;
    // Under KBR2, radioCryptoOpen already verifies replay using the authenticated envSenderMac.
    return true;
}
