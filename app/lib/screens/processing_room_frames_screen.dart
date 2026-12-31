// Processing Room Frames Screen:
// Dedicated 3-tab SLIX (ISO 15693) NFC batch frame workshop accessible from
// the processing room: (1) batch registration of new frames, (2) frame
// refurbishment/disinfection (wax removal), and (3) batch wax foundation wiring/embedding.

import 'dart:async';

import 'package:flutter/material.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/nfc_frame_service.dart';
import 'frame_management_screen.dart';

/// Dedicated SLIX (ISO 15693) NFC frame workshop launched from the Processing Room:
/// 1. Batch registration of new frames (e.g., brood, honey super, comb honey)
/// 2. Refurbishment (melting out old foundation / boiling and disinfection)
/// 3. Foundation embedding (batch wiring/fitting foundation sheets onto disinfected frames)
class ProcessingRoomFramesScreen extends StatefulWidget {
  final HiveRepository repository;
  final int initialTabIndex;

  const ProcessingRoomFramesScreen({
    super.key,
    required this.repository,
    this.initialTabIndex = 0,
  });

  @override
  State<ProcessingRoomFramesScreen> createState() =>
      _ProcessingRoomFramesScreenState();
}

/// State managing NFC reader lifecycle, scanned UID batches across all three
/// workshop tabs, and form controllers for batch persistence.
class _ProcessingRoomFramesScreenState extends State<ProcessingRoomFramesScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final NfcFrameService _nfcService = NfcFrameService.instance;
  StreamSubscription<NfcTagReadEvent>? _tagSub;

  bool _nfcAvailable = false;
  bool _isReaderActive = false;
  String? _lastReadBanner;

  // --- Tab 1: Batch registration of new frames ---
  final List<String> _newBatchUids = <String>[];
  final TextEditingController _newHidCtrl = TextEditingController();
  final TextEditingController _newNotesCtrl = TextEditingController();
  String _newFunction = 'feszek';
  String _newSize = 'dadant';
  String _newStatus = 'raktar';
  DateTime _newCirculationDate = DateTime.now();
  bool _newOverwriteExisting = false;

  // --- Tab 2: Refurbishment (wax removal & disinfection) ---
  final List<String> _refurbBatchUids = <String>[];
  final TextEditingController _refurbHidCtrl = TextEditingController();
  final TextEditingController _refurbNotesCtrl = TextEditingController();
  DateTime _refurbDate = DateTime.now();
  String _disinfectionMethod = 'Lúgos főzés (NaOH) – műlép ki + fertőtlenítés';
  String _refurbNewStatus = 'kifozve';
  String _refurbNewFunction = '';

  static const List<String> _disinfectionOptions = [
    'Lúgos főzés (NaOH) – műlép ki + fertőtlenítés',
    'Gőzviaszolvasztás + fertőtlenítés',
    'Kaparás + perzselés (lángolás)',
    'Hideg fertőtlenítő áztatás (Hypo / Virkon)',
  ];

  // --- Tab 3: Foundation embedding ---
  final List<String> _foundBatchUids = <String>[];
  final TextEditingController _foundHidCtrl = TextEditingController();
  final TextEditingController _foundNotesCtrl = TextEditingController();
  DateTime _foundDate = DateTime.now();
  String _foundationType = 'Fészek műlép (vastag)';
  String _foundNewFunction = '';
  String _foundNewStatus = 'raktar';

  static const List<String> _foundationOptions = [
    'Fészek műlép (vastag)',
    'Méztéri műlép',
    'Extra vékony lépesméz műlép',
    'Hereépíttető műlép',
  ];

  @override
  void initState() {
    super.initState();
    // Clamp initialTabIndex to valid tab bounds [0, 2] and subscribe to NFC stream.
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 2),
    );
    _checkNfcAvailability();
    _tagSub = _nfcService.tagStream.listen(_handleIncomingTag);
  }

  /// Queries hardware NFC availability and updates [_nfcAvailable] to show/hide test buttons.
  Future<void> _checkNfcAvailability() async {
    final bool ok = await _nfcService.isNfcAvailable();
    if (mounted) {
      setState(() => _nfcAvailable = ok);
    }
  }

  @override
  void dispose() {
    // Cancel tag subscription and stop any active batch NFC session before disposing controllers.
    _tagSub?.cancel();
    if (_isReaderActive) {
      _nfcService.stopBatchSession();
    }
    _tabController.dispose();
    _newHidCtrl.dispose();
    _newNotesCtrl.dispose();
    _refurbHidCtrl.dispose();
    _refurbNotesCtrl.dispose();
    _foundHidCtrl.dispose();
    _foundNotesCtrl.dispose();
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

  /// Routes an incoming [NfcTagReadEvent] UID into the currently active tab's
  /// batch list and updates [_lastReadBanner] with registry lookup context.
  void _handleIncomingTag(NfcTagReadEvent event) {
    if (!mounted) return;
    final String uid = event.uid;
    final int tab = _tabController.index;

    setState(() {
      if (tab == 0) {
        // Tab 0: Add newly scanned UID for batch registration.
        if (!_newBatchUids.contains(uid)) {
          _newBatchUids.insert(0, uid);
          final existing = widget.repository.getFrameByUid(uid);
          _lastReadBanner = existing != null
              ? 'Már regisztrált: ${existing.code} ($uid)'
              : 'Új SLIX keret hozzáadva: $uid (${_newBatchUids.length} db)';
        } else {
          _lastReadBanner = 'Már a listában van: $uid';
        }
      } else if (tab == 1) {
        // Tab 1: Queue existing frame UID for refurbishment/disinfection.
        if (!_refurbBatchUids.contains(uid)) {
          _refurbBatchUids.insert(0, uid);
          final existing = widget.repository.getFrameByUid(uid);
          _lastReadBanner = existing != null
              ? 'Felújításra jelölve: ${existing.code} (${BeeFrame.functionLabel(existing.functionType)})'
              : 'Ismeretlen SLIX tag: $uid (előbb az Új fülön vedd fel)';
        } else {
          _lastReadBanner = 'Már a listában van: $uid';
        }
      } else {
        // Tab 2: Queue existing frame UID for foundation embedding.
        if (!_foundBatchUids.contains(uid)) {
          _foundBatchUids.insert(0, uid);
          final existing = widget.repository.getFrameByUid(uid);
          _lastReadBanner = existing != null
              ? 'Műlépezésre jelölve: ${existing.code} (${BeeFrame.functionLabel(existing.functionType)})'
              : 'Ismeretlen SLIX tag: $uid (előbb az Új fülön vedd fel)';
        } else {
          _lastReadBanner = 'Már a listában van: $uid';
        }
      }
    });
  }

  /// Returns the mutable UID list associated with the given [tab] index.
  List<String> _listForTab(int tab) {
    if (tab == 0) return _newBatchUids;
    if (tab == 1) return _refurbBatchUids;
    return _foundBatchUids;
  }

  /// Parses one or more whitespace/comma/semicolon-separated UIDs from the HID
  /// or manual text input, normalizes each SLIX UID, and inserts unique entries.
  void _submitHidUid(int tab) {
    final TextEditingController ctrl = tab == 0
        ? _newHidCtrl
        : (tab == 1 ? _refurbHidCtrl : _foundHidCtrl);
    final String raw = ctrl.text.trim();
    if (raw.isEmpty) return;

    final List<String> target = _listForTab(tab);
    final List<String> tokens = raw
        .split(RegExp(r'[\s,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    for (final token in tokens) {
      final String uid = NfcFrameService.normalizeSlixUid(token);
      if (uid.isNotEmpty && !target.contains(uid)) {
        target.insert(0, uid);
      }
    }
    ctrl.clear();
    setState(() {});
  }

  /// Generates simulated SLIX UIDs (for tab 0) or picks non-scrapped existing
  /// frame UIDs (for tabs 1–2) when native NFC hardware is unavailable.
  void _addSimulatedTags(int tab, int count) {
    final List<String> target = _listForTab(tab);
    setState(() {
      if (tab == 0) {
        for (int i = 0; i < count; i++) {
          final String uid = _nfcService.generateSimulatedSlixUid();
          if (!target.contains(uid)) {
            target.insert(0, uid);
          }
        }
      } else {
        final candidates = widget.repository.frames
            .where((f) => f.status != 'selejtezve')
            .map((f) => f.nfcUid)
            .where((u) => !target.contains(u))
            .take(count)
            .toList();
        for (final u in candidates) {
          target.insert(0, u);
        }
        if (candidates.isEmpty) {
          _lastReadBanner = 'Nincs több regisztrált keret a teszteléshez.';
        }
      }
    });
  }

  /// Formats a [DateTime] as `YYYY.MM.DD.` in local time.
  String _formatDate(DateTime? dt) {
    if (dt == null) return 'Nincs megadva';
    final d = dt.toLocal();
    return '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}.';
  }

  /// Opens a dark-themed date picker dialog starting at [initial].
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

  /// Registers all scanned UIDs in [_newBatchUids] as new SLIX frames and
  /// resets the batch form upon completion.
  void _saveNewFramesBatch() {
    if (_newBatchUids.isEmpty) return;
    final int saved = widget.repository.registerFramesBatch(
      nfcUids: List<String>.from(_newBatchUids),
      functionType: _newFunction,
      frameSize: _newSize,
      enteredCirculationAt: _newCirculationDate,
      status: _newStatus,
      tagType: 'SLIX',
      notes: _newNotesCtrl.text.trim(),
      sourceLabel: 'Feldolgozóhelyiség',
      overwriteExisting: _newOverwriteExisting,
    );

    setState(() {
      _newBatchUids.clear();
      _newNotesCtrl.clear();
      _lastReadBanner = null;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved > 0
              ? '$saved db új SLIX keret rögzítve (${BeeFrame.functionLabel(_newFunction)}).'
              : 'Nem történt mentés (a beolvasott tagek már regisztrálva voltak).',
        ),
        backgroundColor: saved > 0 ? Colors.teal.shade700 : Colors.orange.shade800,
      ),
    );
  }

  /// Records refurbishment/disinfection details for all frames in [_refurbBatchUids].
  void _saveRefurbishBatch() {
    if (_refurbBatchUids.isEmpty) return;
    final int updated = widget.repository.refurbishFramesBatch(
      nfcUids: List<String>.from(_refurbBatchUids),
      refurbishedAt: _refurbDate,
      disinfectionMethod: _disinfectionMethod,
      newFunctionType: _refurbNewFunction.isEmpty ? null : _refurbNewFunction,
      newStatus: _refurbNewStatus,
      sourceLabel: 'Feldolgozóhelyiség',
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
              ? '$updated db keret felújítása (műlép ki, fertőtlenítés) rögzítve.'
              : 'Egyetlen beolvasott SLIX tag sem található a regisztrált keretek között.',
        ),
        backgroundColor: updated > 0
            ? Colors.teal.shade700
            : Colors.orange.shade800,
      ),
    );
  }

  /// Records wax foundation application details for all frames in [_foundBatchUids].
  void _saveFoundationBatch() {
    if (_foundBatchUids.isEmpty) return;
    final int updated = widget.repository.applyFoundationFramesBatch(
      nfcUids: List<String>.from(_foundBatchUids),
      foundationAt: _foundDate,
      foundationType: _foundationType,
      newFunctionType: _foundNewFunction.isEmpty ? null : _foundNewFunction,
      newStatus: _foundNewStatus,
      sourceLabel: 'Feldolgozóhelyiség',
      notes: _foundNotesCtrl.text.trim(),
    );

    setState(() {
      _foundBatchUids.clear();
      _foundNotesCtrl.clear();
      _lastReadBanner = null;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          updated > 0
              ? '$updated db keret műlépezése rögzítve ($_foundationType).'
              : 'Egyetlen beolvasott SLIX tag sem található a regisztrált keretek között.',
        ),
        backgroundColor: updated > 0
            ? Colors.teal.shade700
            : Colors.orange.shade800,
      ),
    );
  }

  /// Builds the shared SLIX NFC scanner card with start/stop control, last-read
  /// banner, HID/manual UID input, simulated test buttons, and optional quick action.
  Widget _buildScannerBox({
    required int tabIndex,
    required TextEditingController hidCtrl,
    required List<String> uids,
    Widget? extraQuickButton,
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
                  'SLIX (ISO 15693) Csoportos Olvasó',
                  maxLines: 1,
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
                  '${uids.length} db',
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
                    ? 'SLIX Olvasás Leállítása'
                    : 'SLIX Csoportos Olvasás Indítása',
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
                  onSubmitted: (_) => _submitHidUid(tabIndex),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'UID hozzáadása',
                style: IconButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                ),
                onPressed: () => _submitHidUid(tabIndex),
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
                  onPressed: () => _addSimulatedTags(tabIndex, 1),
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
                  onPressed: () => _addSimulatedTags(tabIndex, 10),
                  icon: const Icon(Icons.layers, size: 14),
                  label: const Text(
                    '+10 SLIX teszt',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ?extraQuickButton,
            ],
          ),
        ],
      ),
    );
  }

  /// Builds the scanned UID preview list: compact chips on the New tab or
  /// detailed frame status cards on the Refurbishment and Foundation tabs.
  Widget _buildScannedFramesPreview(List<String> uids, {required bool isNewTab}) {
    if (uids.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Beolvasott SLIX keretek (${uids.length} db)',
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
              ),
            ),
            TextButton(
              onPressed: () => setState(() => uids.clear()),
              child: const Text(
                'Lista törlése',
                style: TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          ],
        ),
        if (isNewTab)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: uids.map((uid) {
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
                onDeleted: () => setState(() => uids.remove(uid)),
              );
            }).toList(),
          )
        else
          ...uids.map((uid) {
            final BeeFrame? f = widget.repository.getFrameByUid(uid);
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF141428),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: f != null
                      ? Colors.tealAccent.withAlpha(90)
                      : Colors.redAccent,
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
                              ? 'SLIX: $uid • Állapot: ${BeeFrame.statusLabel(f.status)} • Utolsó kifőzés: ${_formatDate(f.lastRefurbishedAt)}'
                              : 'Előbb az Új fülön vedd fel ezt a keretet.',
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
                    icon: const Icon(
                      Icons.close,
                      color: Colors.white54,
                      size: 18,
                    ),
                    onPressed: () => setState(() => uids.remove(uid)),
                  ),
                ],
              ),
            );
          }),
        const SizedBox(height: 12),
      ],
    );
  }

  /// Builds Tab 1: Batch registration of newly tagged SLIX frames.
  Widget _buildNewTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildScannerBox(
          tabIndex: 0,
          hidCtrl: _newHidCtrl,
          uids: _newBatchUids,
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withAlpha(90)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.add_card, color: Colors.amberAccent, size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Új keretek adatai (pl. Fészek, Méztér, Lépesméz-keret)',
                      style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _newFunction,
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
                  if (v != null) setState(() => _newFunction = v);
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _newSize,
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
                        if (v != null) setState(() => _newSize = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _newStatus,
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
                        if (v != null) setState(() => _newStatus = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white24),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
                onPressed: () async {
                  final picked = await _pickDate(_newCirculationDate);
                  if (picked != null && mounted) {
                    setState(() => _newCirculationDate = picked);
                  }
                },
                icon: const Icon(Icons.calendar_today, size: 15),
                label: Text(
                  'Körforgásba lépés dátuma: ${_formatDate(_newCirculationDate)}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _newNotesCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: 'Megjegyzés (opcionális, pl. drótozott, új léc)',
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
                  value: _newOverwriteExisting,
                  onChanged: (v) => setState(() => _newOverwriteExisting = v),
                ),
              ),
            ],
          ),
        ),
        _buildScannedFramesPreview(_newBatchUids, isNewTab: true),
        const SizedBox(height: 14),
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
            onPressed: _newBatchUids.isEmpty ? null : _saveNewFramesBatch,
            icon: const Icon(Icons.save_alt, size: 20),
            label: Text(
              'Új Keretek Mentése (${_newBatchUids.length} db)',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  /// Builds Tab 2: Batch refurbishment (wax melting and disinfection) for existing frames.
  Widget _buildRefurbishTab() {
    final int dueCount = widget.repository.framesDueForRefurbishmentCount;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildScannerBox(
          tabIndex: 1,
          hidCtrl: _refurbHidCtrl,
          uids: _refurbBatchUids,
          extraQuickButton: dueCount > 0
              ? OutlinedButton.icon(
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
                    'Esedékesek betöltése ($dueCount db)',
                    style: const TextStyle(fontSize: 11),
                  ),
                )
              : null,
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.orangeAccent.withAlpha(110)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.local_fire_department,
                    color: Colors.orangeAccent,
                    size: 19,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Felújítás (régi műlép ki, fertőtlenítés)',
                      style: TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _disinfectionMethod,
                dropdownColor: const Color(0xFF0F172A),
                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                decoration: InputDecoration(
                  labelText: 'Viaszeltávolítás & Fertőtlenítés módja',
                  labelStyle: const TextStyle(color: Colors.orangeAccent),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                items: _disinfectionOptions
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text(m, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _disinfectionMethod = v);
                },
              ),
              const SizedBox(height: 10),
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
                icon: const Icon(Icons.calendar_today, size: 15),
                label: Text(
                  'Felújítás / Fertőtlenítés dátuma: ${_formatDate(_refurbDate)}',
                  style: const TextStyle(
                    fontSize: 12,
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
                        labelText: 'Állapot utána',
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
                  labelText: 'Megjegyzés (opcionális, pl. drótfeszítés kész)',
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
        _buildScannedFramesPreview(_refurbBatchUids, isNewTab: false),
        const SizedBox(height: 14),
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orangeAccent,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: _refurbBatchUids.isEmpty ? null : _saveRefurbishBatch,
            icon: const Icon(Icons.local_fire_department, size: 20),
            label: Text(
              'Felújítás & Fertőtlenítés Mentése (${_refurbBatchUids.length} db)',
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  /// Builds Tab 3: Batch wax foundation embedding for cleaned/disinfected frames.
  Widget _buildFoundationTab() {
    final int disinfectedCount = widget.repository.frames
        .where((f) => f.status == 'kifozve')
        .length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildScannerBox(
          tabIndex: 2,
          hidCtrl: _foundHidCtrl,
          uids: _foundBatchUids,
          extraQuickButton: disinfectedCount > 0
              ? OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.tealAccent,
                    side: const BorderSide(color: Colors.tealAccent),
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
                        if (f.status == 'kifozve' &&
                            !_foundBatchUids.contains(f.nfcUid)) {
                          _foundBatchUids.add(f.nfcUid);
                        }
                      }
                    });
                  },
                  icon: const Icon(Icons.grid_on, size: 14),
                  label: Text(
                    'Kifőzöttek betöltése ($disinfectedCount db)',
                    style: const TextStyle(fontSize: 11),
                  ),
                )
              : null,
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.tealAccent.withAlpha(110)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.grid_on, color: Colors.tealAccent, size: 19),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Műlépezés rögzítése',
                      style: TextStyle(
                        color: Colors.tealAccent,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _foundationType,
                dropdownColor: const Color(0xFF0F172A),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Beépített műlép típusa',
                  labelStyle: const TextStyle(color: Colors.tealAccent),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                items: _foundationOptions
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text(m, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _foundationType = v);
                },
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.amberAccent,
                  side: const BorderSide(color: Colors.amberAccent),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
                onPressed: () async {
                  final picked = await _pickDate(_foundDate);
                  if (picked != null && mounted) {
                    setState(() => _foundDate = picked);
                  }
                },
                icon: const Icon(Icons.calendar_today, size: 15),
                label: Text(
                  'Műlépezés dátuma: ${_formatDate(_foundDate)}',
                  style: const TextStyle(
                    fontSize: 12,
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
                      initialValue: _foundNewFunction,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Cél funkció',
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
                        if (v != null) setState(() => _foundNewFunction = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _foundNewStatus,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Állapot utána',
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
                        if (v != null) setState(() => _foundNewStatus = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _foundNotesCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: 'Megjegyzés (opcionális, pl. saját viaszból öntött)',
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
        _buildScannedFramesPreview(_foundBatchUids, isNewTab: false),
        const SizedBox(height: 14),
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
            onPressed: _foundBatchUids.isEmpty ? null : _saveFoundationBatch,
            icon: const Icon(Icons.grid_on, size: 20),
            label: Text(
              'Műlépezés Mentése (${_foundBatchUids.length} db)',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141428),
        foregroundColor: Colors.amberAccent,
        title: const Row(
          children: [
            Icon(Icons.nfc, color: Colors.amberAccent, size: 21),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Keretműhely (SLIX NFC)',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          // Shortcut to the full frame inventory and lifecycle management screen.
          IconButton(
            icon: const Icon(Icons.inventory_2, color: Colors.tealAccent),
            tooltip: 'Teljes keretkészlet',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => FrameManagementScreen(
                    repository: widget.repository,
                    initialTabIndex: 2,
                    sourceLabel: 'Feldolgozóhelyiség',
                  ),
                ),
              );
            },
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.amberAccent,
          labelColor: Colors.amberAccent,
          unselectedLabelColor: Colors.white60,
          tabs: const [
            Tab(icon: Icon(Icons.add_card, size: 18), text: 'Új'),
            Tab(
              icon: Icon(Icons.local_fire_department, size: 18),
              text: 'Felújítás',
            ),
            Tab(icon: Icon(Icons.grid_on, size: 18), text: 'Műlépezés'),
          ],
        ),
      ),
      body: SafeArea(
        // Rebuild tab views dynamically when repository frame data updates.
        child: ListenableBuilder(
          listenable: widget.repository,
          builder: (context, _) {
            return TabBarView(
              controller: _tabController,
              children: [
                _buildNewTab(),
                _buildRefurbishTab(),
                _buildFoundationTab(),
              ],
            );
          },
        ),
      ),
    );
  }
}
