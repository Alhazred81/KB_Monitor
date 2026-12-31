// Part of the hive domain library (`hive_model.dart`).
// Defines audit/telemetry log models (`HistoryLogEntry`) used by the office
// history timeline and weather station time-series records (`WeatherLogPoint`)
// used to evaluate suitable bee flight hours.

part of '../hive_model.dart';

// ============================================================================
// OFFICE HISTORY & APIARY LOG MODEL (BOXES, ACCESSORIES, TREATMENTS, GRADING)
// ============================================================================

/// Represents a single chronological audit or sensor-telemetry entry in a
/// hive's history log, supporting categorization for UI filters.
class HistoryLogEntry {
  /// Database primary key when persisted to Supabase, or `null` for unsynced local entries.
  int? dbId;

  /// Deterministic local identifier used for deduplication before cloud sync.
  final String localId;

  /// MAC address or identifier of the hive/device associated with this event.
  final String monitorMac;

  /// Machine-readable event type slug (e.g., `'torony_bovites'`, `'automata_meres'`).
  final String eventType;

  /// Human-readable event description shown in the history timeline.
  final String description;

  /// Local timestamp when the event occurred or was recorded.
  DateTime createdAt;

  /// Optional structured payload (sensor metrics, element metadata, box types).
  final Map<String, dynamic>? metadata;

  /// Creates a [HistoryLogEntry] record.
  HistoryLogEntry({
    this.dbId,
    required this.localId,
    required this.monitorMac,
    required this.eventType,
    required this.description,
    required this.createdAt,
    this.metadata,
  });

  /// Serializes this log entry to a JSON/Supabase-compatible map (UTC timestamp).
  Map<String, dynamic> toJson() => {
    'id': dbId,
    'local_id': localId,
    'monitor_mac': monitorMac,
    'event_type': eventType,
    'description': description,
    'created_at': createdAt.toUtc().toIso8601String(),
    'metadata': metadata,
  };

  /// Deserializes a [HistoryLogEntry] from JSON, handling both Map and JSON-encoded
  /// string `metadata` fields and generating a fallback `localId` if missing.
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

  /// Converts an automatic ESP32 / SIM7000G telemetry row (`public.hive_meters`)
  /// into a formatted chronological [HistoryLogEntry].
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

    // Build a concise human-readable telemetry summary from available sensor fields.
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

  /// Whether this entry originates from automated sensor telemetry (`hive_meters`).
  bool get isAutoTelemetry =>
      eventType == 'automata_meres' || metadata?['source'] == 'hive_meters';

  // Checks free-form description text for accessory keywords while guarding against
  // the substring overlap between "tető" (roof) and "szöktető" (escapement) / "etető" (feeder).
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

  // Distinguishes structural frame-box tower events from accessory (Zubehör) events.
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

  /// Primary category used by the Office History filter chips:
  /// `'boxes' | 'zubehor' | 'treatments' | 'classification' | 'telemetry' | 'other'`.
  String get mainCategory {
    if (isAutoTelemetry) return 'telemetry';
    final ev = _normalizeBoxToken(eventType);
    final descNorm = _normalizeBoxToken(description);

    // 1. Explicit accessory (Zubehör) lifecycle events
    if (ev == 'pollengyujto' || ev == 'atkaellenorzes' || ev == 'szoktetes') {
      return 'zubehor';
    }

    // 2. Frame operations and tower expansions/removals/reordering -> split Boxes vs. Zubehör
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

    // Completed bee escape implies removing honey-super boxes from the tower
    if (ev == 'pergetes' &&
        descNorm.contains('szoktetes kesz') &&
        descNorm.contains('fiok')) {
      return 'boxes';
    }

    // 3. Colony grading, role assignment, breeding evaluation, and queen management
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

    // 4. Treatments, colony strengthening, feeding, health reports, and inspections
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

  /// Fine-grained action classification (added, removed, active_on/off, warning, etc.)
  /// used for badge styling and directional filtering.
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

  /// Whether this entry represents adding or activating a tower element.
  bool get isAddedAction => actionKind == 'added' || actionKind == 'active_on';

  /// Whether this entry represents removing or deactivating a tower element.
  bool get isRemovedAction =>
      actionKind == 'removed' || actionKind == 'active_off';

  /// Localized uppercase badge label displayed next to this log entry in the UI.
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
// WEATHER STATION TIME-SERIES SAMPLE (HOURLY / DAILY / WEEKLY HISTORY)
// ============================================================================

/// Represents a single weather station measurement sample used for hourly,
/// daily, and weekly environmental charts and bee-flight suitability checks.
class WeatherLogPoint {
  /// Optional database record ID.
  final int? dbId;

  /// Identifier of the reporting weather station (defaults to `'WEATHER_01'`).
  final String stationId;

  /// Local timestamp of the sample.
  final DateTime timestamp;

  /// Ambient air temperature in °C.
  final double tempC;

  /// Relative ambient humidity percentage (`0–100`).
  final double humidityPct;

  /// Barometric pressure in hPa.
  final double pressureHpa;

  /// Wind speed in meters per second.
  final double windSpeedMs;

  /// Localized compass wind direction label (e.g., `'ÉNy'`).
  final String windDirection;

  /// Accumulated precipitation in millimeters.
  final double rainMm;

  /// Solar UV index.
  final double uvIndex;

  /// Ambient illuminance in Lux.
  final double lightLux;

  /// Station battery voltage in Volts.
  final double batteryVoltage;

  /// Whether this point was locally synthesized rather than fetched from telemetry.
  final bool isSimulated;

  /// Creates an immutable [WeatherLogPoint] sample.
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

  /// Converts a wind azimuth angle in degrees (`0–360`) into a Hungarian 8-point compass label.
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

  /// Whether weather conditions during this hour allow bee flight and foraging:
  /// daylight (`>= 1500` lux or `07:00–19:00`), ambient temperature `>= 12 °C`,
  /// dry (`< 0.2 mm` rain), and moderate wind (`< 7.5 m/s`).
  bool get isGoodBeeFlightHour {
    final bool isDaylight =
        lightLux >= 1500 || (timestamp.hour >= 7 && timestamp.hour <= 19);
    return isDaylight && tempC >= 12.0 && rainMm < 0.2 && windSpeedMs < 7.5;
  }

  /// Serializes this weather measurement to a Supabase-compatible JSON map (UTC timestamp).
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

  /// Deserializes a [WeatherLogPoint] from JSON, deriving compass direction from
  /// `wind_direction_deg` when a text direction is absent.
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

