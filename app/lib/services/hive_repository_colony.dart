// Colony, queen, map layout, hive registration, atomic tower/state Supabase
// synchronization, HANS quarantine protocol, disease tracking, and colony
// strengthening operations on HiveRepository.

part of 'hive_repository.dart';

/// Colony management, map layout, and Supabase sync extension on [HiveRepository].
extension HiveRepositoryColony on HiveRepository {
  // Upserts a queen locally and patches her attributes to Supabase `queens`.
  Future<void> _syncQueenToSupabase(QueenData queen) async {
    final idx = _queens.indexWhere((q) => q.id == queen.id);
    if (idx >= 0) {
      _queens[idx] = queen;
    } else {
      _queens.add(queen);
    }
    await _patchToSupabase('queens', 'queen_number=eq.${Uri.encodeQueryComponent(queen.id)}', {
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

  // Patches syrup pump, weather station, and waterer status/coordinates to `syrup_pumps`.
  void _syncPumpAndDevicesToSupabase() {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    _patchToSupabase('syrup_pumps', 'id=eq.${Uri.encodeQueryComponent(_syrupPump.id)}', {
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
    _patchToSupabase('syrup_pumps', 'id=eq.${Uri.encodeQueryComponent(_weatherStation.id)}', {
      'name': _weatherStation.name,
      'status': _weatherStation.status,
      'latitude': _weatherStation.location.latitude,
      'longitude': _weatherStation.location.longitude,
      'updated_at': nowIso,
    });
    _patchToSupabase('syrup_pumps', 'id=eq.${Uri.encodeQueryComponent(_waterer.id)}', {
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

  // Computes a fallback 3-column grid GPS coordinate for hives lacking valid coordinates.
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

  // Separates hives with missing (0,0) or overlapping coordinates onto a clean
  // grid without colliding with other hives or apiary stations.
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
          _patchToSupabase('monitors', 'mac_address=eq.${Uri.encodeQueryComponent(h.id)}', {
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

  /// Persists updated map coordinates of the weather station, waterer, and
  /// syrup pump to Supabase and local storage, and logs a layout history event.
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
    _notifyListeners();
  }

  /// Updates [targetHive]'s GPS coordinates (and optional [newEntranceHeading])
  /// from an averaged multi-sample measurement, logging previous vs. new coords.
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

  /// Registers or updates a [QueenData] record, syncs to Supabase, and logs the event.
  void addQueen(QueenData queen, {String? hiveId}) {
    _syncQueenToSupabase(queen);
    logHistoryEvent(
      hiveId ?? 'OFFICE',
      'uj_anya',
      'Méhanya rögzítve / frissítve: ${queen.id} (${queen.origin}, évjárat: ${queen.vintage}).',
      metadata: queen.toJson(),
    );
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Registers a new [hive] if the current user has edit permission.
  ///
  /// Ensures a bottom board is present at index 0 (preserving any scanned QR code),
  /// sorts the tower, marks state and tower dirty for sync, pushes to Supabase,
  /// and logs `'uj_kaptar'`.
  void addHive(HiveData hive) {
    if (!AuthService.instance.canEditHives) return;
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
      // Preserve scanned bottom-board QR code; only supply defaults when blank.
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
    _notifyListeners();
  }

  // Removes stale queued offline operations for [mac] and [table] once an
  // authoritative full-state or atomic tower sync succeeds.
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

  // Serializes and pushes the full box stack of [targetHive] to Supabase.
  //
  // Chains per-hive in-flight futures via `_towerSyncInFlight` to prevent
  // out-of-order overwrites. Prefers the atomic `sync_hive_tower` PostgreSQL
  // RPC so old boxes are never lost on mid-flight network errors, falling back
  // to DELETE + batch/per-row POST only when the RPC migration is missing.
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
        final String towerIso = hive.towerUpdatedAt.toUtc().toIso8601String();
        await _patchWithSchemaFallback(
          'monitors',
          'mac_address=eq.${Uri.encodeQueryComponent(mac)}',
          {
            'hive_number': sanitizeHiveDisplayName(hive.name),
            'tower_updated_at': towerIso,
            'updated_at': hive.updatedAt.toUtc().toIso8601String(),
            'feeding_mode': hive.feedingMode,
            'is_auto_paired': hive.isAutoPaired,
            'paired_tank_id': hive.pairedTankId,
          },
        );

        final List<BoxElement> snapshotBoxes = List<BoxElement>.from(
          hive.boxes,
        );
        final List<Map<String, dynamic>> batchPayloads = [
          for (int i = 0; i < snapshotBoxes.length; i++)
            _filterKnownSupportedColumns(
              'bodies',
              _buildBodyPayload(mac, snapshotBoxes[i], i + 1),
            ),
        ];

        // 1. PRIMARY PATH: Atomic PostgreSQL transactional RPC (sync_hive_tower).
        // Guarantees old boxes are NOT deleted if the network drops mid-request.
        bool atomicSynced = false;
        bool rpcMissing = false;
        try {
          final rpcRes = await _httpClient
              .post(
                Uri.parse('$_supabaseUrl/rest/v1/rpc/sync_hive_tower'),
                headers: _headers,
                body: jsonEncode({
                  'p_monitor_mac': mac,
                  'p_tower_updated_at': towerIso,
                  'p_bodies': batchPayloads,
                }),
              )
              .timeout(const Duration(seconds: 7));
          if (rpcRes.statusCode >= 200 && rpcRes.statusCode < 300) {
            atomicSynced = true;
            if (rpcRes.body.isNotEmpty) {
              final decoded = jsonDecode(rpcRes.body);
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
          } else if (rpcRes.statusCode == 404 ||
              rpcRes.body.contains('PGRST202')) {
            rpcMissing = true;
          } else if (rpcRes.statusCode == 401 ||
              rpcRes.statusCode == 403 ||
              rpcRes.statusCode == 408 ||
              rpcRes.statusCode == 429 ||
              rpcRes.statusCode >= 500) {
            _recordHttpConnectionError(rpcRes.statusCode, rpcRes.body);
            return;
          }
        } catch (rpcErr) {
          _recordExceptionConnectionError(rpcErr);
          return;
        }

        if (atomicSynced) {
          _towerDirtyHives.remove(mac);
          _purgeOfflineQueueForHiveTable(mac, 'bodies');
          await _saveOfflineQueue();
          await saveHivesBoxesLocally();
          _clearConnectionError();
          _notifyListeners();
          return;
        }

        if (!rpcMissing) {
          return;
        }

        // 2. COMPATIBILITY FALLBACK (only when the sync_hive_tower SQL migration has not run yet).
        final String encodedMac = Uri.encodeQueryComponent(mac);
        final delRes = await _httpClient
            .delete(
              Uri.parse(
                '$_supabaseUrl/rest/v1/bodies?monitor_mac=eq.$encodedMac',
              ),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 6));
        if (delRes.statusCode < 200 || delRes.statusCode >= 300) {
          if (delRes.statusCode == 401 ||
              delRes.statusCode == 403 ||
              delRes.statusCode == 408 ||
              delRes.statusCode == 429 ||
              delRes.statusCode >= 500) {
            _recordHttpConnectionError(delRes.statusCode, delRes.body);
          }
          return;
        }

        int insertedCount = 0;
        if (snapshotBoxes.isNotEmpty) {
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
          _notifyListeners();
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

  // Patches the scalar state of [targetHive] to Supabase `monitors`, clearing
  // `_stateDirtyHives` and queued monitor writes once confirmed by the server.
  Future<void> _syncHiveStateToSupabase(HiveData targetHive) async {
    final HiveData hive = _canonicalHive(targetHive);
    final String mac = hive.id;
    _stateDirtyHives.add(mac);
    _userStateAt[mac] = hive.updatedAt;
    final payload = _buildMonitorPayload(hive);

    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty || !_isOnline) {
      await _patchToSupabase('monitors', 'mac_address=eq.${Uri.encodeQueryComponent(mac)}', payload);
      return;
    }

    try {
      final res = await _patchWithSchemaFallback(
        'monitors',
        'mac_address=eq.${Uri.encodeQueryComponent(mac)}',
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
          _notifyListeners();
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

  /// Appends an entry to the Supabase `history_logs` audit trail.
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

  /// Records a completed beekeeping treatment in `treatments`, logs a history
  /// event, optionally updates `hive.protocol`, and persists [hive].
  ///
  /// Ignored if [hive] is under HANS quarantine.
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

  /// Returns the canonical [HiveData] matching [id], or `null` if not found.
  HiveData? getHiveById(String id) {
    final String clean = id.trim();
    for (final h in _hives) {
      if (h.id == clean) return h;
    }
    return null;
  }

  /// Resolves [fallback] to the live repository instance of the same hive,
  /// synchronizing mutable fields into [fallback] if they differ.
  HiveData resolveLiveHive(HiveData fallback) {
    final HiveData? canonical = getHiveById(fallback.id);
    if (canonical == null) return fallback;
    if (!identical(canonical, fallback)) {
      _copyHiveMutableState(canonical, fallback);
    }
    return canonical;
  }

  /// Sorts boxes, recomputes apiary Rekorder badges, and notifies UI listeners
  /// after an in-place modification to an optional [hive].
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
    _notifyListeners();
  }

  HiveData _canonicalHive(HiveData candidate) {
    final int idx = _hives.indexWhere((h) => h.id == candidate.id);
    if (idx >= 0) return _hives[idx];
    return candidate;
  }

  // Copies all mutable telemetry, configuration, evaluation, and box list state
  // between two HiveData instances representing the same hive.
  void _copyHiveMutableState(HiveData from, HiveData to) {
    if (identical(from, to)) return;
    to.name = from.name;
    to.location = from.location;
    to.entranceHeading = from.entranceHeading;
    to.status = from.status;
    to.familyFunction = from.familyFunction;
    to.protocol = from.protocol;
    to.isDemaree = from.isDemaree;
    to.isSelectedForMigration = from.isSelectedForMigration;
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

  /// Persists state changes to [hive] (if [AuthService.canEditHives] is true),
  /// recomputes Rekorders, syncs queen and monitor state to Supabase, optionally
  /// logs a history event, and saves locally.
  void updateHive(
    HiveData hive, {
    String? historyEventType,
    String? historyDescription,
    bool skipRelapseCheck = false,
  }) {
    if (!AuthService.instance.canEditHives) return;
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
    _syncHiveStateToSupabase(canonical);
    if (historyEventType != null &&
        historyDescription != null &&
        historyDescription.isNotEmpty) {
      logHistoryEvent(
        canonical.id,
        historyEventType,
        historyDescription,
        metadata: {
          'status': canonical.status,
          'family_function': canonical.familyFunction,
          'selected_for_migration': canonical.isSelectedForMigration,
          if (canonical.protocol != null) 'protocol': canonical.protocol,
        },
      );
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  // Recomputes `isApiaryRekorder` across non-quarantined hives: marks up to the
  // top 20% (minimum 1) of eligible hives that exceed 105% of peer average
  // comparable nest weight, ranked by positive evaluations and weight.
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

  /// Recomputes apiary Rekorder status after colony changes or strengthening.
  void evaluateColonyRelapses({HiveData? onlyHive, bool notify = false}) {
    _recomputeApiaryRekorders();
    if (notify) _notifyListeners();
  }

  /// Sets whether [targetHive] is selected for pastoral migration ("Kijelölés vándorlásra")
  /// and persists/logs the change. Only production (`Termelés`) non-quarantined colonies
  /// can be marked for migration (auto-assigns `'méz'` if enabled from another role).
  bool setHiveMigrationSelection(HiveData targetHive, bool selected) {
    if (!AuthService.instance.canEditHives) return false;
    final HiveData hive = _canonicalHive(targetHive);
    if (hive.isQuarantined && selected) return false;
    final bool effective = !hive.isQuarantined && selected;
    if (effective && resolveHiveFamilyFunctionGroup(hive) != 'Termelés') {
      if (hive.isDemaree) {
        setHiveDemareeMode(hive, false);
      }
      hive.familyFunction = 'méz';
      if (!identical(hive, targetHive)) {
        targetHive.familyFunction = 'méz';
      }
    }
    hive.isSelectedForMigration = effective;
    if (!identical(hive, targetHive)) {
      targetHive.isSelectedForMigration = effective;
    }
    updateHive(
      hive,
      skipRelapseCheck: true,
      historyEventType: 'vandorlas_kijeloles',
      historyDescription: effective
          ? 'Család kijelölve vándorlásra.'
          : 'Vándorlási kijelölés visszavonva.',
    );
    return true;
  }

  /// Activates the emergency HANS quarantine protocol (American Foulbrood /
  /// "Nyúlós költésrothadás") on [hive].
  ///
  /// Places the entire tower and all boxes into flashing-red quarantine, halts
  /// syrup feeding and pump pairing, deactivates traps/bottom boards, replaces
  /// pending tasks with an urgent destruction task, dispatches a priority-5 NTFY
  /// alert, syncs to Supabase, and evaluates live emergency banners.
  void activateHansProtocol(HiveData hive) {
    final DateTime nowUtc = DateTime.now().toUtc();
    if (!hive.reportedDiseases.contains('nyulos')) {
      hive.reportedDiseases.add('nyulos');
    }
    hive.protocol = 'hans';
    hive.familyFunction = 'Hans';
    hive.isSelectedForMigration = false;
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
    _notifyListeners();
  }

  /// Toggles a reported disease tag ([diseaseId]) on [hive].
  ///
  /// Selecting `'nyulos'` (American Foulbrood) irreversibly triggers
  /// [activateHansProtocol] instead of a reversible toggle. Returns `true` if
  /// the disease is now active on the hive.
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

  /// Strengthens a weak or struggling colony ([targetHive]) using sealed
  /// brood frames and/or nurse bees, optionally attributed to a [donorHive].
  ///
  /// Locks the colony for 3 days of undisturbed settling, clears weak-colony
  /// function labels and negative evaluation scores, restores baseline telemetry
  /// floors and green box statuses, logs donor depletion if provided, and syncs
  /// treatment + hive records. Returns `false` if unauthorized, quarantined, or
  /// neither brood nor nurse bees were selected.
  bool strengthenColony({
    required HiveData targetHive,
    required bool withBroodFrames,
    required int broodFrameCount,
    required bool withNurseBees,
    int nurseBeeFrameCount = 1,
    HiveData? donorHive,
  }) {
    if (!AuthService.instance.canEditHives) return false;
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

    // Apply a 3-day quiet lock after strengthening so the colony settles undisturbed.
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
            'monitor_mac=eq.${Uri.encodeQueryComponent(hive.id)}&body_function=eq.${Uri.encodeQueryComponent(b.type)}',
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
}
