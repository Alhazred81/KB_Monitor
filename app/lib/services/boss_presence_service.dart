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

/// 3 lépcsős hibrid "Főni a telephelyen" (Boss Presence & Data Mule) szolgáltatás:
/// 1. Helyi BLE HMAC-SHA256 automatikus válaszadó (0% térerőnél is hatástalanítja az 5 mp-es előriasztást!)
///    + Helyi Wi-Fi AP (`192.168.4.1`) tartalék csatorna + Adat-öszvér (Data Mule) mérésbegyűjtés.
/// 2. Automatikus GPS megközelítési ablak (`<= 5 km`) a Supabase `apiary_presence` táblába, amíg útközben még van 4G.
/// 3. Kézi "Terepre indulok" előaktiválás indulás előtt otthoni Wi-Fi-ről.
class BossPresenceService extends ChangeNotifier {
  static final BossPresenceService instance = BossPresenceService._internal();
  BossPresenceService._internal() {
    _init();
  }

  static const String kBleServiceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String kBleRxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String kBleTxUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
  static const String kDefaultSecret = 'KB_FONI_2026_SECRET';
  static const double kPreArrivalRadiusMeters = 5000.0; // 5 km-es előjelzési kör

  http.Client? _httpClientInstance;
  http.Client get _httpClient {
    if (_httpClientInstance != null) return _httpClientInstance!;
    final raw = HttpClient()
      ..maxConnectionsPerHost = 1
      ..idleTimeout = const Duration(seconds: 4);
    _httpClientInstance = IOClient(raw);
    return _httpClientInstance!;
  }

  void closeNetworkConnections() {
    final client = _httpClientInstance;
    _httpClientInstance = null;
    try {
      client?.close();
    } catch (_) {}
  }

  String _deviceId = 'BOSS_PHONE_MAIN';
  String _sharedSecret = kDefaultSecret;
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
  bool _isBleBusy = false;
  bool _isForeground = true;

  String get sharedSecret => _sharedSecret;
  bool get autoResponderEnabled => _autoResponderEnabled;
  String get activeSource => isPresenceActive ? _activeSource : 'none';
  String get lastServerName => _lastServerName;
  double? get nearestDistanceMeters => _nearestDistanceMeters;
  String? get nearestHiveName => _nearestHiveName;
  int get lastMuleIngestedCount => _lastMuleIngestedCount;
  DateTime? get lastMuleSyncAt => _lastMuleSyncAt;

  bool get isPresenceActive =>
      _validUntil != null && _validUntil!.isAfter(DateTime.now());

  bool get isLocallyVerified =>
      isPresenceActive &&
      (_activeSource == 'ble_verified' || _activeSource == 'wifi_ap_verified');

  int get remainingMinutes {
    if (!isPresenceActive || _validUntil == null) return 0;
    final secs = _validUntil!.difference(DateTime.now()).inSeconds;
    return secs <= 0 ? 0 : (secs / 60).ceil();
  }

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
      if (savedSecret != null && savedSecret.trim().length >= 6) {
        _sharedSecret = savedSecret.trim();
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
    notifyListeners();
  }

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

  void setForegroundState(bool inForeground) {
    if (_isForeground == inForeground) return;
    _isForeground = inForeground;
    if (inForeground) {
      _bleScanTimer?.cancel();
      _bleScanTimer = null;
    } else {
      _bleScanTimer?.cancel();
      _bleScanTimer = null;
      closeNetworkConnections();
    }
  }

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

  /// Kézi frissítéshez használható rövid, párosítás nélküli fix BLE kulcs generálása (pl. BMK-A7F3C91E).
  String generateRandomStaticKey() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rnd = Random.secure();
    final suffix = List.generate(
      8,
      (_) => chars[rnd.nextInt(chars.length)],
    ).join();
    return 'BMK-$suffix';
  }

  /// Fix BLE kulcs mentése helyileg és feltöltése a Supabase-be,
  /// hogy a szerver átvehesse és továbbíthassa a kaptármonitorok felé.
  Future<bool> updateSharedSecret(String newSecret) async {
    final clean = newSecret.trim();
    if (clean.length < 6) return false;
    _sharedSecret = clean;
    await _persistState();
    notifyListeners();
    return HiveRepository.instance.upsertStaticBleKeyToSupabase(clean);
  }

  /// Fix BLE kulcs szinkronizálása a Supabase-ből (ha másik eszközről lett frissítve).
  Future<void> syncStaticKeyFromSupabase() async {
    final remoteKey = await HiveRepository.instance
        .fetchStaticBleKeyFromSupabase();
    if (remoteKey != null && remoteKey.length >= 6 && remoteKey != _sharedSecret) {
      _sharedSecret = remoteKey;
      await _persistState();
      notifyListeners();
    }
  }

  /// Pontosan ugyanazt a kisbetűs 64 karakteres HMAC-SHA256 hex értéket számolja,
  /// mint az ESP32 `ble_comm.cpp`-ben lévő `computeHmacSha256Hex()`.
  String computeHmacSha256Hex(String nonce) {
    final hmac = Hmac(sha256, utf8.encode(_sharedSecret));
    return hmac.convert(utf8.encode(nonce)).toString().toLowerCase();
  }

  /// Kézi előaktiválás indulás előtt (amikor még van térerő / otthoni Wi-Fi),
  /// és elindítja a helyi BLE figyelőt is a pusztára érve.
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

    // Azonnal megpróbáljuk a helyi BLE / Wi-Fi AP kézfogást is, ha már a kaptárnál állunk
    await tryLocalServerHandshake(durationMinutes: durationMinutes);
  }

  /// Terepi munkamenet kézi lezárása (éles védelem azonnali visszaállítása).
  Future<void> endFieldSession() async {
    _validUntil = null;
    _activeSource = 'none';
    await _persistState();
    notifyListeners();
    await HiveRepository.instance.clearBossPresenceInSupabase(_deviceId);
  }

  /// GPS pozíció kiértékelése: ha a gazda 5 km-en belülre ér bármelyik kaptárhoz (pl. még az aszfaltúton van 4G),
  /// automatikusan bejelenti a Supabase-be a megközelítési ablakot!
  Future<void> evaluatePositionAndReportPresence(LatLng userPosition) async {
    if (!_autoResponderEnabled) return;
    final hives = HiveRepository.instance.hives;
    if (hives.isEmpty) return;

    double bestDist = double.infinity;
    HiveData? closest;
    for (final h in hives) {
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
      // Max 5 percenként küldünk frissítő GPS pinget, hogy kíméljük az akkut és az adatforgalmat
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

      // Automatikus BLE pásztázás kikapcsolva; csak riasztás vagy kézi kézfogás indítja.
    }
  }

  void _startBleAutoWatchLoop() {
    _bleScanTimer?.cancel();
    _bleScanTimer = null;
  }

  /// Riasztási eseménynél egyetlen célzott helyi kézfogási kísérlet indítása.
  Future<bool> triggerAlarmHandshake({int durationMinutes = 45}) async {
    return tryLocalServerHandshake(durationMinutes: durationMinutes);
  }

  /// Helyi (0% mobilnetes) kézfogás megkísérlése: először BLE-n, majd helyi Wi-Fi AP-n (`192.168.4.1`).
  Future<bool> tryLocalServerHandshake({int durationMinutes = 45}) async {
    final bool bleOk = await _tryBleChallengeHandshake(
      durationMinutes: durationMinutes,
      quiet: false,
    );
    if (bleOk) return true;
    return _tryWifiApHandshake(durationMinutes: durationMinutes);
  }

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

        // Adat-öszvér (Data Mule) mérések begyűjtése Wi-Fi AP-n keresztül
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

  Future<bool> _tryBleChallengeHandshake({
    int durationMinutes = 45,
    bool quiet = true,
  }) async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS && !Platform.isWindows && !Platform.isMacOS && !Platform.isLinux)) {
      return false;
    }
    if (_isBleBusy) return false;
    _isBleBusy = true;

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
        } catch (_) {}
      });

      // Kérünk friss nonce kihívást (ha a csatlakozáskori csomag még nem érkezett meg)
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

        // 1. Adat-öszvér (Data Mule): elkérjük a Szerveren tárolt kaptárméréseket!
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

        // 2. Telefon -> Szerver (Data Mule): átadjuk a lakatolt / módosított kaptárak beállításait a Szervernek!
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

        // 3. Bontjuk a BLE kapcsolatot, hogy a 2.4 GHz-es rádió azonnal visszatérhessen az ESP-NOW-hoz!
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
      await notifySub?.cancel();
      try {
        await foundDevice?.disconnect();
      } catch (_) {}
      _isBleBusy = false;
    }
  }
}
