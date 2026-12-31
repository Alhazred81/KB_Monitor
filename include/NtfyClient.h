/**
 * @file NtfyClient.h
 * @brief Push notification and message-polling client for ntfy servers via AT modem HTTP/HTTPS.
 *
 * Manages persisted ntfy configuration (server URL, topic, device nickname, startup alert flag)
 * in NVS (`ntfy_cfg`) and drives SIM7000G AT+HTTP* / TLS commands over a serial Stream
 * to publish alerts and poll JSON/raw message feeds.
 */
#ifndef NTFY_CLIENT_H
#define NTFY_CLIENT_H

#include <Arduino.h>
#include <Stream.h>

/**
 * @brief Notification urgency level mapped to the ntfy `priority` query parameter (1..5).
 */
enum class NtfyPriority {
    Min = 1,      ///< Minimal priority (no sound/vibration).
    Low = 2,      ///< Low priority notification.
    Default = 3,  ///< Standard notification priority.
    High = 4,     ///< High-urgency alert (e.g., emergency stop, theft).
    Max = 5       ///< Maximum/critical urgency level.
};

/**
 * @brief Payload and metadata describing a single ntfy publish request.
 */
struct NtfyMessage {
    const char* topic = nullptr;               ///< Target topic; falls back to gNtfyTopic when null or empty.
    const char* message = nullptr;             ///< Plain-text notification body (required).
    const char* title = nullptr;               ///< Optional URL-encoded notification title.
    const char* tags = nullptr;                ///< Optional emoji/tag metadata (reserved in struct).
    const char* clickUrl = nullptr;            ///< Optional click-action URL (reserved in struct).
    NtfyPriority priority = NtfyPriority::Default; ///< Urgency level sent when non-default.
    bool updateDefaultTopic = false;           ///< If true and topic is non-empty, updates gNtfyTopic in RAM.
};

/**
 * @brief Result returned from polling an ntfy topic endpoint.
 */
struct NtfyPollResult {
    bool success = false;      ///< True when HTTP status is 2xx and the AT transaction completed.
    int httpCode = 0;          ///< Parsed HTTP response code from +HTTPACTION (0 on transport error).
    String rawPayload = "";    ///< Response body read via AT+HTTPREAD when content length > 0.
};

// --- Global Configuration State & Persistence (NVS "ntfy_cfg") ---
extern String gNtfyTopic;      ///< Active default ntfy topic name.
extern String gNtfyServer;     ///< Base ntfy server URL (forced to HTTPS during publish).
extern String gNtfyNickname;   ///< Optional device nickname prefix/identifier.
extern bool gNtfyStartupMsg;   ///< Whether to send a notification on system startup.

/**
 * @brief Loads ntfy server, topic, nickname, and startup flag from NVS into globals.
 */
void loadNtfyConfig();

/**
 * @brief Updates global ntfy settings in RAM and persists them to NVS ("ntfy_cfg").
 * @param server Base ntfy server URL.
 * @param topic Default ntfy topic.
 * @param nickname Device display nickname.
 * @param startupMsg Enable/disable boot notification.
 */
void saveNtfyConfig(const String& server, const String& topic, const String& nickname, bool startupMsg);

/**
 * @brief AT-command-based HTTPS client for publishing to and polling ntfy topics.
 */
class NtfyClient {
public:
    /**
     * @brief Constructs an NtfyClient bound to a modem AT stream.
     * @param modemStream Serial stream connected to the cellular modem.
     * @param defaultTopic Optional default topic parameter (runtime uses gNtfyTopic).
     * @param serverAddress Optional server address parameter (runtime uses gNtfyServer).
     */
    NtfyClient(Stream& modemStream, const char* defaultTopic = "", const char* serverAddress = "ntfy.sh");
    
    /**
     * @brief Sets the global default ntfy topic (`gNtfyTopic`) if non-null.
     * @param topic Null-terminated topic string.
     */
    void setTopic(const char* topic);

    /**
     * @brief Attaches an optional debug output stream for AT command tracing.
     * @param dbgStream Stream pointer, or nullptr to disable extra stream logging.
     */
    void setDebugStream(Stream* dbgStream) { _dbgStream = dbgStream; }

    /**
     * @brief Returns the HTTP status code recorded by the most recent publish or poll call.
     */
    int getLastHttpCode() const { return _lastHttpCode; }

    /**
     * @brief Publishes a notification to the current default topic (`gNtfyTopic`).
     * @param message Notification body text.
     * @param title Optional notification title.
     * @param priority Notification urgency level.
     * @return True if the server responded with HTTP 2xx.
     */
    bool send(const char* message, const char* title = nullptr, NtfyPriority priority = NtfyPriority::Default);

    /**
     * @brief Publishes a notification to an explicit topic.
     * @param topic Target topic name.
     * @param message Notification body text.
     * @param retainTopic If true, updates `gNtfyTopic` to @p topic.
     * @param title Optional notification title.
     * @param priority Notification urgency level.
     * @return True if the server responded with HTTP 2xx.
     */
    bool sendToTopic(const char* topic, const char* message, bool retainTopic = false, const char* title = nullptr, NtfyPriority priority = NtfyPriority::Default);
    
    /**
     * @brief Publishes an NtfyMessage over HTTPS using SIM7000G AT+HTTP* commands.
     *
     * Sanitizes the server URL (enforces HTTPS, strips quotes/CR/LF to prevent AT injection)
     * and filters topic characters to `[A-Za-z0-9_-]`. Configures TLS via `modemTlsConfigureHttps(0)`,
     * streams the body with AT+HTTPDATA, executes POST (`AT+HTTPACTION=1`), and updates `_lastHttpCode`.
     *
     * @param msg Message descriptor to publish.
     * @param timeoutMs Timeout parameter (AT+HTTPACTION currently uses an internal 35000 ms watchdog-safe loop).
     * @return True on HTTP 2xx response, false on validation, AT, or TLS error.
     */
    bool publish(const NtfyMessage& msg, uint32_t timeoutMs = 35000);

    /**
     * @brief Polls `/json?poll=1` on the target topic for queued messages.
     * @param since Optional ntfy `since` filter (e.g., timestamp, duration, or message ID).
     * @param topic Target topic, or nullptr/empty to use `gNtfyTopic`.
     * @param timeoutMs Maximum wait time in ms for +HTTPACTION=0 completion.
     * @return Poll result containing success flag, HTTP status code, and JSON lines payload.
     */
    NtfyPollResult pollMessages(const char* since = nullptr, const char* topic = nullptr, uint32_t timeoutMs = 15000);

    /**
     * @brief Polls `/raw?poll=1` on the target topic for raw message payloads.
     * @param since Optional ntfy `since` filter.
     * @param topic Target topic, or nullptr/empty to use `gNtfyTopic`.
     * @param timeoutMs Maximum wait time in ms for +HTTPACTION=0 completion.
     * @return Poll result containing success flag, HTTP status code, and raw payload.
     */
    NtfyPollResult pollRaw(const char* since = nullptr, const char* topic = nullptr, uint32_t timeoutMs = 15000);

private:
    Stream& _modem;       ///< Reference to the modem UART stream.
    String _defaultTopic; ///< Initial topic storage (runtime active topic is gNtfyTopic).
    String _server;       ///< Initial server storage (runtime active server is gNtfyServer).
    int _lastHttpCode;    ///< Last HTTP status code reported by +HTTPACTION.
    Stream* _dbgStream;   ///< Optional secondary debug log stream.

    /// Drains any pending unread bytes from `_modem` before issuing an AT command.
    void flushInput();

    /// Sends an AT command and waits up to @p timeoutMs for @p expectedResponse or "ERROR".
    bool sendCommand(const String& cmd, const char* expectedResponse, uint32_t timeoutMs);

    /// Sends an AT data command and waits for "DOWNLOAD" or ">" input prompt.
    bool waitForPrompt(const String& cmd, uint32_t timeoutMs);

    /// Writes a formatted `[NTFY]` diagnostic line to `_dbgStream` (if set) and `Serial`.
    void logDebug(const String& str);

    /// Executes `AT+HTTPREAD` and collects the response body lines until "OK" or timeout.
    String readHttpResponseBody(uint32_t timeoutMs);
};

#endif 