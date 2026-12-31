// Unified colony diagnostics, task queue, and primary action-button builder for HiveDetailSheet.
// Aggregates sensor anomalies, overdue/scheduled tasks, bee escapement, cleaning supers,
// Varroa board checks, feeder alerts, and glove-friendly action buttons.

part of 'hive_detail_sheet.dart';

/// Diagnostics, scheduled task queue, and inspection/treatment action buttons.
extension _HiveDetailTasksExt on _HiveDetailSheetState {
  /// Builds the unified status & task summary card combining:
  /// 1. Collapsible next-task & upcoming-task list with urgency styling.
  /// 2. Colony health status header and inline diagnostic issue rows.
  /// 3. Collapsible inspection, treatment, classification, and disease buttons.
  Widget _buildUnifiedStatusAndTaskCard(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    final now = DateTime.now();

    // Collect all active diagnostic warnings across diseases, manual statuses,
    // overdue tasks, structural checks, and live sensor thresholds.
    final List<Map<String, dynamic>> diagnosticIssues = [];

    if (hive.isQuarantined) {
      diagnosticIssues.add({
        'icon': Icons.warning_rounded,
        'title':
            '⚠️ TELJES TORONY HATÓSÁGI ZÁRLAT (Nyúlós költésrothadás)! Szigorúan tilos bármilyen elemet vagy mézet áthelyezni máshová!',
        'isManualStatus': false,
      });
    } else if (hive.isRelapsedAfterStrengthening) {
      diagnosticIssues.add({
        'icon': Icons.priority_high_rounded,
        'title':
            '❗ Felerősítés után ismét legyengült a többi családhoz képest${hive.relapseReason != null ? " (${hive.relapseReason})" : ""}: tartós probléma (pl. anyacsere / betegség) vizsgálata szükséges!',
        'isManualStatus': false,
      });
    }

    for (final dId in hive.reportedDiseases) {
      if (dId == 'nyulos') continue;
      final dName = kHiveDiseaseLabels[dId] ?? dId;
      diagnosticIssues.add({
        'icon': Icons.coronavirus_outlined,
        'title': 'Lejelentett betegség: $dName',
        'isManualStatus': false,
      });
    }

    if (hive.status == 'yellow') {
      diagnosticIssues.add({
        'icon': Icons.palette_outlined,
        'title': 'Kézi státusz besorolás: Sárga (Gyenge / Megfigyelendő)',
        'isManualStatus': true,
      });
    } else if (hive.status == 'orange') {
      diagnosticIssues.add({
        'icon': Icons.palette_outlined,
        'title': 'Kézi státusz besorolás: Narancs (Kezelés alatt / Tartalék)',
        'isManualStatus': true,
      });
    } else if (hive.status == 'purple') {
      diagnosticIssues.add({
        'icon': Icons.palette_outlined,
        'title': 'Kézi státusz besorolás: Lila (Rajzás / Kísérleti)',
        'isManualStatus': true,
      });
    } else if (hive.status == 'red' || hive.status == 'flashing_red') {
      diagnosticIssues.add({
        'icon': Icons.warning_amber_rounded,
        'title': 'Kézi státusz besorolás: Piros (Kritikus vészhelyzet)',
        'isManualStatus': true,
      });
    }

    final overdueTasks = repository.scheduledTasks.where((t) {
      if (t.hiveId != hive.id || t.isCompleted) return false;
      if (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')) {
        return false;
      }
      return t.scheduledDate.isBefore(now);
    }).toList();

    for (var t in overdueTasks) {
      diagnosticIssues.add({
        'icon': Icons.assignment_late,
        'title':
            'Késésben lévő feladat: ${t.title} (${t.scheduledDate.month}.${t.scheduledDate.day})',
        'isManualStatus': false,
      });
    }

    final bool hasBrood = hive.boxes.any(
      (b) =>
          b.type == 'brood_box' ||
          b.type == 'nest' ||
          b.name.toLowerCase().contains('fészek'),
    );
    if (!hasBrood) {
      diagnosticIssues.add({
        'icon': Icons.error_outline,
        'title': 'Hiányos torony: Nincs fészekfiók hozzárendelve a kaptárhoz!',
        'isManualStatus': false,
      });
    }

    if (hive.tempStatus != 'green') {
      diagnosticIssues.add({
        'icon': Icons.thermostat,
        'title':
            'Fészekhőmérséklet eltérés: ${hive.temp.toStringAsFixed(1)} °C (Optimális: 34.0 - 36.0 °C)',
        'isManualStatus': false,
      });
    }

    if (hive.weightStatus != 'green') {
      diagnosticIssues.add({
        'icon': Icons.scale,
        'title':
            'Kaptársúly / Élelemtartalék figyelmeztetés: ${hive.weight.toStringAsFixed(1)} kg (Optimális: >= 30.0 kg)',
        'isManualStatus': false,
      });
    }

    if (hive.micStatus != 'green') {
      diagnosticIssues.add({
        'icon': Icons.mic,
        'title':
            'Méhzúgás frekvencia eltérés: ${hive.zcr.toStringAsFixed(0)} Hz (Nyugodt család: 3000 - 4200 Hz)',
        'isManualStatus': false,
      });
    }

    if (hive.batteryStatus != 'green') {
      diagnosticIssues.add({
        'icon': Icons.battery_alert,
        'title':
            'Alacsony akkumulátor feszültség: ${hive.batteryVoltage.toStringAsFixed(2)} V',
        'isManualStatus': false,
      });
    }

    if (hive.signalStatus != 'green') {
      diagnosticIssues.add({
        'icon': Icons.wifi_off,
        'title': 'Kaptármonitor kapcsolat: ${hive.serverConnection}',
        'isManualStatus': false,
      });
    }

    // Prioritize acoustic anomalies detected during the 15-min locked-hive monitoring.
    if (hive.isLocked && hive.acousticColonyStatus != 'green') {
      diagnosticIssues.add({
        'icon': Icons.hearing_disabled,
        'title':
            '🚨 Akusztikai anomália: Nyugtalan méhzúgás a kirágós anyánál (${hive.zcr.toStringAsFixed(0)} Hz)!',
        'isManualStatus': false,
      });
    }

    if (hive.dailyVarroaDrop >= 2.0) {
      diagnosticIssues.add({
        'icon': Icons.bug_report,
        'title':
            'Magas napi atkahullás: ${hive.dailyVarroaDrop.toStringAsFixed(1)} db/nap (Küszöbérték: < 2 db/nap)',
        'isManualStatus': false,
      });
    }

    if (hive.boxes.any((b) => b.isVarroaCheckDue)) {
      diagnosticIssues.add({
        'icon': Icons.event_busy,
        'title':
            'Atkavizsgáló aljdeszka bent van > 3 napja (leolvasás esedékes)',
        'isManualStatus': false,
      });
    }

    if (hive.boxes.any((b) => b.type == 'pollen_trap' && b.isActive)) {
      diagnosticIssues.add({
        'icon': Icons.filter_vintage,
        'title':
            'Aktív pollengyűjtő rács bekapcsolva (korlátozza a virágpor behordást)',
        'isManualStatus': false,
      });
    }

    if (hive.swarmIndex >= 70.0) {
      diagnosticIssues.add({
        'icon': Icons.warning_rounded,
        'title':
            'Magas rajzási hajlam index: ${hive.swarmIndex.toStringAsFixed(0)}%',
        'isManualStatus': false,
      });
    }

    if (hive.isQueenReplacementActive) {
      diagnosticIssues.add({
        'icon': Icons.emergency,
        'title':
            '🚨 Sürgős Anyacsere folyamatban: ${hive.queenReplacementState == 'needs_replacement' ? 'Anya eltávolításra vár' : 'Anya eltávolítva (Anyátlan család)'}',
        'isManualStatus': false,
      });
    } else if (hive.queen?.needsReplacement == true) {
      diagnosticIssues.add({
        'icon': Icons.star_border,
        'title': 'Anyacsere javasolt (méhanya kora vagy minősége miatt)',
        'isManualStatus': false,
      });
    }

    if (hive.protocol != null && hive.protocol!.isNotEmpty) {
      diagnosticIssues.add({
        'icon': Icons.healing,
        'title': 'Aktív protokoll: ${hive.protocol}',
        'isManualStatus': false,
      });
    }

    // Derive overall status card color, icon, title, and contextual help copy.
    final bool isAllGreen =
        diagnosticIssues.isEmpty && hive.worstStatus == 'green';
    final bool isQuietLock = hive.isLocked;
    final bool isCageMode = hive.queenReplacementState == 'introduced_cage';

    Color statusColor;
    IconData statusIcon;
    String statusTitle;
    String helpMsg;

    if (isCageMode) {
      statusColor = Colors.tealAccent;
      statusIcon = Icons.lock_clock;
      statusTitle =
          'Család állapota: Anyásítás folyamatban (Szoktatás • Zárt zárka)';
      helpMsg =
          'Új anya (${hive.queen?.id ?? ""}) zárt kalitkában beadva (${repository.queenCageDurationDays} napos beszoktatási időszak).\n\nA család ismerkedik az anya feromonjával. ${repository.queenCageDurationDays} nap múlva esedékes az anyakalitka kirágósra állítása!';
    } else if (isAllGreen) {
      statusColor = isQuietLock ? Colors.tealAccent : Colors.greenAccent;
      statusIcon = isQuietLock ? Icons.lock : Icons.check_circle_rounded;
      statusTitle = isQuietLock
          ? 'Család állapota: Védett nyugalmi időszak (Zöld • 🔒 Lakat • 🎧 15p Hallgatózás)'
          : 'Család állapota: Egészséges & Optimális (Zöld)';
      helpMsg = isQuietLock
          ? 'Új anya kirágósra adva (${hive.lockedDaysRemaining} nap nyugalmi idő van hátra).\n\nA kaptárt tilos bolygatni! A monitor sűrített akusztikai felügyelettel 15 percenként hallgatózik (${hive.zcr.toStringAsFixed(0)} Hz: békés méhzúgás), és anomália esetén azonnal riaszt!'
          : 'Minden mért szenzor, kaptárelem és betervezett teendő optimális rendben van.\n\nAkusztikai monitor: Nyugodt méhzúgás (${hive.zcr.toStringAsFixed(0)} Hz).';
    } else {
      final effStatus = hive.worstStatus;
      String? customHelpMsg;
      // Prioritize acoustic anomalies detected during the 15-min locked-hive monitoring.
    if (hive.isLocked && hive.acousticColonyStatus != 'green') {
        statusColor = Colors.redAccent;
        statusIcon = Icons.warning_rounded;
        statusTitle =
            'Család állapota: Anyásítási Akusztikai Vészjelzés! (${hive.zcr.toStringAsFixed(0)} Hz)';
        customHelpMsg =
            'FIGYELEM! A 15 percenként hallgatózó akusztikai monitor rendellenes, heves méhzúgást észlelt (${hive.zcr.toStringAsFixed(0)} Hz)!\n\nA család nem fogadta el az új anyát vagy heves pánikban van. Sürgős ellenőrzés szükséges!';
      } else if (hive.isQuarantined) {
        statusColor = Colors.redAccent;
        statusIcon = Icons.local_fire_department;
        statusTitle =
            'Család állapota: 🔥 HANS-PROTOKOLL AKTÍV (Teljes torony zárlat)';
        customHelpMsg =
            'A kaptáron a Nyúlós költésrothadás miatt HANS-PROTOKOLL és szigorú hatósági zárlat van érvényben!\n\n'
            'A TELJES TORONY (minden fészek- és méztéri fiók, lépépítő, aljdeszka, etető, tető, keret és mézkészlet) zárlat és megsemmisítés alá esik.\n\n'
            'Szigorúan TILOS bármilyen elemet, keretet vagy mézet áthelyezni másik kaptárba vagy a feldolgozóba!';
      } else if (effStatus == 'red' || effStatus == 'flashing_red') {
        statusColor = Colors.redAccent;
        statusIcon = Icons.warning_rounded;
        statusTitle = 'Család állapota: Kritikus vészjelzés (Piros)';
      } else if (effStatus == 'orange') {
        statusColor = Colors.orangeAccent;
        statusIcon = Icons.notifications_active;
        statusTitle = 'Család állapota: Kezelés / Korlátozás aktív (Narancs)';
      } else if (effStatus == 'purple') {
        statusColor = Colors.purpleAccent;
        statusIcon = Icons.warning_amber_rounded;
        statusTitle = 'Család állapota: Rajzáskészültség / Kísérleti (Lila)';
      } else {
        statusColor = Colors.amber;
        statusIcon = Icons.info_outline;
        statusTitle = 'Család állapota: Figyelmet igénylő (Sárga)';
      }
      helpMsg = customHelpMsg ??
          'A kaptár jelenlegi állapota: $statusTitle.\n\nA státuszt a beépített fiókok, az aktív rácsok, a mért szenzoradatok vagy a kézi osztályozás határozza meg.';
    }

    final bool hasManualStatusIssue =
        diagnosticIssues.any((i) => i['isManualStatus'] == true);

    // Build a normalized list of actionable tasks from repository schedules
    // plus synthetic tasks derived from live hive hardware/workflow state.
    final List<Map<String, dynamic>> allTasks = [];

    for (var t in repository.scheduledTasks) {
      if (t.hiveId == hive.id && !t.isCompleted) {
        // Escapement tasks are synthesized directly from the live board element below.
        if (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')) {
          continue;
        }
        allTasks.add({
          'id': t.id,
          'title': t.title,
          'description': t.description,
          'date': t.scheduledDate,
          'type': 'scheduled',
          'task': t,
        });
      }
    }

    // Ensure the 3-day closed-cage to chew-out switch task is surfaced while in cage mode.
    if (hive.queenReplacementState == 'introduced_cage') {
      final cageStart = hive.queenIntroducedAt ?? now;
      final dueDate = repository.computeQueenCageDueDate(cageStart);
      final int cageDays = repository.queenCageDurationDays;
      final bool alreadyInTasks = allTasks.any(
        (t) => (t['title'] as String).contains('kirágósra állítása'),
      );
      if (!alreadyInTasks) {
        allTasks.add({
          'id': 'QUEEN_CAGE_${hive.id}',
          'title': 'Anyakalitka kirágósra állítása ($cageDays nap)',
          'description':
              'A $cageDays napos beszoktatási idő letelt. Nyisd meg a cukorlepényes kirágónyílást a kalitkán, hogy a méhek ki tudják rágni az anyát!',
          'date': dueDate,
          'type': 'queen_cage_switch',
        });
      }
    }

    // Surface live escapement harvest task targeting sunrise + 1 hour the next morning.
    final int escapementIndex = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (escapementIndex != -1) {
      final escapementBox = hive.boxes[escapementIndex];
      final startTime = escapementBox.statusUpdatedAt ?? now;
      final dueDate = computeNextMorningEscapementDueDate(
        startTime,
        latitude: hive.location.latitude,
        longitude: hive.location.longitude,
      );
      final String dueHm = formatTimeHm(dueDate);
      allTasks.insert(0, {
        'id': 'ESCAPEMENT_${escapementBox.code}',
        'title': 'Leszöktetett fiókok elvétele',
        'description':
            'A méhszöktető másnap reggelre (napkelte + 1 óra: $dueHm) méhteleníti a felette lévő fiókokat. Ekkor el kell venni a leszöktetett fiókokat a kaptárról!',
        'date': dueDate,
        'type': 'escapement_harvest',
        'box': escapementBox,
      });
    }

    // Surface cleaning-super removal task when post-extraction supers are on the hive.
    final int cleaningIndex = hive.boxes.indexWhere(isCleaningSuperBox);
    if (cleaningIndex != -1) {
      final cleaningBox = hive.boxes[cleaningIndex];
      final startTime = cleaningBox.statusUpdatedAt ?? now;
      final dueDate = computeNextMorningEscapementDueDate(
        startTime,
        latitude: hive.location.latitude,
        longitude: hive.location.longitude,
      );
      final String dueHm = formatTimeHm(dueDate);
      allTasks.insert(0, {
        'id': 'CLEANING_${cleaningBox.code}',
        'title': 'Kinyalatott fiók leszedése',
        'description':
            'A pörgetés után kinyalatásra feltett fiók másnap reggelre (napkelte + 1 óra: $dueHm) kitakarítva leszedhető és száraz raktárba tehető.',
        'date': dueDate,
        'type': 'cleaning_super',
        'box': cleaningBox,
      });
    }

    // Add Varroa board check tasks for any inserted bottom board.
    for (var box in hive.boxes) {
      if (box.type == 'bottom' && box.isActive) {
        final start =
            box.statusUpdatedAt ?? now.subtract(const Duration(days: 1));
        final dueDate = start.add(
          Duration(hours: repository.varroaBoardDurationHours),
        );
        allTasks.add({
          'id': 'BOTTOM_${box.code}',
          'title': 'Aljdeszka Varroa ellenőrzés & tisztítás',
          'description':
              'Az atkavizsgáló tálca kihúzása, lehullott atkák számlálása és a tálca lefertőtlenítése.',
          'date': dueDate,
          'type': 'bottom_board',
          'box': box,
        });
      }
    }

    // Add feeder refill task when syrup drops to <= 20% while feeding is enabled.
    if (hive.hasFeeder &&
        hive.feederLevelPercent <= 20.0 &&
        hive.feedingMode != 'off') {
      allTasks.add({
        'id': 'FEEDER_${hive.id}',
        'title': 'Tetőetető szirup utántöltése',
        'description':
            'A szirupszint kritikusan alacsony (${hive.feederLevelPercent.toInt()}%), utántöltés szükséges.',
        'date': now,
        'type': 'feeder_refill',
      });
    }

    // Prioritize acoustic anomalies detected during the 15-min locked-hive monitoring.
    if (hive.isLocked && hive.acousticColonyStatus != 'green') {
      allTasks.insert(0, {
        'id': 'ACOUSTIC_ALERT_${hive.id}',
        'title': '🚨 Sürgős akusztikai felülvizsgálat (Anyásítási anomália)',
        'description':
            'A 15 perces sűrített hallgatózás során a monitor nyugtalan, anyátlan jellegű méhzúgást (${hive.zcr.toStringAsFixed(0)} Hz) regisztrált a lakat alatt!',
        'date': now,
        'type': 'acoustic_alert',
      });
    }

    // Add urgent inspection task for red/flashing-red hives unless suppressed by active treatment.
    final bool hasActiveMiteTreatment = hive.hasActiveMiteTreatment;
    final bool hasCriticalTempOrWeight =
        (hive.temp > 0 && (hive.temp < 32.0 || hive.temp > 38.0)) ||
        (hive.weight > 0 && hive.weight < 18.0);

    if (!hive.isQuarantined &&
        (hive.worstStatus == 'red' || hive.worstStatus == 'flashing_red') &&
        (!hasActiveMiteTreatment || hasCriticalTempOrWeight) &&
        !repository.isUrgentHiveCheckDismissed(hive)) {
      allTasks.add({
        'id': 'URGENT_${hive.id}',
        'title': 'Azonnali fészekvizsgálat & Családmentés',
        'description':
            'Kritikus fészekhőmérséklet vagy hirtelen súlycsökkenés miatt sürgős beavatkozás indokolt.',
        'date': now,
        'type': 'urgent_check',
      });
    }

    // Chronologically sort tasks so the earliest / most overdue item leads.
    allTasks.sort(
      (a, b) => (a['date'] as DateTime).compareTo(b['date'] as DateTime),
    );

    // Maps an urgency code string to its foreground accent color.
    Color taskUrgencyColor(String urgencyCode) {
      switch (urgencyCode) {
        case 'flashing_red':
        case 'red':
          return Colors.redAccent;
        case 'flashing_orange':
          return const Color(0xFFFF9100);
        case 'orange':
          return Colors.deepOrangeAccent;
        case 'yellow':
          return Colors.amberAccent;
        case 'green':
        default:
          return Colors.greenAccent;
      }
    }

    // Maps an urgency code string to its badge fill color.
    Color taskUrgencyBgColor(String urgencyCode) {
      switch (urgencyCode) {
        case 'flashing_red':
          return const Color(0xFFDC2626);
        case 'red':
          return const Color(0xFFB91C1C);
        case 'flashing_orange':
          return const Color(0xFFFF6D00);
        case 'orange':
          return const Color(0xFFEA580C);
        case 'yellow':
          return const Color(0xFFD97706);
        case 'green':
        default:
          return const Color(0xFF16A34A);
      }
    }

    // Formats a human-readable due-date/countdown label for a task map.
    String formatTaskDueLabel(Map<String, dynamic> taskMap) {
      final DateTime targetDate = taskMap['date'] as DateTime;
      final int diffDays = computeTaskDiffDays(targetDate, now: now);
      final String timeStr =
          '${targetDate.hour.toString().padLeft(2, '0')}:${targetDate.minute.toString().padLeft(2, '0')}';

      if (taskMap['type'] == 'escapement_harvest' ||
          taskMap['type'] == 'cleaning_super') {
        final int remainingSec = targetDate.difference(now).inSeconds;
        if (remainingSec <= 0) {
          return 'REGGEL ($timeStr) LEJÁRT! AZONNAL!';
        }
        final int remainingHours = (remainingSec + 3599) ~/ 3600;
        return diffDays <= 0
            ? 'MA REGGEL $timeStr (NAPKELTE+1Ó • ~${remainingHours}ó)'
            : 'HOLNAP $timeStr (NAPKELTE+1Ó • ~${remainingHours}ó)';
      }
      if (diffDays < 0) {
        return 'LEJÁRT (${diffDays.abs()} napja késik!)';
      }
      if (diffDays == 0) {
        return 'MA ESEDÉKES! ($timeStr)';
      }
      if (diffDays == 1) {
        return 'HOLNAP ESEDÉKES ($timeStr)';
      }
      return '$diffDays nap múlva (${targetDate.month.toString().padLeft(2, '0')}.${targetDate.day.toString().padLeft(2, '0')})';
    }

    // Resolves the urgency level code for a synthetic or scheduled task map.
    String resolveTaskMapUrgency(Map<String, dynamic> taskMap) {
      final DateTime targetDate = taskMap['date'] as DateTime;
      final String tType = (taskMap['type'] ?? '').toString();
      if (tType == 'acoustic_alert') {
        return 'flashing_red';
      }
      if (tType == 'urgent_check') {
        return hive.worstStatus == 'flashing_red' ? 'flashing_red' : 'red';
      }
      if (tType == 'escapement_harvest' || tType == 'cleaning_super') {
        final int remainingSec = targetDate.difference(now).inSeconds;
        return remainingSec <= 0 ? 'flashing_red' : 'flashing_orange';
      }
      bool isSevereScheduled = false;
      if (tType == 'scheduled' && taskMap['task'] is ScheduledTask) {
        final ScheduledTask st = taskMap['task'] as ScheduledTask;
        isSevereScheduled =
            st.category == 'hans_protocol' || st.id.startsWith('HANS_');
      }
      return computeTaskUrgencyCode(
        targetDate,
        now: now,
        isSevereEmergency: isSevereScheduled,
      );
    }

    Map<String, dynamic>? nextTask;
    String dueBadgeText = '';
    String nextTaskUrgency = 'green';
    bool isNextTaskBlinking = false;
    Color badgeColor = Colors.greenAccent;
    Color badgeFillColor = const Color(0xFF16A34A);
    IconData taskIcon = Icons.alarm;

    if (allTasks.isNotEmpty) {
      nextTask = allTasks.first;
      nextTaskUrgency = resolveTaskMapUrgency(nextTask);
      isNextTaskBlinking =
          nextTaskUrgency == 'flashing_orange' ||
          nextTaskUrgency == 'flashing_red';
      badgeColor = taskUrgencyColor(nextTaskUrgency);
      badgeFillColor = taskUrgencyBgColor(nextTaskUrgency);
      dueBadgeText = formatTaskDueLabel(nextTask);

      if (hive.isLocked &&
          (nextTask['title'] as String).contains('Anyásítás vizsgálata')) {
        dueBadgeText =
            '🔒 ${hive.lockedDaysRemaining} NAP NYUGALOM • $dueBadgeText';
        taskIcon = Icons.lock_clock;
      } else if (nextTaskUrgency == 'flashing_red' ||
          nextTaskUrgency == 'red') {
        taskIcon = Icons.assignment_late;
      } else if (nextTaskUrgency == 'flashing_orange') {
        taskIcon = Icons.notifications_active;
      } else if (nextTaskUrgency == 'orange') {
        taskIcon = Icons.schedule;
      } else if (nextTaskUrgency == 'yellow') {
        taskIcon = Icons.event;
      } else {
        taskIcon = Icons.calendar_month;
      }
    }

    final Color cardBorderColor = (isCageMode || isQuietLock)
        ? Colors.tealAccent.withAlpha(160)
        : (!isAllGreen
              ? statusColor.withAlpha(160)
              : Colors.greenAccent.withAlpha(130));

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorderColor, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!_hasAnyExpandedSection || _tasksExpanded) ...[
          if (nextTask == null) ...[
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _toggleSection('tasks'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    const Icon(
                      Icons.event_available,
                      color: Colors.greenAccent,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Következő teendő: Nincs ütemezve',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 13.5,
                            ),
                          ),
                          if (_tasksExpanded) ...[
                            const SizedBox(height: 2),
                            const Text(
                              'A családnál minden feladat naprakész.',
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Icon(
                      _tasksExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: Colors.white70,
                      size: 22,
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _toggleSection('tasks'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isNextTaskBlinking)
                            FadeTransition(
                              opacity: widget.redFlashOpacityAnim,
                              child: Icon(taskIcon, color: badgeColor, size: 17),
                            )
                          else
                            Icon(taskIcon, color: badgeColor, size: 17),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              _tasksExpanded
                                  ? 'KÖVETKEZŐ TEENDŐ (${allTasks.length} db)'
                                  : '${nextTask['title']} (${allTasks.length})',
                              style: TextStyle(
                                color: _tasksExpanded ? badgeColor : Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: _tasksExpanded ? 11 : 12.5,
                                letterSpacing: _tasksExpanded ? 0.8 : 0.2,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: () {
                        final Widget badgeChip = Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isNextTaskBlinking
                                ? badgeFillColor
                                : badgeFillColor.withAlpha(65),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: badgeColor,
                              width: isNextTaskBlinking ? 1.6 : 1.1,
                            ),
                          ),
                          child: Text(
                            dueBadgeText,
                            style: TextStyle(
                              color: isNextTaskBlinking
                                  ? Colors.white
                                  : badgeColor,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w900,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                        if (isNextTaskBlinking) {
                          return FadeTransition(
                            opacity: widget.redFlashOpacityAnim,
                            child: badgeChip,
                          );
                        }
                        return badgeChip;
                      }(),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _tasksExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: badgeColor,
                      size: 22,
                    ),
                  ],
                ),
              ),
            ),
            if (_tasksExpanded) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: badgeFillColor.withAlpha(28),
                  borderRadius: BorderRadius.circular(10),
                  border: Border(
                    left: BorderSide(color: badgeColor, width: 3.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      nextTask['title'] as String,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      nextTask['description'] as String,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (nextTask['type'] != 'escapement_harvest' &&
                  nextTask['type'] != 'cleaning_super') ...[
                const SizedBox(height: 10),
                _buildTaskActionButton(
                  context,
                  nextTask,
                  hive,
                  repository,
                  urgencyCode: nextTaskUrgency,
                ),
              ] else if (nextTask['type'] == 'cleaning_super') ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.lightBlueAccent,
                      foregroundColor: const Color(0xFF0F172A),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => _showFinishCleaningSupersConfirmation(
                      context,
                      hive,
                      repository,
                    ),
                    icon: const Icon(
                      Icons.check_circle_rounded,
                      color: Color(0xFF0F172A),
                    ),
                    label: const Text(
                      'Kitakarítva — Leszedés',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
              if (allTasks.length > 1) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A).withAlpha(170),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'További ütemezett teendők (${allTasks.length - 1} db):',
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...allTasks.skip(1).take(5).map((tItem) {
                        final String uCode = resolveTaskMapUrgency(tItem);
                        final Color uCol = taskUrgencyColor(uCode);
                        final Color uBg = taskUrgencyBgColor(uCode);
                        final bool uBlink =
                            uCode == 'flashing_orange' ||
                            uCode == 'flashing_red';
                        final String uLabel = formatTaskDueLabel(tItem);

                        final Widget pill = Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: uBlink ? uBg : uBg.withAlpha(55),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: uCol, width: 1.0),
                          ),
                          child: Text(
                            uLabel,
                            style: TextStyle(
                              color: uBlink ? Colors.white : uCol,
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        );

                        return Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () {
                              final String subTitle = tItem['title'] as String;
                              final String subType = tItem['type'] as String;
                              if (subType == 'queen_cage_switch' ||
                                  subTitle.contains('kirágósra állítása')) {
                                showQueenReplacementFlowDialog(
                                  context: context,
                                  hive: hive,
                                  repository: repository,
                                  initialStepOverride: 'introduced_cage',
                                ).then((_) {
                                  if (mounted) _runSetState(() {});
                                });
                              } else if (subType == 'scheduled' &&
                                  tItem['task'] is ScheduledTask) {
                                final st = tItem['task'] as ScheduledTask;
                                repository.completeTask(st.id);
                                if (mounted) _runSetState(() {});
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Feladat készre jelentve: $subTitle',
                                    ),
                                    backgroundColor: Colors.teal,
                                  ),
                                );
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: uCol,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      tItem['title'] as String,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  uBlink
                                      ? FadeTransition(
                                          opacity: widget.redFlashOpacityAnim,
                                          child: pill,
                                        )
                                      : pill,
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ],
            ],
          ],
          ],

          if (!_hasAnyExpandedSection) ...[
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(color: Colors.white12, height: 1),
          ),

          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () async {
              await FamilyFunctionScreen.open(context, hive, repository);
              if (mounted) _runSetState(() {});
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Icon(statusIcon, color: statusColor, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            statusTitle,
                            style: TextStyle(
                              color: statusColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        if (hive.isRelapsedAfterStrengthening) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFDC2626),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: Colors.amberAccent,
                                width: 1.2,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.priority_high_rounded,
                                  color: Colors.white,
                                  size: 13,
                                ),
                                SizedBox(width: 2),
                                Text(
                                  'Tartós gond!',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (hive.isTopPerformer) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.amber.withAlpha(50),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: Colors.amberAccent,
                                width: 1,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.star,
                                  color: Colors.amberAccent,
                                  size: 13,
                                ),
                                SizedBox(width: 3),
                                Text(
                                  'Rekorder',
                                  style: TextStyle(
                                    color: Colors.amberAccent,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (hive.isPoorPerformer) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.red.withAlpha(50),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: Colors.redAccent,
                                width: 1,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_downward,
                                  color: Colors.redAccent,
                                  size: 13,
                                ),
                                SizedBox(width: 3),
                                Text(
                                  'Gyenge',
                                  style: TextStyle(
                                    color: Colors.redAccent,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (isCageMode || isQuietLock || hive.isQuarantined)
                    HelpBubbleButton(
                      title: isQuietLock
                          ? 'Védett lakat időszak'
                          : (hive.isQuarantined
                                ? 'Hans-protokoll zárlat'
                                : 'Szoktatós anyásítás'),
                      message: helpMsg,
                      iconColor: statusColor,
                      size: 15,
                    ),
                ],
              ),
            ),
          ),

          if (diagnosticIssues.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...diagnosticIssues.map((issue) {
              final String title = issue['title'] as String;
              final bool isPollenIssue = title.contains('pollengyűjtő');
              final bool isBroodIssue = title.contains('Nincs fészekfiók');

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 3.0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      issue['icon'] as IconData,
                      color: statusColor,
                      size: 15,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                    if (isPollenIssue) ...[
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: () {
                          BoxElement? pBox;
                          for (var b in hive.boxes) {
                            if (b.type == 'pollen_trap' ||
                                b.name.toLowerCase().contains('pollen') ||
                                b.name.toLowerCase().contains('virágpor')) {
                              pBox = b;
                              break;
                            }
                          }
                          if (pBox != null) {
                            _runSetState(() {
                              repository.toggleBoxActiveState(hive, pBox!, false);
                            });
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Pollengyűjtő rács kikapcsolva!'),
                                backgroundColor: Colors.teal,
                              ),
                            );
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orange.withAlpha(50),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Colors.orangeAccent,
                              width: 1.2,
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.power_settings_new,
                                size: 12,
                                color: Colors.orangeAccent,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Kikapcsolás',
                                style: TextStyle(
                                  color: Colors.orangeAccent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ] else if (isBroodIssue) ...[
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: () {
                          final newBrood = BoxElement(
                            name: 'Fészekfiók',
                            code: '${hive.id}_BROOD_01',
                            type: 'brood_box',
                            size: 'hunor',
                            status: 'green',
                            isActive: true,
                          );
                          _runSetState(() {
                            repository.addBoxToHive(hive, newBrood);
                          });
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Fészekfiók sikeresen hozzáadva a toronyhoz!',
                              ),
                              backgroundColor: Colors.teal,
                            ),
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.amber.withAlpha(50),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Colors.amberAccent,
                              width: 1.2,
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.add_circle_outline,
                                size: 12,
                                color: Colors.amberAccent,
                              ),
                              SizedBox(width: 4),
                              Text(
                                '+ Fészekfiók',
                                style: TextStyle(
                                  color: Colors.amberAccent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }),
            if (hasManualStatusIssue) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    _runSetState(() {
                      widget.hive.status = 'green';
                    });
                    repository.updateHive(
                      widget.hive,
                      historyEventType: 'statusz_valtozas',
                      historyDescription:
                          'Család státusza kézzel módosítva: green.',
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('A kaptár kézi státusza Zöldre állítva!'),
                        backgroundColor: Colors.teal,
                      ),
                    );
                  },
                  icon: const Icon(Icons.check, size: 16, color: Colors.black),
                  label: const Text(
                    'Kézi státusz azonnali zöldre állítása',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.black,
                      fontSize: 12,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.greenAccent,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ],
          ],
          ],

          if (!hive.hasBlockingBoxesForTreatment &&
              (!_hasAnyExpandedSection || _actionsExpanded)) ...[
            if (!_hasAnyExpandedSection)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Divider(color: Colors.white12, height: 1),
              ),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _toggleSection('actions'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    const Icon(
                      Icons.medical_services_outlined,
                      color: Colors.orangeAccent,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Vizsgálatok, Kezelések & Osztályozás',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                    Icon(
                      _actionsExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: Colors.orangeAccent,
                      size: 22,
                    ),
                  ],
                ),
              ),
            ),
            if (_actionsExpanded) ...[
              const SizedBox(height: 10),
              _buildGloveFriendlyActionButtons(context, hive, repository),
            ],
          ],
        ],
      ),
    );
  }

  /// Renders the primary action button for the top-ranked task in [next],
  /// dispatching lock warnings, queen dialog steps, oxalic-feeder guards,
  /// syrup refills, or the Varroa counter screen as appropriate.
  Widget _buildTaskActionButton(
    BuildContext context,
    Map<String, dynamic> next,
    HiveData hive,
    HiveRepository repository, {
    String urgencyCode = 'green',
  }) {
    final type = next['type'] as String;
    final String title = next['title'] as String;
    final bool isCageSwitch =
        type == 'queen_cage_switch' || title.contains('kirágósra állítása');
    final bool isQueenInspection = title.contains('Anyásítás vizsgálata');

    IconData btnIcon = Icons.check_circle_outline;
    String btnLabel = 'Feladat készre jelentése';
    Color btnBg;
    Color btnFg;
    switch (urgencyCode) {
      case 'flashing_red':
      case 'red':
        btnBg = Colors.redAccent;
        btnFg = Colors.white;
        break;
      case 'flashing_orange':
        btnBg = const Color(0xFFFF6D00);
        btnFg = Colors.white;
        break;
      case 'orange':
        btnBg = Colors.orange;
        btnFg = Colors.black;
        break;
      case 'yellow':
        btnBg = Colors.amber;
        btnFg = Colors.black;
        break;
      case 'green':
      default:
        btnBg = Colors.greenAccent;
        btnFg = const Color(0xFF0F172A);
        break;
    }

    if (isCageSwitch) {
      btnIcon = Icons.lock_open;
      btnLabel = 'Anyakalitka átállítása kirágósra';
      btnBg = Colors.amberAccent;
      btnFg = Colors.black;
    } else if (isQueenInspection && hive.isLocked) {
      btnIcon = Icons.lock;
      btnLabel =
          '🔒 Lakat aktív (Még ${hive.lockedDaysRemaining} nap nyugalmi idő)';
      btnBg = const Color(0xFF0F766E);
      btnFg = Colors.tealAccent;
    } else if (type == 'bottom_board') {
      btnIcon = Icons.center_focus_strong;
      btnLabel = 'Élőképes Atkaszámláló indítása';
      btnBg = Colors.orangeAccent;
      btnFg = Colors.black;
    } else if (type == 'acoustic_alert') {
      btnIcon = Icons.warning_amber_rounded;
      btnLabel = '🚨 Lakat feloldása & Sürgős beavatkozás';
      btnBg = Colors.redAccent;
      btnFg = Colors.white;
    }

    return SizedBox(
      width: double.infinity,
      height: 48,
      child: ElevatedButton.icon(
        onPressed: () {
          if (type == 'acoustic_alert') {
            showLockedHiveWarningDialog(
              context: context,
              hive: hive,
              repository: repository,
            );
          } else if (isCageSwitch) {
            showQueenReplacementFlowDialog(
              context: context,
              hive: hive,
              repository: repository,
              initialStepOverride: 'introduced_cage',
            ).then((_) {
              if (mounted) _runSetState(() {});
            });
          } else if (isQueenInspection && hive.isLocked) {
            showLockedHiveWarningDialog(
              context: context,
              hive: hive,
              repository: repository,
            );
          } else if (type == 'scheduled') {
            final task = next['task'] as ScheduledTask;
            if (isOxalicSublimationTaskTitle(task.title)) {
              guardOxalicSublimationFeeder(context, hive, repository).then((ok) {
                if (!ok || !mounted) return;
                _runSetState(() {
                  task.isCompleted = true;
                });
                repository.completeTask(task.id);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Feladat készre jelentve: ${next['title']}'),
                      backgroundColor: Colors.teal,
                    ),
                  );
                }
              });
              return;
            }
            _runSetState(() {
              task.isCompleted = true;
            });
            repository.completeTask(task.id);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Feladat készre jelentve: ${next['title']}'),
                backgroundColor: Colors.teal,
              ),
            );
          } else if (type == 'urgent_check') {
            repository.acknowledgeUrgentHiveCheck(hive).then((_) {
              if (mounted) _runSetState(() {});
            });
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Azonnali fészekvizsgálat kézzel készre jelentve (nyugtázva).',
                ),
                backgroundColor: Colors.teal,
              ),
            );
          } else if (type == 'feeder_refill') {
            final double portion = hive.feedingPortionLiters > 0
                ? hive.feedingPortionLiters
                : 1.0;
            repository.requestSyrupRefillForHive(hive, portion);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Szirup utántöltés elindítva (+${portion.toStringAsFixed(1)} L).',
                ),
                backgroundColor: Colors.teal,
              ),
            );
          } else if (type == 'bottom_board') {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => VarroaCounterScreen(hive: hive),
              ),
            );
          }
        },
        icon: Icon(btnIcon, size: 20, color: btnFg),
        label: Text(
          btnLabel,
          style: TextStyle(
            color: btnFg,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: btnBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  /// Builds the responsive 2x2 or 4-across row of large glove-friendly action
  /// buttons (Investigations, Treatments, Classification, Diseases).
  /// Hidden when blocking boxes (e.g. supers/escapement) prevent treatment.
  Widget _buildGloveFriendlyActionButtons(
    BuildContext context,
    HiveData hive,
    HiveRepository repository,
  ) {
    if (hive.hasBlockingBoxesForTreatment) {
      return const SizedBox.shrink();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isWide = constraints.maxWidth >= 460;

        final Widget investigationsBtn = SizedBox(
          height: 52,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0F172A),
              foregroundColor: Colors.lightBlueAccent,
              side: const BorderSide(color: Colors.lightBlueAccent, width: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              elevation: 3,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () async {
              final liveHive = repository.resolveLiveHive(hive);
              if (liveHive.hasExtraBoxes) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Családot csak akkor vizsgálunk, ha nincs fenn egyetlen extra elem sem!',
                    ),
                    backgroundColor: Colors.orange,
                  ),
                );
                return;
              }
              await InvestigationsScreen.open(context, liveHive, repository);
              if (mounted) _runSetState(() {});
            },
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.camera_alt, size: 22, color: Colors.lightBlueAccent),
                SizedBox(width: 8),
                Text(
                  'Vizsgálatok',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        );

        final Widget treatmentsBtn = SizedBox(
          height: 52,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0F172A),
              foregroundColor: Colors.orangeAccent,
              side: const BorderSide(color: Colors.orangeAccent, width: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              elevation: 3,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () async {
              await TreatmentsScreen.open(context, hive, repository);
              if (mounted) _runSetState(() {});
            },
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.medical_services,
                  size: 22,
                  color: Colors.orangeAccent,
                ),
                SizedBox(width: 8),
                Text(
                  'Kezelések',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        );

        final Widget classificationBtn = SizedBox(
          height: 50,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0F172A),
              foregroundColor: Colors.tealAccent,
              side: const BorderSide(color: Colors.tealAccent, width: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              elevation: 3,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () async {
              await FamilyFunctionScreen.open(context, hive, repository);
              if (mounted) _runSetState(() {});
            },
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.tune, size: 22, color: Colors.tealAccent),
                SizedBox(width: 8),
                Text(
                  'Osztályozás',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        );

        final int diseaseCount = hive.reportedDiseases.length;
        final Widget diseasesBtn = SizedBox(
          height: 50,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: diseaseCount > 0
                  ? const Color(0xFF3B1219)
                  : const Color(0xFF0F172A),
              foregroundColor: Colors.redAccent,
              side: const BorderSide(color: Colors.redAccent, width: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              elevation: 3,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () => _showDiseasesDialog(context, hive, repository),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.coronavirus_outlined,
                  size: 22,
                  color: Colors.redAccent,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    diseaseCount > 0
                        ? 'Betegségek ($diseaseCount)'
                        : 'Betegségek',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        );

        if (isWide) {
          return Row(
            children: [
              Expanded(child: investigationsBtn),
              const SizedBox(width: 8),
              Expanded(child: treatmentsBtn),
              const SizedBox(width: 8),
              Expanded(child: classificationBtn),
              const SizedBox(width: 8),
              Expanded(child: diseasesBtn),
            ],
          );
        }

        return Column(
          children: [
            Row(
              children: [
                Expanded(child: investigationsBtn),
                const SizedBox(width: 10),
                Expanded(child: treatmentsBtn),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: classificationBtn),
                const SizedBox(width: 10),
                Expanded(child: diseasesBtn),
              ],
            ),
          ],
        );
      },
    );
  }

}
