part of 'hive_repository.dart';

extension HiveRepositorySyncQueue on HiveRepository {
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
    _notifyListeners();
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

  double? _validPositiveSensor(dynamic raw) {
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
        _notifyListeners();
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
          _notifyListeners();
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
      _notifyListeners();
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
      _notifyListeners();
      return null;
    }

    if (!_isOnline) {
      _notifyListeners();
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
          _notifyListeners();
          return null;
        }
        _recordFailedSyncOp(
          method: 'POST',
          table: table,
          statusCode: res.statusCode,
          responseBody: res.body,
        );
        await _dequeueWriteAheadOp(opId);
        _notifyListeners();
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
        _notifyListeners();
      }
      return insertedRow;
    } catch (e) {
      _recordExceptionConnectionError(e);
      debugPrint('Supabase offline rögzítés ($table): $e');
      _notifyListeners();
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
      _notifyListeners();
      return;
    }

    if (!_isOnline) {
      _notifyListeners();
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
          _notifyListeners();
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
        _notifyListeners();
        return;
      }
      await _dequeueWriteAheadOp(opId);
      _clearConnectionError();
    } catch (e) {
      _recordExceptionConnectionError(e);
      debugPrint('Supabase offline frissítés ($table): $e');
      _notifyListeners();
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
      _notifyListeners();
      return;
    }

    if (!_isOnline) {
      _notifyListeners();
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
          _notifyListeners();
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
        _notifyListeners();
        return;
      }
      await _dequeueWriteAheadOp(opId);
      _clearConnectionError();
    } catch (e) {
      _recordExceptionConnectionError(e);
      debugPrint('Supabase offline törlés ($table): $e');
      _notifyListeners();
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

}
