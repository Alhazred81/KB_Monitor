import 'dart:convert';

class ScanValidationResult {
  final bool isValid;
  final String sanitizedValue;
  final String? errorReason;

  const ScanValidationResult._({
    required this.isValid,
    required this.sanitizedValue,
    this.errorReason,
  });

  factory ScanValidationResult.ok(String value) =>
      ScanValidationResult._(isValid: true, sanitizedValue: value);

  factory ScanValidationResult.reject(String reason) =>
      ScanValidationResult._(
        isValid: false,
        sanitizedValue: '',
        errorReason: reason,
      );
}

/// Szigorú bemenetszűrő és allowlist validátor minden QR-kód és NFC beolvasáshoz.
/// Véd URL/script/SQL/PostgREST/JSON injekció, túlméretes payload, vezérlőkarakterek
/// és láthatatlan Unicode (bidi / zero-width) spoofing ellen.
class ScanInputValidator {
  static const int maxAssetCodeLength = 64;
  static const int maxRawQrLength = 128;
  static const int maxBlePairingLength = 128;

  static DateTime? _lastRejectionNoticeAt;

  /// Spam-/troll-védelem: legfeljebb `cooldown` időnként engedjük a hibaüzenetet/naplózást,
  /// hogy hamis QR/NFC gyors ismétlése ne árassza el a felületet vagy a naplót.
  static bool canShowRejectionFeedback({
    Duration cooldown = const Duration(seconds: 2),
  }) {
    final now = DateTime.now();
    if (_lastRejectionNoticeAt != null &&
        now.difference(_lastRejectionNoticeAt!) < cooldown) {
      return false;
    }
    _lastRejectionNoticeAt = now;
    return true;
  }

  // Vezérlőkarakterek, NULL bájt, láthatatlan zero-width és Unicode bidi spoofing
  static final RegExp _forbiddenChars = RegExp(
    r'[\x00-\x1F\x7F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]',
  );

  // Ismert link / URL / szkript / SQL / PostgREST / path traversal minták
  static final RegExp _dangerousPatterns = RegExp(
    r'(javascript:|data:|vbscript:|file:|mailto:|tel:|sms:|intent:|market:|https?://|ftp://|wss?://|[a-z][a-z0-9+\-.]*://|\bwww\.|<script|</|<img|<svg|<iframe|onerror=|onload=|onclick=|eval\s*\(|alert\s*\(|fetch\s*\(|document\.|window\.|&#|%3c|%3e|%27|%22|%00|\.\.|--|\*|;|\\|\bor\s*\(|\band\s*\(|\beq\.|\bneq\.|\blike\.|drop\s+table|delete\s+from|select\s+.+from|union\s+select|\.(com|net|org|hu|eu|io|co|de|ru|xyz|ly|me|info|biz|top|click|link)\b)',
    caseSensitive: false,
  );

  // Szigorú allowlist kaptár-, fiók-, keret- és eszközazonosítókhoz (perjel '/' nélkül!)
  static final RegExp _assetCodeAllowlist = RegExp(r'^[A-Za-z0-9:_\-.]{3,64}$');

  // Szigorú MAC-cím minta
  static final RegExp _macAllowlist = RegExp(
    r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$',
  );

  // Szigorú NFC UID minta (hex, 4..10 bájt = 8..20 hex karakter)
  static final RegExp _nfcHexAllowlist = RegExp(r'^[0-9A-Fa-f]{8,20}$');

  // Szigorú BLE párosító QR minta (pl. "KB_BLE:A1B2:PIN_123456")
  static final RegExp _blePairingAllowlist = RegExp(
    r'^KB_BLE:[A-Za-z0-9_\-]{2,24}(?::PIN_[0-9]{4,8})?$',
  );
  static final RegExp _simpleServerNameAllowlist = RegExp(
    r'^[A-Za-z0-9_\-]{3,32}$',
  );

  /// Ellenőrzi, hogy a nyers szöveg mentes-e vezérlő-, bidi-, túlméretes és injekciós mintáktól.
  static ScanValidationResult _baseCheck(String raw, {required int maxLen}) {
    if (raw.isEmpty) {
      return ScanValidationResult.reject('Üres beolvasott kód.');
    }
    if (raw.length > maxLen) {
      return ScanValidationResult.reject(
        'Túl hosszú kód (${raw.length} > $maxLen karakter) – elutasítva.',
      );
    }
    if (_forbiddenChars.hasMatch(raw)) {
      return ScanValidationResult.reject(
        'Tiltott vezérlő- vagy láthatatlan Unicode karakter észlelve.',
      );
    }
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return ScanValidationResult.reject('Csak szóközöket tartalmazó kód.');
    }
    if (_dangerousPatterns.hasMatch(trimmed)) {
      return ScanValidationResult.reject(
        'Veszélyes vagy injekció-gyanús minta észlelve – elutasítva.',
      );
    }
    if (trimmed.contains("'") ||
        trimmed.contains('"') ||
        trimmed.contains('`') ||
        trimmed.contains('<') ||
        trimmed.contains('>') ||
        trimmed.contains('&') ||
        trimmed.contains('?') ||
        trimmed.contains('#')) {
      return ScanValidationResult.reject(
        'Nem engedélyezett speciális karakter a kódban.',
      );
    }
    return ScanValidationResult.ok(trimmed);
  }

  /// Kaptár-, fiók-, keret- vagy eszköz QR-kód szigorú ellenőrzése.
  static ScanValidationResult validateAssetCode(String raw) {
    final base = _baseCheck(raw, maxLen: maxRawQrLength);
    if (!base.isValid) return base;

    final String val = base.sanitizedValue;
    if (val.length > maxAssetCodeLength) {
      return ScanValidationResult.reject(
        'Az azonosító túl hosszú (max. $maxAssetCodeLength karakter).',
      );
    }
    if (!_assetCodeAllowlist.hasMatch(val)) {
      return ScanValidationResult.reject(
        'Érvénytelen karakterek az azonosítóban (csak A-Z, 0-9, :, _, -, ., / engedélyezett).',
      );
    }
    if (val.startsWith('/') || val.endsWith('/') || val.contains('//')) {
      return ScanValidationResult.reject('Érvénytelen elválasztó forma a kódban.');
    }
    return ScanValidationResult.ok(val);
  }

  /// Szigorú MAC-cím ellenőrzés.
  static ScanValidationResult validateMacAddress(String raw) {
    final base = _baseCheck(raw, maxLen: 24);
    if (!base.isValid) return base;
    final val = base.sanitizedValue.toUpperCase();
    if (!_macAllowlist.hasMatch(val)) {
      return ScanValidationResult.reject('Érvénytelen MAC-cím formátum.');
    }
    return ScanValidationResult.ok(val);
  }

  /// Szigorú NFC UID ellenőrzés (SLIX / ISO 15693 / Mifare hex, 4..10 bájt).
  static ScanValidationResult validateNfcUid(String raw) {
    if (raw.isEmpty || raw.length > 48 || _forbiddenChars.hasMatch(raw)) {
      return ScanValidationResult.reject('Érvénytelen vagy túl hosszú NFC UID.');
    }
    // Csak hex karaktereket és opcionális ':' / '-' / szóköz elválasztót engedünk meg
    if (!RegExp(r'^[0-9A-Fa-f:\-\s]+$').hasMatch(raw.trim())) {
      return ScanValidationResult.reject(
        'Tiltott karakter az NFC UID-ban (csak hexadecimális érték engedélyezett).',
      );
    }
    final String cleanHex = raw
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), '');
    if (cleanHex.length.isOdd || !_nfcHexAllowlist.hasMatch(cleanHex)) {
      return ScanValidationResult.reject(
        'Érvénytelen NFC UID hossz (${cleanHex.length} hex karakter; 8–20 páros hex kell).',
      );
    }
    return ScanValidationResult.ok(cleanHex);
  }

  /// Szigorú BLE párosító QR ellenőrzés.
  static ScanValidationResult validateBlePairingQr(String raw) {
    final base = _baseCheck(raw, maxLen: maxBlePairingLength);
    if (!base.isValid) return base;

    final String val = base.sanitizedValue;
    if (_blePairingAllowlist.hasMatch(val) ||
        _simpleServerNameAllowlist.hasMatch(val)) {
      return ScanValidationResult.ok(val);
    }
    // Opcionálisan ellenőrzött JSON objektum (pl. szerver QR)
    if (val.startsWith('{') && val.endsWith('}')) {
      try {
        final decoded = jsonDecode(val);
        if (decoded is Map && decoded.length <= 6) {
          return ScanValidationResult.ok(val);
        }
      } catch (_) {}
    }
    return ScanValidationResult.reject(
      'Érvénytelen BLE párosító QR formátum.',
    );
  }
}
