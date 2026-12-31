// Part of hive_config_dialog.dart containing widget builders and NFC scanning
// helpers for hive tower configuration: category/size/option buttons,
// tower row items (including slim queen excluder bars, pollen trap toggle
// guards, and SLIX frame batch scanning), and status color buttons.

part of 'hive_config_dialog.dart';

/// UI builder and NFC helper extension on [_HiveConfigDialogState].
extension _HiveConfigDialogWidgets on _HiveConfigDialogState {
  /// Builds a glove-friendly box standard size selection button (e.g. Dadant, NB).
  Widget _buildSizeButton(Map<String, String> sz) {
    final String sId = sz['id']!;
    final bool selected = _isRealBox(_newBoxType) && _newBoxSize == sId;
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: selected ? Colors.amber : const Color(0xFF0F172A),
        foregroundColor: selected ? Colors.black : Colors.white,
        side: BorderSide(
          color: selected ? Colors.amberAccent : Colors.white24,
          width: selected ? 2.5 : 1.4,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      onPressed: () => _runSetState(() {
        _newBoxType = 'box';
        _newBoxSize = sId;
      }),
      child: Text(
        sz['label']!,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w900,
          color: selected ? Colors.black : Colors.white,
        ),
      ),
    );
  }

  /// Builds a top-level category toggle button (`Fiókok` vs `Kellékek`).
  Widget _buildMainCategoryButton({
    required String id,
    required String label,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final bool isSelected = _addCategory == id;
    return SizedBox(
      height: 54,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: isSelected ? Colors.amber : const Color(0xFF0F172A),
          foregroundColor: isSelected ? Colors.black : Colors.white70,
          side: BorderSide(
            color: isSelected ? Colors.amberAccent : Colors.white24,
            width: isSelected ? 2.5 : 1.5,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          elevation: isSelected ? 4 : 1,
        ),
        onPressed: onTap,
        icon: Icon(
          icon,
          size: 24,
          color: isSelected ? Colors.black : Colors.amberAccent,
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

  /// Builds an option tile button for accessories, queen excluder, or bee escape.
  Widget _buildOptionTile({
    required String label,
    required IconData icon,
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final bool darkText = isSelected &&
        (color == Colors.amberAccent ||
            color == Colors.amber ||
            color == Colors.tealAccent ||
            color == Colors.cyanAccent ||
            color == Colors.lightBlueAccent ||
            color == Colors.orangeAccent);

    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: isSelected ? color : const Color(0xFF0F172A),
        foregroundColor: darkText ? Colors.black : Colors.white,
        side: BorderSide(
          color: isSelected ? Colors.white : color.withAlpha(150),
          width: isSelected ? 2.5 : 1.8,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        elevation: isSelected ? 5 : 1,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      onPressed: onTap,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 22,
            color: isSelected ? (darkText ? Colors.black : Colors.white) : color,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.15,
                fontWeight: FontWeight.w800,
                color: isSelected
                    ? (darkText ? Colors.black : Colors.white)
                    : Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }


  /// Opens the continuous NFC tag scanner to add one or more boxes/accessories
  /// of the currently selected type directly onto [_activeHive].
  Future<void> _openContinuousElementNfcScanner() async {
    if (_activeHive == null) return;
    if (_activeHive!.isLocked) {
      showLockedHiveWarningDialog(
        context: context,
        hive: _activeHive!,
        repository: _repository,
      );
      return;
    }
    if (_activeHive!.isQuarantined) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '⚠️ ZÁRLAT: Karantén alatti kaptár tornya nem módosítható!',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    // Resolve generic 'box' selection to brood/honey/demaree based on excluder & Demaree state.
    final String resolvedType = _isRealBox(_newBoxType)
        ? (_activeHive!.hasQueenExcluder
              ? (_activeHive!.isDemaree ? 'demaree' : 'honey')
              : 'brood_box')
        : _newBoxType;

    final List<String>? scannedUids = await _ContinuousElementNfcDialog.show(
      context,
      elementLabel: _getSelectedElementLabel(),
    );

    if (scannedUids == null ||
        scannedUids.isEmpty ||
        !mounted ||
        _activeHive == null) {
      return;
    }

    final bool isEscapement = resolvedType == 'escapement';
    final bool isPropolisGrid = resolvedType == 'propolis_grid';
    int addedCount = 0;

    for (final uid in scannedUids) {
      final newBox = BoxElement(
        name: _getSelectedElementLabel(),
        code:
            '${_activeHive!.id}_${resolvedType.toUpperCase()}_${uid.length > 6 ? uid.substring(uid.length - 6) : uid}',
        secondaryCode: uid,
        type: resolvedType,
        size: _isRealBox(resolvedType)
            ? _newBoxSize
            : ((isEscapement || isPropolisGrid) ? _newBoxSize : ''),
        status: 'green',
        isActive: isEscapement || isPropolisGrid,
        statusUpdatedAt: (isEscapement || isPropolisGrid)
            ? DateTime.now()
            : null,
      );
      _repository.addBoxToHive(_activeHive!, newBox);
      addedCount++;
    }

    if (mounted) {
      _runSetState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$addedCount db ${_getSelectedElementLabel()} hozzáadva NFC-vel.',
          ),
          backgroundColor: Colors.green.shade700,
        ),
      );
    }
  }

  /// Opens the SLIX NFC frame sweep scanner for a specific frame [box] and
  /// assigns/replaces the scanned frame UIDs in the repository.
  Future<void> _scanSlixFramesForBox(BoxElement box) async {
    if (_activeHive == null) return;
    if (_activeHive!.isLocked) {
      showLockedHiveWarningDialog(
        context: context,
        hive: _activeHive!,
        repository: _repository,
      );
      return;
    }

    final String resolvedRole = _activeHive!.resolveBoxRole(box);
    final existingFrames = _repository.getFramesForBox(
      hiveId: _activeHive!.id,
      boxCode: box.code,
    );
    final result = await SlixBoxFrameScannerDialog.show(
      context,
      repository: _repository,
      boxTitle: '${_activeHive!.name} – ${_formatBoxTitle(box)}',
      boxType: resolvedRole,
      boxSize: box.size,
      initialUids: existingFrames.map((f) => f.nfcUid).toList(),
      showReplaceToggle: true,
    );

    if (result == null || !mounted || _activeHive == null) return;

    int convertedToBrood = 0;
    final int count = _repository.assignFramesToBoxBatch(
      hiveId: _activeHive!.id,
      hiveName: _activeHive!.name,
      boxCode: box.code,
      boxName: _formatBoxTitle(box),
      boxType: resolvedRole,
      boxSize: box.size,
      nfcUids: result.uids,
      replaceExistingInBox: result.replaceExisting,
      onConvertedToBrood: (c) => convertedToBrood = c,
    );

    _runSetState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          convertedToBrood > 0
              ? '${_formatBoxTitle(box)}: $count db SLIX keret rögzítve ($convertedToBrood db méztéri -> fészekkeret lett).'
              : '${_formatBoxTitle(box)}: $count db SLIX keret hozzárendelve.',
        ),
        backgroundColor: Colors.teal.shade700,
      ),
    );
  }

  /// Builds a single row in the top-to-bottom hive tower list for [box],
  /// rendering reorder arrows, delete/lock controls, pollen-trap activation
  /// guards, a slim cyan bar for queen excluders, and SLIX frame scan controls.
  Widget _buildTowerBoxRow(BoxElement box) {
    final bool isBottom =
        box.type == 'bottom' || box.name.toLowerCase() == 'aljdeszka';
    final bool isRoof = isRoofBox(box);
    final bool isPollen = isPollenBox(box);
    final bool isFeeder = isFeederBox(box);
    final bool isPropolisGrid = isPropolisGridBox(box);

    final int rawIdx = _activeHive != null
        ? _activeHive!.boxes.indexOf(box)
        : -1;

    // Enforce physical stacking constraints: bottom, roof, pollen trap, feeder,
    // and propolis grid cannot be reordered past structural boundaries.
    final bool canMoveUp =
        _activeHive != null &&
        !_activeHive!.isQuarantined &&
        !isBottom &&
        !isRoof &&
        !isPollen &&
        !isFeeder &&
        !isPropolisGrid &&
        rawIdx != -1 &&
        rawIdx + 1 < _activeHive!.boxes.length &&
        !isRoofBox(_activeHive!.boxes[rawIdx + 1]) &&
        !isFeederBox(_activeHive!.boxes[rawIdx + 1]) &&
        !isPropolisGridBox(_activeHive!.boxes[rawIdx + 1]);

    final bool canMoveDown =
        _activeHive != null &&
        !_activeHive!.isQuarantined &&
        !isBottom &&
        !isRoof &&
        !isPollen &&
        !isFeeder &&
        !isPropolisGrid &&
        rawIdx != -1 &&
        rawIdx - 1 >= 0 &&
        !isBottomBox(_activeHive!.boxes[rawIdx - 1]) &&
        !isPollenBox(_activeHive!.boxes[rawIdx - 1]);

    final Color boxColor = _getBoxColor(box);
    final String sizeText = _isRealBox(box.type) ? _formatSize(box.size) : '';

    // Render the queen excluder as a slim, high-contrast cyan divider bar.
    if (isQueenExcluderBox(box)) {
      final Color exColor =
          (_activeHive?.isQuarantined == true || box.isQuarantined)
          ? Colors.redAccent
          : const Color(0xFF00E5FF);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3.0),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xFF083344),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: exColor, width: 2.0),
          ),
          child: Row(
            children: [
              Icon(Icons.grid_4x4, size: 15, color: exColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'ANYARÁCS',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: exColor,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.4,
                  ),
                ),
              ),
              _buildSlimExcluderBtn(
                icon: Icons.arrow_upward_rounded,
                color: canMoveUp ? exColor : Colors.white24,
                onTap: canMoveUp
                    ? () {
                        _repository.reorderBox(
                          _activeHive!,
                          box,
                          moveUp: true,
                        );
                        _runSetState(() {});
                      }
                    : null,
              ),
              const SizedBox(width: 5),
              _buildSlimExcluderBtn(
                icon: Icons.arrow_downward_rounded,
                color: canMoveDown ? exColor : Colors.white24,
                onTap: canMoveDown
                    ? () {
                        _repository.reorderBox(
                          _activeHive!,
                          box,
                          moveUp: false,
                        );
                        _runSetState(() {});
                      }
                    : null,
              ),
              const SizedBox(width: 5),
              _buildSlimExcluderBtn(
                icon: Icons.delete_outline_rounded,
                color: Colors.redAccent,
                bgColor: Colors.red.withAlpha(35),
                onTap: () => _removeElementFromActiveHive(box),
              ),
            ],
          ),
        ),
      );
    }

    final List<BeeFrame> assignedFrames =
        (_repository.frameManagementEnabled &&
            box.isFrameBox &&
            _activeHive != null)
        ? _repository.getFramesForBox(
            hiveId: _activeHive!.id,
            boxCode: box.code,
          )
        : const <BeeFrame>[];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: boxColor.withAlpha(140), width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
            if (isFeeder)
              CandyIcon(
                size: 22,
                status: _activeHive?.feederStatus ?? 'green',
              )
            else
              Icon(_getBoxIcon(box), size: 22, color: boxColor),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          _formatBoxTitle(box),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      BoxInfoButton(box: box, size: 15),
                      if (!isBottom && BoxHelpButton.hasHelp(box)) ...[
                        const SizedBox(width: 2),
                        BoxHelpButton(box: box, size: 15),
                      ],
                    ],
                  ),
                  if (sizeText.isNotEmpty)
                    Text(
                      sizeText,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                ],
              ),
            ),
            // Pollen trap active switch with auto-function switching and conflict/treatment/weak-colony guards.
            if (isPollen)
              Switch(
                value: box.isActive,
                activeThumbColor: Colors.orange,
                activeTrackColor: Colors.orange.withAlpha(120),
                onChanged: (_activeHive?.isQuarantined == true)
                    ? null
                    : (val) {
                  if (val) {
                    if (_repository.canAutoSwitchToPollenCollection(
                      _activeHive!,
                    )) {
                      final bool switchedFn = _repository
                          .enablePollenTrapWithAutoSwitch(_activeHive!, box);
                      _runSetState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            switchedFn
                                ? 'Virágporgyűjtés bekapcsolva – a család feladata automatikusan Virágporgyűjtésre állítva!'
                                : 'Virágporgyűjtés bekapcsolva!',
                          ),
                          backgroundColor: switchedFn
                              ? Colors.green.shade700
                              : Colors.orange,
                        ),
                      );
                      return;
                    }

                    void doEnable() {
                      _repository.toggleBoxActiveState(_activeHive!, box, true);
                      _runSetState(() {});
                    }

                    void checkWeakAndTreatment() {
                      final String? pendingTreatment = _repository
                          .getPendingTreatmentReason(_activeHive!);
                      if (_activeHive!.isWeakOrSick ||
                          _activeHive!.isPoorPerformer) {
                        showWeakColonyWarningDialog(
                          context: context,
                          hive: _activeHive!,
                          actionTitle: 'Virágporgyűjtő bekapcsolása',
                          onConfirm: doEnable,
                        );
                        return;
                      }
                      if (pendingTreatment != null) {
                        showWeakColonyWarningDialog(
                          context: context,
                          hive: _activeHive!,
                          actionTitle:
                              'Virágporgyűjtő bekapcsolása (kezelés alatt)',
                          customWarningMessage:
                              '$pendingTreatment.\n\nKezelés alatt álló családon a virágporgyűjtés szermaradvány-kockázatot jelent és gyengíti a családot.',
                          onConfirm: doEnable,
                        );
                        return;
                      }
                      doEnable();
                    }

                    void checkHoneyConflict() {
                      if (_activeHive!.hasHoneySuper) {
                        showPollenHoneyConflictDialog(
                          context: context,
                          hive: _activeHive!,
                          conflictType: 'enabling_pollen_with_honey',
                          onConfirm: checkWeakAndTreatment,
                        );
                        return;
                      }
                      checkWeakAndTreatment();
                    }

                    final fnMismatch = evaluateFamilyFunctionBoxMismatch(
                      hive: _activeHive!,
                      boxType: 'pollen_trap',
                      boxName: 'Virágporgyűjtő',
                    );
                    if (fnMismatch != null) {
                      showFamilyFunctionBoxMismatchDialog(
                        context: context,
                        hive: _activeHive!,
                        mismatch: fnMismatch,
                        isActivation: true,
                        onConfirm: () {
                          _repository.logHistoryEvent(
                            _activeHive!.id,
                            'nem_megfelelo_elem_felulbiralas',
                            'Figyelmeztetés felülbírálva (${fnMismatch.functionLabel}): Virágporgyűjtő bekapcsolva.',
                          );
                          if (fnMismatch.functionLabel == 'Méztermelés') {
                            checkWeakAndTreatment();
                          } else {
                            checkHoneyConflict();
                          }
                        },
                      );
                      return;
                    }

                    checkHoneyConflict();
                    return;
                  }
                  _repository.toggleBoxActiveState(_activeHive!, box, false);
                  _runSetState(() {});
                },
              ),
            if (!isBottom && !isRoof && !isPollen && !isFeeder) ...[
              _buildGloveSquareIconBtn(
                icon: Icons.arrow_upward_rounded,
                color: canMoveUp ? Colors.amberAccent : Colors.white24,
                onTap: canMoveUp
                    ? () {
                        _repository.reorderBox(
                          _activeHive!,
                          box,
                          moveUp: true,
                        );
                        _runSetState(() {});
                      }
                    : null,
              ),
              const SizedBox(width: 6),
              _buildGloveSquareIconBtn(
                icon: Icons.arrow_downward_rounded,
                color: canMoveDown ? Colors.amberAccent : Colors.white24,
                onTap: canMoveDown
                    ? () {
                        _repository.reorderBox(
                          _activeHive!,
                          box,
                          moveUp: false,
                        );
                        _runSetState(() {});
                      }
                    : null,
              ),
              const SizedBox(width: 6),
            ],
            if (!isBottom)
              _buildGloveSquareIconBtn(
                icon: Icons.delete_outline_rounded,
                color: Colors.redAccent,
                bgColor: Colors.red.withAlpha(28),
                onTap: () => _removeElementFromActiveHive(box),
              )
            else
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  Icons.lock_outline,
                  size: 18,
                  color: Colors.white38,
                ),
              ),
          ],
        ),
            // Optional SLIX NFC frame summary and sweep button when frame management is enabled.
            if (_repository.frameManagementEnabled && box.isFrameBox) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: assignedFrames.isNotEmpty
                        ? Colors.tealAccent.withAlpha(110)
                        : Colors.white12,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.nfc,
                      size: 17,
                      color: assignedFrames.isNotEmpty
                          ? Colors.tealAccent
                          : Colors.amberAccent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        assignedFrames.isNotEmpty
                            ? 'SLIX keretek: ${assignedFrames.length} db'
                            : 'Nincs SLIX keret beolvasva',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: assignedFrames.isNotEmpty
                              ? Colors.tealAccent
                              : Colors.white60,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 36,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.tealAccent,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: () => _scanSlixFramesForBox(box),
                        icon: const Icon(Icons.sensors, size: 16),
                        label: const Text(
                          'Végighúzás (NFC)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Builds a compact icon button used inside the slim queen-excluder bar.
  Widget _buildSlimExcluderBtn({
    required IconData icon,
    required Color color,
    Color? bgColor,
    VoidCallback? onTap,
  }) {
    return SizedBox(
      width: 34,
      height: 26,
      child: Material(
        color: bgColor ?? const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: onTap != null ? color.withAlpha(160) : Colors.white12,
                width: 1.2,
              ),
            ),
            child: Icon(icon, color: color, size: 17),
          ),
        ),
      ),
    );
  }

  /// Builds a 44x44 glove-friendly square icon button for tower reorder/remove actions.
  Widget _buildGloveSquareIconBtn({
    required IconData icon,
    required Color color,
    Color? bgColor,
    VoidCallback? onTap,
  }) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Material(
        color: bgColor ?? const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: onTap != null ? color.withAlpha(140) : Colors.white12,
                width: 1.4,
              ),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
        ),
      ),
    );
  }

  /// Builds a color-coded colony status button (`green`, `yellow`, `orange`, `purple`, `red`).
  Widget _buildStatusButton(String label, String statusKey, Color color) {
    final bool isSelected = _activeHive?.status == statusKey;
    return SizedBox(
      height: 46,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _updateHiveStatus(statusKey),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isSelected ? color : color.withAlpha(45),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color, width: isSelected ? 2.5 : 1.2),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? Colors.black : Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ),
    );
  }
}
