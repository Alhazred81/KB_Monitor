// ============================================================================
// hive_repository_persistence.dart
//
// Purpose: Handles local persistence in SharedPreferences and SecureKvStore,
// including Supabase config loading, offline write-ahead queue serialization,
// debounced/incremental snapshots of hives, boxes, queens, tasks, workflows,
// frames, logs, weather history, and auxiliary hardware calibration/state.
// ============================================================================

part of 'hive_repository.dart';

/// Local persistence and cache hydration extensions for [HiveRepository].
extension HiveRepositoryPersistence on HiveRepository {
  // Loads Supabase credentials (URL from SharedPreferences, anon key from
  // SecureKvStore), popup flags, and dismissed urgent alert signatures.
  Future<void> _loadConfig({bool notify = true}) async {
    final prefs = await getPrefs();
    _supabaseUrl = HiveRepository.normalizeSupabaseUrl(prefs.getString('supabase_url') ?? '');
    _supabaseAnonKey =
        await SecureKvStore.instance.read(
          'supabase_anon_key',
          legacyPrefsKey: 'supabase_anon_key',
        ) ??
        '';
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
    if (notify) _notifyListeners();
  }

  // Restores the persisted offline write-ahead queue and permanently failed
  // sync operations, stripping transient `inFlight` markers on startup.
  Future<void> _loadOfflineQueue() async {
    try {
      final prefs = await getPrefs();
      final String? queueStr = prefs.getString('offline_queue');
      if (queueStr != null) {
        final dynamic decoded = jsonDecode(queueStr);
        if (decoded is List) {
          _offlineQueue = decoded.whereType<Map>().map((e) {
            final item = Map<String, dynamic>.from(e);
            item.remove('inFlight');
            return item;
          }).toList();
        }
      }
      final String? failedStr = prefs.getString('local_failed_sync_ops_v1');
      if (failedStr != null && failedStr.isNotEmpty) {
        final dynamic decodedFailed = jsonDecode(failedStr);
        if (decodedFailed is List) {
          failedSyncOps
            ..clear()
            ..addAll(
              decodedFailed
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e)),
            );
        }
      }
    } catch (e) {
      debugPrint('Hiba az offline sor betöltésekor: $e');
    }
  }

  // Persists the offline queue to SharedPreferences, debounced by 150 ms while
  // in the foreground or flushed immediately on backgrounding / explicit request.
  Future<void> _saveOfflineQueue({bool immediate = false}) async {
    Future<void> flushNow() async {
      try {
        final prefs = await getPrefs();
        final serializable = _offlineQueue.map((q) {
          if (!q.containsKey('inFlight')) return q;
          final copy = Map<String, dynamic>.from(q)..remove('inFlight');
          return copy;
        }).toList();
        await prefs.setString('offline_queue', jsonEncode(serializable));
      } catch (e) {
        debugPrint('Hiba az offline sor mentésekor: $e');
      }
    }

    if (immediate || !_isAppInForeground) {
      _offlineQueueSaveTimer?.cancel();
      _offlineQueueSaveTimer = null;
      await flushNow();
      return;
    }
    _offlineQueueSaveTimer?.cancel();
    _offlineQueueSaveTimer = Timer(const Duration(milliseconds: 150), () {
      _offlineQueueSaveTimer = null;
      unawaited(flushNow());
    });
  }

  /// Persists hives, boxes, and repository caches to SharedPreferences.
  /// Debounces writes by 250 ms during foreground edits unless [immediate] is
  /// `true` or the app is backgrounded.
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

  // In-memory snapshot of last written JSON strings to skip redundant disk I/O.
  Map<String, String> get _savedPrefsSnapshot =>
      _lastSavedPrefsSnapshot ??= <String, String>{};

  // Stages a SharedPreferences string write only when the serialized value has
  // changed since the previous flush.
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

  // Serializes and writes all dirty repository state (hives, boxes, queens,
  // tasks, workflows, catalogs, honey stock, frames, logs, devices) atomically.
  // Re-runs in a loop if another save request arrives mid-flush.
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
        // Stage all hive metadata, dirty flags, feeding parameters, and stacked boxes.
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
          'selected_for_migration': hive.isSelectedForMigration,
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
        // Stage auxiliary collections (queens, tasks, workflows, catalogs, frames, logs).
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
        // Stage weather station, waterer, and syrup pump state & calibration.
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

  // Hydrates repository state from SharedPreferences on startup, restoring
  // workflows, queens, tasks (pruning completed tasks older than 60 days),
  // catalogs, frames, logs, device telemetry, and hive/box hierarchies.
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
        final dynamic tDecoded = jsonDecode(tasksStr);
        if (tDecoded is List) {
          final DateTime completedCutoff = DateTime.now().subtract(
            const Duration(days: 60),
          );
          _scheduledTasks
            ..clear()
            ..addAll(
              tDecoded
                  .whereType<Map>()
                  .map(
                    (m) => ScheduledTask.fromJson(Map<String, dynamic>.from(m)),
                  )
                  .where(
                    (t) =>
                        !t.isCompleted ||
                        !t.scheduledDate.isBefore(completedCutoff),
                  ),
            );
        }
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

      // Restore auxiliary hardware positions, levels, interlocks, and calibrations.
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

      // Restore hives and their stacked BoxElements, merging into existing defaults.
      final String? boxesStr = prefs.getString('local_hives_boxes');
      if (boxesStr != null && boxesStr.isNotEmpty) {
        final dynamic rawBoxesDecoded = jsonDecode(boxesStr);
        final Map<String, dynamic> decoded = rawBoxesDecoded is Map
            ? Map<String, dynamic>.from(rawBoxesDecoded)
            : const <String, dynamic>{};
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
              if (entry['selected_for_migration'] is bool) {
                hive.isSelectedForMigration =
                    entry['selected_for_migration'] as bool;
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
                  .whereType<Map>()
                  .map((b) => BoxElement.fromJson(Map<String, dynamic>.from(b)))
                  .toList();
            } else if (entry is List) {
              hive.boxes = entry
                  .whereType<Map>()
                  .map((b) => BoxElement.fromJson(Map<String, dynamic>.from(b)))
                  .toList();
            }
            // Sanitize names, deduplicate excluders, normalize stack order, and
            // reconcile dependent feeding / pollen-trap state.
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
        // Resolve map coordinate overlaps and recompute apiary records.
        _separateOverlappingHives(syncDb: false);
        _ensureSyrupPumpNearHives(syncDb: false);
        _recomputeApiaryRekorders();
        if (notify) _notifyListeners();
      }
    } catch (e) {
      debugPrint('Hiba a kaptárfiókok helyi betöltésekor: $e');
    }
  }
}
