/// Colony function and master-plan workflow selection part of [BroodBoxControlScreen].
///
/// Lets the beekeeper assign a colony category (Collector, Breeding, Decommission),
/// pick a specific sub-function (e.g. Honey, Nurse, Demaree, Queen Replacement,
/// Hans quarantine protocol), inspect live tower/equipment conflicts, and launch
/// an editable master-plan workflow schedule for breeding colonies.
part of 'brood_box_control_screen.dart';

/// Screen for assigning a hive's functional role and starting breeding master plans.
class FamilyFunctionScreen extends StatefulWidget {
  final HiveData hive;
  final HiveRepository repository;

  const FamilyFunctionScreen({
    super.key,
    required this.hive,
    required this.repository,
  });

  /// Pushes [FamilyFunctionScreen] onto the navigator using the live resolved hive instance.
  static Future<void> open(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    return Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => FamilyFunctionScreen(
          hive: repository.resolveLiveHive(hive),
          repository: repository,
        ),
      ),
    );
  }

  @override
  State<FamilyFunctionScreen> createState() => _FamilyFunctionScreenState();
}

/// Manages category/sub-function/master-plan selection and applies role changes to [HiveRepository].
class _FamilyFunctionScreenState extends State<FamilyFunctionScreen> {
  String _selectedCategory = 'Gyűjtő';
  String _selectedSubFunction = 'méz';
  String _selectedPlanType = 'petes_mesterterv';

  bool get _isBreedingCategory => _selectedCategory == 'Tenyész';

  /// Initializes the UI selections from the hive's current function, flags, and active protocol.
  @override
  void initState() {
    super.initState();
    _syncSelectionFromHive(widget.hive);
  }

  /// Maps the [hive]'s stored [familyFunction], quarantine/Demaree/equipment flags,
  /// and active workflow protocol into the 3-level selector state.
  void _syncSelectionFromHive(HiveData hive) {
    final String raw = hive.familyFunction.trim();
    final String lower = raw.toLowerCase();
    final String cat = normalizeHiveFamilyFunctionCategory(raw);

    if (hive.isQuarantined || cat == 'hans') {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'Hans';
      _selectedPlanType = 'grumpy_cat';
    } else if (lower == 'anyacsere' || hive.isQueenReplacementActive) {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'anyacsere';
      _selectedPlanType = 'anyacsere_folyamat';
    } else if (lower.contains('szezon')) {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'szezon végén';
      _selectedPlanType = 'oxalsav_egyszeri';
    } else if (cat == 'cull') {
      _selectedCategory = 'Felszámol';
      _selectedSubFunction = 'selejt';
      _selectedPlanType = 'felerosites_mesterterv';
    } else if (hive.isDemaree || lower.contains('szapor')) {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'szaporitas_demaree';
      _selectedPlanType = 'demaree_szaporitas';
    } else if (lower == 'starter') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'starter';
      _selectedPlanType = 'alcas_mesterterv';
    } else if (cat == 'nurse') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'dajka';
      _selectedPlanType = 'alcas_mesterterv';
    } else if (cat == 'donor') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'donor';
      _selectedPlanType = 'petes_mesterterv';
    } else if (cat == 'breeder') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'törzscsalád';
      _selectedPlanType = 'oxalsav_sorozat';
    } else if (cat == 'drone_breeder') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'apa';
      _selectedPlanType = 'hereskeret';
    } else if (cat == 'reserve') {
      _selectedCategory = 'Tenyész';
      _selectedSubFunction = 'tartalék';
      _selectedPlanType = 'petes_mesterterv';
    } else if (cat == 'propolis' || hive.hasPropolisGrid) {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'propolisz';
      _selectedPlanType = 'hereskeret';
    } else if (cat == 'pollen' || hive.hasActivePollenTrap) {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'pollen';
      _selectedPlanType = 'alcas_mesterterv';
    } else if (lower.contains('méhméreg') || lower.contains('mehmereg')) {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'méhméreg';
      _selectedPlanType = 'grumpy_cat';
    } else {
      _selectedCategory = 'Gyűjtő';
      _selectedSubFunction = 'méz';
      _selectedPlanType = 'petes_mesterterv';
    }

    if (hive.protocol != null && hive.protocol!.trim().isNotEmpty) {
      final String normProto = HiveRepository.normalizeWorkflowCode(
        hive.protocol!,
      );
      if (widget.repository.getWorkflowTemplate(normProto) != null) {
        _selectedPlanType = normProto;
      }
    }
  }

  /// Returns the grid items (ID, label, icon, default master plan) for the active category.
  List<Map<String, dynamic>> _getSubFunctions() {
    if (_selectedCategory == 'Gyűjtő') {
      return [
        {
          'id': 'méz',
          'label': 'Méz',
          'icon': Icons.breakfast_dining,
          'plan': 'petes_mesterterv',
        },
        {
          'id': 'pollen',
          'label': 'Pollen',
          'icon': Icons.spa,
          'plan': 'alcas_mesterterv',
        },
        {
          'id': 'propolisz',
          'label': 'Propolisz',
          'icon': Icons.texture,
          'plan': 'hereskeret',
        },
        {
          'id': 'méhméreg',
          'label': 'Méhméreg',
          'icon': Icons.dangerous,
          'plan': 'grumpy_cat',
        },
      ];
    } else if (_selectedCategory == 'Tenyész') {
      return [
        {
          'id': 'dajka',
          'label': 'Dajka',
          'icon': Icons.child_care,
          'plan': 'alcas_mesterterv',
        },
        {
          'id': 'donor',
          'label': 'Donor',
          'icon': Icons.group,
          'plan': 'petes_mesterterv',
        },
        {
          'id': 'starter',
          'label': 'Starter',
          'icon': Icons.bolt,
          'plan': 'alcas_mesterterv',
        },
        {
          'id': 'törzscsalád',
          'label': 'Törzscsalád',
          'icon': Icons.workspace_premium,
          'plan': 'oxalsav_sorozat',
        },
        {'id': 'apa', 'label': 'Apa', 'icon': Icons.male, 'plan': 'hereskeret'},
        {
          'id': 'szaporitas_demaree',
          'label': 'Szaporítás\n(Demaree)',
          'icon': Icons.call_split,
          'plan': 'demaree_szaporitas',
        },
        {
          'id': 'tartalék',
          'label': 'Tartalék / Raj',
          'icon': Icons.shield_outlined,
          'plan': 'petes_mesterterv',
        },
      ];
    } else {
      return [
        {
          'id': 'selejt',
          'label': 'Selejt család',
          'icon': Icons.call_merge,
          'plan': 'felerosites_mesterterv',
        },
        {
          'id': 'anyacsere',
          'label': 'Anyacsere',
          'icon': Icons.emergency,
          'plan': 'anyacsere_folyamat',
        },
        {
          'id': 'szezon végén',
          'label': 'Szezon végén',
          'icon': Icons.timer_off,
          'plan': 'oxalsav_egyszeri',
        },
        {
          'id': 'Hans',
          'label': 'Hans (Elpusztítás)',
          'icon': Icons.local_fire_department,
          'plan': 'grumpy_cat',
        },
      ];
    }
  }

  /// Persists the chosen sub-function [item] to the hive, enforcing quarantine locks,
  /// queen-replacement flags, Hans protocol activation, or Demaree mode as needed.
  void _executeFunctionSelection(Map<String, dynamic> item) {
    if (widget.hive.isQuarantined && item['id'] != 'Hans') {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.redAccent, width: 2),
          ),
          title: const Row(
            children: [
              Icon(Icons.warning, color: Colors.redAccent, size: 24),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Karantén Zárlat!',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'Ez a kaptár nyúlós költésrothadás miatti szigorú hatósági zárlat alatt áll!\n\n'
            'A TELJES TORONY fertőzöttnek minősül: sem fiók, sem keret nem kerülhet át máshova, '
            'és nem használható donor-, dajka- vagy gyűjtőcsaládként!',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
              ),
              onPressed: () => Navigator.pop(ctx),
              child: const Text(
                'Megértettem',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
      return;
    }

    setState(() {
      _selectedSubFunction = item['id'];
      _selectedPlanType = item['plan'];
    });

    if (item['id'] == 'anyacsere') {
      widget.hive.queenReplacementState = 'needs_replacement';
      widget.repository.setHiveWorkflowStep(
        widget.hive.id,
        'anyasitas',
        'needs_replacement',
      );
      widget.hive.status = 'red';
      if (widget.hive.queen != null) widget.hive.queen!.needsReplacement = true;
      widget.hive.familyFunction = _selectedSubFunction;
      widget.repository.updateHive(
        widget.hive,
        historyEventType: 'anyacsere_jeloles',
        historyDescription:
            'Család funkció módosítva: anyacsere (sürgős csere megjelölve).',
      );
    } else if (item['id'] == 'Hans') {
      widget.repository.activateHansProtocol(widget.hive);
    } else {
      if (item['id'] == 'szaporitas_demaree') {
        widget.repository.setHiveDemareeMode(widget.hive, true);
      }
      widget.hive.familyFunction = _selectedSubFunction;
      widget.repository.updateHive(
        widget.hive,
        historyEventType: 'funkcio_valtozas',
        historyDescription: 'Család funkció módosítva: $_selectedSubFunction.',
      );
    }

    if (_isBreedingCategory) {
      // For breeding colonies, keep the selection and let the bottom CTA launch the master plan.
    } else {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Család funkció rögzítve: $_selectedSubFunction'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  /// Handles tapping a sub-function tile, showing a confirmation dialog for the
  /// destructive Hans protocol or any detected tower-equipment mismatches.
  void _onSubFunctionSelected(Map<String, dynamic> item) {
    if (item['id'] == 'Hans') {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.redAccent, width: 2),
          ),
          title: const Row(
            children: [
              Icon(
                Icons.local_fire_department,
                color: Colors.redAccent,
                size: 28,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Figyelem: Hans-protokoll!',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'A Hans nem egy selejt család, hanem AZONNALI ÉS TELJES ELPUSZTÍTÁST jelent!\n\n'
            'Alkalmazása: Nyúlós költésrothadás miatti hatósági karantén és kénlapos megsemmisítés.\n\n'
            '⚠️ SZIGORÚ SZABÁLY: A NYÚLÓS KÖLTÉSROTHADÁSNÁL A TELJES TORONY (minden fészek- és méztéri fiók, aljdeszka, etető, keretek, mézkészlet) KARANTÉN ZÁRLAT ALÁ KERÜL!\n\n'
            'Ebből a kaptárból szigorúan TILOS bármilyen fiókot, keretet, fiasítást, mézet vagy népet átadni más családoknak vagy a pergetőbe!\n\n'
            'Biztosan elpusztításra és zárlatra ítéled ezt a családot?',
            style: TextStyle(color: Colors.white70, fontSize: 13),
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
                _executeFunctionSelection(item);
              },
              child: const Text('Igen, végrehajtom'),
            ),
          ],
        ),
      );
    } else {
      final String targetId = item['id'] as String;
      final mismatches = findExistingTowerMismatchesForFunction(
        widget.hive,
        targetId,
      );
      if (mismatches.isNotEmpty) {
        showFunctionChangeTowerMismatchDialog(
          context: context,
          hive: widget.hive,
          newFunctionLabel: getHiveFamilyFunctionLabel(targetId),
          mismatches: mismatches,
          onConfirm: () => _executeFunctionSelection(item),
        );
        return;
      }
      _executeFunctionSelection(item);
    }
  }

  /// Builds the 3-step colony function & master-plan selector UI.
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Család funkció & Mesterterv',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Live colony and tower state summary banner with conflict highlights.
              _buildLiveColonyAndTowerStateBanner(),
              const SizedBox(height: 12),
              // Step 1: High-level category buttons (Collector, Breeding, Decommission).
              const Text(
                '1. Válassz kategóriát:',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _buildCategoryButton(
                      label: 'Gyűjtő',
                      icon: Icons.opacity,
                      isSelected: _selectedCategory == 'Gyűjtő',
                      onTap: () {
                        setState(() {
                          _selectedCategory = 'Gyűjtő';
                          final fnCat = normalizeHiveFamilyFunctionCategory(
                            widget.hive.familyFunction,
                          );
                          if (fnCat == 'propolis' ||
                              widget.hive.hasPropolisGrid) {
                            _selectedSubFunction = 'propolisz';
                            _selectedPlanType = 'hereskeret';
                          } else if (fnCat == 'pollen' ||
                              widget.hive.hasActivePollenTrap) {
                            _selectedSubFunction = 'pollen';
                            _selectedPlanType = 'alcas_mesterterv';
                          } else {
                            _selectedSubFunction = 'méz';
                            _selectedPlanType = 'petes_mesterterv';
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildCategoryButton(
                      label: 'Tenyész',
                      icon: Icons.workspace_premium,
                      isSelected: _selectedCategory == 'Tenyész',
                      onTap: () {
                        setState(() {
                          _selectedCategory = 'Tenyész';
                          final fnCat = normalizeHiveFamilyFunctionCategory(
                            widget.hive.familyFunction,
                          );
                          if (widget.hive.isDemaree) {
                            _selectedSubFunction = 'szaporitas_demaree';
                            _selectedPlanType = 'demaree_szaporitas';
                          } else if (fnCat == 'donor') {
                            _selectedSubFunction = 'donor';
                            _selectedPlanType = 'petes_mesterterv';
                          } else if (fnCat == 'breeder') {
                            _selectedSubFunction = 'törzscsalád';
                            _selectedPlanType = 'oxalsav_sorozat';
                          } else if (fnCat == 'drone_breeder') {
                            _selectedSubFunction = 'apa';
                            _selectedPlanType = 'hereskeret';
                          } else if (fnCat == 'reserve') {
                            _selectedSubFunction = 'tartalék';
                            _selectedPlanType = 'petes_mesterterv';
                          } else {
                            _selectedSubFunction = 'dajka';
                            _selectedPlanType = 'alcas_mesterterv';
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildCategoryButton(
                      label: 'Felszámol',
                      icon: Icons.cancel_outlined,
                      isSelected: _selectedCategory == 'Felszámol',
                      onTap: () {
                        setState(() {
                          _selectedCategory = 'Felszámol';
                          if (widget.hive.isQuarantined) {
                            _selectedSubFunction = 'Hans';
                            _selectedPlanType = 'grumpy_cat';
                          } else if (widget.hive.isQueenReplacementActive) {
                            _selectedSubFunction = 'anyacsere';
                            _selectedPlanType = 'anyacsere_folyamat';
                          } else {
                            _selectedSubFunction = 'szezon végén';
                            _selectedPlanType = 'oxalsav_egyszeri';
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Step 2: 2-column grid of detailed sub-functions for the active category.
              const Text(
                '2. Válassz részletes funkciót:',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),

              Expanded(
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: 1.2,
                  ),
                  itemCount: _getSubFunctions().length,
                  itemBuilder: (context, index) {
                    final item = _getSubFunctions()[index];
                    final isSelected =
                        _selectedSubFunction == item['id'] ||
                        (item['id'] == 'törzscsalád' &&
                            _selectedSubFunction == 'anya');
                    return ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isSelected
                            ? Colors.amber
                            : const Color(0xFF1E293B),
                        foregroundColor: isSelected
                            ? Colors.black
                            : Colors.amberAccent,
                        side: BorderSide(
                          color: isSelected
                              ? Colors.amberAccent
                              : Colors.white24,
                          width: isSelected ? 2 : 1,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        elevation: 4,
                      ),
                      onPressed: () => _onSubFunctionSelected(item),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          item['id'] == 'méz'
                              ? HoneyPotIcon(
                                  size: 42,
                                  color: isSelected
                                      ? Colors.black
                                      : Colors.amberAccent,
                                )
                              : Icon(
                                  item['icon'],
                                  size: 42,
                                  color: isSelected
                                      ? Colors.black
                                      : Colors.amberAccent,
                                ),
                          const SizedBox(height: 10),
                          Text(
                            item['label'],
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: isSelected ? Colors.black : Colors.white,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),

              // Step 3 (Breeding only): Horizontal master-plan template picker and launch button.
              if (_isBreedingCategory) ...[
                _buildPlanSelector(),
                const SizedBox(height: 12),
              ],

              if (_isBreedingCategory)
                SizedBox(
                  width: double.infinity,
                  height: 70,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () async {
                      if (_selectedPlanType == 'oxalsav_sorozat' ||
                          _selectedPlanType == 'oxalsav_egyszeri') {
                        final ok = await guardOxalicSublimationFeeder(
                          context,
                          widget.hive,
                          widget.repository,
                        );
                        if (!ok || !context.mounted) return;
                      }
                      if (_selectedSubFunction == 'szaporitas_demaree' ||
                          _selectedPlanType == 'demaree_szaporitas') {
                        widget.repository.setHiveDemareeMode(
                          widget.hive,
                          true,
                        );
                      }
                      widget.hive.familyFunction = _selectedSubFunction;
                      widget.repository.updateHive(
                        widget.hive,
                        historyEventType: 'funkcio_valtozas',
                        historyDescription:
                            'Tenyész funkció rögzítve: $_selectedSubFunction.',
                      );
                      widget.repository.schedulePlanForHive(
                        widget.hive.id,
                        _selectedPlanType,
                        DateTime.now(),
                      );
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Funkció rögzítve: $_selectedSubFunction | Mesterterv elindítva!',
                          ),
                          backgroundColor: Colors.green,
                        ),
                      );
                    },
                    icon: const Icon(Icons.play_arrow, size: 28),
                    label: Text(
                      'Terv indítása: ${widget.repository.getWorkflowTemplate(_selectedPlanType)?.name.split(' (').first ?? _selectedSubFunction}',
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Builds a status banner summarizing the hive's current function, attached equipment,
  /// potential conflicts (e.g. honey supers vs. propolis/pollen), and active protocol.
  Widget _buildLiveColonyAndTowerStateBanner() {
    final hive = widget.hive;
    final String fnCat = normalizeHiveFamilyFunctionCategory(
      hive.familyFunction,
    );
    final String fnLabel = getHiveFamilyFunctionLabel(hive.familyFunction);
    final int honeyCount = hive.boxes
        .where((b) => b.isFrameBox && hive.resolveBoxRole(b) == 'honey')
        .length;
    final bool hasFeeder = hive.hasFeeder;
    final bool honeyConflict =
        honeyCount > 0 && (fnCat == 'propolis' || fnCat == 'pollen');
    final bool feederConflict =
        hasFeeder && (fnCat == 'propolis' || fnCat == 'honey');
    final bool missingPropolisGrid =
        fnCat == 'propolis' && !hive.hasPropolisGrid;
    final String? activeProtoName =
        (hive.protocol != null && hive.protocol!.trim().isNotEmpty)
        ? (widget.repository
                  .getWorkflowTemplate(
                    HiveRepository.normalizeWorkflowCode(hive.protocol!),
                  )
                  ?.name ??
              hive.protocol!)
        : null;

    /// Builds a compact status chip for tower equipment or conflict indicators.
    Widget chip({
      required IconData icon,
      required String text,
      required Color color,
      bool warning = false,
    }) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withAlpha(warning ? 48 : 30),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: warning ? 1.6 : 1.1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              text,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (honeyConflict || feederConflict || missingPropolisGrid)
              ? Colors.orangeAccent
              : Colors.tealAccent.withAlpha(140),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.hive, color: Colors.amberAccent, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${hive.name} • Jelenlegi: $fnLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (widget.repository.isHivePendingSync(hive.id))
                const Icon(
                  Icons.sync_rounded,
                  color: Colors.cyanAccent,
                  size: 16,
                ),
            ],
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (hive.hasPropolisGrid)
                chip(
                  icon: Icons.texture,
                  text: 'Propoliszháló fenn',
                  color: Colors.amberAccent,
                ),
              if (missingPropolisGrid)
                chip(
                  icon: Icons.warning_amber_rounded,
                  text: 'Propoliszháló nincs fenn',
                  color: Colors.orangeAccent,
                  warning: true,
                ),
              if (hive.hasActivePollenTrap)
                chip(
                  icon: Icons.spa,
                  text: 'Virágporgyűjtő aktív',
                  color: Colors.orangeAccent,
                ),
              if (honeyCount > 0)
                chip(
                  icon: honeyConflict
                      ? Icons.warning_amber_rounded
                      : Icons.inventory_2,
                  text: honeyConflict
                      ? 'Méztér fenn ($honeyCount db) – ütközés!'
                      : 'Méztér: $honeyCount db',
                  color: honeyConflict ? Colors.redAccent : Colors.amber,
                  warning: honeyConflict,
                ),
              if (hasFeeder)
                chip(
                  icon: feederConflict
                      ? Icons.warning_amber_rounded
                      : Icons.water_drop,
                  text: feederConflict
                      ? 'Tetőetető fenn – ütközés!'
                      : 'Tetőetető fenn',
                  color: feederConflict
                      ? Colors.redAccent
                      : Colors.lightBlueAccent,
                  warning: feederConflict,
                ),
              if (hive.isDemaree)
                chip(
                  icon: Icons.call_split,
                  text: 'Demaree aktív',
                  color: Colors.purpleAccent,
                ),
              if (!hive.hasPropolisGrid &&
                  !missingPropolisGrid &&
                  !hive.hasActivePollenTrap &&
                  honeyCount == 0 &&
                  !hasFeeder &&
                  !hive.isDemaree)
                chip(
                  icon: Icons.check_circle_outline,
                  text: 'Alap fészekfiók',
                  color: Colors.tealAccent,
                ),
              if (activeProtoName != null)
                chip(
                  icon: Icons.playlist_add_check,
                  text: 'Terv: $activeProtoName',
                  color: Colors.tealAccent,
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Builds the horizontal master-plan selector from active `schedule_plan` workflow templates.
  Widget _buildPlanSelector() {
    final repo = widget.repository;
    final String current = HiveRepository.normalizeWorkflowCode(
      _selectedPlanType,
    );
    final templates = repo.workflowTemplates
        .where(
          (t) =>
              t.isActive &&
              t.mode == 'schedule_plan' &&
              (t.category == 'anyaneveles' ||
                  t.code == 'hereskeret' ||
                  t.code == current),
        )
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '3. Válassz mestertervet (Iroda → Folyamatok menüben szerkeszthető):',
          style: TextStyle(
            color: Colors.white70,
            fontSize: 13,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 78,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: templates.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, i) {
              final t = templates[i];
              final bool sel = t.code == current;
              final int stepCount = repo.getStepsForWorkflow(t.code).length;
              final int days = repo.getWorkflowTotalDays(t.code);
              return InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _selectedPlanType = t.code),
                child: Container(
                  width: 210,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: sel
                        ? Colors.tealAccent.withValues(alpha: 0.18)
                        : const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: sel ? Colors.tealAccent : Colors.white24,
                      width: sel ? 2 : 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Icon(
                            sel
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            color: sel ? Colors.tealAccent : Colors.white38,
                            size: 16,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              t.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: sel ? Colors.white : Colors.white70,
                                fontWeight: FontWeight.bold,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$stepCount lépés • $days nap',
                        style: TextStyle(
                          color: sel ? Colors.tealAccent : Colors.white38,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Builds a top-level category selector button (`Gyűjtő`, `Tenyész`, `Felszámol`).
  Widget _buildCategoryButton({
    required String label,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          color: isSelected ? Colors.teal.shade700 : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? Colors.tealAccent : Colors.white24,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              color: isSelected ? Colors.white : Colors.tealAccent,
              size: 26,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : Colors.white70,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

