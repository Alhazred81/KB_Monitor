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
import 'secure_kv_store.dart';
import 'treatment_adviser.dart';
import 'workflow_engine.dart';

export 'hive_notifications.dart';
export 'hive_tasks_calendar.dart';

part 'hive_repository_sync.dart';
part 'hive_repository_sync_queue.dart';
part 'hive_repository_workflows.dart';
part 'hive_repository_frames.dart';
part 'hive_repository_boxes.dart';
part 'hive_repository_syrup_water.dart';
part 'hive_repository_persistence.dart';
part 'hive_repository_health.dart';
part 'hive_repository_colony.dart';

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

  Map<String, String>? _lastSavedPrefsSnapshot;
  bool? _isLocalFlushRunning;
  bool? _localFlushDirtyAgain;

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


  List<SyrupPumpData>? _additionalSyrupPumps;
  bool? _syrupAutoPairingDiscoveryActive;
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
