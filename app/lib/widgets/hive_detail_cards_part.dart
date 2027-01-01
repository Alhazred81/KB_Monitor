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
    // Section 1: Colony function selector, pastoral migration switch & master plan card
    // (hidden when another accordion section is expanded).
    if (!_hasAnyExpandedSection || _functionExpanded) ...[
      Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _functionExpanded
                ? Colors.tealAccent.withAlpha(190)
                : Colors.white24,
            width: 1.5,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Tap target strictly on header row so glove taps inside the open card never collapse it accidentally.
            InkWell(
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(14),
                bottom: Radius.circular(_functionExpanded ? 0 : 14),
              ),
              onTap: () => _toggleSection('function'),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.tune_rounded,
                      color: Colors.tealAccent,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Család funkció',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.hive.isSelectedForMigration
                                ? '${getHiveFamilyFunctionLabel(widget.hive.familyFunction)} • 🚚 Vándorlásra kijelölve'
                                : getHiveFamilyFunctionLabel(
                                    widget.hive.familyFunction,
                                  ),
                            style: TextStyle(
                              color: widget.hive.isSelectedForMigration
                                  ? Colors.lightBlueAccent
                                  : Colors.tealAccent,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      _functionExpanded ? 'Bezár' : 'Kinyit',
                      style: const TextStyle(
                        color: Colors.tealAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _functionExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: Colors.tealAccent,
                      size: 24,
                    ),
                  ],
                ),
              ),
            ),
            // Expanded state: glove-friendly migration toggle, 4-category grid, sub-function grid, and master plan launcher.
            if (_functionExpanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 2, 14, 14),
                child: _buildGloveFriendlyInlineFunctionSelector(
                  context,
                  repository,
                ),
              ),
          ],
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

  /// Builds the boxing-glove-friendly inline colony function selector inside [HiveDetailSheet]:
  /// 1. Fixed 2x2 top category grid ("Termelés", "Szaporítás", "Tartalék", "Megszüntet") — never shifts vertically!
  /// 2. Sub-function buttons below (with "Tartalék" acting directly on tap without extra sub-buttons,
  ///    and a dedicated "Vándorlás" toggle button inside "Termelés"), and
  /// 3. Full-width launcher for [FamilyFunctionScreen] ("Részletes funkció & Mesterterv").
  Widget _buildGloveFriendlyInlineFunctionSelector(
    BuildContext context,
    HiveRepository repository,
  ) {
    final HiveData hive = widget.hive;
    final String activeSubId = resolveHiveSubFunctionId(hive);
    final String activeGroup =
        _inlineFunctionGroup ?? resolveHiveFamilyFunctionGroup(hive);

    // Sub-function items `(id, label, icon)` for the selected top-level category.
    final List<(String, String, IconData)> subItems = switch (activeGroup) {
      'Termelés' => const [
        ('méz', 'Méz', Icons.breakfast_dining),
        ('pollen', 'Virágpor', Icons.spa),
        ('propolisz', 'Propolisz', Icons.texture),
        ('méhméreg', 'Méhméreg', Icons.dangerous),
      ],
      'Szaporítás' => const [
        ('dajka', 'Dajka', Icons.child_care),
        ('starter', 'Starter', Icons.bolt),
        ('anya', 'Anya', Icons.workspace_premium),
        ('apa', 'Apa', Icons.male),
      ],
      'Tartalék' => const [],
      _ => const [
        ('selejt', 'Selejt', Icons.call_merge),
        ('anyacsere', 'Anyacsere', Icons.emergency),
        ('egyesites_most', 'Egyesítés: most', Icons.merge_type_rounded),
        (
          'egyesites_szezon_vegen',
          'Egyesítés: szezon végén',
          Icons.event_available,
        ),
        ('Hans', 'Hans (Zárlat)', Icons.local_fire_department),
      ],
    };

    void toggleMigration() {
      if (hive.isQuarantined) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '⚠️ Karantén zárlat alatt álló kaptár nem jelölhető ki vándorlásra!',
            ),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
      HapticFeedback.selectionClick();
      final bool ok = repository.setHiveMigrationSelection(
        hive,
        !hive.isSelectedForMigration,
      );
      if (!ok) return;
      _runSetState(() {});
    }

    Widget buildGroupTile({
      required String group,
      required IconData icon,
      required Color accent,
    }) {
      final bool isSelected = activeGroup == group;
      final bool containsActiveRole =
          resolveHiveFamilyFunctionGroup(hive) == group;
      return Expanded(
        child: SizedBox(
          height: 54,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: isSelected
                  ? (group == 'Tartalék' && containsActiveRole
                        ? accent
                        : accent.withAlpha(55))
                  : const Color(0xFF0F172A),
              foregroundColor:
                  (isSelected && group == 'Tartalék' && containsActiveRole)
                  ? Colors.black
                  : Colors.white,
              side: BorderSide(
                color: isSelected
                    ? accent
                    : (containsActiveRole
                          ? accent.withAlpha(140)
                          : Colors.white24),
                width: isSelected ? 2.4 : 1.3,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              elevation: isSelected ? 3 : 1,
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            onPressed: () {
              if (group == 'Tartalék') {
                // "Tartalék" is standalone — selecting the group directly sets the colony function!
                _runSetState(() {
                  _inlineFunctionGroup = 'Tartalék';
                });
                _onInlineSubFunctionTapped(
                  context: context,
                  repository: repository,
                  id: 'tartalék',
                  label: 'Tartalék',
                );
                return;
              }
              HapticFeedback.lightImpact();
              _runSetState(() {
                _inlineFunctionGroup = group;
              });
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  (group == 'Tartalék' && containsActiveRole)
                      ? Icons.check_circle_rounded
                      : icon,
                  size: 22,
                  color:
                      (isSelected && group == 'Tartalék' && containsActiveRole)
                      ? Colors.black
                      : (isSelected ? accent : accent.withAlpha(200)),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    group,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color:
                          (isSelected &&
                              group == 'Tartalék' &&
                              containsActiveRole)
                          ? Colors.black
                          : (isSelected ? Colors.white : Colors.white70),
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget buildSubButton((String, String, IconData) opt) {
      final String id = opt.$1;
      final String label = opt.$2;
      final IconData icon = opt.$3;
      final bool isSelected = activeSubId == id;
      final bool isHans = id == 'Hans';
      final Color accent = isHans
          ? Colors.redAccent
          : (activeGroup == 'Megszüntet'
                ? Colors.orangeAccent
                : Colors.tealAccent);

      return SizedBox(
        height: 56,
        child: ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: isSelected ? accent : const Color(0xFF0F172A),
            foregroundColor: isSelected
                ? (isHans ? Colors.white : Colors.black)
                : Colors.white,
            side: BorderSide(
              color: isSelected
                  ? accent
                  : (isHans ? Colors.redAccent.withAlpha(160) : Colors.white24),
              width: isSelected ? 2.4 : 1.4,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            elevation: isSelected ? 4 : 1,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () => _onInlineSubFunctionTapped(
            context: context,
            repository: repository,
            id: id,
            label: label,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (id == 'méz')
                HoneyPotIcon(
                  size: 22,
                  color: isSelected ? Colors.black : Colors.amberAccent,
                )
              else
                Icon(
                  icon,
                  size: 22,
                  color: isSelected
                      ? (isHans ? Colors.white : Colors.black)
                      : accent,
                ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSelected
                        ? (isHans ? Colors.white : Colors.black)
                        : Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Arrange sub-function buttons in 2-column rows (last odd item spans full width).
    final List<Widget> subRows = <Widget>[];
    for (int i = 0; i < subItems.length; i += 2) {
      if (i > 0) subRows.add(const SizedBox(height: 10));
      if (i + 1 < subItems.length) {
        subRows.add(
          Row(
            children: [
              Expanded(child: buildSubButton(subItems[i])),
              const SizedBox(width: 10),
              Expanded(child: buildSubButton(subItems[i + 1])),
            ],
          ),
        );
      } else {
        subRows.add(
          SizedBox(width: double.infinity, child: buildSubButton(subItems[i])),
        );
      }
    }

    final bool migOn = hive.isSelectedForMigration;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Fixed 2x2 top-level function groups (never shifts position!).
        const Text(
          'Fő funkciócsoport:',
          style: TextStyle(
            color: Colors.white70,
            fontSize: 12.5,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            buildGroupTile(
              group: 'Termelés',
              icon: Icons.opacity,
              accent: Colors.amberAccent,
            ),
            const SizedBox(width: 10),
            buildGroupTile(
              group: 'Szaporítás',
              icon: Icons.workspace_premium,
              accent: Colors.tealAccent,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            buildGroupTile(
              group: 'Tartalék',
              icon: Icons.shield_outlined,
              accent: Colors.cyanAccent,
            ),
            const SizedBox(width: 10),
            buildGroupTile(
              group: 'Megszüntet',
              icon: Icons.cancel_outlined,
              accent: Colors.orangeAccent,
            ),
          ],
        ),
        const SizedBox(height: 14),

        // 2. Sub-functions (or standalone Tartalék status) below the fixed 2x2 group selector.
        if (activeGroup == 'Tartalék') ...[
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: activeSubId == 'tartalék'
                  ? Colors.cyan.withAlpha(32)
                  : const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: activeSubId == 'tartalék'
                    ? Colors.cyanAccent
                    : Colors.white24,
                width: 1.6,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  activeSubId == 'tartalék'
                      ? Icons.check_circle_rounded
                      : Icons.shield_outlined,
                  color: Colors.cyanAccent,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    activeSubId == 'tartalék'
                        ? 'Tartalék család aktív'
                        : 'Érintsd meg újra a Tartalék gombot a rögzítéshez',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ] else ...[
          Text(
            '$activeGroup — feladat kiválasztása:',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          ...subRows,
          // Dedicated glove-friendly "Vándorlás" toggle button INSIDE Termelés (no top-menu jumping!).
          if (activeGroup == 'Termelés') ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: migOn
                      ? Colors.lightBlueAccent
                      : const Color(0xFF0F172A),
                  foregroundColor: migOn ? Colors.black : Colors.white,
                  side: BorderSide(
                    color: migOn
                        ? Colors.lightBlueAccent
                        : Colors.lightBlueAccent.withAlpha(150),
                    width: migOn ? 2.4 : 1.5,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  elevation: migOn ? 4 : 1,
                ),
                onPressed: toggleMigration,
                icon: Icon(
                  migOn
                      ? Icons.check_circle_rounded
                      : Icons.local_shipping_outlined,
                  size: 22,
                  color: migOn ? Colors.black : Colors.lightBlueAccent,
                ),
                label: Text(
                  migOn ? 'Vándorlásra kijelölve (BE)' : 'Vándorlás kijelölése',
                  style: TextStyle(
                    color: migOn ? Colors.black : Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 14),

        // 3. Full FamilyFunctionScreen & master-plan workflow launcher.
        SizedBox(
          width: double.infinity,
          height: 54,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              elevation: 3,
            ),
            onPressed: () async {
              await FamilyFunctionScreen.open(context, hive, repository);
              if (mounted) {
                _runSetState(() {
                  _inlineFunctionGroup = resolveHiveFamilyFunctionGroup(
                    widget.hive,
                  );
                });
              }
            },
            icon: const Icon(Icons.open_in_new, size: 22),
            label: const Text(
              'Részletes funkció & Mesterterv',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ],
    );
  }

  /// Validates quarantine locks, Hans protocol confirmation, and tower-equipment
  /// mismatches before applying an inline colony function selection.
  void _onInlineSubFunctionTapped({
    required BuildContext context,
    required HiveRepository repository,
    required String id,
    required String label,
  }) {
    final HiveData hive = widget.hive;
    if (hive.isQuarantined && id != 'Hans') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '⚠️ Nyúlós költésrothadás karantén zárlat alatt a család funkciója nem módosítható!',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (id == 'Hans') {
      if (hive.isQuarantined) return;
      _confirmHansProtocol(
        context,
        hive,
        repository,
        onConfirmed: () {
          if (mounted) {
            _runSetState(() {
              _inlineFunctionGroup = 'Megszüntet';
            });
          }
        },
      );
      return;
    }

    final mismatches = findExistingTowerMismatchesForFunction(hive, id);
    if (mismatches.isNotEmpty) {
      showFunctionChangeTowerMismatchDialog(
        context: context,
        hive: hive,
        newFunctionLabel: getHiveFamilyFunctionLabel(id),
        mismatches: mismatches,
        onConfirm: () => _commitInlineSubFunction(
          context: context,
          repository: repository,
          id: id,
          label: label,
        ),
      );
      return;
    }

    _commitInlineSubFunction(
      context: context,
      repository: repository,
      id: id,
      label: label,
    );
  }

  /// Commits the chosen colony sub-function [id] to [widget.hive], updating
  /// Demaree or queen-replacement flags as appropriate.
  void _commitInlineSubFunction({
    required BuildContext context,
    required HiveRepository repository,
    required String id,
    required String label,
  }) {
    HapticFeedback.mediumImpact();
    final HiveData hive = widget.hive;

    if (id == 'szaporitas_demaree') {
      repository.setHiveDemareeMode(hive, true);
    } else if (hive.isDemaree) {
      repository.setHiveDemareeMode(hive, false);
    }

    const Set<String> productionIds = {'méz', 'pollen', 'propolisz', 'méhméreg'};
    if (!productionIds.contains(id)) {
      hive.isSelectedForMigration = false;
    }

    if (id == 'anyacsere') {
      hive.queenReplacementState = 'needs_replacement';
      repository.setHiveWorkflowStep(
        hive.id,
        'anyasitas',
        'needs_replacement',
      );
      hive.status = 'red';
      if (hive.queen != null) {
        hive.queen!.needsReplacement = true;
      }
      hive.familyFunction = id;
      repository.updateHive(
        hive,
        historyEventType: 'anyacsere_jeloles',
        historyDescription:
            'Család funkció módosítva: Anyacsere (sürgős csere megjelölve).',
      );
    } else {
      if (hive.queenReplacementState == 'needs_replacement') {
        hive.queenReplacementState = null;
      }
      hive.familyFunction = id;
      repository.updateHive(
        hive,
        historyEventType: 'funkcio_valtozas',
        historyDescription: 'Család funkció módosítva: $label.',
        skipRelapseCheck: true,
      );
    }

    if (mounted) {
      _runSetState(() {
        _inlineFunctionGroup = resolveHiveFamilyFunctionGroup(hive);
      });
    }
  }
}
