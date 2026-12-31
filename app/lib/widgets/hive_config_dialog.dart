// Full-screen hive tower configuration dialog and core business logic.
// Allows beekeepers to add/reorder/remove hive boxes and accessories with
// system compatibility checks, height/spanifer limits, disease/lock guards,
// Demaree mode toggling, colony status updates, and GPS repositioning.
// Split with `hive_config_widgets_part.dart` and `hive_config_dialogs_part.dart`.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../hive_model.dart';
import '../screens/brood_box_control_screen.dart';
import '../services/hive_repository.dart';
import '../services/nfc_frame_service.dart';
import 'candy_icon.dart';
import 'help_bubble.dart';
import 'hive_tower_icon.dart';
import 'queen_replacement_dialog.dart';
import 'slix_box_frame_scanner_dialog.dart';
import 'weak_colony_warning_dialog.dart';

part 'hive_config_widgets_part.dart';
part 'hive_config_dialogs_part.dart';

/// Backward-compatible alias for [HiveConfigDialog].
typedef HiveSetupDialog = HiveConfigDialog;

/// Full-screen modal dialog for configuring a hive's vertical tower stack,
/// colony status, family function, and physical GPS/entrance orientation.
class HiveConfigDialog extends StatefulWidget {
  /// Optional hive to pre-select when opening; if null, defaults to the first hive in [HiveRepository].
  final HiveData? selectedHive;
  const HiveConfigDialog({super.key, this.selectedHive});

  @override
  State<HiveConfigDialog> createState() => _HiveConfigDialogState();
}

class _HiveConfigDialogState extends State<HiveConfigDialog> {
  final HiveRepository _repository = HiveRepository.instance;
  HiveData? _activeHive;

  /// Helper passed to extension parts so they can trigger `setState` on this State.
  void _runSetState(VoidCallback fn) => setState(fn);

  // Selected addition category and element/size defaults:
  // 'box' = Generic box (below queen excluder = brood, above = honey super, or top brood in Demaree mode)
  // 'queen_excluder' = Queen excluder quick selection
  // 'accessory' = Roof feeder, bee escape, pollen trap, propolis grid, vent, roof
  String _addCategory = 'box';
  String _newBoxType = 'box';
  String _newBoxSize = 'dadant';

  // Supported hive frame/box standards displayed as glove-friendly selection buttons.
  static const List<Map<String, String>> _sizeOptions = [
    {'id': 'dadant', 'label': 'Dadant'},
    {'id': 'fel_dadant', 'label': '1/2 Dadant'},
    {'id': 'hunor', 'label': 'Hunor'},
    {'id': 'nb', 'label': 'NB'},
    {'id': 'fel_nb', 'label': '1/2 NB'},
    {'id': 'langstroth', 'label': 'Langstroth'},
    {'id': 'fel_langstroth', 'label': '1/2 Langstroth'},
  ];

  @override
  void initState() {
    super.initState();
    // Resolve the live repository instance so mutations stay synchronized with other views.
    _activeHive = widget.selectedHive != null
        ? _repository.resolveLiveHive(widget.selectedHive!)
        : (_repository.hives.isNotEmpty ? _repository.hives.first : null);
    _syncDefaultSizeWithHive();
  }

  /// Notifies repository listeners of any edits and pops the dialog with [_activeHive].
  void _finishAndClose() {
    if (_activeHive != null) {
      if (widget.selectedHive != null &&
          widget.selectedHive!.id == _activeHive!.id) {
        _repository.notifyHiveChanged(_activeHive);
        _repository.resolveLiveHive(widget.selectedHive!);
      } else {
        _repository.notifyHiveChanged(_activeHive);
      }
    } else {
      _repository.notifyHiveChanged();
    }
    Navigator.pop(context, _activeHive);
  }

  /// Determines the standard box system already used on [_activeHive]
  /// (`'dadant'`, `'nb_hunor'`, or `'langstroth'`), or returns `null` if the
  /// hive does not yet contain any real boxes.
  String? _getActiveHiveSystem() {
    if (_activeHive == null) return null;
    // Prefer an existing brood box as the canonical base system.
    for (final b in _activeHive!.boxes) {
      final sz = b.size.trim().toLowerCase();
      if (_isBroodBox(b.type) &&
          sz.isNotEmpty &&
          sz != 'bottom' &&
          sz != 'none') {
        return _normalizeSystem(b.size);
      }
    }
    // Fall back to any other real box already mounted on the tower.
    for (final b in _activeHive!.boxes) {
      final sz = b.size.trim().toLowerCase();
      if (_isRealBox(b.type) &&
          sz.isNotEmpty &&
          sz != 'bottom' &&
          sz != 'none') {
        return _normalizeSystem(b.size);
      }
    }
    return null;
  }

  /// Returns only size options compatible with the active hive's base box system.
  /// If no base box exists yet, all standard sizes are returned.
  List<Map<String, String>> _getCompatibleSizeOptions() {
    final String? sys = _getActiveHiveSystem();
    if (sys == null) return _sizeOptions;
    return _sizeOptions
        .where((opt) => _normalizeSystem(opt['id']!) == sys)
        .toList();
  }

  /// Chooses a sensible default box size (full vs. half-depth) based on the
  /// active hive's system and whether boxes are being added above a queen excluder.
  void _syncDefaultSizeWithHive() {
    if (_activeHive == null) return;
    final String? sys = _getActiveHiveSystem();
    final bool aboveExcluder =
        _activeHive!.hasQueenExcluder && !_activeHive!.isDemaree;
    if (sys == 'dadant') {
      _newBoxSize = aboveExcluder ? 'fel_dadant' : 'dadant';
    } else if (sys == 'nb_hunor') {
      final hasHunor = _activeHive!.boxes.any(
        (b) => _isRealBox(b.type) && b.size.toLowerCase().contains('hunor'),
      );
      if (aboveExcluder) {
        _newBoxSize = hasHunor ? 'hunor' : 'fel_nb';
      } else {
        _newBoxSize = hasHunor ? 'hunor' : 'nb';
      }
    } else if (sys == 'langstroth') {
      _newBoxSize = aboveExcluder ? 'fel_langstroth' : 'langstroth';
    }
  }

  /// Ensures `_newBoxSize` remains within the compatible size list after hive changes.
  void _ensureValidSelectedSize() {
    final compatible = _getCompatibleSizeOptions();
    if (compatible.isEmpty) return;
    if (!compatible.any((opt) => opt['id'] == _newBoxSize)) {
      _syncDefaultSizeWithHive();
      if (!compatible.any((opt) => opt['id'] == _newBoxSize)) {
        _newBoxSize = compatible.first['id']!;
      }
    }
  }

  /// Returns `true` if [_activeHive] already has a top roof element mounted
  /// (excluding bee escapes and roof feeders whose Hungarian names contain "tető").
  bool get _activeHiveHasRoof =>
      _activeHive != null &&
      _activeHive!.boxes.any((b) {
        final t = b.type.toLowerCase();
        final n = b.name.toLowerCase();
        if (t == 'escapement' ||
            n.contains('szöktet') ||
            n.contains('szoktet') ||
            n.contains('etet')) {
          return false;
        }
        return t == 'roof' || n.contains('tető') || n.contains('teto');
      });

  /// Returns `true` when [type] represents a framed hive box (brood, honey, or Demaree).
  bool _isRealBox(String type) {
    return type == 'box' ||
        type == 'half_box' ||
        type == 'brood_box' ||
        type == 'nest' ||
        type == 'comb_builder' ||
        type == 'demaree' ||
        type == 'honey';
  }

  /// Returns `true` when [type] represents a brood-bearing box.
  bool _isBroodBox(String type) {
    return type == 'brood_box' || type == 'nest' || type == 'demaree';
  }

  /// Maps a raw size string to its canonical hive standard family (`dadant`, `nb_hunor`, `langstroth`).
  String _normalizeSystem(String size) {
    final s = size
        .toLowerCase()
        .replaceAll(' ', '')
        .replaceAll('_', '')
        .replaceAll('/', '');
    if (s.contains('dadant')) return 'dadant';
    if (s.contains('hunor') ||
        s.contains('nb') ||
        s.contains('nagyboczonadi')) {
      return 'nb_hunor';
    }
    if (s.contains('langstroth')) return 'langstroth';
    return s;
  }

  /// Checks whether [newSize] can be stacked on a hive with [existingSize].
  bool _checkCompatibility(String existingSize, String newSize) {
    if (existingSize.trim().isEmpty || newSize.trim().isEmpty) return true;
    final s1 = existingSize.toLowerCase().trim();
    final s2 = newSize.toLowerCase().trim();
    if (s1 == 'bottom' || s2 == 'bottom' || s1 == 'none' || s2 == 'none') {
      return true;
    }
    return _normalizeSystem(existingSize) == _normalizeSystem(newSize);
  }

  /// Resolves the localized Hungarian display name for a [BoxElement],
  /// taking dynamic Demaree/honey/brood roles into account for frame boxes.
  String _getBoxDisplayName(BoxElement box) {
    if (box.isFrameBox && _activeHive != null) {
      final String role = _activeHive!.resolveBoxRole(box);
      if (role == 'demaree') return 'Fészek (Demaree)';
      if (role == 'honey') return 'Méztér';
      return 'Fészek';
    }
    final lowerName = box.name.trim().toLowerCase();
    final lowerType = box.type.trim().toLowerCase();

    if (lowerType == 'broodbox' ||
        lowerType == 'brood_box' ||
        lowerType == 'nest' ||
        lowerType == '8' ||
        lowerName.contains('fészek') ||
        lowerName.contains('feszek') ||
        (lowerName == 'elem' && box.size.toLowerCase() == 'dadant')) {
      return 'Fészekfiók';
    }
    if (lowerType == 'comb_builder' ||
        lowerName.contains('lépépít') ||
        lowerName.contains('lepepit')) {
      return 'Lépépítő';
    }
    if (lowerType == 'demaree' ||
        lowerName.contains('szaporít') ||
        lowerName.contains('szaporit') ||
        lowerName.contains('demaree')) {
      return 'Szaporító (Demaree)';
    }
    if (lowerType == 'honey' ||
        lowerType == '9' ||
        lowerName.contains('méztér') ||
        lowerName.contains('mezter')) {
      return 'Méztér';
    }
    if (lowerType == 'feeder' ||
        lowerType == 'roof_feeder' ||
        lowerType == 'tetoeteto' ||
        lowerType == '10' ||
        lowerName.contains('etető') ||
        lowerName.contains('eteto')) {
      return 'Tetőetető';
    }
    if (lowerType == 'escapement' ||
        lowerType == '13' ||
        lowerName.contains('szöktet') ||
        lowerName.contains('szoktet')) {
      return 'Szöktető';
    }
    if (lowerType == 'vent' ||
        lowerType == '12' ||
        lowerName.contains('szellőz') ||
        lowerName.contains('szelloz')) {
      return 'Szellőző';
    }
    if (lowerType == 'pollen_trap' ||
        lowerType == '11' ||
        lowerName.contains('pollen') ||
        lowerName.contains('virágpor')) {
      return 'Virágporgyűjtő';
    }
    if (lowerType == 'bottom' ||
        lowerType == '15' ||
        lowerName.contains('alj')) {
      return 'Aljdeszka';
    }
    if (lowerType == 'roof' ||
        lowerName.contains('tető') ||
        lowerName.contains('teto')) {
      return 'Tető';
    }
    if (lowerType == 'treatment_strip' || lowerName.contains('kezel')) {
      return 'Kezelőlap hordozó';
    }
    if (lowerType == 'queen_excluder' ||
        lowerName.contains('anyarács') ||
        lowerName.contains('racs')) {
      return 'Anyarács';
    }
    if (isPropolisGridBox(box)) {
      return 'Propoliszháló';
    }

    if (lowerName == 'elem' || lowerName.isEmpty) {
      if (box.type.isNotEmpty && box.type != 'elem') {
        return box.type;
      }
      return 'Kiegészítő elem';
    }
    return box.name;
  }

  /// Formats a raw box size identifier into a readable label (e.g., `1/2 Dadant`).
  String _formatSize(String size) {
    final lower = size.toLowerCase().trim();
    if (isHalfBoxSize(lower)) {
      if (lower.contains('nb')) return '1/2 NB';
      if (lower.contains('lang')) return '1/2 Langstroth';
      return '1/2 Dadant';
    }
    switch (lower) {
      case 'hunor':
        return 'Hunor';
      case 'dadant':
        return 'Dadant';
      case 'langstroth':
      case 'lang_deep':
        return 'Langstroth';
      case 'nb':
      case 'nb_rakodo':
        return 'NB';
      case 'nb_fekvo':
      case 'nagyboczonadi':
        return 'NB Fekvő';
      default:
        return size.isNotEmpty ? size : '';
    }
  }

  /// Strips parenthetical suffixes from [_getBoxDisplayName] except for Demaree boxes.
  String _formatBoxTitle(BoxElement box) {
    final raw = _getBoxDisplayName(box);
    if (raw.contains('Demaree')) return 'Fészek (Demaree)';
    return raw.replaceAll(RegExp(r'\s*\([^)]*\)'), '').trim();
  }

  /// Selects the Material icon representing [box] in the tower stack list.
  IconData _getBoxIcon(BoxElement box) {
    if (box.isFrameBox && _activeHive != null) {
      final String role = _activeHive!.resolveBoxRole(box);
      if (role == 'demaree') return Icons.call_split;
      if (role == 'honey') return Icons.inventory_2;
      return Icons.hive;
    }
    final t = box.type.toLowerCase();
    final n = box.name.toLowerCase();
    if (t == 'roof' || n.contains('tető') || n.contains('teto')) {
      return Icons.roofing;
    }
    if (t == 'feeder' ||
        t == 'roof_feeder' ||
        n.contains('etető') ||
        n.contains('eteto')) {
      return Icons.water_drop;
    }
    if (t == 'vent' || n.contains('szellőz') || n.contains('szelloz')) {
      return Icons.air;
    }
    if (t == 'escapement' ||
        n.contains('szöktet') ||
        n.contains('szoktet')) {
      return Icons.filter_alt;
    }
    if (t == 'comb_builder' || n.contains('lépépít') || n.contains('lepepit')) {
      return Icons.grid_on;
    }
    if (t == 'demaree' || n.contains('szaporít') || n.contains('demaree')) {
      return Icons.call_split;
    }
    if (t == 'queen_excluder' || n.contains('anyarács') || n.contains('racs')) {
      return Icons.grid_4x4;
    }
    if (t == 'honey' || n.contains('méz') || n.contains('mez')) {
      return Icons.inventory_2;
    }
    if (t == 'brood_box' ||
        t == 'nest' ||
        n.contains('fészek') ||
        n.contains('feszek')) {
      return Icons.hive;
    }
    if (isPropolisGridBox(box)) {
      return Icons.texture;
    }
    if (t == 'pollen_trap' ||
        n.contains('pollen') ||
        n.contains('virágpor')) {
      return Icons.grain;
    }
    if (t == 'bottom' || n.contains('alj')) {
      return Icons.crop_portrait;
    }
    return Icons.extension;
  }

  /// Selects the semantic accent color for [box] (red when quarantined).
  Color _getBoxColor(BoxElement box) {
    if (_activeHive?.isQuarantined == true || box.isQuarantined) {
      return Colors.redAccent;
    }
    if (box.isFrameBox && _activeHive != null) {
      final String role = _activeHive!.resolveBoxRole(box);
      if (role == 'demaree') return Colors.purpleAccent;
      if (role == 'honey') return Colors.amber;
      return Colors.amberAccent;
    }
    final t = box.type.toLowerCase();
    final n = box.name.toLowerCase();
    if (t == 'roof' || n.contains('tető') || n.contains('teto')) {
      return Colors.tealAccent;
    }
    if (t == 'feeder' ||
        t == 'roof_feeder' ||
        n.contains('etető') ||
        n.contains('eteto')) {
      return Colors.lightBlueAccent;
    }
    if (t == 'vent' || n.contains('szellőz') || n.contains('szelloz')) {
      return Colors.cyanAccent;
    }
    if (t == 'escapement' ||
        n.contains('szöktet') ||
        n.contains('szoktet')) {
      return Colors.orangeAccent;
    }
    if (t == 'comb_builder' || n.contains('lépépít') || n.contains('lepepit')) {
      return Colors.tealAccent;
    }
    if (t == 'demaree' || n.contains('szaporít') || n.contains('demaree')) {
      return Colors.purpleAccent;
    }
    if (t == 'queen_excluder' || n.contains('anyarács') || n.contains('racs')) {
      return Colors.cyanAccent;
    }
    if (t == 'honey' || n.contains('méz') || n.contains('mez')) {
      return Colors.amber;
    }
    if (t == 'brood_box' ||
        t == 'nest' ||
        n.contains('fészek') ||
        n.contains('feszek')) {
      return Colors.amberAccent;
    }
    if (t == 'pollen_trap' ||
        n.contains('pollen') ||
        n.contains('virágpor')) {
      return Colors.deepOrangeAccent;
    }
    if (isPropolisGridBox(box)) {
      return Colors.amberAccent;
    }
    if (t == 'bottom' || n.contains('alj')) {
      return Colors.deepOrangeAccent;
    }
    return Colors.tealAccent;
  }

  /// Returns the accessory tile definitions shown under the "Kellékek" tab,
  /// omitting the roof option once the hive already has a roof.
  List<Map<String, dynamic>> _getAccessoryOptions() {
    return [
      {
        'id': 'feeder',
        'label': 'Tetőetető',
        'icon': Icons.water_drop,
        'color': Colors.lightBlueAccent,
      },
      {
        'id': 'pollen_trap',
        'label': 'Virágpor-\ngyűjtő',
        'icon': Icons.grain,
        'color': Colors.deepOrangeAccent,
      },
      {
        'id': 'propolis_grid',
        'label': 'Propolisz-\nháló',
        'icon': Icons.texture,
        'color': Colors.amberAccent,
      },
      {
        'id': 'vent',
        'label': 'Szellőző',
        'icon': Icons.air,
        'color': Colors.cyanAccent,
      },
      if (!_activeHiveHasRoof)
        {
          'id': 'roof',
          'label': 'Tető',
          'icon': Icons.roofing,
          'color': Colors.tealAccent,
        },
    ];
  }

  /// Returns the formatted label of the currently selected element to add.
  String _getSelectedElementLabel() {
    switch (_newBoxType) {
      case 'box':
      case 'brood_box':
      case 'comb_builder':
      case 'demaree':
      case 'honey':
        return 'Fiók (${_formatSize(_newBoxSize)})';
      case 'feeder':
        return 'Tetőetető';
      case 'escapement':
        return 'Szöktető';
      case 'queen_excluder':
        return 'Anyarács';
      case 'pollen_trap':
        return 'Virágporgyűjtő';
      case 'propolis_grid':
        return 'Propoliszháló';
      case 'vent':
        return 'Szellőző';
      case 'roof':
        return 'Tető';
      default:
        return _newBoxType;
    }
  }

  /// Validates and runs all safety/compatibility checks before adding the
  /// currently selected box or accessory to [_activeHive].
  /// Guards against locked hives, AFB quarantine, duplicate roof/propolis grid,
  /// box-system mismatch, max tower height, weak colonies, spanifer threshold,
  /// family-function mismatch, oxalic sublimation, feeder/honey, pollen/honey,
  /// and propolis conflicts.
  void _addNewElementToActiveHive() {
    if (_activeHive == null) return;

    // Guard 1: Time-locked hive warning (e.g., after queen replacement).
    if (_activeHive!.isLocked) {
      showLockedHiveWarningDialog(
        context: context,
        hive: _activeHive!,
        repository: _repository,
      );
      return;
    }

    // Guard 2: American Foulbrood quarantine locks all tower modifications.
    if (_activeHive!.isQuarantined) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '⚠️ ZÁRLAT: Nyúlós költésrothadás miatt a teljes torony karantén alatt áll, nem bővíthető!',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    // Guard 3: Only one roof and one propolis grid are allowed per tower.
    if (_newBoxType == 'roof' && _activeHiveHasRoof) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'A kaptárnak már van teteje! Egy kaptárban csak 1 tető lehet.',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    if (_newBoxType == 'propolis_grid' && _activeHive!.hasPropolisGrid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'A kaptáron már van propoliszháló!',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    // Guard 4: Check frame-system compatibility and maximum tower height (<= 4.0 full-box equivalents).
    if (_isRealBox(_newBoxType)) {
      final incompatibleBox = _activeHive!.boxes.firstWhere(
        (b) =>
            _isRealBox(b.type) &&
            b.type != 'bottom' &&
            b.size.isNotEmpty &&
            b.size.toLowerCase() != 'bottom' &&
            !_checkCompatibility(b.size, _newBoxSize),
        orElse: () => BoxElement(name: '', code: '', type: '', size: ''),
      );

      if (incompatibleBox.size.isNotEmpty) {
        final existingSizeName = _formatSize(incompatibleBox.size);
        final newSizeName = _formatSize(_newBoxSize);
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: const Row(
              children: [
                Icon(Icons.warning_amber, color: Colors.redAccent, size: 24),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Méret összeférhetetlenség',
                    style: TextStyle(color: Colors.redAccent, fontSize: 16),
                  ),
                ),
              ],
            ),
            content: Text(
              'A kiválasztott méret ($newSizeName) nem kombinálható a kaptárban lévő $existingSizeName mérettel!\n\n'
              '• A Dadant rendszerben teljes Dadant és 1/2 Dadant fiókok használhatók.\n'
              '• Az NB, Hunor és 1/2 NB egymással kompatibilisek, de a Dadanttal keresztbe nem keverhetők.',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
            actions: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(120, 46),
                ),
                onPressed: () => Navigator.pop(context),
                child: const Text(
                  'Megértettem',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        );
        return;
      }

      // Check maximum tower height: max 4.0 full boxes (or 8 half boxes).
      final double addedEq = boxFullEquivalentFor(
        type: _newBoxType,
        size: _newBoxSize,
      );
      final double projectedEq =
          _activeHive!.fullBoxEquivalentCount + addedEq;
      if (projectedEq > HiveData.kMaxFullBoxEquivalent + 1e-6) {
        showMaxTowerHeightBlockedDialog(
          context: context,
          hive: _activeHive!,
          addedBoxLabel: _getSelectedElementLabel(),
          addedEquivalent: addedEq,
        );
        return;
      }
    }

    // Guard 5: Multi-step confirmation pipeline for weak colony, role mismatch,
    // spanifer requirement, feeder/oxalic/honey, pollen/honey, and propolis conflicts.
    final bool alreadyHasBroodBox = _activeHive!.boxes.any(
      (b) => b.isFrameBox,
    );
    final String effectiveAddType = _isRealBox(_newBoxType)
        ? (_activeHive!.hasQueenExcluder
              ? (_activeHive!.isDemaree ? 'demaree' : 'honey')
              : 'brood_box')
        : _newBoxType;
    final bool isExtraFrameBox =
        _isRealBox(_newBoxType) && alreadyHasBroodBox;
    final bool needsWeakColonyConfirm =
        (isExtraFrameBox || _newBoxType == 'pollen_trap') &&
        (_activeHive!.isWeakOrSick || _activeHive!.isPoorPerformer);
    final double addedBoxEq = _isRealBox(_newBoxType)
        ? boxFullEquivalentFor(type: effectiveAddType, size: _newBoxSize)
        : 0.0;
    final double projectedTowerEq =
        _activeHive!.fullBoxEquivalentCount + addedBoxEq;
    final bool needsSpaniferConfirm =
        _isRealBox(_newBoxType) &&
        projectedTowerEq > HiveData.kSpaniferWarningThreshold + 1e-6;

    final bool canAutoPollenOnAdd =
        _newBoxType == 'pollen_trap' &&
        _repository.canAutoSwitchToPollenCollection(_activeHive!);
    final bool isAddingPropolisGrid = _newBoxType == 'propolis_grid';

    final FamilyFunctionBoxMismatch? functionMismatch =
        (canAutoPollenOnAdd || isAddingPropolisGrid)
        ? null
        : evaluateFamilyFunctionBoxMismatch(
            hive: _activeHive!,
            boxType: effectiveAddType,
            boxName: _getSelectedElementLabel(),
          );

    void finishAndAdd({bool overriddenMismatch = false}) {
      if (isAddingPropolisGrid) {
        if (!_activeHive!.hasFeeder && _activeHive!.feedingMode != 'off') {
          _activeHive!.feedingMode = 'off';
        }
        // Disable any active pollen trap when switching the colony to propolis collection.
        for (final b in _activeHive!.boxes) {
          if (isPollenBox(b) && b.isActive) {
            _repository.toggleBoxActiveState(_activeHive!, b, false);
          }
        }
        if (normalizeHiveFamilyFunctionCategory(_activeHive!.familyFunction) !=
            'propolis') {
          final String prevLabel = getHiveFamilyFunctionLabel(
            _activeHive!.familyFunction,
          );
          _activeHive!.familyFunction = 'propolisz';
          _repository.updateHive(
            _activeHive!,
            historyEventType: 'funkcio_valtozas',
            historyDescription:
                'Család feladata automatikusan Propoliszgyűjtésre állítva a propoliszháló felhelyezésekor (korábbi: $prevLabel).',
          );
        }
      }
      if (canAutoPollenOnAdd &&
          normalizeHiveFamilyFunctionCategory(_activeHive!.familyFunction) !=
              'pollen') {
        final String prevLabel = getHiveFamilyFunctionLabel(
          _activeHive!.familyFunction,
        );
        _activeHive!.familyFunction = 'pollen';
        _repository.updateHive(
          _activeHive!,
          historyEventType: 'funkcio_valtozas',
          historyDescription:
              'Család feladata automatikusan Virágporgyűjtésre állítva a virágporgyűjtő felhelyezésekor (korábbi: $prevLabel).',
        );
      }
      if (overriddenMismatch && functionMismatch != null) {
        _repository.logHistoryEvent(
          _activeHive!.id,
          'nem_megfelelo_elem_felulbiralas',
          'Figyelmeztetés felülbírálva (${functionMismatch.functionLabel}): ${functionMismatch.elementLabel} felhelyezve.',
          metadata: {
            'family_function': _activeHive!.familyFunction,
            'box_type': _newBoxType,
            'element_label': functionMismatch.elementLabel,
          },
        );
      }
      _executeAddElementToActiveHive();
    }

    void stepPropolisConflict({bool overriddenMismatch = false}) {
      if (isAddingPropolisGrid) {
        final bool hasHoney = _activeHive!.hasHoneySuper;
        final bool hasFeederOnTower = _activeHive!.hasFeeder;
        if (hasHoney || hasFeederOnTower) {
          final String cType = (hasHoney && hasFeederOnTower)
              ? 'adding_propolis_with_honey_and_feeder'
              : (hasHoney
                    ? 'adding_propolis_with_honey'
                    : 'adding_propolis_with_feeder');
          showPropolisConflictDialog(
            context: context,
            hive: _activeHive!,
            conflictType: cType,
            onConfirm: () => finishAndAdd(overriddenMismatch: overriddenMismatch),
          );
          return;
        }
      }
      if (!overriddenMismatch &&
          effectiveAddType == 'honey' &&
          _activeHive!.hasPropolisGrid) {
        showPropolisConflictDialog(
          context: context,
          hive: _activeHive!,
          conflictType: 'adding_honey_with_propolis',
          onConfirm: () => finishAndAdd(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      if (!overriddenMismatch &&
          _newBoxType == 'feeder' &&
          _activeHive!.hasPropolisGrid) {
        showPropolisConflictDialog(
          context: context,
          hive: _activeHive!,
          conflictType: 'adding_feeder_with_propolis',
          onConfirm: () => finishAndAdd(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      finishAndAdd(overriddenMismatch: overriddenMismatch);
    }

    void stepPollenConflict({bool overriddenMismatch = false}) {
      if (!overriddenMismatch &&
          effectiveAddType == 'honey' &&
          _activeHive!.hasActivePollenTrap) {
        showPollenHoneyConflictDialog(
          context: context,
          hive: _activeHive!,
          conflictType: 'adding_honey_with_pollen',
          onConfirm: () =>
              stepPropolisConflict(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      if (!overriddenMismatch &&
          _newBoxType == 'pollen_trap' &&
          _activeHive!.hasHoneySuper) {
        showPollenHoneyConflictDialog(
          context: context,
          hive: _activeHive!,
          conflictType: 'enabling_pollen_with_honey',
          onConfirm: () =>
              stepPropolisConflict(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      stepPropolisConflict(overriddenMismatch: overriddenMismatch);
    }

    void stepFeederConflict({bool overriddenMismatch = false}) {
      if (_newBoxType == 'feeder') {
        // Block mounting a roof feeder when an oxalic acid sublimation task is pending.
        final bool hasPendingSublimation = _repository.scheduledTasks.any(
          (t) =>
              t.hiveId == _activeHive!.id &&
              !t.isCompleted &&
              isOxalicSublimationTaskTitle(t.title),
        );
        if (hasPendingSublimation) {
          showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: const Color(0xFF1E293B),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: const BorderSide(color: Colors.redAccent, width: 2),
              ),
              title: const Row(
                children: [
                  Icon(Icons.block, color: Colors.redAccent, size: 26),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Oxálsavszublimálás van ütemezve!',
                      style: TextStyle(
                        color: Colors.redAccent,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              content: Text(
                'A(z) „${_activeHive!.name}” kaptáron aktív/esedékes oxálsavas szublimálás van ütemezve.\n\n'
                'Oxálsavszublimálásnál a szöktető fenn maradhat, de a tetőetető NEM lehet fenn a kaptáron!',
                style: const TextStyle(color: Colors.white70, fontSize: 13.5),
              ),
              actions: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Megértettem'),
                ),
              ],
            ),
          );
          return;
        }
      }
      if (!overriddenMismatch &&
          _newBoxType == 'feeder' &&
          _activeHive!.hasHoneySuper) {
        showFeederHoneyConflictDialog(
          context: context,
          hive: _activeHive!,
          conflictType: 'adding_feeder_with_honey',
          onConfirm: () =>
              stepPollenConflict(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      if (effectiveAddType == 'honey' && _activeHive!.hasFeeder) {
        showFeederHoneyConflictDialog(
          context: context,
          hive: _activeHive!,
          conflictType: 'adding_honey_with_feeder',
          onConfirm: () =>
              stepPollenConflict(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      stepPollenConflict(overriddenMismatch: overriddenMismatch);
    }

    void stepSpaniferWarning({bool overriddenMismatch = false}) {
      if (needsSpaniferConfirm) {
        showSpaniferRequiredWarningDialog(
          context: context,
          hive: _activeHive!,
          addedBoxLabel: _getSelectedElementLabel(),
          projectedFullEquivalent: projectedTowerEq,
          onConfirm: () =>
              stepFeederConflict(overriddenMismatch: overriddenMismatch),
        );
        return;
      }
      stepFeederConflict(overriddenMismatch: overriddenMismatch);
    }

    void stepFunctionMismatchWarning() {
      if (functionMismatch != null) {
        showFamilyFunctionBoxMismatchDialog(
          context: context,
          hive: _activeHive!,
          mismatch: functionMismatch,
          onConfirm: () => stepSpaniferWarning(overriddenMismatch: true),
        );
        return;
      }
      stepSpaniferWarning();
    }

    if (needsWeakColonyConfirm) {
      String actionTitle;
      switch (_newBoxType) {
        case 'brood_box':
          actionTitle = 'Plusz fészekfiók hozzáadása';
          break;
        case 'comb_builder':
          actionTitle = 'Lépépítő fiók hozzáadása';
          break;
        case 'demaree':
          actionTitle = 'Szaporító (Demaree) fiók hozzáadása';
          break;
        case 'honey':
          actionTitle = 'Méztéri fiók hozzáadása';
          break;
        case 'pollen_trap':
          actionTitle = 'Virágporgyűjtő hozzáadása';
          break;
        default:
          actionTitle = 'Fiók hozzáadása';
      }
      showWeakColonyWarningDialog(
        context: context,
        hive: _activeHive!,
        actionTitle: actionTitle,
        onConfirm: stepFunctionMismatchWarning,
      );
      return;
    }

    stepFunctionMismatchWarning();
  }

  /// Commits the validated box or accessory to [_activeHive] via [_repository],
  /// prompting for an optional queen excluder when adding a wet-cleaning super
  /// and auto-updating reserve colony functions when applicable.
  void _executeAddElementToActiveHive({
    bool skipExcluderCheck = false,
    bool autoAddExcluder = false,
  }) {
    if (_activeHive == null) return;

    final String resolvedType = _isRealBox(_newBoxType)
        ? (_activeHive!.hasQueenExcluder
              ? (_activeHive!.isDemaree ? 'demaree' : 'honey')
              : 'brood_box')
        : _newBoxType;

    String boxName = 'Elem';
    switch (resolvedType) {
      case 'brood_box':
        boxName = 'Fészekfiók';
        break;
      case 'demaree':
        boxName = 'Fészek (Demaree)';
        break;
      case 'honey':
        boxName = 'Méztér';
        break;
      case 'wet_cleaning':
        boxName = 'Kinyalatandó fiók';
        break;
      case 'feeder':
        boxName = 'Tetőetető';
        break;
      case 'escapement':
        boxName = 'Szöktető';
        break;
      case 'queen_excluder':
        boxName = 'Anyarács';
        break;
      case 'vent':
        boxName = 'Szellőző';
        break;
      case 'pollen_trap':
        boxName = 'Virágporgyűjtő';
        break;
      case 'propolis_grid':
        boxName = 'Propoliszháló';
        break;
      case 'roof':
        boxName = 'Tető';
        break;
    }

    final bool isEscapement = resolvedType == 'escapement';
    final bool isPropolisGrid = resolvedType == 'propolis_grid';
    final bool isWetCleaning = resolvedType == 'wet_cleaning';
    if (isWetCleaning &&
        !_activeHive!.hasQueenExcluder &&
        !skipExcluderCheck) {
      showDialog(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: Colors.amberAccent,
                size: 26,
              ),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Hiányzik az anyarács!',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'A kaptáron még nincs anyarács rögzítve. '
            'Kinyalatandó fiók alá anyarács ajánlott, hogy az anya ne petézzen bele éjszaka.\n\n'
            'Felrakjam az anyarácsot is a fiókkal együtt?',
            style: TextStyle(color: Colors.white70, fontSize: 13.5),
          ),
          actions: [
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(dialogCtx),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const Text('Mégse'),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.cyanAccent,
                        foregroundColor: const Color(0xFF0F172A),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(dialogCtx);
                        _executeAddElementToActiveHive(
                          skipExcluderCheck: true,
                          autoAddExcluder: true,
                        );
                      },
                      icon: const Icon(
                        Icons.grid_4x4,
                        size: 18,
                        color: Color(0xFF0F172A),
                      ),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Anyaráccsal felrakom',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
      return;
    }
    if (isWetCleaning && !_activeHive!.hasQueenExcluder && autoAddExcluder) {
      final excluderBox = BoxElement(
        name: 'Anyarács',
        code:
            '${_activeHive!.id}_EXCL_${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}',
        type: 'queen_excluder',
        size: _newBoxSize,
        status: 'green',
        isActive: true,
        statusUpdatedAt: DateTime.now(),
      );
      _repository.addBoxToHive(_activeHive!, excluderBox);
    }
    final newBox = BoxElement(
      name: boxName,
      code:
          '${_activeHive!.id}_${resolvedType.toUpperCase()}_${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}',
      type: resolvedType,
      size: (_isRealBox(resolvedType) || isWetCleaning)
          ? _newBoxSize
          : ((isEscapement || isPropolisGrid) ? _newBoxSize : ''),
      status: 'green',
      isActive: isEscapement || isPropolisGrid || isWetCleaning,
      statusUpdatedAt: (isEscapement || isPropolisGrid || isWetCleaning)
          ? DateTime.now()
          : null,
    );

    _repository.addBoxToHive(_activeHive!, newBox);

    // Reserve/swarm colonies automatically adopt the role implied by the added element
    // (queen-rearing / breeder colonies intentionally remain unchanged).
    String? autoSwitchedLabel;
    final String prevCat =
        normalizeHiveFamilyFunctionCategory(_activeHive!.familyFunction);
    if (prevCat == 'reserve') {
      String? nextFn;
      switch (resolvedType) {
        case 'honey':
          nextFn = 'méz';
          break;
        case 'propolis_grid':
          nextFn = 'propolisz';
          break;
        case 'pollen_trap':
          nextFn = 'pollen';
          break;
        case 'demaree':
          nextFn = 'szaporitas_demaree';
          break;
      }
      if (nextFn != null && _activeHive!.familyFunction != nextFn) {
        _activeHive!.familyFunction = nextFn;
        autoSwitchedLabel = getHiveFamilyFunctionLabel(nextFn);
        _repository.updateHive(
          _activeHive!,
          historyEventType: 'funkcio_valtozas',
          historyDescription:
              'Tartalék család automatikusan átállítva ($boxName felrakása után): $autoSwitchedLabel.',
          skipRelapseCheck: true,
        );
      }
    }

    if (_newBoxType == 'queen_excluder') {
      // After adding a queen excluder, switch back to box mode so a honey super can be added in one tap.
      _addCategory = 'box';
      _newBoxType = 'box';
      _syncDefaultSizeWithHive();
    } else if (_newBoxType == 'roof') {
      _newBoxType = 'feeder';
    }
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          autoSwitchedLabel != null
              ? '$boxName hozzáadva – a család funkciója átállt: $autoSwitchedLabel.'
              : '$boxName hozzáadva a toronyhoz.',
        ),
        backgroundColor: Colors.green.shade700,
      ),
    );
  }

  /// Validates lock, quarantine, bottom-board protection, and last-brood-box
  /// confirmation before removing [box] from [_activeHive].
  void _removeElementFromActiveHive(BoxElement box) {
    if (_activeHive == null) return;

    if (_activeHive!.isLocked) {
      showLockedHiveWarningDialog(
        context: context,
        hive: _activeHive!,
        repository: _repository,
      );
      return;
    }

    // Guard 2: American Foulbrood quarantine locks all tower modifications.
    if (_activeHive!.isQuarantined) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '⚠️ ZÁRLAT: Nyúlós költésrothadás miatt a teljes torony karantén alatt áll! Semmi nem vehető le róla!',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (box.type == 'bottom') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Az aljdeszka a kaptár fix alapeleme, nem törölhető.'),
          backgroundColor: Colors.amber,
        ),
      );
      return;
    }

    if (_isBroodBox(box.type)) {
      int broodBoxCount = _activeHive!.boxes
          .where((b) => _isBroodBox(b.type))
          .length;
      if (broodBoxCount <= 1) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.amberAccent),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Fészekfiók törlése',
                    style: TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),
              ],
            ),
            content: const Text(
              'Ez az utolsó fészekfiók a kaptáron! Ha eltávolítod, a család fészek nélkül marad. Biztosan folytatod?',
              style: TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'Mégse',
                  style: TextStyle(color: Colors.white60, fontSize: 15),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(140, 48),
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  _executeRemoveBox(box);
                },
                child: const Text(
                  'Eltávolítás',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        );
        return;
      }
    }

    _executeRemoveBox(box);
  }

  /// Removes [box] from [_activeHive] in the repository and shows feedback.
  void _executeRemoveBox(BoxElement box) {
    if (_activeHive == null) return;
    _repository.removeBoxFromHive(_activeHive!, box);
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${box.name} eltávolítva.'),
        backgroundColor: Colors.orange.shade800,
      ),
    );
  }

  /// Opens the multi-sample GPS & compass repositioning dialog for [_activeHive].
  Future<void> _openGpsRepositionDialog() async {
    if (_activeHive == null) return;
    final bool? updated = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _HiveGpsRepositionDialog(
        hive: _activeHive!,
        repository: _repository,
      ),
    );
    if (updated == true && mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_activeHive!.name} új GPS pozíciója elmentve és szinkronra jelölve!',
          ),
          backgroundColor: Colors.green.shade700,
        ),
      );
    }
  }

  /// Formats a compass heading in degrees into an 8-point Hungarian cardinal string (e.g., `ÉK (45°)`).
  static String _formatCompassHeading(double? heading) {
    if (heading == null || !heading.isFinite) return '---°';
    final int h = ((heading.round() % 360) + 360) % 360;
    if (h >= 338 || h < 23) return 'É ($h°)';
    if (h >= 23 && h < 68) return 'ÉK ($h°)';
    if (h >= 68 && h < 113) return 'K ($h°)';
    if (h >= 113 && h < 158) return 'DK ($h°)';
    if (h >= 158 && h < 203) return 'D ($h°)';
    if (h >= 203 && h < 248) return 'DNY ($h°)';
    if (h >= 248 && h < 293) return 'NY ($h°)';
    return 'ÉNY ($h°)';
  }

  /// Updates [_activeHive]'s manual color status and logs a history entry.
  void _updateHiveStatus(String newStatus) {
    if (_activeHive == null) return;
    setState(() {
      _activeHive!.status = newStatus;
    });
    _repository.updateHive(
      _activeHive!,
      historyEventType: 'statusz_valtozas',
      historyDescription: 'Család státusza kézzel módosítva: $newStatus.',
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Család státusza frissítve: $newStatus'),
        backgroundColor: Colors.amber.shade800,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          if (_activeHive != null) {
            _repository.notifyHiveChanged(_activeHive);
            if (widget.selectedHive != null &&
                widget.selectedHive!.id == _activeHive!.id) {
              _repository.resolveLiveHive(widget.selectedHive!);
            }
          } else {
            _repository.notifyHiveChanged();
          }
        }
      },
      child: Dialog.fullscreen(
      backgroundColor: const Color(0xFF0F172A),
      child: Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E293B),
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white, size: 28),
            onPressed: _finishAndClose,
          ),
          title: ListenableBuilder(
            listenable: _repository,
            builder: (context, _) {
              final HiveData? liveTitleHive = _activeHive != null
                  ? (_repository.getHiveById(_activeHive!.id) ?? _activeHive)
                  : null;
              return Row(
                children: [
                  const HiveTowerIcon(size: 24, color: Colors.amberAccent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      liveTitleHive != null
                          ? 'Konfiguráció – ${liveTitleHive.name}'
                          : 'Torony Konfiguráció',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(76, 42),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _finishAndClose,
                child: const Text(
                  'Kész',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
                ),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: _repository,
            builder: (context, _) {
              if (_activeHive != null) {
                final HiveData? canonical = _repository.getHiveById(
                  _activeHive!.id,
                );
                if (canonical != null) {
                  _activeHive = canonical;
                  if (widget.selectedHive != null &&
                      widget.selectedHive!.id == canonical.id) {
                    _repository.resolveLiveHive(widget.selectedHive!);
                  }
                } else {
                  _activeHive = _repository.hives.isNotEmpty
                      ? _repository.hives.first
                      : null;
                }
              }

              if (_activeHive != null) {
                sortHiveBoxes(_activeHive!.boxes);
                if (_activeHiveHasRoof && _newBoxType == 'roof') {
                  _newBoxType = 'feeder';
                }
                _ensureValidSelectedSize();
              }

              final compatibleSizes = _getCompatibleSizeOptions();
              final displayedBoxes =
                  _activeHive?.boxes.reversed.toList() ?? [];

              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Hive selector chips (shown only when opened without a specific hive and multiple hives exist).
                    if (widget.selectedHive == null &&
                        _repository.hives.length > 1) ...[
                      const Text(
                        'Válassz kaptárt:',
                        style: TextStyle(
                          color: Colors.amberAccent,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: _repository.hives.map((h) {
                          final bool selected = h == _activeHive;
                          return SizedBox(
                            height: 48,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: selected
                                    ? Colors.amber
                                    : const Color(0xFF1E293B),
                                foregroundColor: selected
                                    ? Colors.black
                                    : Colors.white,
                                side: BorderSide(
                                  color: selected
                                      ? Colors.amberAccent
                                      : Colors.white24,
                                  width: selected ? 2.5 : 1.2,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: () {
                                setState(() {
                                  _activeHive = h;
                                  _syncDefaultSizeWithHive();
                                });
                              },
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (h.hasExtraBoxes) ...[
                                    HiveTowerIcon(
                                      size: 16,
                                      color: selected
                                          ? Colors.black87
                                          : (h.requiresSpanifer
                                                ? Colors.orangeAccent
                                                : Colors.amberAccent),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  Text(
                                    h.name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 16),
                    ],

                    if (_activeHive != null) ...[
                      if (_activeHive!.isLocked) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 14),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.amber.withAlpha(35),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: Colors.amberAccent,
                              width: 2.0,
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.lock,
                                color: Colors.amberAccent,
                                size: 28,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'KAPTÁR ZÁROLVA (még ${_activeHive!.lockedDaysRemaining} nap) – Ne nyúlj hozzá! Módosításhoz előbb oldd fel a lakatot.',
                                  style: const TextStyle(
                                    color: Colors.amberAccent,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.amberAccent,
                                  foregroundColor: Colors.black,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                ),
                                onPressed: () async {
                                  await showLockedHiveWarningDialog(
                                    context: context,
                                    hive: _activeHive!,
                                    repository: _repository,
                                  );
                                  if (mounted) setState(() {});
                                },
                                child: const Text(
                                  'Lakat',
                                  style: TextStyle(fontWeight: FontWeight.w900),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      // 1. Add new box or accessory section (glove-friendly large buttons).
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFF162032),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: Colors.amberAccent.withAlpha(110),
                            width: 1.5,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Új elem hozzáadása:',
                              style: TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 14.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 12),

                            // Main category toggle: [ Boxes ] • [ Accessories ].
                            Row(
                              children: [
                                Expanded(
                                  child: _buildMainCategoryButton(
                                    id: 'box',
                                    label: 'Fiókok',
                                    icon: Icons.layers,
                                    onTap: () {
                                      setState(() {
                                        _addCategory = 'box';
                                        if (!_isRealBox(_newBoxType) &&
                                            _newBoxType != 'queen_excluder' &&
                                            _newBoxType != 'escapement' &&
                                            _newBoxType != 'wet_cleaning') {
                                          _newBoxType = 'box';
                                          _syncDefaultSizeWithHive();
                                        }
                                      });
                                    },
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: _buildMainCategoryButton(
                                    id: 'accessory',
                                    label: 'Kellékek',
                                    icon: Icons.construction,
                                    onTap: () {
                                      setState(() {
                                        _addCategory = 'accessory';
                                        if (_isRealBox(_newBoxType) ||
                                            _newBoxType == 'queen_excluder' ||
                                            _newBoxType == 'escapement' ||
                                            _newBoxType == 'wet_cleaning') {
                                          _newBoxType = 'feeder';
                                        }
                                      });
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),

                            if (_addCategory == 'box') ...[
                              if (compatibleSizes.length <= 3)
                                Row(
                                  children: [
                                    for (int i = 0; i < compatibleSizes.length; i++) ...[
                                      if (i > 0) const SizedBox(width: 10),
                                      Expanded(
                                        child: SizedBox(
                                          height: 52,
                                          child: _buildSizeButton(compatibleSizes[i]),
                                        ),
                                      ),
                                    ],
                                  ],
                                )
                              else
                                GridView.count(
                                  crossAxisCount: 2,
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 10,
                                  childAspectRatio: 2.8,
                                  children: compatibleSizes
                                      .map(_buildSizeButton)
                                      .toList(),
                                ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: SizedBox(
                                      height: 52,
                                      child: _buildOptionTile(
                                        label: 'Anyarács',
                                        icon: Icons.grid_4x4,
                                        color: Colors.cyanAccent,
                                        isSelected:
                                            _newBoxType == 'queen_excluder',
                                        onTap: () => setState(
                                          () => _newBoxType = 'queen_excluder',
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: SizedBox(
                                      height: 52,
                                      child: _buildOptionTile(
                                        label: 'Szöktető',
                                        icon: Icons.filter_alt,
                                        color: Colors.orangeAccent,
                                        isSelected:
                                            _newBoxType == 'escapement',
                                        onTap: () => setState(
                                          () => _newBoxType = 'escapement',
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                height: 52,
                                child: _buildOptionTile(
                                  label: 'Kinyalatandó fiók (anyaráccsal, 1 éjszaka)',
                                  icon: Icons.cleaning_services_outlined,
                                  color: Colors.lightBlueAccent,
                                  isSelected: _newBoxType == 'wet_cleaning',
                                  onTap: () => setState(
                                    () => _newBoxType = 'wet_cleaning',
                                  ),
                                ),
                              ),
                            ] else ...[
                              // Standard accessories rendered as large 2-column buttons.
                              GridView.count(
                                crossAxisCount: 2,
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                                childAspectRatio: 2.25,
                                children: _getAccessoryOptions().map((opt) {
                                  final String id = opt['id'] as String;
                                  final bool selected = _newBoxType == id;
                                  final Color c = opt['color'] as Color;
                                  return _buildOptionTile(
                                    label: opt['label'] as String,
                                    icon: opt['icon'] as IconData,
                                    color: c,
                                    isSelected: selected,
                                    onTap: () =>
                                        setState(() => _newBoxType = id),
                                  );
                                }).toList(),
                              ),
                            ],

                            const SizedBox(height: 14),
                            SizedBox(
                              width: double.infinity,
                              height: 58,
                              child: ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.teal.shade600,
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(
                                    color: Colors.tealAccent,
                                    width: 2,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  elevation: 4,
                                ),
                                onPressed: _addNewElementToActiveHive,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(Icons.add_circle, size: 26),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        'Hozzáadás: ${_getSelectedElementLabel()}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              height: 50,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.amberAccent,
                                  side: const BorderSide(
                                    color: Colors.amberAccent,
                                    width: 1.6,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                                onPressed: _openContinuousElementNfcScanner,
                                icon: const Icon(Icons.nfc, size: 22),
                                label: Text(
                                  'NFC beolvasás (OK / Mégse): ${_getSelectedElementLabel()}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 14),

                      // Quick toggle for Demaree propagation mode (top box also treated as brood).
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: _activeHive!.isDemaree
                              ? Colors.purple.withAlpha(45)
                              : const Color(0xFF162032),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: _activeHive!.isDemaree
                                ? Colors.purpleAccent
                                : Colors.white24,
                            width: _activeHive!.isDemaree ? 2 : 1.2,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.call_split,
                                  color: _activeHive!.isDemaree
                                      ? Colors.purpleAccent
                                      : Colors.white60,
                                  size: 24,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Szaporítás – Demaree mód',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      if (_activeHive!.isDemaree)
                                        const Text(
                                          'Aktív: a legfelső fiók is fészek',
                                          style: TextStyle(
                                            color: Colors.purpleAccent,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Switch(
                                  value: _activeHive!.isDemaree,
                                  activeThumbColor: Colors.purpleAccent,
                                  onChanged: _activeHive!.isQuarantined
                                      ? null
                                      : (val) {
                                          void applyDemaree() {
                                            _repository.setHiveDemareeMode(
                                              _activeHive!,
                                              val,
                                            );
                                            _syncDefaultSizeWithHive();
                                            setState(() {});
                                          }

                                          if (val &&
                                              (_activeHive!.isWeakOrSick ||
                                                  _activeHive!
                                                      .isPoorPerformer)) {
                                            showWeakColonyWarningDialog(
                                              context: context,
                                              hive: _activeHive!,
                                              actionTitle:
                                                  'Demaree szaporítás bekapcsolása',
                                              onConfirm: applyDemaree,
                                            );
                                            return;
                                          }
                                          applyDemaree();
                                        },
                                ),
                              ],
                            ),
                            if (_activeHive!.isDemaree &&
                                !_activeHive!.hasQueenExcluder) ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.amberAccent,
                                    side: const BorderSide(
                                      color: Colors.amberAccent,
                                    ),
                                  ),
                                  icon: const Icon(Icons.grid_4x4, size: 18),
                                  label: const Text(
                                    '+ Anyarács felhelyezése a Demaree-hez',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  onPressed: () {
                                    final excluder = BoxElement(
                                      name: 'Anyarács',
                                      code:
                                          '${_activeHive!.id}_QUEEN_EXCLUDER_${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}',
                                      type: 'queen_excluder',
                                      size: '',
                                      status: 'green',
                                    );
                                    _repository.addBoxToHive(
                                      _activeHive!,
                                      excluder,
                                    );
                                    setState(() {});
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),

                      // 2. Tower stack builder (ordered top-to-bottom with move up/down & delete buttons).
                      Row(
                        children: [
                          const HiveTowerIcon(size: 18, color: Colors.amberAccent),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Torony felépítése (Fentről lefelé):',
                              style: TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 14.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: _activeHive!.isAtMaxBoxCapacity
                                  ? Colors.red.withAlpha(55)
                                  : (_activeHive!.requiresSpanifer
                                        ? Colors.orange.withAlpha(55)
                                        : Colors.teal.withAlpha(45)),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: _activeHive!.isAtMaxBoxCapacity
                                    ? Colors.redAccent
                                    : (_activeHive!.requiresSpanifer
                                          ? Colors.orangeAccent
                                          : Colors.tealAccent),
                                width: 1.4,
                              ),
                            ),
                            child: Text(
                              '${_activeHive!.formattedBoxEquivalent} / 4 fiók',
                              style: TextStyle(
                                color: _activeHive!.isAtMaxBoxCapacity
                                    ? Colors.redAccent
                                    : (_activeHive!.requiresSpanifer
                                          ? Colors.orangeAccent
                                          : Colors.tealAccent),
                                fontSize: 12,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_activeHive!.requiresSpanifer) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orange.shade900.withAlpha(90),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.amberAccent,
                              width: 1.6,
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.amberAccent,
                                size: 22,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _activeHive!.isAtMaxBoxCapacity
                                      ? '⚠️ Maximális magasság (${_activeHive!.formattedBoxEquivalent} / 4 teljes fiók) elérve! Minimum spaniferes rögzítés kötelező!'
                                      : '⚠️ 1 teljes + 4 db 1/2-Dadant (3 teljes fiók) feletti torony (${_activeHive!.formattedBoxEquivalent} / 4 fiók): minimum spaniferes rögzítés szükséges!',
                                  style: const TextStyle(
                                    color: Colors.amberAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    height: 1.25,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141428),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          children: [
                            if (displayedBoxes.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(16.0),
                                child: Text(
                                  'A kaptár még nem tartalmaz fiókokat.',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 13,
                                  ),
                                ),
                              )
                            else
                              for (var box in displayedBoxes)
                                _buildTowerBoxRow(box),
                          ],
                        ),
                      ),

                      const SizedBox(height: 18),

                      // 3. Colony status color selector (glove-friendly buttons).
                      const Text(
                        'Család státusza (színkód):',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _buildStatusButton(
                              'Zöld',
                              'green',
                              Colors.green,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _buildStatusButton(
                              'Sárga',
                              'yellow',
                              Colors.amber.shade700,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _buildStatusButton(
                              'Narancs',
                              'orange',
                              Colors.orange,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _buildStatusButton(
                              'Lila',
                              'purple',
                              Colors.purpleAccent,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _buildStatusButton(
                              'Piros',
                              'red',
                              Colors.red,
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),

                      // 4. Colony function & master plan screen launcher.
                      SizedBox(
                        width: double.infinity,
                        height: 60,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1E293B),
                            foregroundColor: Colors.amberAccent,
                            side: const BorderSide(
                              color: Colors.amber,
                              width: 2,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                            ),
                          ),
                          onPressed: () async {
                            await FamilyFunctionScreen.open(
                              context,
                              _activeHive!,
                              _repository,
                            );
                            if (mounted) setState(() {});
                          },
                          icon: const Icon(Icons.workspace_premium, size: 26),
                          label: Text(
                            'Család funkció & Mesterterv (${_activeHive!.familyFunction})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 14),

                      // 5. GPS & compass hive repositioning panel (place phone on hive roof).
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFF162032),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: Colors.tealAccent.withAlpha(140),
                            width: 1.6,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.satellite_alt_rounded,
                                  color: Colors.tealAccent,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'GPS: ${_activeHive!.location.latitude.toStringAsFixed(6)}, ${_activeHive!.location.longitude.toStringAsFixed(6)} • Kijáró: ${_formatCompassHeading(_activeHive!.entranceHeading)}',
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              height: 56,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.teal.shade700,
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(
                                    color: Colors.tealAccent,
                                    width: 1.6,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                                onPressed: _openGpsRepositionDialog,
                                icon: const Icon(Icons.my_location, size: 24),
                                label: const Text(
                                  'Újrapozicionálás (Telefon a kaptárra)',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ),
      ),
    );
  }

}
