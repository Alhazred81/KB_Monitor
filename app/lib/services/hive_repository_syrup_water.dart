part of 'hive_repository.dart';

extension HiveRepositorySyrupWater on HiveRepository {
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

  Future<void> requestSyrupRefillForHive(
    HiveData hive,
    double liters, {
    bool simulateTimeout = false,
  }) async {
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

  void pumpSyrup(SyrupPumpData pump, double liters, String targetHiveName) {
    if (pump.isPumpInterlocked || pump.status == 'blinking_red') {
      pump.lastOperationStatus = 'SZIVATTYÚ TILTVA (VILLOGÓ PIROS)!';
      _notifyListeners();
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
    _notifyListeners();
  }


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
    _notifyListeners();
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
    _notifyListeners();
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
    _notifyListeners();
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
    _notifyListeners();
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
    _notifyListeners();
  }

}
