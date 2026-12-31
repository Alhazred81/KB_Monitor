// Processing Room Screen:
// Main honey house workflow screen with four tabs: extraction & weighing,
// honey drums/buckets with scale simulation, bottling/jar filling, and
// wax/frame workshop shortcuts. UI and dialog helpers live in part files.

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/scan_input_validator.dart';
import '../widgets/safe_camera_controller.dart';
import 'frame_management_screen.dart';
import 'processing_room_frames_screen.dart';

part 'processing_room_dialogs_part.dart';
part 'processing_room_tabs_part.dart';

/// Represents a bulk honey storage vessel (barrel or bucket) along with
/// quality metrics and live scale placement state.
class HoneyContainer {
  final String id;
  String type;
  String honeyType;
  double tareWeightKg;
  double currentNetWeightKg;
  double maxCapacityKg;
  double avgMoisture;
  double avgSugarBrix;
  String tasteRating;
  String consistencyRating;
  String batchCode;
  String status;

  // Scale-placement and live gross reading fields for ESP32-S3 scale workflow.
  bool isPlacedOnScale;
  double currentLiveGrossKg;

  HoneyContainer({
    required this.id,
    required this.type,
    required this.honeyType,
    required this.tareWeightKg,
    required this.currentNetWeightKg,
    required this.maxCapacityKg,
    required this.avgMoisture,
    this.avgSugarBrix = 81.0,
    this.tasteRating = '0',
    this.consistencyRating = '0',
    required this.batchCode,
    this.status = 'Töltés alatt',
    this.isPlacedOnScale = false,
    this.currentLiveGrossKg = 0.0,
  });

  /// Serializes this container for persistence in [HiveRepository].
  Map<String, dynamic> toJson() => {
    'id': id,
    'container_type': type,
    'honey_type': honeyType,
    'tare_kg': tareWeightKg,
    'net_kg': currentNetWeightKg,
    'max_capacity_kg': maxCapacityKg,
    'avg_moisture': avgMoisture,
    'avg_sugar_brix': avgSugarBrix,
    'taste_rating': tasteRating,
    'consistency_rating': consistencyRating,
    'batch_code': batchCode,
    'status': status,
  };

  /// Reconstructs a [HoneyContainer] from repository JSON, deriving default Brix
  /// from moisture if absent.
  factory HoneyContainer.fromJson(Map<String, dynamic> json) {
    final double tare = (json['tare_kg'] as num?)?.toDouble() ?? 1.1;
    final double net = (json['net_kg'] as num?)?.toDouble() ?? 0.0;
    final double moisture = (json['avg_moisture'] as num?)?.toDouble() ?? 17.0;
    final double defaultSugar = double.parse(
      (100.0 - moisture).clamp(60.0, 90.0).toStringAsFixed(1),
    );
    return HoneyContainer(
      id: (json['id'] ?? '').toString(),
      type: (json['container_type'] ?? '20L Vödör (28 kg)').toString(),
      honeyType: (json['honey_type'] ?? 'Vegyes virágméz').toString(),
      tareWeightKg: tare,
      currentNetWeightKg: net,
      maxCapacityKg: (json['max_capacity_kg'] as num?)?.toDouble() ?? 28.0,
      avgMoisture: moisture,
      avgSugarBrix:
          (json['avg_sugar_brix'] as num?)?.toDouble() ?? defaultSugar,
      tasteRating: (json['taste_rating'] ?? '0').toString(),
      consistencyRating: (json['consistency_rating'] ?? '0').toString(),
      batchCode: (json['batch_code'] ?? '').toString(),
      status: (json['status'] ?? 'Töltés alatt').toString(),
      isPlacedOnScale: false,
      currentLiveGrossKg: tare + net,
    );
  }
}

/// Immutable log entry for a single honey super extraction and quality grading event.
class ExtractionRecord {
  final DateTime timestamp;
  final String boxCode;
  final String hiveName;
  final String honeyType;
  final double grossKg;
  final double tareKg;
  final double moisture;
  final double sugarBrix;
  final String tasteRating;
  final String consistencyRating;
  final String cappingLook;
  final String consistency;
  final String tasteNotes;
  final String targetContainerId;

  ExtractionRecord({
    required this.timestamp,
    required this.boxCode,
    required this.hiveName,
    required this.honeyType,
    required this.grossKg,
    required this.tareKg,
    required this.moisture,
    this.sugarBrix = 81.0,
    this.tasteRating = '0',
    this.consistencyRating = '0',
    required this.cappingLook,
    required this.consistency,
    required this.tasteNotes,
    required this.targetContainerId,
  });

  /// Net extracted honey weight in kilograms (`grossKg - tareKg`, clamped >= 0).
  double get netKg => (grossKg - tareKg).clamp(0.0, 999.0);
}

/// Immutable log entry for jarring/bottling honey drawn from a bulk container.
class BottlingRecord {
  final DateTime timestamp;
  final String sourceContainerId;
  final String honeyType;
  final String jarSizeLabel;
  final double jarWeightKg;
  final int count;
  final String lotNumber;

  BottlingRecord({
    required this.timestamp,
    required this.sourceContainerId,
    required this.honeyType,
    required this.jarSizeLabel,
    required this.jarWeightKg,
    required this.count,
    required this.lotNumber,
  });

  /// Total honey weight bottled in kilograms.
  double get totalKg => jarWeightKg * count;
}

/// Four-tab honey processing workspace (extraction, containers, bottling, and wax/frames).
class ProcessingRoomScreen extends StatefulWidget {
  final HiveRepository repository;

  const ProcessingRoomScreen({super.key, required this.repository});

  @override
  State<ProcessingRoomScreen> createState() => _ProcessingRoomScreenState();
}

/// State holding extraction form controllers, container inventory, bottling inputs,
/// and wax stock counters; tab UI and dialog builders are split into part files.
class _ProcessingRoomScreenState extends State<ProcessingRoomScreen>
    with SingleTickerProviderStateMixin {
  /// Exposes `setState` to extension methods in `part` files.
  void _runSetState(VoidCallback fn) => setState(fn);
  late TabController _tabController;

  BoxElement? _selectedBox;
  HiveData? _parentHive;

  final TextEditingController _boxCodeCtrl = TextEditingController();
  final TextEditingController _grossWeightCtrl = TextEditingController(
    text: '16.4',
  );
  final TextEditingController _tareWeightCtrl = TextEditingController(
    text: '4.2',
  );
  final TextEditingController _moistureCtrl = TextEditingController(
    text: '17.2',
  );
  final TextEditingController _sugarCtrl = TextEditingController(
    text: '81.2',
  );
  final TextEditingController _tasteCtrl = TextEditingController();

  static const List<String> _ratingScale = ['--', '-', '0', '+', '++'];

  String _selectedHoneyType = 'Akácméz';
  final String _selectedCappingLook = 'Száraz (fehér, légbuborékos)';
  final double _cappingPercent = 90.0;
  final String _selectedConsistency = 'Sűrűn folyó';
  final String _selectedTasteProfile = 'Tiszta, fajtajelleges';
  String _selectedTasteRating = '0';
  String _selectedConsistencyRating = '0';
  String _selectedTargetContainerId = 'C_0000001';

  List<String> get _honeyTypes => widget.repository.honeyTypes;

  final List<String> _cappingOptions = [
    'Száraz (fehér, légbuborékos)',
    'Nedves (zsíros fényű, mézre tapadó)',
    'Vegyes fedelezés',
    'Részben fedetlen (friss hordás)',
  ];

  final List<String> _consistencyOptions = [
    'Sűrűn folyó',
    'Víztiszta, hígabb',
    'Enyhén opálos / szemcsésedő',
    'Krémes / finomkristályos',
    'Kocsonyás (tixotróp)',
  ];

  final List<String> _tasteOptions = [
    'Tiszta, fajtajelleges',
    'Enyhe, lágy zamatú',
    'Karakteres, fűszeres / mentolos',
    'Karamellás / malátás utóíz',
    'Idegen szag/íz (elkülönítendő)',
  ];

  final List<ExtractionRecord> _extractionHistory = [];

  // Default seed list of bulk honey containers with scale-simulation fields.
  final List<HoneyContainer> _containers = [
    HoneyContainer(
      id: 'C_0000001',
      type: '200L Hordó (300 kg)',
      honeyType: 'Akácméz',
      tareWeightKg: 18.5,
      currentNetWeightKg: 142.0,
      maxCapacityKg: 300.0,
      avgMoisture: 17.1,
      batchCode: 'LOT-2026-AKAC-01',
      status: 'Töltés alatt',
      isPlacedOnScale: false,
      currentLiveGrossKg: 18.5,
    ),
    HoneyContainer(
      id: 'C_0000002',
      type: '20L Vödör (28 kg)',
      honeyType: 'Repceméz',
      tareWeightKg: 1.1,
      currentNetWeightKg: 27.5,
      maxCapacityKg: 28.0,
      avgMoisture: 17.6,
      batchCode: 'LOT-2026-REP-01',
      status: 'Krémesítés',
      isPlacedOnScale: false,
      currentLiveGrossKg: 1.1,
    ),
  ];

  String _bottlingSourceId = 'C_0000001';
  String _selectedJarLabel = '1000 g (720 ml OMME üveg)';
  final TextEditingController _jarCountCtrl = TextEditingController(text: '24');
  final TextEditingController _lotCtrl = TextEditingController(
    text: 'LOT-2026-AKAC-01',
  );
  final List<BottlingRecord> _bottlingHistory = [];

  final Map<String, double> _jarSizes = {
    '1000 g (720 ml OMME üveg)': 1.0,
    '500 g (370 ml OMME üveg)': 0.5,
    '250 g (212 ml üveg)': 0.25,
    '120 g (Kóstoló / Maci)': 0.12,
    '400 g (Lépesméz tálca)': 0.4,
  };

  final double _cleanWaxKg = 18.5;
  double _cappingWaxKg = 6.2;
  final int _foundationSheetsDadant = 140;
  final int _foundationSheetsHalf = 210;
  final int _readyFramesDadant = 35;
  final int _readyFramesHalf = 60;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _hydrateFromRepository();
    widget.repository.addListener(_onRepositoryChanged);
  }

  /// Triggers a UI rebuild when repository state updates (e.g., frame or container changes).
  void _onRepositoryChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// Populates [_containers], [_extractionHistory], and [_bottlingHistory] from
  /// persisted repository containers and history log entries.
  void _hydrateFromRepository() {
    // Merge saved container records over defaults by matching container ID.
    for (final raw in widget.repository.honeyContainers) {
      final parsed = HoneyContainer.fromJson(raw);
      if (parsed.id.isEmpty) continue;
      final idx = _containers.indexWhere((c) => c.id == parsed.id);
      if (idx >= 0) {
        _containers[idx] = parsed;
      } else {
        _containers.add(parsed);
      }
    }
    if (_containers.isNotEmpty) {
      _selectedTargetContainerId = _containers.first.id;
      _bottlingSourceId = _containers.first.id;
    }

    // Reconstruct extraction and bottling history entries from repository logs.
    for (final log in widget.repository.historyLogs) {
      final meta = log.metadata;
      if (log.eventType == 'pergetes' &&
          meta != null &&
          meta['box_code'] != null) {
        _extractionHistory.add(
          ExtractionRecord(
            timestamp: log.createdAt,
            boxCode: meta['box_code'].toString(),
            hiveName: (meta['hive_name'] ?? 'Kaptár').toString(),
            honeyType: (meta['honey_type'] ?? 'Vegyes virágméz').toString(),
            grossKg: (meta['gross_kg'] as num?)?.toDouble() ?? 0.0,
            tareKg: (meta['tare_kg'] as num?)?.toDouble() ?? 0.0,
            moisture: (meta['moisture'] as num?)?.toDouble() ?? 17.0,
            sugarBrix: (meta['sugar_brix'] as num?)?.toDouble() ?? 81.0,
            tasteRating: (meta['taste_rating'] ?? '0').toString(),
            consistencyRating: (meta['consistency_rating'] ?? '0').toString(),
            cappingLook: 'Naplózott pergetés',
            consistency: 'Normál',
            tasteNotes: '',
            targetContainerId:
                (meta['target_container_id'] ?? 'C_0000001').toString(),
          ),
        );
      } else if (log.eventType == 'kiszereles' &&
          meta != null &&
          meta['source_container_id'] != null) {
        final int cnt = (meta['count'] as num?)?.toInt() ?? 1;
        final double totalKg = (meta['total_kg'] as num?)?.toDouble() ?? 1.0;
        _bottlingHistory.add(
          BottlingRecord(
            timestamp: log.createdAt,
            sourceContainerId: meta['source_container_id'].toString(),
            honeyType: (meta['honey_type'] ?? 'Vegyes virágméz').toString(),
            jarSizeLabel: (meta['jar_size'] ?? '1000 g').toString(),
            jarWeightKg: cnt > 0 ? totalKg / cnt : 1.0,
            count: cnt,
            lotNumber: (meta['lot_number'] ?? '').toString(),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    widget.repository.removeListener(_onRepositoryChanged);
    _tabController.dispose();
    _boxCodeCtrl.dispose();
    _grossWeightCtrl.dispose();
    _tareWeightCtrl.dispose();
    _moistureCtrl.dispose();
    _sugarCtrl.dispose();
    _tasteCtrl.dispose();
    _jarCountCtrl.dispose();
    _lotCtrl.dispose();
    super.dispose();
  }

  /// Looks up a honey super by primary or secondary QR/NFC [code], blocking
  /// extraction with a quarantine warning if the box or its parent hive is quarantined.
  void _searchBoxByCode(String code) {
    final clean = code.trim().toUpperCase();
    if (clean.isEmpty) return;

    BoxElement? foundBox;
    HiveData? foundHive;

    // Search all hives and boxes for a matching primary or secondary asset code.
    for (final hive in widget.repository.hives) {
      for (final box in hive.boxes) {
        if (box.code.toUpperCase() == clean ||
            box.secondaryCode?.toUpperCase() == clean) {
          foundBox = box;
          foundHive = hive;
          break;
        }
      }
      if (foundBox != null) break;
    }

    // Enforce AFB quarantine block: reject any box belonging to a quarantined hive/tower.
    if (foundHive != null && (foundHive.isQuarantined || foundBox?.isQuarantined == true)) {
      final HiveData quarantinedHive = foundHive;
      final String quarantinedBoxName = foundBox?.name ?? clean;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.redAccent, width: 2),
          ),
          title: const Row(
            children: [
              Icon(Icons.warning, color: Colors.redAccent, size: 28),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'ZÁRLAT / FERTŐZÖTT FIÓK!',
                  style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
            ],
          ),
          content: Text(
            'FIGYELEM! A(z) "$quarantinedBoxName" fiók a(z) "${quarantinedHive.name}" kaptárból származik, '
            'amely NYÚLÓS KÖLTÉSROTHADÁS miatt hatósági zárlat alatt áll!\n\n'
            'A TELJES TORONY fertőzöttnek minősül. SZIGORÚAN TILOS a feldolgozóban megnyitni vagy kipergetni, '
            'mert a baktériumspórák az egész méhészet eszközeit és mézkészletét megfertőzik!',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Megértettem (Zárolva)', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
      setState(() {
        _boxCodeCtrl.clear();
        _selectedBox = null;
        _parentHive = null;
      });
      return;
    }

    setState(() {
      _boxCodeCtrl.text = clean;
      _selectedBox =
          foundBox ??
          BoxElement(
            name: 'Méztér ($clean)',
            code: clean,
            type: 'honey',
            size: '1/2 dadant',
            status: 'green',
          );
      _parentHive = foundHive;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          foundHive != null
              ? 'Azonosítva: ${foundBox!.name} – Kaptár: ${foundHive.name}'
              : 'Kód betöltve ($clean) – Nem található aktív kaptáron.',
        ),
        backgroundColor: foundHive != null
            ? Colors.green.shade700
            : Colors.orange.shade800,
      ),
    );
  }

  /// Populates the box code and gross/tare weight fields with a mock Raspberry Pi scale read.
  void _simulateRaspberryPiScaleRead() {
    final String mockCode = 'B_0000014';
    _searchBoxByCode(mockCode);
    setState(() {
      _grossWeightCtrl.text = '17.8';
      _tareWeightCtrl.text = '4.2';
    });
  }

  /// Simulates placing/removing a honey [container] on the ESP32-S3 scale:
  /// placement starts silent filling; removal finalizes and logs the added net weight.
  void _toggleContainerScaleSimulation(HoneyContainer container) {
    setState(() {
      if (!container.isPlacedOnScale) {
        // Step 1: Place container on scale -> identify via QR and enter quiet fill mode.
        container.isPlacedOnScale = true;
        // Simulate +15.0 kg of honey flowing into the container while on the scale.
        container.currentLiveGrossKg =
            container.tareWeightKg + container.currentNetWeightKg + 15.0;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Hordó (${container.id}) a mérlegen. Töltés folyamatban (csendes mód)...',
            ),
            backgroundColor: Colors.teal.shade700,
          ),
        );
      } else {
        // Step 2: Lift container off scale -> commit final net weight and log history event.
        final double finalNet =
            (container.currentLiveGrossKg - container.tareWeightKg).clamp(
              0.0,
              container.maxCapacityKg,
            );
        final double addedNet = (finalNet - container.currentNetWeightKg).clamp(
          0.0,
          999.0,
        );
        container.currentNetWeightKg = finalNet;
        container.isPlacedOnScale = false;
        widget.repository.upsertHoneyContainer(container.toJson());

        widget.repository.logHistoryEvent(
          'PROCESSING_ROOM',
          'hordo_merlegeles',
          'Hordó (${container.id} - ${container.honeyType}) mérlegről levéve: +${addedNet.toStringAsFixed(1)} kg betöltve (Összes nettó: ${finalNet.toStringAsFixed(1)} kg).',
          metadata: {
            'container_id': container.id,
            'honey_type': container.honeyType,
            'added_net_kg': addedNet,
            'final_net_kg': finalNet,
            'batch_code': container.batchCode,
          },
        );

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Hordó leveve! Véglegesítve: +${addedNet.toStringAsFixed(1)} kg betöltve (Összesen: ${finalNet.toStringAsFixed(1)} kg) a(z) ${container.id} hordóban.',
            ),
            backgroundColor: Colors.green.shade700,
          ),
        );
      }
    });
  }

  /// Validates weights and quarantine status, records an extraction & grading entry,
  /// updates the target container's weighted averages, and increments capping wax stock.
  void _saveExtraction() {
    final String code = _boxCodeCtrl.text.trim().isEmpty
        ? (_selectedBox?.code ?? 'B_ISMERETLEN')
        : _boxCodeCtrl.text.trim().toUpperCase();

    final double gross =
        double.tryParse(_grossWeightCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final double tare =
        double.tryParse(_tareWeightCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final double moisture =
        double.tryParse(_moistureCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final double sugarBrix =
        double.tryParse(_sugarCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final double net = (gross - tare).clamp(0.0, 999.0);

    if (net <= 0) return;

    // Guard against extracting from a quarantined hive or box.
    if (_parentHive?.isQuarantined == true || _selectedBox?.isQuarantined == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hiba: Nyúlós költésrothadás zárlat alatti toronyból tilos mézet pergetni!'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final HiveData? extractedHive = _parentHive;
    final record = ExtractionRecord(
      timestamp: DateTime.now(),
      boxCode: code,
      hiveName: extractedHive?.name ?? 'Központi / Tartalék',
      honeyType: _selectedHoneyType,
      grossKg: gross,
      tareKg: tare,
      moisture: moisture,
      sugarBrix: sugarBrix,
      tasteRating: _selectedTasteRating,
      consistencyRating: _selectedConsistencyRating,
      cappingLook: '$_selectedCappingLook (${_cappingPercent.round()}%)',
      consistency: _selectedConsistency,
      tasteNotes: _tasteCtrl.text.trim().isEmpty
          ? _selectedTasteProfile
          : '$_selectedTasteProfile – ${_tasteCtrl.text.trim()}',
      targetContainerId: _selectedTargetContainerId,
    );

    // Persist the extraction event to the repository audit log.
    HiveRepository.instance.logHistoryEvent(
      extractedHive?.id ?? 'PROCESSING_ROOM',
      'pergetes',
      'Mézpergetés rögzítve ($code): ${net.toStringAsFixed(1)} kg $_selectedHoneyType '
      '(Víz: ${moisture.toStringAsFixed(1)}%, Cukor: ${sugarBrix.toStringAsFixed(1)} °Brix, '
      'Íz: $_selectedTasteRating, Állag: $_selectedConsistencyRating, tároló: $_selectedTargetContainerId).',
      metadata: {
        'box_code': code,
        'hive_name': record.hiveName,
        'honey_type': _selectedHoneyType,
        'gross_kg': gross,
        'tare_kg': tare,
        'net_kg': net,
        'moisture': moisture,
        'sugar_brix': sugarBrix,
        'taste_rating': _selectedTasteRating,
        'consistency_rating': _selectedConsistencyRating,
        'target_container_id': _selectedTargetContainerId,
      },
    );

    setState(() {
      _extractionHistory.insert(0, record);

      // Update target container's net weight and weighted-average moisture/Brix.
      final containerIdx = _containers.indexWhere(
        (c) => c.id == _selectedTargetContainerId,
      );
      if (containerIdx != -1) {
        final c = _containers[containerIdx];
        final totalOldMoisture = c.currentNetWeightKg * c.avgMoisture;
        final totalOldSugar = c.currentNetWeightKg * c.avgSugarBrix;
        final newTotalWeight = c.currentNetWeightKg + net;
        if (newTotalWeight > 0) {
          c.avgMoisture = double.parse(
            ((totalOldMoisture + (net * moisture)) / newTotalWeight)
                .toStringAsFixed(1),
          );
          if (sugarBrix > 0) {
            c.avgSugarBrix = double.parse(
              ((totalOldSugar + (net * sugarBrix)) / newTotalWeight)
                  .toStringAsFixed(1),
            );
          }
        }
        c.tasteRating = _selectedTasteRating;
        c.consistencyRating = _selectedConsistencyRating;
        c.currentNetWeightKg = double.parse(newTotalWeight.toStringAsFixed(1));
        c.honeyType = _selectedHoneyType;
        widget.repository.upsertHoneyContainer(c.toJson());
      }

      // Estimate ~1.5% capping wax yield from extracted net honey weight.
      _cappingWaxKg = double.parse(
        (_cappingWaxKg + (net * 0.015)).toStringAsFixed(2),
      );

      // Reset current box selection and input fields for the next super.
      _selectedBox = null;
      _parentHive = null;
      _boxCodeCtrl.clear();
      _tasteCtrl.clear();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Pergetés és mézminősítés rögzítve (${net.toStringAsFixed(1)} kg • Víz: ${moisture.toStringAsFixed(1)}% • Cukor: ${sugarBrix.toStringAsFixed(1)} °Brix • Íz: $_selectedTasteRating • Állag: $_selectedConsistencyRating).',
        ),
        backgroundColor: Colors.green.shade700,
      ),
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
            Icon(Icons.factory, color: Colors.amberAccent, size: 20),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Feldolgozóhelyiség',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          // Shortcut to the SLIX NFC frame workshop when frame management is enabled.
          if (widget.repository.frameManagementEnabled)
            IconButton(
              icon: const Icon(Icons.nfc, color: Colors.tealAccent),
              tooltip: 'Keretműhely (Új / Felújítás / Műlépezés)',
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ProcessingRoomFramesScreen(
                      repository: widget.repository,
                      initialTabIndex: 0,
                    ),
                  ),
                );
              },
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          indicatorColor: Colors.amberAccent,
          labelColor: Colors.amberAccent,
          unselectedLabelColor: Colors.white60,
          tabs: const [
            Tab(icon: Icon(Icons.scale, size: 18), text: 'Pergetés & Mérleg'),
            Tab(
              icon: Icon(Icons.oil_barrel, size: 18),
              text: 'Hordók & Vödrök',
            ),
            Tab(icon: Icon(Icons.storefront, size: 18), text: 'Üvegezés'),
            Tab(icon: Icon(Icons.grid_on, size: 18), text: 'Műlépezés & Viasz'),
          ],
        ),
      ),
      body: SafeArea(
        child: TabBarView(
          controller: _tabController,
          children: [
            _buildExtractionTab(),
            _buildContainersTab(),
            _buildBottlingTab(),
            _buildWaxAndFramesTab(),
          ],
        ),
      ),
    );
  }
}
