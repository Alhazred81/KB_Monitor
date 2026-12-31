// Central state repository for the smart apiary application.
// Coordinates local SharedPreferences/SecureKvStore persistence, offline write
// queuing, Supabase REST/RPC synchronization, connection health diagnostics,
// workflow timing parameters, and modular repository extensions (sync, frames,
// boxes, syrup/water, colony management, notifications, and tasks).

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

/// Central [ChangeNotifier] repository managing hives, towers/boxes, queens,
/// frames, apiary hardware (weather station, waterer, syrup pump), workflows,
/// and bidirectional offline-capable Supabase synchronization.
class HiveRepository extends ChangeNotifier {
  /// Shared singleton instance of [HiveRepository].
  static final HiveRepository instance = HiveRepository._internal();
  HiveRepository._internal() {
    _initializeStartup();
  }

  Future<void>? _startupLoadFuture;
  bool? _hasCompletedInitialSupabaseSync;

  // Loads local configuration, cached hives/boxes, and the offline queue before
  // starting NTFY initialization, initial Supabase sync, and periodic health checks.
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

  // Creates a bounded HTTP client with capped connection pooling and short idle timeout.
  static http.Client _createBoundedHttpClient() {
    final raw = HttpClient()
      ..maxConnectionsPerHost = 6
      ..idleTimeout = const Duration(seconds: 5);
    return IOClient(raw);
  }

  bool get _hasInFlightNetworkSync =>
      _isSyncing || _isProcessingQueue || _towerSyncInFlight.isNotEmpty;

  /// Closes active HTTP/TLS connections immediately when [force] is `true` or
  /// no sync operations are in flight; otherwise defers closing until active
  /// syncs complete.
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

  // Completes deferred socket teardown once backgrounded and all in-flight syncs finish.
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

  /// Custom user-defined master catalog items (boxes, equipment, etc.).
  List<Map<String, dynamic>> get customCatalogItems =>
      _customCatalogItems ??= <Map<String, dynamic>>[];

  List<Map<String, dynamic>>? _honeyContainers;

  /// Registered honey storage containers (barrels, buckets, settling tanks).
  List<Map<String, dynamic>> get honeyContainers =>
      _honeyContainers ??= <Map<String, dynamic>>[];

  /// Default Hungarian honey varietal list seeded when no custom list is stored.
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

  /// Active list of honey varietals, lazily initialized from [defaultHoneyTypes].
  List<String> get honeyTypes {
    if (_honeyTypes == null || _honeyTypes!.isEmpty) {
      _honeyTypes = List<String>.from(defaultHoneyTypes);
    }
    return _honeyTypes!;
  }

  bool? _frameManagementEnabled;

  /// Whether SLIX NFC frame-level tracking is enabled in the UI.
  bool get frameManagementEnabled => _frameManagementEnabled ?? false;

  List<BeeFrame>? _frames;

  /// All registered SLIX NFC bee frames across boxes and storage.
  List<BeeFrame> get frames => _frames ??= <BeeFrame>[];

  /// Number of frames currently due for wax refurbishment / disinfection.
  int get framesDueForRefurbishmentCount =>
      frames.where((f) => f.isRefurbishmentDue).length;

  /// Counts of active (non-discarded) frames grouped by `functionType`.
  Map<String, int> get frameCountsByFunction {
    final Map<String, int> counts = <String, int>{};
    for (final f in frames) {
      if (f.status == 'selejtezve') continue;
      counts[f.functionType] = (counts[f.functionType] ?? 0) + 1;
    }
    return counts;
  }

  List<HistoryLogEntry>? _historyLogs;

  /// Chronological history/audit log entries synced from `history_logs`.
  List<HistoryLogEntry> get historyLogs =>
      _historyLogs ??= <HistoryLogEntry>[];

  /// Returns time-series sensor data for a hive (based on Supabase `hive_meters`
  /// and monitor BLE ring-buffer entries) sorted in ascending chronological order.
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

  /// Time-series ambient weather measurements synced from the apiary weather station.
  List<WeatherLogPoint> get weatherLogs =>
      _weatherLogs ??= <WeatherLogPoint>[];

  /// Whether any live weather telemetry points have been recorded.
  bool get hasLiveWeatherLogs => weatherLogs.isNotEmpty;
  bool? _didInitialOverlapSeparation;
  bool? _didPlacePumpNearHives;
  bool? _pumpMigratedInPrefs;

  /// Date key (`YYYY-MM-DD`) of the last day the tomorrow-tasks popup was shown.
  String? lastTomorrowPopupDay;
  Map<String, String>? _dismissedUrgentCheckSigs;
  List<AppAlertEvent>? _pendingAppAlerts;
  Set<String>? _acknowledgedAlertKeys;

  /// Map of hive IDs to telemetry signatures for dismissed urgent inspection checks.
  Map<String, String> get urgentSigs =>
      _dismissedUrgentCheckSigs ??= <String, String>{};

  /// Active unacknowledged in-app emergency alert banners.
  List<AppAlertEvent> get pendingAppAlerts =>
      _pendingAppAlerts ??= <AppAlertEvent>[];

  /// Set of alert IDs acknowledged by the user in the current session.
  Set<String> get ackKeys => _acknowledgedAlertKeys ??= <String>{};

  /// Direct view of the internal hive list without triggering overlap separation or sanitization.
  List<HiveData> get rawHives => _hives;

  /// Resolves [candidate] to the canonical [HiveData] instance stored in [_hives], if present.
  HiveData canonicalHive(HiveData candidate) => _canonicalHive(candidate);

  /// Public wrapper around [_postToSupabase] for repository extension libraries.
  Future<Map<String, dynamic>?> postToSupabase(
    String table,
    Map<String, dynamic> data,
  ) => _postToSupabase(table, data);

  /// Public wrapper around [_patchToSupabase] for repository extension libraries.
  Future<void> patchToSupabase(
    String table,
    String queryFilter,
    Map<String, dynamic> data,
  ) => _patchToSupabase(table, queryFilter, data);

  /// Resolves a `monitor_mac` or system target identifier into a Hungarian display label.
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

  /// Clears the cached set of unsupported Supabase columns so schema fallbacks
  /// are re-evaluated after database migrations.
  void resetUnsupportedColumnsCache() {
    _unsupportedCols.clear();
  }

  /// Returns a cached [SharedPreferences] instance.
  Future<SharedPreferences> getPrefs() async {
    return _cachedPrefs ??= await SharedPreferences.getInstance();
  }

  void _startHealthCheckTimer() {
    _healthCheckTimer?.cancel();
    if (!_isAppInForeground) return;
    _healthCheckTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => checkConnectionHealth(),
    );
  }

  /// Immediately flushes any debounced local hive/box state and the offline
  /// write queue to disk.
  void flushPendingLocalStateImmediately() {
    _localSaveDebounceTimer?.cancel();
    _localSaveDebounceTimer = null;
    _flushHivesBoxesLocallyNow();
    _saveOfflineQueue();
  }

  /// Updates app foreground/background state: flushes pending saves and closes
  /// sockets when backgrounded; restarts health polling when foregrounded.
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

  /// Configured Supabase project base URL.
  String get supabaseUrl => _supabaseUrl;

  /// Configured Supabase anonymous/public API key.
  String get supabaseAnonKey => _supabaseAnonKey;

  /// Whether a Supabase sync cycle is currently executing.
  bool get isSyncing => _isSyncing;

  /// Whether the last server communication succeeded.
  bool get isOnline => _isOnline;

  /// Whether the repository is offline or has an active connection/config error.
  bool get hasConnectionIssue => !_isOnline || _connectionErrorCode != null;

  /// Machine-readable connection error code (`'missing_config'`, `'auth_error'`,
  /// `'bad_url'`, `'timeout'`, `'offline'`, etc.), or `null` when healthy.
  String? get connectionErrorCode => _connectionErrorCode;

  /// Timestamp when the current connection error was recorded.
  DateTime? get connectionErrorAt => _connectionErrorAt;

  /// User-facing Hungarian title describing the current connection status/error.
  String get connectionErrorTitle {
    if (_connectionErrorTitle != null && _connectionErrorTitle!.isNotEmpty) {
      return _connectionErrorTitle!;
    }
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      return 'Hiányzó szerver beállítás (URL / Kulcs)';
    }
    return 'Telefon offline – nincs szerverkapcsolat';
  }

  /// Detailed Hungarian guidance explaining the current connection error and
  /// reassuring the user that changes remain queued locally.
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

  /// Short status text shown in sync indicators.
  String get syncStatusText => _syncStatusText;

  /// Whether there are queued writes or dirty hives waiting to sync to Supabase.
  bool get hasPendingSyncWork =>
      _offlineQueue.isNotEmpty ||
      _stateDirtyHives.isNotEmpty ||
      _towerDirtyHives.isNotEmpty;

  /// Total count of queued offline operations plus distinct dirty hives.
  int get offlineQueueLength =>
      _offlineQueue.length +
      <String>{..._stateDirtyHives, ..._towerDirtyHives}.length;

  /// Returns `true` if [hiveId] has unsynced state, tower changes, or queued
  /// REST operations waiting to be flushed.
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

  // Resets connection error diagnostics when a Supabase request succeeds.
  void _clearConnectionError() {
    _isOnline = true;
    _connectionErrorCode = null;
    _connectionErrorTitle = null;
    _connectionErrorDetails = null;
    _connectionErrorAt = null;
  }

  // Marks the repository offline with a missing-configuration diagnostic.
  void _setMissingConfigError() {
    _isOnline = false;
    _connectionErrorCode = 'missing_config';
    _connectionErrorTitle = 'Hiányzó szerver beállítás (URL / Kulcs)';
    _connectionErrorDetails =
        'Nincs megadva a Supabase URL vagy az API kulcs (jelszó). Nyisd meg a Beállításokat a megadásához!';
    _connectionErrorAt = DateTime.now();
    _syncStatusText = _connectionErrorTitle!;
  }

  // Maps an HTTP error status/body into structured connection error diagnostics.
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

  // Classifies network/TLS/DNS/URL exceptions into structured offline diagnostics.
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

  /// Legacy alias for [supabaseUrl].
  String get sheetUrl => _supabaseUrl;

  Map<String, String>? _lastSavedPrefsSnapshot;
  bool? _isLocalFlushRunning;
  bool? _localFlushDirtyAgain;

  /// Normalizes a user-entered Supabase URL: upgrades `http://` to `https://`
  /// for non-local hosts, strips trailing slashes, and removes accidentally
  /// pasted `/rest/v1`, `/auth/v1`, `/storage/v1`, or `/rest` suffixes.
  static String normalizeSupabaseUrl(String raw) {
    String clean = raw.trim();
    if (clean.startsWith('http://')) {
      final lowerScheme = clean.toLowerCase();
      if (!lowerScheme.startsWith('http://localhost') &&
          !lowerScheme.startsWith('http://127.0.0.1')) {
        clean = 'https://${clean.substring('http://'.length)}';
      }
    }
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
  /// Builds the default vertical box stack for a newly registered hive (`mac`),
  /// configured for honey production, propolis harvesting, or feeder/reserve use.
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

  // No hardcoded hive list — all hives are loaded from Supabase (or the local offline cache).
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

  /// Live hive list; runs one-time overlap separation and display-name sanitization
  /// on first access when multiple hives exist.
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

  /// Registered queen records across the apiary.
  List<QueenData> get queens => _queens;

  /// Returns living queens that are not currently assigned to any hive.
  List<QueenData> getUnassignedQueens() {
    final assignedQueenIds = _hives
        .where((h) => h.queen != null && h.queen!.id.isNotEmpty)
        .map((h) => h.queen!.id)
        .toSet();
    return _queens
        .where((q) => q.isAlive && !assignedQueenIds.contains(q.id))
        .toList();
  }

  /// Pending frame photo analyses queued for upload or review.
  List<FrameAnalysisRecord> get pendingFrameAnalyses => _pendingFrameAnalyses;

  /// Pending Varroa sticky-board photo analyses queued for upload or review.
  List<VarroaAnalysisRecord> get pendingVarroaAnalyses =>
      _pendingVarroaAnalyses;

  /// Total count of pending frame and Varroa photo analyses.
  int get totalPendingPhotos =>
      _pendingFrameAnalyses.length + _pendingVarroaAnalyses.length;

  /// Scheduled beekeeping tasks and treatment reminders.
  List<ScheduledTask> get scheduledTasks => _scheduledTasks;

  /// Live apiary weather station state.
  StationData get weatherStation => _weatherStation;

  double _syrupTankCalibEmptyMm = 950.0;
  double _syrupTankCalibFullMm = 120.0;
  double _syrupTankRawDistanceMm = 450.0;
  double _syrupTankCapacityLiters = 100.0;

  double _watererCalibEmptyMm = 600.0;
  double _watererCalibFullMm = 80.0;
  double _watererRawDistanceMm = 260.0;
  double _watererCapacityLiters = 50.0;

  /// Ultrasonic sensor distance (mm) corresponding to an empty syrup tank.
  double get syrupTankCalibEmptyMm => _syrupTankCalibEmptyMm;

  /// Ultrasonic sensor distance (mm) corresponding to a full syrup tank.
  double get syrupTankCalibFullMm => _syrupTankCalibFullMm;

  /// Latest raw ultrasonic distance measurement (mm) from the syrup tank.
  double get syrupTankRawDistanceMm => _syrupTankRawDistanceMm;

  /// Nominal syrup tank capacity in liters.
  double get syrupTankCapacityLiters => _syrupTankCapacityLiters;

  /// Ultrasonic sensor distance (mm) corresponding to an empty waterer tank.
  double get watererCalibEmptyMm => _watererCalibEmptyMm;

  /// Ultrasonic sensor distance (mm) corresponding to a full waterer tank.
  double get watererCalibFullMm => _watererCalibFullMm;

  /// Latest raw ultrasonic distance measurement (mm) from the waterer tank.
  double get watererRawDistanceMm => _watererRawDistanceMm;

  /// Nominal waterer tank capacity in liters.
  double get watererCapacityLiters => _watererCapacityLiters;

  /// Live apiary waterer telemetry and interlock state.
  WatererData get waterer => _waterer;

  /// Live primary syrup pump state; auto-positions near hives on first access.
  SyrupPumpData get syrupPump {
    if (_didPlacePumpNearHives != true && _hives.isNotEmpty) {
      _didPlacePumpNearHives = true;
      _ensureSyrupPumpNearHives(syncDb: true);
    }
    return _syrupPump;
  }

  Timer? _offlineQueueSaveTimer;
  List<Map<String, dynamic>>? _failedSyncOpsList;

  /// Recent failed Supabase sync operations (capped at 50) for troubleshooting.
  List<Map<String, dynamic>> get failedSyncOps =>
      _failedSyncOpsList ??= <Map<String, dynamic>>[];

  /// Number of recorded failed sync operations.
  int get failedSyncCount => _failedSyncOpsList?.length ?? 0;

  // Prepends a failed REST operation to the bounded diagnostic log and persists it.
  void _recordFailedSyncOp({
    required String method,
    required String table,
    String? queryFilter,
    Map<String, dynamic>? data,
    required int statusCode,
    required String responseBody,
  }) {
    final list = failedSyncOps;
    list.insert(0, {
      'method': method,
      'table': table,
      if (queryFilter != null && queryFilter.isNotEmpty)
        'queryFilter': queryFilter,
      if (data != null && data.isNotEmpty)
        'data': Map<String, dynamic>.from(data),
      'statusCode': statusCode,
      'error': responseBody.length > 240
          ? responseBody.substring(0, 240)
          : responseBody,
      'at': DateTime.now().toIso8601String(),
    });
    if (list.length > 50) {
      list.removeRange(50, list.length);
    }
    unawaited(_persistFailedSyncOps());
  }

  Future<void> _persistFailedSyncOps() async {
    try {
      final prefs = await getPrefs();
      await prefs.setString(
        'local_failed_sync_ops_v1',
        jsonEncode(failedSyncOps),
      );
    } catch (_) {}
  }

  /// Clears the recorded failed sync diagnostics log and notifies listeners.
  void clearFailedSyncOps() {
    failedSyncOps.clear();
    unawaited(_persistFailedSyncOps());
    notifyListeners();
  }


  List<SyrupPumpData>? _additionalSyrupPumps;
  bool? _syrupAutoPairingDiscoveryActive;
  // ---- DATABASE-DRIVEN WORKFLOWS AND TIMINGS ----
  List<WorkflowTemplate>? _workflowTemplates;
  List<WorkflowStepDef>? _workflowSteps;
  List<HiveWorkflowState>? _hiveWorkflows;

  /// Ordered list of workflow templates (loaded from DB or defaults).
  List<WorkflowTemplate> get workflowTemplates {
    final list = _workflowTemplates ??=
        DefaultBeeWorkflows.createDefaultTemplates();
    list.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return list;
  }

  /// Step definitions belonging to [workflowTemplates].
  List<WorkflowStepDef> get workflowSteps =>
      _workflowSteps ??= DefaultBeeWorkflows.createDefaultSteps();

  /// Active per-hive workflow execution states.
  List<HiveWorkflowState> get hiveWorkflows =>
      _hiveWorkflows ??= <HiveWorkflowState>[];

  /// Maps legacy workflow codes (such as `'anyanevelesi_mesterterv'`) to their
  /// current canonical code (`'alcas_mesterterv'`).
  static String normalizeWorkflowCode(String code) {
    if (code == 'anyanevelesi_mesterterv') return 'alcas_mesterterv';
    return code;
  }

  /// Looks up a [WorkflowTemplate] by [code] after normalizing legacy aliases.
  WorkflowTemplate? getWorkflowTemplate(String code) {
    final String c = normalizeWorkflowCode(code);
    for (final t in workflowTemplates) {
      if (t.code == c) return t;
    }
    return null;
  }

  /// Returns all steps for workflow [code], sorted by `stepOrder` ascending.
  List<WorkflowStepDef> getStepsForWorkflow(String code) {
    final String c = normalizeWorkflowCode(code);
    final list = workflowSteps.where((s) => s.workflowCode == c).toList()
      ..sort((a, b) => a.stepOrder.compareTo(b.stepOrder));
    return list;
  }

  /// Finds a specific step by [stepKey] within [workflowCode], or `null`.
  WorkflowStepDef? getStepByKey(String workflowCode, String stepKey) {
    for (final s in getStepsForWorkflow(workflowCode)) {
      if (s.stepKey == stepKey) return s;
    }
    return null;
  }

  /// Computes the total workflow span in rounded-up days from its maximum `delayHours`.
  int getWorkflowTotalDays(String code) {
    final steps = getStepsForWorkflow(code);
    if (steps.isEmpty) return 0;
    final int maxH = steps
        .map((s) => s.delayHours)
        .reduce((a, b) => a > b ? a : b);
    return (maxH / 24).ceil();
  }

  /// Returns the configured delay in hours for the first step of [workflowCode],
  /// or [fallbackHours] if unavailable or non-positive.
  int getTimerHours(String workflowCode, {required int fallbackHours}) {
    final steps = getStepsForWorkflow(workflowCode);
    if (steps.isEmpty) return fallbackHours;
    final int h = steps.first.delayHours;
    return h > 0 ? h : fallbackHours;
  }

  /// Configured duration (hours) for the bee escapement timer (default: 24 h).
  int get escapementDurationHours =>
      getTimerHours('szoktetes_24h', fallbackHours: 24);

  /// Configured duration (hours) for the Varroa bottom-board inspection (default: 72 h).
  int get varroaBoardDurationHours =>
      getTimerHours('varroa_aljdeszka', fallbackHours: 72);

  /// Rounded-up number of days for [varroaBoardDurationHours].
  int get varroaBoardDurationDays => (varroaBoardDurationHours / 24).ceil();

  /// Configured emptying interval (hours) for the pollen trap (default: 24 h).
  int get pollenTrapDurationHours =>
      getTimerHours('pollengyujto_urites', fallbackHours: 24);

  /// Warning threshold (hours) for drone-brood Varroa trap capping (default: 312 h / 13 days).
  int get varroaTrapYellowHours {
    final s = getStepByKey('atkacsapda_here', 'yellow_window');
    if (s != null && s.delayHours > 0) return s.delayHours;
    final steps = getStepsForWorkflow('atkacsapda_here');
    if (steps.isNotEmpty && steps.first.delayHours > 0) {
      return steps.first.delayHours;
    }
    return 312; // 13 days
  }

  /// Urgent removal threshold (hours) for drone-brood Varroa trap before emergence (default: 408 h / 17 days).
  int get varroaTrapRedHours {
    final s = getStepByKey('atkacsapda_here', 'red_urgent');
    if (s != null && s.delayHours > 0) return s.delayHours;
    final steps = getStepsForWorkflow('atkacsapda_here');
    if (steps.length >= 2 && steps[1].delayHours > 0) {
      return steps[1].delayHours;
    }
    return 408; // 17 days
  }

  /// Rounded-up day count for [varroaTrapYellowHours].
  int get varroaTrapYellowDays => (varroaTrapYellowHours / 24).ceil();

  /// Rounded-up day count for [varroaTrapRedHours].
  int get varroaTrapRedDays => (varroaTrapRedHours / 24).ceil();

  /// Configured queen introduction cage duration in hours (default: 72 h).
  int get queenCageDurationHours {
    final s = getStepByKey('anyasitas', 'introduced_cage');
    return (s != null && s.delayHours > 0) ? s.delayHours : 72;
  }

  /// Rounded-up day count for [queenCageDurationHours].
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

/// Single time-series telemetry data point for a hive's sensor history chart.
class SensorHistoryPoint {
  /// Observation timestamp.
  final DateTime timestamp;

  /// Internal brood/nest temperature (°C), if recorded.
  final double? temp;

  /// Internal relative humidity (%), if recorded.
  final double? humidity;

  /// Scale weight (kg), if recorded.
  final double? weight;

  /// Acoustic zero-crossing rate / noise metric, if recorded.
  final double? zcr;

  /// Monitor battery voltage (V), if recorded.
  final double? batteryVoltage;

  /// Origin of the reading (e.g., `'hive_meters'` or BLE ring buffer).
  final String source;

  /// Creates a [SensorHistoryPoint].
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
