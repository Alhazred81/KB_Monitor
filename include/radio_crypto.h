/**
 * @file radio_crypto.h
 * @brief KBR2 AES-256-GCM packet-level radio encryption, sender authentication, and replay protection.
 *
 * Secures ESP-NOW and LoRa frames using per-sender 256-bit subkeys derived via HMAC-SHA256
 * (`KBR2-NODE-SUBKEY-V1:` || senderMac) so distinct nodes never share a (Key, IV) pair.
 * Monotonic (bootEpoch, txSeq) nonces and an RTC-retained replay table survive deep sleep
 * and power loss.
 */
#pragma once
#include <Arduino.h>
#include <stddef.h>
#include <stdint.h>

// KBR2 AES-256-GCM packet-level radio encryption and sender authentication (ESP-NOW + LoRa)
// Frame layout: [4B "KBR2"][6B senderMac][4B bootEpoch][4B seq][N-byte ciphertext][8B GCM tag]
static constexpr size_t RADIO_CRYPTO_MAGIC_LEN = 4;  ///< Magic prefix length ("KBR2").
static constexpr size_t RADIO_CRYPTO_MAC_LEN   = 6;  ///< Authenticated sender MAC length.
static constexpr size_t RADIO_CRYPTO_NONCE_LEN = 8;  ///< 4B monotonic bootEpoch + 4B txSeq.
static constexpr size_t RADIO_CRYPTO_HDR_LEN   =
    RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_MAC_LEN + RADIO_CRYPTO_NONCE_LEN; ///< 18-byte authenticated header (AAD).
static constexpr size_t RADIO_CRYPTO_TAG_LEN   = 8;  ///< Truncated 64-bit AES-GCM authentication tag.
static constexpr size_t RADIO_CRYPTO_OVERHEAD  =
    RADIO_CRYPTO_HDR_LEN + RADIO_CRYPTO_TAG_LEN; ///< 26 bytes total envelope overhead.

/**
 * @brief Initializes the radio crypto subsystem (idempotent).
 *
 * Reads the device eFuse MAC, initializes the monotonic NVS/RTC boot epoch, and loads
 * the 256-bit master key from NVS (`rk_cfg`), falling back to a deterministic bootstrap
 * key if no custom key has been provisioned yet.
 */
void radioCryptoInit();

/**
 * @brief Returns true if a custom 256-bit master key is active (as opposed to the bootstrap key).
 */
bool radioCryptoIsCustomKey();

/**
 * @brief Validates, persists to NVS, and activates a custom 256-bit master key.
 *
 * Side effects: stores the key in NVS (`rk_cfg`), clears the RTC replay table, and
 * advances the monotonic boot epoch.
 *
 * @param hex64 64-character hexadecimal string (32 bytes).
 * @return True if @p hex64 was valid and written to NVS; false otherwise.
 */
bool radioCryptoSetKeyHex(const String& hex64);

/**
 * @brief Computes a 12-hex-character (6-byte) SHA-256 fingerprint of the active master key.
 * @return Uppercase hex fingerprint for key-matching diagnostics without exposing the key.
 */
String radioCryptoGetKeyFingerprint();

/**
 * @brief Generates a random 256-bit key using hardware RNG (`esp_random`) and returns it as 64 uppercase hex chars.
 */
String radioCryptoGenerateRandomKeyHex();

/**
 * @brief Encrypts and authenticates @p plain into a KBR2 AEAD envelope.
 *
 * Increments the RTC monotonic sequence counter (advancing bootEpoch in NVS on wrap),
 * derives this node's subkey, builds a 12-byte GCM IV from (nonce8, localMac[2..5]),
 * and authenticates the 18-byte header as AAD.
 *
 * @param plain Input plaintext buffer (must be non-null and @p plainLen > 0).
 * @param plainLen Length of @p plain in bytes.
 * @param outBuf Destination buffer for the sealed KBR2 frame.
 * @param outCap Capacity of @p outBuf; must be at least `plainLen + RADIO_CRYPTO_OVERHEAD` (26).
 * @return Total sealed envelope size in bytes, or 0 on invalid arguments, insufficient capacity, or cipher error.
 */
size_t radioCryptoSeal(
    const uint8_t* plain,
    size_t plainLen,
    uint8_t* outBuf,
    size_t outCap
);

/**
 * @brief Decrypts, verifies the GCM tag, and enforces anti-replay on a KBR2 envelope.
 *
 * Uses the authenticated sender MAC inside the KBR2 header to derive the sender's subkey
 * and verify the 64-bit GCM tag in constant time, then checks and updates the 24-slot
 * RTC replay table. Zeroes @p outPlain on tag mismatch or replay detection.
 *
 * @param senderMac Unused legacy transport MAC parameter (authentication uses the envelope MAC).
 * @param inBuf Incoming KBR2 packet bytes.
 * @param inLen Length of @p inBuf in bytes.
 * @param outPlain Destination buffer for decrypted plaintext.
 * @param outCap Capacity of @p outPlain (must be >= `inLen - RADIO_CRYPTO_OVERHEAD`).
 * @return Decrypted plaintext length in bytes, or 0 on malformed packet, tampering, or replay.
 */
size_t radioCryptoOpen(
    const uint8_t* senderMac,
    const uint8_t* inBuf,
    size_t inLen,
    uint8_t* outPlain,
    size_t outCap
);

/**
 * @brief Extracts the 6-byte sender MAC address from a KBR2 envelope header.
 * @param inBuf Packet buffer to inspect.
 * @param inLen Packet length in bytes.
 * @param outMac Destination 6-byte array for the extracted MAC.
 * @return True if @p inBuf is a valid KBR2 envelope and @p outMac is non-null.
 */
bool radioCryptoExtractSenderMac(
    const uint8_t* inBuf,
    size_t inLen,
    uint8_t outMac[6]
);

/**
 * @brief Performs a fast structural check for the "KBR2" magic prefix and minimum overhead length.
 * @param buf Packet buffer pointer.
 * @param len Packet length in bytes.
 * @return True if @p len >= RADIO_CRYPTO_OVERHEAD and starts with "KBR2".
 */
bool radioCryptoIsEnvelope(const uint8_t* buf, size_t len);

/**
 * @brief Compatibility entry point for post-decryption replay checks.
 *
 * Under KBR2, `radioCryptoOpen()` already enforces replay protection against the
 * authenticated envelope MAC and nonce, so this function returns true.
 *
 * @param senderMac Sender MAC address (unused).
 * @param inBuf Envelope buffer (unused).
 * @param inLen Envelope length (unused).
 * @return Always true.
 */
bool radioCryptoCheckReplayForEnvelope(
    const uint8_t senderMac[6],
    const uint8_t* inBuf,
    size_t inLen
);
