part of '../hive_model.dart';

// ============================================================================
// IRODAI ELŐZMÉNYEK & KAPTÁRNAPLÓ MODELL (FIÓKOK, ZUBEHÖR, KEZELÉS, OSZTÁLYOZÁS)
// ============================================================================

class HistoryLogEntry {
  int? dbId;
  final String localId;
  final String monitorMac;
  final String eventType;
  final String description;
  DateTime createdAt;
  final Map<String, dynamic>? metadata;

  HistoryLogEntry({
    this.dbId,
    required this.localId,
    required this.monitorMac,
    required this.eventType,
    required this.description,
    required this.createdAt,
    this.metadata,
  });

  Map<String, dynamic> toJson() => {
    'id': dbId,
    'local_id': localId,
    'monitor_mac': monitorMac,
    'event_type': eventType,
    'description': description,
    'created_at': createdAt.toUtc().toIso8601String(),
    'metadata': metadata,
  };

  factory HistoryLogEntry.fromJson(Map<String, dynamic> json) {
    final int? parsedId = (json['id'] as num?)?.toInt();
    Map<String, dynamic>? parsedMeta;
    final dynamic rawMeta = json['metadata'];
    if (rawMeta is Map) {
      parsedMeta = Map<String, dynamic>.from(rawMeta);
    } else if (rawMeta is String && rawMeta.trim().startsWith('{')) {
      try {
        final dec = jsonDecode(rawMeta);
        if (dec is Map) parsedMeta = Map<String, dynamic>.from(dec);
      } catch (_) {}
    }
    final DateTime parsedTime =
        DateTime.tryParse(
          (json['created_at'] ?? json['timestamp'] ?? '').toString(),
        )?.toLocal() ??
        DateTime.now();
    final String mac = (json['monitor_mac'] ?? 'SYSTEM').toString();
    final String ev = (json['event_type'] ?? 'esemeny').toString();

    return HistoryLogEntry(
      dbId: parsedId,
      localId:
          (json['local_id'] ??
                  (parsedId != null
                      ? 'DB_$parsedId'
                      : '${mac}_${ev}_${parsedTime.millisecondsSinceEpoch}'))
              .toString(),
      monitorMac: mac,
      eventType: ev,
      description: (json['description'] ?? '').toString(),
      createdAt: parsedTime,
      metadata: parsedMeta,
    );
  }

  /// Automatikus ESP32 / SIM7000G szenzormérés (`public.hive_meters` sor) átalakítása időrendi naplóelemmé
  factory HistoryLogEntry.fromHiveMeterRow(Map<String, dynamic> row) {
    final int? meterId = (row['id'] as num?)?.toInt();
    final String mac = (row['monitor_mac'] ?? row['mac_address'] ?? 'HIVE_01')
        .toString();
    final DateTime ts =
        DateTime.tryParse(
          (row['created_at'] ?? row['measured_at'] ?? row['timestamp'] ?? '')
              .toString(),
        )?.toLocal() ??
        DateTime.now();

    final double? temp =
        (row['inner_temp'] as num?)?.toDouble() ??
        (row['temp'] as num?)?.toDouble();
    final double? hum = (row['humidity'] as num?)?.toDouble();
    final double? noise =
        (row['noise'] as num?)?.toDouble() ?? (row['zcr'] as num?)?.toDouble();
    final double? weight = (row['weight'] as num?)?.toDouble();
    final double? battery = (row['battery_voltage'] as num?)?.toDouble();

    final List<String> parts = [];
    if (temp != null) parts.add('Fészekhő: ${temp.toStringAsFixed(1)} °C');
    if (hum != null) parts.add('Pára: ${hum.toStringAsFixed(0)}%');
    if (weight != null) parts.add('Súly: ${weight.toStringAsFixed(2)} kg');
    if (noise != null) parts.add('Zúgás: ${noise.toStringAsFixed(0)} Hz');
    if (battery != null) parts.add('Akku: ${battery.toStringAsFixed(2)} V');

    return HistoryLogEntry(
      dbId: meterId,
      localId: 'METER_${meterId ?? "${mac}_${ts.millisecondsSinceEpoch}"}',
      monitorMac: mac,
      eventType: 'automata_meres',
      description: parts.isNotEmpty
          ? 'Automata szenzormérés – ${parts.join(" • ")}'
          : 'Automata szenzormérés rögzítve.',
      createdAt: ts,
      metadata: {
        'source': 'hive_meters',
        'inner_temp': ?temp,
        'humidity': ?hum,
        'weight': ?weight,
        'noise': ?noise,
        'battery_voltage': ?battery,
      },
    );
  }

  bool get isAutoTelemetry =>
      eventType == 'automata_meres' || metadata?['source'] == 'hive_meters';

  bool _mentionsAccessoryInText(String text) {
    final norm = _normalizeBoxToken(text);
    return norm.contains('tetoeteto') ||
        norm.contains('eteto') ||
        norm.contains('pollengyujto') ||
        norm.contains('viragporgyujto') ||
        norm.contains('viragpor') ||
        norm.contains('szokteto') ||
        norm.contains('mehszokteto') ||
        norm.contains('anyaracs') ||
        norm.contains('szellozo') ||
        norm.contains('aljdeszka') ||
        norm.contains('kezelolap') ||
        norm.contains('dekli') ||
        (norm.contains('teto') &&
            !norm.contains('szokteto') &&
            !norm.contains('eteto'));
  }

  bool _isFrameBoxTowerEvent() {
    final meta = metadata;
    if (meta != null) {
      final String metaType =
          (meta['body_function'] ?? meta['type'] ?? meta['box_type'] ?? '')
              .toString();
      final String metaName =
          (meta['name'] ?? meta['box_name'] ?? meta['element_label'] ?? '')
              .toString();
      if (metaType.isNotEmpty || metaName.isNotEmpty) {
        return isFrameBoxType(metaType, name: metaName);
      }
    }
    if (_mentionsAccessoryInText(description)) {
      return false;
    }
    return true;
  }

  /// Fő kategória az Irodai History szűrőkhöz:
  /// 'boxes' | 'zubehor' | 'treatments' | 'classification' | 'telemetry' | 'other'
  String get mainCategory {
    if (isAutoTelemetry) return 'telemetry';
    final ev = _normalizeBoxToken(eventType);
    final descNorm = _normalizeBoxToken(description);

    // 1. Kifejezett Zubehör (kellék) események
    if (ev == 'pollengyujto' || ev == 'atkaellenorzes' || ev == 'szoktetes') {
      return 'zubehor';
    }

    // 2. Torony bővítés / csökkentés / átrendezés / felülbírálás -> Fiók vs Zubehör szétválasztása!
    if (ev == 'keret_regisztracio' ||
        ev == 'keret_felujitas' ||
        ev == 'keret_mulepezes' ||
        ev == 'keret_modositas') {
      return 'boxes';
    }

    if (ev == 'torony_bovites' ||
        ev == 'torony_csokkentes' ||
        ev == 'torony_atrendezes' ||
        ev == 'torony_szabvanyositas' ||
        ev == 'nem_megfelelo_elem_felulbiralas' ||
        ev == 'elem_cimke_regisztracio') {
      return _isFrameBoxTowerEvent() ? 'boxes' : 'zubehor';
    }

    // Szöktetés kész -> méztéri fiókok elvétele a toronyból
    if (ev == 'pergetes' &&
        descNorm.contains('szoktetes kesz') &&
        descNorm.contains('fiok')) {
      return 'boxes';
    }

    // 3. Osztályozás, funkció, tenyészbírálat és anyakezelés
    if (ev.contains('statusz') ||
        ev.contains('funkcio') ||
        ev.contains('biralat') ||
        ev == 'visszaeses_erosites_utan' ||
        ev.contains('anya') ||
        ev.contains('lakat') ||
        ev == 'uj_kaptar' ||
        ev == 'kaptar_konfig') {
      return 'classification';
    }

    // 4. Kezelések, felerősítés, etetés, egészségügy, vizsgálatok
    if (ev.contains('kezeles') ||
        ev.contains('atkairt') ||
        ev.contains('oxalsav') ||
        ev.contains('hangyasav') ||
        ev.contains('felerosites') ||
        ev == 'donor_megcsapolas' ||
        ev.contains('etetes') ||
        ev.contains('szirup') ||
        ev.contains('itato') ||
        ev == 'atkaszamlalas' ||
        ev == 'keret_ai_elemzes' ||
        ev == 'hans_protokoll' ||
        ev == 'betegseg_jelentes' ||
        ev.startsWith('feladat_')) {
      return 'treatments';
    }

    return 'other';
  }

  /// Részletes művelet-irány (+ felrakás / - levétel / be-ki kapcsolás / stb.)
  String get actionKind {
    if (isAutoTelemetry) return 'telemetry';
    final ev = _normalizeBoxToken(eventType);
    final descNorm = _normalizeBoxToken(description);

    if (ev == 'torony_bovites' || ev == 'elem_cimke_regisztracio') {
      return 'added';
    }
    if (ev == 'torony_csokkentes' ||
        (ev == 'pergetes' && descNorm.contains('szoktetes kesz'))) {
      return 'removed';
    }
    if (ev == 'torony_atrendezes' || ev == 'torony_szabvanyositas') {
      return 'reordered';
    }
    if (ev == 'pollengyujto' || ev == 'atkaellenorzes') {
      if (descNorm.contains('kikapcsolva') || descNorm.contains('kihuzva')) {
        return 'active_off';
      }
      return 'active_on';
    }
    if (ev == 'szoktetes') return 'active_on';
    if (ev == 'nem_megfelelo_elem_felulbiralas' ||
        ev == 'torony_funkcio_elteres' ||
        ev == 'visszaeses_erosites_utan' ||
        ev == 'hans_protokoll' ||
        ev == 'szirup_veszleallitas' ||
        ev == 'itato_veszleallitas') {
      return 'warning';
    }
    if (ev == 'felerosites' || ev == 'donor_megcsapolas') {
      return 'strengthening';
    }
    if (ev.contains('etetes') || ev.contains('szirup')) {
      return 'feeding';
    }
    if (ev.contains('biralat')) return 'evaluation';
    if (ev.contains('statusz')) return 'status';
    if (ev.contains('funkcio')) return 'function';
    if (ev.contains('anya') || ev.contains('lakat')) return 'queen';
    if (mainCategory == 'treatments') return 'treatment';
    if (ev == 'pergetes' || ev == 'hordo_merlegeles' || ev == 'kiszereles') {
      return 'harvest';
    }
    return 'system';
  }

  bool get isAddedAction => actionKind == 'added' || actionKind == 'active_on';
  bool get isRemovedAction =>
      actionKind == 'removed' || actionKind == 'active_off';

  String get actionBadgeLabel {
    final cat = mainCategory;
    switch (actionKind) {
      case 'added':
        return cat == 'boxes' ? '+ FIÓK FELRAKVA' : '+ ZUBEHÖR FELRAKVA';
      case 'removed':
        return cat == 'boxes' ? '− FIÓK LEVÉVE' : '− ZUBEHÖR LEVÉVE';
      case 'reordered':
        return 'TORONY ÁTRENDEZÉS';
      case 'active_on':
        return 'ZUBEHÖR AKTÍV';
      case 'active_off':
        return 'ZUBEHÖR KIKAPCS.';
      case 'warning':
        return 'FIGYELMEZTETÉS';
      case 'strengthening':
        return 'NÉPESSÉG ERŐSÍTÉS';
      case 'feeding':
        return 'ETETÉS / SZIRUP';
      case 'treatment':
        return 'KEZELÉS / VIZSGÁLAT';
      case 'evaluation':
        return 'TENYÉSZBÍRÁLAT';
      case 'status':
        return 'STÁTUSZ OSZTÁLYOZÁS';
      case 'function':
        return 'CSALÁDFUNKCIÓ';
      case 'queen':
        return 'MÉHANYA / LAKAT';
      case 'telemetry':
        return 'AUTOMATA MÉRÉS';
      case 'harvest':
        return 'PERGETÉS / MÉZ';
      default:
        return eventType.toUpperCase();
    }
  }
}

// ============================================================================
// IDŐJÁRÁS-ÁLLOMÁS IDŐSOROS MÉRÉSI PONT (ÓRÁNKÉNTI / NAPI / HETI HISTORY-HOZ)
// ============================================================================

class WeatherLogPoint {
  final int? dbId;
  final String stationId;
  final DateTime timestamp;
  final double tempC;
  final double humidityPct;
  final double pressureHpa;
  final double windSpeedMs;
  final String windDirection;
  final double rainMm;
  final double uvIndex;
  final double lightLux;
  final double batteryVoltage;
  final bool isSimulated;

  const WeatherLogPoint({
    this.dbId,
    this.stationId = 'WEATHER_01',
    required this.timestamp,
    required this.tempC,
    required this.humidityPct,
    required this.pressureHpa,
    required this.windSpeedMs,
    required this.windDirection,
    this.rainMm = 0.0,
    this.uvIndex = 0.0,
    this.lightLux = 0.0,
    this.batteryVoltage = 4.10,
    this.isSimulated = false,
  });

  static String compassLabelFromDeg(double deg) {
    final d = ((deg % 360) + 360) % 360;
    if (d >= 337.5 || d < 22.5) return 'É';
    if (d < 67.5) return 'ÉK';
    if (d < 112.5) return 'K';
    if (d < 157.5) return 'DK';
    if (d < 202.5) return 'D';
    if (d < 247.5) return 'DNy';
    if (d < 292.5) return 'Ny';
    return 'ÉNy';
  }

  /// Méhek röpködésére / hordásra alkalmas óra-e:
  /// Nappali fény, legalább 12 °C, csapadékmentes (< 0.2 mm), mérsékelt szél (< 7.5 m/s)
  bool get isGoodBeeFlightHour {
    final bool isDaylight =
        lightLux >= 1500 || (timestamp.hour >= 7 && timestamp.hour <= 19);
    return isDaylight && tempC >= 12.0 && rainMm < 0.2 && windSpeedMs < 7.5;
  }

  Map<String, dynamic> toJson() => {
    'id': dbId,
    'station_id': stationId,
    'created_at': timestamp.toUtc().toIso8601String(),
    'temp_c': tempC,
    'humidity_pct': humidityPct,
    'pressure_hpa': pressureHpa,
    'wind_speed_ms': windSpeedMs,
    'wind_direction': windDirection,
    'rain_mm': rainMm,
    'uv_index': uvIndex,
    'light_lux': lightLux,
    'battery_voltage': batteryVoltage,
  };

  factory WeatherLogPoint.fromJson(Map<String, dynamic> json) {
    final double? dirDeg = (json['wind_direction_deg'] as num?)?.toDouble();
    final String dirText =
        (json['wind_direction'] != null &&
            json['wind_direction'].toString().trim().isNotEmpty)
        ? json['wind_direction'].toString().trim()
        : (dirDeg != null ? compassLabelFromDeg(dirDeg) : 'ÉNy');

    return WeatherLogPoint(
      dbId: (json['id'] as num?)?.toInt(),
      stationId: (json['station_id'] ?? 'WEATHER_01').toString(),
      timestamp:
          DateTime.tryParse(
            (json['created_at'] ?? json['timestamp'] ?? '').toString(),
          )?.toLocal() ??
          DateTime.now(),
      tempC:
          (json['temp_c'] as num?)?.toDouble() ??
          (json['temp'] as num?)?.toDouble() ??
          20.0,
      humidityPct:
          (json['humidity_pct'] as num?)?.toDouble() ??
          (json['humidity'] as num?)?.toDouble() ??
          55.0,
      pressureHpa:
          (json['pressure_hpa'] as num?)?.toDouble() ??
          (json['pressure'] as num?)?.toDouble() ??
          1013.0,
      windSpeedMs:
          (json['wind_speed_ms'] as num?)?.toDouble() ??
          (json['wind_speed'] as num?)?.toDouble() ??
          2.5,
      windDirection: dirText,
      rainMm:
          (json['rain_mm'] as num?)?.toDouble() ??
          (json['rain_amount'] as num?)?.toDouble() ??
          0.0,
      uvIndex: (json['uv_index'] as num?)?.toDouble() ?? 0.0,
      lightLux: (json['light_lux'] as num?)?.toDouble() ?? 0.0,
      batteryVoltage: (json['battery_voltage'] as num?)?.toDouble() ?? 4.10,
      isSimulated: false,
    );
  }
}

