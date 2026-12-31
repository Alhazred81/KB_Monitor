// Hive tower box management extension on HiveRepository: Demaree mode toggling,
// adding/reordering/removing boxes, queen excluder deduplication, escape board
// insertion & honey harvest completion, wet-super cleaning, and pollen trap /
// bottom-board state transitions.

part of 'hive_repository.dart';

/// Hive tower and box manipulation extension on [HiveRepository].
extension HiveRepositoryBoxes on HiveRepository {
  /// Enables or disables Demaree swarm-control mode on [targetHive].
  ///
  /// When enabled, the topmost box above the queen excluder acts as an upper
  /// brood box instead of a honey super. Updates timestamps, reapplies positional
  /// roles, syncs to Supabase, and records a history event.
  void setHiveDemareeMode(HiveData targetHive, bool enabled) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    hive.isDemaree = enabled;
    final DateTime nowUtc = DateTime.now().toUtc();
    hive.towerUpdatedAt = nowUtc;
    hive.updatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _userTowerAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _towerDirtyHives.add(hive.id);
    hive.applyPositionalBoxRoles();
    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);

    logHistoryEvent(
      hive.id,
      'demaree_valtas',
      enabled
          ? 'Demaree szaporítás bekapcsolva: az anyarács feletti legfelső fiók fészekként működik.'
          : 'Demaree szaporítás kikapcsolva: az anyarács feletti fiókok méztérként működnek.',
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  // Returns true if [b] represents a queen excluder element by type or name.
  bool _isQueenExcluderBox(BoxElement b) {
    final String t = b.type.toLowerCase();
    final String n = b.name.toLowerCase();
    return t == 'queen_excluder' ||
        n.contains('anyarács') ||
        n.contains('anyaracs') ||
        n.contains('excluder');
  }

  /// Enforces at most one queen excluder per hive, removing and returning any
  /// extra duplicate excluder elements from [boxes].
  List<BoxElement> _deduplicateQueenExcluders(List<BoxElement> boxes) {
    bool seen = false;
    final List<BoxElement> removed = [];
    boxes.removeWhere((b) {
      if (_isQueenExcluderBox(b)) {
        if (seen) {
          removed.add(b);
          return true;
        }
        seen = true;
      }
      return false;
    });
    return removed;
  }

  /// Adds a new [box] to [targetHive] if singleton element constraints (one
  /// roof, bottom board, pollen trap, feeder, propolis grid, queen excluder)
  /// and the 4-full-box tower height limit allow it.
  ///
  /// Automatically sorts the tower, assigns positional box roles, activates
  /// escapements/propolis grids immediately, syncs to Supabase, and logs the expansion.
  void addBoxToHive(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    final isEscapement =
        box.type == 'escapement' ||
        box.name.toLowerCase().contains('szöktet') ||
        box.name.toLowerCase().contains('szoktet');
    final isRoof =
        !isEscapement &&
        (box.type == 'roof' ||
            ((box.name.toLowerCase().contains('tető') ||
                    box.name.toLowerCase().contains('teto')) &&
                !box.name.toLowerCase().contains('etet')));
    final isBottom =
        box.type == 'bottom' || box.name.toLowerCase().contains('alj');
    final isPollen =
        box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor');
    final isFeeder =
        box.type == 'feeder' ||
        box.type == 'roof_feeder' ||
        box.name.toLowerCase().contains('etet');
    final isPropolis = isPropolisGridBox(box);
    final isQueenExcluder = _isQueenExcluderBox(box);

    // Guard against adding duplicate singleton structural elements.
    if (isRoof &&
        hive.boxes.any(
          (b) =>
              b.type == 'roof' ||
              ((b.name.toLowerCase().contains('tető') ||
                      b.name.toLowerCase().contains('teto')) &&
                  !b.name.toLowerCase().contains('szöktet') &&
                  !b.name.toLowerCase().contains('szoktet') &&
                  !b.name.toLowerCase().contains('etet')),
        )) {
      return;
    }
    if (isBottom &&
        hive.boxes.any(
          (b) => b.type == 'bottom' || b.name.toLowerCase().contains('alj'),
        )) {
      return;
    }
    if (isPollen &&
        hive.boxes.any(
          (b) =>
              b.type == 'pollen_trap' ||
              b.name.toLowerCase().contains('pollen') ||
              b.name.toLowerCase().contains('virágpor'),
        )) {
      return;
    }
    if (isFeeder &&
        hive.boxes.any(
          (b) =>
              b.type == 'feeder' ||
              b.type == 'roof_feeder' ||
              b.name.toLowerCase().contains('etet'),
        )) {
      return;
    }
    if (isPropolis && hive.boxes.any(isPropolisGridBox)) {
      return;
    }
    if (isQueenExcluder && hive.boxes.any(_isQueenExcluderBox)) {
      return;
    }
    // Enforce the maximum 4-full-box tower height limit.
    if (!hive.canFitAdditionalBox(box)) {
      debugPrint(
        'Toronymagasság korlát: ${hive.name} már elérte a max. 4 teljes fiókot (${hive.formattedBoxEquivalent}/4), ${box.name} nem adható hozzá!',
      );
      return;
    }

    final DateTime nowLocal = DateTime.now();
    hive.towerUpdatedAt = nowLocal.toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);
    box.updatedAt = hive.towerUpdatedAt;
    if (isEscapement || isPropolis) {
      box.isActive = true;
      box.statusUpdatedAt ??= nowLocal;
    }
    hive.boxes.add(box);
    sortHiveBoxes(hive.boxes);
    hive.applyPositionalBoxRoles();
    final int calculatedPos = hive.boxes.indexOf(box) + 1;

    final Map<String, dynamic> bodyPayload = _buildBodyPayload(
      hive.id,
      box,
      calculatedPos,
    );

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'torony_bovites',
      'Torony bővítve: ${box.name}${box.size.isNotEmpty ? " (${box.size})" : ""} hozzáadva ($calculatedPos. pozíció, magasság: ${hive.formattedBoxEquivalent}/4 fiók)${hive.requiresSpanifer ? " – FIGYELEM: 1 teljes + 4 db 1/2-Dadant (3 teljes fiók) felett minimum spanifer szükséges!" : ""}.',
      metadata: bodyPayload,
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Moves [box] one slot up or down within [targetHive]'s tower stack.
  ///
  /// Fixed boundary elements (bottom board, pollen trap, feeder, propolis grid,
  /// roof) cannot be moved or crossed over. Updates `positionIndex`, reapplies
  /// positional roles, and syncs the tower to Supabase.
  void reorderBox(
    HiveData targetHive,
    BoxElement box, {
    required bool moveUp,
  }) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (box.type == 'roof' || box.type == 'bottom') return;
    final isPollen =
        box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor');
    final isFeeder =
        box.type == 'feeder' ||
        box.type == 'roof_feeder' ||
        box.name.toLowerCase().contains('etet');
    if (isPollen || isFeeder || isPropolisGridBox(box)) return;

    final int currentIndex = hive.boxes.indexOf(box);
    if (currentIndex == -1) return;

    int targetIndex = -1;
    if (moveUp) {
      targetIndex = currentIndex + 1;
      if (targetIndex >= hive.boxes.length) return;
      final target = hive.boxes[targetIndex];
      // Prevent swapping past top boundary elements (roof, feeder, propolis grid).
      if (target.type == 'roof' ||
          target.type == 'feeder' ||
          target.type == 'roof_feeder' ||
          target.name.toLowerCase().contains('etet') ||
          isPropolisGridBox(target)) {
        return;
      }

      final temp = hive.boxes[currentIndex];
      hive.boxes[currentIndex] = hive.boxes[targetIndex];
      hive.boxes[targetIndex] = temp;
    } else {
      targetIndex = currentIndex - 1;
      if (targetIndex < 0) return;
      final target = hive.boxes[targetIndex];
      // Prevent swapping past bottom boundary elements (bottom board, pollen trap).
      if (target.type == 'bottom' ||
          target.type == 'pollen_trap' ||
          target.name.toLowerCase().contains('pollen') ||
          target.name.toLowerCase().contains('virágpor')) {
        return;
      }

      final temp = hive.boxes[currentIndex];
      hive.boxes[currentIndex] = hive.boxes[targetIndex];
      hive.boxes[targetIndex] = temp;
    }

    hive.towerUpdatedAt = DateTime.now().toUtc();
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _towerDirtyHives.add(hive.id);
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    hive.applyPositionalBoxRoles();

    final bCurrent = hive.boxes[currentIndex];
    final bTarget = hive.boxes[targetIndex];
    if (bCurrent.type != 'escapement') bCurrent.updatedAt = hive.towerUpdatedAt;
    if (bTarget.type != 'escapement') bTarget.updatedAt = hive.towerUpdatedAt;
    _syncHiveTowerToSupabase(hive);

    logHistoryEvent(
      hive.id,
      'torony_atrendezes',
      'Toronyelem áthelyezve: ${box.name} (${moveUp ? "feljebb" : "lejjebb"}, ${targetIndex + 1}. pozícióba).',
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Inserts a bee escape board directly underneath [targetBox] in [targetHive],
  /// replacing any existing escape board in the tower.
  ///
  /// Blocked if the hive is under HANS quarantine. Computes the astronomical
  /// next-morning due timestamp (sunrise + 1 hour at the hive's GPS coordinates),
  /// logs the escapement start, and clears stale scheduled escapement tasks.
  void insertEscapeBoardUnderBox(HiveData targetHive, BoxElement targetBox) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (hive.isQuarantined) {
      debugPrint(
        'Zárlat: Karantén alatti torony alá tilos szöktetőt helyezni!',
      );
      return;
    }
    int targetIndex = hive.boxes.indexWhere(
      (b) =>
          identical(b, targetBox) ||
          (targetBox.dbId != null && b.dbId == targetBox.dbId),
    );
    if (targetIndex == -1) {
      targetIndex = hive.boxes.indexWhere((b) => b.code == targetBox.code);
    }
    if (targetIndex <= 0) return;

    // Remove any previously placed escape board unless it is already directly under targetBox.
    final existingEscapementIdx = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (existingEscapementIdx != -1) {
      if (existingEscapementIdx == targetIndex - 1) return;
      final oldEscapement = hive.boxes.removeAt(existingEscapementIdx);
      if (oldEscapement.dbId != null) {
        _deleteFromSupabase('bodies', 'id=eq.${oldEscapement.dbId}');
      }
      targetIndex = hive.boxes.indexWhere(
        (b) =>
            identical(b, targetBox) ||
            (targetBox.dbId != null && b.dbId == targetBox.dbId),
      );
      if (targetIndex == -1) {
        targetIndex = hive.boxes.indexWhere((b) => b.code == targetBox.code);
      }
      if (targetIndex <= 0) return;
    }

    final DateTime startLocal = DateTime.now();
    final String escapementCode =
        '${hive.id}_ESCAPEMENT_${startLocal.millisecondsSinceEpoch.toString().substring(8)}';

    final escapementBox = BoxElement(
      name: 'Szöktető',
      code: escapementCode,
      type: 'escapement',
      size: targetBox.size.isNotEmpty ? targetBox.size : 'fel_dadant',
      status: 'green',
      isActive: true,
      statusUpdatedAt: startLocal,
      updatedAt: startLocal.toUtc(),
    );

    hive.boxes.insert(targetIndex, escapementBox);
    hive.towerUpdatedAt = startLocal.toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);

    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }

    _syncHiveTowerToSupabase(hive);

    final DateTime dueLocal = computeNextMorningEscapementDueDate(
      startLocal,
      latitude: hive.location.latitude,
      longitude: hive.location.longitude,
    );
    logHistoryEvent(
      hive.id,
      'szoktetes',
      'Méhszöktetés elindítva (${targetBox.name} alatt) – esedékes másnap napkelte + 1 órakor (${formatTimeHm(dueLocal)})',
      metadata: {
        'target_box': targetBox.name,
        'escapement_code': escapementCode,
        'position_index': targetIndex + 1,
        'due_at': dueLocal.toUtc().toIso8601String(),
      },
    );

    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Convenience alias forwarding to [insertEscapeBoardUnderBox].
  void insertEscapeBoardUnderHoney(HiveData hive, BoxElement honeyBox) {
    insertEscapeBoardUnderBox(hive, honeyBox);
  }

  /// Removes an orphaned queen excluder automatically when (and only when) a
  /// honey super was removed and no honey, Demaree, or wet-cleaning supers
  /// remain above the excluder.
  bool _removeOrphanQueenExcluderIfNoHoneySupers(
    HiveData hive, {
    required bool removedAnyHoneySuper,
  }) {
    if (!removedAnyHoneySuper || !hive.hasQueenExcluder) return false;
    final bool hasRemainingAboveExcluder = hive.boxes.any((b) {
      if (!b.isFrameBox) return false;
      final role = hive.resolveBoxRole(b);
      return role == 'honey' || role == 'demaree' || role == 'wet_cleaning';
    });
    if (hasRemainingAboveExcluder) return false;

    final int before = hive.boxes.length;
    hive.boxes.removeWhere(isQueenExcluderBox);
    if (hive.boxes.length == before) return false;
    if (hive.isDemaree) {
      hive.isDemaree = false;
    }
    return true;
  }

  /// Removes [box] from [targetHive] (except the permanent bottom board).
  ///
  /// Cleans up dependent state: disables Demaree/orphan queen excluder when the
  /// last honey super is removed, reconciles propolis/pollen family functions,
  /// turns off feeding if the feeder is removed, detaches SLIX frames back to
  /// `'raktar'`, and syncs both tower and hive state to Supabase.
  void removeBoxFromHive(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (box.type == 'bottom') return;
    final bool wasHoneySuper =
        box.isFrameBox &&
        (hive.resolveBoxRole(box) == 'honey' ||
            hive.resolveBoxRole(box) == 'wet_cleaning');
    hive.boxes.removeWhere(
      (b) =>
          identical(b, box) ||
          (box.dbId != null && b.dbId == box.dbId) ||
          (box.code.isNotEmpty && b.code == box.code),
    );
    hive.towerUpdatedAt = DateTime.now().toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.towerUpdatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);
    if (!hive.hasQueenExcluder && hive.isDemaree) {
      hive.isDemaree = false;
    }
    final bool autoRemovedExcluder = _removeOrphanQueenExcluderIfNoHoneySupers(
      hive,
      removedAnyHoneySuper: wasHoneySuper,
    );
    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    // Revert propolis/pollen specialty function back to honey production if no specialty lock applies.
    final bool removedPropolis = isPropolisGridBox(box);
    if (removedPropolis &&
        !hive.hasPropolisGrid &&
        !hive.isQuarantined &&
        !hive.isLocked &&
        !hive.isQueenReplacementActive &&
        !hive.isDemaree) {
      final String curFn = hive.familyFunction.trim().toLowerCase();
      final String curCat = normalizeHiveFamilyFunctionCategory(hive.familyFunction);
      if (curCat == 'propolis' ||
          curFn.contains('propolisz') ||
          curFn.contains('virágpor') ||
          curFn.contains('viragpor') ||
          curFn.contains('pollen')) {
        hive.familyFunction = 'méz';
      }
    }
    final bool removedPollen = box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor') ||
        box.name.toLowerCase().contains('viragpor');
    if (removedPollen) {
      _reconcileInactivePollenFunction(hive);
    }
    hive.applyPositionalBoxRoles();

    if (box.type == 'escapement' ||
        box.name.toLowerCase().contains('szöktet')) {
      scheduledTasks.removeWhere(
        (t) =>
            t.hiveId == hive.id &&
            (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
      );
    }

    // Disarm automated feeding and pump pairing if the last feeder was removed.
    if (isFeederBox(box) && !hive.hasFeeder) {
      hive.feedingMode = 'off';
      hive.isAutoPaired = false;
      hive.pairedTankId = null;
      _syrupPump.pairedHiveNames.remove(hive.name);
    }

    if (box.isFrameBox && box.code.isNotEmpty) {
      detachFramesFromBox(
        hiveId: hive.id,
        boxCode: box.code,
        newStatus: 'raktar',
      );
    }

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'torony_csokkentes',
      'Toronyelem eltávolítva: ${box.name}${box.size.isNotEmpty ? " (${box.size})" : ""}'
          '${autoRemovedExcluder ? " – az utolsó méztéri fiók levételével az anyarács is automatikusan lekerült." : "."}',
      metadata: box.toJson(),
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Completes a bee-escapement harvest on [targetHive].
  ///
  /// Removes the escape board and every non-roof element above it, ensures a
  /// roof remains on top, transitions detached frames to `'pergetoben'` (in the
  /// extractor room), strips orphaned queen excluders, logs the harvest, and
  /// returns the number of harvested supers.
  int finishEscapementAndHarvest(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (hive.isQuarantined) {
      debugPrint(
        'Zárlat: Karantén alatti toronyból tilos mézteret elvenni vagy pergetni!',
      );
      return 0;
    }
    final int escapementIndex = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (escapementIndex == -1) return 0;

    final escapementBox = hive.boxes[escapementIndex];
    final List<BoxElement> remainingBoxes = [];
    final List<BoxElement> removedBoxes = [];

    for (int i = 0; i < escapementIndex; i++) {
      remainingBoxes.add(hive.boxes[i]);
    }
    removedBoxes.add(escapementBox);

    bool removedAnyHoneySuper = false;
    for (int i = escapementIndex + 1; i < hive.boxes.length; i++) {
      final b = hive.boxes[i];
      if (isRoofBox(b)) {
        remainingBoxes.add(b);
      } else {
        if (b.isFrameBox && hive.resolveBoxRole(b) == 'honey') {
          removedAnyHoneySuper = true;
        }
        removedBoxes.add(b);
      }
    }

    if (!remainingBoxes.any((b) => isRoofBox(b))) {
      remainingBoxes.add(
        BoxElement(
          name: 'Tető',
          code: '${hive.id}_ROOF',
          type: 'roof',
          size: 'dadant',
          isActive: false,
        ),
      );
    }

    hive.boxes.clear();
    hive.boxes.addAll(remainingBoxes);
    hive.towerUpdatedAt = DateTime.now().toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);

    if (!hive.hasQueenExcluder && hive.isDemaree) {
      hive.isDemaree = false;
    }
    final bool autoRemovedExcluder = _removeOrphanQueenExcluderIfNoHoneySupers(
      hive,
      removedAnyHoneySuper: removedAnyHoneySuper,
    );
    hive.applyPositionalBoxRoles();

    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')),
    );

    for (final removed in removedBoxes) {
      if (removed.isFrameBox && removed.code.isNotEmpty) {
        detachFramesFromBox(
          hiveId: hive.id,
          boxCode: removed.code,
          newStatus: 'pergetoben',
        );
      }
    }

    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }
    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);

    final int removedSuperCount = removedBoxes.length - 1;

    _postToSupabase('history_logs', {
      'monitor_mac': hive.id,
      'event_type': 'pergetes',
      'description':
          'Szöktetés kész: $removedSuperCount db méztéri fiók és a méhszöktető elvéve a toronyból'
          '${autoRemovedExcluder ? " (az utolsó méztéri fiókkal az anyarács is automatikusan lekerült)" : ""}. '
          'Megmaradt fiókok száma: ${hive.boxes.length}.',
    });

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
    return removedSuperCount;
  }

  /// Returns `true` if [hive] currently has an active wet-cleaning honey super.
  bool hasActiveCleaningSuper(HiveData hive) {
    return hive.boxes.any((b) => isCleaningSuperBox(b) && b.isActive);
  }

  /// Removes wet-cleaned honey super(s) from [targetHive], returns their
  /// frames to dry storage (`'raktar'`), and strips any orphaned queen excluder
  /// if no honey or Demaree supers remain.
  int finishCleaningSupers(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    if (hive.isQuarantined) {
      debugPrint('Zárlat: Karantén alatti toronyból tilos fiókot elvenni!');
      return 0;
    }
    final List<BoxElement> removedBoxes =
        hive.boxes.where(isCleaningSuperBox).toList();
    if (removedBoxes.isEmpty) return 0;

    hive.boxes.removeWhere(isCleaningSuperBox);
    hive.towerUpdatedAt = DateTime.now().toUtc();
    hive.updatedAt = hive.towerUpdatedAt;
    _userTowerAt[hive.id] = hive.towerUpdatedAt;
    _userStateAt[hive.id] = hive.updatedAt;
    _towerDirtyHives.add(hive.id);
    _stateDirtyHives.add(hive.id);

    final bool autoRemovedExcluder = _removeOrphanQueenExcluderIfNoHoneySupers(
      hive,
      removedAnyHoneySuper: true,
    );
    hive.applyPositionalBoxRoles();

    scheduledTasks.removeWhere(
      (t) =>
          t.hiveId == hive.id &&
          (t.id.contains('CLEANING_') || t.title.contains('Kinyalatott fiók')),
    );

    for (final removed in removedBoxes) {
      if (removed.isFrameBox && removed.code.isNotEmpty) {
        detachFramesFromBox(
          hiveId: hive.id,
          boxCode: removed.code,
          newStatus: 'raktar',
        );
      }
      if (removed.dbId != null) {
        _deleteFromSupabase('bodies', 'id=eq.${removed.dbId}');
      }
    }

    for (int i = 0; i < hive.boxes.length; i++) {
      hive.boxes[i].positionIndex = i;
    }

    _syncHiveTowerToSupabase(hive);
    _syncHiveStateToSupabase(hive);
    logHistoryEvent(
      hive.id,
      'fiok_kinyalatva',
      'Kinyalatott méztéri fiók(ok) leszedve (${removedBoxes.length} db) – száraz raktárkész állapotba helyezve.'
      '${autoRemovedExcluder ? ' Az árva anyarács automatikusan eltávolítva.' : ''}',
      metadata: {
        'removed_count': removedBoxes.length,
        'auto_removed_excluder': autoRemovedExcluder,
      },
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
    return removedBoxes.length;
  }

  /// Returns a Hungarian explanation if [targetHive] has an active treatment
  /// protocol, treatment strip, or incomplete scheduled task that blocks pollen
  /// trapping; otherwise returns `null`.
  String? getPendingTreatmentReason(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    final String proto = (hive.protocol ?? '').trim();
    if (proto.isNotEmpty &&
        proto.toLowerCase() != 'none' &&
        proto.toLowerCase() != 'nincs') {
      return 'Aktív kezelési protokoll van érvényben ($proto)';
    }
    if (hive.boxes.any(
      (b) =>
          canonicalizeHiveElementType(b.type, rawName: b.name) ==
          'treatment_strip',
    )) {
      return 'Kezelőlap hordozó van a kaptárban';
    }
    for (final t in _scheduledTasks) {
      if (t.hiveId == hive.id && !t.isCompleted) {
        return 'Függőben lévő kezelés / teendő: ${t.title}';
      }
    }
    return null;
  }

  /// Returns `true` if [targetHive] is eligible to automatically switch its
  /// family function to pollen collection when activating the pollen trap.
  ///
  /// Requires a single brood box without extra boxes, no pending treatments,
  /// no quarantine/disease/weakness flags, no active lock/queen replacement,
  /// and swarm index below 70%.
  bool canAutoSwitchToPollenCollection(HiveData targetHive) {
    final HiveData hive = _canonicalHive(targetHive);
    if (hive.hasExtraBoxes) return false;
    final bool hasBrood = hive.boxes.any(
      (b) =>
          canonicalizeHiveElementType(b.type, rawName: b.name) == 'brood_box',
    );
    if (!hasBrood) return false;
    if (getPendingTreatmentReason(hive) != null) return false;
    if (hive.isQuarantined || hive.reportedDiseases.isNotEmpty) return false;
    if (hive.isWeakOrSick || hive.isPoorPerformer) return false;
    if (hive.isLocked ||
        hive.isQueenReplacementActive ||
        hive.queenReplacementState != null) {
      return false;
    }
    if (hive.swarmIndex >= 70.0 || hive.status == 'purple') return false;
    return true;
  }

  /// Activates the pollen trap [box] on [targetHive] and switches the colony's
  /// `familyFunction` to `'pollen'` if it is not already set to pollen collection.
  ///
  /// Returns `true` if `familyFunction` was switched.
  bool enablePollenTrapWithAutoSwitch(HiveData targetHive, BoxElement box) {
    final HiveData hive = _canonicalHive(targetHive);
    final bool needsFunctionSwitch =
        normalizeHiveFamilyFunctionCategory(hive.familyFunction) != 'pollen';
    final String prevLabel = getHiveFamilyFunctionLabel(hive.familyFunction);

    if (needsFunctionSwitch) {
      hive.familyFunction = 'pollen';
      if (!hive.hasFeeder) {
        hive.feedingMode = 'off';
      }
    }

    toggleBoxActiveState(hive, box, true);

    if (needsFunctionSwitch) {
      updateHive(
        hive,
        historyEventType: 'funkcio_valtozas',
        historyDescription:
            'Család feladata automatikusan Virágporgyűjtésre állítva a pollengyűjtő bekapcsolásakor (korábbi: $prevLabel).',
      );
    }

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    return needsFunctionSwitch;
  }

  /// Toggles the active state ([newValue]) of a stateful box element (such as
  /// the Varroa bottom board or pollen trap) on [targetHive].
  ///
  /// Reconciles `familyFunction` when turning off the pollen trap, patches
  /// Supabase `bodies` (or re-syncs the tower if `dbId` is missing), logs the
  /// state transition, and persists locally.
  void toggleBoxActiveState(
    HiveData targetHive,
    BoxElement box,
    bool newValue,
  ) {
    final HiveData hive = _canonicalHive(targetHive);
    final DateTime nowLocal = DateTime.now();
    final DateTime nowUtc = nowLocal.toUtc();
    hive.updatedAt = nowUtc;
    hive.towerUpdatedAt = nowUtc;
    _userStateAt[hive.id] = nowUtc;
    _userTowerAt[hive.id] = nowUtc;
    _stateDirtyHives.add(hive.id);
    _towerDirtyHives.add(hive.id);
    box.isActive = newValue;
    box.statusUpdatedAt = newValue ? nowLocal : null;
    box.updatedAt = nowUtc;
    final bool isPollenToggle = box.type == 'pollen_trap' ||
        box.name.toLowerCase().contains('pollen') ||
        box.name.toLowerCase().contains('virágpor') ||
        box.name.toLowerCase().contains('viragpor');

    for (final b in hive.boxes) {
      final bool isPollenBoxMatch = isPollenToggle &&
          (b.type == 'pollen_trap' ||
              b.name.toLowerCase().contains('pollen') ||
              b.name.toLowerCase().contains('virágpor') ||
              b.name.toLowerCase().contains('viragpor'));
      if (identical(b, box) ||
          (box.dbId != null && b.dbId == box.dbId) ||
          (box.code.isNotEmpty && b.code == box.code) ||
          b.type == box.type ||
          isPollenBoxMatch) {
        b.isActive = newValue;
        b.statusUpdatedAt = box.statusUpdatedAt;
        b.updatedAt = box.updatedAt;
        if (!isPollenToggle) break;
      }
    }

    final String eventDesc = box.type == 'bottom'
        ? (newValue
              ? 'Aljdeszka betolva (3 napos varroa kontroll indítva)'
              : 'Aljdeszka kihúzva')
        : (newValue ? 'Pollengyűjtő bekapcsolva' : 'Pollengyűjtő kikapcsolva');

    final Map<String, dynamic> patchPayload = {
      'is_active': newValue,
      'status_updated_at': newValue ? nowLocal.toUtc().toIso8601String() : null,
      'updated_at': box.updatedAt.toIso8601String(),
    };

    bool switchedToHoney = false;
    if (isPollenToggle && !newValue) {
      switchedToHoney = _reconcileInactivePollenFunction(hive);
    }

    if (box.dbId != null) {
      _patchToSupabase('bodies', 'id=eq.${box.dbId}', patchPayload);
    } else {
      _syncHiveTowerToSupabase(hive);
    }
    if (switchedToHoney) {
      _syncHiveStateToSupabase(hive);
    }

    logHistoryEvent(
      hive.id,
      box.type == 'bottom' ? 'atkaellenőrzés' : 'pollengyűjtő',
      eventDesc,
    );

    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(hive, targetHive);
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

}
