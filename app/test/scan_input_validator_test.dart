import 'package:app/services/nfc_frame_service.dart';
import 'package:app/services/scan_input_validator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ScanInputValidator.validateAssetCode', () {
    test('accepts valid hive, box, and frame identifiers', () {
      expect(
        ScanInputValidator.validateAssetCode('AA:BB:CC:DD:EE:01_HONEY_04004')
            .isValid,
        isTrue,
      );
      expect(
        ScanInputValidator.validateAssetCode('HIVE-01.A').sanitizedValue,
        'HIVE-01.A',
      );
    });

    test('rejects URLs, scripts, SQL/PostgREST injections, and traversal', () {
      final malicious = <String>[
        'https://evil.com/payload',
        'http://127.0.0.1/test',
        'javascript:alert(1)',
        '<script>alert(1)</script>',
        "'; DROP TABLE monitors;--",
        'eq.admin',
        '../etc/passwd',
        'HIVE\u202E01',
        'HIVE\u200B01',
        'A' * 200,
      ];
      for (final item in malicious) {
        expect(
          ScanInputValidator.validateAssetCode(item).isValid,
          isFalse,
          reason: 'Should reject: $item',
        );
      }
    });
  });

  group('ScanInputValidator.validateMacAddress', () {
    test('accepts and uppercases valid MAC addresses', () {
      final res = ScanInputValidator.validateMacAddress('aa:bb:cc:dd:ee:ff');
      expect(res.isValid, isTrue);
      expect(res.sanitizedValue, 'AA:BB:CC:DD:EE:FF');
    });

    test('rejects invalid MAC formats', () {
      expect(
        ScanInputValidator.validateMacAddress('AA:BB:CC:DD:EE').isValid,
        isFalse,
      );
      expect(
        ScanInputValidator.validateMacAddress('ZZ:BB:CC:DD:EE:FF').isValid,
        isFalse,
      );
    });
  });

  group('ScanInputValidator.validateNfcUid & NfcFrameService.normalizeSlixUid', () {
    test('accepts valid 64-bit SLIX hex UID', () {
      final res = ScanInputValidator.validateNfcUid('E0:04:01:00:11:22:33:44');
      expect(res.isValid, isTrue);
      expect(res.sanitizedValue, 'E004010011223344');
    });

    test('rejects odd-length or non-hex UIDs', () {
      expect(ScanInputValidator.validateNfcUid('E004011').isValid, isFalse);
      expect(
        ScanInputValidator.validateNfcUid('E0040100112233GG').isValid,
        isFalse,
      );
    });

    test('normalizeSlixUid reverses LSB-first SLIX UID and rejects non-hex strings', () {
      expect(
        NfcFrameService.normalizeSlixUid('44332211000104E0'),
        'E004010011223344',
      );
      expect(NfcFrameService.normalizeSlixUid('???&or=(1.eq.1)'), '');
      expect(NfcFrameService.normalizeSlixUid('E004011'), '');
    });
  });

  group('ScanInputValidator.validateBlePairingQr', () {
    test('accepts valid BLE pairing QR and simple server name', () {
      expect(
        ScanInputValidator.validateBlePairingQr('KB_BLE:A1B2:PIN_123456')
            .isValid,
        isTrue,
      );
      expect(
        ScanInputValidator.validateBlePairingQr('BeeServer_01').isValid,
        isTrue,
      );
    });

    test('rejects injected pairing QR payloads', () {
      expect(
        ScanInputValidator.validateBlePairingQr('https://evil.com').isValid,
        isFalse,
      );
      expect(
        ScanInputValidator.validateBlePairingQr('KB_BLE:A1B2:PIN_12;DROP')
            .isValid,
        isFalse,
      );
    });
  });
}
