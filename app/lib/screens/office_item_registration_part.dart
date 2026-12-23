part of 'office_dashboard_screen.dart';

// ============================================================================
// DEDIKÁLT KÉPERNYŐ: ÚJ OBJEKTUMOK REGISZTRÁCIÓJA
// ============================================================================
class ItemRegistrationScreen extends StatefulWidget {
  final HiveRepository repository;
  final List<CatalogItem> catalogs;

  const ItemRegistrationScreen({
    super.key,
    required this.repository,
    required this.catalogs,
  });

  @override
  State<ItemRegistrationScreen> createState() => _ItemRegistrationScreenState();
}

class _ItemRegistrationScreenState extends State<ItemRegistrationScreen> {
  final MobileScannerController _officeScannerCtrl = MobileScannerController(
    formats: const [
      BarcodeFormat.qrCode,
      BarcodeFormat.dataMatrix,
      BarcodeFormat.code128,
    ],
  );
  int _currentStep = 0;
  bool _isCameraScanning = false;

  String _scannedQr = '';
  String _scannedNfc = '';
  String _detectedCategory = 'box_type';

  final TextEditingController _manualQrCtrl = TextEditingController();
  final TextEditingController _manualNfcCtrl = TextEditingController();

  final List<BoxElement> _sessionRegisteredItems = [];

  @override
  void dispose() {
    _officeScannerCtrl.dispose();
    _manualQrCtrl.dispose();
    _manualNfcCtrl.dispose();
    super.dispose();
  }

  int _getNextAvailableSerial(String prefix) {
    int maxSerial = 0;
    final RegExp regex = RegExp('^${prefix}_(\\d+)\$');

    for (final hive in widget.repository.hives) {
      for (final box in hive.boxes) {
        final match1 = regex.firstMatch(box.code.trim());
        if (match1 != null) {
          final val = int.tryParse(match1.group(1)!) ?? 0;
          if (val > maxSerial) maxSerial = val;
        }
        if (box.secondaryCode != null) {
          final match2 = regex.firstMatch(box.secondaryCode!.trim());
          if (match2 != null) {
            final val = int.tryParse(match2.group(1)!) ?? 0;
            if (val > maxSerial) maxSerial = val;
          }
        }
      }
    }
    return maxSerial + 1;
  }

  String _formatCode(String prefix, int number) {
    return '${prefix}_${number.toString().padLeft(7, '0')}';
  }

  void _handleQrSelected(String code) {
    final clean = code.trim().toUpperCase();
    if (clean.isEmpty) return;

    final existing = widget.repository.findElementByCode(clean);
    if (existing != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('A(z) "$clean" kód már regisztrálva van!'),
          backgroundColor: Colors.orange.shade800,
        ),
      );
      return;
    }

    setState(() {
      _scannedQr = clean;
      _isCameraScanning = false;
      _detectedCategory = clean.startsWith('A_')
          ? 'accessory_type'
          : clean.startsWith('C_')
          ? 'site'
          : 'box_type';
      _currentStep = 1;
    });
  }

  void _handleNfcSelected(String nfcId) {
    setState(() {
      _scannedNfc = nfcId.trim();
      _currentStep = 2;
    });
  }

  void _handleTypeSelected(CatalogItem item, {bool closeAfterSave = false}) {
    final newBox = BoxElement(
      name: item.label,
      code: _scannedQr,
      secondaryCode: _scannedNfc.isEmpty ? null : _scannedNfc,
      type: item.code,
      size: item.defaultSize ?? 'dadant',
      status: 'green',
    );

    bool attachedToHive = false;
    if (widget.repository.hives.isNotEmpty) {
      final targetHive = widget.repository.hives.cast<HiveData?>().firstWhere(
        (h) =>
            h != null &&
            !h.isQuarantined &&
            h.canFitAdditionalBox(newBox) &&
            evaluateFamilyFunctionBoxMismatch(
                  hive: h,
                  boxType: newBox.type,
                  boxName: newBox.name,
                ) ==
                null,
        orElse: () => null,
      );
      if (targetHive != null) {
        widget.repository.addBoxToHive(targetHive, newBox);
        attachedToHive = true;
      }
    }
    if (!attachedToHive) {
      widget.repository.logHistoryEvent(
        'OFFICE',
        'elem_cimke_regisztracio',
        'Kaptárelem QR/NFC címke párosítva raktárkészletbe: ${newBox.name} [${newBox.code}]${_scannedNfc.isNotEmpty ? " (NFC: $_scannedNfc)" : ""}.',
        metadata: newBox.toJson(),
      );
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Mentve: $_scannedQr ${_scannedNfc.isNotEmpty ? "(NFC: $_scannedNfc)" : ""} -> ${item.label}',
        ),
        backgroundColor: Colors.green.shade700,
        duration: const Duration(seconds: 2),
      ),
    );

    if (closeAfterSave) {
      Navigator.pop(context);
    } else {
      setState(() {
        _sessionRegisteredItems.insert(0, newBox);
        _scannedQr = '';
        _scannedNfc = '';
        _manualQrCtrl.clear();
        _manualNfcCtrl.clear();
        _currentStep = 0;
      });
    }
  }

  Widget _buildStepBadge(int stepIndex, String title, IconData icon) {
    final bool isActive = _currentStep == stepIndex;
    final bool isDone = _currentStep > stepIndex;
    final Color color = isActive
        ? Colors.amberAccent
        : isDone
        ? Colors.tealAccent
        : Colors.white38;

    return Expanded(
      child: InkWell(
        onTap: isDone ? () => setState(() => _currentStep = stepIndex) : null,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: isActive ? const Color(0xFF1E293B) : const Color(0xFF141428),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isActive ? Colors.amberAccent : Colors.white12,
              width: isActive ? 1.5 : 1.0,
            ),
          ),
          child: Column(
            children: [
              Icon(isDone ? Icons.check_circle : icon, color: color, size: 20),
              const SizedBox(height: 4),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String nextB = _formatCode('B', _getNextAvailableSerial('B'));
    final String nextA = _formatCode('A', _getNextAvailableSerial('A'));
    final List<CatalogItem> dynamicOptions = widget.catalogs
        .where((c) => c.category == _detectedCategory)
        .toList();

    return PopScope(
      canPop: !_isCameraScanning,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _isCameraScanning) {
          setState(() => _isCameraScanning = false);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF141428),
          foregroundColor: Colors.tealAccent,
          title: const Text(
            'Új Objektum Regisztrációja',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          actions: [
            if (_currentStep > 0)
              TextButton.icon(
                onPressed: () => setState(() => _currentStep--),
                icon: const Icon(
                  Icons.arrow_back,
                  color: Colors.amberAccent,
                  size: 18,
                ),
                label: const Text(
                  'Előző lépés',
                  style: TextStyle(color: Colors.amberAccent, fontSize: 12),
                ),
              ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  _buildStepBadge(0, '1. QR-kód', Icons.qr_code_scanner),
                  const SizedBox(width: 8),
                  _buildStepBadge(1, '2. NFC-címke', Icons.nfc),
                  const SizedBox(width: 8),
                  _buildStepBadge(2, '3. Típus', Icons.category),
                ],
              ),
              const SizedBox(height: 18),

              if (_currentStep == 0)
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.amberAccent.withAlpha(100),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '1. Lépés: Olvasd be vagy válaszd ki a QR-kódot',
                        style: TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'A kód előtagja (B_, A_ vagy C_) automatikusan meghatározza a típust.',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                      const SizedBox(height: 16),

                      if (_isCameraScanning) ...[
                        GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onSecondaryTap: () =>
                              setState(() => _isCameraScanning = false),
                          child: SizedBox(
                            height: 260,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Stack(
                                children: [
                                  MobileScanner(
                                    controller: _officeScannerCtrl,
                                    errorBuilder: (context, error) {
                                      return Container(
                                        color: const Color(0xFF1E293B),
                                        child: Center(
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              const Icon(
                                                Icons.videocam_off,
                                                color: Colors.amberAccent,
                                                size: 42,
                                              ),
                                              const SizedBox(height: 8),
                                              const Text(
                                                'Nem érhető el a kamerakép',
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              const SizedBox(height: 12),
                                              ElevatedButton.icon(
                                                style: ElevatedButton.styleFrom(
                                                  backgroundColor: Colors.amber,
                                                  foregroundColor: Colors.black,
                                                ),
                                                icon: const Icon(
                                                  Icons.cameraswitch,
                                                ),
                                                label: const Text(
                                                  'Kamera váltása',
                                                ),
                                                onPressed: () =>
                                                    _officeScannerCtrl
                                                        .safeSwitchCamera(),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                    onDetect: (capture) {
                                      final List<Barcode> barcodes =
                                          capture.barcodes;
                                      if (barcodes.isNotEmpty &&
                                          barcodes.first.rawValue != null) {
                                        _handleQrSelected(
                                          barcodes.first.rawValue!,
                                        );
                                      }
                                    },
                                  ),
                                  Positioned(
                                    top: 10,
                                    right: 10,
                                    child: ElevatedButton.icon(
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
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        elevation: 5,
                                      ),
                                      onPressed: () =>
                                          _officeScannerCtrl.safeSwitchCamera(),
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
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white70,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          onPressed: () =>
                              setState(() => _isCameraScanning = false),
                          icon: const Icon(Icons.close),
                          label: const Text('Kamera bezárása'),
                        ),
                      ] else ...[
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.amber,
                            foregroundColor: Colors.black,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () =>
                              setState(() => _isCameraScanning = true),
                          icon: const Icon(Icons.camera_alt, size: 22),
                          label: const Text(
                            'QR-kód Beolvasása Kamerával',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.tealAccent,
                                  side: const BorderSide(
                                    color: Colors.tealAccent,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                ),
                                onPressed: () => _handleQrSelected(nextB),
                                icon: const Icon(Icons.inventory_2, size: 18),
                                label: Text(
                                  'Új Fiók\n$nextB',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.lightBlueAccent,
                                  side: const BorderSide(
                                    color: Colors.lightBlueAccent,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                ),
                                onPressed: () => _handleQrSelected(nextA),
                                icon: const Icon(Icons.extension, size: 18),
                                label: Text(
                                  'Új Kellék\n$nextA',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _manualQrCtrl,
                          style: const TextStyle(
                            color: Colors.white,
                            fontFamily: 'monospace',
                          ),
                          decoration: InputDecoration(
                            labelText: 'Vagy írd be kézzel a QR-kódot',
                            labelStyle: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                            filled: true,
                            fillColor: const Color(0xFF0F172A),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            suffixIcon: IconButton(
                              icon: const Icon(
                                Icons.arrow_forward,
                                color: Colors.amberAccent,
                              ),
                              onPressed: () =>
                                  _handleQrSelected(_manualQrCtrl.text),
                            ),
                          ),
                          onSubmitted: _handleQrSelected,
                        ),
                      ],
                    ],
                  ),
                )
              else if (_currentStep == 1)
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.lightBlueAccent.withAlpha(100),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            '2. Lépés: NFC-címke párosítása',
                            style: TextStyle(
                              color: Colors.lightBlueAccent,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.amber.withAlpha(30),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'QR: $_scannedQr',
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontFamily: 'monospace',
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.lightBlueAccent,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: () {
                          final mockNfc =
                              'NFC_${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
                          _handleNfcSelected(mockNfc);
                        },
                        icon: const Icon(Icons.sensors),
                        label: const Text(
                          'NFC Beolvasás Indítása',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.amberAccent,
                          side: const BorderSide(color: Colors.amberAccent),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: () => _handleNfcSelected(''),
                        icon: const Icon(Icons.skip_next),
                        label: const Text('Nincs NFC-címke (Tovább)'),
                      ),
                    ],
                  ),
                )
              else if (_currentStep == 2)
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.tealAccent.withAlpha(100)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '3. Lépés: Típus kiválasztása',
                        style: TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 16),
                      ...dynamicOptions.map((item) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0F172A),
                              foregroundColor: Colors.white,
                              side: BorderSide(
                                color: item.color.withAlpha(140),
                              ),
                              padding: const EdgeInsets.symmetric(
                                vertical: 16,
                                horizontal: 16,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: () => _handleTypeSelected(item),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    item.buildIconWidget(size: 22),
                                    const SizedBox(width: 12),
                                    Text(
                                      item.label,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                                const Icon(
                                  Icons.add_task,
                                  color: Colors.tealAccent,
                                  size: 20,
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),

              if (_sessionRegisteredItems.isNotEmpty) ...[
                const SizedBox(height: 20),
                const Text(
                  'Ebben a munkamenetben regisztrálva:',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                for (final item in _sessionRegisteredItems)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141428),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Text(
                      '${item.code} • ${item.name}',
                      style: const TextStyle(
                        color: Colors.tealAccent,
                        fontSize: 12,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
