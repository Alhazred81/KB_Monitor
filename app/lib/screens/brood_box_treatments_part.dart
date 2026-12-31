/// Investigations, treatments, Varroa mite control, medication, and feeding
/// screen parts for `brood_box_control_screen.dart`.
/// Contains camera/AR inspection entry points, safety guards (quarantine,
/// extra-box, feeder, and Varroa drop checks), and glove-friendly treatment grids.
part of 'brood_box_control_screen.dart';

/// Hub screen for hive inspection workflows (camera-based Varroa count and AR nest inspection).
class InvestigationsScreen extends StatefulWidget {
  final HiveData hive;
  final HiveRepository repository;

  const InvestigationsScreen({
    super.key,
    required this.hive,
    required this.repository,
  });

  /// Navigates to [InvestigationsScreen] using the latest live [HiveData] instance.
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

/// Manages optional inline scanner camera lifecycle, torch state, and navigation tiles.
class _InvestigationsScreenState extends State<InvestigationsScreen> {
  MobileScannerController? _scannerController;
  bool _isCameraActive = false;
  bool _isTorchOn = false;
  final bool _pullOutBoard = true;

  /// Enables or disables the inline barcode/scanner camera preview and manages controller lifecycle.
  void _setInvestigationsCamera(bool active) {
    if (_isCameraActive == active) return;
    if (active) {
      _scannerController?.dispose();
      _scannerController = MobileScannerController(
        torchEnabled: false,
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
    setState(() {
      _isCameraActive = active;
      _isTorchOn = false;
    });
  }

  /// Safely toggles the camera flashlight and updates local torch UI state.
  Future<void> _toggleInvestigationsTorch() async {
    final controller = _scannerController;
    if (controller == null) return;
    await controller.safeToggleTorch();
    if (mounted) {
      setState(() => _isTorchOn = !_isTorchOn);
    }
  }

  @override
  void dispose() {
    _scannerController?.dispose();
    _scannerController = null;
    super.dispose();
  }

  /// Persists a Varroa mite analysis record and closes the active camera overlay.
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
    // Intercept back navigation while the inline camera is open so back closes the camera first.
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
        // Render full-screen camera overlay when active; otherwise show inspection option tiles.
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
                          children: [
                            // Glove-friendly flashlight toggle button.
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _isTorchOn
                                    ? Colors.amberAccent
                                    : Colors.black87,
                                foregroundColor: _isTorchOn
                                    ? Colors.black
                                    : Colors.white,
                                side: BorderSide(
                                  color: _isTorchOn
                                      ? Colors.white
                                      : Colors.amberAccent,
                                  width: 2,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                minimumSize: const Size(106, 48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                elevation: 5,
                              ),
                              onPressed: _toggleInvestigationsTorch,
                              icon: Icon(
                                _isTorchOn
                                    ? Icons.flash_on
                                    : Icons.flash_off,
                                size: 22,
                                color: _isTorchOn
                                    ? Colors.black
                                    : Colors.amberAccent,
                              ),
                              label: Text(
                                _isTorchOn ? 'Vaku BE' : 'Vaku',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            // Glove-friendly camera switch button.
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.black87,
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                  width: 2,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                minimumSize: const Size(110, 48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                elevation: 5,
                              ),
                              onPressed: () {
                                _scannerController?.safeSwitchCamera();
                                if (_isTorchOn) {
                                  setState(() => _isTorchOn = false);
                                }
                              },
                              icon: const Icon(
                                Icons.cameraswitch,
                                size: 22,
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
                            const Spacer(),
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

  /// Builds a large glove-friendly inspection launch button.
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

/// Strict safety guard before oxalic acid sublimation:
/// An escapement (`escapement`) may stay on the hive, but a top feeder (`feeder`) MUST NOT remain!
/// Prompts the user to remove the feeder box and offers a one-tap removal action.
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
            // Remove every feeder box on the hive before continuing with sublimation.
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

/// Top-level hub screen for hive treatments and colony interventions
/// (mite control, medication, feeding, queen replacement, and strengthening).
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

  /// Validates quarantine and box-stacking preconditions before opening [TreatmentsScreen].
  static Future<void> open(
    BuildContext context,
    HiveData hive,
    HiveRepository repository, {
    Function(BuildContext, String, VoidCallback)? confirmAction,
  }) async {
    final HiveData liveHive = repository.resolveLiveHive(hive);
    // Block all treatments on colonies under Hans-protocol quarantine.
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
    // Block treatments when extra non-feeder/non-escapement boxes are present on the hive.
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

  /// Prompts for confirmation when a honey super is installed (honey contamination risk),
  /// or delegates to the injected [confirmAction] callback if provided.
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
            // 2-column grid of primary treatment categories.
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

  /// Builds a large glove-friendly treatment category tile.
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

/// Glove-friendly dialog for manually entering fallen Varroa mite counts.
/// Returns `true` only when the user chooses `'save_and_treat'` to continue
/// directly into the mite treatment flow:
/// - `'save_and_treat'`: saves the mite count and proceeds to finalize treatment
/// - `'save_only'`: saves the mite count measurement without starting treatment
/// - `null` / `'cancel'`: cancels without saving
Future<bool> _showManualVarroaDropDialog(
  BuildContext context,
  HiveData hive,
  HiveRepository repository,
) async {
  int miteCount = 0;
  int daysInserted = 3;
  final TextEditingController countCtrl = TextEditingController(text: '0');

  final String? action = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (dialogCtx, setDialogState) {
        final double daily = daysInserted > 0
            ? miteCount / daysInserted
            : miteCount.toDouble();
        // Synchronizes numeric stepper updates with the text field and keeps cursor at end.
        void updateCount(int next) {
          final clamped = next.clamp(0, 9999);
          setDialogState(() {
            miteCount = clamped;
            countCtrl.text = '$clamped';
            countCtrl.selection = TextSelection.collapsed(
              offset: countCtrl.text.length,
            );
          });
        }

        return AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.tealAccent, width: 1.4),
          ),
          title: const Row(
            children: [
              Icon(Icons.edit_note, color: Colors.tealAccent, size: 26),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Kézi atkaszám megadás',
                  style: TextStyle(
                    color: Colors.tealAccent,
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
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Lehullott atkák száma (db):',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    SizedBox(
                      height: 46,
                      width: 48,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                        ),
                        onPressed: () => updateCount(miteCount - 1),
                        child: const Text(
                          '-1',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: countCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onChanged: (v) {
                          final parsed = int.tryParse(v.trim());
                          if (parsed != null && parsed >= 0) {
                            setDialogState(
                              () => miteCount = parsed.clamp(0, 9999),
                            );
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 46,
                      width: 48,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                        ),
                        onPressed: () => updateCount(miteCount + 1),
                        child: const Text(
                          '+1',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      height: 46,
                      width: 48,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                          foregroundColor: Colors.amberAccent,
                          side: const BorderSide(color: Colors.amberAccent),
                        ),
                        onPressed: () => updateCount(miteCount + 5),
                        child: const Text(
                          '+5',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text(
                  'Aljdeszka bentléti idő (nap):',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [1, 2, 3, 5, 7].map((d) {
                    final selected = daysInserted == d;
                    return ChoiceChip(
                      label: Text('$d nap'),
                      selected: selected,
                      selectedColor: Colors.teal,
                      backgroundColor: const Color(0xFF0F172A),
                      labelStyle: TextStyle(
                        color: selected ? Colors.white : Colors.white70,
                        fontWeight: FontWeight.bold,
                      ),
                      onSelected: (_) =>
                          setDialogState(() => daysInserted = d),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withAlpha(25),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.amberAccent.withAlpha(110),
                    ),
                  ),
                  child: Text(
                    'Számított napi atkahullás: ${daily.toStringAsFixed(1)} atka / nap',
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.teal,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: const Icon(Icons.check_circle_outline, size: 20),
                    label: const Text(
                      'Mentés & Kezelés kész',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    onPressed: () => Navigator.pop(ctx, 'save_and_treat'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white70,
                            side: const BorderSide(color: Colors.white24),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () => Navigator.pop(ctx, 'cancel'),
                          child: const Text('Mégse'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.tealAccent,
                            side: const BorderSide(color: Colors.tealAccent),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () => Navigator.pop(ctx, 'save_only'),
                          child: const Text(
                            'Csak mérés',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
      },
    ),
  );

  // Delay controller disposal until the dialog dismiss animation finishes.
  Future<void>.delayed(const Duration(milliseconds: 300), countCtrl.dispose);

  if (action != 'save_and_treat' && action != 'save_only') return false;

  // Record the manual Varroa count in the hive repository without altering board pull-out state.
  repository.addVarroaAnalysis(
    hive: hive,
    record: VarroaAnalysisRecord(
      id: 'varroa_manual_${hive.id}_${DateTime.now().millisecondsSinceEpoch}',
      hiveId: hive.id,
      localImagePath: 'manual_entry',
      capturedAt: DateTime.now(),
      miteCount: miteCount,
      daysInserted: daysInserted,
      isSyncedWithCloud: true,
    ),
    pullOutBoard: false,
  );
  return action == 'save_and_treat';
}

/// Pre-treatment prompt recommending a Varroa drop measurement (or sticky board reset)
/// before starting mite control so baseline infestation and treatment efficacy can be compared.
Future<bool> _guardVarroaDropBeforeMiteTreatment(
  BuildContext context,
  HiveData hive,
  HiveRepository repository,
  String treatmentName,
) async {
  final String? choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Colors.amberAccent, width: 1.5),
      ),
      title: const Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: Colors.amberAccent,
            size: 26,
          ),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Lehulló atka ellenőrzése',
              style: TextStyle(
                color: Colors.amberAccent,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'A(z) „$treatmentName” atkairtás megkezdése előtt érdemes tálcát/ragacsos lapot cserélni (nullázás) és ellenőrizni a lehulló atkát, hogy lásd a kiinduló fertőzöttséget és a kezelés eredményességét!',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          if (hive.dailyVarroaDrop > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.teal.withAlpha(35),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.tealAccent.withAlpha(110)),
              ),
              child: Text(
                'Utolsó mért érték: ${hive.dailyVarroaDrop.toStringAsFixed(1)} atka / nap',
                style: const TextStyle(
                  color: Colors.tealAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 46,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.indigoAccent,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.edit_note, size: 22),
                label: const Text(
                  'Kézi atkaszám megadása',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                onPressed: () => Navigator.pop(ctx, 'manual_entry'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 46,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.teal,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.bug_report, size: 20),
                label: const Text(
                  'Kamera / Aljdeszka mérés',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                onPressed: () => Navigator.pop(ctx, 'check_now'),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => Navigator.pop(ctx, 'cancel'),
                      child: const Text('Mégse'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.amber,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => Navigator.pop(ctx, 'proceed'),
                      child: const Text(
                        'Folytatás',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    ),
  );

  // Handle user choice: manual entry, camera counter navigation, or direct proceed.
  if (choice == 'manual_entry' && context.mounted) {
    final saved = await _showManualVarroaDropDialog(context, hive, repository);
    return saved;
  }
  if (choice == 'check_now' && context.mounted) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => VarroaCounterScreen(hive: hive)),
    );
    return false;
  }
  return choice == 'proceed';
}

/// Schedules an automatic post-treatment Varroa drop check task after mite treatment.
void _scheduleMiteTreatmentCheckTimer(
  HiveRepository repository,
  HiveData hive,
  String treatmentName,
) {
  final int hours = repository.varroaBoardDurationHours;
  final DateTime dueDate = DateTime.now().add(Duration(hours: hours));
  repository.addScheduledTask(
    ScheduledTask(
      id: 'varroa_check_${hive.id}_${DateTime.now().millisecondsSinceEpoch}',
      hiveId: hive.id,
      category: 'varroa',
      title: 'Atkairtás ellenőrzése ($treatmentName)',
      description:
          'Kezelés utáni lehulló atka ellenőrzése a(z) "$treatmentName" hatékonyságának kiértékeléséhez.',
      scheduledDate: dueDate,
    ),
  );
}

/// Screen presenting Varroa mite treatment options (slow-release strips, formic acid,
/// oxalic acid sub-menu, and lactic acid/essential oils) with pre-treatment guards.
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
                    onPressed: () async {
                      final proceed = await _guardVarroaDropBeforeMiteTreatment(
                        context,
                        hive,
                        repository,
                        'Tartós hordozó',
                      );
                      if (!proceed || !context.mounted) return;
                      confirmAction(context, 'Tartós hordozó', () {
                        repository.schedulePlanForHive(
                          hive.id,
                          'tarto_hordozo',
                          DateTime.now(),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Tartós hordozó ütemezve (+7/+14 nap kontroll, +42 nap kivétel, +50 nap záró ellenőrzés).',
                            ),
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
                    onPressed: () async {
                      final proceed = await _guardVarroaDropBeforeMiteTreatment(
                        context,
                        hive,
                        repository,
                        'Hangyasavazás',
                      );
                      if (!proceed || !context.mounted) return;
                      confirmAction(context, 'Hangyasavazás', () {
                        repository.schedulePlanForHive(
                          hive.id,
                          'hangyasav',
                          DateTime.now(),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Hangyasavas kezelés ütemezve (+3/+7 nap rész-kontroll, +10 nap kivétel, +18/+27 nap utó-kontroll).',
                            ),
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
                    onPressed: () async {
                      final proceed = await _guardVarroaDropBeforeMiteTreatment(
                        context,
                        hive,
                        repository,
                        'Tejsavas permetezés',
                      );
                      if (!proceed || !context.mounted) return;
                      confirmAction(context, 'Tejsavas permetezés', () {
                        repository.logTreatmentIntervention(
                          hive: hive,
                          category: 'atkairtas',
                          treatmentName: 'Tejsavas / illóolajos permetezés',
                          details: 'Atkairtás: Tejsavas / illóolajos permetezés elvégezve.',
                        );
                        _scheduleMiteTreatmentCheckTimer(
                          repository,
                          hive,
                          'Tejsavas permetezés',
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Tejsavas permetezés naplózva + időzítő: Atkairtás ellenőrzése (${repository.varroaBoardDurationDays} nap múlva).',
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

  /// Builds a glove-friendly mite treatment option tile.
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

/// Screen for logging non-Varroa colony medications, supplements, and hive hygiene actions.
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

  /// Builds a glove-friendly medication or hygiene action tile.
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

/// Screen for oxalic acid Varroa treatments (single/series sublimation, strips, trickle).
/// Reactively watches [repository] to display a warning banner if a top feeder is mounted.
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
                // Alert banner warning that top feeders must be removed prior to sublimation.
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
                          final proceed =
                              await _guardVarroaDropBeforeMiteTreatment(
                                context,
                                liveHive,
                                repository,
                                'Egyszeri szublimálás',
                              );
                          if (!proceed || !context.mounted) return;
                          confirmAction(context, 'Egyszeri szublimálás', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'oxalsav_egyszeri',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Egyszeri szublimálás ütemezve (+3 nap gyors jelzés, +8 nap fő kontroll, +14 nap maradék ellenőrzés).',
                                ),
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
                          final proceed =
                              await _guardVarroaDropBeforeMiteTreatment(
                                context,
                                liveHive,
                                repository,
                                'Sorozatszublimálás',
                              );
                          if (!proceed || !context.mounted) return;
                          confirmAction(context, 'Sorozatszublimálás', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'oxalsav_sorozat',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  '4× szublimálás + kontrollok ütemezve (+4/+8/+12 nap körök, majd +16/+20/+28 nap utó-kontroll).',
                                ),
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
                        onPressed: () async {
                          final proceed =
                              await _guardVarroaDropBeforeMiteTreatment(
                                context,
                                liveHive,
                                repository,
                                'Oxálsavas tartós hordozó',
                              );
                          if (!proceed || !context.mounted) return;
                          confirmAction(context, 'Tartós hordozó', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'tarto_hordozo',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Tartós hordozó ütemezve (+7/+14 nap kontroll, +42 nap kivétel, +50 nap záró ellenőrzés).',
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
                        onPressed: () async {
                          final proceed =
                              await _guardVarroaDropBeforeMiteTreatment(
                                context,
                                liveHive,
                                repository,
                                'Oxálsavas csurgatás',
                              );
                          if (!proceed || !context.mounted) return;
                          confirmAction(context, 'Csurgatás', () {
                            repository.schedulePlanForHive(
                              liveHive.id,
                              'oxalsav_csurgatas',
                              DateTime.now(),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Záró csurgatás ütemezve (+7 nap első ellenőrzés, +17 nap fő lezáró hullásszámolás).',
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
      },
    );
  }

  /// Builds a glove-friendly oxalic acid treatment method tile.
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

/// Screen for logging hive feeding actions (syrup dosing, sugar fondant, protein/medicated patties).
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

  /// Builds a glove-friendly feeding option tile.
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
// COLONY STRENGTHENING SCREEN (With brood frames and/or nurse bees)
// ============================================================================
