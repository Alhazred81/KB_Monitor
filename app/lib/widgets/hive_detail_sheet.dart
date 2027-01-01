// Main bottom sheet container for inspecting and managing a single hive.
// Orchestrates multiple `part` files (tasks, diseases, feeder, helpers, header,
// tower stack, and bottom action cards) with accordion-style section state.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hive_model.dart';
import '../screens/box_top_view_screen.dart';
import '../screens/brood_box_control_screen.dart';
import '../screens/varroa_counter_screen.dart';
import '../services/hive_repository.dart';
import 'candy_icon.dart';
import 'help_bubble.dart';
import 'hive_tower_icon.dart';
import 'honey_pot_icon.dart';
import 'queen_replacement_dialog.dart';
import 'sensor_history_chart_sheet.dart';
import 'weak_colony_warning_dialog.dart';

part 'hive_detail_tasks.dart';
part 'hive_detail_diseases.dart';
part 'hive_detail_feeder.dart';
part 'hive_detail_helpers_part.dart';
part 'hive_detail_header_part.dart';
part 'hive_detail_tower_part.dart';
part 'hive_detail_cards_part.dart';

/// Modal bottom sheet displaying full telemetry, status alerts, scheduled tasks,
/// interactive tower stack, and management actions for a single [HiveData].
class HiveDetailSheet extends StatefulWidget {
  /// The hive record rendered and mutated within this sheet.
  final HiveData hive;

  /// Shared blinking opacity animation used for critical/overdue badges.
  final Animation<double> redFlashOpacityAnim;

  /// Callback invoked when the user triggers tower configuration (NFC/QR/manual).
  final FutureOr<void> Function() onConfigurePressed;

  /// Creates a [HiveDetailSheet] for [hive].
  const HiveDetailSheet({
    super.key,
    required this.hive,
    required this.redFlashOpacityAnim,
    required this.onConfigurePressed,
  });

  @override
  State<HiveDetailSheet> createState() => _HiveDetailSheetState();
}

/// State for [HiveDetailSheet], managing accordion section expansion,
/// pulse animations for active hardware, and the novelty easter-egg switch.
class _HiveDetailSheetState extends State<HiveDetailSheet>
    with SingleTickerProviderStateMixin {
  // Nullable fields ensure hot-reload safety; getters default to collapsed (false):
  // • Tasks & Tower: collapsed by default so the menu fits cleanly, single-tap toggle.
  bool? _isTasksExpanded;
  bool? _isActionsExpanded;
  bool? _isQueenExpanded;
  bool? _isFeederExpanded;
  bool? _isTowerExpanded;
  bool? _isFunctionExpanded;
  bool? _isTreatmentExpanded;
  bool? _isHoneyStackExpanded;
  String? _inlineFunctionGroup;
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

  // Rotating humorous captions shown when toggling the useless switch.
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

  /// Returns the status prompt/milestone message for the easter-egg "useless" switch.
  String _uselessStatusText() {
    if (_uselessCount == 0) return 'Ne kapcsold be.';
    if (_uselessCount == 10) {
      return '10× próbáltad! A méhek már fogadásokat kötnek rád.';
    }
    if (_uselessCount == 25) {
      return '25×! Hivatalosan is kitartóbb vagy egy anyarácsnál.';
    }
    if (_uselessCount == 50) {
      return '50×! Gratulálok, feloldottad a Semmi Arany Fokozatát 🏆';
    }
    return _uselessMessages[(_uselessCount - 1) % _uselessMessages.length];
  }

  /// Handles toggling the novelty switch ON, increments the counter, and schedules
  /// an automatic spring-back to OFF with haptic feedback.
  void _triggerUselessButton(bool nextValue) {
    if (!nextValue) return;
    _uselessResetTimer?.cancel();
    HapticFeedback.lightImpact();
    final int nextCount = _uselessCount + 1;
    setState(() {
      _uselessSwitchOn = true;
      _uselessPressCount = nextCount;
    });
    final bool isMilestone =
        nextCount == 10 || nextCount == 25 || nextCount == 50;
    final int delayMs = 450 + ((nextCount % 4) * 140);
    _uselessResetTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      if (isMilestone) {
        HapticFeedback.vibrate();
      } else {
        HapticFeedback.heavyImpact();
      }
      setState(() {
        _uselessSwitchOn = false;
      });
    });
  }

  /// Whether any top-level accordion section is currently expanded, hiding others.
  bool get _hasAnyExpandedSection =>
      _tasksExpanded ||
      _actionsExpanded ||
      _queenExpanded ||
      _feederExpanded ||
      _towerExpanded ||
      _functionExpanded ||
      _treatmentExpanded;

  /// Collapses all accordion sections to return to the main hive overview menu.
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

  /// Accordion behavior: expanding one submenu inside the hive sheet
  /// automatically collapses and hides all other submenus.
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
      if (_isFunctionExpanded == true) {
        _inlineFunctionGroup = resolveHiveFamilyFunctionGroup(widget.hive);
      }
      _isTreatmentExpanded = section == 'treatment' && openNow;
    });
  }

  // Soft pulsing animation used to highlight an active pollen trap inside the tower.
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

  /// Starts or stops the soft pulse controller depending on whether an active
  /// pollen trap card is currently visible in the expanded tower view.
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

  /// Helper allowing part-file extensions to trigger a widget rebuild cleanly.
  void _runSetState(VoidCallback fn) => setState(fn);

  @override
  void dispose() {
    _uselessResetTimer?.cancel();
    _softPulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final HiveRepository repository = HiveRepository.instance;
    return ListenableBuilder(
      listenable: repository,
      builder: (context, _) {
        // Resolve the latest live hive instance and normalize box ordering bottom-to-top.
        repository.resolveLiveHive(widget.hive);
        sortHiveBoxes(widget.hive.boxes);
        _syncSoftPulseAnimation(
          _towerExpanded && repository.hasActivePollenTrapForHive(widget.hive),
        );
        // Display boxes from top (roof) down to bottom (bottom board).
        final displayedBoxes = widget.hive.boxes.reversed.toList();
        final int escapementIndex = widget.hive.boxes.indexWhere(
          (b) =>
              b.type == 'escapement' ||
              b.name.toLowerCase().contains('szöktet'),
        );
        final DateTime now = DateTime.now();

        // Locate the lowest brood/nest box to attach live sensor telemetry and warnings.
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
                  // Drag handle indicator at the top of the bottom sheet.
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
                  // Back-to-menu bar shown whenever a single accordion section is focused.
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
                  // Scrollable body composing header/alerts, tower section, and action cards.
                  Expanded(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ..._buildHeaderAndAlerts(context, repository, bottomBroodBox),
                          ..._buildTowerSection(
                            context,
                            repository,
                            displayedBoxes,
                            escapementIndex,
                            now,
                            bottomBroodBox,
                          ),
                          ..._buildBottomActionCards(context, repository, bottomBroodBox),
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

}
