// Multi-step queen replacement workflow and locked-hive warning dialogs.
// Guides the beekeeper through removing an old queen, selecting or registering
// a Pannon Carnica replacement queen (with inbreeding checks), mandatory 3-day
// closed-cage adaptation, chew-out release with a 14-day acoustic quiet lock,
// and manual lock-override confirmation.

import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../hive_model.dart';
import '../services/hive_repository.dart';
import 'help_bubble.dart';

/// Maps a queen's marking year or color label in [vintage] to its display [Color]
/// using the international 5-year queen-marking code (1/6 white, 2/7 yellow,
/// 3/8 red, 4/9 green, 5/0 blue).
Color getQueenVintageColor(String vintage) {
  final v = vintage.toLowerCase();
  // International queen marking color code by last digit of year:
  // 1/6 white, 2/7 yellow, 3/8 red, 4/9 green, 5/0 blue.
  final yearMatch = RegExp(r'(19|20)\d{2}').firstMatch(v);
  if (yearMatch != null) {
    final int lastDigit = int.parse(yearMatch.group(0)!) % 10;
    switch (lastDigit % 5) {
      case 1:
        return Colors.white;
      case 2:
        return Colors.amberAccent;
      case 3:
        return Colors.redAccent;
      case 4:
        return Colors.greenAccent;
      default:
        return Colors.lightBlueAccent;
    }
  }
  if (v.contains('fehér') || v.contains('feher') || v.contains('white') || v.contains('2026') || v.contains('2021')) {
    return Colors.white;
  }
  if (v.contains('kék') || v.contains('kek') || v.contains('blue') || v.contains('2025') || v.contains('2020')) {
    return Colors.lightBlueAccent;
  }
  if (v.contains('zöld') || v.contains('zold') || v.contains('green') || v.contains('2024')) {
    return Colors.greenAccent;
  }
  if (v.contains('piros') || v.contains('red') || v.contains('2023')) {
    return Colors.redAccent;
  }
  if (v.contains('sárga') || v.contains('sarga') || v.contains('yellow') || v.contains('2022')) {
    return Colors.amberAccent;
  }
  return Colors.amberAccent;
}

/// Displays the glove-friendly multi-step queen replacement workflow dialog for [hive].
///
/// Supports optional [initialStepOverride] to jump straight to a phase (such as
/// `'introduced_cage'` when switching to chew-out) and optional [onOpenDetails]
/// to open the hive detail sheet afterwards. Mutates [hive] and persists changes
/// via [repository].
Future<void> showQueenReplacementFlowDialog({
  required BuildContext context,
  required HiveData hive,
  required HiveRepository repository,
  VoidCallback? onOpenDetails,
  String? initialStepOverride,
}) async {
  final HiveData liveHive = repository.resolveLiveHive(hive);
  if (initialStepOverride != null && initialStepOverride.isNotEmpty) {
    liveHive.queenReplacementState = initialStepOverride;
    hive.queenReplacementState = initialStepOverride;
  } else if (liveHive.queenReplacementState == null ||
      liveHive.queenReplacementState == 'needs_replacement') {
    // If an open "switch queen cage to chew-out" task exists, the colony is
    // already in the 3-day closed-cage adaptation phase.
    final bool hasOpenCageSwitchTask = repository.scheduledTasks.any(
      (t) =>
          !t.isCompleted &&
          t.hiveId == liveHive.id &&
          t.title.contains('kirágósra állítása'),
    );
    if (hasOpenCageSwitchTask) {
      liveHive.queenReplacementState = 'introduced_cage';
      hive.queenReplacementState = 'introduced_cage';
    }
  }

  // Local state flags driving the sub-views inside the StatefulBuilder dialog.
  QueenData? selectedQueen;
  bool isSelectingQueenSource = false;
  bool isShowingRegisteredPicker = false;
  bool isShowingQueenWizard = false;
  bool isShowingIntroductionChoice =
      (liveHive.queenReplacementState == 'choosing_intro_mode');

  // Wizard state: generate a collision-free unique HU-<year>-<nnn> queen ID.
  final existingQueenIds = <String>{
    ...repository.queens.map((q) => q.id),
    ...repository.hives
        .where((h) => h.queen != null)
        .map((h) => h.queen!.id),
  };
  final random = math.Random();
  String wizardQueenId = '';
  for (int attempt = 0; attempt < 20; attempt++) {
    final cand = 'HU-${DateTime.now().year}-${100 + random.nextInt(900)}';
    if (!existingQueenIds.contains(cand)) {
      wizardQueenId = cand;
      break;
    }
  }
  if (wizardQueenId.isEmpty) {
    wizardQueenId =
        'HU-${DateTime.now().year}-${DateTime.now().millisecondsSinceEpoch % 100000}';
  }
  final TextEditingController idController = TextEditingController(text: wizardQueenId);
  String wizardVintage = '${DateTime.now().year} (Fehér)';

  // Lineage and breeder metadata (strictly Pannon Carnica stock).
  String motherBreeder = 'Keszthelyi Génmegőrző';
  final TextEditingController motherBreederController = TextEditingController(text: motherBreeder);
  String motherSeries = 'P24-01';
  final TextEditingController motherSeriesController = TextEditingController(text: motherSeries);

  String fatherBreeder = 'Szemerits József';
  final TextEditingController fatherBreederController = TextEditingController(text: fatherBreeder);
  String fatherSeries = 'SZ24-03';
  final TextEditingController fatherSeriesController = TextEditingController(text: fatherSeries);

  final List<String> commonBreeders = [
    'Keszthelyi Génmegőrző',
    'Szemerits József',
    'Bross Péter',
    'Hegedűs Dénes',
    'Saját tenyészet',
  ];

  final List<String> vintageOptions = [
    '${DateTime.now().year} (Fehér)',
    '${DateTime.now().year - 1} (Kék)',
    '${DateTime.now().year - 2} (Zöld)',
    '${DateTime.now().year - 3} (Piros)',
    '${DateTime.now().year - 4} (Sárga)',
  ];

  try {
    await showDialog(
    context: context,
    barrierDismissible: true,
    builder: (dialogCtx) {
      return StatefulBuilder(
        builder: (ctx, setDialogState) {
          final String state =
              liveHive.queenReplacementState ??
              hive.queenReplacementState ??
              'needs_replacement';

          final bool isWarningState = (state == 'needs_replacement' ||
              (state == 'queen_removed' &&
                  !isSelectingQueenSource &&
                  !isShowingRegisteredPicker &&
                  !isShowingQueenWizard &&
                  !isShowingIntroductionChoice));

          return AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(
                color: isWarningState
                    ? Colors.redAccent
                    : (isShowingQueenWizard || isSelectingQueenSource)
                        ? const Color(0xFF10b981)
                        : Colors.amberAccent,
                width: 2,
              ),
            ),
            titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
            contentPadding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
            actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isWarningState
                        ? Colors.red.withAlpha(50)
                        : (isShowingQueenWizard || isSelectingQueenSource)
                            ? const Color(0xFF10b981).withAlpha(50)
                            : Colors.amber.withAlpha(50),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    (state == 'needs_replacement')
                        ? Icons.warning_rounded
                        : (state == 'queen_removed' &&
                                !isSelectingQueenSource &&
                                !isShowingRegisteredPicker &&
                                !isShowingQueenWizard &&
                                !isShowingIntroductionChoice)
                            ? Icons.heart_broken_outlined
                            : isSelectingQueenSource
                                ? Icons.tune
                                : isShowingRegisteredPicker
                                    ? Icons.inventory_2_outlined
                                    : isShowingQueenWizard
                                        ? Icons.auto_awesome
                                        : (state == 'introduced_cage')
                                            ? Icons.lock_clock
                                            : Icons.workspace_premium,
                    color: isWarningState
                        ? Colors.redAccent
                        : (isShowingQueenWizard || isSelectingQueenSource)
                            ? const Color(0xFF10b981)
                            : Colors.amberAccent,
                    size: 30,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (state == 'needs_replacement')
                            ? 'Anyacsere: ${hive.name}'
                            : (state == 'queen_removed' &&
                                    !isSelectingQueenSource &&
                                    !isShowingRegisteredPicker &&
                                    !isShowingQueenWizard &&
                                    !isShowingIntroductionChoice)
                                ? 'Anya eltávolítva: ${hive.name}'
                                : isSelectingQueenSource
                                    ? 'Új anya választás'
                                    : isShowingRegisteredPicker
                                        ? 'Szabad anyák listája'
                                        : isShowingQueenWizard
                                            ? 'Új anya regisztráció'
                                            : (state == 'introduced_cage')
                                                ? 'Szoktatós anya: ${hive.name}'
                                                : 'Új anya beadása: ${hive.name}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isWarningState
                                  ? Colors.redAccent.withAlpha(40)
                                  : (isShowingQueenWizard || isSelectingQueenSource)
                                      ? const Color(0xFF10b981).withAlpha(40)
                                      : Colors.amberAccent.withAlpha(40),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              (state == 'needs_replacement')
                                  ? '🚨 SÜRGŐS BEAVATKOZÁS'
                                  : (state == 'queen_removed' &&
                                          !isSelectingQueenSource &&
                                          !isShowingRegisteredPicker &&
                                          !isShowingQueenWizard &&
                                          !isShowingIntroductionChoice)
                                      ? '⚠️ ANYÁTLAN CSALÁD'
                                      : isSelectingQueenSource
                                          ? '👑 ANYA FORRÁS'
                                          : isShowingRegisteredPicker
                                              ? '📋 SZABAD ANYÁK'
                                              : isShowingQueenWizard
                                                  ? '✨ VARÁZSLÓ'
                                                  : (state == 'introduced_cage')
                                                      ? '🔒 ZÁRT ZÁRKA (Szoktatás)'
                                                      : '👑 BEADÁSI MÓD',
                              style: TextStyle(
                                color: isWarningState
                                    ? Colors.redAccent
                                    : (isShowingQueenWizard || isSelectingQueenSource)
                                        ? const Color(0xFF10b981)
                                        : Colors.amberAccent,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const Spacer(),
                          if (state == 'introduced_cage' ||
                              isShowingIntroductionChoice)
                            HelpBubbleButton(
                              title: 'Anyásítási protokoll',
                              message: (state == 'introduced_cage')
                                  ? 'Az új anya zárt kalitkában szokja a családot. ${repository.queenCageDurationDays} nap után állítsd át cukorlepényes kirágósra!'
                                  : '• Szoktatósra: ${repository.queenCageDurationDays} napos zárt zárka a leölés megelőzésére.\n• Kirágósra: Cukorlepényes kirágás + ${repository.queenChewoutLockDays} napos nyugalmi LAKAT (tilos a kaptár bolygatása)!',
                              iconColor: Colors.amberAccent,
                              size: 18,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // --- STEP 1: QUEEN MARKED FOR REPLACEMENT (OLD QUEEN REMOVAL) ---
                  if (state == 'needs_replacement') ...[
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 4,
                      ),
                      onPressed: () {
                        liveHive.queenReplacementState = 'queen_removed';
                        liveHive.status = 'red';
                        hive.queenReplacementState = 'queen_removed';
                        hive.status = 'red';
                        repository.setHiveWorkflowStep(
                          liveHive.id,
                          'anyasitas',
                          'queen_removed',
                        );
                        repository.updateHive(
                          liveHive,
                          historyEventType: 'anyacsere',
                          historyDescription:
                              'Régi méhanya eltávolítva (Anyátlan állapot).',
                        );
                        setDialogState(() {});
                      },
                      icon: const Icon(Icons.check_circle_outline, size: 24),
                      label: const Text(
                        'Anya eltávolítva',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.pop(dialogCtx),
                      child: const Text('Mégse', style: TextStyle(fontSize: 14)),
                    ),
                  ]

                  // --- STEP 2: QUEEN REMOVED (CHOOSE NEW QUEEN OR LIQUIDATE COLONY) ---
                  else if (state == 'queen_removed' &&
                      !isSelectingQueenSource &&
                      !isShowingRegisteredPicker &&
                      !isShowingQueenWizard &&
                      !isShowingIntroductionChoice) ...[
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF10b981), // Zöld
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 4,
                      ),
                      onPressed: () {
                        setDialogState(() {
                          isSelectingQueenSource = true;
                        });
                      },
                      icon: const Icon(Icons.workspace_premium, size: 24),
                      label: const Text(
                        'Új anya',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(height: 10),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepOrangeAccent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 4,
                      ),
                      onPressed: () {
                        showDialog(
                          context: context,
                          builder: (confirmCtx) => AlertDialog(
                            backgroundColor: const Color(0xFF1E293B),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            title: const Row(
                              children: [
                                Icon(Icons.call_merge, color: Colors.deepOrangeAccent, size: 26),
                                SizedBox(width: 8),
                                Text('Család felszámolása?', style: TextStyle(color: Colors.white, fontSize: 16)),
                              ],
                            ),
                            content: const Text(
                              'A család funkciója Selejtre vált. A nép lesöpörhető vagy más családok felerősítésére használható fel.\n\nBiztosan felszámolod?',
                              style: TextStyle(color: Colors.white70, fontSize: 13),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(confirmCtx),
                                child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
                              ),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrangeAccent),
                                onPressed: () {
                                  Navigator.pop(confirmCtx);
                                  hive.familyFunction = 'selejt';
                                  hive.queenReplacementState = null;
                                  repository.clearHiveWorkflow(hive.id, 'anyasitas');
                                  hive.status = 'yellow';
                                  repository.updateHive(
                                    hive,
                                    historyEventType: 'felszamolas',
                                    historyDescription:
                                        'Család felszámolásra jelölve (Selejt funkció).',
                                  );
                                  Navigator.pop(dialogCtx);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Család felszámolásra jelölve (Selejt funkció)!'),
                                      backgroundColor: Colors.deepOrange,
                                    ),
                                  );
                                },
                                child: const Text('Igen, felszámolás', style: TextStyle(color: Colors.white)),
                              ),
                            ],
                          ),
                        );
                      },
                      icon: const Icon(Icons.call_merge, size: 22),
                      label: const Text(
                        'Család felszámolása',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.pop(dialogCtx),
                      child: const Text('Mégse', style: TextStyle(fontSize: 14)),
                    ),
                  ]

                  // --- STEP 2/A: SELECT QUEEN SOURCE (REGISTERED POOL VS NEW WIZARD) ---
                  else if (isSelectingQueenSource) ...[
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7), // Kék
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 3,
                      ),
                      onPressed: () {
                        setDialogState(() {
                          isSelectingQueenSource = false;
                          isShowingRegisteredPicker = true;
                        });
                      },
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.white.withAlpha(25),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.inventory_2_outlined, size: 24, color: Colors.white),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Már regisztrált anya',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                ),
                                Text(
                                  'Kaptárhoz nem rendelt anyák (${repository.getUnassignedQueens().length} db szabad)',
                                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right, color: Colors.white70),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF10b981), // Zöld
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 3,
                      ),
                      onPressed: () {
                        setDialogState(() {
                          wizardQueenId = 'HU-${DateTime.now().year}-${100 + random.nextInt(900)}';
                          idController.text = wizardQueenId;
                          isSelectingQueenSource = false;
                          isShowingQueenWizard = true;
                        });
                      },
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.white.withAlpha(25),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.auto_awesome, size: 24, color: Colors.white),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Új anya regisztrációja',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                ),
                                Text(
                                  'Varázsló: Generált ID, évjárat, tiszta lap',
                                  style: TextStyle(fontSize: 11, color: Colors.white70),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right, color: Colors.white70),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
                        setDialogState(() {
                          isSelectingQueenSource = false;
                        });
                      },
                      child: const Text('Vissza', style: TextStyle(fontSize: 14)),
                    ),
                  ]

                  // --- STEP 2/B: LIST OF UNASSIGNED REGISTERED QUEENS ---
                  else if (isShowingRegisteredPicker) ...[
                    Builder(
                      builder: (context) {
                        final unassignedQueens = repository.getUnassignedQueens();

                        if (unassignedQueens.isEmpty) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0F172A),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.white12),
                                ),
                                child: Column(
                                  children: [
                                    const Icon(Icons.inventory_2_outlined, size: 40, color: Colors.white38),
                                    const SizedBox(height: 8),
                                    const Text(
                                      'Nincs szabad regisztrált anya!',
                                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                                    ),
                                    const SizedBox(height: 4),
                                    const Text(
                                      'A nyilvántartásban minden élő anya egy-egy családhoz van már rendelve.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: Colors.white60, fontSize: 11.5),
                                    ),
                                    const SizedBox(height: 12),
                                    ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF10b981),
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                      ),
                                      onPressed: () {
                                        setDialogState(() {
                                          wizardQueenId = 'HU-${DateTime.now().year}-${100 + random.nextInt(900)}';
                                          idController.text = wizardQueenId;
                                          isShowingRegisteredPicker = false;
                                          isShowingQueenWizard = true;
                                        });
                                      },
                                      icon: const Icon(Icons.auto_awesome, size: 18),
                                      label: const Text('Új anya regisztrációja (Varázsló)'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        }

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Válassz ki egy szabad anyát a beadáshoz:',
                              style: TextStyle(color: Colors.white70, fontSize: 12),
                            ),
                            const SizedBox(height: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 260),
                              child: ListView.separated(
                                shrinkWrap: true,
                                itemCount: unassignedQueens.length,
                                separatorBuilder: (ctx, i) => const SizedBox(height: 8),
                                itemBuilder: (context, index) {
                                  final q = unassignedQueens[index];
                                  final color = getQueenVintageColor(q.vintage);

                                  return Material(
                                    color: const Color(0xFF0F172A),
                                    borderRadius: BorderRadius.circular(12),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () {
                                        setDialogState(() {
                                          selectedQueen = q;
                                          isShowingRegisteredPicker = false;
                                          isShowingIntroductionChoice = true;
                                        });
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(color: Colors.white12),
                                        ),
                                        child: Row(
                                          children: [
                                            Container(
                                              width: 34,
                                              height: 34,
                                              decoration: BoxDecoration(
                                                color: color.withAlpha(40),
                                                shape: BoxShape.circle,
                                                border: Border.all(color: color, width: 2),
                                              ),
                                              child: Icon(Icons.workspace_premium, color: color, size: 18),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    q.id,
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontWeight: FontWeight.bold,
                                                      fontSize: 14,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    '${q.vintage} • ${q.origin}',
                                                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.amberAccent),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
                        setDialogState(() {
                          isShowingRegisteredPicker = false;
                          isSelectingQueenSource = true;
                        });
                      },
                      child: const Text('Vissza', style: TextStyle(fontSize: 14)),
                    ),
                  ]

                  // --- STEP 2/C: NEW QUEEN REGISTRATION WIZARD (ID, VINTAGE, LINEAGE, CLEAN SLATE) ---
                  else if (isShowingQueenWizard) ...[
                    // 1. Queen ID field with randomized generator button.
                    Row(
                      children: [
                        const Text(
                          'Anya azonosítója:',
                          style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () {
                            setDialogState(() {
                              wizardQueenId = 'HU-${DateTime.now().year}-${100 + random.nextInt(900)}';
                              idController.text = wizardQueenId;
                            });
                          },
                          icon: const Icon(Icons.casino_outlined, size: 16, color: Colors.amberAccent),
                          label: const Text('Sorsolás 🎲', style: TextStyle(color: Colors.amberAccent, fontSize: 11)),
                          style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                        ),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: TextField(
                        controller: idController,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          hintText: 'pl. HU-2026-101',
                          hintStyle: TextStyle(color: Colors.white30),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // 2. Vintage year & international marking color selector.
                    const Text(
                      'Évjárat & Jelölőszín:',
                      style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: vintageOptions.map((v) {
                        final isSelected = (wizardVintage == v);
                        final dotColor = getQueenVintageColor(v);

                        return ChoiceChip(
                          selected: isSelected,
                          onSelected: (selected) {
                            if (selected) {
                              setDialogState(() {
                                wizardVintage = v;
                              });
                            }
                          },
                          backgroundColor: const Color(0xFF0F172A),
                          selectedColor: const Color(0xFF1E3A8A),
                          side: BorderSide(
                            color: isSelected ? Colors.amberAccent : Colors.white24,
                            width: isSelected ? 1.5 : 1,
                          ),
                          avatar: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: dotColor,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.black45),
                            ),
                          ),
                          label: Text(
                            v,
                            style: TextStyle(
                              color: isSelected ? Colors.white : Colors.white70,
                              fontSize: 11,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),

                    // 3. Breed badge (strictly Pannon Carnica / Apis mellifera carnica).
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFF064E3B).withAlpha(120),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.greenAccent.withAlpha(120)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.verified, color: Colors.greenAccent, size: 18),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Fajta: Pannon Krajnai (Apis mellifera carnica)',
                              style: TextStyle(
                                color: Colors.greenAccent,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 4. Maternal lineage (queen breeder & breeding series).
                    const Text(
                      'Anyacsalád vonala (Anya tenyésztője & Szériája):',
                      style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: commonBreeders.map((b) {
                        final isSel = (motherBreeder == b);
                        return ChoiceChip(
                          selected: isSel,
                          onSelected: (val) {
                            if (val) {
                              setDialogState(() {
                                motherBreeder = b;
                                motherBreederController.text = b;
                              });
                            }
                          },
                          backgroundColor: const Color(0xFF0F172A),
                          selectedColor: const Color(0xFF1E3A8A),
                          side: BorderSide(color: isSel ? Colors.lightBlueAccent : Colors.white24),
                          label: Text(
                            b,
                            style: TextStyle(color: isSel ? Colors.white : Colors.white70, fontSize: 10.5),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Container(
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: TextField(
                              controller: motherBreederController,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                hintText: 'Tenyésztő neve / OMME kód',
                                hintStyle: TextStyle(color: Colors.white30, fontSize: 11),
                              ),
                              onChanged: (val) {
                                setDialogState(() {
                                  motherBreeder = val;
                                });
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: Container(
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: TextField(
                              controller: motherSeriesController,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                hintText: 'Széria (pl. P24-01)',
                                hintStyle: TextStyle(color: Colors.white30, fontSize: 11),
                              ),
                              onChanged: (val) {
                                setDialogState(() {
                                  motherSeries = val;
                                });
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // 5. Paternal lineage (drone colony breeder & series).
                    const Text(
                      'Apacsalád vonala (Herecsalád tenyésztője & Szériája):',
                      style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: commonBreeders.map((b) {
                        final isSel = (fatherBreeder == b);
                        return ChoiceChip(
                          selected: isSel,
                          onSelected: (val) {
                            if (val) {
                              setDialogState(() {
                                fatherBreeder = b;
                                fatherBreederController.text = b;
                              });
                            }
                          },
                          backgroundColor: const Color(0xFF0F172A),
                          selectedColor: const Color(0xFF1E3A8A),
                          side: BorderSide(color: isSel ? Colors.lightBlueAccent : Colors.white24),
                          label: Text(
                            b,
                            style: TextStyle(color: isSel ? Colors.white : Colors.white70, fontSize: 10.5),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Container(
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: TextField(
                              controller: fatherBreederController,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                hintText: 'Herecsalád tenyésztője',
                                hintStyle: TextStyle(color: Colors.white30, fontSize: 11),
                              ),
                              onChanged: (val) {
                                setDialogState(() {
                                  fatherBreeder = val;
                                });
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: Container(
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: TextField(
                              controller: fatherSeriesController,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                hintText: 'Széria (pl. SZ24-03)',
                                hintStyle: TextStyle(color: Colors.white30, fontSize: 11),
                              ),
                              onChanged: (val) {
                                setDialogState(() {
                                  fatherSeries = val;
                                });
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // 6. Inbreeding guard: blocks identical maternal & paternal breeder+series.
                    Builder(
                      builder: (ctx) {
                        final bool isInbreeding = motherBreeder.trim().isNotEmpty &&
                            motherSeries.trim().isNotEmpty &&
                            motherBreeder.trim().toLowerCase() == fatherBreeder.trim().toLowerCase() &&
                            motherSeries.trim().toLowerCase() == fatherSeries.trim().toLowerCase();

                        if (isInbreeding) {
                          return Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.red.withAlpha(40),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Colors.redAccent, width: 1.5),
                            ),
                            child: const Row(
                              children: [
                                Icon(Icons.warning_amber_rounded, color: Colors.redAccent, size: 24),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '⚠️ Beltenyészet tilalom! Az anya- és az apacsalád nem származhat ugyanazon tenyésztő azonos szériájából (csd homozigóta, lyukacsos fiasítás veszélye)! Válassz eltérő szériát vagy vérvonalat!',
                                    style: TextStyle(color: Colors.redAccent, fontSize: 11, fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }

                        return Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.green.withAlpha(25),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.greenAccent.withAlpha(80)),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.verified, color: Colors.greenAccent, size: 18),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Különböző vérvonal: Anyai és apai ág elkülönül, heterózis hatás biztosított.',
                                  style: TextStyle(color: Colors.greenAccent, fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 10),

                    // 7. "Clean slate" notice: colony evaluation resets for the new queen.
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.teal.withAlpha(25),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.tealAccent.withAlpha(80)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.auto_stories, color: Colors.tealAccent, size: 20),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Tiszta lap :) Az értékelési pontszámok és feljegyzések alaphelyzetbe állnak az új anyához.',
                              style: TextStyle(color: Colors.tealAccent, fontSize: 11),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Persist new queen in repository and advance to introduction choice.
                    Builder(
                      builder: (ctx) {
                        final bool isInbreeding = motherBreeder.trim().isNotEmpty &&
                            motherSeries.trim().isNotEmpty &&
                            motherBreeder.trim().toLowerCase() == fatherBreeder.trim().toLowerCase() &&
                            motherSeries.trim().toLowerCase() == fatherSeries.trim().toLowerCase();

                        return ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: isInbreeding ? Colors.grey : const Color(0xFF10b981),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            elevation: 3,
                          ),
                          onPressed: isInbreeding
                              ? null
                              : () {
                                  final chosenId = idController.text.trim().isEmpty ? wizardQueenId : idController.text.trim();
                                  final fullOrigin =
                                      'Pannon Krajnai • Anya: ${motherBreeder.trim()} (${motherSeries.trim()}) × Apa: ${fatherBreeder.trim()} (${fatherSeries.trim()})';
                                  final newQueen = QueenData(
                                    id: chosenId,
                                    origin: fullOrigin,
                                    vintage: wizardVintage,
                                    isAlive: true,
                                    needsReplacement: false,
                                    breeder: motherBreeder.trim(),
                                    motherLine: '${motherBreeder.trim()} - ${motherSeries.trim()}',
                                    fatherLine: '${fatherBreeder.trim()} - ${fatherSeries.trim()}',
                                  );

                                  // Regisztráció az adatbázisba
                                  repository.addQueen(newQueen);

                                  setDialogState(() {
                                    selectedQueen = newQueen;
                                    isShowingQueenWizard = false;
                                    isShowingIntroductionChoice = true;
                                  });
                                },
                          icon: const Icon(Icons.arrow_forward, size: 20),
                          label: const Text(
                            'Mentés és továbblépés a beadáshoz',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
                        setDialogState(() {
                          isShowingQueenWizard = false;
                          isSelectingQueenSource = true;
                        });
                      },
                      child: const Text('Vissza', style: TextStyle(fontSize: 14)),
                    ),
                  ]

                  // --- STEP 3: NEW QUEEN INTRODUCTION (MANDATORY 3-DAY CLOSED CAGE) ---
                  else if (isShowingIntroductionChoice) ...[
                    // Selected queen summary banner with edit shortcut.
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.amberAccent.withAlpha(120)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.workspace_premium,
                            color: getQueenVintageColor(selectedQueen?.vintage ?? ''),
                            size: 24,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Anya: ${selectedQueen?.id ?? "Új anya"}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  '${selectedQueen?.vintage ?? ""} • ${selectedQueen?.origin ?? ""}',
                                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              setDialogState(() {
                                isShowingIntroductionChoice = false;
                                isSelectingQueenSource = true;
                              });
                            },
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text('Módosít', style: TextStyle(color: Colors.amberAccent, fontSize: 11)),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.blue.withAlpha(25),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.lightBlueAccent.withAlpha(90)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.info_outline, color: Colors.lightBlueAccent, size: 20),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Kötelező szoktatási fázis: Új anya esetén közvetlen kirágásra adás nem engedélyezett (leölési veszély). Az anyát először 3 napig zárt kalitkában szoktatjuk a családhoz!',
                              style: TextStyle(color: Colors.lightBlueAccent, fontSize: 11),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7), // Kék / Cyan
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 3,
                      ),
                      onPressed: () {
                        final queenToAssign = selectedQueen ??
                            QueenData(
                              id: 'Új anya (${DateTime.now().year})',
                              origin: 'Pannon Krajnai • Szoktatós',
                              vintage: '${DateTime.now().year}',
                              isAlive: true,
                              needsReplacement: false,
                            );

                        liveHive.queenReplacementState = 'introduced_cage';
                        liveHive.queenIntroducedAt = DateTime.now();
                        liveHive.status = 'green';
                        liveHive.queen = queenToAssign;
                        liveHive.resetEvaluation(
                          newQueenId: queenToAssign.id,
                          reason: 'Tiszta lap - beadva szoktatósra (${queenToAssign.id})',
                        );
                        if (!identical(liveHive, hive)) {
                          hive.queenReplacementState = 'introduced_cage';
                          hive.queenIntroducedAt = liveHive.queenIntroducedAt;
                          hive.status = 'green';
                          hive.queen = queenToAssign;
                          hive.evaluation = liveHive.evaluation;
                        }

                        repository.scheduleQueenReplacementTasks(liveHive, isCageMode: true);
                        repository.updateHive(
                          liveHive,
                          historyEventType: 'anyasitas',
                          historyDescription:
                              'Új méhanya (${queenToAssign.id}) zárt kalitkában szoktatósra beadva (3 nap, Tiszta lap).',
                        );
                        Navigator.pop(dialogCtx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Új anya (${queenToAssign.id}) szoktatósra beadva!\n'
                              '🔒 ${repository.queenCageDurationDays} napos zárt beszoktatás aktív a leölés megelőzésére.\n'
                              '📅 3 nap múlva esedékes az anyakalitka kirágósra állítása.',
                            ),
                            backgroundColor: Colors.teal,
                            duration: const Duration(seconds: 5),
                          ),
                        );
                      },
                      child: const Row(
                        children: [
                          Icon(Icons.lock_clock, size: 26),
                          SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Új anya beadva szoktatósra', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                                SizedBox(height: 2),
                                Text('Kötelező zárt kalitka (3 nap beszoktatás a leölés megelőzésére)', style: TextStyle(fontSize: 11, color: Colors.white70)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
                        setDialogState(() {
                          isShowingIntroductionChoice = false;
                          isSelectingQueenSource = true;
                        });
                      },
                      child: const Text('Vissza', style: TextStyle(fontSize: 14)),
                    ),
                  ]

                  // --- STEP 4: SWITCH FROM CLOSED CAGE TO CHEW-OUT RELEASE + QUIET LOCK ---
                  else if (state == 'introduced_cage') ...[
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.amberAccent,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
                        liveHive.queenReplacementState = 'introduced_chewout';
                        liveHive.queenIntroducedAt = DateTime.now();
                        final lockEnd = repository.computeQueenLockEnd(DateTime.now());
                        final int lockDays = repository.queenChewoutLockDays;
                        final int acousticMin = repository.queenLockAcousticIntervalMin;
                        liveHive.lockedUntil = lockEnd;
                        liveHive.lockReason = 'Új anya kirágósra adva (Ne nyúlj hozzá!)';
                        liveHive.status = 'green';
                        liveHive.isAcousticSentinelActive = true;
                        liveHive.acousticSampleIntervalMinutes = acousticMin;

                        if (!identical(liveHive, hive)) {
                          hive.queenReplacementState = 'introduced_chewout';
                          hive.queenIntroducedAt = liveHive.queenIntroducedAt;
                          hive.lockedUntil = lockEnd;
                          hive.lockReason = liveHive.lockReason;
                          hive.status = 'green';
                          hive.isAcousticSentinelActive = true;
                          hive.acousticSampleIntervalMinutes = acousticMin;
                        }

                        // Schedule post-lock brood inspection at 10:00 AM on the lock expiry day.
                        final inspectionDate = DateTime(
                          lockEnd.year,
                          lockEnd.month,
                          lockEnd.day,
                          10,
                          0,
                        );
                        repository.scheduleQueenReplacementTasks(
                          liveHive,
                          isCageMode: false,
                          custom14DayDate: inspectionDate,
                        );
                        repository.updateHive(
                          liveHive,
                          historyEventType: 'anyasitas',
                          historyDescription:
                              'Anyakalitka kirágósra állítva, $lockDays napos nyugalmi lakat és sűrített akusztikai felügyelet aktiválva.',
                        );

                        Navigator.pop(dialogCtx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Kirágósra állítva! Kaptár $lockDays napra zárolva (🔒 Lakat: Tilos bolygatni)!\n'
                              '🎧 Sűrített akusztikai felügyelet aktív ($acousticMin percenkénti hallgatózás)!\n'
                              'A monitor éberen figyeli a méhzúgást, és anomália esetén azonnal figyelmeztet.\n'
                              '📅 Vizsgálat a lakat lejáratakor: ${inspectionDate.year}.${inspectionDate.month.toString().padLeft(2, '0')}.${inspectionDate.day.toString().padLeft(2, '0')} (10:00)',
                            ),
                            backgroundColor: Colors.teal,
                            duration: const Duration(seconds: 6),
                          ),
                        );
                      },
                      icon: const Icon(Icons.lock, color: Colors.black, size: 22),
                      label: Text(
                        'Átállítás kirágósra (${repository.queenChewoutLockDays} napos Lakat)',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.black),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.pop(dialogCtx),
                      child: const Text('Mégse', style: TextStyle(fontSize: 14)),
                    ),
                  ],

                  if (onOpenDetails != null) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogCtx);
                        onOpenDetails();
                      },
                      icon: const Icon(Icons.open_in_new, size: 16, color: Colors.white54),
                      label: const Text(
                        'Kaptár adatlap megtekintése',
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );
    },
  );
  } finally {
    // Delay controller disposal until dialog close animation finishes.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      idController.dispose();
      motherBreederController.dispose();
      motherSeriesController.dispose();
      fatherBreederController.dispose();
      fatherSeriesController.dispose();
    });
  }
}

/// Displays the locked-hive ("Do Not Disturb") warning dialog for [hive].
///
/// Explains the active quiet-period reason (queen chew-out or post-strengthening
/// integration), remaining days, scheduled inspection date, and provides a
/// confirmed manual lock-override action logged via [repository].
Future<void> showLockedHiveWarningDialog({
  required BuildContext context,
  required HiveData hive,
  required HiveRepository repository,
  VoidCallback? onOpenDetails,
}) async {
  await showDialog(
    context: context,
    barrierDismissible: true,
    builder: (ctx) {
      final int remainingDays = hive.lockedDaysRemaining;
      final String untilFormatted = hive.lockedUntilFormatted;
      final String rawReason = (hive.lockReason ?? '').trim();
      final bool isStrengtheningLock = rawReason.toLowerCase().contains(
        'felerősít',
      );
      final String displayReason = rawReason.isNotEmpty
          ? rawReason
          : 'Új anya beadása / anyásítás utáni nyugalmi idő';
      final String scheduledCheckText = isStrengtheningLock
          ? 'Nyugalom vége: $untilFormatted\nFelerősített család összeszokásának ellenőrzése'
          : 'Ütemezett vizsgálat: $untilFormatted (10:00)\nAnyásítás, petézés & fiasítás ellenőrzése';
      final String helpMessage = isStrengtheningLock
          ? 'A frissen felerősített családnak (fias keretek és/vagy dajkaméhek) 2–3 nap nyugalomra van szüksége, hogy a méhek összeszokjanak és ne alakuljon ki zavargás vagy anyabántalmazás.'
          : 'Új anya kirágósra beadva! A korai bolygatás, füstölés vagy keretmozgatás az új anya azonnali lefojtásához (megöléséhez) vezethet!\n\nA kirágás és a petézés megkezdése 2 hetes teljes nyugalmat igényel.';

      return AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Colors.amberAccent, width: 2.5),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
        contentPadding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.withAlpha(45),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.amberAccent, width: 2),
              ),
              child: const Icon(Icons.lock, color: Colors.amberAccent, size: 32),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'KAPTÁR ZÁROLVA',
                    style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.8,
                    ),
                  ),
                  Text(
                    '${hive.name} • NE NYÚLJ HOZZÁ!',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.amberAccent.withAlpha(90)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.info_outline,
                          color: Colors.amberAccent,
                          size: 16,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Zárolás oka:',
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                displayReason,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Divider(color: Colors.white24, height: 10),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Hátralévő nyugalmi idő:',
                          style: TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                        Text(
                          '$remainingDays nap',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Zárolás lejárata:',
                          style: TextStyle(color: Colors.white54, fontSize: 12),
                        ),
                        Text(
                          untilFormatted,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Divider(color: Colors.white24, height: 10),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Icon(
                          Icons.event_available,
                          color: Colors.tealAccent,
                          size: 16,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            scheduledCheckText,
                            style: const TextStyle(
                              color: Colors.tealAccent,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.red.withAlpha(20),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.redAccent.withAlpha(60)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.report_problem,
                      color: Colors.amberAccent,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Tilos a kaptár bolygatása a nyugalmi idő alatt!',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    HelpBubbleButton(
                      title: 'Lakat védelem miértje',
                      message: helpMessage,
                      iconColor: Colors.amberAccent,
                      size: 16,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF10b981),
              foregroundColor: Colors.white,
              minimumSize: const Size(double.infinity, 48),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'Értem, nem nyúlok hozzá (Bezárás)',
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (unlockCtx) => AlertDialog(
                        backgroundColor: const Color(0xFF1E293B),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        title: const Text(
                          'Zárolás kényszerű feloldása?',
                          style: TextStyle(color: Colors.redAccent),
                        ),
                        content: Text(
                          'Biztosan feloldod a nyugalmi lakatot?\nOk: $displayReason\n\nCsak akkor ajánlott, ha indokolt a kaptár megnyitása!',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(unlockCtx),
                            child: const Text(
                              'Mégse',
                              style: TextStyle(color: Colors.grey),
                            ),
                          ),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.redAccent,
                            ),
                            onPressed: () {
                              Navigator.pop(unlockCtx);
                              hive.lockedUntil = null;
                              hive.lockReason = null;
                              repository.updateHive(
                                hive,
                                historyEventType: 'lakat_feloldas',
                                historyDescription:
                                    'Nyugalmi zárolás (lakat) kézzel feloldva ($displayReason).',
                              );
                              Navigator.pop(ctx);
                              if (onOpenDetails != null) onOpenDetails();
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Kaptár zárolása feloldva!'),
                                  backgroundColor: Colors.orange,
                                ),
                              );
                            },
                            child: const Text(
                              'Feloldás és megnyitás',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                  child: const Text(
                    'Zárolás feloldása',
                    style: TextStyle(color: Colors.redAccent, fontSize: 12),
                  ),
                ),
                if (onOpenDetails != null)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      onOpenDetails();
                    },
                    child: const Text(
                      'Adatlap megnyitása →',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    },
  );
}
