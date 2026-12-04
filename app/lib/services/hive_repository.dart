import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:latlong2/latlong.dart';

import '../hive_model.dart';
import 'treatment_adviser.dart';
import 'workflow_engine.dart';

/// Egyetlen kaptár adott naptári napra eső feladata a csoportosított naptárban.
class HiveCalendarTaskEntry {
  final String taskId;
  final String hiveId;
  final String hiveName;
  final String title;
  final String description;
  final DateTime dueDate;
  final String type;
  final String urgencyCode;
  final int diffDays;

  const HiveCalendarTaskEntry({
    required this.taskId,
    required this.hiveId,
    required this.hiveName,
    required this.title,
    required this.description,
    required this.dueDate,
    required this.type,
    required this.urgencyCode,
    required this.diffDays,
  });

  bool get isCompletableScheduled => type == 'scheduled';
}

/// Azonos napra és azonos feladattípusra csoportosított teendő (pl. "Oxálsavas szublimálás — 5 család").
class GroupedCalendarTask {
  final String groupKey;
  final DateTime dayDate;
  final int diffDays;
  final String displayTitle;
  final String sampleDescription;
  final String type;
  final String worstUrgencyCode;
  final List<HiveCalendarTaskEntry> entries;
  final int totalActiveHiveCount;

  const GroupedCalendarTask({
    required this.groupKey,
    required this.dayDate,
    required this.diffDays,
    required this.displayTitle,
    required this.sampleDescription,
    required this.type,
    required this.worstUrgencyCode,
    required this.entries,
    required this.totalActiveHiveCount,
  });

  int get affectedHiveCount => entries.map((e) => e.hiveId).toSet().length;

  bool get coversAllHives =>
      totalActiveHiveCount >= 2 && affectedHiveCount >= totalActiveHiveCount;

  bool get hasCompletableScheduledEntries =>
      entries.any((e) => e.isCompletableScheduled);

  List<String> get uniqueHiveNames {
    final seen = <String>{};
    final out = <String>[];
    for (final e in entries) {
      if (seen.add(e.hiveId)) {
        out.add(e.hiveName);
      }
    }
    return out;
  }
}

/// Egy héten belüli (`diffDays <= 7`, beleértve a lejártakat is) feladatok száma
/// a kaptárak / feladatok sürgősségi színkódolása szerint lebontva.
class WeeklyTaskUrgencyCounts {
  final int red;
  final int orange;
  final int yellow;
  final int green;

  const WeeklyTaskUrgencyCounts({
    this.red = 0,
    this.orange = 0,
    this.yellow = 0,
    this.green = 0,
  });

  int get total => red + orange + yellow + green;
}

/// Alkalmazáson belüli riasztási esemény (borulás, vihar/fagy, szivattyú vészretesz, zárlat stb.)
class AppAlertEvent {
  final String id;
  final String category;
  final String title;
  final String message;
  final String? hiveId;
  final String? hiveName;
  final DateTime createdAt;
  final String? forcedLevel;
  final bool isTest;

  const AppAlertEvent({
    required this.id,
    required this.category,
    required this.title,
    required this.message,
    this.hiveId,
    this.hiveName,
    required this.createdAt,
    this.forcedLevel,
    this.isTest = false,
  });
}

class HiveRepository extends ChangeNotifier {
  static final HiveRepository instance = HiveRepository._internal();
  HiveRepository._internal() {
    _initializeStartup();
  }

  Future<void>? _startupLoadFuture;

  Future<void> _initializeStartup() async {
    evaluateColonyRelapses(notify: false);
    final loadFuture = () async {
      await _loadConfig(notify: false);
      await _loadHivesBoxesLocally(notify: false);
      await _loadOfflineQueue();
    }();
    _startupLoadFuture = loadFuture;
    await loadFuture;
    if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
      notifyListeners();
      syncWithSupabase();
    } else {
      _setMissingConfigError();
      evaluateColonyRelapses(notify: false);
      notifyListeners();
    }
    // Periodikus kapcsolat-ellenőrzés (háttérbe küldéskor automatikusan szünetel)
    _startHealthCheckTimer();
  }

  final http.Client _httpClient = http.Client();
  SharedPreferences? _cachedPrefs;
  Timer? _localSaveDebounceTimer;
  bool _isAppInForeground = true;
  bool _isProcessingQueue = false;

  String _supabaseUrl = '';
  String _supabaseAnonKey = '';
  bool _isSyncing = false;
  bool _isOnline = true; // Hálózati státusz jelző (telefon <-> szerver)
  String _syncStatusText = 'Még nincs beállítva a Supabase kapcsolat';
  String? _connectionErrorCode;
  String? _connectionErrorTitle;
  String? _connectionErrorDetails;
  DateTime? _connectionErrorAt;
  Timer? _healthCheckTimer;

  // Offline műveletek várólistája (queue)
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

  List<HistoryLogEntry>? _historyLogs;
  List<HistoryLogEntry> get historyLogs =>
      _historyLogs ??= <HistoryLogEntry>[];

  List<WeatherLogPoint>? _weatherLogs;
  List<WeatherLogPoint> get weatherLogs =>
      _weatherLogs ??= <WeatherLogPoint>[];

  bool get hasLiveWeatherLogs => weatherLogs.isNotEmpty;
  bool? _didInitialOverlapSeparation;
  bool? _didPlacePumpNearHives;
  bool? _pumpMigratedInPrefs;
  String? _lastTomorrowPopupDay;
  Map<String, String>? _dismissedUrgentCheckSigs;
  List<AppAlertEvent>? _pendingAppAlerts;
  Set<String>? _acknowledgedAlertKeys;

  Map<String, String> get _urgentSigs =>
      _dismissedUrgentCheckSigs ??= <String, String>{};

  List<AppAlertEvent> get pendingAppAlerts =>
      _pendingAppAlerts ??= <AppAlertEvent>[];
  Set<String> get _ackKeys => _acknowledgedAlertKeys ??= <String>{};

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

  Future<SharedPreferences> _getPrefs() async {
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

  /// Azonnali kényszerített helyi mentés (pl. app kilövése / tálcázás kezdetekor).
  void flushPendingLocalStateImmediately() {
    _localSaveDebounceTimer?.cancel();
    _localSaveDebounceTimer = null;
    _flushHivesBoxesLocallyNow();
    _saveOfflineQueue();
  }

  /// Alkalmazás életciklus váltás (háttérben leállítjuk a felesleges hálózati poll-t és azonnal mentünk)
  void setAppLifecycleActive(bool active) {
    if (_isAppInForeground == active) return;
    _isAppInForeground = active;
    if (!active) {
      _healthCheckTimer?.cancel();
      _healthCheckTimer = null;
      flushPendingLocalStateImmediately();
    } else {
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

  /// Igaz, ha az adott kaptár állapota, tornya vagy hozzá tartozó művelete
  /// megváltozott az utolsó visszaigazolt Supabase-szinkronizáció óta.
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
    final prefs = await _getPrefs();
    _supabaseUrl = prefs.getString('supabase_url') ?? '';
    _supabaseAnonKey = prefs.getString('supabase_anon_key') ?? '';
    _lastTomorrowPopupDay = prefs.getString('last_tomorrow_popup_day');
    _pumpMigratedInPrefs = prefs.getBool('pump_placed_near_hives_v1') == true;
    final String? urgentStr = prefs.getString('dismissed_urgent_checks');
    if (urgentStr != null && urgentStr.isNotEmpty) {
      try {
        final decoded = jsonDecode(urgentStr);
        if (decoded is Map) {
          _urgentSigs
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

  // Offline queue betöltése SharedPreferences-ből
  Future<void> _loadOfflineQueue() async {
    try {
      final prefs = await _getPrefs();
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

  // Offline queue mentése SharedPreferences-be
  Future<void> _saveOfflineQueue() async {
    try {
      final prefs = await _getPrefs();
      await prefs.setString('offline_queue', jsonEncode(_offlineQueue));
    } catch (e) {
      debugPrint('Hiba az offline sor mentésekor: $e');
    }
  }

  // Kaptárak torony/doboz-struktúrájának késleltetett (debounced) mentése, hogy a gyors sorozatműveletek ne terheljék a főszálat
  Future<void> _saveHivesBoxesLocally({bool immediate = false}) async {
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
      final prefs = await _getPrefs();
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
        }),
      );
    } catch (e) {
      debugPrint('Hiba a kaptárfiókok helyi mentésekor: $e');
    }
  }

  // Kaptárak torony/doboz-struktúrájának és időbélyegeinek betöltése helyi memóriából
  Future<void> _loadHivesBoxesLocally({bool notify = true}) async {
    try {
      final prefs = await _getPrefs();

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
                // Korábbi helyi mentések migrálása, hogy az első újraindításkor is védettek legyenek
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
            final bool genuineHans =
                hive.protocol?.toLowerCase() == 'hans' ||
                hive.familyFunction.toLowerCase() == 'hans';
            if (!genuineHans) {
              hive.reportedDiseases.remove('nyulos');
              for (final b in hive.boxes) {
                if (b.status != 'quarantine') {
                  b.isQuarantined = false;
                }
              }
            }
            sortHiveBoxes(hive.boxes);
          }
        }
        _separateOverlappingHives(syncDb: false);
        _ensureSyrupPumpNearHives(syncDb: false);
        evaluateColonyRelapses(notify: false);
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
    final prefs = await _getPrefs();
    await prefs.setString('supabase_url', _supabaseUrl);
    await prefs.setString('supabase_anon_key', _supabaseAnonKey);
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

  // Időszakos háttér kapcsolat-ellenőrzés a telefon <-> szerver (Supabase) állapotához
  // (Az időjárás-állomás saját SIM-kártyával / szolgáltatóval kommunikál, így annak státuszát ez NEM írja felül!)
  Future<void> checkConnectionHealth() async {
    if (_isSyncing || !_isAppInForeground) return;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      final bool wasIssue = hasConnectionIssue &&
          _connectionErrorCode == 'missing_config';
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
    // Kaptárhoz rendelt anyák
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
    // Kaptárhoz nem rendelt, szabad tartalék anyák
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
      _separateOverlappingHives(syncDb: true);
    }
    for (final h in _hives) {
      final clean = sanitizeHiveDisplayName(h.name);
      if (h.name != clean) {
        h.name = clean;
      }
      final genuineHans =
          h.protocol?.toLowerCase() == 'hans' ||
          h.familyFunction.toLowerCase() == 'hans';
      if (!genuineHans) {
        if (h.reportedDiseases.contains('nyulos')) {
          h.reportedDiseases.remove('nyulos');
        }
        for (final b in h.boxes) {
          if (b.isQuarantined && b.status != 'quarantine') {
            b.isQuarantined = false;
          }
        }
      }
    }
    return _hives;
  }
  List<QueenData> get queens => _queens;

  /// Kaptárhoz nem rendelt, szabad regisztrált anyák listája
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

  /// Összegyűjti az adott kaptár összes nyitott teendőjét (ütemezett kezelések/tervek,
  /// 3 napos anyazárka nyitás, 24h méhszöktetés, 3 napos varroa tálca, kritikus szirupszint)
  /// időrendbe rendezve, egységes sürgősségi színkóddal:
  /// - 7+ nap (1 hét+): `'green'`
  /// - 3–6 nap (3 nap+): `'yellow'`
  /// - 2 nap (1 nap+): `'orange'`
  /// - 0–1 nap (aznapi / másnapi): `'flashing_orange'`
  /// - < 0 nap (lejárt): `'flashing_red'`
  List<HiveTaskOverview> getOpenTasksOverviewForHive(
    HiveData targetHive, {
    DateTime? now,
  }) {
    final HiveData hive = _canonicalHive(targetHive);
    final DateTime ref = now ?? DateTime.now();
    final List<HiveTaskOverview> result = [];

    for (final t in _scheduledTasks) {
      if (t.hiveId == hive.id && !t.isCompleted) {
        if (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')) {
          continue;
        }
        final bool isSevere =
            t.category == 'hans_protocol' || t.id.startsWith('HANS_');
        result.add(
          HiveTaskOverview(
            id: t.id,
            title: t.title,
            description: t.description,
            dueDate: t.scheduledDate,
            type: 'scheduled',
            diffDays: computeTaskDiffDays(t.scheduledDate, now: ref),
            urgencyCode: computeTaskUrgencyCode(
              t.scheduledDate,
              now: ref,
              isSevereEmergency: isSevere,
            ),
          ),
        );
      }
    }

    if (hive.isLocked && hive.acousticColonyStatus != 'green') {
      result.add(
        HiveTaskOverview(
          id: 'ACOUSTIC_ALERT_${hive.id}',
          title: '🚨 Sürgős akusztikai felülvizsgálat (Anyásítási anomália)',
          description: 'Nyugtalan méhzúgás a kirágós lakat alatt!',
          dueDate: ref,
          type: 'acoustic_alert',
          diffDays: -1,
          urgencyCode: 'flashing_red',
        ),
      );
    }

    if (hive.queenReplacementState == 'introduced_cage') {
      final DateTime cageStart = hive.queenIntroducedAt ?? ref;
      final DateTime dueDate = computeQueenCageDueDate(cageStart);
      final bool alreadyInTasks = result.any(
        (t) => t.title.contains('kirágósra állítása'),
      );
      if (!alreadyInTasks) {
        result.add(
          HiveTaskOverview(
            id: 'QUEEN_CAGE_${hive.id}',
            title: 'Anyakalitka kirágósra állítása ($queenCageDurationDays nap)',
            description:
                'A $queenCageDurationDays napos beszoktatási idő letelt. Nyisd meg a cukorlepényes kirágónyílást!',
            dueDate: dueDate,
            type: 'queen_cage_switch',
            diffDays: computeTaskDiffDays(dueDate, now: ref),
            urgencyCode: computeTaskUrgencyCode(dueDate, now: ref),
          ),
        );
      }
    }

    final int escapementIndex = hive.boxes.indexWhere(
      (b) =>
          b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (escapementIndex != -1) {
      final BoxElement escBox = hive.boxes[escapementIndex];
      final DateTime startTime = escBox.statusUpdatedAt ?? ref;
      final DateTime dueDate = computeNextMorningEscapementDueDate(
        startTime,
        latitude: hive.location.latitude,
        longitude: hive.location.longitude,
      );
      final bool isOverdue = !dueDate.isAfter(ref);
      final String dueHm = formatTimeHm(dueDate);
      result.add(
        HiveTaskOverview(
          id: 'ESCAPEMENT_${escBox.code}',
          title: 'Leszöktetett fiókok elvétele',
          description:
              'Másnap reggel napkelte + 1 órakor ($dueHm) el kell venni a leszöktetett fiókokat!',
          dueDate: dueDate,
          type: 'escapement_harvest',
          diffDays: isOverdue ? -1 : computeTaskDiffDays(dueDate, now: ref),
          urgencyCode: isOverdue ? 'flashing_red' : 'flashing_orange',
        ),
      );
    }

    for (final box in hive.boxes) {
      if (box.type == 'bottom' && box.isActive) {
        final DateTime start =
            box.statusUpdatedAt ?? ref.subtract(const Duration(days: 1));
        final DateTime dueDate = start.add(
          Duration(hours: varroaBoardDurationHours),
        );
        result.add(
          HiveTaskOverview(
            id: 'BOTTOM_${box.code}',
            title: 'Aljdeszka Varroa ellenőrzés & tisztítás',
            description: 'Atkavizsgáló tálca leolvasása és tisztítása.',
            dueDate: dueDate,
            type: 'bottom_board',
            diffDays: computeTaskDiffDays(dueDate, now: ref),
            urgencyCode: computeTaskUrgencyCode(dueDate, now: ref),
          ),
        );
      }
    }

    if (hive.hasFeeder &&
        hive.feederLevelPercent <= 20.0 &&
        hive.feedingMode != 'off') {
      result.add(
        HiveTaskOverview(
          id: 'FEEDER_${hive.id}',
          title: 'Tetőetető szirup utántöltése',
          description:
              'A szirupszint alacsony (${hive.feederLevelPercent.toInt()}%).',
          dueDate: ref,
          type: 'feeder_refill',
          diffDays: 0,
          urgencyCode: 'flashing_orange',
        ),
      );
    }

    result.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return result;
  }

  HiveTaskOverview? getNextTaskOverviewForHive(
    HiveData targetHive, {
    DateTime? now,
  }) {
    final tasks = getOpenTasksOverviewForHive(targetHive, now: now);
    return tasks.isEmpty ? null : tasks.first;
  }

  static String _normalizeCalendarTaskKey(String rawTitle, String type) {
    String clean = rawTitle.trim().toLowerCase();
    clean = clean.replaceAll(RegExp(r'\s+'), ' ');
    if (type == 'escapement_harvest') return 'type:escapement_harvest';
    if (type == 'bottom_board') return 'type:bottom_board';
    if (type == 'pollen_trap') return 'type:pollen_trap';
    if (type == 'feeder_refill') return 'type:feeder_refill';
    if (type == 'queen_cage_switch') return 'type:queen_cage_switch';
    if (type == 'queen_14day_check') return 'type:queen_14day_check';
    return 'title:$clean';
  }

  static int _urgencySeverityRank(String urgencyCode) {
    switch (urgencyCode) {
      case 'flashing_red':
        return 6;
      case 'red':
        return 5;
      case 'flashing_orange':
        return 4;
      case 'orange':
        return 3;
      case 'yellow':
        return 2;
      case 'green':
      default:
        return 1;
    }
  }

  /// Visszaadja a következő `daysAhead` nap (alapból 7 nap: Ma..+7 nap) ÉS az esetleges lejárt teendők
  /// CSOPORTOSÍTOTT listáját: ha több (vagy az összes) kaptáron ugyanazon a napon azonos teendő
  /// esedékes (pl. Oxálsavas szublimálás), egyetlen közös kártyába vonja össze őket!
  List<GroupedCalendarTask> getGroupedTasksForWindow({
    int daysAhead = 7,
    bool includeOverdue = true,
    DateTime? now,
  }) {
    final DateTime ref = now ?? DateTime.now();
    final DateTime todayDay = DateTime(ref.year, ref.month, ref.day);
    final int activeHivesCount = _hives.where((h) => !h.isQuarantined).length;
    final int totalHivesCount = activeHivesCount > 0
        ? activeHivesCount
        : _hives.length;

    final Map<String, List<HiveCalendarTaskEntry>> buckets = {};
    final Map<String, DateTime> bucketDayDates = {};
    final Map<String, int> bucketDiffDays = {};

    for (final hive in _hives) {
      final List<HiveTaskOverview> openTasks = getOpenTasksOverviewForHive(
        hive,
        now: ref,
      );

      // Ha aktív a virágporgyűjtő és nincs még a napi teendők között, jelezzük a mai/holnapi ürítést
      if (hive.hasActivePollenTrap && !hive.isQuarantined) {
        final bool alreadyListed = openTasks.any(
          (t) =>
              t.type == 'pollen_trap' ||
              t.title.toLowerCase().contains('virágpor') ||
              t.title.toLowerCase().contains('pollen'),
        );
        if (!alreadyListed) {
          openTasks.add(
            HiveTaskOverview(
              id: 'POLLEN_${hive.id}',
              title: 'Virágporgyűjtő fiók napi ürítése',
              description:
                  'Aktív pollengyűjtő tálca ürítése a párásodás és penészedés elkerülésére.',
              dueDate: todayDay,
              type: 'pollen_trap',
              diffDays: 0,
              urgencyCode: 'orange',
            ),
          );
        }
      }

      for (final task in openTasks) {
        final int dDays = task.diffDays;
        if (dDays < 0 && !includeOverdue) continue;
        if (dDays > daysAhead) continue;

        final int effectiveBucketDiff = dDays < 0 ? -1 : dDays;
        final DateTime bucketDay = dDays < 0
            ? todayDay.subtract(const Duration(days: 1))
            : DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day);
        final String dayKey = dDays < 0
            ? 'OVERDUE'
            : '${bucketDay.year.toString().padLeft(4, '0')}-${bucketDay.month.toString().padLeft(2, '0')}-${bucketDay.day.toString().padLeft(2, '0')}';
        final String normKey = _normalizeCalendarTaskKey(task.title, task.type);
        final String groupKey = '$dayKey|$normKey';

        bucketDayDates[groupKey] = bucketDay;
        bucketDiffDays[groupKey] = effectiveBucketDiff;
        buckets
            .putIfAbsent(groupKey, () => <HiveCalendarTaskEntry>[])
            .add(
              HiveCalendarTaskEntry(
                taskId: task.id,
                hiveId: hive.id,
                hiveName: hive.name,
                title: task.title,
                description: task.description,
                dueDate: task.dueDate,
                type: task.type,
                urgencyCode: task.urgencyCode,
                diffDays: dDays,
              ),
            );
      }
    }

    final List<GroupedCalendarTask> groups = [];
    buckets.forEach((groupKey, entries) {
      entries.sort((a, b) => a.hiveName.compareTo(b.hiveName));
      String worstUrgency = entries.first.urgencyCode;
      for (final e in entries) {
        if (_urgencySeverityRank(e.urgencyCode) >
            _urgencySeverityRank(worstUrgency)) {
          worstUrgency = e.urgencyCode;
        }
      }
      groups.add(
        GroupedCalendarTask(
          groupKey: groupKey,
          dayDate: bucketDayDates[groupKey] ?? todayDay,
          diffDays: bucketDiffDays[groupKey] ?? 0,
          displayTitle: entries.first.title,
          sampleDescription: entries.first.description,
          type: entries.first.type,
          worstUrgencyCode: worstUrgency,
          entries: entries,
          totalActiveHiveCount: totalHivesCount,
        ),
      );
    });

    groups.sort((a, b) {
      final int dayCmp = a.diffDays.compareTo(b.diffDays);
      if (dayCmp != 0) return dayCmp;
      final int urgCmp = _urgencySeverityRank(
        b.worstUrgencyCode,
      ).compareTo(_urgencySeverityRank(a.worstUrgencyCode));
      if (urgCmp != 0) return urgCmp;
      return b.affectedHiveCount.compareTo(a.affectedHiveCount);
    });

    return groups;
  }

  /// Holnapi (másnapi, `diffDays == 1`) csoportosított teendők lekérdezése a felugró ablakhoz.
  List<GroupedCalendarTask> getTomorrowGroupedTasks({DateTime? now}) {
    return getGroupedTasksForWindow(
      daysAhead: 1,
      includeOverdue: false,
      now: now,
    ).where((g) => g.diffDays == 1).toList();
  }

  /// Mai + holnapi csoportosított feladatok száma a térképi Naptár jelvényhez.
  int getTodayAndTomorrowGroupedCount({DateTime? now}) {
    return getGroupedTasksForWindow(
      daysAhead: 1,
      includeOverdue: true,
      now: now,
    ).length;
  }

  /// Csoportosított feladat összes ütemezett elemének egyszerre történő készre jelentése.
  WeeklyTaskUrgencyCounts getWeeklyTaskCountsByUrgency({DateTime? now}) {
    final groups = getGroupedTasksForWindow(
      daysAhead: 7,
      includeOverdue: true,
      now: now,
    );
    int red = 0;
    int orange = 0;
    int yellow = 0;
    int green = 0;

    for (final group in groups) {
      for (final entry in group.entries) {
        switch (entry.urgencyCode) {
          case 'flashing_red':
          case 'red':
            red++;
            break;
          case 'flashing_orange':
          case 'orange':
            orange++;
            break;
          case 'yellow':
            yellow++;
            break;
          case 'green':
          default:
            green++;
            break;
        }
      }
    }

    return WeeklyTaskUrgencyCounts(
      red: red,
      orange: orange,
      yellow: yellow,
      green: green,
    );
  }

  int completeGroupedTask(GroupedCalendarTask group) {
    int completedCount = 0;
    final String todayIso = DateTime.now().toIso8601String().split('T').first;
    final String nowUtcIso = DateTime.now().toUtc().toIso8601String();

    for (final entry in group.entries) {
      if (!entry.isCompletableScheduled) continue;
      for (final t in _scheduledTasks) {
        if (t.id == entry.taskId && !t.isCompleted) {
          t.isCompleted = true;
          completedCount++;
          if (t.dbId != null) {
            _patchToSupabase('treatments', 'id=eq.${t.dbId}', {
              'is_completed': true,
              'notes': 'Csoportosan elvégezve: ${t.description}',
              'updated_at': nowUtcIso,
            });
          } else {
            _postToSupabase('treatments', {
              'monitor_mac': t.hiveId,
              'category': t.category,
              'treatment_type': t.title,
              'scheduled_date': todayIso,
              'is_completed': true,
              'notes': 'Csoportosan elvégezve: ${t.description}',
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
    }

    if (completedCount > 0) {
      _saveHivesBoxesLocally(immediate: true);
      notifyListeners();
    }
    return completedCount;
  }

  /// Új teendő / kezelés ütemezése egyszerre több vagy az ÖSSZES kaptárra (pl. Oxálsavas szublimálás).
  int scheduleBatchTaskForHives({
    required List<HiveData> targetHives,
    required String title,
    String description = '',
    required DateTime scheduledDate,
    String category = 'kezeles',
  }) {
    final String cleanTitle = title.trim();
    if (cleanTitle.isEmpty || targetHives.isEmpty) return 0;

    final DateTime normDate = DateTime(
      scheduledDate.year,
      scheduledDate.month,
      scheduledDate.day,
      9,
      0,
    );
    final String dateIso = normDate.toIso8601String().split('T').first;
    final int batchTs = DateTime.now().millisecondsSinceEpoch;
    int added = 0;

    for (final rawHive in targetHives) {
      final hive = _canonicalHive(rawHive);
      if (hive.isQuarantined) continue;

      final bool duplicate = _scheduledTasks.any(
        (t) =>
            !t.isCompleted &&
            t.hiveId == hive.id &&
            t.title.trim().toLowerCase() == cleanTitle.toLowerCase() &&
            t.scheduledDate.year == normDate.year &&
            t.scheduledDate.month == normDate.month &&
            t.scheduledDate.day == normDate.day,
      );
      if (duplicate) continue;

      final task = ScheduledTask(
        id: 'BATCH_${hive.id}_${batchTs}_$added',
        hiveId: hive.id,
        category: category,
        title: cleanTitle,
        description: description.trim().isNotEmpty
            ? description.trim()
            : 'Csoportosan ütemezett teendő ($dateIso).',
        scheduledDate: normDate,
        isCompleted: false,
      );
      _scheduledTasks.add(task);
      added++;

      _postToSupabase('treatments', {
        'monitor_mac': task.hiveId,
        'category': task.category,
        'treatment_type': task.title,
        'scheduled_date': dateIso,
        'is_completed': false,
        'notes': task.description,
      }).then((inserted) {
        final int? newId = (inserted?['id'] as num?)?.toInt();
        if (newId != null && task.dbId == null) {
          task.dbId = newId;
          _saveHivesBoxesLocally();
        }
      });

      logHistoryEvent(
        hive.id,
        'feladat_utemezes',
        'Teendő ütemezve ($dateIso): $cleanTitle',
      );
    }

    if (added > 0) {
      // Ha holnapra vettünk fel új feladatot, engedélyezzük újra a másnapi összefoglaló felugrását igény szerint
      _saveHivesBoxesLocally();
      notifyListeners();
    }
    return added;
  }

  // ==========================================================================
  // KRITIKUS VÉSZRIASZTÁSOK (SZIRÉNA + VILLOGÁS OK-IG) ÉS MÁSNAPI EMLÉKEZTETŐ
  // ==========================================================================

  String _todayPopupKey([DateTime? now]) {
    final d = now ?? DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  bool shouldAutoShowTomorrowPopup([DateTime? now]) {
    final String todayKey = _todayPopupKey(now);
    if (_lastTomorrowPopupDay == todayKey) return false;
    return getTomorrowGroupedTasks(now: now).isNotEmpty;
  }

  Future<void> markTomorrowPopupShownToday([DateTime? now]) async {
    final String todayKey = _todayPopupKey(now);
    _lastTomorrowPopupDay = todayKey;
    try {
      final prefs = await _getPrefs();
      await prefs.setString('last_tomorrow_popup_day', todayKey);
    } catch (_) {}
  }

  void triggerEmergencyAlert({
    required String id,
    required String category,
    required String title,
    required String message,
    String? hiveId,
    String? hiveName,
    bool isTest = false,
  }) {
    if (!isTest && _ackKeys.contains(id)) return;
    final existingIdx = pendingAppAlerts.indexWhere((a) => a.id == id);
    final event = AppAlertEvent(
      id: id,
      category: category,
      title: title,
      message: message,
      hiveId: hiveId,
      hiveName: hiveName,
      createdAt: DateTime.now(),
      isTest: isTest,
    );
    if (existingIdx >= 0) {
      pendingAppAlerts[existingIdx] = event;
    } else {
      pendingAppAlerts.insert(0, event);
    }
    notifyListeners();
  }

  void acknowledgeAlert(String alertId) {
    _ackKeys.add(alertId);
    pendingAppAlerts.removeWhere((a) => a.id == alertId);
    notifyListeners();
  }

  static String _urgentCheckSignature(HiveData h) =>
      '${h.status}|${h.temp.toStringAsFixed(1)}|${h.weight.toStringAsFixed(1)}|${h.zcr.toStringAsFixed(0)}';

  bool isUrgentHiveCheckDismissed(HiveData targetHive) {
    final HiveData h = _canonicalHive(targetHive);
    return _urgentSigs[h.id] == _urgentCheckSignature(h);
  }

  /// Az "Azonnali fészekvizsgálat & Családmentés" teendő kézi készre jelentése / nyugtázása
  /// anélkül, hogy kötelező lenne fias keretes felerősítést rögzíteni.
  Future<void> acknowledgeUrgentHiveCheck(HiveData targetHive) async {
    final HiveData h = _canonicalHive(targetHive);
    if (!h.isQuarantined &&
        (h.status == 'red' || h.status == 'flashing_red')) {
      h.status = 'green';
      targetHive.status = 'green';
      for (final b in h.boxes) {
        if (!b.isQuarantined &&
            (b.status == 'red' || b.status == 'flashing_red')) {
          b.status = 'green';
        }
      }
    }
    _urgentSigs[h.id] = _urgentCheckSignature(h);
    try {
      final prefs = await _getPrefs();
      await prefs.setString(
        'dismissed_urgent_checks',
        jsonEncode(_urgentSigs),
      );
    } catch (_) {}

    updateHive(
      h,
      historyEventType: 'feszekvizsgalat_kesz',
      historyDescription:
          'Azonnali fészekvizsgálat & családmentés kézzel készre jelentve (nyugtázva).',
    );
  }

  /// Kaptár borulás / felborulás azonnali vészriasztás kiváltása (villogás + némítást felülíró sziréna OK-ig).
  void triggerHiveTiltEmergency(
    HiveData targetHive, {
    double tiltDegrees = 48.0,
    bool isTest = false,
  }) {
    final hive = _canonicalHive(targetHive);
    final String alertId = isTest
        ? 'TEST_TILT_${DateTime.now().millisecondsSinceEpoch}'
        : 'TILT_${hive.id}';
    if (!isTest) {
      hive.status = 'flashing_red';
      hive.updatedAt = DateTime.now().toUtc();
      logHistoryEvent(
        hive.id,
        'kaptar_borulas_veszjelzes',
        '🚨 KAPTÁR BORULÁS / DŐLÉS ÉSZLELVE: ${hive.name} (${tiltDegrees.toStringAsFixed(0)}° elmozdulás)!',
      );
      sendNtfyNotification(
        'VÉSZHELYZET! A(z) ${hive.name} (${hive.id}) kaptár felborult vagy veszélyesen megdőlt (${tiltDegrees.toStringAsFixed(0)}°)! Azonnali helyszíni beavatkozás szükséges!',
        title: '🚨 KAPTÁR BORULÁS: ${hive.name}',
        priority: 5,
        tags: 'rotating_light,warning,sos',
      );
      _saveHivesBoxesLocally();
    }
    triggerEmergencyAlert(
      id: alertId,
      category: 'hive_tilt',
      title: isTest
          ? '🚨 BORULÁS TESZT: ${hive.name}'
          : '🚨 KAPTÁR BORULÁS / DŐLÉS: ${hive.name}',
      message:
          'A(z) ${hive.name} szenzora kritikus dőlést (${tiltDegrees.toStringAsFixed(0)}°) jelzett!\n\n'
          'Ellenőrizd azonnal a telephelyet (vihar, vadkár, állvány süllyedés vagy illetéktelen bolygatás)!',
      hiveId: hive.id,
      hiveName: hive.name,
      isTest: isTest,
    );
  }

  /// Élő telephelyi vészhelyzetek automatikus kiértékelése:
  /// ha új kritikus vészhelyzet áll fenn, beteszi a nyugtázásra váró szirénás riasztások közé;
  /// ha pedig egy korábbi hiba megszűnt, törli a nyugtázási kulcsot, hogy legközelebb újra riasszon.
  void evaluateLiveEmergencies({bool notify = false}) {
    final Set<String> activeConditionIds = <String>{};
    bool changed = false;

    // 1. Szirupszivattyú vészretesz (csőtörés / timeout)
    if (_syrupPump.isPumpInterlocked || _syrupPump.status == 'blinking_red') {
      const String id = 'PUMP_INTERLOCK';
      activeConditionIds.add(id);
      if (!_ackKeys.contains(id) &&
          !pendingAppAlerts.any((a) => a.id == id)) {
        pendingAppAlerts.add(
          AppAlertEvent(
            id: id,
            category: 'pump_emergency',
            title: '🚨 SZIRUPSZIVATTYÚ VÉSZLEÁLLÍTÁS!',
            message:
                _syrupPump.emergencyStopReason ??
                'A szivattyú szintemelkedési hiba (csőtörés / dugulás / üres tartály) miatt villogó piros reteszre állt!',
            createdAt: DateTime.now(),
          ),
        );
        changed = true;
      }
    }

    // 2. Itató fagyveszély / vészretesz
    if (_waterer.isInterlocked || _waterer.waterTemp <= 1.0) {
      const String id = 'WATERER_EMERGENCY';
      activeConditionIds.add(id);
      if (!_ackKeys.contains(id) &&
          !pendingAppAlerts.any((a) => a.id == id)) {
        pendingAppAlerts.add(
          AppAlertEvent(
            id: id,
            category: 'storm_freeze',
            title: _waterer.waterTemp <= 1.0
                ? '❄️ ITATÓ FAGYVESZÉLY (${_waterer.waterTemp.toStringAsFixed(1)} °C)!'
                : '🚨 VÍZADAGOLÓ VÉSZLEÁLLÍTÁS!',
            message:
                _waterer.emergencyStopReason ??
                'Kritikus állapot az itatónál (${_waterer.waterTemp.toStringAsFixed(1)} °C, szint: ${_waterer.waterLevel.toInt()}%).',
            createdAt: DateTime.now(),
          ),
        );
        changed = true;
      }
    }

    // 3. Kaptár-szintű vészhelyzetek (Hans-zárlat)
    for (final h in _hives) {
      if (h.isQuarantined) {
        final String id = 'HANS_${h.id}';
        activeConditionIds.add(id);
        if (!_ackKeys.contains(id) &&
            !pendingAppAlerts.any((a) => a.id == id)) {
          pendingAppAlerts.add(
            AppAlertEvent(
              id: id,
              category: 'hans_acoustic',
              title: '🔥 HANS-ZÁRLAT AKTÍV: ${h.name}',
              message:
                  'A(z) ${h.name} teljes tornya hatósági zárlat alatt áll (Nyúlós költésrothadás). Semmilyen fiók vagy keret nem vihető át máshova!',
              hiveId: h.id,
              hiveName: h.name,
              createdAt: DateTime.now(),
            ),
          );
          changed = true;
        }
      }
    }

    // Ha egy vészhelyzet közben elhárult, töröljük a nyugtázási memóriából, hogy jövőbeli ismétlődéskor újra szóljon
    _ackKeys.removeWhere(
      (ackId) =>
          (ackId == 'PUMP_INTERLOCK' ||
              ackId == 'WATERER_EMERGENCY' ||
              ackId.startsWith('HANS_')) &&
          !activeConditionIds.contains(ackId),
    );
    final int beforeLen = pendingAppAlerts.length;
    pendingAppAlerts.removeWhere(
      (a) =>
          !a.isTest &&
          (a.id == 'PUMP_INTERLOCK' ||
              a.id == 'WATERER_EMERGENCY' ||
              a.id.startsWith('HANS_')) &&
          !activeConditionIds.contains(a.id),
    );
    if (pendingAppAlerts.length != beforeLen) {
      changed = true;
    }

    if (changed && notify) {
      notifyListeners();
    }
  }
  StationData get weatherStation => _weatherStation;
  WatererData get waterer => _waterer;
  SyrupPumpData get syrupPump {
    if (_didPlacePumpNearHives != true && _hives.isNotEmpty) {
      _didPlacePumpNearHives = true;
      _ensureSyrupPumpNearHives(syncDb: true);
    }
    return _syrupPump;
  }

  /// A központi szirupadagolót közvetlenül a kaptársor mellé (~11-12 méterre) helyezi,
  /// ha még a régi távoli alapértelmezett koordinátán volt vagy még nem futott le az áthelyezés.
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
    // A szélső (jobb oldali) kaptároszlop átlagos szélességi fokához igazítjuk, közvetlenül melléjük (~11-12m)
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

    // Biztosítjuk, hogy ne takarjon ki egyetlen kaptárt vagy más eszközt sem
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
    _getPrefs().then((prefs) {
      prefs.setBool('pump_placed_near_hives_v1', true);
    });
    _saveHivesBoxesLocally();

    if (syncDb && _supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
      _patchToSupabase('syrup_pumps', 'id=eq.${_syrupPump.id}', {
        'latitude': targetLoc.latitude,
        'longitude': targetLoc.longitude,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    return true;
  }

  Map<String, String> get _headers => {
    'apikey': _supabaseAnonKey,
    'Authorization': 'Bearer $_supabaseAnonKey',
    'Content-Type': 'application/json',
    'Prefer': 'return=representation',
  };

  dynamic findElementByCode(String scannedCode) {
    final cleanCode = scannedCode.trim();
    for (var hive in _hives) {
      if (hive.id == cleanCode) {
        return hive;
      }
      for (var box in hive.boxes) {
        if (box.code == cleanCode || box.secondaryCode == cleanCode) {
          return {'hive': hive, 'box': box};
        }
      }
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

  void _syncQueenToSupabase(QueenData queen) {
    final idx = _queens.indexWhere((q) => q.id == queen.id);
    if (idx >= 0) {
      _queens[idx] = queen;
    } else {
      _queens.add(queen);
    }
    _patchToSupabase('queens', 'queen_number=eq.${queen.id}', {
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

  /// Automatikusan szétválasztja az egymásra csúszott (azonos vagy <4.5m-en belüli) kaptár-koordinátákat
  /// a telephelyi rácson, hogy egyetlen család se takarja ki a másikat a térképen.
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
    final String nowIso = DateTime.now().toUtc().toIso8601String();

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
      _saveHivesBoxesLocally();
    }
    return anyMoved;
  }

  /// Térképi szerkesztő módban áthúzott kaptárak és telephelyi egységek pozícióinak mentése az adatbázisba és a history-ba
  void saveMapLayoutPositions() {
    _separateOverlappingHives(syncDb: false);
    final nowUtc = DateTime.now().toUtc();
    for (final hive in _hives) {
      hive.updatedAt = nowUtc;
      _patchToSupabase(
        'monitors',
        'mac_address=eq.${hive.id}',
        _buildMonitorPayload(hive),
      );
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      'MAP_LAYOUT',
      'terkep_elrendezes',
      'Telephelyi térkép ikon-elrendezés frissítve (${_hives.length} kaptár + állomás/itató/szivattyú koordináták mentve).',
      metadata: {
        'hives': _hives
            .map(
              (h) => {
                'id': h.id,
                'name': h.name,
                'lat': h.location.latitude,
                'lng': h.location.longitude,
                'heading': h.entranceHeading,
              },
            )
            .toList(),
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
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// Irodai törzsadat (új katalóguselem) mentése az adatbázisba és a history-ba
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
    _saveHivesBoxesLocally();
    notifyListeners();
  }

  /// Feldolgozói méztároló hordó / vödör állapotának kétirányú mentése (helyi + Supabase `honey_containers`)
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
    _saveHivesBoxesLocally();
    notifyListeners();
  }

  void addQueen(QueenData queen, {String? hiveId}) {
    _syncQueenToSupabase(queen);
    logHistoryEvent(
      hiveId ?? 'OFFICE',
      'uj_anya',
      'Méhanya rögzítve / frissítve: ${queen.id} (${queen.origin}, évjárat: ${queen.vintage}).',
      metadata: queen.toJson(),
    );
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void addHive(HiveData hive) {
    if (!hive.boxes.any((b) => b.type == 'bottom')) {
      final bottomBox = BoxElement(
        name: 'Aljdeszka',
        code: '${hive.id}_BOT',
        type: 'bottom',
        size: 'bottom',
        isActive: false,
      );
      hive.boxes.insert(0, bottomBox);
    } else {
      hive.boxes.removeWhere((b) => b.type == 'bottom');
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
    _saveHivesBoxesLocally(immediate: true);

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
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// Szinkronba hozza a keretes fiókok pozícióalapú szerepét ('brood_box' / 'honey' / 'demaree')
  /// a memóriában ÉS a Supabase `bodies` táblájában.
  void _syncPositionalBoxRoleChanges(HiveData hive, {BoxElement? skipBox}) {
    final List<BoxElement> changed = hive.applyPositionalBoxRoles();
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    for (final b in changed) {
      if (identical(b, skipBox)) continue;
      if (b.dbId != null) {
        _patchToSupabase('bodies', 'id=eq.${b.dbId}', {
          'body_function': b.type,
          'name': b.name,
          'updated_at': nowIso,
        });
      }
    }
  }

  /// Atomikus, teljes kaptártorony szinkronizálás a Supabase `public.bodies` táblájába:
  /// törli a kaptár régi (esetleg eltérő `body_function` kódú vagy árva) sorait, majd egyetlen
  /// sorrendhű kötegben beszúrja az aktuális tornyot, és ellenőrzi, hogy a szerver befogadta-e.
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
        final String encodedMac = Uri.encodeComponent(mac);
        final delRes = await _httpClient
            .delete(
              Uri.parse(
                '$_supabaseUrl/rest/v1/bodies?monitor_mac=eq.$encodedMac',
              ),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 5));
        if (delRes.statusCode < 200 || delRes.statusCode >= 300) {
          return;
        }

        // Ellenőrizzük, hogy nem maradt-e bent régi sor (pl. hiányzó DELETE RLS jogosultság miatt)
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
            // A szerver RLS szabálya nem engedte a régi fióksorok törlését: a helyi torony marad a mérvadó!
            return;
          }
        }

        final List<BoxElement> snapshotBoxes = List<BoxElement>.from(
          hive.boxes,
        );
        int insertedCount = 0;
        for (int i = 0; i < snapshotBoxes.length; i++) {
          final box = snapshotBoxes[i];
          final payload = _buildBodyPayload(mac, box, i + 1);
          final res = await _postWithSchemaFallback('bodies', payload);
          if (res.statusCode >= 200 && res.statusCode < 300) {
            insertedCount++;
            if (res.body.isNotEmpty) {
              final decoded = jsonDecode(res.body);
              Map<String, dynamic>? row;
              if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
                row = Map<String, dynamic>.from(decoded.first as Map);
              } else if (decoded is Map) {
                row = Map<String, dynamic>.from(decoded);
              }
              final int? newId = (row?['id'] as num?)?.toInt();
              if (newId != null) {
                box.dbId = newId;
              }
            }
          }
        }

        await _patchWithSchemaFallback(
          'monitors',
          'mac_address=eq.$mac',
          {
            'tower_updated_at': hive.towerUpdatedAt.toUtc().toIso8601String(),
            'updated_at': hive.updatedAt.toUtc().toIso8601String(),
            'feeding_mode': hive.feedingMode,
            'is_auto_paired': hive.isAutoPaired,
            'paired_tank_id': hive.pairedTankId,
          },
        );

        if (insertedCount == snapshotBoxes.length) {
          _towerDirtyHives.remove(mac);
          await _saveHivesBoxesLocally();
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
    });
    return next;
  }

  /// Kaptár állapotának mentése a Supabase `public.monitors` táblájába visszaigazolás-ellenőrzéssel:
  /// csak akkor törli a helyi `state_dirty` jelzőt, ha a szerver ténylegesen visszaadta a frissített sort!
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
      if (res.statusCode >= 200 && res.statusCode < 300 && res.body.isNotEmpty) {
        final decoded = jsonDecode(res.body);
        Map<String, dynamic>? savedRow;
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
          savedRow = Map<String, dynamic>.from(decoded.first as Map);
        } else if (decoded is Map) {
          savedRow = Map<String, dynamic>.from(decoded);
        }
        if (savedRow != null &&
            savedRow.containsKey('status') &&
            savedRow.containsKey('family_function') &&
            savedRow['status']?.toString() == hive.status &&
            savedRow['family_function']?.toString() == hive.familyFunction) {
          _stateDirtyHives.remove(mac);
          await _saveHivesBoxesLocally();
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
      }
    } catch (e) {
      _recordExceptionConnectionError(e);
    }
    // A `mac` a `_stateDirtyHives`-ban marad (és a `local_hives_boxes`-ban lemezre van mentve),
    // így ha az appot kilövik vagy megszakad a kapcsolat, a következő induláskor a `syncWithSupabase()`
    // automatikusan befejezi a legfrissebb állapot felküldését!
  }

  /// Demaree (szaporítás) mód be- vagy kikapcsolása a kaptártornyon:
  /// ha aktív és van anyarács, a legfelső keretes fiók szerepe Fészek (Demaree) lesz!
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
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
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
      return; // Egynél több tető szigorúan tiltott
    }
    if (isBottom &&
        hive.boxes.any(
          (b) => b.type == 'bottom' || b.name.toLowerCase().contains('alj'),
        )) {
      return; // Egynél több aljdeszka szigorúan tiltott
    }
    if (isPollen &&
        hive.boxes.any(
          (b) =>
              b.type == 'pollen_trap' ||
              b.name.toLowerCase().contains('pollen') ||
              b.name.toLowerCase().contains('virágpor'),
        )) {
      return; // Egynél több pollengyűjtő szigorúan tiltott
    }
    if (isFeeder &&
        hive.boxes.any(
          (b) =>
              b.type == 'feeder' ||
              b.type == 'roof_feeder' ||
              b.name.toLowerCase().contains('etet'),
        )) {
      return; // Egynél több tetőetető szigorúan tiltott
    }
    if (isPropolis && hive.boxes.any(isPropolisGridBox)) {
      return; // Egynél több propoliszháló szigorúan tiltott
    }
    if (!hive.canFitAdditionalBox(box)) {
      debugPrint(
        'Toronymagasság korlát: ${hive.name} már elérte a max. 4 teljes fiókot (${hive.formattedBoxEquivalent}/4), ${box.name} nem adható hozzá!',
      );
      return; // Szigorúan maximum 4 teljes (vagy 8 db 1/2) fiók!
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
    sortHiveBoxes(hive.boxes); // Szigorú méhészeti szabályok betartása (pollengyűjtő közvetlenül az aljdeszkán, tetőetető közvetlenül a tető alatt)
    // Pozícióalapú szerep (anyarács alatt: fészek, felette: méztér / Demaree legfelül: fészek)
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
    _saveHivesBoxesLocally(immediate: true);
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
    // Szigorú szabály: pollengyűjtő csak közvetlenül az aljdeszkán, tetőetető csak a dekli alatt lehet!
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
      // Feljebb mozgatás a képernyőn (a tető felé haladva a toronyban)
      targetIndex = currentIndex + 1;
      if (targetIndex >= hive.boxes.length) return;
      final target = hive.boxes[targetIndex];
      // Nem lehet a tető, a tetőetető vagy a propoliszháló helyére / fölé tolni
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
      // Lejjebb mozgatás a képernyőn (az aljdeszka felé haladva a toronyban)
      targetIndex = currentIndex - 1;
      if (targetIndex < 0) return;
      final target = hive.boxes[targetIndex];
      // Nem lehet az aljdeszka vagy a pollengyűjtő helyére / alá tolni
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

    // Pozíciók újraindexelése és pozícióalapú fiókszerepek frissítése (pl. anyarács áthelyezésekor!)
    hive.towerUpdatedAt = DateTime.now().toUtc();
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _towerDirtyHives.add(hive.id);
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    hive.applyPositionalBoxRoles();

    // Szöktető esetén nem írjuk felül az updated_at mezőt, hogy a leszöktetés kezdési ideje sose vesszen el!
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
    _saveHivesBoxesLocally(immediate: true);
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

    // Ha a toronyban máshol volt már szöktető, azt eltávolítjuk és áthelyezzük az új fiók alá
    final existingEscapementIdx = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (existingEscapementIdx != -1) {
      // Ha már közvetlenül ez alatt a fiók alatt volt, nincs további teendő
      if (existingEscapementIdx == targetIndex - 1) return;
      final oldEscapement = hive.boxes.removeAt(existingEscapementIdx);
      if (oldEscapement.dbId != null) {
        _deleteFromSupabase('bodies', 'id=eq.${oldEscapement.dbId}');
      }
      // Index újraszámítása az eltávolítás után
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

    // Beillesztjük közvetlenül a kiválasztott fiók ALÁ
    // (a targetIndex pozícióra szúrjuk be, így a célfiók és a felette lévő összes fiók feljebb tolódik)
    hive.boxes.insert(targetIndex, escapementBox);
    hive.towerUpdatedAt = startLocal.toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);

    // Pozíciók újraindexelése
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

    // Tisztítjuk az esetleges feladatokat, a méhszöktetés a toronyban lévő Szöktető kereten él visszaszámlálóval
    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  void insertEscapeBoardUnderHoney(HiveData hive, BoxElement honeyBox) {
    insertEscapeBoardUnderBox(hive, honeyBox);
  }

  void removeBoxFromHive(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (box.type == 'bottom')
      return; // Az aljdeszka a kaptár fix alapeleme, nem törölhető
    final int removedIdx = hive.boxes.indexWhere(
      (b) =>
          identical(b, box) ||
          (box.dbId != null && b.dbId == box.dbId) ||
          (box.code.isNotEmpty && b.code == box.code),
    );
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
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    // Ha anyarácsot vagy legfelső fiókot vettünk ki, a fennmaradó fiókok szerepe automatikusan frissül!
    if (!hive.hasQueenExcluder && hive.isDemaree) {
      hive.isDemaree = false;
    }
    hive.applyPositionalBoxRoles();

    // Ha szöktetőt veszünk ki, töröljük a kapcsolódó 24 órás feladatot is
    if (box.type == 'escapement' ||
        box.name.toLowerCase().contains('szöktet')) {
      scheduledTasks.removeWhere(
        (t) =>
            t.hiveId == hive.id &&
            (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
      );
    }

    // Ha tetőetetőt vettünk le, és nem maradt etető a kaptáron, állítsuk le az etetési módot is
    if (isFeederBox(box) && !hive.hasFeeder) {
      hive.feedingMode = 'off';
      hive.isAutoPaired = false;
      hive.pairedTankId = null;
      _syrupPump.pairedHiveNames.remove(hive.name);
    }

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'torony_csokkentes',
      'Toronyelem eltávolítva: ${box.name}${box.size.isNotEmpty ? " (${box.size})" : ""}.',
      metadata: box.toJson(),
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// Szöktetés kész: eltávolítja a méhszöktetőt és az összes felette lévő fiókot (tető kivételével).
  /// A szöktető ALATT lévő fiókok (fészek, alsóbb mézterek, aljdeszka) garantáltan érintetlenül a kaptáron maradnak!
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

    // 1. Különválogatjuk a megmaradó és az elveendő fiókokat:
    // - Ami a szöktető ALATT van (i < escapementIndex): BIZTOSAN MEGMARAD (aljdeszka, fészek, alsóbb mézterek)
    // - Maga a szöktető (i == escapementIndex): ELVÉTELRE KERÜL
    // - Ami a szöktető FELETT van (i > escapementIndex):
    //     - Ha tető (dekli): MEGMARAD A KAPTÁRON!
    //     - Ha fiók (méztér, kiegészítő): ELVÉTELRE KERÜL
    final List<BoxElement> remainingBoxes = [];
    final List<BoxElement> removedBoxes = [];

    // Alatta lévő elemek: mind érintetlenül megmarad a kaptáron
    for (int i = 0; i < escapementIndex; i++) {
      remainingBoxes.add(hive.boxes[i]);
    }

    // Maga a szöktető elvételre kerül
    removedBoxes.add(escapementBox);

    // Felette lévő elemek: a tető megmarad, a mézterek elvételre kerülnek
    for (int i = escapementIndex + 1; i < hive.boxes.length; i++) {
      final b = hive.boxes[i];
      if (isRoofBox(b)) {
        remainingBoxes.add(b);
      } else {
        removedBoxes.add(b);
      }
    }

    // Biztosítjuk, hogy a tető mindig a torony tetején legyen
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

    // 2. Csere a megmaradó fiókokra (garantáltan érintetlen marad minden alsó fiók)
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
    hive.applyPositionalBoxRoles();

    // 4. Kapcsolódó méhszöktetési feladatok törlése
    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
    );

    // 5. Pozíciók újrarendezése és atomikus Supabase toronyszinkron
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);

    final int removedSuperCount =
        removedBoxes.length - 1; // Szöktető nélkül az elvett mézterek száma

    _postToSupabase('history_logs', {
      'monitor_mac': hive.id,
      'event_type': 'pergetes',
      'description':
          'Szöktetés kész: $removedSuperCount db méztéri fiók és a méhszöktető elvéve a toronyból. Megmaradt fiókok száma: ${hive.boxes.length}.',
    });

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
    return removedSuperCount;
  }

  /// Visszaadja a kaptáron aktív vagy függőben lévő gyógykezelés / teendő okát,
  /// vagy `null`-t, ha nincs aktív/függő kezelés.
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

  /// Igaz, ha a kaptáron NINCS extra felépítmény (torony), ÉS nincs sem függő kezelés,
  /// sem egészségügyi / anya- / gyengeségi probléma vagy betegség — így a pollengyűjtő
  /// bekapcsolásakor figyelmeztetés nélkül automatikusan átállhat virágporgyűjtésre.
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

  /// Bekapcsolja a pollengyűjtőt, és ha a család még nem virágporgyűjtő feladatú volt,
  /// automatikusan átállítja a `familyFunction` értékét `'pollen'`-re (mentve Supabase-be és a naplóba).
  /// Visszatérési érték: `true`, ha a családfunkció automatikusan átállt `'pollen'`-re.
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
    for (final b in hive.boxes) {
      if (identical(b, box) ||
          (box.dbId != null && b.dbId == box.dbId) ||
          (box.code.isNotEmpty && b.code == box.code) ||
          b.type == box.type) {
        b.isActive = newValue;
        b.statusUpdatedAt = box.statusUpdatedAt;
        b.updatedAt = box.updatedAt;
        break;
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

    if (box.dbId != null) {
      _patchToSupabase('bodies', 'id=eq.${box.dbId}', patchPayload);
    } else {
      _syncHiveTowerToSupabase(hive);
    }

    logHistoryEvent(
      hive.id,
      box.type == 'bottom' ? 'atkaellenőrzés' : 'pollengyűjtő',
      eventDesc,
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    _saveHivesBoxesLocally(immediate: true);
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

  /// Általános kezelés / etetés / higiéniai beavatkozás rögzítése a treatments és a history_logs táblákba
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

  /// Feloldja a kanonikus (élő) `HiveData` példányt a `_hives` listából, és szinkronban tartja
  /// az esetleg korábban átadott példány mezőit is, hogy minden nyitott panel azonnal frissüljön.
  HiveData resolveLiveHive(HiveData fallback) {
    final HiveData? canonical = getHiveById(fallback.id);
    if (canonical == null) return fallback;
    if (!identical(canonical, fallback)) {
      _copyHiveMutableState(canonical, fallback);
    }
    return canonical;
  }

  /// Kényszerített, azonnali UI-értesítés kaptár-konfiguráció jóváhagyásakor / bezárásakor.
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
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// Kiszámítja, hogy melyik család (legfeljebb a telephely top 20%-a, pl. 4-9 kaptárnál max. 1 db!)
  /// kaphat Rekorder (⭐) státuszt: nem lehet minden család rekorder!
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
        avgWeight += h.weight;
        weightCount++;
      }
    }
    if (weightCount > 0) {
      avgWeight /= weightCount;
    }

    // Csak az egyedileg kiváló (isRekorderEligible) ÉS a telephelyi átlagsúlyt legalább 5%-kal
    // meghaladó családok indulhatnak a Rekorder címért
    final candidates = activeHives.where((h) {
      if (!h.isRekorderEligible) return false;
      if (avgWeight > 0 && h.weight < avgWeight * 1.05) return false;
      return true;
    }).toList();

    if (candidates.isEmpty) return;

    candidates.sort((a, b) {
      final scoreA = (a.positiveEvaluationCount * 3.0) + a.weight;
      final scoreB = (b.positiveEvaluationCount * 3.0) + b.weight;
      return scoreB.compareTo(scoreA);
    });

    // Legfeljebb a telephely top 20%-a (2-9 család esetén szigorúan maximum 1 család!) lehet Rekorder
    final int maxRekorders = math.max(1, (activeHives.length * 0.20).floor());
    for (int i = 0; i < candidates.length && i < maxRekorders; i++) {
      candidates[i].isApiaryRekorder = true;
    }
  }

  /// Átvizsgálja a korábban már felerősített családokat a többi (kontroll) családhoz képest.
  /// Ha egy felerősített család ismét legyengül (relatív súly-, fészekhő-, népesedési/zúgás-elmaradás
  /// vagy negatív állapot/bírálat miatt), felkiáltójeles visszaesést rögzít és naplózza a history_logs-ba.
  void evaluateColonyRelapses({HiveData? onlyHive, bool notify = false}) {
    final targets = onlyHive != null ? <HiveData>[onlyHive] : _hives;
    bool changed = false;

    for (final hive in targets) {
      if (!hive.wasEverStrengthened || hive.isQuarantined) continue;
      // Frissen (6 órán belül) erősített családnál megvárjuk az új valós méréseket,
      // hogy az erősítés után azonnal ne ugorjon vissza relatív lemaradásra
      if (hive.lastStrengthenedAt != null &&
          DateTime.now().difference(hive.lastStrengthenedAt!).inHours < 6 &&
          !hive.hasIntrinsicWeakness) {
        continue;
      }

      List<HiveData> peers = _hives
          .where(
            (h) =>
                h.id != hive.id &&
                !h.isQuarantined &&
                !h.hasRelapsedAfterStrengthening &&
                !h.hasIntrinsicWeakness,
          )
          .toList();
      if (peers.isEmpty) {
        peers = _hives
            .where((h) => h.id != hive.id && !h.isQuarantined)
            .toList();
      }

      double avgPeerComparableWeight = 0.0;
      int weightPeers = 0;
      double avgPeerTemp = 0.0;
      int tempPeers = 0;
      double avgPeerZcr = 0.0;
      int zcrPeers = 0;

      for (final p in peers) {
        if (p.weight > 0) {
          avgPeerComparableWeight += p.comparableNestWeight;
          weightPeers++;
        }
        if (p.temp > 0) {
          avgPeerTemp += p.temp;
          tempPeers++;
        }
        if (p.zcr > 0) {
          avgPeerZcr += p.zcr;
          zcrPeers++;
        }
      }
      if (weightPeers > 0) avgPeerComparableWeight /= weightPeers;
      if (tempPeers > 0) avgPeerTemp /= tempPeers;
      if (zcrPeers > 0) avgPeerZcr /= zcrPeers;

      String? detectedRelapse;

      // 1. Összehasonlítás a többi családdal (relatív lemaradás a telephely átlagától)
      if (weightPeers > 0 &&
          hive.weight > 0 &&
          hive.comparableNestWeight < avgPeerComparableWeight * 0.80) {
        detectedRelapse =
            'súlyban elmarad a többi családtól (${hive.comparableNestWeight.toStringAsFixed(1)} kg vs. átlag ${avgPeerComparableWeight.toStringAsFixed(1)} kg)';
      } else if (hive.weightAtStrengthening != null &&
          hive.weight > 0 &&
          hive.weight <= hive.weightAtStrengthening! - 4.0 &&
          (weightPeers == 0 ||
              hive.comparableNestWeight < avgPeerComparableWeight * 0.88)) {
        detectedRelapse =
            'erősítés óta ${(hive.weightAtStrengthening! - hive.weight).toStringAsFixed(1)} kg visszaesés a többihez képest';
      } else if (tempPeers > 0 &&
          avgPeerTemp >= 33.0 &&
          hive.temp > 0 &&
          hive.temp <= avgPeerTemp - 2.2) {
        detectedRelapse =
            'fészekhő elmarad a többi családtól (${hive.temp.toStringAsFixed(1)} °C vs. átlag ${avgPeerTemp.toStringAsFixed(1)} °C)';
      } else if (zcrPeers > 0 &&
          avgPeerZcr >= 3200.0 &&
          hive.zcr > 0 &&
          hive.zcr <= avgPeerZcr * 0.78) {
        detectedRelapse =
            'népességzúgás gyengébb a többi családnál (${hive.zcr.toStringAsFixed(0)} Hz vs. átlag ${avgPeerZcr.toStringAsFixed(0)} Hz)';
      } else if (hive.hasIntrinsicWeakness) {
        if (hive.status == 'yellow' || hive.status == 'red') {
          detectedRelapse =
              'ismét gyenge/kritikus státuszba került (${hive.status})';
        } else if (hive.reportedDiseases.isNotEmpty) {
          final names = hive.reportedDiseases
              .map((id) => kHiveDiseaseLabels[id] ?? id)
              .join(', ');
          detectedRelapse = 'betegség jelentkezett ($names)';
        } else if (hive.dailyVarroaDrop >= 3.0) {
          detectedRelapse =
              'magas atkahullás (${hive.dailyVarroaDrop.toStringAsFixed(1)} db/nap)';
        } else {
          detectedRelapse = 'ismételt gyengülés / kedvezőtlen bírálat';
        }
      }

      if (detectedRelapse != null && !hive.hasRelapsedAfterStrengthening) {
        hive.hasRelapsedAfterStrengthening = true;
        hive.relapseReason = detectedRelapse;
        if (hive.status == 'green') {
          hive.status = 'orange';
        }
        changed = true;

        final countLabel = hive.strengtheningCount > 1
            ? '${hive.strengtheningCount}× felerősítés után'
            : 'Felerősítés után';
        hive.updatedAt = DateTime.now().toUtc();
        _patchToSupabase(
          'monitors',
          'mac_address=eq.${hive.id}',
          _buildMonitorPayload(hive),
        );
        logHistoryEvent(
          hive.id,
          'visszaeses_erosites_utan',
          '❗ VISSZAESETT CSALÁD ($countLabel): ismét legyengült a többi családhoz képest – $detectedRelapse. Tartós probléma (pl. hibás anya / betegség) gyanúja!',
          metadata: {
            'relapse_reason': detectedRelapse,
            'strengthening_count': hive.strengtheningCount,
            'status': hive.status,
          },
        );
      } else if (detectedRelapse != null && hive.relapseReason == null) {
        hive.relapseReason = detectedRelapse;
        changed = true;
      }
    }

    _recomputeApiaryRekorders();

    if (changed) {
      _saveHivesBoxesLocally();
      if (notify) notifyListeners();
    }
  }

  /// HANS-PROTOKOLL azonnali aktiválása az adott kaptár TELJES TORNYÁRA:
  /// minden fiók, aljdeszka, etető, pollengyűjtő és tető zárlat alá kerül,
  /// az etetés és pollengyűjtés leáll, és ütemeződik az azonnali megsemmisítés.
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

    // Minden korábbi nyitott teendő törlése a kaptáron, helyette azonnali Hans-protokoll feladat
    _scheduledTasks.removeWhere((t) => t.hiveId == hive.id && !t.isCompleted);
    final hansTask = ScheduledTask(
      id: 'HANS_${hive.id}',
      hiveId: hive.id,
      category: 'hans_protocol',
      title: '🔥 HANS-PROTOKOLL: Teljes torony zárlat & megsemmisítés',
      description: 'Nyúlós költésrothadás! A kaptár teljes tornya (minden fiók, aljdeszka, etető, tető, keret és méz) hatósági zárlat alatt áll. Azonnali kénlapos megsemmisítés szükséges — semmi nem kerülhet át máshova!',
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
        _saveHivesBoxesLocally();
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
    _saveHivesBoxesLocally(immediate: true);
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  /// Betegség lejelentése vagy visszavonása a kaptáron (kezelés ütemezése nélkül, kivéve Nyúlós -> Hans-protokoll).
  /// Visszatérési érték: true, ha a betegség aktívra lett állítva, false, ha törölve lett.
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

  /// Népesség felerősítése (fedett fias kerettel és/vagy dajkaméhekkel).
  /// A gyenge család státuszát automatikusan visszaállítja normál (Zöld) állapotra,
  /// szinkronizálja a javuló biológiai / szenzorparamétereket és fiókállapotokat
  /// a Supabase adatbázisba is, majd rögzíti a műveletet a treatments és a history_logs táblákban.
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

    // 1. Kézi státusz és ellentmondásos név/funkció normalizálása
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

    // 2. Értékelési megjegyzés és negatív jegyek normalizálása felerősítés után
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

    // 3. Beadott fias keretek és dajkaméhek fizikai hatása (súly, fészekhő, nyugodt zúgás)
    // A <= 0 (még nem mért / nullázott) szenzorértékeket is egészséges szintre állítjuk!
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

    // 4. Fiókok riasztási státuszának tisztítása memóriában ÉS a Supabase bodies táblájában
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

    // 5. Felerősítés tényének, idejének és bázissúlyának rögzítése:
    // - 60 napig nem kaphat Rekorder státuszt
    // - Ha ezután a többi családhoz képest ismét legyengül, felkiáltójelet (❗) kap!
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
        'feeder_level_percent': hive.feederLevelPercent,
        'feeder_calib_empty_mm': hive.feederCalibEmptyMm,
        'feeder_calib_full_mm': hive.feederCalibFullMm,
      },
    );
    _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  // ==========================================================================
  // NTFY ÉRTESÍTÉSEK KÜLDÉSE (ntfy.sh / kb_sim7000g_balazs)
  // ==========================================================================
  Future<void> sendNtfyNotification(
    String message, {
    String title = 'Szirup Rendszer',
    int priority = 3,
    dynamic tags,
  }) async {
    try {
      final url = Uri.parse('https://ntfy.sh/kb_sim7000g_balazs');
      final headers = <String, String>{
        'Title': title,
        'Priority': priority.toString(),
      };
      if (tags != null) {
        if (tags is List) {
          headers['Tags'] = tags.join(',');
        } else {
          headers['Tags'] = tags.toString();
        }
      }
      await http.post(url, headers: headers, body: message);
    } catch (e) {
      debugPrint('Ntfy küldési hiba: $e');
    }
  }

  // ==========================================================================
  // SZIRUP UTÁNTÖLTÉS, AUTO-PÁROSÍTÁS, ÜTKÖZÉSVÉDELEM (SZTOJ) ÉS RETESZELÉS
  // ==========================================================================

  /// Monitor utántöltés kérése auto-párosítással és ütközéskezeléssel
  Future<void> requestSyrupRefillForHive(
    HiveData hive,
    double liters, {
    bool simulateTimeout = false,
  }) async {
    // 1. RETESZ ELLENŐRZÉS: Ha a szivattyú villogó piros retesz alatt van, NEM indulhat el!
    if (_syrupPump.isPumpInterlocked || _syrupPump.status == 'blinking_red') {
      hive.feederStatus = 'blinking_red';
      hive.feederStatusMessage =
          'Szivattyú LETILTVA (Villogó Piros): Vészleállítás aktív!';
      notifyListeners();
      return;
    }

    // 2. ÜTKÖZÉSVIZSGÁLAT (COLLISION DETECTION):
    // Ha egy másik kaptár éppen töltés alatt áll, a szerver küld egy "SZTOJ" jelet (5 perc várakozás)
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
      // ÜTKÖZÉS VAN! -> SZTOJ jelzés küldése ennek a monitornak (5 perc / 300 mp)
      hive.feederStatus = 'orange'; // Narancs: várakozóban
      hive.isQueuedForRefill = false;
      hive.sztojRemainingSeconds = 300;
      hive.feederStatusMessage =
          'SZTOJ: Várakozás másik adagoló (${busyHive.name}) feltöltésére (5 perc)';
      notifyListeners();
      return;
    }

    // 3. HA TISZTA A PÁLYA: Kijelöljük a szivattyút és elindítjuk a folyamatot
    hive.isQueuedForRefill = true;
    hive.feederStatus = 'orange'; // Narancs: adagolás folyamatban
    hive.feederStatusMessage =
        'Utántöltés folyamatban: ${liters.toStringAsFixed(1)}L -> ${_syrupPump.name}';
    _syrupPump.status = 'orange';
    _syrupPump.lastOperationStatus =
        'Adagolás: ${hive.name} (${liters.toStringAsFixed(1)}L)';
    notifyListeners();

    // 4. SZINTEMELKEDÉS WATCHDOG TIMEOUT VIZSGÁLAT
    if (simulateTimeout) {
      // Szimulált vagy valós hiba: a szivattyú jár, de NEM emelkedik a szirup szintje!
      await Future.delayed(const Duration(seconds: 2));
      triggerSyrupEmergencyTimeout(
        hive,
        _syrupPump,
        'Szintemelkedési timeout: nem emelkedik a szirup (csőtörés / dugulás / üres tartály)',
      );
      return;
    }

    // 5. NORMÁLIS MENET: Sikeres szintemelkedés és AUTO-PÁROSÍTÁS megerősítése
    await Future.delayed(const Duration(milliseconds: 1500));
    hive.isQueuedForRefill = false;
    hive.pairedTankId = _syrupPump.name;
    hive.isAutoPaired = true;
    if (!_syrupPump.pairedHiveNames.contains(hive.name)) {
      _syrupPump.pairedHiveNames.add(hive.name);
    }

    // Szint növelése
    hive.feederLevelPercent = (hive.feederLevelPercent + (liters * 18.0)).clamp(
      0.0,
      100.0,
    );
    hive.syrupLiters += liters;
    _syrupPump.totalPumpedLiters += liters;

    // Állapot beállítása a szint alapján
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
    _saveHivesBoxesLocally();
    notifyListeners();
  }

  /// VÉSZLEÁLLÍTÁS: Szintemelkedési timeout -> Villogó Piros és Szivattyú Reteszelése
  void triggerSyrupEmergencyTimeout(
    HiveData hive,
    SyrupPumpData pump,
    String reason,
  ) {
    hive.isQueuedForRefill = false;
    hive.feederStatus = 'blinking_red';
    hive.feederStatusMessage = 'VÉSZLEÁLLÍTÁS: $reason';

    pump.status = 'blinking_red';
    pump.isPumpInterlocked = true; // SZIVATTYÚ TELJESEN LETILTVA!
    pump.emergencyStopReason = reason;
    pump.lastOperationStatus =
        'VÉSZLEÁLLÍTÁS: Szivattyú letiltva (Villogó Piros)!';

    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      hive.id,
      'szirup_veszleallitas',
      'Szirup vészleállítás (${pump.name}): $reason',
    );
    _saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();

    // Sürgős NTFY riasztás
    sendNtfyNotification(
      'VÉSZLEÁLLÍTÁS! ${hive.name} kaptárnál a szivattyú (${pump.name}) bekapcsolt, de a szirup szintje hosszabb ideig NEM emelkedett (Timeout)! A szivattyú azonnal leállítva és VILLOGÓ PIROS retesszel letiltva.',
      title: '🚨 SZIRUP VÉSZLEÁLLÍTÁS: ${hive.name}',
      priority: 5,
      tags: 'rotating_light,skull,warning',
    );
  }

  /// Vészleállítás / Villogó piros retesz feloldása a gazda által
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
    _saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  void pumpSyrup(SyrupPumpData pump, double liters, String targetHiveName) {
    // 1. RETESZ ELLENŐRZÉS: Villogó piros esetén azonnali tiltás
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

  /// Sziruptartály valós idejű szenzoros szintjének frissítése
  void updateSyrupTankLevel(double levelPercent) {
    _syrupPump.tankLevelPercent = levelPercent.clamp(0.0, 100.0);
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _syrupPump.id,
      'sziruptartaly_szint',
      'Központi sziruptartály (${_syrupPump.name}) szint frissítve: ${_syrupPump.tankLevelPercent.toStringAsFixed(0)}%.',
    );
    _saveHivesBoxesLocally();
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
    _saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  /// Vízadagoló valós idejű vízszintjének frissítése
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
    _saveHivesBoxesLocally();
    notifyListeners();
  }

  /// Vízadagoló hőmérsékletének frissítése (fagyvédelem)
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
    _saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  /// Vízadagoló vészleállítása / kézi reteszelése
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
    _saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  /// Vízadagoló vészhelyzeti reteszének feloldása
  void resetWatererEmergency() {
    _waterer.isInterlocked = false;
    _waterer.emergencyStopReason = null;
    _waterer.status = 'green';
    if (_waterer.waterTemp <= 1.0) {
      _waterer.waterTemp =
          18.5; // Normál hőmérséklet visszaállítása feloldáskor
    }
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _waterer.id,
      'itato_retesz_feloldva',
      'Itató (${_waterer.name}) vészretesz feloldva.',
    );
    _saveHivesBoxesLocally();
    evaluateLiveEmergencies(notify: false);
    notifyListeners();
  }

  // ===========================================================================
  // ADATBÁZIS-VEZÉRELT FOLYAMATOK ÉS IDŐZÍTÉSEK
  // (public.workflow_templates / public.workflow_steps / public.hive_workflows)
  // Offline-first: SharedPreferences cache + beépített alapértelmezések.
  // Hot-reload biztos: minden új mező nullable, lusta inicializálással.
  // ===========================================================================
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

  /// Régi / alias tervkódok leképezése az adatbázis kódjaira.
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

  /// Teljes időtartam (nap) egy ütemterv utolsó lépéséig.
  int getWorkflowTotalDays(String code) {
    final steps = getStepsForWorkflow(code);
    if (steps.isEmpty) return 0;
    final int maxH = steps
        .map((s) => s.delayHours)
        .reduce((a, b) => a > b ? a : b);
    return (maxH / 24).ceil();
  }

  /// Időzítő-szabály (timer_rule) óraértéke az adatbázisból, tartalékkal.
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

  /// Egy kaptár szekvenciális folyamatának aktuális lépését rögzíti
  /// helyben ÉS a Supabase `hive_workflows` táblájában (offline sorral).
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
    // Write-Ahead sorrend: mindkét művelet azonnal bekerül az offline_queue-ba,
    // így azonnali kilövés esetén is a következő induláskor sorrendben lefut!
    _deleteFromSupabase(
      'hive_workflows',
      'monitor_mac=eq.$hiveId&workflow_code=eq.$workflowCode',
    );
    _postToSupabase('hive_workflows', payload).then((inserted) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null) state!.dbId = newId;
    });
    _saveHivesBoxesLocally(immediate: true);
  }

  void clearHiveWorkflow(String hiveId, String workflowCode) {
    hiveWorkflows.removeWhere(
      (w) => w.monitorMac == hiveId && w.workflowCode == workflowCode,
    );
    _deleteFromSupabase(
      'hive_workflows',
      'monitor_mac=eq.$hiveId&workflow_code=eq.$workflowCode',
    );
    _saveHivesBoxesLocally(immediate: true);
  }

  // ---------- Szerkesztő CRUD (Iroda → Folyamatok & Időzítések) ----------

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
    _saveHivesBoxesLocally();
    notifyListeners();
  }

  void deleteWorkflowTemplate(String code) {
    workflowTemplates.removeWhere((t) => t.code == code);
    workflowSteps.removeWhere((s) => s.workflowCode == code);
    _deleteFromSupabase('workflow_steps', 'workflow_code=eq.$code');
    _deleteFromSupabase('workflow_templates', 'code=eq.$code');
    _saveHivesBoxesLocally();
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
    _saveHivesBoxesLocally();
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
        _saveHivesBoxesLocally();
      }
    });
    _saveHivesBoxesLocally();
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
    _saveHivesBoxesLocally();
    notifyListeners();
  }

  /// Visszaállítja a beépített alapértékeket (csak helyben; a DB-t nem írja felül).
  void resetWorkflowsToDefaultsLocally() {
    _workflowTemplates = DefaultBeeWorkflows.createDefaultTemplates();
    _workflowSteps = DefaultBeeWorkflows.createDefaultSteps();
    _saveHivesBoxesLocally();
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
        // Új beépített sablonok (ha a cache régebbi) megmaradnak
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

  /// Folyamat-definíciók letöltése. Ha a migráció még nem futott (404),
  /// csendben a helyi / beépített definíciókkal dolgozunk tovább.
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
        // Megőrizzük azokat a helyi munkafolyamat-lépéseket is, amelyek még az offline_queue-ban várnak!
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

      if (changed) _saveHivesBoxesLocally();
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
      // Adatbázisban szerkeszthető ütemterv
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
          description: 'A 6 hetes kezelési ciklus lejárt: a hordozócsíkokat el kell távolítani a rezisztencia megelőzésére!',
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
          description: 'Hangyasavas atkairtó kezelés elindítva az időjárási ablak figyelembevételével.',
          scheduledDate: startDate,
          isCompleted: true,
        ),
        ScheduledTask(
          id: 'FORMIC_${hiveId}_${startDate.millisecondsSinceEpoch}_7',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Hangyasavas kezelés kontroll & atkahullás ellenőrzése',
          description: 'Párolgás ütemének, méhanya meglétének és a lehullott atkák számának ellenőrzése.',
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
          description: 'Fedett fias keretek vagy dajkaméhek átcsoportosítása gyengébb családok felerősítéséhez.',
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
          _saveHivesBoxesLocally();
        }
      });
    }

    logHistoryEvent(
      hiveId,
      'kezelési_terv',
      'Kezelés / munkaterv rögzítve: $planType (${newTasks.length} lépés).',
    );
    _saveHivesBoxesLocally(immediate: true);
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
    _saveHivesBoxesLocally(immediate: true);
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
        _saveHivesBoxesLocally();
      }
    });
    logHistoryEvent(
      task.hiveId,
      'feladat_utemezes',
      'Új feladat ütemezve (${task.scheduledDate.toIso8601String().split("T").first}): ${task.title}',
    );
    _saveHivesBoxesLocally(immediate: true);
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

  /// Lezárja az adott kaptárhoz tartozó korábbi anyacserés / kalitkás feladatokat
  /// a memóriában ÉS a Supabase `treatments` táblájában is, hogy a következő szinkron
  /// ne töltse vissza a már meghaladott lépést (pl. "Anyakalitka kirágósra állítása").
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

    // Ha esetleg dbId nélküli árva sor maradt a szerveren, névszűrővel is lezárjuk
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

    // Lezárjuk és eltávolítjuk a korábbi anyacserés teendőket memóriában ÉS Supabase-ben is!
    clearOpenQueenReplacementTasks(hive.id);

    if (isCageMode) {
      // Szoktatós mód: (DB: anyasitas/introduced_cage) múlva kalitka átállítása kirágósra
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
      // Kirágós mód: nyugalmi lakat (DB: anyasitas/introduced_chewout.lock_hours)!
      // Kizárólag a lakat lejárata napjára ütemezünk vizsgálatot.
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

    final int hIdx = _hives.indexWhere((h) => h.id == record.hiveId);
    if (hIdx != -1) {
      final hive = _hives[hIdx];
      final popLower = record.populationEstimate.toLowerCase();
      if (hive.wasEverStrengthened &&
          !hive.isQuarantined &&
          (popLower.contains('gyenge') ||
              popLower.contains('kevés') ||
              popLower.contains('keves') ||
              popLower.contains('alacsony') ||
              record.cappedBroodPct < 15)) {
        if (!hive.hasRelapsedAfterStrengthening) {
          hive.hasRelapsedAfterStrengthening = true;
          hive.relapseReason =
              'keretvizsgálaton ismét gyenge népesség/fiasítás (${record.populationEstimate}, ${record.cappedBroodPct}% fedett fias)';
          if (hive.status == 'green') hive.status = 'orange';
          hive.updatedAt = DateTime.now().toUtc();
          _patchToSupabase(
            'monitors',
            'mac_address=eq.${hive.id}',
            _buildMonitorPayload(hive),
          );
          logHistoryEvent(
            hive.id,
            'visszaeses_erosites_utan',
            '❗ VISSZAESETT CSALÁD: felerősítés után keretvizsgálaton ismét legyengült (${record.populationEstimate}, fedett fias: ${record.cappedBroodPct}%).',
          );
          _saveHivesBoxesLocally();
        }
      }
    }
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

    _saveHivesBoxesLocally();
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

  // ---- OFFLINE QUEUE KEZELÉS, SÉMA-TOLERÁNS ÍRÁS ÉS HÁTTÉRSZINKRONIZÁLÁS ----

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
    return null;
  }

  Future<http.Response> _postWithSchemaFallback(
    String table,
    Map<String, dynamic> data,
  ) async {
    final payload = _filterKnownSupportedColumns(table, data);
    if (payload.isEmpty) {
      return http.Response('[]', 200);
    }
    var res = await _httpClient
        .post(
          Uri.parse('$_supabaseUrl/rest/v1/$table'),
          headers: _headers,
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 4));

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
          .post(
            Uri.parse('$_supabaseUrl/rest/v1/$table'),
            headers: _headers,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 4));
      guards++;
    }

    // Ha a history_logs táblán még él a régi monitors(mac_address) idegenkulcs-megszorítás (409),
    // és egy telephelyi / irodai eseményt ('OFFICE', 'PROCESSING_ROOM' stb.) küldünk,
    // automatikusan átirányítjuk az első ismert kaptár MAC-címére címkézve, hogy semmi se vesszen el!
    if (table == 'history_logs' &&
        res.statusCode == 409 &&
        _hives.isNotEmpty &&
        payload['monitor_mac'] != _hives.first.id) {
      final String origTarget = (payload['monitor_mac'] ?? '').toString();
      final fallbackPayload = Map<String, dynamic>.from(payload);
      fallbackPayload['monitor_mac'] = _hives.first.id;
      fallbackPayload['description'] =
          '[$origTarget] ${payload['description'] ?? ''}';
      res = await _httpClient
          .post(
            Uri.parse('$_supabaseUrl/rest/v1/$table'),
            headers: _headers,
            body: jsonEncode(fallbackPayload),
          )
          .timeout(const Duration(seconds: 4));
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
      return http.Response('[]', 200);
    }
    var res = await _httpClient
        .patch(
          Uri.parse('$_supabaseUrl/rest/v1/$table?$queryFilter'),
          headers: _headers,
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 4));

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
          .timeout(const Duration(seconds: 4));
      guards++;
    }

    // Automatikus UPSERT fallback: ha a sor még nem létezik az adatbázisban (üres '[]' válasz), beszúrjuk
    if (res.statusCode >= 200 &&
        res.statusCode < 300 &&
        res.body.trim() == '[]') {
      if (table == 'monitors' && queryFilter.startsWith('mac_address=eq.')) {
        final String mac = queryFilter.substring('mac_address=eq.'.length);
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
              .timeout(const Duration(seconds: 4));
          if (res.statusCode == 400) {
            res = await _postWithSchemaFallback('monitors', {
              'mac_address': mac,
              ...payload,
            });
          }
        }
      } else if (table == 'queens' &&
          queryFilter.startsWith('queen_number=eq.')) {
        final String qNum = queryFilter.substring('queen_number=eq.'.length);
        if (qNum.isNotEmpty) {
          res = await _postWithSchemaFallback('queens', {
            'queen_number': qNum,
            ...payload,
          });
        }
      } else if ((table == 'syrup_pumps' || table == 'honey_containers') &&
          queryFilter.startsWith('id=eq.')) {
        final String pId = queryFilter.substring('id=eq.'.length);
        if (pId.isNotEmpty) {
          res = await _postWithSchemaFallback(table, {
            'id': pId,
            ...payload,
          });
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

    final List<Map<String, dynamic>> originalItems = List<Map<String, dynamic>>.from(
      _offlineQueue,
    );
    final List<Map<String, dynamic>> remainingItems = [];

    try {
      for (int idx = 0; idx < originalItems.length; idx++) {
        final item = originalItems[idx];
        final String method = item['method'];
        final String table = item['table'];
        final String? queryFilter = item['queryFilter'];
        final Map<String, dynamic> data = Map<String, dynamic>.from(
          item['data'] as Map,
        );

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
                .timeout(const Duration(seconds: 4));
            statusCode = res.statusCode;
            respBody = res.body;
          }

          if (statusCode == 401 ||
              statusCode == 403 ||
              statusCode == 408 ||
              statusCode == 429 ||
              statusCode >= 500) {
            _recordHttpConnectionError(statusCode, respBody);
            remainingItems.addAll(originalItems.sublist(idx));
            break;
          }
        } catch (e) {
          _recordExceptionConnectionError(e);
          remainingItems.addAll(originalItems.sublist(idx));
          break;
        }
      }

      _offlineQueue = remainingItems;
      await _saveOfflineQueue();
    } finally {
      _isProcessingQueue = false;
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
      localId:
          'LOC_${now.microsecondsSinceEpoch}_${historyLogs.length}',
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
    _saveHivesBoxesLocally();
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
      // Optimista helyi bejegyzés összepárosítása, ha még nem kapott dbId-t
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

  /// Irodai History nézet gyors frissítése közvetlenül a Supabase history_logs ÉS hive_meters tábláiból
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
        await _saveHivesBoxesLocally(immediate: true);
        notifyListeners();
        return true;
      }
    } catch (e) {
      debugPrint('History gyorsfrissítés hiba: $e');
    }
    return false;
  }

  /// Időjárás-állomás előzmények frissítése a Supabase `public.weather_logs` táblájából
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
          await _saveHivesBoxesLocally();
          notifyListeners();
          return true;
        }
      }
    } catch (e) {
      debugPrint('Időjárás history lekérés hiba: $e');
    }
    return false;
  }

  /// Visszaadja az időjárás-állomás idősoros adatait az elmúlt `days` napra (óránkénti bontásban).
  /// Ha már vannak valós Supabase `weather_logs` sorok, azokat adja vissza;
  /// amíg a hardver még nem küldött idősoros adatot, az állomás aktuális paramétereihez illesztett,
  /// determinisztikus óránkénti előnézeti adatsort generál (ma, tegnap, ezen a héten, múlt héten, 30 nap).
  List<WeatherLogPoint> getEffectiveWeatherHistory({int days = 32}) {
    if (weatherLogs.isNotEmpty) {
      final cutoff = DateTime.now().subtract(Duration(days: days));
      return weatherLogs
          .where((p) => !p.timestamp.isBefore(cutoff))
          .toList();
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

      // Napi szinuszos hőmérséklet-görbe (minimum ~05:00-kor, maximum ~15:00-kor) + többnapos front-hullámzás
      final double diurnal = math.sin(((hour - 9) / 24.0) * 2.0 * math.pi);
      final double synopticWave =
          3.4 * math.sin(daySeed * 0.45) + 1.8 * math.cos(daySeed * 0.21);
      // Az aktuális órában pontosan az állomás élő értékéhez simul
      final double blendToLive = hBack <= 6 ? (6 - hBack) / 6.0 : 0.0;

      final double rawTemp = (anchorTemp - 3.2) + synopticWave + (5.8 * diurnal);
      final double tempC = double.parse(
        (rawTemp * (1.0 - blendToLive) + anchorTemp * blendToLive)
            .toStringAsFixed(1),
      );

      // Frontátvonulás és csapadék szimuláció néhány esős órával a héten és múlt héten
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
        sunFactor = math.max(
          0.0,
          math.sin(((hour - 6) / 13.0) * math.pi),
        );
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
              : double.parse(
                  (3.98 + 0.16 * sunFactor).toStringAsFixed(2),
                ),
          isSimulated: true,
        ),
      );
    }
    return generated;
  }

  int? _writeAheadSeqCounter;

  /// Write-Ahead Outbox (puszta- és kilövés-biztos mentés):
  /// MINDEN hálózati kérés ELŐTT lemezre írjuk a műveletet az `offline_queue`-ba,
  /// és kizárólag a sikeres szerverválasz után vesszük ki belőle! Így ha a gazda
  /// térerő nélkül vagy a hálózati kérés közben (akár 0.1 mp után) kilövi az appot,
  /// a következő induláskor garantáltan befejeződik a szinkronizálás.
  Future<String> _enqueueWriteAheadOp({
    required String method,
    required String table,
    String? queryFilter,
    required Map<String, dynamic> data,
  }) async {
    final int seq = (_writeAheadSeqCounter ?? 0) + 1;
    _writeAheadSeqCounter = seq;
    final String opId = 'OP_${DateTime.now().microsecondsSinceEpoch}_$seq';

    // Ugyanarra a sorra vonatkozó függő PATCH összevonása, hogy ne halmozódjon fel régi köztes állapot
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

    // 1. AZONNALI lemezre írás a hálózati hívás ELŐTT (kilövés-biztos Write-Ahead Outbox)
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
        // Végleges sémahiba (400/409, amit a fallback sem tudott feloldani): kivesszük a sorból, hogy ne akadjon be
        await _dequeueWriteAheadOp(opId);
        if (localHistoryEntry != null) notifyListeners();
        return null;
      }
      await _dequeueWriteAheadOp(opId);
      _clearConnectionError();
      Map<String, dynamic>? insertedRow;
      if (res.body.isNotEmpty) {
        final decoded = jsonDecode(res.body);
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
          insertedRow = Map<String, dynamic>.from(decoded.first as Map);
        } else if (decoded is Map) {
          insertedRow = Map<String, dynamic>.from(decoded);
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
        _saveHivesBoxesLocally();
        notifyListeners();
      }
      return insertedRow;
    } catch (e) {
      // Az `opId` már biztonságban a lemezen van az `_offlineQueue`-ban!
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
        await _dequeueWriteAheadOp(opId);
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

  /// Ha a monitors táblában még nem szerepel dedikált status oszlop, a history_logs legutóbbi
  /// státuszmódosító bejegyzéséből is pontosan visszaállítjuk az elmentett kaptárstátuszt!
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
        await _dequeueWriteAheadOp(opId);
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
      // Minden szinkron előtt töröljük az ideiglenes oszlop-kihagyási cache-t,
      // hogy ha a gazda lefuttatta az SQL migrációt, az új oszlopok azonnal élesedjenek!
      resetUnsupportedColumnsCache();

      // Először megpróbáljuk elküldeni az offline sorban gyűlt változtatásokat
      await _processOfflineQueue();

      // Adatbázisban szerkeszthető folyamatok & időzítések (404 esetén csendes tartalék)
      await _syncWorkflowsFromSupabase();

      // Párhuzamosan töltjük le az összes konfigurációs és történeti táblát a Supabase-ből!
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

        // 1. Méhanyák szinkronizálása (public.queens)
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

        // 2. Nyitott kezelések / teendők szinkronizálása (public.treatments)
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

        // 3. Szirupszivattyú, itató és időjárás-állomás szinkronizálása (public.syrup_pumps)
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
                    _syrupPump.status = pRow['status'] as String;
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

        // 4. Irodai egyedi törzsadatok szinkronizálása (public.catalogs)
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

        // 4/B. Feldolgozói méztároló edények szinkronizálása (public.honey_containers)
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

          // Last-Write-Wins + Dirty-Flag védelem:
          // Ha a kaptáron helyi nem visszaigazolt módosítás van (`_stateDirtyHives` / `_towerDirtyHives`),
          // vagy a helyi mentés frissebb (30 mp-es óraeltérés-tűréssel), SOHA nem írjuk felül
          // a szerver régi vagy hiányos soraival, és nem töröljük a helyi védelmi időbélyegeket!
          final bool isStateDirty = _stateDirtyHives.contains(mac);
          final bool isTowerDirty = _towerDirtyHives.contains(mac);
          final bool dbHasStateCols =
              row.containsKey('status') && row.containsKey('family_function');

          final bool preferLocalState =
              prevHiveEarly != null &&
              (isStateDirty ||
                  hasPendingOfflineMonitorOp ||
                  !dbHasStateCols && _locallyPersistedHiveIds.contains(mac) ||
                  (localStateAt != null &&
                      (dbUpdatedAt == null ||
                          !dbUpdatedAt.isAfter(
                            localStateAt.add(const Duration(seconds: 30)),
                          ))));
          final bool preferLocalTower =
              prevHiveEarly != null &&
              prevHiveEarly.boxes.isNotEmpty &&
              (isTowerDirty ||
                  hasPendingOfflineTowerOp ||
                  (localTowerAt != null &&
                      (dbTowerUpdatedAt == null ||
                          !dbTowerUpdatedAt.isAfter(
                            localTowerAt.add(const Duration(seconds: 30)),
                          ))));

          final String rawName = preferLocalState
              ? prevHiveEarly.name
              : (row['hive_number'] ?? 'Család ($mac)').toString();
          final String name = sanitizeHiveDisplayName(rawName);
          if (!preferLocalState &&
              rawName.trim().isNotEmpty &&
              rawName.trim() != name) {
            _patchToSupabase('monitors', 'mac_address=eq.$mac', {
              'hive_number': name,
            });
          }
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

              // Leszöktetés (24h) és aktív aljdeszka (3 napos kontroll) kezdési idejének feloldása az adatbázisból:
              // 1. status_updated_at (dedikált oszlop), 2. started_at, 3. created_at / updated_at, 4. helyi mentett érték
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
          final String familyFunction = (preferLocalState && prevHive != null)
              ? prevHive.familyFunction
              : ((dbFamilyFunction != null && dbFamilyFunction.isNotEmpty)
                    ? dbFamilyFunction
                    : (prevHive?.familyFunction ??
                          (name.toLowerCase().contains('méz') ||
                                  mac.endsWith('01')
                              ? 'méz'
                              : 'gyujto_mez')));

          // Alapvető elemek (aljdeszka és tető) ellenőrzése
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

          sortHiveBoxes(loadedBoxes);

          // Konzekvens üzem: Ha a sziruptartály (ABC tartály) nem üres és nem hibás,
          // akkor a kaptár automatikusan össze van vele lőve, és az etető üzemképes (nincs üres tartály miatti letiltás)!
          final bool hasFeederOnHive = loadedBoxes.any(
            (b) =>
                b.type == 'feeder' ||
                b.type == 'roof_feeder' ||
                b.name.toLowerCase().contains('etet'),
          );
          final bool isTankHealthy =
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

          if (hasFeederOnHive && isTankHealthy && !preferLocalState) {
            if (effectiveFeederLevel <= 5.0) {
              effectiveFeederLevel = 60.0;
            }
            // Csak akkor kapcsoljuk be automatikusan, ha még nincs mentett 'off' beállítás!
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
          } else {
            for (final b in loadedBoxes) {
              if (b.status != 'quarantine') {
                b.isQuarantined = false;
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
            if (!_ackKeys.contains(tiltKey) &&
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

          // Ha a családot már felerősítették, és még nem érkezett ennél frissebb ESP32 telemetria,
          // a régi (felerősítés előtti) adatbázis-értékek ne írják felül az erősített állapotot!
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
          if (!hasValidDbCoords) {
            _patchToSupabase('monitors', 'mac_address=eq.$mac', {
              'latitude': resolvedLocation.latitude,
              'longitude': resolvedLocation.longitude,
            });
          }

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
              resolvedDiseases = rawDiseases.map((e) => e.toString()).toList();
            } else if (rawDiseases is String &&
                rawDiseases.trim().startsWith('[')) {
              try {
                resolvedDiseases = (jsonDecode(rawDiseases) as List)
                    .map((e) => e.toString())
                    .toList();
              } catch (_) {
                resolvedDiseases = List<String>.from(
                  prevHive?.reportedDiseases ?? const [],
                );
              }
            } else if (prevHive != null) {
              resolvedDiseases = List<String>.from(prevHive.reportedDiseases);
            }
          }
          if (isHansHive && !resolvedDiseases.contains('nyulos')) {
            resolvedDiseases.add('nyulos');
          } else if (!isHansHive) {
            resolvedDiseases.remove('nyulos');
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

          // KIZÁRÓLAG akkor rekonstruálunk a history_logs-ból, ha nincs frissebb helyi mentésünk
          // ÉS a monitors táblában még nem szerepel a queen_replacement_state oszlop!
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
              )..isDemaree = resolvedIsDemaree
               ..applyPositionalBoxRoles(),
            );
          }
          index++;
        }

        // 5. Offline (pl. a puszta közepén térerő nélkül) felvett, még szerveren nem létező kaptárak megőrzése!
        final Set<String> seenServerMacs = syncedHives
            .map((h) => h.id)
            .toSet();
        for (final localEntry in existingHivesMap.entries) {
          final String localMac = localEntry.key;
          final HiveData localHive = localEntry.value;
          if (!seenServerMacs.contains(localMac) &&
              (_stateDirtyHives.contains(localMac) ||
                  _towerDirtyHives.contains(localMac) ||
                  _locallyPersistedHiveIds.contains(localMac))) {
            // Csak a ténylegesen módosított / újonnan regisztrált (dirty) helyi kaptárakat tartjuk meg és töltjük fel,
            // hogy a beégetett 5 demó MAC ne szivárogjon be egy másik éles adatbázis mellé!
            if (_stateDirtyHives.contains(localMac) ||
                _towerDirtyHives.contains(localMac)) {
              syncedHives.add(localHive);
            }
          }
        }

        _hives
          ..clear()
          ..addAll(syncedHives);
        _separateOverlappingHives(syncDb: true);
        _ensureSyrupPumpNearHives(syncDb: true);
        evaluateColonyRelapses(notify: false);
        evaluateLiveEmergencies(notify: false);

        // 6. Minden félbeszakadt (kilövés / térerőhiány miatt függőben maradt) kaptár- és toronymódosítás
        // azonnali, megvárt befejezése a szerveren!
        final List<Future<void>> pendingHivePushes = [];
        for (final h in List<HiveData>.from(_hives)) {
          if (_stateDirtyHives.contains(h.id)) {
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
          ? 'Sikeres Supabase szinkron! (${_hives.length} kaptár betöltve)'
          : '$connectionErrorTitle (${_offlineQueue.length} helyi művelet vár szinkronra)';
      await _saveHivesBoxesLocally(immediate: true);
    } catch (e) {
      _recordExceptionConnectionError(e);
      _syncStatusText =
          '$connectionErrorTitle (${_offlineQueue.length} helyi elem vár szinkronra)';
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Kaptártornyok szabványosítása az adatbázisban és a helyi memóriában a felhasználói előírás alapján:
  /// - Mindegyik alul: Aljdeszka + Pollengyűjtő (dadant) + Fészekfiók (dadant)
  /// - Mézgyűjtő család: 4 db 1/2 dadant méztér + Tető
  /// - A többi család: Tetőetető (dadant) + Tető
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
        _deleteFromSupabase('bodies', 'monitor_mac=eq.${hive.id}');
        for (int bi = 0; bi < hive.boxes.length; bi++) {
          final box = hive.boxes[bi];
          _postToSupabase(
            'bodies',
            _buildBodyPayload(hive.id, box, bi + 1),
          ).then((inserted) {
            final int? newId = (inserted?['id'] as num?)?.toInt();
            if (newId != null && box.dbId == null) {
              box.dbId = newId;
              _saveHivesBoxesLocally();
            }
          });
        }
        logHistoryEvent(
          hive.id,
          'torony_szabvanyositas',
          'Kaptártorony szabványosítva (${hive.boxes.length} elem).',
        );
      }
    }
    await _saveHivesBoxesLocally(immediate: true);
    notifyListeners();
  }

  /// "Főni a telephelyen" jelenléti ablak küldése a Supabase `public.apiary_presence` táblába
  /// (Write-Ahead Outbox támogatással, hogy útközben szakadozó 4G mellett is célba érjen!).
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
    } catch (_) {
      // Ha épp elment a térerő útközben, betesszük a PATCH/UPSERT várólistába
    }
    await _patchToSupabase(
      'apiary_presence',
      'device_id=eq.$deviceId',
      payload,
    );
  }

  /// "Főni" jelenléti ablak azonnali lezárása a Supabase-ben (amikor elhagyja a telephelyet).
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

  /// Adat-öszvér (Data Mule) csomag befogadása helyi BLE / Wi-Fi AP kapcsolaton keresztül:
  /// frissíti az élő kaptárszenzorokat térerő nélkül a pusztában, ÉS beteszi a méréseket
  /// a Write-Ahead `offline_queue`-ba, hogy hazaérve automatikusan felkerüljenek a `hive_meters` táblába!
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

      // Hazaérve a Write-Ahead Outbox automatikusan feltölti a `hive_meters` táblába!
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
      _saveHivesBoxesLocally(immediate: true);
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
    _httpClient.close();
    super.dispose();
  }
}
