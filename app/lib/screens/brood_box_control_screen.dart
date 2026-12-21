import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../widgets/hive_config_dialog.dart';
import '../widgets/safe_camera_controller.dart';
import '../widgets/candy_icon.dart';
import '../widgets/hive_tower_icon.dart';
import '../widgets/honey_pot_icon.dart';
import '../widgets/queen_replacement_dialog.dart';
import '../widgets/weak_colony_warning_dialog.dart';
import 'frame_ar_inspection_screen.dart';
import 'varroa_counter_screen.dart';

class BroodBoxControlScreen extends StatefulWidget {
  final HiveData hive;
  final BoxElement broodBox;

  const BroodBoxControlScreen({
    super.key,
    required this.hive,
    required this.broodBox,
  });

  @override
  State<BroodBoxControlScreen> createState() => _BroodBoxControlScreenState();
}

class _BroodBoxControlScreenState extends State<BroodBoxControlScreen> {
  final HiveRepository _repository = HiveRepository.instance;

  @override
  void initState() {
    super.initState();
    _repository.addListener(_onRepoChanged);
  }

  @override
  void dispose() {
    _repository.removeListener(_onRepoChanged);
    super.dispose();
  }

  void _onRepoChanged() {
    if (mounted) setState(() {});
  }

  bool _hasHoneySuper() {
    return widget.hive.hasHoneySuper;
  }

  void _confirmTreatmentAction(
    BuildContext context,
    String actionTitle,
    VoidCallback onConfirmed,
  ) {
    if (_hasHoneySuper()) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: const Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: Colors.redAccent,
                size: 28,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Figyelem: Méztér található!',
                  style: TextStyle(color: Colors.redAccent, fontSize: 16),
                ),
              ),
            ],
          ),
          content: Text(
            'A(z) "${widget.hive.name}" tornyán méztér (is) fel van helyezve.\n\nBiztosan el akarod végezni a(z) "$actionTitle" gyógykezelést? Fennáll a méz szennyeződésének veszélye!',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                onConfirmed();
              },
              child: const Text('Mégis elvégzem'),
            ),
          ],
        ),
      );
    } else {
      onConfirmed();
    }
  }

  void _updateHiveStatus(String newStatus) {
    setState(() {
      widget.hive.status = newStatus;
    });
    _repository.updateHive(
      widget.hive,
      historyEventType: 'statusz_valtozas',
      historyDescription: 'Család státusza kézzel módosítva: $newStatus.',
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Család státusza frissítve: $newStatus'),
        backgroundColor: Colors.amber,
      ),
    );
  }

  void _startTowerScanWizard(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _TowerScanScreen(
          hive: widget.hive,
          broodBox: widget.broodBox,
          repository: _repository,
        ),
      ),
    );
  }

  void _showSensorsScreen(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _SensorsScreen(hive: widget.hive),
      ),
    );
  }

  Future<void> _showConfigOptionsScreen(BuildContext context) async {
    final liveHive = _repository.resolveLiveHive(widget.hive);
    if (liveHive.isLocked) {
      await showLockedHiveWarningDialog(
        context: context,
        hive: liveHive,
        repository: _repository,
      );
      if (mounted) setState(() {});
      if (liveHive.isLocked) return;
    }
    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (routeCtx) => _ConfigOptionsScreen(
          hive: _repository.resolveLiveHive(widget.hive),
          onManualEdit: () async {
            await showDialog(
              context: context,
              builder: (dialogCtx) => HiveConfigDialog(
                selectedHive: _repository.resolveLiveHive(widget.hive),
              ),
            );
            if (mounted) {
              _repository.resolveLiveHive(widget.hive);
              setState(() {});
            }
          },
          onScanTower: () => _startTowerScanWizard(context),
        ),
      ),
    );
    if (mounted) {
      _repository.resolveLiveHive(widget.hive);
      setState(() {});
    }
  }

  Future<void> _showInvestigationsScreen(BuildContext context) async {
    _repository.resolveLiveHive(widget.hive);
    if (widget.hive.hasExtraBoxes) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Családot csak akkor vizsgálunk, ha nincs fenn egyetlen extra fiók sem!',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    await InvestigationsScreen.open(context, widget.hive, _repository);
    if (mounted) setState(() {});
  }

  Future<void> _showTreatmentsScreen(BuildContext context) async {
    _repository.resolveLiveHive(widget.hive);
    if (widget.hive.hasBlockingBoxesForTreatment) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Családot csak akkor kezelünk, ha nincs fenn extra fiók (a tetőetető és a szöktető fenn maradhat)!',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    await TreatmentsScreen.open(
      context,
      widget.hive,
      _repository,
      confirmAction: _confirmTreatmentAction,
    );
    if (mounted) setState(() {});
  }

  Future<void> _showMasterPlansScreen(BuildContext context) async {
    await FamilyFunctionScreen.open(context, widget.hive, _repository);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _repository,
      builder: (context, _) {
        _repository.resolveLiveHive(widget.hive);
        return Scaffold(
          backgroundColor: const Color(0xFF0F172A),
          appBar: AppBar(
            backgroundColor: const Color(0xFF1E293B),
            foregroundColor: Colors.amberAccent,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  () {
                    final role = widget.hive.resolveBoxRole(widget.broodBox);
                    final label = role == 'demaree'
                        ? 'Fészekfiók (Demaree – felső)'
                        : (role == 'honey' ? 'Méztéri fiók' : 'Fészekfiók');
                    return '${widget.hive.name} – $label';
                  }(),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  'Kód: ${widget.broodBox.code}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.white60,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
          body: Padding(
            padding: const EdgeInsets.all(20.0),
            child: () {
              BoxElement? bottomBroodBox;
              for (var b in widget.hive.boxes) {
                final name = b.name.toLowerCase();
                if (b.type == 'brood_box' ||
                    b.type == 'nest' ||
                    name.contains('fészek') ||
                    name.contains('feszek')) {
                  bottomBroodBox = b;
                  break;
                }
              }
              final bool isBottomBroodBox =
                  (bottomBroodBox != null &&
                  widget.broodBox.code == bottomBroodBox.code);

              final int escapementIndex = widget.hive.boxes.indexWhere(
                (b) =>
                    b.type == 'escapement' ||
                    b.name.toLowerCase().contains('szöktet'),
              );
              final int currentBoxIndex = widget.hive.boxes.indexOf(
                widget.broodBox,
              );
              final bool isDirectlyAboveEscapement =
                  (escapementIndex != -1 &&
                  currentBoxIndex == escapementIndex + 1);
              final bool isEscapedByBoard =
                  (escapementIndex != -1 && currentBoxIndex > escapementIndex);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.hive.isRelapsedAfterStrengthening) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF7F1D1D).withAlpha(160),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.amberAccent, width: 2),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: const Color(0xFFDC2626),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.amberAccent,
                                width: 1.5,
                              ),
                            ),
                            child: const Icon(
                              Icons.priority_high_rounded,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '❗ Erősítés után ismét legyengült a többihez képest! Tartós ok (pl. anyahiba / betegség) gyanúja.',
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (!isBottomBroodBox) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isEscapedByBoard
                            ? Colors.orange.withAlpha(50)
                            : const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Colors.orangeAccent,
                          width: isDirectlyAboveEscapement ? 2 : 1.2,
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.filter_alt_outlined,
                            color: Colors.orangeAccent,
                            size: 24,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isDirectlyAboveEscapement
                                      ? 'Szöktető közvetlenül e fiók alatt ✓'
                                      : (isEscapedByBoard
                                            ? 'Leszöktetés alatt (Méhtelenítés)'
                                            : 'Felső fészekfiók leszöktetése'),
                                  style: const TextStyle(
                                    color: Colors.orangeAccent,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  isEscapedByBoard
                                      ? 'A fiók és a felette lévő elemek leürítése folyamatban (24 óra).'
                                      : 'Szöktető behelyezése e fiók alá a méhek leürítéséhez.',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.orangeAccent,
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onPressed: () {
                              _repository.insertEscapeBoardUnderBox(
                                widget.hive,
                                widget.broodBox,
                              );
                              setState(() {});
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Leszöktetés elindítva: Szöktető behelyezve a(z) "${widget.broodBox.name}" alá!\n'
                                    'A felette levő összes fiók méhtelenítése folyamatban.',
                                  ),
                                  backgroundColor: Colors.teal,
                                ),
                              );
                            },
                            child: Text(
                              isDirectlyAboveEscapement
                                  ? 'Aktív ✓'
                                  : 'Szöktetés',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Család státusza (színkód):',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _buildStatusButton('Zöld', 'green', Colors.green),
                            _buildStatusButton(
                              'Sárga',
                              'yellow',
                              Colors.amber.shade700,
                            ),
                            _buildStatusButton(
                              'Narancs',
                              'orange',
                              Colors.orange,
                            ),
                            _buildStatusButton(
                              'Lila',
                              'purple',
                              Colors.purpleAccent,
                            ),
                            _buildStatusButton('Piros', 'red', Colors.red),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  const Text(
                    'Válassz funkciót:',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 16),

                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          child: _buildBigIconButton(
                            icon: Icons.sensors,
                            color: Colors.tealAccent,
                            label: 'Szenzorok',
                            onPressed: () => _showSensorsScreen(context),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: _buildBigIconButton(
                            customIcon: const HiveTowerIcon(
                              size: 48,
                              color: Colors.amberAccent,
                            ),
                            color: Colors.amberAccent,
                            label: 'Konfiguráció',
                            onPressed: () => _showConfigOptionsScreen(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          child: _buildBigIconButton(
                            icon: Icons.camera_alt,
                            color: Colors.lightBlueAccent,
                            label: 'Vizsgálatok',
                            onPressed: () => _showInvestigationsScreen(context),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: _buildBigIconButton(
                            icon: Icons.medical_services,
                            color: Colors.orangeAccent,
                            label: 'Kezelések',
                            onPressed: () => _showTreatmentsScreen(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  SizedBox(
                    width: double.infinity,
                    height: 80,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1E293B),
                        foregroundColor: Colors.amberAccent,
                        side: const BorderSide(color: Colors.amber, width: 2),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                      onPressed: () => _showMasterPlansScreen(context),
                      icon: const Icon(Icons.work_outline, size: 32),
                      label: const Text(
                        'Család funkció & Mestertervek',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
              );
            }(),
          ),
        );
      },
    );
  }

  Widget _buildStatusButton(String label, String statusKey, Color color) {
    bool isSelected = widget.hive.status == statusKey;
    return InkWell(
      onTap: () => _updateHiveStatus(statusKey),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? color : color.withAlpha(50),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: isSelected ? 2 : 1),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.black : Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _buildBigIconButton({
    IconData? icon,
    Widget? customIcon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          customIcon ?? Icon(icon, size: 48, color: color),
          const SizedBox(height: 12),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// EGYSÉGESÍTETT, TELJES KÉPERNYŐS IKONOS ALMENÜK (Boxkesztyű-barát rácsok)
// ============================================================================

class _SensorsScreen extends StatelessWidget {
  final HiveData hive;
  const _SensorsScreen({required this.hive});

  @override
  Widget build(BuildContext context) {
    final sensors = [
      {
        'label': 'Belső Hőmérséklet',
        'value': '${hive.temp.toStringAsFixed(1)} °C',
        'icon': Icons.thermostat,
        'color': Colors.amber,
      },
      {
        'label': 'Páratartalom',
        'value': '${hive.humidity.toStringAsFixed(1)} %',
        'icon': Icons.water_drop,
        'color': Colors.lightBlueAccent,
      },
      {
        'label': 'Mikrofon',
        'value': hive.micHardwareStatus,
        'icon': Icons.mic,
        'color': hive.isMicHardwareOk ? Colors.tealAccent : Colors.redAccent,
      },
      {
        'label': 'Méhzúgás (Akusztika)',
        'value': '${hive.zcr.toStringAsFixed(0)} Hz',
        'icon': Icons.graphic_eq,
        'color': hive.acousticColonyStatus == 'green'
            ? Colors.greenAccent
            : (hive.acousticColonyStatus == 'yellow'
                  ? Colors.amberAccent
                  : Colors.redAccent),
      },
      {
        'label': 'Kaptármérleg',
        'value': '${hive.weight.toStringAsFixed(1)} kg',
        'icon': Icons.scale,
        'color': Colors.greenAccent,
      },
      {
        'label': 'Akkumulátor',
        'value': '${hive.batteryVoltage.toStringAsFixed(2)} V',
        'icon': Icons.battery_full,
        'color': Colors.tealAccent,
      },
    ];

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Fészek Szenzor Adatok',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Expanded(
              child: GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 16,
                  childAspectRatio: 1.1,
                ),
                itemCount: sensors.length,
                itemBuilder: (context, index) {
                  final s = sensors[index];
                  final Color c = s['color'] as Color;
                  return Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: c.withAlpha(120), width: 2),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black26,
                          blurRadius: 4,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(s['icon'] as IconData, size: 40, color: c),
                        const SizedBox(height: 12),
                        Text(
                          s['label'] as String,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          s['value'] as String,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: c,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConfigOptionsScreen extends StatelessWidget {
  final HiveData hive;
  final VoidCallback onManualEdit;
  final VoidCallback onScanTower;

  const _ConfigOptionsScreen({
    required this.hive,
    required this.onManualEdit,
    required this.onScanTower,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Row(
          children: [
            HiveTowerIcon(size: 24, color: Colors.amberAccent),
            SizedBox(width: 10),
            Text('Konfiguráció', style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: _buildTile(
                      context,
                      icon: Icons.edit,
                      color: Colors.tealAccent,
                      label: 'Kézi Bevitel\n(Torony szerkesztése)',
                      onPressed: () {
                        Navigator.pop(context);
                        onManualEdit();
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _buildTile(
                      context,
                      icon: Icons.qr_code_scanner,
                      color: Colors.amberAccent,
                      label: 'Torony beolvasása\nlentről felfelé',
                      onPressed: () {
                        Navigator.pop(context);
                        onScanTower();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 48, color: color),
          const SizedBox(height: 12),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class InvestigationsScreen extends StatefulWidget {
  final HiveData hive;
  final HiveRepository repository;

  const InvestigationsScreen({
    super.key,
    required this.hive,
    required this.repository,
  });

  static Future<void> open(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    return Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => InvestigationsScreen(
          hive: repository.resolveLiveHive(hive),
          repository: repository,
        ),
      ),
    );
  }

  @override
  State<InvestigationsScreen> createState() => _InvestigationsScreenState();
}

class _InvestigationsScreenState extends State<InvestigationsScreen> {
  MobileScannerController? _scannerController;
  bool _isCameraActive = false;
  final bool _pullOutBoard = true;

  void _setInvestigationsCamera(bool active) {
    if (_isCameraActive == active) return;
    if (active) {
      _scannerController?.dispose();
      _scannerController = MobileScannerController(
        formats: const [
          BarcodeFormat.qrCode,
          BarcodeFormat.dataMatrix,
          BarcodeFormat.code128,
        ],
      );
    } else {
      _scannerController?.dispose();
      _scannerController = null;
    }
    setState(() => _isCameraActive = active);
  }

  @override
  void dispose() {
    _scannerController?.dispose();
    _scannerController = null;
    super.dispose();
  }

  void _saveVarroaResult(int mites, int days) {
    widget.repository.addVarroaAnalysis(
      hive: widget.hive,
      record: VarroaAnalysisRecord(
        id: 'VAR_${DateTime.now().millisecondsSinceEpoch}',
        hiveId: widget.hive.id,
        capturedAt: DateTime.now(),
        localImagePath: '',
        miteCount: mites,
        daysInserted: days > 0 ? days : 1,
      ),
      pullOutBoard: _pullOutBoard,
    );
    _setInvestigationsCamera(false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Varroa vizsgálat rögzítve.'),
        backgroundColor: Colors.green,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isCameraActive,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _isCameraActive) {
          _setInvestigationsCamera(false);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E293B),
          foregroundColor: Colors.amberAccent,
          title: const Text(
            'Vizsgálatok',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        body: (_isCameraActive && _scannerController != null)
            ? GestureDetector(
                behavior: HitTestBehavior.translucent,
                onSecondaryTap: () => _setInvestigationsCamera(false),
                child: Stack(
                  children: [
                    MobileScanner(
                      controller: _scannerController!,
                      errorBuilder: (context, error) {
                        return Container(
                          color: const Color(0xFF1E293B),
                          child: Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(
                                  Icons.videocam_off,
                                  color: Colors.amberAccent,
                                  size: 48,
                                ),
                                const SizedBox(height: 10),
                                const Text(
                                  'Nem érhető el a kamerakép',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.amber,
                                    foregroundColor: Colors.black,
                                  ),
                                  icon: const Icon(Icons.cameraswitch),
                                  label: const Text('Kamera váltása'),
                                  onPressed: () =>
                                      _scannerController?.safeSwitchCamera(),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                      onDetect: (_) {},
                    ),
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.all(16.0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // BOXKESZTYŰBARÁT KAMERA VÁLTÓ GOMB
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.black87,
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                  width: 2,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                minimumSize: const Size(130, 48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                elevation: 5,
                              ),
                              onPressed: () =>
                                  _scannerController?.safeSwitchCamera(),
                              icon: const Icon(
                                Icons.cameraswitch,
                                size: 24,
                                color: Colors.amberAccent,
                              ),
                              label: const Text(
                                'Kamera',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => _setInvestigationsCamera(false),
                              icon: const Icon(
                                Icons.close,
                                color: Colors.white,
                                size: 30,
                              ),
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black87,
                                padding: const EdgeInsets.all(10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              )
            : Padding(
                padding: const EdgeInsets.all(20.0),
                child: Column(
                  children: [
                    Expanded(
                      child: ListView(
                        children: [
                          SizedBox(
                            height: 140,
                            child: _buildTile(
                              context,
                              icon: Icons.bug_report,
                              color: Colors.deepOrangeAccent,
                              label: 'Kamerás Varroa Vizsgálat',
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (ctx) =>
                                        VarroaCounterScreen(hive: widget.hive),
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 16),
                          SizedBox(
                            height: 140,
                            child: _buildTile(
                              context,
                              icon: Icons.view_in_ar,
                              color: Colors.lightBlueAccent,
                              label: 'Kamerás Fészek Vizsgálat (AR)',
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (ctx) => FrameArInspectionScreen(
                                      hive: widget.hive,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 42, color: color),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

/// Szigorú oxálsavszublimálási védelem:
/// Szöktető (`escapement`) fenn maradhat, de tetőetető (`feeder`) NEM lehet a kaptáron!
Future<bool> guardOxalicSublimationFeeder(
  BuildContext context,
  HiveData hive,
  HiveRepository repository,
) async {
  final HiveData liveHive = repository.resolveLiveHive(hive);
  if (!liveHive.hasFeeder) return true;

  final bool? removed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Colors.redAccent, width: 2),
      ),
      title: const Row(
        children: [
          Icon(Icons.block, color: Colors.redAccent, size: 26),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Tetőetető nem maradhat fenn!',
              style: TextStyle(
                color: Colors.redAccent,
                fontSize: 16.5,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        'A(z) „${liveHive.name}” kaptáron jelenleg tetőetető van felhelyezve.\n\n'
        'Oxálsavszublimálásnál a szöktető fenn maradhat, de a tetőetető NEM lehet a kaptáron! '
        'Vedd le a tetőetetőt a szublimálás előtt.',
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 13.5,
          height: 1.4,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Mégse', style: TextStyle(color: Colors.white54)),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.amberAccent,
            foregroundColor: Colors.black,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          onPressed: () {
            while (liveHive.feederBox != null) {
              repository.removeBoxFromHive(liveHive, liveHive.feederBox!);
            }
            Navigator.pop(ctx, true);
          },
          icon: const Icon(Icons.layers_clear, size: 18),
          label: const Text(
            'Tetőetető levétele és folytatás',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
      ],
    ),
  );
  return removed == true && !repository.resolveLiveHive(hive).hasFeeder;
}

class TreatmentsScreen extends StatelessWidget {
  final HiveData hive;
  final HiveRepository repository;
  final Function(BuildContext, String, VoidCallback)? confirmAction;

  const TreatmentsScreen({
    super.key,
    required this.hive,
    required this.repository,
    this.confirmAction,
  });

  static Future<void> open(
    BuildContext context,
    HiveData hive,
    HiveRepository repository, {
    Function(BuildContext, String, VoidCallback)? confirmAction,
  }) async {
    final HiveData liveHive = repository.resolveLiveHive(hive);
    if (liveHive.isQuarantined) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '🔥 Hans-protokoll zárlat alatt álló kaptáron nem végezhető kezelés vagy felerősítés!',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (liveHive.hasBlockingBoxesForTreatment) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Családot csak akkor kezelünk, ha nincs fenn extra fiók (a tetőetető és a szöktető fenn maradhat)!',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => TreatmentsScreen(
          hive: liveHive,
          repository: repository,
          confirmAction: confirmAction,
        ),
      ),
    );
  }

  void _executeConfirm(
    BuildContext context,
    String actionTitle,
    VoidCallback onConfirmed,
  ) {
    if (confirmAction != null) {
      confirmAction!(context, actionTitle, onConfirmed);
      return;
    }
    if (hive.hasHoneySuper) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: const Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: Colors.redAccent,
                size: 28,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Figyelem: Méztér található!',
                  style: TextStyle(color: Colors.redAccent, fontSize: 16),
                ),
              ),
            ],
          ),
          content: Text(
            'A(z) "${hive.name}" tornyán méztér (is) fel van helyezve.\n\nBiztosan el akarod végezni a(z) "$actionTitle" gyógykezelést? Fennáll a méz szennyeződésének veszélye!',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                onConfirmed();
              },
              child: const Text('Mégis elvégzem'),
            ),
          ],
        ),
      );
    } else {
      onConfirmed();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Kezelések & Beavatkozások',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 1.2,
                children: [
                  _buildTile(
                    context,
                    icon: Icons.pest_control,
                    color: Colors.deepOrangeAccent,
                    label: 'Atkairtás',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => _MiteTreatmentScreen(
                            hive: hive,
                            repository: repository,
                            confirmAction: _executeConfirm,
                          ),
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.medication,
                    color: Colors.purpleAccent,
                    label: 'Gyógyszerezés',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => _MedicationScreen(
                            hive: hive,
                            repository: repository,
                            confirmAction: _executeConfirm,
                          ),
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.restaurant,
                    color: Colors.tealAccent,
                    label: 'Etetés',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => _FeedingScreen(
                            hive: hive,
                            repository: repository,
                          ),
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.workspace_premium,
                    color: Colors.amberAccent,
                    label: 'Anyacsere',
                    onPressed: () {
                      showQueenReplacementFlowDialog(
                        context: context,
                        hive: hive,
                        repository: repository,
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.group_add_rounded,
                    color: Colors.lightGreenAccent,
                    label: 'Népesség\nfelerősítése',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => _ColonyStrengtheningScreen(
                            hive: hive,
                            repository: repository,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    Widget? customIcon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          customIcon ?? Icon(icon, size: 42, color: color),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiteTreatmentScreen extends StatelessWidget {
  final HiveData hive;
  final HiveRepository repository;
  final Function(BuildContext, String, VoidCallback) confirmAction;

  const _MiteTreatmentScreen({
    required this.hive,
    required this.repository,
    required this.confirmAction,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Atkairtás',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 1.1,
                children: [
                  _buildTile(
                    context,
                    icon: Icons.layers,
                    color: Colors.brown.shade300,
                    label: 'Tartós hordozó',
                    onPressed: () {
                      confirmAction(context, 'Tartós hordozó', () {
                        repository.schedulePlanForHive(
                          hive.id,
                          'tarto_hordozo',
                          DateTime.now(),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Tartós hordozós kezelés naplózva.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.warning_amber,
                    color: Colors.redAccent,
                    label: 'Hangyasavas\nkezelés',
                    onPressed: () {
                      confirmAction(context, 'Hangyasavazás', () {
                        repository.schedulePlanForHive(
                          hive.id,
                          'hangyasav',
                          DateTime.now(),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Hangyasavas kezelés naplózva.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.science,
                    color: Colors.orangeAccent,
                    label: 'Oxálsavas\nKezelések',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => _OxalicScreen(
                            hive: hive,
                            repository: repository,
                            confirmAction: confirmAction,
                          ),
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.bubble_chart,
                    color: Colors.cyanAccent,
                    label: 'Tejsavazás /\nIllóolajok',
                    onPressed: () {
                      confirmAction(context, 'Tejsavas permetezés', () {
                        repository.logTreatmentIntervention(
                          hive: hive,
                          category: 'atkairtas',
                          treatmentName: 'Tejsavas / illóolajos permetezés',
                          details: 'Atkairtás: Tejsavas / illóolajos permetezés elvégezve.',
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Tejsavas permetezés naplózva.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    Widget? customIcon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          customIcon ?? Icon(icon, size: 40, color: color),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _MedicationScreen extends StatelessWidget {
  final HiveData hive;
  final HiveRepository repository;
  final Function(BuildContext, String, VoidCallback) confirmAction;

  const _MedicationScreen({
    required this.hive,
    required this.repository,
    required this.confirmAction,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Gyógyszerezés',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 1.1,
                children: [
                  _buildTile(
                    context,
                    icon: Icons.shield,
                    color: Colors.purpleAccent,
                    label: 'Nozemózis\n(Nozevit / Ecet)',
                    onPressed: () {
                      confirmAction(context, 'Nozemózis kezelés', () {
                        repository.logTreatmentIntervention(
                          hive: hive,
                          category: 'gyogyszerezes',
                          treatmentName:
                              'Nozemózis elleni kezelés (Nozevit / Ecet)',
                          details: 'Gyógyszerezés: Nozemózis elleni kezelés (Nozevit / Ecet) elvégezve.',
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Nozemózis elleni kezelés naplózva.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.healing,
                    color: Colors.pinkAccent,
                    label: 'Költésmeszesedés\nkezelése',
                    onPressed: () {
                      confirmAction(context, 'Költésmeszesedés kezelés', () {
                        repository.logTreatmentIntervention(
                          hive: hive,
                          category: 'gyogyszerezes',
                          treatmentName: 'Költésmeszesedés elleni kezelés',
                          details: 'Gyógyszerezés: Költésmeszesedés elleni kezelés elvégezve.',
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Költésmeszesedés kezelése naplózva.',
                            ),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.eco,
                    color: Colors.lightGreenAccent,
                    label: 'Vitaminok &\nImmunerősítés',
                    onPressed: () {
                      confirmAction(context, 'Vitaminos immunerősítés', () {
                        repository.logTreatmentIntervention(
                          hive: hive,
                          category: 'gyogyszerezes',
                          treatmentName: 'Vitaminos immunerősítés',
                          details: 'Gyógyszerezés: Vitaminok és immunerősítő készítmény beadva.',
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Vitaminos immunerősítés naplózva.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.cleaning_services,
                    color: Colors.blueAccent,
                    label: 'Fertőtlenítés &\nHigiénia',
                    onPressed: () {
                      confirmAction(context, 'Kaptárhigiéniai beavatkozás', () {
                        repository.logTreatmentIntervention(
                          hive: hive,
                          category: 'higienia',
                          treatmentName:
                              'Kaptárhigiéniai és fertőtlenítési beavatkozás',
                          details: 'Higiénia: Kaptárhigiéniai és fertőtlenítési beavatkozás elvégezve.',
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Kaptárhigiéniai beavatkozás naplózva.',
                            ),
                            backgroundColor: Colors.green,
                          ),
                        );
                      });
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    Widget? customIcon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          customIcon ?? Icon(icon, size: 40, color: color),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _OxalicScreen extends StatelessWidget {
  final HiveData hive;
  final HiveRepository repository;
  final Function(BuildContext, String, VoidCallback) confirmAction;

  const _OxalicScreen({
    required this.hive,
    required this.repository,
    required this.confirmAction,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repository,
      builder: (context, _) {
        final HiveData liveHive = repository.resolveLiveHive(hive);
        final bool feederOnHive = liveHive.hasFeeder;

        return Scaffold(
          backgroundColor: const Color(0xFF0F172A),
          appBar: AppBar(
            backgroundColor: const Color(0xFF1E293B),
            foregroundColor: Colors.amberAccent,
            title: const Text(
              'Oxálsavas Kezelések',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          body: Padding(
            padding: const EdgeInsets.all(20.0),
            child: Column(
              children: [
                if (feederOnHive)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3B1219),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.redAccent, width: 1.5),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.redAccent,
                          size: 22,
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Tetőetető van a kaptáron! Szublimálásnál a szöktető fenn maradhat, de a tetőetetőt le kell venni.',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: GridView.count(
                    crossAxisCount: 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: 1.1,
                    children: [
                      _buildTile(
                        context,
                        icon: Icons.flash_on,
                        color: feederOnHive ? Colors.redAccent : Colors.orange,
                        label: 'Egyszeri\nszublimálás',
                        onPressed: () async {
                          final ok = await guardOxalicSublimationFeeder(
                            context,
                            liveHive,
                            repository,
                          );
                          if (!ok || !context.mounted) return;
                          confirmAction(context, 'Egyszeri szublimálás', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'oxalsav_egyszeri',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Egyszeri szublimálás naplózva.'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          });
                        },
                      ),
                      _buildTile(
                        context,
                        icon: Icons.repeat,
                        color: feederOnHive
                            ? Colors.redAccent
                            : Colors.amberAccent,
                        label: 'Sorozat-\nszublimálás',
                        onPressed: () async {
                          final ok = await guardOxalicSublimationFeeder(
                            context,
                            liveHive,
                            repository,
                          );
                          if (!ok || !context.mounted) return;
                          confirmAction(context, 'Sorozatszublimálás', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'oxalsav_sorozat',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Sorozatszublimálás ütemezve.'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          });
                        },
                      ),
                      _buildTile(
                        context,
                        icon: Icons.layers,
                        color: Colors.brown.shade300,
                        label: 'Tartós hordozó',
                        onPressed: () {
                          confirmAction(context, 'Tartós hordozó', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'tarto_hordozo',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Tartós hordozós oxálsav naplózva.',
                                ),
                                backgroundColor: Colors.green,
                              ),
                            );
                          });
                        },
                      ),
                      _buildTile(
                        context,
                        icon: Icons.water_drop,
                        color: Colors.tealAccent,
                        label: 'Csurgatás',
                        onPressed: () {
                          confirmAction(context, 'Csurgatás', () {
                            repository.logTreatmentIntervention(
                              hive: liveHive,
                              category: 'atkairtas',
                              treatmentName: 'Oxálsavas csurgatás',
                              details:
                                  'Atkairtás: Oxálsavas csurgatás elvégezve.',
                              newProtocol: 'oxalsav_egyszeri',
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Oxálsavas csurgatás naplózva.'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          });
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    Widget? customIcon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          customIcon ?? Icon(icon, size: 42, color: color),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _FeedingScreen extends StatelessWidget {
  final HiveData hive;
  final HiveRepository repository;

  const _FeedingScreen({required this.hive, required this.repository});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Etetés',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 1.1,
                children: [
                  _buildTile(
                    context,
                    customIcon: CandyIcon(size: 42, status: hive.feederStatus),
                    icon: Icons.water_drop,
                    color: getSyrupStatusColor(hive.feederStatus),
                    label: 'Szirup\n(+1 L)',
                    onPressed: () {
                      repository.pumpSyrup(
                        repository.syrupPump,
                        1.0,
                        hive.name,
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('1 liter szirup etetés naplózva.'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.cookie,
                    color: Colors.amber,
                    label: 'Cukorlepény',
                    onPressed: () {
                      repository.logTreatmentIntervention(
                        hive: hive,
                        category: 'etetes',
                        treatmentName: 'Cukorlepény etetés',
                        details: 'Etetés: Cukorlepény felhelyezve.',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Cukorlepény etetés naplózva.'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.egg,
                    color: Colors.amber.shade300,
                    label: 'Fehérjés lepény',
                    onPressed: () {
                      repository.logTreatmentIntervention(
                        hive: hive,
                        category: 'etetes',
                        treatmentName: 'Fehérjés lepény etetés',
                        details: 'Etetés: Fehérjés (virágporpótló) lepény felhelyezve.',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Fehérjés lepény etetés naplózva.'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    },
                  ),
                  _buildTile(
                    context,
                    icon: Icons.medical_services,
                    color: Colors.deepOrangeAccent,
                    label: 'Gyógyszeres lepény',
                    onPressed: () {
                      repository.logTreatmentIntervention(
                        hive: hive,
                        category: 'etetes',
                        treatmentName: 'Gyógyszeres lepény etetés',
                        details:
                            'Etetés / kezelés: Gyógyszeres lepény felhelyezve.',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Gyógyszeres lepény etetés naplózva.'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(
    BuildContext context, {
    required IconData icon,
    Widget? customIcon,
    required Color color,
    required String label,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: color,
        side: BorderSide(color: color.withAlpha(120), width: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        elevation: 4,
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          customIcon ?? Icon(icon, size: 42, color: color),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// NÉPESSÉG FELERŐSÍTÉSE KÉPERNYŐ (Fias kerettel és/vagy dajkaméhekkel)
// ============================================================================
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

class _ColonyStrengtheningScreenState
    extends State<_ColonyStrengtheningScreen> {
  // 'brood' = Csak fias kerettel, 'nurse' = Csak dajkaméhekkel, 'both' = Fias keret + Dajkaméhek
  String _mode = 'brood';
  int _broodFrameCount = 1;
  int? _nurseBeeFrameCount;
  int get _nurseFrames => _nurseBeeFrameCount ?? 1;
  set _nurseFrames(int val) => _nurseBeeFrameCount = val;
  HiveData? _selectedDonorHive;

  bool get _usesBroodFrames => _mode == 'brood' || _mode == 'both';
  bool get _usesNurseBees => _mode == 'nurse' || _mode == 'both';

  void _commitStrengthening() {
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
                                  ? () => setState(() => _broodFrameCount--)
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
                                  ? () => setState(() => _broodFrameCount++)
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
                            ? 'Pluszban berázott dajkaméhek mennyisége:'
                            : 'Kaptárba rázott dajkaméhek mennyisége:',
                        style: const TextStyle(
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
                                  ? () => setState(() => _nurseFrames--)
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
                                  ? () => setState(() => _nurseFrames++)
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
        onPressed: () => setState(() => _mode = id),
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

  Future<void> _openDonorPickerSheet(List<HiveData> eligibleDonors) async {
    final searchCtrl = TextEditingController();
    String filter = 'recommended'; // recommended | all | donor | honey | reserve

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
    Future<void>.delayed(const Duration(milliseconds: 350), searchCtrl.dispose);
    if (mounted) {
      setState(() => _selectedDonorHive = picked);
    }
  }
}

// ============================================================================
// TELJES KÉPERNYŐS CSALÁD FUNKCIÓ & MESTERTERV NÉZET (Kesztyűbarát rácsok)
// ============================================================================
class FamilyFunctionScreen extends StatefulWidget {
  final HiveData hive;
  final HiveRepository repository;

  const FamilyFunctionScreen({
    super.key,
    required this.hive,
    required this.repository,
  });

  static Future<void> open(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    return Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => FamilyFunctionScreen(
          hive: repository.resolveLiveHive(hive),
          repository: repository,
        ),
      ),
    );
  }

  @override
  State<FamilyFunctionScreen> createState() => _FamilyFunctionScreenState();
}

class _FamilyFunctionScreenState extends State<FamilyFunctionScreen> {
  String _selectedCategory = 'Gyűjtő';
  String _selectedSubFunction = 'méz';
  String _selectedPlanType = 'petes_mesterterv';

  bool get _isBreedingCategory => _selectedCategory == 'Tenyész';

  @override
  void initState() {
    super.initState();
    _syncSelectionFromHive(widget.hive);
  }

  void _syncSelectionFromHive(HiveData hive) {
    final String raw = hive.familyFunction.trim();
    final String lower = raw.toLowerCase();
    final String cat = normalizeHiveFamilyFunctionCategory(raw);

    if (hive.isQuarantined || cat == 'hans') {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'Hans';
      _selectedPlanType = 'grumpy_cat';
    } else if (lower == 'anyacsere' || hive.isQueenReplacementActive) {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'anyacsere';
      _selectedPlanType = 'anyacsere_folyamat';
    } else if (lower.contains('szezon')) {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'szezon végén';
      _selectedPlanType = 'oxalsav_egyszeri';
    } else if (cat == 'cull') {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'selejt';
      _selectedPlanType = 'felerosites_mesterterv';
    } else if (hive.isDemaree || lower.contains('szapor')) {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'szaporitas_demaree';
      _selectedPlanType = 'demaree_szaporitas';
    } else if (lower == 'starter') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'starter';
      _selectedPlanType = 'alcas_mesterterv';
    } else if (cat == 'nurse') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'dajka';
      _selectedPlanType = 'alcas_mesterterv';
    } else if (cat == 'donor') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'donor';
      _selectedPlanType = 'petes_mesterterv';
    } else if (cat == 'breeder') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'törzscsalád';
      _selectedPlanType = 'oxalsav_sorozat';
    } else if (cat == 'drone_breeder') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'apa';
      _selectedPlanType = 'hereskeret';
    } else if (cat == 'reserve') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'tartalék';
      _selectedPlanType = 'petes_mesterterv';
    } else if (cat == 'propolis' || hive.hasPropolisGrid) {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'propolisz';
      _selectedPlanType = 'hereskeret';
    } else if (cat == 'pollen' || hive.hasActivePollenTrap) {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'pollen';
      _selectedPlanType = 'alcas_mesterterv';
    } else if (lower.contains('méhméreg') || lower.contains('mehmereg')) {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'méhméreg';
      _selectedPlanType = 'grumpy_cat';
    } else {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'méz';
      _selectedPlanType = 'petes_mesterterv';
    }

    if (hive.protocol != null && hive.protocol!.trim().isNotEmpty) {
      final String normProto = HiveRepository.normalizeWorkflowCode(
        hive.protocol!,
      );
      if (widget.repository.getWorkflowTemplate(normProto) != null) {
        _selectedPlanType = normProto;
      }
    }
  }

  List<Map<String, dynamic>> _getSubFunctions() {
    if (_selectedCategory == 'Gyűjtő') {
      return [
        {
          'id': 'méz',
          'label': 'Méz',
          'icon': Icons.breakfast_dining,
          'plan': 'petes_mesterterv',
        },
        {
          'id': 'pollen',
          'label': 'Pollen',
          'icon': Icons.spa,
          'plan': 'alcas_mesterterv',
        },
        {
          'id': 'propolisz',
          'label': 'Propolisz',
          'icon': Icons.texture,
          'plan': 'hereskeret',
        },
        {
          'id': 'méhméreg',
          'label': 'Méhméreg',
          'icon': Icons.dangerous,
          'plan': 'grumpy_cat',
        },
      ];
    } else if (_selectedCategory == 'Tenyész') {
      return [
        {
          'id': 'dajka',
          'label': 'Dajka',
          'icon': Icons.child_care,
          'plan': 'alcas_mesterterv',
        },
        {
          'id': 'donor',
          'label': 'Donor',
          'icon': Icons.group,
          'plan': 'petes_mesterterv',
        },
        {
          'id': 'starter',
          'label': 'Starter',
          'icon': Icons.bolt,
          'plan': 'alcas_mesterterv',
        },
        {
          'id': 'törzscsalád',
          'label': 'Törzscsalád',
          'icon': Icons.workspace_premium,
          'plan': 'oxalsav_sorozat',
        },
        {'id': 'apa', 'label': 'Apa', 'icon': Icons.male, 'plan': 'hereskeret'},
        {
          'id': 'szaporitas_demaree',
          'label': 'Szaporítás\n(Demaree)',
          'icon': Icons.call_split,
          'plan': 'demaree_szaporitas',
        },
        {
          'id': 'tartalék',
          'label': 'Tartalék / Raj',
          'icon': Icons.shield_outlined,
          'plan': 'petes_mesterterv',
        },
      ];
    } else {
      return [
        {
          'id': 'selejt',
          'label': 'Selejt család',
          'icon': Icons.call_merge,
          'plan': 'felerosites_mesterterv',
        },
        {
          'id': 'anyacsere',
          'label': 'Anyacsere',
          'icon': Icons.emergency,
          'plan': 'anyacsere_folyamat',
        },
        {
          'id': 'szezon végén',
          'label': 'Szezon végén',
          'icon': Icons.timer_off,
          'plan': 'oxalsav_egyszeri',
        },
        {
          'id': 'Hans',
          'label': 'Hans (Elpusztítás)',
          'icon': Icons.local_fire_department,
          'plan': 'grumpy_cat',
        },
      ];
    }
  }

  void _executeFunctionSelection(Map<String, dynamic> item) {
    if (widget.hive.isQuarantined && item['id'] != 'Hans') {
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
              Icon(Icons.warning, color: Colors.redAccent, size: 24),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Karantén Zárlat!',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'Ez a kaptár nyúlós költésrothadás miatti szigorú hatósági zárlat alatt áll!\n\n'
            'A TELJES TORONY fertőzöttnek minősül: sem fiók, sem keret nem kerülhet át máshova, '
            'és nem használható donor-, dajka- vagy gyűjtőcsaládként!',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text(
                'Megértettem',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
      return;
    }

    setState(() {
      _selectedSubFunction = item['id'];
      _selectedPlanType = item['plan'];
    });

    if (item['id'] == 'anyacsere') {
      widget.hive.queenReplacementState = 'needs_replacement';
      widget.repository.setHiveWorkflowStep(
        widget.hive.id,
        'anyasitas',
        'needs_replacement',
      );
      widget.hive.status = 'red';
      if (widget.hive.queen != null) widget.hive.queen!.needsReplacement = true;
      widget.hive.familyFunction = _selectedSubFunction;
      widget.repository.updateHive(
        widget.hive,
        historyEventType: 'anyacsere_jeloles',
        historyDescription:
            'Család funkció módosítva: anyacsere (sürgős csere megjelölve).',
      );
    } else if (item['id'] == 'Hans') {
      widget.repository.activateHansProtocol(widget.hive);
    } else {
      if (item['id'] == 'szaporitas_demaree') {
        widget.repository.setHiveDemareeMode(widget.hive, true);
      }
      widget.hive.familyFunction = _selectedSubFunction;
      widget.repository.updateHive(
        widget.hive,
        historyEventType: 'funkcio_valtozas',
        historyDescription: 'Család funkció módosítva: $_selectedSubFunction.',
      );
    }

    if (_isBreedingCategory) {
      // Tenyész esetén csak eltároljuk, a tervet a lenti gomb indítja
    } else {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Család funkció rögzítve: $_selectedSubFunction'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _onSubFunctionSelected(Map<String, dynamic> item) {
    if (item['id'] == 'Hans') {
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
              Icon(
                Icons.local_fire_department,
                color: Colors.redAccent,
                size: 28,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Figyelem: Hans-protokoll!',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'A Hans nem egy selejt család, hanem AZONNALI ÉS TELJES ELPUSZTÍTÁST jelent!\n\n'
            'Alkalmazása: Nyúlós költésrothadás miatti hatósági karantén és kénlapos megsemmisítés.\n\n'
            '⚠️ SZIGORÚ SZABÁLY: A NYÚLÓS KÖLTÉSROTHADÁSNÁL A TELJES TORONY (minden fészek- és méztéri fiók, aljdeszka, etető, keretek, mézkészlet) KARANTÉN ZÁRLAT ALÁ KERÜL!\n\n'
            'Ebből a kaptárból szigorúan TILOS bármilyen fiókot, keretet, fiasítást, mézet vagy népet átadni más családoknak vagy a pergetőbe!\n\n'
            'Biztosan elpusztításra és zárlatra ítéled ezt a családot?',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _executeFunctionSelection(item);
              },
              child: const Text('Igen, végrehajtom'),
            ),
          ],
        ),
      );
    } else {
      final String targetId = item['id'] as String;
      final mismatches = findExistingTowerMismatchesForFunction(
        widget.hive,
        targetId,
      );
      if (mismatches.isNotEmpty) {
        showFunctionChangeTowerMismatchDialog(
          context: context,
          hive: widget.hive,
          newFunctionLabel: getHiveFamilyFunctionLabel(targetId),
          mismatches: mismatches,
          onConfirm: () => _executeFunctionSelection(item),
        );
        return;
      }
      _executeFunctionSelection(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Család funkció & Mesterterv',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildLiveColonyAndTowerStateBanner(),
              const SizedBox(height: 12),
              const Text(
                '1. Válassz kategóriát:',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _buildCategoryButton(
                      label: 'Gyűjtő',
                      icon: Icons.opacity,
                      isSelected: _selectedCategory == 'Gyűjtő',
                      onTap: () {
                        setState(() {
                          _selectedCategory = 'Gyűjtő';
                          final fnCat = normalizeHiveFamilyFunctionCategory(
                            widget.hive.familyFunction,
                          );
                          if (fnCat == 'propolis' ||
                              widget.hive.hasPropolisGrid) {
                            _selectedSubFunction = 'propolisz';
                            _selectedPlanType = 'hereskeret';
                          } else if (fnCat == 'pollen' ||
                              widget.hive.hasActivePollenTrap) {
                            _selectedSubFunction = 'pollen';
                            _selectedPlanType = 'alcas_mesterterv';
                          } else {
                            _selectedSubFunction = 'méz';
                            _selectedPlanType = 'petes_mesterterv';
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildCategoryButton(
                      label: 'Tenyész',
                      icon: Icons.workspace_premium,
                      isSelected: _selectedCategory == 'Tenyész',
                      onTap: () {
                        setState(() {
                          _selectedCategory = 'Tenyész';
                          final fnCat = normalizeHiveFamilyFunctionCategory(
                            widget.hive.familyFunction,
                          );
                          if (widget.hive.isDemaree) {
                            _selectedSubFunction = 'szaporitas_demaree';
                            _selectedPlanType = 'demaree_szaporitas';
                          } else if (fnCat == 'donor') {
                            _selectedSubFunction = 'donor';
                            _selectedPlanType = 'petes_mesterterv';
                          } else if (fnCat == 'breeder') {
                            _selectedSubFunction = 'törzscsalád';
                            _selectedPlanType = 'oxalsav_sorozat';
                          } else if (fnCat == 'drone_breeder') {
                            _selectedSubFunction = 'apa';
                            _selectedPlanType = 'hereskeret';
                          } else if (fnCat == 'reserve') {
                            _selectedSubFunction = 'tartalék';
                            _selectedPlanType = 'petes_mesterterv';
                          } else {
                            _selectedSubFunction = 'dajka';
                            _selectedPlanType = 'alcas_mesterterv';
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildCategoryButton(
                      label: 'Felszámol',
                      icon: Icons.cancel_outlined,
                      isSelected: _selectedCategory == 'Felszámol',
                      onTap: () {
                        setState(() {
                          _selectedCategory = 'Felszámol';
                          if (widget.hive.isQuarantined) {
                            _selectedSubFunction = 'Hans';
                            _selectedPlanType = 'grumpy_cat';
                          } else if (widget.hive.isQueenReplacementActive) {
                            _selectedSubFunction = 'anyacsere';
                            _selectedPlanType = 'anyacsere_folyamat';
                          } else {
                            _selectedSubFunction = 'szezon végén';
                            _selectedPlanType = 'oxalsav_egyszeri';
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              const Text(
                '2. Válassz részletes funkciót:',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),

              Expanded(
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: 1.2,
                  ),
                  itemCount: _getSubFunctions().length,
                  itemBuilder: (context, index) {
                    final item = _getSubFunctions()[index];
                    final isSelected =
                        _selectedSubFunction == item['id'] ||
                        (item['id'] == 'törzscsalád' &&
                            _selectedSubFunction == 'anya');
                    return ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isSelected
                            ? Colors.amber
                            : const Color(0xFF1E293B),
                        foregroundColor: isSelected
                            ? Colors.black
                            : Colors.amberAccent,
                        side: BorderSide(
                          color: isSelected
                              ? Colors.amberAccent
                              : Colors.white24,
                          width: isSelected ? 2 : 1,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        elevation: 4,
                      ),
                      onPressed: () => _onSubFunctionSelected(item),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          item['id'] == 'méz'
                              ? HoneyPotIcon(
                                  size: 42,
                                  color: isSelected
                                      ? Colors.black
                                      : Colors.amberAccent,
                                )
                              : Icon(
                                  item['icon'],
                                  size: 42,
                                  color: isSelected
                                      ? Colors.black
                                      : Colors.amberAccent,
                                ),
                          const SizedBox(height: 10),
                          Text(
                            item['label'],
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: isSelected ? Colors.black : Colors.white,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),

              if (_isBreedingCategory) ...[
                _buildPlanSelector(),
                const SizedBox(height: 12),
              ],

              if (_isBreedingCategory)
                SizedBox(
                  width: double.infinity,
                  height: 70,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () async {
                      if (_selectedPlanType == 'oxalsav_sorozat' ||
                          _selectedPlanType == 'oxalsav_egyszeri') {
                        final ok = await guardOxalicSublimationFeeder(
                          context,
                          widget.hive,
                          widget.repository,
                        );
                        if (!ok || !context.mounted) return;
                      }
                      if (_selectedSubFunction == 'szaporitas_demaree' ||
                          _selectedPlanType == 'demaree_szaporitas') {
                        widget.repository.setHiveDemareeMode(
                          widget.hive,
                          true,
                        );
                      }
                      widget.hive.familyFunction = _selectedSubFunction;
                      widget.repository.updateHive(
                        widget.hive,
                        historyEventType: 'funkcio_valtozas',
                        historyDescription:
                            'Tenyész funkció rögzítve: $_selectedSubFunction.',
                      );
                      widget.repository.schedulePlanForHive(
                        widget.hive.id,
                        _selectedPlanType,
                        DateTime.now(),
                      );
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Funkció rögzítve: $_selectedSubFunction | Mesterterv elindítva!',
                          ),
                          backgroundColor: Colors.green,
                        ),
                      );
                    },
                    icon: const Icon(Icons.play_arrow, size: 28),
                    label: Text(
                      'Terv indítása: ${widget.repository.getWorkflowTemplate(_selectedPlanType)?.name.split(' (').first ?? _selectedSubFunction}',
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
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

  Widget _buildLiveColonyAndTowerStateBanner() {
    final hive = widget.hive;
    final String fnCat = normalizeHiveFamilyFunctionCategory(
      hive.familyFunction,
    );
    final String fnLabel = getHiveFamilyFunctionLabel(hive.familyFunction);
    final int honeyCount = hive.boxes
        .where((b) => b.isFrameBox && hive.resolveBoxRole(b) == 'honey')
        .length;
    final bool hasFeeder = hive.hasFeeder;
    final bool honeyConflict =
        honeyCount > 0 && (fnCat == 'propolis' || fnCat == 'pollen');
    final bool feederConflict =
        hasFeeder && (fnCat == 'propolis' || fnCat == 'honey');
    final bool missingPropolisGrid =
        fnCat == 'propolis' && !hive.hasPropolisGrid;
    final String? activeProtoName =
        (hive.protocol != null && hive.protocol!.trim().isNotEmpty)
        ? (widget.repository
                  .getWorkflowTemplate(
                    HiveRepository.normalizeWorkflowCode(hive.protocol!),
                  )
                  ?.name ??
              hive.protocol!)
        : null;

    Widget chip({
      required IconData icon,
      required String text,
      required Color color,
      bool warning = false,
    }) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withAlpha(warning ? 48 : 30),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: warning ? 1.6 : 1.1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              text,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (honeyConflict || feederConflict || missingPropolisGrid)
              ? Colors.orangeAccent
              : Colors.tealAccent.withAlpha(140),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.hive, color: Colors.amberAccent, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${hive.name} • Jelenlegi: $fnLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (widget.repository.isHivePendingSync(hive.id))
                const Icon(
                  Icons.sync_rounded,
                  color: Colors.cyanAccent,
                  size: 16,
                ),
            ],
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (hive.hasPropolisGrid)
                chip(
                  icon: Icons.texture,
                  text: 'Propoliszháló fenn',
                  color: Colors.amberAccent,
                ),
              if (missingPropolisGrid)
                chip(
                  icon: Icons.warning_amber_rounded,
                  text: 'Propoliszháló nincs fenn',
                  color: Colors.orangeAccent,
                  warning: true,
                ),
              if (hive.hasActivePollenTrap)
                chip(
                  icon: Icons.spa,
                  text: 'Virágporgyűjtő aktív',
                  color: Colors.orangeAccent,
                ),
              if (honeyCount > 0)
                chip(
                  icon: honeyConflict
                      ? Icons.warning_amber_rounded
                      : Icons.inventory_2,
                  text: honeyConflict
                      ? 'Méztér fenn ($honeyCount db) – ütközés!'
                      : 'Méztér: $honeyCount db',
                  color: honeyConflict ? Colors.redAccent : Colors.amber,
                  warning: honeyConflict,
                ),
              if (hasFeeder)
                chip(
                  icon: feederConflict
                      ? Icons.warning_amber_rounded
                      : Icons.water_drop,
                  text: feederConflict
                      ? 'Tetőetető fenn – ütközés!'
                      : 'Tetőetető fenn',
                  color: feederConflict
                      ? Colors.redAccent
                      : Colors.lightBlueAccent,
                  warning: feederConflict,
                ),
              if (hive.isDemaree)
                chip(
                  icon: Icons.call_split,
                  text: 'Demaree aktív',
                  color: Colors.purpleAccent,
                ),
              if (!hive.hasPropolisGrid &&
                  !missingPropolisGrid &&
                  !hive.hasActivePollenTrap &&
                  honeyCount == 0 &&
                  !hasFeeder &&
                  !hive.isDemaree)
                chip(
                  icon: Icons.check_circle_outline,
                  text: 'Alap fészekfiók',
                  color: Colors.tealAccent,
                ),
              if (activeProtoName != null)
                chip(
                  icon: Icons.playlist_add_check,
                  text: 'Terv: $activeProtoName',
                  color: Colors.tealAccent,
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Mesterterv / folyamat választó (az adatbázisban szerkeszthető sablonokból).
  Widget _buildPlanSelector() {
    final repo = widget.repository;
    final String current = HiveRepository.normalizeWorkflowCode(
      _selectedPlanType,
    );
    final templates = repo.workflowTemplates
        .where(
          (t) =>
              t.isActive &&
              t.mode == 'schedule_plan' &&
              (t.category == 'anyaneveles' ||
                  t.code == 'hereskeret' ||
                  t.code == current),
        )
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '3. Válassz mestertervet (Iroda → Folyamatok menüben szerkeszthető):',
          style: TextStyle(
            color: Colors.white70,
            fontSize: 13,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 78,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: templates.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, i) {
              final t = templates[i];
              final bool sel = t.code == current;
              final int stepCount = repo.getStepsForWorkflow(t.code).length;
              final int days = repo.getWorkflowTotalDays(t.code);
              return InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _selectedPlanType = t.code),
                child: Container(
                  width: 210,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: sel
                        ? Colors.tealAccent.withValues(alpha: 0.18)
                        : const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: sel ? Colors.tealAccent : Colors.white24,
                      width: sel ? 2 : 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Icon(
                            sel
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            color: sel ? Colors.tealAccent : Colors.white38,
                            size: 16,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              t.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: sel ? Colors.white : Colors.white70,
                                fontWeight: FontWeight.bold,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$stepCount lépés • $days nap',
                        style: TextStyle(
                          color: sel ? Colors.tealAccent : Colors.white38,
                          fontSize: 11,
                        ),
                      ),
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

  Widget _buildCategoryButton({
    required String label,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          color: isSelected ? Colors.teal.shade700 : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? Colors.tealAccent : Colors.white24,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              color: isSelected ? Colors.white : Colors.tealAccent,
              size: 26,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : Colors.white70,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TowerScanScreen extends StatelessWidget {
  final HiveData hive;
  final BoxElement broodBox;
  final HiveRepository repository;
  const _TowerScanScreen({
    required this.hive,
    required this.broodBox,
    required this.repository,
  });
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('Torony beolvasása')));
}
