// Office dashboard screen and dynamic catalog data model.
//
// Hosts [CatalogItem] for configurable master data (sites, colony functions,
// box/accessory types, treatment protocols, and feed types) and
// [OfficeDashboardScreen], which provides site-level colony summaries,
// SLIX NFC frame management shortcuts, hive history overviews, and
// asset/catalog registration entry points.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../services/scan_input_validator.dart';
import '../widgets/hive_tower_icon.dart';
import '../widgets/honey_pot_icon.dart';
import '../widgets/safe_camera_controller.dart';
import 'frame_management_screen.dart';
import 'office_history_screen.dart';
import 'qr_code_generator_screen.dart';
import 'weekly_calendar_screen.dart';
import 'workflow_editor_screen.dart';

part 'office_dashboard_dialogs_part.dart';
part 'office_item_registration_part.dart';

// ============================================================================
// DYNAMIC MASTER DATA MODEL (Used for configurable database catalog items)
// ============================================================================
/// Represents a configurable master-data entry grouped by [category].
///
/// Used across the office dashboard and registration workflows for sites,
/// colony functions, box/accessory types, treatment protocols, and feed types.
class CatalogItem {
  final String category;
  final String code;
  final String label;
  final String? defaultSize;
  final String iconName;
  final String colorHex;
  final int sortOrder;

  /// Creates a [CatalogItem] with optional default size, icon, color, and sort order.
  CatalogItem({
    required this.category,
    required this.code,
    required this.label,
    this.defaultSize,
    this.iconName = 'hive',
    this.colorHex = '#FFD740',
    this.sortOrder = 0,
  });

  /// Deserializes a [CatalogItem] from a JSON map returned by storage/Supabase.
  factory CatalogItem.fromJson(Map<String, dynamic> json) {
    return CatalogItem(
      category: json['category'] ?? '',
      code: json['code'] ?? '',
      label: json['label'] ?? '',
      defaultSize: json['default_size'],
      iconName: json['icon_name'] ?? 'hive',
      colorHex: json['color_hex'] ?? '#FFD740',
      sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
    );
  }

  /// Serializes this catalog item into a JSON map for persistence.
  Map<String, dynamic> toJson() => {
    'category': category,
    'code': code,
    'label': label,
    'default_size': defaultSize,
    'icon_name': iconName,
    'color_hex': colorHex,
    'sort_order': sortOrder,
  };

  /// Parses [colorHex] into a Flutter [Color], falling back to amber accent on error.
  Color get color {
    try {
      final clean = colorHex.replaceAll('#', '');
      return Color(int.parse('FF$clean', radix: 16));
    } catch (_) {
      return Colors.amberAccent;
    }
  }

  /// Whether this item should render using the custom [HoneyPotIcon] widget.
  bool get isHoneyPotIcon =>
      iconName == 'breakfast_dining' || iconName == 'honey_pot';

  /// Builds the appropriate icon widget (custom honey pot or Material [Icon]).
  Widget buildIconWidget({required double size, Color? overrideColor}) {
    final Color c = overrideColor ?? color;
    if (isHoneyPotIcon) {
      return HoneyPotIcon(size: size, color: c);
    }
    return Icon(icon, color: c, size: size);
  }

  /// Maps [iconName] to a Material [IconData].
  IconData get icon {
    switch (iconName) {
      case 'breakfast_dining':
        return Icons.breakfast_dining;
      case 'local_florist':
        return Icons.local_florist;
      case 'texture':
        return Icons.texture;
      case 'water_drop':
        return Icons.water_drop;
      case 'workspace_premium':
        return Icons.workspace_premium;
      case 'male':
        return Icons.male;
      case 'bolt':
        return Icons.bolt;
      case 'child_care':
        return Icons.child_care;
      case 'group':
        return Icons.group;
      case 'inventory_2':
        return Icons.inventory_2;
      case 'extension':
        return Icons.extension;
      case 'air':
        return Icons.air;
      case 'medication':
        return Icons.medication;
      case 'roofing':
        return Icons.roofing;
      case 'bug_report':
        return Icons.bug_report;
      case 'cloud':
        return Icons.cloud;
      case 'pest_control':
        return Icons.pest_control;
      case 'opacity':
        return Icons.opacity;
      case 'layers':
        return Icons.layers;
      case 'location_on':
        return Icons.location_on;
      default:
        return Icons.hive;
    }
  }
}

// ============================================================================
// OFFICE DASHBOARD SCREEN
// ============================================================================
/// Main office management dashboard screen.
///
/// Displays apiary site selection, colony breakdowns by function, an optional
/// per-hive status/task list, SLIX NFC frame management cards, history log
/// quick-filters, and actions to register items or add catalog types.
class OfficeDashboardScreen extends StatefulWidget {
  final HiveRepository repository;

  const OfficeDashboardScreen({super.key, required this.repository});

  @override
  State<OfficeDashboardScreen> createState() => _OfficeDashboardScreenState();
}

/// State for [OfficeDashboardScreen], managing site filtering, catalog merging,
/// and dashboard layout state.
class _OfficeDashboardScreenState extends State<OfficeDashboardScreen> {
  late String _selectedSiteCode;
  /// Helper allowing part-file extensions to trigger a widget rebuild safely.
  void _runSetState(VoidCallback fn) => setState(fn);
  bool _showSiteHiveList = false;

  // Built-in default catalog items covering sites, colony functions, boxes, accessories, protocols, and feeds.
  final List<CatalogItem> _catalogs = [
    CatalogItem(
      category: 'site',
      code: 'site_main',
      label: 'Fő telephely (Időjárás-állomás & Szerver)',
      iconName: 'location_on',
      colorHex: '#FFD740',
    ),
    CatalogItem(
      category: 'site',
      code: 'site_ext_1',
      label: 'Telephely #2 (Külső)',
      iconName: 'location_on',
      colorHex: '#64FFDA',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'meztermeles',
      label: 'Méztermelés',
      iconName: 'breakfast_dining',
      colorHex: '#FFD740',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'viragpor',
      label: 'Virágpor',
      iconName: 'local_florist',
      colorHex: '#FFAB40',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'propolisz',
      label: 'Propolisz',
      iconName: 'texture',
      colorHex: '#A1887F',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'mehpempo',
      label: 'Méhpempő',
      iconName: 'water_drop',
      colorHex: '#40C4FF',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'anyacsalad',
      label: 'Anyacsalád',
      iconName: 'workspace_premium',
      colorHex: '#E040FB',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'apacsalad',
      label: 'Apacsalád',
      iconName: 'male',
      colorHex: '#448AFF',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'starter',
      label: 'Starter',
      iconName: 'bolt',
      colorHex: '#FFFF00',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'dajka',
      label: 'Dajkacsalád',
      iconName: 'child_care',
      colorHex: '#FF4081',
    ),
    CatalogItem(
      category: 'family_function',
      code: 'donor',
      label: 'Donor család',
      iconName: 'group',
      colorHex: '#64FFDA',
    ),
    CatalogItem(
      category: 'box_type',
      code: 'box',
      label: 'Fiók (Teljes / Dadant)',
      defaultSize: 'dadant',
      iconName: 'inventory_2',
      colorHex: '#64FFDA',
    ),
    CatalogItem(
      category: 'box_type',
      code: 'half_box',
      label: 'Fiók (1/2 / Félfiók)',
      defaultSize: 'fel_dadant',
      iconName: 'inventory_2',
      colorHex: '#FFD740',
    ),
    CatalogItem(
      category: 'box_type',
      code: 'queen_excluder',
      label: 'Anyarács',
      defaultSize: '',
      iconName: 'grid_4x4',
      colorHex: '#00E5FF',
    ),
    CatalogItem(
      category: 'box_type',
      code: 'escapement',
      label: 'Szöktető',
      defaultSize: 'dadant',
      iconName: 'filter_alt',
      colorHex: '#FFAB40',
    ),
    CatalogItem(
      category: 'accessory_type',
      code: 'feeder',
      label: 'Tetőetető (szintmérős)',
      defaultSize: 'dadant',
      iconName: 'water_drop',
      colorHex: '#40C4FF',
    ),
    CatalogItem(
      category: 'accessory_type',
      code: 'vent',
      label: 'Szellőző',
      defaultSize: 'dadant',
      iconName: 'air',
      colorHex: '#40C4FF',
    ),
    CatalogItem(
      category: 'accessory_type',
      code: 'pollen_trap',
      label: 'Virágporgyűjtő',
      defaultSize: 'dadant',
      iconName: 'local_florist',
      colorHex: '#FFAB40',
    ),
    CatalogItem(
      category: 'accessory_type',
      code: 'treatment_strip',
      label: 'Kezelőlap hordozó',
      defaultSize: 'dadant',
      iconName: 'medication',
      colorHex: '#E040FB',
    ),
    CatalogItem(
      category: 'accessory_type',
      code: 'roof',
      label: 'Tető',
      defaultSize: 'dadant',
      iconName: 'roofing',
      colorHex: '#90A4AE',
    ),
    CatalogItem(
      category: 'protocol',
      code: 'none',
      label: 'Nincs aktív kezelés',
      iconName: 'hive',
      colorHex: '#9E9E9E',
    ),
    CatalogItem(
      category: 'protocol',
      code: 'oxalsav_egyszeri',
      label: 'Oxálsav (egyszeri)',
      iconName: 'cloud',
      colorHex: '#40C4FF',
    ),
    CatalogItem(
      category: 'protocol',
      code: 'oxalsav_sorozat',
      label: 'Oxálsav (sorozat)',
      iconName: 'cloud',
      colorHex: '#00B0FF',
    ),
    CatalogItem(
      category: 'protocol',
      code: 'hangyasav',
      label: 'Hangyasav',
      iconName: 'pest_control',
      colorHex: '#FF5252',
    ),
    CatalogItem(
      category: 'protocol',
      code: 'tarto_hordozo',
      label: 'Tartós hordozó (csík)',
      iconName: 'medication',
      colorHex: '#E040FB',
    ),
    CatalogItem(
      category: 'feed_type',
      code: 'szirup_1_1',
      label: 'Cukorszirup 1:1 (Serkentő)',
      defaultSize: 'liter',
      iconName: 'opacity',
      colorHex: '#FFAB40',
    ),
    CatalogItem(
      category: 'feed_type',
      code: 'szirup_3_2',
      label: 'Cukorszirup 3:2 (Téli élelem)',
      defaultSize: 'liter',
      iconName: 'opacity',
      colorHex: '#FF6D00',
    ),
    CatalogItem(
      category: 'feed_type',
      code: 'invert_szirup',
      label: 'Invertszirup',
      defaultSize: 'liter',
      iconName: 'water_drop',
      colorHex: '#FFD740',
    ),
    CatalogItem(
      category: 'feed_type',
      code: 'cukorlepeny',
      label: 'Cukorlepény (Natúr)',
      defaultSize: 'kg',
      iconName: 'layers',
      colorHex: '#FFF59D',
    ),
    CatalogItem(
      category: 'feed_type',
      code: 'pollen_lepeny',
      label: 'Virágporos lepény',
      defaultSize: 'kg',
      iconName: 'local_florist',
      colorHex: '#DCE775',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _mergeCustomCatalogsFromRepository();
    _selectedSiteCode = _getByCategory('site').first.code;
  }

  /// Appends any custom catalog entries saved in [HiveRepository] without duplicating built-ins.
  void _mergeCustomCatalogsFromRepository() {
    for (final raw in widget.repository.customCatalogItems) {
      final item = CatalogItem.fromJson(raw);
      if (item.code.isEmpty || item.category.isEmpty) continue;
      final exists = _catalogs.any(
        (c) => c.code == item.code && c.category == item.category,
      );
      if (!exists) {
        _catalogs.add(item);
      }
    }
  }

  /// Returns all catalog items belonging to the given [category].
  List<CatalogItem> _getByCategory(String category) {
    return _catalogs.where((c) => c.category == category).toList();
  }

  /// Resolves a raw colony function code (including legacy aliases) to its [CatalogItem].
  CatalogItem _resolveFunctionItem(String? rawCode) {
    final clean = (rawCode ?? 'meztermeles').trim().toLowerCase();
    final functions = _getByCategory('family_function');
    for (final item in functions) {
      if (item.code == clean) return item;
    }
    if (clean == 'gyujto_mez' || clean == 'méz') {
      return functions.firstWhere(
        (e) => e.code == 'meztermeles',
        orElse: () => functions.first,
      );
    }
    if (clean == 'viragpor_termeles' || clean == 'pollen') {
      return functions.firstWhere(
        (e) => e.code == 'viragpor',
        orElse: () => functions.first,
      );
    }
    return functions.first;
  }

  /// Returns hives belonging to the currently selected apiary site.
  List<HiveData> _getHivesForSelectedSite() {
    if (_selectedSiteCode == 'site_main') {
      return widget.repository.hives;
    }
    return [];
  }

  /// Builds a high-error-correction QR code widget sized in millimeters for PDF printing.
  pw.Widget _buildPdfQrCode({
    required String code,
    required double sizeMm,
  }) {
    return pw.BarcodeWidget(
      barcode: pw.Barcode.qrCode(
        errorCorrectLevel: pw.BarcodeQRCorrectionLevel.high,
      ),
      data: code,
      width: sizeMm * PdfPageFormat.mm,
      height: sizeMm * PdfPageFormat.mm,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Aggregate colony counts by resolved function for the selected site.
    final sites = _getByCategory('site');
    final siteHives = _getHivesForSelectedSite();

    final Map<String, int> functionCounts = {};
    for (final hive in siteHives) {
      final resolved = _resolveFunctionItem(hive.familyFunction);
      functionCounts[resolved.code] = (functionCounts[resolved.code] ?? 0) + 1;
    }

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141428),
        foregroundColor: Colors.amberAccent,
        title: const Row(
          children: [
            Icon(Icons.desktop_windows, color: Colors.amberAccent, size: 22),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Iroda',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        // Top toolbar actions: QR generator, workflow editor, weekly calendar, and Supabase sync.
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_2_rounded, color: Colors.amberAccent),
            tooltip: 'QR-kódok generálása',
            onPressed: () => _openQrCodeGenerator(),
          ),
          IconButton(
            icon: const Icon(Icons.schedule, color: Colors.amberAccent),
            tooltip: 'Folyamatok & Időzítések szerkesztése',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) =>
                      WorkflowEditorScreen(repository: widget.repository),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.calendar_month, color: Colors.amberAccent),
            tooltip: 'Heti Feladatnaptár (Csoportosított)',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) =>
                      WeeklyCalendarScreen(repository: widget.repository),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.sync, color: Colors.tealAccent),
            tooltip: 'Szinkronizálás a Supabase-szel',
            onPressed: () async {
              await widget.repository.syncWithSupabase();
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Apiary site selector dropdown card.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF141428),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.amber.withAlpha(80)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.location_on,
                    color: Colors.amberAccent,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    'Telephely:',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButton<String>(
                      value: _selectedSiteCode,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      isExpanded: true,
                      underline: const SizedBox(),
                      items: sites
                          .map(
                            (s) => DropdownMenuItem(
                              value: s.code,
                              child: Text(s.label),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _selectedSiteCode = val);
                        }
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Colony count breakdown by function and optional expandable per-hive list.
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF141428),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.hive,
                        color: Colors.amberAccent,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Családok funkció szerint (${siteHives.length} db)',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (siteHives.isNotEmpty)
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.tealAccent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () {
                            setState(() {
                              _showSiteHiveList = !_showSiteHiveList;
                            });
                          },
                          icon: Icon(
                            _showSiteHiveList
                                ? Icons.expand_less
                                : Icons.expand_more,
                            size: 16,
                          ),
                          label: Text(
                            _showSiteHiveList ? 'Elrejtés' : 'Kaptárlista',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  if (siteHives.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'Ezen a telephelyen jelenleg nincs rögzített kaptár.',
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                    )
                  else ...[
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const double spacing = 8.0;
                        final double itemWidth =
                            (constraints.maxWidth - (spacing * 2)) / 3;

                        final activeEntries = functionCounts.entries
                            .where((entry) => entry.value > 0)
                            .toList();

                        return Wrap(
                          spacing: spacing,
                          runSpacing: spacing,
                          children: activeEntries.map((entry) {
                            final item = _resolveFunctionItem(entry.key);
                            return SizedBox(
                              width: itemWidth,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                  horizontal: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0F172A),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: item.color.withAlpha(80),
                                  ),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    item.buildIconWidget(size: 18),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${entry.value} db',
                                      style: TextStyle(
                                        color: item.color,
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      item.label,
                                      textAlign: TextAlign.center,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }).toList(),
                        );
                      },
                    ),

                    // Expandable per-hive rows showing badges, next-task urgency, and history link.
                    if (_showSiteHiveList) ...[
                      const Divider(color: Colors.white12, height: 24),
                      ...siteHives.map((hive) {
                        final item = _resolveFunctionItem(hive.familyFunction);
                        final nextTask = widget.repository
                            .getNextTaskOverviewForHive(hive);
                        // Map task urgency level to its badge indicator color.
                        Color? taskCol;
                        if (nextTask != null) {
                          switch (nextTask.urgencyCode) {
                            case 'flashing_red':
                            case 'red':
                              taskCol = Colors.redAccent;
                              break;
                            case 'flashing_orange':
                              taskCol = const Color(0xFFFF6D00);
                              break;
                            case 'orange':
                              taskCol = Colors.orangeAccent;
                              break;
                            case 'yellow':
                              taskCol = Colors.amberAccent;
                              break;
                            default:
                              taskCol = Colors.greenAccent;
                          }
                        }
                        return InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => OfficeHistoryScreen(
                                  repository: widget.repository,
                                  initialHiveFilter: hive.id,
                                ),
                              ),
                            );
                          },
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white10),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Row(
                                    children: [
                                      item.buildIconWidget(size: 16),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          hive.name,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      if (hive
                                          .isRelapsedAfterStrengthening) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.all(2),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFDC2626),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: Colors.amberAccent,
                                              width: 1.2,
                                            ),
                                          ),
                                          child: const Icon(
                                            Icons.priority_high_rounded,
                                            color: Colors.white,
                                            size: 12,
                                          ),
                                        ),
                                      ] else if (hive.isTopPerformer) ...[
                                        const SizedBox(width: 6),
                                        const Icon(
                                          Icons.star,
                                          color: Colors.amberAccent,
                                          size: 15,
                                        ),
                                      ],
                                      if (hive.hasExtraBoxes) ...[
                                        const SizedBox(width: 6),
                                        HiveTowerIcon(
                                          size: 15,
                                          color: hive.requiresSpanifer
                                              ? Colors.orangeAccent
                                              : Colors.amberAccent,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (nextTask != null &&
                                        taskCol != null) ...[
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: nextTask.isBlinking
                                              ? taskCol
                                              : taskCol.withAlpha(35),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          border: Border.all(
                                            color: taskCol,
                                            width: 1.1,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              nextTask.isBlinking
                                                  ? Icons.notifications_active
                                                  : Icons.event_note,
                                              size: 11,
                                              color: nextTask.isBlinking
                                                  ? Colors.white
                                                  : taskCol,
                                            ),
                                            const SizedBox(width: 3),
                                            Text(
                                              nextTask.shortLabel,
                                              style: TextStyle(
                                                color: nextTask.isBlinking
                                                    ? Colors.white
                                                    : taskCol,
                                                fontSize: 10,
                                                fontWeight: FontWeight.w900,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: item.color.withAlpha(30),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        item.label,
                                        style: TextStyle(
                                          color: item.color,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    const Icon(
                                      Icons.manage_history_rounded,
                                      color: Colors.white54,
                                      size: 17,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            // FRAME MANAGEMENT (SLIX NFC) – Toggled on/off in Settings.
            ListenableBuilder(
              listenable: widget.repository,
              builder: (context, _) {
                final bool enabled = widget.repository.frameManagementEnabled;
                if (!enabled) {
                  return const SizedBox.shrink();
                }
                final int totalFrames = widget.repository.frames.length;
                final int dueFrames =
                    widget.repository.framesDueForRefurbishmentCount;
                final Map<String, int> fnCounts =
                    widget.repository.frameCountsByFunction;

                // Local helper to launch FrameManagementScreen on the requested tab.
                void openFrames(int tabIndex) {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => FrameManagementScreen(
                        repository: widget.repository,
                        initialTabIndex: tabIndex,
                        sourceLabel: 'Iroda',
                      ),
                    ),
                  );
                }

                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141428),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.amberAccent.withAlpha(110),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.nfc,
                              color: Colors.amberAccent,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Keretmenedzsment (SLIX NFC)',
                                    style: TextStyle(
                                      color: Colors.amberAccent,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    '$totalFrames db keret nyilvántartva • $dueFrames db kifőzésre érett',
                                    style: const TextStyle(
                                      color: Colors.white54,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (fnCounts.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: fnCounts.entries.map((e) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0F172A),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.amber.withAlpha(70),
                                  ),
                                ),
                                child: Text(
                                  '${BeeFrame.functionLabel(e.key)}: ${e.value} db',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 42,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.amber,
                                    foregroundColor: Colors.black,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: () => openFrames(0),
                                  icon: const Icon(Icons.sensors, size: 18),
                                  label: const Text(
                                    'Csoportos NFC',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SizedBox(
                                height: 42,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.tealAccent,
                                    side: const BorderSide(
                                      color: Colors.tealAccent,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: () => openFrames(2),
                                  icon: const Icon(Icons.inventory_2, size: 17),
                                  label: const Text(
                                    'Készlet & Kifőzés',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),

            // Hive log & history summary card with category breakdown shortcuts.
            ListenableBuilder(
              listenable: widget.repository,
              builder: (context, _) {
                final logs = widget.repository.historyLogs;
                int boxEvents = 0;
                int zubehorEvents = 0;
                int treatmentEvents = 0;
                int classEvents = 0;
                for (final e in logs) {
                  switch (e.mainCategory) {
                    case 'boxes':
                      boxEvents++;
                      break;
                    case 'zubehor':
                      zubehorEvents++;
                      break;
                    case 'treatments':
                      treatmentEvents++;
                      break;
                    case 'classification':
                      classEvents++;
                      break;
                  }
                }

                // Local helper to open OfficeHistoryScreen pre-filtered to a category.
                void openHistory({String category = 'all'}) {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => OfficeHistoryScreen(
                        repository: widget.repository,
                        initialCategory: category,
                      ),
                    ),
                  );
                }

                // Local helper to build one compact category count tile inside the history card.
                Widget miniCatButton({
                  required String cat,
                  required String label,
                  required int count,
                  required IconData icon,
                  required Color color,
                }) {
                  return Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => openHistory(category: cat),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: color.withAlpha(90)),
                        ),
                        child: Column(
                          children: [
                            Icon(icon, color: color, size: 17),
                            const SizedBox(height: 3),
                            Text(
                              '$count',
                              style: TextStyle(
                                color: color,
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                fontFamily: 'monospace',
                              ),
                            ),
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }

                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141428),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.tealAccent.withAlpha(100)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.manage_history_rounded,
                            color: Colors.tealAccent,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Kaptárnapló & Előzmények (${logs.length} bejegyzés)',
                              style: const TextStyle(
                                color: Colors.tealAccent,
                                fontSize: 13.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          miniCatButton(
                            cat: 'boxes',
                            label: 'Fiókok (+/−)',
                            count: boxEvents,
                            icon: Icons.inventory_2_rounded,
                            color: const Color(0xFF10B981),
                          ),
                          const SizedBox(width: 6),
                          miniCatButton(
                            cat: 'zubehor',
                            label: 'Zubehör',
                            count: zubehorEvents,
                            icon: Icons.extension_rounded,
                            color: const Color(0xFF14B8A6),
                          ),
                          const SizedBox(width: 6),
                          miniCatButton(
                            cat: 'treatments',
                            label: 'Kezelések',
                            count: treatmentEvents,
                            icon: Icons.medical_services_rounded,
                            color: const Color(0xFFEC4899),
                          ),
                          const SizedBox(width: 6),
                          miniCatButton(
                            cat: 'classification',
                            label: 'Osztályozás',
                            count: classEvents,
                            icon: Icons.workspace_premium_rounded,
                            color: const Color(0xFFFBBF24),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 44,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0D9488),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () => openHistory(),
                          icon: const Icon(Icons.timeline_rounded, size: 20),
                          label: const Text(
                            'Teljes Kaptárnapló Megnyitása',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 16),

            // Primary action button to launch the new asset registration wizard.
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1E293B),
                  foregroundColor: Colors.amberAccent,
                  side: const BorderSide(color: Colors.amberAccent),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _openRegistrationPage,
                icon: const Icon(Icons.add_task, size: 20),
                label: const Text(
                  'Új elem regisztrációja (Varázsló)',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Secondary action button to add a custom catalog entry.
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.amberAccent,
                  side: const BorderSide(color: Colors.amberAccent),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _showAddCatalogItemDialog,
                icon: const Icon(Icons.add_circle_outline, size: 20),
                label: const Text(
                  'Új típus felvétele katalógusba',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

