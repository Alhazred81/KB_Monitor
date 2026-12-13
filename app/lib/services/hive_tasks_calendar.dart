import '../hive_model.dart';
import 'hive_repository.dart';

/// Egyetlen kaptár adott naptári napra eső feladata a csoportosított naptárban.
class HiveCalendarTaskEntry {
  final String taskId;
  final String hiveId;
  final String hiveName;
  final String title;
  final String description;
  final DateTime dueDate;
  final String type;
  final String urgencyCode;
  final int diffDays;

  const HiveCalendarTaskEntry({
    required this.taskId,
    required this.hiveId,
    required this.hiveName,
    required this.title,
    required this.description,
    required this.dueDate,
    required this.type,
    required this.urgencyCode,
    required this.diffDays,
  });

  bool get isCompletableScheduled => type == 'scheduled';
}

/// Azonos napra és azonos feladattípusra csoportosított teendő (pl. "Oxálsavas szublimálás — 5 család").
class GroupedCalendarTask {
  final String groupKey;
  final DateTime dayDate;
  final int diffDays;
  final String displayTitle;
  final String sampleDescription;
  final String type;
  final String worstUrgencyCode;
  final List<HiveCalendarTaskEntry> entries;
  final int totalActiveHiveCount;

  const GroupedCalendarTask({
    required this.groupKey,
    required this.dayDate,
    required this.diffDays,
    required this.displayTitle,
    required this.sampleDescription,
    required this.type,
    required this.worstUrgencyCode,
    required this.entries,
    required this.totalActiveHiveCount,
  });

  int get affectedHiveCount => entries.map((e) => e.hiveId).toSet().length;

  bool get coversAllHives =>
      totalActiveHiveCount >= 2 && affectedHiveCount >= totalActiveHiveCount;

  bool get hasCompletableScheduledEntries =>
      entries.any((e) => e.isCompletableScheduled);

  List<String> get uniqueHiveNames {
    final seen = <String>{};
    final out = <String>[];
    for (final e in entries) {
      if (seen.add(e.hiveId)) {
        out.add(e.hiveName);
      }
    }
    return out;
  }
}

/// Egy héten belüli (`diffDays <= 7`, beleértve a lejártakat is) feladatok száma
/// a kaptárak / feladatok sürgősségi színkódolása szerint lebontva.
class WeeklyTaskUrgencyCounts {
  final int red;
  final int orange;
  final int yellow;
  final int green;

  const WeeklyTaskUrgencyCounts({
    this.red = 0,
    this.orange = 0,
    this.yellow = 0,
    this.green = 0,
  });

  int get total => red + orange + yellow + green;
}

extension HiveTasksCalendarExtension on HiveRepository {
  /// Összegyűjti az adott kaptár összes nyitott teendőjét (ütemezett kezelések/tervek,
  /// 3 napos anyazárka nyitás, 24h méhszöktetés, 3 napos varroa tálca, kritikus szirupszint)
  /// időrendbe rendezve, egységes sürgősségi színkóddal.
  List<HiveTaskOverview> getOpenTasksOverviewForHive(
    HiveData targetHive, {
    DateTime? now,
  }) {
    final HiveData hive = canonicalHive(targetHive);
    final DateTime ref = now ?? DateTime.now();
    final List<HiveTaskOverview> result = [];

    for (final t in scheduledTasks) {
      if (t.hiveId == hive.id && !t.isCompleted) {
        if (t.id.contains('ESCAPEMENT') || t.title.contains('Méhszöktetés')) {
          continue;
        }
        final bool isSevere =
            t.category == 'hans_protocol' || t.id.startsWith('HANS_');
        result.add(
          HiveTaskOverview(
            id: t.id,
            title: t.title,
            description: t.description,
            dueDate: t.scheduledDate,
            type: 'scheduled',
            diffDays: computeTaskDiffDays(t.scheduledDate, now: ref),
            urgencyCode: computeTaskUrgencyCode(
              t.scheduledDate,
              now: ref,
              isSevereEmergency: isSevere,
            ),
          ),
        );
      }
    }

    if (hive.isLocked && hive.acousticColonyStatus != 'green') {
      result.add(
        HiveTaskOverview(
          id: 'ACOUSTIC_ALERT_${hive.id}',
          title: '🚨 Sürgős akusztikai felülvizsgálat (Anyásítási anomália)',
          description: 'Nyugtalan méhzúgás a kirágós lakat alatt!',
          dueDate: ref,
          type: 'acoustic_alert',
          diffDays: -1,
          urgencyCode: 'flashing_red',
        ),
      );
    }

    if (hive.queenReplacementState == 'introduced_cage') {
      final DateTime cageStart = hive.queenIntroducedAt ?? ref;
      final DateTime dueDate = computeQueenCageDueDate(cageStart);
      final bool alreadyInTasks = result.any(
        (t) => t.title.contains('kirágósra állítása'),
      );
      if (!alreadyInTasks) {
        result.add(
          HiveTaskOverview(
            id: 'QUEEN_CAGE_${hive.id}',
            title:
                'Anyakalitka kirágósra állítása ($queenCageDurationDays nap)',
            description:
                'A $queenCageDurationDays napos beszoktatási idő letelt. Nyisd meg a cukorlepényes kirágónyílást!',
            dueDate: dueDate,
            type: 'queen_cage_switch',
            diffDays: computeTaskDiffDays(dueDate, now: ref),
            urgencyCode: computeTaskUrgencyCode(dueDate, now: ref),
          ),
        );
      }
    }

    final int escapementIndex = hive.boxes.indexWhere(
      (b) => b.type == 'escapement' || b.name.toLowerCase().contains('szöktet'),
    );
    if (escapementIndex != -1) {
      final BoxElement escBox = hive.boxes[escapementIndex];
      final DateTime startTime = escBox.statusUpdatedAt ?? ref;
      final DateTime dueDate = computeNextMorningEscapementDueDate(
        startTime,
        latitude: hive.location.latitude,
        longitude: hive.location.longitude,
      );
      final bool isOverdue = !dueDate.isAfter(ref);
      final String dueHm = formatTimeHm(dueDate);
      result.add(
        HiveTaskOverview(
          id: 'ESCAPEMENT_${escBox.code}',
          title: 'Leszöktetett fiókok elvétele',
          description:
              'Másnap reggel napkelte + 1 órakor ($dueHm) el kell venni a leszöktetett fiókokat!',
          dueDate: dueDate,
          type: 'escapement_harvest',
          diffDays: isOverdue ? -1 : computeTaskDiffDays(dueDate, now: ref),
          urgencyCode: isOverdue ? 'flashing_red' : 'flashing_orange',
        ),
      );
    }

    for (final box in hive.boxes) {
      if (box.type == 'bottom' && box.isActive) {
        final DateTime start =
            box.statusUpdatedAt ?? ref.subtract(const Duration(days: 1));
        final DateTime dueDate = start.add(
          Duration(hours: varroaBoardDurationHours),
        );
        result.add(
          HiveTaskOverview(
            id: 'BOTTOM_${box.code}',
            title: 'Aljdeszka Varroa ellenőrzés & tisztítás',
            description: 'Atkavizsgáló tálca leolvasása és tisztítása.',
            dueDate: dueDate,
            type: 'bottom_board',
            diffDays: computeTaskDiffDays(dueDate, now: ref),
            urgencyCode: computeTaskUrgencyCode(dueDate, now: ref),
          ),
        );
      }
    }

    if (hive.hasFeeder &&
        hive.feederLevelPercent <= 20.0 &&
        hive.feedingMode != 'off') {
      result.add(
        HiveTaskOverview(
          id: 'FEEDER_${hive.id}',
          title: 'Tetőetető szirup utántöltése',
          description:
              'A szirupszint alacsony (${hive.feederLevelPercent.toInt()}%).',
          dueDate: ref,
          type: 'feeder_refill',
          diffDays: 0,
          urgencyCode: 'flashing_orange',
        ),
      );
    }

    result.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return result;
  }

  HiveTaskOverview? getNextTaskOverviewForHive(
    HiveData targetHive, {
    DateTime? now,
  }) {
    final tasks = getOpenTasksOverviewForHive(targetHive, now: now);
    return tasks.isEmpty ? null : tasks.first;
  }

  static String normalizeCalendarTaskKey(String rawTitle, String type) {
    String clean = rawTitle.trim().toLowerCase();
    clean = clean.replaceAll(RegExp(r'\s+'), ' ');
    if (type == 'escapement_harvest') return 'type:escapement_harvest';
    if (type == 'bottom_board') return 'type:bottom_board';
    if (type == 'pollen_trap') return 'type:pollen_trap';
    if (type == 'feeder_refill') return 'type:feeder_refill';
    if (type == 'queen_cage_switch') return 'type:queen_cage_switch';
    if (type == 'queen_14day_check') return 'type:queen_14day_check';
    return 'title:$clean';
  }

  static int urgencySeverityRank(String urgencyCode) {
    switch (urgencyCode) {
      case 'flashing_red':
        return 6;
      case 'red':
        return 5;
      case 'flashing_orange':
        return 4;
      case 'orange':
        return 3;
      case 'yellow':
        return 2;
      case 'green':
      default:
        return 1;
    }
  }

  /// Visszaadja a következő `daysAhead` nap (alapból 7 nap: Ma..+7 nap) ÉS az esetleges lejárt teendők
  /// CSOPORTOSÍTOTT listáját.
  List<GroupedCalendarTask> getGroupedTasksForWindow({
    int daysAhead = 7,
    bool includeOverdue = true,
    DateTime? now,
  }) {
    final DateTime ref = now ?? DateTime.now();
    final DateTime todayDay = DateTime(ref.year, ref.month, ref.day);
    final int activeHivesCount = rawHives.where((h) => !h.isQuarantined).length;
    final int totalHivesCount = activeHivesCount > 0
        ? activeHivesCount
        : rawHives.length;

    final Map<String, List<HiveCalendarTaskEntry>> buckets = {};
    final Map<String, DateTime> bucketDayDates = {};
    final Map<String, int> bucketDiffDays = {};

    for (final hive in rawHives) {
      final List<HiveTaskOverview> openTasks = getOpenTasksOverviewForHive(
        hive,
        now: ref,
      );

      if (hive.hasActivePollenTrap && !hive.isQuarantined) {
        final bool alreadyListed = openTasks.any(
          (t) =>
              t.type == 'pollen_trap' ||
              t.title.toLowerCase().contains('virágpor') ||
              t.title.toLowerCase().contains('pollen'),
        );
        if (!alreadyListed) {
          openTasks.add(
            HiveTaskOverview(
              id: 'POLLEN_${hive.id}',
              title: 'Virágporgyűjtő fiók napi ürítése',
              description: 'Aktív pollengyűjtő tálca ürítése a párásodás és penészedés elkerülésére.',
              dueDate: todayDay,
              type: 'pollen_trap',
              diffDays: 0,
              urgencyCode: 'orange',
            ),
          );
        }
      }

      for (final task in openTasks) {
        final int dDays = task.diffDays;
        if (dDays < 0 && !includeOverdue) continue;
        if (dDays > daysAhead) continue;

        final int effectiveBucketDiff = dDays < 0 ? -1 : dDays;
        final DateTime bucketDay = dDays < 0
            ? todayDay.subtract(const Duration(days: 1))
            : DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day);
        final String dayKey = dDays < 0
            ? 'OVERDUE'
            : '${bucketDay.year.toString().padLeft(4, '0')}-${bucketDay.month.toString().padLeft(2, '0')}-${bucketDay.day.toString().padLeft(2, '0')}';
        final String normKey = normalizeCalendarTaskKey(task.title, task.type);
        final String groupKey = '$dayKey|$normKey';

        bucketDayDates[groupKey] = bucketDay;
        bucketDiffDays[groupKey] = effectiveBucketDiff;
        buckets
            .putIfAbsent(groupKey, () => <HiveCalendarTaskEntry>[])
            .add(
              HiveCalendarTaskEntry(
                taskId: task.id,
                hiveId: hive.id,
                hiveName: hive.name,
                title: task.title,
                description: task.description,
                dueDate: task.dueDate,
                type: task.type,
                urgencyCode: task.urgencyCode,
                diffDays: dDays,
              ),
            );
      }
    }

    final List<GroupedCalendarTask> groups = [];
    buckets.forEach((groupKey, entries) {
      entries.sort((a, b) => a.hiveName.compareTo(b.hiveName));
      String worstUrgency = entries.first.urgencyCode;
      for (final e in entries) {
        if (urgencySeverityRank(e.urgencyCode) >
            urgencySeverityRank(worstUrgency)) {
          worstUrgency = e.urgencyCode;
        }
      }
      groups.add(
        GroupedCalendarTask(
          groupKey: groupKey,
          dayDate: bucketDayDates[groupKey] ?? todayDay,
          diffDays: bucketDiffDays[groupKey] ?? 0,
          displayTitle: entries.first.title,
          sampleDescription: entries.first.description,
          type: entries.first.type,
          worstUrgencyCode: worstUrgency,
          entries: entries,
          totalActiveHiveCount: totalHivesCount,
        ),
      );
    });

    groups.sort((a, b) {
      final int dayCmp = a.diffDays.compareTo(b.diffDays);
      if (dayCmp != 0) return dayCmp;
      final int urgCmp = urgencySeverityRank(b.worstUrgencyCode)
          .compareTo(urgencySeverityRank(a.worstUrgencyCode));
      if (urgCmp != 0) return urgCmp;
      return b.affectedHiveCount.compareTo(a.affectedHiveCount);
    });

    return groups;
  }

  /// Holnapi (másnapi, `diffDays == 1`) csoportosított teendők lekérdezése a felugró ablakhoz.
  List<GroupedCalendarTask> getTomorrowGroupedTasks({DateTime? now}) {
    return getGroupedTasksForWindow(
      daysAhead: 1,
      includeOverdue: false,
      now: now,
    ).where((g) => g.diffDays == 1).toList();
  }

  /// Mai + holnapi csoportosított feladatok száma a térképi Naptár jelvényhez.
  int getTodayAndTomorrowGroupedCount({DateTime? now}) {
    return getGroupedTasksForWindow(
      daysAhead: 1,
      includeOverdue: true,
      now: now,
    ).length;
  }

  /// Csoportosított feladat összes ütemezett elemének egyszerre történő készre jelentése.
  WeeklyTaskUrgencyCounts getWeeklyTaskCountsByUrgency({DateTime? now}) {
    final groups = getGroupedTasksForWindow(
      daysAhead: 7,
      includeOverdue: true,
      now: now,
    );
    int red = 0;
    int orange = 0;
    int yellow = 0;
    int green = 0;

    for (final group in groups) {
      for (final entry in group.entries) {
        switch (entry.urgencyCode) {
          case 'flashing_red':
          case 'red':
            red++;
            break;
          case 'flashing_orange':
          case 'orange':
            orange++;
            break;
          case 'yellow':
            yellow++;
            break;
          case 'green':
          default:
            green++;
            break;
        }
      }
    }

    return WeeklyTaskUrgencyCounts(
      red: red,
      orange: orange,
      yellow: yellow,
      green: green,
    );
  }

  int completeGroupedTask(GroupedCalendarTask group) {
    int completedCount = 0;
    final String todayIso = DateTime.now().toIso8601String().split('T').first;
    final String nowUtcIso = DateTime.now().toUtc().toIso8601String();

    for (final entry in group.entries) {
      if (!entry.isCompletableScheduled) continue;
      for (final t in scheduledTasks) {
        if (t.id == entry.taskId && !t.isCompleted) {
          t.isCompleted = true;
          completedCount++;
          if (t.dbId != null) {
            patchToSupabase('treatments', 'id=eq.${t.dbId}', {
              'is_completed': true,
              'notes': 'Csoportosan elvégezve: ${t.description}',
              'updated_at': nowUtcIso,
            });
          } else {
            postToSupabase('treatments', {
              'monitor_mac': t.hiveId,
              'category': t.category,
              'treatment_type': t.title,
              'scheduled_date': todayIso,
              'is_completed': true,
              'notes': 'Csoportosan elvégezve: ${t.description}',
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
    }

    if (completedCount > 0) {
      saveHivesBoxesLocally(immediate: true);
      notifyHiveChanged();
    }
    return completedCount;
  }

  /// Új teendő / kezelés ütemezése egyszerre több vagy az ÖSSZES kaptárra (pl. Oxálsavas szublimálás).
  int scheduleBatchTaskForHives({
    required List<HiveData> targetHives,
    required String title,
    String description = '',
    required DateTime scheduledDate,
    String category = 'kezeles',
  }) {
    final String cleanTitle = title.trim();
    if (cleanTitle.isEmpty || targetHives.isEmpty) return 0;

    final DateTime normDate = DateTime(
      scheduledDate.year,
      scheduledDate.month,
      scheduledDate.day,
      9,
      0,
    );
    final String dateIso = normDate.toIso8601String().split('T').first;
    final int batchTs = DateTime.now().millisecondsSinceEpoch;
    int added = 0;

    for (final rawHive in targetHives) {
      final hive = canonicalHive(rawHive);
      if (hive.isQuarantined) continue;

      final bool duplicate = scheduledTasks.any(
        (t) =>
            !t.isCompleted &&
            t.hiveId == hive.id &&
            t.title.trim().toLowerCase() == cleanTitle.toLowerCase() &&
            t.scheduledDate.year == normDate.year &&
            t.scheduledDate.month == normDate.month &&
            t.scheduledDate.day == normDate.day,
      );
      if (duplicate) continue;

      final task = ScheduledTask(
        id: 'BATCH_${hive.id}_${batchTs}_$added',
        hiveId: hive.id,
        category: category,
        title: cleanTitle,
        description: description.trim().isNotEmpty
            ? description.trim()
            : 'Csoportosan ütemezett teendő ($dateIso).',
        scheduledDate: normDate,
        isCompleted: false,
      );
      scheduledTasks.add(task);
      added++;

      postToSupabase('treatments', {
        'monitor_mac': task.hiveId,
        'category': task.category,
        'treatment_type': task.title,
        'scheduled_date': dateIso,
        'is_completed': false,
        'notes': task.description,
      }).then((inserted) {
        final int? newId = (inserted?['id'] as num?)?.toInt();
        if (newId != null && task.dbId == null) {
          task.dbId = newId;
          saveHivesBoxesLocally();
        }
      });

      logHistoryEvent(
        hive.id,
        'feladat_utemezes',
        'Teendő ütemezve ($dateIso): $cleanTitle',
      );
    }

    if (added > 0) {
      saveHivesBoxesLocally();
      notifyHiveChanged();
    }
    return added;
  }
}
