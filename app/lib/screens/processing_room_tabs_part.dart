// Processing Room Tabs Extension:
// Provides the four tab view builders for ProcessingRoomScreen:
// extraction & grading, bulk honey containers with scale status, bottling/jarring,
// and wax/frame workshop overview.

part of 'processing_room_screen.dart';

/// UI tab builders split from `_ProcessingRoomScreenState` to keep file size manageable.
extension _ProcessingRoomTabs on _ProcessingRoomScreenState {
  /// Builds Tab 1: Extraction summary KPIs, super identification (QR/scale),
  /// gross/tare/net weight calculation, honey grading, and recent extraction history.
  Widget _buildExtractionTab() {
    // Compute live net weight and check moisture threshold (>18.0% triggers warning border).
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
        // Top KPI banner showing extracted super count and cumulative net honey kg.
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

        // Section 1: Scale integration, QR/manual super lookup, and net weight readout.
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
                  // QR scanner modal with input sanitization and camera switch control.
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
                      onChanged: (_) => _runSetState(() {}),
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
                      onChanged: (_) => _runSetState(() {}),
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

        // Section 2: Honey quality grading (moisture %, sugar °Brix, taste & consistency).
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
                          if (v != null) _runSetState(() => _selectedHoneyType = v);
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
                          _runSetState(() => _selectedHoneyType = added);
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
                      _runSetState(() => _selectedTargetContainerId = v);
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
                        onChanged: (_) => _runSetState(() {}),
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
                        onChanged: (_) => _runSetState(() {}),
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
                  onChanged: (v) => _runSetState(() => _selectedTasteRating = v),
                ),
                const SizedBox(height: 12),
                _buildRatingScaleSelector(
                  title: 'Állag osztályozás (-- / - / 0 / + / ++)',
                  icon: Icons.water_drop,
                  value: _selectedConsistencyRating,
                  onChanged: (v) =>
                      _runSetState(() => _selectedConsistencyRating = v),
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

        // Recent extraction & grading log entries (latest 8).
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

  /// Builds Tab 2: Bulk honey containers (drums & buckets) with ESP32-S3 scale
  /// placement simulation, quality badges, and fill-level progress bars.
  Widget _buildContainersTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Info banner explaining the scale lifecycle (quiet during fill, commit on lift).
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
                    // Scale placement / removal simulation toggle button.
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

  /// Builds Tab 3: Bottling / jarring form for deducting jar counts from a
  /// selected bulk container and logging the resulting lot.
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
                    _runSetState(() {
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
                  if (val != null) _runSetState(() => _selectedJarLabel = val);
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
                onChanged: (_) => _runSetState(() {}),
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

  /// Builds Tab 4: Wax inventory metrics and quick-launch shortcuts to the
  /// SLIX NFC Frame Workshop and full frame lifecycle inventory.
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

}
