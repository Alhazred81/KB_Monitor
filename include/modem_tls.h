#pragma once
#include <Arduino.h>

// SIM7000G HTTPS TLS 1.2 + Root CA tanúsítvány-ellenőrzés (authmode = 1)
// Beépített Root CA csomag: DigiCert Global Root G2 + ISRG Root X1 (Let's Encrypt)
bool modemTlsEnsureCaCert();
void modemTlsConfigureHttps(int sslCtx = 1);
