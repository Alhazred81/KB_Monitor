import 'dart:async';
import 'package:flutter/material.dart';

import '../hive_model.dart';
import '../screens/box_top_view_screen.dart';
import '../screens/brood_box_control_screen.dart';
import '../screens/varroa_counter_screen.dart';
import '../services/hive_repository.dart';
import 'candy_icon.dart';
import 'help_bubble.dart';
import 'hive_tower_icon.dart';
import 'queen_replacement_dialog.dart';
import 'sensor_history_chart_sheet.dart';
import 'weak_colony_warning_dialog.dart';

part 'hive_detail_tasks.dart';
part 'hive_detail_diseases.dart';
part 'hive_detail_feeder.dart';

class HiveDetailSheet extends StatefulWidget {
  final HiveData hive;
  final Animation<double> redFlashOpacityAnim;
  final FutureOr<void> Function() onConfigurePressed;

  const HiveDetailSheet({
    super.key,
    required this.hive,
    required this.redFlashOpacityAnim,
    required this.onConfigurePressed,
  });

  @override
  State<HiveDetailSheet> createState() => _HiveDetailSheetState();
}

class _HiveDetailSheetState extends State<HiveDetailSheet>
    with SingleTickerProviderStateMixin {
  // Hot-reload biztos összecsukható állapotok:
  // • Feladatok: alapból nyitva (true), egy érintéssel összecsukható
  // • Torony: alapértelmezetten ÖSSZECSUKVA (false)!
  bool? _isTasksExpanded;
  bool? _isActionsExpanded;
  bool? _isQueenExpanded;
  bool? _isFeederExpanded;
  bool? _isTowerExpanded;
  bool? _isFunctionExpanded;
  bool? _isTreatmentExpanded;
  bool? _isHoneyStackExpanded;
  bool? _uselessSwitchOn;
  int? _uselessPressCount;
  Timer? _uselessResetTimer;
  bool get _tasksExpanded => _isTasksExpanded ?? false;
  bool get _actionsExpanded => _isActionsExpanded ?? false;
  bool get _queenExpanded => _isQueenExpanded ?? false;
  bool get _feederExpanded => _isFeederExpanded ?? false;
  bool get _towerExpanded => _isTowerExpanded ?? false;
  bool get _functionExpanded => _isFunctionExpanded ?? false;
  bool get _treatmentExpanded => _isTreatmentExpanded ?? false;
  bool get _honeyStackExpanded => _isHoneyStackExpanded ?? false;
  bool get _uselessOn => _uselessSwitchOn ?? false;
  int get _uselessCount => _uselessPressCount ?? 0;

  static const List<String> _uselessMessages = [
    'Nem csinál semmit.',
    'Ne piszkáld!',
    'Tényleg nem.',
    'A méhek is nézik…',
    'Ez még mindig haszontalan.',
    'Propoliszos lett tőle a kezem.',
    'Oké, most már hagyj békén.',
    '…de tényleg vissza fogom kapcsolni.',
  ];

  void _triggerUselessButton(bool nextValue) {
    if (!nextValue) return;
    _uselessResetTimer?.cancel();
    setState(() {
      _uselessSwitchOn = true;
      _uselessPressCount = _uselessCount + 1;
    });
    final int delayMs = 450 + ((_uselessCount % 4) * 140);
    _uselessResetTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      setState(() {
        _uselessSwitchOn = false;
      });
    });
  }

  bool get _hasAnyExpandedSection =>
      _tasksExpanded ||
      _actionsExpanded ||
      _queenExpanded ||
      _feederExpanded ||
      _towerExpanded ||
      _functionExpanded ||
      _treatmentExpanded;

  void _closeAllSections() {
    setState(() {
      _isTasksExpanded = false;
      _isActionsExpanded = false;
      _isQueenExpanded = false;
      _isFeederExpanded = false;
      _isTowerExpanded = false;
      _isFunctionExpanded = false;
      _isTreatmentExpanded = false;
    });
  }

  /// Harmonika (accordion) viselkedés: ha egy almenüt kinyitunk a kaptárablakon belül,
  /// az összes többi almenü automatikusan összecsukódik és elrejtőzik.
  void _toggleSection(String section) {
    setState(() {
      final bool openNow = switch (section) {
        'tasks' => !_tasksExpanded,
        'actions' => !_actionsExpanded,
        'queen' => !_queenExpanded,
        'feeder' => !_feederExpanded,
        'tower' => !_towerExpanded,
        'function' => !_functionExpanded,
        'treatment' => !_treatmentExpanded,
        _ => false,
      };
      _isTasksExpanded = section == 'tasks' && openNow;
      _isActionsExpanded = section == 'actions' && openNow;
      _isQueenExpanded = section == 'queen' && openNow;
      _isFeederExpanded = section == 'feeder' && openNow;
      _isTowerExpanded = section == 'tower' && openNow;
      _isFunctionExpanded = section == 'function' && openNow;
      _isTreatmentExpanded = section == 'treatment' && openNow;
    });
  }

  late final AnimationController _softPulseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );

  late final Animation<double> _softPulseAnim = Tween<double>(
    begin: 0.22,
    end: 0.90,
  ).animate(
    CurvedAnimation(parent: _softPulseController, curve: Curves.easeInOut),
  );

  void _syncSoftPulseAnimation(bool shouldPulse) {
    if (shouldPulse) {
      if (!_softPulseController.isAnimating) {
        _softPulseController.repeat(reverse: true);
      }
    } else if (_softPulseController.isAnimating) {
      _softPulseController.stop();
      _softPulseController.value = 0.0;
    }
  }

  void _runSetState(VoidCallback fn) => setState(fn);

  @override
  void dispose() {
    _uselessResetTimer?.cancel();
    _softPulseController.dispose();
    super.dispose();
  }

  void _showFinishEscapementConfirmation(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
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
                      setState(() {});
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
                      setState(() {});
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

  String _getBoxDisplayName(BoxElement box) {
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

  String _getBoxFormattedTitle(BoxElement box) {
    final raw = _getBoxDisplayName(box);
    if (raw.contains('Demaree')) return 'Fészek (Demaree)';
    return raw.replaceAll(RegExp(r'\s*\([^)]*\)'), '').trim();
  }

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

  @override
  Widget build(BuildContext context) {
    final HiveRepository repository = HiveRepository.instance;
    return ListenableBuilder(
      listenable: repository,
      builder: (context, _) {
        repository.resolveLiveHive(widget.hive);
        sortHiveBoxes(widget.hive.boxes);
        _syncSoftPulseAnimation(
          _towerExpanded && repository.hasActivePollenTrapForHive(widget.hive),
        );
        final displayedBoxes = widget.hive.boxes.reversed.toList();
        final int escapementIndex = widget.hive.boxes.indexWhere(
          (b) =>
              b.type == 'escapement' ||
              b.name.toLowerCase().contains('szöktet'),
        );
        final DateTime now = DateTime.now();

        BoxElement? bottomBroodBox;
        for (var b in widget.hive.boxes) {
          final name = _getBoxDisplayName(b).toLowerCase();
          if (b.type == 'brood_box' ||
              b.type == 'nest' ||
              name.contains('fészek') ||
              name.contains('feszek')) {
            bottomBroodBox = b;
            break;
          }
        }

        final double sheetHeight = MediaQuery.of(context).size.height * 0.88;
        return Material(
          color: const Color(0xFF0F172A),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: sheetHeight,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
              child: Column(
                children: [
                  Center(
                    child: Container(
                      width: 46,
                      height: 5,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.white30,
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  if (_hasAnyExpandedSection) ...[
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _closeAllSections,
                        icon: const Icon(Icons.arrow_back, size: 18),
                        label: const Text(
                          'Vissza a kaptár menübe',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: const Color(0xFF1E293B),
                          side: const BorderSide(
                            color: Colors.white24,
                            width: 1.2,
                          ),
                          minimumSize: const Size(double.infinity, 44),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Expanded(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      spacing: 8,
                                      children: [
                                        Text(
                                          sanitizeHiveDisplayName(widget.hive.name),
                                          style: const TextStyle(
                                            color: Colors.amberAccent,
                                            fontSize: 20,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        if (widget.hive.isRelapsedAfterStrengthening)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFDC2626).withAlpha(70),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: Colors.amberAccent,
                                                width: 1.5,
                                              ),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.priority_high_rounded,
                                                  size: 14,
                                                  color: Colors.amberAccent,
                                                ),
                                                SizedBox(width: 3),
                                                Text(
                                                  'Visszaesett!',
                                                  style: TextStyle(
                                                    color: Colors.amberAccent,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          )
                                        else if (widget.hive.isFreshlyStrengthened)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.lightGreen.withAlpha(40),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: Colors.lightGreenAccent.withAlpha(160),
                                                width: 1.1,
                                              ),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.group_add_rounded,
                                                  size: 12,
                                                  color: Colors.lightGreenAccent,
                                                ),
                                                SizedBox(width: 4),
                                                Text(
                                                  'Felerősített',
                                                  style: TextStyle(
                                                    color: Colors.lightGreenAccent,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        if (widget.hive.isLocked)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.amber.withAlpha(50),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: Colors.amberAccent,
                                                width: 1.2,
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(
                                                  Icons.lock,
                                                  size: 12,
                                                  color: Colors.amberAccent,
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  'Zárolva: ${widget.hive.lockedDaysRemaining} nap',
                                                  style: const TextStyle(
                                                    color: Colors.amberAccent,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        if (widget.hive.isQueenReplacementActive)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.red.withAlpha(50),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: Colors.redAccent,
                                                width: 1.2,
                                              ),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.female,
                                                  size: 14,
                                                  color: Colors.redAccent,
                                                ),
                                                SizedBox(width: 4),
                                                Text(
                                                  'Anyacsere',
                                                  style: TextStyle(
                                                    color: Colors.redAccent,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        if (repository.hasActiveEscapement(widget.hive))
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.red.withAlpha(45),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: Colors.redAccent,
                                                width: 1.3,
                                              ),
                                            ),
                                            child: const Icon(
                                              Icons.filter_alt,
                                              size: 15,
                                              color: Colors.redAccent,
                                            ),
                                          ),
                                        if (widget.hive.hasExtraBoxes)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: widget.hive.requiresSpanifer
                                                  ? Colors.orange.withAlpha(45)
                                                  : Colors.amber.withAlpha(35),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: widget.hive.requiresSpanifer
                                                    ? Colors.orangeAccent
                                                    : Colors.amberAccent.withAlpha(180),
                                                width: 1.2,
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                HiveTowerIcon(
                                                  size: 13,
                                                  color: widget.hive.requiresSpanifer
                                                      ? Colors.orangeAccent
                                                      : Colors.amberAccent,
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  widget.hive.fullBoxEquivalentCount > 1.0 + 1e-6
                                                      ? 'Torony (${widget.hive.formattedBoxEquivalent}/4)'
                                                      : 'Felépítmény',
                                                  style: TextStyle(
                                                    color: widget.hive.requiresSpanifer
                                                        ? Colors.orangeAccent
                                                        : Colors.amberAccent,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        if (widget.hive.hasFeeder)
                                          _buildSyrupStatusBadge(
                                            widget.hive.feederStatus,
                                            isMini: true,
                                          ),
                                        _buildFamilyFunctionBadge(widget.hive),
                                        if (repository.isHivePendingSync(widget.hive.id))
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.cyan.withAlpha(40),
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(
                                                color: Colors.cyanAccent,
                                                width: 1.2,
                                              ),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.sync_rounded,
                                                  size: 13,
                                                  color: Colors.cyanAccent,
                                                ),
                                                SizedBox(width: 4),
                                                Text(
                                                  'Szinkronra vár',
                                                  style: TextStyle(
                                                    color: Colors.cyanAccent,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Család ID: ${widget.hive.id} • 🧭 Kijáró: ${widget.hive.entranceHeadingText}',
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Kapott szirup: ${widget.hive.syrupLiters.toStringAsFixed(1)} L',
                                      style: const TextStyle(
                                        color: Colors.white54,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                    if (widget.hive.serverConnection.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'Kaptármonitor: ${widget.hive.serverConnection}',
                                        style: const TextStyle(
                                          color: Colors.tealAccent,
                                          fontSize: 11,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),

                            ],
                          ),
                          const Divider(color: Colors.white24, height: 24),

                          if (widget.hive.isRelapsedAfterStrengthening) ...[
                            Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFF7F1D1D).withAlpha(150),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: Colors.amberAccent,
                                  width: 2,
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFDC2626),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.amberAccent,
                                        width: 1.5,
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.priority_high_rounded,
                                      color: Colors.white,
                                      size: 22,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          widget.hive.strengtheningCount > 1
                                              ? '❗ ISMÉTELT LEGYENGÜLÉS (${widget.hive.strengtheningCount}× erősítés után)!'
                                              : '❗ FELERŐSÍTÉS UTÁN ISMÉT LEGYENGÜLT!',
                                          style: const TextStyle(
                                            color: Colors.amberAccent,
                                            fontWeight: FontWeight.w900,
                                            fontSize: 13,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'A család a többihez képest ismét visszaesett'
                                          '${widget.hive.relapseReason != null ? " (${widget.hive.relapseReason})" : ""}. '
                                          'Nem egyszeri lemaradásról van szó – tartós probléma (pl. hibás/öreg méhanya, rejtett betegség vagy nosema) gyanúja áll fenn!',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 11.5,
                                            height: 1.35,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          if (!_hasAnyExpandedSection ||
                              _tasksExpanded ||
                              _actionsExpanded) ...[
                            _buildUnifiedStatusAndTaskCard(
                              context,
                              widget.hive,
                              repository,
                            ),
                            const SizedBox(height: 12),
                          ],

                          if (widget.hive.queen != null &&
                              (!_hasAnyExpandedSection || _queenExpanded)) ...[
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => _toggleSection('queen'),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1E293B),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: Colors.amber.withAlpha(
                                      _queenExpanded ? 150 : 80,
                                    ),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.star,
                                          color: getQueenVintageColor(
                                            widget.hive.queen!.vintage,
                                          ),
                                          size: 20,
                                          shadows: const [
                                            Shadow(
                                              color: Colors.black,
                                              blurRadius: 3,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            'Méhanya: ${widget.hive.queen!.vintage}',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                        Icon(
                                          _queenExpanded
                                              ? Icons.expand_less_rounded
                                              : Icons.expand_more_rounded,
                                          color: Colors.amberAccent,
                                          size: 20,
                                        ),
                                      ],
                                    ),
                                    if (_queenExpanded) ...[
                                      const SizedBox(height: 6),
                                      const Divider(
                                        color: Colors.white12,
                                        height: 1,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        'Származás: ${widget.hive.queen!.origin}',
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Azonosító: ${widget.hive.queen!.id}',
                                        style: const TextStyle(
                                          color: Colors.white54,
                                          fontSize: 11,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],

                          if (widget.hive.hasFeeder &&
                              (!_hasAnyExpandedSection || _feederExpanded)) ...[
                            _buildFeederOverviewCard(context, widget.hive),
                            const SizedBox(height: 16),
                          ],

                          if (bottomBroodBox == null &&
                              (!_hasAnyExpandedSection || _towerExpanded)) ...[
                            Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.amber.withAlpha(25),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: Colors.amberAccent.withAlpha(120),
                                ),
                              ),
                              child: const Row(
                                children: [
                                  Icon(
                                    Icons.warning_amber,
                                    color: Colors.amberAccent,
                                    size: 24,
                                  ),
                                  SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      'Hiányos torony: Nincs fészekfiók rögzítve!',
                                      style: TextStyle(
                                        color: Colors.amberAccent,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          if (widget.hive.isQuarantined) ...[
                            Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFF7F1D1D).withAlpha(160),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.redAccent,
                                  width: 2,
                                ),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Colors.black54,
                                    blurRadius: 6,
                                    offset: Offset(0, 3),
                                  ),
                                ],
                              ),
                              child: const Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.local_fire_department,
                                    color: Colors.redAccent,
                                    size: 28,
                                  ),
                                  SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '🔥 HANS-PROTOKOLL AKTÍV – TELJES TORONY ZÁRLAT!',
                                          style: TextStyle(
                                            color: Colors.redAccent,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13,
                                          ),
                                        ),
                                        SizedBox(height: 4),
                                        Text(
                                          'Nyúlós költésrothadás miatt a teljes torony (minden fiók, aljdeszka, pollengyűjtő, etető és tető) Hans-protokoll zárlat és megsemmisítés alá áll. '
                                          'SZIGORÚAN TILOS bármilyen elemet vagy mézet áthelyezni máshová vagy a feldolgozóba!',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 11.5,
                                            height: 1.3,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          if (widget.hive.requiresSpanifer &&
                              !widget.hive.isQuarantined &&
                              (!_hasAnyExpandedSection || _towerExpanded)) ...[
                            Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.orange.shade900.withAlpha(85),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: Colors.amberAccent,
                                  width: 1.5,
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.warning_amber_rounded,
                                    color: Colors.amberAccent,
                                    size: 22,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      '⚠️ Magas torony (${widget.hive.formattedBoxEquivalent} / 4 teljes fiók): 1 teljes + 4 db 1/2-Dadant (3 fiók) felett minimum spaniferes rögzítés szükséges!',
                                      style: const TextStyle(
                                        color: Colors.amberAccent,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.bold,
                                        height: 1.25,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          if (!_hasAnyExpandedSection || _towerExpanded) ...[
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => _toggleSection('tower'),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E293B),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _towerExpanded
                                      ? Colors.amberAccent.withAlpha(180)
                                      : Colors.white24,
                                  width: 1.4,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      HiveTowerIcon(
                                        size: 16,
                                        color: widget.hive.requiresSpanifer
                                            ? Colors.orangeAccent
                                            : Colors.amberAccent,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Torony felépítése (${widget.hive.formattedBoxEquivalent} / 4 fiók • ${displayedBoxes.length} elem)',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      if (!_towerExpanded) ...[
                                        const Text(
                                          'Kinyit',
                                          style: TextStyle(
                                            color: Colors.amberAccent,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        const Icon(
                                          Icons.expand_more_rounded,
                                          color: Colors.amberAccent,
                                          size: 22,
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (!_towerExpanded) ...[
                                    const SizedBox(height: 8),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Row(
                                        children: [
                                          _buildSensorBadge(
                                            Icons.thermostat,
                                            '${widget.hive.temp.toStringAsFixed(1)} °C',
                                            Colors.amber,
                                          ),
                                          const SizedBox(width: 8),
                                          _buildSensorBadge(
                                            Icons.water_drop,
                                            '${widget.hive.humidity.toStringAsFixed(0)} %',
                                            Colors.lightBlueAccent,
                                          ),
                                          const SizedBox(width: 8),
                                          _buildSensorBadge(
                                            Icons.mic,
                                            '${widget.hive.zcr.toStringAsFixed(0)} Hz',
                                            Colors.purpleAccent,
                                          ),
                                          const SizedBox(width: 8),
                                          _buildSensorBadge(
                                            Icons.battery_full,
                                            '${widget.hive.batteryVoltage.toStringAsFixed(2)} V',
                                            Colors.tealAccent,
                                          ),
                                          const SizedBox(width: 8),
                                          _buildSensorBadge(
                                            Icons.scale,
                                            '${widget.hive.weight.toStringAsFixed(1)} kg',
                                            Colors.greenAccent,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          ],

                          if (_towerExpanded)
                            ...() {
                              bool isHoneySuperCard(BoxElement b) =>
                                  b.isFrameBox &&
                                  !isCleaningSuperBox(b) &&
                                  (widget.hive.resolveBoxRole(b) == 'honey' ||
                                      b.type.toLowerCase() == 'honey');
                              final int honeySuperCount =
                                  displayedBoxes.where(isHoneySuperCard).length;
                              final bool collapseHoneyStack =
                                  honeySuperCount >= 2 && !_honeyStackExpanded;
                              bool renderedHoneyHeader = false;
                              final List<Widget> visibleCards = [];

                              for (final box in displayedBoxes) {
                                final bool isHoneyCard = isHoneySuperCard(box);
                                if (isHoneyCard && honeySuperCount >= 2) {
                                  if (collapseHoneyStack) {
                                    if (!renderedHoneyHeader) {
                                      renderedHoneyHeader = true;
                                      visibleCards.add(
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 10,
                                          ),
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
                                            onTap: () => setState(
                                              () => _isHoneyStackExpanded =
                                                  true,
                                            ),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 14,
                                                    vertical: 14,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF1E293B),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: Colors.amberAccent
                                                      .withAlpha(150),
                                                  width: 1.4,
                                                ),
                                              ),
                                              child: Row(
                                                children: [
                                                  const Icon(
                                                    Icons.inventory_2_outlined,
                                                    color: Colors.amberAccent,
                                                    size: 22,
                                                  ),
                                                  const SizedBox(width: 10),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          'Méztér ($honeySuperCount db fiók)',
                                                          style: const TextStyle(
                                                            color: Colors.white,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            fontSize: 14.5,
                                                          ),
                                                        ),
                                                        const Text(
                                                          'Egymáson lévő méztéri fiókok — koppints a kibontáshoz',
                                                          style: TextStyle(
                                                            color:
                                                                Colors.white54,
                                                            fontSize: 11,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  const Icon(
                                                    Icons.expand_more,
                                                    color: Colors.amberAccent,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    }
                                    continue;
                                  } else if (!renderedHoneyHeader) {
                                    renderedHoneyHeader = true;
                                    visibleCards.add(
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 8,
                                        ),
                                        child: InkWell(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          onTap: () => setState(
                                            () => _isHoneyStackExpanded = false,
                                          ),
                                          child: Container(
                                            height: 44,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.amberAccent
                                                  .withAlpha(36),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border: Border.all(
                                                color: Colors.amberAccent,
                                                width: 1.4,
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                const Icon(
                                                  Icons.unfold_less,
                                                  color: Colors.amberAccent,
                                                  size: 20,
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    'Méztér összecsukása ($honeySuperCount db fiók)',
                                                    style: const TextStyle(
                                                      color: Colors.amberAccent,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                ),
                                                const Icon(
                                                  Icons.expand_less,
                                                  color: Colors.amberAccent,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }
                                }
                                visibleCards.add(Builder(builder: (_) {
                              final displayName = _getBoxDisplayName(box);
                              final bool isBottomBroodBox =
                                  (bottomBroodBox != null &&
                                      box.code == bottomBroodBox.code);
                              final bool isFeeder =
                                  (displayName == 'Tetőetető' ||
                                      displayName == 'Etető' ||
                                      box.type == 'feeder' ||
                                      box.type == 'roof_feeder');
                              final bool isEscapement =
                                  (displayName == 'Szöktető' ||
                                      box.type == 'escapement' ||
                                      box.type == '13');
                              final bool isPropolisGrid =
                                  isPropolisGridBox(box);
                              final bool isCleaningSuper =
                                  isCleaningSuperBox(box);

                              final bool canBeEscaped = (box.isFrameBox &&
                                  !isBottomBroodBox &&
                                  !isFeeder &&
                                  !isEscapement &&
                                  !isQueenExcluderBox(box) &&
                                  box.type != 'roof' &&
                                  box.type != 'bottom' &&
                                  box.type != 'pollen_trap' &&
                                  box.type != 'vent' &&
                                  !widget.hive.isQuarantined);

                              final int currentBoxIndex =
                                  widget.hive.boxes.indexOf(box);
                              final bool isDirectlyAboveEscapement =
                                  (escapementIndex != -1 &&
                                      currentBoxIndex == escapementIndex + 1);
                              final bool isEscapedByBoard =
                                  (escapementIndex != -1 &&
                                      currentBoxIndex > escapementIndex &&
                                      canBeEscaped);
                              final bool isEscapementOverdue =
                                  isEscapement &&
                                  isHiveEscapementOverdue(
                                    widget.hive,
                                    box,
                                    now: now,
                                  );

                              final Color boxBorderColor = _getBoxBorderColor(
                                box: box,
                                isEscapedByBoard: isEscapedByBoard,
                                isDirectlyAboveEscapement:
                                    isDirectlyAboveEscapement,
                                isEscapementOverdue: isEscapementOverdue,
                              );

                              if (box.type == 'bottom' ||
                                  displayName == 'Aljdeszka') {
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 10.0),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: () async {
                                      await Future.sync(
                                        widget.onConfigurePressed,
                                      );
                                      if (mounted) {
                                        repository.resolveLiveHive(widget.hive);
                                        setState(() {});
                                      }
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1E293B),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: boxBorderColor,
                                          width: box.isActive ? 2.0 : 1.5,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.dns_outlined,
                                            color: boxBorderColor,
                                            size: 22,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Row(
                                                  children: [
                                                    const Text(
                                                      'Aljdeszka',
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 14,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 6),
                                                    BoxInfoButton(box: box),
                                                  ],
                                                ),
                                              if (box.isActive) ...[
                                                const SizedBox(height: 2),
                                                Text(
                                                  _getBottomBoardStatusText(
                                                    box,
                                                  ),
                                                  style: TextStyle(
                                                    color: box.statusUpdatedAt !=
                                                                null &&
                                                            DateTime.now()
                                                                    .difference(
                                                                      box.statusUpdatedAt!,
                                                                    )
                                                                    .inHours >=
                                                                HiveRepository
                                                                    .instance
                                                                    .varroaBoardDurationHours
                                                        ? Colors.amberAccent
                                                        : Colors.white60,
                                                    fontSize: 10.5,
                                                    fontWeight: box.statusUpdatedAt !=
                                                                null &&
                                                            DateTime.now()
                                                                    .difference(
                                                                      box.statusUpdatedAt!,
                                                                    )
                                                                    .inHours >=
                                                                HiveRepository
                                                                    .instance
                                                                    .varroaBoardDurationHours
                                                        ? FontWeight.bold
                                                        : FontWeight.normal,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                        if (box.isActive) ...[
                                          IconButton(
                                            icon: const Icon(
                                              Icons.center_focus_strong,
                                              color: Colors.amberAccent,
                                              size: 22,
                                            ),
                                            tooltip: 'Élőképes Atkaszámláló',
                                            onPressed: () async {
                                              await Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (context) =>
                                                      VarroaCounterScreen(
                                                        hive: widget.hive,
                                                      ),
                                                ),
                                              );
                                              if (mounted) setState(() {});
                                            },
                                          ),
                                        ],
                                        Container(
                                          margin: const EdgeInsets.only(right: 4),
                                          decoration: BoxDecoration(
                                            color: Colors.amberAccent
                                                .withAlpha(32),
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            border: Border.all(
                                              color: Colors.amberAccent
                                                  .withAlpha(140),
                                            ),
                                          ),
                                          child: IconButton(
                                            constraints: const BoxConstraints(
                                              minWidth: 40,
                                              minHeight: 40,
                                            ),
                                            padding: EdgeInsets.zero,
                                            icon: const Icon(
                                              Icons.settings_rounded,
                                              color: Colors.amberAccent,
                                              size: 22,
                                            ),
                                            tooltip:
                                                'Torony konfigurálása (NFC / QR / kézi)',
                                            onPressed: () async {
                                              await Future.sync(
                                                widget.onConfigurePressed,
                                              );
                                              if (mounted) {
                                                repository.resolveLiveHive(
                                                  widget.hive,
                                                );
                                                setState(() {});
                                              }
                                            },
                                          ),
                                        ),
                                        Switch(
                                          value: box.isActive,
                                          activeThumbColor: Colors.deepOrange,
                                          onChanged: widget.hive.isQuarantined
                                              ? null
                                              : (val) {
                                                  setState(() {
                                                    repository
                                                        .toggleBoxActiveState(
                                                          widget.hive,
                                                          box,
                                                          val,
                                                        );
                                                  });
                                                },
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                );
                              } else if (box.type == 'pollen_trap' ||
                                  displayName == 'Pollengyűjtő') {
                                void togglePollen(bool val) {
                                  if (widget.hive.isQuarantined) return;
                                  if (val) {
                                    if (repository
                                        .canAutoSwitchToPollenCollection(
                                          widget.hive,
                                        )) {
                                      bool switchedFn = false;
                                      setState(() {
                                        switchedFn = repository
                                            .enablePollenTrapWithAutoSwitch(
                                              widget.hive,
                                              box,
                                            );
                                      });
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            switchedFn
                                                ? 'Virágporgyűjtés bekapcsolva – a család feladata automatikusan Virágporgyűjtésre állítva!'
                                                : 'Virágporgyűjtés bekapcsolva!',
                                          ),
                                          backgroundColor: switchedFn
                                              ? Colors.green.shade700
                                              : Colors.orange,
                                        ),
                                      );
                                      return;
                                    }

                                    void doFinalEnable() {
                                      setState(() {
                                        repository.toggleBoxActiveState(
                                          widget.hive,
                                          box,
                                          true,
                                        );
                                      });
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                            'Virágporgyűjtés bekapcsolva!',
                                          ),
                                          backgroundColor: Colors.orange,
                                        ),
                                      );
                                    }

                                    void proceedWithEnable() {
                                      final String? pendingTreatment =
                                          repository.getPendingTreatmentReason(
                                            widget.hive,
                                          );
                                      if (widget.hive.isWeakOrSick ||
                                          widget.hive.isPoorPerformer) {
                                        showWeakColonyWarningDialog(
                                          context: context,
                                          hive: widget.hive,
                                          actionTitle:
                                              'Pollengyűjtő bekapcsolása',
                                          onConfirm: doFinalEnable,
                                        );
                                      } else if (pendingTreatment != null) {
                                        showWeakColonyWarningDialog(
                                          context: context,
                                          hive: widget.hive,
                                          actionTitle:
                                              'Pollengyűjtő bekapcsolása (kezelés alatt)',
                                          customWarningMessage:
                                              '$pendingTreatment.\n\nKezelés alatt álló családon a virágporgyűjtés szermaradvány-kockázatot jelent és gyengíti a családot.',
                                          onConfirm: doFinalEnable,
                                        );
                                      } else {
                                        doFinalEnable();
                                      }
                                    }

                                    final fnPollenMismatch =
                                        evaluateFamilyFunctionBoxMismatch(
                                          hive: widget.hive,
                                          boxType: 'pollen_trap',
                                          boxName: 'Pollengyűjtő',
                                        );
                                    void checkHoneyAndProceed() {
                                      if (widget.hive.hasHoneySuper) {
                                        showPollenHoneyConflictDialog(
                                          context: context,
                                          hive: widget.hive,
                                          conflictType:
                                              'enabling_pollen_with_honey',
                                          onConfirm: proceedWithEnable,
                                        );
                                      } else {
                                        proceedWithEnable();
                                      }
                                    }

                                    if (fnPollenMismatch != null) {
                                      showFamilyFunctionBoxMismatchDialog(
                                        context: context,
                                        hive: widget.hive,
                                        mismatch: fnPollenMismatch,
                                        isActivation: true,
                                        onConfirm: () {
                                          repository.logHistoryEvent(
                                            widget.hive.id,
                                            'nem_megfelelo_elem_felulbiralas',
                                            'Figyelmeztetés felülbírálva (${fnPollenMismatch.functionLabel}): Pollengyűjtő bekapcsolva.',
                                          );
                                          if (fnPollenMismatch.functionLabel ==
                                              'Méztermelés') {
                                            proceedWithEnable();
                                          } else {
                                            checkHoneyAndProceed();
                                          }
                                        },
                                      );
                                    } else {
                                      checkHoneyAndProceed();
                                    }
                                  } else {
                                    setState(() {
                                      repository.toggleBoxActiveState(
                                        widget.hive,
                                        box,
                                        false,
                                      );
                                    });
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          !repository.hasActivePollenTrapForHive(widget.hive) &&
                                                  widget.hive.familyFunction.trim().toLowerCase().contains('méz')
                                              ? 'Virágporgyűjtés kikapcsolva – család visszaállt mézgyűjtésre'
                                              : 'Virágporgyűjtés kikapcsolva',
                                        ),
                                        backgroundColor: Colors.teal,
                                      ),
                                    );
                                  }
                                }

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 10.0),
                                  child: Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () => togglePollen(!box.isActive),
                                      child: box.isActive
                                          ? FadeTransition(
                                              opacity: _softPulseAnim,
                                              child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: box.isActive
                                              ? const Color(0xFF450A0A)
                                              : const Color(0xFF1E293B),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                            color: box.isActive
                                                ? Colors.redAccent
                                                : boxBorderColor,
                                            width: box.isActive ? 2.2 : 1.5,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.filter_vintage,
                                              color: boxBorderColor,
                                              size: 22,
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                alignment: Alignment.centerLeft,
                                                child: Row(
                                                  children: [
                                                    const Text(
                                                      'Pollengyűjtő',
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 14,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 6),
                                                    BoxInfoButton(box: box),
                                                    const SizedBox(width: 4),
                                                    BoxHelpButton(box: box),
                                                  ],
                                                ),
                                              ),
                                            ),
                                            Switch(
                                              value: box.isActive,
                                              activeThumbColor: Colors.redAccent,
                                              activeTrackColor:
                                                  Colors.redAccent.withAlpha(140),
                                              onChanged: widget.hive.isQuarantined
                                                  ? null
                                                  : togglePollen,
                                            ),
                                          ],
                                        ),
                                      ),
                                    )
                                          : Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 10,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF1E293B),
                                                borderRadius: BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: boxBorderColor,
                                                  width: 1.5,
                                                ),
                                              ),
                                              child: Row(
                                                children: [
                                                  Icon(
                                                    Icons.filter_vintage,
                                                    color: boxBorderColor,
                                                    size: 22,
                                                  ),
                                                  const SizedBox(width: 10),
                                                  Expanded(
                                                    child: FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      alignment: Alignment.centerLeft,
                                                      child: Row(
                                                        children: [
                                                          const Text(
                                                            'Pollengyűjtő',
                                                            style: TextStyle(
                                                              color: Colors.white,
                                                              fontWeight: FontWeight.bold,
                                                              fontSize: 14,
                                                            ),
                                                          ),
                                                          const SizedBox(width: 6),
                                                          BoxInfoButton(box: box),
                                                          const SizedBox(width: 4),
                                                          BoxHelpButton(box: box),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                  Switch(
                                                    value: box.isActive,
                                                    activeThumbColor: Colors.orange,
                                                    activeTrackColor:
                                                        Colors.orange.withAlpha(120),
                                                    onChanged: widget.hive.isQuarantined
                                                        ? null
                                                        : togglePollen,
                                                  ),
                                                ],
                                              ),
                                            ),
                                    ),
                                  ),
                                );
                              } else if (isQueenExcluderBox(box)) {
                                final Color exColor =
                                    (widget.hive.isQuarantined ||
                                            box.isQuarantined)
                                        ? Colors.redAccent
                                        : const Color(0xFF00E5FF);
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8.0),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(4),
                                    onTap: () => widget.onConfigurePressed(),
                                    child: Container(
                                      width: double.infinity,
                                      height: 24,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF083344),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: exColor,
                                          width: 1.8,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.grid_4x4,
                                            color: exColor,
                                            size: 14,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            'ANYARÁCS',
                                            style: TextStyle(
                                              color: exColor,
                                              fontWeight: FontWeight.w900,
                                              fontSize: 11,
                                              letterSpacing: 1.4,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              } else {
                                final IconData boxIcon = _getBoxIcon(box);
                                final String boxTitle =
                                    _getBoxFormattedTitle(box);

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 10.0),
                                  child: InkWell(
                                    onTap: () {
                                      if (isFeeder) {
                                        if (widget.hive.isQuarantined) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                    '🔥 Hans-protokoll zárlat: az etetés le van tiltva ezen a tornyon!',
                                                  ),
                                                  backgroundColor: Colors.red,
                                                ),
                                              );
                                          return;
                                        }
                                        _openFeederSettingsDialog(
                                          context,
                                          widget.hive,
                                        );
                                      } else if (isEscapement) {
                                        // Szöktető kártyára kattintva nem nyitunk fészekfiókot
                                      } else if (!box.isFrameBox) {
                                        widget.onConfigurePressed();
                                      } else {
                                        () async {
                                          await Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (ctx) =>
                                                  BoxTopViewScreen(
                                                    hive: widget.hive,
                                                    box: box,
                                                    repository: repository,
                                                  ),
                                            ),
                                          );
                                          if (mounted) setState(() {});
                                        }();
                                      }
                                    },
                                    borderRadius: BorderRadius.circular(12),
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1E293B),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: boxBorderColor,
                                          width: (isDirectlyAboveEscapement ||
                                                  isEscapement ||
                                                  isEscapedByBoard ||
                                                  boxBorderColor !=
                                                      Colors.greenAccent)
                                              ? 2.0
                                              : 1.5,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (isEscapement) ...[
                                            Row(
                                              children: [
                                                Icon(
                                                  boxIcon,
                                                  color: isEscapementOverdue
                                                      ? Colors.redAccent
                                                      : Colors.amberAccent,
                                                  size: 22,
                                                ),
                                                const SizedBox(width: 8),
                                                Text(
                                                  boxTitle,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 14,
                                                  ),
                                                ),
                                                const SizedBox(width: 5),
                                                BoxInfoButton(box: box),
                                                const SizedBox(width: 4),
                                                BoxHelpButton(box: box),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerRight,
                                                    child: FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      child:
                                                          _buildEscapementOvernightBadge(
                                                            box,
                                                          ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 10),
                                            Row(
                                              children: [
                                                Expanded(
                                                  flex: 3,
                                                  child: SizedBox(
                                                    height: 38,
                                                    child: ElevatedButton.icon(
                                                      style: ElevatedButton
                                                          .styleFrom(
                                                            backgroundColor:
                                                                Colors
                                                                    .tealAccent,
                                                            foregroundColor:
                                                                const Color(
                                                                  0xFF0F172A,
                                                                ),
                                                            shape:
                                                                RoundedRectangleBorder(
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        8,
                                                                      ),
                                                                ),
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal: 8,
                                                                ),
                                                          ),
                                                      onPressed: () =>
                                                          _showFinishEscapementConfirmation(
                                                            context,
                                                            widget.hive,
                                                            repository,
                                                          ),
                                                      icon: const Icon(
                                                        Icons
                                                            .check_circle_rounded,
                                                        size: 16,
                                                        color: Color(0xFF0F172A),
                                                      ),
                                                      label: const FittedBox(
                                                        fit: BoxFit.scaleDown,
                                                        child: Text(
                                                          'Szöktetés kész',
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            fontSize: 12,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  flex: 2,
                                                  child: SizedBox(
                                                    height: 38,
                                                    child: OutlinedButton.icon(
                                                      style: OutlinedButton
                                                          .styleFrom(
                                                            foregroundColor:
                                                                Colors
                                                                    .redAccent,
                                                            side: BorderSide(
                                                              color: Colors
                                                                  .redAccent
                                                                  .withAlpha(
                                                                    160,
                                                                  ),
                                                              width: 1.2,
                                                            ),
                                                            backgroundColor:
                                                                Colors.red
                                                                    .withAlpha(
                                                                      25,
                                                                    ),
                                                            shape:
                                                                RoundedRectangleBorder(
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        8,
                                                                      ),
                                                                ),
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal: 6,
                                                                ),
                                                          ),
                                                      onPressed: () {
                                                        repository
                                                            .removeBoxFromHive(
                                                              widget.hive,
                                                              box,
                                                            );
                                                        setState(() {});
                                                        ScaffoldMessenger.of(
                                                          context,
                                                        ).showSnackBar(
                                                          const SnackBar(
                                                            content: Text(
                                                              'Szöktető eltávolítva a kaptárból (fiókok a toronyban maradtak).',
                                                            ),
                                                            backgroundColor:
                                                                Colors.orange,
                                                          ),
                                                        );
                                                      },
                                                      icon: const Icon(
                                                        Icons.delete_outline,
                                                        size: 15,
                                                        color: Colors.redAccent,
                                                      ),
                                                      label: const FittedBox(
                                                        fit: BoxFit.scaleDown,
                                                        child: Text(
                                                          'Kivétel',
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            fontSize: 12,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ] else if (isCleaningSuper) ...[
                                            Row(
                                              children: [
                                                const Icon(
                                                  Icons
                                                      .cleaning_services_outlined,
                                                  color: Colors.lightBlueAccent,
                                                  size: 22,
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    boxTitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 14,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                _buildCleaningSuperOvernightBadge(
                                                  box,
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 10),
                                            SizedBox(
                                              width: double.infinity,
                                              height: 44,
                                              child: ElevatedButton.icon(
                                                style: ElevatedButton.styleFrom(
                                                  backgroundColor:
                                                      Colors.lightBlueAccent,
                                                  foregroundColor: const Color(
                                                    0xFF0F172A,
                                                  ),
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          10,
                                                        ),
                                                  ),
                                                ),
                                                onPressed: () =>
                                                    _showFinishCleaningSupersConfirmation(
                                                      context,
                                                      widget.hive,
                                                      repository,
                                                    ),
                                                icon: const Icon(
                                                  Icons.check_circle_rounded,
                                                  size: 20,
                                                  color: Color(0xFF0F172A),
                                                ),
                                                label: const Text(
                                                  'Kitakarítva — Leszedés',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ] else ...[
                                            Row(
                                              children: [
                                                if (isFeeder)
                                                  CandyIcon(
                                                    size: 22,
                                                    status: widget
                                                        .hive
                                                        .feederStatus,
                                                  )
                                                else
                                                  Icon(
                                                    boxIcon,
                                                    color: boxBorderColor,
                                                    size: 22,
                                                  ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: Row(
                                                    children: [
                                                      Flexible(
                                                        child: Text(
                                                          boxTitle,
                                                          style: const TextStyle(
                                                            color: Colors.white,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            fontSize: 14,
                                                          ),
                                                          overflow:
                                                              TextOverflow
                                                                  .ellipsis,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 4),
                                                      BoxInfoButton(box: box),
                                                      if (BoxHelpButton.hasHelp(
                                                        box,
                                                      )) ...[
                                                        const SizedBox(width: 2),
                                                        BoxHelpButton(box: box),
                                                      ],
                                                      if (repository
                                                              .frameManagementEnabled &&
                                                          box.isFrameBox) ...[
                                                        () {
                                                          final int fc = repository
                                                              .getFramesForBox(
                                                                hiveId: widget
                                                                    .hive
                                                                    .id,
                                                                boxCode:
                                                                    box.code,
                                                              )
                                                              .length;
                                                          if (fc <= 0) {
                                                            return const SizedBox.shrink();
                                                          }
                                                          return Padding(
                                                            padding:
                                                                const EdgeInsets.only(
                                                                  left: 6,
                                                                ),
                                                            child: Container(
                                                              padding:
                                                                  const EdgeInsets.symmetric(
                                                                    horizontal:
                                                                        6,
                                                                    vertical: 2,
                                                                  ),
                                                              decoration: BoxDecoration(
                                                                color: Colors
                                                                    .tealAccent
                                                                    .withAlpha(
                                                                      30,
                                                                    ),
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      6,
                                                                    ),
                                                                border: Border.all(
                                                                  color: Colors
                                                                      .tealAccent
                                                                      .withAlpha(
                                                                        110,
                                                                      ),
                                                                ),
                                                              ),
                                                              child: Text(
                                                                '$fc keret',
                                                                style: const TextStyle(
                                                                  color: Colors
                                                                      .tealAccent,
                                                                  fontSize:
                                                                      10.5,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                              ),
                                                            ),
                                                          );
                                                        }(),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                if (canBeEscaped) ...[
                                                  Material(
                                                    color: Colors.transparent,
                                                    child: InkWell(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            8,
                                                          ),
                                                      onTap: () {
                                                        repository
                                                            .insertEscapeBoardUnderBox(
                                                              widget.hive,
                                                              box,
                                                            );
                                                        setState(() {});
                                                        final DateTime dueLocal =
                                                            computeNextMorningEscapementDueDate(
                                                              DateTime.now(),
                                                              latitude: widget
                                                                  .hive
                                                                  .location
                                                                  .latitude,
                                                              longitude: widget
                                                                  .hive
                                                                  .location
                                                                  .longitude,
                                                            );
                                                        ScaffoldMessenger.of(
                                                          context,
                                                        ).showSnackBar(
                                                          SnackBar(
                                                            content: Text(
                                                              'Leszöktetés elindítva: Szöktető behelyezve a(z) "$boxTitle" alá! '
                                                              'Másnap reggelre (napkelte + 1 óra: ${formatTimeHm(dueLocal)}) szökteti le a méheket.',
                                                            ),
                                                            backgroundColor:
                                                                Colors.teal,
                                                            duration:
                                                                const Duration(
                                                                  seconds: 4,
                                                                ),
                                                          ),
                                                        );
                                                      },
                                                      child: Container(
                                                        padding:
                                                            const EdgeInsets.symmetric(
                                                              horizontal: 7,
                                                              vertical: 5,
                                                            ),
                                                        margin:
                                                            const EdgeInsets.only(
                                                              right: 6,
                                                            ),
                                                        decoration: BoxDecoration(
                                                          color:
                                                              isDirectlyAboveEscapement
                                                                  ? Colors
                                                                        .orangeAccent
                                                                  : (isEscapedByBoard
                                                                        ? Colors
                                                                              .orange
                                                                              .shade400
                                                                        : Colors
                                                                              .orange
                                                                              .withAlpha(
                                                                                30,
                                                                              )),
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                8,
                                                              ),
                                                          border: Border.all(
                                                            color: Colors
                                                                .orangeAccent,
                                                            width:
                                                                isDirectlyAboveEscapement
                                                                    ? 1.8
                                                                    : 1.2,
                                                          ),
                                                        ),
                                                        child: Row(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: [
                                                            Icon(
                                                              isDirectlyAboveEscapement
                                                                  ? Icons
                                                                        .check_circle
                                                                  : (isEscapedByBoard
                                                                        ? Icons
                                                                              .filter_alt
                                                                        : Icons
                                                                              .filter_alt_outlined),
                                                              color:
                                                                  isEscapedByBoard
                                                                      ? const Color(
                                                                          0xFF0F172A,
                                                                        )
                                                                      : Colors
                                                                            .orangeAccent,
                                                              size: 15,
                                                            ),
                                                            const SizedBox(
                                                              width: 4,
                                                            ),
                                                            Text(
                                                              isDirectlyAboveEscapement
                                                                  ? 'Szöktető alatt ✓'
                                                                  : (isEscapedByBoard
                                                                        ? 'Leszöktetve'
                                                                        : 'Leszöktetés'),
                                                              style: TextStyle(
                                                                color:
                                                                    isEscapedByBoard
                                                                        ? const Color(
                                                                            0xFF0F172A,
                                                                          )
                                                                        : Colors
                                                                              .orangeAccent,
                                                                fontSize: 10.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                                if ((isPropolisGrid || isFeeder) &&
                                                    !widget.hive.isQuarantined) ...[
                                                  Material(
                                                    color: Colors.red.withAlpha(32),
                                                    borderRadius: BorderRadius.circular(10),
                                                    child: InkWell(
                                                      borderRadius: BorderRadius.circular(10),
                                                      onTap: () {
                                                        repository
                                                            .removeBoxFromHive(
                                                              widget.hive,
                                                              box,
                                                            );
                                                        setState(() {});
                                                        ScaffoldMessenger.of(
                                                          context,
                                                        ).showSnackBar(
                                                          SnackBar(
                                                            content: Text(
                                                              isFeeder
                                                                  ? 'Tetőetető eltávolítva a kaptárból.'
                                                                  : !widget.hive.hasPropolisGrid &&
          widget.hive.familyFunction.trim().toLowerCase().contains('méz')
      ? 'Propoliszháló eltávolítva, a család visszaállt méztermelőre.'
      : 'Propoliszháló eltávolítva a kaptárból.',
                                                            ),
                                                            backgroundColor:
                                                                Colors.orange,
                                                          ),
                                                        );
                                                      },
                                                      child: Tooltip(
                                                        message: isFeeder
                                                            ? 'Tetőetető eltávolítása'
                                                            : 'Propoliszháló eltávolítása',
                                                        child: const SizedBox(
                                                          width: 44,
                                                          height: 44,
                                                          child: Center(
                                                            child: Icon(
                                                              Icons.delete_rounded,
                                                              color: Colors.redAccent,
                                                              size: 24,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                ],
                                                const Icon(
                                                  Icons.open_in_full,
                                                  color: Colors.amberAccent,
                                                  size: 18,
                                                ),
                                              ],
                                            ),
                                          ],

                                          if (isBottomBroodBox) ...[
                                            const Padding(
                                              padding: EdgeInsets.symmetric(
                                                vertical: 8.0,
                                              ),
                                              child: Divider(
                                                color: Colors.white24,
                                                height: 1,
                                              ),
                                            ),
                                            FittedBox(
                                              fit: BoxFit.scaleDown,
                                              alignment: Alignment.centerLeft,
                                              child: Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment
                                                        .spaceBetween,
                                                children: [
                                                  InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    onTap: () =>
                                                        SensorHistoryChartSheet.open(
                                                          context,
                                                          widget.hive,
                                                          repository,
                                                          initialMetric:
                                                              SensorChartMetric
                                                                  .temp,
                                                        ),
                                                    child: _buildSensorBadge(
                                                      Icons.thermostat,
                                                      '${widget.hive.temp.toStringAsFixed(1)} °C',
                                                      Colors.amber,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    onTap: () =>
                                                        SensorHistoryChartSheet.open(
                                                          context,
                                                          widget.hive,
                                                          repository,
                                                          initialMetric:
                                                              SensorChartMetric
                                                                  .humidity,
                                                        ),
                                                    child: _buildSensorBadge(
                                                      Icons.water_drop,
                                                      '${widget.hive.humidity.toStringAsFixed(0)} %',
                                                      Colors.lightBlueAccent,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    onTap: () =>
                                                        SensorHistoryChartSheet.open(
                                                          context,
                                                          widget.hive,
                                                          repository,
                                                          initialMetric:
                                                              SensorChartMetric
                                                                  .zcr,
                                                        ),
                                                    child: _buildSensorBadge(
                                                      Icons.mic,
                                                      '${widget.hive.zcr.toStringAsFixed(0)} Hz',
                                                      Colors.purpleAccent,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    onTap: () =>
                                                        SensorHistoryChartSheet.open(
                                                          context,
                                                          widget.hive,
                                                          repository,
                                                          initialMetric:
                                                              SensorChartMetric
                                                                  .battery,
                                                        ),
                                                    child: _buildSensorBadge(
                                                      Icons.battery_full,
                                                      '${widget.hive.batteryVoltage.toStringAsFixed(2)} V',
                                                      Colors.tealAccent,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    onTap: () =>
                                                        SensorHistoryChartSheet.open(
                                                          context,
                                                          widget.hive,
                                                          repository,
                                                          initialMetric:
                                                              SensorChartMetric
                                                                  .weight,
                                                        ),
                                                    child: _buildSensorBadge(
                                                      Icons.scale,
                                                      '${widget.hive.weight.toStringAsFixed(1)} kg',
                                                      Colors.greenAccent,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Align(
                                              alignment: Alignment.centerRight,
                                              child: TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  foregroundColor:
                                                      Colors.amberAccent,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 10,
                                                        vertical: 4,
                                                      ),
                                                  minimumSize: const Size(0, 32),
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                                onPressed: () =>
                                                    SensorHistoryChartSheet.open(
                                                      context,
                                                      widget.hive,
                                                      repository,
                                                    ),
                                                icon: const Icon(
                                                  Icons.show_chart_rounded,
                                                  size: 16,
                                                ),
                                                label: const Text(
                                                  'Szenzor grafikonok',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ] else if (isFeeder) ...[
                                            const Padding(
                                              padding: EdgeInsets.symmetric(
                                                vertical: 8.0,
                                              ),
                                              child: Divider(
                                                color: Colors.white24,
                                                height: 1,
                                              ),
                                            ),
                                            Row(
                                              children: [
                                                CandyIcon(
                                                  size: 16,
                                                  status: widget
                                                      .hive
                                                      .feederStatus,
                                                ),
                                                const SizedBox(width: 6),
                                                Text(
                                                  'Szint: ${widget.hive.feederLevelPercent.toInt()}%',
                                                  style: TextStyle(
                                                    color: getSyrupStatusColor(
                                                      widget.hive.feederStatus,
                                                    ),
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 10),
                                            Builder(
                                              builder: (ctx) {
                                                final mode =
                                                    widget.hive.feedingMode;
                                                final isOff = mode == 'off';
                                                final Color accent =
                                                    mode == 'smart_sensor' ||
                                                            mode == 'auto_stim'
                                                        ? Colors.tealAccent
                                                        : (mode ==
                                                                    'winter_feed' ||
                                                                mode == 'manual'
                                                            ? Colors
                                                                .lightBlueAccent
                                                            : (mode ==
                                                                    'emergency_feed'
                                                                ? Colors
                                                                    .orangeAccent
                                                                : const Color(
                                                                    0xFF00E676,
                                                                  )));
                                                final IconData icon =
                                                    mode == 'smart_sensor'
                                                        ? Icons.sensors
                                                        : (mode == 'auto_stim'
                                                            ? Icons.auto_mode
                                                            : (mode ==
                                                                    'winter_feed'
                                                                ? Icons.ac_unit
                                                                : (mode ==
                                                                        'emergency_feed'
                                                                    ? Icons
                                                                        .warning_amber_rounded
                                                                    : (mode ==
                                                                            'manual'
                                                                        ? Icons
                                                                            .touch_app
                                                                        : Icons
                                                                            .power_settings_new))));
                                                final String label =
                                                    mode == 'smart_sensor'
                                                        ? 'Szenzoros serkentés (${widget.hive.feedingPortionLiters.toStringAsFixed(2)}L)'
                                                        : (mode == 'auto_stim'
                                                            ? 'Serkentés (${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L / ${widget.hive.feedingIntervalHours} óra)'
                                                            : (mode ==
                                                                    'winter_feed'
                                                                ? 'Feletetés (max ${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L)'
                                                                : (mode ==
                                                                        'emergency_feed'
                                                                    ? 'Ínségetetés (max ${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L)'
                                                                    : (mode ==
                                                                            'manual'
                                                                        ? 'Kézi feletetés (max ${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L)'
                                                                        : 'BEKAPCSOLÁS / BEÁLLÍTÁS'))));
                                                return SizedBox(
                                                  width: double.infinity,
                                                  child: ElevatedButton.icon(
                                                    onPressed: () =>
                                                        _openFeederSettingsDialog(
                                                          context,
                                                          widget.hive,
                                                        ),
                                                    icon: Icon(icon, size: 20),
                                                    label: Text(
                                                      label,
                                                      textAlign:
                                                          TextAlign.center,
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                                    style: ElevatedButton.styleFrom(
                                                      backgroundColor: isOff
                                                          ? const Color(
                                                              0xFF00E676,
                                                            )
                                                          : accent.withValues(
                                                              alpha: 0.2,
                                                            ),
                                                      foregroundColor: isOff
                                                          ? Colors.black
                                                          : accent,
                                                      side: BorderSide(
                                                        color: accent,
                                                        width: 1.4,
                                                      ),
                                                      minimumSize: const Size(
                                                        double.infinity,
                                                        48,
                                                      ),
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 14,
                                                            vertical: 12,
                                                          ),
                                                      shape: RoundedRectangleBorder(
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              10,
                                                            ),
                                                      ),
                                                    ),
                                                  ),
                                                );
                                              },
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              }
                            }));
                            }
                            return visibleCards;
                            }(),


                          if (!_hasAnyExpandedSection || _functionExpanded) ...[
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => _toggleSection('function'),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1E293B),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: _functionExpanded
                                        ? Colors.tealAccent.withAlpha(180)
                                        : Colors.white24,
                                    width: 1.4,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(
                                          Icons.tune_rounded,
                                          color: Colors.tealAccent,
                                          size: 20,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'Család funkció',
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              Text(
                                                getHiveFamilyFunctionLabel(
                                                  widget.hive.familyFunction,
                                                ),
                                                style: const TextStyle(
                                                  color: Colors.tealAccent,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (!_functionExpanded) ...[
                                          const Text(
                                            'Kinyit',
                                            style: TextStyle(
                                              color: Colors.tealAccent,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          const Icon(
                                            Icons.expand_more_rounded,
                                            color: Colors.tealAccent,
                                            size: 22,
                                          ),
                                        ],
                                      ],
                                    ),
                                    if (_functionExpanded) ...[
                                      const SizedBox(height: 12),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: [
                                          for (final opt in const [
                                            ('méz', 'Méztermelő'),
                                            ('tartalék', 'Tartalék / Raj'),
                                            ('propolisz', 'Propolisz'),
                                            ('pollen', 'Virágpor'),
                                            ('dajka', 'Dajka'),
                                            ('donor', 'Donor'),
                                          ])
                                            ChoiceChip(
                                              selected:
                                                  normalizeHiveFamilyFunctionCategory(
                                                    widget.hive.familyFunction,
                                                  ) ==
                                                  normalizeHiveFamilyFunctionCategory(
                                                    opt.$1,
                                                  ),
                                              onSelected: (_) {
                                                setState(() {
                                                  widget.hive.familyFunction =
                                                      opt.$1;
                                                });
                                                repository.updateHive(
                                                  widget.hive,
                                                  historyEventType:
                                                      'funkcio_valtozas',
                                                  historyDescription:
                                                      'Család funkció módosítva: ${opt.$2}.',
                                                  skipRelapseCheck: true,
                                                );
                                              },
                                              label: Text(opt.$2),
                                              selectedColor: Colors.tealAccent,
                                              backgroundColor: const Color(
                                                0xFF0F172A,
                                              ),
                                              labelStyle: TextStyle(
                                                color:
                                                    normalizeHiveFamilyFunctionCategory(
                                                          widget
                                                              .hive
                                                              .familyFunction,
                                                        ) ==
                                                        normalizeHiveFamilyFunctionCategory(
                                                          opt.$1,
                                                        )
                                                    ? Colors.black
                                                    : Colors.white,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      SizedBox(
                                        width: double.infinity,
                                        child: ElevatedButton.icon(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: Colors.tealAccent,
                                            foregroundColor: Colors.black,
                                            minimumSize: const Size(
                                              double.infinity,
                                              44,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                          ),
                                          onPressed: () async {
                                            await FamilyFunctionScreen.open(
                                              context,
                                              widget.hive,
                                              repository,
                                            );
                                            if (mounted) setState(() {});
                                          },
                                          icon: const Icon(
                                            Icons.open_in_new,
                                            size: 18,
                                          ),
                                          label: const Text(
                                            'Részletes funkció & Mesterterv',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],

                          if (!_hasAnyExpandedSection ||
                              _treatmentExpanded) ...[
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => _toggleSection('treatment'),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1E293B),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: _treatmentExpanded
                                        ? Colors.orangeAccent.withAlpha(180)
                                        : Colors.white24,
                                    width: 1.4,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(
                                          Icons.medical_services_outlined,
                                          color: Colors.orangeAccent,
                                          size: 20,
                                        ),
                                        const SizedBox(width: 8),
                                        const Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'Kezelés & Vizsgálat',
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              Text(
                                                'Vizsgálatok, kezelések, betegségek & osztályozás',
                                                style: TextStyle(
                                                  color: Colors.white54,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (!_treatmentExpanded) ...[
                                          const Text(
                                            'Kinyit',
                                            style: TextStyle(
                                              color: Colors.orangeAccent,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          const Icon(
                                            Icons.expand_more_rounded,
                                            color: Colors.orangeAccent,
                                            size: 22,
                                          ),
                                        ],
                                      ],
                                    ),
                                    if (_treatmentExpanded) ...[
                                      const SizedBox(height: 12),
                                      if (widget
                                          .hive
                                          .hasBlockingBoxesForTreatment) ...[
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 10,
                                          ),
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                            onTap: () {
                                              showDialog<void>(
                                                context: context,
                                                builder: (dialogCtx) =>
                                                    AlertDialog(
                                                  backgroundColor: const Color(
                                                    0xFF1E293B,
                                                  ),
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          16,
                                                        ),
                                                  ),
                                                  title: const Row(
                                                    children: [
                                                      Icon(
                                                        Icons
                                                            .warning_amber_rounded,
                                                        color:
                                                            Colors.amberAccent,
                                                      ),
                                                      SizedBox(width: 8),
                                                      Expanded(
                                                        child: Text(
                                                          'Gyógyszeres kezelés előtt',
                                                          style: TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 16,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  content: const Text(
                                                    'A kaptáron méztér / pollengyűjtő / propoliszháló található.\n\n'
                                                    'Ha már eltávolítottad, nyisd meg a kaptár konfigurációját a torony frissítéséhez.',
                                                    style: TextStyle(
                                                      color: Colors.white70,
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                  actions: [
                                                    Row(
                                                      children: [
                                                        Expanded(
                                                          child: SizedBox(
                                                            height: 46,
                                                            child: OutlinedButton(
                                                              onPressed: () =>
                                                                  Navigator.pop(
                                                                    dialogCtx,
                                                                  ),
                                                              style: OutlinedButton.styleFrom(
                                                                foregroundColor:
                                                                    Colors
                                                                        .white70,
                                                                side: const BorderSide(
                                                                  color: Colors
                                                                      .white24,
                                                                ),
                                                                shape: RoundedRectangleBorder(
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        10,
                                                                      ),
                                                                ),
                                                              ),
                                                              child: const Text(
                                                                'Vissza',
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 10,
                                                        ),
                                                        Expanded(
                                                          child: SizedBox(
                                                            height: 46,
                                                            child: ElevatedButton(
                                                              style: ElevatedButton.styleFrom(
                                                                backgroundColor:
                                                                    Colors
                                                                        .amberAccent,
                                                                foregroundColor:
                                                                    Colors
                                                                        .black,
                                                                shape: RoundedRectangleBorder(
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        10,
                                                                      ),
                                                                ),
                                                              ),
                                                              onPressed: () async {
                                                                Navigator.pop(
                                                                  dialogCtx,
                                                                );
                                                                await Future.sync(
                                                                  widget
                                                                      .onConfigurePressed,
                                                                );
                                                                if (mounted) {
                                                                  repository
                                                                      .resolveLiveHive(
                                                                        widget
                                                                            .hive,
                                                                      );
                                                                  setState(
                                                                    () {},
                                                                  );
                                                                }
                                                              },
                                                              child: const Text(
                                                                'Eltávolítva',
                                                                style: TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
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
                                            },
                                            child: Container(
                                              padding: const EdgeInsets.all(10),
                                              decoration: BoxDecoration(
                                                color: Colors.amber.withAlpha(
                                                  28,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: Colors.amberAccent
                                                      .withAlpha(140),
                                                ),
                                              ),
                                              child: const Row(
                                                children: [
                                                  Icon(
                                                    Icons.warning_amber_rounded,
                                                    color: Colors.amberAccent,
                                                    size: 18,
                                                  ),
                                                  SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      'Figyelem: méztér / pollengyűjtő / propoliszháló fent van — gyógyszeres kezelés előtt ellenőrizd!',
                                                      style: TextStyle(
                                                        color:
                                                            Colors.amberAccent,
                                                        fontSize: 11.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                  ),
                                                  SizedBox(width: 4),
                                                  Icon(
                                                    Icons.chevron_right_rounded,
                                                    color: Colors.amberAccent,
                                                    size: 18,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                      _buildGloveFriendlyActionButtons(
                                        context,
                                        widget.hive,
                                        repository,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],

                          if (!_hasAnyExpandedSection) ...[
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E293B),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _uselessOn
                                      ? Colors.pinkAccent
                                      : Colors.white12,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.smart_button_outlined,
                                    color: _uselessOn
                                        ? Colors.pinkAccent
                                        : Colors.white54,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Useless button',
                                          style: TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        Text(
                                          _uselessCount == 0
                                              ? 'Ne kapcsold be.'
                                              : _uselessMessages[
                                                  (_uselessCount - 1) %
                                                      _uselessMessages.length],
                                          style: const TextStyle(
                                            color: Colors.white54,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: _uselessOn,
                                    activeThumbColor: Colors.pinkAccent,
                                    onChanged: _triggerUselessButton,
                                  ),
                                ],
                              ),
                            ),
                          ],

                          const SizedBox(height: 20),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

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

  Color _getBoxBorderColor({
    required BoxElement box,
    required bool isEscapedByBoard,
    required bool isDirectlyAboveEscapement,
    required bool isEscapementOverdue,
  }) {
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

  String _getShortFamilyFunctionWord(HiveData hive) {
    final String raw = hive.familyFunction.trim().toLowerCase();
    final String cat = normalizeHiveFamilyFunctionCategory(hive.familyFunction);

    if (hive.isQuarantined || cat == 'hans') return 'Hans';
    if (raw == 'anyacsere' || hive.isQueenReplacementActive) return 'anyacsere';
    if (raw.contains('szezon')) return 'felszámol';
    if (cat == 'cull' || raw.contains('selejt')) return 'selejt';
    if (hive.isDemaree || raw.contains('demaree') || raw.contains('szapor')) {
      return 'szaporító';
    }
    if (raw.contains('anyanevel')) return 'anyanevelő';
    if (raw == 'starter') return 'starter';
    if (cat == 'nurse' || raw.contains('dajka')) return 'dajka';
    if (cat == 'donor' || raw.contains('donor')) return 'donor';
    if (cat == 'breeder' ||
        raw.contains('törzs') ||
        raw.contains('torzs') ||
        raw.contains('anyacsalad') ||
        raw == 'anya') {
      return 'anyanevelő';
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

  Widget _buildFamilyFunctionBadge(HiveData hive) {
    final String label = _getShortFamilyFunctionWord(hive);
    final Color color = label == 'Hans' || label == 'anyacsere'
        ? Colors.redAccent
        : (label == 'selejt' || label == 'felszámol'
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