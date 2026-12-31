// Part of hive_detail_sheet.dart containing the collapsible bottom action cards
// for colony function selection, treatment & inspection actions, and the novelty
// "Useless button" toggle shown when no accordion section is expanded.

part of 'hive_detail_sheet.dart';

/// Extension providing the bottom accordion cards on [_HiveDetailSheetState].
extension _HiveDetailCardsPart on _HiveDetailSheetState {
  /// Builds the collapsible bottom action cards (colony function, treatment &
  /// inspection, and the collapsed-state utility toggle) for the hive detail sheet.
  List<Widget> _buildBottomActionCards(
    BuildContext context,
    HiveRepository repository,
    BoxElement? bottomBroodBox,
  ) {
    return <Widget>[
    // Section 1: Colony function selector & master plan card (hidden when another section is expanded).
    if (!_hasAnyExpandedSection || _functionExpanded) ...[
      InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _toggleSection('function'),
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
              color: _functionExpanded
                  ? Colors.tealAccent.withAlpha(180)
                  : Colors.white24,
              width: 1.4,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.tune_rounded,
                    color: Colors.tealAccent,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment:
                          CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Család funkció',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          getHiveFamilyFunctionLabel(
                            widget.hive.familyFunction,
                          ),
                          style: const TextStyle(
                            color: Colors.tealAccent,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_functionExpanded) ...[
                    const Text(
                      'Kinyit',
                      style: TextStyle(
                        color: Colors.tealAccent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.expand_more_rounded,
                      color: Colors.tealAccent,
                      size: 22,
                    ),
                  ],
                ],
              ),
              // Expanded state: quick-select ChoiceChips and full FamilyFunctionScreen launcher.
              if (_functionExpanded) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final opt in const [
                      ('méz', 'Méztermelő'),
                      ('tartalék', 'Tartalék / Raj'),
                      ('propolisz', 'Propolisz'),
                      ('pollen', 'Virágpor'),
                      ('dajka', 'Dajka'),
                      ('donor', 'Donor'),
                    ])
                      ChoiceChip(
                        selected:
                            normalizeHiveFamilyFunctionCategory(
                              widget.hive.familyFunction,
                            ) ==
                            normalizeHiveFamilyFunctionCategory(
                              opt.$1,
                            ),
                        onSelected: (_) {
                          _runSetState(() {
                            widget.hive.familyFunction =
                                opt.$1;
                          });
                          // Persist role change without triggering a relapse check.
                          repository.updateHive(
                            widget.hive,
                            historyEventType:
                                'funkcio_valtozas',
                            historyDescription:
                                'Család funkció módosítva: ${opt.$2}.',
                            skipRelapseCheck: true,
                          );
                        },
                        label: Text(opt.$2),
                        selectedColor: Colors.tealAccent,
                        backgroundColor: const Color(
                          0xFF0F172A,
                        ),
                        labelStyle: TextStyle(
                          color:
                              normalizeHiveFamilyFunctionCategory(
                                    widget
                                        .hive
                                        .familyFunction,
                                  ) ==
                                  normalizeHiveFamilyFunctionCategory(
                                    opt.$1,
                                  )
                              ? Colors.black
                              : Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.tealAccent,
                      foregroundColor: Colors.black,
                      minimumSize: const Size(
                        double.infinity,
                        44,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () async {
                      await FamilyFunctionScreen.open(
                        context,
                        widget.hive,
                        repository,
                      );
                      if (mounted) _runSetState(() {});
                    },
                    icon: const Icon(
                      Icons.open_in_new,
                      size: 18,
                    ),
                    label: const Text(
                      'Részletes funkció & Mesterterv',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      const SizedBox(height: 10),
    ],

    // Section 2: Treatment, inspections, diseases, and colony grading card.
    if (!_hasAnyExpandedSection ||
        _treatmentExpanded) ...[
      InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _toggleSection('treatment'),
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
              color: _treatmentExpanded
                  ? Colors.orangeAccent.withAlpha(180)
                  : Colors.white24,
              width: 1.4,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.medical_services_outlined,
                    color: Colors.orangeAccent,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment:
                          CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Kezelés & Vizsgálat',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Vizsgálatok, kezelések, betegségek & osztályozás',
                          style: TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_treatmentExpanded) ...[
                    const Text(
                      'Kinyit',
                      style: TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.expand_more_rounded,
                      color: Colors.orangeAccent,
                      size: 22,
                    ),
                  ],
                ],
              ),
              if (_treatmentExpanded) ...[
                const SizedBox(height: 12),
                // Warn before medicating if honey supers, active pollen traps, or propolis grids are mounted.
                if (widget
                    .hive
                    .hasBlockingBoxesForTreatment) ...[
                  Padding(
                    padding: const EdgeInsets.only(
                      bottom: 10,
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(
                        8,
                      ),
                      onTap: () {
                        showDialog<void>(
                          context: context,
                          builder: (dialogCtx) =>
                              AlertDialog(
                            backgroundColor: const Color(
                              0xFF1E293B,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(
                                    16,
                                  ),
                            ),
                            title: const Row(
                              children: [
                                Icon(
                                  Icons
                                      .warning_amber_rounded,
                                  color:
                                      Colors.amberAccent,
                                ),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Gyógyszeres kezelés előtt',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight:
                                          FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            content: const Text(
                              'A kaptáron méztér / pollengyűjtő / propoliszháló található.\n\n'
                              'Ha már eltávolítottad, nyisd meg a kaptár konfigurációját a torony frissítéséhez.',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                            ),
                            actions: [
                              Row(
                                children: [
                                  Expanded(
                                    child: SizedBox(
                                      height: 46,
                                      child: OutlinedButton(
                                        onPressed: () =>
                                            Navigator.pop(
                                              dialogCtx,
                                            ),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor:
                                              Colors
                                                  .white70,
                                          side: const BorderSide(
                                            color: Colors
                                                .white24,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(
                                                  10,
                                                ),
                                          ),
                                        ),
                                        child: const Text(
                                          'Vissza',
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(
                                    width: 10,
                                  ),
                                  Expanded(
                                    child: SizedBox(
                                      height: 46,
                                      child: ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              Colors
                                                  .amberAccent,
                                          foregroundColor:
                                              Colors
                                                  .black,
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(
                                                  10,
                                                ),
                                          ),
                                        ),
                                        onPressed: () async {
                                          Navigator.pop(
                                            dialogCtx,
                                          );
                                          // Open hive tower configuration so the user can update mounted boxes.
                                          await Future.sync(
                                            widget
                                                .onConfigurePressed,
                                          );
                                          if (mounted) {
                                            repository
                                                .resolveLiveHive(
                                                  widget
                                                      .hive,
                                                );
                                            _runSetState(
                                              () {},
                                            );
                                          }
                                        },
                                        child: const Text(
                                          'Eltávolítva',
                                          style: TextStyle(
                                            fontWeight:
                                                FontWeight
                                                    .bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.withAlpha(
                            28,
                          ),
                          borderRadius:
                              BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.amberAccent
                                .withAlpha(140),
                          ),
                        ),
                        child: const Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: Colors.amberAccent,
                              size: 18,
                            ),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Figyelem: méztér / pollengyűjtő / propoliszháló fent van — gyógyszeres kezelés előtt ellenőrizd!',
                                style: TextStyle(
                                  color:
                                      Colors.amberAccent,
                                  fontSize: 11.5,
                                  fontWeight:
                                      FontWeight.w600,
                                ),
                              ),
                            ),
                            SizedBox(width: 4),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: Colors.amberAccent,
                              size: 18,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                _buildGloveFriendlyActionButtons(
                  context,
                  widget.hive,
                  repository,
                ),
              ],
            ],
          ),
        ),
      ),
      const SizedBox(height: 10),
    ],

    // Section 3: Fun/diagnostic "Useless button" shown only when all accordion cards are collapsed.
    if (!_hasAnyExpandedSection) ...[
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 8,
        ),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _uselessOn
                ? Colors.pinkAccent
                : Colors.white12,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.smart_button_outlined,
              color: _uselessOn
                  ? Colors.pinkAccent
                  : Colors.white54,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment:
                    CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Useless button',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    _uselessStatusText(),
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            Switch(
              value: _uselessOn,
              activeThumbColor: Colors.pinkAccent,
              onChanged: _triggerUselessButton,
            ),
          ],
        ),
      ),
    ],
    ];
  }
}
