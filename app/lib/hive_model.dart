// Core apiary domain library defining beehive telemetry, colony evaluation,
// queen replacement, automated feeding schedules, tower capacity/role logic,
// and diagnostic health/quarantine state. Aggregates the `models/*.dart` part files.

import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

part 'models/hive_model_box.dart';
part 'models/hive_model_devices.dart';
part 'models/hive_model_logs.dart';
part 'models/hive_model_frames.dart';

/// Metadata describing a hive's queen bee, breeding lineage, and replacement state.
class QueenData {
  /// Queen identifier or ear-tag / marking number.
  final String id;

  /// Queen breed, ecotype, or origin label.
  final String origin;

  /// Birth year / vintage string (used for standard international queen color coding).
  final String vintage;

  /// Whether the queen is currently alive and present in the colony.
  final bool isAlive;

  /// Flag indicating the queen is marked for replacement due to age or poor performance.
  bool needsReplacement;

  /// Optional queen breeder name or apiary source.
  final String? breeder;

  /// Optional maternal genetic line identifier.
  final String? motherLine;

  /// Optional paternal (drone) genetic line identifier.
  final String? fatherLine;

  /// Creates a [QueenData] record.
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

  /// Serializes this [QueenData] to camelCase JSON.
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

  /// Deserializes a [QueenData] from either camelCase local JSON or snake_case Supabase fields.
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

/// Colony breeding and trait evaluation scores (using `'+'`, `'0'`, `'-'` ratings)
/// together with free-form inspection notes.
class EvaluationData {
  /// Honey gathering / foraging performance rating.
  String gathering;

  /// Gentleness / temperament rating on frames.
  String temperament;

  /// Hygienic behavior (uncapping/removal of dead brood) rating.
  String hygiene;

  /// Winter food consumption efficiency rating.
  String consumption;

  /// Pollen foraging intensity rating.
  String pollenCollection;

  /// Comb-building speed and regularity rating.
  String building;

  /// Propolis deposition tendency rating.
  String propolis;

  /// Non-swarming / swarm tendency rating.
  String swarming;

  /// Robbing resistance / non-robbing behavior rating.
  String robbing;

  /// General brood/adult disease resistance rating.
  String diseaseResistance;

  /// Varroa mite tolerance / grooming resistance rating.
  String miteResistance;

  /// Brood build-up and colony reproduction rating.
  String reproduction;

  /// Overwintering survival and spring build-up rating.
  String winterSurvival;

  /// Free-form beekeeper grading and inspection remarks.
  String notes;

  /// Creates an [EvaluationData] with neutral `'0'` defaults.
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

  /// Serializes all trait ratings and notes to JSON.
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

  /// Deserializes an [EvaluationData] from JSON, defaulting missing fields to `'0'`.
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

/// Primary domain aggregate representing a monitored beehive, its live sensor
/// telemetry, tower structure, feeding state, queen/acoustic lock, strengthening
/// history, and multi-factor diagnostic health status.
class HiveData {
  /// Unique hive or monitor MAC identifier.
  final String id;

  /// Human-readable hive name.
  String name;

  /// GPS coordinates on the apiary map.
  LatLng location;

  /// Base or manually assigned status code (`'green'`, `'yellow'`, `'orange'`, `'red'`, `'flashing_red'`, `'purple'`).
  String status;

  /// Internal brood-nest temperature in °C.
  double temp;

  /// Internal relative humidity percentage (`0–100`).
  double humidity;

  /// External ambient temperature measured at the hive in °C.
  double extTemp;

  /// External ambient relative humidity percentage (`0–100`).
  double extHumidity;

  /// Total hive scale weight in kilograms.
  double weight;

  /// Monitor battery voltage in Volts.
  double batteryVoltage;

  /// Acoustic zero-crossing rate / buzz frequency proxy in Hz (`<= 0` indicates mic error).
  double zcr;

  /// Remaining syrup volume in the hive feeder in liters.
  double syrupLiters;

  /// Computed swarm probability index (`0–100`, `>= 70` triggers `'purple'` alert).
  double swarmIndex;

  /// Average daily varroa mite drop count from bottom-board monitoring.
  double dailyVarroaDrop;

  /// Optional queen metadata for this colony.
  QueenData? queen;

  /// Breeding and behavioral evaluation scores for this colony.
  EvaluationData evaluation;

  /// Assigned colony role/function (e.g., `'gyujto_mez'`, `'dajka'`, `'selejt'`, `'hans'`).
  String familyFunction;

  /// Ordered stack of physical elements (bottom board, boxes, accessories, roof) from bottom to top.
  List<BoxElement> boxes;

  /// Human-readable backend/telemetry connection status string.
  String serverConnection;

  /// Active treatment or management protocol slug (e.g., `'oxalsav_egyszeri'`, `'hans'`, `'demaree'`).
  String? protocol;

  /// List of currently reported active disease keys (see [kHiveDiseaseLabels]).
  List<String> reportedDiseases;

  /// UTC timestamp of the last hive settings change for Last-Write-Wins sync.
  DateTime updatedAt;

  /// UTC timestamp of the last tower/box structure change for Last-Write-Wins sync.
  DateTime towerUpdatedAt;

  /// Compass orientation of the hive entrance in degrees (`0–360°`, North = `0°`).
  double? entranceHeading;

  /// Human-readable 8-point Hungarian compass direction and degree string for [entranceHeading].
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

  // --- FEEDER & SYRUP DOSING SETTINGS (applicable only when a feeder is mounted) ---

  /// Feeding mode: `'off'`, `'manual'`, `'auto_stim'`, `'smart_sensor'`, `'winter_feed'`, or `'emergency_feed'`.
  String feedingMode;

  /// Maximum syrup volume deliverable per dose or daily cap in liters.
  double feedingMaxLiters;

  /// Timed stimulation interval in hours (`1, 2, 3, 4`, max `6` hours).
  int feedingIntervalHours;

  /// Legacy day-based interval preserved for backward compatibility.
  int feedingIntervalDays;

  /// Minutes before sunset when smart feeding must stop (`60`, `90`, or `120` min).
  int feedingStopBeforeSunsetMinutes;

  /// Micro-portion volume in liters for smart sensor mode (e.g., `0.15–0.3 L`).
  double feedingPortionLiters;

  /// Ultrasonic/pressure-measured syrup fill level in the roof feeder (`0–100%`).
  double feederLevelPercent;

  /// Ultrasonic sensor distance in mm corresponding to an empty feeder (`0%`).
  int feederCalibEmptyMm;

  /// Ultrasonic sensor distance in mm corresponding to a full feeder (`100%`).
  int feederCalibFullMm;

  /// Latest raw ultrasonic distance reading in millimeters.
  int feederRawDistanceMm;

  // Backing field for explicit feeder alert states (`'blinking_red'`, `'orange'`).
  String _customFeederStatus;

  /// Computes the effective feeder indicator color (`'blinking_red'`, `'orange'`,
  /// `'red'`, `'yellow'`, or `'green'`) from alerts, refill queue/SZTOJ, and level.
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

  /// Identifier of the manually or automatically paired syrup tank (e.g., `'ABC tartály'`).
  String? pairedTankId;

  /// Whether the server auto-paired this hive to a tank based on simultaneous fill-level rise.
  bool isAutoPaired;

  /// Whether a syrup refill request is currently active or queued.
  bool isQueuedForRefill;

  /// Remaining wait time in seconds for a SZTOJ operation.
  int sztojRemainingSeconds;

  /// Optional detailed feeder status or error message.
  String? feederStatusMessage;

  // --- AUTOMATED FEEDING SCHEDULE (hot-reload-safe nullable fields) ---
  // Supported modes: 'off', 'smart_sensor' / 'auto_stim' (stimulative),
  // 'winter_feed' (autumn bulk feed), 'emergency_feed' (starvation rescue), 'manual'.

  /// Optional start date of the automated feeding window (`null` = active immediately).
  DateTime? feedingFromDate;

  /// Optional end date of the automated feeding window (`null` = active until turned off).
  DateTime? feedingUntilDate;

  // Hot-reload-safe backing field for anti-robbing protection (enabled by default).
  bool? _antiRobbing;

  /// Whether anti-robbing daylight/temperature gating is active (`true` by default).
  bool get antiRobbing => _antiRobbing ?? true;
  set antiRobbing(bool v) => _antiRobbing = v;

  /// Whether the current [feedingMode] is a bulk feeding mode (`winter_feed` or `emergency_feed`).
  bool get isBulkFeedingMode =>
      feedingMode == 'winter_feed' || feedingMode == 'emergency_feed';

  /// Returns `true` if [now] (or the current local date) falls inclusively within
  /// `[feedingFromDate, feedingUntilDate]`.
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

  // --- QUEEN REPLACEMENT & HIVE LOCK FIELDS ---

  /// Queen replacement workflow state (`null` / `'none'`, `'needs_replacement'`,
  /// `'queen_removed'`, `'introduced_cage'`, `'introduced_chewout'`).
  String? queenReplacementState;

  /// Timestamp when a new queen was introduced (used to schedule the 3-day check).
  DateTime? queenIntroducedAt;

  /// Expiry timestamp of a hive disturbance lock (typically ~2 weeks for chew-out queen introduction).
  DateTime? lockedUntil;

  /// Human-readable reason for the hive lock (e.g., `'Új anya kirágósra adva'`).
  String? lockReason;

  /// Whether heightened acoustic surveillance is active during a chew-out queen lock.
  bool isAcousticSentinelActive;

  /// Acoustic sampling interval in minutes (60 min normally, 15 min under sentinel lock).
  int acousticSampleIntervalMinutes;

  // --- TOWER HEIGHT LIMITS ---
  // - Up to 1 full + 4 x 1/2-Dadant boxes (= 1.0 + 4 * 0.5 = 3.0 full-box equivalents),
  //   a ratchet strap (spanifer) is NOT yet required.
  // - Above 3.0 (e.g., 1 full + 5-6 x 1/2-Dadant, or 3.5-4.0 equivalents), a ratchet strap is required.
  // - Hard maximum: 4.0 full-box equivalents (4 full boxes, 1 full + 6 half, or 8 half boxes).

  /// Full-box equivalent threshold above which ratchet-strap securing is required (`3.0`).
  static const double kSpaniferWarningThreshold = 3.0;

  /// Maximum safe hive tower capacity in full-box equivalents (`4.0`).
  static const double kMaxFullBoxEquivalent = 4.0;

  /// Formats a box-equivalent [value] as an integer string when whole, or with 1 decimal place otherwise.
  static String formatBoxEquivalent(double value) {
    if ((value - value.roundToDouble()).abs() < 0.01) {
      return value.round().toString();
    }
    return value.toStringAsFixed(1);
  }

  /// Total height of frame boxes (brood, honey, comb builder, propagation) on this hive
  /// expressed in full-box equivalents (half box = `0.5`, full box = `1.0`).
  double get fullBoxEquivalentCount {
    double sum = 0.0;
    for (final b in boxes) {
      sum += b.fullBoxEquivalent;
    }
    return sum;
  }

  /// Formatted string representation of [fullBoxEquivalentCount].
  String get formattedBoxEquivalent =>
      formatBoxEquivalent(fullBoxEquivalentCount);

  /// Whether the tower exceeds 3 full-box equivalents and requires ratchet-strap securing.
  bool get requiresSpanifer =>
      fullBoxEquivalentCount > kSpaniferWarningThreshold + 1e-6;

  /// Whether the tower has reached the maximum capacity of 4.0 full-box equivalents.
  bool get isAtMaxBoxCapacity =>
      fullBoxEquivalentCount >= kMaxFullBoxEquivalent - 1e-6;

  /// Returns `true` if adding [box] stays within [kMaxFullBoxEquivalent] (with floating-point tolerance).
  bool canFitAdditionalBox(BoxElement box) {
    final added = box.fullBoxEquivalent;
    if (added <= 0.0) return true;
    return (fullBoxEquivalentCount + added) <= kMaxFullBoxEquivalent + 1e-6;
  }

  // --- COLONY STRENGTHENING & RELAPSE MONITORING (hot-reload-safe backing fields) ---

  /// Cooldown in days (~2 brood cycles) during which a strengthened colony cannot earn Rekorder status.
  static const int kFreshStrengtheningCooldownDays = 60;

  /// Timestamp when the colony was last strengthened with brood frames or nurse bees.
  DateTime? lastStrengthenedAt;

  // Hot-reload-safe counter of how many times this colony has needed strengthening.
  int? _strengtheningCount;

  /// Number of times this colony has been strengthened.
  int get strengtheningCount => _strengtheningCount ?? 0;
  set strengtheningCount(int val) => _strengtheningCount = val;

  /// Baseline weight recorded right after strengthening to detect relative decline.
  double? weightAtStrengthening;

  // Hot-reload-safe flag indicating relapse after strengthening.
  bool? _hasRelapsedAfterStrengthening;

  /// Whether the colony weakened again after strengthening (chronic issue / `!` warning).
  bool get hasRelapsedAfterStrengthening =>
      _hasRelapsedAfterStrengthening ?? false;
  set hasRelapsedAfterStrengthening(bool val) =>
      _hasRelapsedAfterStrengthening = val;

  /// Specific reason explaining why a post-strengthening relapse was flagged.
  String? relapseReason;

  // Hot-reload-safe flag set by apiary-wide ranking (top <= 20% performers).
  bool? _isApiaryRekorder;

  /// Whether this colony ranks in the apiary's top performing tier (max top 20%).
  bool get isApiaryRekorder => _isApiaryRekorder ?? false;
  set isApiaryRekorder(bool val) => _isApiaryRekorder = val;

  /// Resets colony breeding evaluation to neutral (`'0'`) for a newly introduced queen
  /// ("clean slate"), clearing chronic relapse flags while preserving [lastStrengthenedAt]
  /// so a recently bolstered or unproven colony cannot immediately become Rekorder.
  void resetEvaluation({String? newQueenId, String? reason}) {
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

  /// Whether this colony has ever been strengthened with external brood or bees.
  bool get wasEverStrengthened =>
      lastStrengthenedAt != null || strengtheningCount > 0;

  /// Whether the colony was strengthened within the last 60 days; such colonies
  /// are ineligible for Rekorder status because their strength reflects external aid.
  bool get isFreshlyStrengthened =>
      lastStrengthenedAt != null &&
      DateTime.now().difference(lastStrengthenedAt!).inDays <
          kFreshStrengtheningCooldownDays;

  /// Number of days elapsed since [lastStrengthenedAt] (0 if never strengthened).
  int get strengthenedDaysAgo => lastStrengthenedAt == null
      ? 0
      : DateTime.now().difference(lastStrengthenedAt!).inDays.clamp(0, 9999);

  /// Remaining days before the colony becomes eligible for Rekorder grading (`0` if not in cooldown).
  int get rekorderCooldownDaysRemaining => !isFreshlyStrengthened
      ? 0
      : (kFreshStrengtheningCooldownDays - strengthenedDaysAgo).clamp(
          1,
          kFreshStrengtheningCooldownDays,
        );

  /// Normalized brood-nest weight subtracting ~2.5 kg per extra super/box above
  /// the base brood box so colonies of different tower heights can be compared fairly.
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

  /// True biological or grading weakness, intentionally ignoring routine
  /// pollen-trap or bottom-board inspection timers.
  bool get hasIntrinsicWeakness {
    if (isQuarantined) return false; // American foulbrood uses separate Hans protocol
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

  /// Whether a previously strengthened colony has relapsed into weakness (persistent issue, `!` alert).
  bool get isRelapsedAfterStrengthening =>
      !isQuarantined &&
      wasEverStrengthened &&
      (hasRelapsedAfterStrengthening || hasIntrinsicWeakness);

  /// Whether the colony is currently missing a queen or awaiting urgent replacement.
  bool get isQueenReplacementActive =>
      queenReplacementState == 'needs_replacement' ||
      queenReplacementState == 'queen_removed';

  /// Whether the hive is currently under an active disturbance lock (`lockedUntil` in the future).
  bool get isLocked =>
      lockedUntil != null && lockedUntil!.isAfter(DateTime.now());

  /// Rounded-up whole days remaining on the active disturbance lock (`0` if unlocked).
  int get lockedDaysRemaining {
    if (!isLocked) return 0;
    final diff = lockedUntil!.difference(DateTime.now());
    return diff.inDays + (diff.inHours % 24 > 0 ? 1 : 0);
  }

  /// Whether the hive tower has any structural boxes beyond the single base brood box
  /// (e.g., honey super, comb builder, Demaree, extra brood box, or bee escapement).
  /// Roof feeders, pollen traps, propolis grids, queen excluders, vents, and treatment strips do NOT count.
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

  /// Whether the tower contains boxes that block chemical/oxalic treatments.
  /// Apicultural rule:
  /// - General treatments allow roof feeders (`feeder`) and escapements (`escapement`) to remain.
  /// - Oxalic acid sublimation permits escapements but forbids feeders (checked separately via [hasFeeder]).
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
      // Multiple brood boxes are allowed during medication treatments (not treated as honey supers).
      if (resolveBoxRole(b) == 'brood_box') {
        continue;
      }
      return true;
    }
    return false;
  }

  /// Formats [lockedUntil] as `YYYY.MM.DD`, or empty string when `null`.
  String get lockedUntilFormatted {
    if (lockedUntil == null) return '';
    return '${lockedUntil!.year}.${lockedUntil!.month.toString().padLeft(2, '0')}.${lockedUntil!.day.toString().padLeft(2, '0')}';
  }

  /// Converts a raw ultrasonic distance measurement ([distanceMm]) into a `0–100%`
  /// feeder fill level using [feederCalibEmptyMm] and [feederCalibFullMm].
  double calculateLevelFromDistance(int distanceMm) {
    if (feederCalibEmptyMm <= feederCalibFullMm) return 0.0;
    double pct =
        ((feederCalibEmptyMm - distanceMm) /
            (feederCalibEmptyMm - feederCalibFullMm)) *
        100.0;
    return pct.clamp(0.0, 100.0);
  }

  /// Evaluates whether sensor-driven smart stimulative feeding is currently allowed
  /// based on ambient temperature (`>= 14 °C`), daylight (`>= 2500 Lux`), morning
  /// wake-up (`07:30`), and the pre-sunset cutoff (`19:45 - feedingStopBeforeSunsetMinutes`).
  bool isSmartFeedingAllowedNow({
    double currentLux = 15000.0,
    double ambientTemp = 20.0,
    DateTime? now,
  }) {
    if (feedingMode != 'smart_sensor') return false;
    final currentTime = now ?? DateTime.now();

    // 1. Cold weather guard: bees do not take syrup efficiently below 14 °C (chill risk).
    if (ambientTemp < 14.0) return false;

    // 2. Dusk / illuminance guard: stop dosing when ambient light drops below 2500 Lux.
    if (currentLux < 2500.0) return false;

    final int totalMinutes = currentTime.hour * 60 + currentTime.minute;

    // 3. Morning activation window: bees are still clustered prior to 07:30.
    if (totalMinutes < 7 * 60 + 30) return false;

    // 4. Strict pre-sunset cutoff (1–2 hours before ~19:45 sunset) so no unconsumed syrup remains overnight.
    final int estimatedSunsetMinutes = 19 * 60 + 45;
    final int cutoffMinutes =
        estimatedSunsetMinutes - feedingStopBeforeSunsetMinutes;

    if (totalMinutes >= cutoffMinutes) {
      return false; // Stopped 1-2 hours before sunset.
    }

    return true;
  }

  /// Whether a roof feeder is mounted on this hive.
  bool get hasFeeder => boxes.any(isFeederBox);

  /// Whether a bee escapement board is currently mounted on this hive.
  bool get hasEscapement => boxes.any(isEscapementBox);

  /// Whether a propolis collection grid is mounted on this hive.
  bool get hasPropolisGrid => boxes.any(isPropolisGridBox);

  // Hot-reload-safe backing field for the Demaree propagation toggle:
  // when active with a queen excluder, the topmost frame box also acts as a brood nest.
  bool? _isDemaree;

  /// Whether Demaree swarm-control / propagation mode is active on this hive.
  bool get isDemaree =>
      _isDemaree ??
      (protocol?.toLowerCase().contains('demaree') == true ||
          familyFunction.toLowerCase().contains('szapor') ||
          familyFunction.toLowerCase().contains('demaree') ||
          boxes.any((b) => b.type.toLowerCase() == 'demaree'));
  set isDemaree(bool val) => _isDemaree = val;

  // Hot-reload-safe backing field for pastoral migration selection ("Kijelölés vándorlásra").
  bool? _isSelectedForMigration;

  /// Whether this colony is marked for pastoral migration / relocation.
  /// Only production (`Termelés`) colonies that are not quarantined can be marked for migration.
  bool get isSelectedForMigration =>
      !isQuarantined &&
      resolveHiveFamilyFunctionGroup(this) == 'Termelés' &&
      (_isSelectedForMigration ?? false);
  set isSelectedForMigration(bool val) => _isSelectedForMigration = val;

  /// Whether a queen excluder is present in [boxes].
  bool get hasQueenExcluder => boxes.any(isQueenExcluderBox);

  /// Index of the lowest queen excluder in [boxes], or `-1` if none exists.
  int get firstQueenExcluderIndex => boxes.indexWhere(isQueenExcluderBox);

  /// Computes the positional role of [box] within the hive tower:
  /// - Without a queen excluder, every frame box is `'brood_box'`.
  /// - Below the queen excluder: `'brood_box'`.
  /// - Above the queen excluder: `'honey'` (Honey Super), EXCEPT in Demaree mode
  ///   where the topmost frame box becomes `'demaree'` (Propagation Brood).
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
      // Preview for a newly inserted box not yet in the list (placed at tower top).
      return isDemaree ? 'demaree' : 'honey';
    }
    if (idx < excluderIdx) return 'brood_box';

    // Above the excluder: if Demaree is enabled and there is at least one brood box below,
    // promote the topmost frame box to 'demaree'.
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

  /// Synchronizes `type` and `name` on all frame boxes in [boxes] according to
  /// [resolveBoxRole] and returns the list of modified [BoxElement] instances.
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

  /// Whether the hive currently has a queen excluder with at least one honey super above it.
  bool get hasHoneySuper =>
      hasQueenExcluder &&
      boxes.any((b) => b.isFrameBox && resolveBoxRole(b) == 'honey');

  /// Strict statutory quarantine for American foulbrood / Hans-protocol.
  /// STRICT RULE: The ENTIRE tower (every box, frame, honey store, bottom board,
  /// and feeder) is quarantined—nothing may be transferred to another hive or processing!
  bool get isQuarantined =>
      reportedDiseases.contains('nyulos') ||
      protocol?.toLowerCase() == 'hans' ||
      familyFunction.toLowerCase() == 'hans' ||
      (status == 'flashing_red' &&
          familyFunction.toLowerCase().contains('hans')) ||
      boxes.any((b) => b.isQuarantined);

  /// Alias for [isQuarantined] emphasizing full-tower transfer prohibition.
  bool get isTowerQuarantined => isQuarantined;

  /// Whether a bottom-mounted pollen trap is currently active on this hive.
  bool get hasActivePollenTrap => boxes.any(
    (b) =>
        (b.type == 'pollen_trap' ||
            b.type == '11' ||
            b.name.toLowerCase().contains('pollen') ||
            b.name.toLowerCase().contains('virágpor')) &&
        b.isActive,
  );

  /// Returns the mounted roof feeder [BoxElement], or `null` if none is present.
  BoxElement? get feederBox => boxes.cast<BoxElement?>().firstWhere(
    (b) => b != null && isFeederBox(b),
    orElse: () => null,
  );

  /// Creates a [HiveData] aggregate with sensible defaults for optional telemetry
  /// and feeding configuration fields.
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
    bool this._isSelectedForMigration = false,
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

  /// Brood-nest temperature status (`'green'` 32–36 °C, `'yellow'` 28–32 or 36–37.5 °C,
  /// `'flashing_red'` >39 or <15 °C, `'red'` otherwise).
  String get tempStatus {
    if (temp >= 32.0 && temp <= 36.0) return 'green';
    if ((temp >= 28.0 && temp < 32.0) || (temp > 36.0 && temp <= 37.5)) {
      return 'yellow';
    }
    if (temp > 39.0 || temp < 15.0) return 'flashing_red';
    return 'red';
  }

  /// External ambient temperature status (`'green'` 12–30 °C, `'yellow'` 5–12 or 30–35 °C,
  /// `'flashing_red'` <-5 or >38 °C, `'red'` otherwise).
  String get extTempStatus {
    if (extTemp >= 12.0 && extTemp <= 30.0) return 'green';
    if ((extTemp >= 5.0 && extTemp < 12.0) ||
        (extTemp > 30.0 && extTemp <= 35.0)) {
      return 'yellow';
    }
    if (extTemp < -5.0 || extTemp > 38.0) return 'flashing_red';
    return 'red';
  }

  /// Colony weight status (`'green'` >=30 kg, `'yellow'` >=20 kg, `'flashing_red'` <12 kg, `'red'` otherwise).
  String get weightStatus {
    if (weight >= 30.0) return 'green';
    if (weight >= 20.0) return 'yellow';
    if (weight < 12.0) return 'flashing_red';
    return 'red';
  }

  /// Whether the acoustic microphone sensor is reporting valid non-zero readings.
  bool get isMicHardwareOk => zcr > 0;

  /// Short localized hardware health badge for the microphone (`'OK'` or `'HIBA'`).
  String get micHardwareStatus => isMicHardwareOk ? 'OK' : 'HIBA';

  /// Colony acoustic status derived from buzz frequency (`zcr` in Hz):
  /// `<= 0` hardware fault (`'red'`), `3000–4200` calm (`'green'`), `4200–4700` elevated (`'yellow'`),
  /// `> 4700` acute swarm/panic (`'flashing_red'`), `< 3000` abnormally quiet (`'yellow'`).
  String get acousticColonyStatus {
    if (zcr <= 0) return 'red'; // Hardware fault / no signal
    if (zcr >= 3000.0 && zcr <= 4200.0)
      return 'green'; // Calm, healthy colony buzz
    if (zcr > 4200.0 && zcr <= 4700.0)
      return 'yellow'; // Elevated buzz: swarm preparation or queen issue
    if (zcr > 4700.0)
      return 'flashing_red'; // Intense buzz: acute swarming or panic
    return 'yellow'; // < 3000 Hz: abnormally quiet / sluggish colony
  }

  /// Alias for [acousticColonyStatus].
  String get micStatus => acousticColonyStatus;

  /// Telemetry connectivity status derived from [serverConnection] text.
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

  /// Battery voltage status (`'green'` >=3.8 V, `'yellow'` >=3.55 V, `'red'` otherwise).
  String get batteryStatus {
    if (batteryVoltage >= 3.8) return 'green';
    if (batteryVoltage >= 3.55) return 'yellow';
    return 'red';
  }

  /// Protocol slugs representing active anti-varroa mite treatments.
  static const Set<String> activeMiteTreatmentProtocols = <String>{
    'oxalsav_egyszeri',
    'oxalsav_sorozat',
    'oxalsav_csurgatas',
    'hangyasav',
    'tarto_hordozo',
  };

  /// Whether an active anti-varroa treatment protocol is currently running on this hive.
  bool get hasActiveMiteTreatment =>
      protocol != null && activeMiteTreatmentProtocols.contains(protocol);

  /// Varroa mite drop status (`'orange'` if `>= 5.0/day` under active treatment,
  /// `'red'` if untreated, `'yellow'` if `>= 2.0/day`, `'green'` otherwise).
  String get varroaStatus {
    if (dailyVarroaDrop >= 5.0) {
      return hasActiveMiteTreatment ? 'orange' : 'red';
    }
    if (dailyVarroaDrop >= 2.0) return 'yellow';
    return 'green';
  }

  /// Aggregated brood-nest status derived from telemetry sensors, varroa drop,
  /// queen replacement flag, and due bottom-board varroa checks.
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

  /// Overall worst-case diagnostic status across quarantine, queen emergencies,
  /// acoustic sentinel alarms, swarm risk (`'purple'`), active diseases, sensors, and boxes.
  String get worstStatus {
    if (isQuarantined) return 'flashing_red'; // Full-tower quarantine (American foulbrood / Hans)
    if (isQueenReplacementActive)
      return 'red'; // Immediate urgent red alert when queen replacement is active
    if ((!hasActiveMiteTreatment && reportedDiseases.contains('varroa')) ||
        reportedDiseases.contains('alanyassag') ||
        reportedDiseases.contains('nozema') ||
        reportedDiseases.contains('kovi') ||
        reportedDiseases.contains('kronikus_benulas') ||
        reportedDiseases.contains('szeptikemia')) {
      return 'red';
    }
    if (isLocked && acousticColonyStatus != 'green') {
      // Under a chew-out queen lock, abnormal buzz triggers immediate escalation.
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

  /// Counts the number of positive (`'+'`) trait ratings in [evaluation].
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

  /// Individual eligibility gate for Rekorder status prior to apiary-wide top-tier ranking.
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

  /// Consistently top-performing (Rekorder) colony: must pass all individual
  /// checks ([isRekorderEligible], `'+'` gathering, no recent strengthening) AND
  /// hold the apiary-wide [isApiaryRekorder] flag (top <= 20% by weight).
  bool get isTopPerformer => isRekorderEligible && isApiaryRekorder;

  /// Underperforming colony flagged with a red downward marker in the UI
  /// (unless relapsed after strengthening, which displays an `!` alert instead).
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

    // Count negative trait ratings across breeding criteria.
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

  // --- WEAK / SICK COLONY DETECTION (PROTECTION AGAINST EXPANSION & DONOR HARVESTING) ---

  /// Public wrapper checking whether [text] contains Hungarian keywords indicating
  /// a weak, diseased, queenless, or cull colony.
  static bool containsWeakKeyword(String text) => _containsWeakKeyword(text);

  // Matches accented and unaccented Hungarian weakness, disease, queen-loss, or cull keywords.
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

  // Counts negative ('-') trait ratings across key breeding evaluation dimensions.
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

  /// Comprehensive check determining whether the colony is weak, sick, or otherwise
  /// unfit to receive expansion supers or act as a donor colony.
  bool get isWeakOrSick {
    final bool hasUntreatedDisease = reportedDiseases.any(
      (d) => !(hasActiveMiteTreatment && d == 'varroa'),
    );
    if (isRelapsedAfterStrengthening) return true;
    if (isQuarantined || hasUntreatedDisease) return true;

    // 1. Status codes (red, flashing_red, orange, or yellow weak states)
    if (status == 'red' ||
        status == 'flashing_red' ||
        status == 'orange' ||
        status == 'yellow') {
      return true;
    }
    // Allow an orange nest status solely caused by an active mite treatment when all sensors are green.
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

    // 2. Rescue/destruction protocols and queen issues
    if (protocol == 'hans' ||
        protocol?.toLowerCase().contains('hans') == true) {
      return true;
    }
    if (isQueenReplacementActive ||
        queen?.needsReplacement == true ||
        queen?.isAlive == false) {
      return true;
    }

    // 3. Hive name, colony function, and evaluation notes (accented and unaccented)
    if (_containsWeakKeyword(name) ||
        _containsWeakKeyword(familyFunction) ||
        _containsWeakKeyword(evaluation.notes)) {
      return true;
    }

    // 4. Unfavorable individual breeding evaluation (at least 2 negative traits)
    if (_negativeEvaluationCount >= 2) return true;

    // 5. Sensor thresholds and biological parameters
    if (!hasActiveMiteTreatment && dailyVarroaDrop >= 3.0) return true;
    if (temp > 0.0 && temp < 32.0) return true;
    if (weight > 0.0 && weight < 20.0) return true;

    // 6. Tower structure: missing a genuine brood box
    final broodBoxes = boxes.where(
      (b) => b.type == 'brood_box' || b.type == 'nest',
    );
    if (broodBoxes.isEmpty) return true;

    return false;
  }

  /// Comma-separated localized explanation enumerating all reasons why [isWeakOrSick] is `true`.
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

  /// Prioritized single-sentence health diagnosis for UI cards, avoiding generic
  /// "sick/weak" phrasing when a concrete cause (quarantine, relapse, varroa, chill, etc.) is known.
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

