// Part of hive_detail_sheet.dart managing the roof feeder overview card,
// syrup feeding mode configuration dialog, automated pump activation prompts,
// and ultrasonic level sensor calibration dialog.

part of 'hive_detail_sheet.dart';

/// Syrup feeder UI and calibration extension for [_HiveDetailSheetState].
extension _HiveDetailFeederExt on _HiveDetailSheetState {
  /// Builds a compact status pill combining [CandyIcon] and the localized label
  /// for the given 5-level syrup [status].
  Widget _buildSyrupStatusBadge(String status, {bool isMini = false}) {
    final Color color = getSyrupStatusColor(status);
    final String label = getSyrupStatusLabel(status);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isMini ? 6 : 8,
        vertical: isMini ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: color,
          width: status == 'blinking_red' ? 2 : 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CandyIcon(size: isMini ? 14 : 16, status: status),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: isMini ? 10 : 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  /// Builds the collapsible roof-feeder overview card displaying syrup fill level,
  /// tank pairing status, emergency pump lockout alerts, SZTOJ collision-wait
  /// countdowns, active feeding mode summary, and settings/calibration actions.
  Widget _buildFeederOverviewCard(BuildContext context, HiveData hive) {
    String modeLabel;
    Color modeColor;
    IconData modeIcon;

    // Resolve summary text, badge color, and icon from the hive's current feeding mode.
    if (hive.feedingMode == 'smart_sensor') {
      final bool isOpen = hive.isSmartFeedingAllowedNow();
      modeLabel =
          'Szenzoralapú serkentés: ${hive.feedingPortionLiters.toStringAsFixed(2)}L mikro-adagok | Napnyugta előtt ${hive.feedingStopBeforeSunsetMinutes}p STOP (${isOpen ? "Ablak: AKTÍV" : "Ablak: ZÁRVA (Éjszakai védelem)"})';
      modeColor = isOpen ? Colors.tealAccent : Colors.orangeAccent;
      modeIcon = Icons.sensors;
    } else if (hive.feedingMode == 'auto_stim') {
      modeLabel =
          'Időzített serkentés: max ${hive.feedingMaxLiters.toStringAsFixed(1)} L (${hive.feedingIntervalHours} óránként)';
      modeColor = Colors.cyanAccent;
      modeIcon = Icons.schedule;
    } else if (hive.feedingMode == 'winter_feed') {
      modeLabel =
          'Őszi feletetés: max ${hive.feedingMaxLiters.toStringAsFixed(1)} L${hive.antiRobbing ? " | Rablásvédelem AKTÍV" : ""}';
      modeColor = Colors.lightBlueAccent;
      modeIcon = Icons.ac_unit;
    } else if (hive.feedingMode == 'emergency_feed') {
      modeLabel =
          'Ínségetetés: max ${hive.feedingMaxLiters.toStringAsFixed(1)} L${hive.antiRobbing ? " | Rablásvédelem AKTÍV" : ""}';
      modeColor = Colors.orangeAccent;
      modeIcon = Icons.warning_amber_rounded;
    } else if (hive.feedingMode == 'manual') {
      modeLabel =
          'Kézi feletetés: max ${hive.feedingMaxLiters.toStringAsFixed(1)} L szintfigyeléssel';
      modeColor = Colors.lightBlueAccent;
      modeIcon = Icons.touch_app;
    } else {
      modeLabel = 'Etetés kikapcsolva (szelep lezárva)';
      modeColor = Colors.white54;
      modeIcon = Icons.power_settings_new;
    }

    final double levelPct = hive.feederLevelPercent.clamp(0.0, 100.0);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: _feederExpanded ? 12 : 9,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.lightBlueAccent.withAlpha(_feederExpanded ? 150 : 100),
          width: 1.4,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _toggleSection('feeder'),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      CandyIcon(
                        size: 20,
                        status: hive.feederStatus,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Tetőetető (${levelPct.toInt()}%)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.lightBlueAccent,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                _buildSyrupStatusBadge(hive.feederStatus, isMini: true),
                const SizedBox(width: 4),
                Icon(
                  _feederExpanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: Colors.lightBlueAccent,
                  size: 20,
                ),
              ],
            ),
          ),
          if (_feederExpanded) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  hive.pairedTankId != null
                      ? 'Párosítva: ${hive.pairedTankId} ${hive.isAutoPaired ? "(Auto)" : ""}'
                      : 'Tartály: Keresés auto-párosításkor...',
                  style: TextStyle(
                    color: hive.isAutoPaired
                        ? Colors.tealAccent
                        : Colors.white60,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              HelpBubbleButton(
                title: 'Tetőetető & Szirupadagoló',
                message:
                    'Központi vezetékes sziruptöltő rendszer automatikus szintfigyeléssel, SZTOJ ütközésvédelemmel és szintemelkedési védelemmel.',
                iconColor: Colors.lightBlueAccent,
                size: 14,
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Emergency pump interlock banner: shown when level-rise timeout locks out the pump.
          if (hive.feederStatus == 'blinking_red') ...[
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.withAlpha(40),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.redAccent, width: 2),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.gpp_bad, color: Colors.redAccent, size: 20),
                      SizedBox(width: 6),
                      Text(
                        'VÉSZLEÁLLÍTÁS: Szivattyú TILTVA!',
                        style: TextStyle(
                          color: Colors.redAccent,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    hive.feederStatusMessage ??
                        'Szintemelkedési timeout: nem emelkedik a szirup szintje!',
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: const Size(120, 32),
                      ),
                      onPressed: () {
                        HiveRepository.instance.resetPumpEmergencyInterlock(
                          HiveRepository.instance.syrupPump,
                        );
                        _runSetState(() {});
                      },
                      icon: const Icon(Icons.refresh, size: 14),
                      label: const Text(
                        'Retesz feloldása',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // SZTOJ collision-protection banner: another hive is currently being refilled on the shared line.
          if (hive.sztojRemainingSeconds > 0) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withAlpha(30),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.orangeAccent),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.hourglass_empty,
                    color: Colors.orangeAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'SZTOJ JELZÉS: Várakozás másik kaptár feltöltésére (${hive.sztojRemainingSeconds}s) - Ütközésvédelem aktív.',
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: levelPct / 100.0,
              minHeight: 8,
              backgroundColor: Colors.white12,
              valueColor: AlwaysStoppedAnimation<Color>(
                hive.feederStatus == 'blinking_red'
                    ? Colors.red
                    : (levelPct > 85
                          ? Colors.redAccent
                          : (levelPct < 20
                                ? Colors.orangeAccent
                                : Colors.lightBlueAccent)),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(modeIcon, color: modeColor, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  modeLabel,
                  style: TextStyle(
                    color: modeColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.lightBlueAccent,
                    side: const BorderSide(color: Colors.lightBlueAccent),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () => _openFeederSettingsDialog(context, hive),
                  icon: const Icon(Icons.tune, size: 16),
                  label: const Text(
                    'Adagolás',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.amberAccent,
                    side: const BorderSide(color: Colors.amberAccent),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () => _openFeederCalibrationDialog(context, hive),
                  icon: const Icon(Icons.straighten, size: 16),
                  label: const Text(
                    'Kalibrálás',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
          ],
        ],
      ),
    );
  }

  /// Opens the roof-feeder control dialog to configure feeding mode (`off`,
  /// `smart_sensor`, `auto_stim`, `manual`), dose limits, sunset cutoff,
  /// manual refill requests, and timeout simulation tests.
  void _openFeederSettingsDialog(BuildContext context, HiveData hive) {
    showDialog(
      context: context,
      builder: (ctx) {
        String mode = hive.feedingMode;
        double maxLiters = hive.feedingMaxLiters;
        int intervalHours = hive.feedingIntervalHours;
        int stopSunsetMin = hive.feedingStopBeforeSunsetMinutes;
        double portionLiters = hive.feedingPortionLiters;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: const Color(0xFF1E1E1E),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: Row(
                children: [
                  CandyIcon(
                    size: 26,
                    status: hive.feederStatus,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Tetőetető Vezérlés (${hive.name})',
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 16,
                      ),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2C2C2C),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Tetőetető szintmérés:',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                              Text(
                                '${hive.feederLevelPercent.toInt()}%',
                                style: const TextStyle(
                                  color: Colors.lightBlueAccent,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: hive.feederLevelPercent / 100.0,
                              minHeight: 6,
                              backgroundColor: Colors.white12,
                              color: Colors.lightBlueAccent,
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Túlcsordulás-védelem: 90% felett az adagolás automatikusan leáll.',
                            style: TextStyle(
                              color: Colors.white38,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Adagolási üzemmód:',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Kikapcsolva',
                        style: TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      subtitle: const Text(
                        'Nincs szirupadagolás',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                      value: 'off',
                      groupValue: mode,
                      activeColor: Colors.amber,
                      onChanged: (val) =>
                          setDialogState(() => mode = val ?? 'off'),
                    ),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Szenzoralapú serkentés (Ajánlott)',
                        style: TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: const Text(
                        'Reggeli virgoncságtól folyamatos mikro-adagok, napnyugta előtt 1-2 órával STOP',
                        style: TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                      value: 'smart_sensor',
                      groupValue: mode,
                      activeColor: Colors.tealAccent,
                      onChanged: (val) =>
                          setDialogState(() => mode = val ?? 'smart_sensor'),
                    ),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Időzített serkentés (Fix óránként)',
                        style: TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      subtitle: const Text(
                        'Rendszeres kis adagok (1-6 óránként)',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                      value: 'auto_stim',
                      groupValue: mode,
                      activeColor: Colors.cyanAccent,
                      onChanged: (val) =>
                          setDialogState(() => mode = val ?? 'auto_stim'),
                    ),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Kézi feletetés',
                        style: TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      subtitle: const Text(
                        'Nagyobb adag feletetés szintfigyeléssel',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                      value: 'manual',
                      groupValue: mode,
                      activeColor: Colors.lightBlueAccent,
                      onChanged: (val) =>
                          setDialogState(() => mode = val ?? 'manual'),
                    ),
                    if (mode == 'smart_sensor') ...[
                      const Divider(color: Colors.white24, height: 20),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.teal.withAlpha(25),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.tealAccent.withAlpha(80),
                          ),
                        ),
                        child: const Text(
                          'Szenzorvezérlés: Amikor a méhek reggel megélénkülnek, megkapják a nyitó mikro-adagot. Napközben a lehordás ütemében folyamatosan kapnak kis adagokat, majd napnyugta előtt lezár a szelep, így éjszakára nem marad szirup az etetőben (nulla rablás, nincs erjedés).',
                          style: TextStyle(
                            color: Colors.tealAccent,
                            fontSize: 11,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Egyszeri mikro-adag:',
                            style: TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          Text(
                            '${portionLiters.toStringAsFixed(2)} Liter',
                            style: const TextStyle(
                              color: Colors.tealAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: portionLiters,
                        min: 0.10,
                        max: 0.50,
                        divisions: 8,
                        activeColor: Colors.tealAccent,
                        onChanged: (val) =>
                            setDialogState(() => portionLiters = val),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Napnyugta előtti leállási idő:',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      DropdownButton<int>(
                        value: stopSunsetMin,
                        dropdownColor: const Color(0xFF2C2C2C),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                        isExpanded: true,
                        items: const [
                          DropdownMenuItem(
                            value: 60,
                            child: Text(
                              'Napnyugta előtt 1 órával (60 perc) STOP',
                            ),
                          ),
                          DropdownMenuItem(
                            value: 90,
                            child: Text(
                              'Napnyugta előtt 1.5 órával (90 perc) STOP - Javasolt',
                            ),
                          ),
                          DropdownMenuItem(
                            value: 120,
                            child: Text(
                              'Napnyugta előtt 2 órával (120 perc) STOP',
                            ),
                          ),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            setDialogState(() => stopSunsetMin = val);
                          }
                        },
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Napi maximális keret:',
                            style: TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          Text(
                            '${maxLiters.toStringAsFixed(1)} Liter / nap',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: maxLiters,
                        min: 0.5,
                        max: 3.0,
                        divisions: 10,
                        activeColor: Colors.amberAccent,
                        onChanged: (val) =>
                            setDialogState(() => maxLiters = val),
                      ),
                    ] else if (mode == 'auto_stim') ...[
                      const Divider(color: Colors.white24, height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Egyszeri adag:',
                            style: TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          Text(
                            '${maxLiters.toStringAsFixed(1)} Liter',
                            style: const TextStyle(
                              color: Colors.cyanAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: maxLiters,
                        min: 0.1,
                        max: 2.0,
                        divisions: 19,
                        activeColor: Colors.cyanAccent,
                        onChanged: (val) =>
                            setDialogState(() => maxLiters = val),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Adagolási időköz (Legritkább: 6 óra):',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      DropdownButton<int>(
                        value: intervalHours,
                        dropdownColor: const Color(0xFF2C2C2C),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                        isExpanded: true,
                        items: const [
                          DropdownMenuItem(
                            value: 1,
                            child: Text(
                              '1 óránként (Folyamatos mikro-adag)',
                            ),
                          ),
                          DropdownMenuItem(
                            value: 2,
                            child: Text('2 óránként'),
                          ),
                          DropdownMenuItem(
                            value: 3,
                            child: Text('3 óránként'),
                          ),
                          DropdownMenuItem(
                            value: 4,
                            child: Text('4 óránként'),
                          ),
                          DropdownMenuItem(
                            value: 6,
                            child: Text('6 óránként (Legritkább opció)'),
                          ),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            setDialogState(() => intervalHours = val);
                          }
                        },
                      ),
                    ] else if (mode == 'manual') ...[
                      const Divider(color: Colors.white24, height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Kiadandó egyszeri adag:',
                            style: TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          Text(
                            '${maxLiters.toStringAsFixed(1)} Liter',
                            style: const TextStyle(
                              color: Colors.lightBlueAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: maxLiters,
                        min: 0.5,
                        max: 5.0,
                        divisions: 18,
                        activeColor: Colors.lightBlueAccent,
                        onChanged: (val) =>
                            setDialogState(() => maxLiters = val),
                      ),
                    ],
                    const Divider(color: Colors.white24, height: 24),
                    const Text(
                      'Szerver Utántöltés & Auto-Párosítás:',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor:
                                  hive.feederStatus == 'blinking_red'
                                      ? Colors.grey
                                      : Colors.teal,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            onPressed: hive.feederStatus == 'blinking_red'
                                ? null
                                : () async {
                                    Navigator.pop(ctx);
                                    await HiveRepository.instance
                                        .requestSyrupRefillForHive(
                                          hive,
                                          maxLiters,
                                        );
                                    if (mounted) _runSetState(() {});
                                  },
                            icon: const Icon(Icons.play_arrow, size: 18),
                            label: const Text(
                              'Utántöltés kérése',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.redAccent,
                            side: const BorderSide(color: Colors.redAccent),
                            padding: const EdgeInsets.symmetric(
                              vertical: 10,
                              horizontal: 8,
                            ),
                          ),
                          onPressed: () async {
                            Navigator.pop(ctx);
                            await HiveRepository.instance
                                .requestSyrupRefillForHive(
                                  hive,
                                  maxLiters,
                                  simulateTimeout: true,
                                );
                            if (mounted) _runSetState(() {});
                          },
                          icon: const Icon(Icons.bug_report, size: 16),
                          label: const Text(
                            'Timeout Teszt',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text(
                    'Mégse',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () {
                    // Persist updated feeding parameters to the hive and notify repository listeners.
                    void applySettings() {
                      hive.feedingMode = mode;
                      hive.feedingMaxLiters = maxLiters;
                      hive.feedingIntervalHours = intervalHours;
                      hive.feedingStopBeforeSunsetMinutes = stopSunsetMin;
                      hive.feedingPortionLiters = portionLiters;
                      HiveRepository.instance.updateHiveFeedingSettings(hive);
                      Navigator.pop(ctx);
                      _runSetState(() {});
                      String feedbackText;
                      if (mode == 'smart_sensor') {
                        feedbackText =
                            'Szenzoralapú serkentés aktiválva (${portionLiters.toStringAsFixed(2)}L mikro-adagok, napnyugta előtt ${stopSunsetMin}p STOP).';
                      } else if (mode == 'auto_stim') {
                        feedbackText =
                            'Időzített serkentés: max ${maxLiters.toStringAsFixed(1)}L / ${intervalHours} óránként.';
                      } else if (mode == 'manual') {
                        feedbackText =
                            'Kézi feletetés beállítva: max ${maxLiters.toStringAsFixed(1)}L.';
                      } else {
                        feedbackText =
                            'Etetés kikapcsolva a(z) ${hive.name} kaptáron.';
                      }
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(feedbackText),
                          backgroundColor: Colors.green,
                        ),
                      );
                    }

                    // If an automated mode is chosen while all syrup pumps are off, prompt to enable pumps for auto-pairing.
                    void applyWithSyrupPumpCheck() {
                      final bool isAutoMode =
                          mode != 'off' && mode != 'manual';
                      final repo = HiveRepository.instance;
                      if (isAutoMode && !repo.anySyrupPumpEnabled) {
                        final int pumpCount = repo.allSyrupPumps.length;
                        showDialog<void>(
                          context: ctx,
                          builder: (promptCtx) => AlertDialog(
                            backgroundColor: const Color(0xFF1E293B),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: const BorderSide(
                                color: Colors.amberAccent,
                                width: 1.5,
                              ),
                            ),
                            title: const Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  color: Colors.amberAccent,
                                ),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Szirupadagoló bekapcsolása?',
                                    style: TextStyle(
                                      color: Colors.amberAccent,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            content: Text(
                              pumpCount > 1
                                  ? 'Az automata etetéshez a szirupadagoló ki van kapcsolva.\n\n'
                                        'Bekapcsoljuk a telephely összes ($pumpCount db) szirupadagolóját az automatikus párosításhoz?\n'
                                        'Amint kiderül, melyikre van rákötve a(z) ${hive.name}, a többi automatikusan kikapcsol.'
                                  : 'Az automata etetéshez a szirupadagoló (${repo.syrupPump.name}) jelenleg ki van kapcsolva.\n\n'
                                        'Bekapcsoljuk a szirupadagolót az automatikus párosításhoz és töltéshez?',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                height: 1.4,
                              ),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(promptCtx),
                                child: const Text(
                                  'Mégse',
                                  style: TextStyle(color: Colors.white60),
                                ),
                              ),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.greenAccent,
                                  foregroundColor: Colors.black,
                                ),
                                onPressed: () {
                                  Navigator.pop(promptCtx);
                                  repo.enableAllSyrupPumpsForAutoPairing();
                                  applySettings();
                                },
                                icon: const Icon(Icons.power_settings_new, size: 18),
                                label: const Text(
                                  'Bekapcsolás',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                        );
                        return;
                      }
                      applySettings();
                    }

                    // Guard against feeding syrup while honey supers are mounted (sugar-in-honey risk).
                    if (mode != 'off' && hive.hasHoneySuper) {
                      showFeederHoneyConflictDialog(
                        context: context,
                        hive: hive,
                        conflictType: 'feeding_with_honey',
                        onConfirm: applyWithSyrupPumpCheck,
                      );
                      return;
                    }

                    applyWithSyrupPumpCheck();
                  },
                  child: const Text('Mentés'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// Opens the ultrasonic sensor calibration dialog for setting the 0% (empty)
  /// and 100% (full) distance thresholds in millimeters on [hive].
  void _openFeederCalibrationDialog(BuildContext context, HiveData hive) {
    showDialog(
      context: context,
      builder: (ctx) {
        int emptyMm = hive.feederCalibEmptyMm;
        int fullMm = hive.feederCalibFullMm;
        int simulatedRawMm = hive.feederRawDistanceMm;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            // Convert ultrasonic distance (larger mm = lower liquid) into 0-100% fill level.
            double currentLevel = emptyMm > fullMm
                ? (((emptyMm - simulatedRawMm) / (emptyMm - fullMm)) * 100.0)
                      .clamp(0.0, 100.0)
                : 0.0;

            return AlertDialog(
              backgroundColor: const Color(0xFF1E1E1E),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: const Row(
                children: [
                  Icon(Icons.straighten, color: Colors.amberAccent),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Tetőetető Ultrahang Kalibráció',
                      style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 16,
                      ),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2C2C2C),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Aktuális mért távolság:',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '$simulatedRawMm mm',
                                style: const TextStyle(
                                  color: Colors.lightBlueAccent,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Számított folyadékszint:',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '${currentLevel.toInt()}%',
                                style: TextStyle(
                                  color: currentLevel > 85
                                      ? Colors.redAccent
                                      : (currentLevel < 20
                                            ? Colors.orangeAccent
                                            : Colors.tealAccent),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: currentLevel / 100.0,
                              minHeight: 8,
                              backgroundColor: Colors.white10,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                currentLevel > 85
                                    ? Colors.redAccent
                                    : (currentLevel < 20
                                          ? Colors.orangeAccent
                                          : Colors.tealAccent),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.orange.withAlpha(20),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.orangeAccent.withAlpha(90),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Row(
                                children: [
                                  Icon(
                                    Icons.remove_circle_outline,
                                    color: Colors.orangeAccent,
                                    size: 18,
                                  ),
                                  SizedBox(width: 6),
                                  Text(
                                    '1. ÜRES Állapot (0%)',
                                    style: TextStyle(
                                      color: Colors.orangeAccent,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                              Text(
                                '$emptyMm mm',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'A szenzor és az üres tetőetető aljának mért távolsága.',
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor:
                                        Colors.orange.withAlpha(60),
                                    foregroundColor: Colors.orangeAccent,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                  ),
                                  onPressed: () {
                                    setDialogState(() {
                                      emptyMm = simulatedRawMm;
                                    });
                                  },
                                  icon: const Icon(
                                    Icons.my_location,
                                    size: 14,
                                  ),
                                  label: const Text(
                                    'Aktuális rögzítése',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              IconButton(
                                icon: const Icon(
                                  Icons.remove,
                                  color: Colors.white70,
                                  size: 18,
                                ),
                                onPressed: () => setDialogState(() {
                                  if (emptyMm > fullMm + 10) emptyMm -= 5;
                                }),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.add,
                                  color: Colors.white70,
                                  size: 18,
                                ),
                                onPressed: () =>
                                    setDialogState(() => emptyMm += 5),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.teal.withAlpha(20),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.tealAccent.withAlpha(90),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Row(
                                children: [
                                  Icon(
                                    Icons.check_circle_outline,
                                    color: Colors.tealAccent,
                                    size: 18,
                                  ),
                                  SizedBox(width: 6),
                                  Text(
                                    '2. TELE Állapot (100%)',
                                    style: TextStyle(
                                      color: Colors.tealAccent,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                              Text(
                                '$fullMm mm',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'A szenzor és a maximális folyadékszint távolsága.',
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.teal.withAlpha(60),
                                    foregroundColor: Colors.tealAccent,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                  ),
                                  onPressed: () {
                                    setDialogState(() {
                                      fullMm = simulatedRawMm;
                                    });
                                  },
                                  icon: const Icon(
                                    Icons.my_location,
                                    size: 14,
                                  ),
                                  label: const Text(
                                    'Aktuális rögzítése',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              IconButton(
                                icon: const Icon(
                                  Icons.remove,
                                  color: Colors.white70,
                                  size: 18,
                                ),
                                onPressed: () => setDialogState(() {
                                  if (fullMm > 15) fullMm -= 5;
                                }),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.add,
                                  color: Colors.white70,
                                  size: 18,
                                ),
                                onPressed: () => setDialogState(() {
                                  if (fullMm < emptyMm - 10) fullMm += 5;
                                }),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text(
                    'Mégse',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () {
                    hive.feederCalibEmptyMm = emptyMm;
                    hive.feederCalibFullMm = fullMm;
                    hive.feederLevelPercent = currentLevel;
                    HiveRepository.instance.updateHiveFeedingSettings(hive);
                    Navigator.pop(ctx);
                    _runSetState(() {});
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Tetőetető kalibráció elmentve (${hive.name}): Üres = $emptyMm mm, Tele = $fullMm mm (Szint: ${currentLevel.toInt()}%)',
                        ),
                        backgroundColor: Colors.green,
                      ),
                    );
                  },
                  child: const Text('Kalibráció Mentése'),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
