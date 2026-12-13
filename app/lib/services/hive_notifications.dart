import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../hive_model.dart';
import 'hive_repository.dart';
import 'ntfy_service.dart';

/// Alkalmazáson belüli riasztási esemény (borulás, vihar/fagy, szivattyú vészretesz, zárlat stb.).
class AppAlertEvent {
  final String id;
  final String category;
  final String title;
  final String message;
  final String? hiveId;
  final String? hiveName;
  final DateTime createdAt;
  final String? forcedLevel;
  final bool isTest;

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

extension HiveNotificationsExtension on HiveRepository {
  /// NTFY értesítés küldése a Supabase-ből behúzott csatornákon.
  /// Alacsony prioritás (<= 3): napi összefoglalók / teendők / statisztika.
  /// Magas / kritikus prioritás (>= 4): azonnali riasztások.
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
        return;
      }

      final url = Uri.parse('https://ntfy.sh/KB_Teszt_20260813_666');
      final headers = <String, String>{
        'Title': title,
        'Priority': priority.toString(),
      };
      if (tagStr != null && tagStr.isNotEmpty) {
        headers['Tags'] = tagStr;
      }
      await http
          .post(url, headers: headers, body: message)
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('Ntfy küldési hiba: $e');
    }
  }

  String todayPopupKey([DateTime? now]) {
    final d = now ?? DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  bool shouldAutoShowTomorrowPopup([DateTime? now]) {
    final String todayKey = todayPopupKey(now);
    if (lastTomorrowPopupDay == todayKey) return false;
    return getTomorrowGroupedTasks(now: now).isNotEmpty;
  }

  Future<void> markTomorrowPopupShownToday([DateTime? now]) async {
    final String todayKey = todayPopupKey(now);
    lastTomorrowPopupDay = todayKey;
    try {
      final prefs = await getPrefs();
      await prefs.setString('last_tomorrow_popup_day', todayKey);
    } catch (_) {}
  }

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

  void acknowledgeAlert(String alertId) {
    ackKeys.add(alertId);
    pendingAppAlerts.removeWhere((a) => a.id == alertId);
    notifyHiveChanged();
  }

  static String urgentCheckSignature(HiveData h) =>
      '${h.status}|${h.temp.toStringAsFixed(1)}|${h.weight.toStringAsFixed(1)}|${h.zcr.toStringAsFixed(0)}';

  bool isUrgentHiveCheckDismissed(HiveData targetHive) {
    final HiveData h = canonicalHive(targetHive);
    return urgentSigs[h.id] == urgentCheckSignature(h);
  }

  /// Az "Azonnali fészekvizsgálat & Családmentés" teendő kézi készre jelentése / nyugtázása.
  Future<void> acknowledgeUrgentHiveCheck(HiveData targetHive) async {
    final HiveData h = canonicalHive(targetHive);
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

  /// Kaptár borulás / felborulás azonnali vészriasztás kiváltása.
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

  /// Élő telephelyi vészhelyzetek automatikus kiértékelése.
  void evaluateLiveEmergencies({bool notify = false}) {
    final Set<String> activeConditionIds = <String>{};
    bool changed = false;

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
