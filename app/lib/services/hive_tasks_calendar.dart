// ============================================================================
// hive_tasks_calendar.dart
//
// Purpose: Aggregates, normalizes, and groups per-hive open tasks (scheduled
// treatments, queen caging, escapements, Varroa boards, pollen traps, feeders)
// into calendar windows, urgency summaries, and batch scheduling operations.
// ============================================================================

import '../hive_model.dart';
import 'hive_repository.dart';

/// A single hive's task entry mapped to a calendar day in the grouped view.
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

  /// Returns `true` if this entry represents an explicit scheduled task that
  /// can be marked completed directly from the calendar.
  bool get isCompletableScheduled => type == 'scheduled';
}

/// Tasks grouped by calendar day and normalized task type (for example,
/// "Oxalic acid sublimation — 5 colonies").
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

  /// Number of distinct hives affected by this grouped task.
  int get affectedHiveCount => entries.map((e) => e.hiveId).toSet().length;

  /// Returns `true` when at least 2 active hives exist and every active hive is
  /// included in this group.
  bool get coversAllHives =>
      totalActiveHiveCount >= 2 && affectedHiveCount >= totalActiveHiveCount;

  /// Returns `true` if at least one entry in the group can be batch-completed.
  bool get hasCompletableScheduledEntries =>
      entries.any((e) => e.isCompletableScheduled);

  /// Ordered list of unique hive display names included in this group.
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

/// Counts of tasks within a 7-day window (`diffDays <= 7`, including overdue
/// tasks) broken down by urgency color code.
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

  /// Total number of tasks across all urgency levels.
  int get total => red + orange + yellow + green;
}

/// Calendar aggregation, urgency counting, and batch task scheduling
/// extensions on [HiveRepository].
extension HiveTasksCalendarExtension on HiveRepository {
  /// Collects all open tasks for [targetHive] (scheduled treatments/plans,
  /// acoustic alerts, queen cage release, sunrise escapement harvest, Varroa
  /// bottom-board checks, and low-syrup refills) sorted chronologically with
  /// unified urgency color codes.
  List<HiveTaskOverview> getOpenTasksOverviewForHive(
    HiveData targetHive, {
    DateTime? now,
  }) {
    final HiveData hive = canonicalHive(targetHive);
    final DateTime ref = now ?? DateTime.now();
    final List<HiveTaskOverview> result = [];

    // 1. Explicit incomplete scheduled tasks (skipping legacy escapement rows,
    // which are computed dynamically from the physical escapement box below).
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

    // 2. Acoustic anomaly detected while hive is under chew-out lock.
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

    // 3. Fallback queen cage release task if not already in scheduledTasks.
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

    // 4. Escapement box harvest due 1 hour after next sunrise.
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

    // 5. Active Varroa monitoring bottom board inspection task.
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

    // 6. Low feeder syrup warning when automatic/manual feeding is active.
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

  /// Returns the earliest open task overview for [targetHive], or `null` if
  /// none exist.
  HiveTaskOverview? getNextTaskOverviewForHive(
    HiveData targetHive, {
    DateTime? now,
  }) {
    final tasks = getOpenTasksOverviewForHive(targetHive, now: now);
    return tasks.isEmpty ? null : tasks.first;
  }

  /// Builds a canonical grouping key for a calendar task from its [type] or
  /// normalized [rawTitle].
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

  /// Maps an [urgencyCode] string to a numeric severity rank (6 = highest).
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

  /// Returns a grouped list of tasks for the next [daysAhead] days (default 7:
  /// today through +7 days), optionally including overdue tasks.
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

      // Inject daily pollen-trap emptying reminder for active non-quarantined hives.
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

      // Bucket tasks into OVERDUE or YYYY-MM-DD combined with normalized type/title.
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

    // Build GroupedCalendarTask objects and sort by day, urgency, and hive count.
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

  /// Returns grouped tasks scheduled specifically for tomorrow (`diffDays == 1`)
  /// for the daily reminder popup.
  List<GroupedCalendarTask> getTomorrowGroupedTasks({DateTime? now}) {
    return getGroupedTasksForWindow(
      daysAhead: 1,
      includeOverdue: false,
      now: now,
    ).where((g) => g.diffDays == 1).toList();
  }

  /// Returns the count of grouped tasks due today, tomorrow, or overdue for
  /// the map calendar badge.
  int getTodayAndTomorrowGroupedCount({DateTime? now}) {
    return getGroupedTasksForWindow(
      daysAhead: 1,
      includeOverdue: true,
      now: now,
    ).length;
  }

  /// Aggregates individual task entries over the next 7 days (including
  /// overdue tasks) into urgency color buckets.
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

  /// Marks all completable scheduled entries in [group] as completed, syncs
  /// changes to Supabase `treatments`, logs history events, and returns the
  /// number of completed tasks.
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

  /// Schedules a new task or treatment simultaneously across multiple or all
  /// non-quarantined [targetHives] (e.g., apiary-wide oxalic acid sublimation),
  /// deduplicating existing identical tasks on the same day and batch-posting to
  /// Supabase. Returns the number of newly scheduled tasks.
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
    final List<ScheduledTask> createdTasks = <ScheduledTask>[];
    final List<Map<String, dynamic>> treatmentRows = <Map<String, dynamic>>[];
    final List<Map<String, dynamic>> historyRows = <Map<String, dynamic>>[];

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
      createdTasks.add(task);
      treatmentRows.add({
        'monitor_mac': task.hiveId,
        'category': task.category,
        'treatment_type': task.title,
        'scheduled_date': dateIso,
        'is_completed': false,
        'notes': task.description,
      });
      historyRows.add({
        'monitor_mac': hive.id,
        'event_type': 'feladat_utemezes',
        'description': 'Teendő ütemezve ($dateIso): $cleanTitle',
      });
    }

    if (added > 0) {
      postBatchToSupabase('treatments', treatmentRows).then((insertedList) {
        if (insertedList != null) {
          for (
            int i = 0;
            i < insertedList.length && i < createdTasks.length;
            i++
          ) {
            final int? newId = (insertedList[i]['id'] as num?)?.toInt();
            if (newId != null && createdTasks[i].dbId == null) {
              createdTasks[i].dbId = newId;
            }
          }
          saveHivesBoxesLocally();
        }
      });
      postBatchToSupabase('history_logs', historyRows);
      saveHivesBoxesLocally();
      notifyHiveChanged();
    }
    return added;
  }
}
