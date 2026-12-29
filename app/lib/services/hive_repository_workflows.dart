part of 'hive_repository.dart';

extension HiveRepositoryWorkflows on HiveRepository {
  int get queenChewoutLockHours {
    final s = getStepByKey('anyasitas', 'introduced_chewout');
    if (s == null) return 336;
    if (s.lockHours > 0) return s.lockHours;
    return s.delayHours > 0 ? s.delayHours : 336;
  }

  int get queenChewoutLockDays => (queenChewoutLockHours / 24).ceil();

  int get queenLockAcousticIntervalMin {
    final s = getStepByKey('anyasitas', 'introduced_chewout');
    final int? v = s?.acousticIntervalMin;
    return (v != null && v > 0) ? v : 15;
  }

  DateTime computeQueenCageDueDate(DateTime start) {
    final s = getStepByKey('anyasitas', 'introduced_cage');
    if (s != null && s.delayHours > 0) return s.computeDueDate(start);
    return DateTime(start.year, start.month, start.day + 3, 10, 0);
  }

  DateTime computeQueenLockEnd(DateTime start) =>
      start.add(Duration(hours: queenChewoutLockHours));

  bool _isAnyasitasStepTitle(String title) {
    for (final s in getStepsForWorkflow('anyasitas')) {
      if (s.title.isNotEmpty && title.startsWith(s.title)) return true;
    }
    return false;
  }

  HiveWorkflowState? getHiveWorkflowState(String hiveId, String workflowCode) {
    for (final w in hiveWorkflows) {
      if (w.monitorMac == hiveId && w.workflowCode == workflowCode) return w;
    }
    return null;
  }

  void setHiveWorkflowStep(
    String hiveId,
    String workflowCode,
    String stepKey, {
    bool isCompleted = false,
    DateTime? dueAt,
  }) {
    final WorkflowStepDef? step = getStepByKey(workflowCode, stepKey);
    final DateTime now = DateTime.now();
    HiveWorkflowState? state = getHiveWorkflowState(hiveId, workflowCode);
    if (state == null) {
      state = HiveWorkflowState(
        monitorMac: hiveId,
        workflowCode: workflowCode,
        currentStepOrder: step?.stepOrder ?? 1,
        stepKey: stepKey,
        startedAt: now,
        stepStartedAt: now,
      );
      hiveWorkflows.add(state);
    }
    state.currentStepOrder = step?.stepOrder ?? state.currentStepOrder;
    state.stepKey = stepKey;
    state.stepStartedAt = now;
    state.dueAt = dueAt ?? step?.computeDueDate(now);
    state.isCompleted = isCompleted;

    final Map<String, dynamic> payload = state.toJson(includeId: false);
    _deleteFromSupabase(
      'hive_workflows',
      'monitor_mac=eq.${Uri.encodeQueryComponent(hiveId)}&workflow_code=eq.${Uri.encodeQueryComponent(workflowCode)}',
    );
    _postToSupabase('hive_workflows', payload).then((inserted) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null) state!.dbId = newId;
    });
    saveHivesBoxesLocally(immediate: true);
  }

  void clearHiveWorkflow(String hiveId, String workflowCode) {
    hiveWorkflows.removeWhere(
      (w) => w.monitorMac == hiveId && w.workflowCode == workflowCode,
    );
    _deleteFromSupabase(
      'hive_workflows',
      'monitor_mac=eq.${Uri.encodeQueryComponent(hiveId)}&workflow_code=eq.${Uri.encodeQueryComponent(workflowCode)}',
    );
    saveHivesBoxesLocally(immediate: true);
  }

  void saveWorkflowTemplate(WorkflowTemplate template, {bool isNew = false}) {
    final list = workflowTemplates;
    final idx = list.indexWhere((t) => t.code == template.code);
    if (idx >= 0) {
      list[idx] = template;
    } else {
      list.add(template);
      isNew = true;
    }
    if (isNew) {
      _postToSupabase('workflow_templates', {
        ...template.toJson(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } else {
      _patchToSupabase(
        'workflow_templates',
        'code=eq.${Uri.encodeQueryComponent(template.code)}',
        {
        ...template.toJson(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  void deleteWorkflowTemplate(String code) {
    workflowTemplates.removeWhere((t) => t.code == code);
    workflowSteps.removeWhere((s) => s.workflowCode == code);
    _deleteFromSupabase(
      'workflow_steps',
      'workflow_code=eq.${Uri.encodeQueryComponent(code)}',
    );
    _deleteFromSupabase(
      'workflow_templates',
      'code=eq.${Uri.encodeQueryComponent(code)}',
    );
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  void updateWorkflowStep(WorkflowStepDef step) {
    final payload = step.toJson(includeId: false)
      ..['updated_at'] = DateTime.now().toUtc().toIso8601String();
    if (step.dbId != null) {
      _patchToSupabase('workflow_steps', 'id=eq.${step.dbId}', payload);
    } else {
      _patchToSupabase(
        'workflow_steps',
        'workflow_code=eq.${Uri.encodeQueryComponent(step.workflowCode)}&step_order=eq.${step.stepOrder}',
        payload,
      );
    }
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  void addWorkflowStep(WorkflowStepDef step) {
    final existing = getStepsForWorkflow(step.workflowCode);
    if (existing.any((s) => s.stepOrder == step.stepOrder)) {
      step.stepOrder = existing.isEmpty
          ? 1
          : existing.map((s) => s.stepOrder).reduce((a, b) => a > b ? a : b) +
                1;
    }
    workflowSteps.add(step);
    _postToSupabase('workflow_steps', step.toJson(includeId: false)).then((
      inserted,
    ) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null) {
        step.dbId = newId;
        saveHivesBoxesLocally();
      }
    });
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  void deleteWorkflowStep(WorkflowStepDef step) {
    workflowSteps.remove(step);
    if (step.dbId != null) {
      _deleteFromSupabase('workflow_steps', 'id=eq.${step.dbId}');
    } else {
      _deleteFromSupabase(
        'workflow_steps',
        'workflow_code=eq.${Uri.encodeQueryComponent(step.workflowCode)}&step_order=eq.${step.stepOrder}',
      );
    }
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  void resetWorkflowsToDefaultsLocally() {
    _workflowTemplates = DefaultBeeWorkflows.createDefaultTemplates();
    _workflowSteps = DefaultBeeWorkflows.createDefaultSteps();
    saveHivesBoxesLocally();
    _notifyListeners();
  }

  Map<String, dynamic> _workflowCacheJson() => {
    'templates': workflowTemplates.map((t) => t.toJson()).toList(),
    'steps': workflowSteps.map((s) => s.toJson()).toList(),
    'hive_workflows': hiveWorkflows.map((w) => w.toJson()).toList(),
  };

  void _loadWorkflowCacheJson(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final tpl = decoded['templates'];
      if (tpl is List && tpl.isNotEmpty) {
        final loaded = tpl
            .whereType<Map>()
            .map((m) => WorkflowTemplate.fromJson(Map<String, dynamic>.from(m)))
            .where((t) => t.code.isNotEmpty)
            .toList();
        for (final def in DefaultBeeWorkflows.createDefaultTemplates()) {
          if (!loaded.any((t) => t.code == def.code)) loaded.add(def);
        }
        _workflowTemplates = loaded;
      }
      final st = decoded['steps'];
      if (st is List && st.isNotEmpty) {
        final loaded = st
            .whereType<Map>()
            .map((m) => WorkflowStepDef.fromJson(Map<String, dynamic>.from(m)))
            .where((s) => s.workflowCode.isNotEmpty)
            .toList();
        final codes = loaded.map((s) => s.workflowCode).toSet();
        for (final def in DefaultBeeWorkflows.createDefaultSteps()) {
          if (!codes.contains(def.workflowCode)) loaded.add(def);
        }
        _workflowSteps = loaded;
      }
      final hw = decoded['hive_workflows'];
      if (hw is List) {
        _hiveWorkflows = hw
            .whereType<Map>()
            .map(
              (m) => HiveWorkflowState.fromJson(Map<String, dynamic>.from(m)),
            )
            .toList();
      }
    } catch (e) {
      debugPrint('Folyamat-cache betöltési hiba: $e');
    }
  }

  Future<void> _syncWorkflowsFromSupabase() async {
    Future<http.Response?> getQuiet(String path) => _httpClient
        .get(Uri.parse('$_supabaseUrl/rest/v1/$path'), headers: _headers)
        .timeout(const Duration(seconds: 5))
        .then<http.Response?>((r) => r, onError: (_) => null);

    try {
      final results = await Future.wait<http.Response?>([
        getQuiet('workflow_templates?select=*&order=sort_order.asc'),
        getQuiet(
          'workflow_steps?select=*&order=workflow_code.asc,step_order.asc',
        ),
        getQuiet('hive_workflows?select=*'),
      ]);
      bool changed = false;

      final tplRes = results[0];
      if (tplRes != null && tplRes.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(tplRes.body);
        if (rows.isNotEmpty) {
          final list = workflowTemplates;
          for (final r in rows.whereType<Map>()) {
            final t = WorkflowTemplate.fromJson(Map<String, dynamic>.from(r));
            if (t.code.isEmpty) continue;
            final idx = list.indexWhere((e) => e.code == t.code);
            if (idx >= 0) {
              list[idx] = t;
            } else {
              list.add(t);
            }
          }
          changed = true;
        }
      }

      final stRes = results[1];
      if (stRes != null && stRes.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(stRes.body);
        if (rows.isNotEmpty) {
          final dbSteps = rows
              .whereType<Map>()
              .map(
                (r) => WorkflowStepDef.fromJson(Map<String, dynamic>.from(r)),
              )
              .where((s) => s.workflowCode.isNotEmpty)
              .toList();
          final dbCodes = dbSteps.map((s) => s.workflowCode).toSet();
          final merged = workflowSteps
              .where((s) => !dbCodes.contains(s.workflowCode))
              .toList()
            ..addAll(dbSteps);
          _workflowSteps = merged;
          changed = true;
        }
      }

      final hwRes = results[2];
      if (hwRes != null && hwRes.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(hwRes.body);
        final List<HiveWorkflowState> remoteList = rows
            .whereType<Map>()
            .map(
              (r) => HiveWorkflowState.fromJson(Map<String, dynamic>.from(r)),
            )
            .toList();
        for (final localWf in hiveWorkflows) {
          final bool inRemote = remoteList.any(
            (rw) =>
                rw.monitorMac == localWf.monitorMac &&
                rw.workflowCode == localWf.workflowCode,
          );
          final bool pendingInQueue = _offlineQueue.any(
            (q) =>
                q['table'] == 'hive_workflows' &&
                q['method'] == 'POST' &&
                q['data'] is Map &&
                q['data']['monitor_mac'] == localWf.monitorMac &&
                q['data']['workflow_code'] == localWf.workflowCode,
          );
          if (!inRemote && pendingInQueue) {
            remoteList.add(localWf);
          }
        }
        _hiveWorkflows = remoteList;
        changed = true;
      }

      if (changed) saveHivesBoxesLocally();
    } catch (e) {
      debugPrint('Folyamat-definíciók szinkron hiba (nem kritikus): $e');
    }
  }

  void schedulePlanForHive(String hiveId, String planType, DateTime startDate) {
    List<ScheduledTask> newTasks = [];
    final String wfCode = HiveRepository.normalizeWorkflowCode(planType);
    final WorkflowTemplate? wfTemplate = getWorkflowTemplate(wfCode);
    final List<WorkflowStepDef> wfSteps = getStepsForWorkflow(wfCode);
    if (wfTemplate != null &&
        wfSteps.isNotEmpty &&
        wfTemplate.mode != 'timer_rule') {
      newTasks = DefaultBeeWorkflows.generateScheduledTasks(
        hiveId: hiveId,
        template: wfTemplate,
        steps: wfSteps,
        startDate: startDate,
      );
    } else if (planType == 'petes_mesterterv') {
      newTasks = TreatmentAdviser.generatePetesMasterPlan(hiveId, startDate);
    } else if (planType == 'alcas_mesterterv') {
      newTasks = TreatmentAdviser.generateAlcasMasterPlan(hiveId, startDate);
    } else if (planType == 'anyanevelesi_mesterterv') {
      newTasks = TreatmentAdviser.generatePetesMasterPlan(hiveId, startDate);
    } else if (planType == 'grumpy_cat') {
      newTasks = TreatmentAdviser.generateGrumpyCatProtocol(hiveId, startDate);
    } else if (planType == 'oxalsav_egyszeri') {
      newTasks = TreatmentAdviser.generateOxalicPlan(
        hiveId,
        startDate,
        isSeries: false,
      );
    } else if (planType == 'oxalsav_sorozat') {
      newTasks = TreatmentAdviser.generateOxalicPlan(
        hiveId,
        startDate,
        isSeries: true,
      );
    } else if (planType == 'hereskeret') {
      newTasks = TreatmentAdviser.generateDroneFramePlan(hiveId, startDate);
    } else if (planType == 'tarto_hordozo') {
      newTasks = [
        ScheduledTask(
          id: 'STRIP_${hiveId}_${startDate.millisecondsSinceEpoch}_0',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Tartós hordozós atkairtó csík behelyezése',
          description:
              'Tartós hordozós atkairtó csíkok behelyezése a fészekbe.',
          scheduledDate: startDate,
          isCompleted: true,
        ),
        ScheduledTask(
          id: 'STRIP_${hiveId}_${startDate.millisecondsSinceEpoch}_42',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Tartós hordozós csíkok eltávolítása (6 hét)',
          description:
              'A 6 hetes kezelési ciklus lejárt: a hordozócsíkokat el kell távolítani a rezisztencia megelőzésére!',
          scheduledDate: startDate.add(const Duration(days: 42)),
        ),
      ];
    } else if (planType == 'hangyasav') {
      newTasks = [
        ScheduledTask(
          id: 'FORMIC_${hiveId}_${startDate.millisecondsSinceEpoch}_0',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Hangyasavas kezelés (párologtatás)',
          description:
              'Hangyasavas atkairtó kezelés elindítva az időjárási ablak figyelembevételével.',
          scheduledDate: startDate,
          isCompleted: true,
        ),
        ScheduledTask(
          id: 'FORMIC_${hiveId}_${startDate.millisecondsSinceEpoch}_7',
          hiveId: hiveId,
          category: 'atkairtas',
          title: 'Hangyasavas kezelés kontroll & atkahullás ellenőrzése',
          description:
              'Párolgás ütemének, méhanya meglétének és a lehullott atkák számának ellenőrzése.',
          scheduledDate: startDate.add(const Duration(days: 7)),
        ),
      ];
    } else if (planType == 'felerosites_mesterterv') {
      newTasks = [
        ScheduledTask(
          id: 'STRENGTHEN_PLAN_${hiveId}_${startDate.millisecondsSinceEpoch}',
          hiveId: hiveId,
          category: 'felerosites',
          title: 'Selejt család hasznosítása (felerősítés / egyesítés)',
          description:
              'Fedett fias keretek vagy dajkaméhek átcsoportosítása gyengébb családok felerősítéséhez.',
          scheduledDate: startDate.add(const Duration(days: 1)),
        ),
      ];
    }

    final int hiveIdx = _hives.indexWhere((h) => h.id == hiveId);
    if (hiveIdx != -1 && !_hives[hiveIdx].isQuarantined) {
      _hives[hiveIdx].protocol = planType;
      updateHive(_hives[hiveIdx]);
    }

    _scheduledTasks.addAll(newTasks);

    for (var t in newTasks) {
      _postToSupabase('treatments', {
        'monitor_mac': hiveId,
        'category': t.category,
        'treatment_type': t.title,
        'scheduled_date': t.scheduledDate.toIso8601String().split('T').first,
        'is_completed': t.isCompleted,
        'notes': t.description,
      }).then((inserted) {
        final int? newId = (inserted?['id'] as num?)?.toInt();
        if (newId != null && t.dbId == null) {
          t.dbId = newId;
          saveHivesBoxesLocally();
        }
      });
    }

    logHistoryEvent(
      hiveId,
      'kezelési_terv',
      'Kezelés / munkaterv rögzítve: $planType (${newTasks.length} lépés).',
    );
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  void completeTask(String taskId) {
    for (var t in _scheduledTasks) {
      if (t.id == taskId) {
        t.isCompleted = true;
        if (t.dbId != null) {
          _patchToSupabase('treatments', 'id=eq.${t.dbId}', {
            'is_completed': true,
            'notes': 'Elvégezve: ${t.description}',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          });
        } else {
          _postToSupabase('treatments', {
            'monitor_mac': t.hiveId,
            'category': t.category,
            'treatment_type': t.title,
            'scheduled_date': DateTime.now().toIso8601String().split('T').first,
            'is_completed': true,
            'notes': 'Elvégezve: ${t.description}',
          });
        }
        logHistoryEvent(
          t.hiveId,
          'feladat_kesz',
          'Ütemezett feladat elvégezve: ${t.title}',
        );
        break;
      }
    }
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  void addScheduledTask(ScheduledTask task) {
    _scheduledTasks.add(task);
    _postToSupabase('treatments', {
      'monitor_mac': task.hiveId,
      'category': task.category,
      'treatment_type': task.title,
      'scheduled_date': task.scheduledDate.toIso8601String().split('T').first,
      'is_completed': task.isCompleted,
      'notes': task.description,
    }).then((inserted) {
      final int? newId = (inserted?['id'] as num?)?.toInt();
      if (newId != null && task.dbId == null) {
        task.dbId = newId;
        saveHivesBoxesLocally();
      }
    });
    logHistoryEvent(
      task.hiveId,
      'feladat_utemezes',
      'Új feladat ütemezve (${task.scheduledDate.toIso8601String().split("T").first}): ${task.title}',
    );
    saveHivesBoxesLocally(immediate: true);
    _notifyListeners();
  }

  void scheduleQueenAcceptanceInspection(
    HiveData hive,
    DateTime scheduledDate,
  ) {
    scheduleQueenReplacementTasks(
      hive,
      isCageMode: false,
      custom14DayDate: scheduledDate,
    );
  }

  void clearOpenQueenReplacementTasks(
    String hiveId, {
    bool onlyCageTasks = false,
  }) {
    final String nowUtcIso = DateTime.now().toUtc().toIso8601String();
    final List<ScheduledTask> toClose = _scheduledTasks.where((t) {
      if (t.hiveId != hiveId) return false;
      if (onlyCageTasks) {
        return t.id.contains('QUEEN_CAGE') ||
            t.title.contains('Anyakalitka') ||
            t.title.contains('kirágósra állítása');
      }
      return t.id.contains('QUEEN') ||
          t.title.contains('Anyakalitka') ||
          t.title.contains('Anya elfogadás') ||
          t.title.contains('Anyásítás vizsgálata') ||
          _isAnyasitasStepTitle(t.title);
    }).toList();

    for (final oldTask in toClose) {
      oldTask.isCompleted = true;
      if (oldTask.dbId != null) {
        _patchToSupabase('treatments', 'id=eq.${oldTask.dbId}', {
          'is_completed': true,
          'updated_at': nowUtcIso,
        });
      }
    }

    _patchToSupabase(
      'treatments',
      onlyCageTasks
          ? 'monitor_mac=eq.${Uri.encodeQueryComponent(hiveId)}&is_completed=eq.false&treatment_type=ilike.*Anyakalitka*'
          : 'monitor_mac=eq.${Uri.encodeQueryComponent(hiveId)}&is_completed=eq.false&treatment_type=ilike.*Any*',
      {'is_completed': true, 'updated_at': nowUtcIso},
    );

    _scheduledTasks.removeWhere((t) => toClose.contains(t));
  }

  void scheduleQueenReplacementTasks(
    HiveData targetHive, {
    required bool isCageMode,
    DateTime? custom14DayDate,
  }) {
    final HiveData hive = _canonicalHive(targetHive);
    if (!identical(hive, targetHive)) {
      _copyHiveMutableState(targetHive, hive);
    }
    final now = DateTime.now();
    final inspection3Day = computeQueenCageDueDate(now);
    final int cageDays = queenCageDurationDays;
    final int lockDays = queenChewoutLockDays;

    clearOpenQueenReplacementTasks(hive.id);

    if (isCageMode) {
      final cageTask = ScheduledTask(
        id: 'TASK_${hive.id}_QUEEN_CAGE_${now.millisecondsSinceEpoch}',
        hiveId: hive.id,
        category: 'inspection',
        title: 'Anyakalitka kirágósra állítása ($cageDays nap)',
        description:
            'A $cageDays napos beszoktatási idő letelt a(z) ${hive.name} kaptárban. Nyisd meg a cukorlepényes kirágónyílást a kalitkán, hogy a méhek ki tudják rágni az anyát!',
        scheduledDate: inspection3Day,
        isCompleted: false,
      );
      addScheduledTask(cageTask);
      setHiveWorkflowStep(
        hive.id,
        'anyasitas',
        'introduced_cage',
        dueAt: inspection3Day,
      );
    } else {
      final lockEnd =
          custom14DayDate ?? (hive.lockedUntil ?? computeQueenLockEnd(now));
      final inspection14Day = DateTime(
        lockEnd.year,
        lockEnd.month,
        lockEnd.day,
        10,
        0,
      );
      final inspectionTask = ScheduledTask(
        id: 'TASK_${hive.id}_QUEEN_INSP_${now.millisecondsSinceEpoch}',
        hiveId: hive.id,
        category: 'inspection',
        title: 'Anyásítás vizsgálata: Petézés & Fiasítás ($lockDays nap)',
        description:
            'Lejárt a $lockDays napos nyugalmi időszak ("ne nyúlj hozzá") a(z) ${hive.name} kaptárban. Vizsgáld meg az új anya elfogadását, a petézést és a fiasításképet!',
        scheduledDate: inspection14Day,
        isCompleted: false,
      );
      addScheduledTask(inspectionTask);
      setHiveWorkflowStep(
        hive.id,
        'anyasitas',
        'introduced_chewout',
        dueAt: inspection14Day,
      );
    }
  }

  void addLocalFrameAnalysis(FrameAnalysisRecord record) {
    _pendingFrameAnalyses.add(record);
    logHistoryEvent(
      record.hiveId,
      'keret_ai_elemzes',
      'Fészekkeret vizsgálat: Népesség: ${record.populationEstimate}, Fedett fiasítás: ${record.cappedBroodPct}%, Nyílt: ${record.openBroodPct}%${record.queenCellsDetected ? " (Anyabölcső észlelve!)" : ""} – ${record.broodHealthNote}',
      metadata: {
        'population': record.populationEstimate,
        'capped_brood_pct': record.cappedBroodPct,
        'open_brood_pct': record.openBroodPct,
        'queen_cells': record.queenCellsDetected,
        'health_note': record.broodHealthNote,
      },
    );
    _notifyListeners();
  }

  void addVarroaAnalysis({
    required HiveData hive,
    required VarroaAnalysisRecord record,
    required bool pullOutBoard,
  }) {
    final DateTime nowUtc = DateTime.now().toUtc();
    hive.dailyVarroaDrop = record.dailyDrop;
    hive.updatedAt = nowUtc;

    if (pullOutBoard) {
      for (var box in hive.boxes) {
        if (box.type == 'bottom') {
          box.isActive = false;
          box.statusUpdatedAt = null;
          box.updatedAt = nowUtc;
          final Map<String, dynamic> patchData = {
            'is_active': false,
            'status_updated_at': null,
            'updated_at': nowUtc.toIso8601String(),
          };
          if (box.dbId != null) {
            _patchToSupabase('bodies', 'id=eq.${box.dbId}', patchData);
          } else {
            _patchToSupabase(
              'bodies',
              'monitor_mac=eq.${Uri.encodeQueryComponent(hive.id)}&body_function=eq.bottom',
              patchData,
            );
          }
        }
      }
    }

    evaluateColonyRelapses(onlyHive: hive, notify: false);
    _patchToSupabase(
      'monitors',
      'mac_address=eq.${Uri.encodeQueryComponent(hive.id)}',
      _buildMonitorPayload(hive),
    );

    if (record.localImagePath.isNotEmpty) {
      _pendingVarroaAnalyses.add(record);
    }

    logHistoryEvent(
      hive.id,
      'atkaszamlalas',
      'Észlelt atka: ${record.miteCount} db / ${record.daysInserted} nap (${record.dailyDrop.toStringAsFixed(1)} db/nap)',
      metadata: {
        'mite_count': record.miteCount,
        'days_inserted': record.daysInserted,
        'daily_drop': record.dailyDrop,
        'board_removed': pullOutBoard,
      },
    );

    saveHivesBoxesLocally();
    _notifyListeners();
  }

  Future<int> syncPendingFramesAndCleanup() async {
    int processedCount = 0;

    // Biztonsági őr: valódi felhős feltöltés nélkül nem töröljük a helyi fotókat,
    // csak azokat takarítjuk el, amelyek már korábban igazoltan szinkronizálva lettek.
    final syncedFrames = _pendingFrameAnalyses
        .where((r) => r.isSyncedWithCloud)
        .toList();
    for (var record in syncedFrames) {
      try {
        if (record.localImagePath.isNotEmpty &&
            !record.localImagePath.startsWith('camera://')) {
          final file = File(record.localImagePath);
          if (await file.exists()) {
            await file.delete();
          }
        }
        processedCount++;
      } catch (e) {
        debugPrint('Hiba a keret fotó törlésekor: $e');
      }
    }
    _pendingFrameAnalyses.removeWhere((r) => r.isSyncedWithCloud);

    final syncedVarroa = _pendingVarroaAnalyses
        .where((r) => r.isSyncedWithCloud)
        .toList();
    for (var record in syncedVarroa) {
      try {
        for (final rawPath in record.localImagePath.split(';')) {
          final cleanPath = rawPath.trim();
          if (cleanPath.isEmpty ||
              cleanPath.startsWith('camera://') ||
              cleanPath == 'live_ar_detection' ||
              cleanPath == 'manual_entry') {
            continue;
          }
          final file = File(cleanPath);
          if (await file.exists()) {
            await file.delete();
          }
        }
        processedCount++;
      } catch (e) {
        debugPrint('Hiba az aljdeszka fotó törlésekor: $e');
      }
    }
    _pendingVarroaAnalyses.removeWhere((r) => r.isSyncedWithCloud);

    final remainingPending =
        _pendingFrameAnalyses.length + _pendingVarroaAnalyses.length;
    if (remainingPending > 0) {
      debugPrint(
        'syncPendingFramesAndCleanup: $remainingPending db fotó helyben megtartva (még nincs felhős feltöltés).',
      );
    }

    _notifyListeners();
    return processedCount;
  }

}
