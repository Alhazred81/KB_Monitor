// ============================================================================
// hive_repository_health.dart
//
// Purpose: Provides Supabase connectivity diagnostics, health checks,
// biological/hardware status evaluation (escapements, Varroa trap frames,
// pollen traps), physical device placement normalization, NFC/QR lookup, and
// Supabase REST payload serialization helpers for HiveRepository.
// ============================================================================

part of 'hive_repository.dart';

/// Connectivity checks, biological/hardware state evaluation, NFC lookup, and
/// Supabase payload builders for [HiveRepository].
extension HiveRepositoryHealth on HiveRepository {
  /// Updates and persists the Supabase project URL and anonymous key, resets
  /// cached schema incompatibilities, refreshes notification subscriptions, and
  /// logs the configuration change.
  Future<void> setSupabaseConfig(String url, String anonKey) async {
    _supabaseUrl = HiveRepository.normalizeSupabaseUrl(url);
    _supabaseAnonKey = anonKey.trim();
    resetUnsupportedColumnsCache();
    final prefs = await getPrefs();
    await prefs.setString('supabase_url', _supabaseUrl);
    // Persist the anon key in secure storage (or remove it when cleared),
    // cleaning up any legacy SharedPreferences entry at the same time.
    if (_supabaseAnonKey.isNotEmpty) {
      await SecureKvStore.instance.write(
        'supabase_anon_key',
        _supabaseAnonKey,
        removeLegacyPrefsKey: 'supabase_anon_key',
      );
    } else {
      await SecureKvStore.instance.delete(
        'supabase_anon_key',
        removeLegacyPrefsKey: 'supabase_anon_key',
      );
    }
    unawaited(NtfyService.instance.fetchAllFromSupabase());
    logHistoryEvent(
      'SYSTEM',
      'szerver_konfig',
      'Supabase kapcsolat konfiguráció frissítve ($_supabaseUrl).',
    );
    _notifyListeners();
  }

  /// Performs an active read probe against the Supabase `monitors` table to
  /// verify URL, API key, and network reachability. Triggers offline queue
  /// synchronization when the probe succeeds and pending items exist.
  Future<Map<String, dynamic>> testSupabaseConnection() async {
    resetUnsupportedColumnsCache();
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      _notifyListeners();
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
        _notifyListeners();
        return {
          'success': false,
          'message': '$connectionErrorTitle\n${connectionErrorDetails}',
        };
      }

      _clearConnectionError();
      _notifyListeners();
      if (_offlineQueue.isNotEmpty) {
        syncWithSupabase();
      }
      return {
        'success': true,
        'message': 'Sikeres kapcsolat! Az adatbázis válaszolt (Olvasás OK).',
      };
    } catch (e) {
      _recordExceptionConnectionError(e);
      _notifyListeners();
      return {
        'success': false,
        'message': '$connectionErrorTitle\n$connectionErrorDetails',
      };
    }
  }

  /// Lightweight periodic health check executed while the app is in the
  /// foreground and not already syncing. Transitions online/offline state and
  /// flushes pending sync work upon recovery.
  Future<void> checkConnectionHealth() async {
    if (_isSyncing || !_isAppInForeground) return;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      final bool wasIssue =
          hasConnectionIssue && _connectionErrorCode == 'missing_config';
      _setMissingConfigError();
      if (!wasIssue) _notifyListeners();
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
          _notifyListeners();
        }
        if (!wasOnline || hasPendingSyncWork) {
          await syncWithSupabase();
        }
      } else {
        final String? prevCode = _connectionErrorCode;
        _recordHttpConnectionError(res.statusCode, res.body);
        if (wasOnline || prevCode != _connectionErrorCode) {
          _notifyListeners();
        }
      }
    } catch (e) {
      final bool wasOnline = _isOnline && !hasConnectionIssue;
      final String? prevCode = _connectionErrorCode;
      _recordExceptionConnectionError(e);
      if (wasOnline || prevCode != _connectionErrorCode) {
        _notifyListeners();
      }
    }
  }


  /// Returns `true` if [targetHive] currently has an active bee escapement
  /// board installed (matched by type or Hungarian name variants).
  bool hasActiveEscapement(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    return hive.boxes.any(
      (b) =>
          b.type == 'escapement' ||
          b.name.toLowerCase().contains('szöktet') ||
          b.name.toLowerCase().contains('szoktet'),
    );
  }

  /// List of active Varroa trap (drone comb) frames currently placed inside
  /// [targetHive]. Returns an empty list when frame management is disabled.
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

  /// Computes the comb-building weather correction in days (`-1` to `+3` days)
  /// for an empty Varroa trap frame using weather station logs.
  /// Only evaluates the first 5 days after placement (comb construction + egg
  /// laying); sealed brood develops at regulated brood-nest temperature.
  int computeVarroaTrapWeatherOffsetDays(BeeFrame frame) {
    if (frame.functionType != 'atkacsapda' || frame.status != 'kaptarban') {
      return 0;
    }

    final DateTime placedAt = (frame.placedInBoxAt ?? frame.updatedAt)
        .toLocal();
    final DateTime now = DateTime.now();
    final DateTime rawEnd = placedAt.add(const Duration(days: 5));
    final DateTime windowEnd = rawEnd.isBefore(now) ? rawEnd : now;

    // Filter weather samples to the first 5 days and daytime/foraging hours.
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

    // If no logged weather window exists yet, estimate from live station readings.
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

  /// Returns the weather-adjusted traffic-light severity level for [frame].
  String getFrameTrafficLightLevel(BeeFrame frame) {
    final int offset = computeVarroaTrapWeatherOffsetDays(frame);
    return frame.trafficLightLevelWithOffset(
      trapWeatherOffsetDays: offset,
      baseYellowDay: varroaTrapYellowDays,
      baseRedDay: varroaTrapRedDays,
    );
  }

  /// Returns a human-readable weather-adjusted traffic-light summary for [frame].
  String getFrameTrafficLightSummary(BeeFrame frame) {
    final int offset = computeVarroaTrapWeatherOffsetDays(frame);
    return frame.trafficLightSummaryWithOffset(
      trapWeatherOffsetDays: offset,
      baseYellowDay: varroaTrapYellowDays,
      baseRedDay: varroaTrapRedDays,
    );
  }

  /// Hive-level Varroa trap alert level (`'red'`, `'yellow'`, or `null`).
  /// Other frame types (brood, honey super, etc.) intentionally do NOT affect
  /// hive status—only time-critical Varroa traps before drone emergence.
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

  /// Returns `true` if [targetHive] has an active pollen trap component.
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

  // Reverts a hive's `familyFunction` back to `'méz'` if it is still labeled
  // as a pollen producer despite no active pollen trap being present, unless
  // protected by quarantine, queen replacement, or Demaree state.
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

  /// Returns `true` if an escapement board in [targetHive] has reached or
  /// passed its sunrise-based harvest due time at [now].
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

  // Positions the central syrup pump, waterer, and weather station adjacent to
  // the easternmost valid hives when uninitialized, still at legacy default
  // coordinates, or located too far from the apiary. Avoids overlapping hives.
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

    // Compute the average latitude of the easternmost hive column and place
    // auxiliary equipment slightly to the east without colliding with any hive.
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
      _patchToSupabase('syrup_pumps', 'id=eq.${Uri.encodeQueryComponent(_syrupPump.id)}', {
        'latitude': targetLoc.latitude,
        'longitude': targetLoc.longitude,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    return true;
  }

  // Builds Supabase REST request headers, preferring the authenticated user's
  // JWT access token when user management is active and falling back to anonKey.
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

  // Normalizes a scanned NFC UID hex token and flips little-endian 8-byte
  // ISO 15693 UIDs (ending in `E0`) into standard big-endian `E0...` order.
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

  /// Searches all hives and their stacked box elements (primary and secondary
  /// codes) for a match with [scannedCode]. Returns a [HiveData], a map of
  /// `{'hive': HiveData, 'box': BoxElement}`, or `null`.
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

  /// Resolves a hive, box element, or registered SLIX frame from a single
  /// NFC scan ([rawUid]). Falls back to frame lookup if no hive/box matches.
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

  // Serializes a HiveData instance into the column map expected by the
  // Supabase `monitors` table (timestamps converted to UTC ISO-8601).
  Map<String, dynamic> _buildMonitorPayload(HiveData hive) => {
    'hive_number': sanitizeHiveDisplayName(hive.name),
    'status': hive.status,
    'family_function': hive.familyFunction,
    'selected_for_migration': hive.isSelectedForMigration,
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

  // Serializes a BoxElement instance and its vertical tower stack index into
  // the column map expected by the Supabase `bodies` table.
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
}
