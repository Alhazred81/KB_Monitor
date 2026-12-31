// ============================================================================
// hive_repository_syrup_water.dart
//
// Purpose: Manages automated syrup feeding settings, pump refill dispatching,
// emergency interlocks (timeout/dry-run protection), auto-pairing discovery,
// waterer monitoring, ultrasonic tank calibration, and hardware state sync.
// ============================================================================

part of 'hive_repository.dart';

/// Syrup feeding, pump auto-pairing, emergency interlocks, and waterer
/// management extensions for [HiveRepository].
extension HiveRepositorySyrupWater on HiveRepository {
  /// Persists updated feeding parameters on [targetHive] locally and queues a
  /// Supabase state sync plus a history audit log entry.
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
    _notifyListeners();
  }

  /// Requests a syrup refill of [liters] for [hive] from the central pump.
  /// Enforces pump enablement, emergency interlocks, and single-hive pumping
  /// concurrency (SZTOJ cooldown when another hive is already refilling).
  /// When [simulateTimeout] is `true`, triggers an emergency timeout fault.
  Future<void> requestSyrupRefillForHive(
    HiveData hive,
    double liters, {
    bool simulateTimeout = false,
  }) async {
    // Guard: reject refill if central pump is disabled or interlocked.
    if (!_syrupPump.isEnabled) {
      hive.feederStatusMessage = 'A központi sziruptartály ki van kapcsolva!';
      _notifyListeners();
      return;
    }
    if (_syrupPump.isPumpInterlocked || _syrupPump.status == 'blinking_red') {
      hive.feederStatus = 'blinking_red';
      hive.feederStatusMessage =
          'Szivattyú LETILTVA (Villogó Piros): Vészleállítás aktív!';
      _notifyListeners();
      return;
    }

    // Concurrency guard: only one hive feeder may be pumped at a time.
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
      _notifyListeners();
      return;
    }

    hive.isQueuedForRefill = true;
    hive.feederStatus = 'orange';
    hive.feederStatusMessage =
        'Utántöltés folyamatban: ${liters.toStringAsFixed(1)}L -> ${_syrupPump.name}';
    _syrupPump.status = 'orange';
    _syrupPump.lastOperationStatus =
        'Adagolás: ${hive.name} (${liters.toStringAsFixed(1)}L)';
    _notifyListeners();

    // Simulate level-rise failure to verify emergency timeout interlock flow.
    if (simulateTimeout) {
      await Future.delayed(const Duration(seconds: 2));
      triggerSyrupEmergencyTimeout(
        hive,
        _syrupPump,
        'Szintemelkedési timeout: nem emelkedik a szirup (csőtörés / dugulás / üres tartály)',
      );
      return;
    }

    // Update feeder fill percentage, cumulative volume, and auto-pairing state.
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
      'mac_address=eq.${Uri.encodeQueryComponent(hive.id)}',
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
    _notifyListeners();
  }

  /// Latches the central [pump] into a flashing-red emergency interlock state
  /// after a level-rise timeout on [hive], logs the fault, and dispatches a
  /// high-priority push notification.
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
    _notifyListeners();

    sendNtfyNotification(
      'VÉSZLEÁLLÍTÁS! ${hive.name} kaptárnál a szivattyú (${pump.name}) bekapcsolt, de a szirup szintje hosszabb ideig NEM emelkedett (Timeout)! A szivattyú azonnal leállítva és VILLOGÓ PIROS retesszel letiltva.',
      title: '🚨 SZIRUP VÉSZLEÁLLÍTÁS: ${hive.name}',
      priority: 5,
      tags: 'rotating_light,skull,warning',
    );
  }

  /// Clears the emergency interlock on [pump] and restores affected hives from
  /// `'blinking_red'` back to normal status indicators.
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
    _notifyListeners();
  }

  /// Dispatches [liters] of syrup from [pump] to the hive matched by
  /// [targetHiveName] (by display name or MAC ID) if not interlocked.
  void pumpSyrup(SyrupPumpData pump, double liters, String targetHiveName) {
    if (pump.isPumpInterlocked || pump.status == 'blinking_red') {
      pump.lastOperationStatus = 'SZIVATTYÚ TILTVA (VILLOGÓ PIROS)!';
      _notifyListeners();
      return;
    }

    final HiveData? targetHive = _hives
        .cast<HiveData?>()
        .firstWhere(
          (h) => h != null && (h.name == targetHiveName || h.id == targetHiveName),
          orElse: () => null,
        );
    if (targetHive == null) {
      pump.lastOperationStatus = 'Ismeretlen célkaptár: $targetHiveName';
      _notifyListeners();
      return;
    }

    requestSyrupRefillForHive(targetHive, liters);
  }

  /// Updates the central syrup tank fill percentage (clamped 0–100%), logs
  /// the measurement, and syncs device state to Supabase.
  void updateSyrupTankLevel(double levelPercent) {
    _syrupPump.tankLevelPercent = levelPercent.clamp(0.0, 100.0);
    _syncPumpAndDevicesToSupabase();
    logHistoryEvent(
      _syrupPump.id,
      'sziruptartaly_szint',
      'Központi sziruptartály (${_syrupPump.name}) szint frissítve: ${_syrupPump.tankLevelPercent.toStringAsFixed(0)}%.',
    );
    saveHivesBoxesLocally();
    _notifyListeners();
  }


  /// Returns the list of all syrup pumps on the apiary (primary + extras).
  List<SyrupPumpData> get allSyrupPumps => <SyrupPumpData>[
    _syrupPump,
    ...?_additionalSyrupPumps,
  ];

  /// Returns `true` if at least one syrup dispenser is currently enabled.
  bool get anySyrupPumpEnabled => allSyrupPumps.any((p) => p.isEnabled);

  /// Returns `true` while auto-pairing discovery mode is active across pumps.
  bool get isSyrupAutoPairingDiscoveryActive =>
      _syrupAutoPairingDiscoveryActive ?? false;

  /// Enables all syrup dispensers on the apiary for automatic hive pairing.
  /// Once a hive confirms via level rise which dispenser feeds it,
  /// [finalizeSyrupPumpPairing] automatically turns off the remaining units.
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
      _patchToSupabase('syrup_pumps', 'id=eq.${Uri.encodeQueryComponent(pump.id)}', {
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
    _notifyListeners();
  }

  /// Keeps only [matchedPumpId] active after a hive confirms its connection
  /// and automatically disables all other apiary dispensers opened during
  /// discovery.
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
        _patchToSupabase('syrup_pumps', 'id=eq.${Uri.encodeQueryComponent(pump.id)}', {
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
      _notifyListeners();
    }
  }

  /// Enables or disables the primary central syrup pump unless locked out by
  /// an active emergency interlock, then persists and syncs the state.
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
    _notifyListeners();
  }

  /// Activates or clears the emergency interlock on the primary syrup pump,
  /// logs the transition, and triggers live emergency re-evaluation.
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
    _notifyListeners();
  }

  /// Updates the waterer fill percentage (clamped 0–100%) and sends a warning
  /// notification if the level drops to 5% or below.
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
    _notifyListeners();
  }

  // Converts an ultrasonic distance reading (mm) into a 0–100% tank fill
  // level given calibrated empty and full distance thresholds.
  double _computeTankPercentFromDistance({
    required double rawMm,
    required double emptyMm,
    required double fullMm,
  }) {
    final double span = emptyMm - fullMm;
    if (span <= 1.0) return 0.0;
    return (((emptyMm - rawMm) / span) * 100.0).clamp(0.0, 100.0);
  }

  /// Stores ultrasonic calibration distances ([emptyMm], [fullMm]) and optional
  /// [capacityLiters] for the syrup tank, recalculating fill % if [measuredRawMm]
  /// is supplied. Ignores invalid ranges where `emptyMm <= fullMm + 5.0`.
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
    _notifyListeners();
  }

  /// Stores ultrasonic calibration distances ([emptyMm], [fullMm]) and optional
  /// [capacityLiters] for the waterer tank, recalculating fill % if
  /// [measuredRawMm] is supplied.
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
    _notifyListeners();
  }

  /// Updates the waterer temperature and raises a freeze-risk emergency alert
  /// when the temperature drops to 1.0 °C or below.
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
    _notifyListeners();
  }

  /// Sets or clears the waterer emergency interlock (e.g., leak protection)
  /// and sends a critical push alert when engaged.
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
    _notifyListeners();
  }

  /// Resets the waterer emergency interlock, restores normal status, and
  /// resets any sub-freezing cached temperature reading to a safe baseline.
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
    _notifyListeners();
  }

}
