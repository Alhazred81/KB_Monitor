import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/hive_tasks_calendar.dart';

class WeeklyCalendarScreen extends StatefulWidget {
  final HiveRepository repository;
  final void Function(HiveData hive)? onOpenHiveOnMap;

  const WeeklyCalendarScreen({
    super.key,
    required this.repository,
    this.onOpenHiveOnMap,
  });

  @override
  State<WeeklyCalendarScreen> createState() => _WeeklyCalendarScreenState();
}

class _WeeklyCalendarScreenState extends State<WeeklyCalendarScreen> {
  String _urgencyFilter = 'all'; // 'all', 'red', 'orange', 'yellow', 'green'
  String? _hiveIdFilter;

  @override
  void initState() {
    super.initState();
    widget.repository.addListener(_onRepoChanged);
  }

  @override
  void dispose() {
    widget.repository.removeListener(_onRepoChanged);
    super.dispose();
  }

  void _onRepoChanged() {
    if (mounted) setState(() {});
  }

  String _formatDateLabel(DateTime day, int diffDays) {
    final String ymd =
        '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    if (diffDays < 0) return 'Lejárt ($ymd)';
    if (diffDays == 0) return 'Ma ($ymd)';
    if (diffDays == 1) return 'Holnap ($ymd)';
    return '+$diffDays nap ($ymd)';
  }

  Color _urgencyColor(String code) {
    switch (code) {
      case 'flashing_red':
      case 'red':
        return Colors.redAccent;
      case 'flashing_orange':
      case 'orange':
        return Colors.orangeAccent;
      case 'yellow':
        return Colors.amberAccent;
      case 'green':
      default:
        return Colors.greenAccent;
    }
  }

  bool _matchesUrgencyFilter(String code) {
    switch (_urgencyFilter) {
      case 'red':
        return code == 'flashing_red' || code == 'red';
      case 'orange':
        return code == 'flashing_orange' || code == 'orange';
      case 'yellow':
        return code == 'yellow';
      case 'green':
        return code == 'green';
      case 'all':
      default:
        return true;
    }
  }

  Future<void> _showBatchScheduleDialog() async {
    final activeHives = widget.repository.hives
        .where((h) => !h.isQuarantined)
        .toList();
    if (activeHives.isEmpty) return;

    final titleCtrl = TextEditingController(text: 'Oxálsavas szublimálás');
    final descCtrl = TextEditingController(
      text: 'Csoportos kezelés a telephely kijelölt kaptárain.',
    );
    DateTime pickedDate = DateTime.now().add(const Duration(days: 1));
    final Set<String> selectedIds = activeHives.map((h) => h.id).toSet();

    final int? addedCount = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: const Color(0xFF141428),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Colors.amberAccent),
            ),
            title: const Text(
              'Csoportos teendő ütemezése',
              style: TextStyle(color: Colors.amberAccent, fontSize: 16),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'Teendő / kezelés neve',
                      labelStyle: TextStyle(color: Colors.tealAccent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: descCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    decoration: const InputDecoration(
                      labelText: 'Megjegyzés (opcionális)',
                      labelStyle: TextStyle(color: Colors.white60),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Dátum: ${pickedDate.year}-${pickedDate.month.toString().padLeft(2, '0')}-${pickedDate.day.toString().padLeft(2, '0')}',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final now = DateTime.now();
                          final res = await showDatePicker(
                            context: context,
                            initialDate: pickedDate,
                            firstDate: now.subtract(const Duration(days: 1)),
                            lastDate: now.add(const Duration(days: 365)),
                          );
                          if (res != null) {
                            setDialogState(() => pickedDate = res);
                          }
                        },
                        icon: const Icon(
                          Icons.calendar_today,
                          color: Colors.tealAccent,
                          size: 16,
                        ),
                        label: const Text(
                          'Módosít',
                          style: TextStyle(color: Colors.tealAccent),
                        ),
                      ),
                    ],
                  ),
                  const Divider(color: Colors.white12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Kaptárak (${selectedIds.length}/${activeHives.length})',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          setDialogState(() {
                            if (selectedIds.length == activeHives.length) {
                              selectedIds.clear();
                            } else {
                              selectedIds
                                ..clear()
                                ..addAll(activeHives.map((h) => h.id));
                            }
                          });
                        },
                        child: Text(
                          selectedIds.length == activeHives.length
                              ? 'Mind törlése'
                              : 'Mind kijelöl',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  for (final h in activeHives)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      activeColor: Colors.amber,
                      checkColor: Colors.black,
                      value: selectedIds.contains(h.id),
                      title: Text(
                        h.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                        ),
                      ),
                      onChanged: (val) {
                        setDialogState(() {
                          if (val == true) {
                            selectedIds.add(h.id);
                          } else {
                            selectedIds.remove(h.id);
                          }
                        });
                      },
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, 0),
                child: const Text(
                  'Mégse',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                ),
                onPressed: () {
                  final targets = activeHives
                      .where((h) => selectedIds.contains(h.id))
                      .toList();
                  final count = widget.repository.scheduleBatchTaskForHives(
                    targetHives: targets,
                    title: titleCtrl.text,
                    description: descCtrl.text,
                    scheduledDate: pickedDate,
                  );
                  Navigator.pop(ctx, count);
                },
                child: const Text(
                  'Ütemezés',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          );
        },
      ),
    );

    titleCtrl.dispose();
    descCtrl.dispose();

    if (mounted && addedCount != null && addedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$addedCount kaptárra felvéve a teendő.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final counts = widget.repository.getWeeklyTaskCountsByUrgency();
    final List<GroupedCalendarTask> allGroups = widget.repository
        .getGroupedTasksForWindow(daysAhead: 7, includeOverdue: true);

    final List<GroupedCalendarTask> filteredGroups = allGroups.where((g) {
      if (!_matchesUrgencyFilter(g.worstUrgencyCode)) return false;
      if (_hiveIdFilter != null) {
        return g.entries.any((e) => e.hiveId == _hiveIdFilter);
      }
      return true;
    }).toList();

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141428),
        foregroundColor: Colors.amberAccent,
        title: const Text(
          'Heti Feladatnaptár (7 nap)',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Csoportos teendő felvétele',
            icon: const Icon(Icons.add_task, color: Colors.tealAccent),
            onPressed: _showBatchScheduleDialog,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
              child: Row(
                children: [
                  _buildFilterChip(
                    'all',
                    'Összes (${counts.total})',
                    Colors.amberAccent,
                  ),
                  const SizedBox(width: 8),
                  _buildFilterChip(
                    'red',
                    'Kritikus (${counts.red})',
                    Colors.redAccent,
                  ),
                  const SizedBox(width: 8),
                  _buildFilterChip(
                    'orange',
                    'Sürgős (${counts.orange})',
                    Colors.orangeAccent,
                  ),
                  const SizedBox(width: 8),
                  _buildFilterChip(
                    'yellow',
                    'Közelgő (${counts.yellow})',
                    Colors.amber,
                  ),
                  const SizedBox(width: 8),
                  _buildFilterChip(
                    'green',
                    'Tervezett (${counts.green})',
                    Colors.greenAccent,
                  ),
                ],
              ),
            ),
            if (_hiveIdFilter != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Kaptárszűrő: ${widget.repository.resolveTargetDisplayName(_hiveIdFilter!)}',
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _hiveIdFilter = null),
                      child: const Text(
                        'Szűrő törlése',
                        style: TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: filteredGroups.isEmpty
                  ? const Center(
                      child: Text(
                        'Nincs teendő a kiválasztott szűrővel.',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(14),
                      itemCount: filteredGroups.length,
                      itemBuilder: (context, idx) {
                        final GroupedCalendarTask group = filteredGroups[idx];
                        final Color urgColor = _urgencyColor(
                          group.worstUrgencyCode,
                        );
                        final String hiveSummary = group.coversAllHives
                            ? 'Minden aktív család (${group.affectedHiveCount} db)'
                            : group.uniqueHiveNames.join(', ');

                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFF141428),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: urgColor.withAlpha(150),
                              width: 1.4,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.event_note,
                                    color: urgColor,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      group.displayTitle,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _formatDateLabel(
                                      group.dayDate,
                                      group.diffDays,
                                    ),
                                    style: TextStyle(
                                      color: urgColor,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                hiveSummary,
                                style: const TextStyle(
                                  color: Colors.tealAccent,
                                  fontSize: 12,
                                ),
                              ),
                              if (group.sampleDescription.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  group.sampleDescription,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (group.entries.isNotEmpty &&
                                      widget.onOpenHiveOnMap != null)
                                    TextButton.icon(
                                      onPressed: () {
                                        final h = widget.repository.getHiveById(
                                          group.entries.first.hiveId,
                                        );
                                        if (h != null) {
                                          Navigator.pop(context);
                                          widget.onOpenHiveOnMap!(h);
                                        }
                                      },
                                      icon: const Icon(
                                        Icons.map_outlined,
                                        color: Colors.amberAccent,
                                        size: 17,
                                      ),
                                      label: const Text(
                                        'Térképen',
                                        style: TextStyle(
                                          color: Colors.amberAccent,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  if (group.hasCompletableScheduledEntries)
                                    ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.teal,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                      ),
                                      onPressed: () {
                                        widget.repository.completeGroupedTask(
                                          group,
                                        );
                                      },
                                      icon: const Icon(Icons.check, size: 16),
                                      label: const Text(
                                        'Kész',
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                ],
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
        onPressed: _showBatchScheduleDialog,
        icon: const Icon(Icons.add),
        label: const Text(
          'Új teendő',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _buildFilterChip(String code, String label, Color color) {
    final bool selected = _urgencyFilter == code;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          color: selected ? Colors.black : color,
          fontWeight: FontWeight.bold,
          fontSize: 12,
        ),
      ),
      selected: selected,
      selectedColor: color,
      backgroundColor: const Color(0xFF141428),
      side: BorderSide(color: color.withAlpha(140)),
      onSelected: (_) => setState(() => _urgencyFilter = code),
    );
  }
}
