// In-app emergency alert evaluation, notification dispatch (via NTFY),
// urgent check acknowledgement, and daily task popup tracking for HiveRepository.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../hive_model.dart';
import 'alarm_sound_service.dart';
import 'hive_repository.dart';
import 'ntfy_service.dart';

/// Represents an in-app alert event (e.g., hive tilt, storm/freeze, pump
/// emergency interlock, or HANS quarantine).
class AppAlertEvent {
  /// Unique identifier used to deduplicate and acknowledge alerts.
  final String id;

  /// Logical alert category (e.g., `'hive_tilt'`, `'pump_emergency'`, `'hans_acoustic'`).
  final String category;

  /// Short alert headline displayed in the UI.
  final String title;

  /// Detailed alert description and recommended response instructions.
  final String message;

  /// Optional MAC/ID of the affected hive.
  final String? hiveId;

  /// Optional display name of the affected hive.
  final String? hiveName;

  /// Local timestamp when the alert event was created.
  final DateTime createdAt;

  /// Optional override for severity level presentation.
  final String? forcedLevel;

  /// Whether this alert was triggered as a manual test (bypasses acknowledgement suppression).
  final bool isTest;

  /// Creates an [AppAlertEvent] instance.
  const AppAlertEvent({
    required this.id,
    required this.category,
    required this.title,
    required this.message,
    this.hiveId,
    this.hiveName,
    required this.createdAt,
    this.forcedLevel,
    this.isTest = false,
  });
}

/// Notification, emergency alerting, and alert acknowledgement helpers on [HiveRepository].
extension HiveNotificationsExtension on HiveRepository {
  /// Sends an NTFY push notification over channels configured in Supabase.
  ///
  /// Low priorities (`<= 3`) are used for daily summaries, tasks, and statistics.
  /// High/critical priorities (`>= 4`) are used for immediate emergency alerts.
  /// When [targetChannel] is omitted, publishes to all enabled configured channels.
  Future<void> sendNtfyNotification(
    String message, {
    String title = 'Szirup Rendszer',
    int priority = 3,
    dynamic tags,
    NtfySiteChannel? targetChannel,
  }) async {
    try {
      final ntfy = NtfyService.instance;
      if (ntfy.channels.isEmpty) {
        await ntfy.init();
      }
      final String? tagStr = tags == null
          ? null
          : (tags is List ? tags.join(',') : tags.toString());

      final List<NtfySiteChannel> targets = targetChannel != null
          ? [targetChannel]
          : ntfy.channels.where((c) => c.enabled).toList();

      if (targets.isNotEmpty) {
        for (final ch in targets) {
          await ntfy.publishNotification(
            message: message,
            title: title,
            priority: priority,
            tags: tagStr,
            targetChannel: ch,
          );
        }
      }
      // SEC-APP-01: No hardcoded public ntfy.sh fallback topic (fail-closed if no private channel is configured).
    } catch (e) {
      debugPrint('Ntfy küldési hiba: $e');
    }
  }

  /// Returns the `YYYY-MM-DD` key for the given date (or today) used to track
  /// whether the tomorrow-tasks popup has already been displayed.
  String todayPopupKey([DateTime? now]) {
    final d = now ?? DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  /// Returns `true` if the tomorrow-tasks summary popup has not yet been shown
  /// today and there are grouped tasks scheduled for tomorrow.
  bool shouldAutoShowTomorrowPopup([DateTime? now]) {
    final String todayKey = todayPopupKey(now);
    if (lastTomorrowPopupDay == todayKey) return false;
    return getTomorrowGroupedTasks(now: now).isNotEmpty;
  }

  /// Records that the tomorrow-tasks popup has been shown today and persists
  /// the day key to [SharedPreferences].
  Future<void> markTomorrowPopupShownToday([DateTime? now]) async {
    final String todayKey = todayPopupKey(now);
    lastTomorrowPopupDay = todayKey;
    try {
      final prefs = await getPrefs();
      await prefs.setString('last_tomorrow_popup_day', todayKey);
    } catch (_) {}
  }

  /// Queues or updates an in-app emergency alert and notifies listeners.
  ///
  /// Non-test alerts whose [id] is already in [ackKeys] are suppressed.
  /// Active alerts are inserted at index 0 so the newest alert surfaces first.
  void triggerEmergencyAlert({
    required String id,
    required String category,
    required String title,
    required String message,
    String? hiveId,
    String? hiveName,
    bool isTest = false,
  }) {
    if (!isTest && ackKeys.contains(id)) return;
    final existingIdx = pendingAppAlerts.indexWhere((a) => a.id == id);
    final event = AppAlertEvent(
      id: id,
      category: category,
      title: title,
      message: message,
      hiveId: hiveId,
      hiveName: hiveName,
      createdAt: DateTime.now(),
      isTest: isTest,
    );
    if (existingIdx >= 0) {
      pendingAppAlerts[existingIdx] = event;
    } else {
      pendingAppAlerts.insert(0, event);
    }
    notifyHiveChanged();
  }

  /// Marks [alertId] as acknowledged, removes it from [pendingAppAlerts],
  /// stops any active emergency siren when no alerts remain, and notifies listeners.
  void acknowledgeAlert(String alertId) {
    ackKeys.add(alertId);
    pendingAppAlerts.removeWhere((a) => a.id == alertId);
    if (pendingAppAlerts.isEmpty && AlarmSoundService.instance.isSirenActive) {
      unawaited(AlarmSoundService.instance.stopSiren());
    }
    notifyHiveChanged();
  }

  // Tracks the last processed BLE motion sequence / timestamp per hive MAC to
  // deduplicate multi-packet 380 ms BLE bursts while catching every new lift.
  static final Map<String, int> _lastWrongMoveSeqByMac = <String, int>{};
  static final Map<String, DateTime> _lastWrongMoveAtByMac =
      <String, DateTime>{};

  /// Whether at least one hive in the apiary is currently marked for pastoral migration.
  bool get hasAnyHiveSelectedForMigration =>
      hives.any((h) => h.isSelectedForMigration);

  /// Count of hives currently marked for pastoral migration.
  int get selectedForMigrationCount =>
      hives.where((h) => h.isSelectedForMigration).length;

  /// Evaluates a physical hive movement event received via BLE (`0xBEE7` / GATT)
  /// during pastoral migration loading.
  ///
  /// If at least one hive in the apiary is marked for migration (`isSelectedForMigration`)
  /// and a DIFFERENT, non-selected hive ([hiveMacOrId]) is moved, immediately starts
  /// the full-volume emergency siren + vibration and pushes a critical `"stay here"` alert.
  /// Returns `true` if the wrong-hive siren was triggered.
  bool handleDetectedHiveMovement({
    required String hiveMacOrId,
    double? tiltDeg,
    int? eventSeq,
    String source = 'BLE monitor',
    bool isTest = false,
  }) {
    final String cleanId = hiveMacOrId.trim();
    if (cleanId.isEmpty) return false;
    final String upperId = cleanId.toUpperCase();

    HiveData? movedHive = getHiveById(cleanId) ?? getHiveById(upperId);
    movedHive ??= hives.cast<HiveData?>().firstWhere(
      (h) => h != null && h.id.trim().toUpperCase() == upperId,
      orElse: () => null,
    );
    if (movedHive == null) return false;

    // Only guard when pastoral migration selection is active on at least one hive,
    // and the moved hive itself is NOT selected for migration.
    if (!hasAnyHiveSelectedForMigration || movedHive.isSelectedForMigration) {
      return false;
    }

    final DateTime now = DateTime.now();
    if (!isTest) {
      if (eventSeq != null &&
          eventSeq > 0 &&
          _lastWrongMoveSeqByMac[upperId] == eventSeq) {
        return false;
      }
      final DateTime? prevAt = _lastWrongMoveAtByMac[upperId];
      if (prevAt != null && now.difference(prevAt).inSeconds < 6) {
        final bool alreadyQueued = pendingAppAlerts.any(
          (a) =>
              a.category == 'wrong_hive_migration' &&
              a.hiveId?.toUpperCase() == upperId,
        );
        if (alreadyQueued) return false;
      }
      if (eventSeq != null && eventSeq > 0) {
        _lastWrongMoveSeqByMac[upperId] = eventSeq;
      }
      _lastWrongMoveAtByMac[upperId] = now;
    }

    final int selectedCount = selectedForMigrationCount;
    final String tiltInfo = (tiltDeg != null && tiltDeg > 0.5)
        ? ' • dőlés: ${tiltDeg.toStringAsFixed(1)}°'
        : '';

    // Immediately start screaming on the native alarm audio channel + vibration
    // even if the user is currently on a sub-screen or bottom sheet.
    unawaited(AlarmSoundService.instance.startContinuousSiren());

    triggerEmergencyAlert(
      id: 'WRONG_MIGRATION_${movedHive.id}_${now.millisecondsSinceEpoch}',
      category: 'wrong_hive_migration',
      hiveId: movedHive.id,
      hiveName: movedHive.name,
      title: '🛑 ÁLLJ! EZ A KAPTÁR ITT MARAD!',
      message:
          'A(z) ${movedHive.name} (${movedHive.id}) megmozdult ($source$tiltInfo), '
          'pedig NINCS kijelölve vándorlásra!\n\n'
          'TEDD VISSZA A HELYÉRE! Ez a család helyben marad! '
          '(Jelenleg $selectedCount db másik kaptár van kijelölve vándorlásra.)',
      isTest: isTest,
    );

    if (!isTest) {
      logHistoryEvent(
        movedHive.id,
        'vandorlas_teves_mozditas',
        'Vándorlási figyelmeztetés: nem kijelölt kaptár megmozdítva ($source$tiltInfo)!',
      );
    }
    return true;
  }

  /// Builds a snapshot signature of a hive's critical telemetry so dismissed
  /// urgent checks reappear automatically if sensor values or status change.
  static String urgentCheckSignature(HiveData h) =>
      '${h.status}|${h.temp.toStringAsFixed(1)}|${h.weight.toStringAsFixed(1)}|${h.zcr.toStringAsFixed(0)}';

  /// Returns `true` if the urgent check for [targetHive] was already dismissed
  /// for its current telemetry signature.
  bool isUrgentHiveCheckDismissed(HiveData targetHive) {
    final HiveData h = canonicalHive(targetHive);
    return urgentSigs[h.id] == urgentCheckSignature(h);
  }

  /// Manually marks the "Immediate brood inspection & colony rescue" task as
  /// completed/acknowledged for [targetHive].
  ///
  /// Clears non-quarantined red/flashing-red statuses on the hive and its boxes,
  /// stores the dismissal signature in [SharedPreferences], and logs the event.
  Future<void> acknowledgeUrgentHiveCheck(HiveData targetHive) async {
    final HiveData h = canonicalHive(targetHive);
    // Restore green status only if the hive is not under official quarantine.
    if (!h.isQuarantined && (h.status == 'red' || h.status == 'flashing_red')) {
      h.status = 'green';
      targetHive.status = 'green';
      for (final b in h.boxes) {
        if (!b.isQuarantined &&
            (b.status == 'red' || b.status == 'flashing_red')) {
          b.status = 'green';
        }
      }
    }
    urgentSigs[h.id] = urgentCheckSignature(h);
    try {
      final prefs = await getPrefs();
      await prefs.setString('dismissed_urgent_checks', jsonEncode(urgentSigs));
    } catch (_) {}

    updateHive(
      h,
      historyEventType: 'feszekvizsgalat_kesz',
      historyDescription: 'Azonnali fészekvizsgálat & családmentés kézzel készre jelentve (nyugtázva).',
    );
  }

  /// Triggers an immediate emergency alert when a hive tilts or tips over.
  ///
  /// For live events (`isTest == false`), sets the hive status to `'flashing_red'`,
  /// logs a history entry, dispatches a priority-5 NTFY alert, and persists locally
  /// before raising the in-app alert banner.
  void triggerHiveTiltEmergency(
    HiveData targetHive, {
    double tiltDegrees = 48.0,
    bool isTest = false,
  }) {
    final hive = canonicalHive(targetHive);
    final String alertId = isTest
        ? 'TEST_TILT_${DateTime.now().millisecondsSinceEpoch}'
        : 'TILT_${hive.id}';
    if (!isTest) {
      hive.status = 'flashing_red';
      hive.updatedAt = DateTime.now().toUtc();
      logHistoryEvent(
        hive.id,
        'kaptar_borulas_veszjelzes',
        '🚨 KAPTÁR BORULÁS / DŐLÉS ÉSZLELVE: ${hive.name} (${tiltDegrees.toStringAsFixed(0)}° elmozdulás)!',
      );
      sendNtfyNotification(
        'VÉSZHELYZET! A(z) ${hive.name} (${hive.id}) kaptár felborult vagy veszélyesen megdőlt (${tiltDegrees.toStringAsFixed(0)}°)! Azonnali helyszíni beavatkozás szükséges!',
        title: '🚨 KAPTÁR BORULÁS: ${hive.name}',
        priority: 5,
        tags: 'rotating_light,warning,sos',
      );
      saveHivesBoxesLocally();
    }
    triggerEmergencyAlert(
      id: alertId,
      category: 'hive_tilt',
      title: isTest
          ? '🚨 BORULÁS TESZT: ${hive.name}'
          : '🚨 KAPTÁR BORULÁS / DŐLÉS: ${hive.name}',
      message:
          'A(z) ${hive.name} szenzora kritikus dőlést (${tiltDegrees.toStringAsFixed(0)}°) jelzett!\n\n'
          'Ellenőrizd azonnal a telephelyet (vihar, vadkár, állvány süllyedés vagy illetéktelen bolygatás)!',
      hiveId: hive.id,
      hiveName: hive.name,
      isTest: isTest,
    );
  }

  /// Evaluates live apiary-wide emergency conditions (syrup pump interlock,
  /// waterer interlock/freeze risk, and HANS quarantine) and reconciles [pendingAppAlerts].
  ///
  /// Clears stale acknowledgements and resolved non-test alerts automatically so
  /// recurring conditions can trigger fresh alerts. Set [notify] to `true` to
  /// notify UI listeners when the alert list changes.
  void evaluateLiveEmergencies({bool notify = false}) {
    final Set<String> activeConditionIds = <String>{};
    bool changed = false;

    // 1. Check syrup pump safety interlock / blinking-red fault.
    if (syrupPump.isPumpInterlocked || syrupPump.status == 'blinking_red') {
      const String id = 'PUMP_INTERLOCK';
      activeConditionIds.add(id);
      if (!ackKeys.contains(id) && !pendingAppAlerts.any((a) => a.id == id)) {
        pendingAppAlerts.add(
          AppAlertEvent(
            id: id,
            category: 'pump_emergency',
            title: '🚨 SZIRUPSZIVATTYÚ VÉSZLEÁLLÍTÁS!',
            message: syrupPump.emergencyStopReason ?? 'A szivattyú szintemelkedési hiba (csőtörés / dugulás / üres tartály) miatt villogó piros reteszre állt!',
            createdAt: DateTime.now(),
          ),
        );
        changed = true;
      }
    }

    // 2. Check waterer interlock or freezing temperature threshold (<= 1.0 °C).
    if (waterer.isInterlocked || waterer.waterTemp <= 1.0) {
      const String id = 'WATERER_EMERGENCY';
      activeConditionIds.add(id);
      if (!ackKeys.contains(id) && !pendingAppAlerts.any((a) => a.id == id)) {
        pendingAppAlerts.add(
          AppAlertEvent(
            id: id,
            category: 'storm_freeze',
            title: waterer.waterTemp <= 1.0
                ? '❄️ ITATÓ FAGYVESZÉLY (${waterer.waterTemp.toStringAsFixed(1)} °C)!'
                : '🚨 VÍZADAGOLÓ VÉSZLEÁLLÍTÁS!',
            message:
                waterer.emergencyStopReason ??
                'Kritikus állapot az itatónál (${waterer.waterTemp.toStringAsFixed(1)} °C, szint: ${waterer.waterLevel.toInt()}%).',
            createdAt: DateTime.now(),
          ),
        );
        changed = true;
      }
    }

    // 3. Check all hives for active HANS (AFB) quarantine.
    for (final h in rawHives) {
      if (h.isQuarantined) {
        final String id = 'HANS_${h.id}';
        activeConditionIds.add(id);
        if (!ackKeys.contains(id) && !pendingAppAlerts.any((a) => a.id == id)) {
          pendingAppAlerts.add(
            AppAlertEvent(
              id: id,
              category: 'hans_acoustic',
              title: '🔥 HANS-ZÁRLAT AKTÍV: ${h.name}',
              message:
                  'A(z) ${h.name} teljes tornya hatósági zárlat alatt áll (Nyúlós költésrothadás). Semmilyen fiók vagy keret nem vihető át máshova!',
              hiveId: h.id,
              hiveName: h.name,
              createdAt: DateTime.now(),
            ),
          );
          changed = true;
        }
      }
    }

    // Remove acknowledgements and active alerts for conditions that are no longer present.
    ackKeys.removeWhere(
      (ackId) =>
          (ackId == 'PUMP_INTERLOCK' ||
              ackId == 'WATERER_EMERGENCY' ||
              ackId.startsWith('HANS_')) &&
          !activeConditionIds.contains(ackId),
    );
    final int beforeLen = pendingAppAlerts.length;
    pendingAppAlerts.removeWhere(
      (a) =>
          !a.isTest &&
          (a.id == 'PUMP_INTERLOCK' ||
              a.id == 'WATERER_EMERGENCY' ||
              a.id.startsWith('HANS_')) &&
          !activeConditionIds.contains(a.id),
    );
    if (pendingAppAlerts.length != beforeLen) {
      changed = true;
    }

    if (changed && notify) {
      notifyHiveChanged();
    }
  }
}
