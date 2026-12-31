// Top-down box inspection and live NFC SLIX frame sweep screen.
//
// In normal mode, renders a traffic-light color-coded top-down frame rack
// (based on comb age for brood frames and dwell days for varroa traps) plus
// an ordered list of frames with reordering and quick-edit actions.
// In live SLIX sweep mode, listens to continuous NFC tag reads (plus manual/HID
// and test simulation inputs), turning each scanned slot green immediately
// until the user confirms or cancels.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/nfc_frame_service.dart';
import 'brood_box_control_screen.dart';

/// Interactive top-down view for a specific [box] inside a [hive].
class BoxTopViewScreen extends StatefulWidget {
  final HiveData hive;
  final BoxElement box;
  final HiveRepository repository;

  const BoxTopViewScreen({
    super.key,
    required this.hive,
    required this.box,
    required this.repository,
  });

  @override
  State<BoxTopViewScreen> createState() => _BoxTopViewScreenState();
}

/// Manages selected frame state, live NFC batch sweep session, and frame ordering/edits.
class _BoxTopViewScreenState extends State<BoxTopViewScreen> {
  final NfcFrameService _nfcService = NfcFrameService.instance;
  final TextEditingController _hidCtrl = TextEditingController();
  StreamSubscription<NfcTagReadEvent>? _tagSub;

  String? _selectedUid;

  // Live sweep SLIX session state (rendered directly on the top-down rack).
  bool _isLiveSweepActive = false;
  bool _nfcAvailable = false;
  bool _replaceExistingOnSave = true;
  final List<String> _sweepUids = <String>[];
  final Set<String> _sweepFreshUids = <String>{};
  String? _lastScannedUid;
  String _sweepStatus = '';
  bool _sweepStatusIsWarning = false;

  static const Color _greenColor = Color(0xFF22C55E);
  static const Color _yellowColor = Color(0xFFEAB308);
  static const Color _redColor = Color(0xFFEF4444);

  /// Maps a frame's traffic-light status level to its display color.
  Color _trafficLightColor(BeeFrame frame) {
    switch (widget.repository.getFrameTrafficLightLevel(frame)) {
      case 'red':
        return _redColor;
      case 'yellow':
        return _yellowColor;
      case 'green':
        return _greenColor;
      case 'neutral':
      default:
        return frame.functionType == 'anyanevelo'
            ? Colors.purpleAccent
            : Colors.lightBlueAccent;
    }
  }

  /// Formats a nullable [DateTime] into `YYYY.MM.DD.` local date notation.
  String _formatDate(DateTime? dt) {
    if (dt == null) return '—';
    final d = dt.toLocal();
    return '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}.';
  }

  /// Returns the localized Hungarian display label for a resolved box role.
  String _resolvedRoleLabel(String role) {
    switch (role) {
      case 'honey':
        return 'Méztér';
      case 'demaree':
        return 'Fészek (Demaree)';
      case 'brood_box':
      default:
        return 'Fészekfiók';
    }
  }

  /// Resolves the live functional role (`honey`, `demaree`, `brood_box`) of [widget.box].
  String _currentResolvedRole() {
    final HiveData liveHive =
        widget.repository.getHiveById(widget.hive.id) ?? widget.hive;
    return liveHive.resolveBoxRole(widget.box);
  }

  /// Evaluates placement compatibility and warnings for [uid] in the current box.
  FramePlacementCheck _evaluateForCurrentBox(String uid) {
    final BeeFrame? known = widget.repository.getFrameByUid(uid);
    return BeeFrame.evaluatePlacement(
      nfcUid: uid,
      existingFrame: known,
      targetBoxType: _currentResolvedRole(),
      targetBoxSize: widget.box.size,
    );
  }

  /// Enters live NFC sweep mode, preloads existing box frame UIDs, and starts the batch NFC session.
  Future<void> _startLiveSweep() async {
    if (_isLiveSweepActive) return;

    final existing = widget.repository.getFramesForBox(
      hiveId: widget.hive.id,
      boxCode: widget.box.code,
    );

    _sweepUids
      ..clear()
      ..addAll(existing.map((f) => f.nfcUid.toUpperCase()));
    _sweepFreshUids.clear();
    _lastScannedUid = null;
    _replaceExistingOnSave = true;
    _sweepStatusIsWarning = false;
    _sweepStatus = 'SLIX olvasó indítása...';

    setState(() => _isLiveSweepActive = true);

    await _tagSub?.cancel();
    _tagSub = _nfcService.tagStream.listen(_onLiveTagRead);
    final bool nativeOk = await _nfcService.startBatchSession();
    if (!mounted) return;
    setState(() {
      _nfcAvailable = nativeOk;
      _sweepStatus = nativeOk
          ? 'Húzd végig a telefont a kereteken – minden sikeres olvasás zöldre vált! (OK / Mégse gombig)'
          : 'Natív NFC nem elérhető – teszteld a +1/+10 gombbal vagy HID olvasóval.';
    });
  }

  /// Cancels the active NFC sweep session and clears transient sweep state.
  Future<void> _cancelLiveSweep() async {
    await _tagSub?.cancel();
    _tagSub = null;
    await _nfcService.stopBatchSession();
    if (!mounted) return;
    setState(() {
      _isLiveSweepActive = false;
      _sweepUids.clear();
      _sweepFreshUids.clear();
      _lastScannedUid = null;
      _sweepStatus = '';
      _sweepStatusIsWarning = false;
    });
  }

  /// Records a scanned SLIX [uid] into the sweep buffer, evaluates placement rules,
  /// and triggers haptic + status feedback.
  void _recordSweepUid(String uid) {
    int slotIdx = _sweepUids.indexOf(uid);
    if (slotIdx < 0) {
      _sweepUids.add(uid);
      slotIdx = _sweepUids.length - 1;
    }
    _sweepFreshUids.add(uid);
    _lastScannedUid = uid;

    final FramePlacementCheck check = _evaluateForCurrentBox(uid);
    final int slotNum = slotIdx + 1;

    if (check.hasWarning) {
      HapticFeedback.heavyImpact();
      _sweepStatusIsWarning = true;
      _sweepStatus = '⚠️ #$slotNum ${check.frameLabel}: ${check.warningMessage}';
    } else if (check.willConvertHoneyToBrood) {
      HapticFeedback.lightImpact();
      _sweepStatusIsWarning = false;
      _sweepStatus =
          '✓ #$slotNum ${check.frameLabel}: méztéri keret → fészekkeret lesz';
    } else {
      HapticFeedback.lightImpact();
      _sweepStatusIsWarning = false;
      _sweepStatus =
          '✓ #$slotNum beolvasva: ${check.frameLabel} (${_sweepFreshUids.length}/${_sweepUids.length} zöld)';
    }
  }

  /// Handles incoming native NFC tag read events while live sweep mode is active.
  void _onLiveTagRead(NfcTagReadEvent event) {
    if (!mounted || !_isLiveSweepActive) return;
    setState(() {
      _recordSweepUid(event.uid);
    });
  }

  /// Parses whitespace/comma/semicolon-separated UIDs from the HID/manual text field into the sweep.
  void _addManualOrHidToSweep() {
    final String raw = _hidCtrl.text.trim();
    if (raw.isEmpty) return;
    final tokens = raw
        .split(RegExp(r'[\s,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty);
    setState(() {
      for (final token in tokens) {
        final String uid = NfcFrameService.normalizeSlixUid(token);
        if (uid.isNotEmpty) {
          _recordSweepUid(uid);
        }
      }
      _hidCtrl.clear();
    });
  }

  /// Simulates [count] sequential NFC reads for testing when native NFC is unavailable.
  void _simulateSweepReads(int count) {
    setState(() {
      int left = count;
      for (final existingUid in List<String>.from(_sweepUids)) {
        if (left <= 0) break;
        if (!_sweepFreshUids.contains(existingUid)) {
          _recordSweepUid(existingUid);
          left--;
        }
      }
      if (left <= 0) return;

      final freeExisting = widget.repository.frames
          .where(
            (f) =>
                f.status != 'selejtezve' &&
                f.currentHiveId == null &&
                !_sweepUids.contains(f.nfcUid),
          )
          .map((f) => f.nfcUid)
          .take(left)
          .toList();
      for (final u in freeExisting) {
        _recordSweepUid(u);
      }
      final int remaining = left - freeExisting.length;
      for (int i = 0; i < remaining; i++) {
        _recordSweepUid(_nfcService.generateSimulatedSlixUid());
      }
    });
  }

  /// Confirms and persists the swept frame order to [HiveRepository], prompting the user
  /// if any placement or size warnings were detected.
  Future<void> _confirmLiveSweep() async {
    final String resolvedRole = _currentResolvedRole();
    final List<String> finalUids = List<String>.from(_sweepUids);

    final List<FramePlacementCheck> warned = finalUids
        .map(_evaluateForCurrentBox)
        .where((c) => c.hasWarning)
        .toList();

    List<String> uidsToSave = finalUids;

    if (warned.isNotEmpty) {
      HapticFeedback.heavyImpact();
      final String? action = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF141428),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.redAccent, width: 1.8),
          ),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orangeAccent),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Figyelmeztetés: Nem odaillő keret!',
                  style: TextStyle(
                    color: Colors.orangeAccent,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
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
                Text(
                  '${warned.length} db keretnél szabály- vagy méretfigyelmeztetés van:',
                  style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                ),
                const SizedBox(height: 10),
                ...warned.map(
                  (c) => Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.red.withAlpha(35),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: Colors.redAccent.withAlpha(140),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.frameLabel,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          c.warningMessage ?? '',
                          style: const TextStyle(
                            color: Colors.orangeAccent,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'back'),
              child: const Text(
                'Vissza',
                style: TextStyle(color: Colors.white60),
              ),
            ),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.tealAccent,
                side: const BorderSide(color: Colors.tealAccent),
              ),
              onPressed: () => Navigator.pop(ctx, 'skip_warned'),
              child: const Text(
                'Hibásak kihagyása',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orangeAccent,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.pop(ctx, 'force_save'),
              child: const Text(
                'Mégis rögzítem',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ),
          ],
        ),
      );

      if (!mounted || action == null || action == 'back') return;
      if (action == 'skip_warned') {
        final Set<String> skipSet = warned.map((w) => w.nfcUid).toSet();
        uidsToSave = finalUids.where((u) => !skipSet.contains(u)).toList();
      }
    }

    await _tagSub?.cancel();
    _tagSub = null;
    await _nfcService.stopBatchSession();

    int convertedToBrood = 0;
    final int count = widget.repository.assignFramesToBoxBatch(
      hiveId: widget.hive.id,
      hiveName: widget.hive.name,
      boxCode: widget.box.code,
      boxName: _resolvedRoleLabel(resolvedRole),
      boxType: resolvedRole,
      boxSize: widget.box.size,
      nfcUids: uidsToSave,
      replaceExistingInBox: _replaceExistingOnSave,
      onConvertedToBrood: (c) => convertedToBrood = c,
    );

    if (!mounted) return;
    setState(() {
      _isLiveSweepActive = false;
      _sweepUids.clear();
      _sweepFreshUids.clear();
      _lastScannedUid = null;
      _sweepStatus = '';
      _sweepStatusIsWarning = false;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          convertedToBrood > 0
              ? '$count db keret rögzítve ($convertedToBrood db méztéri keret fészekkeretté minősítve).'
              : '$count db SLIX keret rögzítve sorrendben.',
        ),
        backgroundColor: Colors.teal.shade700,
      ),
    );
  }

  /// Moves a saved frame up or down by [delta] positions and persists the updated slot order.
  void _reorderFrame(List<BeeFrame> frames, int index, int delta) {
    final int target = index + delta;
    if (target < 0 || target >= frames.length) return;
    final List<String> uids = frames.map((f) => f.nfcUid).toList();
    final String moved = uids.removeAt(index);
    uids.insert(target, moved);
    widget.repository.reorderFramesInBox(
      hiveId: widget.hive.id,
      boxCode: widget.box.code,
      orderedUids: uids,
    );
  }

  /// Moves a frame UID within the active sweep list by [delta] positions.
  void _reorderSweepUid(int index, int delta) {
    final int target = index + delta;
    if (target < 0 || target >= _sweepUids.length) return;
    setState(() {
      final String moved = _sweepUids.removeAt(index);
      _sweepUids.insert(target, moved);
    });
  }

  /// Opens a quick-edit dialog allowing the user to change a frame's function type
  /// or remove it from the box, with warnings for incompatible honey-super placements.
  Future<void> _showFrameQuickEditDialog(
    BeeFrame frame,
    String resolvedRole,
  ) async {
    String selectedFn = frame.functionType;
    final bool boxIsHoney = resolvedRole == 'honey';

    final String? action = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final bool showHoneyWarn =
                boxIsHoney &&
                (selectedFn == 'feszek' || selectedFn == 'atkacsapda');
            final bool showBroodConvertInfo =
                !boxIsHoney && selectedFn == 'mezter';

            return AlertDialog(
              backgroundColor: const Color(0xFF141428),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: showHoneyWarn
                      ? Colors.redAccent
                      : _trafficLightColor(frame),
                  width: 1.5,
                ),
              ),
              title: Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: _trafficLightColor(frame),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${frame.code} (${frame.slotIndex ?? "-"}. hely)',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'SLIX: ${frame.nfcUid} • ${BeeFrame.sizeLabel(frame.frameSize)}',
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    widget.repository.getFrameTrafficLightSummary(frame),
                    style: TextStyle(
                      color: _trafficLightColor(frame),
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: selectedFn,
                    dropdownColor: const Color(0xFF0F172A),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Keret funkciója',
                      labelStyle: const TextStyle(color: Colors.amber),
                      filled: true,
                      fillColor: const Color(0xFF0F172A),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    items: BeeFrame.functionOptions
                        .map(
                          (o) => DropdownMenuItem(
                            value: o['code']!,
                            child: Text(o['label']!),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedFn = v);
                    },
                  ),
                  if (showHoneyWarn) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.red.withAlpha(40),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.redAccent),
                      ),
                      child: const Text(
                        '⚠️ Figyelmeztetés: fészekkeret vagy atkacsapda méztérben nem javasolt!',
                        style: TextStyle(
                          color: Colors.orangeAccent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                  if (showBroodConvertInfo) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.amber.withAlpha(30),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.amberAccent),
                      ),
                      child: const Text(
                        'Fészekfiókban lévő méztéri keret mentéskor automatikusan Fészek funkcióra vált.',
                        style: TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'remove'),
                  child: const Text(
                    'Kivétel fiókból',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text(
                    'Mégse',
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () => Navigator.pop(ctx, 'save'),
                  child: const Text(
                    'Mentés',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            );
          },
        );
      },
    );

    if (!mounted || action == null) return;

    if (action == 'remove') {
      widget.repository.removeFrameFromBox(frame.nfcUid);
      setState(() {
        if (_selectedUid == frame.nfcUid) _selectedUid = null;
      });
      return;
    }

    if (action == 'save') {
      final String finalFn = (!boxIsHoney && selectedFn == 'mezter')
          ? 'feszek'
          : selectedFn;
      frame.functionType = finalFn;
      widget.repository.upsertFrame(
        frame,
        logDescription:
            '${widget.hive.name} – ${frame.code} funkciója módosítva: ${BeeFrame.functionLabel(finalFn)}.',
      );
      setState(() {});
    }
  }

  /// Builds the top-down schematic rack visualization showing all frame slots
  /// in either live-sweep highlight mode or traffic-light inspection mode.
  Widget _buildTopDownRack(List<BeeFrame> savedFrames, String resolvedRole) {
    final int activeCount = _isLiveSweepActive
        ? _sweepUids.length
        : savedFrames.length;
    final int slotCount = activeCount > 10 ? activeCount : 10;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF141428),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _isLiveSweepActive
              ? Colors.greenAccent
              : (resolvedRole == 'honey'
                    ? Colors.amberAccent.withAlpha(140)
                    : Colors.tealAccent.withAlpha(140)),
          width: _isLiveSweepActive ? 2.2 : 1.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                _isLiveSweepActive
                    ? Icons.sensors
                    : Icons.view_column_rounded,
                color: _isLiveSweepActive
                    ? Colors.greenAccent
                    : (resolvedRole == 'honey'
                          ? Colors.amberAccent
                          : Colors.tealAccent),
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _isLiveSweepActive
                      ? 'Élő SLIX végighúzás (${_sweepFreshUids.length} / $activeCount zöld)'
                      : 'Fiók felsőnézet ($activeCount / $slotCount hely)',
                  style: TextStyle(
                    color: _isLiveSweepActive
                        ? Colors.greenAccent
                        : Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                BeeFrame.sizeLabel(
                  BeeFrame.normalizeSizeCode(widget.box.size),
                ),
                style: const TextStyle(
                  color: Colors.white60,
                  fontSize: 11.5,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Top-down box frame container bounded by wooden hive wall styling.
          Container(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.brown.shade400, width: 3),
            ),
            child: Column(
              children: [
                const Text(
                  'HÁTSÓ FAL',
                  style: TextStyle(
                    color: Colors.white38,
                    fontSize: 9.5,
                    letterSpacing: 1.4,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 136,
                  child: Row(
                    children: List.generate(slotCount, (i) {
                      if (_isLiveSweepActive) {
                        final String? uid = i < _sweepUids.length
                            ? _sweepUids[i]
                            : null;
                        final bool isFreshGreen =
                            uid != null && _sweepFreshUids.contains(uid);
                        final bool isLatest =
                            uid != null && _lastScannedUid == uid;
                        final BeeFrame? known = uid != null
                            ? widget.repository.getFrameByUid(uid)
                            : null;
                        final FramePlacementCheck? check = uid != null
                            ? _evaluateForCurrentBox(uid)
                            : null;
                        final bool hasWarn = check?.hasWarning == true;

                        final Color fillColor = isFreshGreen
                            ? (isLatest
                                  ? _greenColor.withAlpha(235)
                                  : _greenColor.withAlpha(165))
                            : (uid != null
                                  ? Colors.white.withAlpha(18)
                                  : Colors.white.withAlpha(7));
                        final Color borderColor = hasWarn
                            ? _redColor
                            : (isLatest
                                  ? Colors.white
                                  : (isFreshGreen
                                        ? Colors.greenAccent
                                        : (uid != null
                                              ? Colors.white30
                                              : Colors.white12)));

                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              decoration: BoxDecoration(
                                color: fillColor,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: borderColor,
                                  width: isLatest || hasWarn ? 2.2 : 1.1,
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      '${i + 1}',
                                      style: TextStyle(
                                        color: isFreshGreen
                                            ? Colors.black
                                            : Colors.white54,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ),
                                  if (uid != null)
                                    RotatedBox(
                                      quarterTurns: 3,
                                      child: Text(
                                        known != null
                                            ? BeeFrame.functionShortCode(
                                                known.functionType,
                                              )
                                            : 'ÚJ',
                                        style: TextStyle(
                                          color: isFreshGreen
                                              ? Colors.black
                                              : Colors.white60,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    )
                                  else
                                    const Text(
                                      '·',
                                      style: TextStyle(
                                        color: Colors.white24,
                                        fontSize: 14,
                                      ),
                                    ),
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: hasWarn
                                        ? const Icon(
                                            Icons.warning_amber_rounded,
                                            size: 14,
                                            color: _redColor,
                                          )
                                        : (isFreshGreen
                                              ? const Icon(
                                                  Icons.check_circle,
                                                  size: 14,
                                                  color: Colors.black,
                                                )
                                              : const SizedBox(height: 14)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }

                      // Normal mode: traffic-light color coding per frame slot.
                      final BeeFrame? f = i < savedFrames.length
                          ? savedFrames[i]
                          : null;
                      final bool isSelected =
                          f != null && _selectedUid == f.nfcUid;
                      final FramePlacementCheck? check = f != null
                          ? BeeFrame.evaluatePlacement(
                              nfcUid: f.nfcUid,
                              existingFrame: f,
                              targetBoxType: resolvedRole,
                              targetBoxSize: widget.box.size,
                            )
                          : null;
                      final bool hasPlacementWarn = check?.hasWarning == true;
                      final Color stateColor = f != null
                          ? _trafficLightColor(f)
                          : Colors.white12;

                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: f == null
                                ? null
                                : () {
                                    setState(() {
                                      _selectedUid = _selectedUid == f.nfcUid
                                          ? null
                                          : f.nfcUid;
                                    });
                                  },
                            onLongPress: f == null
                                ? null
                                : () => _showFrameQuickEditDialog(
                                      f,
                                      resolvedRole,
                                    ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              decoration: BoxDecoration(
                                color: f != null
                                    ? stateColor.withAlpha(
                                        isSelected ? 120 : 58,
                                      )
                                    : Colors.white.withAlpha(8),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: hasPlacementWarn
                                      ? _redColor
                                      : (isSelected
                                            ? Colors.white
                                            : stateColor.withAlpha(
                                                f != null ? 210 : 50,
                                              )),
                                  width: isSelected || hasPlacementWarn
                                      ? 2.2
                                      : 1.2,
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      '${i + 1}',
                                      style: TextStyle(
                                        color: f != null
                                            ? Colors.white
                                            : Colors.white30,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ),
                                  if (f != null)
                                    RotatedBox(
                                      quarterTurns: 3,
                                      child: Text(
                                        BeeFrame.functionShortCode(
                                          f.functionType,
                                        ),
                                        style: TextStyle(
                                          color: stateColor,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    )
                                  else
                                    const Text(
                                      '·',
                                      style: TextStyle(
                                        color: Colors.white24,
                                        fontSize: 14,
                                      ),
                                    ),
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: hasPlacementWarn
                                        ? const Icon(
                                            Icons.warning_amber_rounded,
                                            size: 13,
                                            color: _redColor,
                                          )
                                        : (f != null &&
                                                  widget.repository
                                                          .getFrameTrafficLightLevel(
                                                            f,
                                                          ) ==
                                                      'red'
                                              ? const Icon(
                                                  Icons.priority_high,
                                                  size: 13,
                                                  color: _redColor,
                                                )
                                              : (f != null &&
                                                        widget.repository
                                                                .getFrameTrafficLightLevel(
                                                                  f,
                                                                ) ==
                                                            'yellow'
                                                    ? const Icon(
                                                        Icons.schedule,
                                                        size: 12,
                                                        color: _yellowColor,
                                                      )
                                                    : const SizedBox(
                                                        height: 13,
                                                      ))),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: 110,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.amberAccent.withAlpha(180),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 3),
                const Text(
                  'KIJÁRÓ / ELÜLSŐ OLDAL',
                  style: TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 9.5,
                    letterSpacing: 1.3,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (_isLiveSweepActive)
            const Text(
              'Zöld keret = sikeresen beolvasva ebben a menetben • Szürke = még nem olvasott',
              style: TextStyle(color: Colors.greenAccent, fontSize: 11),
            )
          else ...[
            Wrap(
              spacing: 12,
              runSpacing: 5,
              children: [
                _LegendDot(
                  color: _greenColor,
                  label:
                      'Zöld: Rendben (Fészek <1 év / Atkacsapda 0–${widget.repository.varroaTrapYellowDays - 1}. nap ± időjárás)',
                ),
                _LegendDot(
                  color: _yellowColor,
                  label:
                      'Sárga: Figyelendő (Fészek 1–2 év / Atkacsapda ${widget.repository.varroaTrapYellowDays}–${widget.repository.varroaTrapRedDays - 1}. nap ± időjárás)',
                ),
                _LegendDot(
                  color: _redColor,
                  label:
                      'Piros: Sürgős (Fészek ≥2 év / Atkacsapda ${widget.repository.varroaTrapRedDays}+ nap ± időjárás)',
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Funkciók: F=Fészek • A=Atkacsapda • M=Méztér • LM=Lépesméz • É=Építtető • Et=Etető • An=Anyanevelő • Mű=Műlép • T=Tartalék',
              style: TextStyle(color: Colors.white54, fontSize: 10.5),
            ),
          ],
        ],
      ),
    );
  }

  /// Builds the live sweep status banner, HID/manual input, test simulators,
  /// replace-existing toggle, and Cancel/OK action bar.
  Widget _buildLiveSweepControls() {
    final int warningCount = _sweepUids
        .map(_evaluateForCurrentBox)
        .where((c) => c.hasWarning)
        .length;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF141428),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _sweepStatusIsWarning ? _redColor : Colors.greenAccent,
          width: 1.4,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                _sweepStatusIsWarning
                    ? Icons.warning_amber_rounded
                    : Icons.nfc,
                color: _sweepStatusIsWarning
                    ? Colors.orangeAccent
                    : Colors.greenAccent,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _sweepStatus,
                  style: TextStyle(
                    color: _sweepStatusIsWarning
                        ? Colors.orangeAccent
                        : Colors.white,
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
                child: TextField(
                  controller: _hidCtrl,
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: 'monospace',
                    fontSize: 12,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'HID olvasó / kézi SLIX UID',
                    labelStyle: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11.5,
                    ),
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onSubmitted: (_) => _addManualOrHidToSweep(),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                style: IconButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                ),
                onPressed: _addManualOrHidToSweep,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          if (!_nfcAvailable) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.greenAccent,
                    side: BorderSide(color: Colors.greenAccent.withAlpha(140)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => _simulateSweepReads(1),
                  icon: const Icon(Icons.nfc, size: 14),
                  label: const Text(
                    '+1 keret olvasás (teszt)',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white70,
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => _simulateSweepReads(10),
                  icon: const Icon(Icons.layers, size: 14),
                  label: const Text(
                    '+10 keret (teszt)',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              activeThumbColor: Colors.amberAccent,
              title: const Text(
                'Fiók korábbi kereteinek lecserélése mentéskor',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              value: _replaceExistingOnSave,
              onChanged: (v) => setState(() => _replaceExistingOnSave = v),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white30),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: _cancelLiveSweep,
                    child: const Text(
                      'Mégse',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: SizedBox(
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: warningCount > 0
                          ? Colors.orangeAccent
                          : _greenColor,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: _confirmLiveSweep,
                    icon: Icon(
                      warningCount > 0
                          ? Icons.warning_amber_rounded
                          : Icons.check,
                      size: 19,
                    ),
                    label: Text(
                      'OK (${_sweepUids.length} db)',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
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

  /// Cancels any active NFC subscription/session and disposes text controllers.
  @override
  void dispose() {
    _tagSub?.cancel();
    if (_isLiveSweepActive) {
      unawaited(_nfcService.stopBatchSession());
    }
    _hidCtrl.dispose();
    super.dispose();
  }

  /// Builds the top-down rack view, action controls, warning banner, and scrollable
  /// sweep or saved-frame list bound to [widget.repository].
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.repository,
      builder: (context, _) {
        final HiveData liveHive =
            widget.repository.getHiveById(widget.hive.id) ?? widget.hive;
        final String resolvedRole = liveHive.resolveBoxRole(widget.box);
        final String boxTitle = _resolvedRoleLabel(resolvedRole);
        final List<BeeFrame> frames = widget.repository.getFramesForBox(
          hiveId: liveHive.id,
          boxCode: widget.box.code,
        );

        final List<FramePlacementCheck> activeWarnings = frames
            .map(
              (f) => BeeFrame.evaluatePlacement(
                nfcUid: f.nfcUid,
                existingFrame: f,
                targetBoxType: resolvedRole,
                targetBoxSize: widget.box.size,
              ),
            )
            .where((c) => c.hasWarning)
            .toList();

        return PopScope(
          canPop: !_isLiveSweepActive,
          child: Scaffold(
            backgroundColor: const Color(0xFF0F172A),
            appBar: AppBar(
              backgroundColor: const Color(0xFF141428),
              foregroundColor: Colors.amberAccent,
              automaticallyImplyLeading: !_isLiveSweepActive,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$boxTitle – Felsőnézet',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    liveHive.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
              actions: [
                if (!_isLiveSweepActive) ...[
                  IconButton(
                    icon: const Icon(
                      Icons.fact_check_outlined,
                      color: Colors.amber,
                    ),
                    tooltip: 'Fészekkontroll & Keretelemzés',
                    onPressed: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => BroodBoxControlScreen(
                            hive: liveHive,
                            broodBox: widget.box,
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.nfc, color: Colors.greenAccent),
                    tooltip: 'SLIX keretek végighúzása (NFC)',
                    onPressed: _startLiveSweep,
                  ),
                ],
              ],
            ),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  _buildTopDownRack(frames, resolvedRole),
                  const SizedBox(height: 12),
                  if (_isLiveSweepActive)
                    _buildLiveSweepControls()
                  else
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 46,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _greenColor,
                                foregroundColor: Colors.black,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _startLiveSweep,
                              icon: const Icon(Icons.sensors, size: 19),
                              label: const Text(
                                'SLIX Végighúzás',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SizedBox(
                            height: 46,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: () async {
                                await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => BroodBoxControlScreen(
                                      hive: liveHive,
                                      broodBox: widget.box,
                                    ),
                                  ),
                                );
                                if (mounted) setState(() {});
                              },
                              icon: const Icon(
                                Icons.fact_check_outlined,
                                size: 19,
                              ),
                              label: const Text(
                                'Fészekkontroll',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (!_isLiveSweepActive && activeWarnings.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.withAlpha(40),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.redAccent, width: 1.4),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.orangeAccent,
                                size: 19,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Figyelmeztetés (${activeWarnings.length} db keret)',
                                  style: const TextStyle(
                                    color: Colors.orangeAccent,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ...activeWarnings.map(
                            (w) => Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text(
                                '• ${w.frameLabel}: ${w.warningMessage}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (_isLiveSweepActive) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Végighúzás listája (${_sweepUids.length} db):',
                          style: const TextStyle(
                            color: Colors.greenAccent,
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (_sweepUids.isNotEmpty)
                          TextButton(
                            onPressed: () => setState(() {
                              _sweepUids.clear();
                              _sweepFreshUids.clear();
                              _lastScannedUid = null;
                            }),
                            child: const Text(
                              'Ürítés',
                              style: TextStyle(
                                color: Colors.redAccent,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...List.generate(_sweepUids.length, (index) {
                      final String uid = _sweepUids[index];
                      final bool isFresh = _sweepFreshUids.contains(uid);
                      final BeeFrame? known = widget.repository.getFrameByUid(
                        uid,
                      );
                      final FramePlacementCheck check = _evaluateForCurrentBox(
                        uid,
                      );

                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: check.hasWarning
                              ? Colors.red.withAlpha(35)
                              : (isFresh
                                    ? _greenColor.withAlpha(42)
                                    : const Color(0xFF141428)),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: check.hasWarning
                                ? _redColor
                                : (isFresh
                                      ? Colors.greenAccent
                                      : Colors.white24),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 28,
                              height: 28,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: isFresh ? _greenColor : Colors.white10,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                '#${index + 1}',
                                style: TextStyle(
                                  color: isFresh
                                      ? Colors.black
                                      : Colors.white70,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 11.5,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    known != null
                                        ? '${known.code} • ${BeeFrame.functionLabel(known.functionType)}'
                                        : 'Új keret (auto-regisztráció)',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: check.hasWarning
                                          ? Colors.orangeAccent
                                          : (isFresh
                                                ? Colors.greenAccent
                                                : Colors.white70),
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  if (check.hasWarning &&
                                      check.warningMessage != null)
                                    Text(
                                      '⚠️ ${check.warningMessage!}',
                                      style: const TextStyle(
                                        color: Colors.redAccent,
                                        fontSize: 10.5,
                                      ),
                                    )
                                  else if (check.willConvertHoneyToBrood)
                                    const Text(
                                      '↪ Méztér → Fészekkeretté minősül',
                                      style: TextStyle(
                                        color: Colors.amberAccent,
                                        fontSize: 10.5,
                                      ),
                                    )
                                  else
                                    Text(
                                      isFresh ? '✓ Beolvasva • $uid' : uid,
                                      style: const TextStyle(
                                        color: Colors.white60,
                                        fontSize: 10.5,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              icon: Icon(
                                Icons.keyboard_arrow_up,
                                color: index > 0
                                    ? Colors.amberAccent
                                    : Colors.white24,
                                size: 19,
                              ),
                              onPressed: index > 0
                                  ? () => _reorderSweepUid(index, -1)
                                  : null,
                            ),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              icon: Icon(
                                Icons.keyboard_arrow_down,
                                color: index < _sweepUids.length - 1
                                    ? Colors.amberAccent
                                    : Colors.white24,
                                size: 19,
                              ),
                              onPressed: index < _sweepUids.length - 1
                                  ? () => _reorderSweepUid(index, 1)
                                  : null,
                            ),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              icon: const Icon(
                                Icons.close,
                                color: Colors.white54,
                                size: 17,
                              ),
                              onPressed: () => setState(() {
                                _sweepUids.removeAt(index);
                                _sweepFreshUids.remove(uid);
                              }),
                            ),
                          ],
                        ),
                      );
                    }),
                  ] else ...[
                    Text(
                      'Keretek sorrendje (${frames.length} db):',
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (frames.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141428),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: const Text(
                          'Ehhez a fiókhoz még nincs SLIX keret beolvasva.\nNyomj a „SLIX Végighúzás” gombra, és húzd végig a telefont a kereteken balról jobbra – minden beolvasásnál zöldre vált az adott keret.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white60,
                            fontSize: 12.5,
                          ),
                        ),
                      )
                    else
                      ...List.generate(frames.length, (index) {
                        final BeeFrame f = frames[index];
                        final Color stateColor = _trafficLightColor(f);
                        final bool selected = _selectedUid == f.nfcUid;
                        final FramePlacementCheck check =
                            BeeFrame.evaluatePlacement(
                              nfcUid: f.nfcUid,
                              existingFrame: f,
                              targetBoxType: resolvedRole,
                              targetBoxSize: widget.box.size,
                            );

                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _showFrameQuickEditDialog(
                            f,
                            resolvedRole,
                          ),
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? stateColor.withAlpha(35)
                                  : const Color(0xFF141428),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: check.hasWarning
                                    ? _redColor
                                    : (selected
                                          ? Colors.white
                                          : stateColor.withAlpha(140)),
                                width: selected || check.hasWarning ? 1.8 : 1.1,
                              ),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 30,
                                  height: 30,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: stateColor.withAlpha(45),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: stateColor),
                                  ),
                                  child: Text(
                                    '#${index + 1}',
                                    style: TextStyle(
                                      color: stateColor,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 12,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            width: 9,
                                            height: 9,
                                            margin: const EdgeInsets.only(
                                              right: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              color: stateColor,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          Expanded(
                                            child: Text(
                                              '${f.code} • ${BeeFrame.functionLabel(f.functionType)}',
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
                                          if (check.hasWarning)
                                            const Icon(
                                              Icons.warning_amber_rounded,
                                              color: _redColor,
                                              size: 16,
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        widget.repository.getFrameTrafficLightSummary(f),
                                        style: TextStyle(
                                          color: stateColor,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        '${BeeFrame.sizeLabel(f.frameSize)} • Körforgásban: ${_formatDate(f.enteredCirculationAt)} • Kifőzve: ${_formatDate(f.lastRefurbishedAt)}',
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white60,
                                          fontSize: 10.5,
                                        ),
                                      ),
                                      if (check.hasWarning &&
                                          check.warningMessage != null) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          check.warningMessage!,
                                          style: const TextStyle(
                                            color: Colors.orangeAccent,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 28,
                                        minHeight: 26,
                                      ),
                                      icon: Icon(
                                        Icons.keyboard_arrow_up,
                                        color: index > 0
                                            ? Colors.amberAccent
                                            : Colors.white24,
                                        size: 20,
                                      ),
                                      onPressed: index > 0
                                          ? () => _reorderFrame(
                                                frames,
                                                index,
                                                -1,
                                              )
                                          : null,
                                    ),
                                    IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 28,
                                        minHeight: 26,
                                      ),
                                      icon: Icon(
                                        Icons.keyboard_arrow_down,
                                        color: index < frames.length - 1
                                            ? Colors.amberAccent
                                            : Colors.white24,
                                        size: 20,
                                      ),
                                      onPressed: index < frames.length - 1
                                          ? () => _reorderFrame(
                                                frames,
                                                index,
                                                1,
                                              )
                                          : null,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Small colored dot with descriptive text used in the traffic-light legend.
class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  /// Builds a single legend entry row.
  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 10.5),
          ),
        ),
      ],
    );
  }
}
