// Beekeeping workflow template, step definition, and active per-hive state engine.
// Models database-backed workflow definitions (`workflow_templates`, `workflow_steps`,
// `hive_workflows`), provides built-in offline defaults for queen replacement, queen rearing,
// Varroa treatments, and hardware timers, and materializes ScheduledTask plans.

import '../hive_model.dart';

/// Workflow template persisted in the database (`public.workflow_templates`).
class WorkflowTemplate {
  /// Unique machine identifier for this workflow (e.g., `'anyasitas'`, `'oxalsav_sorozat'`).
  final String code;

  /// Localized human-readable display name.
  String name;

  /// Workflow category: `'anyasitas' | 'anyaneveles' | 'atkairtas' | 'tartozek_idozito' | 'egyeb'`.
  String category;

  /// Execution model: `'sequential' | 'schedule_plan' | 'timer_rule'`.
  String mode;

  /// Detailed description of the protocol or timer rule.
  String description;

  /// Whether this workflow template is enabled for selection in the UI.
  bool isActive;

  /// Display ordering index (ascending).
  int sortOrder;

  /// Creates a [WorkflowTemplate].
  WorkflowTemplate({
    required this.code,
    required this.name,
    this.category = 'kezeles',
    this.mode = 'schedule_plan',
    this.description = '',
    this.isActive = true,
    this.sortOrder = 0,
  });

  /// Constructs a [WorkflowTemplate] from a Supabase/JSON row map.
  factory WorkflowTemplate.fromJson(Map<String, dynamic> json) {
    return WorkflowTemplate(
      code: (json['code'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      category: (json['category'] ?? 'kezeles').toString().trim(),
      mode: (json['mode'] ?? 'schedule_plan').toString().trim(),
      description: (json['description'] ?? '').toString(),
      isActive: (json['is_active'] as bool?) ?? true,
      sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
    );
  }

  /// Serializes this template to a Supabase-compatible JSON map.
  Map<String, dynamic> toJson() => {
    'code': code,
    'name': name,
    'category': category,
    'mode': mode,
    'description': description,
    'is_active': isActive,
    'sort_order': sortOrder,
  };
}

/// Workflow step definition and timing rule persisted in the database (`public.workflow_steps`).
class WorkflowStepDef {
  /// Optional database primary key (`id`).
  int? dbId;

  /// Foreign-key workflow template code (`workflow_code`).
  final String workflowCode;

  /// 1-based ordinal position within the workflow.
  int stepOrder;

  /// Stable machine key identifying this step (e.g., `'introduced_cage'`).
  String stepKey;

  /// Localized step title displayed on task cards and action prompts.
  String title;

  /// Detailed instructions for completing this step.
  String description;

  /// Localized label for the completion action button.
  String buttonLabel;

  /// Offset in hours from the workflow start / reference time until this step is due.
  int delayHours;

  /// Minimum gap in hours before transitioning to the subsequent step (if applicable).
  int stepGapHours;

  /// Expected active duration of the step in hours.
  int durationHours;

  /// Optional preferred local hour of day (0..23) when scheduling multi-day steps (`delayHours >= 24`).
  int? preferredHour;

  /// If `true`, marks this step completed immediately when the workflow plan is started.
  bool autoCompleteOnStart;

  /// Quiet/lockout period in hours during which the hive should not be disturbed.
  int lockHours;

  /// Optional acoustic monitoring cadence in minutes while this step is active.
  int? acousticIntervalMin;

  /// Optional hive status badge override while on this step (e.g., `'red'`, `'green'`).
  String? statusEffect;

  /// Optional UI urgency override (e.g., `'flashing_orange'`, `'flashing_red'`).
  String? urgencyOverride;

  /// Creates a [WorkflowStepDef].
  WorkflowStepDef({
    this.dbId,
    required this.workflowCode,
    required this.stepOrder,
    required this.stepKey,
    required this.title,
    this.description = '',
    this.buttonLabel = 'Feladat készre jelentése',
    this.delayHours = 0,
    this.stepGapHours = 0,
    this.durationHours = 0,
    this.preferredHour,
    this.autoCompleteOnStart = false,
    this.lockHours = 0,
    this.acousticIntervalMin,
    this.statusEffect,
    this.urgencyOverride,
  });

  /// Returns a localized human-readable delay label derived from [delayHours].
  String get formattedDelayLabel {
    if (delayHours <= 0) return 'Azonnal (0. nap)';
    if (delayHours % 24 == 0) {
      final int days = delayHours ~/ 24;
      return '$days nap ($delayHours óra)';
    }
    if (delayHours > 24) {
      final int d = delayHours ~/ 24;
      final int remH = delayHours % 24;
      return '$d nap $remH óra ($delayHours óra)';
    }
    return '$delayHours óra';
  }

  /// Computes the scheduled due [DateTime] relative to [referenceTime].
  ///
  /// When [preferredHour] is set and [delayHours] is at least 24 hours, snaps the resulting
  /// date to that local hour at `:00` minutes so reminders appear at a predictable time of day.
  DateTime computeDueDate(DateTime referenceTime) {
    final DateTime raw = referenceTime.add(Duration(hours: delayHours));
    if (preferredHour != null && delayHours >= 24) {
      return DateTime(
        raw.year,
        raw.month,
        raw.day,
        preferredHour!.clamp(0, 23),
        0,
      );
    }
    return raw;
  }

  /// Constructs a [WorkflowStepDef] from a Supabase/JSON row map.
  factory WorkflowStepDef.fromJson(Map<String, dynamic> json) {
    return WorkflowStepDef(
      dbId: (json['id'] as num?)?.toInt(),
      workflowCode: (json['workflow_code'] ?? '').toString().trim(),
      stepOrder: (json['step_order'] as num?)?.toInt() ?? 1,
      stepKey: (json['step_key'] ?? 'step_1').toString().trim(),
      title: (json['title'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      buttonLabel: (json['button_label'] ?? '').toString(),
      delayHours: (json['delay_hours'] as num?)?.toInt() ?? 0,
      stepGapHours: (json['step_gap_hours'] as num?)?.toInt() ?? 0,
      durationHours: (json['duration_hours'] as num?)?.toInt() ?? 0,
      preferredHour: (json['preferred_hour'] as num?)?.toInt(),
      autoCompleteOnStart: (json['auto_complete_on_start'] as bool?) ?? false,
      lockHours: (json['lock_hours'] as num?)?.toInt() ?? 0,
      acousticIntervalMin: (json['acoustic_interval_min'] as num?)?.toInt(),
      statusEffect: json['status_effect']?.toString(),
      urgencyOverride: json['urgency_override']?.toString(),
    );
  }

  /// Serializes this step definition to a Supabase-compatible JSON map.
  ///
  /// Omit `id` by setting [includeId] to `false` when inserting new rows.
  Map<String, dynamic> toJson({bool includeId = true}) => {
    if (includeId && dbId != null) 'id': dbId,
    'workflow_code': workflowCode,
    'step_order': stepOrder,
    'step_key': stepKey,
    'title': title,
    'description': description,
    'button_label': buttonLabel,
    'delay_hours': delayHours,
    'step_gap_hours': stepGapHours,
    'duration_hours': durationHours,
    'preferred_hour': preferredHour,
    'auto_complete_on_start': autoCompleteOnStart,
    'lock_hours': lockHours,
    'acoustic_interval_min': acousticIntervalMin,
    'status_effect': statusEffect,
    'urgency_override': urgencyOverride,
  };
}

/// Active sequential workflow state for a specific hive (`public.hive_workflows`).
class HiveWorkflowState {
  /// Optional database primary key (`id`).
  int? dbId;

  /// MAC address identifying the hive monitor.
  final String monitorMac;

  /// Workflow template code currently executing on this hive.
  final String workflowCode;

  /// Current 1-based step ordinal.
  int currentStepOrder;

  /// Current step machine key.
  String stepKey;

  /// Local timestamp when the workflow instance started.
  DateTime startedAt;

  /// Local timestamp when the current step began.
  DateTime stepStartedAt;

  /// Optional local due timestamp for the active step.
  DateTime? dueAt;

  /// Whether the workflow has reached completion.
  bool isCompleted;

  /// Arbitrary workflow context payload (e.g., queen ID, notes, counters).
  Map<String, dynamic> metadata;

  /// Creates a [HiveWorkflowState], defaulting timestamps to `DateTime.now()`.
  HiveWorkflowState({
    this.dbId,
    required this.monitorMac,
    required this.workflowCode,
    required this.currentStepOrder,
    required this.stepKey,
    DateTime? startedAt,
    DateTime? stepStartedAt,
    this.dueAt,
    this.isCompleted = false,
    Map<String, dynamic>? metadata,
  }) : startedAt = startedAt ?? DateTime.now(),
       stepStartedAt = stepStartedAt ?? DateTime.now(),
       metadata = metadata ?? <String, dynamic>{};

  /// Constructs a [HiveWorkflowState] from a Supabase/JSON row map, converting UTC timestamps to local time.
  factory HiveWorkflowState.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> parsedMeta = <String, dynamic>{};
    if (json['metadata'] is Map) {
      parsedMeta = Map<String, dynamic>.from(json['metadata'] as Map);
    }
    return HiveWorkflowState(
      dbId: (json['id'] as num?)?.toInt(),
      monitorMac: (json['monitor_mac'] ?? '').toString().trim(),
      workflowCode: (json['workflow_code'] ?? '').toString().trim(),
      currentStepOrder: (json['current_step_order'] as num?)?.toInt() ?? 1,
      stepKey: (json['step_key'] ?? '').toString().trim(),
      startedAt:
          DateTime.tryParse((json['started_at'] ?? '').toString())?.toLocal() ??
          DateTime.now(),
      stepStartedAt:
          DateTime.tryParse(
            (json['step_started_at'] ?? '').toString(),
          )?.toLocal() ??
          DateTime.now(),
      dueAt: json['due_at'] != null
          ? DateTime.tryParse(json['due_at'].toString())?.toLocal()
          : null,
      isCompleted: (json['is_completed'] as bool?) ?? false,
      metadata: parsedMeta,
    );
  }

  /// Serializes this workflow state to JSON with UTC ISO-8601 timestamps for Supabase persistence.
  Map<String, dynamic> toJson({bool includeId = true}) => {
    if (includeId && dbId != null) 'id': dbId,
    'monitor_mac': monitorMac,
    'workflow_code': workflowCode,
    'current_step_order': currentStepOrder,
    'step_key': stepKey,
    'started_at': startedAt.toUtc().toIso8601String(),
    'step_started_at': stepStartedAt.toUtc().toIso8601String(),
    'due_at': dueAt?.toUtc().toIso8601String(),
    'is_completed': isCompleted,
    'metadata': metadata,
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  };
}

/// Built-in default workflow definitions (offline / first-launch fallback that is
/// automatically refreshed from Supabase `workflow_templates` and `workflow_steps` on sync).
class DefaultBeeWorkflows {
  /// Returns the default catalog of beekeeping [WorkflowTemplate] entries.
  static List<WorkflowTemplate> createDefaultTemplates() => [
    WorkflowTemplate(
      code: 'anyasitas',
      name: 'Anyacsere & Szoktatós/Kirágós Anyásítás',
      category: 'anyasitas',
      mode: 'sequential',
      description:
          'Lépésről lépésre vezérelt anyacsere: régi anya elvétele -> zárt kalitkás szoktatás -> kirágósra nyitás + nyugalmi lakat -> petézés ellenőrzése.',
      sortOrder: 10,
    ),
    WorkflowTemplate(
      code: 'alcas_mesterterv',
      name: 'Álcás Anyanevelési Mesterterv (Átlárvázás)',
      category: 'anyaneveles',
      mode: 'schedule_plan',
      description:
          'Klasszikus 1 napos álcás (átlárvázásos) anyanevelési ütemterv: dajka előkészítés, álcázás, elfogadás, fedés, zárkázás, kelés, pároztatás és petézés kontroll.',
      sortOrder: 20,
    ),
    WorkflowTemplate(
      code: 'petes_mesterterv',
      name: 'Petés Anyanevelési Mesterterv',
      category: 'anyaneveles',
      mode: 'schedule_plan',
      description:
          'Zsidei-féle petés anyanevelési ütemterv a tenyészlép behelyezésétől a pároztatók ellenőrzéséig.',
      sortOrder: 30,
    ),
    WorkflowTemplate(
      code: 'demaree_szaporitas',
      name: 'Demaree Szaporítás & Fészekmegosztás',
      category: 'anyaneveles',
      mode: 'schedule_plan',
      description:
          'Szaporítás és rajzásgátlás Demaree-módszerrel: alsó fészek anyarács alatt az anyával, legfelső fiók fészekként fiasítással.',
      sortOrder: 35,
    ),
    WorkflowTemplate(
      code: 'grumpy_cat',
      name: 'Grumpy Cat – Zárt/Kirágós Anyásítási Protokoll',
      category: 'anyasitas',
      mode: 'schedule_plan',
      description: 'Fokozott nyugalmú anyásítási ütemterv (0., 1., 3., 8. nap).',
      sortOrder: 40,
    ),
    WorkflowTemplate(
      code: 'oxalsav_sorozat',
      name: 'Anyazárkázás + 3–4× Oxálsavas Sorozatszublimálás',
      category: 'atkairtas',
      mode: 'schedule_plan',
      description:
          '4 napos közökkel 4× szublimálás, minden kör előtt hullám-rögzítéssel, majd +3–4, +7–10 és +14–21 napos záró kontrollokkal.',
      sortOrder: 50,
    ),
    WorkflowTemplate(
      code: 'oxalsav_egyszeri',
      name: 'Oxálsavas Szublimálás (Egyszeri / Rövid)',
      category: 'atkairtas',
      mode: 'schedule_plan',
      description:
          'Egyszeri szublimálás + gyors jelzés (+3 nap), fő utó-kontroll (+8 nap) és maradék ellenőrzés (+14 nap).',
      sortOrder: 60,
    ),
    WorkflowTemplate(
      code: 'oxalsav_csurgatas',
      name: 'Oxálsavas Záró Csurgatás (Fiasításmentes)',
      category: 'atkairtas',
      mode: 'schedule_plan',
      description:
          'Késő őszi/téli fiasításmentes záró csurgatás + első ellenőrzés (+7 nap) és fő lezáró hullásszámolás (+17 nap).',
      sortOrder: 65,
    ),
    WorkflowTemplate(
      code: 'hangyasav',
      name: 'Hangyasavas Atkairtó Kezelés & Kontroll',
      category: 'atkairtas',
      mode: 'schedule_plan',
      description:
          'Hangyasavas párologtatás +3/+7 napos rész-ellenőrzéssel, eltávolítással (+10 nap), fő utó-kontrollal (+18 nap) és opcionális mintavétellel (+27 nap).',
      sortOrder: 70,
    ),
    WorkflowTemplate(
      code: 'tarto_hordozo',
      name: 'Tartós Hordozós Atkairtó Csík (6 hét)',
      category: 'atkairtas',
      mode: 'schedule_plan',
      description:
          'Tartós hordozó +7/+14 napos köztes kontrollal, eltávolítással (+42 nap) és záró hullás-ellenőrzéssel (+50 nap).',
      sortOrder: 80,
    ),
    WorkflowTemplate(
      code: 'hereskeret',
      name: 'Heréskeret Biológiai Atkagyérítés',
      category: 'atkairtas',
      mode: 'schedule_plan',
      description:
          'Építtető keret behelyezése, petézés, fedés és kritikus kivágás a herék kelése előtt.',
      sortOrder: 90,
    ),
    WorkflowTemplate(
      code: 'felerosites_mesterterv',
      name: 'Selejt Család Hasznosítása / Felerősítés',
      category: 'egyeb',
      mode: 'schedule_plan',
      description:
          'Fias keretek és dajkaméhek átcsoportosítása gyengébb családok erősítéséhez.',
      sortOrder: 100,
    ),
    WorkflowTemplate(
      code: 'szoktetes_24h',
      name: 'Méhszöktető Leürítési Időzítő',
      category: 'tartozek_idozito',
      mode: 'timer_rule',
      description:
          'Méhszöktető behelyezése után másnap reggelre (napkelte + 1 óra) szökteti le a méheket a mézterekből.',
      sortOrder: 110,
    ),
    WorkflowTemplate(
      code: 'varroa_aljdeszka',
      name: 'Atkavizsgáló Aljdeszka Kontroll Időzítő',
      category: 'tartozek_idozito',
      mode: 'timer_rule',
      description:
          'Betolt aljdeszka leolvasási ideje (alapból 72 óra = 3 nap).',
      sortOrder: 120,
    ),
    WorkflowTemplate(
      code: 'pollengyujto_urites',
      name: 'Virágporgyűjtő Tálca Ürítési Időzítő',
      category: 'tartozek_idozito',
      mode: 'timer_rule',
      description:
          'Aktív virágporgyűjtő ürítési gyakorisága (alapból 24 óra).',
      sortOrder: 130,
    ),
  ];

  /// Returns the default [WorkflowStepDef] timing steps for all built-in templates.
  static List<WorkflowStepDef> createDefaultSteps() => [
    // 1. QUEEN REPLACEMENT & INTRODUCTION (SEQUENTIAL)
    WorkflowStepDef(
      workflowCode: 'anyasitas',
      stepOrder: 1,
      stepKey: 'needs_replacement',
      title: 'Régi méhanya eltávolítása',
      description:
          'A család anyacserére lett kijelölve. Keresd meg és távolítsd el a régi anyát!',
      buttonLabel: 'Anya eltávolítva',
      delayHours: 0,
      statusEffect: 'red',
      urgencyOverride: 'red',
    ),
    WorkflowStepDef(
      workflowCode: 'anyasitas',
      stepOrder: 2,
      stepKey: 'queen_removed',
      title: 'Új méhanya beadása zárt kalitkában (Szoktatós)',
      description:
          'A család anyátlan. Válassz vagy regisztrálj új anyát, és helyezd be zárt szoktató kalitkában!',
      buttonLabel: 'Új anya kiválasztása & beadása',
      delayHours: 0,
      statusEffect: 'red',
      urgencyOverride: 'red',
    ),
    WorkflowStepDef(
      workflowCode: 'anyasitas',
      stepOrder: 3,
      stepKey: 'introduced_cage',
      title: 'Anyakalitka kirágósra állítása',
      description:
          'A szoktatási idő letelt. Nyisd meg a cukorlepényes kirágónyílást a kalitkán, hogy a méhek békésen kiszabadítsák az új anyát!',
      buttonLabel: 'Anyakalitka átállítása kirágósra',
      delayHours: 72,
      preferredHour: 10,
      statusEffect: 'green',
    ),
    WorkflowStepDef(
      workflowCode: 'anyasitas',
      stepOrder: 4,
      stepKey: 'introduced_chewout',
      title: 'Anyásítás vizsgálata: Petézés & Fiasítás',
      description:
          'Lejárt a nyugalmi lakat időszak. Vizsgáld meg az új anya elfogadását, a friss petéket és az összefüggő fiasításképet!',
      buttonLabel: 'Anyásítás sikeres (Folyamat lezárása)',
      delayHours: 336,
      preferredHour: 10,
      lockHours: 336,
      acousticIntervalMin: 15,
      statusEffect: 'green',
    ),

    // 2. LARVAL-GRAFTING QUEEN REARING MASTER PLAN
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 1,
      stepKey: 'alcas_0',
      title: 'Dajkacsalád erősítése és bölcsőzés (1. kör)',
      description:
          'Dajkacsalád előkészítése sűrített fészekkel, esetleges vad bölcsők lerombolása, serkentés indítása.',
      delayHours: 0,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 2,
      stepKey: 'alcas_2',
      title: 'Tenyészlép behelyezése a tenyészanyához',
      description:
          'Tiszta, világos épített lép behelyezése a törzs-/tenyészcsalád fészkébe az egykorú petézéshez.',
      delayHours: 48,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 3,
      stepKey: 'alcas_3',
      title: 'Tenyészlép ellenőrzése & Dajka 2. lebölcsőzése',
      description:
          'Petézés ellenőrzése a tenyészlépen, a dajkacsalád ismételt átvizsgálása.',
      delayHours: 72,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 4,
      stepKey: 'alcas_6',
      title: 'Álcázás (Átlárvázás bölcsőalapokba)',
      description:
          'A frissen kelt (1 napos, pempőben úszó) álcák átlárvázása a tenyészkeret bölcsőalapjaiba és beadása a dajkacsaládba.',
      buttonLabel: 'Álcázás elvégezve',
      delayHours: 144,
      preferredHour: 9,
      urgencyOverride: 'flashing_orange',
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 5,
      stepKey: 'alcas_7',
      title: 'Elfogadás ellenőrzése',
      description:
          'A meghúzott és pempőzött anyabölcsők darabszámának ellenőrzése.',
      delayHours: 168,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 6,
      stepKey: 'alcas_11',
      title: 'Anyabölcsők fedése',
      description:
          'Az álcázástól számított 5. napon a dajkaméhek lefedik az anyabölcsőket (innentől rázkódástól óvni!).',
      delayHours: 264,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 7,
      stepKey: 'alcas_16',
      title: 'Érett anyabölcsők zárkázása!',
      description:
          'Álcázástól számított 10. nap (kelés előtt 1-2 nappal): a fedett anyabölcsők kalitkázása kísérőméhekkel és élelemmel.',
      buttonLabel: 'Zárkázás kész',
      delayHours: 384,
      preferredHour: 9,
      urgencyOverride: 'flashing_orange',
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 8,
      stepKey: 'alcas_18',
      title: 'Méhanyák kelése',
      description:
          'Fiatal párzatlan méhanyák kelése a zárkákban, testi épség ellenőrzése.',
      delayHours: 432,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 9,
      stepKey: 'alcas_19',
      title: 'Pároztatók betelepítése és hűvösre tétele',
      description:
          'Pároztató kis-kaptárak betelepítése fiatal néppel és a kikelt anyákkal.',
      delayHours: 456,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 10,
      stepKey: 'alcas_22',
      title: 'Pároztatók kihelyezése és esti kibocsátása',
      description:
          'Pároztatók kihelyezése és a kijárók megnyitása napnyugtakor.',
      delayHours: 528,
      preferredHour: 18,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 11,
      stepKey: 'alcas_30',
      title: 'Párzás és petézés ellenőrzése',
      description:
          'A megtermékenyült fiatal anyák petézésének és fiasításképének vizsgálata a pároztatókban.',
      delayHours: 720,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'alcas_mesterterv',
      stepOrder: 12,
      stepKey: 'alcas_31',
      title: 'Petéző anyák felhasználása / szállítása',
      description:
          'A bepetézett anyák zárkázása, jelölése és beadása a termelő családokba.',
      delayHours: 744,
      preferredHour: 9,
    ),

    // 3. EGG-BASED QUEEN REARING MASTER PLAN
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 1,
      stepKey: 'petes_0',
      title: 'Erősít és Lebölcsőz (1. kör)',
      description: 'Dajkacsalád előkészítése, bölcsők lerombolása.',
      delayHours: 0,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 2,
      stepKey: 'petes_1',
      title: 'Tenyészlép be',
      description: 'Tenyészlép behelyezése a tenyészcsaládba.',
      delayHours: 24,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 3,
      stepKey: 'petes_2',
      title: 'Tenyészlép ki',
      description: 'Tenyészlép kivétele petézés után.',
      delayHours: 48,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 4,
      stepKey: 'petes_3',
      title: 'Erősít, Lebölcsőz (2. kör) és Előkészít',
      description: 'Sejtek előkészítése / csíkozás a petés neveléshez.',
      delayHours: 72,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 5,
      stepKey: 'petes_4',
      title: 'Petés anyag áthelyezése a dajkacsaládba',
      description: 'Előkészített petés keret beadása a dajkacsaládba.',
      delayHours: 96,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 6,
      stepKey: 'petes_14',
      title: 'Fedett anyabölcsők zárkázása',
      description: 'Érett anyabölcsők kalitkázása kelés előtt.',
      delayHours: 336,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 7,
      stepKey: 'petes_16',
      title: 'Méhanyák kelése',
      description: 'Fiatal méhanyák kelése.',
      delayHours: 384,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 8,
      stepKey: 'petes_17',
      title: 'Pároztatók betelepítése',
      description: 'Pároztatók betelepítése és pincézése.',
      delayHours: 408,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 9,
      stepKey: 'petes_19',
      title: 'Pároztatók esti kibocsátása',
      description: 'Kijárók megnyitása este.',
      delayHours: 456,
      preferredHour: 18,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 10,
      stepKey: 'petes_28',
      title: 'Petézés ellenőrzése',
      description: 'Fiatal anyák petézésének vizsgálata.',
      delayHours: 672,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'petes_mesterterv',
      stepOrder: 11,
      stepKey: 'petes_29',
      title: 'Szállítás / Felhasználás',
      description: 'Petéző anyák felhasználása.',
      delayHours: 696,
      preferredHour: 9,
    ),

    // 3/B. DEMAREE SWARM CONTROL & COLONY SPLIT
    WorkflowStepDef(
      workflowCode: 'demaree_szaporitas',
      stepOrder: 1,
      stepKey: 'demaree_0',
      title: 'Demaree összeállítás: Alsó fészek + Anyarács + Legfelső fészek',
      description:
          'Az anya 1-2 fias kerettel és műlépekkel/épített lépekkel az anyarács alatti alsó fészekben marad; a többi fiasítás a legfelső fészekfiókba kerül (közte méztérrel).',
      buttonLabel: 'Demaree összeállítva',
      delayHours: 0,
      preferredHour: 9,
      autoCompleteOnStart: true,
    ),
    WorkflowStepDef(
      workflowCode: 'demaree_szaporitas',
      stepOrder: 2,
      stepKey: 'demaree_5',
      title: 'Felső Demaree-fészek vészbölcsőinek ellenőrzése',
      description:
          'A legfelső fészekben húzott anyabölcsők átvizsgálása és válogatása a szaporításhoz.',
      buttonLabel: 'Ellenőrizve',
      delayHours: 120,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'demaree_szaporitas',
      stepOrder: 3,
      stepKey: 'demaree_9',
      title: 'Legfelső Demaree-fészek leválasztása új szaporulatnak',
      description:
          'A felső fészekfiók levétele önálló szaporulatnak saját aljdeszkára (érett bölcsővel vagy új anyával).',
      buttonLabel: 'Szaporulat leválasztva',
      delayHours: 216,
      preferredHour: 10,
      urgencyOverride: 'flashing_orange',
    ),

    // 4. GRUMPY CAT PROTOCOL (QUIET CAGED INTRODUCTION)
    WorkflowStepDef(
      workflowCode: 'grumpy_cat',
      stepOrder: 1,
      stepKey: 'gc_0',
      title: 'Anyátlanítás + Új anya zárt zárkában',
      description:
          'Öreg anya elvétele, bölcsők lerombolása, új anya behelyezése zárt zárkában.',
      delayHours: 0,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'grumpy_cat',
      stepOrder: 2,
      stepKey: 'gc_1',
      title: 'GRUMPY CAT – NE NYÚLJ HOZZÁ!',
      description: 'Tilos a kaptárt felnyitni vagy zavarni!',
      delayHours: 24,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'grumpy_cat',
      stepOrder: 3,
      stepKey: 'gc_3',
      title: 'Zárka megnyitása (Cukorlepény szabaddá tétele)',
      description:
          'Ha a méhek békésen csüngenek a zárkán, a kirágónyílás megnyitása.',
      delayHours: 72,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'grumpy_cat',
      stepOrder: 4,
      stepKey: 'gc_8',
      title: 'Petézés ellenőrzése',
      description: 'Friss peték keresése a fészekben.',
      delayHours: 192,
      preferredHour: 10,
    ),

    // 5. POST-SUNFLOWER QUEEN CAGING + 3–4x OXALIC ACID SUBLIMATION SERIES
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 1,
      stepKey: 'ox_ser_1',
      title: '1/4. Oxálsavas szublimálás indulás (tálca nullázva)',
      description:
          'Kiinduló állapot rögzítése, tálca nullázása és 1. szublimálás elvégzése.',
      buttonLabel: '1. kör kész',
      delayHours: 0,
      preferredHour: 9,
      autoCompleteOnStart: true,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 2,
      stepKey: 'ox_ser_2',
      title: '2/4. Szublimálás előtt: előző hullám rögzítése + tálcatisztítás',
      description:
          'Előző hullám rögzítése és tálca tisztítása (hogy ne keveredjenek a ciklusok), majd 2. szublimálás.',
      buttonLabel: '2. kör kész',
      delayHours: 96, // +4 nap
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 3,
      stepKey: 'ox_ser_3',
      title: '3/4. Szublimálás előtt: előző hullám rögzítése + tálcatisztítás',
      description:
          'Előző hullám rögzítése és tálca tisztítása, majd 3. szublimálás.',
      buttonLabel: '3. kör kész',
      delayHours: 192, // +8 nap
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 4,
      stepKey: 'ox_ser_4',
      title: '4/4. (Utolsó) szublimálás + tálca nullázása',
      description:
          'Előző hullám rögzítése, tálca nullázása és az utolsó szublimálási kör elvégzése.',
      buttonLabel: '4. kör kész',
      delayHours: 288, // +12 nap
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 5,
      stepKey: 'ox_ser_post_4',
      title: 'Utóhullás-ellenőrzés (+3–4 nap az utolsó szublimálás után)',
      description:
          'Gyors utóhullás-ellenőrzés a sorozat utolsó szublimálása után.',
      buttonLabel: 'Ellenőrizve',
      delayHours: 384, // +16 nap (utolsó + 4 nap)
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 6,
      stepKey: 'ox_ser_post_8',
      title: 'Fő utó-kontroll (+7–10 nap — maradék fertőzöttség)',
      description:
          'Fő utó-kontroll: a fiasításmentes ablak miatt ez már megbízhatóan mutatja a maradék fertőzöttséget.',
      buttonLabel: 'Fő kontroll kész',
      delayHours: 480, // +20 nap (utolsó + 8 nap)
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_sorozat',
      stepOrder: 7,
      stepKey: 'ox_ser_post_16',
      title: 'Záró méhminta / kontroll (+14–21 nap, téliesítés előtt)',
      description:
          'Méhmintás záró ellenőrzés a téli felkészülés véglegesítése előtt.',
      buttonLabel: 'Minta rögzítve',
      delayHours: 672, // +28 nap (utolsó + 16 nap)
      preferredHour: 10,
    ),

    // 6. OXALIC ACID SUBLIMATION (SINGLE / SHORT CHECK)
    WorkflowStepDef(
      workflowCode: 'oxalsav_egyszeri',
      stepOrder: 1,
      stepKey: 'ox_1',
      title: 'Oxálsavas egyszeri szublimálás (tálca nullázva)',
      description:
          'Előtte tálca/ragacsos lap csere (nullázás), majd egyszeri oxálsavas szublimálás.',
      buttonLabel: 'Szublimálás kész',
      delayHours: 0,
      preferredHour: 9,
      autoCompleteOnStart: true,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_egyszeri',
      stepOrder: 2,
      stepKey: 'ox_1_fast_3',
      title: 'Gyors jelzés: phoretikus atkahullás csúcsa (+2–4 nap)',
      description:
          'Phoretikus atkahullás csúcsának ellenőrzése (korai riasztás, ha extrém magas).',
      buttonLabel: 'Gyors kontroll kész',
      delayHours: 72, // +3 nap
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_egyszeri',
      stepOrder: 3,
      stepKey: 'ox_1_main_8',
      title: 'Fő utó-kontroll: szublimálás utáni atkahullás (+7–10 nap)',
      description:
          'A szublimálás utáni fő hullám lezárása — ezt célszerű fő utó-kontrollként menteni.',
      buttonLabel: 'Fő kontroll mentve',
      delayHours: 192, // +8 nap
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_egyszeri',
      stepOrder: 4,
      stepKey: 'ox_1_rem_14',
      title: 'Maradék ellenőrzés (+14 nap, ha volt fiasítás)',
      description:
          'Tájékoztató ellenőrzés a kelő fiasításból kijövő atkák miatt; további döntéshez méhminta ajánlott.',
      buttonLabel: 'Ellenőrizve',
      delayHours: 336, // +14 nap
      preferredHour: 10,
    ),

    // 6B. SINGLE WINTER OXALIC ACID DRIBBLE (BROODLESS)
    WorkflowStepDef(
      workflowCode: 'oxalsav_csurgatas',
      stepOrder: 1,
      stepKey: 'ox_drip_0',
      title: 'Oxálsavas záró csorgatás (tálca nullázva)',
      description:
          'Fiasításmentes késő őszi/téli záró csorgatás, előzetes tálca-nullázással.',
      buttonLabel: 'Csorgatás kész',
      delayHours: 0,
      preferredHour: 10,
      autoCompleteOnStart: true,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_csurgatas',
      stepOrder: 2,
      stepKey: 'ox_drip_7',
      title: 'Záró csorgatás: első ellenőrzés (+7 nap)',
      description:
          'Első tájékoztató atkahullás-ellenőrzés a csorgatás után (hűvös időben a hullás még elhúzódhat).',
      buttonLabel: '1. kontroll kész',
      delayHours: 168, // +7 nap
      preferredHour: 11,
    ),
    WorkflowStepDef(
      workflowCode: 'oxalsav_csurgatas',
      stepOrder: 3,
      stepKey: 'ox_drip_17',
      title: 'Záró csorgatás: fő lezáró hullásszámolás (+14–21 nap)',
      description:
          'Fő lezáró atkahullás-számolás a téli csorgatás után.',
      buttonLabel: 'Záró számolás kész',
      delayHours: 408, // +17 nap
      preferredHour: 11,
    ),

    // 7. FORMIC ACID EVAPORATION TREATMENT & CONTROLS
    WorkflowStepDef(
      workflowCode: 'hangyasav',
      stepOrder: 1,
      stepKey: 'formic_0',
      title: 'Hangyasavas kezelés indítása (tálca tiszta, hőm. OK)',
      description:
          'Tálca tisztítása, hőmérsékleti/állapot-előfeltétel rögzítése és párologtatás indítása.',
      buttonLabel: 'Elindítva',
      delayHours: 0,
      preferredHour: 9,
      autoCompleteOnStart: true,
    ),
    WorkflowStepDef(
      workflowCode: 'hangyasav',
      stepOrder: 2,
      stepKey: 'formic_3',
      title: 'Hangyasav rész-ellenőrzés (+3–4 nap — folyamatban)',
      description:
          'Törmelék, hangya és a párolgás egyenletességének ellenőrzése (számok még folyamatban státuszúak).',
      buttonLabel: 'Rész-kontroll kész',
      delayHours: 72, // +3 nap
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'hangyasav',
      stepOrder: 3,
      stepKey: 'formic_7',
      title: 'Hangyasav rész-ellenőrzés (+7 nap — párolgás & tálca)',
      description:
          'Párolgás ütemének, méhanya meglétének és tálca tisztaságának ellenőrzése.',
      buttonLabel: 'Rész-kontroll kész',
      delayHours: 168, // +7 nap
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'hangyasav',
      stepOrder: 4,
      stepKey: 'formic_end_10',
      title: 'Hangyasav lap/párologtató kivétele + tálca nullázása',
      description:
          'Kezelés lezárása: párologtató kivétele és aljdeszka tálca nullázása (T_end).',
      buttonLabel: 'Párologtató kivéve',
      delayHours: 240, // +10 nap (T_end)
      preferredHour: 10,
      urgencyOverride: 'flashing_orange',
    ),
    WorkflowStepDef(
      workflowCode: 'hangyasav',
      stepOrder: 5,
      stepKey: 'formic_post_18',
      title: 'Hangyasav fő utó-kontroll (T_end + 7–10 nap)',
      description:
          'Fő utó-kontroll a kezelés utáni elnyújtott hullás lecsengése után.',
      buttonLabel: 'Fő kontroll kész',
      delayHours: 432, // +18 nap (T_end + 8 nap)
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'hangyasav',
      stepOrder: 6,
      stepKey: 'formic_post_27',
      title: 'Hangyasav opcionális megerősítő mintavétel (T_end + 14–21 nap)',
      description:
          'Opcionális megerősítő méhminta, ha a hullás alapján bizonytalan a maradék terhelés.',
      buttonLabel: 'Mintavétel kész',
      delayHours: 648, // +27 nap (T_end + 17 nap)
      preferredHour: 10,
    ),

    // 8. LONG-ACTING CARRIER STRIPS (6-WEEK CYCLE)
    WorkflowStepDef(
      workflowCode: 'tarto_hordozo',
      stepOrder: 1,
      stepKey: 'strip_0',
      title: 'Tartós hordozós csík behelyezése (tálca tisztítva)',
      description:
          'Tálca tisztítása, család- és fiasításállapot rögzítése, hordozócsíkok behelyezése.',
      buttonLabel: 'Behelyezve',
      delayHours: 0,
      preferredHour: 9,
      autoCompleteOnStart: true,
    ),
    WorkflowStepDef(
      workflowCode: 'tarto_hordozo',
      stepOrder: 2,
      stepKey: 'strip_7',
      title: 'Tartós hordozó köztes kontroll (+7 nap): lapcsere & hullásütem',
      description:
          'Törmelék/hangya miatti lapcsere és a tartós atkahullás ütemének naplózása.',
      buttonLabel: '+7 nap kontroll kész',
      delayHours: 168, // +7 nap
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'tarto_hordozo',
      stepOrder: 3,
      stepKey: 'strip_14',
      title: 'Tartós hordozó köztes kontroll (+14 nap): lapcsere & hullásütem',
      description:
          'Második köztes kontrollpont: tálca tisztítása és a tartós hullás ütemének naplózása.',
      buttonLabel: '+14 nap kontroll kész',
      delayHours: 336, // +14 nap
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'tarto_hordozo',
      stepOrder: 4,
      stepKey: 'strip_42',
      title: 'Tartós hordozós csíkok eltávolítása + tálca nullázása (6 hét)',
      description:
          'A 6 hetes ciklus lejárt (T_end): hordozó kivétele és tálca nullázása a záró kontrollhoz!',
      buttonLabel: 'Csíkok eltávolítva',
      delayHours: 1008, // +42 nap (T_end)
      preferredHour: 10,
      urgencyOverride: 'flashing_orange',
    ),
    WorkflowStepDef(
      workflowCode: 'tarto_hordozo',
      stepOrder: 5,
      stepKey: 'strip_50',
      title: 'Tartós hordozó: záró hullás-ellenőrzés (T_end + 7–10 nap)',
      description:
          'Záró atkahullás-ellenőrzés a hordozó kivétele és a hatás lecsengése után.',
      buttonLabel: 'Záró kontroll kész',
      delayHours: 1200, // +50 nap (T_end + 8 nap)
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'hereskeret',
      stepOrder: 1,
      stepKey: 'drone_0',
      title: 'Heréskeret behelyezése',
      description: 'Üres építtető keret behelyezése a fészek szélére.',
      delayHours: 0,
      preferredHour: 9,
    ),
    WorkflowStepDef(
      workflowCode: 'hereskeret',
      stepOrder: 2,
      stepKey: 'drone_4',
      title: 'Heréskeret kiépítés és petézés ellenőrzése',
      description: 'Kiépítés és petézés megindulásának ellenőrzése.',
      delayHours: 96,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'hereskeret',
      stepOrder: 3,
      stepKey: 'drone_13',
      title: 'Heresejtek fedése',
      description: 'A petézéstől számított 9. napon a sejtek lefedésre kerülnek.',
      delayHours: 312,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'hereskeret',
      stepOrder: 4,
      stepKey: 'drone_24',
      title: 'KRITIKUS: Fedett heréskeret kivágása!',
      description:
          'A fedett heréskeretet a 24. napi kelés előtt kötelező kivágni!',
      buttonLabel: 'Heréskeret kivágva',
      delayHours: 576,
      preferredHour: 9,
      urgencyOverride: 'flashing_red',
    ),
    WorkflowStepDef(
      workflowCode: 'felerosites_mesterterv',
      stepOrder: 1,
      stepKey: 'str_1',
      title: 'Selejt család hasznosítása (felerősítés / egyesítés)',
      description:
          'Fedett fias keretek vagy dajkaméhek átcsoportosítása gyengébb családok felerősítéséhez.',
      delayHours: 24,
      preferredHour: 10,
    ),

    // 9. ACCESSORY TIMERS (BEE ESCAPE, VARROA BOARD, POLLEN TRAP)
    WorkflowStepDef(
      workflowCode: 'szoktetes_24h',
      stepOrder: 1,
      stepKey: 'escapement_timer',
      title: 'Leszöktetett fiókok elvétele (napkelte + 1 óra)',
      description:
          'A méhszöktető másnap reggelre (napkelte + 1 óra) méhteleníti a felette lévő fiókokat.',
      buttonLabel: 'Szöktetés kész',
      delayHours: 24,
    ),
    WorkflowStepDef(
      workflowCode: 'varroa_aljdeszka',
      stepOrder: 1,
      stepKey: 'bottom_board_timer',
      title: 'Aljdeszka Varroa ellenőrzés & tisztítás',
      description: 'Atkavizsgáló tálca leolvasási ciklusa betolás után.',
      buttonLabel: 'Élőképes Atkaszámláló indítása',
      delayHours: 72,
      preferredHour: 10,
    ),
    WorkflowStepDef(
      workflowCode: 'pollengyujto_urites',
      stepOrder: 1,
      stepKey: 'pollen_trap_timer',
      title: 'Virágporgyűjtő fiók ürítése',
      description: 'Aktív virágporgyűjtő tálca ürítési ciklusa.',
      buttonLabel: 'Ürítve',
      delayHours: 24,
      preferredHour: 17,
    ),
  ];

  /// Materializes concrete [ScheduledTask] entries for [hiveId] starting at [startDate]
  /// by sorting [steps] by `stepOrder` and computing each due timestamp via [WorkflowStepDef.computeDueDate].
  static List<ScheduledTask> generateScheduledTasks({
    required String hiveId,
    required WorkflowTemplate template,
    required List<WorkflowStepDef> steps,
    required DateTime startDate,
  }) {
    // Sort a copy so caller-owned step lists are not mutated in place.
    final sorted = List<WorkflowStepDef>.from(steps)
      ..sort((a, b) => a.stepOrder.compareTo(b.stepOrder));
    final int batchTs = startDate.millisecondsSinceEpoch;
    return sorted.map((s) {
      final DateTime due = s.computeDueDate(startDate);
      return ScheduledTask(
        id: 'WF_${template.code}_${hiveId}_${batchTs}_${s.stepOrder}',
        hiveId: hiveId,
        category: template.category,
        title: s.title,
        description: s.description,
        scheduledDate: due,
        isCompleted: s.autoCompleteOnStart,
      );
    }).toList();
  }
}
