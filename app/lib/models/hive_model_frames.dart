part of '../hive_model.dart';

// ============================================================================
// KERETMENEDZSMENT MODELL (NXP ICODE SLIX / ISO 15693 NFC-V)
// ============================================================================
class BeeFrame {
  final String nfcUid; // Egyedi SLIX UID (pl. E004010012345678)
  String code; // Olvasható sorszám (pl. K_000001)
  String tagType; // 'SLIX', 'SLIX2', 'ISO15693', 'NFC'
  String functionType; // 'feszek', 'mezter', 'epitteto', 'atkacsapda', 'eteto', 'anyanevelo', 'mulep', 'tartalek'
  String frameSize; // 'dadant', 'fel_dadant', 'nb_rakodo', 'fel_nb', 'hunor', 'lang_deep', 'lang_med', 'lang_shal'
  String status; // 'raktar', 'kaptarban', 'pergetoben', 'olvasztasra_var', 'kifozve', 'selejtezve'
  DateTime enteredCirculationAt; // Mikor került be a körforgásba
  DateTime? lastRefurbishedAt; // Utolsó felújítás / kifőzés / fertőtlenítés dátuma
  DateTime? lastFoundationAt; // Utolsó műlépezés dátuma
  int refurbishmentCount; // Felújítások / kifőzések száma
  String? currentHiveId;
  String? currentBoxCode;
  int? slotIndex; // 1-alapú sorrend a fiókon belül (felsőnézethez)
  DateTime? placedInBoxAt; // Mikor került az aktuális fiókba (atkacsapda napokhoz)
  String notes;
  DateTime updatedAt;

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

  static const List<Map<String, String>> statusOptions = [
    {'code': 'raktar', 'label': 'Raktárban'},
    {'code': 'kaptarban', 'label': 'Kaptárban'},
    {'code': 'pergetoben', 'label': 'Pergetőben'},
    {'code': 'olvasztasra_var', 'label': 'Olvasztásra vár'},
    {'code': 'kifozve', 'label': 'Kifőzve / Felújítva'},
    {'code': 'selejtezve', 'label': 'Selejtezve'},
  ];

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

  static String functionLabel(String code) {
    for (final opt in functionOptions) {
      if (opt['code'] == code) return opt['label']!;
    }
    return code;
  }

  static String sizeLabel(String code) {
    for (final opt in sizeOptions) {
      if (opt['code'] == code) return opt['label']!;
    }
    return code;
  }

  static String statusLabel(String code) {
    for (final opt in statusOptions) {
      if (opt['code'] == code) return opt['label']!;
    }
    return code;
  }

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

  /// Kiértékeli, hogy egy keret szabályosan behelyezhető-e az adott fiókba:
  /// - Méztéri keret fészekbe (ha passzol a mérete): engedélyezett, de innentől fészekkeret lesz.
  /// - Fészekkeret vagy atkacsapda méztérbe: figyelmeztetés!
  /// - Méreteltérés: figyelmeztetés!
  static FramePlacementCheck evaluatePlacement({
    required String nfcUid,
    BeeFrame? existingFrame,
    required String targetBoxType,
    required String targetBoxSize,
  }) {
    final bool targetIsHoney = targetBoxType == 'honey';
    final bool targetIsBrood = !targetIsHoney;
    final String normTargetSize = normalizeSizeCode(targetBoxSize);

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

  /// Javasolt viaszcsere / kifőzési ciklus években funkció szerint.
  /// Keretetető és anyanevelő esetén 0 (nincs kötelező viaszcsere-határidő).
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

  DateTime get waxCycleReferenceDate =>
      lastRefurbishedAt ?? enteredCirculationAt;

  int get waxAgeDays =>
      DateTime.now().difference(waxCycleReferenceDate).inDays.clamp(0, 99999);

  bool get isRefurbishmentDue {
    if (status == 'selejtezve') return false;
    if (status == 'olvasztasra_var') return true;
    final int years = recommendedWaxCycleYears;
    if (years <= 0) return false;
    return waxAgeDays >= (years * 365);
  }

  /// Hány napja van bent az aktuális kaptárfiókban (ha kaptárban van).
  int? get daysInCurrentBox {
    if (status != 'kaptarban') return null;
    final DateTime ref = placedInBoxAt ?? updatedAt.toLocal();
    return DateTime.now().difference(ref).inDays.clamp(0, 9999);
  }

  /// Szokásos piros-sárga-zöld állapotkódolás ('green' | 'yellow' | 'red' | 'neutral').
  /// - Fészekkeret: <1 év zöld, 1–2 év sárga, >=2 év (vagy olvasztásra vár) piros.
  /// - Atkacsapda (üresen betett hereépíttető, kaptárban): alap 0–12 nap zöld, 13–16 nap sárga,
  ///   17+ nap piros, az időjárás-állomás első 5 napos adatai alapján [-1..+3] nappal korrigálva.
  /// - Atkacsapda (raktárban) / Építtető / Lépesméz (1 éves ciklus): <270 nap zöld, 270–364 nap sárga, >=365 nap piros.
  /// - Méztér / Tartalék / Műlépezett (4 éves ciklus): <3 év zöld, 3–4 év sárga, >=4 év piros.
  /// - Etető / Anyanevelő: 'neutral' (később külön logika).
  String get trafficLightLevel => trafficLightLevelWithOffset();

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

  /// Rövid szöveges állapotleírás a piros-sárga-zöld kódoláshoz.
  String get trafficLightSummary => trafficLightSummaryWithOffset();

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

class FramePlacementCheck {
  final String nfcUid;
  final String frameLabel;
  final bool willConvertHoneyToBrood;
  final bool hasBroodOrTrapInHoneyWarning;
  final bool hasSizeMismatchWarning;
  final String? warningMessage;
  final String? infoMessage;

  const FramePlacementCheck({
    required this.nfcUid,
    required this.frameLabel,
    this.willConvertHoneyToBrood = false,
    this.hasBroodOrTrapInHoneyWarning = false,
    this.hasSizeMismatchWarning = false,
    this.warningMessage,
    this.infoMessage,
  });

  bool get hasWarning =>
      hasBroodOrTrapInHoneyWarning || hasSizeMismatchWarning;
}
