// Frame inventory and lifecycle management screen for NXP ICODE SLIX
// (ISO 15693 / NFC-V) tagged beehive frames.
//
// Provides three tabs:
// 1. Batch NFC registration (phone reader or external HID ISO 15693 scanner).
// 2. Batch boiling / refurbishment (and optional function reassignment).
// 3. Filterable frame inventory, traffic-light health view, and item editing.
import 'dart:async';

import 'package:flutter/material.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/nfc_frame_service.dart';

/// Screen for registering, refurbishing, and tracking SLIX NFC-tagged frames.
class FrameManagementScreen extends StatefulWidget {
  /// Repository storing frames and synchronization state.
  final HiveRepository repository;

  /// Initial tab index (0: Registration, 1: Refurbishment, 2: Inventory).
  final int initialTabIndex;

  /// Label describing the origin of batch actions (e.g., Office or Processing).
  final String sourceLabel;

  const FrameManagementScreen({
    super.key,
    required this.repository,
    this.initialTabIndex = 0,
    this.sourceLabel = 'Iroda',
  });

  @override
  State<FrameManagementScreen> createState() => _FrameManagementScreenState();
}

/// Manages the 3-tab controller, NFC stream subscription, and batch forms.
class _FrameManagementScreenState extends State<FrameManagementScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final NfcFrameService _nfcService = NfcFrameService.instance;
  StreamSubscription<NfcTagReadEvent>? _tagSub;

  bool _nfcAvailable = false;
  bool _isReaderActive = false;
  String? _lastReadBanner;

  // --- Tab 1 state: Batch frame registration ---
  final List<String> _regBatchUids = <String>[];
  final TextEditingController _regHidCtrl = TextEditingController();
  final TextEditingController _regNotesCtrl = TextEditingController();
  String _regFunction = 'feszek';
  String _regSize = 'dadant';
  String _regStatus = 'raktar';
  DateTime _regCirculationDate = DateTime.now();
  DateTime? _regRefurbishedDate;
  bool _regOverwriteExisting = false;

  // --- Tab 2 state: Batch boiling / refurbishment ---
  final List<String> _refurbBatchUids = <String>[];
  final TextEditingController _refurbHidCtrl = TextEditingController();
  final TextEditingController _refurbNotesCtrl = TextEditingController();
  DateTime _refurbDate = DateTime.now();
  String _refurbNewStatus = 'kifozve';
  String _refurbNewFunction = ''; // '' keeps the existing frame function

  // --- Tab 3 state: Inventory search and filters ---
  final TextEditingController _searchCtrl = TextEditingController();
  String _filterFunction = 'all';
  bool _filterOnlyDue = false;

  /// Initializes the tab controller, NFC availability check, and tag listener.
  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 2),
    );
    _checkNfcAvailability();
    _tagSub = _nfcService.tagStream.listen(_handleIncomingTag);
  }

  /// Queries device NFC hardware availability asynchronously.
  Future<void> _checkNfcAvailability() async {
    final bool ok = await _nfcService.isNfcAvailable();
    if (mounted) {
      setState(() => _nfcAvailable = ok);
    }
  }

  /// Cancels active NFC sessions and disposes all text/tab controllers.
  @override
  void dispose() {
    _tagSub?.cancel();
    if (_isReaderActive) {
      _nfcService.stopBatchSession();
    }
    _tabController.dispose();
    _regHidCtrl.dispose();
    _regNotesCtrl.dispose();
    _refurbHidCtrl.dispose();
    _refurbNotesCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Starts or stops the continuous SLIX batch NFC reading session.
  Future<void> _toggleNfcReader() async {
    if (_isReaderActive) {
      await _nfcService.stopBatchSession();
      if (mounted) {
        setState(() {
          _isReaderActive = false;
          _lastReadBanner = null;
        });
      }
      return;
    }

    final bool nativeOk = await _nfcService.startBatchSession();
    if (!mounted) return;
    setState(() {
      _isReaderActive = true;
      _nfcAvailable = nativeOk;
      _lastReadBanner = nativeOk
          ? 'SLIX (ISO 15693) olvasó aktív – érintsd sorban a keretekhez'
          : 'Natív NFC nem elérhető ezen az eszközön – használd a HID/kézi bevitelt vagy a teszt gombot';
    });
  }

  /// Routes a scanned SLIX UID to either the refurbishment or registration list.
  void _handleIncomingTag(NfcTagReadEvent event) {
    if (!mounted) return;
    final String uid = event.uid;
    final int tab = _tabController.index;

    setState(() {
      if (tab == 1) {
        if (!_refurbBatchUids.contains(uid)) {
          _refurbBatchUids.insert(0, uid);
          final existing = widget.repository.getFrameByUid(uid);
          _lastReadBanner = existing != null
              ? 'Beolvasva: ${existing.code} (${BeeFrame.functionLabel(existing.functionType)})'
              : 'Ismeretlen SLIX tag: $uid (előbb regisztrálni kell)';
        } else {
          _lastReadBanner = 'Már a listában van: $uid';
        }
      } else {
        if (!_regBatchUids.contains(uid)) {
          _regBatchUids.insert(0, uid);
          final existing = widget.repository.getFrameByUid(uid);
          _lastReadBanner = existing != null
              ? 'Már regisztrált: ${existing.code} ($uid)'
              : 'Új SLIX tag hozzáadva: $uid (${_regBatchUids.length} db)';
        } else {
          _lastReadBanner = 'Már a listában van: $uid';
        }
      }
    });
  }

  /// Parses one or more UIDs from manual/HID text input and adds them to the batch.
  void _submitHidUid({required bool forRefurb}) {
    final TextEditingController ctrl = forRefurb ? _refurbHidCtrl : _regHidCtrl;
    final String raw = ctrl.text.trim();
    if (raw.isEmpty) return;

    // Support multiple UIDs pasted across whitespace, commas, or semicolons.
    final List<String> tokens = raw
        .split(RegExp(r'[\s,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    for (final token in tokens) {
      final String uid = NfcFrameService.normalizeSlixUid(token);
      if (uid.isEmpty) continue;
      if (forRefurb) {
        if (!_refurbBatchUids.contains(uid)) {
          _refurbBatchUids.insert(0, uid);
        }
      } else {
        if (!_regBatchUids.contains(uid)) {
          _regBatchUids.insert(0, uid);
        }
      }
    }
    ctrl.clear();
    setState(() {});
  }

  /// Populates [count] simulated SLIX tag UIDs for testing without NFC hardware.
  void _addSimulatedSlixTags(int count, {required bool forRefurb}) {
    setState(() {
      if (forRefurb) {
        final existingUids = widget.repository.frames
            .where((f) => f.status != 'selejtezve')
            .map((f) => f.nfcUid)
            .where((u) => !_refurbBatchUids.contains(u))
            .take(count)
            .toList();
        for (final u in existingUids) {
          _refurbBatchUids.insert(0, u);
        }
        if (existingUids.isEmpty) {
          _lastReadBanner = 'Nincs még regisztrált keret a kifőzés tesztjéhez.';
        }
      } else {
        for (int i = 0; i < count; i++) {
          final String uid = _nfcService.generateSimulatedSlixUid();
          if (!_regBatchUids.contains(uid)) {
            _regBatchUids.insert(0, uid);
          }
        }
      }
    });
  }

  /// Formats a nullable [DateTime] into `YYYY.MM.DD.` display text.
  String _formatDate(DateTime? dt) {
    if (dt == null) return 'Nincs megadva';
    final d = dt.toLocal();
    return '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}.';
  }

  /// Opens a dark-themed date picker initialized at [initial].
  Future<DateTime?> _pickDate(DateTime initial) async {
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2015, 1, 1),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      builder: (ctx, child) {
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: Colors.amberAccent,
              onPrimary: Colors.black,
              surface: Color(0xFF141428),
              onSurface: Colors.white,
            ),
          ),
          child: child!,
        );
      },
    );
  }

  /// Maps a frame function code to its accent badge color.
  Color _functionColor(String fn) {
    switch (fn) {
      case 'feszek':
        return Colors.amberAccent;
      case 'mezter':
        return Colors.tealAccent;
      case 'lepesmez':
        return Colors.amber;
      case 'epitteto':
        return Colors.lightGreenAccent;
      case 'atkacsapda':
        return Colors.redAccent;
      case 'eteto':
        return Colors.lightBlueAccent;
      case 'anyanevelo':
        return Colors.purpleAccent;
      case 'mulep':
        return Colors.yellowAccent;
      case 'tartalek':
      default:
        return Colors.white70;
    }
  }

  /// Maps a frame lifecycle status code to its badge color.
  Color _statusColor(String st) {
    switch (st) {
      case 'kaptarban':
        return Colors.greenAccent;
      case 'pergetoben':
        return Colors.amberAccent;
      case 'olvasztasra_var':
        return Colors.orangeAccent;
      case 'kifozve':
        return Colors.tealAccent;
      case 'selejtezve':
        return Colors.redAccent;
      case 'raktar':
      default:
        return Colors.white70;
    }
  }

  /// Registers all scanned UIDs in [_regBatchUids] with the configured defaults.
  void _saveRegistrationBatch() {
    if (_regBatchUids.isEmpty) return;
    final int saved = widget.repository.registerFramesBatch(
      nfcUids: List<String>.from(_regBatchUids),
      functionType: _regFunction,
      frameSize: _regSize,
      enteredCirculationAt: _regCirculationDate,
      lastRefurbishedAt: _regRefurbishedDate,
      status: _regStatus,
      tagType: 'SLIX',
      notes: _regNotesCtrl.text.trim(),
      sourceLabel: widget.sourceLabel,
      overwriteExisting: _regOverwriteExisting,
    );

    setState(() {
      _regBatchUids.clear();
      _regNotesCtrl.clear();
      _lastReadBanner = null;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved > 0
              ? '$saved db SLIX keret sikeresen elmentve (${BeeFrame.functionLabel(_regFunction)}).'
              : 'Nem történt mentés (a beolvasott tagek már regisztrálva voltak).',
        ),
        backgroundColor: saved > 0 ? Colors.teal.shade700 : Colors.orange.shade800,
      ),
    );
  }

  /// Applies refurbishment date, status, and optional function changes in batch.
  void _saveRefurbishBatch() {
    if (_refurbBatchUids.isEmpty) return;
    final int updated = widget.repository.refurbishFramesBatch(
      nfcUids: List<String>.from(_refurbBatchUids),
      refurbishedAt: _refurbDate,
      newFunctionType: _refurbNewFunction.isEmpty ? null : _refurbNewFunction,
      newStatus: _refurbNewStatus,
      sourceLabel: widget.sourceLabel,
      notes: _refurbNotesCtrl.text.trim(),
    );

    setState(() {
      _refurbBatchUids.clear();
      _refurbNotesCtrl.clear();
      _lastReadBanner = null;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          updated > 0
              ? '$updated db keret kifőzése / felújítása rögzítve (${_formatDate(_refurbDate)}).'
              : 'Egyetlen beolvasott SLIX tag sem található a regisztrált keretek között.',
        ),
        backgroundColor: updated > 0
            ? Colors.teal.shade700
            : Colors.orange.shade800,
      ),
    );
  }

  /// Displays a dialog for editing or deleting a single [BeeFrame] record.
  Future<void> _showEditFrameDialog(BeeFrame frame) async {
    String fn = frame.functionType;
    String size = frame.frameSize;
    String status = frame.status;
    DateTime enteredAt = frame.enteredCirculationAt;
    DateTime? refurbishedAt = frame.lastRefurbishedAt;
    int refurbCount = frame.refurbishmentCount;
    final TextEditingController notesCtrl = TextEditingController(
      text: frame.notes,
    );

    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          return StatefulBuilder(
            builder: (dialogCtx, setDialogState) {
              // Edit dialog for updating function, size, status, dates, and notes.
              return AlertDialog(
                backgroundColor: const Color(0xFF141428),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Colors.amberAccent, width: 1.5),
                ),
                title: Row(
                  children: [
                    const Icon(Icons.nfc, color: Colors.amberAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${frame.code} szerkesztése',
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
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'SLIX UID: ${frame.nfcUid} (${frame.tagType})',
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: fn,
                        dropdownColor: const Color(0xFF0F172A),
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Funkció',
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
                          if (v != null) setDialogState(() => fn = v);
                        },
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: size,
                        dropdownColor: const Color(0xFF0F172A),
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Keretméret',
                          labelStyle: const TextStyle(color: Colors.tealAccent),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        items: BeeFrame.sizeOptions
                            .map(
                              (o) => DropdownMenuItem(
                                value: o['code']!,
                                child: Text(o['label']!),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setDialogState(() => size = v);
                        },
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: BeeFrame.statusOptions.any(
                          (o) => o['code'] == status,
                        )
                            ? status
                            : 'raktar',
                        dropdownColor: const Color(0xFF0F172A),
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Állapot',
                          labelStyle: const TextStyle(color: Colors.white70),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        items: BeeFrame.statusOptions
                            .map(
                              (o) => DropdownMenuItem(
                                value: o['code']!,
                                child: Text(o['label']!),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setDialogState(() => status = v);
                        },
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed: () async {
                          final picked = await _pickDate(enteredAt);
                          if (picked != null) {
                            setDialogState(() => enteredAt = picked);
                          }
                        },
                        icon: const Icon(Icons.calendar_today, size: 16),
                        label: Text(
                          'Körforgásba lépett: ${_formatDate(enteredAt)}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.tealAccent,
                          side: const BorderSide(color: Colors.tealAccent),
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed: () async {
                          final picked = await _pickDate(
                            refurbishedAt ?? DateTime.now(),
                          );
                          if (picked != null) {
                            setDialogState(() {
                              refurbishedAt = picked;
                              if (refurbCount == 0) refurbCount = 1;
                            });
                          }
                        },
                        icon: const Icon(Icons.local_fire_department, size: 16),
                        label: Text(
                          'Utolsó kifőzés/felújítás: ${_formatDate(refurbishedAt)} ($refurbCount×)',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(height: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal.shade700,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          setDialogState(() {
                            refurbishedAt = DateTime.now();
                            refurbCount += 1;
                            status = 'kifozve';
                          });
                        },
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text(
                          '+1 Kifőzés / Felújítás (ma)',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: notesCtrl,
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Megjegyzés',
                          labelStyle: const TextStyle(color: Colors.white54),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () {
                      widget.repository.deleteFrame(frame.nfcUid);
                      Navigator.pop(ctx);
                    },
                    child: const Text(
                      'Törlés',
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
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: () {
                      frame.functionType = fn;
                      frame.frameSize = size;
                      frame.status = status;
                      frame.enteredCirculationAt = enteredAt;
                      frame.lastRefurbishedAt = refurbishedAt;
                      frame.refurbishmentCount = refurbCount;
                      frame.notes = notesCtrl.text.trim();
                      widget.repository.upsertFrame(
                        frame,
                        logDescription:
                            'Keret módosítva: ${frame.code} (${BeeFrame.functionLabel(fn)}, ${BeeFrame.statusLabel(status)}).',
                      );
                      Navigator.pop(ctx);
                    },
                    icon: const Icon(Icons.save, size: 18),
                    label: const Text(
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
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 300), notesCtrl.dispose);
    }
  }

  /// Builds the reusable NFC reader card with native scan, HID input, and test helpers.
  Widget _buildNfcReaderCard({
    required TextEditingController hidCtrl,
    required bool forRefurb,
    required int batchCount,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF141428),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _isReaderActive
              ? Colors.tealAccent
              : Colors.amberAccent.withAlpha(110),
          width: _isReaderActive ? 1.8 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header with NFC reader status and scanned batch counter badge.
          Row(
            children: [
              Icon(
                Icons.nfc,
                color: _isReaderActive ? Colors.tealAccent : Colors.amberAccent,
                size: 22,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'SLIX (ISO 15693) Csoportos NFC Olvasás',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.tealAccent.withAlpha(30),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.tealAccent.withAlpha(120)),
                ),
                child: Text(
                  '$batchCount db',
                  style: const TextStyle(
                    color: Colors.tealAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Native NFC start/stop toggle button.
          SizedBox(
            height: 46,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _isReaderActive
                    ? Colors.redAccent
                    : Colors.tealAccent,
                foregroundColor: _isReaderActive ? Colors.white : Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: _toggleNfcReader,
              icon: Icon(
                _isReaderActive ? Icons.stop_circle_outlined : Icons.sensors,
                size: 20,
              ),
              label: Text(
                _isReaderActive
                    ? 'SLIX NFC Olvasás Leállítása'
                    : 'SLIX NFC Csoportos Olvasás Indítása',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          if (_lastReadBanner != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.tealAccent.withAlpha(90)),
              ),
              child: Text(
                _lastReadBanner!,
                style: const TextStyle(
                  color: Colors.tealAccent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          // External HID scanner / manual SLIX UID text input row.
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: hidCtrl,
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: 'monospace',
                    fontSize: 12.5,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Külső HID olvasó / kézi SLIX UID (E004...)',
                    labelStyle: const TextStyle(
                      color: Colors.white60,
                      fontSize: 11.5,
                    ),
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onSubmitted: (_) => _submitHidUid(forRefurb: forRefurb),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'UID hozzáadása a csoporthoz',
                style: IconButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                ),
                onPressed: () => _submitHidUid(forRefurb: forRefurb),
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (!_nfcAvailable)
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
                  onPressed: () =>
                      _addSimulatedSlixTags(1, forRefurb: forRefurb),
                  icon: const Icon(Icons.bug_report, size: 14),
                  label: const Text(
                    '+1 SLIX teszt',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              if (!_nfcAvailable)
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
                  onPressed: () =>
                      _addSimulatedSlixTags(10, forRefurb: forRefurb),
                  icon: const Icon(Icons.layers, size: 14),
                  label: const Text(
                    '+10 SLIX teszt',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              if (forRefurb && widget.repository.framesDueForRefurbishmentCount > 0)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.orangeAccent,
                    side: const BorderSide(color: Colors.orangeAccent),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    setState(() {
                      for (final f in widget.repository.frames) {
                        if (f.isRefurbishmentDue &&
                            !_refurbBatchUids.contains(f.nfcUid)) {
                          _refurbBatchUids.add(f.nfcUid);
                        }
                      }
                    });
                  },
                  icon: const Icon(Icons.local_fire_department, size: 14),
                  label: Text(
                    'Esedékesek betöltése (${widget.repository.framesDueForRefurbishmentCount} db)',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Builds Tab 1: Batch SLIX frame registration form and scanned UID chips.
  Widget _buildRegistrationTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Shared NFC reader card for scanning new frame tags.
        _buildNfcReaderCard(
          hidCtrl: _regHidCtrl,
          forRefurb: false,
          batchCount: _regBatchUids.length,
        ),
        const SizedBox(height: 14),
        // Shared metadata form applied to every tag in the registration batch.
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.tune, color: Colors.amberAccent, size: 18),
                  SizedBox(width: 8),
                  Text(
                    'Csoportos keretadatok',
                    style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _regFunction,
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
                  if (v != null) setState(() => _regFunction = v);
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _regSize,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Keretméret',
                        labelStyle: const TextStyle(color: Colors.tealAccent),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      items: BeeFrame.sizeOptions
                          .map(
                            (o) => DropdownMenuItem(
                              value: o['code']!,
                              child: Text(
                                o['label']!,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _regSize = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _regStatus,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Kezdő állapot',
                        labelStyle: const TextStyle(color: Colors.white70),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      items: BeeFrame.statusOptions
                          .map(
                            (o) => DropdownMenuItem(
                              value: o['code']!,
                              child: Text(
                                o['label']!,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _regStatus = v);
                      },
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
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 12,
                        ),
                      ),
                      onPressed: () async {
                        final picked = await _pickDate(_regCirculationDate);
                        if (picked != null && mounted) {
                          setState(() => _regCirculationDate = picked);
                        }
                      },
                      icon: const Icon(Icons.calendar_today, size: 15),
                      label: Text(
                        'Körforgás: ${_formatDate(_regCirculationDate)}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.tealAccent,
                        side: const BorderSide(color: Colors.tealAccent),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 12,
                        ),
                      ),
                      onPressed: () async {
                        final picked = await _pickDate(
                          _regRefurbishedDate ?? DateTime.now(),
                        );
                        if (picked != null && mounted) {
                          setState(() => _regRefurbishedDate = picked);
                        }
                      },
                      icon: const Icon(Icons.local_fire_department, size: 15),
                      label: Text(
                        _regRefurbishedDate == null
                            ? 'Kifőzés: még nincs'
                            : 'Kifőzve: ${_formatDate(_regRefurbishedDate)}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _regNotesCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: 'Megjegyzés (opcionális, pl. drótozott, műlépezett)',
                  labelStyle: const TextStyle(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Material(
                type: MaterialType.transparency,
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeThumbColor: Colors.amberAccent,
                  title: const Text(
                    'Már létező SLIX tagek felülírása',
                    style: TextStyle(color: Colors.white70, fontSize: 12.5),
                  ),
                  value: _regOverwriteExisting,
                  onChanged: (v) => setState(() => _regOverwriteExisting = v),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_regBatchUids.isNotEmpty) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Beolvasott SLIX tagek (${_regBatchUids.length} db)',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _regBatchUids.clear()),
                child: const Text(
                  'Lista törlése',
                  style: TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _regBatchUids.map((uid) {
              final existing = widget.repository.getFrameByUid(uid);
              return Chip(
                backgroundColor: existing != null
                    ? Colors.orange.withAlpha(45)
                    : const Color(0xFF141428),
                side: BorderSide(
                  color: existing != null
                      ? Colors.orangeAccent
                      : Colors.tealAccent.withAlpha(120),
                ),
                label: Text(
                  existing != null ? '${existing.code} ($uid)' : uid,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                ),
                deleteIconColor: Colors.white70,
                onDeleted: () => setState(() => _regBatchUids.remove(uid)),
              );
            }).toList(),
          ),
          const SizedBox(height: 14),
        ],
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: _regBatchUids.isEmpty ? null : _saveRegistrationBatch,
            icon: const Icon(Icons.save_alt, size: 20),
            label: Text(
              'Csoportos Regisztráció Mentése (${_regBatchUids.length} db)',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Builds Tab 2: Batch boiling/refurbishment parameters and selected frame list.
  Widget _buildRefurbishTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Shared NFC reader card for collecting frames to refurbish/boil.
        _buildNfcReaderCard(
          hidCtrl: _refurbHidCtrl,
          forRefurb: true,
          batchCount: _refurbBatchUids.length,
        ),
        const SizedBox(height: 14),
        // Refurbishment date, new status, and optional function change card.
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.tealAccent.withAlpha(100)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.local_fire_department,
                    color: Colors.tealAccent,
                    size: 18,
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Kifőzés / Felújítás paraméterei',
                    style: TextStyle(
                      color: Colors.tealAccent,
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.tealAccent,
                  side: const BorderSide(color: Colors.tealAccent),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
                onPressed: () async {
                  final picked = await _pickDate(_refurbDate);
                  if (picked != null && mounted) {
                    setState(() => _refurbDate = picked);
                  }
                },
                icon: const Icon(Icons.calendar_today, size: 16),
                label: Text(
                  'Kifőzés / Felújítás dátuma: ${_formatDate(_refurbDate)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _refurbNewStatus,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Új állapot',
                        labelStyle: const TextStyle(color: Colors.tealAccent),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      items: BeeFrame.statusOptions
                          .map(
                            (o) => DropdownMenuItem(
                              value: o['code']!,
                              child: Text(
                                o['label']!,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _refurbNewStatus = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _refurbNewFunction,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Funkció váltása',
                        labelStyle: const TextStyle(color: Colors.amber),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('Változatlan'),
                        ),
                        ...BeeFrame.functionOptions.map(
                          (o) => DropdownMenuItem(
                            value: o['code']!,
                            child: Text(
                              o['label']!,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _refurbNewFunction = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _refurbNotesCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: 'Megjegyzés (pl. lúgos főzés, gőzolvasztás, új műlép)',
                  labelStyle: const TextStyle(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_refurbBatchUids.isNotEmpty) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Kiválasztott keretek (${_refurbBatchUids.length} db)',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _refurbBatchUids.clear()),
                child: const Text(
                  'Lista törlése',
                  style: TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ),
            ],
          ),
          ..._refurbBatchUids.map((uid) {
            final BeeFrame? f = widget.repository.getFrameByUid(uid);
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF141428),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: f != null ? Colors.tealAccent.withAlpha(90) : Colors.redAccent,
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f != null
                              ? '${f.code} • ${BeeFrame.functionLabel(f.functionType)} (${BeeFrame.sizeLabel(f.frameSize)})'
                              : 'Ismeretlen SLIX: $uid',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: f != null ? Colors.white : Colors.redAccent,
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          f != null
                              ? 'SLIX: $uid • Utolsó kifőzés: ${_formatDate(f.lastRefurbishedAt)} (${f.refurbishmentCount}×)'
                              : 'Előbb a Regisztráció fülön vedd fel ezt a taget.',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white54, size: 18),
                    onPressed: () =>
                        setState(() => _refurbBatchUids.remove(uid)),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 12),
        ],
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: _refurbBatchUids.isEmpty ? null : _saveRefurbishBatch,
            icon: const Icon(Icons.local_fire_department, size: 20),
            label: Text(
              'Kifőzés / Felújítás Rögzítése (${_refurbBatchUids.length} db)',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Builds Tab 3: KPI summary, search/filter bar, and frame inventory list.
  Widget _buildInventoryTab() {
    // Filter frames by refurbishment-due toggle, function type, and search query.
    final List<BeeFrame> allFrames = widget.repository.frames;
    final String query = _searchCtrl.text.trim().toLowerCase();
    final List<BeeFrame> filtered = allFrames.where((f) {
      if (_filterOnlyDue && !f.isRefurbishmentDue) return false;
      if (_filterFunction != 'all' && f.functionType != _filterFunction) {
        return false;
      }
      if (query.isNotEmpty) {
        final bool matchCode = f.code.toLowerCase().contains(query);
        final bool matchUid = f.nfcUid.toLowerCase().contains(query);
        final bool matchNotes = f.notes.toLowerCase().contains(query);
        if (!matchCode && !matchUid && !matchNotes) return false;
      }
      return true;
    }).toList();

    final int dueCount = widget.repository.framesDueForRefurbishmentCount;

    return Column(
      children: [
        // Summary KPI cards, search box, and horizontal function filter chips.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.amber.withAlpha(90)),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'Összes SLIX keret',
                            style: TextStyle(color: Colors.white60, fontSize: 11),
                          ),
                          Text(
                            '${allFrames.length} db',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141428),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: dueCount > 0
                              ? Colors.orangeAccent
                              : Colors.tealAccent.withAlpha(90),
                        ),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'Kifőzésre érett',
                            style: TextStyle(color: Colors.white60, fontSize: 11),
                          ),
                          Text(
                            '$dueCount db',
                            style: TextStyle(
                              color: dueCount > 0
                                  ? Colors.orangeAccent
                                  : Colors.tealAccent,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(
                    Icons.search,
                    color: Colors.white54,
                    size: 18,
                  ),
                  hintText: 'Keresés kód (K_...) vagy SLIX UID alapján...',
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
                  filled: true,
                  fillColor: const Color(0xFF141428),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    FilterChip(
                      selected: _filterOnlyDue,
                      selectedColor: Colors.orange.withAlpha(70),
                      checkmarkColor: Colors.orangeAccent,
                      backgroundColor: const Color(0xFF141428),
                      label: Text(
                        'Kifőzésre érett ($dueCount)',
                        style: const TextStyle(
                          color: Colors.orangeAccent,
                          fontSize: 11.5,
                        ),
                      ),
                      onSelected: (v) => setState(() => _filterOnlyDue = v),
                    ),
                    const SizedBox(width: 6),
                    ChoiceChip(
                      selected: _filterFunction == 'all',
                      selectedColor: Colors.amber.withAlpha(60),
                      backgroundColor: const Color(0xFF141428),
                      label: const Text(
                        'Mind',
                        style: TextStyle(color: Colors.white, fontSize: 11.5),
                      ),
                      onSelected: (_) => setState(() => _filterFunction = 'all'),
                    ),
                    ...BeeFrame.functionOptions.map((o) {
                      final String code = o['code']!;
                      return Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: ChoiceChip(
                          selected: _filterFunction == code,
                          selectedColor: _functionColor(code).withAlpha(60),
                          backgroundColor: const Color(0xFF141428),
                          label: Text(
                            o['label']!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                            ),
                          ),
                          onSelected: (_) =>
                              setState(() => _filterFunction = code),
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Scrollable inventory list with traffic-light lifecycle indicators.
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Nincs a szűrésnek megfelelő keret.\nA Regisztráció fülön csoportosan olvashatsz be SLIX tageket.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final BeeFrame f = filtered[index];
                    final Color stColor = _statusColor(f.status);
                    final bool due = f.isRefurbishmentDue;
                    final String tl = f.trafficLightLevel;
                    final Color tlColor = tl == 'red'
                        ? const Color(0xFFEF4444)
                        : (tl == 'yellow'
                              ? const Color(0xFFEAB308)
                              : (tl == 'green'
                                    ? const Color(0xFF22C55E)
                                    : _functionColor(f.functionType)));

                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _showEditFrameDialog(f),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141428),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: tl == 'red'
                                ? const Color(0xFFEF4444)
                                : (tl == 'yellow'
                                      ? const Color(0xFFEAB308).withAlpha(170)
                                      : (tl == 'green'
                                            ? const Color(0xFF22C55E).withAlpha(
                                                120,
                                              )
                                            : Colors.white12)),
                            width: (tl == 'red' || tl == 'yellow') ? 1.5 : 1.0,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 11,
                                  height: 11,
                                  decoration: BoxDecoration(
                                    color: tlColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${f.code} • ${BeeFrame.functionLabel(f.functionType)}',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: stColor.withAlpha(30),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: stColor.withAlpha(110),
                                    ),
                                  ),
                                  child: Text(
                                    BeeFrame.statusLabel(f.status),
                                    style: TextStyle(
                                      color: stColor,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              f.trafficLightSummary,
                              style: TextStyle(
                                color: tlColor,
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'SLIX: ${f.nfcUid} • ${BeeFrame.sizeLabel(f.frameSize)}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 11,
                                fontFamily: 'monospace',
                              ),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 10,
                              runSpacing: 4,
                              children: [
                                Text(
                                  'Körforgásban: ${_formatDate(f.enteredCirculationAt)}',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 11,
                                  ),
                                ),
                                Text(
                                  f.lastRefurbishedAt != null
                                      ? 'Kifőzve: ${_formatDate(f.lastRefurbishedAt)} (${f.refurbishmentCount}×)'
                                      : 'Még nem volt kifőzve',
                                  style: TextStyle(
                                    color: due
                                        ? Colors.orangeAccent
                                        : Colors.tealAccent,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (f.lastFoundationAt != null)
                                  Text(
                                    'Műlépezve: ${_formatDate(f.lastFoundationAt)}',
                                    style: const TextStyle(
                                      color: Colors.amberAccent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                              ],
                            ),
                            if (f.notes.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                f.notes,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// Builds the 3-tab Scaffold listening to [HiveRepository] updates.
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141428),
        foregroundColor: Colors.amberAccent,
        title: const Row(
          children: [
            Icon(Icons.nfc, color: Colors.amberAccent, size: 22),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Keretmenedzsment (SLIX NFC)',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync, color: Colors.tealAccent),
            tooltip: 'Keretek szinkronizálása',
            onPressed: () async {
              await widget.repository.syncWithSupabase();
              if (mounted) setState(() {});
            },
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.amberAccent,
          labelColor: Colors.amberAccent,
          unselectedLabelColor: Colors.white60,
          tabs: const [
            Tab(icon: Icon(Icons.add_card, size: 18), text: 'Regisztráció'),
            Tab(
              icon: Icon(Icons.local_fire_department, size: 18),
              text: 'Kifőzés / Felúj.',
            ),
            Tab(icon: Icon(Icons.inventory_2, size: 18), text: 'Készlet'),
          ],
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.repository,
          builder: (context, _) {
            return TabBarView(
              controller: _tabController,
              children: [
                _buildRegistrationTab(),
                _buildRefurbishTab(),
                _buildInventoryTab(),
              ],
            );
          },
        ),
      ),
    );
  }
}
