#pragma once
#include <Arduino.h>
#include <stddef.h>
#include <stdint.h>

// KBR1 AES-256-GCM csomagszintű rádiós titkosítás és hitelesítés (ESP-NOW + LoRa)
// Keretfelépítés: [4B "KBR1"][4B bootSalt][4B seq][NB ciphertext][8B GCM tag]
static constexpr size_t RADIO_CRYPTO_MAGIC_LEN = 4;
static constexpr size_t RADIO_CRYPTO_NONCE_LEN = 8; // 4B bootSalt + 4B seq
static constexpr size_t RADIO_CRYPTO_TAG_LEN   = 8; // 64-bit GCM tag (20B össz overhead)
static constexpr size_t RADIO_CRYPTO_OVERHEAD  =
    RADIO_CRYPTO_MAGIC_LEN + RADIO_CRYPTO_NONCE_LEN + RADIO_CRYPTO_TAG_LEN; // 20 bájt

void radioCryptoInit();
bool radioCryptoIsCustomKey();
bool radioCryptoSetKeyHex(const String& hex64);
String radioCryptoGetKeyFingerprint();
String radioCryptoGenerateRandomKeyHex();

// Plaintext -> KBR1 AEAD csomag (outCap >= plainLen + 20)
size_t radioCryptoSeal(
    const uint8_t* plain,
    size_t plainLen,
    uint8_t* outBuf,
    size_t outCap
);

// KBR1 AEAD csomag -> plaintext + opcionális replay védelem (senderMac 6 bájt)
// Visszaadja a visszafejtett hosszt, vagy 0-t hiba / hamisítás / replay esetén.
size_t radioCryptoOpen(
    const uint8_t* senderMac,
    const uint8_t* inBuf,
    size_t inLen,
    uint8_t* outPlain,
    size_t outCap
);

// Gyors fejléc-ellenőrzés (KBR1 magic)
bool radioCryptoIsEnvelope(const uint8_t* buf, size_t len);

// Utólagos replay-ellenőrzés (pl. LoRa csomagnál, amikor a küldő MAC csak visszafejtés után ismert)
bool radioCryptoCheckReplayForEnvelope(
    const uint8_t senderMac[6],
    const uint8_t* inBuf,
    size_t inLen
);
