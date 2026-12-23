part of '../hive_model.dart';

class BoxElement {
  int? dbId;
  String name;
  String code; // QR-kód
  String? secondaryCode; // NFC azonosító
  String type; // 'brood_box', 'honey', 'feeder', 'escapement', 'vent', 'pollen_trap', 'bottom', 'roof'
  String size; // 'hunor', 'nb_rakodo', 'nb_fekvo', 'fel_nb', 'lang_deep', 'lang_med', 'lang_shal', 'dadant', 'fel_dadant'
  String status; // 'green', 'yellow', 'red', 'flashing_red'
  bool isActive; // Aljdeszka bent/kint, vagy pollengyűjtő be/ki
  DateTime? statusUpdatedAt;
  int? positionIndex;
  DateTime
  updatedAt; // Utolsó módosítás időbélyege (UTC) a Last-Write-Wins szinkronhoz
  bool? _isQuarantined; // Hot-reload biztos mező (Nyúlós költésrothadás / Hans-protokoll zárlat)
  bool get isQuarantined => _isQuarantined ?? false;
  set isQuarantined(bool val) => _isQuarantined = val;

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

  bool get isVarroaCheckDue {
    if (type != 'bottom' || !isActive || statusUpdatedAt == null) {
      return false;
    }
    return DateTime.now().difference(statusUpdatedAt!).inDays >= 3;
  }

  bool get isFrameBox => isFrameBoxType(type, name: name);

  /// A fiók magassága "teljes fiók" egyenértékben:
  /// - Kellékek (aljdeszka, tető, etető, szöktető, anyarács, pollengyűjtő, szellőző): 0.0
  /// - 1/2 fiókok (1/2 Dadant, 1/2 NB, 1/2 Langstroth): 0.5
  /// - Teljes fiókok (Dadant, NB, Hunor, Langstroth): 1.0
  double get fullBoxEquivalent =>
      boxFullEquivalentFor(type: type, size: size, name: name);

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

int getBoxRank(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();

  // Sorrend a kaptártoronyban alulról felfelé (0 = aljdeszka, 70 = tető)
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
    return 25; // Alapértelmezetten a fészek felett / méztér alatt
  if (t == 'honey' || n.contains('méz') || n.contains('mez')) return 30;
  if (t == 'wet_cleaning' ||
      t == 'cleaning_super' ||
      n.contains('kinyalat') ||
      n.contains('kitakarít') ||
      n.contains('kitakarit'))
    return 32; // Anyarács felett, egy éjszakás kinyalatásra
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
    return 52; // Felső keretek tetején, etető / tető alatt
  if (t == 'feeder' ||
      t == 'roof_feeder' ||
      n.contains('etető') ||
      n.contains('eteto'))
    return 60; // Közvetlenül a tető alatt
  if (t == 'roof' ||
      ((n.contains('tető') || n.contains('teto')) &&
          !n.contains('szöktet') &&
          !n.contains('szoktet') &&
          !n.contains('etet')) ||
      n.contains('fedő') ||
      n.contains('dekli'))
    return 70; // Legfelül
  return 35;
}

bool isBottomBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'bottom' || t == '15' || n.contains('alj');
}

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

bool isFrameBoxType(String type, {String name = ''}) {
  final t = _normalizeBoxToken(type);
  final n = _normalizeBoxToken(name);

  // 1. Minden kellék / tartozék kizárása (0.0 fiók-egyenérték)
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

  // 2. Valódi keretes fiókok (minden nem-kellék fiók; a szerepüket az anyarács és a Demaree-mód adja!)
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

bool isQueenExcluderBox(BoxElement b) {
  final t = _normalizeBoxToken(b.type);
  final n = _normalizeBoxToken(b.name);
  return t == 'queen_excluder' ||
      t.contains('anyaracs') ||
      t.contains('excluder') ||
      n.contains('anyaracs') ||
      n.contains('excluder');
}

final RegExp _halfFelTokenRegex = RegExp(
  r'(^|[^a-z])fel($|[^a-z]|dadant|nb|lang|mez|fiok)',
);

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

bool isHalfBoxSize(String size, {String name = '', String type = ''}) {
  return _matchesHalfIndicator(size) ||
      _matchesHalfIndicator(name) ||
      _matchesHalfIndicator(type);
}

double boxFullEquivalentFor({
  required String type,
  required String size,
  String name = '',
}) {
  if (!isFrameBoxType(type, name: name)) return 0.0;
  return isHalfBoxSize(size, name: name, type: type) ? 0.5 : 1.0;
}

bool isRoofBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  if (t == 'feeder' || t == 'roof_feeder' || t == '10' || n.contains('etet')) {
    return false;
  }
  // Szigorú védelem: A "szöktető" szó tartalmazza a "tető" szórészletet, de nem tető!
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

bool isPollenBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'pollen_trap' ||
      t == '11' ||
      n.contains('pollen') ||
      n.contains('virágpor');
}

bool isFeederBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'feeder' || t == 'roof_feeder' || t == '10' || n.contains('etet');
}

bool isEscapementBox(BoxElement b) {
  final t = b.type.toLowerCase();
  final n = b.name.toLowerCase();
  return t == 'escapement' ||
      t == '13' ||
      n.contains('szöktet') ||
      n.contains('szoktet');
}

bool isPropolisGridBox(BoxElement b) {
  final t = _normalizeBoxToken(b.type);
  final n = _normalizeBoxToken(b.name);
  return t == 'propolis_grid' ||
      t == 'propolis' ||
      t == '14' ||
      t.contains('propolisz') ||
      n.contains('propolisz');
}

String formatTimeHm(DateTime dt) {
  final l = dt.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

/// Kiszámítja az adott naptári nap helyi csillagászati napkelte idejét (NOAA egyenlet).
/// Ha a koordináta hiányzik vagy teszt/emulátor (pl. Kalifornia `-122°`) időzónától idegen pont,
/// automatikusan Magyarország középpontjára (`47.1625°É, 19.5033°K` ill. az eszköz időzónájára) áll vissza.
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

/// Méhszöktető esedékessége: a felhelyezést követő MÁSNAK REGGEL napkelte + 1 óra!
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

bool isCleaningSuperBox(BoxElement b) {
  final t = _normalizeBoxToken(b.type);
  final n = _normalizeBoxToken(b.name);
  return t == 'wet_cleaning' ||
      t == 'cleaning_super' ||
      n.contains('kinyalat') ||
      n.contains('kitakarit');
}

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

bool isOxalicSublimationTaskTitle(String title) {
  final t = title.toLowerCase();
  if (t.contains('csurgat') || t.contains('hordoz')) return false;
  return t.contains('szublimál') ||
      t.contains('szublimal') ||
      t.contains('oxálsavas egyszeri') ||
      t.contains('oxalsavas egyszeri');
}

void sortHiveBoxes(List<BoxElement> boxes) {
  // Szigorú méhészeti szabályok:
  // 1. Kizárólag egyetlen aljdeszka és egyetlen tető (dekli) lehet a toronyban.
  // 2. Kizárólag egyetlen pollengyűjtő és egyetlen tetőetető lehet.
  // 3. A pollengyűjtő KIZÁRÓLAG közvetlenül az aljdeszkán lehet (alulról a 2. elem).
  // 4. A tetőetető KIZÁRÓLAG közvetlenül a dekli (tető) alatt lehet (felülről a 2. elem).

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

  // A köztes fiókok (fészekfiók, mézterek, szöktetőkeret, szellőző stb.) sorrendezése:
  // Ha még nincs pozíció-indexük, alapértelmezett típus-sorrendbe állítjuk.
  // Ha már van pozíció-indexük (pl. méhszöktető behelyezve egy adott fiók alá), szigorúan megtartjuk a toronysorrendet!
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

  // 1. Aljdeszka legalsó elemként
  if (bottom != null) boxes.add(bottom);

  // 2. Pollengyűjtő KÖZVETLENÜL az aljdeszkán
  if (pollen != null) boxes.add(pollen);

  // 3. Fészek- és méztéri, kiegészítő fiókok
  boxes.addAll(middleBoxes);

  // 3b. Propoliszháló közvetlenül a felső keretek tetején
  if (propolisGrid != null) boxes.add(propolisGrid);

  // 4. Tetőetető KÖZVETLENÜL a dekli (tető) alatt
  if (feeder != null) boxes.add(feeder);

  // 5. Dekli / Tető legfelső elemként
  if (roof != null) boxes.add(roof);

  // Pozíciók frissítése a rendezett sorrend alapján
  for (int i = 0; i < boxes.length; i++) {
    boxes[i].positionIndex = i;
  }
}

class FrameAnalysisRecord {
  final String id;
  final String hiveId;
  final String localImagePath;
  final DateTime capturedAt;
  final String populationEstimate;
  final int cappedBroodPct;
  final int openBroodPct;
  final int honeyPct;
  final int pollenPct;
  final int droneBroodPct;
  final bool queenDetected;
  final String queenColor;
  final int estimatedBeesCount;
  final int queenCellsCount;
  final bool queenCellsDetected;
  final String broodHealthNote;
  bool isSyncedWithCloud;
  String? cloudDetailedReport;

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

class VarroaAnalysisRecord {
  final String id;
  final String hiveId;
  final String localImagePath;
  final DateTime capturedAt;
  int miteCount;
  int daysInserted;
  bool isSyncedWithCloud;

  VarroaAnalysisRecord({
    required this.id,
    required this.hiveId,
    required this.localImagePath,
    required this.capturedAt,
    required this.miteCount,
    this.daysInserted = 3,
    this.isSyncedWithCloud = false,
  });

  double get dailyDrop =>
      daysInserted > 0 ? miteCount / daysInserted : miteCount.toDouble();
}

class ScheduledTask {
  int? dbId;
  final String id;
  final String hiveId;
  final String category;
  final String title;
  final String description;
  final DateTime scheduledDate;
  bool isCompleted;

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

/// Kiszámítja egy teendő sürgősségi színkódját a hátralévő naptári napok alapján:
/// - `'green'`:           1 hét+ (`diffDays >= 7`) -> Zöld
/// - `'yellow'`:          3 nap+ (`3 <= diffDays < 7`) -> Sárga
/// - `'orange'`:          1 nap+ (`diffDays == 2`, azaz több mint másnap) -> Narancs
/// - `'flashing_orange'`: Aznapi / másnapi (`diffDays == 0 || diffDays == 1`) -> Villogó narancs
/// - `'red'`:             Lejárt normál teendő (`diffDays < 0`) -> Folyamatos piros (nem villog)
/// - `'flashing_red'`:    Kizárólag súlyos vészhelyzet (`isSevereEmergency == true`) -> Villogó piros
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

int computeTaskDiffDays(DateTime dueDate, {DateTime? now}) {
  final DateTime ref = now ?? DateTime.now();
  final DateTime today = DateTime(ref.year, ref.month, ref.day);
  final DateTime targetDay = DateTime(dueDate.year, dueDate.month, dueDate.day);
  return targetDay.difference(today).inDays;
}

class HiveTaskOverview {
  final String id;
  final String title;
  final String description;
  final DateTime dueDate;
  final String type;
  final int diffDays;
  final String urgencyCode;

  const HiveTaskOverview({
    required this.id,
    required this.title,
    required this.description,
    required this.dueDate,
    required this.type,
    required this.diffDays,
    required this.urgencyCode,
  });

  bool get isBlinking =>
      urgencyCode == 'flashing_orange' || urgencyCode == 'flashing_red';

  String get shortLabel {
    if (diffDays < 0) return 'LEJÁRT';
    if (diffDays == 0) return 'MA';
    if (diffDays == 1) return 'HOLNAP';
    return '$diffDays nap';
  }
}

const Map<String, String> kHiveDiseaseLabels = {
  'nyulos': 'Nyúlós költésrothadás',
  'varroa': 'Varroatózis',
  'alanyassag': 'Álanyásság',
  'nozema': 'Nozematózis',
  'enyhe': 'Enyhe költésrothadás',
  'meszesedes': 'Költésmeszesedés',
  // Egyéb, kevésbé jellemző betegségek:
  'kovi': 'Kövi költés',
  'kronikus_benulas': 'Krónikus méhbénulás',
  'tomlos': 'Tömlős költésrothadás',
  'legcsoatka': 'Légcsőatka-kór',
  'dwv': 'Deformált szárny vírus',
  'szeptikemia': 'Szeptikémia / Paratífusz',
  'amoba': 'Amőbás kór',
  'teli_hasmenes': 'Téli hasmenés',
};

/// Eltávolítja a kaptárnévből az ellentmondásos, beégetett állapotjelzőket
/// (pl. "(Bővülő)", "(Gyenge)", "(Kritikus)", "(Beteg)", "(Felerősített)"),
/// hogy a név soha ne mondjon ellent a valós diagnosztikai állapotnak.
String sanitizeHiveDisplayName(String rawName) {
  final cleaned = rawName
      .replaceAll(
        RegExp(
          r'\s*\(\s*(bővülő|bovulo|gyenge|kritikus|beteg|felerősített|felerositett)\s*\)',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .trim();
  return cleaned.isEmpty ? rawName.trim() : cleaned;
}

