import 'package:flutter/material.dart';

import '../services/hive_repository.dart';
import '../services/workflow_engine.dart';

/// Iroda → Folyamatok & Időzítések szerkesztő.
/// Minden módosítás azonnal helyben mentődik (offline), és a Supabase
/// `workflow_templates` / `workflow_steps` táblákba szinkronizálódik.
class WorkflowEditorScreen extends StatefulWidget {
  final HiveRepository repository;

  const WorkflowEditorScreen({super.key, required this.repository});

  @override
  State<WorkflowEditorScreen> createState() => _WorkflowEditorScreenState();
}

class _WorkflowEditorScreenState extends State<WorkflowEditorScreen> {
  static const Color _bg = Color(0xFF0F172A);
  static const Color _card = Color(0xFF141428);
  static const Color _field = Color(0xFF1E293B);

  static const Map<String, String> _categoryLabels = {
    'all': 'Mind',
    'anyaneveles': 'Anyanevelés',
    'anyasitas': 'Anyásítás',
    'atkairtas': 'Atkairtás',
    'tartozek_idozito': 'Tartozék időzítők',
    'egyeb': 'Egyéb',
  };

  static const Map<String, String> _modeLabels = {
    'schedule_plan': 'Ütemterv (kezdéstől számolva)',
    'sequential': 'Lépésenkénti folyamat',
    'timer_rule': 'Időzítő szabály',
  };

  String _filter = 'all';
  String? _expandedCode;

  HiveRepository get repo => widget.repository;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: repo,
      builder: (context, _) {
        final templates = repo.workflowTemplates
            .where((t) => _filter == 'all' || t.category == _filter)
            .toList();
        return Scaffold(
          backgroundColor: _bg,
          appBar: AppBar(
            backgroundColor: _card,
            foregroundColor: Colors.amberAccent,
            title: const Text(
              'Folyamatok & Időzítések',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.sync, color: Colors.tealAccent),
                tooltip: 'Szinkronizálás a Supabase-szel',
                onPressed: () => repo.syncWithSupabase(),
              ),
              PopupMenuButton<String>(
                color: _field,
                iconColor: Colors.amberAccent,
                onSelected: (v) {
                  if (v == 'reset') _confirmResetDefaults();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'reset',
                    child: Text(
                      'Beépített alapértékek visszatöltése (helyben)',
                      style: TextStyle(color: Colors.white70),
                    ),
                  ),
                ],
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            backgroundColor: Colors.amber,
            foregroundColor: Colors.black,
            icon: const Icon(Icons.add),
            label: const Text(
              'Új folyamat',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            onPressed: _editTemplate,
          ),
          body: SafeArea(
            child: Column(
              children: [
                _buildInfoBanner(),
                SizedBox(
                  height: 52,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: _categoryLabels.entries.map((e) {
                      final sel = _filter == e.key;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(e.value),
                          selected: sel,
                          selectedColor: Colors.amber,
                          backgroundColor: _field,
                          labelStyle: TextStyle(
                            color: sel ? Colors.black : Colors.white70,
                            fontWeight: FontWeight.bold,
                          ),
                          onSelected: (_) => setState(() => _filter = e.key),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
                    itemCount: templates.length,
                    itemBuilder: (context, i) =>
                        _buildTemplateCard(templates[i]),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildInfoBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.tealAccent.withAlpha(90)),
      ),
      child: const Row(
        children: [
          Icon(Icons.account_tree, color: Colors.tealAccent, size: 20),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Az időzítések és lépések az adatbázisban élnek: a módosítás újrafordítás nélkül, '
              'azonnal érvényes. Offline is menthetsz – a kapcsolat helyreálltával szinkronizál. '
              'A már elindított tervek feladatai nem változnak, csak az új indításoké.',
              style: TextStyle(color: Colors.white70, fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTemplateCard(WorkflowTemplate t) {
    final steps = repo.getStepsForWorkflow(t.code);
    final bool expanded = _expandedCode == t.code;
    final int totalDays = repo.getWorkflowTotalDays(t.code);
    final Color accent = _categoryColor(t.category);

    return Card(
      color: _card,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: expanded ? accent : Colors.white12),
      ),
      child: Column(
        children: [
          ListTile(
            onTap: () =>
                setState(() => _expandedCode = expanded ? null : t.code),
            leading: Icon(_categoryIcon(t.category), color: accent),
            title: Text(
              t.name,
              style: TextStyle(
                color: t.isActive ? Colors.white : Colors.white38,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            subtitle: Text(
              '${_categoryLabels[t.category] ?? t.category} • '
              '${_modeLabels[t.mode] ?? t.mode}\n'
              '${steps.length} lépés'
              '${t.mode == 'timer_rule' && steps.isNotEmpty ? ' • ${steps.first.formattedDelayLabel}' : ' • $totalDays nap'}'
              '${t.isActive ? '' : ' • INAKTÍV'}',
              style: const TextStyle(color: Colors.white54, fontSize: 11.5),
            ),
            isThreeLine: true,
            trailing: Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              color: Colors.white54,
            ),
          ),
          if (expanded) ...[
            if (t.description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  t.description,
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ),
            const Divider(color: Colors.white12, height: 1),
            ...steps.map((s) => _buildStepTile(t, s)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.tealAccent,
                      side: const BorderSide(color: Colors.tealAccent),
                    ),
                    icon: const Icon(Icons.playlist_add_check, size: 18),
                    label: const Text('+ Lépés hozzáadása'),
                    onPressed: () => _editStep(t, null),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.amberAccent,
                      side: const BorderSide(color: Colors.amberAccent),
                    ),
                    icon: const Icon(Icons.edit, size: 18),
                    label: const Text('Folyamat adatai'),
                    onPressed: () => _editTemplate(existing: t),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      side: const BorderSide(color: Colors.redAccent),
                    ),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Törlés'),
                    onPressed: () => _confirmDeleteTemplate(t),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStepTile(WorkflowTemplate t, WorkflowStepDef s) {
    final steps = repo.getStepsForWorkflow(t.code);
    final int idx = steps.indexOf(s);
    int gapHours = s.stepGapHours;
    if (t.mode == 'schedule_plan') {
      gapHours = idx <= 0
          ? 0
          : (s.delayHours - steps[idx - 1].delayHours).clamp(0, 24 * 365);
    } else if (t.mode == 'sequential') {
      gapHours = s.delayHours;
    }

    final List<Widget> badges = [
      _badge(
        t.mode == 'schedule_plan'
            ? (s.delayHours == 0
                  ? '0. nap'
                  : 'Kezdéstől: +${_fmtDuration(s.delayHours)}')
            : _fmtDuration(s.delayHours),
        Colors.amberAccent,
      ),
      if (t.mode == 'schedule_plan' && idx > 0)
        _badge('Előzőtől: +${_fmtDuration(gapHours)}', Colors.cyanAccent),
      if (s.durationHours > 0 && t.mode != 'timer_rule')
        _badge('Hatásidő: ${_fmtDuration(s.durationHours)}', Colors.orangeAccent),
      if (s.preferredHour != null)
        _badge('${s.preferredHour.toString().padLeft(2, '0')}:00', Colors.white54),
      if (s.lockHours > 0)
        _badge('Lakat: ${_fmtDuration(s.lockHours)}', Colors.tealAccent),
      if (s.acousticIntervalMin != null)
        _badge('🎧 ${s.acousticIntervalMin} perc', Colors.lightBlueAccent),
      if (s.autoCompleteOnStart) _badge('Indításkor kész', Colors.greenAccent),
    ];
    return InkWell(
      onTap: () => _editStep(t, s),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 13,
              backgroundColor: _field,
              child: Text(
                '${s.stepOrder}',
                style: const TextStyle(
                  color: Colors.amberAccent,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  if (s.description.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        s.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 4, children: badges),
                ],
              ),
            ),
            const Icon(Icons.edit, color: Colors.white30, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(30),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(120)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  String _fmtDuration(int hours) {
    if (hours <= 0) return '0 óra';
    if (hours % 24 == 0) return '${hours ~/ 24} nap';
    if (hours > 24) return '${hours ~/ 24} nap ${hours % 24} óra';
    return '$hours óra';
  }

  IconData _categoryIcon(String c) {
    switch (c) {
      case 'anyaneveles':
        return Icons.workspace_premium;
      case 'anyasitas':
        return Icons.change_circle;
      case 'atkairtas':
        return Icons.bug_report;
      case 'tartozek_idozito':
        return Icons.timer;
      default:
        return Icons.event_note;
    }
  }

  Color _categoryColor(String c) {
    switch (c) {
      case 'anyaneveles':
        return Colors.amberAccent;
      case 'anyasitas':
        return Colors.tealAccent;
      case 'atkairtas':
        return Colors.orangeAccent;
      case 'tartozek_idozito':
        return Colors.lightBlueAccent;
      default:
        return Colors.white70;
    }
  }

  InputDecoration _dec(String label, {String? helper, String? suffix}) {
    return InputDecoration(
      labelText: label,
      helperText: helper,
      suffixText: suffix,
      helperStyle: const TextStyle(color: Colors.white38, fontSize: 10.5),
      labelStyle: const TextStyle(color: Colors.white60),
      suffixStyle: const TextStyle(color: Colors.white54),
      filled: true,
      fillColor: _field,
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Colors.white12),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Colors.amberAccent),
      ),
    );
  }

  // ------------------------- LÉPÉS SZERKESZTŐ -------------------------

  Future<void> _editStep(WorkflowTemplate t, WorkflowStepDef? existing) async {
    final steps = repo.getStepsForWorkflow(t.code);
    final bool isNew = existing == null;
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    final btnCtrl = TextEditingController(
      text: existing?.buttonLabel ?? 'Feladat készre jelentése',
    );
    final int initDelay =
        existing?.delayHours ??
        (steps.isEmpty ? 0 : steps.last.delayHours + 24);
    final daysCtrl = TextEditingController(text: '${initDelay ~/ 24}');
    final hoursCtrl = TextEditingController(text: '${initDelay % 24}');
    final prefCtrl = TextEditingController(
      text: existing?.preferredHour?.toString() ?? '',
    );
    final lockCtrl = TextEditingController(
      text: existing == null || existing.lockHours == 0
          ? ''
          : '${existing.lockHours ~/ 24}',
    );
    final acCtrl = TextEditingController(
      text: existing?.acousticIntervalMin?.toString() ?? '',
    );
    bool autoComplete = existing?.autoCompleteOnStart ?? false;

    final bool? saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final int d = int.tryParse(daysCtrl.text.trim()) ?? 0;
          final int h = int.tryParse(hoursCtrl.text.trim()) ?? 0;
          final int total = d * 24 + h;
          return AlertDialog(
            backgroundColor: _card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Colors.amberAccent),
            ),
            title: Text(
              isNew ? 'Új lépés – ${t.name}' : 'Lépés szerkesztése',
              style: const TextStyle(color: Colors.amberAccent, fontSize: 15),
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: titleCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: _dec('Megnevezés'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: descCtrl,
                      maxLines: 3,
                      style: const TextStyle(color: Colors.white),
                      decoration: _dec('Leírás / teendő'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: btnCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: _dec('Gomb felirata'),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: daysCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: _dec(
                              t.mode == 'schedule_plan'
                                  ? 'Kezdéstől (nap)'
                                  : 'Időtartam (nap)',
                              suffix: 'nap',
                            ),
                            onChanged: (_) => setD(() {}),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: hoursCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: _dec('+ óra', suffix: 'óra'),
                            onChanged: (_) => setD(() {}),
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 10),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Összesen: $total óra (${_fmtDuration(total)})',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ),
                    TextField(
                      controller: prefCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      decoration: _dec(
                        'Ajánlott időpont (óra, 0–23)',
                        helper: 'Üresen hagyva pontos órára számol',
                        suffix: ':00',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: lockCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: _dec(
                              'Nyugalmi lakat',
                              suffix: 'nap',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: acCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: _dec('Akusztika', suffix: 'perc'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: Colors.amberAccent,
                      value: autoComplete,
                      onChanged: (v) => setD(() => autoComplete = v),
                      title: const Text(
                        'Indításkor automatikusan kész',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              if (!isNew)
                TextButton.icon(
                  icon: const Icon(
                    Icons.delete_outline,
                    color: Colors.redAccent,
                  ),
                  label: const Text(
                    'Törlés',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                  onPressed: () {
                    repo.deleteWorkflowStep(existing);
                    Navigator.pop(ctx, false);
                  },
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text(
                  'Mégse',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                ),
                icon: const Icon(Icons.save),
                label: const Text('Mentés'),
                onPressed: () {
                  if (titleCtrl.text.trim().isEmpty) return;
                  Navigator.pop(ctx, true);
                },
              ),
            ],
          );
        },
      ),
    );

    if (saved != true) return;
    final int d = int.tryParse(daysCtrl.text.trim()) ?? 0;
    final int h = int.tryParse(hoursCtrl.text.trim()) ?? 0;
    final int delay = (d * 24 + h).clamp(0, 24 * 365);
    final int? pref = int.tryParse(prefCtrl.text.trim());
    final int lockDays = int.tryParse(lockCtrl.text.trim()) ?? 0;
    final int? ac = int.tryParse(acCtrl.text.trim());

    if (isNew) {
      final int nextOrder = steps.isEmpty
          ? 1
          : steps.map((s) => s.stepOrder).reduce((a, b) => a > b ? a : b) + 1;
      final int prevDelay = steps.isEmpty ? 0 : steps.last.delayHours;
      final int gap = t.mode == 'schedule_plan'
          ? (delay - prevDelay).clamp(0, 24 * 365)
          : delay;
      repo.addWorkflowStep(
        WorkflowStepDef(
          workflowCode: t.code,
          stepOrder: nextOrder,
          stepKey: '${t.code}_step_$nextOrder',
          title: titleCtrl.text.trim(),
          description: descCtrl.text.trim(),
          buttonLabel: btnCtrl.text.trim(),
          delayHours: delay,
          stepGapHours: gap,
          durationHours: t.mode == 'timer_rule' ? delay : lockDays * 24,
          preferredHour: pref?.clamp(0, 23),
          lockHours: lockDays * 24,
          acousticIntervalMin: ac,
          autoCompleteOnStart: autoComplete,
        ),
      );
    } else {
      final int idx = steps.indexOf(existing);
      final int prevDelay = idx > 0 ? steps[idx - 1].delayHours : 0;
      existing
        ..title = titleCtrl.text.trim()
        ..description = descCtrl.text.trim()
        ..buttonLabel = btnCtrl.text.trim()
        ..delayHours = delay
        ..stepGapHours = t.mode == 'schedule_plan'
            ? (idx <= 0 ? 0 : (delay - prevDelay).clamp(0, 24 * 365))
            : delay
        ..preferredHour = pref?.clamp(0, 23)
        ..lockHours = lockDays * 24
        ..acousticIntervalMin = ac
        ..autoCompleteOnStart = autoComplete;
      repo.updateWorkflowStep(existing);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Lépés mentve (helyben + Supabase szinkron).'),
          backgroundColor: Colors.teal,
        ),
      );
    }
  }

  // ------------------------ FOLYAMAT SZERKESZTŐ ------------------------

  Future<void> _editTemplate({WorkflowTemplate? existing}) async {
    final bool isNew = existing == null;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    String category = existing?.category ??
        (_filter == 'all' ? 'anyaneveles' : _filter);
    String mode = existing?.mode ?? 'schedule_plan';
    bool active = existing?.isActive ?? true;

    final bool? saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: _card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.amberAccent),
          ),
          title: Text(
            isNew ? 'Új folyamat' : 'Folyamat adatai',
            style: const TextStyle(color: Colors.amberAccent, fontSize: 15),
          ),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    style: const TextStyle(color: Colors.white),
                    decoration: _dec('Megnevezés'),
                    onChanged: (v) {
                      if (isNew) {
                        codeCtrl.text = _slugify(v);
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: codeCtrl,
                    enabled: isNew,
                    style: const TextStyle(color: Colors.white70),
                    decoration: _dec(
                      'Kód (egyedi azonosító)',
                      helper: isNew ? 'Később nem módosítható' : null,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: descCtrl,
                    maxLines: 3,
                    style: const TextStyle(color: Colors.white),
                    decoration: _dec('Leírás'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: _categoryLabels.containsKey(category)
                        ? category
                        : 'egyeb',
                    dropdownColor: _field,
                    style: const TextStyle(color: Colors.white),
                    decoration: _dec('Kategória'),
                    items: _categoryLabels.entries
                        .where((e) => e.key != 'all')
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setD(() => category = v ?? category),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: _modeLabels.containsKey(mode)
                        ? mode
                        : 'schedule_plan',
                    dropdownColor: _field,
                    style: const TextStyle(color: Colors.white),
                    decoration: _dec('Típus'),
                    items: _modeLabels.entries
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value),
                          ),
                        )
                        .toList(),
                    onChanged: isNew
                        ? (v) => setD(() => mode = v ?? mode)
                        : null,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: Colors.amberAccent,
                    value: active,
                    onChanged: (v) => setD(() => active = v),
                    title: const Text(
                      'Aktív (megjelenik a választókban)',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber,
                foregroundColor: Colors.black,
              ),
              icon: const Icon(Icons.save),
              label: const Text('Mentés'),
              onPressed: () {
                final code = codeCtrl.text.trim();
                if (nameCtrl.text.trim().isEmpty || code.isEmpty) return;
                if (isNew && repo.getWorkflowTemplate(code) != null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Ez a kód már foglalt!'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                  return;
                }
                Navigator.pop(ctx, true);
              },
            ),
          ],
        ),
      ),
    );

    if (saved != true) return;
    if (isNew) {
      final int maxSort = repo.workflowTemplates.isEmpty
          ? 0
          : repo.workflowTemplates
                .map((t) => t.sortOrder)
                .reduce((a, b) => a > b ? a : b);
      final t = WorkflowTemplate(
        code: codeCtrl.text.trim(),
        name: nameCtrl.text.trim(),
        category: category,
        mode: mode,
        description: descCtrl.text.trim(),
        isActive: active,
        sortOrder: maxSort + 10,
      );
      repo.saveWorkflowTemplate(t, isNew: true);
      setState(() => _expandedCode = t.code);
    } else {
      existing
        ..name = nameCtrl.text.trim()
        ..description = descCtrl.text.trim()
        ..category = category
        ..isActive = active;
      repo.saveWorkflowTemplate(existing);
    }
  }

  String _slugify(String input) {
    const from = 'áéíóöőúüűÁÉÍÓÖŐÚÜŰ';
    const to = 'aeiooouuuAEIOOOUUU';
    final sb = StringBuffer();
    for (final ch in input.trim().split('')) {
      final idx = from.indexOf(ch);
      sb.write(idx >= 0 ? to[idx] : ch);
    }
    return sb
        .toString()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
  }

  Future<void> _confirmDeleteTemplate(WorkflowTemplate t) async {
    const protectedCodes = {
      'anyasitas',
      'szoktetes_24h',
      'varroa_aljdeszka',
      'pollengyujto_urites',
    };
    if (protectedCodes.contains(t.code)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Ez a folyamat a rendszer működéséhez szükséges – csak szerkeszthető vagy inaktiválható.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _card,
        title: const Text(
          'Folyamat törlése',
          style: TextStyle(color: Colors.redAccent),
        ),
        content: Text(
          'Biztosan törlöd: „${t.name}”? Az összes lépése is törlődik (helyben és az adatbázisban).',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Törlés', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok == true) repo.deleteWorkflowTemplate(t.code);
  }

  Future<void> _confirmResetDefaults() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _card,
        title: const Text(
          'Alapértékek visszatöltése',
          style: TextStyle(color: Colors.amberAccent),
        ),
        content: const Text(
          'A helyi cache visszaáll a beépített definíciókra. Az adatbázist nem írja felül – '
          'a következő szinkron a Supabase-ben tárolt értékeket újra letölti.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Mégse', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.amber),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Visszatöltés',
              style: TextStyle(color: Colors.black),
            ),
          ),
        ],
      ),
    );
    if (ok == true) repo.resetWorkflowsToDefaultsLocally();
  }
}
