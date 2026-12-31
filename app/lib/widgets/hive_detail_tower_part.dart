// Interactive hive-tower stack builder for HiveDetailSheet.
// Renders the collapsible tower header with live sensor summary, optional
// collapsed honey-super stack, and individual cards for bottom boards, pollen
// traps, queen excluders, escapement boards, cleaning supers, feeders, and boxes.

part of 'hive_detail_sheet.dart';

/// Tower stack rendering extension on [_HiveDetailSheetState].
extension _HiveDetailTowerPart on _HiveDetailSheetState {
  /// Builds the collapsible tower header and, when expanded, the top-to-bottom
  /// list of hive elements in [displayedBoxes].
  List<Widget> _buildTowerSection(
    BuildContext context,
    HiveRepository repository,
    List<BoxElement> displayedBoxes,
    int escapementIndex,
    DateTime now,
    BoxElement? bottomBroodBox,
  ) {
    return <Widget>[
    // Collapsible tower summary header showing box-equivalents and compact sensor badges.
    if (!_hasAnyExpandedSection || _towerExpanded) ...[
      InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _toggleSection('tower'),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 11,
        ),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _towerExpanded
                ? Colors.amberAccent.withAlpha(180)
                : Colors.white24,
            width: 1.4,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                HiveTowerIcon(
                  size: 16,
                  color: widget.hive.requiresSpanifer
                      ? Colors.orangeAccent
                      : Colors.amberAccent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Torony felépítése (${widget.hive.formattedBoxEquivalent} / 4 fiók • ${displayedBoxes.length} elem)',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (!_towerExpanded) ...[
                  const Text(
                    'Kinyit',
                    style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.expand_more_rounded,
                    color: Colors.amberAccent,
                    size: 22,
                  ),
                ],
              ],
            ),
            if (!_towerExpanded) ...[
              const SizedBox(height: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  children: [
                    _buildSensorBadge(
                      Icons.thermostat,
                      '${widget.hive.temp.toStringAsFixed(1)} °C',
                      Colors.amber,
                    ),
                    const SizedBox(width: 8),
                    _buildSensorBadge(
                      Icons.water_drop,
                      '${widget.hive.humidity.toStringAsFixed(0)} %',
                      Colors.lightBlueAccent,
                    ),
                    const SizedBox(width: 8),
                    _buildSensorBadge(
                      Icons.mic,
                      '${widget.hive.zcr.toStringAsFixed(0)} Hz',
                      Colors.purpleAccent,
                    ),
                    const SizedBox(width: 8),
                    _buildSensorBadge(
                      Icons.battery_full,
                      '${widget.hive.batteryVoltage.toStringAsFixed(2)} V',
                      Colors.tealAccent,
                    ),
                    const SizedBox(width: 8),
                    _buildSensorBadge(
                      Icons.scale,
                      '${widget.hive.weight.toStringAsFixed(1)} kg',
                      Colors.greenAccent,
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    ),
    const SizedBox(height: 10),
    ],

    // Expanded vertical stack of tower elements, grouping 2+ honey supers by default.
    if (_towerExpanded)
      ...() {
        bool isHoneySuperCard(BoxElement b) =>
            b.isFrameBox &&
            !isCleaningSuperBox(b) &&
            (widget.hive.resolveBoxRole(b) == 'honey' ||
                b.type.toLowerCase() == 'honey');
        final int honeySuperCount =
            displayedBoxes.where(isHoneySuperCard).length;
        final bool collapseHoneyStack =
            honeySuperCount >= 2 && !_honeyStackExpanded;
        bool renderedHoneyHeader = false;
        final List<Widget> visibleCards = [];

        for (final box in displayedBoxes) {
          final bool isHoneyCard = isHoneySuperCard(box);
          // Collapse multiple honey supers into a single expandable header card.
          if (isHoneyCard && honeySuperCount >= 2) {
            if (collapseHoneyStack) {
              if (!renderedHoneyHeader) {
                renderedHoneyHeader = true;
                visibleCards.add(
                  Padding(
                    padding: const EdgeInsets.only(
                      bottom: 10,
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(
                        12,
                      ),
                      onTap: () => _runSetState(
                        () => _isHoneyStackExpanded =
                            true,
                      ),
                      child: Container(
                        padding:
                            const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius:
                              BorderRadius.circular(12),
                          border: Border.all(
                            color: Colors.amberAccent
                                .withAlpha(150),
                            width: 1.4,
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.inventory_2_outlined,
                              color: Colors.amberAccent,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment
                                        .start,
                                children: [
                                  Text(
                                    'Méztér ($honeySuperCount db fiók)',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight:
                                          FontWeight.bold,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const Text(
                                    'Egymáson lévő méztéri fiókok — koppints a kibontáshoz',
                                    style: TextStyle(
                                      color:
                                          Colors.white54,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(
                              Icons.expand_more,
                              color: Colors.amberAccent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }
              continue;
            } else if (!renderedHoneyHeader) {
              renderedHoneyHeader = true;
              visibleCards.add(
                Padding(
                  padding: const EdgeInsets.only(
                    bottom: 8,
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(
                      10,
                    ),
                    onTap: () => _runSetState(
                      () => _isHoneyStackExpanded = false,
                    ),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amberAccent
                            .withAlpha(36),
                        borderRadius:
                            BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.amberAccent,
                          width: 1.4,
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.unfold_less,
                            color: Colors.amberAccent,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Méztér összecsukása ($honeySuperCount db fiók)',
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontWeight:
                                    FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.expand_less,
                            color: Colors.amberAccent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }
          }
          visibleCards.add(Builder(builder: (_) {
        final displayName = _getBoxDisplayName(box);
        final bool isBottomBroodBox =
            (bottomBroodBox != null &&
                box.code == bottomBroodBox.code);
        final bool isFeeder =
            (displayName == 'Tetőetető' ||
                displayName == 'Etető' ||
                box.type == 'feeder' ||
                box.type == 'roof_feeder');
        final bool isEscapement =
            (displayName == 'Szöktető' ||
                box.type == 'escapement' ||
                box.type == '13');
        final bool isPropolisGrid =
            isPropolisGridBox(box);
        final bool isCleaningSuper =
            isCleaningSuperBox(box);

        final bool canBeEscaped = (box.isFrameBox &&
            !isBottomBroodBox &&
            !isFeeder &&
            !isEscapement &&
            !isQueenExcluderBox(box) &&
            box.type != 'roof' &&
            box.type != 'bottom' &&
            box.type != 'pollen_trap' &&
            box.type != 'vent' &&
            !widget.hive.isQuarantined);

        final int currentBoxIndex =
            widget.hive.boxes.indexOf(box);
        final bool isDirectlyAboveEscapement =
            (escapementIndex != -1 &&
                currentBoxIndex == escapementIndex + 1);
        final bool isEscapedByBoard =
            (escapementIndex != -1 &&
                currentBoxIndex > escapementIndex &&
                canBeEscaped);
        final bool isEscapementOverdue =
            isEscapement &&
            isHiveEscapementOverdue(
              widget.hive,
              box,
              now: now,
            );

        final Color boxBorderColor = _getBoxBorderColor(
          box: box,
          isEscapedByBoard: isEscapedByBoard,
          isDirectlyAboveEscapement:
              isDirectlyAboveEscapement,
          isEscapementOverdue: isEscapementOverdue,
        );

        // Bottom board card: Varroa check countdown, camera mite counter, config, and toggle.
        if (box.type == 'bottom' ||
            displayName == 'Aljdeszka') {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10.0),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                await Future.sync(
                  widget.onConfigurePressed,
                );
                if (mounted) {
                  repository.resolveLiveHive(widget.hive);
                  _runSetState(() {});
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: boxBorderColor,
                    width: box.isActive ? 2.0 : 1.5,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.dns_outlined,
                      color: boxBorderColor,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment:
                            CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              const Text(
                                'Aljdeszka',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight:
                                      FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(width: 6),
                              BoxInfoButton(box: box),
                            ],
                          ),
                        if (box.isActive) ...[
                          const SizedBox(height: 2),
                          Text(
                            _getBottomBoardStatusText(
                              box,
                            ),
                            style: TextStyle(
                              color: box.statusUpdatedAt !=
                                          null &&
                                      DateTime.now()
                                              .difference(
                                                box.statusUpdatedAt!,
                                              )
                                              .inHours >=
                                          HiveRepository
                                              .instance
                                              .varroaBoardDurationHours
                                  ? Colors.amberAccent
                                  : Colors.white60,
                              fontSize: 10.5,
                              fontWeight: box.statusUpdatedAt !=
                                          null &&
                                      DateTime.now()
                                              .difference(
                                                box.statusUpdatedAt!,
                                              )
                                              .inHours >=
                                          HiveRepository
                                              .instance
                                              .varroaBoardDurationHours
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                            maxLines: 1,
                            overflow:
                                TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (box.isActive) ...[
                    IconButton(
                      icon: const Icon(
                        Icons.center_focus_strong,
                        color: Colors.amberAccent,
                        size: 22,
                      ),
                      tooltip: 'Élőképes Atkaszámláló',
                      onPressed: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) =>
                                VarroaCounterScreen(
                                  hive: widget.hive,
                                ),
                          ),
                        );
                        if (mounted) _runSetState(() {});
                      },
                    ),
                  ],
                  Container(
                    margin: const EdgeInsets.only(right: 4),
                    decoration: BoxDecoration(
                      color: Colors.amberAccent
                          .withAlpha(32),
                      borderRadius: BorderRadius.circular(
                        10,
                      ),
                      border: Border.all(
                        color: Colors.amberAccent
                            .withAlpha(140),
                      ),
                    ),
                    child: IconButton(
                      constraints: const BoxConstraints(
                        minWidth: 40,
                        minHeight: 40,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(
                        Icons.settings_rounded,
                        color: Colors.amberAccent,
                        size: 22,
                      ),
                      tooltip:
                          'Torony konfigurálása (NFC / QR / kézi)',
                      onPressed: () async {
                        await Future.sync(
                          widget.onConfigurePressed,
                        );
                        if (mounted) {
                          repository.resolveLiveHive(
                            widget.hive,
                          );
                          _runSetState(() {});
                        }
                      },
                    ),
                  ),
                  Switch(
                    value: box.isActive,
                    activeThumbColor: Colors.deepOrange,
                    onChanged: widget.hive.isQuarantined
                        ? null
                        : (val) {
                            _runSetState(() {
                              repository
                                  .toggleBoxActiveState(
                                    widget.hive,
                                    box,
                                    val,
                                  );
                            });
                          },
                  ),
                ],
              ),
            ),
          ),
          );
        // Pollen trap card: pulsing alert when active, colony/function/treatment guards on enable.
        } else if (box.type == 'pollen_trap' ||
            displayName == 'Pollengyűjtő') {
          void togglePollen(bool val) {
            if (widget.hive.isQuarantined) return;
            if (val) {
              // Auto-switch colony function to pollen collection when eligible.
              if (repository
                  .canAutoSwitchToPollenCollection(
                    widget.hive,
                  )) {
                bool switchedFn = false;
                _runSetState(() {
                  switchedFn = repository
                      .enablePollenTrapWithAutoSwitch(
                        widget.hive,
                        box,
                      );
                });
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

              void doFinalEnable() {
                _runSetState(() {
                  repository.toggleBoxActiveState(
                    widget.hive,
                    box,
                    true,
                  );
                });
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Virágporgyűjtés bekapcsolva!',
                    ),
                    backgroundColor: Colors.orange,
                  ),
                );
              }

              // Guard against weak colonies or active chemical treatments before enabling trap.
              void proceedWithEnable() {
                final String? pendingTreatment =
                    repository.getPendingTreatmentReason(
                      widget.hive,
                    );
                if (widget.hive.isWeakOrSick ||
                    widget.hive.isPoorPerformer) {
                  showWeakColonyWarningDialog(
                    context: context,
                    hive: widget.hive,
                    actionTitle:
                        'Pollengyűjtő bekapcsolása',
                    onConfirm: doFinalEnable,
                  );
                } else if (pendingTreatment != null) {
                  showWeakColonyWarningDialog(
                    context: context,
                    hive: widget.hive,
                    actionTitle:
                        'Pollengyűjtő bekapcsolása (kezelés alatt)',
                    customWarningMessage:
                        '$pendingTreatment.\n\nKezelés alatt álló családon a virágporgyűjtés szermaradvány-kockázatot jelent és gyengíti a családot.',
                    onConfirm: doFinalEnable,
                  );
                // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
                  doFinalEnable();
                }
              }

              // Check for colony-function mismatch and honey-super conflicts before enabling.
              final fnPollenMismatch =
                  evaluateFamilyFunctionBoxMismatch(
                    hive: widget.hive,
                    boxType: 'pollen_trap',
                    boxName: 'Pollengyűjtő',
                  );
              void checkHoneyAndProceed() {
                if (widget.hive.hasHoneySuper) {
                  showPollenHoneyConflictDialog(
                    context: context,
                    hive: widget.hive,
                    conflictType:
                        'enabling_pollen_with_honey',
                    onConfirm: proceedWithEnable,
                  );
                // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
                  proceedWithEnable();
                }
              }

              if (fnPollenMismatch != null) {
                showFamilyFunctionBoxMismatchDialog(
                  context: context,
                  hive: widget.hive,
                  mismatch: fnPollenMismatch,
                  isActivation: true,
                  onConfirm: () {
                    repository.logHistoryEvent(
                      widget.hive.id,
                      'nem_megfelelo_elem_felulbiralas',
                      'Figyelmeztetés felülbírálva (${fnPollenMismatch.functionLabel}): Pollengyűjtő bekapcsolva.',
                    );
                    if (fnPollenMismatch.functionLabel ==
                        'Méztermelés') {
                      proceedWithEnable();
                    // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
                      checkHoneyAndProceed();
                    }
                  },
                );
              // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
                checkHoneyAndProceed();
              }
            // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
              _runSetState(() {
                repository.toggleBoxActiveState(
                  widget.hive,
                  box,
                  false,
                );
              });
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    !repository.hasActivePollenTrapForHive(widget.hive) &&
                            widget.hive.familyFunction.trim().toLowerCase().contains('méz')
                        ? 'Virágporgyűjtés kikapcsolva – család visszaállt mézgyűjtésre'
                        : 'Virágporgyűjtés kikapcsolva',
                  ),
                  backgroundColor: Colors.teal,
                ),
              );
            }
          }

          return Padding(
            padding: const EdgeInsets.only(bottom: 10.0),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => togglePollen(!box.isActive),
                child: box.isActive
                    ? FadeTransition(
                        opacity: _softPulseAnim,
                        child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: box.isActive
                        ? const Color(0xFF450A0A)
                        : const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: box.isActive
                          ? Colors.redAccent
                          : boxBorderColor,
                      width: box.isActive ? 2.2 : 1.5,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.filter_vintage,
                        color: boxBorderColor,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            children: [
                              const Text(
                                'Pollengyűjtő',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight:
                                      FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(width: 6),
                              BoxInfoButton(box: box),
                              const SizedBox(width: 4),
                              BoxHelpButton(box: box),
                            ],
                          ),
                        ),
                      ),
                      Switch(
                        value: box.isActive,
                        activeThumbColor: Colors.redAccent,
                        activeTrackColor:
                            Colors.redAccent.withAlpha(140),
                        onChanged: widget.hive.isQuarantined
                            ? null
                            : togglePollen,
                      ),
                    ],
                  ),
                ),
              )
                    : Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: boxBorderColor,
                            width: 1.5,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.filter_vintage,
                              color: boxBorderColor,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Row(
                                  children: [
                                    const Text(
                                      'Pollengyűjtő',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    BoxInfoButton(box: box),
                                    const SizedBox(width: 4),
                                    BoxHelpButton(box: box),
                                  ],
                                ),
                              ),
                            ),
                            Switch(
                              value: box.isActive,
                              activeThumbColor: Colors.orange,
                              activeTrackColor:
                                  Colors.orange.withAlpha(120),
                              onChanged: widget.hive.isQuarantined
                                  ? null
                                  : togglePollen,
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          );
        // Thin horizontal queen-excluder divider strip.
        } else if (isQueenExcluderBox(box)) {
          final Color exColor =
              (widget.hive.isQuarantined ||
                      box.isQuarantined)
                  ? Colors.redAccent
                  : const Color(0xFF00E5FF);
          return Padding(
            padding: const EdgeInsets.only(bottom: 8.0),
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () => widget.onConfigurePressed(),
              child: Container(
                width: double.infinity,
                height: 24,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF083344),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: exColor,
                    width: 1.8,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.grid_4x4,
                      color: exColor,
                      size: 14,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'ANYARÁCS',
                      style: TextStyle(
                        color: exColor,
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        letterSpacing: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
          final IconData boxIcon = _getBoxIcon(box);
          final String boxTitle =
              _getBoxFormattedTitle(box);

          return Padding(
            padding: const EdgeInsets.only(bottom: 10.0),
            child: InkWell(
              onTap: () {
                if (isFeeder) {
                  // Block feeder configuration when Hans-protocol quarantine is active.
                  if (widget.hive.isQuarantined) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(
                          const SnackBar(
                            content: Text(
                              '🔥 Hans-protokoll zárlat: az etetés le van tiltva ezen a tornyon!',
                            ),
                            backgroundColor: Colors.red,
                          ),
                        );
                    return;
                  }
                  _openFeederSettingsDialog(
                    context,
                    widget.hive,
                  );
                } else if (isEscapement) {
                  // Tapping an escapement card does not open a frame box view.
                } else if (!box.isFrameBox) {
                  widget.onConfigurePressed();
                // General box card: escapement board, cleaning super, roof feeder, or frame box.
        } else {
                  () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (ctx) =>
                            BoxTopViewScreen(
                              hive: widget.hive,
                              box: box,
                              repository: repository,
                            ),
                      ),
                    );
                    if (mounted) _runSetState(() {});
                  }();
                }
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: boxBorderColor,
                    width: (isDirectlyAboveEscapement ||
                            isEscapement ||
                            isEscapedByBoard ||
                            boxBorderColor !=
                                Colors.greenAccent)
                        ? 2.0
                        : 1.5,
                  ),
                ),
                child: Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    // Escapement board controls: overnight status badge, finish, and remove buttons.
                    if (isEscapement) ...[
                      Row(
                        children: [
                          Icon(
                            boxIcon,
                            color: isEscapementOverdue
                                ? Colors.redAccent
                                : Colors.amberAccent,
                            size: 22,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            boxTitle,
                            maxLines: 1,
                            overflow:
                                TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(width: 5),
                          BoxInfoButton(box: box),
                          const SizedBox(width: 4),
                          BoxHelpButton(box: box),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Align(
                              alignment:
                                  Alignment.centerRight,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child:
                                    _buildEscapementOvernightBadge(
                                      box,
                                    ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: SizedBox(
                              height: 38,
                              child: ElevatedButton.icon(
                                style: ElevatedButton
                                    .styleFrom(
                                      backgroundColor:
                                          Colors
                                              .tealAccent,
                                      foregroundColor:
                                          const Color(
                                            0xFF0F172A,
                                          ),
                                      shape:
                                          RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(
                                                  8,
                                                ),
                                          ),
                                      padding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                    ),
                                onPressed: () =>
                                    _showFinishEscapementConfirmation(
                                      context,
                                      widget.hive,
                                      repository,
                                    ),
                                icon: const Icon(
                                  Icons
                                      .check_circle_rounded,
                                  size: 16,
                                  color: Color(0xFF0F172A),
                                ),
                                label: const FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'Szöktetés kész',
                                    style: TextStyle(
                                      fontWeight:
                                          FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: SizedBox(
                              height: 38,
                              child: OutlinedButton.icon(
                                style: OutlinedButton
                                    .styleFrom(
                                      foregroundColor:
                                          Colors
                                              .redAccent,
                                      side: BorderSide(
                                        color: Colors
                                            .redAccent
                                            .withAlpha(
                                              160,
                                            ),
                                        width: 1.2,
                                      ),
                                      backgroundColor:
                                          Colors.red
                                              .withAlpha(
                                                25,
                                              ),
                                      shape:
                                          RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(
                                                  8,
                                                ),
                                          ),
                                      padding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 6,
                                          ),
                                    ),
                                onPressed: () {
                                  repository
                                      .removeBoxFromHive(
                                        widget.hive,
                                        box,
                                      );
                                  _runSetState(() {});
                                  ScaffoldMessenger.of(
                                    context,
                                  ).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Szöktető eltávolítva a kaptárból (fiókok a toronyban maradtak).',
                                      ),
                                      backgroundColor:
                                          Colors.orange,
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 15,
                                  color: Colors.redAccent,
                                ),
                                label: const FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'Kivétel',
                                    style: TextStyle(
                                      fontWeight:
                                          FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    // Post-harvest cleaning super controls: morning due badge and removal button.
                    ] else if (isCleaningSuper) ...[
                      Row(
                        children: [
                          const Icon(
                            Icons
                                .cleaning_services_outlined,
                            color: Colors.lightBlueAccent,
                            size: 22,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              boxTitle,
                              maxLines: 1,
                              overflow:
                                  TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight:
                                    FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          _buildCleaningSuperOvernightBadge(
                            box,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor:
                                Colors.lightBlueAccent,
                            foregroundColor: const Color(
                              0xFF0F172A,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(
                                    10,
                                  ),
                            ),
                          ),
                          onPressed: () =>
                              _showFinishCleaningSupersConfirmation(
                                context,
                                widget.hive,
                                repository,
                              ),
                          icon: const Icon(
                            Icons.check_circle_rounded,
                            size: 20,
                            color: Color(0xFF0F172A),
                          ),
                          label: const Text(
                            'Kitakarítva — Leszedés',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    // Standard box header row: icon, title, info/help, frame count, escapement/delete actions.
                    ] else ...[
                      Row(
                        children: [
                          if (isFeeder)
                            CandyIcon(
                              size: 22,
                              status: widget
                                  .hive
                                  .feederStatus,
                            )
                          else
                            Icon(
                              boxIcon,
                              color: boxBorderColor,
                              size: 22,
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    boxTitle,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight:
                                          FontWeight.bold,
                                      fontSize: 14,
                                    ),
                                    overflow:
                                        TextOverflow
                                            .ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                BoxInfoButton(box: box),
                                if (BoxHelpButton.hasHelp(
                                  box,
                                )) ...[
                                  const SizedBox(width: 2),
                                  BoxHelpButton(box: box),
                                ],
                                if (repository
                                        .frameManagementEnabled &&
                                    box.isFrameBox) ...[
                                  () {
                                    final int fc = repository
                                        .getFramesForBox(
                                          hiveId: widget
                                              .hive
                                              .id,
                                          boxCode:
                                              box.code,
                                        )
                                        .length;
                                    if (fc <= 0) {
                                      return const SizedBox.shrink();
                                    }
                                    return Padding(
                                      padding:
                                          const EdgeInsets.only(
                                            left: 6,
                                          ),
                                      child: Container(
                                        padding:
                                            const EdgeInsets.symmetric(
                                              horizontal:
                                                  6,
                                              vertical: 2,
                                            ),
                                        decoration: BoxDecoration(
                                          color: Colors
                                              .tealAccent
                                              .withAlpha(
                                                30,
                                              ),
                                          borderRadius:
                                              BorderRadius.circular(
                                                6,
                                              ),
                                          border: Border.all(
                                            color: Colors
                                                .tealAccent
                                                .withAlpha(
                                                  110,
                                                ),
                                          ),
                                        ),
                                        child: Text(
                                          '$fc keret',
                                          style: const TextStyle(
                                            color: Colors
                                                .tealAccent,
                                            fontSize:
                                                10.5,
                                            fontWeight:
                                                FontWeight
                                                    .bold,
                                          ),
                                        ),
                                      ),
                                    );
                                  }(),
                                ],
                              ],
                            ),
                          ),
                          if (canBeEscaped) ...[
                            Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius:
                                    BorderRadius.circular(
                                      8,
                                    ),
                                onTap: () {
                                  repository
                                      .insertEscapeBoardUnderBox(
                                        widget.hive,
                                        box,
                                      );
                                  _runSetState(() {});
                                  final DateTime dueLocal =
                                      computeNextMorningEscapementDueDate(
                                        DateTime.now(),
                                        latitude: widget
                                            .hive
                                            .location
                                            .latitude,
                                        longitude: widget
                                            .hive
                                            .location
                                            .longitude,
                                      );
                                  ScaffoldMessenger.of(
                                    context,
                                  ).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Leszöktetés elindítva: Szöktető behelyezve a(z) "$boxTitle" alá! '
                                        'Másnap reggelre (napkelte + 1 óra: ${formatTimeHm(dueLocal)}) szökteti le a méheket.',
                                      ),
                                      backgroundColor:
                                          Colors.teal,
                                      duration:
                                          const Duration(
                                            seconds: 4,
                                          ),
                                    ),
                                  );
                                },
                                child: Container(
                                  padding:
                                      const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 5,
                                      ),
                                  margin:
                                      const EdgeInsets.only(
                                        right: 6,
                                      ),
                                  decoration: BoxDecoration(
                                    color:
                                        isDirectlyAboveEscapement
                                            ? Colors
                                                  .orangeAccent
                                            : (isEscapedByBoard
                                                  ? Colors
                                                        .orange
                                                        .shade400
                                                  : Colors
                                                        .orange
                                                        .withAlpha(
                                                          30,
                                                        )),
                                    borderRadius:
                                        BorderRadius.circular(
                                          8,
                                        ),
                                    border: Border.all(
                                      color: Colors
                                          .orangeAccent,
                                      width:
                                          isDirectlyAboveEscapement
                                              ? 1.8
                                              : 1.2,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize:
                                        MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isDirectlyAboveEscapement
                                            ? Icons
                                                  .check_circle
                                            : (isEscapedByBoard
                                                  ? Icons
                                                        .filter_alt
                                                  : Icons
                                                        .filter_alt_outlined),
                                        color:
                                            isEscapedByBoard
                                                ? const Color(
                                                    0xFF0F172A,
                                                  )
                                                : Colors
                                                      .orangeAccent,
                                        size: 15,
                                      ),
                                      const SizedBox(
                                        width: 4,
                                      ),
                                      Text(
                                        isDirectlyAboveEscapement
                                            ? 'Szöktető alatt ✓'
                                            : (isEscapedByBoard
                                                  ? 'Leszöktetve'
                                                  : 'Leszöktetés'),
                                        style: TextStyle(
                                          color:
                                              isEscapedByBoard
                                                  ? const Color(
                                                      0xFF0F172A,
                                                    )
                                                  : Colors
                                                        .orangeAccent,
                                          fontSize: 10.5,
                                          fontWeight:
                                              FontWeight
                                                  .bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if ((isPropolisGrid || isFeeder) &&
                              !widget.hive.isQuarantined) ...[
                            Material(
                              color: Colors.red.withAlpha(32),
                              borderRadius: BorderRadius.circular(10),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () {
                                  repository
                                      .removeBoxFromHive(
                                        widget.hive,
                                        box,
                                      );
                                  _runSetState(() {});
                                  ScaffoldMessenger.of(
                                    context,
                                  ).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        isFeeder
                                            ? 'Tetőetető eltávolítva a kaptárból.'
                                            : !widget.hive.hasPropolisGrid &&
widget.hive.familyFunction.trim().toLowerCase().contains('méz')
? 'Propoliszháló eltávolítva, a család visszaállt méztermelőre.'
: 'Propoliszháló eltávolítva a kaptárból.',
                                      ),
                                      backgroundColor:
                                          Colors.orange,
                                    ),
                                  );
                                },
                                child: Tooltip(
                                  message: isFeeder
                                      ? 'Tetőetető eltávolítása'
                                      : 'Propoliszháló eltávolítása',
                                  child: const SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: Center(
                                      child: Icon(
                                        Icons.delete_rounded,
                                        color: Colors.redAccent,
                                        size: 24,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          const Icon(
                            Icons.open_in_full,
                            color: Colors.amberAccent,
                            size: 18,
                          ),
                        ],
                      ),
                    ],

                    // Attach live clickable sensor badges & chart link to the bottom brood box.
                    if (isBottomBroodBox) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: 8.0,
                        ),
                        child: Divider(
                          color: Colors.white24,
                          height: 1,
                        ),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisAlignment:
                              MainAxisAlignment
                                  .spaceBetween,
                          children: [
                            InkWell(
                              borderRadius:
                                  BorderRadius.circular(
                                    6,
                                  ),
                              onTap: () =>
                                  SensorHistoryChartSheet.open(
                                    context,
                                    widget.hive,
                                    repository,
                                    initialMetric:
                                        SensorChartMetric
                                            .temp,
                                  ),
                              child: _buildSensorBadge(
                                Icons.thermostat,
                                '${widget.hive.temp.toStringAsFixed(1)} °C',
                                Colors.amber,
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              borderRadius:
                                  BorderRadius.circular(
                                    6,
                                  ),
                              onTap: () =>
                                  SensorHistoryChartSheet.open(
                                    context,
                                    widget.hive,
                                    repository,
                                    initialMetric:
                                        SensorChartMetric
                                            .humidity,
                                  ),
                              child: _buildSensorBadge(
                                Icons.water_drop,
                                '${widget.hive.humidity.toStringAsFixed(0)} %',
                                Colors.lightBlueAccent,
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              borderRadius:
                                  BorderRadius.circular(
                                    6,
                                  ),
                              onTap: () =>
                                  SensorHistoryChartSheet.open(
                                    context,
                                    widget.hive,
                                    repository,
                                    initialMetric:
                                        SensorChartMetric
                                            .zcr,
                                  ),
                              child: _buildSensorBadge(
                                Icons.mic,
                                '${widget.hive.zcr.toStringAsFixed(0)} Hz',
                                Colors.purpleAccent,
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              borderRadius:
                                  BorderRadius.circular(
                                    6,
                                  ),
                              onTap: () =>
                                  SensorHistoryChartSheet.open(
                                    context,
                                    widget.hive,
                                    repository,
                                    initialMetric:
                                        SensorChartMetric
                                            .battery,
                                  ),
                              child: _buildSensorBadge(
                                Icons.battery_full,
                                '${widget.hive.batteryVoltage.toStringAsFixed(2)} V',
                                Colors.tealAccent,
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              borderRadius:
                                  BorderRadius.circular(
                                    6,
                                  ),
                              onTap: () =>
                                  SensorHistoryChartSheet.open(
                                    context,
                                    widget.hive,
                                    repository,
                                    initialMetric:
                                        SensorChartMetric
                                            .weight,
                                  ),
                              child: _buildSensorBadge(
                                Icons.scale,
                                '${widget.hive.weight.toStringAsFixed(1)} kg',
                                Colors.greenAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor:
                                Colors.amberAccent,
                            padding:
                                const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                            minimumSize: const Size(0, 32),
                            tapTargetSize:
                                MaterialTapTargetSize
                                    .shrinkWrap,
                          ),
                          onPressed: () =>
                              SensorHistoryChartSheet.open(
                                context,
                                widget.hive,
                                repository,
                              ),
                          icon: const Icon(
                            Icons.show_chart_rounded,
                            size: 16,
                          ),
                          label: const Text(
                            'Szenzor grafikonok',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    // Inline syrup level and feeding mode button for roof-feeder cards.
                    ] else if (isFeeder) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: 8.0,
                        ),
                        child: Divider(
                          color: Colors.white24,
                          height: 1,
                        ),
                      ),
                      Row(
                        children: [
                          CandyIcon(
                            size: 16,
                            status: widget
                                .hive
                                .feederStatus,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Szint: ${widget.hive.feederLevelPercent.toInt()}%',
                            style: TextStyle(
                              color: getSyrupStatusColor(
                                widget.hive.feederStatus,
                              ),
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Builder(
                        builder: (ctx) {
                          final mode =
                              widget.hive.feedingMode;
                          final isOff = mode == 'off';
                          final Color accent =
                              mode == 'smart_sensor' ||
                                      mode == 'auto_stim'
                                  ? Colors.tealAccent
                                  : (mode ==
                                              'winter_feed' ||
                                          mode == 'manual'
                                      ? Colors
                                          .lightBlueAccent
                                      : (mode ==
                                              'emergency_feed'
                                          ? Colors
                                              .orangeAccent
                                          : const Color(
                                              0xFF00E676,
                                            )));
                          final IconData icon =
                              mode == 'smart_sensor'
                                  ? Icons.sensors
                                  : (mode == 'auto_stim'
                                      ? Icons.auto_mode
                                      : (mode ==
                                              'winter_feed'
                                          ? Icons.ac_unit
                                          : (mode ==
                                                  'emergency_feed'
                                              ? Icons
                                                  .warning_amber_rounded
                                              : (mode ==
                                                      'manual'
                                                  ? Icons
                                                      .touch_app
                                                  : Icons
                                                      .power_settings_new))));
                          final String label =
                              mode == 'smart_sensor'
                                  ? 'Szenzoros serkentés (${widget.hive.feedingPortionLiters.toStringAsFixed(2)}L)'
                                  : (mode == 'auto_stim'
                                      ? 'Serkentés (${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L / ${widget.hive.feedingIntervalHours} óra)'
                                      : (mode ==
                                              'winter_feed'
                                          ? 'Feletetés (max ${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L)'
                                          : (mode ==
                                                  'emergency_feed'
                                              ? 'Ínségetetés (max ${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L)'
                                              : (mode ==
                                                      'manual'
                                                  ? 'Kézi feletetés (max ${widget.hive.feedingMaxLiters.toStringAsFixed(1)}L)'
                                                  : 'BEKAPCSOLÁS / BEÁLLÍTÁS'))));
                          return SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: () =>
                                  _openFeederSettingsDialog(
                                    context,
                                    widget.hive,
                                  ),
                              icon: Icon(icon, size: 20),
                              label: Text(
                                label,
                                textAlign:
                                    TextAlign.center,
                                style: const TextStyle(
                                  fontWeight:
                                      FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: isOff
                                    ? const Color(
                                        0xFF00E676,
                                      )
                                    : accent.withValues(
                                        alpha: 0.2,
                                      ),
                                foregroundColor: isOff
                                    ? Colors.black
                                    : accent,
                                side: BorderSide(
                                  color: accent,
                                  width: 1.4,
                                ),
                                minimumSize: const Size(
                                  double.infinity,
                                  48,
                                ),
                                padding:
                                    const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 12,
                                    ),
                                shape: RoundedRectangleBorder(
                                  borderRadius:
                                      BorderRadius.circular(
                                        10,
                                      ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }
      }));
      }
      return visibleCards;
      }(),
    ];
  }
}
