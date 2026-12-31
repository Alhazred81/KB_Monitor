// QR Code Label Generator Screen:
// Dedicated full-screen tool for calculating sequential asset codes (B_, A_, C_)
// and generating printable A4 PDF sheets (6 high-ECC QR labels per page).

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../services/hive_repository.dart';

/// Dedicated full-screen workflow for generating and printing A4 QR-code
/// label sheets for hive boxes (`B_`), accessories (`A_`), and containers (`C_`).
class QrCodeGeneratorScreen extends StatefulWidget {
  final HiveRepository repository;
  final String initialPrefix;
  final VoidCallback? onOpenReprint;

  const QrCodeGeneratorScreen({
    super.key,
    required this.repository,
    this.initialPrefix = 'B',
    this.onOpenReprint,
  });

  @override
  State<QrCodeGeneratorScreen> createState() => _QrCodeGeneratorScreenState();
}

/// State managing label prefix selection, sheet count input, and PDF rendering.
class _QrCodeGeneratorScreenState extends State<QrCodeGeneratorScreen> {
  late String _prefix;
  int _sheetsCount = 1;
  bool _isGenerating = false;
  final TextEditingController _sheetsCtrl = TextEditingController(text: '1');

  @override
  void initState() {
    super.initState();
    // Validate the initial prefix against supported asset prefixes; default to 'B'.
    _prefix = const {'B', 'A', 'C'}.contains(widget.initialPrefix)
        ? widget.initialPrefix
        : 'B';
  }

  @override
  void dispose() {
    _sheetsCtrl.dispose();
    super.dispose();
  }

  /// Scans all registered hives and boxes to find the highest numeric serial
  /// for [prefix] and returns the next unused sequential integer.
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

  /// Formats an asset identifier with a 7-digit zero-padded serial (e.g. `B_0000001`).
  String _formatCode(String prefix, int number) {
    return '${prefix}_${number.toString().padLeft(7, '0')}';
  }

  /// Returns the human-readable Hungarian label printed above the QR code.
  String _typeLabelForPrefix(String prefix) {
    switch (prefix) {
      case 'A':
        return 'KELLÉK';
      case 'C':
        return 'HORDÓ / VÖDÖR';
      case 'B':
      default:
        return 'FIÓK (BOX)';
    }
  }

  /// Builds a high error-correction QR barcode widget sized in millimeters for PDF output.
  pw.Widget _buildPdfQrCode({
    required String code,
    required double sizeMm,
  }) {
    return pw.BarcodeWidget(
      barcode: pw.Barcode.qrCode(
        errorCorrectLevel: pw.BarcodeQRCorrectionLevel.high,
      ),
      data: code,
      width: sizeMm * PdfPageFormat.mm,
      height: sizeMm * PdfPageFormat.mm,
    );
  }

  /// Updates [_sheetsCount] clamped to `[1, 50]` and syncs the text controller.
  void _setSheets(int nextVal) {
    final int clamped = nextVal.clamp(1, 50);
    setState(() {
      _sheetsCount = clamped;
      _sheetsCtrl.text = '$clamped';
    });
  }

  /// Syncs with Supabase to avoid duplicate serials, builds an A4 PDF document
  /// (2 columns × 3 rows = 6 labels per sheet), and opens the system print dialog.
  Future<void> _generatePdf() async {
    if (_sheetsCount <= 0 || _isGenerating) return;

    setState(() => _isGenerating = true);
    try {
      // Refresh local repository state from Supabase before allocating serial numbers.
      await widget.repository.syncWithSupabase();
      final int startSerial = _getNextAvailableSerial(_prefix);
      final int totalLabels = _sheetsCount * 6;
      final List<String> codesToPrint = List.generate(
        totalLabels,
        (index) => _formatCode(_prefix, startSerial + index),
      );
      final String typeLabel = _typeLabelForPrefix(_prefix);

      // Lay out each A4 sheet as a 2-column grid of bordered QR label cards.
      final pdf = pw.Document();
      for (int pageIndex = 0; pageIndex < _sheetsCount; pageIndex++) {
        final pageCodes = codesToPrint.skip(pageIndex * 6).take(6).toList();
        pdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(15 * PdfPageFormat.mm),
            build: (pw.Context context) {
              return pw.GridView(
                crossAxisCount: 2,
                childAspectRatio: 0.98,
                crossAxisSpacing: 10 * PdfPageFormat.mm,
                mainAxisSpacing: 10 * PdfPageFormat.mm,
                children: pageCodes.map((code) {
                  return pw.Container(
                    padding: const pw.EdgeInsets.all(6 * PdfPageFormat.mm),
                    decoration: pw.BoxDecoration(
                      border: pw.Border.all(
                        color: PdfColors.grey700,
                        width: 1.5,
                      ),
                      borderRadius: const pw.BorderRadius.all(
                        pw.Radius.circular(8),
                      ),
                    ),
                    child: pw.Column(
                      mainAxisAlignment: pw.MainAxisAlignment.center,
                      children: [
                        pw.Text(
                          typeLabel,
                          style: pw.TextStyle(
                            fontSize: 10,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.grey700,
                          ),
                        ),
                        pw.SizedBox(height: 3 * PdfPageFormat.mm),
                        _buildPdfQrCode(
                          code: code,
                          sizeMm: 48,
                        ),
                        pw.SizedBox(height: 3 * PdfPageFormat.mm),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: const pw.BoxDecoration(
                            color: PdfColors.grey200,
                            borderRadius: pw.BorderRadius.all(
                              pw.Radius.circular(4),
                            ),
                          ),
                          child: pw.Text(
                            code,
                            style: pw.TextStyle(
                              fontSize: 16,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.black,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              );
            },
          ),
        );
      }

      // Serialize PDF bytes and hand off to the platform print/preview sheet.
      final Uint8List pdfBytes = await pdf.save();
      await Printing.layoutPdf(
        onLayout: (PdfPageFormat format) async => pdfBytes,
        name:
            'QR_Cimkek_${_prefix}_${codesToPrint.first}-${codesToPrint.last}.pdf',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Hiba a PDF generálásakor: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isGenerating = false);
      }
    }
  }

  /// Builds a selectable prefix card showing the icon, category title, and next serial preview.
  Widget _buildPrefixTile({
    required String prefix,
    required String title,
    required IconData icon,
    required Color color,
    required String nextCode,
  }) {
    final bool selected = _prefix == prefix;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _prefix = prefix),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? color.withAlpha(35) : const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? color : Colors.white24,
              width: selected ? 2.0 : 1.0,
            ),
          ),
          child: Column(
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(height: 6),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                nextCode,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 10,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700,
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
    return Scaffold(
      backgroundColor: const Color(0xFF0B1020),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141428),
        foregroundColor: Colors.amberAccent,
        title: const Row(
          children: [
            Icon(Icons.qr_code_2_rounded, color: Colors.amberAccent, size: 22),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'QR-kódok generálása',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync, color: Colors.tealAccent),
            tooltip: 'Sorszámok frissítése a Supabase-ből',
            onPressed: () async {
              await widget.repository.syncWithSupabase();
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: SafeArea(
        // Rebuild serial previews automatically whenever repository data changes.
        child: ListenableBuilder(
          listenable: widget.repository,
          builder: (context, _) {
            final int nextB = _getNextAvailableSerial('B');
            final int nextA = _getNextAvailableSerial('A');
            final int nextC = _getNextAvailableSerial('C');

            final int nextSerial = _prefix == 'B'
                ? nextB
                : (_prefix == 'A' ? nextA : nextC);
            final int validSheets = _sheetsCount > 0 ? _sheetsCount : 1;
            final int totalLabels = validSheets * 6;
            final String firstCode = _formatCode(_prefix, nextSerial);
            final String lastCode = _formatCode(
              _prefix,
              nextSerial + totalLabels - 1,
            );

            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Section 1: Label category / prefix selector (Box, Accessory, Barrel).
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.amber.withAlpha(90)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.category_outlined,
                            color: Colors.amberAccent,
                            size: 18,
                          ),
                          SizedBox(width: 8),
                          Text(
                            '1. Címke típusa (Előtag)',
                            style: TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _buildPrefixTile(
                            prefix: 'B',
                            title: 'Fiók (B_)',
                            icon: Icons.inventory_2_rounded,
                            color: Colors.amberAccent,
                            nextCode: _formatCode('B', nextB),
                          ),
                          const SizedBox(width: 8),
                          _buildPrefixTile(
                            prefix: 'A',
                            title: 'Kellék (A_)',
                            icon: Icons.extension_rounded,
                            color: Colors.tealAccent,
                            nextCode: _formatCode('A', nextA),
                          ),
                          const SizedBox(width: 8),
                          _buildPrefixTile(
                            prefix: 'C',
                            title: 'Hordó (C_)',
                            icon: Icons.local_drink_rounded,
                            color: Colors.lightBlueAccent,
                            nextCode: _formatCode('C', nextC),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 14),
                // Section 2: A4 sheet count stepper and live serial range summary.
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.tealAccent.withAlpha(90)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.description_outlined,
                            color: Colors.tealAccent,
                            size: 18,
                          ),
                          SizedBox(width: 8),
                          Text(
                            '2. A4-es lapok száma (6 matrica / lap)',
                            style: TextStyle(
                              color: Colors.tealAccent,
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          SizedBox(
                            width: 48,
                            height: 48,
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                ),
                                padding: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: _sheetsCount > 1
                                  ? () => _setSheets(_sheetsCount - 1)
                                  : null,
                              child: const Icon(Icons.remove),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _sheetsCtrl,
                              keyboardType: TextInputType.number,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor: const Color(0xFF0F172A),
                                suffixText: 'lap',
                                suffixStyle: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onChanged: (val) {
                                final parsed = int.tryParse(val.trim()) ?? 0;
                                setState(() => _sheetsCount = parsed);
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 48,
                            height: 48,
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent,
                                side: const BorderSide(
                                  color: Colors.amberAccent,
                                ),
                                padding: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: () => _setSheets(_sheetsCount + 1),
                              child: const Icon(Icons.add),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'Összes matrica:',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12.5,
                                  ),
                                ),
                                Text(
                                  '$totalLabels db (${_typeLabelForPrefix(_prefix)})',
                                  style: const TextStyle(
                                    color: Colors.amberAccent,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'Kódtartomány:',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12.5,
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    '$firstCode → $lastCode',
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                      color: Colors.tealAccent,
                                      fontWeight: FontWeight.bold,
                                      fontFamily: 'monospace',
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                // Primary action button to generate and print the A4 PDF batch.
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: (_isGenerating || _sheetsCount <= 0)
                        ? null
                        : _generatePdf,
                    icon: _isGenerating
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.black,
                            ),
                          )
                        : const Icon(Icons.picture_as_pdf_rounded, size: 22),
                    label: Text(
                      _isGenerating
                          ? 'PDF generálása...'
                          : 'A4 PDF Generálása & Nyomtatása',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                // Optional secondary action to jump to existing-label reprint mode.
                if (widget.onOpenReprint != null) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.tealAccent,
                        side: const BorderSide(color: Colors.tealAccent),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: widget.onOpenReprint,
                      icon: const Icon(Icons.qr_code_scanner, size: 20),
                      label: const Text(
                        'Meglévő QR-kód Újranyomtatása',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
