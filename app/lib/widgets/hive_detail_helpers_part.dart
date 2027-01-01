// Shared UI helper methods for HiveDetailSheet.
// Provides confirmation dialogs for bee-escapement and cleaning supers,
// overnight countdown badges, box display-name/icon/border resolution, and
// colony-function badge rendering.

part of 'hive_detail_sheet.dart';

/// UI formatting, status badge, and confirmation dialog helpers for [_HiveDetailSheetState].
extension _HiveDetailHelpers on _HiveDetailSheetState {
  /// Prompts the user to confirm completing bee escapement, then removes the
  /// escapement board and all boxes stacked above it via [repository].
  void _showFinishEscapementConfirmation(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    // Count non-roof boxes positioned above the escapement board.
    final int escapementIndex = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    int superCount = 0;
    if (escapementIndex != -1) {
      for (int i = escapementIndex + 1; i < hive.boxes.length; i++) {
        final b = hive.boxes[i];
        if (!isRoofBox(b)) {
          superCount++;
        }
      }
    }

    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.check_circle, color: Colors.tealAccent, size: 22),
            SizedBox(width: 8),
            Text(
              'Szöktetés kész',
              style: TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          'Biztosan befejezted a méhszöktetést?\n\n'
          '• A méhszöktető eltávolításra kerül.\n'
          '• A felette lévő $superCount db fiók elvételre kerül.',
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 14,
            height: 1.4,
          ),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        actions: [
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24, width: 1.5),
                      backgroundColor: const Color(0xFF0F172A),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: () => Navigator.pop(dialogCtx),
                    icon: const Icon(Icons.close, size: 20, color: Colors.white70),
                    label: const Text(
                      'Mégse',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.tealAccent,
                      foregroundColor: const Color(0xFF0F172A),
                      elevation: 3,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: () {
                      Navigator.pop(dialogCtx);
                      final removedCount = repository.finishEscapementAndHarvest(hive);
                      _runSetState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Szöktetés kész: $removedCount db fiók és a szöktető elvéve a kaptárból.',
                          ),
                          backgroundColor: Colors.teal,
                          duration: const Duration(seconds: 4),
                        ),
                      );
                    },
                    icon: const Icon(
                      Icons.check_circle_rounded,
                      size: 22,
                      color: Color(0xFF0F172A),
                    ),
                    label: const Text(
                      'OK',
                      style: TextStyle(
                        color: Color(0xFF0F172A),
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Prompts the user to confirm removing supers that were placed back on the
  /// hive for post-extraction cleaning, returning frames to dry storage.
  void _showFinishCleaningSupersConfirmation(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    final int count = hive.boxes.where(isCleaningSuperBox).length;
    if (count == 0) return;

    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(
              Icons.cleaning_services_outlined,
              color: Colors.lightBlueAccent,
              size: 26,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Kinyalatott fiók leszedése',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Biztosan leszeded a(z) $count db kinyalatott méztéri fiókot?\n\n'
          'A keretek száraz raktárkész állapotba kerülnek. '
          'Ha nem maradt másik méztéri vagy Demaree fiók a kaptáron, '
          'az anyarács is automatikusan lekerül.',
          style: const TextStyle(color: Colors.white70, fontSize: 13.5),
        ),
        actions: [
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(dialogCtx),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text('Mégse'),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.lightBlueAccent,
                      foregroundColor: const Color(0xFF0F172A),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () {
                      Navigator.pop(dialogCtx);
                      final removed = repository.finishCleaningSupers(hive);
                      _runSetState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            '$removed db kinyalatott fiók leszedve és száraz raktárba helyezve.',
                          ),
                          backgroundColor: Colors.teal,
                        ),
                      );
                    },
                    icon: const Icon(
                      Icons.check_circle_rounded,
                      size: 20,
                      color: Color(0xFF0F172A),
                    ),
                    label: const Text(
                      'Leszedés',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Renders a compact time badge showing whether a cleaning super has reached
  /// its next-morning sunrise + 1 hour completion target.
  Widget _buildCleaningSuperOvernightBadge(BoxElement box) {
    final DateTime startTime = box.statusUpdatedAt ?? DateTime.now();
    final DateTime dueDate = computeNextMorningEscapementDueDate(
      startTime,
      latitude: widget.hive.location.latitude,
      longitude: widget.hive.location.longitude,
    );
    final bool overdue = !DateTime.now().isBefore(dueDate);
    final String hm = formatTimeHm(dueDate);
    final Color col = overdue ? Colors.redAccent : Colors.lightBlueAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: col.withAlpha(35),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: col.withAlpha(160)),
      ),
      child: Text(
        overdue ? 'Lejárt ($hm)' : 'Reggel $hm',
        style: TextStyle(
          color: col,
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  /// Renders a badge indicating whether an inserted bee-escapement board has
  /// completed its overnight period (until sunrise + 1 hour).
  Widget _buildEscapementOvernightBadge(BoxElement box) {
    final DateTime startTime = box.statusUpdatedAt ?? DateTime.now();
    final DateTime dueDate = computeNextMorningEscapementDueDate(
      startTime,
      latitude: widget.hive.location.latitude,
      longitude: widget.hive.location.longitude,
    );
    final bool isOvernightElapsed = !DateTime.now().isBefore(dueDate);
    final String label = isOvernightElapsed
        ? '1 éjszaka eltelt'
        : 'Holnap reggel';
    final Color badgeColor = isOvernightElapsed
        ? Colors.greenAccent
        : Colors.amberAccent;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: isOvernightElapsed
            ? Colors.green.withAlpha(40)
            : Colors.amber.withAlpha(30),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: badgeColor.withAlpha(130),
          width: 0.9,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isOvernightElapsed
                ? Icons.check_circle_outline
                : Icons.nightlight_round,
            size: 12,
            color: badgeColor,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: badgeColor,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  /// Formats the Varroa bottom-board inspection countdown text from [box.statusUpdatedAt].
  String _getBottomBoardStatusText(BoxElement box) {
    if (!box.isActive) {
      return 'Aljdeszka kihúzva';
    }
    final int boardDays = HiveRepository.instance.varroaBoardDurationDays;
    if (box.statusUpdatedAt == null) {
      return 'Aljdeszka betolva ($boardDays napos kontroll)';
    }

    final difference = DateTime.now().difference(box.statusUpdatedAt!);
    final elapsedDays = difference.inDays;
    final remainingDays = boardDays - elapsedDays;

    if (remainingDays >= 3) {
      return 'Ellenőrzés: $remainingDays nap múlva';
    } else if (remainingDays == 2) {
      return 'Ellenőrzés: 2 nap múlva';
    } else if (remainingDays == 1) {
      return 'Ellenőrzés: Holnap (1 nap)';
    } else {
      return 'Ellenőrzés: MA esedékes!';
    }
  }

  /// Maps raw [BoxElement.type] and [BoxElement.name] fields (including legacy
  /// numeric type codes) to a standardized Hungarian display name.
  String _getBoxDisplayName(BoxElement box) {
    // Frame boxes resolve dynamically via hive box-role classification.
    if (box.isFrameBox) {
      final String role = widget.hive.resolveBoxRole(box);
      if (role == 'demaree') return 'Fészek (Demaree)';
      if (role == 'honey') return 'Méztér';
      return 'Fészek';
    }
    final lowerName = box.name.trim().toLowerCase();
    final lowerType = box.type.trim().toLowerCase();

    if (lowerType == 'broodbox' ||
        lowerType == 'brood_box' ||
        lowerType == '8' ||
        lowerName.contains('fészek') ||
        (lowerName == 'elem' && box.size.toLowerCase() == 'dadant')) {
      return 'Fészek';
    }
    if (lowerType == 'comb_builder' ||
        lowerName.contains('lépépít') ||
        lowerName.contains('lepepit')) {
      return 'Lépépítő';
    }
    if (lowerType == 'demaree' ||
        lowerName.contains('szaporít') ||
        lowerName.contains('szaporit') ||
        lowerName.contains('demaree')) {
      return 'Szaporító (Demaree)';
    }
    if (lowerType == 'queen_excluder' ||
        lowerName.contains('anyarács') ||
        lowerName.contains('anyaracs')) {
      return 'Anyarács';
    }
    if (lowerType == 'honey' ||
        lowerType == '9' ||
        lowerName.contains('méztér') ||
        lowerName.contains('meztér')) {
      return 'Méztér';
    }
    if (lowerType == 'feeder' ||
        lowerType == 'roof_feeder' ||
        lowerType == '10' ||
        lowerName.contains('etető')) {
      return 'Tetőetető';
    }
    if (lowerType == 'escapement' ||
        lowerType == '13' ||
        lowerName.contains('szöktet') ||
        lowerName.contains('szoktet')) {
      return 'Szöktető';
    }
    if (lowerType == 'vent' || lowerType == '12') return 'Szellőző';
    if (isPropolisGridBox(box)) return 'Propoliszháló';
    if (lowerType == 'pollen_trap' || lowerType == '11') return 'Pollengyűjtő';
    if (lowerType == 'bottom' || lowerType == '15') return 'Aljdeszka';
    if (lowerType == 'roof' ||
        lowerName == 'tető' ||
        lowerName == 'teto' ||
        lowerName.contains('dekli') ||
        lowerName.contains('fedő') ||
        ((lowerName.contains('tető') || lowerName.contains('teto')) &&
            !lowerName.contains('szöktet') &&
            !lowerName.contains('szoktet') &&
            !lowerName.contains('etet'))) {
      return 'Tető';
    }

    if (lowerName == 'elem' || lowerName.isEmpty) {
      return 'Fészek';
    }
    return box.name.replaceAll(RegExp(r'\s*\(\s*\)'), '').trim();
  }

  /// Strips parenthetical suffixes from [_getBoxDisplayName] for card titles,
  /// preserving `(Demaree)` for Demaree brood boxes.
  String _getBoxFormattedTitle(BoxElement box) {
    final raw = _getBoxDisplayName(box);
    if (raw.contains('Demaree')) return 'Fészek (Demaree)';
    return raw.replaceAll(RegExp(r'\s*\([^)]*\)'), '').trim();
  }

  /// Selects the Material icon representing [box] based on its role, type, or name.
  IconData _getBoxIcon(BoxElement box) {
    if (box.isFrameBox) {
      final String role = widget.hive.resolveBoxRole(box);
      if (role == 'demaree') return Icons.call_split;
      if (role == 'honey') return Icons.inventory_2;
      return Icons.hive;
    }
    final lowerType = box.type.toLowerCase();
    final lowerName = _getBoxDisplayName(box).toLowerCase();

    if (lowerType == 'comb_builder' || lowerName.contains('lépépít')) {
      return Icons.grid_on;
    }
    if (lowerType == 'demaree' || lowerName.contains('demaree') || lowerName.contains('szaporít')) {
      return Icons.call_split;
    }

    if (lowerName.contains('szöktető') ||
        lowerType.contains('escapement') ||
        lowerType == '13') {
      return Icons.filter_alt;
    }
    if (lowerName.contains('tetőetető') ||
        lowerType.contains('feeder') ||
        lowerType == '10') {
      return Icons.water_drop;
    }
    if (lowerType.contains('roof') ||
        lowerName == 'tető' ||
        lowerName == 'teto' ||
        lowerName.contains('dekli') ||
        ((lowerName.contains('tető') || lowerName.contains('teto')) &&
            !lowerName.contains('szöktet') &&
            !lowerName.contains('szoktet') &&
            !lowerName.contains('etet'))) {
      return Icons.roofing;
    }
    if (isPropolisGridBox(box)) {
      return Icons.texture;
    }
    if (lowerName.contains('pollen') ||
        lowerType.contains('trap') ||
        lowerType == '11') {
      return Icons.filter_vintage;
    }
    if (lowerName.contains('méz') ||
        lowerType.contains('honey') ||
        lowerType == '9') {
      return Icons.inventory_2;
    }
    if (lowerName.contains('anyarács') || lowerType.contains('excluder')) {
      return Icons.grid_4x4;
    }
    if (lowerName.contains('kezel') || lowerType.contains('strip')) {
      return Icons.medical_services;
    }
    return Icons.hive;
  }


  /// Builds a compact inline telemetry badge pairing [icon] and [value] in [color].
  Widget _buildSensorBadge(IconData icon, String value, Color color) {
    return Row(
      children: [
        Icon(icon, color: color, size: 16),
        const SizedBox(width: 4),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  /// Computes the border color for a tower box card based on quarantine status,
  /// hardware state (bottom board due, pollen trap, feeder, escapement), and brood alerts.
  Color _getBoxBorderColor({
    required BoxElement box,
    required bool isEscapedByBoard,
    required bool isDirectlyAboveEscapement,
    required bool isEscapementOverdue,
  }) {
    // Quarantine overrides all individual element colors.
    if (widget.hive.isQuarantined || box.isQuarantined) {
      return Colors.redAccent;
    }

    final lowerType = box.type.toLowerCase();
    final lowerName = box.name.toLowerCase();

    if (isBottomBox(box)) {
      if (!box.isActive) {
        return Colors.greenAccent;
      }
      final bool isDue = box.isVarroaCheckDue ||
          (box.statusUpdatedAt != null &&
              DateTime.now().difference(box.statusUpdatedAt!).inHours >=
                  HiveRepository.instance.varroaBoardDurationHours);
      return isDue ? Colors.redAccent : Colors.amberAccent;
    }

    if (isPollenBox(box)) {
      return box.isActive ? Colors.orangeAccent : Colors.greenAccent;
    }

    if (isQueenExcluderBox(box)) {
      return const Color(0xFF00E5FF);
    }

    if (isPropolisGridBox(box)) {
      return Colors.amberAccent;
    }

    if (lowerType == 'escapement' ||
        lowerType == '13' ||
        lowerName.contains('szöktet') ||
        lowerName.contains('szoktet')) {
      return isEscapementOverdue ? Colors.redAccent : Colors.amberAccent;
    }

    if (isEscapedByBoard) {
      return isEscapementOverdue ? Colors.redAccent : Colors.orangeAccent;
    }

    if (isFeederBox(box) || lowerName.contains('etet')) {
      if (widget.hive.feederStatus == 'blinking_red') return Colors.redAccent;
      if (widget.hive.hasFeeder &&
          widget.hive.feederLevelPercent <= 20.0 &&
          widget.hive.feedingMode != 'off') {
        return Colors.orangeAccent;
      }
      return Colors.greenAccent;
    }

    if (isRoofBox(box)) {
      return widget.hive.isLocked ? Colors.amberAccent : Colors.greenAccent;
    }

    final bool isBrood = (lowerType == 'brood_box' ||
        lowerType == 'broodbox' ||
        lowerType == 'nest' ||
        lowerType == '8' ||
        lowerName.contains('fészek') ||
        lowerName.contains('feszek'));
    if (isBrood) {
      if (box.status == 'red' ||
          box.status == 'flashing_red' ||
          widget.hive.tempStatus == 'flashing_red' ||
          widget.hive.tempStatus == 'red') {
        return Colors.redAccent;
      }
      if (box.status == 'orange') {
        return Colors.orangeAccent;
      }
      if (box.status == 'yellow' ||
          widget.hive.tempStatus == 'yellow' ||
          widget.hive.acousticColonyStatus == 'yellow') {
        return Colors.amberAccent;
      }
      return Colors.greenAccent;
    }

    if (box.status == 'red' || box.status == 'flashing_red') {
      return Colors.redAccent;
    }
    if (box.status == 'orange') return Colors.orangeAccent;
    if (box.status == 'yellow') return Colors.amberAccent;
    if (box.status == 'purple') return Colors.purpleAccent;

    return Colors.greenAccent;
  }

  /// Derives a concise lowercase tag summarizing [hive.familyFunction] and
  /// active colony conditions (e.g., Hans, queen replacement, Demaree, pollen).
  String _getShortFamilyFunctionWord(HiveData hive) {
    final String raw = hive.familyFunction.trim().toLowerCase();
    final String cat = normalizeHiveFamilyFunctionCategory(hive.familyFunction);

    if (hive.isQuarantined || cat == 'hans') return 'Hans';
    if (raw == 'anyacsere' || hive.isQueenReplacementActive) return 'anyacsere';
    if (raw == 'egyesites_most' ||
        (raw.contains('egyes') && raw.contains('most'))) {
      return 'egyesítés: most';
    }
    if (raw.contains('egyes') || raw.contains('szezon')) {
      return 'egyesítés: szezon v.';
    }
    if (cat == 'cull' || raw.contains('selejt')) return 'selejt';
    if (hive.isDemaree || raw.contains('demaree') || raw.contains('szapor')) {
      return 'szaporító';
    }
    if (raw.contains('anyanevel')) return 'anyanevelő';
    if (raw == 'starter') return 'starter';
    if (cat == 'nurse' || raw.contains('dajka')) return 'dajka';
    if (cat == 'donor' || raw.contains('donor')) return 'tartalék';
    if (cat == 'breeder' ||
        raw.contains('törzs') ||
        raw.contains('torzs') ||
        raw.contains('anyacsalad') ||
        raw == 'anya') {
      return 'anya';
    }
    if (cat == 'drone_breeder' || raw == 'apa' || raw.contains('apacsalad')) {
      return 'apa';
    }
    if (cat == 'reserve' ||
        raw.contains('tartalék') ||
        raw.contains('tartalek')) {
      return 'tartalék';
    }
    if (cat == 'propolis' || raw.contains('propolisz') || hive.hasPropolisGrid) {
      return 'propolisz';
    }
    if (cat == 'pollen' ||
        raw.contains('pollen') ||
        raw.contains('virágpor') ||
        raw.contains('viragpor') ||
        hive.hasActivePollenTrap) {
      return 'pollen';
    }
    if (raw.contains('méhméreg') || raw.contains('mehmereg')) return 'méhméreg';
    if (raw.contains('pempő') || raw.contains('pempo')) return 'méhpempő';
    if (cat == 'honey' ||
        raw.contains('méz') ||
        raw.contains('mez') ||
        raw.isEmpty) {
      return 'méz';
    }

    final firstWord = hive.familyFunction.trim().split(RegExp(r'\s+')).first;
    return firstWord.isNotEmpty ? firstWord.toLowerCase() : 'méz';
  }

  /// Renders a color-coded pill badge showing the hive's short colony function label.
  Widget _buildFamilyFunctionBadge(HiveData hive) {
    final String label = _getShortFamilyFunctionWord(hive);
    final Color color = label == 'Hans' || label == 'anyacsere'
        ? Colors.redAccent
        : (label == 'selejt' ||
                  label == 'felszámol' ||
                  label.startsWith('egyesítés')
              ? Colors.orangeAccent
              : (label == 'propolisz' || label == 'pollen'
                    ? Colors.amberAccent
                    : Colors.tealAccent));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withAlpha(35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color, width: 1.1),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

}
