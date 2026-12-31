// Part of the hive domain library (`hive_model.dart`).
// Defines hive tower structural elements (`BoxElement`), canonical tower sorting
// and height-equivalent rules, NOAA astronomical sunrise / escapement due-date
// calculation, AI frame/varroa analysis records, scheduled task urgency scoring,
// and hive disease display labels.

part of '../hive_model.dart';

/// Represents a single physical element in a hive tower (brood box, honey super,
/// roof, bottom board, feeder, pollen trap, queen excluder, escapement, etc.).
class BoxElement {
  /// Database record ID when synced with Supabase, or `null` locally.
  int? dbId;

  /// Human-readable display name of the element.
  String name;

  /// Primary QR code identifier printed on the element.
  String code;

  /// Optional secondary NFC tag UID attached to the element.
  String? secondaryCode;

  /// Element type code (`'brood_box'`, `'honey'`, `'feeder'`, `'escapement'`,
  /// `'vent'`, `'pollen_trap'`, `'bottom'`, `'roof'`, etc.).
  String type;

  /// Physical box standard (`'hunor'`, `'nb_rakodo'`, `'nb_fekvo'`, `'fel_nb'`,
  /// `'lang_deep'`, `'lang_med'`, `'lang_shal'`, `'dadant'`, `'fel_dadant'`).
  String size;

  /// Diagnostic status color code (`'green'`, `'yellow'`, `'red'`, `'flashing_red'`).
  String status;

  /// Active toggle for stateful accessories (e.g., bottom board inserted/removed,
  /// pollen trap engaged/disengaged, escapement or cleaning super active).
  bool isActive;

  /// Local timestamp when [isActive] or [status] last changed (used for 3-day varroa
  /// board timers and next-morning escapement/cleaning due dates).
  DateTime? statusUpdatedAt;

  /// Zero-based vertical position index from bottom (`0`) to top in the hive tower.
  int? positionIndex;

  /// UTC timestamp of the latest update for Last-Write-Wins synchronization.
  DateTime updatedAt;

  // Hot-reload-safe backing field for strict American foulbrood / Hans-protocol quarantine lock.
  bool? _isQuarantined;

  /// Whether this element is locked under foulbrood / Hans-protocol quarantine.
  bool get isQuarantined => _isQuarantined ?? false;
  set isQuarantined(bool val) => _isQuarantined = val;

  /// Creates a [BoxElement] instance, defaulting [updatedAt] to current UTC time.
  BoxElement({
    this.dbId,
    required this.name,
    required this.code,
    this.secondaryCode,
    required this.type,
    this.size = 'dadant',
    this.status = 'green',
    this.isActive = false,
    bool this._isQuarantined = false,
    this.statusUpdatedAt,
    this.positionIndex,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc();

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! BoxElement) return false;
    if (dbId != null && other.dbId != null) return dbId == other.dbId;
    return code == other.code && type == other.type;
  }

  @override
  int get hashCode =>
      dbId != null ? dbId.hashCode : (code.hashCode ^ type.hashCode);

  /// Returns `true` when an active varroa monitoring bottom board has been
  /// inserted for at least 3 days and is due for mite-drop counting.
  bool get isVarroaCheckDue {
    if (type != 'bottom' || !isActive || statusUpdatedAt == null) {
      return false;
    }
    return DateTime.now().difference(statusUpdatedAt!).inDays >= 3;
  }

  /// Whether this element is a frame-holding box (as opposed to an accessory).
  bool get isFrameBox => isFrameBoxType(type, name: name);

  /// Height of this element expressed in "full box" equivalents:
  /// - Accessories (bottom board, roof, feeder, escapement, queen excluder, pollen trap, vent): `0.0`
  /// - Half boxes (1/2 Dadant, 1/2 NB, 1/2 Langstroth): `0.5`
  /// - Full boxes (Dadant, NB, Hunor, Langstroth): `1.0`
  double get fullBoxEquivalent =>
      boxFullEquivalentFor(type: type, size: size, name: name);

  /// Serializes this box element to JSON (UTC `updated_at` timestamp).
  Map<String, dynamic> toJson() => {
    'dbId': dbId,
    'name': name,
    'code': code,
    'secondaryCode': secondaryCode,
    'type': type,
    'size': size,
    'status': status,
    'isActive': isActive,
    'isQuarantined': isQuarantined,
    'statusUpdatedAt': statusUpdatedAt?.toIso8601String(),
    'positionIndex': positionIndex,
    'updated_at': updatedAt.toIso8601String(),
  };

  /// Deserializes a [BoxElement] from JSON, inferring quarantine status from
  /// `'quarantine'` or `'flashing_red'` status when `isQuarantined` is omitted.
  factory BoxElement.fromJson(Map<String, dynamic> json) => BoxElement(
    dbId: (json['dbId'] as num?)?.toInt(),
    name: json['name'] as String? ?? 'Kaptárelem',
    code: json['code'] as String? ?? '',
    secondaryCode: json['secondaryCode'] as String?,
    type: json['type'] as String? ?? 'honey',
    size: json['size'] as String? ?? 'dadant',
    status: json['status'] as String? ?? 'green',
    isActive: json['isActive'] as bool? ?? false,
    isQuarantined:
        json['isQuarantined'] as bool? ??
        (json['status'] == 'quarantine' || json['status'] == 'flashing_red'),
    statusUpdatedAt: json['statusUpdatedAt'] != null
        ? DateTime.tryParse(json['statusUpdatedAt'] as String)?.toLocal()
        : null,
    positionIndex: (json['positionIndex'] as num?)?.toInt(),
    updatedAt: json['updated_at'] != null
        ? DateTime.tryParse(json['updated_at'] as String)
        : null,
  );
}

/// Returns the default bottom-to-top stacking rank for [b] in a hive tower
/// (`0` = bottom board, `70` = roof), used when no explicit `positionIndex` is set.
int getBoxRank(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();

  // Stacking order in the hive tower from bottom to top (0 = bottom board, 70 = roof).
  if (t == 'bottom' || n.contains('alj')) return 0;
  if (t == 'pollen_trap' || n.contains('pollen') || n.contains('virágpor'))
    return 10;
  if (t == 'brood_box' ||
      t == 'nest' ||
      n.contains('fészek') ||
      n.contains('feszek'))
    return 20;
  if (t == 'comb_builder' || n.contains('lépépít') || n.contains('lepepit'))
    return 22;
  if (t == 'queen_excluder' || n.contains('anyarács') || n.contains('anyaracs'))
    return 24;
  if (t == 'escapement' || n.contains('szöktet') || n.contains('szoktet'))
    return 25; // Default position: above brood box / below honey super
  if (t == 'honey' || n.contains('méz') || n.contains('mez')) return 30;
  if (t == 'wet_cleaning' ||
      t == 'cleaning_super' ||
      n.contains('kinyalat') ||
      n.contains('kitakarít') ||
      n.contains('kitakarit'))
    return 32; // Placed above queen excluder for overnight comb cleaning
  if (t == 'demaree' ||
      n.contains('szaporít') ||
      n.contains('szaporit') ||
      n.contains('demaree'))
    return 35;
  if (t == 'vent' || n.contains('szellőz') || n.contains('szelloz')) return 50;
  if (t == 'propolis_grid' ||
      t == 'propolis' ||
      t == '14' ||
      t.contains('propolisz') ||
      n.contains('propolisz'))
    return 52; // Sits atop the upper frames, beneath feeder / roof
  if (t == 'feeder' ||
      t == 'roof_feeder' ||
      n.contains('etető') ||
      n.contains('eteto'))
    return 60; // Directly underneath the roof
  if (t == 'roof' ||
      ((n.contains('tető') || n.contains('teto')) &&
          !n.contains('szöktet') &&
          !n.contains('szoktet') &&
          !n.contains('etet')) ||
      n.contains('fedő') ||
      n.contains('dekli'))
    return 70; // Topmost element
  return 35;
}

/// Returns `true` if [b] represents the hive's bottom board.
bool isBottomBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'bottom' || t == '15' || n.contains('alj');
}

// Strips Hungarian diacritics and lowercases tokens for accent-insensitive matching.
String _normalizeBoxToken(String input) {
  return input
      .trim()
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ö', 'o')
      .replaceAll('ő', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u')
      .replaceAll('ű', 'u');
}

/// Returns `true` if [type] (or fallback [name]) denotes a frame-holding box
/// rather than a non-frame accessory (roof, bottom board, feeder, excluder, etc.).
bool isFrameBoxType(String type, {String name = ''}) {
  final t = _normalizeBoxToken(type);
  final n = _normalizeBoxToken(name);

  // 1. Exclude all accessories / attachments (0.0 box-height equivalent).
  if (t == 'bottom' ||
      t == '15' ||
      t.contains('alj') ||
      n.contains('alj') ||
      t == 'pollen_trap' ||
      t == '11' ||
      t.contains('pollen') ||
      t.contains('viragpor') ||
      n.contains('pollen') ||
      n.contains('viragpor') ||
      t == 'feeder' ||
      t == 'roof_feeder' ||
      t == 'tetoeteto' ||
      t == '10' ||
      t.contains('etet') ||
      n.contains('etet') ||
      t == 'escapement' ||
      t == '13' ||
      t.contains('szoktet') ||
      n.contains('szoktet') ||
      t == 'queen_excluder' ||
      t.contains('anyaracs') ||
      t.contains('excluder') ||
      n.contains('anyaracs') ||
      n.contains('excluder') ||
      t == 'vent' ||
      t == '12' ||
      t.contains('szelloz') ||
      n.contains('szelloz') ||
      t == 'propolis_grid' ||
      t == 'propolis' ||
      t == '14' ||
      t.contains('propolisz') ||
      n.contains('propolisz') ||
      t == 'treatment_strip' ||
      t.contains('strip') ||
      t.contains('kezel') ||
      n.contains('kezel') ||
      t == 'roof' ||
      t == 'dekli' ||
      t == 'fedo' ||
      n == 'teto' ||
      n.contains('dekli') ||
      n.contains('fedo') ||
      (t.contains('teto') && !t.contains('szoktet') && !t.contains('etet')) ||
      (n.contains('teto') && !n.contains('szoktet') && !n.contains('etet'))) {
    return false;
  }

  // 2. Genuine frame boxes (their exact role is later resolved via queen excluder and Demaree state).
  if (t == 'box' ||
      t == 'half_box' ||
      t == 'fiok' ||
      t == 'felfiok' ||
      t == 'brood_box' ||
      t == 'broodbox' ||
      t == 'nest' ||
      t == '8' ||
      t.contains('feszek') ||
      t == 'comb_builder' ||
      t.contains('lepepit') ||
      t == 'demaree' ||
      t.contains('szaporit') ||
      t == 'wet_cleaning' ||
      t == 'cleaning_super' ||
      t == 'honey' ||
      t == '9' ||
      t.contains('mez') ||
      t.contains('fiok')) {
    return true;
  }
  return n.contains('fiok') ||
      n.contains('feszek') ||
      n.contains('lepepit') ||
      n.contains('szaporit') ||
      n.contains('demaree') ||
      n.contains('kinyalat') ||
      n.contains('kitakarit') ||
      n.contains('mez');
}

/// Returns `true` if [b] is a queen excluder accessory.
bool isQueenExcluderBox(BoxElement b) {
  final t = _normalizeBoxToken(b.type);
  final n = _normalizeBoxToken(b.name);
  return t == 'queen_excluder' ||
      t.contains('anyaracs') ||
      t.contains('excluder') ||
      n.contains('anyaracs') ||
      n.contains('excluder');
}

// Matches standalone or prefixed Hungarian "fél" (half) tokens such as "fel_dadant" or "felfiok".
final RegExp _halfFelTokenRegex = RegExp(
  r'(^|[^a-z])fel($|[^a-z]|dadant|nb|lang|mez|fiok)',
);

// Checks whether a raw size, name, or type token indicates a half-height box.
bool _matchesHalfIndicator(String raw) {
  if (raw.isEmpty) return false;
  final norm = _normalizeBoxToken(raw);
  if (norm.contains('1/2') ||
      norm.contains('½') ||
      norm.contains('1_2') ||
      norm.contains('0.5') ||
      norm.contains('0,5') ||
      norm.contains('half') ||
      norm.contains('lang_shal') ||
      norm.contains('shallow') ||
      norm.contains('alacsony')) {
    return true;
  }
  return _halfFelTokenRegex.hasMatch(norm);
}

/// Returns `true` if the box [size], [name], or [type] denotes a half-height box (0.5 equivalent).
bool isHalfBoxSize(String size, {String name = '', String type = ''}) {
  return _matchesHalfIndicator(size) ||
      _matchesHalfIndicator(name) ||
      _matchesHalfIndicator(type);
}

/// Computes the full-box height equivalent (`0.0`, `0.5`, or `1.0`) for an element
/// from its [type], [size], and optional [name].
double boxFullEquivalentFor({
  required String type,
  required String size,
  String name = '',
}) {
  if (!isFrameBoxType(type, name: name)) return 0.0;
  return isHalfBoxSize(size, name: name, type: type) ? 0.5 : 1.0;
}

/// Returns `true` if [b] is a hive roof/cover, guarding against false matches on
/// "szöktető" (escapement) and "etető" (feeder) which contain the substring "tető".
bool isRoofBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  if (t == 'feeder' || t == 'roof_feeder' || t == '10' || n.contains('etet')) {
    return false;
  }
  // Strict guard: "szöktető" contains the substring "tető" but is an escapement board, not a roof.
  if (t == 'escapement' ||
      t == '13' ||
      n.contains('szöktet') ||
      n.contains('szoktet')) {
    return false;
  }
  return t == 'roof' ||
      n == 'tető' ||
      n == 'teto' ||
      n.contains('fedő') ||
      n.contains('dekli') ||
      ((n.contains('tető') || n.contains('teto')) &&
          !n.contains('szöktet') &&
          !n.contains('szoktet') &&
          !n.contains('etet'));
}

/// Returns `true` if [b] is a bottom-mounted pollen trap.
bool isPollenBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'pollen_trap' ||
      t == '11' ||
      n.contains('pollen') ||
      n.contains('virágpor');
}

/// Returns `true` if [b] is a roof feeder.
bool isFeederBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'feeder' || t == 'roof_feeder' || t == '10' || n.contains('etet');
}

/// Returns `true` if [b] is a bee escapement board.
bool isEscapementBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'escapement' ||
      t == '13' ||
      n.contains('szöktet') ||
      n.contains('szoktet');
}

/// Returns `true` if [b] is a top propolis collection grid.
bool isPropolisGridBox(BoxElement b) {
  final t = _normalizeBoxToken(b.type);
  final n = _normalizeBoxToken(b.name);
  return t == 'propolis_grid' ||
      t == 'propolis' ||
      t == '14' ||
      t.contains('propolisz') ||
      n.contains('propolisz');
}

/// Formats [dt] in local `HH:mm` 24-hour format.
String formatTimeHm(DateTime dt) {
  final l = dt.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

/// Computes the local astronomical sunrise time for [localDate] using the NOAA
/// solar equation.
///
/// If coordinates are missing/invalid or indicate an emulator timezone mismatch
/// (e.g., California `-122°` with a European system timezone), falls back to
/// central Hungary (`47.1625°N, 19.5033°E`) or the device timezone's central meridian.
DateTime computeSunriseForLocalDate(
  DateTime localDate, {
  double? latitude,
  double? longitude,
}) {
  final DateTime targetMiddayLocal = DateTime(
    localDate.year,
    localDate.month,
    localDate.day,
    12,
  );
  final double tzOffsetHours =
      targetMiddayLocal.timeZoneOffset.inMinutes / 60.0;
  final double expectedCentralMeridian = tzOffsetHours * 15.0;

  // Validate coordinates and guard against emulator GPS / timezone mismatches.
  double lat = latitude ?? 47.1625;
  double lng = longitude ?? 19.5033;
  final bool invalidCoords =
      (lat.abs() < 0.01 && lng.abs() < 0.01) || lat.abs() > 85.0;
  final bool emulatorTimezoneMismatch =
      (lng - expectedCentralMeridian).abs() > 45.0;
  if (invalidCoords || emulatorTimezoneMismatch) {
    lat = 47.1625;
    lng = (tzOffsetHours >= 0.5 && tzOffsetHours <= 2.5)
        ? 19.5033
        : expectedCentralMeridian;
  }

  // NOAA fractional year (gamma), equation of time (min), and solar declination (rad).
  final int dayOfYear =
      targetMiddayLocal
          .difference(DateTime(targetMiddayLocal.year, 1, 1))
          .inDays +
      1;
  final double gamma = (2.0 * math.pi / 365.0) * (dayOfYear - 1);

  final double eqTimeMin =
      229.18 *
      (0.000075 +
          0.001868 * math.cos(gamma) -
          0.032077 * math.sin(gamma) -
          0.014615 * math.cos(2.0 * gamma) -
          0.040849 * math.sin(2.0 * gamma));
  final double declRad =
      0.006918 -
      0.399912 * math.cos(gamma) +
      0.070257 * math.sin(gamma) -
      0.006758 * math.cos(2.0 * gamma) +
      0.000907 * math.sin(2.0 * gamma) -
      0.002697 * math.cos(3.0 * gamma) +
      0.00148 * math.sin(3.0 * gamma);

  // Hour angle at official sunrise/sunset zenith (90.833° including refraction).
  final double latRad = lat * (math.pi / 180.0);
  const double zenithRad = 90.833 * (math.pi / 180.0);
  final double cosHaRaw =
      (math.cos(zenithRad) / (math.cos(latRad) * math.cos(declRad))) -
      (math.tan(latRad) * math.tan(declRad));
  final double cosHa = cosHaRaw.clamp(-1.0, 1.0);
  final double haDeg = math.acos(cosHa) * (180.0 / math.pi);

  final double sunriseUtcMinutes = 720.0 - 4.0 * (lng + haDeg) - eqTimeMin;
  final DateTime utcMidnight = DateTime.utc(
    targetMiddayLocal.year,
    targetMiddayLocal.month,
    targetMiddayLocal.day,
  );
  return utcMidnight
      .add(Duration(seconds: (sunriseUtcMinutes * 60.0).round()))
      .toLocal();
}

/// Computes the due time for removing a bee escapement or overnight cleaning
/// super: **next morning's local sunrise + 1 hour** after [placedAt].
DateTime computeNextMorningEscapementDueDate(
  DateTime placedAt, {
  double? latitude,
  double? longitude,
}) {
  final DateTime placedLocal = placedAt.toLocal();
  final DateTime nextMorning = DateTime(
    placedLocal.year,
    placedLocal.month,
    placedLocal.day + 1,
  );
  final DateTime sunrise = computeSunriseForLocalDate(
    nextMorning,
    latitude: latitude,
    longitude: longitude,
  );
  return sunrise.add(const Duration(hours: 1));
}

/// Returns `true` if [b] is a wet/extracted super placed temporarily for overnight cleaning.
bool isCleaningSuperBox(BoxElement b) {
  final t = _normalizeBoxToken(b.type);
  final n = _normalizeBoxToken(b.name);
  return t == 'wet_cleaning' ||
      t == 'cleaning_super' ||
      n.contains('kinyalat') ||
      n.contains('kitakarit');
}

/// Returns `true` if an active cleaning super [box] on [hive] has passed its
/// next-morning sunrise + 1h removal window (measured at [now]).
bool isHiveCleaningSuperOverdue(
  HiveData hive,
  BoxElement box, {
  DateTime? now,
}) {
  if (!isCleaningSuperBox(box) || !box.isActive || box.statusUpdatedAt == null) {
    return false;
  }
  final DateTime ref = now ?? DateTime.now();
  final DateTime due = computeNextMorningEscapementDueDate(
    box.statusUpdatedAt!,
    latitude: hive.location.latitude,
    longitude: hive.location.longitude,
  );
  return !ref.isBefore(due);
}

/// Returns `true` if an active bee escapement [box] on [hive] has passed its
/// next-morning sunrise + 1h bee-clear due time (measured at [now]).
bool isHiveEscapementOverdue(
  HiveData hive,
  BoxElement box, {
  DateTime? now,
}) {
  if (!isEscapementBox(box) || !box.isActive || box.statusUpdatedAt == null) {
    return false;
  }
  final DateTime ref = now ?? DateTime.now();
  final DateTime due = computeNextMorningEscapementDueDate(
    box.statusUpdatedAt!,
    latitude: hive.location.latitude,
    longitude: hive.location.longitude,
  );
  return !ref.isBefore(due);
}

/// Returns `true` if [title] refers to an oxalic acid sublimation task
/// (excluding dribbling/trickling and strip carrier tasks, which have different box rules).
bool isOxalicSublimationTaskTitle(String title) {
  final t = title.toLowerCase();
  if (t.contains('csurgat') || t.contains('hordoz')) return false;
  return t.contains('szublimál') ||
      t.contains('szublimal') ||
      t.contains('oxálsavas egyszeri') ||
      t.contains('oxalsavas egyszeri');
}

/// Normalizes and sorts [boxes] in place from bottom (`0`) to top, enforcing
/// apicultural tower invariants and updating every element's `positionIndex`:
/// 1. At most one bottom board, roof, pollen trap, roof feeder, and propolis grid.
/// 2. Pollen trap sits directly above the bottom board.
/// 3. Propolis grid sits directly above the upper frames.
/// 4. Roof feeder sits directly underneath the roof.
/// 5. Middle boxes preserve explicit `positionIndex` when present, or sort by [getBoxRank].
void sortHiveBoxes(List<BoxElement> boxes) {
  // Enforce singleton constraints for bottom, roof, pollen trap, feeder, and propolis grid.
  bool seenRoof = false;
  bool seenBottom = false;
  bool seenPollen = false;
  bool seenFeeder = false;
  bool seenPropolisGrid = false;

  boxes.removeWhere((b) {
    if (isRoofBox(b)) {
      if (seenRoof) return true;
      seenRoof = true;
      return false;
    }
    if (isBottomBox(b)) {
      if (seenBottom) return true;
      seenBottom = true;
      return false;
    }
    if (isPollenBox(b)) {
      if (seenPollen) return true;
      seenPollen = true;
      return false;
    }
    if (isFeederBox(b)) {
      if (seenFeeder) return true;
      seenFeeder = true;
      return false;
    }
    if (isPropolisGridBox(b)) {
      if (seenPropolisGrid) return true;
      seenPropolisGrid = true;
      return false;
    }
    return false;
  });

  BoxElement? bottom;
  BoxElement? pollen;
  BoxElement? propolisGrid;
  BoxElement? feeder;
  BoxElement? roof;
  final List<BoxElement> middleBoxes = [];

  for (var b in boxes) {
    if (isBottomBox(b)) {
      bottom = b;
    } else if (isRoofBox(b)) {
      roof = b;
    } else if (isPollenBox(b)) {
      pollen = b;
    } else if (isPropolisGridBox(b)) {
      propolisGrid = b;
    } else if (isFeederBox(b)) {
      feeder = b;
    } else {
      middleBoxes.add(b);
    }
  }

  // Sort middle boxes (brood, honey supers, escapement, vents, etc.):
  // fall back to default type rank if no explicit positionIndex exists yet;
  // otherwise preserve the user's explicit tower order (e.g., escapement inserted under a super).
  final hasExplicitPositions = middleBoxes.any((b) => b.positionIndex != null);
  if (!hasExplicitPositions) {
    middleBoxes.sort((a, b) => getBoxRank(a).compareTo(getBoxRank(b)));
  } else {
    middleBoxes.sort((a, b) {
      final posA = a.positionIndex ?? 999;
      final posB = b.positionIndex ?? 999;
      return posA.compareTo(posB);
    });
  }

  boxes.clear();

  // 1. Bottom board at index 0
  if (bottom != null) boxes.add(bottom);

  // 2. Pollen trap directly above the bottom board
  if (pollen != null) boxes.add(pollen);

  // 3. Brood, honey, and auxiliary middle boxes
  boxes.addAll(middleBoxes);

  // 3b. Propolis grid directly above the upper frames
  if (propolisGrid != null) boxes.add(propolisGrid);

  // 4. Roof feeder directly below the roof
  if (feeder != null) boxes.add(feeder);

  // 5. Roof / cover as the topmost element
  if (roof != null) boxes.add(roof);

  // Re-index every element sequentially from 0 to N-1.
  for (int i = 0; i < boxes.length; i++) {
    boxes[i].positionIndex = i;
  }
}

/// Stores the result of an on-device or cloud AI frame photo inspection.
class FrameAnalysisRecord {
  /// Unique record identifier.
  final String id;

  /// Identifier of the inspected hive.
  final String hiveId;

  /// Local filesystem path to the captured frame photo.
  final String localImagePath;

  /// Timestamp when the photo was captured.
  final DateTime capturedAt;

  /// Qualitative population density estimate.
  final String populationEstimate;

  /// Percentage of comb surface covered by capped worker brood (`0–100`).
  final int cappedBroodPct;

  /// Percentage of comb surface covered by open brood/larvae (`0–100`).
  final int openBroodPct;

  /// Percentage of comb surface covered by honey stores (`0–100`).
  final int honeyPct;

  /// Percentage of comb surface covered by pollen/bee bread (`0–100`).
  final int pollenPct;

  /// Percentage of comb surface covered by drone brood (`0–100`).
  final int droneBroodPct;

  /// Whether the queen bee was detected in the frame photo.
  final bool queenDetected;

  /// Expected queen marking color label for the vintage year.
  final String queenColor;

  /// Estimated number of adult worker bees visible on the frame side.
  final int estimatedBeesCount;

  /// Number of queen cups/cells detected on the frame.
  final int queenCellsCount;

  /// Whether any queen cells were detected.
  final bool queenCellsDetected;

  /// Summary note on brood pattern regularity and health.
  final String broodHealthNote;

  /// Whether this record has been synced to the cloud backend.
  bool isSyncedWithCloud;

  /// Optional detailed narrative report returned by cloud vision analysis.
  String? cloudDetailedReport;

  /// Creates a [FrameAnalysisRecord].
  FrameAnalysisRecord({
    required this.id,
    required this.hiveId,
    required this.localImagePath,
    required this.capturedAt,
    required this.populationEstimate,
    required this.cappedBroodPct,
    required this.openBroodPct,
    this.honeyPct = 0,
    this.pollenPct = 0,
    this.droneBroodPct = 0,
    this.queenDetected = false,
    this.queenColor = 'Fehér (2026)',
    this.estimatedBeesCount = 0,
    this.queenCellsCount = 0,
    this.queenCellsDetected = false,
    this.broodHealthNote = 'Szabályos',
    this.isSyncedWithCloud = false,
    this.cloudDetailedReport,
  });
}

/// Stores the result of a sticky-board / bottom-board varroa mite drop count.
class VarroaAnalysisRecord {
  /// Unique record identifier.
  final String id;

  /// Identifier of the inspected hive.
  final String hiveId;

  /// Local filesystem path to the bottom-board photo.
  final String localImagePath;

  /// Timestamp when the board was photographed/counted.
  final DateTime capturedAt;

  /// Total number of fallen varroa mites counted.
  int miteCount;

  /// Number of days the monitoring board was inserted before counting.
  int daysInserted;

  /// Whether this record has been synced to the cloud backend.
  bool isSyncedWithCloud;

  /// Creates a [VarroaAnalysisRecord].
  VarroaAnalysisRecord({
    required this.id,
    required this.hiveId,
    required this.localImagePath,
    required this.capturedAt,
    required this.miteCount,
    this.daysInserted = 3,
    this.isSyncedWithCloud = false,
  });

  /// Average natural or post-treatment mite drop per day.
  double get dailyDrop =>
      daysInserted > 0 ? miteCount / daysInserted : miteCount.toDouble();
}

/// Represents a scheduled apicultural intervention or treatment task for a hive.
class ScheduledTask {
  /// Database primary key when persisted to Supabase, or `null` locally.
  int? dbId;

  /// Client-side unique task identifier.
  final String id;

  /// Identifier/MAC of the target hive.
  final String hiveId;

  /// Task category slug (e.g., `'altalanos'`, `'kezeles'`).
  final String category;

  /// Short task title.
  final String title;

  /// Detailed instructions or treatment notes.
  final String description;

  /// Target calendar date for executing the task.
  final DateTime scheduledDate;

  /// Whether the task has been completed.
  bool isCompleted;

  /// Creates a [ScheduledTask].
  ScheduledTask({
    this.dbId,
    required this.id,
    required this.hiveId,
    required this.category,
    required this.title,
    required this.description,
    required this.scheduledDate,
    this.isCompleted = false,
  });

  /// Serializes this [ScheduledTask] to JSON.
  Map<String, dynamic> toJson() => {
    'dbId': dbId,
    'id': id,
    'hiveId': hiveId,
    'category': category,
    'title': title,
    'description': description,
    'scheduledDate': scheduledDate.toIso8601String(),
    'isCompleted': isCompleted,
  };

  /// Deserializes a [ScheduledTask] from either camelCase local JSON or snake_case Supabase columns.
  factory ScheduledTask.fromJson(Map<String, dynamic> json) => ScheduledTask(
    dbId: (json['dbId'] as num?)?.toInt() ?? (json['id_db'] as num?)?.toInt(),
    id: (json['id'] ?? '').toString(),
    hiveId: (json['hiveId'] ?? json['monitor_mac'] ?? '').toString(),
    category: (json['category'] ?? 'altalanos').toString(),
    title: (json['title'] ?? json['treatment_type'] ?? '').toString(),
    description: (json['description'] ?? json['notes'] ?? '').toString(),
    scheduledDate:
        DateTime.tryParse(
          (json['scheduledDate'] ?? json['scheduled_date'] ?? '').toString(),
        ) ??
        DateTime.now(),
    isCompleted:
        json['isCompleted'] as bool? ?? json['is_completed'] as bool? ?? false,
  );
}

/// Computes the urgency color code for a task based on remaining calendar days:
/// - `'green'`:           1+ weeks out (`diffDays >= 7`) -> Green
/// - `'yellow'`:          3–6 days out (`3 <= diffDays < 7`) -> Yellow
/// - `'orange'`:          2 days out (`diffDays == 2`) -> Orange
/// - `'flashing_orange'`: Today or tomorrow (`diffDays == 0 || diffDays == 1`) -> Flashing orange
/// - `'red'`:             Overdue normal task (`diffDays < 0`) -> Solid red (non-blinking)
/// - `'flashing_red'`:    Severe emergency only (`isSevereEmergency == true`) -> Flashing red
String computeTaskUrgencyCode(
  DateTime dueDate, {
  DateTime? now,
  bool isSevereEmergency = false,
}) {
  if (isSevereEmergency) return 'flashing_red';
  final DateTime ref = now ?? DateTime.now();
  final DateTime today = DateTime(ref.year, ref.month, ref.day);
  final DateTime targetDay = DateTime(dueDate.year, dueDate.month, dueDate.day);
  final int diffDays = targetDay.difference(today).inDays;

  if (diffDays < 0) return 'red';
  if (diffDays <= 1) return 'flashing_orange';
  if (diffDays < 3) return 'orange';
  if (diffDays < 7) return 'yellow';
  return 'green';
}

/// Returns the signed whole-day difference between [dueDate] and [now] (or today)
/// comparing calendar dates at midnight.
int computeTaskDiffDays(DateTime dueDate, {DateTime? now}) {
  final DateTime ref = now ?? DateTime.now();
  final DateTime today = DateTime(ref.year, ref.month, ref.day);
  final DateTime targetDay = DateTime(dueDate.year, dueDate.month, dueDate.day);
  return targetDay.difference(today).inDays;
}

/// Lightweight UI summary model representing an upcoming or overdue hive task
/// with precomputed [diffDays] and [urgencyCode].
class HiveTaskOverview {
  /// Task identifier.
  final String id;

  /// Short task title.
  final String title;

  /// Detailed task description.
  final String description;

  /// Target due date.
  final DateTime dueDate;

  /// Task category/type string.
  final String type;

  /// Signed calendar days remaining (`< 0` means overdue).
  final int diffDays;

  /// Urgency color code computed by [computeTaskUrgencyCode].
  final String urgencyCode;

  /// Creates an immutable [HiveTaskOverview].
  const HiveTaskOverview({
    required this.id,
    required this.title,
    required this.description,
    required this.dueDate,
    required this.type,
    required this.diffDays,
    required this.urgencyCode,
  });

  /// Whether the task badge should blink in the UI (`flashing_orange` or `flashing_red`).
  bool get isBlinking =>
      urgencyCode == 'flashing_orange' || urgencyCode == 'flashing_red';

  /// Compact localized relative-date badge (`'LEJÁRT'`, `'MA'`, `'HOLNAP'`, or `'$diffDays nap'`).
  String get shortLabel {
    if (diffDays < 0) return 'LEJÁRT';
    if (diffDays == 0) return 'MA';
    if (diffDays == 1) return 'HOLNAP';
    return '$diffDays nap';
  }
}

/// Canonical mapping from internal hive disease keys to Hungarian display names.
const Map<String, String> kHiveDiseaseLabels = {
  'nyulos': 'Nyúlós költésrothadás',
  'varroa': 'Varroatózis',
  'alanyassag': 'Álanyásság',
  'nozema': 'Nozematózis',
  'enyhe': 'Enyhe költésrothadás',
  'meszesedes': 'Költésmeszesedés',
  // Less common / secondary bee diseases:
  'kovi': 'Kövi költés',
  'kronikus_benulas': 'Krónikus méhbénulás',
  'tomlos': 'Tömlős költésrothadás',
  'legcsoatka': 'Légcsőatka-kór',
  'dwv': 'Deformált szárny vírus',
  'szeptikemia': 'Szeptikémia / Paratífusz',
  'amoba': 'Amőbás kór',
  'teli_hasmenes': 'Téli hasmenés',
};

// Matches hardcoded status suffixes (e.g. "(Gyenge)", "(Kritikus)") embedded in legacy hive names.
final RegExp _kHiveNameStatusSuffixRe = RegExp(
  r'\s*\(\s*(bővülő|bovulo|gyenge|kritikus|beteg|felerősített|felerositett)\s*\)',
  caseSensitive: false,
);
final RegExp _kMultiSpaceRe = RegExp(r'\s{2,}');

/// Strips contradictory hardcoded status suffixes (such as `"(Bővülő)"`,
/// `"(Gyenge)"`, `"(Kritikus)"`, `"(Beteg)"`, or `"(Felerősített)"`) from
/// [rawName] so the display name never contradicts real-time diagnostics.
String sanitizeHiveDisplayName(String rawName) {
  final cleaned = rawName
      .replaceAll(_kHiveNameStatusSuffixRe, '')
      .replaceAll(_kMultiSpaceRe, ' ')
      .trim();
  return cleaned.isEmpty ? rawName.trim() : cleaned;
}

