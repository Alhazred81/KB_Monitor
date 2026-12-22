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

part 'hive_repository_sync.dart';
part 'hive_repository_workflows.dart';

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
    _supabaseUrl = normalizeSupabaseUrl(prefs.getString('supabase_url') ?? '');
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

  bool? _isLocalFlushRunning;
  bool? _localFlushDirtyAgain;
  Map<String, String>? _lastSavedPrefsSnapshot;
  Map<String, String> get _savedPrefsSnapshot =>
      _lastSavedPrefsSnapshot ??= <String, String>{};

  Future<void> _setPrefStringIfChanged(
    SharedPreferences prefs,
    String key,
    String value,
    List<Future<bool>> writes,
  ) async {
    if (_savedPrefsSnapshot[key] == value) return;
    _savedPrefsSnapshot[key] = value;
    writes.add(prefs.setString(key, value));
  }

  Future<void> _flushHivesBoxesLocallyNow() async {
    if (_isLocalFlushRunning == true) {
      _localFlushDirtyAgain = true;
      return;
    }
    _isLocalFlushRunning = true;
    try {
      do {
        _localFlushDirtyAgain = false;
        final prefs = await getPrefs();
        final List<Future<bool>> writes = [];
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
        await _setPrefStringIfChanged(
          prefs,
          'local_hives_boxes',
          jsonEncode(hivesMap),
          writes,
        );
        await _setPrefStringIfChanged(
          prefs,
          'local_queens',
          jsonEncode(_queens.map((q) => q.toJson()).toList()),
          writes,
        );
        await _setPrefStringIfChanged(
          prefs,
          'local_scheduled_tasks',
          jsonEncode(_scheduledTasks.map((t) => t.toJson()).toList()),
          writes,
        );
        await _setPrefStringIfChanged(
          prefs,
          'local_workflows_cache',
          jsonEncode(_workflowCacheJson()),
          writes,
        );
        await _setPrefStringIfChanged(
          prefs,
          'local_custom_catalogs',
          jsonEncode(customCatalogItems),
          writes,
        );
        if (honeyContainers.isNotEmpty) {
          await _setPrefStringIfChanged(
            prefs,
            'local_honey_containers',
            jsonEncode(honeyContainers),
            writes,
          );
        }
        if (_honeyTypes != null && _honeyTypes!.isNotEmpty) {
          await _setPrefStringIfChanged(
            prefs,
            'local_honey_types',
            jsonEncode(_honeyTypes),
            writes,
          );
        }
        final String frameEnabledStr = frameManagementEnabled ? '1' : '0';
        if (_savedPrefsSnapshot['local_frame_management_enabled'] !=
            frameEnabledStr) {
          _savedPrefsSnapshot['local_frame_management_enabled'] =
              frameEnabledStr;
          writes.add(
            prefs.setBool(
              'local_frame_management_enabled',
              frameManagementEnabled,
            ),
          );
        }
        await _setPrefStringIfChanged(
          prefs,
          'local_frames',
          jsonEncode(frames.map((f) => f.toJson()).toList()),
          writes,
        );
        await _setPrefStringIfChanged(
          prefs,
          'local_history_logs',
          jsonEncode(historyLogs.take(500).map((e) => e.toJson()).toList()),
          writes,
        );
        if (weatherLogs.isNotEmpty) {
          await _setPrefStringIfChanged(
            prefs,
            'local_weather_logs',
            jsonEncode(weatherLogs.take(800).map((w) => w.toJson()).toList()),
            writes,
          );
        }
        await _setPrefStringIfChanged(
          prefs,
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
          writes,
        );
        if (writes.isNotEmpty) {
          await Future.wait(writes);
        }
      } while (_localFlushDirtyAgain == true);
    } catch (e) {
      debugPrint('Hiba a kaptárfiókok helyi mentésekor: $e');
    } finally {
      _isLocalFlushRunning = false;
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

  static String normalizeSupabaseUrl(String raw) {
    String clean = raw.trim();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    final lower = clean.toLowerCase();
    for (final suffix in const ['/rest/v1', '/auth/v1', '/storage/v1', '/rest']) {
      if (lower.endsWith(suffix)) {
        clean = clean.substring(0, clean.length - suffix.length);
        while (clean.endsWith('/')) {
          clean = clean.substring(0, clean.length - 1);
        }
        break;
      }
    }
    return clean;
  }

  Future<void> setSupabaseConfig(String url, String anonKey) async {
    _supabaseUrl = normalizeSupabaseUrl(url);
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

  // Nincs beégetett kaptárlista — minden kaptár a Supabase-ből (vagy a helyi offline gyorsítótárból) töltődik be.
  final List<HiveData> _hives = [];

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
    final validHives = _hives
        .where(
          (h) =>
              h.location.latitude.abs() > 0.001 ||
              h.location.longitude.abs() > 0.001,
        )
        .toList();
    if (validHives.isEmpty) return false;

    final LatLng ref = validHives.first.location;
    final bool pumpFarAway =
        (_syrupPump.location.latitude - ref.latitude).abs() > 0.02 ||
        (_syrupPump.location.longitude - ref.longitude).abs() > 0.02;
    final bool watererFarAway =
        (_waterer.location.latitude - ref.latitude).abs() > 0.02 ||
        (_waterer.location.longitude - ref.longitude).abs() > 0.02;
    final bool weatherFarAway =
        (_weatherStation.location.latitude - ref.latitude).abs() > 0.02 ||
        (_weatherStation.location.longitude - ref.longitude).abs() > 0.02;
    final bool isAtLegacyDefault =
        (_syrupPump.location.latitude - 37.422200).abs() < 0.001 &&
        (_syrupPump.location.longitude - (-122.084200)).abs() < 0.001;

    if (_pumpMigratedInPrefs == true &&
        !isAtLegacyDefault &&
        !pumpFarAway &&
        !watererFarAway &&
        !weatherFarAway) {
      return false;
    }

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

    if (pumpFarAway || isAtLegacyDefault || _pumpMigratedInPrefs != true) {
      _syrupPump.location = targetLoc;
    }
    if (watererFarAway) {
      _waterer.location = LatLng(targetLoc.latitude + 0.00012, targetLoc.longitude);
    }
    if (weatherFarAway) {
      _weatherStation.location = LatLng(targetLoc.latitude - 0.00012, targetLoc.longitude);
    }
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

    // Felerősítés után 3 napos nyugalom (lakat), hogy a család összeszokjon és ne zavarjuk meg
    final DateTime lockUntil = DateTime.now().add(const Duration(days: 3));
    if (hive.lockedUntil == null || hive.lockedUntil!.isBefore(lockUntil)) {
      hive.lockedUntil = lockUntil;
      hive.lockReason = 'Felerősítés utáni 3 napos nyugalom ($methodDesc)';
    }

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

  Map<String, Set<String>>? _unsupportedTableColumns;
  int? _writeAheadSeqCounter;
  Map<String, Set<String>> get _unsupportedCols =>
      _unsupportedTableColumns ??= <String, Set<String>>{};

  void _notifyListeners() => notifyListeners();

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