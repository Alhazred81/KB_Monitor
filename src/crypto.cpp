/**
 * @file crypto.cpp
 * @brief Device-bound XTEA encryption helpers for EEPROM and NVS credential storage.
 *
 * Encrypts and decrypts sensitive configuration strings (Wi-Fi AP/STA passwords,
 * SIM PIN, API tokens, BLE keyrings, and secrets) using a 32-round XTEA cipher
 * keyed from the ESP32 eFuse MAC address, stored in either legacy EEPROM slots
 * or ESP32 Preferences (NVS). Also manages plain SIM CCID storage in EEPROM.
 */

#include "crypto.h"
#include <Preferences.h>

// ─── XTEA (64-bit block, 128-bit key, 32 rounds) ────────────

/**
 * @brief Encrypts a single 64-bit block in place using 32 rounds of XTEA.
 *
 * @param v Two 32-bit words representing the plaintext block (overwritten with ciphertext).
 * @param k Four 32-bit words representing the 128-bit encryption key.
 */
static void xteaEncrypt(uint32_t v[2], const uint32_t k[4]) {
  uint32_t v0=v[0], v1=v[1], sum=0;
  const uint32_t delta=0x9E3779B9;
  for(int i=0;i<32;i++){
    v0 += (((v1<<4)^(v1>>5))+v1) ^ (sum+k[sum&3]);
    sum += delta;
    v1 += (((v0<<4)^(v0>>5))+v0) ^ (sum+k[(sum>>11)&3]);
  }
  v[0]=v0; v[1]=v1;
}

/**
 * @brief Decrypts a single 64-bit block in place using 32 rounds of XTEA.
 *
 * @param v Two 32-bit words representing the ciphertext block (overwritten with plaintext).
 * @param k Four 32-bit words representing the 128-bit decryption key.
 */
static void xteaDecrypt(uint32_t v[2], const uint32_t k[4]) {
  uint32_t v0=v[0], v1=v[1];
  const uint32_t delta=0x9E3779B9;
  uint32_t sum=delta*32;
  for(int i=0;i<32;i++){
    v1 -= (((v0<<4)^(v0>>5))+v0) ^ (sum+k[(sum>>11)&3]);
    sum -= delta;
    v0 -= (((v1<<4)^(v1>>5))+v1) ^ (sum+k[sum&3]);
  }
  v[0]=v0; v[1]=v1;
}

/**
 * @brief Derives a deterministic, device-specific 128-bit XTEA key from ESP32 eFuse MAC.
 *
 * @param k Output array of four 32-bit key words.
 */
static void buildKey(uint32_t k[4]) {
  uint64_t id = ESP.getEfuseMac();
  k[0] = (uint32_t)(id & 0xFFFFFFFF) ^ 0xDEADBEEF;
  k[1] = (uint32_t)(id >> 32)        ^ 0xCAFEBABE;
  k[2] = k[0] ^ 0x13572468;
  k[3] = k[1] ^ 0x86421357;
}

// ─── Single-Block (<= 8 byte) XTEA String Helpers ───────────

/**
 * @brief Encrypts an up-to-8-byte string with XTEA and returns a 16-char hex string.
 *
 * @param plain Plaintext string (truncated to 8 bytes, zero-padded).
 * @return Hexadecimal representation of the 8-byte ciphertext.
 */
String xteaEncryptStr(const String& plain) {
  uint32_t k[4]; buildKey(k);
  uint8_t buf[8] = {0};
  int len = min((int)plain.length(), 8);
  for(int i=0;i<len;i++) buf[i] = (uint8_t)plain[i];
  uint32_t v[2]; memcpy(v, buf, 8);
  xteaEncrypt(v, k);
  memcpy(buf, v, 8);
  String out = "";
  for(int i=0;i<8;i++){
    if(buf[i]<16) out+="0";
    out += String(buf[i], HEX);
  }
  return out;
}

/**
 * @brief Decrypts an 8-byte raw XTEA ciphertext block into a printable ASCII string.
 *
 * @param raw 8-byte encrypted input buffer.
 * @return Decrypted string, or empty String if non-printable bytes are encountered.
 */
String xteaDecryptStr(const uint8_t raw[8]) {
  uint32_t k[4]; buildKey(k);
  uint8_t buf[8];
  memcpy(buf, raw, 8);
  uint32_t v[2]; memcpy(v, buf, 8);
  xteaDecrypt(v, k);
  memcpy(buf, v, 8);
  String out = "";
  for(int i=0;i<8;i++){
    if(buf[i]==0) break;
    if(buf[i]<0x20||buf[i]>0x7E) return "";
    out += (char)buf[i];
  }
  return out;
}

// ─── AP Password: 32 bytes = 4 XTEA blocks (max 31 chars + null) ─

/**
 * @brief Encrypts and persists the Wi-Fi AP password into EEPROM at ADDR_AP_PASS.
 *
 * @param pass Plaintext AP password (up to 31 characters).
 */
void saveApPass(const String& pass) {
  uint32_t k[4]; buildKey(k);
  uint8_t buf[32] = {0};
  int len = min((int)pass.length(), 31);
  for(int i=0;i<len;i++) buf[i] = (uint8_t)pass[i];
  for(int b=0;b<4;b++){
    uint32_t v[2]; memcpy(v, buf+b*8, 8);
    xteaEncrypt(v, k);
    memcpy(buf+b*8, v, 8);
  }
  for(int i=0;i<32;i++) EEPROM.write(ADDR_AP_PASS+i, buf[i]);
  EEPROM.commit();
}

/**
 * @brief Loads and decrypts the Wi-Fi AP password from EEPROM.
 *
 * Falls back to DEFAULT_AP_PASS if EEPROM is erased (all 0xFF), contains invalid
 * non-ASCII bytes, or yields a password shorter than 8 characters.
 *
 * @return Validated AP password string.
 */
String loadApPass() {
  uint32_t k[4]; buildKey(k);
  uint8_t buf[32];
  for(int i=0;i<32;i++) buf[i] = EEPROM.read(ADDR_AP_PASS+i);
  bool allFF=true;
  for(int i=0;i<32;i++) if(buf[i]!=0xFF){allFF=false;break;}
  if(allFF) return DEFAULT_AP_PASS;
  for(int b=0;b<4;b++){
    uint32_t v[2]; memcpy(v, buf+b*8, 8);
    xteaDecrypt(v, k);
    memcpy(buf+b*8, v, 8);
  }
  String out = "";
  for(int i=0;i<31;i++){
    if(buf[i]==0) break;
    if(buf[i]<0x20||buf[i]>0x7E) return DEFAULT_AP_PASS;
    out += (char)buf[i];
  }
  return (out.length()>=8) ? out : DEFAULT_AP_PASS;
}

// ─── SIM PIN Storage ────────────────────────────────────────

/**
 * @brief Encrypts and stores the SIM PIN (up to 8 characters) in EEPROM with a magic flag.
 *
 * @param pin Numeric SIM PIN string.
 */
void savePin(const String& pin) {
  uint32_t k[4]; buildKey(k);
  uint8_t buf[8] = {0};
  int len = min((int)pin.length(), 8);
  for(int i=0;i<len;i++) buf[i] = (uint8_t)pin[i];
  uint32_t v[2]; memcpy(v, buf, 8);
  xteaEncrypt(v, k);
  memcpy(buf, v, 8);
  for(int i=0;i<8;i++) EEPROM.write(ADDR_PIN+i, buf[i]);
  EEPROM.write(ADDR_PIN_FLAG, MAGIC_BYTE);
  EEPROM.commit();
  Serial.println(F("[CRYPTO] PIN elmentve (titkositva)."));
}

/**
 * @brief Loads and validates the XTEA-encrypted SIM PIN from EEPROM.
 *
 * @return Decrypted numeric PIN (>= 4 digits), or empty String if unset or corrupt.
 */
String loadPin() {
  if(EEPROM.read(ADDR_PIN_FLAG) != MAGIC_BYTE) return "";
  uint8_t buf[8];
  for(int i=0;i<8;i++) buf[i] = EEPROM.read(ADDR_PIN+i);
  bool allZ=true, allF=true;
  for(int i=0;i<8;i++){if(buf[i]!=0x00)allZ=false; if(buf[i]!=0xFF)allF=false;}
  if(allZ||allF) return "";
  String pin = xteaDecryptStr(buf);
  if(pin.length()<4) return "";
  for(char c:pin) if(c<'0'||c>'9') return "";
  return pin;
}

/**
 * @brief Wipes the stored SIM PIN and clears its EEPROM validity flag.
 */
void clearPin() {
  for(int i=0;i<8;i++) EEPROM.write(ADDR_PIN+i, 0x00);
  EEPROM.write(ADDR_PIN_FLAG, 0x00);
  EEPROM.commit();
  Serial.println(F("[CRYPTO] PIN torolve."));
}

// ─── SIM CCID Storage ───────────────────────────────────────

/**
 * @brief Saves the last-seen SIM ICCID (up to 19 characters) to EEPROM.
 *
 * @param ccid SIM card ICCID string.
 */
void saveCCID(const String& ccid) {
  int len = min((int)ccid.length(), 19);
  for(int i=0;i<20;i++) EEPROM.write(ADDR_CCID+i, i<len ? (uint8_t)ccid[i] : 0);
  EEPROM.write(ADDR_CCID_FLAG, MAGIC_BYTE);
  EEPROM.commit();
  Serial.println("[CRYPTO] CCID mentve: "+ccid);
}

/**
 * @brief Loads the previously saved SIM ICCID from EEPROM.
 *
 * @return Stored ICCID string, or empty String if not set.
 */
String loadCCID() {
  if(EEPROM.read(ADDR_CCID_FLAG) != MAGIC_BYTE) return "";
  String out = "";
  for(int i=0;i<20;i++){
    char c=(char)EEPROM.read(ADDR_CCID+i);
    if(c==0) break;
    out+=c;
  }
  return out;
}

/**
 * @brief Clears the stored SIM ICCID and its validity flag from EEPROM.
 */
void clearCCID() {
  for(int i=0;i<20;i++) EEPROM.write(ADDR_CCID+i, 0);
  EEPROM.write(ADDR_CCID_FLAG, 0x00);
  EEPROM.commit();
}

// ─── Generic Multi-Block XTEA EEPROM Storage ────────────────

/**
 * @brief Encrypts an arbitrary-length string into a fixed-size EEPROM block using XTEA.
 *
 * Allocates a zero-padded temporary buffer of `blockBytes` (must be a multiple of 8),
 * encrypts each 8-byte block, and writes/commits it to EEPROM.
 *
 * @param addr       Starting EEPROM address.
 * @param blockBytes Size of the EEPROM region in bytes (multiple of 8).
 * @param plain      Plaintext string (truncated to blockBytes - 1 characters).
 */
void xteaSaveBlock(int addr, int blockBytes, const String& plain) {
  uint32_t k[4]; buildKey(k);
  uint8_t* buf = (uint8_t*)calloc(blockBytes, 1);
  if(!buf) return;
  int len = min((int)plain.length(), blockBytes - 1);
  for(int i=0;i<len;i++) buf[i] = (uint8_t)plain[i];
  int blocks = blockBytes / 8;
  for(int b=0;b<blocks;b++){
    uint32_t v[2]; memcpy(v, buf+b*8, 8);
    xteaEncrypt(v, k);
    memcpy(buf+b*8, v, 8);
  }
  for(int i=0;i<blockBytes;i++) EEPROM.write(addr+i, buf[i]);
  EEPROM.commit();
  free(buf);
}

/**
 * @brief Reads and XTEA-decrypts a fixed-size string block from EEPROM.
 *
 * @param addr       Starting EEPROM address.
 * @param blockBytes Size of the EEPROM region in bytes (multiple of 8).
 * @return Decrypted printable ASCII string, or empty String if erased/invalid/OOM.
 */
String xteaLoadBlock(int addr, int blockBytes) {
  uint32_t k[4]; buildKey(k);
  uint8_t* buf = (uint8_t*)malloc(blockBytes);
  if(!buf) return "";
  for(int i=0;i<blockBytes;i++) buf[i] = EEPROM.read(addr+i);

  // Treat uninitialized (all 0xFF) flash/EEPROM regions as empty.
  bool allFF = true;
  for(int i=0;i<blockBytes;i++) if(buf[i]!=0xFF){allFF=false;break;}
  if(allFF){ free(buf); return ""; }

  int blocks = blockBytes / 8;
  for(int b=0;b<blocks;b++){
    uint32_t v[2]; memcpy(v, buf+b*8, 8);
    xteaDecrypt(v, k);
    memcpy(buf+b*8, v, 8);
  }
  String out = "";
  for(int i=0;i<blockBytes-1;i++){
    if(buf[i]==0) break;
    if(buf[i]<0x20 || buf[i]>0x7E){ free(buf); return ""; }
    out += (char)buf[i];
  }
  free(buf);
  return out;
}

// ─── STA (Client) Wi-Fi Credentials ─────────────────────────

/**
 * @brief Encrypts and stores Wi-Fi STA SSID (96B) and password (64B) in EEPROM.
 *
 * @param ssid Target Wi-Fi network SSID.
 * @param pass Wi-Fi network passphrase.
 */
void saveStaCreds(const String& ssid, const String& pass) {
  xteaSaveBlock(ADDR_STA_SSID, 96, ssid);
  xteaSaveBlock(ADDR_STA_PASS, 64, pass);
  EEPROM.write(ADDR_STA_FLAG, MAGIC_BYTE);
  EEPROM.commit();
  Serial.println("[CRYPTO] STA WiFi adatok mentve: " + ssid);
}

/**
 * @brief Loads and decrypts the saved Wi-Fi STA SSID from EEPROM.
 *
 * @return Saved SSID string, or empty String if not configured.
 */
String loadStaSSID() {
  if(EEPROM.read(ADDR_STA_FLAG) != MAGIC_BYTE) return "";
  return xteaLoadBlock(ADDR_STA_SSID, 96);
}

/**
 * @brief Loads and decrypts the saved Wi-Fi STA passphrase from EEPROM.
 *
 * @return Saved passphrase string, or empty String if not configured.
 */
String loadStaPass() {
  if(EEPROM.read(ADDR_STA_FLAG) != MAGIC_BYTE) return "";
  return xteaLoadBlock(ADDR_STA_PASS, 64);
}

/**
 * @brief Zeroes out the stored Wi-Fi STA credentials and clears ADDR_STA_FLAG.
 */
void clearStaCreds() {
  for(int i=0;i<96;i++) EEPROM.write(ADDR_STA_SSID+i, 0);
  for(int i=0;i<64;i++) EEPROM.write(ADDR_STA_PASS+i, 0);
  EEPROM.write(ADDR_STA_FLAG, 0x00);
  EEPROM.commit();
  Serial.println(F("[CRYPTO] STA WiFi adatok torolve."));
}

// ─── XTEA-Encrypted Preferences (NVS) Storage (e.g. Supabase API Keys) ─

/**
 * @brief Encrypts a UTF-8/ASCII string with XTEA and stores it as a blob in ESP32 NVS.
 *
 * If `plain` is empty, removes the key from the given Preferences namespace.
 * Otherwise pads the null-terminated string to an 8-byte XTEA block boundary
 * and writes the encrypted byte array under `key`.
 *
 * @param ns    Preferences namespace name.
 * @param key   NVS key name within the namespace.
 * @param plain Plaintext value to encrypt and store.
 */
void xteaSavePref(const char* ns, const char* key, const String& plain) {
  Preferences p;
  p.begin(ns, false);
  if (plain.length() == 0) {
    p.remove(key);
    p.end();
    return;
  }

  uint32_t k[4]; buildKey(k);
  int rawLen = plain.length() + 1; // +1 for the trailing null terminator
  int paddedLen = ((rawLen + 7) / 8) * 8; // Round up to an 8-byte XTEA block boundary

  uint8_t* buf = (uint8_t*)calloc(paddedLen, 1);
  if (!buf) {
    p.end();
    return;
  }

  memcpy(buf, plain.c_str(), plain.length());
  int blocks = paddedLen / 8;
  for (int b = 0; b < blocks; b++) {
    uint32_t v[2];
    memcpy(v, buf + b * 8, 8);
    xteaEncrypt(v, k);
    memcpy(buf + b * 8, v, 8);
  }

  p.putBytes(key, buf, paddedLen);
  free(buf);
  p.end();
  Serial.println(F("[CRYPTO] Érték XTEA-titkosítva elmentve az NVS-be."));
}

/**
 * @brief Reads and XTEA-decrypts a blob stored by xteaSavePref() from ESP32 NVS.
 *
 * Validates that the stored byte length is a non-zero multiple of 8 and that all
 * decrypted characters before the null terminator are printable ASCII, whitespace
 * (`\t`, `\r`, `\n`), or valid UTF-8 multi-byte sequences (`0x80..0xF4`).
 *
 * @param ns  Preferences namespace name.
 * @param key NVS key name within the namespace.
 * @return Decrypted string, or empty String if missing, corrupt, or wrong device key.
 */
String xteaLoadPref(const char* ns, const char* key) {
  Preferences p;
  p.begin(ns, true);
  size_t len = p.getBytesLength(key);
  if (len == 0 || (len % 8) != 0) {
    p.end();
    return "";
  }

  uint8_t* buf = (uint8_t*)malloc(len + 1);
  if (!buf) {
    p.end();
    return "";
  }

  p.getBytes(key, buf, len);
  p.end();

  uint32_t k[4]; buildKey(k);
  int blocks = len / 8;
  for (int b = 0; b < blocks; b++) {
    uint32_t v[2];
    memcpy(v, buf + b * 8, 8);
    xteaDecrypt(v, k);
    memcpy(buf + b * 8, v, 8);
  }
  buf[len] = 0; // Safety null terminator

  String out = "";
  for (size_t i = 0; i < len; i++) {
    const uint8_t c = buf[i];
    if (c == 0) break;
    // Allow printable ASCII, whitespace/newlines, and valid UTF-8 accented byte ranges (0x80..0xF4).
    const bool okAscii = (c >= 0x20 && c <= 0x7E) || c == '\t' || c == '\r' || c == '\n';
    const bool okUtf8  = (c >= 0x80 && c <= 0xF4);
    if (!okAscii && !okUtf8) {
      free(buf);
      return "";
    }
    out += (char)c;
  }

  free(buf);
  return out;
} 