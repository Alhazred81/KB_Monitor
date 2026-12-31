/**
 * @file modem_tls.cpp
 * @brief TLS/SSL Root CA provisioning and HTTPS session setup for the SIM7000G modem.
 *
 * Manages uploading the embedded PEM Root CA bundle (DigiCert Global Root G2 and
 * ISRG Root X1) into the modem's internal filesystem and configuring SSL context
 * parameters for authenticated HTTPS requests on the server role.
 */

#include "modem_tls.h"
#include "config.h"

#if CURRENT_DEVICE_ROLE == ROLE_SERVER

#include "modem_mgr.h"
#include <string.h>

namespace {

/// Filename used to store the Root CA bundle inside the modem's CFS filesystem.
static const char* kCaFileName = "kb_root_ca.pem";
/// Tracks whether the CA certificate has been converted and activated in the current session.
static bool sCaReady = false;

// Embedded Root CA bundle: DigiCert Global Root G2 + ISRG Root X1 (Let's Encrypt)
static const char kModemRootCaPem[] PROGMEM =
"-----BEGIN CERTIFICATE-----\n"
"MIIDjjCCAnagAwIBAgIQAzrx5qcRqaC7KGSxHQn65TANBgkqhkiG9w0BAQsFADBhMQswCQYDVQQG\n"
"EwJVUzEVMBMGA1UEChMMRGlnaUNlcnQgSW5jMRkwFwYDVQQLExB3d3cuZGlnaWNlcnQuY29tMSAw\n"
"HgYDVQQDExdEaWdpQ2VydCBHbG9iYWwgUm9vdCBHMjAeFw0xMzA4MDExMjAwMDBaFw0zODAxMTUx\n"
"MjAwMDBaMGExCzAJBgNVBAYTAlVTMRUwEwYDVQQKEwxEaWdpQ2VydCBJbmMxGTAXBgNVBAsTEHd3\n"
"dy5kaWdpY2VydC5jb20xIDAeBgNVBAMTF0RpZ2lDZXJ0IEdsb2JhbCBSb290IEcyMIIBIjANBgkq\n"
"hkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAuzfNNNx7a8myaJCtSnX/RrohCgiN9RlUyfuI2/Ou8jqJ\n"
"kTx65qsGGmvPrC3oXgkkRLpimn7Wo6h+4FR1IAWsULecYxpsMNzaHxmx1x7e/dfgy5SDN67sH0NO\n"
"3Xss0r0upS/kqbitOtSZpLYl6ZtrAGCSYP9PIUkY92eQq2EGnI/yuum06ZIya7XzV+hdG82MHauV\n"
"BJVJ8zUtluNJbd134/tJS7SsVQepj5WztCO7TG1F8PapspUwtP1MVYwnSlcUfIKdzXOS0xZKBgyM\n"
"UNGPHgm+F6HmIcr9g+UQvIOlCsRnKPZzFBQ9RnbDhxSJITRNrw9FDKZJobq7nMWxM4MphQIDAQAB\n"
"o0IwQDAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBhjAdBgNVHQ4EFgQUTiJUIBiV5uNu\n"
"5g/6+rkS7QYXjzkwDQYJKoZIhvcNAQELBQADggEBAGBnKJRvDkhj6zHd6mcY1Yl9PMWLSn/pvtsr\n"
"F9+wX3N3KjITOYFnQoQj8kVnNeyIv/iPsGEMNKSuIEyExtv4NeF22d+mQrvHRAiGfzZ0JFrabA0U\n"
"WTW98kndth/Jsw1HKj2ZL7tcu7XUIOGZX1NGFdtom/DzMNU+MeKNhJ7jitralj41E6Vf8PlwUHBH\n"
"QRFXGU7Aj64GxJUTFy8bJZ918rGOmaFvE7FBcf6IKshPECBV1/MUReXgRPTqh5Uykw7+U0b6LJ3/\n"
"iyK5S9kJRaTepLiaWN0bfVKfjllDiIGknibVb63dDcY3fe0Dkhvld1927jyNxF1WW6LZZm6zNTfl\n"
"MrY=\n"
"-----END CERTIFICATE-----\n"
"-----BEGIN CERTIFICATE-----\n"
"MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAwTzELMAkGA1UE\n"
"BhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2VhcmNoIEdyb3VwMRUwEwYDVQQD\n"
"EwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQG\n"
"EwJVUzEpMCcGA1UEChMgSW50ZXJuZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMT\n"
"DElTUkcgUm9vdCBYMTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54r\n"
"Vygch77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+0TM8ukj1\n"
"3Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6UA5/TR5d8mUgjU+g4rk8K\n"
"b4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sWT8KOEUt+zwvo/7V3LvSye0rgTBIlDHCN\n"
"Aymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyHB5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ\n"
"4Q7e2RCOFvu396j3x+UCB5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf\n"
"1b0SHzUvKBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWnOlFu\n"
"hjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTnjh8BCNAw1FtxNrQH\n"
"usEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbwqHyGO0aoSCqI3Haadr8faqU9GY/r\n"
"OPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CIrU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4G\n"
"A1UdDwEB/wQEAwIBBjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY\n"
"9umbbjANBgkqhkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL\n"
"ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ3BebYhtF8GaV\n"
"0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KKNFtY2PwByVS5uCbMiogziUwt\n"
"hDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJw\n"
"TdwJx4nLCgdNbOhdjsnvzqvHu7UrTkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nx\n"
"e5AW0wdeRlN8NwdCjNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZA\n"
"JzVcoyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq4RgqsahD\n"
"YVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPAmRGunUHBcnWEvgJBQl9n\n"
"JEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57demyPxgcYxn/eR44/KJ4EBs+lVDR3veyJ\n"
"m+kXQ99b21/+jh5Xos1AnX5iItreGCc=\n"
"-----END CERTIFICATE-----\n";

/**
 * @brief Reads from the modem UART until a terminal AT token or timeout occurs.
 *
 * @param timeoutMs Maximum wait time in milliseconds.
 * @return Accumulated raw modem response containing OK, ERROR, '>', or partial data on timeout.
 */
static String readModemLineWait(uint32_t timeoutMs) {
    String resp;
    uint32_t start = millis();
    while (millis() - start < timeoutMs) {
        while (modemSerial.available()) {
            resp += static_cast<char>(modemSerial.read());
        }
        if (resp.indexOf("OK") >= 0 || resp.indexOf("ERROR") >= 0 || resp.indexOf('>') >= 0) {
            break;
        }
        delay(5);
    }
    return resp;
}

} // namespace

/**
 * @brief Ensures the embedded Root CA bundle is uploaded to the modem and converted for TLS.
 *
 * Checks the existing file size via AT+CFSGFIS to avoid redundant flash writes on the modem,
 * streams the PEM data from PROGMEM if missing or mismatched, and converts the certificate
 * into the modem's SSL store.
 *
 * @return true if the CA certificate is ready for server verification, false on modem error.
 */
bool modemTlsEnsureCaCert() {
    if (sCaReady) return true;
    // SEC-FW-05: No permanent failure latch so transient modem errors can be retried later.

    const size_t pemLen = strlen_P(kModemRootCaPem);
    modemDrain(20);
    modemSerial.println("AT+CFSINIT");
    readModemLineWait(1500);

    // Check whether the CA file already exists with the exact byte length to minimize modem flash wear.
    modemSerial.print("AT+CFSGFIS=3,\"");
    modemSerial.print(kCaFileName);
    modemSerial.println("\"");
    String sizeResp = readModemLineWait(1500);
    String expected = "+CFSGFIS: " + String(static_cast<unsigned long>(pemLen));

    // Upload the PEM certificate from PROGMEM if not already present on the modem filesystem.
    bool uploaded = (sizeResp.indexOf(expected) >= 0);
    if (!uploaded) {
        modemSerial.printf("AT+CFSWFILE=3,\"%s\",0,%u,10000\r\n",
                           kCaFileName, static_cast<unsigned>(pemLen));
        String prompt = readModemLineWait(2500);
        if (prompt.indexOf('>') >= 0 || prompt.indexOf("DOWNLOAD") >= 0) {
            for (size_t i = 0; i < pemLen; i++) {
                modemSerial.write(pgm_read_byte(kModemRootCaPem + i));
            }
            modemSerial.flush();
            String wrResp = readModemLineWait(4000);
            uploaded = (wrResp.indexOf("OK") >= 0);
        }
    }

    // Close the modem CFS session before converting the certificate.
    modemSerial.println("AT+CFSTERM");
    readModemLineWait(1000);

    if (!uploaded) {
        diagAdd("[TLS] Figyelem: Root CA feltöltés sikertelen a modemre.");
        return false;
    }

    // Convert the PEM file (type 2 = CA list) into the modem's SSL certificate store.
    modemSerial.print("AT+CSSLCFG=\"convert\",2,\"");
    modemSerial.print(kCaFileName);
    modemSerial.println("\"");
    String convResp = readModemLineWait(2500);
    if (convResp.indexOf("OK") >= 0) {
        sCaReady = true;
        diagAdd("[TLS] Root CA aktiválva (authmode=1).");
        return true;
    }

    diagAdd("[TLS] Root CA convert hiba: " + convResp);
    return false;
}

/**
 * @brief Configures an SSL context and binds the Root CA for verified HTTPS connections.
 *
 * Ensures the Root CA is active, selects TLS 1.2 (sslversion 4), enables server certificate
 * verification (authmode 1), and associates the CA certificate with both CSSLCFG and SHSSL.
 *
 * @param sslCtx Modem SSL context index (typically 0 or 1).
 * @return true if TLS version and authmode configuration commands succeeded.
 */
bool modemTlsConfigureHttps(int sslCtx) {
    if (!modemTlsEnsureCaCert()) {
        return false;
    }
    modemSerial.printf("AT+CSSLCFG=\"sslversion\",%d,4\r\n", sslCtx);
    String r1 = modemReadUntilFinal(1000);
    modemSerial.printf("AT+CSSLCFG=\"authmode\",%d,1\r\n", sslCtx);
    String r2 = modemReadUntilFinal(1000);
    modemSerial.printf("AT+CSSLCFG=\"cacert\",%d,\"%s\"\r\n", sslCtx, kCaFileName);
    modemReadUntilFinal(1000);
    modemSerial.printf("AT+SHSSL=%d,\"%s\"\r\n", sslCtx, kCaFileName);
    modemReadUntilFinal(1000);
    return (r1.indexOf("OK") >= 0 && r2.indexOf("OK") >= 0);
}

#else

/// Stub for non-server device roles where cellular modem TLS is unused.
bool modemTlsEnsureCaCert() { return false; }
/// Stub for non-server device roles where cellular modem TLS is unused.
bool modemTlsConfigureHttps(int) { return false; }

#endif
