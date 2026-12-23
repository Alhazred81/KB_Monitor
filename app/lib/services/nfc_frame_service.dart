import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'scan_input_validator.dart';

class NfcTagReadEvent {
  final String uid;
  final String rawUid;
  final String tagType;
  final bool isIso15693;
  final DateTime readAt;
  final bool isSimulated;

  const NfcTagReadEvent({
    required this.uid,
    required this.rawUid,
    required this.tagType,
    required this.isIso15693,
    required this.readAt,
    this.isSimulated = false,
  });
}

/// Folyamatos csoportos NFC olvasó szolgáltatás NXP ICODE SLIX / SLIX2 (ISO 15693 / NFC-V) tagekhez.
/// Natív Android ReaderMode (`hive_monitor/nfc` + `hive_monitor/nfc_stream`) csatornát használ,
/// emellett fogadja a külső USB/Bluetooth HID ISO 15693 olvasókat és az asztali szimulációt is.
class NfcFrameService {
  NfcFrameService._();
  static final NfcFrameService instance = NfcFrameService._();

  static const MethodChannel _methodChannel = MethodChannel('hive_monitor/nfc');
  static const EventChannel _eventChannel = EventChannel(
    'hive_monitor/nfc_stream',
  );

  final StreamController<NfcTagReadEvent> _tagController =
      StreamController<NfcTagReadEvent>.broadcast();

  StreamSubscription<dynamic>? _nativeSub;
  final Map<String, DateTime> _recentReads = <String, DateTime>{};
  final math.Random _rng = math.Random();

  bool _isSessionActive = false;
  bool _nativeReaderRunning = false;
  Duration _duplicateCooldown = const Duration(milliseconds: 1200);

  Stream<NfcTagReadEvent> get tagStream => _tagController.stream;
  bool get isSessionActive => _isSessionActive;
  bool get isNativeReaderRunning => _nativeReaderRunning;

  /// Egységesíti a SLIX / ISO 15693 UID formátumot (nagybetűs, elválasztók nélküli hex,
  /// MSB-first `E004...` sorrendben, ha LSB-first `...04E0` érkezik).
  static String normalizeSlixUid(String raw) {
    final String clean = raw
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), '');
    if (clean.isEmpty) {
      return raw.trim().toUpperCase();
    }
    if (clean.length == 16 &&
        !clean.startsWith('E0') &&
        clean.endsWith('E0')) {
      final StringBuffer sb = StringBuffer();
      for (int i = 14; i >= 0; i -= 2) {
        sb.write(clean.substring(i, i + 2));
      }
      return sb.toString();
    }
    return clean;
  }

  static String detectTagTypeFromUid(String uid, {bool isIso15693 = false}) {
    final String norm = normalizeSlixUid(uid);
    if (norm.startsWith('E00401')) return 'SLIX';
    if (norm.startsWith('E004')) return 'SLIX / NXP ISO15693';
    if (isIso15693 || (norm.length == 16 && norm.startsWith('E0'))) {
      return 'ISO15693';
    }
    return 'NFC';
  }

  Future<bool> isNfcAvailable() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final dynamic res = await _methodChannel.invokeMethod('isAvailable');
      return res == true;
    } catch (e) {
      debugPrint('NFC elérhetőség ellenőrzés hiba: $e');
      return false;
    }
  }

  /// Elindítja a folyamatos csoportos SLIX NFC olvasási munkamenetet.
  /// Visszatérési értéke true, ha a natív Android ReaderMode is aktív.
  Future<bool> startBatchSession({
    Duration duplicateCooldown = const Duration(milliseconds: 1200),
  }) async {
    _duplicateCooldown = duplicateCooldown;
    _recentReads.clear();
    _isSessionActive = true;
    _nativeReaderRunning = false;

    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _nativeSub?.cancel();
        _nativeSub = _eventChannel.receiveBroadcastStream().listen(
          (dynamic event) {
            if (event is Map) {
              final String rawUid = (event['rawUid'] ?? event['uid'] ?? '')
                  .toString();
              final String candidate = (event['uid'] ?? rawUid).toString();
              final uidCheck = ScanInputValidator.validateNfcUid(candidate);
              if (!uidCheck.isValid) {
                if (ScanInputValidator.canShowRejectionFeedback()) {
                  debugPrint(
                    '[NFC BIZTONSÁGI SZŰRŐ] Elutasított tag: ${uidCheck.errorReason}',
                  );
                }
                return;
              }
              final String uid = normalizeSlixUid(uidCheck.sanitizedValue);
              if (uid.isEmpty) return;
              final bool isIso = event['isIso15693'] == true;
              final String tech = (event['tech'] ?? '').toString().trim();
              _emitIfNotDuplicate(
                NfcTagReadEvent(
                  uid: uid,
                  rawUid: rawUid.isNotEmpty ? rawUid : uid,
                  tagType: tech.isNotEmpty
                      ? tech
                      : detectTagTypeFromUid(uid, isIso15693: isIso),
                  isIso15693: isIso || uid.startsWith('E0'),
                  readAt: DateTime.now(),
                ),
              );
            }
          },
          onError: (Object err) {
            debugPrint('NFC stream hiba: $err');
          },
        );

        final dynamic started = await _methodChannel.invokeMethod(
          'startReaderMode',
        );
        _nativeReaderRunning = started == true;
      } catch (e) {
        debugPrint('Natív SLIX ReaderMode nem elérhető: $e');
        _nativeReaderRunning = false;
      }
    }

    return _nativeReaderRunning;
  }

  Future<void> stopBatchSession() async {
    _isSessionActive = false;
    _nativeReaderRunning = false;
    await _nativeSub?.cancel();
    _nativeSub = null;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _methodChannel.invokeMethod('stopReaderMode');
      } catch (_) {}
    }
  }

  /// Külső USB/Bluetooth HID ISO 15693 olvasó vagy kézi bevitel beküldése ugyanabba a csatornába.
  bool emitManualOrHidUid(
    String rawUid, {
    String? tagType,
    bool isSimulated = false,
  }) {
    final check = ScanInputValidator.validateNfcUid(rawUid);
    if (!check.isValid) {
      debugPrint('NfcFrameService elutasított kézi/HID UID: ${check.errorReason}');
      return false;
    }
    final String uid = check.sanitizedValue;
    final bool isIso = uid.length == 16 && uid.startsWith('E0');
    return _emitIfNotDuplicate(
      NfcTagReadEvent(
        uid: uid,
        rawUid: uid,
        tagType: tagType ?? detectTagTypeFromUid(uid, isIso15693: isIso),
        isIso15693: isIso,
        readAt: DateTime.now(),
        isSimulated: isSimulated,
      ),
    );
  }

  /// Teszteléshez szabványos NXP ICODE SLIX 64-bites UID generálása (`E00401...`).
  String generateSimulatedSlixUid() {
    final StringBuffer sb = StringBuffer('E00401');
    for (int i = 0; i < 10; i++) {
      sb.write(_rng.nextInt(16).toRadixString(16).toUpperCase());
    }
    return sb.toString();
  }

  bool _emitIfNotDuplicate(NfcTagReadEvent event) {
    final DateTime now = DateTime.now();
    final DateTime? last = _recentReads[event.uid];
    if (last != null && now.difference(last) < _duplicateCooldown) {
      return false;
    }
    _recentReads[event.uid] = now;
    try {
      HapticFeedback.selectionClick();
    } catch (_) {}
    if (!_tagController.isClosed) {
      _tagController.add(event);
    }
    return true;
  }
}
