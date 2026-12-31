// Part of the hive domain library (`hive_model.dart`).
// Defines the individual beehive frame lifecycle model (`BeeFrame`) tracked via
// NXP ICODE SLIX / ISO 15693 (NFC-V) tags, including wax-replacement cycles,
// varroa drone-trap timing, and placement compatibility checks (`FramePlacementCheck`).

part of '../hive_model.dart';

// ============================================================================
// FRAME MANAGEMENT MODEL (NXP ICODE SLIX / ISO 15693 NFC-V)
// ============================================================================

/// Represents a single NFC-tagged beehive frame and tracks its lifecycle,
/// wax age, current hive/box slot assignment, and varroa trap timing.
class BeeFrame {
  /// Unique hardware SLIX UID (e.g., `E004010012345678`).
  final String nfcUid;

  /// Human-readable serial code printed or assigned to the frame (e.g., `K_000001`).
  String code;

  /// Underlying NFC tag standard (`'SLIX'`, `'SLIX2'`, `'ISO15693'`, `'NFC'`).
  String tagType;

  /// Operational role of the frame (`'feszek'`, `'mezter'`, `'epitteto'`, `'atkacsapda'`, etc.).
  String functionType;

  /// Frame standard/dimension code (`'dadant'`, `'fel_dadant'`, `'nb_rakodo'`, etc.).
  String frameSize;

  /// Current lifecycle location/state (`'raktar'`, `'kaptarban'`, `'pergetoben'`, etc.).
  String status;

  /// Timestamp when the frame first entered active apiary circulation.
  DateTime enteredCirculationAt;

  /// Timestamp of the last wax melting/boiling refurbishment, if any.
  DateTime? lastRefurbishedAt;

  /// Timestamp of the last wax foundation sheet installation, if any.
  DateTime? lastFoundationAt;

  /// Total number of refurbishment/boiling cycles completed by this frame.
  int refurbishmentCount;

  /// Identifier of the hive currently holding this frame, or `null` when out of hive.
  String? currentHiveId;

  /// Identifier/QR code of the box currently holding this frame, if in a hive.
  String? currentBoxCode;

  /// 1-based slot index inside the box for top-down visual ordering.
  int? slotIndex;

  /// Timestamp when the frame was inserted into its current box (used for varroa trap day counts).
  DateTime? placedInBoxAt;

  /// Free-form beekeeper notes about this frame.
  String notes;

  /// UTC timestamp of the most recent local or remote update for sync conflict resolution.
  DateTime updatedAt;

  /// Supported frame function codes and localized display labels.
  static const List<Map<String, String>> functionOptions = [
    {'code': 'feszek', 'label': 'Fészek'},
    {'code': 'mezter', 'label': 'Méztér'},
    {'code': 'lepesmez', 'label': 'Lépesméz-keret'},
    {'code': 'epitteto', 'label': 'Építtető'},
    {'code': 'atkacsapda', 'label': 'Atkacsapda'},
    {'code': 'eteto', 'label': 'Etető'},
    {'code': 'anyanevelo', 'label': 'Anyanevelő'},
    {'code': 'mulep', 'label': 'Műlépezett'},
    {'code': 'tartalek', 'label': 'Tartalék'},
  ];

  /// Supported frame dimension codes and localized display labels.
  static const List<Map<String, String>> sizeOptions = [
    {'code': 'dadant', 'label': 'Dadant'},
    {'code': 'fel_dadant', 'label': '1/2 Dadant'},
    {'code': 'nb_rakodo', 'label': 'NB (Nagy Boczonádi)'},
    {'code': 'fel_nb', 'label': '1/2 NB'},
    {'code': 'hunor', 'label': 'Hunor'},
    {'code': 'lang_deep', 'label': 'Langstroth (Teljes)'},
    {'code': 'lang_med', 'label': 'Langstroth (3/4)'},
    {'code': 'lang_shal', 'label': 'Langstroth (1/2)'},
  ];

  /// Supported frame lifecycle status codes and localized display labels.
  static const List<Map<String, String>> statusOptions = [
    {'code': 'raktar', 'label': 'Raktárban'},
    {'code': 'kaptarban', 'label': 'Kaptárban'},
    {'code': 'pergetoben', 'label': 'Pergetőben'},
    {'code': 'olvasztasra_var', 'label': 'Olvasztásra vár'},
    {'code': 'kifozve', 'label': 'Kifőzve / Felújítva'},
    {'code': 'selejtezve', 'label': 'Selejtezve'},
  ];

  /// Creates a [BeeFrame] record, defaulting timestamps to now if omitted.
  BeeFrame({
    required this.nfcUid,
    required this.code,
    this.tagType = 'SLIX',
    this.functionType = 'feszek',
    this.frameSize = 'dadant',
    this.status = 'raktar',
    DateTime? enteredCirculationAt,
    this.lastRefurbishedAt,
    this.lastFoundationAt,
    this.refurbishmentCount = 0,
    this.currentHiveId,
    this.currentBoxCode,
    this.slotIndex,
    this.placedInBoxAt,
    this.notes = '',
    DateTime? updatedAt,
  }) : enteredCirculationAt = enteredCirculationAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now().toUtc();

  /// Returns the display label for a frame function [code], falling back to [code].
  static String functionLabel(String code) {
    for (final opt in functionOptions) {
      if (opt['code'] == code) return opt['label']!;
    }
    return code;
  }

  /// Returns the display label for a frame size [code], falling back to [code].
  static String sizeLabel(String code) {
    for (final opt in sizeOptions) {
      if (opt['code'] == code) return opt['label']!;
    }
    return code;
  }

  /// Returns the display label for a frame status [code], falling back to [code].
  static String statusLabel(String code) {
    for (final opt in statusOptions) {
      if (opt['code'] == code) return opt['label']!;
    }
    return code;
  }

  /// Returns a compact 1–2 character badge abbreviation for a frame function [code].
  static String functionShortCode(String code) {
    switch (code) {
      case 'feszek':
        return 'F';
      case 'mezter':
        return 'M';
      case 'lepesmez':
        return 'LM';
      case 'epitteto':
        return 'É';
      case 'atkacsapda':
        return 'A';
      case 'eteto':
        return 'Et';
      case 'anyanevelo':
        return 'An';
      case 'mulep':
        return 'Mű';
      case 'tartalek':
      default:
        return 'T';
    }
  }

  /// Normalizes heterogeneous raw size strings into canonical frame size codes.
  static String normalizeSizeCode(String rawSize) {
    switch (rawSize.trim().toLowerCase()) {
      case '':
      case 'none':
      case 'bottom':
        return '';
      case 'nb':
      case 'nb_rakodo':
      case 'nb_fekvo':
        return 'nb_rakodo';
      case 'fel_nb':
        return 'fel_nb';
      case 'hunor':
        return 'hunor';
      case 'fel_dadant':
        return 'fel_dadant';
      case 'langstroth':
      case 'lang_deep':
        return 'lang_deep';
      case 'lang_med':
        return 'lang_med';
      case 'fel_langstroth':
      case 'lang_shal':
        return 'lang_shal';
      case 'dadant':
      default:
        return 'dadant';
    }
  }

  /// Evaluates whether a frame can be safely placed into a target box:
  /// - Honey-super frame into brood box (when dimensions match): allowed, but
  ///   permanently converts the frame to a brood frame.
  /// - Brood frame or varroa-trap frame into honey super: emits a warning
  ///   due to wax quality, brood, or treatment-residue risk.
  /// - Dimension mismatch between frame and box: emits a warning.
  static FramePlacementCheck evaluatePlacement({
    required String nfcUid,
    BeeFrame? existingFrame,
    required String targetBoxType,
    required String targetBoxSize,
  }) {
    final bool targetIsHoney = targetBoxType == 'honey';
    final bool targetIsBrood = !targetIsHoney;
    final String normTargetSize = normalizeSizeCode(targetBoxSize);

    // Unregistered tags have no prior metadata to conflict with the box.
    if (existingFrame == null) {
      return FramePlacementCheck(
        nfcUid: nfcUid,
        frameLabel: 'Új SLIX ($nfcUid)',
      );
    }

    final String fn = existingFrame.functionType;
    final String fnLabel = functionLabel(fn);
    final String normFrameSize = normalizeSizeCode(existingFrame.frameSize);
    final bool sizeMatches =
        normTargetSize.isEmpty ||
        normFrameSize.isEmpty ||
        normFrameSize == normTargetSize;

    final List<String> warnings = <String>[];
    bool hasSizeMismatch = false;
    bool hasBroodOrTrapInHoney = false;
    bool willConvertHoneyToBrood = false;
    String? infoMsg;

    if (!sizeMatches) {
      hasSizeMismatch = true;
      warnings.add(
        'Méreteltérés: ${sizeLabel(normFrameSize)} keret -> ${sizeLabel(normTargetSize)} fiókba.',
      );
    }

    if (targetIsBrood && fn == 'mezter') {
      willConvertHoneyToBrood = true;
      infoMsg = sizeMatches
          ? 'Méztéri keret fészekbe kerül -> innentől fészekkeretnek számít.'
          : 'Méreteltérés! Ha mégis fészekbe kerül, innentől fészekkeretnek számít.';
    }

    if (targetIsHoney && (fn == 'feszek' || fn == 'atkacsapda')) {
      hasBroodOrTrapInHoney = true;
      warnings.add(
        '$fnLabel keret méztérbe helyezése nem javasolt (viaszminőség / fiasítás / szermaradvány kockázat).',
      );
    }

    return FramePlacementCheck(
      nfcUid: nfcUid,
      frameLabel: '${existingFrame.code} ($fnLabel)',
      willConvertHoneyToBrood: willConvertHoneyToBrood,
      hasBroodOrTrapInHoneyWarning: hasBroodOrTrapInHoney,
      hasSizeMismatchWarning: hasSizeMismatch,
      warningMessage: warnings.isEmpty ? null : warnings.join(' '),
      infoMessage: infoMsg,
    );
  }

  /// Recommended wax-replacement / boiling cycle in years based on frame function.
  /// Returns `0` for feeder and queen-rearing frames (no mandatory wax cycle).
  int get recommendedWaxCycleYears {
    switch (functionType) {
      case 'lepesmez':
      case 'epitteto':
      case 'atkacsapda':
        return 1;
      case 'feszek':
        return 2;
      case 'mezter':
      case 'tartalek':
      case 'mulep':
        return 4;
      case 'eteto':
      case 'anyanevelo':
      default:
        return 0;
    }
  }

  /// Reference date from which current wax age is measured (last refurbishment or entry).
  DateTime get waxCycleReferenceDate =>
      lastRefurbishedAt ?? enteredCirculationAt;

  /// Number of days elapsed since [waxCycleReferenceDate], clamped to `[0, 99999]`.
  int get waxAgeDays =>
      DateTime.now().difference(waxCycleReferenceDate).inDays.clamp(0, 99999);

  /// Whether the frame is due for wax melting/refurbishment based on status or cycle age.
  bool get isRefurbishmentDue {
    if (status == 'selejtezve') return false;
    if (status == 'olvasztasra_var') return true;
    final int years = recommendedWaxCycleYears;
    if (years <= 0) return false;
    return waxAgeDays >= (years * 365);
  }

  /// Number of days the frame has spent in its current box, or `null` if not in a hive.
  int? get daysInCurrentBox {
    if (status != 'kaptarban') return null;
    final DateTime ref = placedInBoxAt ?? updatedAt.toLocal();
    return DateTime.now().difference(ref).inDays.clamp(0, 9999);
  }

  /// Standard traffic-light status code (`'green' | 'yellow' | 'red' | 'neutral'`):
  /// - Brood (`feszek`): <1 yr green, 1–2 yr yellow, >=2 yr (or pending melt) red.
  /// - Varroa trap (`atkacsapda`, drone comb in hive): 0–12 d green, 13–16 d yellow,
  ///   17+ d red, adjusted by `[-1..+3]` days from weather station data.
  /// - Varroa trap (stored) / builder / comb honey (1-year cycle): <270 d green, 270–364 d yellow, >=365 d red.
  /// - Honey / reserve / foundation (4-year cycle): <3 yr green, 3–4 yr yellow, >=4 yr red.
  /// - Feeder / queen-rearing: `'neutral'`.
  String get trafficLightLevel => trafficLightLevelWithOffset();

  /// Computes the traffic-light level with an optional weather-based day offset
  /// for active in-hive drone varroa traps (`[trapWeatherOffsetDays]` clamped to `[-1, 3]`).
  String trafficLightLevelWithOffset({
    int trapWeatherOffsetDays = 0,
    int baseYellowDay = 13,
    int baseRedDay = 17,
  }) {
    if (status == 'selejtezve') return 'red';
    if (functionType == 'eteto' || functionType == 'anyanevelo') {
      return 'neutral';
    }
    if (status == 'olvasztasra_var') return 'red';

    // Active varroa traps in a hive follow drone-brood capping/emergence windows.
    if (functionType == 'atkacsapda') {
      final int? inBoxDays = daysInCurrentBox;
      if (inBoxDays != null) {
        final int offset = trapWeatherOffsetDays.clamp(-1, 3);
        final int yellowDay = baseYellowDay + offset;
        final int redDay = baseRedDay + offset;
        if (inBoxDays >= redDay) return 'red';
        if (inBoxDays >= yellowDay) return 'yellow';
        return 'green';
      }
      if (waxAgeDays >= 365) return 'red';
      if (waxAgeDays >= 270) return 'yellow';
      return 'green';
    }

    if (functionType == 'feszek') {
      if (waxAgeDays >= 730) return 'red';
      if (waxAgeDays >= 365) return 'yellow';
      return 'green';
    }

    final int years = recommendedWaxCycleYears;
    if (years <= 0) return 'neutral';
    final int maxDays = years * 365;
    final int warnDays = years == 1 ? 270 : (years - 1) * 365;
    if (waxAgeDays >= maxDays) return 'red';
    if (waxAgeDays >= warnDays) return 'yellow';
    return 'green';
  }

  /// Short localized status summary corresponding to the default traffic-light level.
  String get trafficLightSummary => trafficLightSummaryWithOffset();

  /// Short localized status summary incorporating the weather offset for drone traps.
  String trafficLightSummaryWithOffset({
    int trapWeatherOffsetDays = 0,
    int baseYellowDay = 13,
    int baseRedDay = 17,
  }) {
    if (status == 'selejtezve') return 'Selejtezve';
    if (status == 'olvasztasra_var') return 'Olvasztásra / kifőzésre vár';
    if (functionType == 'eteto' || functionType == 'anyanevelo') {
      return functionLabel(functionType);
    }

    if (functionType == 'atkacsapda') {
      final int? inBoxDays = daysInCurrentBox;
      if (inBoxDays != null) {
        final int offset = trapWeatherOffsetDays.clamp(-1, 3);
        final int yellowDay = baseYellowDay + offset;
        final int redDay = baseRedDay + offset;
        final String weatherTag = offset == 0
            ? ''
            : ' (időjárás: ${offset > 0 ? "+$offset" : "$offset"} nap)';
        if (inBoxDays >= redDay) {
          return 'Atkacsapda (here): $inBoxDays. nap – sürgős kivétel kelés előtt!$weatherTag';
        }
        if (inBoxDays >= yellowDay) {
          return 'Atkacsapda (here): $inBoxDays. nap – fedve, kivehető$weatherTag';
        }
        return 'Atkacsapda (here): $inBoxDays. nap – nyitott/építés alatt$weatherTag';
      }
    }

    final double ageYears = waxAgeDays / 365.0;
    final String ageStr = ageYears.toStringAsFixed(1).replaceAll('.', ',');
    switch (trafficLightLevelWithOffset(
      trapWeatherOffsetDays: trapWeatherOffsetDays,
      baseYellowDay: baseYellowDay,
      baseRedDay: baseRedDay,
    )) {
      case 'red':
        return 'Kifőzésre érett ($ageStr év)';
      case 'yellow':
        return 'Figyelendő lép ($ageStr év)';
      case 'green':
      default:
        return 'Friss lép ($ageStr év)';
    }
  }

  /// Serializes this [BeeFrame] to a Supabase/JSON-compatible snake_case map (UTC timestamps).
  Map<String, dynamic> toJson() => {
    'nfc_uid': nfcUid,
    'code': code,
    'tag_type': tagType,
    'function_type': functionType,
    'frame_size': frameSize,
    'status': status,
    'entered_circulation_at': enteredCirculationAt.toUtc().toIso8601String(),
    'last_refurbished_at': lastRefurbishedAt?.toUtc().toIso8601String(),
    'last_foundation_at': lastFoundationAt?.toUtc().toIso8601String(),
    'refurbishment_count': refurbishmentCount,
    'current_hive_id': currentHiveId,
    'current_box_code': currentBoxCode,
    'slot_index': slotIndex,
    'placed_in_box_at': placedInBoxAt?.toUtc().toIso8601String(),
    'notes': notes,
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  /// Deserializes a [BeeFrame] from a Supabase/JSON map, normalizing UID casing and local dates.
  factory BeeFrame.fromJson(Map<String, dynamic> json) {
    final String uid = (json['nfc_uid'] ?? '').toString().trim().toUpperCase();
    final DateTime entered =
        DateTime.tryParse(
          (json['entered_circulation_at'] ?? '').toString(),
        )?.toLocal() ??
        DateTime.now();
    final String rawRefurb = (json['last_refurbished_at'] ?? '').toString();
    final DateTime? refurb = rawRefurb.isNotEmpty
        ? DateTime.tryParse(rawRefurb)?.toLocal()
        : null;
    final String rawFound = (json['last_foundation_at'] ?? '').toString();
    final DateTime? foundAt = rawFound.isNotEmpty
        ? DateTime.tryParse(rawFound)?.toLocal()
        : null;
    final String rawPlaced = (json['placed_in_box_at'] ?? '').toString();
    final DateTime? placedAt = rawPlaced.isNotEmpty
        ? DateTime.tryParse(rawPlaced)?.toLocal()
        : null;
    final DateTime updated =
        DateTime.tryParse((json['updated_at'] ?? '').toString())?.toUtc() ??
        DateTime.now().toUtc();

    return BeeFrame(
      nfcUid: uid,
      code: (json['code'] ?? uid).toString().trim(),
      tagType: (json['tag_type'] ?? 'SLIX').toString().trim(),
      functionType: (json['function_type'] ?? 'feszek').toString().trim(),
      frameSize: (json['frame_size'] ?? 'dadant').toString().trim(),
      status: (json['status'] ?? 'raktar').toString().trim(),
      enteredCirculationAt: entered,
      lastRefurbishedAt: refurb,
      lastFoundationAt: foundAt,
      refurbishmentCount: (json['refurbishment_count'] as num?)?.toInt() ?? 0,
      currentHiveId: json['current_hive_id']?.toString(),
      currentBoxCode: json['current_box_code']?.toString(),
      slotIndex: (json['slot_index'] as num?)?.toInt(),
      placedInBoxAt: placedAt,
      notes: (json['notes'] ?? '').toString(),
      updatedAt: updated,
    );
  }
}

/// Result of [BeeFrame.evaluatePlacement], describing role conversions and warnings.
class FramePlacementCheck {
  /// UID of the evaluated NFC frame tag.
  final String nfcUid;

  /// Human-readable frame label for UI prompts.
  final String frameLabel;

  /// `true` if placing a honey frame into a brood box will reclassify it as brood.
  final bool willConvertHoneyToBrood;

  /// `true` if placing a brood or varroa-trap frame into a honey super triggered a warning.
  final bool hasBroodOrTrapInHoneyWarning;

  /// `true` if the frame dimensions do not match the target box dimensions.
  final bool hasSizeMismatchWarning;

  /// Combined warning message, or `null` when placement has no warnings.
  final String? warningMessage;

  /// Informational note (such as automatic honey-to-brood conversion), if any.
  final String? infoMessage;

  /// Creates an immutable [FramePlacementCheck] summary.
  const FramePlacementCheck({
    required this.nfcUid,
    required this.frameLabel,
    this.willConvertHoneyToBrood = false,
    this.hasBroodOrTrapInHoneyWarning = false,
    this.hasSizeMismatchWarning = false,
    this.warningMessage,
    this.infoMessage,
  });

  /// Returns `true` if any placement warning was raised.
  bool get hasWarning =>
      hasBroodOrTrapInHoneyWarning || hasSizeMismatchWarning;
}
