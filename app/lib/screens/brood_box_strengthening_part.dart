/// Colony strengthening screen part for `brood_box_control_screen.dart`.
/// Allows beekeepers to reinforce a weak target hive with capped brood frames,
/// nurse bees, or both, and optionally select and validate a donor colony.
part of 'brood_box_control_screen.dart';

/// Full-screen workflow for strengthening a target colony with brood frames
/// and/or nurse bees, optionally tracking a donor hive.
class _ColonyStrengtheningScreen extends StatefulWidget {
  final HiveData hive;
  final HiveRepository repository;

  const _ColonyStrengtheningScreen({
    required this.hive,
    required this.repository,
  });

  @override
  State<_ColonyStrengtheningScreen> createState() =>
      _ColonyStrengtheningScreenState();
}

/// Manages strengthening mode selection, frame counts, donor selection, and persistence.
class _ColonyStrengtheningScreenState
    extends State<_ColonyStrengtheningScreen> {
  // 'brood' = Brood frames only, 'nurse' = Nurse bees only, 'both' = Brood frames + Nurse bees
  String _mode = 'brood';
  int _broodFrameCount = 1;
  int? _nurseBeeFrameCount;
  bool _nurseFramesManuallyEdited = false;
  int get _nurseFrames => _nurseBeeFrameCount ?? 1;
  set _nurseFrames(int val) => _nurseBeeFrameCount = val;
  HiveData? _selectedDonorHive;

  bool get _usesBroodFrames => _mode == 'brood' || _mode == 'both';
  bool get _usesNurseBees => _mode == 'nurse' || _mode == 'both';

  /// Switches the strengthening mode and syncs default nurse frame count when choosing 'both'.
  void _selectMode(String id) {
    setState(() {
      _mode = id;
      if (id == 'both') {
        _nurseFramesManuallyEdited = false;
        _nurseFrames = _broodFrameCount;
      }
    });
  }

  /// Updates the brood frame count and mirrors it to nurse frames unless manually overridden.
  void _setBroodFrameCount(int next) {
    setState(() {
      _broodFrameCount = next;
      if (_mode == 'both' && !_nurseFramesManuallyEdited) {
        _nurseFrames = next;
      }
    });
  }

  /// Adjusts the nurse bee frame count within [1, 8] and tracks manual divergence in 'both' mode.
  void _adjustNurseFrames(int delta) {
    final int next = (_nurseFrames + delta).clamp(1, 8);
    setState(() {
      _nurseFrames = next;
      if (_mode == 'both') {
        _nurseFramesManuallyEdited = next != _broodFrameCount;
      }
    });
  }

  /// Validates donor colony health (warning if weak/poor-performing) and commits strengthening.
  void _commitStrengthening() {
    // Inner helper that persists the strengthening action and displays post-save status feedback.
    void executeSave() {
      final bool applied = widget.repository.strengthenColony(
        targetHive: widget.hive,
        withBroodFrames: _usesBroodFrames,
        broodFrameCount: _broodFrameCount,
        withNurseBees: _usesNurseBees,
        nurseBeeFrameCount: _nurseFrames,
        donorHive: _selectedDonorHive,
      );

      final messenger = ScaffoldMessenger.maybeOf(context);
      if (!applied) {
        messenger?.showSnackBar(
          SnackBar(
            content: const Text(
              'A felerősítés nem hajtható végre: zárlat alatt álló (Hans-protokoll) család!',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Colors.red.shade800,
          ),
        );
        return;
      }

      // Resolve updated hive state to report whether the colony returned to green status.
      final HiveData liveHive = widget.repository.hives.firstWhere(
        (h) => h.id == widget.hive.id,
        orElse: () => widget.hive,
      );
      final List<String> parts = [];
      if (_usesBroodFrames) parts.add('$_broodFrameCount db fias keret');
      if (_usesNurseBees) parts.add('$_nurseFrames keretnyi dajkaméh');
      final String summary = parts.join(' + ');
      final String donorInfo = _selectedDonorHive != null
          ? ' (Donor: ${_selectedDonorHive!.name})'
          : '';
      final String postStatus = liveHive.worstStatus;
      final bool isNowGreen = postStatus == 'green';
      final String remainingNote = isNowGreen
          ? ' • Állapot: Normál (Zöld)!'
          : ' • További teendő maradt: ${liveHive.specificHealthDescription}';

      Navigator.pop(context);
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'Népesség felerősítés rögzítve: $summary$donorInfo$remainingNote',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: isNowGreen
              ? Colors.green.shade700
              : Colors.orange.shade800,
          duration: Duration(seconds: isNowGreen ? 4 : 6),
        ),
      );
    }

    // Warn the user before taking frames or bees from a weak or poorly performing donor hive.
    if (_selectedDonorHive != null &&
        (_selectedDonorHive!.isWeakOrSick ||
            _selectedDonorHive!.isPoorPerformer)) {
      final String actionDesc = _mode == 'both'
          ? '$_broodFrameCount db fias keret + $_nurseFrames keretnyi dajkaméh elvétele'
          : (_mode == 'brood'
                ? '$_broodFrameCount db fias keret elvétele'
                : '$_nurseFrames keretnyi dajkaméh lerázása');
      showWeakColonyWarningDialog(
        context: context,
        hive: _selectedDonorHive!,
        actionTitle: actionDesc,
        onConfirm: executeSave,
      );
      return;
    }

    executeSave();
  }

  @override
  Widget build(BuildContext context) {
    // Exclude the target hive itself and any quarantined hives from donor selection.
    final List<HiveData> eligibleDonors = widget.repository.hives
        .where((h) => h.id != widget.hive.id && !h.isQuarantined)
        .toList();

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.lightGreenAccent,
        title: Text(
          'Felerősítés – ${widget.hive.name}',
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Step 1: Strengthening method selection buttons.
              const Text(
                '1. Mivel erősíted a családot?',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              _buildModeButton(
                id: 'brood',
                label: 'Fias kerettel',
                icon: Icons.grid_view_rounded,
                color: Colors.amberAccent,
              ),
              const SizedBox(height: 10),
              _buildModeButton(
                id: 'nurse',
                label: 'Dajkaméhekkel',
                icon: Icons.groups_rounded,
                color: Colors.lightGreenAccent,
              ),
              const SizedBox(height: 10),
              _buildModeButton(
                id: 'both',
                label: 'Fias kerettel + Dajkaméhekkel',
                icon: Icons.auto_awesome_motion,
                color: Colors.tealAccent,
              ),

              // Capped brood frame stepper (1–6 frames) when brood frames are used.
              if (_usesBroodFrames) ...[
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.amberAccent.withAlpha(110),
                      width: 1.5,
                    ),
                  ),
                  child: Column(
                    children: [
                      const Text(
                        'Beadott fedett fias keretek száma:',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 60,
                            height: 56,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F172A),
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                  width: 2,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _broodFrameCount > 1
                                  ? () =>
                                        _setBroodFrameCount(_broodFrameCount - 1)
                                  : null,
                              child: const Icon(Icons.remove, size: 28),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              '$_broodFrameCount keret',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 60,
                            height: 56,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F172A),
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                  width: 2,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _broodFrameCount < 6
                                  ? () =>
                                        _setBroodFrameCount(_broodFrameCount + 1)
                                  : null,
                              child: const Icon(Icons.add, size: 28),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],

              // Nurse bee frame stepper (1–8 frames) when nurse bees are used.
              if (_usesNurseBees) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.lightGreenAccent.withAlpha(130),
                      width: 1.5,
                    ),
                  ),
                  child: Column(
                    children: [
                      Text(
                        _mode == 'both'
                            ? 'Berázott / rajta ülő dajkaméhek mennyisége:'
                            : 'Kaptárba rázott dajkaméhek mennyisége:',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (_mode == 'both') ...[
                        const SizedBox(height: 4),
                        Text(
                          _nurseFrames == _broodFrameCount
                              ? 'Alapértelmezett: a beadott fias keretekkel megegyező'
                              : (_nurseFrames > _broodFrameCount
                                    ? 'A $_broodFrameCount fias kereten túl +${_nurseFrames - _broodFrameCount} keretnyi plusz dajkaméh'
                                    : 'Kevesebb dajkaméh, mint a beadott $_broodFrameCount fias keret'),
                          style: TextStyle(
                            color: _nurseFrames == _broodFrameCount
                                ? Colors.tealAccent.withAlpha(200)
                                : Colors.amberAccent,
                            fontSize: 11.5,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 60,
                            height: 56,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F172A),
                                foregroundColor: Colors.lightGreenAccent,
                                side: const BorderSide(
                                  color: Colors.lightGreenAccent,
                                  width: 2,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _nurseFrames > 1
                                  ? () => _adjustNurseFrames(-1)
                                  : null,
                              child: const Icon(Icons.remove, size: 28),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            child: Text(
                              '$_nurseFrames keretnyi',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 60,
                            height: 56,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F172A),
                                foregroundColor: Colors.lightGreenAccent,
                                side: const BorderSide(
                                  color: Colors.lightGreenAccent,
                                  width: 2,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _nurseFrames < 8
                                  ? () => _adjustNurseFrames(1)
                                  : null,
                              child: const Icon(Icons.add, size: 28),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],

              // Step 2: Optional donor hive picker card.
              const SizedBox(height: 20),
              Text(
                '2. Donor család (opcionális • ${eligibleDonors.length} választható):',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _openDonorPickerSheet(eligibleDonors),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _selectedDonorHive == null
                          ? Colors.white24
                          : Colors.amberAccent,
                      width: _selectedDonorHive == null ? 1.2 : 1.8,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _selectedDonorHive == null
                            ? Icons.search_rounded
                            : Icons.hive_outlined,
                        color: _selectedDonorHive == null
                            ? Colors.white60
                            : Colors.amberAccent,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _selectedDonorHive == null
                                  ? 'Nincs kiválasztva — koppints a kereséshez'
                                  : _selectedDonorHive!.name,
                              style: TextStyle(
                                color: _selectedDonorHive == null
                                    ? Colors.white70
                                    : Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (_selectedDonorHive != null)
                              Text(
                                '${getHiveFamilyFunctionLabel(_selectedDonorHive!.familyFunction)} • ${_selectedDonorHive!.weight.toStringAsFixed(1)} kg',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11.5,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_selectedDonorHive != null)
                        IconButton(
                          tooltip: 'Törlés',
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white60,
                            size: 20,
                          ),
                          onPressed: () =>
                              setState(() => _selectedDonorHive = null),
                        )
                      else
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: Colors.white54,
                        ),
                    ],
                  ),
                ),
              ),

              // Primary confirmation CTA to record the strengthening operation.
              const SizedBox(height: 28),
              SizedBox(
                height: 62,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF16A34A),
                    foregroundColor: Colors.white,
                    side: const BorderSide(
                      color: Colors.lightGreenAccent,
                      width: 2,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    elevation: 5,
                  ),
                  onPressed: _commitStrengthening,
                  icon: const Icon(Icons.check_circle, size: 28),
                  label: const Text(
                    'FELERŐSÍTÉS RÖGZÍTÉSE',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Builds a glove-friendly toggle button for selecting the strengthening mode.
  Widget _buildModeButton({
    required String id,
    required String label,
    required IconData icon,
    required Color color,
  }) {
    final bool isSelected = _mode == id;
    return SizedBox(
      height: 60,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: isSelected ? color : const Color(0xFF1E293B),
          foregroundColor: isSelected ? Colors.black : Colors.white,
          side: BorderSide(
            color: isSelected ? Colors.white : color.withAlpha(150),
            width: isSelected ? 2.5 : 1.8,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          elevation: isSelected ? 4 : 1,
        ),
        onPressed: () => _selectMode(id),
        icon: Icon(
          isSelected ? Icons.check_circle : icon,
          size: 26,
          color: isSelected ? Colors.black : color,
        ),
        label: Text(
          label,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w900,
            color: isSelected ? Colors.black : Colors.white,
          ),
        ),
      ),
    );
  }

  /// Opens a searchable, filterable modal bottom sheet to pick an optional donor hive.
  Future<void> _openDonorPickerSheet(List<HiveData> eligibleDonors) async {
    final searchCtrl = TextEditingController();
    String filter = 'recommended'; // recommended | all | donor | honey | reserve

    // Rank candidates: designated donors and top performers first; weak/relapsed hives last.
    int donorRank(HiveData d) {
      final cat = normalizeHiveFamilyFunctionCategory(d.familyFunction);
      if (d.isRelapsedAfterStrengthening) return 5;
      if (d.isWeakOrSick || d.isPoorPerformer) return 4;
      if (cat == 'donor') return 0;
      if (d.isTopPerformer) return 1;
      if (cat == 'honey') return 2;
      return 3;
    }

    final sorted = List<HiveData>.from(eligibleDonors)
      ..sort((a, b) {
        final r = donorRank(a).compareTo(donorRank(b));
        if (r != 0) return r;
        final w = b.weight.compareTo(a.weight);
        if (w != 0) return w;
        return a.name.compareTo(b.name);
      });

    final picked = await showModalBottomSheet<HiveData?>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          // Apply active category filter and text query across name, ID, and role label.
          final q = searchCtrl.text.trim().toLowerCase();
          final filtered = sorted.where((d) {
            final cat = normalizeHiveFamilyFunctionCategory(d.familyFunction);
            final bool matchFilter = switch (filter) {
              'recommended' =>
                !d.isRelapsedAfterStrengthening &&
                    !d.isWeakOrSick &&
                    !d.isPoorPerformer,
              'donor' => cat == 'donor',
              'honey' => cat == 'honey',
              'reserve' => cat == 'reserve',
              _ => true,
            };
            if (!matchFilter) return false;
            if (q.isEmpty) return true;
            return d.name.toLowerCase().contains(q) ||
                d.id.toLowerCase().contains(q) ||
                getHiveFamilyFunctionLabel(
                  d.familyFunction,
                ).toLowerCase().contains(q);
          }).toList();

          // Builds a filter chip for donor categories.
          Widget fChip(String id, String label) {
            final bool sel = filter == id;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                selected: sel,
                onSelected: (_) => setSheetState(() => filter = id),
                label: Text(label),
                selectedColor: Colors.amberAccent,
                backgroundColor: const Color(0xFF1E293B),
                labelStyle: TextStyle(
                  color: sel ? Colors.black : Colors.white70,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            );
          }

          return SizedBox(
            height: MediaQuery.of(sheetCtx).size.height * 0.78,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                12,
                14,
                MediaQuery.of(sheetCtx).viewInsets.bottom + 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Donor család kiválasztása',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(sheetCtx, null),
                        child: const Text('Nincs donor'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: searchCtrl,
                    onChanged: (_) => setSheetState(() {}),
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: 'Keresés név, funkció vagy ID alapján...',
                      hintStyle: const TextStyle(color: Colors.white38),
                      prefixIcon: const Icon(
                        Icons.search,
                        color: Colors.white54,
                      ),
                      suffixIcon: searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(
                                Icons.clear,
                                color: Colors.white54,
                              ),
                              onPressed: () {
                                searchCtrl.clear();
                                setSheetState(() {});
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: const Color(0xFF1E293B),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  // Filter chips and scrollable donor list.
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        fChip('recommended', 'Ajánlott'),
                        fChip('all', 'Mind (${sorted.length})'),
                        fChip('donor', 'Donor'),
                        fChip('honey', 'Méz'),
                        fChip('reserve', 'Tartalék'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(
                            child: Text(
                              'Nincs találat a szűrésre.',
                              style: TextStyle(color: Colors.white54),
                            ),
                          )
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, idx) {
                              final d = filtered[idx];
                              final bool sel = _selectedDonorHive == d;
                              final bool weak =
                                  d.isWeakOrSick || d.isPoorPerformer;
                              final Color accent = d.isRelapsedAfterStrengthening
                                  ? Colors.redAccent
                                  : (weak
                                        ? Colors.orangeAccent
                                        : (d.isTopPerformer
                                              ? Colors.amberAccent
                                              : Colors.lightGreenAccent));
                              return Card(
                                color: sel
                                    ? Colors.amberAccent.withAlpha(45)
                                    : const Color(0xFF1E293B),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  side: BorderSide(
                                    color: sel
                                        ? Colors.amberAccent
                                        : accent.withAlpha(90),
                                  ),
                                ),
                                child: ListTile(
                                  dense: true,
                                  onTap: () => Navigator.pop(sheetCtx, d),
                                  leading: Icon(
                                    d.isRelapsedAfterStrengthening
                                        ? Icons.error_outline
                                        : (weak
                                              ? Icons.warning_amber_rounded
                                              : (d.isTopPerformer
                                                    ? Icons.star
                                                    : Icons.hive_outlined)),
                                    color: accent,
                                  ),
                                  title: Text(
                                    d.name,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '${getHiveFamilyFunctionLabel(d.familyFunction)} • ${d.weight.toStringAsFixed(1)} kg',
                                    style: const TextStyle(
                                      color: Colors.white60,
                                      fontSize: 12,
                                    ),
                                  ),
                                  trailing: sel
                                      ? const Icon(
                                          Icons.check_circle,
                                          color: Colors.amberAccent,
                                        )
                                      : null,
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    // Delay disposal until the modal bottom sheet closing animation completes.
    Future<void>.delayed(const Duration(milliseconds: 350), searchCtrl.dispose);
    if (mounted) {
      setState(() => _selectedDonorHive = picked);
    }
  }
}

// ============================================================================
// FULL-SCREEN COLONY FUNCTION & MASTER PLAN VIEW (Glove-friendly grids)
// ============================================================================
