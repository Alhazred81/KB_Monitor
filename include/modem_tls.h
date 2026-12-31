/**
 * @file modem_tls.h
 * @brief SIM7000G hardware TLS 1.2 configuration and Root CA provisioning.
 *
 * Uploads the bundled DigiCert Global Root G2 and ISRG Root X1 PEM bundle into
 * the SIM7000G filesystem if needed and configures SSL/HTTPS certificate
 * verification (authmode = 1) on the active SSL context.
 */

#pragma once
#include <Arduino.h>

/**
 * @brief Ensures the bundled Root CA PEM file is stored on the SIM7000G filesystem
 *        and converted for SSL use, avoiding redundant flash writes when size matches.
 * @return true if the CA bundle is ready on the modem (always false on non-server builds).
 */
bool modemTlsEnsureCaCert();

/**
 * @brief Configures a SIM7000G SSL context for TLS 1.2 with Root CA verification
 *        (authmode = 1) and binds it to the HTTP/HTTPS stack via AT+SHSSL.
 * @param sslCtx SIM7000G SSL context index (defaults to 1).
 * @return true if CA provisioning and SSL context configuration succeeded.
 */
bool modemTlsConfigureHttps(int sslCtx = 1);
