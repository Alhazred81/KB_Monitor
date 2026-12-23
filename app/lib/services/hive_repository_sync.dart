part of 'hive_repository.dart';

extension HiveRepositorySync on HiveRepository {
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

  static double? _validPositiveSensor(dynamic raw) {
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

  Future<void> syncWithSupabase() async {
    if (_startupLoadFuture != null) {
      await _startupLoadFuture;
    }
    if (_isSyncing) return;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      _setMissingConfigError();
      _notifyListeners();
      return;
    }

    _isSyncing = true;
    _syncStatusText = 'Szinkronizáció a Supabase adatbázissal...';
    _notifyListeners();

    try {
      resetUnsupportedColumnsCache();
      await _processOfflineQueue();
      unawaited(NtfyService.instance.fetchAllFromSupabase());
      await _syncWorkflowsFromSupabase();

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

      final Future<http.Response?> honeyTypesFuture = _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/honey_types?select=*&is_active=eq.true&order=sort_order.asc,name.asc',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5))
          .then<http.Response?>((r) => r, onError: (_) => null);

      final Future<http.Response?> framesFuture = _httpClient
          .get(
            Uri.parse('$_supabaseUrl/rest/v1/frames?select=*&order=code.asc'),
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
                    final String pStatus = pRow['status'] as String;
                    _syrupPump.status = pStatus;
                    _syrupPump.isEnabled = pStatus != 'off';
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

        try {
          final http.Response? htRes = await honeyTypesFuture;
          if (htRes != null && htRes.statusCode == 200) {
            final List<dynamic> htList = jsonDecode(htRes.body);
            final List<String> fetched = [];
            for (final row in htList) {
              if (row is Map) {
                final String name = (row['name'] ?? '').toString().trim();
                if (name.isNotEmpty &&
                    !fetched.any((e) => e.toLowerCase() == name.toLowerCase())) {
                  fetched.add(name);
                }
              }
            }
            if (fetched.isNotEmpty) {
              _honeyTypes = fetched;
            }
          }
        } catch (e) {
          debugPrint('Kötegelt honey_types lekérés hiba: $e');
        }

        try {
          final http.Response? frRes = await framesFuture;
          if (frRes != null && frRes.statusCode == 200) {
            final List<dynamic> frList = jsonDecode(frRes.body);
            for (final row in frList) {
              if (row is Map) {
                final BeeFrame remote = BeeFrame.fromJson(
                  Map<String, dynamic>.from(row),
                );
                if (remote.nfcUid.isEmpty) continue;
                final int idx = frames.indexWhere(
                  (f) => f.nfcUid.toUpperCase() == remote.nfcUid.toUpperCase(),
                );
                if (idx >= 0) {
                  if (!frames[idx].updatedAt.isAfter(remote.updatedAt)) {
                    frames[idx] = remote;
                  }
                } else {
                  frames.add(remote);
                }
              }
            }
            frames.sort((a, b) => a.code.compareTo(b.code));
          }
        } catch (e) {
          debugPrint('Kötegelt frames lekérés hiba: $e');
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

          final bool isStateDirty = _stateDirtyHives.contains(mac);
          final bool isTowerDirty = _towerDirtyHives.contains(mac);
          final bool dbHasStateCols =
              row.containsKey('status') && row.containsKey('family_function');

          final bool preferLocalState =
              prevHiveEarly != null &&
              (isStateDirty ||
                  hasPendingOfflineMonitorOp ||
                  (!dbHasStateCols && _locallyPersistedHiveIds.contains(mac)) ||
                  (localStateAt != null &&
                      (dbUpdatedAt == null ||
                          !dbUpdatedAt.isAfter(localStateAt))));
          final bool preferLocalTower =
              prevHiveEarly != null &&
              prevHiveEarly.boxes.isNotEmpty &&
              (isTowerDirty ||
                  hasPendingOfflineTowerOp ||
                  (localTowerAt != null &&
                      (dbTowerUpdatedAt == null ||
                          !dbTowerUpdatedAt.isAfter(localTowerAt))));

          final String rawName = preferLocalState
              ? prevHiveEarly.name
              : (row['hive_number'] ?? 'Család ($mac)').toString();
          final String name = sanitizeHiveDisplayName(rawName);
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
          final DateTime? feedingFromDate = preferLocalState
              ? prevHiveEarly.feedingFromDate
              : (row['feeding_from_date'] != null
                  ? DateTime.tryParse(row['feeding_from_date'].toString())
                      ?.toLocal()
                  : prevHiveEarly?.feedingFromDate);
          final DateTime? feedingUntilDate = preferLocalState
              ? prevHiveEarly.feedingUntilDate
              : (row['feeding_until_date'] != null
                  ? DateTime.tryParse(row['feeding_until_date'].toString())
                      ?.toLocal()
                  : prevHiveEarly?.feedingUntilDate);
          final bool antiRobbing = preferLocalState
              ? prevHiveEarly.antiRobbing
              : ((row['anti_robbing'] as bool?) ??
                  prevHiveEarly?.antiRobbing ??
                  true);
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
              } else if (f == 'wet_cleaning' ||
                  f == 'cleaning_super' ||
                  f.contains('kinyalat') ||
                  f.contains('kitakarít') ||
                  f.contains('kitakarit')) {
                bFunc = 'wet_cleaning';
                bName = 'Kinyalatandó fiók';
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
          final bool familyFunctionUnsupported =
              _unsupportedCols['monitors']?.contains('family_function') == true;
          final String familyFunction =
              ((preferLocalState || familyFunctionUnsupported) &&
                      prevHive != null)
              ? prevHive.familyFunction
              : ((dbFamilyFunction != null && dbFamilyFunction.isNotEmpty)
                    ? dbFamilyFunction
                    : (prevHive?.familyFunction ??
                          (name.toLowerCase().contains('méz') ||
                                  mac.endsWith('01')
                              ? 'méz'
                              : 'gyujto_mez')));
          if (prevHive != null &&
              prevHive.familyFunction != familyFunction) {
            debugPrint(
              '⚠️ Családfunkció felülírva a Supabase szinkron által ($mac): '
              '${prevHive.familyFunction} -> $familyFunction '
              '(preferLocalState=$preferLocalState, isStateDirty=$isStateDirty, '
              'localStateAt=$localStateAt, dbUpdatedAt=$dbUpdatedAt)',
            );
          }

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

          final removedDupExcluders = _deduplicateQueenExcluders(loadedBoxes);
          for (final dup in removedDupExcluders) {
            if (dup.dbId != null &&
                _supabaseUrl.isNotEmpty &&
                _supabaseAnonKey.isNotEmpty) {
              _deleteFromSupabase('bodies', 'id=eq.${dup.dbId}');
            }
          }
          sortHiveBoxes(loadedBoxes);

          final bool hasFeederOnHive = loadedBoxes.any(
            (b) =>
                b.type == 'feeder' ||
                b.type == 'roof_feeder' ||
                b.name.toLowerCase().contains('etet'),
          );
          final bool isTankHealthy =
              _syrupPump.isEnabled &&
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

          if (!hasFeederOnHive) {
            effectiveFeedingMode = 'off';
            effectiveFeederLevel = 0.0;
            pairedTank = null;
            isAutoPaired = false;
            _syrupPump.pairedHiveNames.remove(name);
          } else if (isTankHealthy && !preferLocalState) {
            if (effectiveFeederLevel <= 5.0) {
              effectiveFeederLevel = 60.0;
            }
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
            if (!ackKeys.contains(tiltKey) &&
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
              resolvedDiseases = rawDiseases
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList();
            } else if (rawDiseases is String &&
                rawDiseases.trim().startsWith('[')) {
              try {
                resolvedDiseases = (jsonDecode(rawDiseases) as List)
                    .map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList();
              } catch (_) {
                resolvedDiseases = const [];
              }
            } else if (!row.containsKey('reported_diseases') &&
                prevHive != null) {
              resolvedDiseases = List<String>.from(prevHive.reportedDiseases);
            }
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
            prevHive.feedingFromDate = feedingFromDate;
            prevHive.feedingUntilDate = feedingUntilDate;
            prevHive.antiRobbing = antiRobbing;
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
              )
                ..isDemaree = resolvedIsDemaree
                ..feedingFromDate = feedingFromDate
                ..feedingUntilDate = feedingUntilDate
                ..antiRobbing = antiRobbing
                ..applyPositionalBoxRoles(),
            );
          }
          if (!preferLocalState) {
            if (dbUpdatedAt != null) {
              _userStateAt[mac] = dbUpdatedAt;
            } else {
              _userStateAt.remove(mac);
            }
          }
          if (!preferLocalTower) {
            if (dbTowerUpdatedAt != null) {
              _userTowerAt[mac] = dbTowerUpdatedAt;
            } else {
              _userTowerAt.remove(mac);
            }
          }
          index++;
        }

        final Set<String> seenServerMacs = syncedHives.map((h) => h.id).toSet();
        for (final localEntry in existingHivesMap.entries) {
          final String localMac = localEntry.key;
          final HiveData localHive = localEntry.value;
          if (!seenServerMacs.contains(localMac) &&
              (_stateDirtyHives.contains(localMac) ||
                  _towerDirtyHives.contains(localMac) ||
                  _locallyPersistedHiveIds.contains(localMac))) {
            if (_stateDirtyHives.contains(localMac) ||
                _towerDirtyHives.contains(localMac)) {
              syncedHives.add(localHive);
            }
          }
        }

        _hives
          ..clear()
          ..addAll(syncedHives);
        _hasCompletedInitialSupabaseSync = true;
        for (final h in _hives) {
          _reconcileInactivePollenFunction(h, markDirty: false);
        }
        _separateOverlappingHives(syncDb: false);
        _ensureSyrupPumpNearHives(syncDb: false);
        _recomputeApiaryRekorders();
        evaluateLiveEmergencies(notify: false);

        final List<Future<void>> pendingHivePushes = [];
        for (final h in List<HiveData>.from(_hives)) {
          if (_stateDirtyHives.contains(h.id)) {
            if (h.queen != null && h.queen!.id.isNotEmpty) {
              pendingHivePushes.add(_syncQueenToSupabase(h.queen!));
            }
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
          ? (failedSyncCount > 0
              ? 'Szinkron kész (${_hives.length} kaptár, $failedSyncCount elutasított művelet)'
              : 'Sikeres Supabase szinkron! (${_hives.length} kaptár betöltve)')
          : '$connectionErrorTitle (${_offlineQueue.length} helyi művelet vár szinkronra)';
      if (monitorsRes.statusCode == 200) {
        await saveHivesBoxesLocally(immediate: true);
      }
    } catch (e) {
      _recordExceptionConnectionError(e);
      _syncStatusText =
          '$connectionErrorTitle (${_offlineQueue.length} helyi elem vár szinkronra)';
    } finally {
      _isSyncing = false;
      _maybeCompleteDeferredSocketClose();
      _notifyListeners();
    }
  }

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

      hive.boxes = HiveRepository.createStandardBoxes(
        hive.id,
        isHoneyProducer: isHoneyColony,
        hasPropolisGrid: isPropolisColony,
      );

      if (forceDbSync &&
          _supabaseUrl.isNotEmpty &&
          _supabaseAnonKey.isNotEmpty) {
        final DateTime nowUtc = DateTime.now().toUtc();
        hive.towerUpdatedAt = nowUtc;
        hive.updatedAt = nowUtc;
        _userTowerAt[hive.id] = nowUtc;
        _towerDirtyHives.add(hive.id);
        await _syncHiveTowerToSupabase(hive);
        logHistoryEvent(
          hive.id,
          'torony_szabvanyositas',
          'Kaptártorony szabványosítva (${hive.boxes.length} elem).',
        );
      }
    }
    await saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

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
    } catch (_) {}
    await _patchToSupabase(
      'apiary_presence',
      'device_id=eq.${Uri.encodeQueryComponent(deviceId)}',
      payload,
    );
  }

  Future<void> clearBossPresenceInSupabase(String deviceId) async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return;
    final String expiredIso = DateTime.now()
        .toUtc()
        .subtract(const Duration(minutes: 1))
        .toIso8601String();
    await _patchToSupabase(
      'apiary_presence',
      'device_id=eq.${Uri.encodeQueryComponent(deviceId)}',
      {
      'valid_until': expiredIso,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// Fix BLE kulcs mentése a Supabase `apiary_presence` táblába (`device_id = STATIC_BLE_KEY`),
  /// hogy a szerver innen szinkronizálhassa és továbbíthassa a kaptármonitorok felé.
  Future<bool> upsertStaticBleKeyToSupabase(String bleKey) async {
    final cleanKey = bleKey.trim();
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty || cleanKey.length < 6) {
      return false;
    }

    final Map<String, dynamic> payload = {
      'device_id': 'STATIC_BLE_KEY',
      'owner_label': cleanKey,
      'auth_source': 'static_ble_key',
      'valid_until': '2099-12-31T23:59:59Z',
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
          .timeout(const Duration(seconds: 5));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return true;
      }
      debugPrint(
        'STATIC_BLE_KEY upsert hiba (${res.statusCode}): ${res.body}',
      );
    } catch (e) {
      debugPrint('STATIC_BLE_KEY upsert kivétel: $e');
    }
    return false;
  }

  /// Fix BLE kulcs lekérése a Supabase `apiary_presence` táblából.
  Future<String?> fetchStaticBleKeyFromSupabase() async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return null;
    try {
      final res = await _httpClient
          .get(
            Uri.parse(
              '$_supabaseUrl/rest/v1/apiary_presence?device_id=eq.STATIC_BLE_KEY&select=owner_label&limit=1',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body);
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
          final String key = (decoded.first['owner_label'] ?? '').toString().trim();
          if (key.length >= 6) return key;
        }
      }
    } catch (e) {
      debugPrint('STATIC_BLE_KEY fetch hiba: $e');
    }
    return null;
  }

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
      saveHivesBoxesLocally(immediate: true);
      _notifyListeners();
    }
    return ingested;
  }

}
