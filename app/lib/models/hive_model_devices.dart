part of '../hive_model.dart';

class StationData {
  final String id;
  final String name;
  LatLng location;
  final double temp;
  final double humidity;
  final double pressure;
  final double uvIndex;
  final double lightLux;
  final double windSpeed;
  final String windDirection;
  final double rainAmount;
  final double batteryVoltage;
  String status; // 'green': Supabase kapcsolat OK, 'red': Nincs kapcsolat
  bool? _isTheftAlarm;
  bool get isTheftAlarm => _isTheftAlarm ?? false;
  set isTheftAlarm(bool v) => _isTheftAlarm = v;

  bool get isOnline => status == 'green';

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

class WatererData {
  final String id;
  final String name;
  LatLng location;
  double waterLevel; // Vízszint % (0.0 - 100.0)
  double waterTemp; // Vízhőmérséklet (°C)
  final double batteryVoltage;
  bool isInterlocked; // Vészleállítás / kézi vagy automata reteszelés
  String? emergencyStopReason;
  String _customStatus;
  bool? _isTheftAlarm;
  bool get isTheftAlarm => _isTheftAlarm ?? false;
  set isTheftAlarm(bool v) => _isTheftAlarm = v;

  String get status {
    if (isTheftAlarm || isInterlocked || _customStatus == 'blinking_red') {
      return 'blinking_red';
    }
    // Fagyveszély: 1.0 °C vagy alatti vízhőmérséklet esetén azonnali vészleállítás és fagyvédelmi jelzés
    if (waterTemp <= 1.0) {
      return 'blinking_red';
    }
    // Kritikus feszültség: 3.3V alatt lemerült akku vészjelzés
    if (batteryVoltage < 3.3) {
      return 'blinking_red';
    }
    if (_customStatus == 'orange') return 'orange';
    if (waterLevel <= 5.0) return 'red'; // Kiszáradt / üres itató
    if (waterLevel < 25.0)
      return 'orange'; // Alacsony szint / utántöltést igényel
    if (waterLevel < 50.0) return 'yellow'; // Közepes szint
    return 'green'; // Optimális szint
  }

  set status(String val) => _customStatus = val;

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

class SyrupPumpData {
  final String id;
  final String name;
  LatLng location;
  double totalPumpedLiters;
  String lastOperationStatus;
  bool isPumpInterlocked; // Villogó piros esetén a szivattyú indítása szigorúan TILTVA
  String? emergencyStopReason;
  List<String> pairedHiveNames;
  double tankLevelPercent; // Valós idejű szenzoros szintmérés (%)
  double tankCapacityLiters; // Tartály névleges összkapacitása (L)
  bool? _isEnabled; // Hot-reload biztos ki/be kapcsoló (alapból BE)
  bool get isEnabled => _isEnabled ?? true;
  set isEnabled(bool v) => _isEnabled = v;
  String _customStatus;
  bool? _isTheftAlarm;
  bool get isTheftAlarm => _isTheftAlarm ?? false;
  set isTheftAlarm(bool v) => _isTheftAlarm = v;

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
// CSALÁDFUNKCIÓ ↔ FIÓK / ZUBEHÖR (KELLÉK) KOMPATIBILITÁSI SZABÁLYRENDSZER
// ============================================================================

class FamilyFunctionBoxMismatch {
  final String functionLabel;
  final String elementLabel;
  final String badgeText;
  final String primaryMessage;
  final String explanation;

  const FamilyFunctionBoxMismatch({
    required this.functionLabel,
    required this.elementLabel,
    required this.badgeText,
    required this.primaryMessage,
    required this.explanation,
  });
}

/// Normalizált családfunkció kategória:
/// 'honey' | 'pollen' | 'propolis' | 'nurse' | 'breeder' | 'drone_breeder' | 'donor' | 'reserve' | 'cull' | 'hans' | 'other'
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
  if (f.contains('apacsalad') || f.contains('herenevel')) {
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
      f.contains('egyesit')) {
    return 'cull';
  }
  return 'other';
}

String getHiveFamilyFunctionLabel(String rawFunc) {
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
      return 'Tartalék / Raj';
    case 'cull':
      return 'Selejt család';
    case 'hans':
      return 'Hans-protokoll (Zárlat)';
    default:
      return rawFunc.trim().isNotEmpty ? rawFunc.trim() : 'Egyedi feladat';
  }
}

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

/// Ellenőrzi, hogy a felhelyezendő / aktiválandó fiók vagy kellék (zubehör) összeillik-e
/// a család aktuális feladatával (`familyFunction`). Ha nem illik össze, részletes
/// méhészeti figyelmeztetést ad vissza; ha megfelelő, `null`-t ad vissza.
FamilyFunctionBoxMismatch? evaluateFamilyFunctionBoxMismatch({
  required HiveData hive,
  required String boxType,
  String boxName = '',
  String? overrideFamilyFunction,
  bool ignoreExistingBroodCheck = false,
}) {
  final String rawFn = overrideFamilyFunction ?? hive.familyFunction;
  final String fnCat = normalizeHiveFamilyFunctionCategory(rawFn);
  final String fnLabel = getHiveFamilyFunctionLabel(rawFn);
  final String rawElemType = canonicalizeHiveElementType(
    boxType,
    rawName: boxName,
  );
  // Ha általános fiókot ('box' / 'half_box') helyezünk fel, a szerepét az anyarács és a Demaree adja!
  final String elemType = (rawElemType == 'box' || rawElemType == 'half_box')
      ? (hive.hasQueenExcluder
            ? (hive.isDemaree ? 'demaree' : 'honey')
            : 'brood_box')
      : rawElemType;
  final String elemLabel = boxName.trim().isNotEmpty
      ? boxName.trim()
      : _defaultElementDisplayName(elemType, boxType);

  // Alapelemek és általánosan használható elemek (aljdeszka, tető, szellőző, kezelőcsík, szöktető)
  // minden családon megengedettek (leszöktetés vagy kezelés melletti szöktető bármely családon használható!)
  if (elemType == 'bottom' ||
      elemType == 'roof' ||
      elemType == 'vent' ||
      elemType == 'treatment_strip' ||
      elemType == 'escapement') {
    return null;
  }

  // Az első (alap) fészekfiók minden családnak létszükséglete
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

  // 1. MÉZTÉRI FIÓK: kizárólag méztermelő családra való!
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

  // 3. ANYARÁCS (ZUBEHÖR): méztermelésnél, tenyész/dajkacsaládnál és Demaree szaporításnál indokolt; apacsaládnál hibás!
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

  // 4. VIRÁGPORGYŰJTŐ (ZUBEHÖR): csak virágporgyűjtő feladatú családon célszerű!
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

  // 4b. PROPOLISZHÁLÓ (ZUBEHÖR): propoliszgyűjtő családon ideális!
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

  // 5. TETŐETETŐ (ZUBEHÖR): méztermelő, propoliszos és selejt családon nem javasolt!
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

  // 6. LÉPÉPÍTŐ FIÓK: dajkacsaládon és selejt családon nem megfelelő!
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

  // 7. SZAPORÍTÓ (DEMAREE) FIÓK: selejt, tartalék és dajkacsaládon nem megfelelő!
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

/// Megkeresi a kaptártornyon MÁR FENN LÉVŐ olyan fiókokat / aktív kellékeket,
/// amelyek ütköznek egy újonnan kiválasztott családfunkcióval (`targetFamilyFunction`).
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
    // Inaktív alj-pollengyűjtő ház (kihúzott ráccsal) és kikapcsolt etető ne riasszon funkcióváltáskor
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

