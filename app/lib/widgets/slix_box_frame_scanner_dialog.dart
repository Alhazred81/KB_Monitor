// Box-level continuous ISO 15693 (SLIX) frame scanner dialog with a live
// top-down slot strip, placement-rule validation, and HID/simulated input.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/nfc_frame_service.dart';

/// Result returned when the user confirms [SlixBoxFrameScannerDialog].
class SlixBoxScanResult {
  /// Ordered list of scanned or retained SLIX frame UIDs (`#1..#N`).
  final List<String> uids;

  /// Whether existing frames in the target box should be replaced by [uids].
  final bool replaceExisting;

  /// Creates a [SlixBoxScanResult] with [uids] and replacement mode flag.
  const SlixBoxScanResult({
    required this.uids,
    required this.replaceExisting,
  });
}

/// Box-level continuous SLIX (ISO 15693) sweep frame-scanner dialog.
///
/// - Continuously reads frames from dialog open until OK or Cancel is pressed.
/// - Live top-down rack strip immediately highlights each scanned frame in green.
/// - Preserves sweep order (`#1..#N`) for the box top-down layout view.
/// - Warns if a brood frame or varroa trap would be placed in a honey super,
///   or when frame dimensions mismatch the target box.
class SlixBoxFrameScannerDialog extends StatefulWidget {
  /// Repository used to look up known frames and available unassigned frames.
  final HiveRepository repository;

  /// Human-readable title of the target box shown in the dialog header.
  final String boxTitle;

  /// Target box type (e.g., `'brood'` or `'honey'`) used for placement rules.
  final String boxType;

  /// Target box frame size standard used to detect dimension mismatches.
  final String boxSize;

  /// Optional pre-existing frame UIDs already assigned to this box.
  final List<String> initialUids;

  /// Whether to show the "replace existing frames in box" toggle switch.
  final bool showReplaceToggle;

  /// Creates a [SlixBoxFrameScannerDialog] for scanning a single hive box.
  const SlixBoxFrameScannerDialog({
    super.key,
    required this.repository,
    required this.boxTitle,
    required this.boxType,
    required this.boxSize,
    this.initialUids = const <String>[],
    this.showReplaceToggle = true,
  });

  /// Displays [SlixBoxFrameScannerDialog] modally and returns the confirmed result,
  /// or `null` if cancelled.
  static Future<SlixBoxScanResult?> show(
    BuildContext context, {
    required HiveRepository repository,
    required String boxTitle,
    required String boxType,
    required String boxSize,
    List<String> initialUids = const <String>[],
    bool showReplaceToggle = true,
  }) {
    return showDialog<SlixBoxScanResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SlixBoxFrameScannerDialog(
        repository: repository,
        boxTitle: boxTitle,
        boxType: boxType,
        boxSize: boxSize,
        initialUids: initialUids,
        showReplaceToggle: showReplaceToggle,
      ),
    );
  }

  @override
  State<SlixBoxFrameScannerDialog> createState() =>
      _SlixBoxFrameScannerDialogState();
}

// Manages the active NFC batch session, ordered UID list, and live status UI.
class _SlixBoxFrameScannerDialogState extends State<SlixBoxFrameScannerDialog> {
  final NfcFrameService _nfcService = NfcFrameService.instance;
  final TextEditingController _hidCtrl = TextEditingController();
  StreamSubscription<NfcTagReadEvent>? _tagSub;

  // Ordered frame UIDs currently in the box; _freshlyScannedUids tracks those
  // verified during this scanning session (rendered green).
  late final List<String> _scannedUids;
  final Set<String> _freshlyScannedUids = <String>{};
  String? _lastScannedUid;

  bool _nfcAvailable = false;
  bool _isReaderActive = false;
  bool _replaceExisting = true;
  String _statusMessage = 'SLIX olvasó indítása...';
  bool _statusIsWarning = false;

  @override
  void initState() {
    super.initState();
    // Deduplicate and normalize any pre-populated UIDs while preserving order.
    _scannedUids = <String>[];
    for (final raw in widget.initialUids) {
      final u = raw.trim().toUpperCase();
      if (u.isNotEmpty && !_scannedUids.contains(u)) {
        _scannedUids.add(u);
      }
    }
    _tagSub = _nfcService.tagStream.listen(_onTagRead);
    _startContinuousReader();
  }

  // Starts the native continuous NFC batch session and updates UI availability.
  Future<void> _startContinuousReader() async {
    final bool nativeOk = await _nfcService.startBatchSession();
    if (!mounted) return;
    setState(() {
      _isReaderActive = true;
      _nfcAvailable = nativeOk;
      _statusIsWarning = false;
      _statusMessage = nativeOk
          ? 'Folyamatos SLIX olvasás aktív (OK / Mégse gombig) – minden beolvasott keret zöldre vált!'
          : 'Natív NFC nem elérhető – használd a HID/kézi bevitelt vagy a teszt gombot.';
    });
  }

  // Evaluates placement compatibility of [uid] against the target box.
  FramePlacementCheck _checkUid(String uid) {
    final BeeFrame? known = widget.repository.getFrameByUid(uid);
    return BeeFrame.evaluatePlacement(
      nfcUid: uid,
      existingFrame: known,
      targetBoxType: widget.boxType,
      targetBoxSize: widget.boxSize,
    );
  }

  // Stops the NFC batch session, cancels the tag subscription, and pops [result].
  Future<void> _closeWithResult(SlixBoxScanResult? result) async {
    await _tagSub?.cancel();
    _tagSub = null;
    await _nfcService.stopBatchSession();
    _isReaderActive = false;
    if (mounted) {
      Navigator.pop(context, result);
    }
  }

  // Validates all scanned UIDs on OK press; if any placement warnings exist,
  // prompts the user to go back, skip warned frames, or force-save all.
  Future<void> _handleConfirmPressed() async {
    final List<FramePlacementCheck> warned = _scannedUids
        .map(_checkUid)
        .where((c) => c.hasWarning)
        .toList();

    if (warned.isEmpty) {
      await _closeWithResult(
        SlixBoxScanResult(
          uids: List<String>.from(_scannedUids),
          replaceExisting: _replaceExisting,
        ),
      );
      return;
    }

    // Warned frames found: trigger heavy haptic feedback and show resolution dialog.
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
                '${warned.length} db keretnél szabály- vagy méretfigyelmeztetés van ebben a fiókban:',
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
                    border: Border.all(color: Colors.redAccent.withAlpha(140)),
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
      // Filter out only the frames that triggered placement warnings.
      final Set<String> skipSet = warned.map((w) => w.nfcUid).toSet();
      final List<String> safeUids = _scannedUids
          .where((u) => !skipSet.contains(u))
          .toList();
      await _closeWithResult(
        SlixBoxScanResult(
          uids: safeUids,
          replaceExisting: _replaceExisting,
        ),
      );
      return;
    }

    if (action == 'force_save') {
      await _closeWithResult(
        SlixBoxScanResult(
          uids: List<String>.from(_scannedUids),
          replaceExisting: _replaceExisting,
        ),
      );
    }
  }

  // Marks [uid] as freshly scanned (appending if not already listed) and updates
  // the status banner + haptic feedback according to placement rules.
  void _appendUidAndReport(String uid) {
    int slotIndex = _scannedUids.indexOf(uid);
    final bool wasAlreadyListed = slotIndex >= 0;
    if (!wasAlreadyListed) {
      _scannedUids.add(uid);
      slotIndex = _scannedUids.length - 1;
    }

    _freshlyScannedUids.add(uid);
    _lastScannedUid = uid;
    final FramePlacementCheck check = _checkUid(uid);
    final int slotNum = slotIndex + 1;

    if (check.hasWarning) {
      HapticFeedback.heavyImpact();
      _statusIsWarning = true;
      _statusMessage =
          '⚠️ #$slotNum ${check.frameLabel}: ${check.warningMessage}';
    } else if (check.willConvertHoneyToBrood) {
      HapticFeedback.lightImpact();
      _statusIsWarning = false;
      _statusMessage =
          '✓ #$slotNum ${check.frameLabel}: méztéri keret → fészekkeret lesz';
    } else {
      HapticFeedback.lightImpact();
      _statusIsWarning = false;
      _statusMessage =
          '✓ #$slotNum beolvasva: ${check.frameLabel} (${_freshlyScannedUids.length}/${_scannedUids.length} zöld)';
    }
  }

  // Stream listener invoked whenever the NFC service reads a SLIX tag.
  void _onTagRead(NfcTagReadEvent event) {
    if (!mounted) return;
    setState(() {
      _appendUidAndReport(event.uid);
    });
  }

  // Parses one or more whitespace/comma/semicolon-separated UIDs from the HID text field.
  void _addManualOrHid() {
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
          _appendUidAndReport(uid);
        }
      }
      _hidCtrl.clear();
    });
  }

  // Simulates scanning [count] frames when native NFC hardware is unavailable:
  // first confirms unverified existing frames, then pulls free frames from the
  // repository, and finally generates synthetic SLIX UIDs if needed.
  void _addSimulated(int count) {
    setState(() {
      int left = count;
      for (final existingUid in List<String>.from(_scannedUids)) {
        if (left <= 0) break;
        if (!_freshlyScannedUids.contains(existingUid)) {
          _appendUidAndReport(existingUid);
          left--;
        }
      }
      if (left <= 0) return;

      final freeExisting = widget.repository.frames
          .where(
            (f) =>
                f.status != 'selejtezve' &&
                f.currentHiveId == null &&
                !_scannedUids.contains(f.nfcUid),
          )
          .map((f) => f.nfcUid)
          .take(left)
          .toList();
      for (final u in freeExisting) {
        _appendUidAndReport(u);
      }
      final int remaining = left - freeExisting.length;
      for (int i = 0; i < remaining; i++) {
        final String uid = _nfcService.generateSimulatedSlixUid();
        _appendUidAndReport(uid);
      }
    });
  }

  // Reorders a scanned frame by [delta] positions (-1 up, +1 down).
  void _moveItem(int index, int delta) {
    final int target = index + delta;
    if (target < 0 || target >= _scannedUids.length) return;
    setState(() {
      final String item = _scannedUids.removeAt(index);
      _scannedUids.insert(target, item);
    });
  }

  // Builds the live top-down rack preview strip showing at least 10 slots;
  // freshly scanned slots animate green, latest gets a white border, warnings red.
  Widget _buildLiveSweepMiniRack() {
    final int slotCount = _scannedUids.length > 10 ? _scannedUids.length : 10;

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.brown.shade400, width: 2),
      ),
      child: SizedBox(
        height: 62,
        child: Row(
          children: List.generate(slotCount, (i) {
            final String? uid = i < _scannedUids.length
                ? _scannedUids[i]
                : null;
            final bool isFreshGreen =
                uid != null && _freshlyScannedUids.contains(uid);
            final bool isLatest = uid != null && _lastScannedUid == uid;
            final BeeFrame? known = uid != null
                ? widget.repository.getFrameByUid(uid)
                : null;
            final FramePlacementCheck? check = uid != null
                ? _checkUid(uid)
                : null;
            final bool hasWarn = check?.hasWarning == true;

            final Color fillColor = isFreshGreen
                ? (isLatest
                      ? const Color(0xFF22C55E).withAlpha(220)
                      : const Color(0xFF22C55E).withAlpha(140))
                : (uid != null
                      ? Colors.white.withAlpha(18)
                      : Colors.white.withAlpha(6));
            final Color borderColor = hasWarn
                ? Colors.redAccent
                : (isLatest
                      ? Colors.white
                      : (isFreshGreen
                            ? Colors.greenAccent
                            : (uid != null
                                  ? Colors.white30
                                  : Colors.white12)));

            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  decoration: BoxDecoration(
                    color: fillColor,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: borderColor,
                      width: isLatest || hasWarn ? 2.0 : 1.0,
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            color: isFreshGreen ? Colors.black : Colors.white54,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                      if (uid != null)
                        Text(
                          known != null
                              ? BeeFrame.functionShortCode(known.functionType)
                              : 'ÚJ',
                          style: TextStyle(
                            color: isFreshGreen
                                ? Colors.black
                                : Colors.white60,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                          ),
                        )
                      else
                        const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: hasWarn
                            ? const Icon(
                                Icons.warning_amber_rounded,
                                size: 11,
                                color: Colors.redAccent,
                              )
                            : (isFreshGreen
                                  ? const Icon(
                                      Icons.check,
                                      size: 11,
                                      color: Colors.black,
                                    )
                                  : const SizedBox(height: 11)),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }

  @override
  void dispose() {
    // Ensure NFC session and stream subscriptions are released if popped externally.
    _tagSub?.cancel();
    if (_isReaderActive) {
      unawaited(_nfcService.stopBatchSession());
    }
    _hidCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String defaultFnLabel = widget.boxType == 'honey'
        ? 'Méztér'
        : 'Fészek';
    final int warningCount = _scannedUids
        .map(_checkUid)
        .where((c) => c.hasWarning)
        .length;

    // Prevent accidental back-button dismissal while NFC batch scanning is active.
    return PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: const Color(0xFF141428),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: warningCount > 0 ? Colors.orangeAccent : Colors.greenAccent,
            width: 1.8,
          ),
        ),
        title: Row(
          children: [
            Icon(
              warningCount > 0 ? Icons.warning_amber_rounded : Icons.nfc,
              color: warningCount > 0 ? Colors.orangeAccent : Colors.greenAccent,
              size: 24,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.boxTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    'Fiók: $defaultFnLabel • Beolvasva: ${_freshlyScannedUids.length} / ${_scannedUids.length} db',
                    style: const TextStyle(color: Colors.white60, fontSize: 11),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF22C55E).withAlpha(45),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.greenAccent),
              ),
              child: Text(
                '${_scannedUids.length} db',
                style: const TextStyle(
                  color: Colors.greenAccent,
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top-down live slot indicator strip.
                _buildLiveSweepMiniRack(),
                const SizedBox(height: 8),
                // Live reader status / latest warning banner.
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _statusIsWarning
                        ? Colors.red.withAlpha(45)
                        : const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _statusIsWarning
                          ? Colors.redAccent
                          : Colors.greenAccent.withAlpha(130),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _statusIsWarning
                            ? Icons.warning_amber_rounded
                            : Icons.sensors,
                        color: _statusIsWarning
                            ? Colors.orangeAccent
                            : Colors.greenAccent,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _statusMessage,
                          style: TextStyle(
                            color: _statusIsWarning
                                ? Colors.orangeAccent
                                : Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                // HID / manual SLIX UID entry row.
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
                        onSubmitted: (_) => _addManualOrHid(),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.amber,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: _addManualOrHid,
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                // Simulated scan buttons shown only when native NFC hardware is absent.
                if (!_nfcAvailable) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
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
                        onPressed: () => _addSimulated(1),
                        icon: const Icon(Icons.bug_report, size: 14),
                        label: const Text(
                          '+1 SLIX teszt',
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
                        onPressed: () => _addSimulated(10),
                        icon: const Icon(Icons.layers, size: 14),
                        label: const Text(
                          '+10 SLIX teszt (1 fiók)',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ],
                // Optional switch controlling full box replacement vs merge.
                if (widget.showReplaceToggle) ...[
                  const SizedBox(height: 6),
                  Material(
                    type: MaterialType.transparency,
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeThumbColor: Colors.amberAccent,
                      title: const Text(
                        'Fiók korábbi kereteinek lecserélése',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                      value: _replaceExisting,
                      onChanged: (v) => setState(() => _replaceExisting = v),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                // Ordered list of scanned frames with up/down reordering and removal.
                if (_scannedUids.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      'Még nincs beolvasott SLIX tag ehhez a fiókhoz.\nHúzd végig a telefont a felső lécek felett balról jobbra.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  )
                else ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Keretek sorrendben (${_scannedUids.length} db):',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          _scannedUids.clear();
                          _freshlyScannedUids.clear();
                          _lastScannedUid = null;
                        }),
                        child: const Text(
                          'Ürítés',
                          style: TextStyle(
                            color: Colors.redAccent,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 200),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: _scannedUids.length,
                      itemBuilder: (ctx, idx) {
                        final String uid = _scannedUids[idx];
                        final bool isFreshGreen = _freshlyScannedUids.contains(
                          uid,
                        );
                        final BeeFrame? known = widget.repository.getFrameByUid(
                          uid,
                        );
                        final FramePlacementCheck check = _checkUid(uid);

                        final Color borderColor = check.hasWarning
                            ? Colors.redAccent
                            : (isFreshGreen
                                  ? Colors.greenAccent
                                  : Colors.white24);

                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          margin: const EdgeInsets.only(bottom: 5),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: check.hasWarning
                                ? Colors.red.withAlpha(35)
                                : (isFreshGreen
                                      ? const Color(0xFF22C55E).withAlpha(42)
                                      : const Color(0xFF0F172A)),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: borderColor),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 24,
                                height: 24,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: isFreshGreen
                                      ? const Color(0xFF22C55E)
                                      : Colors.white10,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${idx + 1}',
                                  style: TextStyle(
                                    color: isFreshGreen
                                        ? Colors.black
                                        : Colors.amberAccent,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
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
                                            : (isFreshGreen
                                                  ? Colors.greenAccent
                                                  : Colors.white70),
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (check.hasWarning &&
                                        check.warningMessage != null)
                                      Text(
                                        '⚠️ ${check.warningMessage!}',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.redAccent,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      )
                                    else if (check.willConvertHoneyToBrood)
                                      const Text(
                                        '↪ Méztér → Fészekkeretté minősül',
                                        style: TextStyle(
                                          color: Colors.amberAccent,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      )
                                    else
                                      Text(
                                        isFreshGreen ? '✓ Beolvasva • $uid' : uid,
                                        style: TextStyle(
                                          color: isFreshGreen
                                              ? Colors.greenAccent.withAlpha(200)
                                              : Colors.white60,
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
                                  minWidth: 26,
                                  minHeight: 26,
                                ),
                                icon: Icon(
                                  Icons.arrow_upward,
                                  color: idx > 0
                                      ? Colors.white70
                                      : Colors.white24,
                                  size: 16,
                                ),
                                onPressed: idx > 0
                                    ? () => _moveItem(idx, -1)
                                    : null,
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 26,
                                  minHeight: 26,
                                ),
                                icon: Icon(
                                  Icons.arrow_downward,
                                  color: idx < _scannedUids.length - 1
                                      ? Colors.white70
                                      : Colors.white24,
                                  size: 16,
                                ),
                                onPressed: idx < _scannedUids.length - 1
                                    ? () => _moveItem(idx, 1)
                                    : null,
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 26,
                                  minHeight: 26,
                                ),
                                icon: const Icon(
                                  Icons.close,
                                  color: Colors.white54,
                                  size: 16,
                                ),
                                onPressed: () => setState(() {
                                  _scannedUids.remove(uid);
                                  _freshlyScannedUids.remove(uid);
                                }),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _closeWithResult(null),
            child: const Text(
              'Mégse',
              style: TextStyle(color: Colors.white60, fontSize: 14),
            ),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: warningCount > 0
                  ? Colors.orangeAccent
                  : const Color(0xFF22C55E),
              foregroundColor: Colors.black,
              minimumSize: const Size(125, 44),
            ),
            onPressed: _handleConfirmPressed,
            icon: Icon(
              warningCount > 0 ? Icons.warning_amber_rounded : Icons.check,
              size: 19,
            ),
            label: Text(
              'OK (${_scannedUids.length} db)',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
