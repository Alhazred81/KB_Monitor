import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:latlong2/latlong.dart';

import '../hive_model.dart';
import 'auth_service.dart';
import 'hive_notifications.dart';
import 'ntfy_service.dart';
import 'treatment_adviser.dart';
import 'workflow_engine.dart';

export 'hive_notifications.dart';
export 'hive_tasks_calendar.dart';

class HiveRepository extends ChangeNotifier {
  static final HiveRepository instance = HiveRepository._internal();
  HiveRepository._internal() {
    _initializeStartup();
  }

  Future<void>? _startupLoadFuture;
  bool? _hasCompletedInitialSupabaseSync;

  Future<void> _initializeStartup() async {
    final loadFuture = () async {
      await _loadConfig(notify: false);
      await _loadHivesBoxesLocally(notify: false);
      await _loadOfflineQueue();
    }();
    _startupLoadFuture = loadFuture;
    await loadFuture;
    _recomputeApiaryRekorders();
    unawaited(NtfyService.instance.init());
    if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
      notifyListeners();
      syncWithSupabase();
    } else {
      _setMissingConfigError();
      notifyListeners();
    }
    _startHealthCheckTimer();
  }

  http.Client? _httpClientInstance;
  bool? _pendingSocketClose;
  http.Client get _httpClient {
    return _httpClientInstance ??= _createBoundedHttpClient();
  }

  static http.Client _createBoundedHttpClient() {
    final raw = HttpClient()
      ..maxConnectionsPerHost = 6
      ..idleTimeout = const Duration(seconds: 5);
    return IOClient(raw);
  }

  bool get _hasInFlightNetworkSync =>
      _isSyncing || _isProcessingQueue || _towerSyncInFlight.isNotEmpty;

  void closeNetworkConnections({bool force = false}) {
    if (!force && _hasInFlightNetworkSync) {
      _pendingSocketClose = true;
      return;
    }
    _pendingSocketClose = false;
    final client = _httpClientInstance;
    _httpClientInstance = null;
    try {
      client?.close();
    } catch (_) {}
  }

  void _maybeCompleteDeferredSocketClose() {
    if (_pendingSocketClose == true &&
        !_isAppInForeground &&
        !_hasInFlightNetworkSync) {
      closeNetworkConnections(force: true);
    }
  }

  SharedPreferences? _cachedPrefs;
  Timer? _localSaveDebounceTimer;
  bool _isAppInForeground = true;
  bool _isProcessingQueue = false;

  String _supabaseUrl = '';
  String _supabaseAnonKey = '';
  bool _isSyncing = false;
  bool _isOnline = true;
  String _syncStatusText = 'Még nincs beállítva a Supabase kapcsolat';
  String? _connectionErrorCode;
  String? _connectionErrorTitle;
  String? _connectionErrorDetails;
  DateTime? _connectionErrorAt;
  Timer? _healthCheckTimer;

  List<Map<String, dynamic>> _offlineQueue = [];
  final Set<String> _locallyPersistedHiveIds = {};
  Map<String, DateTime>? _userModifiedStateAtMap;
  Map<String, DateTime>? _userModifiedTowerAtMap;
  Set<String>? _stateDirtyHiveIdsSet;
  Set<String>? _towerDirtyHiveIdsSet;
  Map<String, Future<void>>? _towerSyncInFlightMap;

  Map<String, DateTime> get _userStateAt =>
      _userModifiedStateAtMap ??= <String, DateTime>{};
  Map<String, DateTime> get _userTowerAt =>
      _userModifiedTowerAtMap ??= <String, DateTime>{};
  Set<String> get _stateDirtyHives => _stateDirtyHiveIdsSet ??= <String>{};
  Set<String> get _towerDirtyHives => _towerDirtyHiveIdsSet ??= <String>{};
  Map<String, Future<void>> get _towerSyncInFlight =>
      _towerSyncInFlightMap ??= <String, Future<void>>{};
  List<Map<String, dynamic>>? _customCatalogItems;
  List<Map<String, dynamic>> get customCatalogItems =>
      _customCatalogItems ??= <Map<String, dynamic>>[];

  List<Map<String, dynamic>>? _honeyContainers;
  List<Map<String, dynamic>> get honeyContainers =>
      _honeyContainers ??= <Map<String, dynamic>>[];

  static const List<String> defaultHoneyTypes = [
    'Akácméz',
    'Repceméz',
    'Hársméz',
    'Napraforgóméz',
    'Vegyes virágméz',
    'Selyemfűméz (Vaddohány)',
    'Erdei méz (Édesharmat)',
    'Szelídgesztenyeméz',
    'Vadszederméz',
    'Málnaméz',
    'Facéliaméz (Mézontófű)',
    'Gyümölcsfavirág-méz',
    'Fűzméz',
    'Pitypangméz (Gyermekláncfű)',
    'Galagonyaméz',
    'Medvehagymaméz',
    'Gyalogakác-méz (Ámorakác)',
    'Bálványfaméz',
    'Aranyvesszőméz (Szolidágó)',
    'Hajdinaméz',
    'Korianderméz',
    'Édesköményméz',
    'Levendulaméz',
    'Zsályaméz',
    'Kakukkfűméz',
    'Mentaméz',
    'Somkóróméz',
    'Fehérhereméz',
    'Lucernaméz',
    'Mustárméz',
    'Olajretekméz',
    'Fenyőméz',
    'Tölgy-édesharmatméz',
  ];

  List<String>? _honeyTypes;
  List<String> get honeyTypes {
    if (_honeyTypes == null || _honeyTypes!.isEmpty) {
      _honeyTypes = List<String>.from(defaultHoneyTypes);
    }
    return _honeyTypes!;
  }

  bool? _frameManagementEnabled;
  bool get frameManagementEnabled => _frameManagementEnabled ?? false;

  List<BeeFrame>? _frames;
  List<BeeFrame> get frames => _frames ??= <BeeFrame>[];

  int get framesDueForRefurbishmentCount =>
      frames.where((f) => f.isRefurbishmentDue).length;

  Map<String, int> get frameCountsByFunction {
    final Map<String, int> counts = <String, int>{};
    for (final f in frames) {
      if (f.status == 'selejtezve') continue;
      counts[f.functionType] = (counts[f.functionType] ?? 0) + 1;
    }
    return counts;
  }

  List<HistoryLogEntry>? _historyLogs;
  List<HistoryLogEntry> get historyLogs =>
      _historyLogs ??= <HistoryLogEntry>[];

  /// Visszaadja egy kaptár idősoros szenzoradatait (Supabase `hive_meters` +
  /// későbbi monitor BLE körpuffer bejegyzések alapján) növekvő időrendben.
  List<SensorHistoryPoint> getSensorHistoryForHive(String hiveId) {
    final String normId = hiveId.trim().toLowerCase();
    final List<SensorHistoryPoint> points = [];
    for (final entry in historyLogs) {
      if (entry.monitorMac.trim().toLowerCase() != normId) continue;
      final meta = entry.metadata;
      if (meta == null) continue;
      final double? temp =
          (meta['inner_temp'] as num?)?.toDouble() ??
          (meta['temp'] as num?)?.toDouble();
      final double? hum = (meta['humidity'] as num?)?.toDouble();
      final double? weight = (meta['weight'] as num?)?.toDouble();
      final double? zcr =
          (meta['noise'] as num?)?.toDouble() ??
          (meta['zcr'] as num?)?.toDouble();
      final double? bat = (meta['battery_voltage'] as num?)?.toDouble();
      if (temp == null &&
          hum == null &&
          weight == null &&
          zcr == null &&
          bat == null) {
        continue;
      }
      points.add(
        SensorHistoryPoint(
          timestamp: entry.createdAt,
          temp: temp,
          humidity: hum,
          weight: weight,
          zcr: zcr,
          batteryVoltage: bat,
          source: (meta['source'] ?? 'hive_meters').toString(),
        ),
      );
    }
    points.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return points;
  }

  List<WeatherLogPoint>? _weatherLogs;
  List<WeatherLogPoint> get weatherLogs =>
      _weatherLogs ??= <WeatherLogPoint>[];

  bool get hasLiveWeatherLogs => weatherLogs.isNotEmpty;
  bool? _didInitialOverlapSeparation;
  bool? _didPlacePumpNearHives;
  bool? _pumpMigratedInPrefs;
  String? lastTomorrowPopupDay;
  Map<String, String>? _dismissedUrgentCheckSigs;
  List<AppAlertEvent>? _pendingAppAlerts;
  Set<String>? _acknowledgedAlertKeys;

  Map<String, String> get urgentSigs =>
      _dismissedUrgentCheckSigs ??= <String, String>{};

  List<AppAlertEvent> get pendingAppAlerts =>
      _pendingAppAlerts ??= <AppAlertEvent>[];
  Set<String> get ackKeys => _acknowledgedAlertKeys ??= <String>{};

  List<HiveData> get rawHives => _hives;
  HiveData canonicalHive(HiveData candidate) => _canonicalHive(candidate);

  Future<Map<String, dynamic>?> postToSupabase(
    String table,
    Map<String, dynamic> data,
  ) => _postToSupabase(table, data);

  Future<void> patchToSupabase(
    String table,
    String queryFilter,
    Map<String, dynamic> data,
  ) => _patchToSupabase(table, queryFilter, data);

  String resolveTargetDisplayName(String monitorMac) {
    final clean = monitorMac.trim();
    for (final h in _hives) {
      if (h.id == clean) return h.name;
    }
    switch (clean.toUpperCase()) {
      case 'OFFICE':
        return 'Iroda';
      case 'PROCESSING_ROOM':
        return 'Feldolgozó / Pergető';
      case 'MAP_LAYOUT':
        return 'Térkép elrendezés';
      case 'PUMP_01':
      case 'PUMP_MAIN':
        return _syrupPump.name;
      case 'WATER_01':
        return 'Itató';
      case 'WEATHER_01':
        return 'Időjárás-állomás';
      case 'ESP32_SERVER':
      case 'SYSTEM':
        return 'Szerver & Rendszer';
      default:
        return clean;
    }
  }

  void resetUnsupportedColumnsCache() {
    _unsupportedCols.clear();
  }

  Future<SharedPreferences> getPrefs() async {
    return _cachedPrefs ??= await SharedPreferences.getInstance();
  }

  void _startHealthCheckTimer() {
    _healthCheckTimer?.cancel();
    if (!_isAppInForeground) return;
    _healthCheckTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => checkConnectionHealth(),
    );
  }

  void flushPendingLocalStateImmediately() {
    _localSaveDebounceTimer?.cancel();
    _localSaveDebounceTimer = null;
    _flushHivesBoxesLocallyNow();
    _saveOfflineQueue();
  }

  void setAppLifecycleActive(bool active) {
    if (_isAppInForeground == active) return;
    _isAppInForeground = active;
    if (!active) {
      _healthCheckTimer?.cancel();
      _healthCheckTimer = null;
      flushPendingLocalStateImmediately();
      closeNetworkConnections();
    } else {
      _pendingSocketClose = false;
      _startHealthCheckTimer();
      checkConnectionHealth();
    }
  }

  String get supabaseUrl => _supabaseUrl;
  String get supabaseAnonKey => _supabaseAnonKey;
  bool get isSyncing => _isSyncing;
  bool get isOnline => _isOnline;
  bool get hasConnectionIssue => !_isOnline || _connectionErrorCode != null;
  String? get connectionErrorCode => _connectionErrorCode;
  DateTime? get connectionErrorAt => _connectionErrorAt;
  String get connectionErrorTitle {
    if (_connectionErrorTitle != null && _connectionErrorTitle!.isNotEmpty) {
      return _connectionErrorTitle!;
    }
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      return 'Hiányzó szerver beállítás (URL / Kulcs)';
    }
    return 'Telefon offline – nincs szerverkapcsolat';
  }

  String get connectionErrorDetails {
    if (_connectionErrorDetails != null &&
        _connectionErrorDetails!.isNotEmpty) {
      return _connectionErrorDetails!;
    }
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      return 'Nincs megadva a Supabase URL vagy az API kulcs. Állítsd be a Beállításokban!';
    }
    return 'A telefon jelenleg nem éri el a szervert. Minden módosítást és kezelést a telefon eltárol, majd kapcsolat esetén automatikusan szinkronizál!';
  }

  String get syncStatusText => _syncStatusText;
  bool get hasPendingSyncWork =>
      _offlineQueue.isNotEmpty ||
      _stateDirtyHives.isNotEmpty ||
      _towerDirtyHives.isNotEmpty;
  int get offlineQueueLength =>
      _offlineQueue.length +
      <String>{..._stateDirtyHives, ..._towerDirtyHives}.length;

  bool isHivePendingSync(String hiveId) {
    final String id = hiveId.trim();
    if (id.isEmpty) return false;
    if (_stateDirtyHives.contains(id) || _towerDirtyHives.contains(id)) {
      return true;
    }
    final String encodedId = Uri.encodeComponent(id);
    for (final q in _offlineQueue) {
      final String qf = (q['queryFilter'] ?? '').toString();
      if (qf.contains(id) || qf.contains(encodedId)) {
        return true;
      }
      final dynamic data = q['data'];
      if (data is Map) {
        final String mm =
            (data['monitor_mac'] ??
                    data['mac_address'] ??
                    data['hive_id'] ??
                    '')
                .toString();
        if (mm == id) return true;
      }
    }
    return false;
  }

  void _clearConnectionError() {
    _isOnline = true;
    _connectionErrorCode = null;
    _connectionErrorTitle = null;
    _connectionErrorDetails = null;
    _connectionErrorAt = null;
  }

  void _setMissingConfigError() {
    _isOnline = false;
    _connectionErrorCode = 'missing_config';
    _connectionErrorTitle = 'Hiányzó szerver beállítás (URL / Kulcs)';
    _connectionErrorDetails =
        'Nincs megadva a Supabase URL vagy az API kulcs (jelszó). Nyisd meg a Beállításokat a megadásához!';
    _connectionErrorAt = DateTime.now();
    _syncStatusText = _connectionErrorTitle!;
  }

  void _recordHttpConnectionError(int statusCode, [String body = '']) {
    _isOnline = false;
    _connectionErrorAt = DateTime.now();
    final String lowerBody = body.toLowerCase();
    if (statusCode == 401 ||
        lowerBody.contains('invalid api key') ||
        lowerBody.contains('jwt')) {
      _connectionErrorCode = 'auth_error';
      _connectionErrorTitle = 'Hibás API kulcs / jelszó (HTTP $statusCode)';
      _connectionErrorDetails =
          'A szerver elutasította a hitelesítést (érvénytelen vagy lejárt Supabase Anon Key / jelszó). Ellenőrizd a kulcsot a Beállításokban! A módosításokat addig a telefon helyileg tárolja.';
    } else if (statusCode == 403) {
      _connectionErrorCode = 'auth_error';
      _connectionErrorTitle = 'Hozzáférés megtagadva – jogosultsági hiba (403)';
      _connectionErrorDetails =
          'A szerver megtagadta a hozzáférést (API kulcs vagy adatbázis jogosultsági / RLS hiba). A módosítások helyileg mentve maradnak.';
    } else if (statusCode == 404) {
      _connectionErrorCode = 'bad_url';
      _connectionErrorTitle = 'Hibás szerver URL vagy hiányzó tábla (404)';
      _connectionErrorDetails =
          'A megadott szervercímen nem érhető el az adatbázis végpont. Ellenőrizd a Supabase URL-t a Beállításokban!';
    } else if (statusCode == 429) {
      _connectionErrorCode = 'rate_limit';
      _connectionErrorTitle = 'Túl sok kérés a szerver felé (HTTP 429)';
      _connectionErrorDetails =
          'A szerver ideiglenesen korlátozza a kéréseket. A módosítások helyileg mentve vannak, hamarosan automatikusan szinkronizálódnak.';
    } else {
      _connectionErrorCode = 'server_error';
      _connectionErrorTitle = 'Szerverhiba (HTTP $statusCode)';
      _connectionErrorDetails =
          'A szerver átmeneti hibát jelzett (HTTP $statusCode). Minden változás a telefonon tárolódik, és automatikusan szinkronizál, amint helyreáll.';
    }
    _syncStatusText = _connectionErrorTitle!;
  }

  void _recordExceptionConnectionError(Object error) {
    _isOnline = false;
    _connectionErrorAt = DateTime.now();
    final String errStr = error.toString();
    final String lower = errStr.toLowerCase();

    if (error is FormatException ||
        lower.contains('format') ||
        lower.contains('no host specified') ||
        lower.contains('invalid port')) {
      _connectionErrorCode = 'bad_url';
      _connectionErrorTitle = 'Érvénytelen szerver URL formátum';
      _connectionErrorDetails =
          'A megadott Supabase URL hibás formátumú ($_supabaseUrl). Ellenőrizd a címet a Beállításokban!';
    } else if (error is HandshakeException ||
        lower.contains('handshake') ||
        lower.contains('certificate')) {
      _connectionErrorCode = 'ssl_error';
      _connectionErrorTitle = 'Titkosítási / SSL tanúsítvány hiba';
      _connectionErrorDetails =
          'Nem építhető fel biztonságos HTTPS kapcsolat (ellenőrizd a telefon pontos idejét vagy a Wi-Fi beléptető oldalt). A módosítások helyileg mentve vannak.';
    } else if (error is TimeoutException || lower.contains('timeout')) {
      _connectionErrorCode = 'timeout';
      _connectionErrorTitle = 'Időtúllépés – gyenge térerő / szerver nem válaszol';
      _connectionErrorDetails =
          'A telefon nem kapott választ időben a szervertől. Minden változást és kezelést helyileg tárolunk, és kapcsolat esetén automatikusan szinkronizálunk!';
    } else if (lower.contains('failed host lookup') &&
        _supabaseUrl.isNotEmpty &&
        !_supabaseUrl.contains('.')) {
      _connectionErrorCode = 'bad_url';
      _connectionErrorTitle = 'Nem létező szerver cím (DNS hiba)';
      _connectionErrorDetails =
          'A megadott szerver cím ($_supabaseUrl) nem oldható fel. Ellenőrizd az URL-t a Beállításokban!';
    } else {
      _connectionErrorCode = 'offline';
      _connectionErrorTitle = 'Telefon offline (Nincs internetkapcsolat)';
      _connectionErrorDetails =
          'A telefon jelenleg nem éri el az internetet / szervert. Minden változást, fiókműveletet és kezelést a telefon eltárol, és amint lesz kapcsolat, automatikusan szinkronizál!';
    }
    _syncStatusText = _connectionErrorTitle!;
  }

  String get sheetUrl => _supabaseUrl;

  Future<void> _loadConfig({bool notify = true}) async {
    final prefs = await getPrefs();
    _supabaseUrl = prefs.getString('supabase_url') ?? '';
    _supabaseAnonKey = prefs.getString('supabase_anon_key') ?? '';
    lastTomorrowPopupDay = prefs.getString('last_tomorrow_popup_day');
    _pumpMigratedInPrefs = prefs.getBool('pump_placed_near_hives_v1') == true;
    final String? urgentStr = prefs.getString('dismissed_urgent_checks');
    if (urgentStr != null && urgentStr.isNotEmpty) {
      try {
        final decoded = jsonDecode(urgentStr);
        if (decoded is Map) {
          urgentSigs
            ..clear()
            ..addAll(
              decoded.map((k, v) => MapEntry(k.toString(), v.toString())),
            );
        }
      } catch (_) {}
    }
    if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
      _syncStatusText = 'Supabase konfigurálva. Szinkronizációra kész.';
    }
    if (notify) notifyListeners();
  }

  Future<void> _loadOfflineQueue() async {
    try {
      final prefs = await getPrefs();
      final String? queueStr = prefs.getString('offline_queue');
      if (queueStr != null) {
        final List<dynamic> decoded = jsonDecode(queueStr);
        _offlineQueue = decoded
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (e) {
      debugPrint('Hiba az offline sor betöltésekor: $e');
    }
  }

  Future<void> _saveOfflineQueue() async {
    try {
      final prefs = await getPrefs();
      await prefs.setString('offline_queue', jsonEncode(_offlineQueue));
    } catch (e) {
      debugPrint('Hiba az offline sor mentésekor: $e');
    }
  }

  Future<void> saveHivesBoxesLocally({bool immediate = false}) async {
    for (final hive in _hives) {
      _locallyPersistedHiveIds.add(hive.id);
    }
    if (immediate || !_isAppInForeground) {
      _localSaveDebounceTimer?.cancel();
      _localSaveDebounceTimer = null;
      await _flushHivesBoxesLocallyNow();
      return;
    }
    _localSaveDebounceTimer?.cancel();
    _localSaveDebounceTimer = Timer(const Duration(milliseconds: 250), () {
      _localSaveDebounceTimer = null;
      _flushHivesBoxesLocallyNow();
    });
  }

  Future<void> _flushHivesBoxesLocallyNow() async {
    try {
      final prefs = await getPrefs();
      final Map<String, dynamic> hivesMap = {};
      for (var hive in _hives) {
        _locallyPersistedHiveIds.add(hive.id);
        hivesMap[hive.id] = {
          'name': sanitizeHiveDisplayName(hive.name),
          'latitude': hive.location.latitude,
          'longitude': hive.location.longitude,
          'entrance_heading': hive.entranceHeading,
          'updated_at': hive.updatedAt.toIso8601String(),
          'tower_updated_at': hive.towerUpdatedAt.toIso8601String(),
          'user_state_updated_at': _userStateAt[hive.id]?.toIso8601String(),
          'user_tower_updated_at': _userTowerAt[hive.id]?.toIso8601String(),
          'state_dirty': _stateDirtyHives.contains(hive.id),
          'tower_dirty': _towerDirtyHives.contains(hive.id),
          'status': hive.status,
          'protocol': hive.protocol,
          'family_function': hive.familyFunction,
          'is_demaree': hive.isDemaree,
          'temp': hive.temp,
          'humidity': hive.humidity,
          'weight': hive.weight,
          'zcr': hive.zcr,
          'battery_voltage': hive.batteryVoltage,
          'swarm_index': hive.swarmIndex,
          'daily_varroa_drop': hive.dailyVarroaDrop,
          'syrup_liters': hive.syrupLiters,
          'feeding_mode': hive.feedingMode,
          'feeding_max_liters': hive.feedingMaxLiters,
          'feeding_interval_hours': hive.feedingIntervalHours,
          'feeding_interval_days': hive.feedingIntervalDays,
          'feeding_stop_sunset_min': hive.feedingStopBeforeSunsetMinutes,
          'feeding_portion_liters': hive.feedingPortionLiters,
          'feeding_from_date': hive.feedingFromDate?.toIso8601String(),
          'feeding_until_date': hive.feedingUntilDate?.toIso8601String(),
          'anti_robbing': hive.antiRobbing,
          'feeder_level_percent': hive.feederLevelPercent,
          'feeder_calib_empty_mm': hive.feederCalibEmptyMm,
          'feeder_calib_full_mm': hive.feederCalibFullMm,
          'feeder_raw_distance_mm': hive.feederRawDistanceMm,
          'paired_tank_id': hive.pairedTankId,
          'is_auto_paired': hive.isAutoPaired,
          'queen': hive.queen?.toJson(),
          'queen_replacement_state': hive.queenReplacementState,
          'queen_introduced_at': hive.queenIntroducedAt?.toIso8601String(),
          'locked_until': hive.lockedUntil?.toIso8601String(),
          'lock_reason': hive.lockReason,
          'acoustic_sentinel_active': hive.isAcousticSentinelActive,
          'acoustic_sample_interval_min': hive.acousticSampleIntervalMinutes,
          'evaluation': hive.evaluation.toJson(),
          'evaluation_notes': hive.evaluation.notes,
          'reported_diseases': hive.reportedDiseases,
          'last_strengthened_at': hive.lastStrengthenedAt?.toIso8601String(),
          'strengthening_count': hive.strengtheningCount,
          'weight_at_strengthening': hive.weightAtStrengthening,
          'has_relapsed_after_strengthening':
              hive.hasRelapsedAfterStrengthening,
          'relapse_reason': hive.relapseReason,
          'boxes': hive.boxes.map((b) => b.toJson()).toList(),
        };
      }
      await prefs.setString('local_hives_boxes', jsonEncode(hivesMap));
      await prefs.setString(
        'local_queens',
        jsonEncode(_queens.map((q) => q.toJson()).toList()),
      );
      await prefs.setString(
        'local_scheduled_tasks',
        jsonEncode(_scheduledTasks.map((t) => t.toJson()).toList()),
      );
      await prefs.setString(
        'local_workflows_cache',
        jsonEncode(_workflowCacheJson()),
      );
      await prefs.setString(
        'local_custom_catalogs',
        jsonEncode(customCatalogItems),
      );
      if (honeyContainers.isNotEmpty) {
        await prefs.setString(
          'local_honey_containers',
          jsonEncode(honeyContainers),
        );
      }
      if (_honeyTypes != null && _honeyTypes!.isNotEmpty) {
        await prefs.setString(
          'local_honey_types',
          jsonEncode(_honeyTypes),
        );
      }
      await prefs.setBool(
        'local_frame_management_enabled',
        frameManagementEnabled,
      );
      await prefs.setString(
        'local_frames',
        jsonEncode(frames.map((f) => f.toJson()).toList()),
      );
      await prefs.setString(
        'local_history_logs',
        jsonEncode(historyLogs.take(500).map((e) => e.toJson()).toList()),
      );
      if (weatherLogs.isNotEmpty) {
        await prefs.setString(
          'local_weather_logs',
          jsonEncode(weatherLogs.take(800).map((w) => w.toJson()).toList()),
        );
      }
      await prefs.setString(
        'local_map_devices',
        jsonEncode({
          'weather_lat': _weatherStation.location.latitude,
          'weather_lng': _weatherStation.location.longitude,
          'waterer_lat': _waterer.location.latitude,
          'waterer_lng': _waterer.location.longitude,
          'waterer_level': _waterer.waterLevel,
          'waterer_temp': _waterer.waterTemp,
          'waterer_interlocked': _waterer.isInterlocked,
          'waterer_reason': _waterer.emergencyStopReason,
          'pump_lat': _syrupPump.location.latitude,
          'pump_lng': _syrupPump.location.longitude,
          'pump_level': _syrupPump.tankLevelPercent,
          'pump_total_liters': _syrupPump.totalPumpedLiters,
          'pump_interlocked': _syrupPump.isPumpInterlocked,
          'pump_reason': _syrupPump.emergencyStopReason,
          'pump_status': _syrupPump.status,
          'pump_enabled': _syrupPump.isEnabled,
          'pump_calib_empty_mm': _syrupTankCalibEmptyMm,
          'pump_calib_full_mm': _syrupTankCalibFullMm,
          'pump_raw_distance_mm': _syrupTankRawDistanceMm,
          'pump_capacity_liters': _syrupTankCapacityLiters,
          'waterer_calib_empty_mm': _watererCalibEmptyMm,
          'waterer_calib_full_mm': _watererCalibFullMm,
          'waterer_raw_distance_mm': _watererRawDistanceMm,
          'waterer_capacity_liters': _watererCapacityLiters,
        }),
      );
    } catch (e) {
      debugPrint('Hiba a kaptárfiókok helyi mentésekor: $e');
    }
  }

  Future<void> _loadHivesBoxesLocally({bool notify = true}) async {
    try {
      final prefs = await getPrefs();

      _loadWorkflowCacheJson(prefs.getString('local_workflows_cache'));

      final String? queensStr = prefs.getString('local_queens');
      if (queensStr != null && queensStr.isNotEmpty) {
        final List<dynamic> qDecoded = jsonDecode(queensStr);
        for (final item in qDecoded) {
          if (item is Map) {
            final q = QueenData.fromJson(Map<String, dynamic>.from(item));
            if (q.id.isNotEmpty) {
              final idx = _queens.indexWhere((eq) => eq.id == q.id);
              if (idx >= 0) {
                _queens[idx] = q;
              } else {
                _queens.add(q);
              }
            }
          }
        }
      }

      final String? tasksStr = prefs.getString('local_scheduled_tasks');
      if (tasksStr != null && tasksStr.isNotEmpty) {
        final List<dynamic> tDecoded = jsonDecode(tasksStr);
        _scheduledTasks
          ..clear()
          ..addAll(
            tDecoded.whereType<Map>().map(
              (m) => ScheduledTask.fromJson(Map<String, dynamic>.from(m)),
            ),
          );
      }

      final String? catStr = prefs.getString('local_custom_catalogs');
      if (catStr != null && catStr.isNotEmpty) {
        final List<dynamic> cDecoded = jsonDecode(catStr);
        customCatalogItems
          ..clear()
          ..addAll(
            cDecoded.whereType<Map>().map((m) => Map<String, dynamic>.from(m)),
          );
      }

      final String? hcStr = prefs.getString('local_honey_containers');
      if (hcStr != null && hcStr.isNotEmpty) {
        final List<dynamic> hcDecoded = jsonDecode(hcStr);
        honeyContainers
          ..clear()
          ..addAll(
            hcDecoded.whereType<Map>().map((m) => Map<String, dynamic>.from(m)),
          );
      }

      final String? htStr = prefs.getString('local_honey_types');
      if (htStr != null && htStr.isNotEmpty) {
        final List<dynamic> htDecoded = jsonDecode(htStr);
        final parsed = htDecoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (parsed.isNotEmpty) {
          _honeyTypes = parsed;
        }
      }

      _frameManagementEnabled =
          prefs.getBool('local_frame_management_enabled') ?? false;

      final String? framesStr = prefs.getString('local_frames');
      if (framesStr != null && framesStr.isNotEmpty) {
        final List<dynamic> fDecoded = jsonDecode(framesStr);
        frames
          ..clear()
          ..addAll(
            fDecoded
                .whereType<Map>()
                .map((m) => BeeFrame.fromJson(Map<String, dynamic>.from(m)))
                .where((f) => f.nfcUid.isNotEmpty),
          );
      }

      final String? histStr = prefs.getString('local_history_logs');
      if (histStr != null && histStr.isNotEmpty) {
        final List<dynamic> hDecoded = jsonDecode(histStr);
        historyLogs
          ..clear()
          ..addAll(
            hDecoded.whereType<Map>().map(
              (m) => HistoryLogEntry.fromJson(Map<String, dynamic>.from(m)),
            ),
          );
        historyLogs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      }

      final String? weatherStr = prefs.getString('local_weather_logs');
      if (weatherStr != null && weatherStr.isNotEmpty) {
        final List<dynamic> wDecoded = jsonDecode(weatherStr);
        weatherLogs
          ..clear()
          ..addAll(
            wDecoded.whereType<Map>().map(
              (m) => WeatherLogPoint.fromJson(Map<String, dynamic>.from(m)),
            ),
          );
        weatherLogs.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      }

      final String? devStr = prefs.getString('local_map_devices');
      if (devStr != null && devStr.isNotEmpty) {
        final dynamic d = jsonDecode(devStr);
        if (d is Map) {
          if (d['weather_lat'] is num && d['weather_lng'] is num) {
            _weatherStation.location = LatLng(
              (d['weather_lat'] as num).toDouble(),
              (d['weather_lng'] as num).toDouble(),
            );
          }
          if (d['waterer_lat'] is num && d['waterer_lng'] is num) {
            _waterer.location = LatLng(
              (d['waterer_lat'] as num).toDouble(),
              (d['waterer_lng'] as num).toDouble(),
            );
          }
          if (d['waterer_level'] is num) {
            _waterer.waterLevel = (d['waterer_level'] as num).toDouble();
          }
          if (d['waterer_temp'] is num) {
            _waterer.waterTemp = (d['waterer_temp'] as num).toDouble();
          }
          if (d['waterer_interlocked'] is bool) {
            _waterer.isInterlocked = d['waterer_interlocked'] as bool;
          }
          if (d['waterer_reason'] is String) {
            _waterer.emergencyStopReason = d['waterer_reason'] as String;
          }
          if (d['pump_lat'] is num && d['pump_lng'] is num) {
            _syrupPump.location = LatLng(
              (d['pump_lat'] as num).toDouble(),
              (d['pump_lng'] as num).toDouble(),
            );
          }
          if (d['pump_level'] is num) {
            _syrupPump.tankLevelPercent = (d['pump_level'] as num).toDouble();
          }
          if (d['pump_total_liters'] is num) {
            _syrupPump.totalPumpedLiters = (d['pump_total_liters'] as num)
                .toDouble();
          }
          if (d['pump_interlocked'] is bool) {
            _syrupPump.isPumpInterlocked = d['pump_interlocked'] as bool;
          }
          if (d['pump_reason'] is String) {
            _syrupPump.emergencyStopReason = d['pump_reason'] as String;
          }
          if (d['pump_status'] is String) {
            _syrupPump.status = d['pump_status'] as String;
          }
          if (d['pump_enabled'] is bool) {
            _syrupPump.isEnabled = d['pump_enabled'] as bool;
          } else if (d['pump_status'] == 'off') {
            _syrupPump.isEnabled = false;
          }
          if (d['pump_calib_empty_mm'] is num) {
            _syrupTankCalibEmptyMm = (d['pump_calib_empty_mm'] as num).toDouble();
          }
          if (d['pump_calib_full_mm'] is num) {
            _syrupTankCalibFullMm = (d['pump_calib_full_mm'] as num).toDouble();
          }
          if (d['pump_raw_distance_mm'] is num) {
            _syrupTankRawDistanceMm = (d['pump_raw_distance_mm'] as num).toDouble();
          }
          if (d['pump_capacity_liters'] is num) {
            _syrupTankCapacityLiters = (d['pump_capacity_liters'] as num).toDouble();
          }
          if (d['waterer_calib_empty_mm'] is num) {
            _watererCalibEmptyMm = (d['waterer_calib_empty_mm'] as num).toDouble();
          }
          if (d['waterer_calib_full_mm'] is num) {
            _watererCalibFullMm = (d['waterer_calib_full_mm'] as num).toDouble();
          }
          if (d['waterer_raw_distance_mm'] is num) {
            _watererRawDistanceMm = (d['waterer_raw_distance_mm'] as num).toDouble();
          }
          if (d['waterer_capacity_liters'] is num) {
            _watererCapacityLiters = (d['waterer_capacity_liters'] as num).toDouble();
          }
        }
      }

      final String? boxesStr = prefs.getString('local_hives_boxes');
      if (boxesStr != null && boxesStr.isNotEmpty) {
        final Map<String, dynamic> decoded = jsonDecode(boxesStr);
        for (final mapEntry in decoded.entries) {
          final String hiveId = mapEntry.key;
          final dynamic entry = mapEntry.value;
          int hIdx = _hives.indexWhere((h) => h.id == hiveId);
          if (hIdx == -1 && entry is Map) {
            _hives.add(
              HiveData(
                id: hiveId,
                name: (entry['name'] ?? 'Kaptár ($hiveId)').toString(),
                location: LatLng(
                  (entry['latitude'] as num?)?.toDouble() ?? 37.422500,
                  (entry['longitude'] as num?)?.toDouble() ?? -122.084500,
                ),
                status: (entry['status'] ?? 'green').toString(),
                temp: 34.5,
                humidity: 60.0,
                extTemp: _weatherStation.temp,
                extHumidity: _weatherStation.humidity,
                weight: 30.0,
                batteryVoltage: 4.1,
                zcr: 3650.0,
                boxes: [],
                serverConnection: 'Helyi mentés',
              ),
            );
            hIdx = _hives.length - 1;
          }
          if (hIdx != -1) {
            final hive = _hives[hIdx];
            _locallyPersistedHiveIds.add(hive.id);
            if (entry is Map) {
              if (entry['name'] is String &&
                  (entry['name'] as String).trim().isNotEmpty) {
                hive.name = sanitizeHiveDisplayName(entry['name'] as String);
              }
              if (entry['latitude'] is num && entry['longitude'] is num) {
                hive.location = LatLng(
                  (entry['latitude'] as num).toDouble(),
                  (entry['longitude'] as num).toDouble(),
                );
              }
              if (entry['entrance_heading'] is num) {
                hive.entranceHeading = (entry['entrance_heading'] as num)
                    .toDouble();
              }
              if (entry['updated_at'] != null) {
                final dt = DateTime.tryParse(entry['updated_at'].toString());
                if (dt != null) hive.updatedAt = dt;
              }
              if (entry['tower_updated_at'] != null) {
                final dt = DateTime.tryParse(
                  entry['tower_updated_at'].toString(),
                );
                if (dt != null) hive.towerUpdatedAt = dt;
              }
              if (entry['user_state_updated_at'] != null) {
                final dt = DateTime.tryParse(
                  entry['user_state_updated_at'].toString(),
                )?.toUtc();
                if (dt != null) _userStateAt[hive.id] = dt;
              } else if (entry['updated_at'] != null) {
                final dt = DateTime.tryParse(
                  entry['updated_at'].toString(),
                )?.toUtc();
                if (dt != null) _userStateAt[hive.id] = dt;
              }
              if (entry['user_tower_updated_at'] != null) {
                final dt = DateTime.tryParse(
                  entry['user_tower_updated_at'].toString(),
                )?.toUtc();
                if (dt != null) _userTowerAt[hive.id] = dt;
              } else if (entry['tower_updated_at'] != null) {
                final dt = DateTime.tryParse(
                  entry['tower_updated_at'].toString(),
                )?.toUtc();
                if (dt != null) _userTowerAt[hive.id] = dt;
              }
              if (entry['state_dirty'] == true) {
                _stateDirtyHives.add(hive.id);
              }
              if (entry['tower_dirty'] == true) {
                _towerDirtyHives.add(hive.id);
              }
              if (entry['status'] is String) {
                hive.status = entry['status'] as String;
              }
              if (entry.containsKey('protocol')) {
                hive.protocol = entry['protocol'] as String?;
              }
              if (entry['family_function'] is String) {
                hive.familyFunction = entry['family_function'] as String;
              }
              if (entry['is_demaree'] is bool) {
                hive.isDemaree = entry['is_demaree'] as bool;
              }
              if (entry['temp'] is num && (entry['temp'] as num) > 0) {
                hive.temp = (entry['temp'] as num).toDouble();
              }
              if (entry['humidity'] is num && (entry['humidity'] as num) > 0) {
                hive.humidity = (entry['humidity'] as num).toDouble();
              }
              if (entry['weight'] is num && (entry['weight'] as num) > 0) {
                hive.weight = (entry['weight'] as num).toDouble();
              }
              if (entry['zcr'] is num && (entry['zcr'] as num) > 0) {
                hive.zcr = (entry['zcr'] as num).toDouble();
              }
              if (entry['battery_voltage'] is num &&
                  (entry['battery_voltage'] as num) > 0) {
                hive.batteryVoltage = (entry['battery_voltage'] as num)
                    .toDouble();
              }
              if (entry['swarm_index'] is num &&
                  (entry['swarm_index'] as num) >= 0) {
                hive.swarmIndex = (entry['swarm_index'] as num).toDouble();
              }
              if (entry['daily_varroa_drop'] is num) {
                hive.dailyVarroaDrop = (entry['daily_varroa_drop'] as num)
                    .toDouble();
              }
              if (entry['syrup_liters'] is num) {
                hive.syrupLiters = (entry['syrup_liters'] as num).toDouble();
              }
              if (entry['feeding_mode'] is String) {
                hive.feedingMode = entry['feeding_mode'] as String;
              }
              if (entry['feeding_max_liters'] is num) {
                hive.feedingMaxLiters = (entry['feeding_max_liters'] as num)
                    .toDouble();
              }
              if (entry['feeding_interval_hours'] is num) {
                hive.feedingIntervalHours =
                    (entry['feeding_interval_hours'] as num).toInt();
              }
              if (entry['feeding_interval_days'] is num) {
                hive.feedingIntervalDays =
                    (entry['feeding_interval_days'] as num).toInt();
              }
              if (entry['feeding_stop_sunset_min'] is num) {
                hive.feedingStopBeforeSunsetMinutes =
                    (entry['feeding_stop_sunset_min'] as num).toInt();
              }
              if (entry['feeding_portion_liters'] is num) {
                hive.feedingPortionLiters =
                    (entry['feeding_portion_liters'] as num).toDouble();
              }
              if (entry.containsKey('feeding_from_date')) {
                hive.feedingFromDate = entry['feeding_from_date'] != null
                    ? DateTime.tryParse(entry['feeding_from_date'].toString())
                    : null;
              }
              if (entry.containsKey('feeding_until_date')) {
                hive.feedingUntilDate = entry['feeding_until_date'] != null
                    ? DateTime.tryParse(entry['feeding_until_date'].toString())
                    : null;
              }
              if (entry['anti_robbing'] is bool) {
                hive.antiRobbing = entry['anti_robbing'] as bool;
              }
              if (entry['feeder_level_percent'] is num) {
                hive.feederLevelPercent = (entry['feeder_level_percent'] as num)
                    .toDouble();
              }
              if (entry['feeder_calib_empty_mm'] is num) {
                hive.feederCalibEmptyMm =
                    (entry['feeder_calib_empty_mm'] as num).toInt();
              }
              if (entry['feeder_calib_full_mm'] is num) {
                hive.feederCalibFullMm = (entry['feeder_calib_full_mm'] as num)
                    .toInt();
              }
              if (entry['feeder_raw_distance_mm'] is num) {
                hive.feederRawDistanceMm =
                    (entry['feeder_raw_distance_mm'] as num).toInt();
              }
              if (entry.containsKey('paired_tank_id')) {
                hive.pairedTankId = entry['paired_tank_id'] as String?;
              }
              if (entry['is_auto_paired'] is bool) {
                hive.isAutoPaired = entry['is_auto_paired'] as bool;
              }
              if (entry.containsKey('queen')) {
                hive.queen = entry['queen'] is Map
                    ? QueenData.fromJson(
                        Map<String, dynamic>.from(entry['queen'] as Map),
                      )
                    : null;
              }
              if (entry.containsKey('queen_replacement_state')) {
                hive.queenReplacementState =
                    entry['queen_replacement_state'] as String?;
              }
              if (entry.containsKey('queen_introduced_at')) {
                hive.queenIntroducedAt = entry['queen_introduced_at'] != null
                    ? DateTime.tryParse(
                        entry['queen_introduced_at'].toString(),
                      )
                    : null;
              }
              if (entry.containsKey('locked_until')) {
                hive.lockedUntil = entry['locked_until'] != null
                    ? DateTime.tryParse(entry['locked_until'].toString())
                    : null;
              }
              if (entry.containsKey('lock_reason')) {
                hive.lockReason = entry['lock_reason'] as String?;
              }
              if (entry['acoustic_sentinel_active'] is bool) {
                hive.isAcousticSentinelActive =
                    entry['acoustic_sentinel_active'] as bool;
              }
              if (entry['acoustic_sample_interval_min'] is num) {
                hive.acousticSampleIntervalMinutes =
                    (entry['acoustic_sample_interval_min'] as num).toInt();
              }
              if (entry['evaluation'] is Map) {
                hive.evaluation = EvaluationData.fromJson(
                  Map<String, dynamic>.from(entry['evaluation'] as Map),
                );
              } else if (entry['evaluation_notes'] is String) {
                hive.evaluation.notes = entry['evaluation_notes'] as String;
              }
              if (entry['reported_diseases'] is List) {
                hive.reportedDiseases = (entry['reported_diseases'] as List)
                    .map((e) => e.toString())
                    .toList();
              }
              if (entry.containsKey('last_strengthened_at')) {
                hive.lastStrengthenedAt =
                    entry['last_strengthened_at'] != null
                    ? DateTime.tryParse(
                        entry['last_strengthened_at'].toString(),
                      )
                    : null;
              }
              if (entry['strengthening_count'] is num) {
                hive.strengtheningCount = (entry['strengthening_count'] as num)
                    .toInt();
              }
              if (entry.containsKey('weight_at_strengthening')) {
                hive.weightAtStrengthening =
                    (entry['weight_at_strengthening'] as num?)?.toDouble();
              }
              if (entry['has_relapsed_after_strengthening'] is bool) {
                hive.hasRelapsedAfterStrengthening =
                    entry['has_relapsed_after_strengthening'] as bool;
              }
              if (entry.containsKey('relapse_reason')) {
                hive.relapseReason = entry['relapse_reason'] as String?;
              }
              final List<dynamic> boxList = (entry['boxes'] as List?) ?? [];
              hive.boxes = boxList
                  .map((b) => BoxElement.fromJson(Map<String, dynamic>.from(b)))
                  .toList();
            } else if (entry is List) {
              hive.boxes = entry
                  .map((b) => BoxElement.fromJson(Map<String, dynamic>.from(b)))
                  .toList();
            }
            hive.name = sanitizeHiveDisplayName(hive.name);
            _deduplicateQueenExcluders(hive.boxes);
            sortHiveBoxes(hive.boxes);
            if (!hive.hasFeeder) {
              hive.feedingMode = 'off';
              hive.isAutoPaired = false;
              hive.pairedTankId = null;
            }
            _reconcileInactivePollenFunction(hive);
          }
        }
        _separateOverlappingHives(syncDb: false);
        _ensureSyrupPumpNearHives(syncDb: false);
        _recomputeApiaryRekorders();
        if (notify) notifyListeners();
      }
    } catch (e) {
      debugPrint('Hiba a kaptárfiókok helyi betöltésekor: $e');
    }
  }

  Future<void> setSupabaseConfig(String url, String anonKey) async {
    _supabaseUrl = url.trim().replaceAll(RegExp(r'/$'), '');
    _supabaseAnonKey = anonKey.trim();
    resetUnsupportedColumnsCache();
    final prefs = await getPrefs();
    await prefs.setString('supabase_url', _supabaseUrl);
    await prefs.setString('supabase_anon_key', _supabaseAnonKey);
    unawaited(NtfyService.instance.fetchAllFromSupabase());
    logHistoryEvent(
      'SYSTEM',
      'szerver_konfig',
      'Supabase kapcsolat konfiguráció frissítve ($_supabaseUrl).',
    );
    notifyListeners();
  }

  Future<Map<String, dynamic>> testSupabaseConnection() async {
    resetUnsupportedColumnsCache();
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      notifyListeners();
      return {
        'success': false,
        'message': '$connectionErrorTitle – $connectionErrorDetails',
      };
    }

    try {
      final readRes = await _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/monitors?select=*&limit=1'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5));

      if (readRes.statusCode != 200) {
        _recordHttpConnectionError(readRes.statusCode, readRes.body);
        notifyListeners();
        return {
          'success': false,
          'message': '$connectionErrorTitle\n${connectionErrorDetails}',
        };
      }

      _clearConnectionError();
      notifyListeners();
      if (_offlineQueue.isNotEmpty) {
        syncWithSupabase();
      }
      return {
        'success': true,
        'message': 'Sikeres kapcsolat! Az adatbázis válaszolt (Olvasás OK).',
      };
    } catch (e) {
      _recordExceptionConnectionError(e);
      notifyListeners();
      return {
        'success': false,
        'message': '$connectionErrorTitle\n$connectionErrorDetails',
      };
    }
  }

  Future<void> checkConnectionHealth() async {
    if (_isSyncing || !_isAppInForeground) return;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      final bool wasIssue =
          hasConnectionIssue && _connectionErrorCode == 'missing_config';
      _setMissingConfigError();
      if (!wasIssue) notifyListeners();
      return;
    }

    try {
      final res = await _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/monitors?select=mac_address&limit=1',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 4));

      final bool wasOnline = _isOnline && !hasConnectionIssue;
      if (res.statusCode == 200) {
        _clearConnectionError();
        if (!wasOnline) {
          notifyListeners();
        }
        if (!wasOnline || hasPendingSyncWork) {
          await syncWithSupabase();
        }
      } else {
        final String? prevCode = _connectionErrorCode;
        _recordHttpConnectionError(res.statusCode, res.body);
        if (wasOnline || prevCode != _connectionErrorCode) {
          notifyListeners();
        }
      }
    } catch (e) {
      final bool wasOnline = _isOnline && !hasConnectionIssue;
      final String? prevCode = _connectionErrorCode;
      _recordExceptionConnectionError(e);
      if (wasOnline || prevCode != _connectionErrorCode) {
        notifyListeners();
      }
    }
  }

  static List<BoxElement> createStandardBoxes(
    String mac, {
    required bool isHoneyProducer,
    bool hasPropolisGrid = false,
  }) {
    final List<BoxElement> boxes = [
      BoxElement(
        name: 'Aljdeszka',
        code: '${mac}_BOT',
        type: 'bottom',
        size: 'bottom',
        isActive: false,
      ),
      if (!hasPropolisGrid)
        BoxElement(
          name: 'Pollengyűjtő',
          code: '${mac}_POLLEN',
          type: 'pollen_trap',
          size: 'dadant',
          isActive: false,
        ),
      BoxElement(
        name: 'Fészekfiók',
        code: '${mac}_BROOD',
        type: 'brood_box',
        size: 'dadant',
        status: 'green',
        isActive: true,
      ),
    ];

    if (hasPropolisGrid) {
      boxes.add(
        BoxElement(
          name: 'Propoliszháló',
          code: '${mac}_PROPOLIS_GRID',
          type: 'propolis_grid',
          size: 'dadant',
          status: 'green',
          isActive: true,
        ),
      );
    } else if (isHoneyProducer) {
      boxes.add(
        BoxElement(
          name: 'Anyarács',
          code: '${mac}_EXCLUDER',
          type: 'queen_excluder',
          size: 'dadant',
          status: 'green',
          isActive: true,
        ),
      );
      for (int i = 1; i <= 4; i++) {
        boxes.add(
          BoxElement(
            name: 'Méztér',
            code: '${mac}_HONEY_0$i',
            type: 'honey',
            size: 'half_dadant',
            status: 'green',
            isActive: true,
          ),
        );
      }
    } else {
      boxes.add(
        BoxElement(
          name: 'Tetőetető',
          code: '${mac}_FEEDER',
          type: 'feeder',
          size: 'dadant',
          status: 'green',
          isActive: true,
        ),
      );
    }

    boxes.add(
      BoxElement(
        name: 'Tető',
        code: '${mac}_ROOF',
        type: 'roof',
        size: 'dadant',
        isActive: false,
      ),
    );

    sortHiveBoxes(boxes);
    return boxes;
  }

  final List<QueenData> _queens = [
    QueenData(
      id: 'HU-2024-015',
      origin: 'Pannon méh (Törzsállomány)',
      vintage: '2024 (Zöld)',
      isAlive: true,
      needsReplacement: false,
    ),
    QueenData(
      id: 'HU-2025-055',
      origin: 'Krajnai F1 (Termékenyített)',
      vintage: '2025 (Kék)',
      isAlive: true,
      needsReplacement: false,
    ),
    QueenData(
      id: 'HU-2026-042',
      origin: 'Pannon méh (Törzsállomány)',
      vintage: '2026 (Fehér)',
      isAlive: true,
      needsReplacement: false,
    ),
    QueenData(
      id: 'HU-2025-118',
      origin: 'Krajnai F1 (Pároztatóból)',
      vintage: '2025 (Kék)',
      isAlive: true,
      needsReplacement: false,
    ),
    QueenData(
      id: 'HU-2026-089',
      origin: 'Buckfast F0 (Tenyésztői)',
      vintage: '2026 (Fehér)',
      isAlive: true,
      needsReplacement: false,
    ),
  ];

  final List<HiveData> _hives = [
    HiveData(
      id: 'AA:BB:CC:DD:EE:01',
      name: '1. Család (Méztermelő)',
      location: const LatLng(37.422500, -122.084500),
      status: 'green',
      familyFunction: 'méz',
      entranceHeading: 165.0,
      queen: QueenData(
        id: 'HU-2024-015',
        origin: 'Pannon méh (Törzsállomány)',
        vintage: '2024 (Zöld)',
        isAlive: true,
        needsReplacement: false,
      ),
      evaluation: EvaluationData(
        gathering: '+',
        temperament: '+',
        hygiene: '+',
      ),
      temp: 34.8,
      humidity: 60.0,
      extTemp: 21.5,
      extHumidity: 54.0,
      weight: 38.5,
      batteryVoltage: 4.15,
      zcr: 3800.0,
      swarmIndex: 12.0,
      feedingMode: 'off',
      feederLevelPercent: 0.0,
      boxes: createStandardBoxes('AA:BB:CC:DD:EE:01', isHoneyProducer: true),
      serverConnection: 'Supabase OK',
    ),
    HiveData(
      id: 'AA:BB:CC:DD:EE:02',
      name: '2. Család',
      location: const LatLng(37.422650, -122.084500),
      status: 'green',
      familyFunction: 'tartalék',
      entranceHeading: 180.0,
      queen: QueenData(
        id: 'HU-2025-055',
        origin: 'Krajnai F1 (Termékenyített)',
        vintage: '2025 (Kék)',
        isAlive: true,
        needsReplacement: false,
      ),
      temp: 34.5,
      humidity: 58.0,
      extTemp: 21.5,
      extHumidity: 54.0,
      weight: 31.5,
      batteryVoltage: 4.10,
      zcr: 3600.0,
      swarmIndex: 8.0,
      feedingMode: 'auto_stim',
      feederLevelPercent: 60.0,
      pairedTankId: 'ABC tartály & Szivattyú',
      isAutoPaired: true,
      boxes: createStandardBoxes('AA:BB:CC:DD:EE:02', isHoneyProducer: false),
      serverConnection: 'Supabase OK',
    ),
    HiveData(
      id: 'AA:BB:CC:DD:EE:03',
      name: '3. Család (Termelő)',
      location: const LatLng(37.422800, -122.084500),
      status: 'green',
      familyFunction: 'propolisz',
      entranceHeading: 195.0,
      temp: 34.6,
      humidity: 59.0,
      extTemp: 21.5,
      extHumidity: 54.0,
      weight: 31.0,
      batteryVoltage: 4.08,
      zcr: 3700.0,
      swarmIndex: 10.0,
      feedingMode: 'off',
      feederLevelPercent: 0.0,
      pairedTankId: null,
      isAutoPaired: false,
      boxes: createStandardBoxes(
        'AA:BB:CC:DD:EE:03',
        isHoneyProducer: false,
        hasPropolisGrid: true,
      ),
      serverConnection: 'Supabase OK',
    ),
    HiveData(
      id: 'AA:BB:CC:DD:EE:04',
      name: '4. Család (Dajka / Anyanevelő)',
      location: const LatLng(37.422500, -122.084350),
      status: 'green',
      familyFunction: 'dajka',
      entranceHeading: 175.0,
      temp: 34.7,
      humidity: 61.0,
      extTemp: 21.5,
      extHumidity: 54.0,
      weight: 32.5,
      batteryVoltage: 4.12,
      zcr: 3650.0,
      swarmIndex: 5.0,
      feedingMode: 'auto_stim',
      feederLevelPercent: 60.0,
      pairedTankId: 'ABC tartály & Szivattyú',
      isAutoPaired: true,
      boxes: createStandardBoxes('AA:BB:CC:DD:EE:04', isHoneyProducer: false),
      serverConnection: 'Supabase OK',
    ),
    HiveData(
      id: 'AA:BB:CC:DD:EE:05',
      name: '5. Család',
      location: const LatLng(37.422650, -122.084350),
      status: 'green',
      familyFunction: 'tartalék',
      entranceHeading: 185.0,
      temp: 34.6,
      humidity: 59.0,
      extTemp: 21.5,
      extHumidity: 54.0,
      weight: 32.0,
      batteryVoltage: 4.11,
      zcr: 3680.0,
      swarmIndex: 7.0,
      feedingMode: 'auto_stim',
      feederLevelPercent: 60.0,
      pairedTankId: 'ABC tartály & Szivattyú',
      isAutoPaired: true,
      boxes: createStandardBoxes('AA:BB:CC:DD:EE:05', isHoneyProducer: false),
      serverConnection: 'Supabase OK',
    ),
  ];

  final List<FrameAnalysisRecord> _pendingFrameAnalyses = [];
  final List<VarroaAnalysisRecord> _pendingVarroaAnalyses = [];
  final List<ScheduledTask> _scheduledTasks = [];

  final StationData _weatherStation = StationData(
    id: 'WEATHER_01',
    name: 'időjárás-állomás',
    location: const LatLng(37.422000, -122.085000),
    temp: 21.5,
    humidity: 54.0,
    pressure: 1013.2,
    uvIndex: 4.5,
    lightLux: 45000.0,
    windSpeed: 3.2,
    windDirection: 'ÉNy',
    rainAmount: 0.0,
    batteryVoltage: 4.10,
    status: 'green',
  );

  final WatererData _waterer = WatererData(
    id: 'WATER_01',
    name: 'itató',
    location: const LatLng(37.422800, -122.085200),
    waterLevel: 78.5,
    waterTemp: 19.2,
    batteryVoltage: 4.05,
    status: 'green',
  );

  final SyrupPumpData _syrupPump = SyrupPumpData(
    id: 'PUMP_01',
    name: 'ABC tartály & Szivattyú',
    location: const LatLng(37.422575, -122.084210),
    totalPumpedLiters: 0.0,
    lastOperationStatus: 'Készenlétben (Zöld: OK)',
    status: 'green',
    pairedHiveNames: ['Kaptár 01'],
  );

  List<HiveData> get hives {
    if (_didInitialOverlapSeparation != true && _hives.length > 1) {
      _didInitialOverlapSeparation = true;
      _separateOverlappingHives(syncDb: false);
    }
    for (final h in _hives) {
      final clean = sanitizeHiveDisplayName(h.name);
      if (h.name != clean) {
        h.name = clean;
      }
    }
    return _hives;
  }

  List<QueenData> get queens => _queens;

  List<QueenData> getUnassignedQueens() {
    final assignedQueenIds = _hives
        .where((h) => h.queen != null && h.queen!.id.isNotEmpty)
        .map((h) => h.queen!.id)
        .toSet();
    return _queens
        .where((q) => q.isAlive && !assignedQueenIds.contains(q.id))
        .toList();
  }

  List<FrameAnalysisRecord> get pendingFrameAnalyses => _pendingFrameAnalyses;
  List<VarroaAnalysisRecord> get pendingVarroaAnalyses =>
      _pendingVarroaAnalyses;
  int get totalPendingPhotos =>
      _pendingFrameAnalyses.length + _pendingVarroaAnalyses.length;
  List<ScheduledTask> get scheduledTasks => _scheduledTasks;

  StationData get weatherStation => _weatherStation;

  bool hasActiveEscapement(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    return hive.boxes.any(
      (b) =>
          b.type == 'escapement' ||
          b.name.toLowerCase().contains('szöktet') ||
          b.name.toLowerCase().contains('szoktet'),
    );
  }

  /// A kaptárban jelenleg bent lévő aktív atkacsapda (here) keretek listája.
  /// Csak akkor ad vissza elemeket, ha a keretmenedzsment aktív.
  List<BeeFrame> getActiveVarroaTrapFramesForHive(HiveData targetHive) {
    if (!frameManagementEnabled) return const <BeeFrame>[];
    final HiveData hive = _canonicalHive(targetHive);
    return frames
        .where(
          (f) =>
              f.status == 'kaptarban' &&
              f.functionType == 'atkacsapda' &&
              f.currentHiveId == hive.id,
        )
        .toList();
  }

  /// Az időjárás-állomás adatai alapján kiszámítja az üresen betett atkacsapda
  /// kiépítési korrekcióját napokban (`-1` .. `+3` nap).
  /// Csak a behelyezést követő első 5 nap (lépépítés + petézés) időjárását veszi figyelembe;
  /// a lezárt fiasítás fejlődése már a fészek hőmérsékletén zajlik.
  int computeVarroaTrapWeatherOffsetDays(BeeFrame frame) {
    if (frame.functionType != 'atkacsapda' || frame.status != 'kaptarban') {
      return 0;
    }

    final DateTime placedAt = (frame.placedInBoxAt ?? frame.updatedAt)
        .toLocal();
    final DateTime now = DateTime.now();
    final DateTime rawEnd = placedAt.add(const Duration(days: 5));
    final DateTime windowEnd = rawEnd.isBefore(now) ? rawEnd : now;

    final List<WeatherLogPoint> daytimeSamples = weatherLogs.where((p) {
      final DateTime ts = p.timestamp.toLocal();
      if (ts.isBefore(placedAt) || ts.isAfter(windowEnd)) return false;
      return p.lightLux >= 1500 || (ts.hour >= 7 && ts.hour <= 19);
    }).toList();

    if (daytimeSamples.isNotEmpty) {
      double tempSum = 0.0;
      int goodHours = 0;
      for (final p in daytimeSamples) {
        tempSum += p.tempC;
        if (p.isGoodBeeFlightHour) goodHours++;
      }
      final double avgTemp = tempSum / daytimeSamples.length;
      final double goodRatio = goodHours / daytimeSamples.length;

      if (avgTemp >= 20.0 && goodRatio >= 0.70) return -1;
      if (avgTemp < 12.0 || goodRatio < 0.20) return 3;
      if (avgTemp < 15.0 || goodRatio < 0.45) return 2;
      return 0;
    }

    // Ha még nincs naplózott ablak, az aktuális időjárás-állomás adatai alapján becsülünk
    final StationData ws = _weatherStation;
    if (ws.rainAmount >= 0.5 || ws.temp < 12.0 || ws.windSpeed >= 9.0) {
      return 3;
    }
    if (ws.rainAmount >= 0.2 || ws.temp < 15.0 || ws.windSpeed >= 7.5) {
      return 2;
    }
    if (ws.temp >= 20.0 && ws.rainAmount < 0.1 && ws.windSpeed < 5.0) {
      return -1;
    }
    return 0;
  }

  String getFrameTrafficLightLevel(BeeFrame frame) {
    final int offset = computeVarroaTrapWeatherOffsetDays(frame);
    return frame.trafficLightLevelWithOffset(
      trapWeatherOffsetDays: offset,
      baseYellowDay: varroaTrapYellowDays,
      baseRedDay: varroaTrapRedDays,
    );
  }

  String getFrameTrafficLightSummary(BeeFrame frame) {
    final int offset = computeVarroaTrapWeatherOffsetDays(frame);
    return frame.trafficLightSummaryWithOffset(
      trapWeatherOffsetDays: offset,
      baseYellowDay: varroaTrapYellowDays,
      baseRedDay: varroaTrapRedDays,
    );
  }

  /// Kaptár-szintű atkacsapda riasztási szint ('red' | 'yellow' | null).
  /// A többi kerettípus (fészek, méztér stb.) szándékosan NEM hat a kaptár állapotára,
  /// csak az időkritikus atkacsapda (herefiasítás kelése előtt).
  String? getHiveVarroaTrapAlertLevel(HiveData targetHive) {
    final List<BeeFrame> traps = getActiveVarroaTrapFramesForHive(targetHive);
    if (traps.isEmpty) return null;
    bool hasYellow = false;
    for (final f in traps) {
      final String lvl = getFrameTrafficLightLevel(f);
      if (lvl == 'red') return 'red';
      if (lvl == 'yellow') hasYellow = true;
    }
    return hasYellow ? 'yellow' : null;
  }

  bool hasActivePollenTrapForHive(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    return hive.boxes.any(
      (b) =>
          b.isActive &&
          (b.type == 'pollen_trap' ||
              b.name.toLowerCase().contains('pollen') ||
              b.name.toLowerCase().contains('virágpor') ||
              b.name.toLowerCase().contains('viragpor')),
    );
  }

  bool _reconcileInactivePollenFunction(
    HiveData hive, {
    bool markDirty = false,
  }) {
    if (hasActivePollenTrapForHive(hive)) return false;
    if (hive.isQuarantined ||
        hive.isQueenReplacementActive ||
        hive.isDemaree) {
      return false;
    }
    final String curFn = hive.familyFunction.trim().toLowerCase();
    final String curCat = normalizeHiveFamilyFunctionCategory(
      hive.familyFunction,
    );
    if (curCat == 'pollen' ||
        curFn.contains('pollen') ||
        curFn.contains('virágpor') ||
        curFn.contains('viragpor')) {
      hive.familyFunction = 'méz';
      if (markDirty) {
        final DateTime nowUtc = DateTime.now().toUtc();
        hive.updatedAt = nowUtc;
        _userStateAt[hive.id] = nowUtc;
        _stateDirtyHives.add(hive.id);
      }
      return true;
    }
    return false;
  }

  bool isEscapementFlashingRed(HiveData targetHive, {DateTime? now}) {
    final HiveData hive = _canonicalHive(targetHive);
    final DateTime ref = now ?? DateTime.now();
    for (final b in hive.boxes) {
      if (b.type == 'escapement' ||
          b.name.toLowerCase().contains('szöktet') ||
          b.name.toLowerCase().contains('szoktet')) {
        final DateTime startTime = b.statusUpdatedAt ?? ref;
        final DateTime dueDate = computeNextMorningEscapementDueDate(
          startTime,
          latitude: hive.location.latitude,
          longitude: hive.location.longitude,
        );
        if (!ref.isBefore(dueDate)) {
          return true;
        }
      }
    }
    return false;
  }
  double _syrupTankCalibEmptyMm = 950.0;
  double _syrupTankCalibFullMm = 120.0;
  double _syrupTankRawDistanceMm = 450.0;
  double _syrupTankCapacityLiters = 100.0;

  double _watererCalibEmptyMm = 600.0;
  double _watererCalibFullMm = 80.0;
  double _watererRawDistanceMm = 260.0;
  double _watererCapacityLiters = 50.0;

  double get syrupTankCalibEmptyMm => _syrupTankCalibEmptyMm;
  double get syrupTankCalibFullMm => _syrupTankCalibFullMm;
  double get syrupTankRawDistanceMm => _syrupTankRawDistanceMm;
  double get syrupTankCapacityLiters => _syrupTankCapacityLiters;

  double get watererCalibEmptyMm => _watererCalibEmptyMm;
  double get watererCalibFullMm => _watererCalibFullMm;
  double get watererRawDistanceMm => _watererRawDistanceMm;
  double get watererCapacityLiters => _watererCapacityLiters;

  WatererData get waterer => _waterer;
  SyrupPumpData get syrupPump {
    if (_didPlacePumpNearHives != true && _hives.isNotEmpty) {
      _didPlacePumpNearHives = true;
      _ensureSyrupPumpNearHives(syncDb: true);
    }
    return _syrupPump;
  }

  bool _ensureSyrupPumpNearHives({bool syncDb = false}) {
    if (_hives.isEmpty) return false;
    final bool isAtLegacyDefault =
        (_syrupPump.location.latitude - 37.422200).abs() < 0.00006 &&
        (_syrupPump.location.longitude - (-122.083800)).abs() < 0.00006;
    if (_pumpMigratedInPrefs == true && !isAtLegacyDefault) {
      return false;
    }

    final validHives = _hives
        .where(
          (h) =>
              h.location.latitude.abs() > 0.001 ||
              h.location.longitude.abs() > 0.001,
        )
        .toList();
    if (validHives.isEmpty) return false;

    double maxLng = validHives.first.location.longitude;
    for (final h in validHives) {
      if (h.location.longitude > maxLng) {
        maxLng = h.location.longitude;
      }
    }
    final edgeHives = validHives
        .where((h) => (h.location.longitude - maxLng).abs() < 0.00008)
        .toList();
    double sumLat = 0;
    for (final h in (edgeHives.isNotEmpty ? edgeHives : validHives)) {
      sumLat += h.location.latitude;
    }
    final double targetLat =
        sumLat / (edgeHives.isNotEmpty ? edgeHives.length : validHives.length);
    LatLng targetLoc = LatLng(targetLat, maxLng + 0.00013);

    bool collides(LatLng cand) {
      for (final h in validHives) {
        if ((cand.latitude - h.location.latitude).abs() < 0.00006 &&
            (cand.longitude - h.location.longitude).abs() < 0.00006) {
          return true;
        }
      }
      return false;
    }

    int tries = 0;
    while (collides(targetLoc) && tries < 6) {
      tries++;
      targetLoc = LatLng(targetLat, maxLng + 0.00013 + tries * 0.00008);
    }

    _syrupPump.location = targetLoc;
    _pumpMigratedInPrefs = true;
    getPrefs().then((prefs) {
      prefs.setBool('pump_placed_near_hives_v1', true);
    });
    saveHivesBoxesLocally();

    if (syncDb && _supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
      _patchToSupabase('syrup_pumps', 'id=eq.${_syrupPump.id}', {
        'latitude': targetLoc.latitude,
        'longitude': targetLoc.longitude,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    return true;
  }

  Map<String, String> get _headers {
    final auth = AuthService.instance;
    final String bearer =
        (auth.isUserManagementEnabled &&
            auth.accessToken != null &&
            auth.accessToken!.isNotEmpty)
        ? auth.accessToken!
        : _supabaseAnonKey;
    return {
      'apikey': _supabaseAnonKey,
      'Authorization': 'Bearer $bearer',
      'Content-Type': 'application/json',
      'Prefer': 'return=representation',
    };
  }

  static String _normalizeNfcLookupToken(String raw) {
    final String clean = raw
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), '');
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

  dynamic findElementByCode(String scannedCode) {
    final cleanCode = scannedCode.trim();
    if (cleanCode.isEmpty) return null;
    final String normHex = _normalizeNfcLookupToken(cleanCode);

    for (var hive in _hives) {
      if (hive.id == cleanCode ||
          hive.id.toUpperCase() == cleanCode.toUpperCase()) {
        return hive;
      }
      for (var box in hive.boxes) {
        final String bCode = box.code.trim();
        final String sCode = (box.secondaryCode ?? '').trim();
        if (bCode == cleanCode ||
            bCode.toUpperCase() == cleanCode.toUpperCase() ||
            (sCode.isNotEmpty &&
                (sCode == cleanCode ||
                    sCode.toUpperCase() == cleanCode.toUpperCase() ||
                    (normHex.isNotEmpty &&
                        _normalizeNfcLookupToken(sCode) == normHex)))) {
          return {'hive': hive, 'box': box};
        }
      }
    }
    return null;
  }

  /// Kaptár, kaptárelem vagy regisztrált SLIX keret keresése egyetlen NFC olvasásból.
  dynamic findElementOrFrameByNfc(String rawUid) {
    final direct = findElementByCode(rawUid);
    if (direct != null) return direct;

    final String normHex = _normalizeNfcLookupToken(rawUid);
    final BeeFrame? frame = getFrameByUid(
      normHex.isNotEmpty ? normHex : rawUid,
    );
    if (frame != null) {
      HiveData? hostHive;
      if (frame.currentHiveId != null && frame.currentHiveId!.isNotEmpty) {
        hostHive = getHiveById(frame.currentHiveId!);
      }
      return {'frame': frame, 'hive': hostHive};
    }
    return null;
  }

  Map<String, dynamic> _buildMonitorPayload(HiveData hive) => {
    'hive_number': sanitizeHiveDisplayName(hive.name),
    'status': hive.status,
    'family_function': hive.familyFunction,
    'protocol': hive.protocol,
    'latitude': hive.location.latitude,
    'longitude': hive.location.longitude,
    'entrance_heading': hive.entranceHeading,
    'temp': hive.temp,
    'humidity': hive.humidity,
    'weight': hive.weight,
    'zcr': hive.zcr,
    'swarm_index': hive.swarmIndex,
    'daily_varroa_drop': hive.dailyVarroaDrop,
    'syrup_liters': hive.syrupLiters,
    'feeding_mode': hive.feedingMode,
    'feeding_max_liters': hive.feedingMaxLiters,
    'feeding_interval_hours': hive.feedingIntervalHours,
    'feeding_interval_days': hive.feedingIntervalDays,
    'feeding_stop_sunset_min': hive.feedingStopBeforeSunsetMinutes,
    'feeding_portion_liters': hive.feedingPortionLiters,
    'feeding_from_date': hive.feedingFromDate?.toUtc().toIso8601String(),
    'feeding_until_date': hive.feedingUntilDate?.toUtc().toIso8601String(),
    'anti_robbing': hive.antiRobbing,
    'feeder_level_percent': hive.feederLevelPercent,
    'feeder_calib_empty_mm': hive.feederCalibEmptyMm,
    'feeder_calib_full_mm': hive.feederCalibFullMm,
    'feeder_raw_distance_mm': hive.feederRawDistanceMm,
    'paired_tank_id': hive.pairedTankId,
    'is_auto_paired': hive.isAutoPaired,
    'queen_id': hive.queen?.id,
    'queen_replacement_state': hive.queenReplacementState,
    'queen_introduced_at': hive.queenIntroducedAt?.toUtc().toIso8601String(),
    'locked_until': hive.lockedUntil?.toUtc().toIso8601String(),
    'lock_reason': hive.lockReason,
    'acoustic_sentinel_active': hive.isAcousticSentinelActive,
    'acoustic_sample_interval_min': hive.acousticSampleIntervalMinutes,
    'last_strengthened_at': hive.lastStrengthenedAt?.toUtc().toIso8601String(),
    'strengthening_count': hive.strengtheningCount,
    'weight_at_strengthening': hive.weightAtStrengthening,
    'has_relapsed': hive.hasRelapsedAfterStrengthening,
    'relapse_reason': hive.relapseReason,
    'reported_diseases': hive.reportedDiseases,
    'evaluation': hive.evaluation.toJson(),
    'notes': hive.evaluation.notes,
    'tower_updated_at': hive.towerUpdatedAt.toUtc().toIso8601String(),
    'updated_at': hive.updatedAt.toUtc().toIso8601String(),
  };

  Map<String, dynamic> _buildBodyPayload(
    String monitorMac,
    BoxElement box,
    int positionIndex,
  ) => {
    'monitor_mac': monitorMac,
    'name': box.name,
    'code': box.code,
    'secondary_code': box.secondaryCode,
    'body_type': box.size,
    'body_function': box.type,
    'position_index': positionIndex,
    'status': box.status,
    'is_active': box.isActive,
    'is_quarantined': box.isQuarantined,
    'status_updated_at': box.statusUpdatedAt?.toUtc().toIso8601String(),
    'updated_at': box.updatedAt.toUtc().toIso8601String(),
  };

  List<Map<String, dynamic>>? _failedSyncOpsList;
  List<Map<String, dynamic>> get failedSyncOps =>
      _failedSyncOpsList ??= <Map<String, dynamic>>[];
  int get failedSyncCount => _failedSyncOpsList?.length ?? 0;

  void _recordFailedSyncOp({
    required String method,
    required String table,
    String? queryFilter,
    required int statusCode,
    required String responseBody,
  }) {
    final list = failedSyncOps;
    list.insert(0, {
      'method': method,
      'table': table,
      if (queryFilter != null && queryFilter.isNotEmpty)
        'queryFilter': queryFilter,
      'statusCode': statusCode,
      'error': responseBody.length > 240
          ? responseBody.substring(0, 240)
          : responseBody,
      'at': DateTime.now().toIso8601String(),
    });
    if (list.length > 50) {
      list.removeRange(50, list.length);
    }
  }

  void clearFailedSyncOps() {
    failedSyncOps.clear();
    notifyListeners();
  }

  Future<void> _syncQueenToSupabase(QueenData queen) async {
    final idx = _queens.indexWhere((q) => q.id == queen.id);
    if (idx >= 0) {
      _queens[idx] = queen;
    } else {
      _queens.add(queen);
    }
    await _patchToSupabase('queens', 'queen_number=eq.${queen.id}', {
      'origin': queen.origin,
      'vintage': queen.vintage,
      'birth_year':
          int.tryParse(queen.vintage.replaceAll(RegExp(r'[^0-9]'), '')) ??
          DateTime.now().year,
      'status': queen.isAlive ? 'Aktív' : 'Elveszett',
      'is_alive': queen.isAlive,
      'needs_replacement': queen.needsReplacement,
      'breeder': queen.breeder,
      'mother_line': queen.motherLine,
      'father_line': queen.fatherLine,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  void _syncPumpAndDevicesToSupabase() {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    _patchToSupabase('syrup_pumps', 'id=eq.${_syrupPump.id}', {
      'name': _syrupPump.name,
      'status': _syrupPump.status,
      'tank_level_percent': _syrupPump.tankLevelPercent,
      'total_pumped_liters': _syrupPump.totalPumpedLiters,
      'is_interlocked': _syrupPump.isPumpInterlocked,
      'emergency_reason': _syrupPump.emergencyStopReason,
      'last_operation_status': _syrupPump.lastOperationStatus,
      'latitude': _syrupPump.location.latitude,
      'longitude': _syrupPump.location.longitude,
      'updated_at': nowIso,
    });
    _patchToSupabase('syrup_pumps', 'id=eq.${_weatherStation.id}', {
      'name': _weatherStation.name,
      'status': _weatherStation.status,
      'latitude': _weatherStation.location.latitude,
      'longitude': _weatherStation.location.longitude,
      'updated_at': nowIso,
    });
    _patchToSupabase('syrup_pumps', 'id=eq.${_waterer.id}', {
      'name': _waterer.name,
      'status': _waterer.status,
      'tank_level_percent': _waterer.waterLevel,
      'is_interlocked': _waterer.isInterlocked,
      'emergency_reason': _waterer.emergencyStopReason,
      'latitude': _waterer.location.latitude,
      'longitude': _waterer.location.longitude,
      'updated_at': nowIso,
    });
  }

  LatLng _defaultGridLocationForHive(String mac, int fallbackIndex) {
    final String tail = mac.trim().split(':').last;
    final int? parsed = int.tryParse(tail);
    final int slot = (parsed != null && parsed >= 1 && parsed <= 50)
        ? (parsed - 1)
        : fallbackIndex;
    final double latOffset = (slot % 3) * 0.00015;
    final double lngOffset = (slot ~/ 3) * 0.00015;
    return LatLng(37.422500 + latOffset, -122.084500 + lngOffset);
  }

  bool _separateOverlappingHives({bool syncDb = false}) {
    if (_hives.length < 2) return false;
    _hives.sort((a, b) => a.id.compareTo(b.id));

    const double minSepDeg = 0.000045;
    const double stepDeg = 0.00015;
    final LatLng firstLoc = _hives.first.location;
    final bool validAnchor =
        firstLoc.latitude.abs() > 0.001 || firstLoc.longitude.abs() > 0.001;
    final double baseLat = validAnchor ? firstLoc.latitude : 37.422500;
    final double baseLng = validAnchor ? firstLoc.longitude : -122.084500;

    bool isTooClose(LatLng a, LatLng b) =>
        (a.latitude - b.latitude).abs() < minSepDeg &&
        (a.longitude - b.longitude).abs() < minSepDeg;

    bool isCandidateFree(LatLng cand, int ignoreHiveIdx) {
      for (int j = 0; j < _hives.length; j++) {
        if (j == ignoreHiveIdx) continue;
        if (isTooClose(cand, _hives[j].location)) return false;
      }
      if (isTooClose(cand, _weatherStation.location)) return false;
      if (isTooClose(cand, _waterer.location)) return false;
      if (isTooClose(cand, _syrupPump.location)) return false;
      return true;
    }

    bool anyMoved = false;

    for (int i = 0; i < _hives.length; i++) {
      final HiveData h = _hives[i];
      bool collides =
          h.location.latitude.abs() < 0.001 &&
          h.location.longitude.abs() < 0.001;
      if (!collides) {
        for (int j = 0; j < i; j++) {
          if (isTooClose(h.location, _hives[j].location)) {
            collides = true;
            break;
          }
        }
      }
      if (!collides) continue;

      LatLng? chosen;
      final String tail = h.id.trim().split(':').last;
      final int? parsed = int.tryParse(tail);
      if (parsed != null && parsed >= 1 && parsed <= 50) {
        final int prefSlot = parsed - 1;
        final LatLng prefCand = LatLng(
          baseLat + (prefSlot % 3) * stepDeg,
          baseLng + (prefSlot ~/ 3) * stepDeg,
        );
        if (isCandidateFree(prefCand, i)) {
          chosen = prefCand;
        }
      }

      if (chosen == null) {
        for (int slot = 0; slot < 120; slot++) {
          final LatLng cand = LatLng(
            baseLat + (slot % 3) * stepDeg,
            baseLng + (slot ~/ 3) * stepDeg,
          );
          if (isCandidateFree(cand, i)) {
            chosen = cand;
            break;
          }
        }
      }

      if (chosen != null) {
        h.location = chosen;
        anyMoved = true;
        if (syncDb && _supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
          _patchToSupabase('monitors', 'mac_address=eq.${h.id}', {
            'latitude': chosen.latitude,
            'longitude': chosen.longitude,
          });
        }
      }
    }

    if (anyMoved) {
      saveHivesBoxesLocally();
    }
    return anyMoved;
  }

  void saveMapLayoutPositions() {
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      'MAP_LAYOUT',
      'terkep_elrendezes',
      'Telephelyi segédeszközök (állomás/itató/szivattyú) térképi pozíciója frissítve.',
      metadata: {
        'weather': {
          'lat': _weatherStation.location.latitude,
          'lng': _weatherStation.location.longitude,
        },
        'waterer': {
          'lat': _waterer.location.latitude,
          'lng': _waterer.location.longitude,
        },
        'syrup_pump': {
          'lat': _syrupPump.location.latitude,
          'lng': _syrupPump.location.longitude,
        },
      },
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void repositionHiveWithGps(
    HiveData targetHive, {
    required LatLng newLocation,
    double? newEntranceHeading,
    required int sampleCount,
    double? accuracyMeters,
  }) {
    final HiveData canonical = _canonicalHive(targetHive);
    final LatLng prevLoc = canonical.location;
    canonical.location = newLocation;
    if (newEntranceHeading != null && newEntranceHeading.isFinite) {
      canonical.entranceHeading = newEntranceHeading;
    }
    if (!identical(canonical, targetHive)) {
      targetHive.location = canonical.location;
      targetHive.entranceHeading = canonical.entranceHeading;
    }

    final String accStr = accuracyMeters != null && accuracyMeters.isFinite
        ? ' (±${accuracyMeters.toStringAsFixed(1)} m)'
        : '';
    final String headingStr = canonical.entranceHeading != null
        ? ', kijáró: ${canonical.entranceHeading!.round()}°'
        : '';

    updateHive(
      canonical,
      skipRelapseCheck: true,
      historyEventType: 'kaptar_ujrapozicionalas',
      historyDescription:
          'Kaptár újrapozicionálva ($sampleCount GPS minta átlaga$accStr): '
          '${newLocation.latitude.toStringAsFixed(6)}, ${newLocation.longitude.toStringAsFixed(6)}$headingStr '
          '(előző: ${prevLoc.latitude.toStringAsFixed(6)}, ${prevLoc.longitude.toStringAsFixed(6)}).',
    );
  }

  void addCatalogItem(Map<String, dynamic> itemJson) {
    final String code = (itemJson['code'] ?? '').toString().trim();
    final String category = (itemJson['category'] ?? '').toString().trim();
    if (code.isEmpty || category.isEmpty) return;

    customCatalogItems.removeWhere(
      (c) => c['code'] == code && c['category'] == category,
    );
    customCatalogItems.add(Map<String, dynamic>.from(itemJson));

    _postToSupabase('catalogs', {
      'category': category,
      'code': code,
      'label': itemJson['label'],
      'default_size': itemJson['default_size'],
      'icon_name': itemJson['icon_name'],
      'color_hex': itemJson['color_hex'],
    });

    logHistoryEvent(
      'OFFICE',
      'torzsadat_uj_elem',
      'Új törzsadat rögzítve ($category): ${itemJson['label']} [$code].',
      metadata: itemJson,
    );
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void addHoneyType(String rawName, {String category = 'egyéb'}) {
    final String clean = rawName.trim();
    if (clean.isEmpty) return;
    final List<String> list = honeyTypes;
    final bool exists = list.any(
      (t) => t.toLowerCase() == clean.toLowerCase(),
    );
    if (!exists) {
      list.add(clean);
    }

    _postToSupabase('honey_types', {
      'name': clean,
      'category': category,
      'sort_order': list.length * 10,
      'is_active': true,
    });

    logHistoryEvent(
      'PROCESSING_ROOM',
      'torzsadat_uj_mezfajta',
      'Új mézfajta felvéve az adatbázisba: $clean.',
      metadata: {'name': clean, 'category': category},
    );
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void upsertHoneyContainer(Map<String, dynamic> containerJson) {
    final String id = (containerJson['id'] ?? '').toString().trim();
    if (id.isEmpty) return;
    final payload = {
      'id': id,
      'container_type': containerJson['container_type'],
      'honey_type': containerJson['honey_type'],
      'tare_kg': containerJson['tare_kg'],
      'net_kg': containerJson['net_kg'],
      'max_capacity_kg': containerJson['max_capacity_kg'],
      'avg_moisture': containerJson['avg_moisture'],
      'avg_sugar_brix': containerJson['avg_sugar_brix'],
      'taste_rating': containerJson['taste_rating'],
      'consistency_rating': containerJson['consistency_rating'],
      'batch_code': containerJson['batch_code'],
      'status': containerJson['status'],
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    final int idx = honeyContainers.indexWhere((c) => c['id'] == id);
    if (idx >= 0) {
      honeyContainers[idx] = payload;
    } else {
      honeyContainers.add(payload);
    }
    _patchToSupabase('honey_containers', 'id=eq.$id', payload);
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void setFrameManagementEnabled(bool enabled) {
    if (_frameManagementEnabled == enabled) return;
    _frameManagementEnabled = enabled;
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  BeeFrame? getFrameByUid(String rawUid) {
    final String clean = rawUid
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), '');
    final String target = clean.isNotEmpty ? clean : rawUid.trim().toUpperCase();
    for (final f in frames) {
      if (f.nfcUid.toUpperCase() == target) return f;
    }
    return null;
  }

  String generateNextFrameCode({Set<String>? reservedCodes}) {
    int maxNum = 0;
    final RegExp rx = RegExp(r'^K_(\d+)$');
    void inspect(String code) {
      final m = rx.firstMatch(code.trim().toUpperCase());
      if (m != null) {
        final int v = int.tryParse(m.group(1)!) ?? 0;
        if (v > maxNum) maxNum = v;
      }
    }

    for (final f in frames) {
      inspect(f.code);
    }
    if (reservedCodes != null) {
      for (final c in reservedCodes) {
        inspect(c);
      }
    }
    return 'K_${(maxNum + 1).toString().padLeft(6, '0')}';
  }

  /// Csoportos SLIX NFC keretregisztráció (Irodából vagy Pergetőhelyiségből).
  int registerFramesBatch({
    required List<String> nfcUids,
    required String functionType,
    required String frameSize,
    required DateTime enteredCirculationAt,
    DateTime? lastRefurbishedAt,
    String status = 'raktar',
    String tagType = 'SLIX',
    String notes = '',
    String sourceLabel = 'Iroda',
    bool overwriteExisting = false,
  }) {
    final Set<String> seen = <String>{};
    final Set<String> reservedCodes = <String>{};
    final List<String> processedCodes = <String>[];
    int createdCount = 0;
    int updatedCount = 0;
    final DateTime nowUtc = DateTime.now().toUtc();

    for (final rawUid in nfcUids) {
      final String uid = rawUid.trim().toUpperCase();
      if (uid.isEmpty || !seen.add(uid)) continue;

      final int existingIdx = frames.indexWhere(
        (f) => f.nfcUid.toUpperCase() == uid,
      );
      if (existingIdx >= 0) {
        if (!overwriteExisting) continue;
        final existing = frames[existingIdx];
        existing.functionType = functionType;
        existing.frameSize = frameSize;
        existing.status = status;
        existing.tagType = tagType;
        existing.enteredCirculationAt = enteredCirculationAt;
        if (lastRefurbishedAt != null) {
          existing.lastRefurbishedAt = lastRefurbishedAt;
        }
        if (notes.trim().isNotEmpty) {
          existing.notes = notes.trim();
        }
        existing.updatedAt = nowUtc;
        _patchToSupabase(
          'frames',
          'nfc_uid=eq.${Uri.encodeComponent(existing.nfcUid)}',
          existing.toJson(),
        );
        processedCodes.add(existing.code);
        updatedCount++;
      } else {
        final String nextCode = generateNextFrameCode(
          reservedCodes: reservedCodes,
        );
        reservedCodes.add(nextCode);
        final BeeFrame frame = BeeFrame(
          nfcUid: uid,
          code: nextCode,
          tagType: tagType,
          functionType: functionType,
          frameSize: frameSize,
          status: status,
          enteredCirculationAt: enteredCirculationAt,
          lastRefurbishedAt: lastRefurbishedAt,
          refurbishmentCount: lastRefurbishedAt != null ? 1 : 0,
          notes: notes.trim(),
          updatedAt: nowUtc,
        );
        frames.add(frame);
        _patchToSupabase(
          'frames',
          'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
          frame.toJson(),
        );
        processedCodes.add(frame.code);
        createdCount++;
      }
    }

    final int totalChanged = createdCount + updatedCount;
    if (totalChanged > 0) {
      frames.sort((a, b) => a.code.compareTo(b.code));
      logHistoryEvent(
        sourceLabel.toLowerCase().contains('perget')
            ? 'PROCESSING_ROOM'
            : 'OFFICE',
        'keret_regisztracio',
        '$sourceLabel – Csoportos SLIX keretregisztráció: $totalChanged db '
        '(${BeeFrame.functionLabel(functionType)}, ${BeeFrame.sizeLabel(frameSize)}, '
        'új: $createdCount, frissítve: $updatedCount).',
        metadata: {
          'source': sourceLabel,
          'function_type': functionType,
          'frame_size': frameSize,
          'status': status,
          'created_count': createdCount,
          'updated_count': updatedCount,
          'codes': processedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
    return totalChanged;
  }

  /// Csoportos felújítás (műlép ki, kifőzés / fertőtlenítés) és opcionális funkció-/állapotváltás.
  int refurbishFramesBatch({
    required List<String> nfcUids,
    required DateTime refurbishedAt,
    String disinfectionMethod = 'Lúgos főzés (NaOH)',
    String? newFunctionType,
    String newStatus = 'kifozve',
    String sourceLabel = 'Feldolgozóhelyiség',
    String notes = '',
  }) {
    final Set<String> seen = <String>{};
    final List<String> updatedCodes = <String>[];
    final DateTime nowUtc = DateTime.now().toUtc();

    for (final rawUid in nfcUids) {
      final String uid = rawUid.trim().toUpperCase();
      if (uid.isEmpty || !seen.add(uid)) continue;

      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx < 0) continue;

      final BeeFrame frame = frames[idx];
      frame.lastRefurbishedAt = refurbishedAt;
      frame.refurbishmentCount += 1;
      frame.status = newStatus;
      if (newFunctionType != null && newFunctionType.isNotEmpty) {
        frame.functionType = newFunctionType;
      }
      final String combinedNote = notes.trim().isNotEmpty
          ? '$disinfectionMethod – ${notes.trim()}'
          : disinfectionMethod;
      frame.notes = combinedNote;
      frame.updatedAt = nowUtc;
      _patchToSupabase(
        'frames',
        'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
        frame.toJson(),
      );
      updatedCodes.add(frame.code);
    }

    if (updatedCodes.isNotEmpty) {
      logHistoryEvent(
        (sourceLabel.toLowerCase().contains('perget') ||
                sourceLabel.toLowerCase().contains('feldolgoz'))
            ? 'PROCESSING_ROOM'
            : 'OFFICE',
        'keret_felujitas',
        '$sourceLabel – Csoportos keretfelújítás (műlép ki, $disinfectionMethod): '
        '${updatedCodes.length} db (állapot: ${BeeFrame.statusLabel(newStatus)}).',
        metadata: {
          'source': sourceLabel,
          'disinfection_method': disinfectionMethod,
          'refurbished_at': refurbishedAt.toUtc().toIso8601String(),
          'new_status': newStatus,
          'new_function_type': newFunctionType,
          'count': updatedCodes.length,
          'codes': updatedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
    return updatedCodes.length;
  }

  /// Csoportos műlépezés a feldolgozóhelyiségben (SLIX NFC alapján).
  int applyFoundationFramesBatch({
    required List<String> nfcUids,
    required DateTime foundationAt,
    String foundationType = 'Fészek műlép',
    String? newFunctionType,
    String newStatus = 'raktar',
    String sourceLabel = 'Feldolgozóhelyiség',
    String notes = '',
  }) {
    final Set<String> seen = <String>{};
    final List<String> updatedCodes = <String>[];
    final DateTime nowUtc = DateTime.now().toUtc();

    for (final rawUid in nfcUids) {
      final String uid = rawUid.trim().toUpperCase();
      if (uid.isEmpty || !seen.add(uid)) continue;

      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx < 0) continue;

      final BeeFrame frame = frames[idx];
      frame.lastFoundationAt = foundationAt;
      frame.status = newStatus;
      if (newFunctionType != null && newFunctionType.isNotEmpty) {
        frame.functionType = newFunctionType;
      }
      final String combinedNote = notes.trim().isNotEmpty
          ? 'Műlépezve ($foundationType) – ${notes.trim()}'
          : 'Műlépezve ($foundationType)';
      frame.notes = combinedNote;
      frame.updatedAt = nowUtc;
      _patchToSupabase(
        'frames',
        'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
        frame.toJson(),
      );
      updatedCodes.add(frame.code);
    }

    if (updatedCodes.isNotEmpty) {
      logHistoryEvent(
        'PROCESSING_ROOM',
        'keret_mulepezes',
        '$sourceLabel – Csoportos műlépezés ($foundationType): '
        '${updatedCodes.length} db keret (állapot: ${BeeFrame.statusLabel(newStatus)}).',
        metadata: {
          'source': sourceLabel,
          'foundation_type': foundationType,
          'foundation_at': foundationAt.toUtc().toIso8601String(),
          'new_status': newStatus,
          'new_function_type': newFunctionType,
          'count': updatedCodes.length,
          'codes': updatedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
    return updatedCodes.length;
  }

  void upsertFrame(BeeFrame frame, {String? logDescription}) {
    frame.updatedAt = DateTime.now().toUtc();
    final int idx = frames.indexWhere(
      (f) => f.nfcUid.toUpperCase() == frame.nfcUid.toUpperCase(),
    );
    if (idx >= 0) {
      frames[idx] = frame;
    } else {
      frames.add(frame);
      frames.sort((a, b) => a.code.compareTo(b.code));
    }
    _patchToSupabase(
      'frames',
      'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
      frame.toJson(),
    );
    if (logDescription != null && logDescription.trim().isNotEmpty) {
      logHistoryEvent(
        'OFFICE',
        'keret_modositas',
        logDescription.trim(),
        metadata: frame.toJson(),
      );
    }
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void deleteFrame(String nfcUid) {
    final String clean = nfcUid.trim().toUpperCase();
    final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == clean);
    if (idx < 0) return;
    final BeeFrame removed = frames.removeAt(idx);
    _deleteFromSupabase(
      'frames',
      'nfc_uid=eq.${Uri.encodeComponent(removed.nfcUid)}',
    );
    logHistoryEvent(
      'OFFICE',
      'keret_modositas',
      'Keret törölve a nyilvántartásból: ${removed.code} (SLIX: ${removed.nfcUid}).',
      metadata: {'code': removed.code, 'nfc_uid': removed.nfcUid},
    );
    saveHivesBoxesLocally();
    notifyListeners();
  }

  static String normalizeBoxSizeForFrame(String rawSize) {
    switch (rawSize.trim().toLowerCase()) {
      case 'nb':
      case 'nb_rakodo':
      case 'nb_fekvo':
        return 'nb_rakodo';
      case 'fel_nb':
        return 'fel_nb';
      case 'hunor':
        return 'hunor';
      case 'fel_dadant':
        return 'fel_dadant';
      case 'langstroth':
      case 'lang_deep':
        return 'lang_deep';
      case 'lang_med':
        return 'lang_med';
      case 'fel_langstroth':
      case 'lang_shal':
        return 'lang_shal';
      case 'dadant':
      default:
        return 'dadant';
    }
  }

  List<BeeFrame> getFramesForBox({
    required String hiveId,
    required String boxCode,
  }) {
    final String cleanCode = boxCode.trim();
    if (hiveId.isEmpty || cleanCode.isEmpty) return const <BeeFrame>[];
    final list = frames
        .where(
          (f) =>
              f.status != 'selejtezve' &&
              f.currentHiveId == hiveId &&
              f.currentBoxCode == cleanCode,
        )
        .toList();
    list.sort((a, b) {
      final int sa = a.slotIndex ?? 9999;
      final int sb = b.slotIndex ?? 9999;
      if (sa != sb) return sa.compareTo(sb);
      return a.code.compareTo(b.code);
    });
    return list;
  }

  /// Csoportos SLIX NFC keret-hozzárendelés egy fiókhoz (Fiók felsőnézet / Torony Konfiguráció / Új Kaptár).
  /// - Megőrzi a végighúzás sorrendjét (`slotIndex` 1..N).
  /// - Ha méztéri keret fészekbe kerül, automatikusan fészekkeretté (`feszek`) minősül.
  /// - Új SLIX tageket automatikusan felvesz.
  int assignFramesToBoxBatch({
    required String hiveId,
    required String hiveName,
    required String boxCode,
    required String boxName,
    required String boxType,
    required String boxSize,
    required List<String> nfcUids,
    bool replaceExistingInBox = true,
    void Function(int convertedToBrood)? onConvertedToBrood,
  }) {
    final String cleanBoxCode = boxCode.trim();
    if (hiveId.isEmpty || cleanBoxCode.isEmpty) return 0;

    final List<String> orderedUids = <String>[];
    final Set<String> targetUids = <String>{};
    for (final raw in nfcUids) {
      final String u = raw.trim().toUpperCase();
      if (u.isNotEmpty && targetUids.add(u)) {
        orderedUids.add(u);
      }
    }

    final DateTime nowUtc = DateTime.now().toUtc();
    final DateTime nowLocal = DateTime.now();
    final bool targetIsHoney = boxType == 'honey';
    final bool targetIsBrood = !targetIsHoney;
    final String defaultFn = targetIsHoney ? 'mezter' : 'feszek';
    final String normSize = normalizeBoxSizeForFrame(boxSize);

    int detachedCount = 0;
    int nextSlot = 1;
    if (replaceExistingInBox) {
      for (final f in frames) {
        if (f.currentHiveId == hiveId &&
            f.currentBoxCode == cleanBoxCode &&
            !targetUids.contains(f.nfcUid.toUpperCase())) {
          f.currentHiveId = null;
          f.currentBoxCode = null;
          f.slotIndex = null;
          f.placedInBoxAt = null;
          if (f.status == 'kaptarban') {
            f.status = 'raktar';
          }
          f.updatedAt = nowUtc;
          _patchToSupabase(
            'frames',
            'nfc_uid=eq.${Uri.encodeComponent(f.nfcUid)}',
            f.toJson(),
          );
          detachedCount++;
        }
      }
    } else {
      final existing = getFramesForBox(hiveId: hiveId, boxCode: cleanBoxCode);
      for (final f in existing) {
        final int s = f.slotIndex ?? 0;
        if (s >= nextSlot) nextSlot = s + 1;
      }
    }

    final Set<String> reservedCodes = <String>{};
    final List<String> assignedCodes = <String>[];
    int newlyRegistered = 0;
    int convertedHoneyToBrood = 0;

    for (int i = 0; i < orderedUids.length; i++) {
      final String uid = orderedUids[i];
      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx >= 0) {
        final BeeFrame frame = frames[idx];
        final bool alreadyInThisBox =
            frame.currentHiveId == hiveId &&
            frame.currentBoxCode == cleanBoxCode;
        frame.currentHiveId = hiveId;
        frame.currentBoxCode = cleanBoxCode;
        frame.status = 'kaptarban';
        if (!alreadyInThisBox || frame.placedInBoxAt == null) {
          frame.placedInBoxAt = nowLocal;
        }
        if (replaceExistingInBox) {
          frame.slotIndex = i + 1;
        } else if (!alreadyInThisBox || frame.slotIndex == null) {
          frame.slotIndex = nextSlot++;
        }

        if (targetIsBrood && frame.functionType == 'mezter') {
          frame.functionType = 'feszek';
          convertedHoneyToBrood++;
        } else if (frame.functionType == 'tartalek' ||
            frame.functionType == 'mulep') {
          frame.functionType = defaultFn;
        }

        frame.updatedAt = nowUtc;
        _patchToSupabase(
          'frames',
          'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
          frame.toJson(),
        );
        assignedCodes.add(frame.code);
      } else {
        final String nextCode = generateNextFrameCode(
          reservedCodes: reservedCodes,
        );
        reservedCodes.add(nextCode);
        final BeeFrame frame = BeeFrame(
          nfcUid: uid,
          code: nextCode,
          tagType: 'SLIX',
          functionType: defaultFn,
          frameSize: normSize,
          status: 'kaptarban',
          enteredCirculationAt: nowLocal,
          currentHiveId: hiveId,
          currentBoxCode: cleanBoxCode,
          slotIndex: replaceExistingInBox ? (i + 1) : (nextSlot++),
          placedInBoxAt: nowLocal,
          updatedAt: nowUtc,
        );
        frames.add(frame);
        _patchToSupabase(
          'frames',
          'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
          frame.toJson(),
        );
        assignedCodes.add(frame.code);
        newlyRegistered++;
      }
    }

    if (onConvertedToBrood != null) {
      onConvertedToBrood(convertedHoneyToBrood);
    }

    if (assignedCodes.isNotEmpty || detachedCount > 0) {
      frames.sort((a, b) => a.code.compareTo(b.code));
      logHistoryEvent(
        hiveId,
        'keret_modositas',
        '$hiveName – $boxName SLIX keretek frissítve: ${assignedCodes.length} db beolvasva'
        '${newlyRegistered > 0 ? " (ebből $newlyRegistered db új)" : ""}'
        '${convertedHoneyToBrood > 0 ? ", $convertedHoneyToBrood db méztéri -> fészekkeretté minősítve" : ""}'
        '${detachedCount > 0 ? ", $detachedCount db kivéve" : ""}.',
        metadata: {
          'hive_id': hiveId,
          'box_code': cleanBoxCode,
          'box_name': boxName,
          'assigned_count': assignedCodes.length,
          'newly_registered': newlyRegistered,
          'converted_honey_to_brood': convertedHoneyToBrood,
          'detached_count': detachedCount,
          'codes': assignedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }

    return assignedCodes.length;
  }

  /// Fiókon belüli keretsorrend mentése (fiók felsőnézetből).
  void reorderFramesInBox({
    required String hiveId,
    required String boxCode,
    required List<String> orderedUids,
  }) {
    final String cleanCode = boxCode.trim();
    if (hiveId.isEmpty || cleanCode.isEmpty) return;
    final DateTime nowUtc = DateTime.now().toUtc();
    bool changed = false;

    for (int i = 0; i < orderedUids.length; i++) {
      final String uid = orderedUids[i].trim().toUpperCase();
      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx < 0) continue;
      final BeeFrame f = frames[idx];
      if (f.currentHiveId == hiveId && f.currentBoxCode == cleanCode) {
        if (f.slotIndex != i + 1) {
          f.slotIndex = i + 1;
          f.updatedAt = nowUtc;
          _patchToSupabase(
            'frames',
            'nfc_uid=eq.${Uri.encodeComponent(f.nfcUid)}',
            f.toJson(),
          );
          changed = true;
        }
      }
    }

    if (changed) {
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
  }

  /// Egyetlen keret kivétele a fiókból (vissza raktárba) és a többi keret újraszámozása.
  void removeFrameFromBox(String nfcUid, {String newStatus = 'raktar'}) {
    final String clean = nfcUid.trim().toUpperCase();
    final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == clean);
    if (idx < 0) return;

    final BeeFrame frame = frames[idx];
    final String? prevHiveId = frame.currentHiveId;
    final String? prevBoxCode = frame.currentBoxCode;
    final DateTime nowUtc = DateTime.now().toUtc();

    frame.currentHiveId = null;
    frame.currentBoxCode = null;
    frame.slotIndex = null;
    frame.placedInBoxAt = null;
    if (frame.status == 'kaptarban') {
      frame.status = newStatus;
    }
    frame.updatedAt = nowUtc;
    _patchToSupabase(
      'frames',
      'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
      frame.toJson(),
    );

    if (prevHiveId != null && prevBoxCode != null) {
      final remaining = getFramesForBox(
        hiveId: prevHiveId,
        boxCode: prevBoxCode,
      );
      for (int i = 0; i < remaining.length; i++) {
        if (remaining[i].slotIndex != i + 1) {
          remaining[i].slotIndex = i + 1;
          remaining[i].updatedAt = nowUtc;
          _patchToSupabase(
            'frames',
            'nfc_uid=eq.${Uri.encodeComponent(remaining[i].nfcUid)}',
            remaining[i].toJson(),
          );
        }
      }
    }

    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// Lecsatolja egy fiók kereteit (pl. fiók levételekor vagy szöktetés készre jelentésekor).
  int detachFramesFromBox({
    required String hiveId,
    required String boxCode,
    String newStatus = 'raktar',
  }) {
    final String cleanCode = boxCode.trim();
    if (hiveId.isEmpty || cleanCode.isEmpty) return 0;
    final DateTime nowUtc = DateTime.now().toUtc();
    int count = 0;

    for (final f in frames) {
      if (f.currentHiveId == hiveId && f.currentBoxCode == cleanCode) {
        f.currentHiveId = null;
        f.currentBoxCode = null;
        f.slotIndex = null;
        f.placedInBoxAt = null;
        if (f.status == 'kaptarban') {
          f.status = newStatus;
        }
        f.updatedAt = nowUtc;
        _patchToSupabase(
          'frames',
          'nfc_uid=eq.${Uri.encodeComponent(f.nfcUid)}',
          f.toJson(),
        );
        count++;
      }
    }
    return count;
  }

  void addQueen(QueenData queen, {String? hiveId}) {
    _syncQueenToSupabase(queen);
    logHistoryEvent(
      hiveId ?? 'OFFICE',
      'uj_anya',
      'Méhanya rögzítve / frissítve: ${queen.id} (${queen.origin}, évjárat: ${queen.vintage}).',
      metadata: queen.toJson(),
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void addHive(HiveData hive) {
    final int botIdx = hive.boxes.indexWhere((b) => b.type == 'bottom');
    if (botIdx == -1) {
      hive.boxes.insert(
        0,
        BoxElement(
          name: 'Aljdeszka',
          code: '${hive.id}_BOT',
          type: 'bottom',
          size: 'bottom',
          isActive: false,
        ),
      );
    } else {
      // Beolvasott aljdeszka QR-kód megőrzése; csak akkor adunk alapértelmezett kódot, ha üres
      final existingBot = hive.boxes.removeAt(botIdx);
      if (existingBot.code.trim().isEmpty) {
        existingBot.code = '${hive.id}_BOT';
      }
      if (existingBot.size.trim().isEmpty) {
        existingBot.size = 'bottom';
      }
      if (existingBot.name.trim().isEmpty) {
        existingBot.name = 'Aljdeszka';
      }
      hive.boxes.insert(0, existingBot);
    }

    sortHiveBoxes(hive.boxes);
    final DateTime nowUtc = DateTime.now().toUtc();
    hive.updatedAt = nowUtc;
    hive.towerUpdatedAt = nowUtc;
    for (final box in hive.boxes) {
      box.updatedAt = nowUtc;
    }
    _userStateAt[hive.id] = nowUtc;
    _userTowerAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _towerDirtyHives.add(hive.id);
    _hives.add(hive);
    _separateOverlappingHives(syncDb: false);
    saveHivesBoxesLocally(immediate: true);

    if (hive.queen != null) {
      _syncQueenToSupabase(hive.queen!);
    }
    _syncHiveStateToSupabase(hive);
    _syncHiveTowerToSupabase(hive);

    logHistoryEvent(
      hive.id,
      'uj_kaptar',
      'Új kaptár regisztrálva: ${hive.name} (${hive.boxes.length} toronyelemmel, funkció: ${hive.familyFunction}).',
      metadata: _buildMonitorPayload(hive),
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void _purgeOfflineQueueForHiveTable(String mac, String table) {
    final String cleanMac = mac.trim();
    if (cleanMac.isEmpty || _offlineQueue.isEmpty) return;
    final String encodedMac = Uri.encodeComponent(cleanMac);
    _offlineQueue.removeWhere((q) {
      if (q['table'] != table) return false;
      final String qf = (q['queryFilter'] ?? '').toString();
      if (qf.contains(cleanMac) || qf.contains(encodedMac)) return true;
      final dynamic data = q['data'];
      if (data is Map) {
        final String mm =
            (data['monitor_mac'] ??
                    data['mac_address'] ??
                    data['hive_id'] ??
                    '')
                .toString();
        if (mm == cleanMac) return true;
      }
      return false;
    });
  }

  Future<void> _syncHiveTowerToSupabase(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    final String mac = hive.id;
    _towerDirtyHives.add(mac);
    _userTowerAt[mac] = hive.towerUpdatedAt;

    final Future<void> prev = _towerSyncInFlight[mac] ?? Future<void>.value();
    final Future<void> next = prev.then((_) async {
      if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty || !_isOnline) {
        return;
      }
      try {
        await _patchWithSchemaFallback(
          'monitors',
          'mac_address=eq.$mac',
          {
            'hive_number': sanitizeHiveDisplayName(hive.name),
            'tower_updated_at': hive.towerUpdatedAt.toUtc().toIso8601String(),
            'updated_at': hive.updatedAt.toUtc().toIso8601String(),
            'feeding_mode': hive.feedingMode,
            'is_auto_paired': hive.isAutoPaired,
            'paired_tank_id': hive.pairedTankId,
          },
        );

        final String encodedMac = Uri.encodeComponent(mac);
        final delRes = await _httpClient
            .delete(
              Uri.parse(
                '$_supabaseUrl/rest/v1/bodies?monitor_mac=eq.$encodedMac',
              ),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 6));
        if (delRes.statusCode < 200 || delRes.statusCode >= 300) {
          debugPrint(
            'Supabase bodies DELETE hiba ($mac, HTTP ${delRes.statusCode}): ${delRes.body}',
          );
          if (delRes.statusCode == 401 ||
              delRes.statusCode == 403 ||
              delRes.statusCode == 408 ||
              delRes.statusCode == 429 ||
              delRes.statusCode >= 500) {
            _recordHttpConnectionError(delRes.statusCode, delRes.body);
          }
          return;
        }

        final checkRes = await _httpClient
            .get(
              Uri.parse(
                '$_supabaseUrl/rest/v1/bodies?select=id&monitor_mac=eq.$encodedMac&limit=1',
              ),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 4));
        if (checkRes.statusCode == 200) {
          final remaining = jsonDecode(checkRes.body);
          if (remaining is List && remaining.isNotEmpty) {
            debugPrint(
              'Supabase bodies DELETE blokkolva (valószínűleg RLS policy hiányzik a bodies táblán DELETE műveletre, $mac)!',
            );
            return;
          }
        }

        final List<BoxElement> snapshotBoxes = List<BoxElement>.from(
          hive.boxes,
        );
        int insertedCount = 0;

        if (snapshotBoxes.isNotEmpty) {
          final List<Map<String, dynamic>> batchPayloads = [
            for (int i = 0; i < snapshotBoxes.length; i++)
              _filterKnownSupportedColumns(
                'bodies',
                _buildBodyPayload(mac, snapshotBoxes[i], i + 1),
              ),
          ];
          try {
            final batchRes = await _httpClient
                .post(
                  Uri.parse('$_supabaseUrl/rest/v1/bodies'),
                  headers: _headers,
                  body: jsonEncode(batchPayloads),
                )
                .timeout(const Duration(seconds: 6));
            if (batchRes.statusCode >= 200 && batchRes.statusCode < 300) {
              insertedCount = snapshotBoxes.length;
              if (batchRes.body.isNotEmpty) {
                final decoded = jsonDecode(batchRes.body);
                if (decoded is List) {
                  for (
                    int i = 0;
                    i < decoded.length && i < snapshotBoxes.length;
                    i++
                  ) {
                    final item = decoded[i];
                    if (item is Map) {
                      final int? newId = (item['id'] as num?)?.toInt();
                      if (newId != null) {
                        snapshotBoxes[i].dbId = newId;
                      }
                    }
                  }
                }
              }
            }
          } catch (_) {}
        }

        if (insertedCount != snapshotBoxes.length) {
          insertedCount = 0;
          await _httpClient
              .delete(
                Uri.parse(
                  '$_supabaseUrl/rest/v1/bodies?monitor_mac=eq.$encodedMac',
                ),
                headers: _headers,
              )
              .timeout(const Duration(seconds: 5));
          for (int i = 0; i < snapshotBoxes.length; i++) {
            final box = snapshotBoxes[i];
            final payload = _buildBodyPayload(mac, box, i + 1);
            final res = await _postWithSchemaFallback('bodies', payload);
            if (res.statusCode >= 200 && res.statusCode < 300) {
              insertedCount++;
              if (res.body.isNotEmpty) {
                final decoded = jsonDecode(res.body);
                Map<String, dynamic>? row;
                if (decoded is List &&
                    decoded.isNotEmpty &&
                    decoded.first is Map) {
                  row = Map<String, dynamic>.from(decoded.first as Map);
                } else if (decoded is Map) {
                  row = Map<String, dynamic>.from(decoded);
                }
                final int? newId = (row?['id'] as num?)?.toInt();
                if (newId != null) {
                  box.dbId = newId;
                }
              }
            } else {
              debugPrint(
                'Supabase bodies POST elutasítás ($mac, ${box.name}, HTTP ${res.statusCode}): ${res.body}',
              );
            }
          }
        }

        if (insertedCount == snapshotBoxes.length) {
          _towerDirtyHives.remove(mac);
          _purgeOfflineQueueForHiveTable(mac, 'bodies');
          await _saveOfflineQueue();
          await saveHivesBoxesLocally();
          _clearConnectionError();
          notifyListeners();
        }
      } catch (e) {
        debugPrint('Torony Supabase szinkron hiba ($mac): $e');
      }
    });

    _towerSyncInFlight[mac] = next.whenComplete(() {
      if (identical(_towerSyncInFlight[mac], next)) {
        _towerSyncInFlight.remove(mac);
      }
      _maybeCompleteDeferredSocketClose();
    });
    return next;
  }

  Future<void> _syncHiveStateToSupabase(HiveData targetHive) async {
    final HiveData hive = _canonicalHive(targetHive);
    final String mac = hive.id;
    _stateDirtyHives.add(mac);
    _userStateAt[mac] = hive.updatedAt;
    final payload = _buildMonitorPayload(hive);

    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty || !_isOnline) {
      await _patchToSupabase('monitors', 'mac_address=eq.$mac', payload);
      return;
    }

    try {
      final res = await _patchWithSchemaFallback(
        'monitors',
        'mac_address=eq.$mac',
        payload,
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        bool confirmedByServer =
            res.statusCode == 204 || res.body.trim().isEmpty;
        if (!confirmedByServer && res.body.trim() != '[]') {
          try {
            final decoded = jsonDecode(res.body);
            if (decoded is List && decoded.isNotEmpty) {
              confirmedByServer = true;
            } else if (decoded is Map && decoded.isNotEmpty) {
              confirmedByServer = true;
            }
          } catch (_) {
            confirmedByServer = true;
          }
        }
        if (confirmedByServer) {
          _stateDirtyHives.remove(mac);
          _purgeOfflineQueueForHiveTable(mac, 'monitors');
          await _saveOfflineQueue();
          await saveHivesBoxesLocally();
          _clearConnectionError();
          notifyListeners();
          return;
        }
      }
      if (res.statusCode == 401 ||
          res.statusCode == 403 ||
          res.statusCode == 408 ||
          res.statusCode == 429 ||
          res.statusCode >= 500) {
        _recordHttpConnectionError(res.statusCode, res.body);
      } else if (res.statusCode == 400 || res.statusCode == 409) {
        debugPrint(
          'Supabase monitors mentési elutasítás ($mac, ${res.statusCode}): ${res.body}',
        );
      }
    } catch (e) {
      _recordExceptionConnectionError(e);
    } finally {
      _maybeCompleteDeferredSocketClose();
    }
  }

  void setHiveDemareeMode(HiveData targetHive, bool enabled) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    hive.isDemaree = enabled;
    final DateTime nowUtc = DateTime.now().toUtc();
    hive.towerUpdatedAt = nowUtc;
    hive.updatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _userTowerAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _towerDirtyHives.add(hive.id);
    hive.applyPositionalBoxRoles();
    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);

    logHistoryEvent(
      hive.id,
      'demaree_valtas',
      enabled
          ? 'Demaree szaporítás bekapcsolva: az anyarács feletti legfelső fiók fészekként működik.'
          : 'Demaree szaporítás kikapcsolva: az anyarács feletti fiókok méztérként működnek.',
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  bool _isQueenExcluderBox(BoxElement b) {
    final String t = b.type.toLowerCase();
    final String n = b.name.toLowerCase();
    return t == 'queen_excluder' ||
        n.contains('anyarács') ||
        n.contains('anyaracs') ||
        n.contains('excluder');
  }

  /// Kaptáranként maximum 1 db anyarács engedélyezett: a felesleges duplikátumokat eltávolítja.
  List<BoxElement> _deduplicateQueenExcluders(List<BoxElement> boxes) {
    bool seen = false;
    final List<BoxElement> removed = [];
    boxes.removeWhere((b) {
      if (_isQueenExcluderBox(b)) {
        if (seen) {
          removed.add(b);
          return true;
        }
        seen = true;
      }
      return false;
    });
    return removed;
  }

  void addBoxToHive(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    final isEscapement =
        box.type == 'escapement' ||
        box.name.toLowerCase().contains('szöktet') ||
        box.name.toLowerCase().contains('szoktet');
    final isRoof =
        !isEscapement &&
        (box.type == 'roof' ||
            ((box.name.toLowerCase().contains('tető') ||
                    box.name.toLowerCase().contains('teto')) &&
                !box.name.toLowerCase().contains('etet')));
    final isBottom =
        box.type == 'bottom' || box.name.toLowerCase().contains('alj');
    final isPollen =
        box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor');
    final isFeeder =
        box.type == 'feeder' ||
        box.type == 'roof_feeder' ||
        box.name.toLowerCase().contains('etet');
    final isPropolis = isPropolisGridBox(box);
    final isQueenExcluder = _isQueenExcluderBox(box);

    if (isRoof &&
        hive.boxes.any(
          (b) =>
              b.type == 'roof' ||
              ((b.name.toLowerCase().contains('tető') ||
                      b.name.toLowerCase().contains('teto')) &&
                  !b.name.toLowerCase().contains('szöktet') &&
                  !b.name.toLowerCase().contains('szoktet') &&
                  !b.name.toLowerCase().contains('etet')),
        )) {
      return;
    }
    if (isBottom &&
        hive.boxes.any(
          (b) => b.type == 'bottom' || b.name.toLowerCase().contains('alj'),
        )) {
      return;
    }
    if (isPollen &&
        hive.boxes.any(
          (b) =>
              b.type == 'pollen_trap' ||
              b.name.toLowerCase().contains('pollen') ||
              b.name.toLowerCase().contains('virágpor'),
        )) {
      return;
    }
    if (isFeeder &&
        hive.boxes.any(
          (b) =>
              b.type == 'feeder' ||
              b.type == 'roof_feeder' ||
              b.name.toLowerCase().contains('etet'),
        )) {
      return;
    }
    if (isPropolis && hive.boxes.any(isPropolisGridBox)) {
      return;
    }
    if (isQueenExcluder && hive.boxes.any(_isQueenExcluderBox)) {
      return;
    }
    if (!hive.canFitAdditionalBox(box)) {
      debugPrint(
        'Toronymagasság korlát: ${hive.name} már elérte a max. 4 teljes fiókot (${hive.formattedBoxEquivalent}/4), ${box.name} nem adható hozzá!',
      );
      return;
    }

    final DateTime nowLocal = DateTime.now();
    hive.towerUpdatedAt = nowLocal.toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);
    box.updatedAt = hive.towerUpdatedAt;
    if (isEscapement || isPropolis) {
      box.isActive = true;
      box.statusUpdatedAt ??= nowLocal;
    }
    hive.boxes.add(box);
    sortHiveBoxes(hive.boxes);
    hive.applyPositionalBoxRoles();
    final int calculatedPos = hive.boxes.indexOf(box) + 1;

    final Map<String, dynamic> bodyPayload = _buildBodyPayload(
      hive.id,
      box,
      calculatedPos,
    );

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'torony_bovites',
      'Torony bővítve: ${box.name}${box.size.isNotEmpty ? " (${box.size})" : ""} hozzáadva ($calculatedPos. pozíció, magasság: ${hive.formattedBoxEquivalent}/4 fiók)${hive.requiresSpanifer ? " – FIGYELEM: 1 teljes + 4 db 1/2-Dadant (3 teljes fiók) felett minimum spanifer szükséges!" : ""}.',
      metadata: bodyPayload,
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void reorderBox(
    HiveData targetHive,
    BoxElement box, {
    required bool moveUp,
  }) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (box.type == 'roof' || box.type == 'bottom') return;
    final isPollen =
        box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor');
    final isFeeder =
        box.type == 'feeder' ||
        box.type == 'roof_feeder' ||
        box.name.toLowerCase().contains('etet');
    if (isPollen || isFeeder || isPropolisGridBox(box)) return;

    final int currentIndex = hive.boxes.indexOf(box);
    if (currentIndex == -1) return;

    int targetIndex = -1;
    if (moveUp) {
      targetIndex = currentIndex + 1;
      if (targetIndex >= hive.boxes.length) return;
      final target = hive.boxes[targetIndex];
      if (target.type == 'roof' ||
          target.type == 'feeder' ||
          target.type == 'roof_feeder' ||
          target.name.toLowerCase().contains('etet') ||
          isPropolisGridBox(target)) {
        return;
      }

      final temp = hive.boxes[currentIndex];
      hive.boxes[currentIndex] = hive.boxes[targetIndex];
      hive.boxes[targetIndex] = temp;
    } else {
      targetIndex = currentIndex - 1;
      if (targetIndex < 0) return;
      final target = hive.boxes[targetIndex];
      if (target.type == 'bottom' ||
          target.type == 'pollen_trap' ||
          target.name.toLowerCase().contains('pollen') ||
          target.name.toLowerCase().contains('virágpor')) {
        return;
      }

      final temp = hive.boxes[currentIndex];
      hive.boxes[currentIndex] = hive.boxes[targetIndex];
      hive.boxes[targetIndex] = temp;
    }

    hive.towerUpdatedAt = DateTime.now().toUtc();
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _towerDirtyHives.add(hive.id);
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    hive.applyPositionalBoxRoles();

    final bCurrent = hive.boxes[currentIndex];
    final bTarget = hive.boxes[targetIndex];
    if (bCurrent.type != 'escapement') bCurrent.updatedAt = hive.towerUpdatedAt;
    if (bTarget.type != 'escapement') bTarget.updatedAt = hive.towerUpdatedAt;
    _syncHiveTowerToSupabase(hive);

    logHistoryEvent(
      hive.id,
      'torony_atrendezes',
      'Toronyelem áthelyezve: ${box.name} (${moveUp ? "feljebb" : "lejjebb"}, ${targetIndex + 1}. pozícióba).',
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void insertEscapeBoardUnderBox(HiveData targetHive, BoxElement targetBox) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (hive.isQuarantined) {
      debugPrint(
        'Zárlat: Karantén alatti torony alá tilos szöktetőt helyezni!',
      );
      return;
    }
    int targetIndex = hive.boxes.indexWhere(
      (b) =>
          identical(b, targetBox) ||
          (targetBox.dbId != null && b.dbId == targetBox.dbId),
    );
    if (targetIndex == -1) {
      targetIndex = hive.boxes.indexWhere((b) => b.code == targetBox.code);
    }
    if (targetIndex <= 0) return;

    final existingEscapementIdx = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (existingEscapementIdx != -1) {
      if (existingEscapementIdx == targetIndex - 1) return;
      final oldEscapement = hive.boxes.removeAt(existingEscapementIdx);
      if (oldEscapement.dbId != null) {
        _deleteFromSupabase('bodies', 'id=eq.${oldEscapement.dbId}');
      }
      targetIndex = hive.boxes.indexWhere(
        (b) =>
            identical(b, targetBox) ||
            (targetBox.dbId != null && b.dbId == targetBox.dbId),
      );
      if (targetIndex == -1) {
        targetIndex = hive.boxes.indexWhere((b) => b.code == targetBox.code);
      }
      if (targetIndex <= 0) return;
    }

    final DateTime startLocal = DateTime.now();
    final String escapementCode =
        '${hive.id}_ESCAPEMENT_${startLocal.millisecondsSinceEpoch.toString().substring(8)}';

    final escapementBox = BoxElement(
      name: 'Szöktető',
      code: escapementCode,
      type: 'escapement',
      size: targetBox.size.isNotEmpty ? targetBox.size : 'fel_dadant',
      status: 'green',
      isActive: true,
      statusUpdatedAt: startLocal,
      updatedAt: startLocal.toUtc(),
    );

    hive.boxes.insert(targetIndex, escapementBox);
    hive.towerUpdatedAt = startLocal.toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);

    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }

    _syncHiveTowerToSupabase(hive);

    final DateTime dueLocal = computeNextMorningEscapementDueDate(
      startLocal,
      latitude: hive.location.latitude,
      longitude: hive.location.longitude,
    );
    logHistoryEvent(
      hive.id,
      'szoktetes',
      'Méhszöktetés elindítva (${targetBox.name} alatt) – esedékes másnap napkelte + 1 órakor (${formatTimeHm(dueLocal)})',
      metadata: {
        'target_box': targetBox.name,
        'escapement_code': escapementCode,
        'position_index': targetIndex + 1,
        'due_at': dueLocal.toUtc().toIso8601String(),
      },
    );

    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void insertEscapeBoardUnderHoney(HiveData hive, BoxElement honeyBox) {
    insertEscapeBoardUnderBox(hive, honeyBox);
  }

  /// Ha (és kizárólag ha) méztéri fiók került eltávolításra, és a toronyban
  /// már egyetlen méztéri (vagy Demaree) fiók sem maradt, az anyarácsnak nincs
  /// többé szerepe, ezért automatikusan lekerül a kaptárról.
  bool _removeOrphanQueenExcluderIfNoHoneySupers(
    HiveData hive, {
    required bool removedAnyHoneySuper,
  }) {
    if (!removedAnyHoneySuper || !hive.hasQueenExcluder) return false;
    final bool hasRemainingAboveExcluder = hive.boxes.any((b) {
      if (!b.isFrameBox) return false;
      final role = hive.resolveBoxRole(b);
      return role == 'honey' || role == 'demaree' || role == 'wet_cleaning';
    });
    if (hasRemainingAboveExcluder) return false;

    final int before = hive.boxes.length;
    hive.boxes.removeWhere(isQueenExcluderBox);
    if (hive.boxes.length == before) return false;
    if (hive.isDemaree) {
      hive.isDemaree = false;
    }
    return true;
  }

  void removeBoxFromHive(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (box.type == 'bottom') return;
    final bool wasHoneySuper =
        box.isFrameBox &&
        (hive.resolveBoxRole(box) == 'honey' ||
            hive.resolveBoxRole(box) == 'wet_cleaning');
    hive.boxes.removeWhere(
      (b) =>
          identical(b, box) ||
          (box.dbId != null && b.dbId == box.dbId) ||
          (box.code.isNotEmpty && b.code == box.code),
    );
    hive.towerUpdatedAt = DateTime.now().toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.towerUpdatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);
    if (!hive.hasQueenExcluder && hive.isDemaree) {
      hive.isDemaree = false;
    }
    final bool autoRemovedExcluder = _removeOrphanQueenExcluderIfNoHoneySupers(
      hive,
      removedAnyHoneySuper: wasHoneySuper,
    );
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    final bool removedPropolis = isPropolisGridBox(box);
    if (removedPropolis &&
        !hive.hasPropolisGrid &&
        !hive.isQuarantined &&
        !hive.isLocked &&
        !hive.isQueenReplacementActive &&
        !hive.isDemaree) {
      final String curFn = hive.familyFunction.trim().toLowerCase();
      final String curCat = normalizeHiveFamilyFunctionCategory(hive.familyFunction);
      if (curCat == 'propolis' ||
          curFn.contains('propolisz') ||
          curFn.contains('virágpor') ||
          curFn.contains('viragpor') ||
          curFn.contains('pollen')) {
        hive.familyFunction = 'méz';
      }
    }
    final bool removedPollen = box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor') ||
        box.name.toLowerCase().contains('viragpor');
    if (removedPollen) {
      _reconcileInactivePollenFunction(hive);
    }
    hive.applyPositionalBoxRoles();

    if (box.type == 'escapement' ||
        box.name.toLowerCase().contains('szöktet')) {
      scheduledTasks.removeWhere(
        (t) =>
            t.hiveId == hive.id &&
            (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
      );
    }

    if (isFeederBox(box) && !hive.hasFeeder) {
      hive.feedingMode = 'off';
      hive.isAutoPaired = false;
      hive.pairedTankId = null;
      _syrupPump.pairedHiveNames.remove(hive.name);
    }

    if (box.isFrameBox && box.code.isNotEmpty) {
      detachFramesFromBox(
        hiveId: hive.id,
        boxCode: box.code,
        newStatus: 'raktar',
      );
    }

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'torony_csokkentes',
      'Toronyelem eltávolítva: ${box.name}${box.size.isNotEmpty ? " (${box.size})" : ""}'
          '${autoRemovedExcluder ? " – az utolsó méztéri fiók levételével az anyarács is automatikusan lekerült." : "."}',
      metadata: box.toJson(),
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  int finishEscapementAndHarvest(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (hive.isQuarantined) {
      debugPrint(
        'Zárlat: Karantén alatti toronyból tilos mézteret elvenni vagy pergetni!',
      );
      return 0;
    }
    final int escapementIndex = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (escapementIndex == -1) return 0;

    final escapementBox = hive.boxes[escapementIndex];
    final List<BoxElement> remainingBoxes = [];
    final List<BoxElement> removedBoxes = [];

    for (int i = 0; i < escapementIndex; i++) {
      remainingBoxes.add(hive.boxes[i]);
    }
    removedBoxes.add(escapementBox);

    bool removedAnyHoneySuper = false;
    for (int i = escapementIndex + 1; i < hive.boxes.length; i++) {
      final b = hive.boxes[i];
      if (isRoofBox(b)) {
        remainingBoxes.add(b);
      } else {
        if (b.isFrameBox && hive.resolveBoxRole(b) == 'honey') {
          removedAnyHoneySuper = true;
        }
        removedBoxes.add(b);
      }
    }

    if (!remainingBoxes.any((b) => isRoofBox(b))) {
      remainingBoxes.add(
        BoxElement(
          name: 'Tető',
          code: '${hive.id}_ROOF',
          type: 'roof',
          size: 'dadant',
          isActive: false,
        ),
      );
    }

    hive.boxes.clear();
    hive.boxes.addAll(remainingBoxes);
    hive.towerUpdatedAt = DateTime.now().toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);

    if (!hive.hasQueenExcluder && hive.isDemaree) {
      hive.isDemaree = false;
    }
    final bool autoRemovedExcluder = _removeOrphanQueenExcluderIfNoHoneySupers(
      hive,
      removedAnyHoneySuper: removedAnyHoneySuper,
    );
    hive.applyPositionalBoxRoles();

    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
    );

    for (final removed in removedBoxes) {
      if (removed.isFrameBox && removed.code.isNotEmpty) {
        detachFramesFromBox(
          hiveId: hive.id,
          boxCode: removed.code,
          newStatus: 'pergetoben',
        );
      }
    }

    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);

    final int removedSuperCount = removedBoxes.length - 1;

    _postToSupabase('history_logs', {
      'monitor_mac': hive.id,
      'event_type': 'pergetes',
      'description':
          'Szöktetés kész: $removedSuperCount db méztéri fiók és a méhszöktető elvéve a toronyból'
          '${autoRemovedExcluder ? " (az utolsó méztéri fiókkal az anyarács is automatikusan lekerült)" : ""}. '
          'Megmaradt fiókok száma: ${hive.boxes.length}.',
    });

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
    return removedSuperCount;
  }

  bool hasActiveCleaningSuper(HiveData hive) {
    return hive.boxes.any((b) => isCleaningSuperBox(b) && b.isActive);
  }

  /// Eltávolítja a kinyalatott / kitakarított méztéri fiók(oka)t a kaptárról,
  /// száraz raktárba helyezi a kereteit, és ha nem maradt méztéri/Demaree fiók,
  /// az árva anyarácsot is automatikusan leszedi.
  int finishCleaningSupers(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (hive.isQuarantined) {
      debugPrint('Zárlat: Karantén alatti toronyból tilos fiókot elvenni!');
      return 0;
    }
    final List<BoxElement> removedBoxes =
        hive.boxes.where(isCleaningSuperBox).toList();
    if (removedBoxes.isEmpty) return 0;

    hive.boxes.removeWhere(isCleaningSuperBox);
    hive.towerUpdatedAt = DateTime.now().toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);

    final bool autoRemovedExcluder = _removeOrphanQueenExcluderIfNoHoneySupers(
      hive,
      removedAnyHoneySuper: true,
    );
    hive.applyPositionalBoxRoles();

    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('CLEANING_') || t.title.contains('Kinyalatott fiók')),
    );

    for (final removed in removedBoxes) {
      if (removed.isFrameBox && removed.code.isNotEmpty) {
        detachFramesFromBox(
          hiveId: hive.id,
          boxCode: removed.code,
          newStatus: 'raktar',
        );
      }
      if (removed.dbId != null) {
        _deleteFromSupabase('bodies', 'id=eq.${removed.dbId}');
      }
    }

    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'fiok_kinyalatva',
      'Kinyalatott méztéri fiók(ok) leszedve (${removedBoxes.length} db) – száraz raktárkész állapotba helyezve.'
      '${autoRemovedExcluder ? ' Az árva anyarács automatikusan eltávolítva.' : ''}',
      metadata: {
        'removed_count': removedBoxes.length,
        'auto_removed_excluder': autoRemovedExcluder,
      },
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
    return removedBoxes.length;
  }

  String? getPendingTreatmentReason(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    final String proto = (hive.protocol ?? '').trim();
    if (proto.isNotEmpty &&
        proto.toLowerCase() != 'none' &&
        proto.toLowerCase() != 'nincs') {
      return 'Aktív kezelési protokoll van érvényben ($proto)';
    }
    if (hive.boxes.any(
      (b) =>
          canonicalizeHiveElementType(b.type, rawName: b.name) ==
          'treatment_strip',
    )) {
      return 'Kezelőlap hordozó van a kaptárban';
    }
    for (final t in _scheduledTasks) {
      if (t.hiveId == hive.id && !t.isCompleted) {
        return 'Függőben lévő kezelés / teendő: ${t.title}';
      }
    }
    return null;
  }

  bool canAutoSwitchToPollenCollection(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (hive.hasExtraBoxes) return false;
    final bool hasBrood = hive.boxes.any(
      (b) =>
          canonicalizeHiveElementType(b.type, rawName: b.name) == 'brood_box',
    );
    if (!hasBrood) return false;
    if (getPendingTreatmentReason(hive) != null) return false;
    if (hive.isQuarantined || hive.reportedDiseases.isNotEmpty) return false;
    if (hive.isWeakOrSick || hive.isPoorPerformer) return false;
    if (hive.isLocked ||
        hive.isQueenReplacementActive ||
        hive.queenReplacementState != null) {
      return false;
    }
    if (hive.swarmIndex >= 70.0 || hive.status == 'purple') return false;
    return true;
  }

  bool enablePollenTrapWithAutoSwitch(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    final bool needsFunctionSwitch =
        normalizeHiveFamilyFunctionCategory(hive.familyFunction) != 'pollen';
    final String prevLabel = getHiveFamilyFunctionLabel(hive.familyFunction);

    if (needsFunctionSwitch) {
      hive.familyFunction = 'pollen';
      if (!hive.hasFeeder) {
        hive.feedingMode = 'off';
      }
    }

    toggleBoxActiveState(hive, box, true);

    if (needsFunctionSwitch) {
      updateHive(
        hive,
        historyEventType: 'funkcio_valtozas',
        historyDescription:
            'Család feladata automatikusan Virágporgyűjtésre állítva a pollengyűjtő bekapcsolásakor (korábbi: $prevLabel).',
      );
    }

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    return needsFunctionSwitch;
  }

  void toggleBoxActiveState(
    HiveData targetHive,
    BoxElement box,
    bool newValue,
  ) {
    final HiveData hive = _canonicalHive(targetHive);
    final DateTime nowLocal = DateTime.now();
    final DateTime nowUtc = nowLocal.toUtc();
    hive.updatedAt = nowUtc;
    hive.towerUpdatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _userTowerAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _towerDirtyHives.add(hive.id);
    box.isActive = newValue;
    box.statusUpdatedAt = newValue ? nowLocal : null;
    box.updatedAt = nowUtc;
    final bool isPollenToggle = box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor') ||
        box.name.toLowerCase().contains('viragpor');

    for (final b in hive.boxes) {
      final bool isPollenBoxMatch = isPollenToggle &&
          (b.type == 'pollen_trap' ||
              b.name.toLowerCase().contains('pollen') ||
              b.name.toLowerCase().contains('virágpor') ||
              b.name.toLowerCase().contains('viragpor'));
      if (identical(b, box) ||
          (box.dbId != null && b.dbId == box.dbId) ||
          (box.code.isNotEmpty && b.code == box.code) ||
          b.type == box.type ||
          isPollenBoxMatch) {
        b.isActive = newValue;
        b.statusUpdatedAt = box.statusUpdatedAt;
        b.updatedAt = box.updatedAt;
        if (!isPollenToggle) break;
      }
    }

    final String eventDesc = box.type == 'bottom'
        ? (newValue
              ? 'Aljdeszka betolva (3 napos varroa kontroll indítva)'
              : 'Aljdeszka kihúzva')
        : (newValue ? 'Pollengyűjtő bekapcsolva' : 'Pollengyűjtő kikapcsolva');

    final Map<String, dynamic> patchPayload = {
      'is_active': newValue,
      'status_updated_at': newValue ? nowLocal.toUtc().toIso8601String() : null,
      'updated_at': box.updatedAt.toIso8601String(),
    };

    bool switchedToHoney = false;
    if (isPollenToggle && !newValue) {
      switchedToHoney = _reconcileInactivePollenFunction(hive);
    }

    if (box.dbId != null) {
      _patchToSupabase('bodies', 'id=eq.${box.dbId}', patchPayload);
    } else {
      _syncHiveTowerToSupabase(hive);
    }
    if (switchedToHoney) {
      _syncHiveStateToSupabase(hive);
    }

    logHistoryEvent(
      hive.id,
      box.type == 'bottom' ? 'atkaellenőrzés' : 'pollengyűjtő',
      eventDesc,
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void logHistoryEvent(
    String monitorMac,
    String eventType,
    String description, {
    Map<String, dynamic>? metadata,
  }) {
    _postToSupabase('history_logs', {
      'monitor_mac': monitorMac,
      'event_type': eventType,
      'description': description,
      'metadata': ?metadata,
    });
  }

  void logTreatmentIntervention({
    required HiveData hive,
    required String category,
    required String treatmentName,
    String? details,
    String? newProtocol,
  }) {
    if (hive.isQuarantined) return;
    if (newProtocol != null && newProtocol.isNotEmpty) {
      hive.protocol = newProtocol;
    }
    final String desc = details ?? 'Kezelés elvégezve: $treatmentName';

    _postToSupabase('treatments', {
      'monitor_mac': hive.id,
      'treatment_type': treatmentName,
      'scheduled_date': DateTime.now().toIso8601String().split('T').first,
      'is_completed': true,
      'notes': desc,
    });

    logHistoryEvent(hive.id, category, desc);
    updateHive(hive);
  }

  HiveData? getHiveById(String id) {
    final String clean = id.trim();
    for (final h in _hives) {
      if (h.id == clean) return h;
    }
    return null;
  }

  HiveData resolveLiveHive(HiveData fallback) {
    final HiveData? canonical = getHiveById(fallback.id);
    if (canonical == null) return fallback;
    if (!identical(canonical, fallback)) {
      _copyHiveMutableState(canonical, fallback);
    }
    return canonical;
  }

  void notifyHiveChanged([HiveData? hive]) {
    if (hive != null) {
      final HiveData canonical = _canonicalHive(hive);
      if (!identical(canonical, hive)) {
        _copyHiveMutableState(hive, canonical);
      }
      sortHiveBoxes(canonical.boxes);
      _recomputeApiaryRekorders();
      if (!identical(canonical, hive)) {
        _copyHiveMutableState(canonical, hive);
      }
    }
    notifyListeners();
  }

  HiveData _canonicalHive(HiveData candidate) {
    final int idx = _hives.indexWhere((h) => h.id == candidate.id);
    if (idx >= 0) return _hives[idx];
    return candidate;
  }

  void _copyHiveMutableState(HiveData from, HiveData to) {
    if (identical(from, to)) return;
    to.name = from.name;
    to.location = from.location;
    to.entranceHeading = from.entranceHeading;
    to.status = from.status;
    to.familyFunction = from.familyFunction;
    to.protocol = from.protocol;
    to.isDemaree = from.isDemaree;
    to.temp = from.temp;
    to.humidity = from.humidity;
    to.extTemp = from.extTemp;
    to.extHumidity = from.extHumidity;
    to.weight = from.weight;
    to.batteryVoltage = from.batteryVoltage;
    to.zcr = from.zcr;
    to.syrupLiters = from.syrupLiters;
    to.swarmIndex = from.swarmIndex;
    to.dailyVarroaDrop = from.dailyVarroaDrop;
    to.feedingMode = from.feedingMode;
    to.feedingMaxLiters = from.feedingMaxLiters;
    to.feedingIntervalHours = from.feedingIntervalHours;
    to.feedingIntervalDays = from.feedingIntervalDays;
    to.feedingStopBeforeSunsetMinutes = from.feedingStopBeforeSunsetMinutes;
    to.feedingPortionLiters = from.feedingPortionLiters;
    to.feedingFromDate = from.feedingFromDate;
    to.feedingUntilDate = from.feedingUntilDate;
    to.antiRobbing = from.antiRobbing;
    to.feederLevelPercent = from.feederLevelPercent;
    to.feederCalibEmptyMm = from.feederCalibEmptyMm;
    to.feederCalibFullMm = from.feederCalibFullMm;
    to.feederRawDistanceMm = from.feederRawDistanceMm;
    to.pairedTankId = from.pairedTankId;
    to.isAutoPaired = from.isAutoPaired;
    to.isQueuedForRefill = from.isQueuedForRefill;
    to.sztojRemainingSeconds = from.sztojRemainingSeconds;
    to.feederStatusMessage = from.feederStatusMessage;
    to.queen = from.queen;
    to.queenReplacementState = from.queenReplacementState;
    to.queenIntroducedAt = from.queenIntroducedAt;
    to.lockedUntil = from.lockedUntil;
    to.lockReason = from.lockReason;
    to.isAcousticSentinelActive = from.isAcousticSentinelActive;
    to.acousticSampleIntervalMinutes = from.acousticSampleIntervalMinutes;
    to.lastStrengthenedAt = from.lastStrengthenedAt;
    to.strengtheningCount = from.strengtheningCount;
    to.weightAtStrengthening = from.weightAtStrengthening;
    to.hasRelapsedAfterStrengthening = from.hasRelapsedAfterStrengthening;
    to.relapseReason = from.relapseReason;
    to.isApiaryRekorder = from.isApiaryRekorder;
    to.reportedDiseases = List<String>.from(from.reportedDiseases);
    to.evaluation = from.evaluation;
    to.boxes = List<BoxElement>.from(from.boxes);
    to.serverConnection = from.serverConnection;
    to.updatedAt = from.updatedAt;
    to.towerUpdatedAt = from.towerUpdatedAt;
  }

  void updateHive(
    HiveData hive, {
    String? historyEventType,
    String? historyDescription,
    bool skipRelapseCheck = false,
  }) {
    hive.name = sanitizeHiveDisplayName(hive.name);
    final DateTime nowUtc = DateTime.now().toUtc();
    hive.updatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    final HiveData canonical = _canonicalHive(hive);
    if (!identical(canonical, hive)) {
      _copyHiveMutableState(hive, canonical);
    }
    if (!skipRelapseCheck) {
      evaluateColonyRelapses(onlyHive: canonical, notify: false);
    } else {
      _recomputeApiaryRekorders();
    }
    if (!identical(canonical, hive)) {
      _copyHiveMutableState(canonical, hive);
    }
    if (canonical.queen != null && canonical.queen!.id.isNotEmpty) {
      _syncQueenToSupabase(canonical.queen!);
    }
    final payload = _buildMonitorPayload(canonical);
    _syncHiveStateToSupabase(canonical);
    if (historyEventType != null &&
        historyDescription != null &&
        historyDescription.isNotEmpty) {
      logHistoryEvent(
        canonical.id,
        historyEventType,
        historyDescription,
        metadata: payload,
      );
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void _recomputeApiaryRekorders() {
    for (final h in _hives) {
      h.isApiaryRekorder = false;
    }
    final activeHives = _hives.where((h) => !h.isQuarantined).toList();
    if (activeHives.length < 2) return;

    double avgWeight = 0.0;
    int weightCount = 0;
    for (final h in activeHives) {
      if (h.weight > 0) {
        avgWeight += h.comparableNestWeight;
        weightCount++;
      }
    }
    if (weightCount > 0) {
      avgWeight /= weightCount;
    }

    final candidates = activeHives.where((h) {
      if (!h.isRekorderEligible) return false;
      if (avgWeight > 0 && h.comparableNestWeight < avgWeight * 1.05) {
        return false;
      }
      return true;
    }).toList();

    if (candidates.isEmpty) return;

    candidates.sort((a, b) {
      final scoreA = (a.positiveEvaluationCount * 3.0) + a.comparableNestWeight;
      final scoreB = (b.positiveEvaluationCount * 3.0) + b.comparableNestWeight;
      return scoreB.compareTo(scoreA);
    });

    final int maxRekorders = math.max(1, (activeHives.length * 0.20).floor());
    for (int i = 0; i < candidates.length && i < maxRekorders; i++) {
      candidates[i].isApiaryRekorder = true;
    }
  }

  void evaluateColonyRelapses({HiveData? onlyHive, bool notify = false}) {
    _recomputeApiaryRekorders();
    if (notify) notifyListeners();
  }

  void activateHansProtocol(HiveData hive) {
    final DateTime nowUtc = DateTime.now().toUtc();
    if (!hive.reportedDiseases.contains('nyulos')) {
      hive.reportedDiseases.add('nyulos');
    }
    hive.protocol = 'hans';
    hive.familyFunction = 'Hans';
    hive.status = 'flashing_red';
    hive.feedingMode = 'off';
    hive.isQueuedForRefill = false;
    hive.isAutoPaired = false;
    _syrupPump.pairedHiveNames.remove(hive.name);

    for (final b in hive.boxes) {
      b.status = 'flashing_red';
      b.isQuarantined = true;
      b.updatedAt = nowUtc;
      if (b.type == 'pollen_trap' || b.type == 'bottom') {
        b.isActive = false;
      }
      if (b.dbId != null) {
        _patchToSupabase('bodies', 'id=eq.${b.dbId}', {
          'status': 'flashing_red',
          'is_quarantined': true,
          'is_active': b.isActive,
          'updated_at': nowUtc.toIso8601String(),
        });
      }
    }
    hive.towerUpdatedAt = nowUtc;
    hive.updatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _userTowerAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _towerDirtyHives.add(hive.id);

    _scheduledTasks.removeWhere((t) => t.hiveId == hive.id && !t.isCompleted);
    final hansTask = ScheduledTask(
      id: 'HANS_${hive.id}',
      hiveId: hive.id,
      category: 'hans_protocol',
      title: '🔥 HANS-PROTOKOLL: Teljes torony zárlat & megsemmisítés',
      description:
          'Nyúlós költésrothadás! A kaptár teljes tornya (minden fiók, aljdeszka, etető, tető, keret és mézkészlet) hatósági zárlat alatt áll. Azonnali kénlapos megsemmisítés szükséges — semmi nem kerülhet át máshova!',
      scheduledDate: DateTime.now(),
    );
    _scheduledTasks.insert(0, hansTask);

    _postToSupabase('treatments', {
      'monitor_mac': hive.id,
      'category': hansTask.category,
      'treatment_type': hansTask.title,
      'scheduled_date': hansTask.scheduledDate
          .toIso8601String()
          .split('T')
          .first,
      'is_completed': false,
      'notes': hansTask.description,
    }).then((inserted) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null && hansTask.dbId == null) {
        hansTask.dbId = newId;
        saveHivesBoxesLocally();
      }
    });

    logHistoryEvent(
      hive.id,
      'hans_protokoll',
      'HANS-PROTOKOLL AKTIVÁLVA (Nyúlós költésrothadás): a teljes kaptártorony (${hive.boxes.length} elem) zárlat és megsemmisítés alá vonva!',
      metadata: _buildMonitorPayload(hive),
    );

    sendNtfyNotification(
      'NYÚLÓS KÖLTÉSROTHADÁS! ${hive.name} (${hive.id}) teljes tornya HANS-PROTOKOLL és zárlat alá került! Etetés leállítva, semmilyen elem nem vihető át máshova!',
      title: '🔥 HANS-PROTOKOLL: ${hive.name}',
      priority: 5,
      tags: 'rotating_light,fire,biohazard',
    );

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    saveHivesBoxesLocally(immediate: true);
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  bool toggleHiveDisease(HiveData hive, String diseaseId) {
    if (diseaseId == 'nyulos') {
      if (!hive.isQuarantined && !hive.reportedDiseases.contains('nyulos')) {
        activateHansProtocol(hive);
        return true;
      }
      return true;
    }

    final String label = kHiveDiseaseLabels[diseaseId] ?? diseaseId;
    final bool isAdding = !hive.reportedDiseases.contains(diseaseId);

    if (isAdding) {
      hive.reportedDiseases.add(diseaseId);
    } else {
      hive.reportedDiseases.remove(diseaseId);
    }

    _postToSupabase('history_logs', {
      'monitor_mac': hive.id,
      'event_type': 'betegseg_jelentes',
      'description': isAdding
          ? 'Betegség lejelentve: $label'
          : 'Betegség jelölés visszavonva: $label',
    });

    updateHive(hive);
    return isAdding;
  }

  bool strengthenColony({
    required HiveData targetHive,
    required bool withBroodFrames,
    required int broodFrameCount,
    required bool withNurseBees,
    int nurseBeeFrameCount = 1,
    HiveData? donorHive,
  }) {
    final HiveData hive = _canonicalHive(targetHive);
    final HiveData? donor = donorHive != null
        ? _canonicalHive(donorHive)
        : null;
    if (hive.isQuarantined) return false;
    if (donor != null && donor.isQuarantined) return false;

    final int effectiveNurseFrames = nurseBeeFrameCount > 0
        ? nurseBeeFrameCount
        : 1;
    final List<String> parts = [];
    if (withBroodFrames && broodFrameCount > 0) {
      parts.add('$broodFrameCount db fedett fias kerettel');
    }
    if (withNurseBees) {
      parts.add('$effectiveNurseFrames keretnyi dajkaméhhel');
    }
    if (parts.isEmpty) return false;

    final String methodDesc = parts.join(' és ');
    final String donorDesc = donor != null ? ' (Donor: ${donor.name})' : '';
    final bool wasWeak = hive.isWeakOrSick || hive.isPoorPerformer;

    if (!hive.isQueenReplacementActive) {
      hive.status = 'green';
    }
    hive.name = sanitizeHiveDisplayName(hive.name);

    final String fnLower = hive.familyFunction.toLowerCase();
    if (fnLower.contains('selejt') ||
        fnLower.contains('gyenge') ||
        fnLower.contains('beteg') ||
        fnLower.contains('felszámol') ||
        fnLower.contains('felszamol') ||
        fnLower.contains('mentés') ||
        fnLower.contains('mentes') ||
        fnLower.contains('szezon végén') ||
        fnLower.contains('szezon vegen') ||
        fnLower.contains('bővülő') ||
        fnLower.contains('bovulo')) {
      hive.familyFunction = 'tartalék';
    }

    final ev = hive.evaluation;
    if (HiveData.containsWeakKeyword(ev.notes)) {
      ev.notes = 'Népesség felerősítve ($methodDesc)';
    }
    if (ev.reproduction.contains('-')) ev.reproduction = '0';
    if (ev.building.contains('-')) ev.building = '0';
    if (ev.gathering.contains('-')) ev.gathering = '0';
    if (ev.winterSurvival.contains('-')) ev.winterSurvival = '0';
    if (ev.pollenCollection.contains('-')) ev.pollenCollection = '0';
    if (ev.hygiene.contains('-')) ev.hygiene = '0';
    if (ev.diseaseResistance.contains('-')) ev.diseaseResistance = '0';
    if (ev.miteResistance.contains('-')) ev.miteResistance = '0';
    if (ev.temperament.contains('-')) ev.temperament = '0';

    final double addedKg =
        (withBroodFrames ? broodFrameCount * 2.5 : 0.0) +
        (withNurseBees ? effectiveNurseFrames * 0.35 : 0.0);

    double peerAvgComparableWeight = 0.0;
    int peerCount = 0;
    for (final p in _hives) {
      if (p.id != hive.id && !p.isQuarantined && p.weight > 0) {
        peerAvgComparableWeight += p.comparableNestWeight;
        peerCount++;
      }
    }
    if (peerCount > 0) {
      peerAvgComparableWeight /= peerCount;
    }
    final double minTargetWeight = math.max(
      31.0,
      peerAvgComparableWeight > 0 ? peerAvgComparableWeight * 0.88 : 31.0,
    );

    if (hive.weight <= 0) {
      hive.weight = 28.5 + addedKg;
    } else {
      hive.weight += addedKg;
    }
    if (hive.weight < minTargetWeight) {
      hive.weight = double.parse(minTargetWeight.toStringAsFixed(1));
    }

    if (hive.temp <= 0 || hive.temp < 33.5 || hive.temp > 36.0) {
      hive.temp = 34.5;
    }
    if (hive.humidity <= 0) {
      hive.humidity = 58.0;
    }
    if (hive.zcr <= 0 ||
        hive.zcr < 3000.0 ||
        (!hive.isLocked && hive.zcr > 4200.0)) {
      hive.zcr = 3650.0;
    }
    if (hive.batteryVoltage <= 0 || hive.batteryVoltage < 3.8) {
      hive.batteryVoltage = 4.10;
    }
    if (hive.signalStatus != 'green') {
      hive.serverConnection = _isOnline ? 'Supabase OK' : 'Helyi mentés';
    }

    final DateTime nowUtc = DateTime.now().toUtc();
    for (final b in hive.boxes) {
      if (!b.isQuarantined &&
          (b.status == 'yellow' ||
              b.status == 'orange' ||
              b.status == 'red' ||
              b.status == 'flashing_red')) {
        b.status = 'green';
        b.updatedAt = nowUtc;
        if (b.dbId != null) {
          _patchToSupabase('bodies', 'id=eq.${b.dbId}', {
            'status': 'green',
            'is_quarantined': false,
            'updated_at': nowUtc.toIso8601String(),
          });
        } else {
          _patchToSupabase(
            'bodies',
            'monitor_mac=eq.${hive.id}&body_function=eq.${b.type}',
            {
              'status': 'green',
              'is_quarantined': false,
              'updated_at': nowUtc.toIso8601String(),
            },
          );
        }
      }
    }

    hive.lastStrengthenedAt = DateTime.now();
    hive.strengtheningCount += 1;
    hive.weightAtStrengthening = hive.weight;
    hive.hasRelapsedAfterStrengthening = false;
    hive.relapseReason = null;

    final String statusNote = hive.worstStatus == 'green'
        ? (wasWeak
              ? ' Státusz visszaállítva normál (Zöld) állapotra (Rekorder státusz zárolva).'
              : ' (Frissen erősített család: Rekorder státusz zárolva).')
        : ' (Népesség erősítve, további nyitott állapot: ${hive.specificHealthDescription}).';

    _postToSupabase('treatments', {
      'monitor_mac': hive.id,
      'treatment_type': 'Népesség felerősítése ($methodDesc)',
      'scheduled_date': DateTime.now().toIso8601String().split('T').first,
      'is_completed': true,
      'notes': 'Beadva: $methodDesc$donorDesc.$statusNote',
    });

    if (donor != null) {
      logHistoryEvent(
        donor.id,
        'donor_megcsapolas',
        'Megcsapolva (${hive.name} felerősítéséhez): $methodDesc átadva.',
      );
    }

    updateHive(
      hive,
      historyEventType: 'felerosites',
      historyDescription:
          'Népesség felerősítve (${hive.strengtheningCount}. alkalommal): $methodDesc$donorDesc.$statusNote',
      skipRelapseCheck: true,
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    return true;
  }

  void updateHiveFeedingSettings(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    final nowUtc = DateTime.now().toUtc();
    hive.updatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'etetes_beallitas',
      'Etető beállítás módosítva: mód=${hive.feedingMode}, adag=${hive.feedingPortionLiters}L, max=${hive.feedingMaxLiters}L, szint=${hive.feederLevelPercent.toInt()}%.',
      metadata: {
        'feeding_mode': hive.feedingMode,
        'feeding_max_liters': hive.feedingMaxLiters,
        'feeding_interval_hours': hive.feedingIntervalHours,
        'feeding_stop_sunset_min': hive.feedingStopBeforeSunsetMinutes,
        'feeding_portion_liters': hive.feedingPortionLiters,
        'feeding_from_date': hive.feedingFromDate?.toUtc().toIso8601String(),
        'feeding_until_date': hive.feedingUntilDate?.toUtc().toIso8601String(),
        'anti_robbing': hive.antiRobbing,
        'feeder_level_percent': hive.feederLevelPercent,
        'feeder_calib_empty_mm': hive.feederCalibEmptyMm,
        'feeder_calib_full_mm': hive.feederCalibFullMm,
      },
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  Future<void> requestSyrupRefillForHive(
    HiveData hive,
    double liters, {
    bool simulateTimeout = false,
  }) async {
    if (!_syrupPump.isEnabled) {
      hive.feederStatusMessage = 'A központi sziruptartály ki van kapcsolva!';
      notifyListeners();
      return;
    }
    if (_syrupPump.isPumpInterlocked || _syrupPump.status == 'blinking_red') {
      hive.feederStatus = 'blinking_red';
      hive.feederStatusMessage =
          'Szivattyú LETILTVA (Villogó Piros): Vészleállítás aktív!';
      notifyListeners();
      return;
    }

    final busyHive = _hives.firstWhere(
      (h) => h.id != hive.id && h.isQueuedForRefill,
      orElse: () => HiveData(
        id: '',
        name: '',
        location: const LatLng(0, 0),
        status: 'green',
        temp: 0,
        humidity: 0,
        extTemp: 0,
        extHumidity: 0,
        weight: 0,
        batteryVoltage: 0,
        zcr: 0,
        boxes: [],
        serverConnection: '',
      ),
    );

    if (busyHive.id.isNotEmpty) {
      hive.feederStatus = 'orange';
      hive.isQueuedForRefill = false;
      hive.sztojRemainingSeconds = 300;
      hive.feederStatusMessage =
          'SZTOJ: Várakozás másik adagoló (${busyHive.name}) feltöltésére (5 perc)';
      notifyListeners();
      return;
    }

    hive.isQueuedForRefill = true;
    hive.feederStatus = 'orange';
    hive.feederStatusMessage =
        'Utántöltés folyamatban: ${liters.toStringAsFixed(1)}L -> ${_syrupPump.name}';
    _syrupPump.status = 'orange';
    _syrupPump.lastOperationStatus =
        'Adagolás: ${hive.name} (${liters.toStringAsFixed(1)}L)';
    notifyListeners();

    if (simulateTimeout) {
      await Future.delayed(const Duration(seconds: 2));
      triggerSyrupEmergencyTimeout(
        hive,
        _syrupPump,
        'Szintemelkedési timeout: nem emelkedik a szirup (csőtörés / dugulás / üres tartály)',
      );
      return;
    }

    await Future.delayed(const Duration(milliseconds: 1500));
    hive.isQueuedForRefill = false;
    hive.pairedTankId = _syrupPump.name;
    hive.isAutoPaired = true;
    if (!_syrupPump.pairedHiveNames.contains(hive.name)) {
      _syrupPump.pairedHiveNames.add(hive.name);
    }

    hive.feederLevelPercent = (hive.feederLevelPercent + (liters * 18.0)).clamp(
      0.0,
      100.0,
    );
    hive.syrupLiters += liters;
    _syrupPump.totalPumpedLiters += liters;

    if (hive.feederLevelPercent >= 50.0) {
      hive.feederStatus = 'green';
    } else if (hive.feederLevelPercent >= 20.0) {
      hive.feederStatus = 'yellow';
    } else {
      hive.feederStatus = 'orange';
    }
    hive.feederStatusMessage =
        'Auto-párosítva: ${_syrupPump.name} | Utántöltve: +${liters.toStringAsFixed(1)}L';

    _syrupPump.status = 'green';
    _syrupPump.lastOperationStatus =
        'Cél: ${hive.name} | ${liters.toStringAsFixed(1)}L (OK)';

    if (_syrupAutoPairingDiscoveryActive == true) {
      finalizeSyrupPumpPairing(_syrupPump.id);
    }

    hive.updatedAt = DateTime.now().toUtc();
    _patchToSupabase(
      'monitors',
      'mac_address=eq.${hive.id}',
      _buildMonitorPayload(hive),
    );
    _syncPumpAndDevicesToSupabase();

    logHistoryEvent(
      hive.id,
      'etetes',
      'Szirup etetés: +${liters.toStringAsFixed(1)} L beadagolva (${_syrupPump.name}). Összesen: ${hive.syrupLiters.toStringAsFixed(1)} L.',
      metadata: {
        'liters': liters,
        'total_syrup_liters': hive.syrupLiters,
        'feeder_level_percent': hive.feederLevelPercent,
        'pump_id': _syrupPump.id,
      },
    );
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void triggerSyrupEmergencyTimeout(
    HiveData hive,
    SyrupPumpData pump,
    String reason,
  ) {
    hive.isQueuedForRefill = false;
    hive.feederStatus = 'blinking_red';
    hive.feederStatusMessage = 'VÉSZLEÁLLÍTÁS: $reason';

    pump.status = 'blinking_red';
    pump.isPumpInterlocked = true;
    pump.emergencyStopReason = reason;
    pump.lastOperationStatus =
        'VÉSZLEÁLLÍTÁS: Szivattyú letiltva (Villogó Piros)!';

    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      hive.id,
      'szirup_veszleallitas',
      'Szirup vészleállítás (${pump.name}): $reason',
    );
    saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();

    sendNtfyNotification(
      'VÉSZLEÁLLÍTÁS! ${hive.name} kaptárnál a szivattyú (${pump.name}) bekapcsolt, de a szirup szintje hosszabb ideig NEM emelkedett (Timeout)! A szivattyú azonnal leállítva és VILLOGÓ PIROS retesszel letiltva.',
      title: '🚨 SZIRUP VÉSZLEÁLLÍTÁS: ${hive.name}',
      priority: 5,
      tags: 'rotating_light,skull,warning',
    );
  }

  void resetPumpEmergencyInterlock(SyrupPumpData pump) {
    pump.isPumpInterlocked = false;
    pump.status = 'green';
    pump.emergencyStopReason = null;
    pump.lastOperationStatus = 'Készenlétben (Retesz feloldva)';

    for (var h in _hives) {
      if (h.feederStatus == 'blinking_red') {
        h.feederStatus = h.feederLevelPercent >= 50.0 ? 'green' : 'yellow';
        h.feederStatusMessage = 'Retesz feloldva, normál üzem visszaállítva.';
      }
    }

    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      pump.id,
      'szirup_retesz_feloldva',
      'Szirup szivattyú (${pump.name}) vészretesz feloldva a gazda által.',
    );
    saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  void pumpSyrup(SyrupPumpData pump, double liters, String targetHiveName) {
    if (pump.isPumpInterlocked || pump.status == 'blinking_red') {
      pump.lastOperationStatus = 'SZIVATTYÚ TILTVA (VILLOGÓ PIROS)!';
      notifyListeners();
      return;
    }

    final targetHive = _hives.firstWhere(
      (h) => h.name == targetHiveName,
      orElse: () => _hives.first,
    );

    requestSyrupRefillForHive(targetHive, liters);
  }

  void updateSyrupTankLevel(double levelPercent) {
    _syrupPump.tankLevelPercent = levelPercent.clamp(0.0, 100.0);
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _syrupPump.id,
      'sziruptartaly_szint',
      'Központi sziruptartály (${_syrupPump.name}) szint frissítve: ${_syrupPump.tankLevelPercent.toStringAsFixed(0)}%.',
    );
    saveHivesBoxesLocally();
    notifyListeners();
  }

  List<SyrupPumpData>? _additionalSyrupPumps;
  bool? _syrupAutoPairingDiscoveryActive;

  List<SyrupPumpData> get allSyrupPumps => <SyrupPumpData>[
    _syrupPump,
    ...?_additionalSyrupPumps,
  ];

  bool get anySyrupPumpEnabled => allSyrupPumps.any((p) => p.isEnabled);

  bool get isSyrupAutoPairingDiscoveryActive =>
      _syrupAutoPairingDiscoveryActive ?? false;

  /// Bekapcsolja a telephely összes szirupadagolóját az automatikus párosításhoz.
  /// Miután egy kaptár visszaigazolja (szintemelkedés alapján), hogy melyik adagolóra
  /// van rákötve, a [finalizeSyrupPumpPairing] automatikusan kikapcsolja a többit.
  void enableAllSyrupPumpsForAutoPairing() {
    _syrupAutoPairingDiscoveryActive = true;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    int turnedOnCount = 0;

    for (final pump in allSyrupPumps) {
      if (!pump.isEnabled) {
        pump.isEnabled = true;
        turnedOnCount++;
      }
      if (!pump.isPumpInterlocked) {
        pump.status = 'green';
        pump.lastOperationStatus = 'Auto-párosítás aktív (kaptár keresése)...';
      }
      _patchToSupabase('syrup_pumps', 'id=eq.${pump.id}', {
        'name': pump.name,
        'status': pump.status,
        'updated_at': nowIso,
      });
    }

    logHistoryEvent(
      _syrupPump.id,
      'szirup_auto_parositas_start',
      'Automata etetéshez $turnedOnCount db szirupadagoló bekapcsolva (összesen ${allSyrupPumps.length} db aktív). A sikeres párosítás után a nem használtak automatikusan kikapcsolnak.',
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// A rákötött szirupadagoló azonosítása után csak a [matchedPumpId] marad bekapcsolva,
  /// az összes többi telephelyi adagoló automatikusan kikapcsol.
  void finalizeSyrupPumpPairing(String matchedPumpId) {
    final bool wasDiscovering = _syrupAutoPairingDiscoveryActive == true;
    _syrupAutoPairingDiscoveryActive = false;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    int turnedOffCount = 0;

    for (final pump in allSyrupPumps) {
      if (pump.id == matchedPumpId) {
        if (!pump.isEnabled) pump.isEnabled = true;
        continue;
      }
      if (wasDiscovering && pump.isEnabled) {
        pump.isEnabled = false;
        pump.status = 'off';
        pump.lastOperationStatus = 'Kikapcsolva (nem ehhez a kaptárhoz kötve)';
        turnedOffCount++;
        _patchToSupabase('syrup_pumps', 'id=eq.${pump.id}', {
          'name': pump.name,
          'status': 'off',
          'updated_at': nowIso,
        });
      }
    }

    if (turnedOffCount > 0) {
      logHistoryEvent(
        matchedPumpId,
        'szirup_auto_parositas_kesz',
        'Párosítás kész ($matchedPumpId): a többi ($turnedOffCount db) szirupadagoló automatikusan kikapcsolva.',
      );
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
  }

  void setSyrupPumpEnabled(bool enabled) {
    _syrupPump.isEnabled = enabled;
    if (enabled) {
      if (_syrupPump.isPumpInterlocked) {
        _syrupPump.status = 'blinking_red';
      } else {
        _syrupPump.status = 'green';
        _syrupPump.lastOperationStatus = 'Készenlétben (Zöld: OK)';
      }
    } else {
      _syrupPump.status = 'off';
      _syrupPump.lastOperationStatus = 'Kikapcsolva';
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _syrupPump.id,
      enabled ? 'sziruptartaly_be' : 'sziruptartaly_ki',
      enabled
          ? 'Központi sziruptartály (${_syrupPump.name}) bekapcsolva.'
          : 'Központi sziruptartály (${_syrupPump.name}) kikapcsolva.',
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void setSyrupPumpEmergency(bool isEmergency, {String? reason}) {
    _syrupPump.isPumpInterlocked = isEmergency;
    if (isEmergency) {
      _syrupPump.status = 'blinking_red';
      _syrupPump.emergencyStopReason =
          reason ?? 'Vészleállítás: szivattyú reteszelve és tiltva!';
    } else {
      _syrupPump.status = 'green';
      _syrupPump.emergencyStopReason = null;
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _syrupPump.id,
      isEmergency ? 'szirup_veszleallitas' : 'szirup_retesz_feloldva',
      isEmergency
          ? 'Szirupszivattyú vészretesz aktiválva: ${_syrupPump.emergencyStopReason}'
          : 'Szirupszivattyú retesz feloldva.',
    );
    saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  void updateWatererLevel(double levelPercent) {
    _waterer.waterLevel = levelPercent.clamp(0.0, 100.0);
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _waterer.id,
      'itato_szint',
      'Itató (${_waterer.name}) vízszint frissítve: ${_waterer.waterLevel.toStringAsFixed(0)}%.',
    );
    if (_waterer.waterLevel <= 5.0) {
      sendNtfyNotification(
        'Az itató (${_waterer.name}) vízszintje 5% alá esett! Utántöltés szükséges!',
        title: '⚠️ Kiszáradt vízadagoló!',
        priority: 4,
        tags: 'warning,droplet',
      );
    }
    saveHivesBoxesLocally();
    notifyListeners();
  }

  double _computeTankPercentFromDistance({
    required double rawMm,
    required double emptyMm,
    required double fullMm,
  }) {
    final double span = emptyMm - fullMm;
    if (span <= 1.0) return 0.0;
    return (((emptyMm - rawMm) / span) * 100.0).clamp(0.0, 100.0);
  }

  void updateSyrupTankCalibration({
    required double emptyMm,
    required double fullMm,
    double? capacityLiters,
    double? measuredRawMm,
  }) {
    if (emptyMm <= fullMm + 5.0) return;
    _syrupTankCalibEmptyMm = emptyMm;
    _syrupTankCalibFullMm = fullMm;
    if (capacityLiters != null && capacityLiters > 0) {
      _syrupTankCapacityLiters = capacityLiters;
    }
    if (measuredRawMm != null && measuredRawMm >= 0) {
      _syrupTankRawDistanceMm = measuredRawMm;
      _syrupPump.tankLevelPercent = _computeTankPercentFromDistance(
        rawMm: measuredRawMm,
        emptyMm: emptyMm,
        fullMm: fullMm,
      );
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _syrupPump.id,
      'sziruptartaly_kalibracio',
      'Sziruptartály kalibrálva: üres=${emptyMm.toStringAsFixed(0)} mm, teli=${fullMm.toStringAsFixed(0)} mm, űrtartalom=${_syrupTankCapacityLiters.toStringAsFixed(0)} L (szint: ${_syrupPump.tankLevelPercent.toStringAsFixed(0)}%).',
      metadata: {
        'calib_empty_mm': emptyMm,
        'calib_full_mm': fullMm,
        'capacity_liters': _syrupTankCapacityLiters,
        'raw_distance_mm': _syrupTankRawDistanceMm,
        'tank_level_percent': _syrupPump.tankLevelPercent,
      },
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void updateWatererCalibration({
    required double emptyMm,
    required double fullMm,
    double? capacityLiters,
    double? measuredRawMm,
  }) {
    if (emptyMm <= fullMm + 5.0) return;
    _watererCalibEmptyMm = emptyMm;
    _watererCalibFullMm = fullMm;
    if (capacityLiters != null && capacityLiters > 0) {
      _watererCapacityLiters = capacityLiters;
    }
    if (measuredRawMm != null && measuredRawMm >= 0) {
      _watererRawDistanceMm = measuredRawMm;
      _waterer.waterLevel = _computeTankPercentFromDistance(
        rawMm: measuredRawMm,
        emptyMm: emptyMm,
        fullMm: fullMm,
      );
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _waterer.id,
      'viztartaly_kalibracio',
      'Víztartály / itató kalibrálva: üres=${emptyMm.toStringAsFixed(0)} mm, teli=${fullMm.toStringAsFixed(0)} mm, űrtartalom=${_watererCapacityLiters.toStringAsFixed(0)} L (szint: ${_waterer.waterLevel.toStringAsFixed(0)}%).',
      metadata: {
        'calib_empty_mm': emptyMm,
        'calib_full_mm': fullMm,
        'capacity_liters': _watererCapacityLiters,
        'raw_distance_mm': _watererRawDistanceMm,
        'water_level_percent': _waterer.waterLevel,
      },
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void updateWatererTemp(double temp) {
    _waterer.waterTemp = temp;
    if (_waterer.waterTemp <= 1.0) {
      _waterer.emergencyStopReason =
          'FAGYVESZÉLY: A vízhőmérséklet ${_waterer.waterTemp.toStringAsFixed(1)}°C-ra süllyedt!';
      sendNtfyNotification(
        'Az itató vízhőmérséklete ${_waterer.waterTemp.toStringAsFixed(1)}°C! Fagyás és jégképződés veszély!',
        title: '❄️ Vízadagoló fagyveszély!',
        priority: 5,
        tags: 'snowflake,rotating_light',
      );
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _waterer.id,
      'itato_homerseklet',
      'Itató vízhőmérséklet frissítve: ${_waterer.waterTemp.toStringAsFixed(1)} °C.',
    );
    saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  void setWatererEmergency(bool isEmergency, {String? reason}) {
    _waterer.isInterlocked = isEmergency;
    if (isEmergency) {
      _waterer.emergencyStopReason =
          reason ?? 'Vészleállítás / szivárgás védelem aktív!';
      sendNtfyNotification(
        'Az itató (${_waterer.name}) leállítva: ${_waterer.emergencyStopReason}',
        title: '🚨 Vízadagoló vészleállítás!',
        priority: 5,
        tags: 'rotating_light,alert',
      );
    } else {
      _waterer.emergencyStopReason = null;
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _waterer.id,
      isEmergency ? 'itato_veszleallitas' : 'itato_retesz_feloldva',
      isEmergency
          ? 'Itató vészretesz aktiválva: ${_waterer.emergencyStopReason}'
          : 'Itató vészretesz feloldva.',
    );
    saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  void resetWatererEmergency() {
    _waterer.isInterlocked = false;
    _waterer.emergencyStopReason = null;
    _waterer.status = 'green';
    if (_waterer.waterTemp <= 1.0) {
      _waterer.waterTemp = 18.5;
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _waterer.id,
      'itato_retesz_feloldva',
      'Itató (${_waterer.name}) vészretesz feloldva.',
    );
    saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  // ---- ADATBÁZIS-VEZÉRELT FOLYAMATOK ÉS IDŐZÍTÉSEK ----
  List<WorkflowTemplate>? _workflowTemplates;
  List<WorkflowStepDef>? _workflowSteps;
  List<HiveWorkflowState>? _hiveWorkflows;

  List<WorkflowTemplate> get workflowTemplates {
    final list = _workflowTemplates ??=
        DefaultBeeWorkflows.createDefaultTemplates();
    list.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return list;
  }

  List<WorkflowStepDef> get workflowSteps =>
      _workflowSteps ??= DefaultBeeWorkflows.createDefaultSteps();

  List<HiveWorkflowState> get hiveWorkflows =>
      _hiveWorkflows ??= <HiveWorkflowState>[];

  static String normalizeWorkflowCode(String code) {
    if (code == 'anyanevelesi_mesterterv') return 'alcas_mesterterv';
    return code;
  }

  WorkflowTemplate? getWorkflowTemplate(String code) {
    final String c = normalizeWorkflowCode(code);
    for (final t in workflowTemplates) {
      if (t.code == c) return t;
    }
    return null;
  }

  List<WorkflowStepDef> getStepsForWorkflow(String code) {
    final String c = normalizeWorkflowCode(code);
    final list = workflowSteps.where((s) => s.workflowCode == c).toList()
      ..sort((a, b) => a.stepOrder.compareTo(b.stepOrder));
    return list;
  }

  WorkflowStepDef? getStepByKey(String workflowCode, String stepKey) {
    for (final s in getStepsForWorkflow(workflowCode)) {
      if (s.stepKey == stepKey) return s;
    }
    return null;
  }

  int getWorkflowTotalDays(String code) {
    final steps = getStepsForWorkflow(code);
    if (steps.isEmpty) return 0;
    final int maxH = steps
        .map((s) => s.delayHours)
        .reduce((a, b) => a > b ? a : b);
    return (maxH / 24).ceil();
  }

  int getTimerHours(String workflowCode, {required int fallbackHours}) {
    final steps = getStepsForWorkflow(workflowCode);
    if (steps.isEmpty) return fallbackHours;
    final int h = steps.first.delayHours;
    return h > 0 ? h : fallbackHours;
  }

  int get escapementDurationHours =>
      getTimerHours('szoktetes_24h', fallbackHours: 24);
  int get varroaBoardDurationHours =>
      getTimerHours('varroa_aljdeszka', fallbackHours: 72);
  int get varroaBoardDurationDays => (varroaBoardDurationHours / 24).ceil();
  int get pollenTrapDurationHours =>
      getTimerHours('pollengyujto_urites', fallbackHours: 24);

  int get varroaTrapYellowHours {
    final s = getStepByKey('atkacsapda_here', 'yellow_window');
    if (s != null && s.delayHours > 0) return s.delayHours;
    final steps = getStepsForWorkflow('atkacsapda_here');
    if (steps.isNotEmpty && steps.first.delayHours > 0) {
      return steps.first.delayHours;
    }
    return 312; // 13 nap
  }

  int get varroaTrapRedHours {
    final s = getStepByKey('atkacsapda_here', 'red_urgent');
    if (s != null && s.delayHours > 0) return s.delayHours;
    final steps = getStepsForWorkflow('atkacsapda_here');
    if (steps.length >= 2 && steps[1].delayHours > 0) {
      return steps[1].delayHours;
    }
    return 408; // 17 nap
  }

  int get varroaTrapYellowDays => (varroaTrapYellowHours / 24).ceil();
  int get varroaTrapRedDays => (varroaTrapRedHours / 24).ceil();

  int get queenCageDurationHours {
    final s = getStepByKey('anyasitas', 'introduced_cage');
    return (s != null && s.delayHours > 0) ? s.delayHours : 72;
  }

  int get queenCageDurationDays => (queenCageDurationHours / 24).ceil();

  int get queenChewoutLockHours {
    final s = getStepByKey('anyasitas', 'introduced_chewout');
    if (s == null) return 336;
    if (s.lockHours > 0) return s.lockHours;
    return s.delayHours > 0 ? s.delayHours : 336;
  }

  int get queenChewoutLockDays => (queenChewoutLockHours / 24).ceil();

  int get queenLockAcousticIntervalMin {
    final s = getStepByKey('anyasitas', 'introduced_chewout');
    final int? v = s?.acousticIntervalMin;
    return (v != null && v > 0) ? v : 15;
  }

  DateTime computeQueenCageDueDate(DateTime start) {
    final s = getStepByKey('anyasitas', 'introduced_cage');
    if (s != null && s.delayHours > 0) return s.computeDueDate(start);
    return DateTime(start.year, start.month, start.day + 3, 10, 0);
  }

  DateTime computeQueenLockEnd(DateTime start) =>
      start.add(Duration(hours: queenChewoutLockHours));

  bool _isAnyasitasStepTitle(String title) {
    for (final s in getStepsForWorkflow('anyasitas')) {
      if (s.title.isNotEmpty && title.startsWith(s.title)) return true;
    }
    return false;
  }

  HiveWorkflowState? getHiveWorkflowState(String hiveId, String workflowCode) {
    for (final w in hiveWorkflows) {
      if (w.monitorMac == hiveId && w.workflowCode == workflowCode) return w;
    }
    return null;
  }

  void setHiveWorkflowStep(
    String hiveId,
    String workflowCode,
    String stepKey, {
    bool isCompleted = false,
    DateTime? dueAt,
  }) {
    final WorkflowStepDef? step = getStepByKey(workflowCode, stepKey);
    final DateTime now = DateTime.now();
    HiveWorkflowState? state = getHiveWorkflowState(hiveId, workflowCode);
    if (state == null) {
      state = HiveWorkflowState(
        monitorMac: hiveId,
        workflowCode: workflowCode,
        currentStepOrder: step?.stepOrder ?? 1,
        stepKey: stepKey,
        startedAt: now,
        stepStartedAt: now,
      );
      hiveWorkflows.add(state);
    }
    state.currentStepOrder = step?.stepOrder ?? state.currentStepOrder;
    state.stepKey = stepKey;
    state.stepStartedAt = now;
    state.dueAt = dueAt ?? step?.computeDueDate(now);
    state.isCompleted = isCompleted;

    final Map<String, dynamic> payload = state.toJson(includeId: false);
    _deleteFromSupabase(
      'hive_workflows',
      'monitor_mac=eq.$hiveId&workflow_code=eq.$workflowCode',
    );
    _postToSupabase('hive_workflows', payload).then((inserted) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null) state!.dbId = newId;
    });
    saveHivesBoxesLocally(immediate: true);
  }

  void clearHiveWorkflow(String hiveId, String workflowCode) {
    hiveWorkflows.removeWhere(
      (w) => w.monitorMac == hiveId && w.workflowCode == workflowCode,
    );
    _deleteFromSupabase(
      'hive_workflows',
      'monitor_mac=eq.$hiveId&workflow_code=eq.$workflowCode',
    );
    saveHivesBoxesLocally(immediate: true);
  }

  void saveWorkflowTemplate(WorkflowTemplate template, {bool isNew = false}) {
    final list = workflowTemplates;
    final idx = list.indexWhere((t) => t.code == template.code);
    if (idx >= 0) {
      list[idx] = template;
    } else {
      list.add(template);
      isNew = true;
    }
    if (isNew) {
      _postToSupabase('workflow_templates', {
        ...template.toJson(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } else {
      _patchToSupabase('workflow_templates', 'code=eq.${template.code}', {
        ...template.toJson(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void deleteWorkflowTemplate(String code) {
    workflowTemplates.removeWhere((t) => t.code == code);
    workflowSteps.removeWhere((s) => s.workflowCode == code);
    _deleteFromSupabase('workflow_steps', 'workflow_code=eq.$code');
    _deleteFromSupabase('workflow_templates', 'code=eq.$code');
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void updateWorkflowStep(WorkflowStepDef step) {
    final payload = step.toJson(includeId: false)
      ..['updated_at'] = DateTime.now().toUtc().toIso8601String();
    if (step.dbId != null) {
      _patchToSupabase('workflow_steps', 'id=eq.${step.dbId}', payload);
    } else {
      _patchToSupabase(
        'workflow_steps',
        'workflow_code=eq.${step.workflowCode}&step_order=eq.${step.stepOrder}',
        payload,
      );
    }
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void addWorkflowStep(WorkflowStepDef step) {
    final existing = getStepsForWorkflow(step.workflowCode);
    if (existing.any((s) => s.stepOrder == step.stepOrder)) {
      step.stepOrder = existing.isEmpty
          ? 1
          : existing.map((s) => s.stepOrder).reduce((a, b) => a > b ? a : b) +
                1;
    }
    workflowSteps.add(step);
    _postToSupabase('workflow_steps', step.toJson(includeId: false)).then((
      inserted,
    ) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null) {
        step.dbId = newId;
        saveHivesBoxesLocally();
      }
    });
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void deleteWorkflowStep(WorkflowStepDef step) {
    workflowSteps.remove(step);
    if (step.dbId != null) {
      _deleteFromSupabase('workflow_steps', 'id=eq.${step.dbId}');
    } else {
      _deleteFromSupabase(
        'workflow_steps',
        'workflow_code=eq.${step.workflowCode}&step_order=eq.${step.stepOrder}',
      );
    }
    saveHivesBoxesLocally();
    notifyListeners();
  }

  void resetWorkflowsToDefaultsLocally() {
    _workflowTemplates = DefaultBeeWorkflows.createDefaultTemplates();
    _workflowSteps = DefaultBeeWorkflows.createDefaultSteps();
    saveHivesBoxesLocally();
    notifyListeners();
  }

  Map<String, dynamic> _workflowCacheJson() => {
    'templates': workflowTemplates.map((t) => t.toJson()).toList(),
    'steps': workflowSteps.map((s) => s.toJson()).toList(),
    'hive_workflows': hiveWorkflows.map((w) => w.toJson()).toList(),
  };

  void _loadWorkflowCacheJson(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final tpl = decoded['templates'];
      if (tpl is List && tpl.isNotEmpty) {
        final loaded = tpl
            .whereType<Map>()
            .map((m) => WorkflowTemplate.fromJson(Map<String, dynamic>.from(m)))
            .where((t) => t.code.isNotEmpty)
            .toList();
        for (final def in DefaultBeeWorkflows.createDefaultTemplates()) {
          if (!loaded.any((t) => t.code == def.code)) loaded.add(def);
        }
        _workflowTemplates = loaded;
      }
      final st = decoded['steps'];
      if (st is List && st.isNotEmpty) {
        final loaded = st
            .whereType<Map>()
            .map((m) => WorkflowStepDef.fromJson(Map<String, dynamic>.from(m)))
            .where((s) => s.workflowCode.isNotEmpty)
            .toList();
        final codes = loaded.map((s) => s.workflowCode).toSet();
        for (final def in DefaultBeeWorkflows.createDefaultSteps()) {
          if (!codes.contains(def.workflowCode)) loaded.add(def);
        }
        _workflowSteps = loaded;
      }
      final hw = decoded['hive_workflows'];
      if (hw is List) {
        _hiveWorkflows = hw
            .whereType<Map>()
            .map(
              (m) => HiveWorkflowState.fromJson(Map<String, dynamic>.from(m)),
            )
            .toList();
      }
    } catch (e) {
      debugPrint('Folyamat-cache betöltési hiba: $e');
    }
  }

  Future<void> _syncWorkflowsFromSupabase() async {
    Future<http.Response?> getQuiet(String path) => _httpClient
        .get(Uri.parse('$_supabaseUrl/rest/v1/$path'), headers: _headers)
        .timeout(const Duration(seconds: 5))
        .then<http.Response?>((r) => r, onError: (_) => null);

    try {
      final results = await Future.wait<http.Response?>([
        getQuiet('workflow_templates?select=*&order=sort_order.asc'),
        getQuiet(
          'workflow_steps?select=*&order=workflow_code.asc,step_order.asc',
        ),
        getQuiet('hive_workflows?select=*'),
      ]);
      bool changed = false;

      final tplRes = results[0];
      if (tplRes != null && tplRes.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(tplRes.body);
        if (rows.isNotEmpty) {
          final list = workflowTemplates;
          for (final r in rows.whereType<Map>()) {
            final t = WorkflowTemplate.fromJson(Map<String, dynamic>.from(r));
            if (t.code.isEmpty) continue;
            final idx = list.indexWhere((e) => e.code == t.code);
            if (idx >= 0) {
              list[idx] = t;
            } else {
              list.add(t);
            }
          }
          changed = true;
        }
      }

      final stRes = results[1];
      if (stRes != null && stRes.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(stRes.body);
        if (rows.isNotEmpty) {
          final dbSteps = rows
              .whereType<Map>()
              .map(
                (r) => WorkflowStepDef.fromJson(Map<String, dynamic>.from(r)),
              )
              .where((s) => s.workflowCode.isNotEmpty)
              .toList();
          final dbCodes = dbSteps.map((s) => s.workflowCode).toSet();
          final merged = workflowSteps
              .where((s) => !dbCodes.contains(s.workflowCode))
              .toList()
            ..addAll(dbSteps);
          _workflowSteps = merged;
          changed = true;
        }
      }

      final hwRes = results[2];
      if (hwRes != null && hwRes.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(hwRes.body);
        final List<HiveWorkflowState> remoteList = rows
            .whereType<Map>()
            .map(
              (r) => HiveWorkflowState.fromJson(Map<String, dynamic>.from(r)),
            )
            .toList();
        for (final localWf in hiveWorkflows) {
          final bool inRemote = remoteList.any(
            (rw) =>
                rw.monitorMac == localWf.monitorMac &&
                rw.workflowCode == localWf.workflowCode,
          );
          final bool pendingInQueue = _offlineQueue.any(
            (q) =>
                q['table'] == 'hive_workflows' &&
                q['method'] == 'POST' &&
                q['data'] is Map &&
                q['data']['monitor_mac'] == localWf.monitorMac &&
                q['data']['workflow_code'] == localWf.workflowCode,
          );
          if (!inRemote && pendingInQueue) {
            remoteList.add(localWf);
          }
        }
        _hiveWorkflows = remoteList;
        changed = true;
      }

      if (changed) saveHivesBoxesLocally();
    } catch (e) {
      debugPrint('Folyamat-definíciók szinkron hiba (nem kritikus): $e');
    }
  }

  void schedulePlanForHive(String hiveId, String planType, DateTime startDate) {
    List<ScheduledTask> newTasks = [];
    final String wfCode = normalizeWorkflowCode(planType);
    final WorkflowTemplate? wfTemplate = getWorkflowTemplate(wfCode);
    final List<WorkflowStepDef> wfSteps = getStepsForWorkflow(wfCode);
    if (wfTemplate != null &&
        wfSteps.isNotEmpty &&
        wfTemplate.mode != 'timer_rule') {
      newTasks = DefaultBeeWorkflows.generateScheduledTasks(
        hiveId: hiveId,
        template: wfTemplate,
        steps: wfSteps,
        startDate: startDate,
      );
    } else if (planType == 'petes_mesterterv') {
      newTasks = TreatmentAdviser.generatePetesMasterPlan(hiveId, startDate);
    } else if (planType == 'alcas_mesterterv') {
      newTasks = TreatmentAdviser.generateAlcasMasterPlan(hiveId, startDate);
    } else if (planType == 'anyanevelesi_mesterterv') {
      newTasks = TreatmentAdviser.generatePetesMasterPlan(hiveId, startDate);
    } else if (planType == 'grumpy_cat') {
      newTasks = TreatmentAdviser.generateGrumpyCatProtocol(hiveId, startDate);
    } else if (planType == 'oxalsav_egyszeri') {
      newTasks = TreatmentAdviser.generateOxalicPlan(
        hiveId,
        startDate,
        isSeries: false,
      );
    } else if (planType == 'oxalsav_sorozat') {
      newTasks = TreatmentAdviser.generateOxalicPlan(
        hiveId,
        startDate,
        isSeries: true,
      );
    } else if (planType == 'hereskeret') {
      newTasks = TreatmentAdviser.generateDroneFramePlan(hiveId, startDate);
    } else if (planType == 'tarto_hordozo') {
      newTasks = [
        ScheduledTask(
          id: 'STRIP_${hiveId}_${startDate.millisecondsSinceEpoch}_0',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Tartós hordozós atkairtó csík behelyezése',
          description:
              'Tartós hordozós atkairtó csíkok behelyezése a fészekbe.',
          scheduledDate: startDate,
          isCompleted: true,
        ),
        ScheduledTask(
          id: 'STRIP_${hiveId}_${startDate.millisecondsSinceEpoch}_42',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Tartós hordozós csíkok eltávolítása (6 hét)',
          description:
              'A 6 hetes kezelési ciklus lejárt: a hordozócsíkokat el kell távolítani a rezisztencia megelőzésére!',
          scheduledDate: startDate.add(const Duration(days: 42)),
        ),
      ];
    } else if (planType == 'hangyasav') {
      newTasks = [
        ScheduledTask(
          id: 'FORMIC_${hiveId}_${startDate.millisecondsSinceEpoch}_0',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Hangyasavas kezelés (párologtatás)',
          description:
              'Hangyasavas atkairtó kezelés elindítva az időjárási ablak figyelembevételével.',
          scheduledDate: startDate,
          isCompleted: true,
        ),
        ScheduledTask(
          id: 'FORMIC_${hiveId}_${startDate.millisecondsSinceEpoch}_7',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Hangyasavas kezelés kontroll & atkahullás ellenőrzése',
          description:
              'Párolgás ütemének, méhanya meglétének és a lehullott atkák számának ellenőrzése.',
          scheduledDate: startDate.add(const Duration(days: 7)),
        ),
      ];
    } else if (planType == 'felerosites_mesterterv') {
      newTasks = [
        ScheduledTask(
          id: 'STRENGTHEN_PLAN_${hiveId}_${startDate.millisecondsSinceEpoch}',
          hiveId: hiveId,
          category: 'felerosites',
          title: 'Selejt család hasznosítása (felerősítés / egyesítés)',
          description:
              'Fedett fias keretek vagy dajkaméhek átcsoportosítása gyengébb családok felerősítéséhez.',
          scheduledDate: startDate.add(const Duration(days: 1)),
        ),
      ];
    }

    final int hiveIdx = _hives.indexWhere((h) => h.id == hiveId);
    if (hiveIdx != -1 && !_hives[hiveIdx].isQuarantined) {
      _hives[hiveIdx].protocol = planType;
      updateHive(_hives[hiveIdx]);
    }

    _scheduledTasks.addAll(newTasks);

    for (var t in newTasks) {
      _postToSupabase('treatments', {
        'monitor_mac': hiveId,
        'category': t.category,
        'treatment_type': t.title,
        'scheduled_date': t.scheduledDate.toIso8601String().split('T').first,
        'is_completed': t.isCompleted,
        'notes': t.description,
      }).then((inserted) {
        final int? newId = (inserted?['id'] as num?)?.toInt();
        if (newId != null && t.dbId == null) {
          t.dbId = newId;
          saveHivesBoxesLocally();
        }
      });
    }

    logHistoryEvent(
      hiveId,
      'kezelési_terv',
      'Kezelés / munkaterv rögzítve: $planType (${newTasks.length} lépés).',
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void completeTask(String taskId) {
    for (var t in _scheduledTasks) {
      if (t.id == taskId) {
        t.isCompleted = true;
        if (t.dbId != null) {
          _patchToSupabase('treatments', 'id=eq.${t.dbId}', {
            'is_completed': true,
            'notes': 'Elvégezve: ${t.description}',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          });
        } else {
          _postToSupabase('treatments', {
            'monitor_mac': t.hiveId,
            'category': t.category,
            'treatment_type': t.title,
            'scheduled_date': DateTime.now().toIso8601String().split('T').first,
            'is_completed': true,
            'notes': 'Elvégezve: ${t.description}',
          });
        }
        logHistoryEvent(
          t.hiveId,
          'feladat_kesz',
          'Ütemezett feladat elvégezve: ${t.title}',
        );
        break;
      }
    }
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void addScheduledTask(ScheduledTask task) {
    _scheduledTasks.add(task);
    _postToSupabase('treatments', {
      'monitor_mac': task.hiveId,
      'category': task.category,
      'treatment_type': task.title,
      'scheduled_date': task.scheduledDate.toIso8601String().split('T').first,
      'is_completed': task.isCompleted,
      'notes': task.description,
    }).then((inserted) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null && task.dbId == null) {
        task.dbId = newId;
        saveHivesBoxesLocally();
      }
    });
    logHistoryEvent(
      task.hiveId,
      'feladat_utemezes',
      'Új feladat ütemezve (${task.scheduledDate.toIso8601String().split("T").first}): ${task.title}',
    );
    saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void scheduleQueenAcceptanceInspection(
    HiveData hive,
    DateTime scheduledDate,
  ) {
    scheduleQueenReplacementTasks(
      hive,
      isCageMode: false,
      custom14DayDate: scheduledDate,
    );
  }

  void clearOpenQueenReplacementTasks(
    String hiveId, {
    bool onlyCageTasks = false,
  }) {
    final String nowUtcIso = DateTime.now().toUtc().toIso8601String();
    final List<ScheduledTask> toClose = _scheduledTasks.where((t) {
      if (t.hiveId != hiveId) return false;
      if (onlyCageTasks) {
        return t.id.contains('QUEEN_CAGE') ||
            t.title.contains('Anyakalitka') ||
            t.title.contains('kirágósra állítása');
      }
      return t.id.contains('QUEEN') ||
          t.title.contains('Anyakalitka') ||
          t.title.contains('Anya elfogadás') ||
          t.title.contains('Anyásítás vizsgálata') ||
          _isAnyasitasStepTitle(t.title);
    }).toList();

    for (final oldTask in toClose) {
      oldTask.isCompleted = true;
      if (oldTask.dbId != null) {
        _patchToSupabase('treatments', 'id=eq.${oldTask.dbId}', {
          'is_completed': true,
          'updated_at': nowUtcIso,
        });
      }
    }

    _patchToSupabase(
      'treatments',
      onlyCageTasks
          ? 'monitor_mac=eq.$hiveId&is_completed=eq.false&treatment_type=ilike.*Anyakalitka*'
          : 'monitor_mac=eq.$hiveId&is_completed=eq.false&treatment_type=ilike.*Any*',
      {'is_completed': true, 'updated_at': nowUtcIso},
    );

    _scheduledTasks.removeWhere((t) => toClose.contains(t));
  }

  void scheduleQueenReplacementTasks(
    HiveData targetHive, {
    required bool isCageMode,
    DateTime? custom14DayDate,
  }) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    final now = DateTime.now();
    final inspection3Day = computeQueenCageDueDate(now);
    final int cageDays = queenCageDurationDays;
    final int lockDays = queenChewoutLockDays;

    clearOpenQueenReplacementTasks(hive.id);

    if (isCageMode) {
      final cageTask = ScheduledTask(
        id: 'TASK_${hive.id}_QUEEN_CAGE_${now.millisecondsSinceEpoch}',
        hiveId: hive.id,
        category: 'inspection',
        title: 'Anyakalitka kirágósra állítása ($cageDays nap)',
        description:
            'A $cageDays napos beszoktatási idő letelt a(z) ${hive.name} kaptárban. Nyisd meg a cukorlepényes kirágónyílást a kalitkán, hogy a méhek ki tudják rágni az anyát!',
        scheduledDate: inspection3Day,
        isCompleted: false,
      );
      addScheduledTask(cageTask);
      setHiveWorkflowStep(
        hive.id,
        'anyasitas',
        'introduced_cage',
        dueAt: inspection3Day,
      );
    } else {
      final lockEnd =
          custom14DayDate ?? (hive.lockedUntil ?? computeQueenLockEnd(now));
      final inspection14Day = DateTime(
        lockEnd.year,
        lockEnd.month,
        lockEnd.day,
        10,
        0,
      );
      final inspectionTask = ScheduledTask(
        id: 'TASK_${hive.id}_QUEEN_INSP_${now.millisecondsSinceEpoch}',
        hiveId: hive.id,
        category: 'inspection',
        title: 'Anyásítás vizsgálata: Petézés & Fiasítás ($lockDays nap)',
        description:
            'Lejárt a $lockDays napos nyugalmi időszak ("ne nyúlj hozzá") a(z) ${hive.name} kaptárban. Vizsgáld meg az új anya elfogadását, a petézést és a fiasításképet!',
        scheduledDate: inspection14Day,
        isCompleted: false,
      );
      addScheduledTask(inspectionTask);
      setHiveWorkflowStep(
        hive.id,
        'anyasitas',
        'introduced_chewout',
        dueAt: inspection14Day,
      );
    }
  }

  void addLocalFrameAnalysis(FrameAnalysisRecord record) {
    _pendingFrameAnalyses.add(record);
    logHistoryEvent(
      record.hiveId,
      'keret_ai_elemzes',
      'Fészekkeret vizsgálat: Népesség: ${record.populationEstimate}, Fedett fiasítás: ${record.cappedBroodPct}%, Nyílt: ${record.openBroodPct}%${record.queenCellsDetected ? " (Anyabölcső észlelve!)" : ""} – ${record.broodHealthNote}',
      metadata: {
        'population': record.populationEstimate,
        'capped_brood_pct': record.cappedBroodPct,
        'open_brood_pct': record.openBroodPct,
        'queen_cells': record.queenCellsDetected,
        'health_note': record.broodHealthNote,
      },
    );
    notifyListeners();
  }

  void addVarroaAnalysis({
    required HiveData hive,
    required VarroaAnalysisRecord record,
    required bool pullOutBoard,
  }) {
    final DateTime nowUtc = DateTime.now().toUtc();
    hive.dailyVarroaDrop = record.dailyDrop;
    hive.updatedAt = nowUtc;

    if (pullOutBoard) {
      for (var box in hive.boxes) {
        if (box.type == 'bottom') {
          box.isActive = false;
          box.statusUpdatedAt = null;
          box.updatedAt = nowUtc;
          final Map<String, dynamic> patchData = {
            'is_active': false,
            'status_updated_at': null,
            'updated_at': nowUtc.toIso8601String(),
          };
          if (box.dbId != null) {
            _patchToSupabase('bodies', 'id=eq.${box.dbId}', patchData);
          } else {
            _patchToSupabase(
              'bodies',
              'monitor_mac=eq.${hive.id}&body_function=eq.bottom',
              patchData,
            );
          }
        }
      }
    }

    evaluateColonyRelapses(onlyHive: hive, notify: false);
    _patchToSupabase(
      'monitors',
      'mac_address=eq.${hive.id}',
      _buildMonitorPayload(hive),
    );

    if (record.localImagePath.isNotEmpty) {
      _pendingVarroaAnalyses.add(record);
    }

    logHistoryEvent(
      hive.id,
      'atkaszamlalas',
      'Észlelt atka: ${record.miteCount} db / ${record.daysInserted} nap (${record.dailyDrop.toStringAsFixed(1)} db/nap)',
      metadata: {
        'mite_count': record.miteCount,
        'days_inserted': record.daysInserted,
        'daily_drop': record.dailyDrop,
        'board_removed': pullOutBoard,
      },
    );

    saveHivesBoxesLocally();
    notifyListeners();
  }

  Future<int> syncPendingFramesAndCleanup() async {
    int processedCount = 0;

    final unsyncedFrames = _pendingFrameAnalyses
        .where((r) => !r.isSyncedWithCloud)
        .toList();
    for (var record in unsyncedFrames) {
      try {
        record.isSyncedWithCloud = true;
        if (record.localImagePath.isNotEmpty &&
            !record.localImagePath.startsWith('camera://')) {
          final file = File(record.localImagePath);
          if (await file.exists()) {
            await file.delete();
          }
        }
        processedCount++;
      } catch (e) {
        debugPrint('Hiba a keret szinkronizálásakor: $e');
      }
    }
    _pendingFrameAnalyses.removeWhere((r) => r.isSyncedWithCloud);

    final unsyncedVarroa = _pendingVarroaAnalyses
        .where((r) => !r.isSyncedWithCloud)
        .toList();
    for (var record in unsyncedVarroa) {
      try {
        record.isSyncedWithCloud = true;
        final file = File(record.localImagePath);
        if (await file.exists()) {
          await file.delete();
        }
        processedCount++;
      } catch (e) {
        debugPrint('Hiba az aljdeszka fotó törlésekor: $e');
      }
    }
    _pendingVarroaAnalyses.removeWhere((r) => r.isSyncedWithCloud);

    notifyListeners();
    return processedCount;
  }

  Map<String, Set<String>>? _unsupportedTableColumns;
  Map<String, Set<String>> get _unsupportedCols =>
      _unsupportedTableColumns ??= <String, Set<String>>{};

  Map<String, dynamic> _filterKnownSupportedColumns(
    String table,
    Map<String, dynamic> data,
  ) {
    final unsupported = _unsupportedCols[table];
    if (unsupported == null || unsupported.isEmpty) {
      return Map<String, dynamic>.from(data);
    }
    final filtered = Map<String, dynamic>.from(data);
    for (final col in unsupported) {
      filtered.remove(col);
    }
    return filtered;
  }

  String? _detectMissingColumnFromError(
    String body,
    Map<String, dynamic> attemptedData,
  ) {
    final m1 = RegExp(r"Could not find the '([^']+)' column").firstMatch(body);
    if (m1 != null && attemptedData.containsKey(m1.group(1))) {
      return m1.group(1);
    }
    final m2 = RegExp(r'column "([^"]+)"').firstMatch(body);
    if (m2 != null && attemptedData.containsKey(m2.group(1))) {
      return m2.group(1);
    }
    for (final key in attemptedData.keys) {
      if (body.contains("'$key'") ||
          body.contains('"$key"') ||
          body.contains('.$key ')) {
        return key;
      }
    }
    if (body.contains('22P02') || body.contains('invalid input syntax')) {
      for (final entry in attemptedData.entries) {
        final val = entry.value;
        if (val != null) {
          final s = val.toString();
          if (s.isNotEmpty && body.contains('"$s"')) {
            return entry.key;
          }
        }
      }
      for (final entry in attemptedData.entries) {
        final val = entry.value;
        if (val is String && val.isNotEmpty && body.contains(val)) {
          return entry.key;
        }
      }
      if (attemptedData.containsKey('queen_id')) {
        return 'queen_id';
      }
    }
    return null;
  }

  Future<http.Response> _postWithSchemaFallback(
    String table,
    Map<String, dynamic> data,
  ) async {
    final payload = _filterKnownSupportedColumns(table, data);
    if (payload.isEmpty) {
      return http.Response(
        '{"error":"no_supported_columns","table":"$table"}',
        422,
      );
    }
    var res = await _httpClient
        .post(
          Uri.parse('$_supabaseUrl/rest/v1/$table'),
          headers: _headers,
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 6));

    int guards = 0;
    while (res.statusCode == 400 && payload.isNotEmpty && guards < 45) {
      final missingCol = _detectMissingColumnFromError(res.body, payload);
      if (missingCol == null) break;
      _unsupportedCols.putIfAbsent(table, () => <String>{}).add(missingCol);
      payload.remove(missingCol);
      if (payload.isEmpty) {
        return http.Response(
          '{"error":"no_supported_columns","table":"$table"}',
          422,
        );
      }
      res = await _httpClient
          .post(
            Uri.parse('$_supabaseUrl/rest/v1/$table'),
            headers: _headers,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 6));
      guards++;
    }

    return res;
  }

  Future<http.Response> _patchWithSchemaFallback(
    String table,
    String queryFilter,
    Map<String, dynamic> data,
  ) async {
    final payload = _filterKnownSupportedColumns(table, data);
    if (payload.isEmpty) {
      return http.Response(
        '{"error":"no_supported_columns","table":"$table"}',
        422,
      );
    }
    var res = await _httpClient
        .patch(
          Uri.parse('$_supabaseUrl/rest/v1/$table?$queryFilter'),
          headers: _headers,
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 6));

    int guards = 0;
    while (res.statusCode == 400 && payload.isNotEmpty && guards < 45) {
      final missingCol = _detectMissingColumnFromError(res.body, payload);
      if (missingCol == null) break;
      _unsupportedCols.putIfAbsent(table, () => <String>{}).add(missingCol);
      payload.remove(missingCol);
      if (payload.isEmpty) {
        return http.Response('[]', 200);
      }
      res = await _httpClient
          .patch(
            Uri.parse('$_supabaseUrl/rest/v1/$table?$queryFilter'),
            headers: _headers,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 6));
      guards++;
    }

    if (table == 'monitors' &&
        res.statusCode == 409 &&
        payload.containsKey('queen_id')) {
      final retryPayload = Map<String, dynamic>.from(payload)
        ..remove('queen_id');
      if (retryPayload.isNotEmpty) {
        res = await _httpClient
            .patch(
              Uri.parse('$_supabaseUrl/rest/v1/$table?$queryFilter'),
              headers: _headers,
              body: jsonEncode(retryPayload),
            )
            .timeout(const Duration(seconds: 6));
      }
    }

    if (res.statusCode >= 200 && res.statusCode < 300) {
      final bool familyFunctionStripped =
          table == 'monitors' &&
          data.containsKey('family_function') &&
          !payload.containsKey('family_function');
      if (familyFunctionStripped) {
        debugPrint(
          '⚠️ FIGYELEM: A Supabase monitors táblából hiányzik a family_function oszlop '
          '($queryFilter) — a helyi családfunkció (${data['family_function']}) nem lett a szerverre mentve!',
        );
      }
      if (res.body.trim() == '[]') {
      if (table == 'monitors' && queryFilter.startsWith('mac_address=eq.')) {
        final String mac = Uri.decodeComponent(
          queryFilter.substring('mac_address=eq.'.length),
        );
        if (mac.isNotEmpty) {
          final upsertPayload = _filterKnownSupportedColumns('monitors', {
            'mac_address': mac,
            ...payload,
          });
          res = await _httpClient
              .post(
                Uri.parse(
                  '$_supabaseUrl/rest/v1/monitors?on_conflict=mac_address',
                ),
                headers: {
                  ..._headers,
                  'Prefer':
                      'resolution=merge-duplicates,return=representation',
                },
                body: jsonEncode(upsertPayload),
              )
              .timeout(const Duration(seconds: 6));
          if (res.statusCode == 400 || res.statusCode == 409) {
            final fallbackData = Map<String, dynamic>.from(payload);
            if (res.statusCode == 409) {
              fallbackData.remove('queen_id');
            }
            res = await _postWithSchemaFallback('monitors', {
              'mac_address': mac,
              ...fallbackData,
            });
          }
        }
      } else if (table == 'queens' &&
          queryFilter.startsWith('queen_number=eq.')) {
        final String qNum = Uri.decodeComponent(
          queryFilter.substring('queen_number=eq.'.length),
        );
        if (qNum.isNotEmpty) {
          res = await _postWithSchemaFallback('queens', {
            'queen_number': qNum,
            ...payload,
          });
        }
      } else if ((table == 'syrup_pumps' || table == 'honey_containers') &&
          queryFilter.startsWith('id=eq.')) {
        final String pId = Uri.decodeComponent(
          queryFilter.substring('id=eq.'.length),
        );
        if (pId.isNotEmpty) {
          res = await _postWithSchemaFallback(table, {
            'id': pId,
            ...payload,
          });
        }
      } else if (table == 'frames' &&
          queryFilter.startsWith('nfc_uid=eq.')) {
        final String uid = Uri.decodeComponent(
          queryFilter.substring('nfc_uid=eq.'.length),
        );
        if (uid.isNotEmpty) {
          res = await _postWithSchemaFallback('frames', {
            'nfc_uid': uid,
            ...payload,
          });
        }
      }
      }
    }
    return res;
  }

  Future<void> _processOfflineQueue() async {
    if (_offlineQueue.isEmpty ||
        _isProcessingQueue ||
        _supabaseUrl.isEmpty ||
        _supabaseAnonKey.isEmpty) {
      return;
    }
    _isProcessingQueue = true;

    final List<Map<String, dynamic>> snapshot = List<Map<String, dynamic>>.from(
      _offlineQueue,
    );
    final Set<String> completedOpIds = <String>{};
    final List<Map<String, dynamic>> completedLegacyRefs =
        <Map<String, dynamic>>[];

    try {
      for (int idx = 0; idx < snapshot.length; idx++) {
        final item = snapshot[idx];
        final String? opId = item['opId']?.toString();
        final String method = (item['method'] ?? '').toString();
        final String table = (item['table'] ?? '').toString();
        final String? queryFilter = item['queryFilter']?.toString();
        final Map<String, dynamic> data = item['data'] is Map
            ? Map<String, dynamic>.from(item['data'] as Map)
            : <String, dynamic>{};

        void markDone() {
          if (opId != null && opId.isNotEmpty) {
            completedOpIds.add(opId);
          } else {
            completedLegacyRefs.add(item);
          }
        }

        if (method.isEmpty || table.isEmpty) {
          markDone();
          continue;
        }

        try {
          int statusCode = 200;
          String respBody = '';
          if (method == 'POST') {
            final res = await _postWithSchemaFallback(table, data);
            statusCode = res.statusCode;
            respBody = res.body;
          } else if (method == 'PATCH') {
            final res = await _patchWithSchemaFallback(
              table,
              queryFilter ?? '',
              data,
            );
            statusCode = res.statusCode;
            respBody = res.body;
          } else if (method == 'DELETE') {
            final res = await _httpClient
                .delete(
                  Uri.parse('$_supabaseUrl/rest/v1/$table?$queryFilter'),
                  headers: _headers,
                )
                .timeout(const Duration(seconds: 5));
            statusCode = res.statusCode;
            respBody = res.body;
          }

          if (statusCode >= 200 && statusCode < 300) {
            markDone();
            _clearConnectionError();
          } else if (statusCode == 400 ||
              statusCode == 404 ||
              statusCode == 409 ||
              statusCode == 422) {
            debugPrint(
              'Offline queue elem elutasítva végleges szerverválasz miatt ($method $table, HTTP $statusCode): $respBody',
            );
            _recordFailedSyncOp(
              method: method,
              table: table,
              queryFilter: queryFilter,
              statusCode: statusCode,
              responseBody: respBody,
            );
            markDone();
          } else if (statusCode == 401 ||
              statusCode == 403 ||
              statusCode == 408 ||
              statusCode == 429 ||
              statusCode >= 500) {
            _recordHttpConnectionError(statusCode, respBody);
            break;
          } else {
            markDone();
          }
        } catch (e) {
          _recordExceptionConnectionError(e);
          break;
        }
      }

      if (completedOpIds.isNotEmpty || completedLegacyRefs.isNotEmpty) {
        _offlineQueue.removeWhere(
          (q) =>
              (q['opId'] != null &&
                  completedOpIds.contains(q['opId'].toString())) ||
              completedLegacyRefs.contains(q),
        );
        await _saveOfflineQueue();
      }
    } finally {
      _isProcessingQueue = false;
      _maybeCompleteDeferredSocketClose();
    }
    notifyListeners();
  }

  HistoryLogEntry _recordLocalHistoryEntry(Map<String, dynamic> data) {
    final DateTime now = DateTime.now();
    Map<String, dynamic>? meta;
    if (data['metadata'] is Map) {
      meta = Map<String, dynamic>.from(data['metadata'] as Map);
    }
    final entry = HistoryLogEntry(
      localId: 'LOC_${now.microsecondsSinceEpoch}_${historyLogs.length}',
      monitorMac: (data['monitor_mac'] ?? 'SYSTEM').toString(),
      eventType: (data['event_type'] ?? 'esemeny').toString(),
      description: (data['description'] ?? '').toString(),
      createdAt: now,
      metadata: meta,
    );
    historyLogs.insert(0, entry);
    if (historyLogs.length > 500) {
      historyLogs.removeRange(500, historyLogs.length);
    }
    saveHivesBoxesLocally();
    return entry;
  }

  void _mergeRemoteHistoryLogs(List<dynamic> histList) {
    for (final raw in histList) {
      if (raw is! Map) continue;
      final rowMap = Map<String, dynamic>.from(raw);
      if (rowMap['metadata'] is String) {
        final mStr = (rowMap['metadata'] as String).trim();
        if (mStr.startsWith('{')) {
          try {
            rowMap['metadata'] = Map<String, dynamic>.from(
              jsonDecode(mStr) as Map,
            );
          } catch (_) {}
        }
      }
      final remote = HistoryLogEntry.fromJson(rowMap);
      final int existingByDbId = remote.dbId != null
          ? historyLogs.indexWhere(
              (e) => !e.isAutoTelemetry && e.dbId == remote.dbId,
            )
          : -1;
      if (existingByDbId >= 0) {
        historyLogs[existingByDbId] = remote;
        continue;
      }
      final int optimisticIdx = historyLogs.indexWhere(
        (e) =>
            !e.isAutoTelemetry &&
            e.dbId == null &&
            e.monitorMac == remote.monitorMac &&
            e.eventType == remote.eventType &&
            e.description == remote.description &&
            (e.createdAt.difference(remote.createdAt).inSeconds).abs() <= 60,
      );
      if (optimisticIdx >= 0) {
        historyLogs[optimisticIdx] = remote;
      } else {
        historyLogs.add(remote);
      }
    }
    _sortAndTrimHistoryLogs();
  }

  void _mergeRemoteHiveMeters(
    List<dynamic> meterList, {
    Map<String, Map<String, dynamic>>? latestMeterByMacOut,
  }) {
    for (final raw in meterList) {
      if (raw is! Map) continue;
      final rowMap = Map<String, dynamic>.from(raw);
      final String mac =
          (rowMap['monitor_mac'] ?? rowMap['mac_address'] ?? '').toString();
      if (mac.isNotEmpty && latestMeterByMacOut != null) {
        latestMeterByMacOut.putIfAbsent(mac, () => rowMap);
      }
      final entry = HistoryLogEntry.fromHiveMeterRow(rowMap);
      final int existingIdx = historyLogs.indexWhere(
        (e) =>
            e.isAutoTelemetry &&
            ((entry.dbId != null && e.dbId == entry.dbId) ||
                e.localId == entry.localId),
      );
      if (existingIdx >= 0) {
        historyLogs[existingIdx] = entry;
      } else {
        historyLogs.add(entry);
      }
    }
    _sortAndTrimHistoryLogs();
  }

  void _sortAndTrimHistoryLogs() {
    historyLogs.sort((a, b) {
      final cmp = b.createdAt.compareTo(a.createdAt);
      if (cmp != 0) return cmp;
      return (b.dbId ?? 0).compareTo(a.dbId ?? 0);
    });
    if (historyLogs.length > 600) {
      historyLogs.removeRange(600, historyLogs.length);
    }
  }

  static double? _validPositiveSensor(dynamic raw) {
    if (raw is num) {
      final d = raw.toDouble();
      if (d > 0.0 && d.isFinite) return d;
    }
    return null;
  }

  Future<bool> refreshHistoryFromSupabase({int limit = 300}) async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return false;
    try {
      await _processOfflineQueue();
      final Future<http.Response?> metersFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/hive_meters?select=*&order=id.desc&limit=200',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      http.Response res = await _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/history_logs?select=*&order=id.desc&limit=$limit',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 400) {
        res = await _httpClient
            .get(
              Uri.parse(
                '$_supabaseUrl/rest/v1/history_logs?select=*&order=created_at.desc&limit=$limit',
              ),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 5));
      }

      http.Response? metersRes = await metersFuture;
      if (metersRes != null && metersRes.statusCode == 400) {
        metersRes = await _httpClient
            .get(
              Uri.parse(
                '$_supabaseUrl/rest/v1/hive_meters?select=*&order=created_at.desc&limit=200',
              ),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 4))
            .then<http.Response?>((r) => r, onError: (_) => null);
      }

      bool updatedAny = false;
      if (res.statusCode == 200) {
        _isOnline = true;
        final List<dynamic> histList = jsonDecode(res.body);
        _mergeRemoteHistoryLogs(histList);
        updatedAny = true;
      }
      if (metersRes != null && metersRes.statusCode == 200) {
        _isOnline = true;
        final List<dynamic> meterList = jsonDecode(metersRes.body);
        final Map<String, Map<String, dynamic>> latestByMac = {};
        _mergeRemoteHiveMeters(meterList, latestMeterByMacOut: latestByMac);
        for (final hive in _hives) {
          final latest = latestByMac[hive.id];
          if (latest != null) {
            final DateTime? meterTs = latest['created_at'] != null
                ? DateTime.tryParse(latest['created_at'].toString())?.toLocal()
                : null;
            final bool isNewerThanStrengthening =
                hive.lastStrengthenedAt == null ||
                (meterTs != null && meterTs.isAfter(hive.lastStrengthenedAt!));
            if (isNewerThanStrengthening) {
              final mTemp = _validPositiveSensor(latest['inner_temp']);
              final mHum = _validPositiveSensor(latest['humidity']);
              final mZcr = _validPositiveSensor(latest['noise']);
              final mWeight = _validPositiveSensor(latest['weight']);
              if (mTemp != null) hive.temp = mTemp;
              if (mHum != null) hive.humidity = mHum;
              if (mZcr != null) hive.zcr = mZcr;
              if (mWeight != null) hive.weight = mWeight;
            }
          }
        }
        updatedAny = true;
      }
      if (updatedAny) {
        await saveHivesBoxesLocally(immediate: true);
        notifyListeners();
        return true;
      }
    } catch (e) {
      debugPrint('History gyorsfrissítés hiba: $e');
    }
    return false;
  }

  Future<bool> refreshWeatherHistoryFromSupabase({int days = 32}) async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return false;
    try {
      final sinceIso = DateTime.now()
          .toUtc()
          .subtract(Duration(days: days))
          .toIso8601String();
      final res = await _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/weather_logs?select=*&created_at=gte.$sinceIso&order=created_at.asc&limit=1000',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        _isOnline = true;
        final List<dynamic> rows = jsonDecode(res.body);
        if (rows.isNotEmpty) {
          final parsed = rows
              .whereType<Map>()
              .map(
                (r) => WeatherLogPoint.fromJson(Map<String, dynamic>.from(r)),
              )
              .toList();
          parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));
          weatherLogs
            ..clear()
            ..addAll(parsed);
          await saveHivesBoxesLocally();
          notifyListeners();
          return true;
        }
      }
    } catch (e) {
      debugPrint('Időjárás history lekérés hiba: $e');
    }
    return false;
  }

  List<WeatherLogPoint> getEffectiveWeatherHistory({int days = 32}) {
    if (weatherLogs.isNotEmpty) {
      final cutoff = DateTime.now().subtract(Duration(days: days));
      return weatherLogs.where((p) => !p.timestamp.isBefore(cutoff)).toList();
    }

    final now = DateTime.now();
    final currentHour = DateTime(now.year, now.month, now.day, now.hour);
    final int totalHours = days * 24;
    final List<WeatherLogPoint> generated = [];
    const List<String> dirs = ['ÉNy', 'Ny', 'DNy', 'D', 'DK', 'K', 'ÉK', 'É'];

    final double anchorTemp = _weatherStation.temp;
    final double anchorHum = _weatherStation.humidity;
    final double anchorPress = _weatherStation.pressure;

    for (int hBack = totalHours; hBack >= 0; hBack--) {
      final dt = currentHour.subtract(Duration(hours: hBack));
      final int daySeed = dt.year * 372 + dt.month * 31 + dt.day;
      final int hour = dt.hour;

      final double diurnal = math.sin(((hour - 9) / 24.0) * 2.0 * math.pi);
      final double synopticWave =
          3.4 * math.sin(daySeed * 0.45) + 1.8 * math.cos(daySeed * 0.21);
      final double blendToLive = hBack <= 6 ? (6 - hBack) / 6.0 : 0.0;

      final double rawTemp = (anchorTemp - 3.2) + synopticWave + (5.8 * diurnal);
      final double tempC = double.parse(
        (rawTemp * (1.0 - blendToLive) + anchorTemp * blendToLive)
            .toStringAsFixed(1),
      );

      final double frontDrop = -7.5 * math.max(0.0, math.sin(daySeed * 0.62));
      final double rawPress =
          anchorPress + frontDrop + 1.8 * math.cos((hour / 24.0) * 2 * math.pi);
      final double pressureHpa = double.parse(
        (rawPress * (1.0 - blendToLive) + anchorPress * blendToLive)
            .toStringAsFixed(1),
      );

      final bool isRainyFront =
          frontDrop < -4.8 && (hour >= 14 && hour <= 19) && hBack > 3;
      final double rainMm = isRainyFront
          ? double.parse(
              (0.6 + ((daySeed + hour) % 5) * 0.55).toStringAsFixed(1),
            )
          : 0.0;

      final double rawHum =
          (anchorHum + 14.0 - (16.0 * diurnal) + (isRainyFront ? 22.0 : 0.0))
              .clamp(32.0, 96.0);
      final double humidityPct = double.parse(
        (rawHum * (1.0 - blendToLive) + anchorHum * blendToLive)
            .toStringAsFixed(0),
      );

      final double windBase =
          1.6 +
          (hour >= 10 && hour <= 17 ? 2.1 : 0.6) +
          (isRainyFront ? 3.2 : 0.0) +
          ((daySeed + hour) % 4) * 0.45;
      final double windSpeedMs = hBack == 0
          ? _weatherStation.windSpeed
          : double.parse(windBase.toStringAsFixed(1));
      final String windDir = hBack == 0
          ? _weatherStation.windDirection
          : dirs[(daySeed + (hour ~/ 4)) % dirs.length];

      double sunFactor = 0.0;
      if (hour >= 6 && hour <= 19) {
        sunFactor = math.max(0.0, math.sin(((hour - 6) / 13.0) * math.pi));
        if (isRainyFront) sunFactor *= 0.25;
      }
      final double uvIndex = hBack == 0
          ? _weatherStation.uvIndex
          : double.parse((6.2 * sunFactor).toStringAsFixed(1));
      final double lightLux = hBack == 0
          ? _weatherStation.lightLux
          : double.parse((58000.0 * sunFactor).toStringAsFixed(0));

      generated.add(
        WeatherLogPoint(
          timestamp: dt,
          tempC: tempC,
          humidityPct: humidityPct,
          pressureHpa: pressureHpa,
          windSpeedMs: windSpeedMs,
          windDirection: windDir,
          rainMm: rainMm,
          uvIndex: uvIndex,
          lightLux: lightLux,
          batteryVoltage: hBack == 0
              ? _weatherStation.batteryVoltage
              : double.parse((3.98 + 0.16 * sunFactor).toStringAsFixed(2)),
          isSimulated: true,
        ),
      );
    }
    return generated;
  }

  int? _writeAheadSeqCounter;

  Future<String> _enqueueWriteAheadOp({
    required String method,
    required String table,
    String? queryFilter,
    required Map<String, dynamic> data,
  }) async {
    final int seq = (_writeAheadSeqCounter ?? 0) + 1;
    _writeAheadSeqCounter = seq;
    final String opId = 'OP_${DateTime.now().microsecondsSinceEpoch}_$seq';

    if (method == 'PATCH' && queryFilter != null && queryFilter.isNotEmpty) {
      final int existingIdx = _offlineQueue.indexWhere(
        (q) =>
            q['method'] == 'PATCH' &&
            q['table'] == table &&
            q['queryFilter'] == queryFilter,
      );
      if (existingIdx >= 0) {
        final mergedData = <String, dynamic>{
          if (_offlineQueue[existingIdx]['data'] is Map)
            ...Map<String, dynamic>.from(
              _offlineQueue[existingIdx]['data'] as Map,
            ),
          ...data,
        };
        _offlineQueue[existingIdx] = {
          'opId': opId,
          'method': method,
          'table': table,
          'queryFilter': queryFilter,
          'data': mergedData,
        };
        await _saveOfflineQueue();
        return opId;
      }
    }

    _offlineQueue.add({
      'opId': opId,
      'method': method,
      'table': table,
      'queryFilter': ?queryFilter,
      'data': Map<String, dynamic>.from(data),
    });
    await _saveOfflineQueue();
    return opId;
  }

  Future<void> _dequeueWriteAheadOp(String opId) async {
    final int before = _offlineQueue.length;
    _offlineQueue.removeWhere((q) => q['opId'] == opId);
    if (_offlineQueue.length != before) {
      await _saveOfflineQueue();
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>?> _postToSupabase(
    String table,
    Map<String, dynamic> data,
  ) async {
    HistoryLogEntry? localHistoryEntry;
    if (table == 'history_logs') {
      localHistoryEntry = _recordLocalHistoryEntry(data);
    }

    final String opId = await _enqueueWriteAheadOp(
      method: 'POST',
      table: table,
      data: data,
    );

    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      notifyListeners();
      return null;
    }

    if (!_isOnline) {
      notifyListeners();
      return null;
    }

    try {
      final res = await _postWithSchemaFallback(table, data);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        debugPrint(
          'Supabase POST elutasítva ($table, ${res.statusCode}): ${res.body}',
        );
        if (res.statusCode == 401 ||
            res.statusCode == 403 ||
            res.statusCode == 408 ||
            res.statusCode == 429 ||
            res.statusCode >= 500) {
          _recordHttpConnectionError(res.statusCode, res.body);
          notifyListeners();
          return null;
        }
        _recordFailedSyncOp(
          method: 'POST',
          table: table,
          statusCode: res.statusCode,
          responseBody: res.body,
        );
        await _dequeueWriteAheadOp(opId);
        notifyListeners();
        return null;
      }
      await _dequeueWriteAheadOp(opId);
      _clearConnectionError();
      Map<String, dynamic>? insertedRow;
      if (res.body.isNotEmpty) {
        try {
          final decoded = jsonDecode(res.body);
          if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
            insertedRow = Map<String, dynamic>.from(decoded.first as Map);
          } else if (decoded is Map) {
            insertedRow = Map<String, dynamic>.from(decoded);
          }
        } catch (decodeErr) {
          debugPrint('Supabase POST JSON dekódolási hiba ($table): $decodeErr');
        }
      }
      if (localHistoryEntry != null && insertedRow != null) {
        final int? newDbId = (insertedRow['id'] as num?)?.toInt();
        if (newDbId != null) localHistoryEntry.dbId = newDbId;
        if (insertedRow['created_at'] != null) {
          final dt = DateTime.tryParse(
            insertedRow['created_at'].toString(),
          )?.toLocal();
          if (dt != null) localHistoryEntry.createdAt = dt;
        }
        saveHivesBoxesLocally();
        notifyListeners();
      }
      return insertedRow;
    } catch (e) {
      _recordExceptionConnectionError(e);
      debugPrint('Supabase offline rögzítés ($table): $e');
      notifyListeners();
      return null;
    }
  }

  Future<void> _patchToSupabase(
    String table,
    String queryFilter,
    Map<String, dynamic> data,
  ) async {
    final String opId = await _enqueueWriteAheadOp(
      method: 'PATCH',
      table: table,
      queryFilter: queryFilter,
      data: data,
    );

    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      notifyListeners();
      return;
    }

    if (!_isOnline) {
      notifyListeners();
      return;
    }

    try {
      final res = await _patchWithSchemaFallback(table, queryFilter, data);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        debugPrint(
          'Supabase PATCH elutasítva ($table, ${res.statusCode}): ${res.body}',
        );
        if (res.statusCode == 401 ||
            res.statusCode == 403 ||
            res.statusCode == 408 ||
            res.statusCode == 429 ||
            res.statusCode >= 500) {
          _recordHttpConnectionError(res.statusCode, res.body);
          notifyListeners();
          return;
        }
        _recordFailedSyncOp(
          method: 'PATCH',
          table: table,
          queryFilter: queryFilter,
          statusCode: res.statusCode,
          responseBody: res.body,
        );
        await _dequeueWriteAheadOp(opId);
        notifyListeners();
        return;
      }
      await _dequeueWriteAheadOp(opId);
      _clearConnectionError();
    } catch (e) {
      _recordExceptionConnectionError(e);
      debugPrint('Supabase offline frissítés ($table): $e');
      notifyListeners();
    }
  }

  String? _resolveStatusFromHistoryLogs(
    List<Map<String, dynamic>>? logsForMac,
  ) {
    if (logsForMac == null || logsForMac.isEmpty) return null;
    for (final log in logsForMac) {
      final String ev = (log['event_type'] ?? '').toString().toLowerCase();
      final String desc = (log['description'] ?? '').toString().toLowerCase();
      if (ev == 'hans_protokoll') return 'flashing_red';
      if (ev == 'visszaeses_erosites_utan') return 'orange';
      if (ev == 'felerosites' || ev == 'anyasitas') return 'green';
      if (ev == 'anyacsere_jeloles' || ev == 'anyacsere') return 'red';
      if (ev == 'felszamolas') return 'yellow';
      if (ev == 'statusz_valtozas') {
        if (desc.contains('flashing_red')) return 'flashing_red';
        if (desc.contains('green') ||
            desc.contains('zöld') ||
            desc.contains('zold')) {
          return 'green';
        }
        if (desc.contains('yellow') ||
            desc.contains('sárga') ||
            desc.contains('sarga')) {
          return 'yellow';
        }
        if (desc.contains('orange') || desc.contains('narancs')) {
          return 'orange';
        }
        if (desc.contains('purple') || desc.contains('lila')) {
          return 'purple';
        }
        if (desc.contains('red') || desc.contains('piros')) {
          return 'red';
        }
      }
    }
    return null;
  }

  Future<void> _deleteFromSupabase(String table, String queryFilter) async {
    final String opId = await _enqueueWriteAheadOp(
      method: 'DELETE',
      table: table,
      queryFilter: queryFilter,
      data: const {},
    );

    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      notifyListeners();
      return;
    }

    if (!_isOnline) {
      notifyListeners();
      return;
    }

    try {
      final res = await _httpClient
          .delete(
            Uri.parse('$_supabaseUrl/rest/v1/$table?$queryFilter'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 4));

      if (res.statusCode < 200 || res.statusCode >= 300) {
        if (res.statusCode == 401 ||
            res.statusCode == 403 ||
            res.statusCode == 408 ||
            res.statusCode == 429 ||
            res.statusCode >= 500) {
          _recordHttpConnectionError(res.statusCode, res.body);
          notifyListeners();
          return;
        }
        _recordFailedSyncOp(
          method: 'DELETE',
          table: table,
          queryFilter: queryFilter,
          statusCode: res.statusCode,
          responseBody: res.body,
        );
        await _dequeueWriteAheadOp(opId);
        notifyListeners();
        return;
      }
      await _dequeueWriteAheadOp(opId);
      _clearConnectionError();
    } catch (e) {
      _recordExceptionConnectionError(e);
      debugPrint('Supabase offline törlés ($table): $e');
      notifyListeners();
    }
  }

  void _learnUnsupportedColumnsFromSampleRow(
    String table,
    Map<String, dynamic> sampleRow,
    Iterable<String> candidateColumns,
  ) {
    final existing = sampleRow.keys.map((k) => k.toString()).toSet();
    final unsupported = _unsupportedCols.putIfAbsent(table, () => <String>{});
    for (final col in candidateColumns) {
      if (!existing.contains(col)) {
        unsupported.add(col);
      }
    }
  }

  Future<void> syncWithSupabase() async {
    if (_startupLoadFuture != null) {
      await _startupLoadFuture;
    }
    if (_isSyncing) return;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      notifyListeners();
      return;
    }

    _isSyncing = true;
    _syncStatusText = 'Szinkronizáció a Supabase adatbázissal...';
    notifyListeners();

    try {
      resetUnsupportedColumnsCache();
      await _processOfflineQueue();
      unawaited(NtfyService.instance.fetchAllFromSupabase());
      await _syncWorkflowsFromSupabase();

      final Future<http.Response?> allBodiesFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/bodies?select=*&order=position_index.asc',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> queensFuture = _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/queens?select=*'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> openTreatmentsFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/treatments?select=*&is_completed=eq.false',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> pumpsFuture = _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/syrup_pumps?select=*'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> catalogsFuture = _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/catalogs?select=*'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> containersFuture = _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/honey_containers?select=*'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> honeyTypesFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/honey_types?select=*&is_active=eq.true&order=sort_order.asc,name.asc',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> framesFuture = _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/frames?select=*&order=code.asc'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> recentHistoryFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/history_logs?select=*&order=id.desc&limit=250',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> recentMetersFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/hive_meters?select=*&order=id.desc&limit=200',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final monitorsRes = await _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/monitors?select=*&order=mac_address.asc',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));

      if (monitorsRes.statusCode == 200) {
        _clearConnectionError();
        final List<dynamic> data = jsonDecode(monitorsRes.body);
        if (data.isNotEmpty && data.first is Map && _hives.isNotEmpty) {
          _learnUnsupportedColumnsFromSampleRow(
            'monitors',
            Map<String, dynamic>.from(data.first as Map),
            _buildMonitorPayload(_hives.first).keys,
          );
        }
        final Map<String, HiveData> existingHivesMap = {
          for (var h in _hives) h.id: h,
        };

        final Map<String, QueenData> queensById = {
          for (final q in _queens) q.id: q,
        };
        try {
          final http.Response? queensRes = await queensFuture;
          if (queensRes != null && queensRes.statusCode == 200) {
            final List<dynamic> qList = jsonDecode(queensRes.body);
            for (final qRow in qList) {
              if (qRow is Map) {
                final q = QueenData.fromJson(Map<String, dynamic>.from(qRow));
                if (q.id.isNotEmpty) {
                  queensById[q.id] = q;
                  final idx = _queens.indexWhere((eq) => eq.id == q.id);
                  if (idx >= 0) {
                    _queens[idx] = q;
                  } else {
                    _queens.add(q);
                  }
                }
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt queens lekérés hiba: $e');
        }

        try {
          final http.Response? trRes = await openTreatmentsFuture;
          if (trRes != null && trRes.statusCode == 200) {
            final List<dynamic> trList = jsonDecode(trRes.body);
            for (final tRow in trList) {
              if (tRow is Map) {
                final int? dbId = (tRow['id'] as num?)?.toInt();
                final String hMac = (tRow['monitor_mac'] ?? '').toString();
                final String title = (tRow['treatment_type'] ?? '').toString();
                if (hMac.isEmpty || title.isEmpty) continue;
                final ScheduledTask? localMatch = _scheduledTasks
                    .cast<ScheduledTask?>()
                    .firstWhere(
                      (et) =>
                          et != null &&
                          ((dbId != null && et.dbId == dbId) ||
                              (et.hiveId == hMac && et.title == title)),
                      orElse: () => null,
                    );
                if (localMatch != null) {
                  if (localMatch.dbId == null && dbId != null) {
                    localMatch.dbId = dbId;
                  }
                  if (localMatch.isCompleted && dbId != null) {
                    _patchToSupabase('treatments', 'id=eq.$dbId', {
                      'is_completed': true,
                      'updated_at': DateTime.now().toUtc().toIso8601String(),
                    });
                  }
                } else {
                  _scheduledTasks.add(
                    ScheduledTask(
                      dbId: dbId,
                      id: 'DB_TR_${dbId ?? title.hashCode}',
                      hiveId: hMac,
                      category: (tRow['category'] ?? 'kezeles').toString(),
                      title: title,
                      description: (tRow['notes'] ?? '').toString(),
                      scheduledDate:
                          DateTime.tryParse(
                            (tRow['scheduled_date'] ?? '').toString(),
                          ) ??
                          DateTime.now(),
                      isCompleted: tRow['is_completed'] == true,
                    ),
                  );
                }
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt treatments lekérés hiba: $e');
        }

        try {
          final http.Response? pumpsRes = await pumpsFuture;
          if (pumpsRes != null && pumpsRes.statusCode == 200) {
            final List<dynamic> pList = jsonDecode(pumpsRes.body);
            for (final pRow in pList) {
              if (pRow is Map) {
                final String pId = (pRow['id'] ?? '').toString();
                final double? lat = (pRow['latitude'] as num?)?.toDouble();
                final double? lng = (pRow['longitude'] as num?)?.toDouble();
                if (pId == _syrupPump.id || pId == 'PUMP_MAIN') {
                  if (lat != null && lng != null) {
                    _syrupPump.location = LatLng(lat, lng);
                  }
                  if (pRow['tank_level_percent'] is num) {
                    _syrupPump.tankLevelPercent =
                        (pRow['tank_level_percent'] as num).toDouble();
                  }
                  if (pRow['total_pumped_liters'] is num) {
                    _syrupPump.totalPumpedLiters =
                        (pRow['total_pumped_liters'] as num).toDouble();
                  }
                  if (pRow['is_interlocked'] is bool) {
                    _syrupPump.isPumpInterlocked =
                        pRow['is_interlocked'] as bool;
                  }
                  if (pRow['emergency_reason'] != null) {
                    _syrupPump.emergencyStopReason = pRow['emergency_reason']
                        .toString();
                  }
                  if (pRow['status'] is String &&
                      (pRow['status'] as String).isNotEmpty) {
                    final String pStatus = pRow['status'] as String;
                    _syrupPump.status = pStatus;
                    _syrupPump.isEnabled = pStatus != 'off';
                  }
                } else if (pId == _weatherStation.id &&
                    lat != null &&
                    lng != null) {
                  _weatherStation.location = LatLng(lat, lng);
                } else if (pId == _waterer.id) {
                  if (lat != null && lng != null) {
                    _waterer.location = LatLng(lat, lng);
                  }
                  if (pRow['tank_level_percent'] is num) {
                    _waterer.waterLevel = (pRow['tank_level_percent'] as num)
                        .toDouble();
                  }
                  if (pRow['is_interlocked'] is bool) {
                    _waterer.isInterlocked = pRow['is_interlocked'] as bool;
                  }
                }
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt syrup_pumps lekérés hiba: $e');
        }

        try {
          final http.Response? catRes = await catalogsFuture;
          if (catRes != null && catRes.statusCode == 200) {
            final List<dynamic> cList = jsonDecode(catRes.body);
            for (final cRow in cList) {
              if (cRow is Map) {
                final String code = (cRow['code'] ?? '').toString();
                final String category = (cRow['category'] ?? '').toString();
                if (code.isNotEmpty && category.isNotEmpty) {
                  customCatalogItems.removeWhere(
                    (c) => c['code'] == code && c['category'] == category,
                  );
                  customCatalogItems.add(Map<String, dynamic>.from(cRow));
                }
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt catalogs lekérés hiba: $e');
        }

        try {
          final http.Response? hcRes = await containersFuture;
          if (hcRes != null && hcRes.statusCode == 200) {
            final List<dynamic> hcList = jsonDecode(hcRes.body);
            for (final hcRow in hcList) {
              if (hcRow is Map) {
                final String cId = (hcRow['id'] ?? '').toString().trim();
                if (cId.isNotEmpty) {
                  final map = Map<String, dynamic>.from(hcRow);
                  final idx = honeyContainers.indexWhere((c) => c['id'] == cId);
                  if (idx >= 0) {
                    honeyContainers[idx] = map;
                  } else {
                    honeyContainers.add(map);
                  }
                }
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt honey_containers lekérés hiba: $e');
        }

        try {
          final http.Response? htRes = await honeyTypesFuture;
          if (htRes != null && htRes.statusCode == 200) {
            final List<dynamic> htList = jsonDecode(htRes.body);
            final List<String> fetched = [];
            for (final row in htList) {
              if (row is Map) {
                final String name = (row['name'] ?? '').toString().trim();
                if (name.isNotEmpty &&
                    !fetched.any((e) => e.toLowerCase() == name.toLowerCase())) {
                  fetched.add(name);
                }
              }
            }
            if (fetched.isNotEmpty) {
              _honeyTypes = fetched;
            }
          }
        } catch (e) {
          debugPrint('Kötegelt honey_types lekérés hiba: $e');
        }

        try {
          final http.Response? frRes = await framesFuture;
          if (frRes != null && frRes.statusCode == 200) {
            final List<dynamic> frList = jsonDecode(frRes.body);
            for (final row in frList) {
              if (row is Map) {
                final BeeFrame remote = BeeFrame.fromJson(
                  Map<String, dynamic>.from(row),
                );
                if (remote.nfcUid.isEmpty) continue;
                final int idx = frames.indexWhere(
                  (f) => f.nfcUid.toUpperCase() == remote.nfcUid.toUpperCase(),
                );
                if (idx >= 0) {
                  if (!frames[idx].updatedAt.isAfter(remote.updatedAt)) {
                    frames[idx] = remote;
                  }
                } else {
                  frames.add(remote);
                }
              }
            }
            frames.sort((a, b) => a.code.compareTo(b.code));
          }
        } catch (e) {
          debugPrint('Kötegelt frames lekérés hiba: $e');
        }

        final Map<String, List<dynamic>> bodiesByMac = {};
        try {
          final http.Response? allBodiesRes = await allBodiesFuture;
          if (allBodiesRes != null && allBodiesRes.statusCode == 200) {
            final List<dynamic> allBodies = jsonDecode(allBodiesRes.body);
            if (allBodies.isNotEmpty &&
                allBodies.first is Map &&
                _hives.isNotEmpty &&
                _hives.first.boxes.isNotEmpty) {
              _learnUnsupportedColumnsFromSampleRow(
                'bodies',
                Map<String, dynamic>.from(allBodies.first as Map),
                _buildBodyPayload(
                  _hives.first.id,
                  _hives.first.boxes.first,
                  1,
                ).keys,
              );
            }
            for (final bRow in allBodies) {
              final String bMac = (bRow['monitor_mac'] ?? '').toString();
              if (bMac.isNotEmpty) {
                bodiesByMac.putIfAbsent(bMac, () => []).add(bRow);
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt bodies lekérés hiba: $e');
        }

        final Map<String, List<Map<String, dynamic>>> historyByMac = {};
        try {
          http.Response? histRes = await recentHistoryFuture;
          if (histRes != null && histRes.statusCode == 400) {
            histRes = await _httpClient
                .get(
                  Uri.parse(
                    '$_supabaseUrl/rest/v1/history_logs?select=*&order=created_at.desc&limit=150',
                  ),
                  headers: _headers,
                )
                .timeout(const Duration(seconds: 4));
          }
          if (histRes != null && histRes.statusCode == 200) {
            final List<dynamic> histList = jsonDecode(histRes.body);
            _mergeRemoteHistoryLogs(histList);
            for (final hRow in histList) {
              if (hRow is Map) {
                final String hMac = (hRow['monitor_mac'] ?? '').toString();
                if (hMac.isNotEmpty) {
                  historyByMac
                      .putIfAbsent(hMac, () => [])
                      .add(Map<String, dynamic>.from(hRow));
                }
              }
            }
          }
        } catch (e) {
          debugPrint('Kötegelt history_logs lekérés hiba: $e');
        }

        final Map<String, Map<String, dynamic>> latestMeterByMac = {};
        try {
          http.Response? metersRes = await recentMetersFuture;
          if (metersRes != null && metersRes.statusCode == 400) {
            metersRes = await _httpClient
                .get(
                  Uri.parse(
                    '$_supabaseUrl/rest/v1/hive_meters?select=*&order=created_at.desc&limit=200',
                  ),
                  headers: _headers,
                )
                .timeout(const Duration(seconds: 4))
                .then<http.Response?>((r) => r, onError: (_) => null);
          }
          if (metersRes != null && metersRes.statusCode == 200) {
            final List<dynamic> meterList = jsonDecode(metersRes.body);
            _mergeRemoteHiveMeters(
              meterList,
              latestMeterByMacOut: latestMeterByMac,
            );
          }
        } catch (e) {
          debugPrint('Kötegelt hive_meters lekérés hiba: $e');
        }

        final List<HiveData> syncedHives = [];

        int index = 0;
        for (var row in data) {
          final String mac = row['mac_address'] ?? 'HIVE_01';
          final HiveData? prevHiveEarly = existingHivesMap[mac];
          final DateTime? dbUpdatedAt = row['updated_at'] != null
              ? DateTime.tryParse(row['updated_at'].toString())?.toUtc()
              : null;
          final DateTime? dbTowerUpdatedAt = row['tower_updated_at'] != null
              ? DateTime.tryParse(row['tower_updated_at'].toString())?.toUtc()
              : null;
          final DateTime? localStateAt = _userStateAt[mac];
          final DateTime? localTowerAt = _userTowerAt[mac];

          final bool hasPendingOfflineMonitorOp = _offlineQueue.any(
            (q) =>
                q['table'] == 'monitors' &&
                q['queryFilter']?.toString().contains(mac) == true,
          );
          final bool hasPendingOfflineTowerOp = _offlineQueue.any(
            (q) =>
                q['table'] == 'bodies' &&
                (q['queryFilter']?.toString().contains(mac) == true ||
                    (q['data'] is Map && q['data']['monitor_mac'] == mac)),
          );

          final bool isStateDirty = _stateDirtyHives.contains(mac);
          final bool isTowerDirty = _towerDirtyHives.contains(mac);
          final bool dbHasStateCols =
              row.containsKey('status') && row.containsKey('family_function');

          final bool preferLocalState =
              prevHiveEarly != null &&
              (isStateDirty ||
                  hasPendingOfflineMonitorOp ||
                  (!dbHasStateCols && _locallyPersistedHiveIds.contains(mac)) ||
                  (localStateAt != null &&
                      (dbUpdatedAt == null ||
                          !dbUpdatedAt.isAfter(localStateAt))));
          final bool preferLocalTower =
              prevHiveEarly != null &&
              prevHiveEarly.boxes.isNotEmpty &&
              (isTowerDirty ||
                  hasPendingOfflineTowerOp ||
                  (localTowerAt != null &&
                      (dbTowerUpdatedAt == null ||
                          !dbTowerUpdatedAt.isAfter(localTowerAt))));

          final String rawName = preferLocalState
              ? prevHiveEarly.name
              : (row['hive_number'] ?? 'Család ($mac)').toString();
          final String name = sanitizeHiveDisplayName(rawName);
          final double swarmIdx = preferLocalState
              ? prevHiveEarly.swarmIndex
              : ((row['swarm_index'] as num?)?.toDouble() ?? 0.0);
          final String feedingMode = preferLocalState
              ? prevHiveEarly.feedingMode
              : (row['feeding_mode'] ?? 'off').toString();
          final double feedingMaxLiters = preferLocalState
              ? prevHiveEarly.feedingMaxLiters
              : ((row['feeding_max_liters'] as num?)?.toDouble() ?? 1.0);
          final int feedingIntervalHours = preferLocalState
              ? prevHiveEarly.feedingIntervalHours
              : ((row['feeding_interval_hours'] as num?)?.toInt() ?? 6);
          final int feedingIntervalDays = preferLocalState
              ? prevHiveEarly.feedingIntervalDays
              : ((row['feeding_interval_days'] as num?)?.toInt() ?? 1);
          final int feedingStopSunsetMin = preferLocalState
              ? prevHiveEarly.feedingStopBeforeSunsetMinutes
              : ((row['feeding_stop_sunset_min'] as num?)?.toInt() ?? 90);
          final double feedingPortionLiters = preferLocalState
              ? prevHiveEarly.feedingPortionLiters
              : ((row['feeding_portion_liters'] as num?)?.toDouble() ?? 0.2);
          final DateTime? feedingFromDate = preferLocalState
              ? prevHiveEarly.feedingFromDate
              : (row['feeding_from_date'] != null
                  ? DateTime.tryParse(row['feeding_from_date'].toString())
                      ?.toLocal()
                  : prevHiveEarly?.feedingFromDate);
          final DateTime? feedingUntilDate = preferLocalState
              ? prevHiveEarly.feedingUntilDate
              : (row['feeding_until_date'] != null
                  ? DateTime.tryParse(row['feeding_until_date'].toString())
                      ?.toLocal()
                  : prevHiveEarly?.feedingUntilDate);
          final bool antiRobbing = preferLocalState
              ? prevHiveEarly.antiRobbing
              : ((row['anti_robbing'] as bool?) ??
                  prevHiveEarly?.antiRobbing ??
                  true);
          final double feederLevelPercent = preferLocalState
              ? prevHiveEarly.feederLevelPercent
              : ((row['feeder_level_percent'] as num?)?.toDouble() ?? 45.0);
          final int feederCalibEmptyMm = preferLocalState
              ? prevHiveEarly.feederCalibEmptyMm
              : ((row['feeder_calib_empty_mm'] as num?)?.toInt() ?? 200);
          final int feederCalibFullMm = preferLocalState
              ? prevHiveEarly.feederCalibFullMm
              : ((row['feeder_calib_full_mm'] as num?)?.toInt() ?? 30);
          final int feederRawDistanceMm = preferLocalState
              ? prevHiveEarly.feederRawDistanceMm
              : ((row['feeder_raw_distance_mm'] as num?)?.toInt() ?? 120);

          List<BoxElement> loadedBoxes = [];
          if (existingHivesMap.containsKey(mac) &&
              existingHivesMap[mac]!.boxes.isNotEmpty) {
            loadedBoxes = List<BoxElement>.from(existingHivesMap[mac]!.boxes);
          } else {
            loadedBoxes = [
              BoxElement(
                name: 'Aljdeszka',
                code: '${mac}_BOT',
                type: 'bottom',
                size: 'bottom',
                isActive: false,
              ),
              BoxElement(
                name: 'Fészekfiók',
                code: '${mac}_BROOD',
                type: 'brood_box',
                size: 'hunor',
                status: 'green',
              ),
            ];
          }

          final List<dynamic>? bodiesData = bodiesByMac[mac];
          if (!preferLocalTower && bodiesData != null && bodiesData.isNotEmpty) {
            loadedBoxes.clear();
            for (var bRow in bodiesData) {
              String rawFunc =
                  (bRow['body_function'] ?? bRow['function'] ?? 'honey')
                      .toString()
                      .trim();
              final String f = rawFunc.toLowerCase();
              String bFunc = rawFunc;
              String bName = 'Kaptárelem';

              if (f == 'bottom' ||
                  f == 'alj' ||
                  f == 'aljdeszka' ||
                  f == '15' ||
                  f.contains('alj')) {
                bFunc = 'bottom';
                bName = 'Aljdeszka';
              } else if (f == 'pollen_trap' ||
                  f == 'pollen' ||
                  f == 'viragpor' ||
                  f == 'virágpor' ||
                  f == '11' ||
                  f.contains('pollen') ||
                  f.contains('virágpor') ||
                  f.contains('viragpor')) {
                bFunc = 'pollen_trap';
                bName = 'Pollengyűjtő';
              } else if (f == 'propolis_grid' ||
                  f == 'propolis' ||
                  f == '14' ||
                  f.contains('propolisz')) {
                bFunc = 'propolis_grid';
                bName = 'Propoliszháló';
              } else if (f == 'feeder' ||
                  f == 'roof_feeder' ||
                  f == 'tetoeteto' ||
                  f.contains('etet') ||
                  f == '10') {
                bFunc = 'feeder';
                bName = 'Tetőetető';
              } else if (f == 'escapement' ||
                  f == 'szokteto' ||
                  f == 'szöktető' ||
                  f.contains('szöktet') ||
                  f.contains('szoktet') ||
                  f == '13') {
                bFunc = 'escapement';
                bName = 'Szöktető';
              } else if (f == 'vent' ||
                  f == 'szellozo' ||
                  f == 'szellőző' ||
                  f.contains('szellőz') ||
                  f.contains('szelloz') ||
                  f == '12') {
                bFunc = 'vent';
                bName = 'Szellőző';
              } else if (f == 'roof' ||
                  f == 'teto' ||
                  f == 'tető' ||
                  f == 'dekli' ||
                  f.contains('dekli') ||
                  f.contains('fedő')) {
                bFunc = 'roof';
                bName = 'Tető';
              } else if (f == 'treatment_strip' || f.contains('kezel')) {
                bFunc = 'treatment_strip';
                bName = 'Kezelőlap hordozó';
              } else if (f == 'queen_excluder' ||
                  f.contains('anyarács') ||
                  f.contains('anyaracs') ||
                  f.contains('excluder')) {
                bFunc = 'queen_excluder';
                bName = 'Anyarács';
              } else if (f == 'brood_box' ||
                  f == 'broodbox' ||
                  f == 'nest' ||
                  f == '8' ||
                  f.contains('fészek') ||
                  f.contains('feszek')) {
                bFunc = 'brood_box';
                bName = 'Fészekfiók';
              } else if (f == 'wet_cleaning' ||
                  f == 'cleaning_super' ||
                  f.contains('kinyalat') ||
                  f.contains('kitakarít') ||
                  f.contains('kitakarit')) {
                bFunc = 'wet_cleaning';
                bName = 'Kinyalatandó fiók';
              } else if (f == 'comb_builder' ||
                  f.contains('lépépít') ||
                  f.contains('lepepit')) {
                bFunc = 'comb_builder';
                bName = 'Lépépítő';
              } else if (f == 'demaree' ||
                  f.contains('szaporít') ||
                  f.contains('szaporit')) {
                bFunc = 'demaree';
                bName = 'Szaporító (Demaree)';
              } else if (f == 'honey' ||
                  f == 'mez' ||
                  f == 'mezter' ||
                  f == 'méztér' ||
                  f == '9' ||
                  f.contains('méz') ||
                  f.contains('mez') ||
                  f.contains('honey')) {
                bFunc = 'honey';
                bName = 'Méztér';
              } else {
                bFunc = rawFunc;
                bName =
                    (bRow['name'] != null &&
                        bRow['name'].toString().trim().isNotEmpty &&
                        bRow['name'].toString().toLowerCase() != 'elem')
                    ? bRow['name'].toString()
                    : (rawFunc.isNotEmpty && rawFunc != 'elem'
                          ? rawFunc
                          : 'Kiegészítő elem');
              }

              final int? bodyDbId = (bRow['id'] as num?)?.toInt();
              final String rawBodyType =
                  (bRow['body_type'] ?? bRow['size'] ?? '').toString().trim();
              final String rawRowName = (bRow['name'] ?? '').toString().trim();
              String bType = rawBodyType;
              if (bType.isEmpty && existingHivesMap.containsKey(mac)) {
                for (final prevBox in existingHivesMap[mac]!.boxes) {
                  if (bodyDbId != null &&
                      prevBox.dbId == bodyDbId &&
                      prevBox.size.trim().isNotEmpty) {
                    bType = prevBox.size.trim();
                    break;
                  }
                }
              }
              if (bType.isEmpty) {
                bType = rawFunc == '9' ? 'fel_dadant' : 'dadant';
              } else if (rawFunc == '9' && bType.toLowerCase() == 'dadant') {
                bType = 'fel_dadant';
              }
              if (!isHalfBoxSize(bType) &&
                  isHalfBoxSize('', name: rawRowName, type: rawFunc)) {
                final lowerSys = bType.toLowerCase();
                if (lowerSys.contains('nb')) {
                  bType = 'fel_nb';
                } else if (lowerSys.contains('lang')) {
                  bType = 'fel_langstroth';
                } else {
                  bType = 'fel_dadant';
                }
              }
              final bool isActive =
                  bRow['is_active'] ?? (bFunc == 'escapement');
              final int? posIndex = (bRow['position_index'] as num?)?.toInt();

              final DateTime? dbUpdatedAt = bRow['updated_at'] != null
                  ? DateTime.tryParse(bRow['updated_at'].toString())?.toUtc()
                  : null;

              DateTime? resolvedStatusUpdatedAt;
              final dynamic rawStatusTs =
                  bRow['status_updated_at'] ??
                  bRow['started_at'] ??
                  (bFunc == 'escapement'
                      ? (bRow['created_at'] ?? bRow['updated_at'])
                      : (isActive &&
                                (bFunc == 'bottom' || bFunc == 'pollen_trap')
                            ? (bRow['updated_at'] ?? bRow['created_at'])
                            : null));
              if (rawStatusTs != null &&
                  rawStatusTs.toString().trim().isNotEmpty) {
                resolvedStatusUpdatedAt = DateTime.tryParse(
                  rawStatusTs.toString(),
                )?.toLocal();
              }
              if (resolvedStatusUpdatedAt == null &&
                  existingHivesMap.containsKey(mac)) {
                for (final prevBox in existingHivesMap[mac]!.boxes) {
                  if ((bodyDbId != null && prevBox.dbId == bodyDbId) ||
                      prevBox.type == bFunc) {
                    if (prevBox.statusUpdatedAt != null &&
                        (bFunc == 'escapement' || isActive)) {
                      resolvedStatusUpdatedAt = prevBox.statusUpdatedAt;
                    }
                    break;
                  }
                }
              }

              final String resolvedBoxCode =
                  (bRow['code'] != null &&
                      bRow['code'].toString().trim().isNotEmpty)
                  ? bRow['code'].toString().trim()
                  : '${mac}_${bFunc.toUpperCase()}';
              final String? resolvedSecondaryCode =
                  (bRow['secondary_code'] != null &&
                      bRow['secondary_code'].toString().trim().isNotEmpty)
                  ? bRow['secondary_code'].toString().trim()
                  : null;
              final String resolvedBoxStatus =
                  (bRow['status'] != null &&
                      bRow['status'].toString().trim().isNotEmpty)
                  ? bRow['status'].toString().trim()
                  : 'green';
              final bool resolvedBoxQuarantined =
                  (bRow['is_quarantined'] as bool?) ??
                  (resolvedBoxStatus == 'quarantine');

              loadedBoxes.add(
                BoxElement(
                  dbId: bodyDbId,
                  name: bName,
                  code: resolvedBoxCode,
                  secondaryCode: resolvedSecondaryCode,
                  type: bFunc,
                  size: bType,
                  isActive: isActive,
                  isQuarantined: resolvedBoxQuarantined,
                  status: resolvedBoxStatus,
                  positionIndex: posIndex,
                  statusUpdatedAt: resolvedStatusUpdatedAt,
                  updatedAt: dbUpdatedAt,
                ),
              );
            }
          }

          final prevHive = existingHivesMap[mac];
          final String? dbFamilyFunction =
              (row['family_function'] ??
                      row['familyFunction'] ??
                      row['function'])
                  ?.toString()
                  .trim();
          final bool familyFunctionUnsupported =
              _unsupportedCols['monitors']?.contains('family_function') == true;
          final String familyFunction =
              ((preferLocalState || familyFunctionUnsupported) &&
                      prevHive != null)
              ? prevHive.familyFunction
              : ((dbFamilyFunction != null && dbFamilyFunction.isNotEmpty)
                    ? dbFamilyFunction
                    : (prevHive?.familyFunction ??
                          (name.toLowerCase().contains('méz') ||
                                  mac.endsWith('01')
                              ? 'méz'
                              : 'gyujto_mez')));
          if (prevHive != null &&
              prevHive.familyFunction != familyFunction) {
            debugPrint(
              '⚠️ Családfunkció felülírva a Supabase szinkron által ($mac): '
              '${prevHive.familyFunction} -> $familyFunction '
              '(preferLocalState=$preferLocalState, isStateDirty=$isStateDirty, '
              'localStateAt=$localStateAt, dbUpdatedAt=$dbUpdatedAt)',
            );
          }

          if (!loadedBoxes.any((b) => isBottomBox(b))) {
            loadedBoxes.insert(
              0,
              BoxElement(
                name: 'Aljdeszka',
                code: '${mac}_BOT',
                type: 'bottom',
                size: 'bottom',
                isActive: false,
              ),
            );
          }
          if (!loadedBoxes.any((b) => isRoofBox(b))) {
            loadedBoxes.add(
              BoxElement(
                name: 'Tető',
                code: '${mac}_ROOF',
                type: 'roof',
                size: 'dadant',
                isActive: false,
              ),
            );
          }

          final bool originallyMissingBrood = !loadedBoxes.any(
            (b) => b.type == 'brood_box' || b.type == 'nest',
          );

          final removedDupExcluders = _deduplicateQueenExcluders(loadedBoxes);
          for (final dup in removedDupExcluders) {
            if (dup.dbId != null &&
                _supabaseUrl.isNotEmpty &&
                _supabaseAnonKey.isNotEmpty) {
              _deleteFromSupabase('bodies', 'id=eq.${dup.dbId}');
            }
          }
          sortHiveBoxes(loadedBoxes);

          final bool hasFeederOnHive = loadedBoxes.any(
            (b) =>
                b.type == 'feeder' ||
                b.type == 'roof_feeder' ||
                b.name.toLowerCase().contains('etet'),
          );
          final bool isTankHealthy =
              _syrupPump.isEnabled &&
              !_syrupPump.isPumpInterlocked &&
              _syrupPump.status != 'blinking_red' &&
              _syrupPump.tankLevelPercent > 10.0;

          double effectiveFeederLevel = (preferLocalState && prevHive != null)
              ? prevHive.feederLevelPercent
              : feederLevelPercent;
          String effectiveFeedingMode = (preferLocalState && prevHive != null)
              ? prevHive.feedingMode
              : feedingMode;
          String? pairedTank = (preferLocalState && prevHive != null)
              ? prevHive.pairedTankId
              : (hasFeederOnHive ? _syrupPump.name : null);
          bool isAutoPaired = (preferLocalState && prevHive != null)
              ? prevHive.isAutoPaired
              : (hasFeederOnHive && isTankHealthy);

          if (!hasFeederOnHive) {
            effectiveFeedingMode = 'off';
            effectiveFeederLevel = 0.0;
            pairedTank = null;
            isAutoPaired = false;
            _syrupPump.pairedHiveNames.remove(name);
          } else if (isTankHealthy && !preferLocalState) {
            if (effectiveFeederLevel <= 5.0) {
              effectiveFeederLevel = 60.0;
            }
            if (effectiveFeedingMode.isEmpty &&
                row['feeding_mode'] == null &&
                !_locallyPersistedHiveIds.contains(mac)) {
              effectiveFeedingMode = 'auto_stim';
            }
            if (!_syrupPump.pairedHiveNames.contains(name)) {
              _syrupPump.pairedHiveNames.add(name);
            }
          }

          final String? dbStatus = row['status']?.toString().trim();
          final String? historyStatus = _resolveStatusFromHistoryLogs(
            historyByMac[mac],
          );
          final bool hasPendingOfflineStatusPatch = hasPendingOfflineMonitorOp;
          final String fallbackStatus = swarmIdx >= 70.0
              ? 'purple'
              : (originallyMissingBrood ? 'yellow' : 'green');
          String resolvedStatus;
          if (preferLocalState && prevHive != null) {
            resolvedStatus = prevHive.status;
          } else if (hasPendingOfflineStatusPatch && prevHive != null) {
            resolvedStatus = prevHive.status;
          } else if (dbStatus != null && dbStatus.isNotEmpty) {
            resolvedStatus = dbStatus;
          } else if (historyStatus != null && historyStatus.isNotEmpty) {
            resolvedStatus = historyStatus;
          } else if (prevHive != null &&
              _locallyPersistedHiveIds.contains(mac)) {
            resolvedStatus = prevHive.status;
          } else {
            resolvedStatus = fallbackStatus;
          }

          final DateTime? dbLastStrengthenedAt =
              (preferLocalState && prevHive != null)
              ? prevHive.lastStrengthenedAt
              : (row['last_strengthened_at'] != null
                    ? DateTime.tryParse(
                        row['last_strengthened_at'].toString(),
                      )?.toLocal()
                    : prevHive?.lastStrengthenedAt);
          final int dbStrengtheningCount =
              (preferLocalState && prevHive != null)
              ? prevHive.strengtheningCount
              : ((row['strengthening_count'] as num?)?.toInt() ??
                    prevHive?.strengtheningCount ??
                    0);
          final bool dbHasRelapsed = (preferLocalState && prevHive != null)
              ? prevHive.hasRelapsedAfterStrengthening
              : ((row['has_relapsed'] as bool?) ??
                    prevHive?.hasRelapsedAfterStrengthening ??
                    false);
          final String? dbRelapseReason = (preferLocalState && prevHive != null)
              ? prevHive.relapseReason
              : (row['relapse_reason']?.toString() ?? prevHive?.relapseReason);

          final String? protocol = (preferLocalState && prevHive != null)
              ? prevHive.protocol
              : (row['protocol']?.toString() ?? prevHive?.protocol);
          final bool isHansHive =
              protocol?.toLowerCase() == 'hans' ||
              familyFunction.toLowerCase() == 'hans';

          if (isHansHive) {
            resolvedStatus = 'flashing_red';
            effectiveFeedingMode = 'off';
            isAutoPaired = false;
            pairedTank = null;
            _syrupPump.pairedHiveNames.remove(name);
            for (final b in loadedBoxes) {
              b.status = 'flashing_red';
              b.isQuarantined = true;
              if (b.type == 'pollen_trap' || b.type == 'bottom') {
                b.isActive = false;
              }
            }
          }
          final double dailyVarroa = (preferLocalState && prevHive != null)
              ? prevHive.dailyVarroaDrop
              : ((row['daily_varroa_drop'] as num?)?.toDouble() ??
                    prevHive?.dailyVarroaDrop ??
                    0.0);
          final double syrupLiters = (preferLocalState && prevHive != null)
              ? prevHive.syrupLiters
              : ((row['syrup_liters'] as num?)?.toDouble() ??
                    prevHive?.syrupLiters ??
                    0.0);
          final double? resolvedWeightAtStrengthening =
              (preferLocalState && prevHive != null)
              ? prevHive.weightAtStrengthening
              : (_validPositiveSensor(row['weight_at_strengthening']) ??
                    prevHive?.weightAtStrengthening);

          final latestMeter = latestMeterByMac[mac];
          final double? rawTiltDeg =
              (latestMeter?['tilt_deg'] as num?)?.toDouble() ??
              (latestMeter?['tilt'] as num?)?.toDouble() ??
              (row['tilt_deg'] as num?)?.toDouble();
          final bool telemetryTilted =
              latestMeter?['is_tilted'] == true ||
              row['is_tilted'] == true ||
              (rawTiltDeg != null && rawTiltDeg.abs() >= 25.0);
          if (telemetryTilted) {
            final String tiltKey = 'TILT_$mac';
            if (!ackKeys.contains(tiltKey) &&
                !pendingAppAlerts.any((a) => a.id == tiltKey)) {
              pendingAppAlerts.insert(
                0,
                AppAlertEvent(
                  id: tiltKey,
                  category: 'hive_tilt',
                  title: '🚨 KAPTÁR BORULÁS / DŐLÉS: $name',
                  message:
                      'A(z) $name szenzora kritikus dőlést (${(rawTiltDeg ?? 45.0).toStringAsFixed(0)}°) jelzett! Azonnali helyszíni ellenőrzés szükséges!',
                  hiveId: mac,
                  hiveName: name,
                  createdAt: DateTime.now(),
                ),
              );
            }
          }
          final DateTime? latestMeterTs = latestMeter?['created_at'] != null
              ? DateTime.tryParse(
                  latestMeter!['created_at'].toString(),
                )?.toLocal()
              : null;
          final DateTime? localCutoffLocal = localStateAt?.toLocal();
          final bool meterIsNewerThanStrengthening =
              (dbLastStrengthenedAt == null ||
                  (latestMeterTs != null &&
                      latestMeterTs.isAfter(dbLastStrengthenedAt))) &&
              (!preferLocalState ||
                  (latestMeterTs != null &&
                      localCutoffLocal != null &&
                      latestMeterTs.isAfter(localCutoffLocal)));

          double temp =
              (meterIsNewerThanStrengthening
                  ? _validPositiveSensor(latestMeter?['inner_temp'])
                  : null) ??
              ((preferLocalState && prevHive != null)
                  ? _validPositiveSensor(prevHive.temp)
                  : (_validPositiveSensor(row['temp']) ??
                        _validPositiveSensor(row['temperature']))) ??
              _validPositiveSensor(prevHive?.temp) ??
              34.5;
          final double resolvedHumidity =
              (meterIsNewerThanStrengthening
                  ? _validPositiveSensor(latestMeter?['humidity'])
                  : null) ??
              ((preferLocalState && prevHive != null)
                  ? _validPositiveSensor(prevHive.humidity)
                  : _validPositiveSensor(row['humidity'])) ??
              _validPositiveSensor(prevHive?.humidity) ??
              60.0;
          double resolvedZcr =
              (meterIsNewerThanStrengthening
                  ? _validPositiveSensor(latestMeter?['noise'])
                  : null) ??
              ((preferLocalState && prevHive != null)
                  ? _validPositiveSensor(prevHive.zcr)
                  : _validPositiveSensor(row['zcr'])) ??
              _validPositiveSensor(prevHive?.zcr) ??
              3800.0;
          double weight =
              (meterIsNewerThanStrengthening
                  ? _validPositiveSensor(latestMeter?['weight'])
                  : null) ??
              ((preferLocalState && prevHive != null)
                  ? _validPositiveSensor(prevHive.weight)
                  : _validPositiveSensor(row['weight'])) ??
              _validPositiveSensor(prevHive?.weight) ??
              35.0;

          if (dbLastStrengthenedAt != null &&
              !meterIsNewerThanStrengthening &&
              !dbHasRelapsed) {
            if (resolvedWeightAtStrengthening != null &&
                weight < resolvedWeightAtStrengthening) {
              weight = resolvedWeightAtStrengthening;
            }
            if (temp < 33.5 || temp > 36.0) {
              temp = _validPositiveSensor(prevHive?.temp) != null &&
                      prevHive!.temp >= 33.5 &&
                      prevHive.temp <= 36.0
                  ? prevHive.temp
                  : 34.5;
            }
            if (resolvedZcr < 3000.0 || resolvedZcr > 4200.0) {
              resolvedZcr = _validPositiveSensor(prevHive?.zcr) != null &&
                      prevHive!.zcr >= 3000.0 &&
                      prevHive.zcr <= 4200.0
                  ? prevHive.zcr
                  : 3650.0;
            }
          }
          final String notes = (row['notes'] ?? row['comment'] ?? '')
              .toString();

          final double? dbLat = (row['latitude'] as num?)?.toDouble();
          final double? dbLng = (row['longitude'] as num?)?.toDouble();
          final bool hasValidDbCoords =
              dbLat != null &&
              dbLng != null &&
              (dbLat.abs() > 0.001 || dbLng.abs() > 0.001);
          final LatLng resolvedLocation = (preferLocalState && prevHive != null)
              ? prevHive.location
              : (hasValidDbCoords
                    ? LatLng(dbLat, dbLng)
                    : (prevHive?.location ??
                          _defaultGridLocationForHive(mac, index)));

          final double resolvedEntranceHeading =
              (preferLocalState && prevHive != null)
              ? (prevHive.entranceHeading ?? 180.0)
              : ((row['entrance_heading'] as num?)?.toDouble() ??
                    prevHive?.entranceHeading ??
                    180.0);

          EvaluationData mergedEvaluation;
          if (preferLocalState && prevHive != null) {
            mergedEvaluation = prevHive.evaluation;
          } else {
            final dynamic rawEval = row['evaluation'];
            if (rawEval is Map && rawEval.isNotEmpty) {
              mergedEvaluation = EvaluationData.fromJson(
                Map<String, dynamic>.from(rawEval),
              );
            } else if (rawEval is String && rawEval.trim().startsWith('{')) {
              try {
                mergedEvaluation = EvaluationData.fromJson(
                  Map<String, dynamic>.from(jsonDecode(rawEval) as Map),
                );
              } catch (_) {
                mergedEvaluation =
                    prevHive?.evaluation ?? EvaluationData(notes: notes);
              }
            } else {
              mergedEvaluation =
                  prevHive?.evaluation ?? EvaluationData(notes: notes);
            }
            if (mergedEvaluation.notes.trim().isEmpty &&
                notes.trim().isNotEmpty) {
              mergedEvaluation.notes = notes;
            }
          }

          List<String> resolvedDiseases = [];
          if (preferLocalState && prevHive != null) {
            resolvedDiseases = List<String>.from(prevHive.reportedDiseases);
          } else {
            final dynamic rawDiseases = row['reported_diseases'];
            if (rawDiseases is List) {
              resolvedDiseases = rawDiseases
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList();
            } else if (rawDiseases is String &&
                rawDiseases.trim().startsWith('[')) {
              try {
                resolvedDiseases = (jsonDecode(rawDiseases) as List)
                    .map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList();
              } catch (_) {
                resolvedDiseases = const [];
              }
            } else if (!row.containsKey('reported_diseases') &&
                prevHive != null) {
              resolvedDiseases = List<String>.from(prevHive.reportedDiseases);
            }
          }

          final String? dbQueenId = row['queen_id']?.toString().trim();
          final QueenData? resolvedQueen =
              (preferLocalState && prevHive != null)
              ? prevHive.queen
              : ((dbQueenId != null && dbQueenId.isNotEmpty)
                    ? (queensById[dbQueenId] ??
                          prevHive?.queen ??
                          QueenData(
                            id: dbQueenId,
                            origin: 'Regisztrált anya',
                            vintage: '${DateTime.now().year}',
                          ))
                    : (row.containsKey('queen_id') ? null : prevHive?.queen));

          final bool dbHasQueenRepCol = row.containsKey(
            'queen_replacement_state',
          );
          final bool dbHasLockedUntilCol = row.containsKey('locked_until');

          String? resolvedQueenRepState = (preferLocalState && prevHive != null)
              ? prevHive.queenReplacementState
              : (dbHasQueenRepCol
                    ? row['queen_replacement_state']?.toString()
                    : prevHive?.queenReplacementState);
          DateTime? resolvedQueenIntroAt =
              (preferLocalState && prevHive != null)
              ? prevHive.queenIntroducedAt
              : (row['queen_introduced_at'] != null
                    ? DateTime.tryParse(
                        row['queen_introduced_at'].toString(),
                      )?.toLocal()
                    : (dbHasQueenRepCol ? null : prevHive?.queenIntroducedAt));
          DateTime? resolvedLockedUntil = (preferLocalState && prevHive != null)
              ? prevHive.lockedUntil
              : (row['locked_until'] != null
                    ? DateTime.tryParse(
                        row['locked_until'].toString(),
                      )?.toLocal()
                    : (dbHasLockedUntilCol ? null : prevHive?.lockedUntil));
          String? resolvedLockReason = (preferLocalState && prevHive != null)
              ? prevHive.lockReason
              : (row['lock_reason']?.toString() ??
                    (dbHasLockedUntilCol ? null : prevHive?.lockReason));

          final List<Map<String, dynamic>>? macLogs = historyByMac[mac];
          if (!preferLocalState &&
              !dbHasQueenRepCol &&
              macLogs != null &&
              macLogs.isNotEmpty) {
            bool lockExplicitlyCleared = false;
            for (final logRow in macLogs) {
              final String ev = (logRow['event_type'] ?? '')
                  .toString()
                  .toLowerCase();
              final String desc = (logRow['description'] ?? '')
                  .toString()
                  .toLowerCase();
              if (ev == 'lakat_feloldas') {
                lockExplicitlyCleared = true;
                resolvedLockedUntil = null;
                resolvedLockReason = null;
                continue;
              }
              if (ev == 'anyacsere_visszavonas' ||
                  ev == 'felszamolas' ||
                  (ev == 'feladat_kesz' &&
                      desc.contains('anyásítás vizsgálata'))) {
                resolvedQueenRepState = null;
                resolvedLockedUntil = null;
                resolvedLockReason = null;
                break;
              }
              if (ev == 'anyasitas' ||
                  ev == 'anyacsere' ||
                  ev == 'anyacsere_jeloles') {
                final DateTime? evAt = logRow['created_at'] != null
                    ? DateTime.tryParse(
                        logRow['created_at'].toString(),
                      )?.toLocal()
                    : null;
                if (ev == 'anyacsere_jeloles') {
                  resolvedQueenRepState = 'needs_replacement';
                } else if (ev == 'anyacsere') {
                  resolvedQueenRepState = 'queen_removed';
                } else if (ev == 'anyasitas' &&
                    desc.contains('kirágósra állítva')) {
                  resolvedQueenRepState = 'introduced_chewout';
                  resolvedQueenIntroAt ??= evAt;
                  if (!lockExplicitlyCleared && evAt != null) {
                    final calcLock = evAt.add(
                      Duration(hours: queenChewoutLockHours),
                    );
                    if (calcLock.isAfter(DateTime.now())) {
                      resolvedLockedUntil ??= calcLock;
                      resolvedLockReason ??=
                          'Új anya kirágósra adva (Ne nyúlj hozzá!)';
                    }
                  }
                  _scheduledTasks.removeWhere(
                    (t) =>
                        t.hiveId == mac &&
                        !t.isCompleted &&
                        (t.title.contains('Anyakalitka') ||
                            t.title.contains('kirágósra állítása')),
                  );
                } else if (ev == 'anyasitas' &&
                    desc.contains('szoktatósra beadva')) {
                  resolvedQueenRepState = 'introduced_cage';
                  resolvedQueenIntroAt ??= evAt;
                }
                break;
              }
            }
          }
          final bool resolvedAcousticSentinel =
              (preferLocalState && prevHive != null)
              ? prevHive.isAcousticSentinelActive
              : ((row['acoustic_sentinel_active'] as bool?) ??
                    prevHive?.isAcousticSentinelActive ??
                    false);
          final int resolvedAcousticInterval =
              (preferLocalState && prevHive != null)
              ? prevHive.acousticSampleIntervalMinutes
              : ((row['acoustic_sample_interval_min'] as num?)?.toInt() ??
                    prevHive?.acousticSampleIntervalMinutes ??
                    60);

          final bool dbDemareeFromBodies = loadedBoxes.any(
            (b) => b.type.toLowerCase() == 'demaree',
          );
          final bool resolvedIsDemaree = (preferLocalTower && prevHive != null)
              ? prevHive.isDemaree
              : (dbDemareeFromBodies ||
                    (prevHive?.isDemaree ?? false) ||
                    (protocol?.toLowerCase().contains('demaree') == true) ||
                    familyFunction.toLowerCase().contains('szapor'));

          if (prevHive != null) {
            prevHive.name = name;
            prevHive.location = resolvedLocation;
            prevHive.status = resolvedStatus;
            prevHive.entranceHeading = resolvedEntranceHeading;
            prevHive.familyFunction = familyFunction;
            prevHive.protocol = protocol;
            prevHive.dailyVarroaDrop = dailyVarroa;
            prevHive.syrupLiters = syrupLiters;
            prevHive.temp = temp;
            prevHive.humidity = resolvedHumidity;
            prevHive.extTemp = _weatherStation.temp;
            prevHive.extHumidity = _weatherStation.humidity;
            prevHive.weight = weight;
            prevHive.batteryVoltage = 4.1;
            prevHive.zcr = resolvedZcr;
            prevHive.swarmIndex = swarmIdx;
            prevHive.feedingMode = effectiveFeedingMode;
            prevHive.feedingMaxLiters = feedingMaxLiters;
            prevHive.feedingIntervalHours = feedingIntervalHours;
            prevHive.feedingIntervalDays = feedingIntervalDays;
            prevHive.feedingStopBeforeSunsetMinutes = feedingStopSunsetMin;
            prevHive.feedingPortionLiters = feedingPortionLiters;
            prevHive.feedingFromDate = feedingFromDate;
            prevHive.feedingUntilDate = feedingUntilDate;
            prevHive.antiRobbing = antiRobbing;
            prevHive.feederLevelPercent = effectiveFeederLevel;
            prevHive.feederCalibEmptyMm = feederCalibEmptyMm;
            prevHive.feederCalibFullMm = feederCalibFullMm;
            prevHive.feederRawDistanceMm = feederRawDistanceMm;
            prevHive.pairedTankId = preferLocalState
                ? pairedTank
                : ((row['paired_tank_id']?.toString()) ?? pairedTank);
            prevHive.isAutoPaired = preferLocalState
                ? isAutoPaired
                : ((row['is_auto_paired'] as bool?) ?? isAutoPaired);
            prevHive.boxes = loadedBoxes;
            prevHive.isDemaree = resolvedIsDemaree;
            prevHive.applyPositionalBoxRoles();
            prevHive.serverConnection = 'Supabase OK';
            prevHive.queen = resolvedQueen;
            prevHive.queenReplacementState = resolvedQueenRepState;
            prevHive.queenIntroducedAt = resolvedQueenIntroAt;
            prevHive.lockedUntil = resolvedLockedUntil;
            prevHive.lockReason = resolvedLockReason;
            prevHive.isAcousticSentinelActive = resolvedAcousticSentinel;
            prevHive.acousticSampleIntervalMinutes = resolvedAcousticInterval;
            prevHive.lastStrengthenedAt = dbLastStrengthenedAt;
            prevHive.strengtheningCount = dbStrengtheningCount;
            prevHive.weightAtStrengthening = resolvedWeightAtStrengthening;
            prevHive.hasRelapsedAfterStrengthening = dbHasRelapsed;
            prevHive.relapseReason = dbRelapseReason;
            prevHive.reportedDiseases = resolvedDiseases;
            prevHive.evaluation = mergedEvaluation;
            syncedHives.add(prevHive);
          } else {
            syncedHives.add(
              HiveData(
                id: mac,
                name: name,
                location: resolvedLocation,
                status: resolvedStatus,
                entranceHeading: resolvedEntranceHeading,
                familyFunction: familyFunction,
                protocol: protocol,
                dailyVarroaDrop: dailyVarroa,
                syrupLiters: syrupLiters,
                temp: temp,
                humidity: resolvedHumidity,
                extTemp: _weatherStation.temp,
                extHumidity: _weatherStation.humidity,
                weight: weight,
                batteryVoltage: 4.1,
                zcr: resolvedZcr,
                swarmIndex: swarmIdx,
                feedingMode: effectiveFeedingMode,
                feedingMaxLiters: feedingMaxLiters,
                feedingIntervalHours: feedingIntervalHours,
                feedingIntervalDays: feedingIntervalDays,
                feedingStopBeforeSunsetMinutes: feedingStopSunsetMin,
                feedingPortionLiters: feedingPortionLiters,
                feederLevelPercent: effectiveFeederLevel,
                feederCalibEmptyMm: feederCalibEmptyMm,
                feederCalibFullMm: feederCalibFullMm,
                feederRawDistanceMm: feederRawDistanceMm,
                pairedTankId: (row['paired_tank_id']?.toString()) ?? pairedTank,
                isAutoPaired: (row['is_auto_paired'] as bool?) ?? isAutoPaired,
                boxes: loadedBoxes,
                serverConnection: 'Supabase OK',
                queen: resolvedQueen,
                queenReplacementState: resolvedQueenRepState,
                queenIntroducedAt: resolvedQueenIntroAt,
                lockedUntil: resolvedLockedUntil,
                lockReason: resolvedLockReason,
                isAcousticSentinelActive: resolvedAcousticSentinel,
                acousticSampleIntervalMinutes: resolvedAcousticInterval,
                lastStrengthenedAt: dbLastStrengthenedAt,
                strengtheningCount: dbStrengtheningCount,
                weightAtStrengthening: resolvedWeightAtStrengthening,
                hasRelapsedAfterStrengthening: dbHasRelapsed,
                relapseReason: dbRelapseReason,
                reportedDiseases: resolvedDiseases,
                evaluation: mergedEvaluation,
              )
                ..isDemaree = resolvedIsDemaree
                ..feedingFromDate = feedingFromDate
                ..feedingUntilDate = feedingUntilDate
                ..antiRobbing = antiRobbing
                ..applyPositionalBoxRoles(),
            );
          }
          if (!preferLocalState) {
            if (dbUpdatedAt != null) {
              _userStateAt[mac] = dbUpdatedAt;
            } else {
              _userStateAt.remove(mac);
            }
          }
          if (!preferLocalTower) {
            if (dbTowerUpdatedAt != null) {
              _userTowerAt[mac] = dbTowerUpdatedAt;
            } else {
              _userTowerAt.remove(mac);
            }
          }
          index++;
        }

        final Set<String> seenServerMacs = syncedHives.map((h) => h.id).toSet();
        for (final localEntry in existingHivesMap.entries) {
          final String localMac = localEntry.key;
          final HiveData localHive = localEntry.value;
          if (!seenServerMacs.contains(localMac) &&
              (_stateDirtyHives.contains(localMac) ||
                  _towerDirtyHives.contains(localMac) ||
                  _locallyPersistedHiveIds.contains(localMac))) {
            if (_stateDirtyHives.contains(localMac) ||
                _towerDirtyHives.contains(localMac)) {
              syncedHives.add(localHive);
            }
          }
        }

        _hives
          ..clear()
          ..addAll(syncedHives);
        _hasCompletedInitialSupabaseSync = true;
        for (final h in _hives) {
          _reconcileInactivePollenFunction(h, markDirty: false);
        }
        _separateOverlappingHives(syncDb: false);
        _ensureSyrupPumpNearHives(syncDb: false);
        _recomputeApiaryRekorders();
        evaluateLiveEmergencies(notify: false);

        final List<Future<void>> pendingHivePushes = [];
        for (final h in List<HiveData>.from(_hives)) {
          if (_stateDirtyHives.contains(h.id)) {
            if (h.queen != null && h.queen!.id.isNotEmpty) {
              pendingHivePushes.add(_syncQueenToSupabase(h.queen!));
            }
            pendingHivePushes.add(_syncHiveStateToSupabase(h));
          }
          if (_towerDirtyHives.contains(h.id)) {
            pendingHivePushes.add(_syncHiveTowerToSupabase(h));
          }
        }
        if (pendingHivePushes.isNotEmpty) {
          await Future.wait(pendingHivePushes);
        }
      } else {
        _recordHttpConnectionError(monitorsRes.statusCode, monitorsRes.body);
      }

      _syncStatusText = _isOnline
          ? (failedSyncCount > 0
              ? 'Szinkron kész (${_hives.length} kaptár, $failedSyncCount elutasított művelet)'
              : 'Sikeres Supabase szinkron! (${_hives.length} kaptár betöltve)')
          : '$connectionErrorTitle (${_offlineQueue.length} helyi művelet vár szinkronra)';
      if (monitorsRes.statusCode == 200) {
        await saveHivesBoxesLocally(immediate: true);
      }
    } catch (e) {
      _recordExceptionConnectionError(e);
      _syncStatusText =
          '$connectionErrorTitle (${_offlineQueue.length} helyi elem vár szinkronra)';
    } finally {
      _isSyncing = false;
      _maybeCompleteDeferredSocketClose();
      notifyListeners();
    }
  }

  Future<void> standardizeAllTowersInDatabase({bool forceDbSync = true}) async {
    for (var hive in _hives) {
      final bool isHoneyColony =
          hive.familyFunction == 'méz' ||
          hive.familyFunction == 'gyujto_mez' ||
          hive.familyFunction == 'méztermelő' ||
          hive.name.toLowerCase().contains('méz') ||
          hive.id.endsWith('01');

      final bool isPropolisColony =
          normalizeHiveFamilyFunctionCategory(hive.familyFunction) ==
          'propolis';

      hive.boxes = createStandardBoxes(
        hive.id,
        isHoneyProducer: isHoneyColony,
        hasPropolisGrid: isPropolisColony,
      );

      if (forceDbSync &&
          _supabaseUrl.isNotEmpty &&
          _supabaseAnonKey.isNotEmpty) {
        final DateTime nowUtc = DateTime.now().toUtc();
        hive.towerUpdatedAt = nowUtc;
        hive.updatedAt = nowUtc;
        _userTowerAt[hive.id] = nowUtc;
        _towerDirtyHives.add(hive.id);
        await _syncHiveTowerToSupabase(hive);
        logHistoryEvent(
          hive.id,
          'torony_szabvanyositas',
          'Kaptártorony szabványosítva (${hive.boxes.length} elem).',
        );
      }
    }
    await saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  Future<void> upsertBossPresenceToSupabase({
    required String deviceId,
    required String authSource,
    required DateTime validUntil,
    double? latitude,
    double? longitude,
    String? nearestHiveMac,
    double? distanceMeters,
  }) async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return;

    final Map<String, dynamic> payload = {
      'device_id': deviceId,
      'owner_label': 'Főni',
      'auth_source': authSource,
      'latitude': ?latitude,
      'longitude': ?longitude,
      'nearest_hive_mac': ?nearestHiveMac,
      'distance_meters': ?distanceMeters,
      'valid_until': validUntil.toUtc().toIso8601String(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };

    try {
      final res = await _httpClient
          .post(
            Uri.parse(
              '$_supabaseUrl/rest/v1/apiary_presence?on_conflict=device_id',
            ),
            headers: {
              ..._headers,
              'Prefer': 'resolution=merge-duplicates,return=minimal',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 4));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return;
      }
    } catch (_) {}
    await _patchToSupabase(
      'apiary_presence',
      'device_id=eq.$deviceId',
      payload,
    );
  }

  Future<void> clearBossPresenceInSupabase(String deviceId) async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return;
    final String expiredIso = DateTime.now()
        .toUtc()
        .subtract(const Duration(minutes: 1))
        .toIso8601String();
    await _patchToSupabase('apiary_presence', 'device_id=eq.$deviceId', {
      'valid_until': expiredIso,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// Fix BLE kulcs mentése a Supabase `apiary_presence` táblába (`device_id = STATIC_BLE_KEY`),
  /// hogy a szerver innen szinkronizálhassa és továbbíthassa a kaptármonitorok felé.
  Future<bool> upsertStaticBleKeyToSupabase(String bleKey) async {
    final cleanKey = bleKey.trim();
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty || cleanKey.length < 6) {
      return false;
    }

    final Map<String, dynamic> payload = {
      'device_id': 'STATIC_BLE_KEY',
      'owner_label': cleanKey,
      'auth_source': 'static_ble_key',
      'valid_until': '2099-12-31T23:59:59Z',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };

    try {
      final res = await _httpClient
          .post(
            Uri.parse(
              '$_supabaseUrl/rest/v1/apiary_presence?on_conflict=device_id',
            ),
            headers: {
              ..._headers,
              'Prefer': 'resolution=merge-duplicates,return=minimal',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return true;
      }
      debugPrint(
        'STATIC_BLE_KEY upsert hiba (${res.statusCode}): ${res.body}',
      );
    } catch (e) {
      debugPrint('STATIC_BLE_KEY upsert kivétel: $e');
    }
    return false;
  }

  /// Fix BLE kulcs lekérése a Supabase `apiary_presence` táblából.
  Future<String?> fetchStaticBleKeyFromSupabase() async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return null;
    try {
      final res = await _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/apiary_presence?device_id=eq.STATIC_BLE_KEY&select=owner_label&limit=1',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body);
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
          final String key = (decoded.first['owner_label'] ?? '').toString().trim();
          if (key.length >= 6) return key;
        }
      }
    } catch (e) {
      debugPrint('STATIC_BLE_KEY fetch hiba: $e');
    }
    return null;
  }

  int ingestDataMuleBundle(Map<String, dynamic> bundle) {
    final dynamic rawNodes = bundle['nodes'];
    if (rawNodes is! List || rawNodes.isEmpty) return 0;

    int ingested = 0;
    final String nowUtcIso = DateTime.now().toUtc().toIso8601String();

    for (final item in rawNodes) {
      if (item is! Map) continue;
      final String mac = (item['mac'] ?? '').toString().trim();
      if (mac.isEmpty) continue;

      final double? tp = (item['tp'] as num?)?.toDouble();
      final double? hm = (item['hm'] as num?)?.toDouble();
      final double? wt = (item['wt'] as num?)?.toDouble();
      final double? zcr = (item['zcr'] as num?)?.toDouble();
      final double? vb = (item['vb'] as num?)?.toDouble();

      final HiveData? hive = getHiveById(mac);
      if (hive != null) {
        if (tp != null && tp > 0) hive.temp = tp;
        if (hm != null && hm > 0) hive.humidity = hm;
        if (wt != null && wt > 0) hive.weight = wt;
        if (zcr != null && zcr > 0) hive.zcr = zcr;
        if (vb != null && vb > 0) hive.batteryVoltage = vb;
        hive.serverConnection = 'Helyi BLE / Adat-öszvér OK';
      }

      if ((tp != null && tp > 0) || (wt != null && wt > 0)) {
        _postToSupabase('hive_meters', {
          'monitor_mac': mac,
          if (tp != null && tp > 0) 'inner_temp': tp,
          if (hm != null && hm > 0) 'humidity': hm,
          if (zcr != null && zcr > 0) 'noise': zcr,
          if (wt != null && wt > 0) 'weight': wt,
          if (vb != null && vb > 0) 'battery_voltage': vb,
          'created_at': nowUtcIso,
        });
        ingested++;
      }
    }

    if (ingested > 0) {
      logHistoryEvent(
        'ESP32_SERVER',
        'adat_oszver_szinkron',
        'Adat-öszvér (BLE/Wi-Fi) szinkron: $ingested kaptár helyi mérése átvéve a szervertől (felhőbe ütemezve).',
      );
      saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
    return ingested;
  }

  @override
  void dispose() {
    _healthCheckTimer?.cancel();
    _healthCheckTimer = null;
    if (_localSaveDebounceTimer?.isActive == true) {
      _localSaveDebounceTimer?.cancel();
      _localSaveDebounceTimer = null;
      _flushHivesBoxesLocallyNow();
    }
    closeNetworkConnections();
    super.dispose();
  }
}

class SensorHistoryPoint {
  final DateTime timestamp;
  final double? temp;
  final double? humidity;
  final double? weight;
  final double? zcr;
  final double? batteryVoltage;
  final String source;

  const SensorHistoryPoint({
    required this.timestamp,
    this.temp,
    this.humidity,
    this.weight,
    this.zcr,
    this.batteryVoltage,
    this.source = 'hive_meters',
  });
}