import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/scan_input_validator.dart';
import '../widgets/safe_camera_controller.dart';
import 'frame_management_screen.dart';
import 'processing_room_frames_screen.dart';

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

  // --- ÚJ: Mérleg és leemelés alapú állapotok ---
  bool isPlacedOnScale; // Rajta van-e a mérlegen?
  double currentLiveGrossKg; // Aktuális élő bruttó súly a mérlegről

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

  double get netKg => (grossKg - tareKg).clamp(0.0, 999.0);
}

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

  double get totalKg => jarWeightKg * count;
}

class ProcessingRoomScreen extends StatefulWidget {
  final HiveRepository repository;

  const ProcessingRoomScreen({super.key, required this.repository});

  @override
  State<ProcessingRoomScreen> createState() => _ProcessingRoomScreenState();
}

class _ProcessingRoomScreenState extends State<ProcessingRoomScreen>
    with SingleTickerProviderStateMixin {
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

  // --- HORDÓK LISTÁJA A MÉRLEG ADATOKKAL ---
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

  void _onRepositoryChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _hydrateFromRepository() {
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

  void _searchBoxByCode(String code) {
    final clean = code.trim().toUpperCase();
    if (clean.isEmpty) return;

    BoxElement? foundBox;
    HiveData? foundHive;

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

  void _simulateRaspberryPiScaleRead() {
    final String mockCode = 'B_0000014';
    _searchBoxByCode(mockCode);
    setState(() {
      _grossWeightCtrl.text = '17.8';
      _tareWeightCtrl.text = '4.2';
    });
  }

  // --- ÚJ: Hordó mérleg szimuláció (Rátesz / Tölt / Levesz -> Ekkor rögzít) ---
  void _toggleContainerScaleSimulation(HoneyContainer container) {
    setState(() {
      if (!container.isPlacedOnScale) {
        // 1. Rátesszük a hordót a mérlegre -> QR olvasás megtörtént, zár bezárva (nincs spam)
        container.isPlacedOnScale = true;
        // Szimuláljuk, hogy folyik bele a méz, mondjuk felkúszik a bruttó súlya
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
        // 2. Leemesszük a hordót a mérlegről -> EZ AZ ESEMÉNY: most rögzítjük a végleges súlyt!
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

      _cappingWaxKg = double.parse(
        (_cappingWaxKg + (net * 0.015)).toStringAsFixed(2),
      );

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

  Future<String?> _showAddHoneyTypeDialog() async {
    final TextEditingController nameCtrl = TextEditingController();
    String? addedName;
    try {
      addedName = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF141428),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.amberAccent, width: 1.5),
          ),
          title: const Row(
            children: [
              Icon(Icons.add_circle_outline, color: Colors.amberAccent),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Új mézfajta felvétele',
                  style: TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: TextField(
            controller: nameCtrl,
            autofocus: true,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: 'Mézfajta neve (pl. Vadszederméz)',
              labelStyle: const TextStyle(color: Colors.amber, fontSize: 12),
              filled: true,
              fillColor: const Color(0xFF0F172A),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onSubmitted: (val) {
              final clean = val.trim();
              if (clean.isNotEmpty) Navigator.pop(ctx, clean);
            },
          ),
          actions: [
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
                final clean = nameCtrl.text.trim();
                if (clean.isEmpty) return;
                Navigator.pop(ctx, clean);
              },
              icon: const Icon(Icons.save, size: 18),
              label: const Text(
                'Mentés',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      );
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 300), nameCtrl.dispose);
    }

    if (addedName != null && addedName.isNotEmpty) {
      widget.repository.addHoneyType(addedName);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Új mézfajta mentve az adatbázisba: $addedName'),
            backgroundColor: Colors.teal.shade700,
          ),
        );
      }
    }
    return addedName;
  }

  void _showAddContainerDialog() {
    final int nextNum = _containers.length + 1;
    final TextEditingController idCtrl = TextEditingController(
      text: 'C_${nextNum.toString().padLeft(7, '0')}',
    );
    final TextEditingController tareCtrl = TextEditingController(text: '1.1');
    final TextEditingController maxCapCtrl = TextEditingController(
      text: '28.0',
    );
    final TextEditingController batchCtrl = TextEditingController(
      text:
          'LOT-2026-${_selectedHoneyType.replaceAll(RegExp(r'\s+'), '').substring(0, _selectedHoneyType.replaceAll(RegExp(r'\s+'), '').length < 4 ? _selectedHoneyType.replaceAll(RegExp(r'\s+'), '').length : 4).toUpperCase()}-0$nextNum',
    );
    String containerType = '20L Vödör (28 kg)';
    String honeyType = _selectedHoneyType;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: const Color(0xFF141428),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Colors.amberAccent, width: 1.5),
              ),
              title: const Row(
                children: [
                  Icon(Icons.inventory, color: Colors.amberAccent),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Új Hordó / Vödör Felvétele',
                      style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: idCtrl,
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Tároló QR / Azonosító (C_...)',
                        labelStyle: const TextStyle(color: Colors.amber),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: containerType,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Tároló edény típusa',
                        labelStyle: const TextStyle(color: Colors.tealAccent),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: '20L Vödör (28 kg)',
                          child: Text('20L Műanyag Vödör (max ~28 kg)'),
                        ),
                        DropdownMenuItem(
                          value: '50L Saválló Kanna (70 kg)',
                          child: Text('50L Saválló Kanna (max ~70 kg)'),
                        ),
                        DropdownMenuItem(
                          value: '200L Hordó (300 kg)',
                          child: Text('200L Acélhordó (max ~300 kg)'),
                        ),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setDialogState(() {
                            containerType = val;
                            if (val.startsWith('20L')) {
                              tareCtrl.text = '1.1';
                              maxCapCtrl.text = '28.0';
                            } else if (val.startsWith('50L')) {
                              tareCtrl.text = '6.2';
                              maxCapCtrl.text = '70.0';
                            } else {
                              tareCtrl.text = '18.5';
                              maxCapCtrl.text = '300.0';
                            }
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            initialValue: _honeyTypes.contains(honeyType)
                                ? honeyType
                                : _honeyTypes.first,
                            dropdownColor: const Color(0xFF0F172A),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Méz fajtája',
                              labelStyle: const TextStyle(
                                color: Colors.tealAccent,
                              ),
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            items: _honeyTypes
                                .map(
                                  (t) => DropdownMenuItem(
                                    value: t,
                                    child: Text(
                                      t,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setDialogState(() => honeyType = val);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: 'Új mézfajta felvétele',
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xFF0F172A),
                            foregroundColor: Colors.amberAccent,
                            side: const BorderSide(
                              color: Colors.amberAccent,
                              width: 1.2,
                            ),
                          ),
                          onPressed: () async {
                            final added = await _showAddHoneyTypeDialog();
                            if (added != null && added.isNotEmpty) {
                              setDialogState(() => honeyType = added);
                            }
                          },
                          icon: const Icon(Icons.add),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: tareCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: InputDecoration(
                              labelText: 'Tára (kg)',
                              labelStyle: const TextStyle(
                                color: Colors.white60,
                              ),
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: maxCapCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: InputDecoration(
                              labelText: 'Kapacitás (kg)',
                              labelStyle: const TextStyle(
                                color: Colors.white60,
                              ),
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: batchCtrl,
                      style: const TextStyle(
                        color: Colors.tealAccent,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'LOT / Tétel azonosító',
                        labelStyle: const TextStyle(color: Colors.white60),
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
                  onPressed: () {
                    final newContainer = HoneyContainer(
                      id: idCtrl.text.trim().toUpperCase(),
                      type: containerType,
                      honeyType: honeyType,
                      tareWeightKg:
                          double.tryParse(tareCtrl.text.replaceAll(',', '.')) ??
                          1.1,
                      currentNetWeightKg: 0.0,
                      maxCapacityKg:
                          double.tryParse(
                            maxCapCtrl.text.replaceAll(',', '.'),
                          ) ??
                          28.0,
                      avgMoisture: 17.0,
                      batchCode: batchCtrl.text.trim(),
                      status: 'Töltés alatt',
                      isPlacedOnScale: false,
                      currentLiveGrossKg: double.tryParse(tareCtrl.text) ?? 1.1,
                    );
                    setState(() {
                      _containers.add(newContainer);
                      _selectedTargetContainerId = newContainer.id;
                    });
                    widget.repository.upsertHoneyContainer(
                      newContainer.toJson(),
                    );
                    widget.repository.logHistoryEvent(
                      'PROCESSING_ROOM',
                      'uj_hordo',
                      'Új méztároló edény regisztrálva: ${newContainer.id} (${newContainer.type}, ${newContainer.honeyType}, LOT: ${newContainer.batchCode}).',
                      metadata: {
                        'container_id': newContainer.id,
                        'type': newContainer.type,
                        'honey_type': newContainer.honeyType,
                        'tare_kg': newContainer.tareWeightKg,
                        'max_capacity_kg': newContainer.maxCapacityKg,
                        'batch_code': newContainer.batchCode,
                      },
                    );
                    Navigator.pop(ctx);
                  },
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
    ).whenComplete(() {
      idCtrl.dispose();
      tareCtrl.dispose();
      maxCapCtrl.dispose();
      batchCtrl.dispose();
    });
  }

  void _recordBottling() {
    final int count = int.tryParse(_jarCountCtrl.text.trim()) ?? 0;
    final double jarKg = _jarSizes[_selectedJarLabel] ?? 1.0;
    final double totalRequiredKg = count * jarKg;

    if (count <= 0) return;

    final containerIdx = _containers.indexWhere(
      (c) => c.id == _bottlingSourceId,
    );
    if (containerIdx == -1) return;

    final source = _containers[containerIdx];
    if (source.currentNetWeightKg < totalRequiredKg) return;

    setState(() {
      source.currentNetWeightKg = double.parse(
        (source.currentNetWeightKg - totalRequiredKg).toStringAsFixed(2),
      );
      if (source.currentNetWeightKg <= 0.1) {
        source.status = 'Üres';
      }
      widget.repository.upsertHoneyContainer(source.toJson());

      _bottlingHistory.insert(
        0,
        BottlingRecord(
          timestamp: DateTime.now(),
          sourceContainerId: source.id,
          honeyType: source.honeyType,
          jarSizeLabel: _selectedJarLabel,
          jarWeightKg: jarKg,
          count: count,
          lotNumber: _lotCtrl.text.trim().isEmpty
              ? source.batchCode
              : _lotCtrl.text.trim(),
        ),
      );
    });
    final String usedLot = _lotCtrl.text.trim().isEmpty
        ? source.batchCode
        : _lotCtrl.text.trim();
    widget.repository.logHistoryEvent(
      'PROCESSING_ROOM',
      'kiszereles',
      'Mézkiszerelés rögzítve (${source.id}): $count db $_selectedJarLabel (${totalRequiredKg.toStringAsFixed(2)} kg ${source.honeyType}, LOT: $usedLot).',
      metadata: {
        'source_container_id': source.id,
        'honey_type': source.honeyType,
        'jar_size': _selectedJarLabel,
        'count': count,
        'total_kg': totalRequiredKg,
        'remaining_net_kg': source.currentNetWeightKg,
        'lot_number': usedLot,
      },
    );
  }


  ({String label, Color color}) _moistureGrade(double moisture) {
    if (moisture <= 0) {
      return (label: 'Nincs megadva', color: Colors.white54);
    }
    if (moisture <= 17.5) {
      return (label: 'Prémium (<=17.5%)', color: Colors.greenAccent);
    }
    if (moisture <= 18.5) {
      return (label: 'Kiváló (17.6–18.5%)', color: Colors.tealAccent);
    }
    if (moisture <= 20.0) {
      return (label: 'Határeset (18.6–20%)', color: Colors.amberAccent);
    }
    return (label: 'Túl magas (>20%)', color: Colors.redAccent);
  }

  ({String label, Color color}) _sugarGrade(double brix) {
    if (brix <= 0) {
      return (label: 'Nincs megadva', color: Colors.white54);
    }
    if (brix >= 81.0) {
      return (label: 'Prémium (>=81 °Brix)', color: Colors.greenAccent);
    }
    if (brix >= 79.0) {
      return (label: 'Megfelelő (79–80.9 °Brix)', color: Colors.tealAccent);
    }
    return (label: 'Alacsony (<79 °Brix)', color: Colors.amberAccent);
  }

  Color _ratingColor(String rating) {
    switch (rating) {
      case '--':
        return Colors.redAccent;
      case '-':
        return Colors.orangeAccent;
      case '+':
        return Colors.tealAccent;
      case '++':
        return Colors.greenAccent;
      case '0':
      default:
        return Colors.white70;
    }
  }

  Widget _buildRatingScaleSelector({
    required String title,
    required IconData icon,
    required String value,
    required ValueChanged<String> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: Colors.amberAccent, size: 16),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: _ratingColor(value).withAlpha(35),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _ratingColor(value).withAlpha(140)),
              ),
              child: Text(
                value,
                style: TextStyle(
                  color: _ratingColor(value),
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: _ratingScale.map((opt) {
            final bool selected = value == opt;
            final Color c = _ratingColor(opt);
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2.5),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onChanged(opt),
                  child: Container(
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected
                          ? c.withAlpha(55)
                          : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: selected ? c : Colors.white24,
                        width: selected ? 2.0 : 1.0,
                      ),
                    ),
                    child: Text(
                      opt,
                      style: TextStyle(
                        color: selected ? c : Colors.white70,
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Future<void> _showContainerGradingDialog(HoneyContainer container) async {
    final moistureCtrl = TextEditingController(
      text: container.avgMoisture.toStringAsFixed(1),
    );
    final sugarCtrl = TextEditingController(
      text: container.avgSugarBrix.toStringAsFixed(1),
    );
    String tasteRating = _ratingScale.contains(container.tasteRating)
        ? container.tasteRating
        : '0';
    String consistencyRating =
        _ratingScale.contains(container.consistencyRating)
            ? container.consistencyRating
            : '0';

    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          return StatefulBuilder(
            builder: (dialogCtx, setDialogState) {
              final double mVal =
                  double.tryParse(moistureCtrl.text.replaceAll(',', '.')) ??
                      0.0;
              final double sVal =
                  double.tryParse(sugarCtrl.text.replaceAll(',', '.')) ?? 0.0;
              final mGrade = _moistureGrade(mVal);
              final sGrade = _sugarGrade(sVal);

              return AlertDialog(
                backgroundColor: const Color(0xFF141428),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Colors.amberAccent, width: 1.5),
                ),
                title: Row(
                  children: [
                    const Icon(Icons.grade, color: Colors.amberAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Mézminősítés – ${container.id}',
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
                        '${container.honeyType} • LOT: ${container.batchCode}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: moistureCtrl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              style: const TextStyle(
                                color: Colors.white,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                              ),
                              decoration: InputDecoration(
                                labelText: 'Víztartalom (%)',
                                labelStyle: const TextStyle(
                                  color: Colors.tealAccent,
                                  fontSize: 12,
                                ),
                                filled: true,
                                fillColor: const Color(0xFF0F172A),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              onChanged: (_) => setDialogState(() {}),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: sugarCtrl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              style: const TextStyle(
                                color: Colors.white,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                              ),
                              decoration: InputDecoration(
                                labelText: 'Cukor (°Brix)',
                                labelStyle: const TextStyle(
                                  color: Colors.amberAccent,
                                  fontSize: 12,
                                ),
                                filled: true,
                                fillColor: const Color(0xFF0F172A),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              onChanged: (_) => setDialogState(() {}),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              mGrade.label,
                              style: TextStyle(
                                color: mGrade.color,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              sGrade.label,
                              style: TextStyle(
                                color: sGrade.color,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _buildRatingScaleSelector(
                        title: 'Íz osztályozás',
                        icon: Icons.restaurant,
                        value: tasteRating,
                        onChanged: (v) => setDialogState(() => tasteRating = v),
                      ),
                      const SizedBox(height: 12),
                      _buildRatingScaleSelector(
                        title: 'Állag osztályozás',
                        icon: Icons.water_drop,
                        value: consistencyRating,
                        onChanged: (v) =>
                            setDialogState(() => consistencyRating = v),
                      ),
                    ],
                  ),
                ),
                actions: [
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
                      setState(() {
                        if (mVal > 0) {
                          container.avgMoisture = double.parse(
                            mVal.toStringAsFixed(1),
                          );
                        }
                        if (sVal > 0) {
                          container.avgSugarBrix = double.parse(
                            sVal.toStringAsFixed(1),
                          );
                        }
                        container.tasteRating = tasteRating;
                        container.consistencyRating = consistencyRating;
                      });
                      widget.repository.upsertHoneyContainer(
                        container.toJson(),
                      );
                      widget.repository.logHistoryEvent(
                        'PROCESSING_ROOM',
                        'mez_minosites',
                        'Mézminősítés (${container.id} - ${container.honeyType}): '
                        'Víz: ${container.avgMoisture.toStringAsFixed(1)}%, '
                        'Cukor: ${container.avgSugarBrix.toStringAsFixed(1)} °Brix, '
                        'Íz: $tasteRating, Állag: $consistencyRating.',
                        metadata: {
                          'container_id': container.id,
                          'honey_type': container.honeyType,
                          'batch_code': container.batchCode,
                          'moisture': container.avgMoisture,
                          'sugar_brix': container.avgSugarBrix,
                          'taste_rating': tasteRating,
                          'consistency_rating': consistencyRating,
                        },
                      );
                      Navigator.pop(ctx);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Minősítés elmentve (${container.id}): Víz ${container.avgMoisture}%, Cukor ${container.avgSugarBrix} °Brix, Íz $tasteRating, Állag $consistencyRating.',
                            ),
                            backgroundColor: Colors.teal.shade700,
                          ),
                        );
                      }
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
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        moistureCtrl.dispose();
        sugarCtrl.dispose();
      });
    }
  }

  Widget _buildExtractionTab() {
    final double gross =
        double.tryParse(_grossWeightCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final double tare =
        double.tryParse(_tareWeightCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final double netWeight = (gross - tare).clamp(0.0, 999.0);
    final double moisture =
        double.tryParse(_moistureCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final bool isMoistureHigh = moisture > 18.0;

    final double totalExtractedToday = _extractionHistory.fold(
      0.0,
      (sum, item) => sum + item.netKg,
    );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.tealAccent.withAlpha(80)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              Column(
                children: [
                  const Text(
                    'Kipergetett fiókok',
                    style: TextStyle(color: Colors.white60, fontSize: 11),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_extractionHistory.length} db',
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
              Container(width: 1, height: 28, color: Colors.white12),
              Column(
                children: [
                  const Text(
                    'Összes nettó méz',
                    style: TextStyle(color: Colors.white60, fontSize: 11),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${totalExtractedToday.toStringAsFixed(1)} kg',
                    style: const TextStyle(
                      color: Colors.tealAccent,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withAlpha(90)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.scale, color: Colors.amberAccent, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '1. Mérleg & Méztér Azonosítás',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.tealAccent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _simulateRaspberryPiScaleRead,
                    icon: const Icon(Icons.sensors, size: 15),
                    label: const Text(
                      'Mérleg olvasás',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _boxCodeCtrl,
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Méztéri fiók QR / NFC (pl. B_0000012)',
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
                      onSubmitted: _searchBoxByCode,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                    ),
                    icon: const Icon(Icons.qr_code_scanner),
                    onPressed: () {
                      final MobileScannerController dialogScannerCtrl = MobileScannerController(
                        formats: const [
                          BarcodeFormat.qrCode,
                          BarcodeFormat.dataMatrix,
                          BarcodeFormat.code128,
                        ],
                      );
                      showDialog(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          backgroundColor: const Color(0xFF141428),
                          title: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Méztér QR beolvasása',
                                style: TextStyle(color: Colors.white, fontSize: 15),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close, color: Colors.white70),
                                onPressed: () => Navigator.pop(ctx),
                              ),
                            ],
                          ),
                          content: SizedBox(
                            width: 280,
                            height: 280,
                            child: Stack(
                              children: [
                                MobileScanner(
                                  controller: dialogScannerCtrl,
                                  errorBuilder: (context, error) {
                                    return Center(
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          const Icon(Icons.videocam_off, color: Colors.amberAccent, size: 40),
                                          const SizedBox(height: 8),
                                          const Text('Nem érhető el a kamerakép', style: TextStyle(color: Colors.white, fontSize: 12)),
                                          const SizedBox(height: 10),
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(backgroundColor: Colors.amber, foregroundColor: Colors.black),
                                            icon: const Icon(Icons.cameraswitch, size: 20),
                                            label: const Text('Kamera váltás'),
                                            onPressed: () => dialogScannerCtrl.safeSwitchCamera(),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                  onDetect: (capture) {
                                    final barcodes = capture.barcodes;
                                    if (barcodes.isNotEmpty &&
                                        barcodes.first.rawValue != null) {
                                      final raw = barcodes.first.rawValue!;
                                      final check =
                                          ScanInputValidator.validateAssetCode(
                                            raw,
                                          );
                                      if (!check.isValid) {
                                        if (ScanInputValidator.canShowRejectionFeedback() &&
                                            mounted) {
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                'Biztonsági szűrő: ${check.errorReason ?? 'Érvénytelen QR-kód'}',
                                              ),
                                              backgroundColor:
                                                  Colors.red.shade900,
                                            ),
                                          );
                                        }
                                        return;
                                      }
                                      Navigator.pop(ctx);
                                      _searchBoxByCode(check.sanitizedValue);
                                    }
                                  },
                                ),
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.black87,
                                      foregroundColor: Colors.amberAccent,
                                      side: const BorderSide(color: Colors.amberAccent, width: 2),
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                      minimumSize: const Size(110, 44),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                      elevation: 4,
                                    ),
                                    onPressed: () => dialogScannerCtrl.safeSwitchCamera(),
                                    icon: const Icon(Icons.cameraswitch, size: 20, color: Colors.amberAccent),
                                    label: const Text('Kamera', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ).then((_) {
                        dialogScannerCtrl.dispose();
                      });
                    },
                  ),
                ],
              ),
              if (_parentHive != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.teal.withAlpha(30),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.hive,
                        color: Colors.tealAccent,
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Termelő család: ${_parentHive!.name}',
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _grossWeightCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Bruttó (kg)',
                        labelStyle: const TextStyle(
                          color: Colors.amber,
                          fontSize: 12,
                        ),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _tareWeightCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Tára (kg)',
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
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.tealAccent),
                    ),
                    child: Column(
                      children: [
                        const Text(
                          'NETTÓ',
                          style: TextStyle(
                            color: Colors.tealAccent,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '${netWeight.toStringAsFixed(1)} kg',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 2. MÉZMINŐSÍTÉS & OSZTÁLYOZÁS (Víztartalom, Cukortartalom, Íz, Állag)
        () {
          final double sugarBrix =
              double.tryParse(_sugarCtrl.text.replaceAll(',', '.')) ?? 0.0;
          final mGrade = _moistureGrade(moisture);
          final sGrade = _sugarGrade(sugarBrix);

          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF141428),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isMoistureHigh
                    ? Colors.orangeAccent
                    : Colors.tealAccent.withAlpha(110),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.grade, color: Colors.amberAccent, size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '2. Mézminősítés & Osztályozás',
                        style: TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: _honeyTypes.contains(_selectedHoneyType)
                            ? _selectedHoneyType
                            : _honeyTypes.first,
                        dropdownColor: const Color(0xFF0F172A),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Mézfajta',
                          labelStyle: const TextStyle(
                            color: Colors.amber,
                            fontSize: 12,
                          ),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                        items: _honeyTypes
                            .map(
                              (t) => DropdownMenuItem(
                                value: t,
                                child: Text(
                                  t,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => _selectedHoneyType = v);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Új mézfajta felvétele adatbázisba',
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xFF0F172A),
                        foregroundColor: Colors.amberAccent,
                        side: const BorderSide(
                          color: Colors.amberAccent,
                          width: 1.2,
                        ),
                      ),
                      onPressed: () async {
                        final added = await _showAddHoneyTypeDialog();
                        if (added != null && added.isNotEmpty && mounted) {
                          setState(() => _selectedHoneyType = added);
                        }
                      },
                      icon: const Icon(Icons.add, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _containers.any(
                    (c) => c.id == _selectedTargetContainerId,
                  )
                      ? _selectedTargetContainerId
                      : (_containers.isNotEmpty ? _containers.first.id : null),
                  dropdownColor: const Color(0xFF0F172A),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Céltároló',
                    labelStyle: const TextStyle(
                      color: Colors.tealAccent,
                      fontSize: 12,
                    ),
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                  ),
                  items: _containers
                      .map(
                        (c) => DropdownMenuItem(
                          value: c.id,
                          child: Text(
                            '${c.id} – ${c.honeyType}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _selectedTargetContainerId = v);
                    }
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _moistureCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Víztartalom (%)',
                          labelStyle: const TextStyle(
                            color: Colors.tealAccent,
                            fontSize: 12,
                          ),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _sugarCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Cukortartalom (°Brix)',
                          labelStyle: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 12,
                          ),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: mGrade.color.withAlpha(25),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: mGrade.color.withAlpha(110),
                          ),
                        ),
                        child: Text(
                          'Víz: ${mGrade.label}',
                          style: TextStyle(
                            color: mGrade.color,
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: sGrade.color.withAlpha(25),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: sGrade.color.withAlpha(110),
                          ),
                        ),
                        child: Text(
                          'Cukor: ${sGrade.label}',
                          style: TextStyle(
                            color: sGrade.color,
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _buildRatingScaleSelector(
                  title: 'Íz osztályozás (-- / - / 0 / + / ++)',
                  icon: Icons.restaurant,
                  value: _selectedTasteRating,
                  onChanged: (v) => setState(() => _selectedTasteRating = v),
                ),
                const SizedBox(height: 12),
                _buildRatingScaleSelector(
                  title: 'Állag osztályozás (-- / - / 0 / + / ++)',
                  icon: Icons.water_drop,
                  value: _selectedConsistencyRating,
                  onChanged: (v) =>
                      setState(() => _selectedConsistencyRating = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _tasteCtrl,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    labelText: 'Megjegyzés (opcionális)',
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
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: netWeight > 0 ? _saveExtraction : null,
                    icon: const Icon(Icons.save_alt, size: 20),
                    label: const Text(
                      'Pergetés & Minősítés Rögzítése',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }(),

        if (_extractionHistory.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text(
            'Legutóbbi pergetések & minősítések',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          ..._extractionHistory.take(8).map((rec) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF141428),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          '${rec.honeyType} • ${rec.boxCode} (${rec.hiveName})',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Text(
                        '${rec.netKg.toStringAsFixed(1)} kg',
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Text(
                        'Víz: ${rec.moisture.toStringAsFixed(1)}%',
                        style: TextStyle(
                          color: _moistureGrade(rec.moisture).color,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text('•', style: TextStyle(color: Colors.white38)),
                      Text(
                        'Cukor: ${rec.sugarBrix.toStringAsFixed(1)} °Brix',
                        style: TextStyle(
                          color: _sugarGrade(rec.sugarBrix).color,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text('•', style: TextStyle(color: Colors.white38)),
                      Text(
                        'Íz: ${rec.tasteRating}',
                        style: TextStyle(
                          color: _ratingColor(rec.tasteRating),
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text('•', style: TextStyle(color: Colors.white38)),
                      Text(
                        'Állag: ${rec.consistencyRating}',
                        style: TextStyle(
                          color: _ratingColor(rec.consistencyRating),
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }),
        ],
      ],
    );
  }

  // --- HORDÓK & VÖDRÖK FÜL: VALÓS IDEJŰ MÉRLEG INTEGRÁCIÓVAL ---
  Widget _buildContainersTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amberAccent.withAlpha(80)),
          ),
          child: const Row(
            children: [
              Icon(Icons.scale, color: Colors.amberAccent, size: 22),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Hordó mérleg (ESP32-S3): A hordó rátételekor azonosít, töltés közben csendben van, és csak a leemeléskor véglegesíti a súlyt.',
                  style: TextStyle(color: Colors.white70, fontSize: 11),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: _showAddContainerDialog,
            icon: const Icon(Icons.add_box),
            label: const Text(
              'Új Hordó / Vödör Regisztrálása',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        const SizedBox(height: 16),
        ..._containers.map((c) {
          final double fillRatio = (c.currentNetWeightKg / c.maxCapacityKg)
              .clamp(0.0, 1.0);
          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF141428),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: c.isPlacedOnScale ? Colors.tealAccent : Colors.white12,
                width: c.isPlacedOnScale ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.oil_barrel,
                      color: c.isPlacedOnScale
                          ? Colors.tealAccent
                          : Colors.amberAccent,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${c.id} – ${c.honeyType}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // --- MÉRLEG SIMULÁCIÓS GOMB ---
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.isPlacedOnScale
                            ? Colors.tealAccent
                            : Colors.amberAccent,
                        side: BorderSide(
                          color: c.isPlacedOnScale
                              ? Colors.tealAccent
                              : Colors.amberAccent,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _toggleContainerScaleSimulation(c),
                      icon: Icon(
                        c.isPlacedOnScale ? Icons.sensors : Icons.scale,
                        size: 14,
                      ),
                      label: Text(
                        c.isPlacedOnScale
                            ? 'Mérlegen (Töltés)'
                            : 'Hordó rátétele',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '${c.type} • LOT: ${c.batchCode}',
                  style: const TextStyle(color: Colors.white60, fontSize: 11),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          Text(
                            'Víz: ${c.avgMoisture.toStringAsFixed(1)}%',
                            style: TextStyle(
                              color: _moistureGrade(c.avgMoisture).color,
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            'Cukor: ${c.avgSugarBrix.toStringAsFixed(1)} °Brix',
                            style: TextStyle(
                              color: _sugarGrade(c.avgSugarBrix).color,
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            'Íz: ${c.tasteRating}',
                            style: TextStyle(
                              color: _ratingColor(c.tasteRating),
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            'Állag: ${c.consistencyRating}',
                            style: TextStyle(
                              color: _ratingColor(c.consistencyRating),
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.amberAccent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _showContainerGradingDialog(c),
                      icon: const Icon(Icons.grade, size: 15),
                      label: const Text(
                        'Minősítés',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: fillRatio,
                    minHeight: 10,
                    backgroundColor: const Color(0xFF0F172A),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      fillRatio > 0.9 ? Colors.amberAccent : Colors.tealAccent,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Tárolt nettó: ${c.currentNetWeightKg.toStringAsFixed(1)} / ${c.maxCapacityKg.toStringAsFixed(0)} kg',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    if (c.isPlacedOnScale) ...[
                      const SizedBox(width: 8),
                      Text(
                        'Élő bruttó: ${c.currentLiveGrossKg.toStringAsFixed(1)} kg',
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildBottlingTab() {
    final int count = int.tryParse(_jarCountCtrl.text.trim()) ?? 0;
    final double jarKg = _jarSizes[_selectedJarLabel] ?? 1.0;
    final double totalKg = count * jarKg;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withAlpha(80)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.storefront, color: Colors.amberAccent, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Üvegezés & Kiszerelés Indítása',
                    style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _bottlingSourceId,
                dropdownColor: const Color(0xFF0F172A),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Forrás hordó / vödör',
                  labelStyle: const TextStyle(color: Colors.tealAccent),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                items: _containers.map((c) {
                  return DropdownMenuItem(
                    value: c.id,
                    child: Text(
                      '${c.id} – ${c.honeyType} (${c.currentNetWeightKg} kg)',
                    ),
                  );
                }).toList(),
                onChanged: (val) {
                  if (val != null) {
                    final found = _containers.firstWhere((c) => c.id == val);
                    setState(() {
                      _bottlingSourceId = val;
                      _lotCtrl.text = found.batchCode;
                    });
                  }
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _selectedJarLabel,
                dropdownColor: const Color(0xFF0F172A),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Üveg mérete',
                  labelStyle: const TextStyle(color: Colors.tealAccent),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                items: _jarSizes.keys
                    .map((k) => DropdownMenuItem(value: k, child: Text(k)))
                    .toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _selectedJarLabel = val);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _jarCountCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold,
                ),
                decoration: InputDecoration(
                  labelText: 'Darabszám (üveg)',
                  labelStyle: const TextStyle(color: Colors.amber),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.tealAccent,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: _recordBottling,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(
                    'Kiszerelés Levonása (${totalKg.toStringAsFixed(1)} kg)',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildWaxAndFramesTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF141428),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withAlpha(80)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.hexagon, color: Colors.amberAccent, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Viaszműhely & Olvasztás',
                    style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'Tisztított Viasz',
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${_cleanWaxKg.toStringAsFixed(1)} kg',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 18,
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
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'Fedelezési Viasz',
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${_cappingWaxKg.toStringAsFixed(2)} kg',
                            style: const TextStyle(
                              color: Colors.tealAccent,
                              fontSize: 18,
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
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (widget.repository.frameManagementEnabled)
          Container(
            padding: const EdgeInsets.all(16),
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
                    Icon(Icons.nfc, color: Colors.tealAccent, size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Keretműhely: Új, Felújítás & Műlépezés (SLIX)',
                        style: TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            const Text(
                              'Regisztrált keret',
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 11,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${widget.repository.frames.length} db',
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
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            const Text(
                              'Felújításra érett',
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 11,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${widget.repository.framesDueForRefurbishmentCount} db',
                              style: TextStyle(
                                color: widget.repository
                                            .framesDueForRefurbishmentCount >
                                        0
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
                const SizedBox(height: 12),
                SizedBox(
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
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
                    icon: const Icon(Icons.add_card, size: 19),
                    label: const Text(
                      'Új Keretek Regisztrációja (SLIX)',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orangeAccent,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ProcessingRoomFramesScreen(
                            repository: widget.repository,
                            initialTabIndex: 1,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.local_fire_department, size: 19),
                    label: const Text(
                      'Felújítás (Műlép ki, Fertőtlenítés)',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.tealAccent,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ProcessingRoomFramesScreen(
                            repository: widget.repository,
                            initialTabIndex: 2,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.grid_on, size: 19),
                    label: const Text(
                      'Műlépezés (Csoportos SLIX)',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 42,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.amberAccent,
                      side: const BorderSide(color: Colors.amberAccent),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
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
                    icon: const Icon(Icons.inventory_2, size: 18),
                    label: const Text(
                      'Teljes Keretkészlet & Életciklus',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF141428),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: const Row(
              children: [
                Icon(Icons.nfc, color: Colors.white38, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'A keretmenedzsment (SLIX NFC) jelenleg ki van kapcsolva. A Beállítások menüben lévő csúszkával bármikor aktiválhatod.',
                    style: TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
              ],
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
