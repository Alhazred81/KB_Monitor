/// Dialog, bottling, and honey-grading helpers for [ProcessingRoomScreen].
///
/// Extends [_ProcessingRoomScreenState] with modal dialogs to add custom honey
/// types, register honey storage containers, deduct bottling batches, and
/// grade container moisture, sugar (°Brix), taste, and consistency.
part of 'processing_room_screen.dart';

/// Extension grouping modal dialogs and processing-room calculation helpers.
extension _ProcessingRoomDialogs on _ProcessingRoomScreenState {
  /// Displays a dialog to add a new honey variety and persists it to [HiveRepository].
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
      // Delay disposal briefly so dialog close animations finish cleanly.
      Future<void>.delayed(const Duration(milliseconds: 300), nameCtrl.dispose);
    }

    // Persist non-empty new honey type and notify the user.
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

  /// Displays a dialog to register a new honey storage bucket, can, or drum.
  void _showAddContainerDialog() {
    // Pre-populate suggested sequential container ID, tare/capacity defaults, and LOT code.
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
                          // Apply preset tare weight and max capacity for the selected container size.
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
                    // Construct the new container model, select it as active target, and persist/log it.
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
                    _runSetState(() {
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
      // Dispose form controllers once the dialog closes.
      idCtrl.dispose();
      tareCtrl.dispose();
      maxCapCtrl.dispose();
      batchCtrl.dispose();
    });
  }

  /// Deducts bottled jar weight from the selected source container and logs a [BottlingRecord].
  void _recordBottling() {
    final int count = int.tryParse(_jarCountCtrl.text.trim()) ?? 0;
    final double jarKg = _jarSizes[_selectedJarLabel] ?? 1.0;
    final double totalRequiredKg = count * jarKg;

    if (count <= 0) return;

    // Locate the selected source container and ensure sufficient honey weight remains.
    final containerIdx = _containers.indexWhere(
      (c) => c.id == _bottlingSourceId,
    );
    if (containerIdx == -1) return;

    final source = _containers[containerIdx];
    if (source.currentNetWeightKg < totalRequiredKg) return;

    // Update container remaining weight/status, persist it, and prepend to bottling history.
    _runSetState(() {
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


  /// Classifies honey [moisture] percentage into a quality tier label and color.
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

  /// Classifies honey sugar concentration ([brix]) into a quality tier label and color.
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

  /// Maps a 5-point sensory rating symbol (`--`, `-`, `0`, `+`, `++`) to its indicator color.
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

  /// Builds a 5-button `--` to `++` sensory rating selector row with a live value badge.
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
          children: _ProcessingRoomScreenState._ratingScale.map((opt) {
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

  /// Displays a quality-grading dialog for [container] (moisture %, °Brix, taste, and consistency).
  Future<void> _showContainerGradingDialog(HoneyContainer container) async {
    // Initialize moisture, sugar, and sensory rating values from existing container data.
    final moistureCtrl = TextEditingController(
      text: container.avgMoisture.toStringAsFixed(1),
    );
    final sugarCtrl = TextEditingController(
      text: container.avgSugarBrix.toStringAsFixed(1),
    );
    String tasteRating =
        _ProcessingRoomScreenState._ratingScale.contains(container.tasteRating)
            ? container.tasteRating
            : '0';
    String consistencyRating =
        _ProcessingRoomScreenState._ratingScale.contains(
              container.consistencyRating,
            )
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
                      // Save updated grading metrics to the container, repository, and audit log.
                      _runSetState(() {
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
      // Defer controller disposal until after the dialog exit animation completes.
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        moistureCtrl.dispose();
        sugarCtrl.dispose();
      });
    }
  }

}
