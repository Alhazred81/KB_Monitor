/// Dialog and navigation helpers for [OfficeDashboardScreen].
///
/// Provides modal dialogs and route launchers for QR code generation,
/// single-label QR reprinting (via camera scan or manual input), new asset
/// registration, and adding custom catalog entries.
part of 'office_dashboard_screen.dart';

/// Extension grouping dialog and sub-screen launch helpers for [_OfficeDashboardScreenState].
extension _OfficeDashboardDialogs on _OfficeDashboardScreenState {
  /// Opens the bulk QR code generator screen and refreshes the dashboard on return.
  Future<void> _openQrCodeGenerator({String initialPrefix = 'B'}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => QrCodeGeneratorScreen(
          repository: widget.repository,
          initialPrefix: initialPrefix,
          onOpenReprint: _showReprintSingleCodeDialog,
        ),
      ),
    );
    if (mounted) _runSetState(() {});
  }

  /// Displays a dialog to reprint a single existing QR code label as a PDF.
  ///
  /// Supports scanning a code with the device camera or typing it manually,
  /// resolves matching repository metadata (box, hive, or combined entry),
  /// and opens the system print/PDF layout sheet.
  void _showReprintSingleCodeDialog() {
    // Initialize manual input controller, barcode scanner, and scan-mode toggle.
    final TextEditingController searchCtrl = TextEditingController();
    final MobileScannerController reprintScannerCtrl = MobileScannerController(
      formats: const [
        BarcodeFormat.qrCode,
        BarcodeFormat.dataMatrix,
        BarcodeFormat.code128,
      ],
    );
    bool isScanningForReprint = false;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            /// Resolves asset metadata for [codeClean], builds a single-label PDF,
            /// and opens the printing dialog.
            Future<void> executePrint(String codeClean) async {
              final codeUpper = codeClean.trim().toUpperCase();
              if (codeUpper.isEmpty) return;

              // Look up existing box, hive, or nested association details for label text.
              final foundElement = widget.repository.findElementByCode(
                codeUpper,
              );
              String labelText = 'FIÓK / KELLÉK / TÁROLÓ';
              String detailsText = 'Azonosító: $codeUpper';

              if (foundElement != null) {
                if (foundElement is BoxElement) {
                  labelText = foundElement.name;
                  detailsText = 'Méret: ${foundElement.size} • Kód: $codeUpper';
                } else if (foundElement is HiveData) {
                  labelText = 'Kaptár: ${foundElement.name}';
                  detailsText = 'Család: ${foundElement.familyFunction}';
                } else if (foundElement is Map &&
                    foundElement.containsKey('hive')) {
                  final HiveData h = foundElement['hive'];
                  final BoxElement? b = foundElement['box'];
                  labelText = b != null ? '${b.name} (${h.name})' : h.name;
                  detailsText = 'Kód: $codeUpper';
                }
              }

              if (ctx.mounted) Navigator.pop(ctx);

              // Construct an A4 PDF page containing the centered 100x120 mm label card.
              final pdf = pw.Document();
              pdf.addPage(
                pw.Page(
                  pageFormat: PdfPageFormat.a4,
                  margin: const pw.EdgeInsets.all(20 * PdfPageFormat.mm),
                  build: (pw.Context context) {
                    return pw.Center(
                      child: pw.Container(
                        width: 100 * PdfPageFormat.mm,
                        height: 120 * PdfPageFormat.mm,
                        padding: const pw.EdgeInsets.all(8 * PdfPageFormat.mm),
                        decoration: pw.BoxDecoration(
                          border: pw.Border.all(
                            color: PdfColors.black,
                            width: 2,
                          ),
                          borderRadius: const pw.BorderRadius.all(
                            pw.Radius.circular(12),
                          ),
                        ),
                        child: pw.Column(
                          mainAxisAlignment: pw.MainAxisAlignment.center,
                          children: [
                            pw.Text(
                              labelText,
                              style: pw.TextStyle(
                                fontSize: 14,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.grey800,
                              ),
                              textAlign: pw.TextAlign.center,
                            ),
                            pw.SizedBox(height: 5 * PdfPageFormat.mm),
                            _buildPdfQrCode(
                              code: codeUpper,
                              sizeMm: 65,
                            ),
                            pw.SizedBox(height: 5 * PdfPageFormat.mm),
                            pw.Container(
                              padding: const pw.EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: const pw.BoxDecoration(
                                color: PdfColors.grey200,
                                borderRadius: pw.BorderRadius.all(
                                  pw.Radius.circular(4),
                                ),
                              ),
                              child: pw.Text(
                                codeUpper,
                                style: pw.TextStyle(
                                  fontSize: 18,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.black,
                                ),
                              ),
                            ),
                            pw.SizedBox(height: 3 * PdfPageFormat.mm),
                            pw.Text(
                              detailsText,
                              style: const pw.TextStyle(
                                fontSize: 9,
                                color: PdfColors.grey600,
                              ),
                              textAlign: pw.TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              );

              // Send the generated PDF bytes to the platform print/preview sheet.
              final Uint8List pdfBytes = await pdf.save();
              await Printing.layoutPdf(
                onLayout: (PdfPageFormat format) async => pdfBytes,
                name: 'Cimke_QR_$codeUpper.pdf',
              );
            }

            return AlertDialog(
              backgroundColor: const Color(0xFF141428),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Colors.tealAccent, width: 1.5),
              ),
              title: const Row(
                children: [
                  Icon(Icons.qr_code, color: Colors.tealAccent),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Meglévő QR-kód Újranyomtatása',
                      style: TextStyle(
                        color: Colors.tealAccent,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Olvasd be a meglévő kódot a kamerával, vagy írd be a kódját (pl. B_, A_ vagy C_). Az app visszahúzza az összerendelést, és generál egy friss QR-kódos nyomtatási képet.',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  // Toggle between live camera barcode scanning and manual code entry.
                  if (isScanningForReprint) ...[
                    SizedBox(
                      height: 220,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Stack(
                          children: [
                            MobileScanner(
                              controller: reprintScannerCtrl,
                              errorBuilder: (context, error) {
                                return Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(
                                        Icons.videocam_off,
                                        color: Colors.amberAccent,
                                        size: 36,
                                      ),
                                      const SizedBox(height: 6),
                                      const Text(
                                        'Nem érhető el a kamerakép',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      ElevatedButton.icon(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.amber,
                                          foregroundColor: Colors.black,
                                        ),
                                        icon: const Icon(
                                          Icons.cameraswitch,
                                          size: 18,
                                        ),
                                        label: const Text('Kamera váltás'),
                                        onPressed: () => reprintScannerCtrl
                                            .safeSwitchCamera(),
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
                                  // Validate scanned asset code before printing to guard against malformed input.
                                  final check =
                                      ScanInputValidator.validateAssetCode(raw);
                                  if (!check.isValid) {
                                    if (ScanInputValidator.canShowRejectionFeedback() &&
                                        mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Biztonsági szűrő: ${check.errorReason ?? 'Érvénytelen QR-kód'}',
                                          ),
                                          backgroundColor: Colors.red.shade900,
                                        ),
                                      );
                                    }
                                    return;
                                  }
                                  executePrint(check.sanitizedValue);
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
                                  side: const BorderSide(
                                    color: Colors.amberAccent,
                                    width: 2,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  minimumSize: const Size(110, 42),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  elevation: 4,
                                ),
                                onPressed: () =>
                                    reprintScannerCtrl.safeSwitchCamera(),
                                icon: const Icon(
                                  Icons.cameraswitch,
                                  size: 20,
                                  color: Colors.amberAccent,
                                ),
                                label: const Text(
                                  'Kamera',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: () =>
                          setDialogState(() => isScanningForReprint = false),
                      child: const Text('Kamera bezárása'),
                    ),
                  ] else ...[
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.tealAccent,
                        foregroundColor: Colors.black,
                        minimumSize: const Size(double.infinity, 44),
                      ),
                      onPressed: () =>
                          setDialogState(() => isScanningForReprint = true),
                      icon: const Icon(Icons.camera_alt),
                      label: const Text(
                        'QR-kód beolvasása kamerával',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: searchCtrl,
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Vagy írd be a kódot (pl. C_0000001)',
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
                      onSubmitted: (val) => executePrint(val),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () => executePrint(searchCtrl.text),
                        icon: const Icon(Icons.print, size: 16),
                        label: const Text('Kinyomtatás'),
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text(
                    'Mégse',
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
              ],
            );
          },
        );
      },
    ).then((_) {
      // Dispose camera and text controllers once the dialog closes.
      reprintScannerCtrl.dispose();
      searchCtrl.dispose();
    });
  }

  /// Navigates to the multi-step [ItemRegistrationScreen] and refreshes state on return.
  Future<void> _openRegistrationPage() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ItemRegistrationScreen(
          repository: widget.repository,
          catalogs: _catalogs,
        ),
      ),
    );
    if (mounted) {
      _runSetState(() {});
    }
  }

  /// Displays a dialog for creating a custom [CatalogItem] and persisting it to the repository.
  void _showAddCatalogItemDialog() {
    // Initialize default category, form controllers, and accent color.
    String selectedCategory = 'feed_type';
    final TextEditingController codeCtrl = TextEditingController();
    final TextEditingController labelCtrl = TextEditingController();
    final TextEditingController sizeCtrl = TextEditingController(text: 'liter');
    const String selectedColor = '#FFD740';

    // Mapping of internal catalog category keys to localized display labels.
    final Map<String, String> categoryNames = {
      'feed_type': 'Etetőanyag (Szirup / Lepény)',
      'family_function': 'Család feladata / funkciója',
      'box_type': 'Fiók típusa (B_)',
      'accessory_type': 'Kellék típusa (A_)',
      'protocol': 'Kezelés fajtája (Protokoll)',
      'site': 'Telephely (Időjárás-állomás & Szerver)',
    };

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
                  Icon(Icons.storage, color: Colors.amberAccent),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Új Típus Felvétele',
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
                    DropdownButtonFormField<String>(
                      initialValue: selectedCategory,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Kategória',
                        labelStyle: const TextStyle(color: Colors.tealAccent),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      items: categoryNames.entries
                          .map(
                            (e) => DropdownMenuItem(
                              value: e.key,
                              child: Text(e.value),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        if (val != null) {
                          // Update default unit/size hint based on the chosen category.
                          setDialogState(() {
                            selectedCategory = val;
                            if (val == 'box_type' || val == 'accessory_type') {
                              sizeCtrl.text = 'dadant';
                            } else if (val == 'feed_type') {
                              sizeCtrl.text = 'liter';
                            } else {
                              sizeCtrl.text = '';
                            }
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: labelCtrl,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Megnevezés (pl. Gyógynövényes szirup)',
                        labelStyle: const TextStyle(color: Colors.amber),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onChanged: (val) {
                        // Transliterate Hungarian accented characters into an ASCII snake_case key.
                        final autoCode = val
                            .toLowerCase()
                            .replaceAll('á', 'a')
                            .replaceAll('é', 'e')
                            .replaceAll('í', 'i')
                            .replaceAll('ó', 'o')
                            .replaceAll('ö', 'o')
                            .replaceAll('ő', 'o')
                            .replaceAll('ú', 'u')
                            .replaceAll('ü', 'u')
                            .replaceAll('ű', 'u')
                            .replaceAll(RegExp(r'[^a-z0-9]'), '_');
                        codeCtrl.text = autoCode;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: codeCtrl,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Adatbázis kulcs (code)',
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
                    final label = labelCtrl.text.trim();
                    final code = codeCtrl.text.trim();
                    if (label.isEmpty || code.isEmpty) return;

                    // Build the catalog entry with a category-appropriate icon and save it.
                    final newItem = CatalogItem(
                      category: selectedCategory,
                      code: code,
                      label: label,
                      defaultSize: sizeCtrl.text.trim().isEmpty
                          ? null
                          : sizeCtrl.text.trim(),
                      iconName: selectedCategory == 'feed_type'
                          ? 'opacity'
                          : selectedCategory == 'box_type'
                          ? 'inventory_2'
                          : selectedCategory == 'accessory_type'
                          ? 'extension'
                          : 'hive',
                      colorHex: selectedColor,
                    );

                    _runSetState(() {
                      _catalogs.add(newItem);
                    });

                    widget.repository.addCatalogItem(newItem.toJson());
                    Navigator.pop(ctx);
                  },
                  icon: const Icon(Icons.cloud_upload),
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
    ).then((_) {
      // Release text editing controllers after the dialog is dismissed.
      codeCtrl.dispose();
      labelCtrl.dispose();
      sizeCtrl.dispose();
    });
  }

}
