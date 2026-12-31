// Master catalog, honey type/container registry, and SLIX NFC bee frame
// lifecycle management (batch registration, refurbishment, foundation,
// box assignment, reordering, and detachment) on HiveRepository.

part of 'hive_repository.dart';

/// Master data and SLIX NFC frame management extension on [HiveRepository].
extension HiveRepositoryFrames on HiveRepository {
  /// Adds or replaces a custom catalog item locally, syncs it to Supabase
  /// `catalogs`, logs the master-data change, and persists locally.
  void addCatalogItem(Map<String, dynamic> itemJson) {
    final String code = (itemJson['code'] ?? '').toString().trim();
    final String category = (itemJson['category'] ?? '').toString().trim();
    if (code.isEmpty || category.isEmpty) return;

    customCatalogItems.removeWhere(
      (c) => c['code'] == code && c['category'] == category,
    );
    customCatalogItems.add(Map<String, dynamic>.from(itemJson));

    _postToSupabase('catalogs', {
      'category': category,
      'code': code,
      'label': itemJson['label'],
      'default_size': itemJson['default_size'],
      'icon_name': itemJson['icon_name'],
      'color_hex': itemJson['color_hex'],
    });

    logHistoryEvent(
      'OFFICE',
      'torzsadat_uj_elem',
      'Új törzsadat rögzítve ($category): ${itemJson['label']} [$code].',
      metadata: itemJson,
    );
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  /// Registers a new honey type if not already present (case-insensitive),
  /// pushes it to Supabase `honey_types`, and records a processing-room log entry.
  void addHoneyType(String rawName, {String category = 'egyéb'}) {
    final String clean = rawName.trim();
    if (clean.isEmpty) return;
    final List<String> list = honeyTypes;
    final bool exists = list.any(
      (t) => t.toLowerCase() == clean.toLowerCase(),
    );
    if (!exists) {
      list.add(clean);
    }

    _postToSupabase('honey_types', {
      'name': clean,
      'category': category,
      'sort_order': list.length * 10,
      'is_active': true,
    });

    logHistoryEvent(
      'PROCESSING_ROOM',
      'torzsadat_uj_mezfajta',
      'Új mézfajta felvéve az adatbázisba: $clean.',
      metadata: {'name': clean, 'category': category},
    );
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  /// Inserts or updates a honey storage container record locally and patches
  /// Supabase `honey_containers`.
  void upsertHoneyContainer(Map<String, dynamic> containerJson) {
    final String id = (containerJson['id'] ?? '').toString().trim();
    if (id.isEmpty) return;
    final payload = {
      'id': id,
      'container_type': containerJson['container_type'],
      'honey_type': containerJson['honey_type'],
      'tare_kg': containerJson['tare_kg'],
      'net_kg': containerJson['net_kg'],
      'max_capacity_kg': containerJson['max_capacity_kg'],
      'avg_moisture': containerJson['avg_moisture'],
      'avg_sugar_brix': containerJson['avg_sugar_brix'],
      'taste_rating': containerJson['taste_rating'],
      'consistency_rating': containerJson['consistency_rating'],
      'batch_code': containerJson['batch_code'],
      'status': containerJson['status'],
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    final int idx = honeyContainers.indexWhere((c) => c['id'] == id);
    if (idx >= 0) {
      honeyContainers[idx] = payload;
    } else {
      honeyContainers.add(payload);
    }
    _patchToSupabase('honey_containers', 'id=eq.${Uri.encodeQueryComponent(id)}', payload);
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  /// Enables or disables SLIX NFC frame-level tracking and persists immediately.
  void setFrameManagementEnabled(bool enabled) {
    if (_frameManagementEnabled == enabled) return;
    _frameManagementEnabled = enabled;
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Looks up a registered [BeeFrame] by its NFC UID, normalizing hex characters
  /// to uppercase while falling back to raw trimmed uppercase matching.
  BeeFrame? getFrameByUid(String rawUid) {
    final String clean = rawUid
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), '');
    final String target = clean.isNotEmpty ? clean : rawUid.trim().toUpperCase();
    for (final f in frames) {
      if (f.nfcUid.toUpperCase() == target) return f;
    }
    return null;
  }

  /// Generates the next sequential human-readable frame code (`K_000001`, etc.),
  /// accounting for both persisted frames and [reservedCodes] within a batch.
  String generateNextFrameCode({Set<String>? reservedCodes}) {
    int maxNum = 0;
    final RegExp rx = RegExp(r'^K_(\d+)$');
    void inspect(String code) {
      final m = rx.firstMatch(code.trim().toUpperCase());
      if (m != null) {
        final int v = int.tryParse(m.group(1)!) ?? 0;
        if (v > maxNum) maxNum = v;
      }
    }

    for (final f in frames) {
      inspect(f.code);
    }
    if (reservedCodes != null) {
      for (final c in reservedCodes) {
        inspect(c);
      }
    }
    return 'K_${(maxNum + 1).toString().padLeft(6, '0')}';
  }

  /// Batch SLIX NFC frame registration (from the Office or Processing Room).
  ///
  /// Deduplicates [nfcUids], creates new [BeeFrame] records (or updates existing
  /// ones when [overwriteExisting] is `true`), upserts the batch to Supabase
  /// `frames`, logs a summary history entry, and returns the total changed count.
  int registerFramesBatch({
    required List<String> nfcUids,
    required String functionType,
    required String frameSize,
    required DateTime enteredCirculationAt,
    DateTime? lastRefurbishedAt,
    String status = 'raktar',
    String tagType = 'SLIX',
    String notes = '',
    String sourceLabel = 'Iroda',
    bool overwriteExisting = false,
  }) {
    final Set<String> seen = <String>{};
    final Set<String> reservedCodes = <String>{};
    final List<String> processedCodes = <String>[];
    final List<Map<String, dynamic>> batchPayloads = <Map<String, dynamic>>[];
    int createdCount = 0;
    int updatedCount = 0;
    final DateTime nowUtc = DateTime.now().toUtc();

    for (final rawUid in nfcUids) {
      final String uid = rawUid.trim().toUpperCase();
      if (uid.isEmpty || !seen.add(uid)) continue;

      final int existingIdx = frames.indexWhere(
        (f) => f.nfcUid.toUpperCase() == uid,
      );
      if (existingIdx >= 0) {
        if (!overwriteExisting) continue;
        final existing = frames[existingIdx];
        existing.functionType = functionType;
        existing.frameSize = frameSize;
        existing.status = status;
        existing.tagType = tagType;
        existing.enteredCirculationAt = enteredCirculationAt;
        if (lastRefurbishedAt != null) {
          existing.lastRefurbishedAt = lastRefurbishedAt;
        }
        if (notes.trim().isNotEmpty) {
          existing.notes = notes.trim();
        }
        existing.updatedAt = nowUtc;
        batchPayloads.add(existing.toJson());
        processedCodes.add(existing.code);
        updatedCount++;
      } else {
        final String nextCode = generateNextFrameCode(
          reservedCodes: reservedCodes,
        );
        reservedCodes.add(nextCode);
        final BeeFrame frame = BeeFrame(
          nfcUid: uid,
          code: nextCode,
          tagType: tagType,
          functionType: functionType,
          frameSize: frameSize,
          status: status,
          enteredCirculationAt: enteredCirculationAt,
          lastRefurbishedAt: lastRefurbishedAt,
          refurbishmentCount: lastRefurbishedAt != null ? 1 : 0,
          notes: notes.trim(),
          updatedAt: nowUtc,
        );
        frames.add(frame);
        batchPayloads.add(frame.toJson());
        processedCodes.add(frame.code);
        createdCount++;
      }
    }

    final int totalChanged = createdCount + updatedCount;
    if (totalChanged > 0) {
      unawaited(
        postBatchToSupabase('frames', batchPayloads, onConflict: 'nfc_uid'),
      );
      frames.sort((a, b) => a.code.compareTo(b.code));
      logHistoryEvent(
        sourceLabel.toLowerCase().contains('perget')
            ? 'PROCESSING_ROOM'
            : 'OFFICE',
        'keret_regisztracio',
        '$sourceLabel – Csoportos SLIX keretregisztráció: $totalChanged db '
        '(${BeeFrame.functionLabel(functionType)}, ${BeeFrame.sizeLabel(frameSize)}, '
        'új: $createdCount, frissítve: $updatedCount).',
        metadata: {
          'source': sourceLabel,
          'function_type': functionType,
          'frame_size': frameSize,
          'status': status,
          'created_count': createdCount,
          'updated_count': updatedCount,
          'codes': processedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      _notifyListeners();
    }
    return totalChanged;
  }

  /// Batch frame refurbishment (wax/foundation removal, boiling/disinfection)
  /// with optional function and status transitions.
  ///
  /// Increments `refurbishmentCount`, upserts updated records to Supabase, logs
  /// the batch operation, and returns the count of updated frames.
  int refurbishFramesBatch({
    required List<String> nfcUids,
    required DateTime refurbishedAt,
    String disinfectionMethod = 'Lúgos főzés (NaOH)',
    String? newFunctionType,
    String newStatus = 'kifozve',
    String sourceLabel = 'Feldolgozóhelyiség',
    String notes = '',
  }) {
    final Set<String> seen = <String>{};
    final List<String> updatedCodes = <String>[];
    final List<Map<String, dynamic>> batchPayloads = <Map<String, dynamic>>[];
    final DateTime nowUtc = DateTime.now().toUtc();

    for (final rawUid in nfcUids) {
      final String uid = rawUid.trim().toUpperCase();
      if (uid.isEmpty || !seen.add(uid)) continue;

      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx < 0) continue;

      final BeeFrame frame = frames[idx];
      frame.lastRefurbishedAt = refurbishedAt;
      frame.refurbishmentCount += 1;
      frame.status = newStatus;
      if (newFunctionType != null && newFunctionType.isNotEmpty) {
        frame.functionType = newFunctionType;
      }
      final String combinedNote = notes.trim().isNotEmpty
          ? '$disinfectionMethod – ${notes.trim()}'
          : disinfectionMethod;
      frame.notes = combinedNote;
      frame.updatedAt = nowUtc;
      batchPayloads.add(frame.toJson());
      updatedCodes.add(frame.code);
    }

    if (updatedCodes.isNotEmpty) {
      unawaited(
        postBatchToSupabase('frames', batchPayloads, onConflict: 'nfc_uid'),
      );
      logHistoryEvent(
        (sourceLabel.toLowerCase().contains('perget') ||
                sourceLabel.toLowerCase().contains('feldolgoz'))
            ? 'PROCESSING_ROOM'
            : 'OFFICE',
        'keret_felujitas',
        '$sourceLabel – Csoportos keretfelújítás (műlép ki, $disinfectionMethod): '
        '${updatedCodes.length} db (állapot: ${BeeFrame.statusLabel(newStatus)}).',
        metadata: {
          'source': sourceLabel,
          'disinfection_method': disinfectionMethod,
          'refurbished_at': refurbishedAt.toUtc().toIso8601String(),
          'new_status': newStatus,
          'new_function_type': newFunctionType,
          'count': updatedCodes.length,
          'codes': updatedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      _notifyListeners();
    }
    return updatedCodes.length;
  }

  /// Batch wax-foundation application in the processing room based on SLIX NFC UIDs.
  ///
  /// Updates `lastFoundationAt`, status, optional function type, and notes,
  /// then syncs to Supabase and returns the number of frames updated.
  int applyFoundationFramesBatch({
    required List<String> nfcUids,
    required DateTime foundationAt,
    String foundationType = 'Fészek műlép',
    String? newFunctionType,
    String newStatus = 'raktar',
    String sourceLabel = 'Feldolgozóhelyiség',
    String notes = '',
  }) {
    final Set<String> seen = <String>{};
    final List<String> updatedCodes = <String>[];
    final List<Map<String, dynamic>> batchPayloads = <Map<String, dynamic>>[];
    final DateTime nowUtc = DateTime.now().toUtc();

    for (final rawUid in nfcUids) {
      final String uid = rawUid.trim().toUpperCase();
      if (uid.isEmpty || !seen.add(uid)) continue;

      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx < 0) continue;

      final BeeFrame frame = frames[idx];
      frame.lastFoundationAt = foundationAt;
      frame.status = newStatus;
      if (newFunctionType != null && newFunctionType.isNotEmpty) {
        frame.functionType = newFunctionType;
      }
      final String combinedNote = notes.trim().isNotEmpty
          ? 'Műlépezve ($foundationType) – ${notes.trim()}'
          : 'Műlépezve ($foundationType)';
      frame.notes = combinedNote;
      frame.updatedAt = nowUtc;
      batchPayloads.add(frame.toJson());
      updatedCodes.add(frame.code);
    }

    if (updatedCodes.isNotEmpty) {
      unawaited(
        postBatchToSupabase('frames', batchPayloads, onConflict: 'nfc_uid'),
      );
      logHistoryEvent(
        'PROCESSING_ROOM',
        'keret_mulepezes',
        '$sourceLabel – Csoportos műlépezés ($foundationType): '
        '${updatedCodes.length} db keret (állapot: ${BeeFrame.statusLabel(newStatus)}).',
        metadata: {
          'source': sourceLabel,
          'foundation_type': foundationType,
          'foundation_at': foundationAt.toUtc().toIso8601String(),
          'new_status': newStatus,
          'new_function_type': newFunctionType,
          'count': updatedCodes.length,
          'codes': updatedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      _notifyListeners();
    }
    return updatedCodes.length;
  }

  /// Inserts or updates a single [BeeFrame] locally and patches Supabase `frames`.
  void upsertFrame(BeeFrame frame, {String? logDescription}) {
    frame.updatedAt = DateTime.now().toUtc();
    final int idx = frames.indexWhere(
      (f) => f.nfcUid.toUpperCase() == frame.nfcUid.toUpperCase(),
    );
    if (idx >= 0) {
      frames[idx] = frame;
    } else {
      frames.add(frame);
      frames.sort((a, b) => a.code.compareTo(b.code));
    }
    _patchToSupabase(
      'frames',
      'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
      frame.toJson(),
    );
    if (logDescription != null && logDescription.trim().isNotEmpty) {
      logHistoryEvent(
        'OFFICE',
        'keret_modositas',
        logDescription.trim(),
        metadata: frame.toJson(),
      );
    }
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  /// Permanently removes a [BeeFrame] by [nfcUid] from local state and Supabase.
  void deleteFrame(String nfcUid) {
    final String clean = nfcUid.trim().toUpperCase();
    final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == clean);
    if (idx < 0) return;
    final BeeFrame removed = frames.removeAt(idx);
    _deleteFromSupabase(
      'frames',
      'nfc_uid=eq.${Uri.encodeComponent(removed.nfcUid)}',
    );
    logHistoryEvent(
      'OFFICE',
      'keret_modositas',
      'Keret törölve a nyilvántartásból: ${removed.code} (SLIX: ${removed.nfcUid}).',
      metadata: {'code': removed.code, 'nfc_uid': removed.nfcUid},
    );
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  /// Maps box size aliases (e.g., `'nb'`, `'langstroth'`, `'fel_langstroth'`)
  /// into canonical [BeeFrame.frameSize] identifiers.
  static String normalizeBoxSizeForFrame(String rawSize) {
    switch (rawSize.trim().toLowerCase()) {
      case 'nb':
      case 'nb_rakodo':
      case 'nb_fekvo':
        return 'nb_rakodo';
      case 'fel_nb':
        return 'fel_nb';
      case 'hunor':
        return 'hunor';
      case 'fel_dadant':
        return 'fel_dadant';
      case 'langstroth':
      case 'lang_deep':
        return 'lang_deep';
      case 'lang_med':
        return 'lang_med';
      case 'fel_langstroth':
      case 'lang_shal':
        return 'lang_shal';
      case 'dadant':
      default:
        return 'dadant';
    }
  }

  /// Returns all non-discarded frames currently placed in [boxCode] of [hiveId],
  /// sorted by `slotIndex` ascending then frame `code`.
  List<BeeFrame> getFramesForBox({
    required String hiveId,
    required String boxCode,
  }) {
    final String cleanCode = boxCode.trim();
    if (hiveId.isEmpty || cleanCode.isEmpty) return const <BeeFrame>[];
    final list = frames
        .where(
          (f) =>
              f.status != 'selejtezve' &&
              f.currentHiveId == hiveId &&
              f.currentBoxCode == cleanCode,
        )
        .toList();
    list.sort((a, b) {
      final int sa = a.slotIndex ?? 9999;
      final int sb = b.slotIndex ?? 9999;
      if (sa != sb) return sa.compareTo(sb);
      return a.code.compareTo(b.code);
    });
    return list;
  }

  /// Batch SLIX NFC frame assignment to a hive box (from Box Top View, Tower Config,
  /// or New Hive setup).
  ///
  /// - Preserves scan swipe order via `slotIndex` (`1..N`).
  /// - Automatically reclassifies honey-super frames (`mezter`) as brood frames
  ///   (`feszek`) when placed into a brood box, invoking [onConvertedToBrood].
  /// - Auto-registers previously unseen SLIX tags and detaches removed frames
  ///   back to `'raktar'` when [replaceExistingInBox] is `true`.
  int assignFramesToBoxBatch({
    required String hiveId,
    required String hiveName,
    required String boxCode,
    required String boxName,
    required String boxType,
    required String boxSize,
    required List<String> nfcUids,
    bool replaceExistingInBox = true,
    void Function(int convertedToBrood)? onConvertedToBrood,
  }) {
    final String cleanBoxCode = boxCode.trim();
    if (hiveId.isEmpty || cleanBoxCode.isEmpty) return 0;

    // Preserve scan order while removing duplicates and blank entries.
    final List<String> orderedUids = <String>[];
    final Set<String> targetUids = <String>{};
    for (final raw in nfcUids) {
      final String u = raw.trim().toUpperCase();
      if (u.isNotEmpty && targetUids.add(u)) {
        orderedUids.add(u);
      }
    }

    final DateTime nowUtc = DateTime.now().toUtc();
    final DateTime nowLocal = DateTime.now();
    final bool targetIsHoney = boxType == 'honey';
    final bool targetIsBrood = !targetIsHoney;
    final String defaultFn = targetIsHoney ? 'mezter' : 'feszek';
    final String normSize = normalizeBoxSizeForFrame(boxSize);

    int detachedCount = 0;
    int nextSlot = 1;
    final List<Map<String, dynamic>> batchPayloads = <Map<String, dynamic>>[];

    // Either detach frames not present in the new scan or append after the highest existing slot.
    if (replaceExistingInBox) {
      for (final f in frames) {
        if (f.currentHiveId == hiveId &&
            f.currentBoxCode == cleanBoxCode &&
            !targetUids.contains(f.nfcUid.toUpperCase())) {
          f.currentHiveId = null;
          f.currentBoxCode = null;
          f.slotIndex = null;
          f.placedInBoxAt = null;
          if (f.status == 'kaptarban') {
            f.status = 'raktar';
          }
          f.updatedAt = nowUtc;
          batchPayloads.add(f.toJson());
          detachedCount++;
        }
      }
    } else {
      final existing = getFramesForBox(hiveId: hiveId, boxCode: cleanBoxCode);
      for (final f in existing) {
        final int s = f.slotIndex ?? 0;
        if (s >= nextSlot) nextSlot = s + 1;
      }
    }

    final Set<String> reservedCodes = <String>{};
    final List<String> assignedCodes = <String>[];
    int newlyRegistered = 0;
    int convertedHoneyToBrood = 0;

    for (int i = 0; i < orderedUids.length; i++) {
      final String uid = orderedUids[i];
      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx >= 0) {
        final BeeFrame frame = frames[idx];
        final bool alreadyInThisBox =
            frame.currentHiveId == hiveId &&
            frame.currentBoxCode == cleanBoxCode;
        frame.currentHiveId = hiveId;
        frame.currentBoxCode = cleanBoxCode;
        frame.status = 'kaptarban';
        if (!alreadyInThisBox || frame.placedInBoxAt == null) {
          frame.placedInBoxAt = nowLocal;
        }
        if (replaceExistingInBox) {
          frame.slotIndex = i + 1;
        } else if (!alreadyInThisBox || frame.slotIndex == null) {
          frame.slotIndex = nextSlot++;
        }

        // Reclassify honey frames placed in a brood box, or assign default function to reserve/foundation frames.
        if (targetIsBrood && frame.functionType == 'mezter') {
          frame.functionType = 'feszek';
          convertedHoneyToBrood++;
        } else if (frame.functionType == 'tartalek' ||
            frame.functionType == 'mulep') {
          frame.functionType = defaultFn;
        }

        frame.updatedAt = nowUtc;
        batchPayloads.add(frame.toJson());
        assignedCodes.add(frame.code);
      } else {
        // Auto-register previously unseen SLIX tag on the fly.
        final String nextCode = generateNextFrameCode(
          reservedCodes: reservedCodes,
        );
        reservedCodes.add(nextCode);
        final BeeFrame frame = BeeFrame(
          nfcUid: uid,
          code: nextCode,
          tagType: 'SLIX',
          functionType: defaultFn,
          frameSize: normSize,
          status: 'kaptarban',
          enteredCirculationAt: nowLocal,
          currentHiveId: hiveId,
          currentBoxCode: cleanBoxCode,
          slotIndex: replaceExistingInBox ? (i + 1) : (nextSlot++),
          placedInBoxAt: nowLocal,
          updatedAt: nowUtc,
        );
        frames.add(frame);
        batchPayloads.add(frame.toJson());
        assignedCodes.add(frame.code);
        newlyRegistered++;
      }
    }

    if (onConvertedToBrood != null) {
      onConvertedToBrood(convertedHoneyToBrood);
    }

    if (assignedCodes.isNotEmpty || detachedCount > 0) {
      unawaited(
        postBatchToSupabase('frames', batchPayloads, onConflict: 'nfc_uid'),
      );
      frames.sort((a, b) => a.code.compareTo(b.code));
      logHistoryEvent(
        hiveId,
        'keret_modositas',
        '$hiveName – $boxName SLIX keretek frissítve: ${assignedCodes.length} db beolvasva'
        '${newlyRegistered > 0 ? " (ebből $newlyRegistered db új)" : ""}'
        '${convertedHoneyToBrood > 0 ? ", $convertedHoneyToBrood db méztéri -> fészekkeretté minősítve" : ""}'
        '${detachedCount > 0 ? ", $detachedCount db kivéve" : ""}.',
        metadata: {
          'hive_id': hiveId,
          'box_code': cleanBoxCode,
          'box_name': boxName,
          'assigned_count': assignedCodes.length,
          'newly_registered': newlyRegistered,
          'converted_honey_to_brood': convertedHoneyToBrood,
          'detached_count': detachedCount,
          'codes': assignedCodes.take(50).toList(),
        },
      );
      saveHivesBoxesLocally(immediate: true);
      _notifyListeners();
    }

    return assignedCodes.length;
  }

  /// Persists a manual frame slot order inside [boxCode] of [hiveId] (e.g., from
  /// the box top-down view) and patches changed rows to Supabase.
  void reorderFramesInBox({
    required String hiveId,
    required String boxCode,
    required List<String> orderedUids,
  }) {
    final String cleanCode = boxCode.trim();
    if (hiveId.isEmpty || cleanCode.isEmpty) return;
    final DateTime nowUtc = DateTime.now().toUtc();
    bool changed = false;

    for (int i = 0; i < orderedUids.length; i++) {
      final String uid = orderedUids[i].trim().toUpperCase();
      final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == uid);
      if (idx < 0) continue;
      final BeeFrame f = frames[idx];
      if (f.currentHiveId == hiveId && f.currentBoxCode == cleanCode) {
        if (f.slotIndex != i + 1) {
          f.slotIndex = i + 1;
          f.updatedAt = nowUtc;
          _patchToSupabase(
            'frames',
            'nfc_uid=eq.${Uri.encodeComponent(f.nfcUid)}',
            f.toJson(),
          );
          changed = true;
        }
      }
    }

    if (changed) {
      saveHivesBoxesLocally(immediate: true);
      _notifyListeners();
    }
  }

  /// Removes a single frame identified by [nfcUid] from its box (returning its
  /// status to [newStatus], defaulting to `'raktar'`) and renumbers the remaining
  /// frames' `slotIndex` values contiguously.
  void removeFrameFromBox(String nfcUid, {String newStatus = 'raktar'}) {
    final String clean = nfcUid.trim().toUpperCase();
    final int idx = frames.indexWhere((f) => f.nfcUid.toUpperCase() == clean);
    if (idx < 0) return;

    final BeeFrame frame = frames[idx];
    final String? prevHiveId = frame.currentHiveId;
    final String? prevBoxCode = frame.currentBoxCode;
    final DateTime nowUtc = DateTime.now().toUtc();

    frame.currentHiveId = null;
    frame.currentBoxCode = null;
    frame.slotIndex = null;
    frame.placedInBoxAt = null;
    if (frame.status == 'kaptarban') {
      frame.status = newStatus;
    }
    frame.updatedAt = nowUtc;
    _patchToSupabase(
      'frames',
      'nfc_uid=eq.${Uri.encodeComponent(frame.nfcUid)}',
      frame.toJson(),
    );

    // Compact slot indices of remaining frames in the source box.
    if (prevHiveId != null && prevBoxCode != null) {
      final remaining = getFramesForBox(
        hiveId: prevHiveId,
        boxCode: prevBoxCode,
      );
      for (int i = 0; i < remaining.length; i++) {
        if (remaining[i].slotIndex != i + 1) {
          remaining[i].slotIndex = i + 1;
          remaining[i].updatedAt = nowUtc;
          _patchToSupabase(
            'frames',
            'nfc_uid=eq.${Uri.encodeComponent(remaining[i].nfcUid)}',
            remaining[i].toJson(),
          );
        }
      }
    }

    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  /// Detaches all frames belonging to [boxCode] in [hiveId] (e.g., when removing
  /// a box or finishing an escapement harvest) and sets their status to [newStatus].
  ///
  /// Returns the number of detached frames.
  int detachFramesFromBox({
    required String hiveId,
    required String boxCode,
    String newStatus = 'raktar',
  }) {
    final String cleanCode = boxCode.trim();
    if (hiveId.isEmpty || cleanCode.isEmpty) return 0;
    final DateTime nowUtc = DateTime.now().toUtc();
    final List<Map<String, dynamic>> batchPayloads = <Map<String, dynamic>>[];

    for (final f in frames) {
      if (f.currentHiveId == hiveId && f.currentBoxCode == cleanCode) {
        f.currentHiveId = null;
        f.currentBoxCode = null;
        f.slotIndex = null;
        f.placedInBoxAt = null;
        if (f.status == 'kaptarban') {
          f.status = newStatus;
        }
        f.updatedAt = nowUtc;
        batchPayloads.add(f.toJson());
      }
    }
    if (batchPayloads.isNotEmpty) {
      unawaited(
        postBatchToSupabase('frames', batchPayloads, onConflict: 'nfc_uid'),
      );
    }
    return batchPayloads.length;
  }

}
