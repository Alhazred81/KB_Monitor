part of 'brood_box_control_screen.dart';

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
