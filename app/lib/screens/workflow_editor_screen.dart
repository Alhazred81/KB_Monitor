// Workflow template and step timing editor screen.
//
// Allows users to switch between beekeeping workflow templates (e.g., queen
// introduction, treatments), inspect total workflow duration, add/edit/delete
// individual steps and lock/acoustic intervals, or reset templates to defaults.
import 'package:flutter/material.dart';

import '../services/hive_repository.dart';
import '../services/workflow_engine.dart';

/// Screen for viewing and customizing beekeeping workflow templates and step timings.
class WorkflowEditorScreen extends StatefulWidget {
  final HiveRepository repository;
  final String? initialWorkflowCode;

  const WorkflowEditorScreen({
    super.key,
    required this.repository,
    this.initialWorkflowCode,
  });

  @override
  State<WorkflowEditorScreen> createState() => _WorkflowEditorScreenState();
}

/// Manages the active workflow template selection and step editing dialogs.
class _WorkflowEditorScreenState extends State<WorkflowEditorScreen> {
  late String _selectedCode;

  /// Subscribes to repository updates and selects the initial workflow template code.
  @override
  void initState() {
    super.initState();
    widget.repository.addListener(_onChanged);
    final templates = widget.repository.workflowTemplates;
    if (widget.initialWorkflowCode != null &&
        templates.any((t) => t.code == widget.initialWorkflowCode)) {
      _selectedCode = widget.initialWorkflowCode!;
    } else if (templates.isNotEmpty) {
      _selectedCode = templates.first.code;
    } else {
      _selectedCode = 'anyasitas';
    }
  }

  /// Unsubscribes from [HiveRepository] updates.
  @override
  void dispose() {
    widget.repository.removeListener(_onChanged);
    super.dispose();
  }

  /// Rebuilds the screen when workflow templates or steps change.
  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Opens a modal dialog to edit the title, description, delay, lock, and acoustic interval of [step].
  Future<void> _editStepDialog(WorkflowStepDef step) async {
    final titleCtrl = TextEditingController(text: step.title);
    final descCtrl = TextEditingController(text: step.description);
    final delayHoursCtrl = TextEditingController(
      text: step.delayHours.toInt().toString(),
    );
    final lockHoursCtrl = TextEditingController(
      text: step.lockHours.toInt().toString(),
    );
    final intervalMinCtrl = TextEditingController(
      text: (step.acousticIntervalMin ?? 15).toInt().toString(),
    );

    final bool? saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141428),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.amberAccent),
        ),
        title: Text(
          'Lépés szerkesztése (#${step.stepOrder.toInt()})',
          style: const TextStyle(color: Colors.amberAccent, fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Lépés megnevezése',
                  labelStyle: TextStyle(color: Colors.tealAccent),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                maxLines: 3,
                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                decoration: const InputDecoration(
                  labelText: 'Leírás / tennivaló',
                  labelStyle: TextStyle(color: Colors.white60),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: delayHoursCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Késleltetés / időtartam (óra)',
                  labelStyle: TextStyle(color: Colors.amberAccent),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: lockHoursCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Zárolási időtartam (óra)',
                  labelStyle: TextStyle(color: Colors.amberAccent),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: intervalMinCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Akusztikus mintavételi időköz (perc)',
                  labelStyle: TextStyle(color: Colors.white60),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Mégse', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Mentés',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    // Persist validated step edits back to the repository.
    if (saved == true) {
      final int parsedDelay =
          int.tryParse(delayHoursCtrl.text.trim()) ?? step.delayHours.toInt();
      final int parsedLock =
          int.tryParse(lockHoursCtrl.text.trim()) ?? step.lockHours.toInt();
      final int parsedInterval =
          int.tryParse(intervalMinCtrl.text.trim()) ??
          (step.acousticIntervalMin ?? 15).toInt();

      step
        ..title = titleCtrl.text.trim().isEmpty
            ? step.title
            : titleCtrl.text.trim()
        ..description = descCtrl.text.trim()
        ..delayHours = parsedDelay < 0 ? 0 : parsedDelay
        ..lockHours = parsedLock < 0 ? 0 : parsedLock
        ..acousticIntervalMin = parsedInterval < 1 ? 1 : parsedInterval;

      widget.repository.updateWorkflowStep(step);
    }

    Future<void>.delayed(const Duration(milliseconds: 350), () {
      titleCtrl.dispose();
      descCtrl.dispose();
      delayHoursCtrl.dispose();
      lockHoursCtrl.dispose();
      intervalMinCtrl.dispose();
    });
  }

  /// Opens a dialog to append a new [WorkflowStepDef] to the currently selected workflow.
  Future<void> _addNewStepDialog() async {
    final existing = widget.repository.getStepsForWorkflow(_selectedCode);
    final int nextOrder = existing.isEmpty
        ? 1
        : existing
                  .map((s) => s.stepOrder.toInt())
                  .reduce((a, b) => a > b ? a : b) +
              1;

    final keyCtrl = TextEditingController(text: 'step_$nextOrder');
    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final delayHoursCtrl = TextEditingController(text: '24');

    final bool? created = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141428),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.tealAccent),
        ),
        title: const Text(
          'Új munkafolyamat-lépés',
          style: TextStyle(color: Colors.amberAccent, fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: keyCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Kulcs (step_key)',
                  labelStyle: TextStyle(color: Colors.white60),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: titleCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Lépés neve',
                  labelStyle: TextStyle(color: Colors.tealAccent),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                maxLines: 2,
                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                decoration: const InputDecoration(
                  labelText: 'Leírás',
                  labelStyle: TextStyle(color: Colors.white60),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: delayHoursCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Időtartam / késleltetés (óra)',
                  labelStyle: TextStyle(color: Colors.amberAccent),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Mégse', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Hozzáadás',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    // Append the newly created step when confirmed with a non-empty title.
    if (created == true && titleCtrl.text.trim().isNotEmpty) {
      final int hours = int.tryParse(delayHoursCtrl.text.trim()) ?? 24;
      final newStep = WorkflowStepDef(
        workflowCode: _selectedCode,
        stepOrder: nextOrder,
        stepKey: keyCtrl.text.trim().isEmpty
            ? 'step_$nextOrder'
            : keyCtrl.text.trim(),
        title: titleCtrl.text.trim(),
        description: descCtrl.text.trim(),
        delayHours: hours < 0 ? 0 : hours,
      );
      widget.repository.addWorkflowStep(newStep);
    }

    Future<void>.delayed(const Duration(milliseconds: 350), () {
      keyCtrl.dispose();
      titleCtrl.dispose();
      descCtrl.dispose();
      delayHoursCtrl.dispose();
    });
  }

  /// Builds the template selector chips, workflow summary card, and ordered step list.
  @override
  Widget build(BuildContext context) {
    final templates = widget.repository.workflowTemplates;
    final WorkflowTemplate? activeTemplate = widget.repository
        .getWorkflowTemplate(_selectedCode);
    final List<WorkflowStepDef> steps = widget.repository.getStepsForWorkflow(
      _selectedCode,
    );
    final int totalDays = widget.repository.getWorkflowTotalDays(_selectedCode);

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141428),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Folyamatok & Időzítések',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Alapértékek visszaállítása helyben',
            icon: const Icon(Icons.restore, color: Colors.white70),
            onPressed: () =>
                widget.repository.resetWorkflowsToDefaultsLocally(),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Horizontal workflow template selector chips.
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: Row(
                children: [
                  for (final tpl in templates) ...[
                    ChoiceChip(
                      label: Text(
                        tpl.name,
                        style: TextStyle(
                          color: _selectedCode == tpl.code
                              ? Colors.black
                              : Colors.amberAccent,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      selected: _selectedCode == tpl.code,
                      selectedColor: Colors.amber,
                      backgroundColor: const Color(0xFF141428),
                      side: const BorderSide(color: Colors.amberAccent),
                      onSelected: (_) =>
                          setState(() => _selectedCode = tpl.code),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            // Active workflow template summary card showing total duration in days.
            if (activeTemplate != null)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF141428),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.tealAccent.withAlpha(140)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            activeTemplate.name,
                            style: const TextStyle(
                              color: Colors.tealAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        Text(
                          'Összesen: ${totalDays.toInt()} nap',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    if (activeTemplate.description.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        activeTemplate.description,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            // Ordered list of workflow steps with edit and delete actions.
            Expanded(
              child: steps.isEmpty
                  ? const Center(
                      child: Text(
                        'Ehhez a folyamathoz még nincs lépés rögzítve.',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(14),
                      itemCount: steps.length,
                      itemBuilder: (context, index) {
                        final step = steps[index];
                        final int hours = step.delayHours.toInt();
                        final int lockH = step.lockHours.toInt();

                        return Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF141428),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 15,
                                backgroundColor: Colors.amberAccent.withAlpha(
                                  35,
                                ),
                                child: Text(
                                  '${step.stepOrder.toInt()}',
                                  style: const TextStyle(
                                    color: Colors.amberAccent,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      step.title,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    if (step.description.isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        step.description,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 6),
                                    Text(
                                      lockH > 0
                                          ? 'Időzítés: ${hours}h • Zárolás: ${lockH}h'
                                          : 'Időzítés: ${hours}h',
                                      style: const TextStyle(
                                        color: Colors.tealAccent,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.edit,
                                  color: Colors.amberAccent,
                                  size: 20,
                                ),
                                onPressed: () => _editStepDialog(step),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                  size: 20,
                                ),
                                onPressed: () =>
                                    widget.repository.deleteWorkflowStep(step),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: Colors.amber,
        foregroundColor: Colors.black,
        onPressed: _addNewStepDialog,
        icon: const Icon(Icons.add),
        label: const Text(
          'Új lépés',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}
