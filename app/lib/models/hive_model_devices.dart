// Part of the hive domain library (`hive_model.dart`).
// Defines auxiliary apiary hardware device models (`StationData`, `WatererData`,
// `SyrupPumpData`) and the beekeeping rule engine that validates compatibility
// between a colony's `familyFunction` and hive boxes or accessories (Zubehör).

part of '../hive_model.dart';

/// Represents a field weather & environmental monitoring station in the apiary.
class StationData {
  /// Unique station identifier (e.g., `'WEATHER_01'`).
  final String id;

  /// Human-readable station display name.
  final String name;

  /// GPS coordinates on the apiary map.
  LatLng location;

  /// Ambient air temperature in °C.
  final double temp;

  /// Relative ambient humidity percentage (`0–100`).
  final double humidity;

  /// Atmospheric pressure in hPa.
  final double pressure;

  /// Solar UV index.
  final double uvIndex;

  /// Ambient illuminance in Lux (used for bee-flight and feeder daylight windows).
  final double lightLux;

  /// Measured wind speed in m/s.
  final double windSpeed;

  /// Compass wind direction label.
  final String windDirection;

  /// Accumulated rainfall in millimeters.
  final double rainAmount;

  /// Station battery voltage in Volts.
  final double batteryVoltage;

  /// Connection status (`'green'` = Supabase connected, `'red'` = offline).
  String status;

  // Hot-reload-safe backing field for anti-theft / tamper alarm state.
  bool? _isTheftAlarm;

  /// Whether the station's anti-theft/tamper alarm is currently triggered.
  bool get isTheftAlarm => _isTheftAlarm ?? false;
  set isTheftAlarm(bool v) => _isTheftAlarm = v;

  /// Whether the station is currently reporting online (`status == 'green'`).
  bool get isOnline => status == 'green';

  /// Creates a [StationData] snapshot.
  StationData({
    required this.id,
    required this.name,
    required this.location,
    required this.temp,
    required this.humidity,
    required this.pressure,
    required this.uvIndex,
    required this.lightLux,
    required this.windSpeed,
    required this.windDirection,
    required this.rainAmount,
    required this.batteryVoltage,
    this.status = 'green',
  });
}

/// Represents a smart apiary waterer station with water-level, freeze-risk,
/// battery-voltage, and safety-interlock monitoring.
class WatererData {
  /// Unique waterer device identifier.
  final String id;

  /// Human-readable waterer display name.
  final String name;

  /// GPS coordinates on the apiary map.
  LatLng location;

  /// Remaining water level percentage (`0.0–100.0`).
  double waterLevel;

  /// Measured water temperature in °C.
  double waterTemp;

  /// Waterer battery voltage in Volts.
  final double batteryVoltage;

  /// Emergency stop / manual or automatic safety interlock flag.
  bool isInterlocked;

  /// Optional reason explaining why the waterer was interlocked.
  String? emergencyStopReason;

  // Backing field for explicit status overrides (e.g., `'orange'`, `'blinking_red'`).
  String _customStatus;

  // Hot-reload-safe backing field for anti-theft / tamper alarm state.
  bool? _isTheftAlarm;

  /// Whether the waterer's anti-theft/tamper alarm is triggered.
  bool get isTheftAlarm => _isTheftAlarm ?? false;
  set isTheftAlarm(bool v) => _isTheftAlarm = v;

  /// Computes the effective alarm/fill status code (`'blinking_red'`, `'red'`,
  /// `'orange'`, `'yellow'`, or `'green'`) prioritizing safety interlocks,
  /// freeze hazards (`<= 1.0 °C`), and critical battery (`< 3.3 V`).
  String get status {
    if (isTheftAlarm || isInterlocked || _customStatus == 'blinking_red') {
      return 'blinking_red';
    }
    // Freeze hazard: at <= 1.0 °C, trigger immediate emergency stop and freeze alert.
    if (waterTemp <= 1.0) {
      return 'blinking_red';
    }
    // Critical battery: below 3.3 V triggers a low-battery emergency alert.
    if (batteryVoltage < 3.3) {
      return 'blinking_red';
    }
    if (_customStatus == 'orange') return 'orange';
    if (waterLevel <= 5.0) return 'red'; // Dry / empty waterer
    if (waterLevel < 25.0)
      return 'orange'; // Low level / refill needed soon
    if (waterLevel < 50.0) return 'yellow'; // Medium level
    return 'green'; // Optimal water level
  }

  set status(String val) => _customStatus = val;

  /// Creates a [WatererData] snapshot.
  WatererData({
    required this.id,
    required this.name,
    required this.location,
    required this.waterLevel,
    required this.waterTemp,
    required this.batteryVoltage,
    String status = 'green',
    this.isInterlocked = false,
    this.emergencyStopReason,
  }) : _customStatus = status;
}

/// Represents a centralized syrup pump & tank assembly serving paired hives.
class SyrupPumpData {
  /// Unique pump/tank identifier.
  final String id;

  /// Human-readable pump/tank display name.
  final String name;

  /// GPS coordinates on the apiary map.
  LatLng location;

  /// Cumulative syrup volume pumped in liters.
  double totalPumpedLiters;

  /// Human-readable status of the most recent pumping or SZTOJ operation.
  String lastOperationStatus;

  /// Safety interlock flag; when `true` (blinking red), starting the pump is strictly forbidden.
  bool isPumpInterlocked;

  /// Optional reason explaining why the pump is interlocked.
  String? emergencyStopReason;

  /// Names of hives currently paired with this syrup tank.
  List<String> pairedHiveNames;

  /// Real-time sensor-measured syrup tank fill percentage (`0.0–100.0`).
  double tankLevelPercent;

  /// Nominal total syrup tank capacity in liters.
  double tankCapacityLiters;

  // Hot-reload-safe power toggle (defaults to enabled).
  bool? _isEnabled;

  /// Whether the syrup pump is enabled (`true` by default).
  bool get isEnabled => _isEnabled ?? true;
  set isEnabled(bool v) => _isEnabled = v;

  // Backing field for explicit status overrides (e.g., `'orange'`, `'blinking_red'`).
  String _customStatus;

  // Hot-reload-safe backing field for anti-theft / tamper alarm state.
  bool? _isTheftAlarm;

  /// Whether the syrup pump's anti-theft/tamper alarm is triggered.
  bool get isTheftAlarm => _isTheftAlarm ?? false;
  set isTheftAlarm(bool v) => _isTheftAlarm = v;

  /// Computes the effective pump status (`'blinking_red'`, `'off'`, `'red'`,
  /// `'orange'`, `'yellow'`, or `'green'`), preserving active SZTOJ/dosing
  /// `'orange'` state when applicable.
  String get status {
    if (isTheftAlarm) return 'blinking_red';
    if (!isEnabled) return 'off';
    if (isPumpInterlocked || _customStatus == 'blinking_red') {
      return 'blinking_red';
    }
    if (_customStatus == 'orange' &&
        (lastOperationStatus.contains('SZTOJ') ||
            lastOperationStatus.contains('Adagolás'))) {
      return 'orange';
    }
    if (tankLevelPercent <= 5.0) return 'red';
    if (tankLevelPercent < 20.0) return 'orange';
    if (tankLevelPercent < 50.0) return 'yellow';
    return 'green';
  }

  set status(String val) => _customStatus = val;

  /// Creates a [SyrupPumpData] snapshot.
  SyrupPumpData({
    required this.id,
    required this.name,
    required this.location,
    required this.totalPumpedLiters,
    required this.lastOperationStatus,
    String status = 'green',
    this.isPumpInterlocked = false,
    this.emergencyStopReason,
    List<String>? pairedHiveNames,
    this.tankLevelPercent = 88.0,
    this.tankCapacityLiters = 100.0,
  }) : _customStatus = status,
       pairedHiveNames = pairedHiveNames ?? [];
}

// ============================================================================
// FAMILY FUNCTION <-> BOX / ZUBEHÖR (ACCESSORY) COMPATIBILITY RULESET
// ============================================================================

/// Describes an apicultural incompatibility between a colony's assigned
/// `familyFunction` and a box or accessory installed (or about to be placed).
class FamilyFunctionBoxMismatch {
  /// Display label of the colony's assigned function.
  final String functionLabel;

  /// Display label of the conflicting box or accessory.
  final String elementLabel;

  /// Compact badge summary combining the colony function and element.
  final String badgeText;

  /// Primary warning headline shown to the beekeeper.
  final String primaryMessage;

  /// Detailed apicultural rationale explaining why the combination is discouraged.
  final String explanation;

  /// Creates an immutable [FamilyFunctionBoxMismatch] warning descriptor.
  const FamilyFunctionBoxMismatch({
    required this.functionLabel,
    required this.elementLabel,
    required this.badgeText,
    required this.primaryMessage,
    required this.explanation,
  });
}

/// Normalizes a raw colony function string into a canonical category key:
/// `'honey' | 'pollen' | 'propolis' | 'nurse' | 'breeder' | 'drone_breeder' | 'donor' | 'reserve' | 'cull' | 'hans' | 'other'`.
String normalizeHiveFamilyFunctionCategory(String rawFunc) {
  final f = _normalizeBoxToken(rawFunc);
  if (f.isEmpty ||
      f == 'mez' ||
      f == 'gyujto_mez' ||
      f.contains('meztermel') ||
      f.contains('gyujto')) {
    return 'honey';
  }
  if (f.contains('hans')) return 'hans';
  if (f.contains('pollen') || f.contains('viragpor')) return 'pollen';
  if (f.contains('propolisz')) return 'propolis';
  if (f.contains('dajka') ||
      f.contains('starter') ||
      f.contains('pempo') ||
      f.contains('anyanevel')) {
    return 'nurse';
  }
  if (f == 'apa' || f.contains('apacsalad') || f.contains('herenevel')) {
    return 'drone_breeder';
  }
  if (f.contains('donor')) return 'donor';
  if (f.contains('torzs') || f == 'anya' || f.contains('anyacsalad')) {
    return 'breeder';
  }
  if (f.contains('tartalek') || f == 'raj' || f.contains('szaporulat')) {
    return 'reserve';
  }
  if (f.contains('selejt') ||
      f.contains('felszamol') ||
      f.contains('egyesit') ||
      f.contains('szezon')) {
    return 'cull';
  }
  return 'other';
}

/// Returns the localized Hungarian display label for a raw colony function string.
String getHiveFamilyFunctionLabel(String rawFunc) {
  final String norm = _normalizeBoxToken(rawFunc);
  if (norm == 'starter') return 'Starter család';
  if (norm == 'anya' || norm.contains('torzs') || norm.contains('anyacsalad')) {
    return 'Anyacsalád (Tenyész)';
  }
  if (norm.contains('demaree') || norm == 'szaporitas_demaree') {
    return 'Szaporítás (Demaree)';
  }
  if (norm.contains('mehmereg')) return 'Méhméreg-termelés';
  if (norm == 'anyacsere') return 'Anyacsere (Megszüntetés)';
  if (norm == 'egyesites_most' ||
      (norm.contains('egyesit') && norm.contains('most'))) {
    return 'Egyesítés (Most)';
  }
  if (norm == 'egyesites_szezon_vegen' ||
      norm.contains('egyesit') ||
      norm.contains('szezon')) {
    return 'Egyesítés (Szezon végén)';
  }

  switch (normalizeHiveFamilyFunctionCategory(rawFunc)) {
    case 'honey':
      return 'Méztermelés';
    case 'pollen':
      return 'Virágporgyűjtés';
    case 'propolis':
      return 'Propolisztermelés';
    case 'nurse':
      return 'Dajkacsalád / Anyanevelés';
    case 'breeder':
      return 'Törzscsalád (Tenyészanyag)';
    case 'drone_breeder':
      return 'Apacsalád (Herenevelés)';
    case 'donor':
      return 'Donor család';
    case 'reserve':
      return 'Tartalék';
    case 'cull':
      return 'Selejt család';
    case 'hans':
      return 'Hans-protokoll (Zárlat)';
    default:
      return rawFunc.trim().isNotEmpty ? rawFunc.trim() : 'Egyedi feladat';
  }
}

/// Canonical top-level colony function group names (`'Termelés'`, `'Szaporítás'`, `'Tartalék'`, `'Megszüntet'`).
const List<String> kHiveFunctionGroupNames = <String>[
  'Termelés',
  'Szaporítás',
  'Tartalék',
  'Megszüntet',
];

/// Resolves the canonical sub-function ID (`'méz'`, `'pollen'`, `'propolisz'`,
/// `'méhméreg'`, `'dajka'`, `'starter'`, `'anya'`, `'apa'`, `'tartalék'`,
/// `'selejt'`, `'anyacsere'`, `'egyesites_most'`, `'egyesites_szezon_vegen'`,
/// or `'Hans'`) for [hive].
String resolveHiveSubFunctionId(HiveData hive) {
  final String raw = hive.familyFunction.trim();
  final String norm = _normalizeBoxToken(raw);
  final String cat = normalizeHiveFamilyFunctionCategory(raw);

  if (hive.isQuarantined || cat == 'hans') return 'Hans';
  if (norm == 'anyacsere' || hive.isQueenReplacementActive) return 'anyacsere';
  if (norm == 'egyesites_most' ||
      (norm.contains('egyesit') && norm.contains('most'))) {
    return 'egyesites_most';
  }
  if (norm == 'egyesites_szezon_vegen' ||
      norm.contains('egyesit') ||
      norm.contains('szezon')) {
    return 'egyesites_szezon_vegen';
  }
  if (cat == 'cull') return 'selejt';
  if (norm == 'starter') return 'starter';
  if (cat == 'nurse') return 'dajka';
  if (cat == 'breeder') return 'anya';
  if (cat == 'drone_breeder') return 'apa';
  if (cat == 'reserve' || cat == 'donor') return 'tartalék';
  if (cat == 'propolis' || hive.hasPropolisGrid) return 'propolisz';
  if (cat == 'pollen' || hive.hasActivePollenTrap) return 'pollen';
  if (norm.contains('mehmereg')) return 'méhméreg';
  return 'méz';
}

/// Resolves which of the 4 top-level colony function groups (`'Termelés'`,
/// `'Szaporítás'`, `'Tartalék'`, `'Megszüntet'`) [hive] currently belongs to.
String resolveHiveFamilyFunctionGroup(HiveData hive) {
  switch (resolveHiveSubFunctionId(hive)) {
    case 'Hans':
    case 'anyacsere':
    case 'selejt':
    case 'egyesites_most':
    case 'egyesites_szezon_vegen':
      return 'Megszüntet';
    case 'dajka':
    case 'starter':
    case 'anya':
    case 'apa':
      return 'Szaporítás';
    case 'tartalék':
      return 'Tartalék';
    case 'méz':
    case 'pollen':
    case 'propolisz':
    case 'méhméreg':
    default:
      return 'Termelés';
  }
}

/// Canonicalizes heterogeneous box/accessory type strings and display names
/// (including numeric legacy codes and Hungarian variants) into standard keys.
String canonicalizeHiveElementType(String rawType, {String rawName = ''}) {
  final t = _normalizeBoxToken(rawType);
  final n = _normalizeBoxToken(rawName);
  if (t == 'bottom' || t == '15' || t.contains('alj') || n.contains('alj')) {
    return 'bottom';
  }
  if (t == 'escapement' ||
      t == '13' ||
      t.contains('szoktet') ||
      n.contains('szoktet')) {
    return 'escapement';
  }
  if (t == 'feeder' ||
      t == 'roof_feeder' ||
      t == 'tetoeteto' ||
      t == '10' ||
      t.contains('etet') ||
      n.contains('etet')) {
    return 'feeder';
  }
  if (t == 'pollen_trap' ||
      t == '11' ||
      t.contains('pollen') ||
      t.contains('viragpor') ||
      n.contains('pollen') ||
      n.contains('viragpor')) {
    return 'pollen_trap';
  }
  if (t == 'propolis_grid' ||
      t == 'propolis' ||
      t == '14' ||
      t.contains('propolisz') ||
      n.contains('propolisz')) {
    return 'propolis_grid';
  }
  if (t == 'queen_excluder' ||
      t.contains('anyaracs') ||
      t.contains('excluder') ||
      n.contains('anyaracs') ||
      n.contains('excluder')) {
    return 'queen_excluder';
  }
  if (t == 'vent' ||
      t == '12' ||
      t.contains('szelloz') ||
      n.contains('szelloz')) {
    return 'vent';
  }
  if (t == 'treatment_strip' || t.contains('strip') || t.contains('kezel')) {
    return 'treatment_strip';
  }
  if (t == 'roof' ||
      t == 'dekli' ||
      t == 'fedo' ||
      n == 'teto' ||
      n.contains('dekli') ||
      (t.contains('teto') && !t.contains('szoktet') && !t.contains('etet')) ||
      (n.contains('teto') && !n.contains('szoktet') && !n.contains('etet'))) {
    return 'roof';
  }
  if (t == 'comb_builder' || t.contains('lepepit') || n.contains('lepepit')) {
    return 'comb_builder';
  }
  if (t == 'demaree' ||
      t.contains('szaporit') ||
      n.contains('szaporit') ||
      n.contains('demaree')) {
    return 'demaree';
  }
  if (t == 'brood_box' ||
      t == 'broodbox' ||
      t == 'nest' ||
      t == '8' ||
      t.contains('feszek') ||
      n.contains('feszek')) {
    return 'brood_box';
  }
  if (t == 'honey' || t == '9' || t.contains('mez') || n.contains('mez')) {
    return 'honey';
  }
  return t;
}

// Resolves a default localized element label when the caller provides no boxName.
String _defaultElementDisplayName(String canonicalType, String fallback) {
  switch (canonicalType) {
    case 'honey':
      return 'Méztéri fiók';
    case 'brood_box':
      return 'Plusz fészekfiók';
    case 'comb_builder':
      return 'Lépépítő fiók';
    case 'demaree':
      return 'Szaporító (Demaree) fiók';
    case 'feeder':
      return 'Tetőetető';
    case 'escapement':
      return 'Méhszöktető';
    case 'queen_excluder':
      return 'Anyarács';
    case 'pollen_trap':
      return 'Virágporgyűjtő';
    case 'propolis_grid':
      return 'Propoliszháló';
    default:
      return fallback.trim().isNotEmpty ? fallback.trim() : canonicalType;
  }
}

/// Checks whether a box or accessory (`boxType`/`boxName`) being placed or
/// activated is compatible with the colony's current `familyFunction` (or
/// [overrideFamilyFunction] during a function-change preview).
///
/// Returns a detailed [FamilyFunctionBoxMismatch] if incompatible, or `null`
/// if permitted. Setting [ignoreExistingBroodCheck] treats `brood_box` as an
/// additional brood box even when inspecting existing tower elements.
FamilyFunctionBoxMismatch? evaluateFamilyFunctionBoxMismatch({
  required HiveData hive,
  required String boxType,
  String boxName = '',
  String? overrideFamilyFunction,
  bool ignoreExistingBroodCheck = false,
}) {
  final String rawFn = overrideFamilyFunction ?? hive.familyFunction;
  final String normFn = _normalizeBoxToken(rawFn);
  // End-of-season uniting/decommissioning ('egyesites_szezon_vegen' / 'szezon végén'):
  // the colony continues normal seasonal operation until autumn uniting, so queen
  // excluders and any mounted supers/extra boxes are completely irrelevant.
  if (normFn == 'egyesites_szezon_vegen' || normFn.contains('szezon')) {
    return null;
  }
  final String fnCat = normalizeHiveFamilyFunctionCategory(rawFn);
  final String fnLabel = getHiveFamilyFunctionLabel(rawFn);
  final String rawElemType = canonicalizeHiveElementType(
    boxType,
    rawName: boxName,
  );
  // For generic frame boxes ('box' / 'half_box'), infer the actual role from queen excluder & Demaree state.
  final String elemType = (rawElemType == 'box' || rawElemType == 'half_box')
      ? (hive.hasQueenExcluder
            ? (hive.isDemaree ? 'demaree' : 'honey')
            : 'brood_box')
      : rawElemType;
  final String elemLabel = boxName.trim().isNotEmpty
      ? boxName.trim()
      : _defaultElementDisplayName(elemType, boxType);

  // Universal base/utility elements (bottom board, roof, vent, treatment strips, bee escape)
  // are permitted on every colony regardless of role.
  if (elemType == 'bottom' ||
      elemType == 'roof' ||
      elemType == 'vent' ||
      elemType == 'treatment_strip' ||
      elemType == 'escapement') {
    return null;
  }

  // The primary brood box is mandatory for all colonies; only warn on adding extra brood boxes to cull colonies.
  if (elemType == 'brood_box') {
    final bool hasBroodAlready =
        ignoreExistingBroodCheck ||
        hive.boxes.any(
          (b) =>
              canonicalizeHiveElementType(b.type, rawName: b.name) ==
              'brood_box',
        );
    if (!hasBroodAlready) return null;
    if (fnCat == 'cull') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: $fnLabel • Elem: $elemLabel',
        primaryMessage: 'Selejtezésre kijelölt család fészkét nem javasolt plusz fészekfiókkal bővíteni!',
        explanation: 'A selejt család feladata a felszámolás / más családok felerősítése. A fészek bővítése széthúzza a népet és megnehezíti az egyesítést.',
      );
    }
    return null;
  }

  // 1. HONEY SUPER: only appropriate for honey-producing colonies.
  if (elemType == 'honey') {
    if (fnCat == 'honey') return null;

    String explanation;
    switch (fnCat) {
      case 'pollen':
        explanation = 'A virágporgyűjtő családon a pollenrács lelassítja a forgalmat és visszafogja a nektárbehordást. A méztér üresen maradhat és feleslegesen hűti a fészket.';
        break;
      case 'propolis':
        explanation = 'A propolisztermelő család feladata a propoliszrács beépítése, nem az áruméz gyűjtése. A méztéri fiók elvonja a méheket a propoliszgyűjtéstől.';
        break;
      case 'nurse':
        explanation = 'A dajka- / anyanevelő családot sűrített fészekben, folyamatos serkentő etetés mellett kell tartani az anyabölcsők bőséges pempőzéséhez. A méztér lehűti a fészket, elvonja a dajkaméheket, és a serkentő szirup is bekerülne a lépekbe!';
        break;
      case 'breeder':
      case 'drone_breeder':
      case 'donor':
        explanation =
            'A(z) $fnLabel feladata a tenyészanyag, fias keretek vagy életképes herék biztosítása, nem pedig az áruméz-termelés. A méztéri terhelés kimeríti a családot.';
        break;
      case 'reserve':
        explanation = 'A tartalék / fejlődő raj feladata a saját fészek kiépítése és megerősödése. A korán felrakott méztér lehűti a fiasítást és megtöri a fejlődést.';
        break;
      case 'cull':
        explanation = 'A selejt család felszámolásra vagy más családok erősítésére vár, nem méztermelésre.';
        break;
      default:
        explanation =
            'Ennek a családnak "$fnLabel" a beállított feladata, nem a méztermelés, ezért a méztéri fiók nem illeszkedik a technológiához.';
    }

    return FamilyFunctionBoxMismatch(
      functionLabel: fnLabel,
      elementLabel: elemLabel,
      badgeText: 'Nem méztermelő család ($fnLabel) • Elem: $elemLabel',
      primaryMessage:
          'Ennek a családnak nem a méztermelés a feladata ($fnLabel) – méztéri fiók felhelyezése nem javasolt!',
      explanation: explanation,
    );
  }

  // 3. QUEEN EXCLUDER (ZUBEHÖR): valid for honey, breeder/nurse, reserve, and Demaree; fatal for drone breeders.
  if (elemType == 'queen_excluder') {
    if (hive.isDemaree ||
        fnCat == 'honey' ||
        fnCat == 'nurse' ||
        fnCat == 'breeder' ||
        fnCat == 'donor' ||
        fnCat == 'reserve') {
      return null;
    }
    if (fnCat == 'drone_breeder') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Apacsalád (Herenevelés) • Kellék: Anyarács',
        primaryMessage: 'Apacsaládra tilos anyarácsot helyezni – a herék beszorulnak és elpusztulnak a rácsban!',
        explanation: 'Az apacsalád feladata az erős, párzóképes herék nevelése és szabad kirepülése. Az anyarács nyílásain a herék nem férnek át, tömegesen fennakadnak és elzárják a rácsot!',
      );
    }
    return FamilyFunctionBoxMismatch(
      functionLabel: fnLabel,
      elementLabel: elemLabel,
      badgeText: 'Család feladata: $fnLabel • Kellék: Anyarács',
      primaryMessage: 'A(z) "$fnLabel" feladathoz nem szükséges anyarács!',
      explanation: 'Méztér vagy anyás bölcsődajkálás nélkül az anyarács feleslegesen kopasztja a méhek szárnyát és lassítja a közlekedést a kaptárban.',
    );
  }

  // 4. POLLEN TRAP (ZUBEHÖR): only advisable on dedicated pollen-harvesting colonies.
  if (elemType == 'pollen_trap') {
    if (fnCat == 'pollen') return null;

    String explanation;
    if (fnCat == 'honey') {
      explanation = 'Ennek a családnak a méztermelés a feladata! A pollengyűjtő rács lefékezi a hordó méhek kijárását és érezhetően csökkenti a mézhozamot.';
    } else if (fnCat == 'nurse' ||
        fnCat == 'breeder' ||
        fnCat == 'drone_breeder' ||
        fnCat == 'donor') {
      explanation =
          'A(z) $fnLabel számára létfontosságú a zavartalan, bőséges virágpor-ellátás (méhpempő-termelés, intenzív fiasítás és herenevelés). A fehérje elvonása súlyos minőségromlást okoz!';
    } else {
      explanation =
          'Ennek a családnak "$fnLabel" a feladata, nem a virágportermelés. A pollengyűjtő elvonja a fejlődéshez szükséges fehérjét és akadályozza a kijárást.';
    }

    return FamilyFunctionBoxMismatch(
      functionLabel: fnLabel,
      elementLabel: elemLabel,
      badgeText: 'Család feladata: $fnLabel • Kellék: Virágporgyűjtő',
      primaryMessage:
          'Ennek a családnak nem a virágporgyűjtés a feladata ($fnLabel)!',
      explanation: explanation,
    );
  }

  // 4b. PROPOLIS GRID (ZUBEHÖR): intended for propolis-harvesting colonies.
  if (elemType == 'propolis_grid') {
    if (fnCat == 'propolis') return null;
    return FamilyFunctionBoxMismatch(
      functionLabel: fnLabel,
      elementLabel: elemLabel,
      badgeText: 'Család feladata: $fnLabel • Kellék: Propoliszháló',
      primaryMessage:
          'Ennek a családnak jelenleg nem a propoliszgyűjtés a feladata ($fnLabel)!',
      explanation:
          'A propoliszháló felhelyezésekor a család feladata automatikusan Propolisztermelésre vált, ha megerősíted.',
    );
  }

  // 5. ROOF FEEDER (ZUBEHÖR): discouraged on honey-production, propolis, and cull colonies.
  if (elemType == 'feeder') {
    if (fnCat == 'honey') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: Méztermelés • Kellék: Tetőetető',
        primaryMessage:
            'Méztermelő családra tetőetető felhelyezése nem javasolt!',
        explanation: 'Méztermelés feladatnál a cukorszirup-etetés veszélyezteti az áruméz tisztaságát (bekeveredés / hamisítás kockázata). Serkentő etetés előtt állítsd át a család feladatát és vedd le a méztereket!',
      );
    }
    if (fnCat == 'propolis') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: Propolisztermelés • Kellék: Tetőetető',
        primaryMessage: 'Propolisztermelő családon a tetőetető rontja a propolisz tisztaságát!',
        explanation: 'Szirupetetés hatására a méhek viasztermelésbe kezdenek, és tiszta propolisz helyett viasszal építik be a propoliszrácsot.',
      );
    }
    if (fnCat == 'cull') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: Selejt család • Kellék: Tetőetető',
        primaryMessage: 'Selejtezésre kijelölt családra nem javasolt külön tetőetetőt tenni!',
        explanation: 'A selejt család felszámolásra / egyesítésre vár; a szirupkészletet érdemesebb a megtartandó termelő és tartalék családoknak adni.',
      );
    }
    return null;
  }

  // 6. COMB BUILDER BOX: unsuitable for nurse and cull colonies.
  if (elemType == 'comb_builder') {
    if (fnCat == 'nurse') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: $fnLabel • Elem: Lépépítő fiók',
        primaryMessage: 'Dajka- / anyanevelő családra nem javasolt lépépítő fiókot helyezni!',
        explanation: 'A dajkacsalád fiatal méheinek minden energiáját a méhpempő termelésére és az anyabölcsők gondozására kell fordítaniuk, nem pedig egy egész fióknyi műlép kiépítésére.',
      );
    }
    if (fnCat == 'cull') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: Selejt család • Elem: Lépépítő fiók',
        primaryMessage:
            'Selejt családdal nem célszerű új lépépítő fiókot építtetni!',
        explanation: 'A selejtezésre kijelölt család építőereje gyenge vagy egyenetlen (sok sejthiba / hereépítmény keletkezhet).',
      );
    }
    return null;
  }

  // 7. DEMAREE PROPAGATION BOX: unsuitable for cull, reserve/swarm, and active nurse colonies.
  if (elemType == 'demaree') {
    if (fnCat == 'cull') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: Selejt család • Elem: Szaporító (Demaree)',
        primaryMessage: 'Selejt családról nem szabad szaporítani (Demaree fiók nem javasolt)!',
        explanation: 'A selejtezésre kijelölt család gyenge vagy kedvezőtlen tulajdonságait tilos szaporítással továbbörökíteni az állományban.',
      );
    }
    if (fnCat == 'reserve') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: $fnLabel • Elem: Szaporító (Demaree)',
        primaryMessage:
            'Tartalék / fejlődő rajra Demaree szaporító fiók még nem való!',
        explanation: 'A tartalék család feladata a saját megerősödése; a fészek kettéosztása (Demaree) csak erős, kifejlett családokon alkalmazható biztonságosan.',
      );
    }
    if (fnCat == 'nurse') {
      return FamilyFunctionBoxMismatch(
        functionLabel: fnLabel,
        elementLabel: elemLabel,
        badgeText: 'Család feladata: $fnLabel • Elem: Szaporító (Demaree)',
        primaryMessage:
            'Aktív dajkacsaládon a Demaree-fiók megbontja a dajkanépességet!',
        explanation: 'Az anyabölcsők sikeres neveléséhez koncentrált, tömör dajkanépességre van szükség, nem megosztott fészekre.',
      );
    }
    return null;
  }

  return null;
}

/// Scans all boxes and active accessories currently installed on [hive] to find
/// any elements that would conflict with switching to [targetFamilyFunction].
/// Deduplicates warnings per canonical element type and skips inactive pollen
/// traps, disabled feeders, and the primary brood box.
List<FamilyFunctionBoxMismatch> findExistingTowerMismatchesForFunction(
  HiveData hive,
  String targetFamilyFunction,
) {
  final List<FamilyFunctionBoxMismatch> mismatches = [];
  final Set<String> seenElemTypes = {};
  bool seenFirstBrood = false;

  for (final box in hive.boxes) {
    final String elemType = canonicalizeHiveElementType(
      box.type,
      rawName: box.name,
    );
    if (elemType == 'brood_box' && !seenFirstBrood) {
      seenFirstBrood = true;
      continue;
    }
    // Inactive pollen trap drawers (grid pulled out) and turned-off feeders should not alert on role change.
    if (elemType == 'pollen_trap' && !box.isActive) continue;
    if (elemType == 'feeder' && hive.feedingMode == 'off') continue;
    if (seenElemTypes.contains(elemType)) continue;

    final mismatch = evaluateFamilyFunctionBoxMismatch(
      hive: hive,
      boxType: box.type,
      boxName: box.name,
      overrideFamilyFunction: targetFamilyFunction,
      ignoreExistingBroodCheck: elemType == 'brood_box',
    );
    if (mismatch != null) {
      seenElemTypes.add(elemType);
      mismatches.add(mismatch);
    }
  }
  return mismatches;
}

