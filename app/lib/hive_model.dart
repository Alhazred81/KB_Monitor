import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

part 'models/hive_model_box.dart';
part 'models/hive_model_devices.dart';
part 'models/hive_model_logs.dart';
part 'models/hive_model_frames.dart';

class QueenData {
  final String id;
  final String origin;
  final String vintage;
  final bool isAlive;
  bool needsReplacement;
  final String? breeder;
  final String? motherLine;
  final String? fatherLine;

  QueenData({
    required this.id,
    required this.origin,
    required this.vintage,
    this.isAlive = true,
    this.needsReplacement = false,
    this.breeder,
    this.motherLine,
    this.fatherLine,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'origin': origin,
    'vintage': vintage,
    'isAlive': isAlive,
    'needsReplacement': needsReplacement,
    'breeder': breeder,
    'motherLine': motherLine,
    'fatherLine': fatherLine,
  };

  factory QueenData.fromJson(Map<String, dynamic> json) => QueenData(
    id: (json['id'] ?? json['queen_number'] ?? '').toString(),
    origin: (json['origin'] ?? 'Ismeretlen').toString(),
    vintage:
        (json['vintage'] ??
                (json['birth_year'] != null
                    ? json['birth_year'].toString()
                    : '2025'))
            .toString(),
    isAlive:
        json['isAlive'] as bool? ??
        json['is_alive'] as bool? ??
        ((json['status']?.toString().toLowerCase() ?? 'aktív') != 'elveszett'),
    needsReplacement:
        json['needsReplacement'] as bool? ??
        json['needs_replacement'] as bool? ??
        false,
    breeder: json['breeder']?.toString(),
    motherLine: (json['motherLine'] ?? json['mother_line'])?.toString(),
    fatherLine: (json['fatherLine'] ?? json['father_line'])?.toString(),
  );
}

class EvaluationData {
  String gathering;
  String temperament;
  String hygiene;
  String consumption;
  String pollenCollection;
  String building;
  String propolis;
  String swarming;
  String robbing;
  String diseaseResistance;
  String miteResistance;
  String reproduction;
  String winterSurvival;
  String notes;

  EvaluationData({
    this.gathering = '0',
    this.temperament = '0',
    this.hygiene = '0',
    this.consumption = '0',
    this.pollenCollection = '0',
    this.building = '0',
    this.propolis = '0',
    this.swarming = '0',
    this.robbing = '0',
    this.diseaseResistance = '0',
    this.miteResistance = '0',
    this.reproduction = '0',
    this.winterSurvival = '0',
    this.notes = '',
  });

  Map<String, dynamic> toJson() => {
    'gathering': gathering,
    'temperament': temperament,
    'hygiene': hygiene,
    'consumption': consumption,
    'pollenCollection': pollenCollection,
    'building': building,
    'propolis': propolis,
    'swarming': swarming,
    'robbing': robbing,
    'diseaseResistance': diseaseResistance,
    'miteResistance': miteResistance,
    'reproduction': reproduction,
    'winterSurvival': winterSurvival,
    'notes': notes,
  };

  factory EvaluationData.fromJson(Map<String, dynamic> json) => EvaluationData(
    gathering: json['gathering']?.toString() ?? '0',
    temperament: json['temperament']?.toString() ?? '0',
    hygiene: json['hygiene']?.toString() ?? '0',
    consumption: json['consumption']?.toString() ?? '0',
    pollenCollection: json['pollenCollection']?.toString() ?? '0',
    building: json['building']?.toString() ?? '0',
    propolis: json['propolis']?.toString() ?? '0',
    swarming: json['swarming']?.toString() ?? '0',
    robbing: json['robbing']?.toString() ?? '0',
    diseaseResistance: json['diseaseResistance']?.toString() ?? '0',
    miteResistance: json['miteResistance']?.toString() ?? '0',
    reproduction: json['reproduction']?.toString() ?? '0',
    winterSurvival: json['winterSurvival']?.toString() ?? '0',
    notes: json['notes']?.toString() ?? '',
  );
}

class HiveData {
  final String id;
  String name;
  LatLng location;
  String status;
  double temp;
  double humidity;
  double extTemp;
  double extHumidity;
  double weight;
  double batteryVoltage;
  double zcr;
  double syrupLiters;
  double swarmIndex;
  double dailyVarroaDrop;
  QueenData? queen;
  EvaluationData evaluation;
  String familyFunction;
  List<BoxElement> boxes;
  String serverConnection;
  String? protocol;
  List<String> reportedDiseases; // Lejelentett aktív betegségek azonosítói
  DateTime updatedAt; // Kaptár beállítások utolsó módosítása (UTC) a Last-Write-Wins szinkronhoz
  DateTime towerUpdatedAt; // Toronyszerkezet / fiókok utolsó módosítása (UTC) a Last-Write-Wins szinkronhoz

  double? entranceHeading; // Kaptár kijáró / repülőnyílás tájolása fokban (0 - 360°, Észak = 0°)

  String get entranceHeadingText {
    if (entranceHeading == null) return 'Nincs megadva';
    int h = entranceHeading!.round() % 360;
    if (h >= 338 || h < 23) return 'Észak ($h°)';
    if (h >= 23 && h < 68) return 'Északkelet ($h°)';
    if (h >= 68 && h < 113) return 'Kelet ($h°)';
    if (h >= 113 && h < 158) return 'Délkelet ($h°)';
    if (h >= 158 && h < 203) return 'Dél ($h°)';
    if (h >= 203 && h < 248) return 'Délnyugat ($h°)';
    if (h >= 248 && h < 293) return 'Nyugat ($h°)';
    if (h >= 293 && h < 338) return 'Északnyugat ($h°)';
    return '$h°';
  }

  // --- ETETŐ & SZIRUPADAGOLÁS BEÁLLÍTÁSOK (Csak ha van felhelyezett etető) ---
  String feedingMode; // 'off', 'manual', 'auto_stim', 'smart_sensor'
  double
  feedingMaxLiters; // Egyszerre kiadható maximum mennyiség vagy napi max keret
  int feedingIntervalHours; // Időzített serkentés időköz órában (1, 2, 3, 4, max 6 óra)
  int feedingIntervalDays; // Visszafelé kompatibilitáshoz
  int feedingStopBeforeSunsetMinutes; // Napnyugta előtt hány perccel álljon le (60, 90, 120 perc)
  double
  feedingPortionLiters; // Mikro-adag mérete smart módban (pl. 0.15 - 0.3 L)
  double feederLevelPercent; // Ultrahangos/nyomás alapú szintmérés (0 - 100%)
  int feederCalibEmptyMm; // Üres tartály távolsága a szenzortól mm-ben (0%)
  int feederCalibFullMm; // Tele tartály távolsága a szenzortól mm-ben (100%)
  int feederRawDistanceMm; // Aktuális mért ultrahang távolság mm-ben
  String _customFeederStatus;
  String get feederStatus {
    if (_customFeederStatus == 'blinking_red') return 'blinking_red';
    if (_customFeederStatus == 'orange' &&
        (isQueuedForRefill || sztojRemainingSeconds > 0)) {
      return 'orange';
    }
    if (feederLevelPercent <= 5.0) return 'red';
    if (feederLevelPercent < 20.0) return 'orange';
    if (feederLevelPercent < 50.0) return 'yellow';
    return 'green';
  }

  set feederStatus(String val) => _customFeederStatus = val;
  String? pairedTankId; // Automatikusan vagy kézzel párosított sziruptartály (pl. 'ABC tartály')
  bool
  isAutoPaired; // A szerver automatikusan összelőtte-e szintemelkedés alapján
  bool isQueuedForRefill; // Utántöltési kérelem aktív vagy sorban áll
  int
  sztojRemainingSeconds; // SZTOJ esetén hátralevő várakozási idő másodpercben
  String? feederStatusMessage; // Részletes állapot vagy hibaüzenet

  // --- AUTOMATA ETETÉSI TERV (hot-reload biztos, nullable mezők) ---
  // Mód: 'off', 'smart_sensor' / 'auto_stim' (serkentő), 'winter_feed' (őszi feletetés),
  // 'emergency_feed' (ínségetetés), 'manual' (kézi)
  DateTime? feedingFromDate; // Etetési időszak kezdete (null = azonnal)
  DateTime? feedingUntilDate; // Etetési időszak vége (null = visszavonásig)
  bool? _antiRobbing; // Rablásvédelem (alapból BE)
  bool get antiRobbing => _antiRobbing ?? true;
  set antiRobbing(bool v) => _antiRobbing = v;

  bool get isBulkFeedingMode =>
      feedingMode == 'winter_feed' || feedingMode == 'emergency_feed';

  bool isWithinFeedingPeriod([DateTime? now]) {
    final d = now ?? DateTime.now();
    final day = DateTime(d.year, d.month, d.day);
    if (feedingFromDate != null &&
        day.isBefore(DateTime(feedingFromDate!.year, feedingFromDate!.month,
            feedingFromDate!.day))) {
      return false;
    }
    if (feedingUntilDate != null &&
        day.isAfter(DateTime(feedingUntilDate!.year, feedingUntilDate!.month,
            feedingUntilDate!.day))) {
      return false;
    }
    return true;
  }

  // --- ANYACSERE & LAKAT MEZŐK ---
  String? queenReplacementState; // null / 'none', 'needs_replacement', 'queen_removed', 'introduced_cage', 'introduced_chewout'
  DateTime?
  queenIntroducedAt; // Anyabehelyezés időpontja (3 napos vizsgálathoz)
  DateTime?
  lockedUntil; // Zárolás lejárati ideje (kirágós anyabeadás esetén kb. 2 hét)
  String? lockReason; // Zárolás oka (pl. 'Új anya kirágósra adva')
  bool isAcousticSentinelActive; // Fokozott akusztikai felügyelet (kirágós lakat alatt sűrített hallgatózás)
  int acousticSampleIntervalMinutes; // Mintavételezési időköz (alapesetben 60 perc, lakat alatt 15 perc)

  // --- TORONYMAGASSÁG KORLÁTOK ---
  // • 1 teljes + 4 db 1/2-Dadant fiók (= 1.0 + 4×0.5 = 3.0 teljes fiók-egyenérték) magasságig
  //   még pont NINCS szükség spaniferre!
  // • Efölött (> 3.0, pl. 1 teljes + 5–6 db 1/2-Dadant, vagy 3.5–4.0 egyenérték) minimum spanifer kell!
  // • Maximum: 4.0 teljes fiók-egyenérték (4 teljes, vagy 1 teljes + 6 db 1/2-Dadant, vagy 8 db 1/2 fiók).
  static const double kSpaniferWarningThreshold = 3.0;
  static const double kMaxFullBoxEquivalent = 4.0;

  static String formatBoxEquivalent(double value) {
    if ((value - value.roundToDouble()).abs() < 0.01) {
      return value.round().toString();
    }
    return value.toStringAsFixed(1);
  }

  /// A kaptáron lévő fészek/méztér/lépépítő/szaporító fiókok összmagassága teljes fiók egyenértékben
  /// (1/2 Dadant / 1/2 NB / 1/2 Langstroth = 0.5, teljes fiók = 1.0)
  double get fullBoxEquivalentCount {
    double sum = 0.0;
    for (final b in boxes) {
      sum += b.fullBoxEquivalent;
    }
    return sum;
  }

  String get formattedBoxEquivalent =>
      formatBoxEquivalent(fullBoxEquivalentCount);

  /// 3 teljes fiók (vagy 6 db 1/2 fiók) felett minimum spaniferes rögzítés szükséges!
  bool get requiresSpanifer =>
      fullBoxEquivalentCount > kSpaniferWarningThreshold + 1e-6;

  /// Elérte-e a maximális 4 teljes fióknyi magasságot
  bool get isAtMaxBoxCapacity =>
      fullBoxEquivalentCount >= kMaxFullBoxEquivalent - 1e-6;

  bool canFitAdditionalBox(BoxElement box) {
    final added = box.fullBoxEquivalent;
    if (added <= 0.0) return true;
    return (fullBoxEquivalentCount + added) <= kMaxFullBoxEquivalent + 1e-6;
  }

  // --- NÉPESSÉG FELERŐSÍTÉS & VISSZAESÉS FIGYELÉS (Hot-reload biztos háttérmezőkkel) ---
  static const int kFreshStrengtheningCooldownDays =
      60; // 60 napig (~2 fiasítási ciklus) nem kaphat Rekorder státuszt
  DateTime? lastStrengthenedAt; // Mikor erősítettük fel utoljára fias kerettel / dajkaméhekkel
  int? _strengtheningCount; // Hányszor kellett már felerősíteni a családot
  int get strengtheningCount => _strengtheningCount ?? 0;
  set strengtheningCount(int val) => _strengtheningCount = val;

  double? weightAtStrengthening; // Felerősítés utáni induló súly a relatív visszaesés méréséhez

  bool? _hasRelapsedAfterStrengthening; // Felerősítés után ismét legyengült (tartós hiba / felkiáltójel)
  bool get hasRelapsedAfterStrengthening =>
      _hasRelapsedAfterStrengthening ?? false;
  set hasRelapsedAfterStrengthening(bool val) =>
      _hasRelapsedAfterStrengthening = val;

  String? relapseReason; // Konkrét ok (pl. elmaradás a többi család súlyától / fiasításától)

  bool? _isApiaryRekorder; // Telephelyi rangsor alapján valóban a legkiemelkedőbb (max top 20%) család-e
  bool get isApiaryRekorder => _isApiaryRekorder ?? false;
  set isApiaryRekorder(bool val) => _isApiaryRekorder = val;

  void resetEvaluation({String? newQueenId, String? reason}) {
    // Új anya ("Tiszta lap") esetén a régi anyához kötődő krónikus visszaesés törlődik,
    // minden bírálati jegy semleges ('0') alapállapotra áll, és a lastStrengthenedAt megmarad,
    // hogy frissen erősített vagy még nem bizonyított család ne lehessen Rekorder!
    hasRelapsedAfterStrengthening = false;
    relapseReason = null;
    strengtheningCount = 0;
    isApiaryRekorder = false;
    evaluation = EvaluationData(
      gathering: '0',
      temperament: '0',
      hygiene: '0',
      consumption: '0',
      pollenCollection: '0',
      building: '0',
      propolis: '0',
      swarming: '0',
      robbing: '0',
      diseaseResistance: '0',
      miteResistance: '0',
      reproduction: '0',
      winterSurvival: '0',
      notes:
          reason ?? 'Tiszta lap - új anya (${newQueenId ?? queen?.id ?? ""})',
    );
  }

  bool get wasEverStrengthened =>
      lastStrengthenedAt != null || strengtheningCount > 0;

  /// Frissen felerősített család (60 napon belül kapott fias keretet vagy dajkaméheket):
  /// nem kaphat Rekorder státuszt, mert az ereje külső segítségből származik.
  bool get isFreshlyStrengthened =>
      lastStrengthenedAt != null &&
      DateTime.now().difference(lastStrengthenedAt!).inDays <
          kFreshStrengtheningCooldownDays;

  int get strengthenedDaysAgo => lastStrengthenedAt == null
      ? 0
      : DateTime.now().difference(lastStrengthenedAt!).inDays.clamp(0, 9999);

  int get rekorderCooldownDaysRemaining => !isFreshlyStrengthened
      ? 0
      : (kFreshStrengtheningCooldownDays - strengthenedDaysAgo).clamp(
          1,
          kFreshStrengtheningCooldownDays,
        );

  /// Összehasonlítható fészeksúly (levonva a felhelyezett extra mézterek/fiókok ~2.5 kg-os súlyát),
  /// hogy a családok egymáshoz viszonyított ereje torzításmentesen mérhető legyen.
  double get comparableNestWeight {
    int extraBoxCount = 0;
    bool seenFirstBrood = false;
    for (final b in boxes) {
      if (isRoofBox(b) ||
          isBottomBox(b) ||
          isPollenBox(b) ||
          isPropolisGridBox(b)) {
        continue;
      }
      final t = b.type.toLowerCase();
      if (t == 'feeder' ||
          t == 'roof_feeder' ||
          t == 'escapement' ||
          t == 'queen_excluder' ||
          t == 'vent') {
        continue;
      }
      final bool isBrood =
          t == 'brood_box' || t == 'broodbox' || t == 'nest' || t == '8';
      if (isBrood && !seenFirstBrood) {
        seenFirstBrood = true;
        continue;
      }
      extraBoxCount++;
    }
    return (weight - (extraBoxCount * 2.5)).clamp(0.0, 500.0);
  }

  /// Valódi biológiai / minősítési gyengeség (rutin pollengyűjtő és aljdeszka időzítő nélkül)
  bool get hasIntrinsicWeakness {
    if (isQuarantined) return false; // A nyúlós karantén külön Hans-protokoll
    if (reportedDiseases.isNotEmpty) return true;
    if (status == 'red' || status == 'flashing_red' || status == 'yellow') {
      return true;
    }
    if (isQueenReplacementActive ||
        queen?.needsReplacement == true ||
        queen?.isAlive == false) {
      return true;
    }
    if (_containsWeakKeyword(name) ||
        _containsWeakKeyword(familyFunction) ||
        _containsWeakKeyword(evaluation.notes)) {
      return true;
    }
    if (_negativeEvaluationCount >= 2) return true;
    if (dailyVarroaDrop >= 3.0) return true;
    if (temp > 0.0 && temp < 32.0) return true;
    if (weight > 0.0 && weight < 24.0) return true;
    if (zcr > 0.0 && zcr < 3000.0) return true;
    return false;
  }

  /// Erősítés után ismét legyengült család (tartós probléma, felkiáltójel figyelmeztetés!)
  bool get isRelapsedAfterStrengthening =>
      !isQuarantined &&
      wasEverStrengthened &&
      (hasRelapsedAfterStrengthening || hasIntrinsicWeakness);

  bool get isQueenReplacementActive =>
      queenReplacementState == 'needs_replacement' ||
      queenReplacementState == 'queen_removed';

  bool get isLocked =>
      lockedUntil != null && lockedUntil!.isAfter(DateTime.now());

  int get lockedDaysRemaining {
    if (!isLocked) return 0;
    final diff = lockedUntil!.difference(DateTime.now());
    return diff.inDays + (diff.inHours % 24 > 0 ? 1 : 0);
  }

  /// Van-e a toronyban valódi extra fiók-felépítmény az alap (egyetlen) fészekfiókon felül
  /// (pl. méztér, lépépítő, Demaree, plusz fészekfiók vagy méhszöktető).
  /// A tetőetető, virágporgyűjtő, propoliszháló, anyarács és szellőző NEM számít fióktoronynak!
  bool get hasExtraBoxes {
    int broodCount = 0;
    for (final b in boxes) {
      if (isRoofBox(b) ||
          isBottomBox(b) ||
          isPollenBox(b) ||
          isFeederBox(b) ||
          isPropolisGridBox(b) ||
          isQueenExcluderBox(b)) {
        continue;
      }
      final t = b.type.toLowerCase();
      final n = b.name.toLowerCase();
      if (t == 'vent' ||
          t == '12' ||
          n.contains('szellőz') ||
          n.contains('szelloz') ||
          t == 'treatment_strip' ||
          n.contains('kezelőlap') ||
          n.contains('kezelolap')) {
        continue;
      }
      final bool isBrood =
          t == 'brood_box' ||
          t == 'broodbox' ||
          t == 'nest' ||
          t == '8' ||
          n.contains('fészek') ||
          n.contains('feszek');
      if (isBrood) {
        broodCount++;
        if (broodCount > 1) return true;
        continue;
      }
      return true;
    }
    return false;
  }

  /// Van-e olyan extra fiók/elem a kaptáron, amely kizárja a kezeléseket.
  /// Méhészeti szabály:
  /// - Általános kezeléseknél a tetőetető (`feeder`) és a szöktető (`escapement`) FENN MARADHAT!
  /// - Oxálsavas szublimálásnál a szöktető fenn maradhat, de a tetőetető NEM (ezt a [hasFeeder] külön tiltja).
  bool get hasBlockingBoxesForTreatment {
    for (final b in boxes) {
      if (isRoofBox(b) ||
          isBottomBox(b) ||
          isPollenBox(b) ||
          isFeederBox(b) ||
          isEscapementBox(b) ||
          isPropolisGridBox(b)) {
        continue;
      }
      final t = b.type.toLowerCase();
      final n = b.name.toLowerCase();
      if (t == 'treatment_strip' ||
          n.contains('kezelőlap') ||
          n.contains('kezelolap')) {
        continue;
      }
      // Több fészekfiók is lehet fenn gyógyszeres kezeléskor (nem minősül méztérnek)
      if (resolveBoxRole(b) == 'brood_box') {
        continue;
      }
      return true;
    }
    return false;
  }

  String get lockedUntilFormatted {
    if (lockedUntil == null) return '';
    return '${lockedUntil!.year}.${lockedUntil!.month.toString().padLeft(2, '0')}.${lockedUntil!.day.toString().padLeft(2, '0')}';
  }

  double calculateLevelFromDistance(int distanceMm) {
    if (feederCalibEmptyMm <= feederCalibFullMm) return 0.0;
    double pct =
        ((feederCalibEmptyMm - distanceMm) /
            (feederCalibEmptyMm - feederCalibFullMm)) *
        100.0;
    return pct.clamp(0.0, 100.0);
  }

  // Szenzoralapú intelligens serkentési ablak ellenőrzése
  bool isSmartFeedingAllowedNow({
    double currentLux = 15000.0,
    double ambientTemp = 20.0,
    DateTime? now,
  }) {
    if (feedingMode != 'smart_sensor') return false;
    final currentTime = now ?? DateTime.now();

    // 1. Hidegben a méhek nem hordanak szirupot (dermedés veszélye)
    if (ambientTemp < 14.0) return false;

    // 2. Szürkület / fényszint védelem: ha a fény 2500 Lux alá esik, leállás
    if (currentLux < 2500.0) return false;

    final int totalMinutes = currentTime.hour * 60 + currentTime.minute;

    // 3. Reggeli aktiválódás: reggel 7:30 előtt még alszik a család
    if (totalMinutes < 7 * 60 + 30) return false;

    // 4. Szigorú lezárás napnyugta előtt (1-2 órával előbb STOP, hogy ne maradjon szirup éjszakára)
    // Átlagos tavaszi/nyári naplemente: ~19:45 (1185 perc)
    final int estimatedSunsetMinutes = 19 * 60 + 45;
    final int cutoffMinutes =
        estimatedSunsetMinutes - feedingStopBeforeSunsetMinutes;

    if (totalMinutes >= cutoffMinutes) {
      return false; // Napnyugta előtt 1-2 órával leállítva!
    }

    return true;
  }

  bool get hasFeeder => boxes.any(isFeederBox);

  bool get hasEscapement => boxes.any(isEscapementBox);

  bool get hasPropolisGrid => boxes.any(isPropolisGridBox);

  // Hot-reload biztos Demaree (szaporítás) kapcsoló:
  // ha aktív és van anyarács, a legfelső keretes fiók szintén fészek!
  bool? _isDemaree;
  bool get isDemaree =>
      _isDemaree ??
      (protocol?.toLowerCase().contains('demaree') == true ||
          familyFunction.toLowerCase().contains('szapor') ||
          familyFunction.toLowerCase().contains('demaree') ||
          boxes.any((b) => b.type.toLowerCase() == 'demaree'));
  set isDemaree(bool val) => _isDemaree = val;

  bool get hasQueenExcluder => boxes.any(isQueenExcluderBox);

  int get firstQueenExcluderIndex => boxes.indexWhere(isQueenExcluderBox);

  /// Pozícióalapú fiókszerep a kaptártoronyban:
  /// - Anyarács nélkül minden keretes fiók: 'brood_box' (Fészek)
  /// - Anyarács alatt: 'brood_box' (Fészek)
  /// - Anyarács felett: 'honey' (Méztéri), KIVÉVE Demaree módban a legfelső
  ///   keretes fiókot, amely 'demaree' (Fészek – Demaree szaporítás).
  String resolveBoxRole(BoxElement box) {
    if (isCleaningSuperBox(box)) {
      return 'wet_cleaning';
    }
    if (!box.isFrameBox) {
      return canonicalizeHiveElementType(box.type, rawName: box.name);
    }
    final int excluderIdx = firstQueenExcluderIndex;
    if (excluderIdx == -1) return 'brood_box';

    int idx = boxes.indexOf(box);
    if (idx == -1) {
      idx = boxes.indexWhere(
        (b) =>
            (box.dbId != null && b.dbId == box.dbId) ||
            (box.code.isNotEmpty && b.code == box.code),
      );
    }
    if (idx == -1) {
      // Még be nem szúrt új fiók előnézete (a torony tetejére kerülne)
      return isDemaree ? 'demaree' : 'honey';
    }
    if (idx < excluderIdx) return 'brood_box';

    if (isDemaree) {
      int firstFrameIdx = -1;
      int lastFrameIdx = -1;
      for (int i = 0; i < boxes.length; i++) {
        if (boxes[i].isFrameBox) {
          if (firstFrameIdx == -1) firstFrameIdx = i;
          lastFrameIdx = i;
        }
      }
      if (lastFrameIdx > excluderIdx &&
          firstFrameIdx != -1 &&
          firstFrameIdx < excluderIdx &&
          idx == lastFrameIdx) {
        return 'demaree';
      }
    }
    return 'honey';
  }

  /// Kiszámítja és szinkronba hozza a keretes fiókok `type` és `name` mezőit
  /// az anyarács pozíciója és a Demaree-kapcsoló alapján. Visszaadja a módosult fiókokat.
  List<BoxElement> applyPositionalBoxRoles() {
    final List<BoxElement> changed = [];
    for (final b in boxes) {
      if (!b.isFrameBox) continue;
      final String role = resolveBoxRole(b);
      final String expectedName = role == 'demaree'
          ? 'Fészek (Demaree)'
          : (role == 'honey' ? 'Méztér' : 'Fészekfiók');
      if (b.type != role || b.name != expectedName) {
        b.type = role;
        b.name = expectedName;
        changed.add(b);
      }
    }
    return changed;
  }

  bool get hasHoneySuper =>
      hasQueenExcluder &&
      boxes.any((b) => b.isFrameBox && resolveBoxRole(b) == 'honey');

  /// Nyúlós költésrothadás / Hans-protokoll miatti szigorú hatósági zárlat.
  /// SZIGORÚ SZABÁLY: A TELJES TORONY (minden fiók, keret, mézkészlet, aljdeszka, etető)
  /// KARANTÉN ZÁRLAT ALATT ÁLL: semmi nem vihető át belőle másik kaptárba vagy a feldolgozóba!
  bool get isQuarantined =>
      reportedDiseases.contains('nyulos') ||
      protocol?.toLowerCase() == 'hans' ||
      familyFunction.toLowerCase() == 'hans' ||
      (status == 'flashing_red' &&
          familyFunction.toLowerCase().contains('hans')) ||
      boxes.any((b) => b.isQuarantined);

  bool get isTowerQuarantined => isQuarantined;

  bool get hasActivePollenTrap => boxes.any(
    (b) =>
        (b.type == 'pollen_trap' ||
            b.type == '11' ||
            b.name.toLowerCase().contains('pollen') ||
            b.name.toLowerCase().contains('virágpor')) &&
        b.isActive,
  );
  BoxElement? get feederBox => boxes.cast<BoxElement?>().firstWhere(
    (b) => b != null && isFeederBox(b),
    orElse: () => null,
  );

  HiveData({
    required this.id,
    required this.name,
    required this.location,
    required this.status,
    required this.temp,
    required this.humidity,
    this.extTemp = 20.0,
    this.extHumidity = 50.0,
    required this.weight,
    required this.batteryVoltage,
    required this.zcr,
    this.syrupLiters = 0.0,
    this.swarmIndex = 0.0,
    this.dailyVarroaDrop = 0.0,
    this.queen,
    EvaluationData? evaluation,
    this.familyFunction = 'gyujto_mez',
    required this.boxes,
    this.serverConnection = '',
    this.protocol,
    this.entranceHeading = 180.0,
    this.feedingMode = 'off',
    this.feedingMaxLiters = 1.0,
    this.feedingIntervalHours = 6,
    this.feedingIntervalDays = 1,
    this.feedingStopBeforeSunsetMinutes = 90,
    this.feedingPortionLiters = 0.2,
    this.feederLevelPercent = 45.0,
    this.feederCalibEmptyMm = 200,
    this.feederCalibFullMm = 30,
    this.feederRawDistanceMm = 120,
    String feederStatus = 'green',
    this.pairedTankId = 'ABC tartály',
    this.isAutoPaired = false,
    this.isQueuedForRefill = false,
    this.sztojRemainingSeconds = 0,
    this.feederStatusMessage,
    this.queenReplacementState,
    this.queenIntroducedAt,
    this.lockedUntil,
    this.lockReason,
    this.isAcousticSentinelActive = false,
    this.acousticSampleIntervalMinutes = 60,
    this.lastStrengthenedAt,
    int this._strengtheningCount = 0,
    this.weightAtStrengthening,
    bool this._hasRelapsedAfterStrengthening = false,
    this.relapseReason,
    bool this._isApiaryRekorder = false,
    List<String>? reportedDiseases,
    DateTime? updatedAt,
    DateTime? towerUpdatedAt,
  }) : _customFeederStatus = feederStatus,
       reportedDiseases = reportedDiseases != null
           ? List<String>.from(reportedDiseases)
           : <String>[],
       updatedAt = updatedAt ?? DateTime.now().toUtc(),
       towerUpdatedAt = towerUpdatedAt ?? DateTime.now().toUtc(),
       evaluation = evaluation ?? EvaluationData();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HiveData && runtimeType == other.runtimeType && id == other.id;

  @override
  int get hashCode => id.hashCode;

  String get tempStatus {
    if (temp >= 32.0 && temp <= 36.0) return 'green';
    if ((temp >= 28.0 && temp < 32.0) || (temp > 36.0 && temp <= 37.5)) {
      return 'yellow';
    }
    if (temp > 39.0 || temp < 15.0) return 'flashing_red';
    return 'red';
  }

  String get extTempStatus {
    if (extTemp >= 12.0 && extTemp <= 30.0) return 'green';
    if ((extTemp >= 5.0 && extTemp < 12.0) ||
        (extTemp > 30.0 && extTemp <= 35.0)) {
      return 'yellow';
    }
    if (extTemp < -5.0 || extTemp > 38.0) return 'flashing_red';
    return 'red';
  }

  String get weightStatus {
    if (weight >= 30.0) return 'green';
    if (weight >= 20.0) return 'yellow';
    if (weight < 12.0) return 'flashing_red';
    return 'red';
  }

  bool get isMicHardwareOk => zcr > 0;

  String get micHardwareStatus => isMicHardwareOk ? 'OK' : 'HIBA';

  // A család akusztikai állapota a méhzúgás frekvenciája alapján:
  String get acousticColonyStatus {
    if (zcr <= 0) return 'red'; // Hardverhiba / nincs jel
    if (zcr >= 3000.0 && zcr <= 4200.0)
      return 'green'; // Nyugodt, egészséges méhzúgás
    if (zcr > 4200.0 && zcr <= 4700.0)
      return 'yellow'; // Emelkedett zúgás: rajzáskészültség / anyaprobléma
    if (zcr > 4700.0)
      return 'flashing_red'; // Heves méhzúgás: akut rajzás vagy pánik
    return 'yellow'; // < 3000 Hz: kórosan halk / lelassult család
  }

  String get micStatus => acousticColonyStatus;

  String get signalStatus {
    final lower = serverConnection.trim().toLowerCase();
    if (lower.isEmpty ||
        lower.contains('ok') ||
        lower.contains('párosítva') ||
        lower.contains('parositva') ||
        lower.contains('supabase') ||
        lower.contains('helyi') ||
        lower.contains('szinkron')) {
      return 'green';
    }
    if (lower.contains('kritikus') ||
        lower.contains('hiba') ||
        lower.contains('szakadt') ||
        lower.contains('elveszett')) {
      return 'red';
    }
    return 'yellow';
  }

  String get batteryStatus {
    if (batteryVoltage >= 3.8) return 'green';
    if (batteryVoltage >= 3.55) return 'yellow';
    return 'red';
  }

  static const Set<String> activeMiteTreatmentProtocols = <String>{
    'oxalsav_egyszeri',
    'oxalsav_sorozat',
    'oxalsav_csurgatas',
    'hangyasav',
    'tarto_hordozo',
  };

  bool get hasActiveMiteTreatment =>
      protocol != null && activeMiteTreatmentProtocols.contains(protocol);

  String get varroaStatus {
    if (dailyVarroaDrop >= 5.0) {
      return hasActiveMiteTreatment ? 'orange' : 'red';
    }
    if (dailyVarroaDrop >= 2.0) return 'yellow';
    return 'green';
  }

  String get nestCalculatedStatus {
    if (status == 'flashing_red' || protocol == 'hans') return 'flashing_red';
    final statuses = [
      tempStatus,
      weightStatus,
      micStatus,
      signalStatus,
      batteryStatus,
      varroaStatus,
      if (queen?.needsReplacement == true) 'yellow',
      if (boxes.any((b) => b.isVarroaCheckDue)) 'yellow',
    ];
    if (statuses.contains('flashing_red')) return 'flashing_red';
    if (statuses.contains('red')) return 'red';
    if (statuses.contains('orange')) return 'orange';
    if (statuses.contains('yellow')) return 'yellow';
    return 'green';
  }

  String get worstStatus {
    if (isQuarantined) return 'flashing_red'; // Teljes torony karantén (Nyúlós költésrothadás / Hans)
    if (isQueenReplacementActive)
      return 'red'; // Anyacsere esetén azonnali sürgős piros kaptár
    if ((!hasActiveMiteTreatment && reportedDiseases.contains('varroa')) ||
        reportedDiseases.contains('alanyassag') ||
        reportedDiseases.contains('nozema') ||
        reportedDiseases.contains('kovi') ||
        reportedDiseases.contains('kronikus_benulas') ||
        reportedDiseases.contains('szeptikemia')) {
      return 'red';
    }
    if (isLocked && acousticColonyStatus != 'green') {
      // Kirágós lakat alatt azonnali riasztás, ha az akusztikai monitor rendellenes zúgást észlel
      return acousticColonyStatus == 'flashing_red' ? 'flashing_red' : 'red';
    }
    if (status == 'flashing_red' || protocol == 'hans') return 'flashing_red';
    if (status == 'purple' || swarmIndex >= 70.0) return 'purple';
    if (status == 'red') return 'red';
    if ((hasActiveMiteTreatment && reportedDiseases.contains('varroa')) ||
        reportedDiseases.contains('enyhe') ||
        reportedDiseases.contains('tomlos') ||
        reportedDiseases.contains('legcsoatka') ||
        reportedDiseases.contains('dwv') ||
        boxes.any((b) => b.type == 'pollen_trap' && b.isActive)) {
      return 'orange';
    }

    final statuses = [
      status,
      nestCalculatedStatus,
      if (isRelapsedAfterStrengthening) 'orange',
      if (isWeakOrSick || reportedDiseases.isNotEmpty) 'yellow',
      for (var box in boxes) box.status,
    ];
    if (statuses.contains('flashing_red')) return 'flashing_red';
    if (statuses.contains('red')) return 'red';
    if (statuses.contains('orange')) return 'orange';
    if (statuses.contains('yellow')) return 'yellow';
    return 'green';
  }

  int get positiveEvaluationCount {
    int plusCount = 0;
    final ev = evaluation;
    for (final val in [
      ev.gathering,
      ev.temperament,
      ev.hygiene,
      ev.pollenCollection,
      ev.building,
      ev.diseaseResistance,
      ev.miteResistance,
      ev.reproduction,
      ev.winterSurvival,
    ]) {
      if (val.contains('+')) plusCount++;
    }
    return plusCount;
  }

  /// Egyedi jogosultság a Rekorder címre (még a telephelyi top-rangsorolás előtt)
  bool get isRekorderEligible {
    if (isFreshlyStrengthened || isRelapsedAfterStrengthening) return false;
    if (isQuarantined || reportedDiseases.isNotEmpty) return false;
    if (isLocked || isQueenReplacementActive) return false;
    if (evaluation.notes.toLowerCase().contains('tiszta lap')) return false;
    if (status != 'green' && status != 'optimal') return false;
    if (worstStatus != 'green') return false;
    if (isWeakOrSick) return false;
    if (queen?.needsReplacement == true) return false;
    if (dailyVarroaDrop >= 2.0) return false;
    if (swarmIndex >= 40.0) return false;
    if (temp < 33.0 || temp > 36.5) return false;
    if (weight < 30.0) return false;
    if (_negativeEvaluationCount > 0) return false;
    if (!evaluation.gathering.contains('+')) return false;
    return positiveEvaluationCount >= 3;
  }

  /// Folyamatosan kiemelkedően teljesítő (Rekorder) család:
  /// Csak az egyedileg hibátlan, kifejezetten '+' gyűjtési/tenyészbírálatú, nem frissen erősített,
  /// ÉS a telephely átlagát súlyban is felülmúló legelső (max. top 20%) család kaphatja meg!
  bool get isTopPerformer => isRekorderEligible && isApiaryRekorder;

  /// Rosszul teljesítő (Poor Performer) család:
  /// A kaptár sarkába piros lefelé nyíl (🔻) kerül (kivéve ha erősítés után visszaesett, mert akkor felkiáltójel ❗ jelenik meg)
  bool get isPoorPerformer {
    final bool hasUntreatedDisease = reportedDiseases.any(
      (d) => !(hasActiveMiteTreatment && d == 'varroa'),
    );
    if (isRelapsedAfterStrengthening) return true;
    if (isQuarantined || hasUntreatedDisease) return true;
    if (isWeakOrSick) return true;
    if (status == 'red' || status == 'flashing_red') return true;
    if (worstStatus == 'red' || worstStatus == 'flashing_red') return true;
    if (familyFunction.toLowerCase().contains('selejt') ||
        familyFunction.toLowerCase().contains('hans')) {
      return true;
    }
    if (!hasActiveMiteTreatment && dailyVarroaDrop >= 3.0) return true;
    if (weight > 0 && weight < 20.0) return true;
    if (temp > 0 && temp < 32.0) return true;
    if (queen?.needsReplacement == true) return true;

    // Értékelési szempontok negatívjai
    int minusCount = 0;
    final ev = evaluation;
    for (var val in [
      ev.gathering,
      ev.temperament,
      ev.hygiene,
      ev.pollenCollection,
      ev.building,
      ev.diseaseResistance,
      ev.miteResistance,
      ev.reproduction,
      ev.winterSurvival,
    ]) {
      if (val.contains('-')) minusCount++;
    }
    return minusCount >= 2;
  }

  // --- GYENGE / BETEG CSALÁD DETEKTÁLÁSA (BŐVÍTÉS ÉS MEGCSAPOLÁS VÉDELEM) ---
  static bool containsWeakKeyword(String text) => _containsWeakKeyword(text);

  static bool _containsWeakKeyword(String text) {
    final t = text.toLowerCase();
    return t.contains('beteg') ||
        t.contains('gyenge') ||
        t.contains('gyengélked') ||
        t.contains('gyengelked') ||
        t.contains('selejt') ||
        t.contains('felszámol') ||
        t.contains('felszamol') ||
        t.contains('karantén') ||
        t.contains('karanten') ||
        t.contains('mentés') ||
        t.contains('mentes') ||
        t.contains('szezon végén') ||
        t.contains('szezon vegen') ||
        t.contains('hans') ||
        t.contains('anyacsere') ||
        t.contains('anyátlan') ||
        t.contains('anyatlan') ||
        t.contains('álanyás') ||
        t.contains('alanyas') ||
        t.contains('atkás') ||
        t.contains('atkas') ||
        t.contains('nozém') ||
        t.contains('nozem') ||
        t.contains('pótcsalád') ||
        t.contains('potcsalad');
  }

  int get _negativeEvaluationCount {
    int minusCount = 0;
    final ev = evaluation;
    for (final val in [
      ev.gathering,
      ev.temperament,
      ev.hygiene,
      ev.pollenCollection,
      ev.building,
      ev.diseaseResistance,
      ev.miteResistance,
      ev.reproduction,
      ev.winterSurvival,
    ]) {
      if (val.contains('-')) minusCount++;
    }
    return minusCount;
  }

  bool get isWeakOrSick {
    final bool hasUntreatedDisease = reportedDiseases.any(
      (d) => !(hasActiveMiteTreatment && d == 'varroa'),
    );
    if (isRelapsedAfterStrengthening) return true;
    if (isQuarantined || hasUntreatedDisease) return true;

    // 1. Státuszkódok (Piros, Villogó piros, Narancs, Sárga gyenge állapot)
    if (status == 'red' ||
        status == 'flashing_red' ||
        status == 'orange' ||
        status == 'yellow') {
      return true;
    }
    final bool onlyMiteTreatmentOrange =
        hasActiveMiteTreatment &&
        nestCalculatedStatus == 'orange' &&
        tempStatus == 'green' &&
        weightStatus == 'green' &&
        micStatus == 'green' &&
        signalStatus == 'green' &&
        batteryStatus == 'green';
    if (!onlyMiteTreatmentOrange &&
        (nestCalculatedStatus == 'red' ||
            nestCalculatedStatus == 'flashing_red' ||
            nestCalculatedStatus == 'orange' ||
            nestCalculatedStatus == 'yellow')) {
      return true;
    }

    // 2. Mentési / megsemmisítési protokoll és anyaprobléma
    if (protocol == 'hans' ||
        protocol?.toLowerCase().contains('hans') == true) {
      return true;
    }
    if (isQueenReplacementActive ||
        queen?.needsReplacement == true ||
        queen?.isAlive == false) {
      return true;
    }

    // 3. Kaptár neve, családfunkció és értékelési megjegyzések (ékezettel és anélkül is)
    if (_containsWeakKeyword(name) ||
        _containsWeakKeyword(familyFunction) ||
        _containsWeakKeyword(evaluation.notes)) {
      return true;
    }

    // 4. Kedvezőtlen egyedi elbírálás (legalább 2 negatív tulajdonság)
    if (_negativeEvaluationCount >= 2) return true;

    // 5. Szenzormérések és biológiai paraméterek
    if (!hasActiveMiteTreatment && dailyVarroaDrop >= 3.0) return true;
    if (temp > 0.0 && temp < 32.0) return true;
    if (weight > 0.0 && weight < 20.0) return true;

    // 6. Család toronyszerkezete: ha nincs valódi fészekfiókja
    final broodBoxes = boxes.where(
      (b) => b.type == 'brood_box' || b.type == 'nest',
    );
    if (broodBoxes.isEmpty) return true;

    return false;
  }

  String get weakOrSickReason {
    final reasons = <String>[];
    if (isRelapsedAfterStrengthening) {
      reasons.add(
        relapseReason != null && relapseReason!.isNotEmpty
            ? '❗ Felerősítés után ismét legyengült ($relapseReason) – tartós probléma gyanúja!'
            : '❗ Felerősítés után ismét legyengült a többi családhoz képest – tartós probléma gyanúja!',
      );
    }
    if (reportedDiseases.isNotEmpty) {
      final names = reportedDiseases
          .map((id) => kHiveDiseaseLabels[id] ?? id)
          .join(', ');
      reasons.add('Lejelentett betegség: $names');
    }
    if (status == 'flashing_red' || nestCalculatedStatus == 'flashing_red') {
      reasons.add('Kritikus riasztás / vészhelyzet');
    } else if (status == 'red' || nestCalculatedStatus == 'red') {
      reasons.add('Veszélyeztetett állapot (piros riasztás)');
    } else if (status == 'orange' || nestCalculatedStatus == 'orange') {
      reasons.add('Narancs (gyengült / kezelést igénylő) státusz');
    } else if (status == 'yellow' || nestCalculatedStatus == 'yellow') {
      reasons.add('Sárga (gyenge / beavatkozást igénylő) státusz');
    }
    if (protocol == 'hans' ||
        protocol?.toLowerCase().contains('hans') == true ||
        familyFunction.toLowerCase() == 'hans') {
      reasons.add(
        'Hans-protokoll: Azonnali teljes megsemmisítés / elpusztítás!',
      );
    }
    if (isQueenReplacementActive ||
        queen?.needsReplacement == true ||
        queen?.isAlive == false) {
      reasons.add('Anyaprobléma / anyacsere folyamatban');
    }
    if (familyFunction.toLowerCase().contains('selejt')) {
      reasons.add(
        'Selejt család (Szezon végén más családok felerősítésére használható)',
      );
    }
    final nm = name.toLowerCase();
    if (nm.contains('beteg') ||
        nm.contains('gyenge') ||
        nm.contains('pótcsalád') ||
        nm.contains('potcsalad')) {
      reasons.add('Megnevezés: Gyenge család');
    } else if (nm.contains('felszámol') || nm.contains('felszamol')) {
      reasons.add('Megnevezés: Felszámolás alatt álló család');
    }
    final fn = familyFunction.toLowerCase();
    if (fn.contains('beteg')) {
      reasons.add('Gyenge kondíciójú család');
    } else if (fn.contains('gyenge')) {
      reasons.add('Gyenge termelőképességű család');
    } else if (fn.contains('felszámol') ||
        fn.contains('felszamol') ||
        fn.contains('szezon végén') ||
        fn.contains('szezon vegen')) {
      reasons.add('Felszámolás alatt áll');
    }
    final evNotes = evaluation.notes.toLowerCase();
    if (_containsWeakKeyword(evNotes)) {
      reasons.add('Értékelési megjegyzés: Gyenge család');
    }
    if (_negativeEvaluationCount >= 2) {
      reasons.add(
        'Kedvezőtlen egyedi elbírálás ($_negativeEvaluationCount negatív jegy)',
      );
    }
    if (dailyVarroaDrop >= 3.0) {
      reasons.add(
        'Megnövekedett atkahullás (${dailyVarroaDrop.toStringAsFixed(1)} db/nap)',
      );
    }
    if (temp > 0.0 && temp < 32.0) {
      reasons.add(
        'Alacsony fészekhőmérséklet (${temp.toStringAsFixed(1)} °C, fiasítás kihűlés veszélye)',
      );
    }
    if (weight > 0.0 && weight < 20.0) {
      reasons.add(
        'Alacsony kaptársúly (${weight.toStringAsFixed(1)} kg, éhezés veszély)',
      );
    }
    final broodBoxes = boxes.where(
      (b) => b.type == 'brood_box' || b.type == 'nest',
    );
    if (broodBoxes.isEmpty) {
      reasons.add('Hiányzó fészekfiók (nem termelőképes család)');
    }
    if (reasons.isEmpty) {
      return 'Gyenge vagy veszélyeztetett állapot.';
    }
    return reasons.join(', ');
  }

  /// Értelmezhető, konkrét egészségi / állapot leírás (kerüli az általános "beteg/gyenge" kifejezést)
  String get specificHealthDescription {
    if (isQuarantined) {
      return '⚠️ TELJES TORONY KARANTÉN (Nyúlós költésrothadás / Hans-protokoll)! Szigorúan tilos bármilyen elemet átvinni máshova!';
    }
    if (isRelapsedAfterStrengthening) {
      final detail = (relapseReason != null && relapseReason!.isNotEmpty)
          ? ' ($relapseReason)'
          : '';
      return '❗ Visszaesett család: felerősítés után ismét legyengült a többihez képest$detail – nem egyszeri lemaradás, rejtett hiba (pl. anyaprobléma / betegség) gyanúja!';
    }
    if (reportedDiseases.isNotEmpty) {
      final names = reportedDiseases
          .map((id) => kHiveDiseaseLabels[id] ?? id)
          .join(', ');
      return 'Lejelentett betegség: $names';
    }
    if (protocol == 'hans' ||
        protocol?.toLowerCase().contains('hans') == true ||
        familyFunction.toLowerCase() == 'hans') {
      return 'Hans-protokoll: Azonnali teljes megsemmisítés / elpusztítás!';
    }
    if (familyFunction.toLowerCase().contains('selejt')) {
      return 'Selejt család (Szezon végén felerősítésre használható)';
    }
    if (dailyVarroaDrop >= 3.0) {
      return 'Magas atkafertőzöttség: Varroatózis (${dailyVarroaDrop.toStringAsFixed(1)} db/nap)';
    }
    if (temp > 0.0 && temp < 32.0) {
      return 'Fészek-kihűlés veszélye (${temp.toStringAsFixed(1)} °C)';
    }
    if (weight > 0.0 && weight < 20.0) {
      return 'Éhezésveszély (${weight.toStringAsFixed(1)} kg élelem)';
    }
    if (queen?.needsReplacement == true) {
      return 'Anyaprobléma: Anyacsere esedékes';
    }
    if (boxes.any((b) => b.isVarroaCheckDue)) {
      return 'Atkaellenőrzés esedékes (aljdeszka leolvasás)';
    }
    final fn = familyFunction.toLowerCase();
    if (fn.contains('karanten')) {
      return 'Karantén alatt álló család';
    }
    if (fn.contains('felszamol')) {
      return 'Felszámolás alatt álló család';
    }
    final evNotes = evaluation.notes.trim();
    if (evNotes.isNotEmpty &&
        !evNotes.toLowerCase().contains('beteg / gyenge') &&
        !evNotes.toLowerCase().contains('beteg/gyenge')) {
      return evNotes;
    }
    return 'Gyenge család (fejlődési lemaradás / kis népesség)';
  }
}

