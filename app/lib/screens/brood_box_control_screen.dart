// Main control dashboard for a brood box (or Demaree/honey box) within a hive.
//
// Displays colony status color selectors, relapse warnings, upper-box escape board
// controls, and navigation tiles to sensors, tower configuration, investigations,
// treatments, and colony function / master plans.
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

part 'brood_box_treatments_part.dart';
part 'brood_box_strengthening_part.dart';
part 'brood_box_family_function_part.dart';

/// Control hub screen for inspecting and managing a specific [broodBox] of [hive].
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

/// Manages repository change subscriptions and dispatches sub-screen flows
/// for status updates, treatments, inspections, and configuration.
class _BroodBoxControlScreenState extends State<BroodBoxControlScreen> {
  final HiveRepository _repository = HiveRepository.instance;

  /// Subscribes to [HiveRepository] updates so UI reflects live hive edits.
  @override
  void initState() {
    super.initState();
    _repository.addListener(_onRepoChanged);
  }

  /// Unsubscribes from [HiveRepository] on widget disposal.
  @override
  void dispose() {
    _repository.removeListener(_onRepoChanged);
    super.dispose();
  }

  /// Triggers a widget rebuild when repository data changes.
  void _onRepoChanged() {
    if (mounted) setState(() {});
  }

  /// Returns whether the hive currently has any honey super attached.
  bool _hasHoneySuper() {
    return widget.hive.hasHoneySuper;
  }

  /// Prompts for confirmation before running a treatment when a honey super is present
  /// to prevent honey contamination; runs [onConfirmed] immediately otherwise.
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

  /// Updates the hive's manual traffic-light status color and logs the change.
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

  /// Navigates to the bottom-up tower scanning wizard screen.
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

  /// Navigates to the full-screen telemetry and sensor readout view for this hive.
  void _showSensorsScreen(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _SensorsScreen(hive: widget.hive),
      ),
    );
  }

  /// Opens tower configuration options after verifying the hive is not locked.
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

  /// Opens colony investigations if no extra boxes are stacked on top of the brood box.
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

  /// Opens treatment workflows if no blocking boxes are present on the hive tower.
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

  /// Opens the colony function and master plan selector screen.
  Future<void> _showMasterPlansScreen(BuildContext context) async {
    await FamilyFunctionScreen.open(context, widget.hive, _repository);
    if (mounted) setState(() {});
  }

  /// Builds the brood box control dashboard with live repository updates.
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
              // Determine whether this box is the bottom-most brood box and inspect escape-board placement.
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
                  // Warning banner if the colony relapsed after strengthening.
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
                  // Escape-board quick insert card for non-bottom brood boxes.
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
                  // Color-coded colony status selector row.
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

                  // Primary 2x2 grid of glove-friendly action tiles + master plan button.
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

  /// Builds a color-coded pill button for selecting the colony's status.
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

  /// Builds a large, glove-friendly square action tile with an icon or custom graphic.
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
// UNIFIED FULL-SCREEN ICON SUBMENUS (Glove-friendly grids)
// ============================================================================

/// Full-screen grid displaying real-time internal temperature, humidity,
/// microphone health, acoustic status, hive scale weight, and battery voltage.
class _SensorsScreen extends StatelessWidget {
  final HiveData hive;
  const _SensorsScreen({required this.hive});

  /// Builds the 2-column sensor card grid.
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

/// Submenu allowing the user to choose between manual tower editing and QR tower scanning.
class _ConfigOptionsScreen extends StatelessWidget {
  final HiveData hive;
  final VoidCallback onManualEdit;
  final VoidCallback onScanTower;

  const _ConfigOptionsScreen({
    required this.hive,
    required this.onManualEdit,
    required this.onScanTower,
  });

  /// Builds the two-option configuration grid.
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

  /// Builds a large configuration option tile inside [_ConfigOptionsScreen].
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

/// Placeholder screen for bottom-up hive tower scanning.
class _TowerScanScreen extends StatelessWidget {
  final HiveData hive;
  final BoxElement broodBox;
  final HiveRepository repository;
  const _TowerScanScreen({
    required this.hive,
    required this.broodBox,
    required this.repository,
  });

  /// Builds the scaffold for the tower scanning screen.
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('Torony beolvasása')));
}
