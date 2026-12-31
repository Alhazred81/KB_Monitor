// Dual-mode Varroa mite counter screen for bottom-board inspection.
//
// Supports two workflows:
// 1. Live AR mode: real-time camera preview with 4-zone grid overlay and
//    tap-to-mark crosshairs.
// 2. Multi-photo calibration mode: capturing high-resolution sector photos
//    with zoomable manual point annotation for documentation and training.
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';

import '../hive_model.dart';
import '../services/hive_repository.dart';
import '../widgets/safe_camera_controller.dart';

/// Data model representing a captured bottom-board sector photo and its marked mites.
class PhotoSectorRecord {
  final String id;
  final String imagePath;
  final String label;
  final DateTime capturedAt;
  final List<Offset> normalizedMitePoints;

  PhotoSectorRecord({
    required this.id,
    required this.imagePath,
    required this.label,
    required this.capturedAt,
    List<Offset>? points,
  }) : normalizedMitePoints = points ?? [];

  int get miteCount => normalizedMitePoints.length;
}

/// Dual-mode Varroa counter screen:
/// 1. Live AR mode with real-time camera feed, crosshairs, and 4-zone scanning.
/// 2. Multi-photo calibration mode for detailed zoomed sector annotation.
class VarroaCounterScreen extends StatefulWidget {
  final HiveData hive;
  const VarroaCounterScreen({super.key, required this.hive});

  @override
  State<VarroaCounterScreen> createState() => _VarroaCounterScreenState();
}

/// Manages camera lifecycle, zone/photo mite annotations, and analysis persistence.
class _VarroaCounterScreenState extends State<VarroaCounterScreen>
    with SingleTickerProviderStateMixin {
  final MobileScannerController _cameraController = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
    torchEnabled: false,
  );

  final ImagePicker _imagePicker = ImagePicker();
  final HiveRepository _repository = HiveRepository.instance;

  // 0: Live AR mode, 1: Multi-photo calibration mode.
  int _activeTabMode = 0;

  // --- LIVE AR MODE STATE ---
  bool _isTorchOn = false;
  bool _showGridGuide = true;

  late AnimationController _pulseAnimController;
  late Animation<double> _pulseAnimation;

  final List<String> _zones = ['1. Zóna (BF)', '2. Zóna (JF)', '3. Zóna (BA)', '4. Zóna (JA)'];
  int _currentZoneIndex = 0;

  final Map<int, List<Offset>> _zoneMites = {
    0: [],
    1: [],
    2: [],
    3: [],
  };
  List<Offset> _liveMites = [];

  // --- MULTI-PHOTO MODE STATE ---
  final List<PhotoSectorRecord> _photoSectors = [];
  bool _isCapturingPhoto = false;

  // --- SHARED COUNTER METADATA ---
  int _daysInserted = 3;
  bool _removeBoardAfterCheck = true;

  /// Starts the crosshair pulse animation and computes bottom-board insertion days.
  @override
  void initState() {
    super.initState();
    _pulseAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);

    _pulseAnimation = Tween<double>(begin: 0.85, end: 1.25).animate(
      CurvedAnimation(parent: _pulseAnimController, curve: Curves.easeInOut),
    );

    // Derive insertion duration from the hive's active bottom board timestamp.
    final bottomBox = widget.hive.boxes.where((b) => b.type == 'bottom').firstOrNull;
    if (bottomBox != null && bottomBox.isActive && bottomBox.statusUpdatedAt != null) {
      final diff = DateTime.now().difference(bottomBox.statusUpdatedAt!).inDays;
      _daysInserted = diff > 0 ? diff : 1;
    }

    _generateInitialLiveMites();
  }

  bool _didSaveResult = false;

  /// Cleans up unsaved temporary sector photos and disposes camera/animation controllers.
  @override
  void dispose() {
    if (!_didSaveResult) {
      for (final sec in _photoSectors) {
        final p = sec.imagePath.trim();
        if (p.isNotEmpty) {
          try {
            final f = File(p);
            if (f.existsSync()) f.deleteSync();
          } catch (_) {}
        }
      }
    }
    _pulseAnimController.dispose();
    _cameraController.dispose();
    super.dispose();
  }

  /// Initializes live mite markers to an empty list so only user-verified points are saved.
  void _generateInitialLiveMites() {
    // Do not pre-populate synthetic mites: start at 0 so only real points marked
    // by the beekeeper are recorded in the database.
    _liveMites = <Offset>[];
  }

  /// Total mite count across either all photo sectors or all live AR zones.
  int get _totalMitesCount {
    if (_activeTabMode == 1) {
      // Multi-photo mode: sum annotated points across all sector photos.
      return _photoSectors.fold(0, (sum, sec) => sum + sec.miteCount);
    } else {
      // Live AR mode: sum locked zone counts plus active un-locked points.
      int locked = 0;
      _zoneMites.forEach((key, list) => locked += list.length);
      if (_zoneMites[_currentZoneIndex]!.isNotEmpty) {
        return locked;
      }
      return locked + _liveMites.length;
    }
  }

  /// Average mites dropped per day based on [_daysInserted].
  double get _dailyDrop =>
      _daysInserted > 0 ? _totalMitesCount / _daysInserted : _totalMitesCount.toDouble();

  /// Severity indicator color derived from the daily mite drop rate.
  Color get _severityColor {
    if (_dailyDrop >= 5.0) return Colors.redAccent;
    if (_dailyDrop >= 2.0) return Colors.amber;
    return Colors.greenAccent;
  }

  /// Localized advisory text summarizing infestation severity.
  String get _severityAdvice {
    if (_dailyDrop >= 5.0) {
      return 'KRITIKUS fertőzöttség (${_dailyDrop.toStringAsFixed(1)} atka/nap)! Azonnali beavatkozás szükséges.';
    }
    if (_dailyDrop >= 2.0) {
      return 'Emelkedett atkahullás (${_dailyDrop.toStringAsFixed(1)} atka/nap). Kezelés ütemezése javasolt.';
    }
    return 'Alacsony természetes hullás (${_dailyDrop.toStringAsFixed(1)} atka/nap). Normál állapot.';
  }

  /// Toggles the rear camera flashlight in live AR mode.
  void _toggleTorch() {
    _isTorchOn = !_isTorchOn;
    _cameraController.safeToggleTorch();
    setState(() {});
  }

  /// Adds or removes a mite crosshair near the tapped position on the live preview.
  void _handleLiveScreenTap(TapDownDetails details, Size screenSize) {
    HapticFeedback.selectionClick();
    final normX = (details.localPosition.dx / screenSize.width).clamp(0.05, 0.95);
    final normY = (details.localPosition.dy / screenSize.height).clamp(0.15, 0.85);
    final tapNorm = Offset(normX, normY);

    final currentList = _zoneMites[_currentZoneIndex]!.isNotEmpty
        ? _zoneMites[_currentZoneIndex]!
        : _liveMites;

    int foundIndex = -1;
    for (int i = 0; i < currentList.length; i++) {
      final p = currentList[i];
      final pixelDist = math.sqrt(
        math.pow((p.dx - normX) * screenSize.width, 2) +
            math.pow((p.dy - normY) * screenSize.height, 2),
      );
      if (pixelDist < 36.0) {
        foundIndex = i;
        break;
      }
    }

    setState(() {
      if (foundIndex != -1) {
        currentList.removeAt(foundIndex);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Atka célkereszt eltávolítva (-)'),
            duration: Duration(milliseconds: 900),
            backgroundColor: Colors.blueGrey,
          ),
        );
      } else {
        currentList.add(tapNorm);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Új atka célkereszt hozzáadva (+)'),
            duration: Duration(milliseconds: 900),
            backgroundColor: Colors.orange,
          ),
        );
      }

      if (_zoneMites[_currentZoneIndex]!.isEmpty) {
        _zoneMites[_currentZoneIndex] = List.from(_liveMites);
      }
    });
  }

  /// Locks the current zone's marked mites and advances to the next zone if any remain.
  void _lockCurrentZoneAndNext() {
    HapticFeedback.mediumImpact();
    setState(() {
      if (_zoneMites[_currentZoneIndex]!.isEmpty) {
        _zoneMites[_currentZoneIndex] = List.from(_liveMites);
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_zones[_currentZoneIndex]} rögzítve: ${_zoneMites[_currentZoneIndex]!.length} db atka.',
          ),
          backgroundColor: Colors.teal,
          duration: const Duration(seconds: 2),
        ),
      );

      if (_currentZoneIndex < _zones.length - 1) {
        _currentZoneIndex++;
        if (_zoneMites[_currentZoneIndex]!.isEmpty) {
          _generateInitialLiveMites();
        }
      }
    });
  }

  /// Clears all mite markers in the current zone so the user can re-scan it.
  void _rescanCurrentZone() {
    HapticFeedback.lightImpact();
    setState(() {
      _zoneMites[_currentZoneIndex]!.clear();
      _generateInitialLiveMites();
    });
  }

  /// Captures a high-resolution sector photo using the device camera and opens the annotator.
  Future<void> _takeSectorPhoto() async {
    try {
      setState(() => _isCapturingPhoto = true);
      final XFile? photo = await _imagePicker.pickImage(
        source: ImageSource.camera,
        imageQuality: 92,
      );

      if (photo == null) {
        setState(() => _isCapturingPhoto = false);
        return;
      }

      final tempDir = await getTemporaryDirectory();
      final sectorNum = _photoSectors.length + 1;
      final fileName =
          '${widget.hive.id}_SECTOR_${sectorNum}_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final savedFile = await File(photo.path).copy('${tempDir.path}/$fileName');
      if (photo.path != savedFile.path) {
        try {
          await File(photo.path).delete();
        } catch (_) {}
      }

      // Open with an empty point list so only mites manually marked by the
      // beekeeper are persisted to the database.
      final estimatedPoints = <Offset>[];

      final sector = PhotoSectorRecord(
        id: 'SEC_${DateTime.now().millisecondsSinceEpoch}',
        imagePath: savedFile.path,
        label: '$sectorNum. Szektor fotó',
        capturedAt: DateTime.now(),
        points: estimatedPoints,
      );

      setState(() {
        _photoSectors.add(sector);
        _isCapturingPhoto = false;
      });

      // Immediately open the interactive zoomable annotator for the new photo.
      _openPhotoAnnotator(sector);
    } catch (e) {
      setState(() => _isCapturingPhoto = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Fotózási hiba: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  /// Opens a full-height bottom sheet to zoom into [sector] and tap-annotate mites.
  void _openPhotoAnnotator(PhotoSectorRecord sector) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setSheetState) {
            return SizedBox(
              height: MediaQuery.of(context).size.height * 0.90,
              child: Column(
                children: [
                  // Sheet header with sector label and confirm button.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '${sector.label} (${sector.miteCount} atka)',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.check_circle, color: Colors.tealAccent, size: 28),
                          onPressed: () {
                            setState(() {});
                            Navigator.pop(dialogCtx);
                          },
                        ),
                      ],
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'Nagyíts a fotóra (kétujjas zoom), és bökj az atkákra a célkeresztek (+) hozzáadásához vagy törléséhez!',
                      style: TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ),
                  const Divider(color: Colors.white24, height: 16),

                  // Zoomable photo canvas with normalized tap-to-toggle mite crosshairs.
                  Expanded(
                    child: Builder(
                      builder: (_) {
                        final imageKey = GlobalKey();
                        return InteractiveViewer(
                          minScale: 1.0,
                          maxScale: 5.0,
                          child: GestureDetector(
                            onTapDown: (details) {
                              final renderObj =
                                  imageKey.currentContext?.findRenderObject();
                              if (renderObj is! RenderBox ||
                                  !renderObj.hasSize ||
                                  renderObj.size.width <= 0 ||
                                  renderObj.size.height <= 0) {
                                return;
                              }
                              final local = renderObj.globalToLocal(
                                details.globalPosition,
                              );
                              final norm = Offset(
                                (local.dx / renderObj.size.width)
                                    .clamp(0.02, 0.98),
                                (local.dy / renderObj.size.height)
                                    .clamp(0.02, 0.98),
                              );

                              // Remove an existing marker if tapped nearby; otherwise add one.
                              int found = -1;
                              for (int i = 0;
                                  i < sector.normalizedMitePoints.length;
                                  i++) {
                                final p = sector.normalizedMitePoints[i];
                                if ((p - norm).distance < 0.06) {
                                  found = i;
                                  break;
                                }
                              }

                              setSheetState(() {
                                if (found != -1) {
                                  sector.normalizedMitePoints.removeAt(found);
                                } else {
                                  sector.normalizedMitePoints.add(norm);
                                }
                              });
                              setState(() {});
                            },
                            child: Stack(
                              key: imageKey,
                              fit: StackFit.expand,
                              children: [
                                Image.file(
                                  File(sector.imagePath),
                                  fit: BoxFit.contain,
                                ),
                                CustomPaint(
                                  painter: PhotoPointsPainter(
                                    points: sector.normalizedMitePoints,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  // Bottom confirmation action bar.
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.tealAccent,
                          foregroundColor: const Color(0xFF0F172A),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: () {
                          setState(() {});
                          Navigator.pop(dialogCtx);
                        },
                        icon: const Icon(Icons.check, size: 20),
                        label: Text(
                          'Kész (${sector.miteCount} db atka jóváhagyva)',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Saves the counted Varroa analysis record to [HiveRepository] and pops the screen.
  void _saveResult() {
    _didSaveResult = true;
    final String imagePathInfo = _activeTabMode == 1 && _photoSectors.isNotEmpty
        ? _photoSectors.map((s) => s.imagePath).join(';')
        : 'live_ar_detection';

    final record = VarroaAnalysisRecord(
      id: '${widget.hive.id}_VARROA_${DateTime.now().millisecondsSinceEpoch}',
      hiveId: widget.hive.id,
      localImagePath: imagePathInfo,
      capturedAt: DateTime.now(),
      miteCount: _totalMitesCount,
      daysInserted: _daysInserted,
    );

    _repository.addVarroaAnalysis(
      hive: widget.hive,
      record: record,
      pullOutBoard: _removeBoardAfterCheck,
    );

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Atkaszámlálás mentve: $_totalMitesCount db (${_dailyDrop.toStringAsFixed(1)} atka/nap)'
          '${_activeTabMode == 1 ? " [${_photoSectors.length} szektorfotóval]" : ""}.',
        ),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 4),
      ),
    );
    Navigator.pop(context);
  }

  /// Builds the scaffold with the mode switcher, active counter view, and summary footer.
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        title: Text(
          'Atkaszámláló – ${widget.hive.name}',
          style: const TextStyle(color: Colors.amberAccent, fontSize: 16, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.amberAccent),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: Container(
            color: const Color(0xFF0F172A),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment<int>(
                  value: 0,
                  icon: Icon(Icons.center_focus_strong, size: 16),
                  label: Text('Élőképes AR'),
                ),
                ButtonSegment<int>(
                  value: 1,
                  icon: Icon(Icons.camera_alt, size: 16),
                  label: Text('Több fotós (Betanulás)'),
                ),
              ],
              selected: {_activeTabMode},
              onSelectionChanged: (set) {
                setState(() {
                  _activeTabMode = set.first;
                  if (_activeTabMode == 1) {
                    _cameraController.stop();
                    _pulseAnimController.stop();
                  } else {
                    _cameraController.start();
                    if (!_pulseAnimController.isAnimating) {
                      _pulseAnimController.repeat(reverse: true);
                    }
                  }
                });
              },
              style: SegmentedButton.styleFrom(
                selectedBackgroundColor: Colors.amberAccent,
                selectedForegroundColor: Colors.black,
                backgroundColor: const Color(0xFF1E293B),
                foregroundColor: Colors.white70,
              ),
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          // Main viewport: either live AR camera overlay or multi-photo list.
          Expanded(
            child: _activeTabMode == 0 ? _buildLiveArView() : _buildMultiPhotoView(),
          ),

          // Shared bottom statistics and save bar.
          _buildBottomSummaryCard(),
        ],
      ),
    );
  }

  /// Builds the live AR camera preview with crosshair painter, zone chips, and torch/grid controls.
  Widget _buildLiveArView() {
    final currentList = _zoneMites[_currentZoneIndex]!.isNotEmpty
        ? _zoneMites[_currentZoneIndex]!
        : _liveMites;

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenSize = Size(constraints.maxWidth, constraints.maxHeight);

        return Stack(
          fit: StackFit.expand,
          children: [
            // Live camera stream.
            MobileScanner(
              controller: _cameraController,
              errorBuilder: (context, error) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.videocam_off, color: Colors.amberAccent, size: 48),
                      const SizedBox(height: 12),
                      const Text(
                        'Kamera nem elérhető',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Text('Hiba: ${error.errorCode}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
                    ],
                  ),
                );
              },
            ),

            // Touch-input and animated crosshair overlay layer.
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapDown: (details) => _handleLiveScreenTap(details, screenSize),
              child: AnimatedBuilder(
                animation: _pulseAnimation,
                builder: (context, child) {
                  return CustomPaint(
                    size: screenSize,
                    painter: MiteCrosshairPainter(
                      mites: currentList,
                      screenSize: screenSize,
                      pulseScale: _pulseAnimation.value,
                      showGrid: _showGridGuide,
                      zoneName: _zones[_currentZoneIndex],
                    ),
                  );
                },
              ),
            ),

            // Top overlay bar: active zone count, torch/grid toggles, and zone selector chips.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xDD0F172A), Colors.transparent],
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '${_zones[_currentZoneIndex]} (${currentList.length} atka)',
                          style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        Row(
                          children: [
                            IconButton(
                              icon: Icon(_isTorchOn ? Icons.flash_on : Icons.flash_off, color: _isTorchOn ? Colors.amberAccent : Colors.white70),
                              tooltip: 'Vaku megvilágítás',
                              onPressed: _toggleTorch,
                            ),
                            IconButton(
                              icon: Icon(_showGridGuide ? Icons.grid_on : Icons.grid_off, color: _showGridGuide ? Colors.tealAccent : Colors.white70),
                              tooltip: 'Zóna segédrács',
                              onPressed: () => setState(() => _showGridGuide = !_showGridGuide),
                            ),
                          ],
                        ),
                      ],
                    ),
                    // Horizontal zone selector chips.
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: List.generate(_zones.length, (idx) {
                          final bool isCurrent = idx == _currentZoneIndex;
                          final int count = _zoneMites[idx]!.length;
                          final bool isLocked = _zoneMites[idx]!.isNotEmpty;

                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3.0),
                            child: ChoiceChip(
                              label: Text(
                                '${_zones[idx]} ${isLocked ? '($count ✓)' : ''}',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                  color: isCurrent ? Colors.black : Colors.white70,
                                ),
                              ),
                              selected: isCurrent,
                              selectedColor: Colors.amberAccent,
                              backgroundColor: const Color(0xFF1E293B),
                              onSelected: (selected) {
                                if (selected) {
                                  setState(() {
                                    _currentZoneIndex = idx;
                                    if (_zoneMites[idx]!.isEmpty) {
                                      _generateInitialLiveMites();
                                    }
                                  });
                                }
                              },
                            ),
                          );
                        }),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Floating action bar at the bottom of the live feed to rescan or lock the zone.
            Positioned(
              bottom: 12,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  IconButton.filled(
                    style: IconButton.styleFrom(backgroundColor: const Color(0xFF1E293B)),
                    icon: const Icon(Icons.refresh, color: Colors.white70, size: 20),
                    tooltip: 'Újraolvasás',
                    onPressed: _rescanCurrentZone,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0F766E),
                          foregroundColor: Colors.tealAccent,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _lockCurrentZoneAndNext,
                        icon: const Icon(Icons.check, size: 18),
                        label: Text(
                          _currentZoneIndex < _zones.length - 1
                              ? 'Szektor rögzítése (${currentList.length} atka) ➔'
                              : 'Szektor rögzítése (${currentList.length} atka)',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Builds the multi-photo calibration view for capturing and inspecting sector photos.
  Widget _buildMultiPhotoView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Informational banner explaining multi-photo calibration mode.
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amberAccent.withAlpha(80)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.photo_library, color: Colors.amberAccent, size: 22),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Közeli, nagy felbontású makró fotók készítése szektoronként az aljdeszkáról. '
                    'Kiváló betanuláshoz, kétes pontok utólagos kinagyításához és igazolható dokumentációhoz.',
                    style: TextStyle(color: Colors.white70, fontSize: 12, height: 1.3),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Capture new sector photo button.
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amberAccent,
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _isCapturingPhoto ? null : _takeSectorPhoto,
              icon: _isCapturingPhoto
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                    )
                  : const Icon(Icons.camera_alt),
              label: Text(
                _isCapturingPhoto
                    ? 'Kamera indítása...'
                    : 'Új szektor fotózása (${_photoSectors.length + 1}. fotó)',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Captured sector photos list or empty placeholder.
          if (_photoSectors.isEmpty)
            Container(
              height: 150,
              width: double.infinity,
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B).withAlpha(120),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_a_photo, color: Colors.white30, size: 40),
                    SizedBox(height: 8),
                    Text(
                      'Még nem készítettél szektorfotót.',
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            Text(
              'Rögzített szektorok (${_photoSectors.length} db fotó):',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
            ),
            const SizedBox(height: 8),
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _photoSectors.length,
              itemBuilder: (context, index) {
                final sec = _photoSectors[index];
                return Card(
                  color: const Color(0xFF1E293B),
                  margin: const EdgeInsets.only(bottom: 8),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        File(sec.imagePath),
                        width: 50,
                        height: 50,
                        fit: BoxFit.cover,
                      ),
                    ),
                    title: Text(
                      sec.label,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    subtitle: Text(
                      'Észlelt atka: ${sec.miteCount} db (Koppints a kinagyításhoz)',
                      style: const TextStyle(color: Colors.amberAccent, fontSize: 11),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.zoom_in, color: Colors.tealAccent),
                          tooltip: 'Megnyitás és pontozás',
                          onPressed: () => _openPhotoAnnotator(sec),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                          tooltip: 'Fotó törlése',
                          onPressed: () async {
                            final bool? confirmed = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: const Color(0xFF1E293B),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                title: const Text(
                                  'Szektorfotó törlése?',
                                  style: TextStyle(color: Colors.amberAccent),
                                ),
                                content: Text(
                                  'Biztosan törlöd a(z) "${sec.label}" fotót és az atka-jelöléseit?',
                                  style: const TextStyle(color: Colors.white70),
                                ),
                                actions: [
                                  SizedBox(
                                    height: 44,
                                    child: TextButton(
                                      onPressed: () => Navigator.pop(ctx, false),
                                      child: const Text(
                                        'Mégse',
                                        style: TextStyle(color: Colors.white70),
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    height: 44,
                                    child: ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.redAccent,
                                        foregroundColor: Colors.white,
                                      ),
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const Text('Törlés'),
                                    ),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed != true) return;
                            try {
                              final f = File(sec.imagePath);
                              if (await f.exists()) {
                                await f.delete();
                              }
                            } catch (_) {}
                            if (mounted) {
                              setState(() => _photoSectors.removeAt(index));
                            }
                          },
                        ),
                      ],
                    ),
                    onTap: () => _openPhotoAnnotator(sec),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  /// Builds the persistent bottom card displaying total count, daily drop, advice, and save action.
  Widget _buildBottomSummaryCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: const BoxDecoration(
        color: Color(0xFF1E293B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [
          BoxShadow(color: Colors.black87, blurRadius: 12, offset: Offset(0, -3)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Summary statistics row.
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _buildStatColumn('Mód', _activeTabMode == 0 ? 'Élőképes AR' : 'Több fotós', Colors.white70),
              Container(width: 1, height: 28, color: Colors.white24),
              _buildStatColumn('Összes atka', '$_totalMitesCount db', Colors.orangeAccent),
              Container(width: 1, height: 28, color: Colors.white24),
              _buildStatColumn('Napi hullás', '${_dailyDrop.toStringAsFixed(1)} /nap', _severityColor),
            ],
          ),
          const SizedBox(height: 8),

          // Infestation severity advice banner.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: _severityColor.withAlpha(25),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _severityColor.withAlpha(120)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 15, color: _severityColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _severityAdvice,
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // Save analysis button.
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.tealAccent,
                foregroundColor: const Color(0xFF0F172A),
                elevation: 3,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _saveResult,
              icon: const Icon(Icons.save, size: 20),
              label: Text(
                'Eredmény mentése ($_totalMitesCount db atka)',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Builds a centered metric column for the bottom summary card.
  Widget _buildStatColumn(String label, String value, Color color) {
    return Column(
      children: [
        Text(label, style: const TextStyle(color: Colors.white54, fontSize: 10.5)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 15)),
      ],
    );
  }
}

/// Custom painter that renders numbered crosshairs over a captured sector photo.
class PhotoPointsPainter extends CustomPainter {
  final List<Offset> points;
  PhotoPointsPainter({required this.points});

  /// Draws red crosshairs, orange rings, and `#N` labels at each normalized mite point.
  @override
  void paint(Canvas canvas, Size size) {
    final crossPaint = Paint()
      ..color = Colors.redAccent
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;

    final circlePaint = Paint()
      ..color = Colors.orangeAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    for (int i = 0; i < points.length; i++) {
      final p = points[i];
      final center = Offset(p.dx * size.width, p.dy * size.height);
      const crossSize = 10.0;

      canvas.drawLine(
        Offset(center.dx - crossSize, center.dy),
        Offset(center.dx + crossSize, center.dy),
        crossPaint,
      );
      canvas.drawLine(
        Offset(center.dx, center.dy - crossSize),
        Offset(center.dx, center.dy + crossSize),
        crossPaint,
      );
      canvas.drawCircle(center, 14.0, circlePaint);

      textPainter.text = TextSpan(
        text: '#${i + 1}',
        style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(center.dx + 10, center.dy - 16));
    }
  }

  @override
  bool shouldRepaint(covariant PhotoPointsPainter oldDelegate) => true;
}

/// Custom painter that draws the 2x2 scanning grid and pulsing mite crosshairs in live AR mode.
class MiteCrosshairPainter extends CustomPainter {
  final List<Offset> mites;
  final Size screenSize;
  final double pulseScale;
  final bool showGrid;
  final String zoneName;

  MiteCrosshairPainter({
    required this.mites,
    required this.screenSize,
    required this.pulseScale,
    required this.showGrid,
    required this.zoneName,
  });

  /// Renders the optional 2x2 zone guide frame and animated crosshair markers.
  @override
  void paint(Canvas canvas, Size size) {
    // 1. Optional 2x2 zone guide lines and bounding rectangle.
    if (showGrid) {
      final gridPaint = Paint()
        ..color = Colors.tealAccent.withAlpha(50)
        ..strokeWidth = 1.2
        ..style = PaintingStyle.stroke;

      canvas.drawLine(
        Offset(size.width / 2, size.height * 0.12),
        Offset(size.width / 2, size.height * 0.85),
        gridPaint,
      );
      canvas.drawLine(
        Offset(0, size.height * 0.48),
        Offset(size.width, size.height * 0.48),
        gridPaint,
      );

      final rectPaint = Paint()
        ..color = Colors.tealAccent.withAlpha(90)
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            size.width * 0.08,
            size.height * 0.16,
            size.width * 0.84,
            size.height * 0.65,
          ),
          const Radius.circular(14),
        ),
        rectPaint,
      );
    }

    // 2. Render mite crosshairs (+) and pulsing indicator rings.
    final crossPaint = Paint()
      ..color = Colors.deepOrangeAccent
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;

    final circlePaint = Paint()
      ..color = Colors.orangeAccent.withAlpha(140)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    for (int i = 0; i < mites.length; i++) {
      final norm = mites[i];
      final center = Offset(norm.dx * size.width, norm.dy * size.height);
      const crossSize = 12.0;

      canvas.drawLine(
        Offset(center.dx - crossSize, center.dy),
        Offset(center.dx + crossSize, center.dy),
        crossPaint,
      );
      canvas.drawLine(
        Offset(center.dx, center.dy - crossSize),
        Offset(center.dx, center.dy + crossSize),
        crossPaint,
      );

      canvas.drawCircle(center, 18.0 * pulseScale, circlePaint);

      textPainter.text = TextSpan(
        text: '#${i + 1}',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.bold,
          shadows: [
            Shadow(color: Colors.black, blurRadius: 4),
          ],
        ),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(center.dx + 12, center.dy - 18));
    }
  }

  @override
  bool shouldRepaint(covariant MiteCrosshairPainter oldDelegate) {
    return oldDelegate.mites != mites ||
        oldDelegate.pulseScale != pulseScale ||
        oldDelegate.showGrid != showGrid ||
        oldDelegate.zoneName != zoneName;
  }
}
