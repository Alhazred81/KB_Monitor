import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../hive_model.dart';
import '../services/boss_presence_service.dart';
import '../services/hive_notifications.dart';
import '../services/hive_repository.dart';
import '../services/hive_tasks_calendar.dart';
import '../services/location_compass_service.dart';
import '../services/ntfy_service.dart';
import '../widgets/alert_dialogs.dart';
import '../widgets/candy_icon.dart';
import '../widgets/hive_config_dialog.dart';
import '../widgets/hive_detail_sheet.dart';
import '../widgets/hive_tower_icon.dart';
import '../widgets/honey_pot_icon.dart';
import '../widgets/queen_replacement_dialog.dart';
import '../widgets/scanner_controls.dart';
import '../widgets/scanner_overlay.dart';
import '../widgets/top_gps_bar.dart';
import '../widgets/waterer_icon.dart';
import 'new_hive_wizard_screen.dart';
import 'office_dashboard_screen.dart';
import 'processing_room_screen.dart';
import 'settings_screen.dart';
import 'weekly_calendar_screen.dart';

class MapAndScannerScreen extends StatefulWidget {
  const MapAndScannerScreen({super.key});

  @override
  State<MapAndScannerScreen> createState() => _MapAndScannerScreenState();
}

class _MapAndScannerScreenState extends State<MapAndScannerScreen>
    with TickerProviderStateMixin {
  final HiveRepository _repository = HiveRepository.instance;
  final LocationCompassService _locationCompass = LocationCompassService();
  final MapController _mapController = MapController();

  final MobileScannerController _cameraController = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
    torchEnabled: false,
  );

  bool _isScanning = false;
  bool _isNfcScanning = false;
  bool _hasGpsFix = false;
  bool _isAdvancedMode = false;
  bool _isSatelliteView = false;
  bool _isShowingEmergencyDialog = false;
  double _currentZoom = 18.5;

  // OTA / Firmware állapotok
  bool _apEnabled = false;
  String? _serverFwPath;
  String? _monitorFwPath;

  late AnimationController _nfcAnimController;
  late Animation<Color?> _nfcColorAnim;
  late AnimationController _redFlashController;
  late Animation<double> _redFlashOpacityAnim;

  double? _currentHeading;
  double? _compassAccuracy;
  String _statusMessage = 'GPS pozíció keresése...';
  DateTime _lastGpsUiUpdate = DateTime.now();

  @override
  void initState() {
    super.initState();
    _initAnimations();
    _initSensors();
    _repository.addListener(_onRepositoryChanged);
    BossPresenceService.instance.addListener(_onBossPresenceChanged);
    NtfyService.instance.addListener(_onNtfyAlertChanged);
    unawaited(NtfyService.instance.init());
    _onNtfyAlertChanged();
  }

  void _initAnimations() {
    _nfcAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    )..repeat(reverse: true);

    _nfcColorAnim = ColorTween(
      begin: Colors.amberAccent,
      end: Colors.redAccent,
    ).animate(_nfcAnimController);

    _redFlashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    )..repeat(reverse: true);

    _redFlashOpacityAnim = Tween<double>(begin: 0.2, end: 1.0).animate(
      CurvedAnimation(parent: _redFlashController, curve: Curves.easeInOut),
    );
  }

  void _initSensors() {
    _locationCompass.initCompass((heading, accuracy) {
      if (mounted) {
        setState(() {
          _currentHeading = heading;
          _compassAccuracy = accuracy;
        });
      }
    });
    _updateGpsLocation();
  }

  void _onRepositoryChanged() {
    if (!mounted) return;
    setState(() {});
    _presentPendingEmergencyOrTomorrowPopup();
  }

  void _onBossPresenceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onNtfyAlertChanged() {
    if (!mounted) return;
    final NtfyHighPriorityAlert? alert =
        NtfyService.instance.latestForegroundAlert;
    if (alert == null) return;

    NtfyService.instance.consumeForegroundAlert();
    if (alert.priority < 4) return;

    final String category = alert.priority >= 5
        ? 'ntfy_critical'
        : 'ntfy_high';

    _repository.triggerEmergencyAlert(
      id: 'NTFY_${alert.id}',
      category: category,
      title: alert.title,
      message:
          'Telephely: ${alert.siteName} (${alert.topic}) • P${alert.priority}\n\n'
          '${alert.message}',
      isTest: false,
    );
  }

  void _presentPendingEmergencyOrTomorrowPopup() {
    if (!mounted || _isShowingEmergencyDialog) return;

    if (_repository.pendingAppAlerts.isNotEmpty) {
      final AppAlertEvent alert = _repository.pendingAppAlerts.first;
      _isShowingEmergencyDialog = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _isShowingEmergencyDialog = false;
          return;
        }
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => EmergencySirenDialog(
            event: alert,
            onAcknowledge: () => _repository.acknowledgeAlert(alert.id),
            onJumpToHive: alert.hiveId != null
                ? () {
                    final h = _repository.getHiveById(alert.hiveId!);
                    if (h != null) {
                      _focusOnHive(h);
                    }
                  }
                : null,
          ),
        ).whenComplete(() {
          _isShowingEmergencyDialog = false;
        });
      });
      return;
    }

    if (_repository.shouldAutoShowTomorrowPopup()) {
      final tomorrowGroups = _repository.getTomorrowGroupedTasks();
      final todayOrOverdue = _repository
          .getGroupedTasksForWindow(daysAhead: 0, includeOverdue: true)
          .length;
      if (tomorrowGroups.isNotEmpty) {
        _repository.markTomorrowPopupShownToday();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          showDialog<void>(
            context: context,
            builder: (ctx) => TomorrowTasksPopupDialog(
              tomorrowGroups: tomorrowGroups,
              todayOrOverdueCount: todayOrOverdue,
              onOpenCalendar: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => WeeklyCalendarScreen(
                      repository: _repository,
                      onOpenHiveOnMap: _focusOnHive,
                    ),
                  ),
                );
              },
            ),
          );
        });
      }
    }
  }

  Future<void> _updateGpsLocation() async {
    final LatLng? loc = await _locationCompass.updatePosition();
    if (!mounted) return;

    final now = DateTime.now();
    if (now.difference(_lastGpsUiUpdate).inMilliseconds >= 500 || loc != null) {
      _lastGpsUiUpdate = now;
      setState(() {
        _hasGpsFix = loc != null;
        _statusMessage = _locationCompass.statusMessage;
      });
    }

    if (loc != null) {
      unawaited(
        BossPresenceService.instance.evaluatePositionAndReportPresence(loc),
      );
    }
  }

  void _focusOnHive(HiveData hive) {
    _mapController.move(hive.location, _currentZoom);
    _showHiveDetails(hive);
  }

  void _centerOnHivesOrGps() {
    final hives = _repository.hives;
    final target = _hasGpsFix
        ? _locationCompass.currentPosition
        : (hives.isNotEmpty
              ? hives.first.location
              : _locationCompass.currentPosition);
    _mapController.move(target, _currentZoom);
  }

  void _zoomBy(double delta) {
    final nextZoom = (_currentZoom + delta).clamp(5.0, 20.0);
    setState(() => _currentZoom = nextZoom);
    final center = _mapController.camera.center;
    _mapController.move(center, nextZoom);
  }

  void _onHiveMarkerTapped(HiveData hive) {
    final liveHive = _repository.resolveLiveHive(hive);
    if (liveHive.isLocked) {
      showLockedHiveWarningDialog(
        context: context,
        hive: liveHive,
        repository: _repository,
        onOpenDetails: () => _showHiveDetails(liveHive),
      );
      return;
    }
    _showHiveDetails(liveHive);
  }

  void _showHiveDetails(HiveData hive) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => HiveDetailSheet(
        hive: hive,
        redFlashOpacityAnim: _redFlashOpacityAnim,
        onConfigurePressed: () async {
          final liveHive = _repository.resolveLiveHive(hive);
          if (liveHive.isLocked) {
            await showLockedHiveWarningDialog(
              context: ctx,
              hive: liveHive,
              repository: _repository,
            );
            if (!liveHive.isLocked && ctx.mounted) {
              Navigator.pop(ctx);
              await showDialog<HiveData?>(
                context: context,
                builder: (_) => HiveConfigDialog(selectedHive: liveHive),
              );
            }
            return;
          }
          Navigator.pop(ctx);
          await showDialog<HiveData?>(
            context: context,
            builder: (_) => HiveConfigDialog(selectedHive: liveHive),
          );
        },
      ),
    );
  }

  void _showSyrupPumpSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        side: BorderSide(color: Colors.amberAccent, width: 1.5),
      ),
      builder: (ctx) {
        return ListenableBuilder(
          listenable: _repository,
          builder: (context, _) {
            final pump = _repository.syrupPump;
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      CandyIcon(size: 30, status: pump.status),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              pump.name,
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              getSyrupStatusLabel(pump.status),
                              style: TextStyle(
                                color: getSyrupStatusColor(pump.status),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Sziruptartály szint: ${pump.tankLevelPercent.toStringAsFixed(0)}% • Szivattyúzott összesen: ${pump.totalPumpedLiters.toStringAsFixed(1)} L',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Állapot: ${pump.lastOperationStatus}',
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                  if (pump.isPumpInterlocked || pump.status == 'blinking_red') ...[
                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(double.infinity, 48),
                      ),
                      onPressed: () {
                        _repository.resetPumpEmergencyInterlock(pump);
                        Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.lock_open),
                      label: const Text('Vészretesz feloldása'),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _showWatererSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        side: BorderSide(color: Colors.lightBlueAccent, width: 1.5),
      ),
      builder: (ctx) {
        return ListenableBuilder(
          listenable: _repository,
          builder: (context, _) {
            final w = _repository.waterer;
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      WatererIcon(size: 30, status: w.status),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              w.name,
                              style: const TextStyle(
                                color: Colors.lightBlueAccent,
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              getWatererStatusLabel(w.status),
                              style: TextStyle(
                                color: getWatererStatusColor(w.status),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Vízszint: ${w.waterLevel.toStringAsFixed(0)}% • Vízhőmérséklet: ${w.waterTemp.toStringAsFixed(1)} °C',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  if (w.emergencyStopReason != null &&
                      w.emergencyStopReason!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      w.emergencyStopReason!,
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                  if (w.isInterlocked || w.waterTemp <= 1.0) ...[
                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(double.infinity, 48),
                      ),
                      onPressed: () {
                        _repository.resetWatererEmergency();
                        Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.refresh),
                      label: const Text('Itató retesz feloldása'),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _showWeatherStationSheet() {
    final ws = _repository.weatherStation;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        side: BorderSide(color: Colors.amberAccent, width: 1.5),
      ),
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.wb_sunny,
                    color: Colors.amberAccent,
                    size: 30,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      ws.name,
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'Hőmérséklet: ${ws.temp.toStringAsFixed(1)} °C • Páratartalom: ${ws.humidity.toStringAsFixed(0)}%',
                style: const TextStyle(color: Colors.white, fontSize: 13.5),
              ),
              const SizedBox(height: 6),
              Text(
                'Légnyomás: ${ws.pressure.toStringAsFixed(1)} hPa • Szél: ${ws.windSpeed.toStringAsFixed(1)} m/s (${ws.windDirection}) • Csapadék: ${ws.rainAmount.toStringAsFixed(1)} mm',
                style: const TextStyle(color: Colors.white70, fontSize: 12.5),
              ),
            ],
          ),
        );
      },
    );
  }

  void _handleScannedCode(String code) {
    final clean = code.trim();
    if (clean.isEmpty) return;
    HapticFeedback.mediumImpact();

    final found = _repository.findElementByCode(clean);
    if (found is HiveData) {
      setState(() => _isScanning = false);
      _focusOnHive(found);
      return;
    }
    if (found is Map && found['hive'] is HiveData) {
      setState(() => _isScanning = false);
      _focusOnHive(found['hive'] as HiveData);
      return;
    }

    setState(() => _isScanning = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Ismeretlen kód: $clean'),
        backgroundColor: Colors.orange.shade800,
      ),
    );
  }

  bool get _isCompassRedFlashing {
    if (_compassAccuracy == null) return false;
    return _compassAccuracy! > 45.0;
  }

  Color get _compassColor {
    if (_isCompassRedFlashing) return Colors.redAccent;
    if (!_hasGpsFix) return Colors.amber;
    return Colors.tealAccent;
  }

  Color _hiveCardColor(HiveData h) {
    if (h.isQuarantined || h.status == 'flashing_red' || h.status == 'red') {
      return const Color(0xFFDC2626);
    }
    if (h.status == 'orange') {
      return const Color(0xFFF59E0B);
    }
    if (h.status == 'yellow') {
      return const Color(0xFFEAB308);
    }
    if (h.status == 'purple') {
      return const Color(0xFF9333EA);
    }
    return const Color(0xFF22C55E);
  }

  Widget _buildHiveFunctionIcon(HiveData h) {
    final String raw = h.familyFunction.trim().toLowerCase();
    final String cat = normalizeHiveFamilyFunctionCategory(h.familyFunction);

    if (h.isQuarantined || cat == 'hans') {
      return const Icon(
        Icons.local_fire_department,
        size: 26,
        color: Colors.white,
      );
    }
    if (raw == 'anyacsere' || h.isQueenReplacementActive) {
      return const Icon(Icons.emergency, size: 26, color: Colors.white);
    }
    if (raw.contains('szezon')) {
      return const Icon(Icons.timer_off, size: 25, color: Colors.white);
    }
    if (cat == 'cull' || raw.contains('selejt')) {
      return const Icon(Icons.call_merge, size: 26, color: Colors.white);
    }
    if (h.isDemaree || raw.contains('szapor') || raw.contains('demaree')) {
      return const Icon(Icons.call_split, size: 26, color: Colors.white);
    }
    if (raw == 'starter') {
      return const Icon(Icons.bolt, size: 26, color: Colors.white);
    }
    if (cat == 'nurse' || raw.contains('dajka')) {
      return const Icon(Icons.child_care, size: 26, color: Colors.white);
    }
    if (cat == 'donor' || raw.contains('donor')) {
      return const Icon(Icons.group, size: 26, color: Colors.white);
    }
    if (cat == 'breeder' ||
        raw.contains('törzs') ||
        raw.contains('torzs') ||
        raw.contains('anyacsalad') ||
        raw == 'anya') {
      return const Icon(
        Icons.workspace_premium,
        size: 26,
        color: Colors.white,
      );
    }
    if (cat == 'drone_breeder' || raw == 'apa' || raw.contains('apacsalad')) {
      return const Icon(Icons.male, size: 26, color: Colors.white);
    }
    if (cat == 'reserve' ||
        raw.contains('tartalék') ||
        raw.contains('tartalek')) {
      return const Icon(Icons.shield_outlined, size: 25, color: Colors.white);
    }
    if (cat == 'propolis' ||
        raw.contains('propolisz') ||
        h.hasPropolisGrid) {
      return const Icon(Icons.texture, size: 25, color: Colors.white);
    }
    if (cat == 'pollen' ||
        raw.contains('pollen') ||
        raw.contains('virágpor') ||
        raw.contains('viragpor') ||
        h.hasActivePollenTrap) {
      return const Icon(Icons.spa, size: 25, color: Colors.white);
    }
    if (raw.contains('méhméreg') || raw.contains('mehmereg')) {
      return const Icon(Icons.dangerous, size: 25, color: Colors.white);
    }
    if (raw.contains('pempő') || raw.contains('pempo')) {
      return const Icon(Icons.water_drop, size: 25, color: Colors.white);
    }

    return const HoneyPotIcon(size: 26, color: Colors.white);
  }

  @override
  void dispose() {
    _repository.removeListener(_onRepositoryChanged);
    BossPresenceService.instance.removeListener(_onBossPresenceChanged);
    NtfyService.instance.removeListener(_onNtfyAlertChanged);
    _nfcAnimController.dispose();
    _redFlashController.dispose();
    _locationCompass.dispose();
    _cameraController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<HiveData> hives = _repository.hives;
    final LatLng initialCenter = hives.isNotEmpty
        ? hives.first.location
        : _locationCompass.currentPosition;

    return Scaffold(
      backgroundColor: const Color(0xFF1E293B),
      body: SafeArea(
        child: Stack(
          children: [
            FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: initialCenter,
                initialZoom: _currentZoom,
                maxZoom: 20.0,
                minZoom: 5.0,
                onPositionChanged: (pos, hasGesture) {
                  if (hasGesture && (pos.zoom - _currentZoom).abs() > 0.05) {
                    _currentZoom = pos.zoom;
                  }
                },
              ),
              children: [
                TileLayer(
                  urlTemplate: _isSatelliteView
                      ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                      : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'hu.kaptar.monitor',
                ),
                MarkerLayer(
                  markers: [
                    for (final h in hives)
                      Marker(
                        point: h.location,
                        width: 82,
                        height: 86,
                        child: GestureDetector(
                          onTap: () => _onHiveMarkerTapped(h),
                          child: _buildHiveMapMarker(h),
                        ),
                      ),
                    Marker(
                      point: _repository.syrupPump.location,
                      width: 64,
                      height: 64,
                      child: GestureDetector(
                        onTap: _showSyrupPumpSheet,
                        child: Center(
                          child: CandyIcon(
                            size: 40,
                            status: _repository.syrupPump.status,
                          ),
                        ),
                      ),
                    ),
                    Marker(
                      point: _repository.waterer.location,
                      width: 60,
                      height: 60,
                      child: GestureDetector(
                        onTap: _showWatererSheet,
                        child: Center(
                          child: WatererIcon(
                            size: 38,
                            status: _repository.waterer.status,
                          ),
                        ),
                      ),
                    ),
                    Marker(
                      point: _repository.weatherStation.location,
                      width: 56,
                      height: 56,
                      child: GestureDetector(
                        onTap: _showWeatherStationSheet,
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xCC0F172A),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.amberAccent,
                              width: 1.8,
                            ),
                          ),
                          child: const Icon(
                            Icons.wb_sunny,
                            color: Colors.amberAccent,
                            size: 28,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),

            // Bal felső sárga + gomb és felső gyorsikonok
            Positioned(
              top: 10,
              left: 10,
              right: 10,
              child: Row(
                children: [
                  Material(
                    color: const Color(0xFFFACC15),
                    borderRadius: BorderRadius.circular(14),
                    elevation: 4,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => NewHiveWizardScreen(
                              locationService: _locationCompass,
                              repository: _repository,
                            ),
                          ),
                        );
                      },
                      child: const SizedBox(
                        width: 54,
                        height: 54,
                        child: Icon(
                          Icons.add,
                          color: Colors.black,
                          size: 32,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _buildTopDarkIconButton(
                    icon: Icons.desktop_windows,
                    tooltip: 'Iroda',
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              OfficeDashboardScreen(repository: _repository),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  _buildTopDarkIconButton(
                    icon: Icons.factory,
                    tooltip: 'Feldolgozóhelyiség',
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              ProcessingRoomScreen(repository: _repository),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  _buildTopDarkIconButton(
                    icon: Icons.my_location,
                    tooltip: 'Középre igazítás',
                    onTap: _centerOnHivesOrGps,
                  ),
                  const SizedBox(width: 8),
                  _buildTopDarkIconButton(
                    icon: _isSatelliteView ? Icons.map : Icons.navigation,
                    tooltip: _isSatelliteView
                        ? 'Utcai térkép nézet'
                        : 'Műhold nézet',
                    onTap: () =>
                        setState(() => _isSatelliteView = !_isSatelliteView),
                  ),
                ],
              ),
            ),

            // Jobb oldali lebegő nagyító / kicsinyítő / beállítások gombok
            Positioned(
              top: 76,
              right: 10,
              child: Column(
                children: [
                  _buildSideMapButton(
                    icon: Icons.zoom_in,
                    tooltip: 'Nagyítás',
                    onTap: () => _zoomBy(0.75),
                  ),
                  const SizedBox(height: 10),
                  _buildSideMapButton(
                    icon: Icons.zoom_out,
                    tooltip: 'Kicsinyítés',
                    onTap: () => _zoomBy(-0.75),
                  ),
                  const SizedBox(height: 10),
                  _buildSideMapButton(
                    icon: Icons.settings,
                    tooltip: 'Beállítások',
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => SettingsScreen(
                            repository: _repository,
                            initialUrl: _repository.supabaseUrl,
                            initialAnonKey: _repository.supabaseAnonKey,
                            initialAdvancedMode: _isAdvancedMode,
                            initialApEnabled: _apEnabled,
                            initialServerFwPath: _serverFwPath,
                            initialMonitorFwPath: _monitorFwPath,
                            onAdvancedModeChanged: (v) =>
                                setState(() => _isAdvancedMode = v),
                            onConfigSaved: (url, key, adv) {
                              setState(() => _isAdvancedMode = adv);
                            },
                            onOtaSave: (ap, srv, mon) async {
                              setState(() {
                                _apEnabled = ap;
                                _serverFwPath = srv;
                                _monitorFwPath = mon;
                              });
                            },
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),

            if (_isAdvancedMode)
              TopGpsBar(
                hasGpsFix: _hasGpsFix,
                isRedFlashing: _isCompassRedFlashing,
                redOpacityAnim: _redFlashOpacityAnim,
                compassColor: _compassColor,
                statusMessage: _statusMessage,
                headingText: _locationCompass.getHeadingText(_currentHeading),
                onRefresh: _updateGpsLocation,
              ),

            ScannerControls(
              isNfcScanning: _isNfcScanning,
              nfcColorAnim: _nfcColorAnim,
              onCameraPressed: () => setState(() => _isScanning = true),
              onNfcPressed: () => setState(() => _isNfcScanning = true),
              onNfcStop: () => setState(() => _isNfcScanning = false),
            ),

            if (_isScanning)
              Positioned.fill(
                child: ScannerOverlay(
                  cameraController: _cameraController,
                  onDetect: _handleScannedCode,
                  onClose: () => setState(() => _isScanning = false),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHiveMapMarker(HiveData h) {
    final Color fill = _hiveCardColor(h);
    final double headingRad =
        ((h.entranceHeading ?? 180.0) - 90.0) * math.pi / 180.0;

    return SizedBox(
      width: 82,
      height: 86,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: h.isLocked ? Colors.amberAccent : Colors.white,
                width: h.isLocked ? 3.0 : 2.5,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black45,
                  blurRadius: 6,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: Center(child: _buildHiveFunctionIcon(h)),
          ),
          if (h.isLocked || h.queenReplacementState == 'introduced_cage')
            Positioned(
              top: 6,
              left: 6,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: h.isLocked
                      ? const Color(0xFFF59E0B)
                      : const Color(0xFF0284C7),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.8),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black54,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Icon(
                  h.isLocked ? Icons.lock : Icons.lock_clock,
                  size: 14,
                  color: h.isLocked ? Colors.black : Colors.white,
                ),
              ),
            )
          else if (h.isTopPerformer)
            Positioned(
              top: 10,
              left: 8,
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.amberAccent, width: 1.8),
                ),
                child: const Icon(
                  Icons.star,
                  size: 13,
                  color: Colors.amberAccent,
                ),
              ),
            ),
          if (h.isQuarantined || h.status == 'red' || h.status == 'flashing_red')
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFB91C1C),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white, width: 1.4),
                ),
                child: const Text(
                  '!',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ),
          if (h.hasExtraBoxes)
            Positioned(
              bottom: 14,
              right: 6,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: Colors.amberAccent, width: 1.8),
                ),
                child: const Center(
                  child: HiveTowerIcon(size: 14, color: Colors.amberAccent),
                ),
              ),
            ),
          Positioned(
            bottom: 2,
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: const Color(0xFFFACC15),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF1E293B), width: 1.6),
              ),
              child: Transform.rotate(
                angle: headingRad,
                child: const Icon(
                  Icons.play_arrow,
                  size: 12,
                  color: Color(0xFF1E293B),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopDarkIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFF1E293B).withAlpha(230),
      borderRadius: BorderRadius.circular(14),
      elevation: 4,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 50,
            height: 50,
            child: Icon(icon, color: Colors.white70, size: 24),
          ),
        ),
      ),
    );
  }

  Widget _buildSideMapButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFF1E293B).withAlpha(235),
      borderRadius: BorderRadius.circular(14),
      elevation: 4,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 52,
            height: 52,
            child: Icon(icon, color: const Color(0xFFFACC15), size: 26),
          ),
        ),
      ),
    );
  }
}
