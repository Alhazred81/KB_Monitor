// Strict input sanitizer and allowlist validator for QR codes, MAC addresses, NFC UIDs,
// and BLE pairing payloads. Guards downstream storage, PostgREST queries, and UI rendering
// against injection, path traversal, oversized payloads, and invisible Unicode spoofing.

import 'dart:convert';

/// Outcome of validating a scanned QR, NFC, or BLE pairing input string.
class ScanValidationResult {
  /// Whether the input passed all allowlist and security checks.
  final bool isValid;

  /// Trimmed/normalized safe value when [isValid] is `true`; empty string otherwise.
  final String sanitizedValue;

  /// Localized rejection reason when [isValid] is `false`.
  final String? errorReason;

  const ScanValidationResult._({
    required this.isValid,
    required this.sanitizedValue,
    this.errorReason,
  });

  /// Constructs a successful validation result containing the sanitized [value].
  factory ScanValidationResult.ok(String value) =>
      ScanValidationResult._(isValid: true, sanitizedValue: value);

  /// Constructs a rejected validation result with a human-readable [reason].
  factory ScanValidationResult.reject(String reason) =>
      ScanValidationResult._(
        isValid: false,
        sanitizedValue: '',
        errorReason: reason,
      );
}

/// Strict input filter and allowlist validator for all QR code and NFC scans.
/// Protects against URL/script/SQL/PostgREST/JSON injection, oversized payloads,
/// control characters, and invisible Unicode (bidi / zero-width) spoofing.
class ScanInputValidator {
  /// Maximum allowed length for a normalized hive, super, frame, or device identifier.
  static const int maxAssetCodeLength = 64;

  /// Maximum raw character length accepted for general QR payloads before trimming.
  static const int maxRawQrLength = 128;

  /// Maximum raw character length accepted for BLE pairing QR payloads.
  static const int maxBlePairingLength = 128;

  static DateTime? _lastRejectionNoticeAt;

  /// Rate-limits rejection feedback/logging to at most once per [cooldown] interval
  /// so rapid repeated scans of a spoofed QR/NFC tag cannot flood the UI or logs.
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

  // Control characters, NULL byte, invisible zero-width spaces, and Unicode bidirectional spoofing marks.
  static final RegExp _forbiddenChars = RegExp(
    r'[\x00-\x1F\x7F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]',
  );

  // Known link / URL / script / SQL / PostgREST operator / path-traversal patterns.
  static final RegExp _dangerousPatterns = RegExp(
    r'(javascript:|data:|vbscript:|file:|mailto:|tel:|sms:|intent:|market:|https?://|ftp://|wss?://|[a-z][a-z0-9+\-.]*://|\bwww\.|<script|</|<img|<svg|<iframe|onerror=|onload=|onclick=|eval\s*\(|alert\s*\(|fetch\s*\(|document\.|window\.|&#|%3c|%3e|%27|%22|%00|\.\.|--|\*|;|\\|\bor\s*\(|\band\s*\(|\beq\.|\bneq\.|\blike\.|drop\s+table|delete\s+from|select\s+.+from|union\s+select|\.(com|net|org|hu|eu|io|co|de|ru|xyz|ly|me|info|biz|top|click|link)\b)',
    caseSensitive: false,
  );

  // Strict allowlist for hive, super, frame, and device identifiers (slash '/' intentionally excluded).
  static final RegExp _assetCodeAllowlist = RegExp(r'^[A-Za-z0-9:_\-.]{3,64}$');

  // Strict colon-separated 6-octet MAC address pattern.
  static final RegExp _macAllowlist = RegExp(
    r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$',
  );

  // Strict NFC UID pattern (hexadecimal, 4..10 bytes = 8..20 hex characters).
  static final RegExp _nfcHexAllowlist = RegExp(r'^[0-9A-Fa-f]{8,20}$');

  // Strict BLE pairing QR pattern (e.g. "KB_BLE:A1B2:PIN_123456") or simple server name.
  static final RegExp _blePairingAllowlist = RegExp(
    r'^KB_BLE:[A-Za-z0-9_\-]{2,24}(?::PIN_[0-9]{4,8})?$',
  );
  static final RegExp _simpleServerNameAllowlist = RegExp(
    r'^[A-Za-z0-9_\-]{3,32}$',
  );

  // Verifies that raw input is non-empty, within [maxLen], and free of control, bidi, and injection tokens.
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
    // Block quotes, HTML/query/fragment delimiters that could break URLs, SQL, or HTML contexts.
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

  /// Strictly validates a hive, super, frame, or hardware asset QR code.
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
        'Érvénytelen karakterek az azonosítóban (csak A-Z, 0-9, :, _, -, . engedélyezett).',
      );
    }
    return ScanValidationResult.ok(val);
  }

  /// Strictly validates and uppercases a colon-separated MAC address.
  static ScanValidationResult validateMacAddress(String raw) {
    final base = _baseCheck(raw, maxLen: 24);
    if (!base.isValid) return base;
    final val = base.sanitizedValue.toUpperCase();
    if (!_macAllowlist.hasMatch(val)) {
      return ScanValidationResult.reject('Érvénytelen MAC-cím formátum.');
    }
    return ScanValidationResult.ok(val);
  }

  /// Strictly validates an NFC tag UID (SLIX / ISO 15693 / Mifare hex, 4..10 bytes).
  static ScanValidationResult validateNfcUid(String raw) {
    if (raw.isEmpty || raw.length > 48 || _forbiddenChars.hasMatch(raw)) {
      return ScanValidationResult.reject('Érvénytelen vagy túl hosszú NFC UID.');
    }
    // Allow only hexadecimal digits and optional ':', '-', or whitespace separators.
    if (!RegExp(r'^[0-9A-Fa-f:\-\s]+$').hasMatch(raw.trim())) {
      return ScanValidationResult.reject(
        'Tiltott karakter az NFC UID-ban (csak hexadecimális érték engedélyezett).',
      );
    }
    final String cleanHex = raw
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), '');
    // Byte-aligned UIDs must have an even nibble count between 8 and 20 hex chars.
    if (cleanHex.length.isOdd || !_nfcHexAllowlist.hasMatch(cleanHex)) {
      return ScanValidationResult.reject(
        'Érvénytelen NFC UID hossz (${cleanHex.length} hex karakter; 8–20 páros hex kell).',
      );
    }
    return ScanValidationResult.ok(cleanHex);
  }

  /// Strictly validates a BLE pairing QR payload (prefixed format, server name, or bounded JSON).
  static ScanValidationResult validateBlePairingQr(String raw) {
    final base = _baseCheck(raw, maxLen: maxBlePairingLength);
    if (!base.isValid) return base;

    final String val = base.sanitizedValue;
    if (_blePairingAllowlist.hasMatch(val) ||
        _simpleServerNameAllowlist.hasMatch(val)) {
      return ScanValidationResult.ok(val);
    }
    // Optionally accept a small JSON object (e.g., server provisioning QR) with at most 6 keys.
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
