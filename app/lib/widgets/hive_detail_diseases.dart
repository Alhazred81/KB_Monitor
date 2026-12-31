// Part of hive_detail_sheet.dart handling disease reporting bottom sheets,
// the emergency American Foulbrood ("Hans protocol") quarantine confirmation
// dialog, and colony trait rating rows (`+`, `0`, `-`).

part of 'hive_detail_sheet.dart';

/// Disease reporting and colony trait UI helpers for [_HiveDetailSheetState].
extension _HiveDetailDiseasesExt on _HiveDetailSheetState {
  /// Opens a modal bottom sheet listing the 6 primary bee diseases and an
  /// "Other" button for less common conditions. Selecting American Foulbrood
  /// (`nyulos`) triggers the mandatory [_confirmHansProtocol] confirmation.
  void _showDiseasesDialog(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    // Primary 6 diseases displayed in the 2-column grid.
    const List<Map<String, dynamic>> diseases = [
      {
        'id': 'nyulos',
        'label': 'Nyúlós\nköltésrothadás',
        'color': Color(0xFFFF1744),
      },
      {
        'id': 'varroa',
        'label': 'Varroatózis',
        'color': Color(0xFFFF5722),
      },
      {
        'id': 'alanyassag',
        'label': 'Álanyásság',
        'color': Color(0xFFD946EF),
      },
      {
        'id': 'nozema',
        'label': 'Nozematózis',
        'color': Color(0xFFFF9800),
      },
      {
        'id': 'enyhe',
        'label': 'Enyhe\nköltésrothadás',
        'color': Color(0xFFFFC107),
      },
      {
        'id': 'meszesedes',
        'label': 'Költés-\nmeszesedés',
        'color': Color(0xFF38BDF8),
      },
    ];

    // Secondary / less common diseases accessible via the "Egyéb" (Other) button.
    const List<Map<String, dynamic>> otherDiseases = [
      {
        'id': 'kovi',
        'label': 'Kövi költés',
        'color': Color(0xFFFF5722),
      },
      {
        'id': 'kronikus_benulas',
        'label': 'Krónikus\nméhbénulás',
        'color': Color(0xFFFF7043),
      },
      {
        'id': 'szeptikemia',
        'label': 'Szeptikémia /\nParatífusz',
        'color': Color(0xFFEC407A),
      },
      {
        'id': 'dwv',
        'label': 'Deformált\nszárny vírus',
        'color': Color(0xFFAB47BC),
      },
      {
        'id': 'tomlos',
        'label': 'Tömlős\nköltésrothadás',
        'color': Color(0xFFFF9800),
      },
      {
        'id': 'legcsoatka',
        'label': 'Légcsőatka-\nkór',
        'color': Color(0xFFFFB300),
      },
      {
        'id': 'amoba',
        'label': 'Amőbás kór',
        'color': Color(0xFFFDD835),
      },
      {
        'id': 'teli_hasmenes',
        'label': 'Téli\nhasmenés',
        'color': Color(0xFF38BDF8),
      },
    ];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (modalCtx, setModalState) {
            final int activeOtherCount = otherDiseases
                .where((d) => hive.reportedDiseases.contains(d['id'] as String))
                .length;

            return SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                decoration: const BoxDecoration(
                  color: Color(0xFF0F172A),
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                  border: Border(
                    top: BorderSide(color: Colors.redAccent, width: 2),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 44,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                            childAspectRatio: 2.15,
                          ),
                      itemCount: diseases.length,
                      itemBuilder: (_, idx) {
                        final d = diseases[idx];
                        final String dId = d['id'] as String;
                        final Color color = d['color'] as Color;
                        final bool isActive =
                            hive.reportedDiseases.contains(dId) ||
                            (dId == 'nyulos' && hive.isQuarantined);
                        final bool useDarkTextOnFill =
                            color == const Color(0xFFFFC107) ||
                            color == const Color(0xFF38BDF8);

                        return ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: isActive
                                ? color
                                : color.withAlpha(32),
                            foregroundColor: isActive
                                ? (useDarkTextOnFill
                                      ? Colors.black
                                      : Colors.white)
                                : color,
                            side: BorderSide(
                              color: color,
                              width: isActive ? 3.0 : 2.0,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                            ),
                            elevation: isActive ? 6 : 2,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                          ),
                          onPressed: () {
                            // Activating American Foulbrood requires explicit Hans protocol confirmation.
                            if (dId == 'nyulos' && !isActive) {
                              _confirmHansProtocol(
                                modalCtx,
                                hive,
                                repository,
                                onConfirmed: () {
                                  if (mounted) _runSetState(() {});
                                },
                              );
                              return;
                            }
                            // Once quarantined under the Hans protocol, it cannot be toggled off casually.
                            if (dId == 'nyulos' && hive.isQuarantined) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    '⚠️ Nyúlós költésrothadás zárlat nem vonható vissza egyszerű érintéssel!',
                                  ),
                                  backgroundColor: Colors.red,
                                  duration: Duration(seconds: 3),
                                ),
                              );
                              return;
                            }

                            final bool added = repository.toggleHiveDisease(
                              hive,
                              dId,
                            );
                            setModalState(() {});
                            if (mounted) _runSetState(() {});

                            final cleanName = kHiveDiseaseLabels[dId] ?? dId;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  added
                                      ? 'Lejelentve: $cleanName'
                                      : 'Visszavonva: $cleanName',
                                ),
                                backgroundColor: added
                                    ? Colors.deepOrange.shade800
                                    : Colors.blueGrey.shade700,
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          },
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (isActive) ...[
                                Icon(
                                  Icons.check_circle,
                                  size: 18,
                                  color: useDarkTextOnFill
                                      ? Colors.black
                                      : Colors.white,
                                ),
                                const SizedBox(width: 6),
                              ],
                              Flexible(
                                child: Text(
                                  d['label'] as String,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 14,
                                    height: 1.15,
                                    fontWeight: FontWeight.w800,
                                    color: isActive
                                        ? (useDarkTextOnFill
                                              ? Colors.black
                                              : Colors.white)
                                        : Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: activeOtherCount > 0
                              ? Colors.blueGrey.shade700
                              : const Color(0xFF1E293B),
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: activeOtherCount > 0
                                ? Colors.amberAccent
                                : Colors.white38,
                            width: 2.0,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          ),
                        ),
                        icon: const Icon(
                          Icons.more_horiz,
                          size: 24,
                          color: Colors.amberAccent,
                        ),
                        label: Text(
                          activeOtherCount > 0
                              ? 'Egyéb ($activeOtherCount)'
                              : 'Egyéb',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        onPressed: () {
                          _showOtherDiseasesDialog(
                            context: context,
                            hive: hive,
                            repository: repository,
                            otherDiseases: otherDiseases,
                            onChanged: () {
                              setModalState(() {});
                              if (mounted) _runSetState(() {});
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Opens a secondary bottom sheet for toggling less common diseases from [otherDiseases]
  /// and invokes [onChanged] so the parent sheet updates its active badge count.
  void _showOtherDiseasesDialog({
    required BuildContext context,
    required HiveData hive,
    required HiveRepository repository,
    required List<Map<String, dynamic>> otherDiseases,
    required VoidCallback onChanged,
  }) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (subModalCtx, setSubModalState) {
            return SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                decoration: const BoxDecoration(
                  color: Color(0xFF0F172A),
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                  border: Border(
                    top: BorderSide(color: Colors.amberAccent, width: 2),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 44,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                            childAspectRatio: 2.15,
                          ),
                      itemCount: otherDiseases.length,
                      itemBuilder: (_, idx) {
                        final d = otherDiseases[idx];
                        final String dId = d['id'] as String;
                        final Color color = d['color'] as Color;
                        final bool isActive = hive.reportedDiseases.contains(dId);
                        final bool useDarkTextOnFill =
                            color == const Color(0xFFFFB300) ||
                            color == const Color(0xFFFDD835) ||
                            color == const Color(0xFF38BDF8);

                        return ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: isActive
                                ? color
                                : color.withAlpha(32),
                            foregroundColor: isActive
                                ? (useDarkTextOnFill
                                      ? Colors.black
                                      : Colors.white)
                                : color,
                            side: BorderSide(
                              color: color,
                              width: isActive ? 3.0 : 2.0,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                            ),
                            elevation: isActive ? 6 : 2,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                          ),
                          onPressed: () {
                            final bool added = repository.toggleHiveDisease(
                              hive,
                              dId,
                            );
                            setSubModalState(() {});
                            onChanged();

                            final cleanName = kHiveDiseaseLabels[dId] ?? dId;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  added
                                      ? 'Lejelentve: $cleanName'
                                      : 'Visszavonva: $cleanName',
                                ),
                                backgroundColor: added
                                    ? Colors.deepOrange.shade800
                                    : Colors.blueGrey.shade700,
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          },
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (isActive) ...[
                                Icon(
                                  Icons.check_circle,
                                  size: 18,
                                  color: useDarkTextOnFill
                                      ? Colors.black
                                      : Colors.white,
                                ),
                                const SizedBox(width: 6),
                              ],
                              Flexible(
                                child: Text(
                                  d['label'] as String,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    height: 1.15,
                                    fontWeight: FontWeight.w800,
                                    color: isActive
                                        ? (useDarkTextOnFill
                                              ? Colors.black
                                              : Colors.white)
                                        : Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Shows a non-dismissible confirmation dialog before activating the Hans
  /// protocol (official quarantine and immediate stop of feeding/pollen trapping)
  /// for the entire [hive] tower due to American Foulbrood.
  void _confirmHansProtocol(
    BuildContext context,
    HiveData hive,
    HiveRepository repository, {
    VoidCallback? onConfirmed,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => Dialog(
        backgroundColor: const Color(0xFF1E293B),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: Colors.redAccent, width: 2.5),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(18.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.shade900.withAlpha(140),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.redAccent, width: 2),
                      ),
                      child: const Icon(
                        Icons.local_fire_department,
                        color: Colors.redAccent,
                        size: 30,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Nyúlós költésrothadás!',
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Kaptár: ${hive.name} (${hive.boxes.length} elem a toronyban)',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF7F1D1D).withAlpha(140),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.redAccent, width: 1.4),
                  ),
                  child: const Text(
                    '🔥 AZONNALI HANS-PROTOKOLL A TELJES TORONYRA!\n\n'
                    '• Az összes fiók, aljdeszka, etető, pollengyűjtő és tető hatósági zárlat és megsemmisítés alá kerül.\n'
                    '• Semmilyen keret, fiók vagy méz nem kerülhet át máshova!\n'
                    '• Az automatikus szirupetetés és virágporgyűjtés azonnal leáll.',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Biztosan aktiválod a Hans-protokollt a teljes toronyra?',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 54,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF059669),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            elevation: 3,
                          ),
                          onPressed: () => Navigator.pop(dialogCtx),
                          icon: const Icon(Icons.close, size: 22),
                          label: const FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'MÉGSE',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SizedBox(
                        height: 54,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFDC2626),
                            foregroundColor: Colors.white,
                            side: const BorderSide(
                              color: Colors.amberAccent,
                              width: 1.5,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            elevation: 4,
                          ),
                          onPressed: () {
                            // Quarantine the entire hive tower, update caller state, and pop both dialogs.
                            repository.activateHansProtocol(hive);
                            final messenger = ScaffoldMessenger.maybeOf(context);
                            onConfirmed?.call();
                            Navigator.pop(dialogCtx);
                            Navigator.pop(context);
                            messenger?.showSnackBar(
                              SnackBar(
                                content: Text(
                                  '🔥 HANS-PROTOKOLL AKTIVÁLVA: ${hive.name} teljes tornya zárlat alá került!',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                backgroundColor: Colors.red.shade800,
                                duration: const Duration(seconds: 4),
                              ),
                            );
                          },
                          icon: const Icon(
                            Icons.local_fire_department,
                            size: 22,
                          ),
                          label: const FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'IGEN, HANS!',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Builds a compact three-state (`+`, `0`, `-`) trait selector row used for
  /// colony evaluation metrics (e.g., gentleness, brood pattern, swarming tendency).
  Widget _buildTraitRow(
    String title,
    String currentValue,
    Function(String) onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(color: Colors.white70, fontSize: 11.5),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: ['+', '0', '-'].map((val) {
              final bool isSel = currentValue == val;
              Color activeColor;
              if (val == '+') {
                activeColor = Colors.greenAccent;
              } else if (val == '0') {
                activeColor = Colors.amberAccent;
              } else {
                activeColor = Colors.redAccent;
              }
              return GestureDetector(
                onTap: () => onChanged(val),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isSel ? activeColor.withAlpha(60) : Colors.black26,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: isSel ? activeColor : Colors.white12,
                      width: isSel ? 1.5 : 1,
                    ),
                  ),
                  child: Text(
                    val,
                    style: TextStyle(
                      color: isSel ? activeColor : Colors.white54,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

}
