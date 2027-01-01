// 3-tier hybrid "Boss at the Apiary" (Boss Presence & Data Mule) service:
// 1. Local BLE HMAC-SHA256 challenge-response responder (disarms the 5-second
//    pre-alarm even with 0% cellular signal) + local Wi-Fi AP (192.168.4.1)
//    fallback channel + Data Mule telemetry harvesting.
// 2. Automatic GPS pre-arrival window (<= 5 km) uploaded to the Supabase
//    `apiary_presence` table while 4G connectivity is still available en route.
// 3. Manual "Heading to Field" pre-arming activated on home Wi-Fi before departure.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../hive_model.dart';
import 'secure_kv_store.dart';
import 'hive_repository.dart';

/// 3-tier hybrid "Boss at the Apiary" (Boss Presence & Data Mule) service.
///
/// Coordinates:
/// 1. Local BLE HMAC-SHA256 challenge-response handshakes (disarming the 5 s
///    pre-alarm offline), a local Wi-Fi AP (`192.168.4.1`) fallback, and
///    bidirectional Data Mule synchronization.
/// 2. Automatic GPS pre-arrival reporting (`<= 5 km`) to Supabase `apiary_presence`.
/// 3. Manual field-session pre-arming prior to arriving at the apiary.
class BossPresenceService extends ChangeNotifier {
  /// Shared singleton instance of [BossPresenceService].
  static final BossPresenceService instance = BossPresenceService._internal();
  BossPresenceService._internal() {
    _init();
  }

  /// Nordic UART Service (NUS) UUID exposed by the BeeServer ESP32 gateway.
  static const String kBleServiceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';

  /// NUS RX characteristic UUID used to send commands/responses to the server.
  static const String kBleRxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';

  /// NUS TX characteristic UUID used to receive nonces, acks, and Data Mule bundles.
  static const String kBleTxUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

  /// BLE Manufacturer ID (`0xBEE7`) emitted by a hive monitor (or gateway) when
  /// physically moved in the presence of an authorized beekeeper phone.
  static const int kMotionPingManufacturerId = 0xBEE7;

  /// Distance threshold (5 km) for automatic GPS pre-arrival presence reporting.
  static const double kPreArrivalRadiusMeters = 5000.0; // 5 km pre-arrival radius

  http.Client? _httpClientInstance;
  // Lazily creates a bounded HTTP client with short idle timeout for local AP requests.
  http.Client get _httpClient {
    if (_httpClientInstance != null) return _httpClientInstance!;
    final raw = HttpClient()
      ..maxConnectionsPerHost = 1
      ..idleTimeout = const Duration(seconds: 4);
    _httpClientInstance = IOClient(raw);
    return _httpClientInstance!;
  }

  /// Immediately closes any open HTTP sockets used for Wi-Fi AP handshakes.
  void closeNetworkConnections() {
    final client = _httpClientInstance;
    _httpClientInstance = null;
    try {
      client?.close();
    } catch (_) {}
  }

  String _deviceId = 'BOSS_PHONE_MAIN';
  String _sharedSecret = '';
  bool _autoResponderEnabled = true;

  DateTime? _validUntil;
  String _activeSource = 'none'; // 'ble_verified', 'wifi_ap_verified', 'gps_pre_arrival', 'manual_pre_arm', 'none'
  String _lastServerName = '';
  double? _nearestDistanceMeters;
  String? _nearestHiveName;
  int _lastMuleIngestedCount = 0;
  DateTime? _lastMuleSyncAt;
  DateTime? _lastSupabasePresencePushAt;

  Timer? _bleScanTimer;
  Timer? _migrationGuardTimer;
  StreamSubscription<List<ScanResult>>? _migrationGuardScanSub;
  bool _isMigrationGuardScanning = false;
  bool _repoListenerAttached = false;
  final Map<String, int> _lastSeenBleMotionSeq = <String, int>{};
  bool _isBleBusy = false;
  bool _isForeground = true;

  /// Current shared HMAC secret used to authenticate local BLE/Wi-Fi challenges.
  String get sharedSecret => _sharedSecret;

  /// Whether automatic GPS/local presence responding is enabled.
  bool get autoResponderEnabled => _autoResponderEnabled;

  /// Active verification source (`'ble_verified'`, `'wifi_ap_verified'`,
  /// `'gps_pre_arrival'`, `'manual_pre_arm'`, or `'none'` if expired).
  String get activeSource => isPresenceActive ? _activeSource : 'none';

  /// Name of the BeeServer node that last authenticated this device.
  String get lastServerName => _lastServerName;

  /// Distance in meters to the closest known hive from the last GPS evaluation.
  double? get nearestDistanceMeters => _nearestDistanceMeters;

  /// Display name of the closest hive from the last GPS evaluation.
  String? get nearestHiveName => _nearestHiveName;

  /// Number of telemetry records ingested during the last Data Mule pull.
  int get lastMuleIngestedCount => _lastMuleIngestedCount;

  /// Timestamp of the last successful Data Mule synchronization.
  DateTime? get lastMuleSyncAt => _lastMuleSyncAt;

  /// Whether a presence or pre-arrival window is currently valid.
  bool get isPresenceActive =>
      _validUntil != null && _validUntil!.isAfter(DateTime.now());

  /// Whether presence was cryptographically verified directly with a local gateway
  /// via BLE or the local Wi-Fi access point.
  bool get isLocallyVerified =>
      isPresenceActive &&
      (_activeSource == 'ble_verified' || _activeSource == 'wifi_ap_verified');

  /// Remaining presence window duration rounded up to whole minutes.
  int get remainingMinutes {
    if (!isPresenceActive || _validUntil == null) return 0;
    final secs = _validUntil!.difference(DateTime.now()).inSeconds;
    return secs <= 0 ? 0 : (secs / 60).ceil();
  }

  /// Human-readable Hungarian status summary of the current presence state for UI display.
  String get statusSummary {
    if (!isPresenceActive) {
      return _autoResponderEnabled
          ? 'Automatikus Főni-jeladó készenlétben (BLE + GPS)'
          : 'Automatikus Főni-jeladó kikapcsolva';
    }
    final int mins = remainingMinutes;
    switch (_activeSource) {
      case 'ble_verified':
        return 'BLE Főni-kézfogás aktív (${_lastServerName.isNotEmpty ? _lastServerName : "BeeServer"}, még $mins perc)';
      case 'wifi_ap_verified':
        return 'Helyi Wi-Fi Főni-kézfogás aktív (még $mins perc)';
      case 'manual_pre_arm':
        return 'Terepi mód előre aktiválva (még $mins perc + BLE keresés aktív)';
      case 'gps_pre_arrival':
      default:
        final distKm = _nearestDistanceMeters != null
            ? ' (${(_nearestDistanceMeters! / 1000).toStringAsFixed(1)} km)'
            : '';
        return 'Telephely közelében$distKm – előjelzés aktív (még $mins perc)';
    }
  }

  // Loads persisted device ID, HMAC shared secret, auto-responder preference,
  // and any still-valid presence window from secure/shared storage.
  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedId = prefs.getString('boss_device_id');
      if (savedId != null && savedId.isNotEmpty) {
        _deviceId = savedId;
      } else {
        _deviceId =
            'BOSS_${Platform.operatingSystem.toUpperCase()}_${DateTime.now().millisecondsSinceEpoch.toRadixString(36).toUpperCase()}';
        await prefs.setString('boss_device_id', _deviceId);
      }
      final savedSecret = await SecureKvStore.instance.read(
        'boss_hmac_secret',
        legacyPrefsKey: 'boss_hmac_secret',
      );
      // Replace missing or deprecated default placeholder secrets with a cryptographically random key.
      if (savedSecret != null &&
          savedSecret.trim().length >= 8 &&
          savedSecret.trim() != 'KB_FONI_2026_SECRET') {
        _sharedSecret = savedSecret.trim();
      } else {
        _sharedSecret = generateRandomStaticKey();
        await SecureKvStore.instance.write(
          'boss_hmac_secret',
          _sharedSecret,
          removeLegacyPrefsKey: 'boss_hmac_secret',
        );
      }
      _autoResponderEnabled = prefs.getBool('boss_auto_responder') ?? true;
      final savedUntil = prefs.getString('boss_valid_until');
      final savedSource = prefs.getString('boss_active_source');
      if (savedUntil != null) {
        final dt = DateTime.tryParse(savedUntil)?.toLocal();
        if (dt != null && dt.isAfter(DateTime.now())) {
          _validUntil = dt;
          _activeSource = savedSource ?? 'manual_pre_arm';
        }
      }
    } catch (_) {}

    _bleScanTimer?.cancel();
    _bleScanTimer = null;
    if (!_repoListenerAttached) {
      _repoListenerAttached = true;
      HiveRepository.instance.addListener(_syncMigrationMotionBleGuard);
    }
    _syncMigrationMotionBleGuard();
    notifyListeners();
  }

  // Persists the shared HMAC secret in SecureKvStore and presence state in SharedPreferences.
  Future<void> _persistState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await SecureKvStore.instance.write(
        'boss_hmac_secret',
        _sharedSecret,
        removeLegacyPrefsKey: 'boss_hmac_secret',
      );
      await prefs.setBool('boss_auto_responder', _autoResponderEnabled);
      if (_validUntil != null && _validUntil!.isAfter(DateTime.now())) {
        await prefs.setString(
          'boss_valid_until',
          _validUntil!.toUtc().toIso8601String(),
        );
        await prefs.setString('boss_active_source', _activeSource);
      } else {
        await prefs.remove('boss_valid_until');
        await prefs.remove('boss_active_source');
      }
    } catch (_) {}
  }

  /// Updates foreground/background state, canceling BLE timers and closing open
  /// sockets when backgrounded, and resuming the migration BLE motion guard when foregrounded.
  void setForegroundState(bool inForeground) {
    if (_isForeground == inForeground) return;
    _isForeground = inForeground;
    if (inForeground) {
      _bleScanTimer?.cancel();
      _bleScanTimer = null;
      _syncMigrationMotionBleGuard();
    } else {
      _bleScanTimer?.cancel();
      _bleScanTimer = null;
      _stopMigrationMotionBleGuard();
      closeNetworkConnections();
    }
  }

  // Starts or stops the low-duty BLE 0xBEE7 motion scanner automatically based on
  // whether the app is in the foreground and at least one hive is selected for migration.
  void _syncMigrationMotionBleGuard() {
    final bool shouldListen =
        _isForeground &&
        !kIsWeb &&
        (Platform.isAndroid || Platform.isIOS) &&
        HiveRepository.instance.hasAnyHiveSelectedForMigration;

    if (!shouldListen) {
      _stopMigrationMotionBleGuard();
      return;
    }
    if (_migrationGuardTimer != null) return;

    _migrationGuardScanSub ??= FlutterBluePlus.onScanResults.listen(
      _onMigrationMotionScanResults,
    );
    // Run an immediate scan window, then repeat every 4.5 s (3.6 s active window)
    // while migration loading is active so 380 ms monitor bursts are caught reliably.
    unawaited(_pulseMigrationMotionScanWindow());
    _migrationGuardTimer = Timer.periodic(
      const Duration(milliseconds: 4500),
      (_) => unawaited(_pulseMigrationMotionScanWindow()),
    );
  }

  void _stopMigrationMotionBleGuard() {
    _migrationGuardTimer?.cancel();
    _migrationGuardTimer = null;
    final sub = _migrationGuardScanSub;
    _migrationGuardScanSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (_isMigrationGuardScanning && !_isBleBusy) {
      _isMigrationGuardScanning = false;
      try {
        unawaited(FlutterBluePlus.stopScan());
      } catch (_) {}
    } else {
      _isMigrationGuardScanning = false;
    }
  }

  Future<void> _pulseMigrationMotionScanWindow() async {
    if (_isBleBusy || _isMigrationGuardScanning) return;
    if (!_isForeground ||
        !HiveRepository.instance.hasAnyHiveSelectedForMigration) {
      _stopMigrationMotionBleGuard();
      return;
    }
    try {
      final bool supported = await FlutterBluePlus.isSupported;
      if (!supported || _isBleBusy) return;
      final adapterState = await FlutterBluePlus.adapterState.first.timeout(
        const Duration(milliseconds: 800),
        onTimeout: () => BluetoothAdapterState.unknown,
      );
      if (adapterState != BluetoothAdapterState.on || _isBleBusy) return;

      _isMigrationGuardScanning = true;
      await FlutterBluePlus.startScan(
        timeout: const Duration(milliseconds: 3600),
      );
    } catch (_) {
    } finally {
      _isMigrationGuardScanning = false;
    }
  }

  void _onMigrationMotionScanResults(List<ScanResult> results) {
    if (!HiveRepository.instance.hasAnyHiveSelectedForMigration) return;
    for (final r in results) {
      final List<int>? mfg =
          r.advertisementData.manufacturerData[kMotionPingManufacturerId];
      if (mfg == null || mfg.length < 11) continue;
      // Payload: [0..5] = 6B Wi-Fi STA MAC, [6] = flags (0x01), [7..8] = tilt*10 BE, [9..10] = seq BE
      final int flags = mfg[6] & 0xFF;
      if ((flags & 0x01) == 0) continue;

      final String mac = List<String>.generate(
        6,
        (i) => (mfg[i] & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase(),
      ).join(':');
      final double tiltDeg = (((mfg[7] & 0xFF) << 8) | (mfg[8] & 0xFF)) / 10.0;
      final int seq = ((mfg[9] & 0xFF) << 8) | (mfg[10] & 0xFF);

      if (seq > 0 && _lastSeenBleMotionSeq[mac] == seq) {
        continue;
      }
      if (seq > 0) {
        _lastSeenBleMotionSeq[mac] = seq;
      }
      HiveRepository.instance.handleDetectedHiveMovement(
        hiveMacOrId: mac,
        tiltDeg: tiltDeg,
        eventSeq: seq,
        source: 'BLE közvetlen monitorjel',
      );
    }
  }

  /// Enables or disables the automatic presence responder and persists the choice.
  Future<void> setAutoResponderEnabled(bool enabled) async {
    _autoResponderEnabled = enabled;
    await _persistState();
    if (enabled) {
      _bleScanTimer?.cancel();
      _bleScanTimer = null;
    } else {
      _bleScanTimer?.cancel();
      _bleScanTimer = null;
    }
    notifyListeners();
  }

  /// Generates a short pairing-free static BLE key (e.g., `BMK-A7F3C91E`) for
  /// manual key rotation.
  String generateRandomStaticKey() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rnd = Random.secure();
    final suffix = List.generate(
      8,
      (_) => chars[rnd.nextInt(chars.length)],
    ).join();
    return 'BMK-$suffix';
  }

  /// Saves a new static BLE [newSecret] locally (minimum 6 chars) and uploads
  /// it to Supabase so the gateway server can forward it to hive monitors.
  ///
  /// Returns `false` immediately if [newSecret] is shorter than 6 characters.
  Future<bool> updateSharedSecret(String newSecret) async {
    final clean = newSecret.trim();
    if (clean.length < 6) return false;
    _sharedSecret = clean;
    await _persistState();
    notifyListeners();
    return HiveRepository.instance.upsertStaticBleKeyToSupabase(clean);
  }

  /// Synchronizes the static BLE key from Supabase in case it was rotated from
  /// another device.
  Future<void> syncStaticKeyFromSupabase() async {
    final remoteKey = await HiveRepository.instance
        .fetchStaticBleKeyFromSupabase();
    if (remoteKey != null && remoteKey.length >= 6 && remoteKey != _sharedSecret) {
      _sharedSecret = remoteKey;
      await _persistState();
      notifyListeners();
    }
  }

  /// Computes the lowercase 64-character HMAC-SHA256 hex digest matching
  /// `computeHmacSha256Hex()` in the ESP32 `ble_comm.cpp` firmware.
  String computeHmacSha256Hex(String nonce) {
    final hmac = Hmac(sha256, utf8.encode(_sharedSecret));
    return hmac.convert(utf8.encode(nonce)).toString().toLowerCase();
  }

  /// Manually pre-arms a field session before departure (while home Wi-Fi or
  /// cellular coverage is still available) and immediately attempts a local
  /// BLE / Wi-Fi AP handshake in case the user is already at the apiary.
  Future<void> activateManualFieldSession({int durationMinutes = 90}) async {
    final until = DateTime.now().add(Duration(minutes: durationMinutes));
    _validUntil = until;
    if (!isLocallyVerified) {
      _activeSource = 'manual_pre_arm';
    }
    await _persistState();
    notifyListeners();

    await HiveRepository.instance.upsertBossPresenceToSupabase(
      deviceId: _deviceId,
      authSource: _activeSource,
      validUntil: until,
      distanceMeters: _nearestDistanceMeters,
    );

    // Attempt an immediate local BLE / Wi-Fi AP handshake if already near the hives.
    await tryLocalServerHandshake(durationMinutes: durationMinutes);
  }

  /// Manually terminates the active field session, clears local and Supabase
  /// presence state, and immediately restores armed perimeter protection.
  Future<void> endFieldSession() async {
    _validUntil = null;
    _activeSource = 'none';
    await _persistState();
    notifyListeners();
    await HiveRepository.instance.clearBossPresenceInSupabase(_deviceId);
  }

  /// Evaluates [userPosition] against all registered hives and automatically
  /// reports a 90-minute pre-arrival window to Supabase when within 5 km.
  ///
  /// Throttles Supabase presence pings to at most once every 5 minutes unless
  /// presence was not yet active, preserving battery and mobile data.
  Future<void> evaluatePositionAndReportPresence(LatLng userPosition) async {
    if (!_autoResponderEnabled) return;
    final hives = HiveRepository.instance.hives;
    if (hives.isEmpty) return;

    double bestDist = double.infinity;
    HiveData? closest;
    for (final h in hives) {
      // Skip hives with uninitialized (0, 0) coordinates.
      if (h.location.latitude.abs() < 0.001 &&
          h.location.longitude.abs() < 0.001) {
        continue;
      }
      final d = Geolocator.distanceBetween(
        userPosition.latitude,
        userPosition.longitude,
        h.location.latitude,
        h.location.longitude,
      );
      if (d < bestDist) {
        bestDist = d;
        closest = h;
      }
    }

    if (!bestDist.isFinite || closest == null) return;
    _nearestDistanceMeters = bestDist;
    _nearestHiveName = closest.name;

    if (bestDist <= kPreArrivalRadiusMeters) {
      final now = DateTime.now();
      // Throttle GPS presence uploads to at most once every 5 minutes to save battery and data.
      final bool shouldPush =
          _lastSupabasePresencePushAt == null ||
          now.difference(_lastSupabasePresencePushAt!).inMinutes >= 5 ||
          !isPresenceActive;

      if (!isLocallyVerified) {
        final targetUntil = now.add(const Duration(minutes: 90));
        if (_validUntil == null || targetUntil.isAfter(_validUntil!)) {
          _validUntil = targetUntil;
        }
        if (_activeSource == 'none') {
          _activeSource = 'gps_pre_arrival';
        }
        await _persistState();
      }
      notifyListeners();

      if (shouldPush && _validUntil != null) {
        _lastSupabasePresencePushAt = now;
        await HiveRepository.instance.upsertBossPresenceToSupabase(
          deviceId: _deviceId,
          authSource: _activeSource,
          validUntil: _validUntil!,
          latitude: userPosition.latitude,
          longitude: userPosition.longitude,
          nearestHiveMac: closest.id,
          distanceMeters: bestDist,
        );
      }

      // Background BLE scanning stays disabled here; handshakes are only started on alarm or manual trigger.
    }
  }

  /// Initiates a single targeted local handshake attempt when an alarm triggers.
  Future<bool> triggerAlarmHandshake({int durationMinutes = 45}) async {
    return tryLocalServerHandshake(durationMinutes: durationMinutes);
  }

  /// Attempts an offline local handshake (0% mobile data required): tries BLE
  /// challenge-response first, then falls back to the gateway's local Wi-Fi AP (`192.168.4.1`).
  Future<bool> tryLocalServerHandshake({int durationMinutes = 45}) async {
    final bool bleOk = await _tryBleChallengeHandshake(
      durationMinutes: durationMinutes,
      quiet: false,
    );
    if (bleOk) return true;
    return _tryWifiApHandshake(durationMinutes: durationMinutes);
  }

  // Authenticates against the BeeServer local Wi-Fi AP (`192.168.4.1`) via HTTP
  // challenge/HMAC and pulls any queued Data Mule telemetry measurements.
  Future<bool> _tryWifiApHandshake({int durationMinutes = 45}) async {
    try {
      final chRes = await _httpClient
          .get(Uri.parse('http://192.168.4.1/api/boss/challenge'))
          .timeout(const Duration(milliseconds: 1200));
      if (chRes.statusCode != 200) return false;

      final chMap = jsonDecode(chRes.body);
      if (chMap is! Map) return false;
      final String nonce = (chMap['nonce'] ?? '').toString();
      if (nonce.length < 8) return false;

      final String hmac = computeHmacSha256Hex(nonce);
      final authRes = await _httpClient
          .post(
            Uri.parse('http://192.168.4.1/api/boss/auth'),
            body: {
              'nonce': nonce,
              'hmac': hmac,
              'duration_min': '$durationMinutes',
            },
          )
          .timeout(const Duration(milliseconds: 1500));

      if (authRes.statusCode == 200) {
        _lastServerName = (chMap['server'] ?? 'BeeServer (Wi-Fi)').toString();
        _activeSource = 'wifi_ap_verified';
        _validUntil = DateTime.now().add(Duration(minutes: durationMinutes));
        await _persistState();

        // Collect queued Data Mule measurements over the local Wi-Fi AP.
        try {
          final muleRes = await _httpClient
              .get(Uri.parse('http://192.168.4.1/api/boss/mule'))
              .timeout(const Duration(seconds: 2));
          if (muleRes.statusCode == 200) {
            final decoded = jsonDecode(muleRes.body);
            if (decoded is Map) {
              final count = HiveRepository.instance.ingestDataMuleBundle(
                Map<String, dynamic>.from(decoded),
              );
              if (count > 0) {
                _lastMuleIngestedCount = count;
                _lastMuleSyncAt = DateTime.now();
              }
            }
          }
        } catch (_) {}

        unawaited(
          HiveRepository.instance.upsertBossPresenceToSupabase(
            deviceId: _deviceId,
            authSource: 'wifi_ap_verified',
            validUntil: _validUntil!,
          ),
        );
        notifyListeners();
        return true;
      }
    } catch (_) {}
    return false;
  }

  // Scans for a nearby `BeeServer` BLE NUS peripheral, performs HMAC-SHA256
  // challenge-response authentication, exchanges bidirectional Data Mule payloads,
  // and cleanly disconnects so the ESP32 2.4 GHz radio can return to ESP-NOW.
  Future<bool> _tryBleChallengeHandshake({
    int durationMinutes = 45,
    bool quiet = true,
  }) async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS && !Platform.isWindows && !Platform.isMacOS && !Platform.isLinux)) {
      return false;
    }
    // Prevent overlapping BLE scan/connect attempts.
    if (_isBleBusy) return false;
    _isBleBusy = true;
    if (_isMigrationGuardScanning) {
      _isMigrationGuardScanning = false;
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
    }

    BluetoothDevice? foundDevice;
    StreamSubscription<List<ScanResult>>? scanSub;
    StreamSubscription<List<int>>? notifySub;

    try {
      final bool supported = await FlutterBluePlus.isSupported;
      if (!supported) return false;

      final adapterState = await FlutterBluePlus.adapterState.first.timeout(
        const Duration(seconds: 1),
        onTimeout: () => BluetoothAdapterState.unknown,
      );
      if (adapterState != BluetoothAdapterState.on) {
        return false;
      }

      final completer = Completer<BluetoothDevice?>();
      final Guid serviceGuid = Guid(kBleServiceUuid);

      // Scan for devices advertising the BeeServer NUS UUID or "BeeServer" name prefix.
      scanSub = FlutterBluePlus.onScanResults.listen((results) {
        for (final r in results) {
          final advName = r.advertisementData.advName;
          final hasService = r.advertisementData.serviceUuids.contains(
            serviceGuid,
          );
          if (hasService || advName.startsWith('BeeServer')) {
            if (!completer.isCompleted) {
              completer.complete(r.device);
            }
            break;
          }
        }
      });

      await FlutterBluePlus.startScan(
        withServices: [serviceGuid],
        timeout: const Duration(milliseconds: 1800),
      );

      foundDevice = await completer.future.timeout(
        const Duration(milliseconds: 2000),
        onTimeout: () => null,
      );
      await FlutterBluePlus.stopScan();
      await scanSub.cancel();
      scanSub = null;

      if (foundDevice == null) return false;

      await foundDevice.connect(
        license: License.free,
        timeout: const Duration(seconds: 4),
        autoConnect: false,
      );

      final services = await foundDevice.discoverServices();
      BluetoothCharacteristic? rxChar;
      BluetoothCharacteristic? txChar;

      for (final svc in services) {
        if (svc.uuid.toString().toLowerCase() == kBleServiceUuid) {
          for (final c in svc.characteristics) {
            final cu = c.uuid.toString().toLowerCase();
            if (cu == kBleRxUuid) rxChar = c;
            if (cu == kBleTxUuid) txChar = c;
          }
        }
      }

      if (rxChar == null || txChar == null) {
        await foundDevice.disconnect();
        return false;
      }

      String? receivedNonce;
      bool authAccepted = false;
      Map<String, dynamic>? muleBundle;
      final challengeWait = Completer<void>();
      final authWait = Completer<void>();
      final muleWait = Completer<void>();

      await txChar.setNotifyValue(true);
      notifySub = txChar.onValueReceived.listen((bytes) {
        if (bytes.isEmpty) return;
        try {
          final text = utf8.decode(bytes, allowMalformed: true);
          final map = jsonDecode(text);
          if (map is! Map) return;
          final String type = (map['type'] ?? '').toString();
          if (type == 'challenge' || map['nonce'] != null) {
            receivedNonce = map['nonce']?.toString();
            if (map['server'] != null) {
              _lastServerName = map['server'].toString();
            }
            if (!challengeWait.isCompleted) challengeWait.complete();
          }
          if (type == 'boss_auth_ack') {
            authAccepted = map['status'] == 'ok';
            if (!authWait.isCompleted) authWait.complete();
          }
          if (type == 'mule_bundle') {
            muleBundle = Map<String, dynamic>.from(map);
            if (!muleWait.isCompleted) muleWait.complete();
          }
          if (type == 'hive_motion') {
            final String movedMac = (map['mac'] ?? '').toString();
            final double? tilt = (map['tilt'] as num?)?.toDouble();
            final int? seq = (map['seq'] as num?)?.toInt();
            if (movedMac.isNotEmpty) {
              HiveRepository.instance.handleDetectedHiveMovement(
                hiveMacOrId: movedMac,
                tiltDeg: tilt,
                eventSeq: seq,
                source: 'BLE szerver kapcsolat',
              );
            }
          }
        } catch (_) {}
      });

      // Request a fresh nonce challenge if the server did not push one upon connection.
      if (receivedNonce == null) {
        await rxChar.write(
          utf8.encode('{"cmd":"get_challenge"}'),
          withoutResponse: false,
        );
        await challengeWait.future.timeout(
          const Duration(milliseconds: 1500),
          onTimeout: () {},
        );
      }

      if (receivedNonce == null || receivedNonce!.length < 8) {
        await notifySub.cancel();
        await foundDevice.disconnect();
        return false;
      }

      final String hmac = computeHmacSha256Hex(receivedNonce!);
      final String authPayload = jsonEncode({
        'cmd': 'boss_auth',
        'nonce': receivedNonce,
        'hmac': hmac,
        'duration_min': durationMinutes,
      });
      await rxChar.write(utf8.encode(authPayload), withoutResponse: false);
      await authWait.future.timeout(
        const Duration(milliseconds: 1800),
        onTimeout: () {},
      );

      if (authAccepted) {
        _activeSource = 'ble_verified';
        _validUntil = DateTime.now().add(Duration(minutes: durationMinutes));
        if (_lastServerName.isEmpty) {
          _lastServerName = foundDevice.platformName.isNotEmpty
              ? foundDevice.platformName
              : 'BeeServer';
        }
        await _persistState();

        // 1. Data Mule (Server -> Phone): pull cached hive measurements stored on the BeeServer.
        try {
          await rxChar.write(
            utf8.encode('{"cmd":"mule_pull"}'),
            withoutResponse: false,
          );
          await muleWait.future.timeout(
            const Duration(milliseconds: 1600),
            onTimeout: () {},
          );
          if (muleBundle != null) {
            final int count = HiveRepository.instance.ingestDataMuleBundle(
              muleBundle!,
            );
            if (count > 0) {
              _lastMuleIngestedCount = count;
              _lastMuleSyncAt = DateTime.now();
            }
          }
        } catch (_) {}

        // 2. Data Mule (Phone -> Server): push modified lock, acoustic, and feeding configs to the BeeServer.
        for (final hive in HiveRepository.instance.hives) {
          if (hive.isLocked || hive.feedingMode != 'off') {
            try {
              final cfgCmd = jsonEncode({
                'cmd': 'sync_hive_cfg',
                'mac': hive.id,
                'locked': hive.isLocked,
                'acoustic_min': hive.acousticSampleIntervalMinutes,
                'feeding_mode': hive.feedingMode,
              });
              await rxChar.write(utf8.encode(cfgCmd), withoutResponse: false);
            } catch (_) {}
          }
        }

        // 3. Disconnect explicitly so the shared 2.4 GHz radio returns to ESP-NOW immediately.
        try {
          await rxChar.write(
            utf8.encode('{"cmd":"disconnect"}'),
            withoutResponse: true,
          );
        } catch (_) {}

        unawaited(
          HiveRepository.instance.upsertBossPresenceToSupabase(
            deviceId: _deviceId,
            authSource: 'ble_verified',
            validUntil: _validUntil!,
          ),
        );
        notifyListeners();
      }

      await notifySub.cancel();
      notifySub = null;
      await foundDevice.disconnect();
      return authAccepted;
    } catch (e) {
      if (!quiet) {
        debugPrint('BLE Főni-kézfogás hiba: $e');
      }
      return false;
    } finally {
      await scanSub?.cancel();
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
      await notifySub?.cancel();
      try {
        await foundDevice?.disconnect();
      } catch (_) {}
      _isBleBusy = false;
      _syncMigrationMotionBleGuard();
    }
  }
}
