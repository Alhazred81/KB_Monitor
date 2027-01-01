// Interactive apiary map and QR/NFC scanner home screen.
//
// Renders hives, syrup pump, waterer, and weather station markers on an
// OpenStreetMap or satellite tile layer, manages GPS/compass orientation,
// handles high-priority ntfy and emergency alerts, and launches QR/NFC scans
// and management sub-screens.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../hive_model.dart';
import '../services/boss_presence_service.dart';
import '../services/hive_repository.dart';
import '../services/location_compass_service.dart';
import '../services/nfc_frame_service.dart';
import '../services/ntfy_service.dart';
import '../services/scan_input_validator.dart';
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

/// Primary map view with live hive markers, alert overlays, and QR/NFC scanning.
class MapAndScannerScreen extends StatefulWidget {
  const MapAndScannerScreen({super.key});

  @override
  State<MapAndScannerScreen> createState() => _MapAndScannerScreenState();
}

/// Manages map state, compass rotation, scanner controllers, and alert sheets.
class _MapAndScannerScreenState extends State<MapAndScannerScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final HiveRepository _repository = HiveRepository.instance;
  final LocationCompassService _locationCompass = LocationCompassService();
  final MapController _mapController = MapController();

  MobileScannerController? _cameraController;

  bool _isScanning = false;
  bool _isDetailSheetOpen = false;
  bool _isNfcScanning = false;
  StreamSubscription<NfcTagReadEvent>? _nfcSub;
  bool _hasGpsFix = false;
  bool _isAdvancedMode = false;
  bool _isSatelliteView = false;
  bool _followCompassHeading = false;
  double _mapRotationDeg = 0.0;
  bool _compassCalibrationBannerDismissed = false;
  bool _isShowingEmergencyDialog = false;
  double _currentZoom = 18.5;

  // OTA / firmware configuration state passed to SettingsScreen
  bool _apEnabled = false;
  String? _serverFwPath;
  String? _monitorFwPath;

  late AnimationController _nfcAnimController;
  late Animation<Color?> _nfcColorAnim;
  late AnimationController _redFlashController;
  late Animation<double> _redFlashOpacityAnim;
  late AnimationController _gentlePulseController;
  late Animation<double> _gentlePulseAnim;

  double? _currentHeading;
  double? _compassAccuracy;
  String _statusMessage = 'GPS pozíció keresése...';
  DateTime _lastGpsUiUpdate = DateTime.now();

  /// Subscribes to lifecycle events, animations, sensors, repository, and alerts.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initAnimations();
    _initSensors();
    _repository.addListener(_onRepositoryChanged);
    BossPresenceService.instance.addListener(_onBossPresenceChanged);
    NtfyService.instance.addListener(_onNtfyAlertChanged);
    unawaited(NtfyService.instance.init());
    _onNtfyAlertChanged();
  }

  /// Pauses compass and flashing animations when the app is backgrounded.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _locationCompass.resumeCompass();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _locationCompass.pauseCompass();
      _syncController(_redFlashController, false);
      _syncController(_gentlePulseController, false);
    }
  }

  /// Initializes NFC, critical red-flash, and gentle task-pulse animations.
  void _initAnimations() {
    _nfcAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    _nfcColorAnim = ColorTween(
      begin: Colors.amberAccent,
      end: Colors.redAccent,
    ).animate(_nfcAnimController);

    _redFlashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );

    _redFlashOpacityAnim = Tween<double>(begin: 0.2, end: 1.0).animate(
      CurvedAnimation(parent: _redFlashController, curve: Curves.easeInOut),
    );

    _gentlePulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );

    _gentlePulseAnim = Tween<double>(begin: 0.15, end: 0.92).animate(
      CurvedAnimation(parent: _gentlePulseController, curve: Curves.easeInOut),
    );
  }

  /// Starts or stops [ctrl] depending on [shouldRun] without redundant restarts.
  void _syncController(AnimationController ctrl, bool shouldRun) {
    if (shouldRun) {
      if (!ctrl.isAnimating) {
        ctrl.repeat(reverse: true);
      }
    } else if (ctrl.isAnimating) {
      ctrl.stop();
      ctrl.value = 0.0;
    }
  }

  /// Opens the camera barcode/QR overlay scanner.
  void _startScanning() {
    _cameraController ??= MobileScannerController(
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
      torchEnabled: false,
    );
    if (!_isScanning) {
      setState(() => _isScanning = true);
    }
  }

  /// Closes the camera scanner overlay and disposes its controller after frame.
  void _stopScanning() {
    final MobileScannerController? ctrl = _cameraController;
    _cameraController = null;
    if (_isScanning) {
      setState(() => _isScanning = false);
    }
    if (ctrl != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ctrl.dispose();
      });
    }
  }

  /// Starts a single-shot NFC tag reading session from the map screen.
  Future<void> _startNfcScanning() async {
    if (_isNfcScanning) return;
    await _nfcSub?.cancel();
    if (!mounted) return;

    setState(() => _isNfcScanning = true);
    _nfcSub = NfcFrameService.instance.tagStream.listen(_handleSingleNfcRead);

    final bool started = await NfcFrameService.instance.startBatchSession(
      duplicateCooldown: Duration.zero,
    );
    if (!started && mounted) {
      await _stopNfcScanning();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'NFC olvasó nem elérhető vagy ki van kapcsolva ezen az eszközön.',
          ),
          backgroundColor: Colors.orange.shade800,
        ),
      );
    }
  }

  /// Stops the active NFC listening session and resets UI state.
  Future<void> _stopNfcScanning() async {
    await _nfcSub?.cancel();
    _nfcSub = null;
    await NfcFrameService.instance.stopBatchSession();
    if (mounted && _isNfcScanning) {
      setState(() => _isNfcScanning = false);
    }
  }

  /// Resolves a scanned NFC tag to a hive, box, or frame and focuses it.
  Future<void> _handleSingleNfcRead(NfcTagReadEvent event) async {
    // On the main map screen, stop immediately after reading a single tag.
    await _stopNfcScanning();
    if (!mounted) return;
    HapticFeedback.mediumImpact();

    final found =
        _repository.findElementOrFrameByNfc(event.uid) ??
        _repository.findElementOrFrameByNfc(event.rawUid);

    if (found is HiveData) {
      _focusOnHive(found);
      return;
    }
    if (found is Map &&
        found['hive'] is HiveData &&
        found['box'] is BoxElement) {
      _focusOnHive(found['hive'] as HiveData);
      return;
    }
    if (found is Map && found['frame'] is BeeFrame) {
      final BeeFrame frame = found['frame'] as BeeFrame;
      final HiveData? hive = found['hive'] as HiveData?;
      if (hive != null) {
        _focusOnHive(hive);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Keret: ${frame.code} (${BeeFrame.functionLabel(frame.functionType)}) • ${hive.name}',
            ),
            backgroundColor: Colors.teal.shade700,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Keret: ${frame.code} • ${BeeFrame.functionLabel(frame.functionType)} (${BeeFrame.statusLabel(frame.status)})',
            ),
            backgroundColor: Colors.teal.shade700,
          ),
        );
      }
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Ismeretlen NFC tag: ${event.uid}'),
        backgroundColor: Colors.orange.shade800,
      ),
    );
  }

  /// Applies a normalized map rotation angle in degrees to [_mapController].
  void _applyMapRotation(double degrees) {
    final double normalized = ((degrees % 360.0) + 360.0) % 360.0;
    final double signedDeg = normalized > 180.0 ? normalized - 360.0 : normalized;
    _mapRotationDeg = signedDeg;
    try {
      _mapController.rotate(signedDeg);
    } catch (_) {
      // Ignore if MapController is not yet attached to the widget tree.
    }
  }

  /// Toggles between north-up orientation and live phone compass heading.
  void _toggleMapOrientation() {
    final bool nextFollow = !_followCompassHeading;
    setState(() {
      _followCompassHeading = nextFollow;
      if (nextFollow && LocationCompassService.isAccuracyPoor(_compassAccuracy)) {
        _compassCalibrationBannerDismissed = false;
      }
    });
    if (nextFollow) {
      _applyMapRotation(-(_currentHeading ?? 0.0));
    } else {
      _applyMapRotation(0.0);
    }
  }

  /// Initializes compass listener and triggers an initial GPS position update.
  void _initSensors() {
    _locationCompass.initCompass((heading, accuracy) {
      if (!mounted) return;
      final bool wasPoor = LocationCompassService.isAccuracyPoor(
        _compassAccuracy,
      );
      final bool poorNow = LocationCompassService.isAccuracyPoor(accuracy);
      _currentHeading = heading;
      _compassAccuracy = accuracy;
      if (!poorNow) {
        _compassCalibrationBannerDismissed = false;
      }
      // Skip ~3 Hz full map rebuilds unless rotation, advanced HUD, or calibration warning changed.
      if (!_followCompassHeading && !_isAdvancedMode && poorNow == wasPoor) {
        return;
      }
      setState(() {
        if (_followCompassHeading && heading != null) {
          _applyMapRotation(-heading);
        }
      });
    });
    _updateGpsLocation();
  }

  /// Refreshes map markers and checks for pending emergency/task popups.
  void _onRepositoryChanged() {
    if (!mounted) return;
    setState(() {});
    _presentPendingEmergencyOrTomorrowPopup();
  }

  /// Rebuilds UI when boss geofence/presence status updates.
  void _onBossPresenceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// Processes incoming high-priority ntfy alerts and flags affected assets.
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

    String? matchedHiveId;
    final String combinedLower =
        '${alert.title} ${alert.message}'.toLowerCase();
    final bool isTheftOrCriticalAlarm =
        alert.priority >= 5 ||
        (alert.priority >= 4 &&
            (combinedLower.contains('szirup') ||
                combinedLower.contains('szivattyu') ||
                combinedLower.contains('szivattyú') ||
                combinedLower.contains('szelep'))) ||
        combinedLower.contains('lopas') ||
        combinedLower.contains('lopás') ||
        combinedLower.contains('riasztas') ||
        combinedLower.contains('riasztás') ||
        combinedLower.contains('kaptarmozgas') ||
        combinedLower.contains('mozgas') ||
        combinedLower.contains('doles');

    // Classify theft/tilt/critical device alarms and mark matching map entities red.
    if (isTheftOrCriticalAlarm) {
      final RegExp macRegex = RegExp(
        r'[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}',
      );
      final List<String> matchedMacs = macRegex
          .allMatches('${alert.title} ${alert.message}')
          .map((m) => (m.group(0) ?? '').toUpperCase())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList();

      for (final mac in matchedMacs) {
        final HiveData? h = _repository.getHiveById(mac);
        if (h != null) {
          matchedHiveId ??= h.id;
          if (h.status != 'flashing_red') {
            h.status = 'flashing_red';
            _repository.updateHive(
              h,
              historyEventType: 'lopas_riasztas',
              historyDescription:
                  'Lopás-/mozgásriasztás (P${alert.priority}): a kaptár pirosan villog a térképen.',
              skipRelapseCheck: true,
            );
          }
        }
      }

      final bool hitsSyrup =
          combinedLower.contains('szirup') ||
          combinedLower.contains('adagolo') ||
          combinedLower.contains('adagoló') ||
          combinedLower.contains('tartaly') ||
          combinedLower.contains('tartály') ||
          combinedLower.contains('pumpa') ||
          combinedLower.contains('pump') ||
          combinedLower.contains(_repository.syrupPump.id.toLowerCase());
      if (hitsSyrup) {
        for (final p in _repository.allSyrupPumps) {
          p.isTheftAlarm = true;
          p.status = 'blinking_red';
        }
      }

      final bool hitsWaterer =
          combinedLower.contains('itato') ||
          combinedLower.contains('itató') ||
          combinedLower.contains('waterer') ||
          combinedLower.contains(_repository.waterer.id.toLowerCase());
      if (hitsWaterer) {
        _repository.waterer.isTheftAlarm = true;
        _repository.waterer.status = 'blinking_red';
      }

      final bool hitsWeather =
          combinedLower.contains('idojaras') ||
          combinedLower.contains('időjárás') ||
          combinedLower.contains('allomas') ||
          combinedLower.contains('állomás') ||
          combinedLower.contains('weather') ||
          combinedLower.contains('station') ||
          combinedLower.contains('szerver') ||
          combinedLower.contains(_repository.weatherStation.id.toLowerCase());
      if (hitsWeather) {
        _repository.weatherStation.isTheftAlarm = true;
        _repository.weatherStation.status = 'flashing_red';
      }
      if (hitsSyrup || hitsWaterer || hitsWeather) {
        setState(() {});
      }
    }

    _repository.triggerEmergencyAlert(
      id: 'NTFY_${alert.id}',
      category: category,
      hiveId: matchedHiveId,
      title: alert.title,
      message:
          'Telephely: ${alert.siteName} (${alert.topic}) • P${alert.priority}\n\n'
          '${alert.message}',
      isTest: false,
    );
  }

  /// Shows the next unacknowledged emergency siren or tomorrow's task summary popup.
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

  /// Fetches current GPS coordinates and reports boss proximity presence.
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

  /// Centers the map on [hive] and opens its detail bottom sheet.
  void _focusOnHive(HiveData hive) {
    _mapController.move(hive.location, _currentZoom);
    _showHiveDetails(hive);
  }

  /// Centers the map on the user's GPS position, or the first hive if unavailable.
  void _centerOnHivesOrGps() {
    final hives = _repository.hives;
    final target = _hasGpsFix
        ? _locationCompass.currentPosition
        : (hives.isNotEmpty
              ? hives.first.location
              : _locationCompass.currentPosition);
    _mapController.move(target, _currentZoom);
  }

  /// Adjusts map zoom level by [delta], clamped to supported tile bounds.
  void _zoomBy(double delta) {
    final nextZoom = (_currentZoom + delta).clamp(5.0, 20.0);
    setState(() => _currentZoom = nextZoom);
    final center = _mapController.camera.center;
    _mapController.move(center, nextZoom);
  }

  /// Handles a tap on a hive map marker, gating locked hives behind a warning.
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

  /// Opens the [HiveDetailSheet] modal and activates flashing if warranted.
  void _showHiveDetails(HiveData hive) {
    _isDetailSheetOpen = true;
    final bool hiveNeedsFlash =
        hive.isQuarantined ||
        hive.worstStatus == 'flashing_red' ||
        hive.feederStatus.trim().toLowerCase() == 'blinking_red';
    _syncController(_redFlashController, hiveNeedsFlash);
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
    ).whenComplete(() {
      _isDetailSheetOpen = false;
      if (mounted) setState(() {});
    });
  }

  /// Opens an ultrasonic sensor calibration dialog for syrup or water tanks.
  Future<void> _showTankCalibrationDialog({required bool isSyrupTank}) async {
    final emptyCtrl = TextEditingController(
      text: (isSyrupTank
              ? _repository.syrupTankCalibEmptyMm
              : _repository.watererCalibEmptyMm)
          .toStringAsFixed(0),
    );
    final fullCtrl = TextEditingController(
      text: (isSyrupTank
              ? _repository.syrupTankCalibFullMm
              : _repository.watererCalibFullMm)
          .toStringAsFixed(0),
    );
    final capCtrl = TextEditingController(
      text: (isSyrupTank
              ? _repository.syrupTankCapacityLiters
              : _repository.watererCapacityLiters)
          .toStringAsFixed(0),
    );
    final rawCtrl = TextEditingController(
      text: (isSyrupTank
              ? _repository.syrupTankRawDistanceMm
              : _repository.watererRawDistanceMm)
          .toStringAsFixed(0),
    );

    final Color accent = isSyrupTank
        ? Colors.amberAccent
        : Colors.lightBlueAccent;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final double? emptyMm = double.tryParse(emptyCtrl.text.trim());
            final double? fullMm = double.tryParse(fullCtrl.text.trim());
            final double? rawMm = double.tryParse(rawCtrl.text.trim());
            final bool validRange =
                emptyMm != null && fullMm != null && emptyMm > fullMm + 5.0;

            double? previewPct;
            if (validRange && rawMm != null) {
              previewPct =
                  (((emptyMm - rawMm) / (emptyMm - fullMm)) * 100.0).clamp(
                    0.0,
                    100.0,
                  );
            }

            return AlertDialog(
              backgroundColor: const Color(0xFF0F172A),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: accent, width: 1.5),
              ),
              title: Text(
                isSyrupTank
                    ? 'Sziruptartály kalibrálása'
                    : 'Víztartály / itató kalibrálása',
                style: TextStyle(
                  color: accent,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Add meg az ultrahangos szintérzékelő távolságait (mm). Az üres érték mindig nagyobb, mint a teli.',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: emptyCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      onChanged: (_) => setDialogState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Üres tartály távolság (0%, mm)',
                        labelStyle: TextStyle(color: Colors.white70),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: fullCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      onChanged: (_) => setDialogState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Teli tartály távolság (100%, mm)',
                        labelStyle: TextStyle(color: Colors.white70),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: capCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        labelText: 'Tartály űrtartalma (liter)',
                        labelStyle: TextStyle(color: Colors.white70),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: rawCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      onChanged: (_) => setDialogState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Aktuális mért távolság (mm, opcionális)',
                        labelStyle: TextStyle(color: Colors.white70),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.orangeAccent,
                              side: const BorderSide(color: Colors.orangeAccent),
                              padding: const EdgeInsets.symmetric(vertical: 8),
                            ),
                            onPressed: () {
                              if (rawCtrl.text.trim().isNotEmpty) {
                                emptyCtrl.text = rawCtrl.text.trim();
                                setDialogState(() {});
                              }
                            },
                            child: const Text(
                              'Mért = Üres (0%)',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.tealAccent,
                              side: const BorderSide(color: Colors.tealAccent),
                              padding: const EdgeInsets.symmetric(vertical: 8),
                            ),
                            onPressed: () {
                              if (rawCtrl.text.trim().isNotEmpty) {
                                fullCtrl.text = rawCtrl.text.trim();
                                setDialogState(() {});
                              }
                            },
                            child: const Text(
                              'Mért = Teli (100%)',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (!validRange)
                      const Text(
                        'Az üres távolságnak legalább 5 mm-rel nagyobbnak kell lennie a teli értéknél.',
                        style: TextStyle(
                          color: Colors.redAccent,
                          fontSize: 11.5,
                        ),
                      )
                    else if (previewPct != null)
                      Text(
                        'Számított töltöttség: ${previewPct.toStringAsFixed(0)}%',
                        style: TextStyle(
                          color: accent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Mégse'),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: !validRange
                      ? null
                      : () {
                          final double? capL = double.tryParse(
                            capCtrl.text.trim(),
                          );
                          if (isSyrupTank) {
                            _repository.updateSyrupTankCalibration(
                              emptyMm: emptyMm,
                              fullMm: fullMm,
                              capacityLiters: capL,
                              measuredRawMm: rawMm,
                            );
                          } else {
                            _repository.updateWatererCalibration(
                              emptyMm: emptyMm,
                              fullMm: fullMm,
                              capacityLiters: capL,
                              measuredRawMm: rawMm,
                            );
                          }
                          Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  isSyrupTank
                                      ? 'Sziruptartály kalibráció elmentve.'
                                      : 'Víztartály kalibráció elmentve.',
                                ),
                                backgroundColor: Colors.teal.shade700,
                              ),
                            );
                          }
                        },
                  child: const Text(
                    'Mentés',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            );
          },
        );
      },
    );

    Future<void>.delayed(const Duration(milliseconds: 300), () {
      emptyCtrl.dispose();
      fullCtrl.dispose();
      capCtrl.dispose();
      rawCtrl.dispose();
    });
  }

  /// Displays the syrup pump status, enable switch, and interlock reset sheet.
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
                  const SizedBox(height: 12),
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: pump.isEnabled
                            ? Colors.greenAccent.withAlpha(110)
                            : Colors.white24,
                      ),
                    ),
                    child: SwitchListTile(
                      title: const Text(
                        'Sziruptartály bekapcsolva',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      subtitle: Text(
                        pump.isEnabled
                            ? 'Aktív – az automatikus és kézi töltés engedélyezett.'
                            : 'Kikapcsolva – minden szirupadagolás leállítva.',
                        style: TextStyle(
                          color: pump.isEnabled
                              ? Colors.greenAccent
                              : Colors.white54,
                          fontSize: 11.5,
                        ),
                      ),
                      activeThumbColor: Colors.greenAccent,
                      value: pump.isEnabled,
                      onChanged: (val) => _repository.setSyrupPumpEnabled(val),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Kalibráció: üres ${_repository.syrupTankCalibEmptyMm.toStringAsFixed(0)} mm • teli ${_repository.syrupTankCalibFullMm.toStringAsFixed(0)} mm • ${_repository.syrupTankCapacityLiters.toStringAsFixed(0)} L',
                    style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Állapot: ${pump.lastOperationStatus}',
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.amberAccent,
                      side: const BorderSide(color: Colors.amberAccent),
                      minimumSize: const Size(double.infinity, 44),
                    ),
                    onPressed: () =>
                        _showTankCalibrationDialog(isSyrupTank: true),
                    icon: const Icon(Icons.straighten),
                    label: const Text('Sziruptartály kalibrálása'),
                  ),
                  if (pump.isPumpInterlocked || pump.status == 'blinking_red') ...[
                    const SizedBox(height: 10),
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

  /// Displays the apiary waterer level, temperature, and interlock reset sheet.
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
                  const SizedBox(height: 6),
                  Text(
                    'Kalibráció: üres ${_repository.watererCalibEmptyMm.toStringAsFixed(0)} mm • teli ${_repository.watererCalibFullMm.toStringAsFixed(0)} mm • ${_repository.watererCapacityLiters.toStringAsFixed(0)} L',
                    style: const TextStyle(color: Colors.white54, fontSize: 11.5),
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
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.lightBlueAccent,
                      side: const BorderSide(color: Colors.lightBlueAccent),
                      minimumSize: const Size(double.infinity, 44),
                    ),
                    onPressed: () =>
                        _showTankCalibrationDialog(isSyrupTank: false),
                    icon: const Icon(Icons.straighten),
                    label: const Text('Víztartály kalibrálása'),
                  ),
                  if (w.isInterlocked || w.waterTemp <= 1.0) ...[
                    const SizedBox(height: 10),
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

  /// Displays current environmental telemetry from the apiary weather station.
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

  /// Validates a scanned QR/barcode asset code and focuses the matching hive.
  void _handleScannedCode(String code) {
    final check = ScanInputValidator.validateAssetCode(code);
    if (!check.isValid) {
      if (ScanInputValidator.canShowRejectionFeedback()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Biztonsági szűrő: ${check.errorReason ?? 'Érvénytelen kód'}',
            ),
            backgroundColor: Colors.red.shade900,
          ),
        );
      }
      return;
    }
    final clean = check.sanitizedValue;
    HapticFeedback.mediumImpact();

    final found = _repository.findElementByCode(clean);
    if (found is HiveData) {
      _stopScanning();
      _focusOnHive(found);
      return;
    }
    if (found is Map && found['hive'] is HiveData) {
      _stopScanning();
      _focusOnHive(found['hive'] as HiveData);
      return;
    }

    _stopScanning();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Ismeretlen kód: $clean'),
        backgroundColor: Colors.orange.shade800,
      ),
    );
  }

  /// True when the device compass reports low accuracy requiring calibration.
  bool get _isCompassRedFlashing {
    return LocationCompassService.isAccuracyPoor(_compassAccuracy);
  }

  /// Status color for the GPS/compass indicator based on fix and accuracy.
  Color get _compassColor {
    if (_isCompassRedFlashing) return Colors.redAccent;
    if (!_hasGpsFix) return Colors.amber;
    return Colors.tealAccent;
  }

  /// Maps a hive's worst effective status to its marker card background color.
  Color _hiveCardColor(HiveData h) {
    final String eff = h.worstStatus;
    if (h.isQuarantined || eff == 'flashing_red' || eff == 'red') {
      return const Color(0xFFDC2626);
    }
    if (eff == 'orange') {
      return const Color(0xFFF59E0B);
    }
    if (eff == 'yellow') {
      return const Color(0xFFEAB308);
    }
    if (eff == 'purple') {
      return const Color(0xFF9333EA);
    }
    return const Color(0xFF22C55E);
  }

  /// Returns the icon representing the hive's colony role or active collection mode.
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
    if (raw.contains('egyesít') ||
        raw.contains('egyesit') ||
        raw.contains('szezon')) {
      return const Icon(Icons.merge_type_rounded, size: 26, color: Colors.white);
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

  /// Removes listeners, cancels NFC sessions, and disposes controllers/timers.
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _repository.removeListener(_onRepositoryChanged);
    BossPresenceService.instance.removeListener(_onBossPresenceChanged);
    NtfyService.instance.removeListener(_onNtfyAlertChanged);
    _nfcSub?.cancel();
    if (_isNfcScanning) {
      unawaited(NfcFrameService.instance.stopBatchSession());
    }
    _nfcAnimController.dispose();
    _redFlashController.dispose();
    _gentlePulseController.dispose();
    _locationCompass.dispose();
    _mapController.dispose();
    _cameraController?.dispose();
    super.dispose();
  }

  /// Builds the full-screen map, marker layers, toolbars, and scanner overlays.
  @override
  Widget build(BuildContext context) {
    final List<HiveData> hives = _repository.hives;
    final LatLng initialCenter = hives.isNotEmpty
        ? hives.first.location
        : _locationCompass.currentPosition;

    // Precompute marker urgency, pulse flags, and feeder status for all hives.
    final Map<String, ({String? taskUrgency, bool hasAnyPendingTask, bool shouldPulseRed, String feederStatus})>
        markerStates = {};
    bool anyHivePulses = false;
    bool anyBlinkingRedFeeder = false;
    bool anyFlashingRedHive = false;

    for (final h in hives) {
      final tasks = _repository.getOpenTasksOverviewForHive(h);
      String? worstUrgency;
      int worstRank = 0;
      bool hasAnyPendingTask = false;
      for (final t in tasks) {
        if (t.diffDays <= 0) {
          hasAnyPendingTask = true;
          if (t.type != 'feeder_refill') {
            final rank = HiveTasksCalendarExtension.urgencySeverityRank(
              t.urgencyCode,
            );
            if (rank > worstRank) {
              worstRank = rank;
              worstUrgency = t.urgencyCode;
            }
          }
        }
      }
      final bool isFlashingRedHive =
          h.worstStatus == 'flashing_red' || h.isQuarantined;
      final bool shouldPulseRed =
          isFlashingRedHive ||
          (!h.isLocked &&
              (hasAnyPendingTask ||
                  _repository.hasActivePollenTrapForHive(h) ||
                  _repository.hasActiveEscapement(h)));
      final bool showActiveFeeder = h.hasFeeder && h.feedingMode != 'off';
      final String feederStatus = showActiveFeeder
          ? _effectiveFeederMarkerStatus(h)
          : 'green';
      if (isFlashingRedHive) anyFlashingRedHive = true;
      if (shouldPulseRed) anyHivePulses = true;
      if (showActiveFeeder && feederStatus == 'blinking_red') {
        anyBlinkingRedFeeder = true;
      }
      markerStates[h.id] = (
        taskUrgency: worstUrgency,
        hasAnyPendingTask: hasAnyPendingTask,
        shouldPulseRed: shouldPulseRed,
        feederStatus: feederStatus,
      );
    }

    final bool anyDeviceFlashingRed =
        _repository.syrupPump.isTheftAlarm ||
        _repository.syrupPump.status == 'blinking_red' ||
        _repository.waterer.isTheftAlarm ||
        _repository.waterer.status == 'blinking_red' ||
        _repository.weatherStation.isTheftAlarm ||
        _repository.weatherStation.status == 'flashing_red';

    // Synchronize repeating alert/pulse animations only while map route is active.
    final bool isMapRouteVisible = ModalRoute.of(context)?.isCurrent ?? true;
    final bool flashNeeded =
        isMapRouteVisible &&
        (_isCompassRedFlashing ||
            anyBlinkingRedFeeder ||
            anyFlashingRedHive ||
            anyDeviceFlashingRed);
    final bool pulseNeeded =
        isMapRouteVisible && !_isDetailSheetOpen && anyHivePulses;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncController(_nfcAnimController, _isNfcScanning && isMapRouteVisible);
      if (!_isDetailSheetOpen) {
        _syncController(_redFlashController, flashNeeded);
      }
      _syncController(_gentlePulseController, pulseNeeded);
    });

    return Scaffold(
      backgroundColor: const Color(0xFF1E293B),
      body: SafeArea(
        child: Stack(
          children: [
            // Interactive map canvas with OpenStreetMap/ArcGIS tiles and asset markers.
            TickerMode(
              enabled: isMapRouteVisible && !_isDetailSheetOpen,
              child: FlutterMap(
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
                  if (hasGesture &&
                      !_followCompassHeading &&
                      (pos.rotation - _mapRotationDeg).abs() > 0.5) {
                    _mapRotationDeg = pos.rotation;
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
                        rotate: true,
                        child: GestureDetector(
                          onTap: () => _onHiveMarkerTapped(h),
                          child: _buildHiveMapMarker(
                            h,
                            taskUrgency: markerStates[h.id]?.taskUrgency,
                            shouldPulseRed:
                                markerStates[h.id]?.shouldPulseRed ?? false,
                            feederStatus:
                                markerStates[h.id]?.feederStatus ?? 'green',
                          ),
                        ),
                      ),
                    Marker(
                      point: _repository.syrupPump.location,
                      width: 64,
                      height: 64,
                      rotate: true,
                      child: GestureDetector(
                        onTap: _showSyrupPumpSheet,
                        child: Center(
                          child: (_repository.syrupPump.isTheftAlarm ||
                                  _repository.syrupPump.status ==
                                      'blinking_red')
                              ? FadeTransition(
                                  opacity: _redFlashOpacityAnim,
                                  child: Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC450A0A),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.redAccent,
                                        width: 2.4,
                                      ),
                                    ),
                                    child: CandyIcon(
                                      size: 38,
                                      status: _repository.syrupPump.status,
                                    ),
                                  ),
                                )
                              : CandyIcon(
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
                      rotate: true,
                      child: GestureDetector(
                        onTap: _showWatererSheet,
                        child: Center(
                          child: (_repository.waterer.isTheftAlarm ||
                                  _repository.waterer.status == 'blinking_red')
                              ? FadeTransition(
                                  opacity: _redFlashOpacityAnim,
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC450A0A),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.redAccent,
                                        width: 2.4,
                                      ),
                                    ),
                                    child: WatererIcon(
                                      size: 36,
                                      status: _repository.waterer.status,
                                    ),
                                  ),
                                )
                              : WatererIcon(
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
                      rotate: true,
                      child: GestureDetector(
                        onTap: _showWeatherStationSheet,
                        child: (_repository.weatherStation.isTheftAlarm ||
                                _repository.weatherStation.status ==
                                    'flashing_red')
                            ? AnimatedBuilder(
                                animation: _redFlashOpacityAnim,
                                builder: (context, _) {
                                  final double t = _redFlashOpacityAnim.value;
                                  return Container(
                                    decoration: BoxDecoration(
                                      color: Color.lerp(
                                        const Color(0xCC450A0A),
                                        const Color(0xFFEF4444),
                                        t,
                                      ),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Color.lerp(
                                              Colors.red.shade900,
                                              const Color(0xFFFCA5A5),
                                              t,
                                            ) ??
                                            Colors.redAccent,
                                        width: 2.6,
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.wb_sunny,
                                      color: Colors.white,
                                      size: 28,
                                    ),
                                  );
                                },
                              )
                            : Container(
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
            ),

            // Top-left yellow '+' wizard button and quick navigation/map actions.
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
                    icon: Icons.navigation,
                    iconColor: _followCompassHeading
                        ? const Color(0xFFFACC15)
                        : Colors.white70,
                    isActive: _followCompassHeading,
                    tooltip: _followCompassHeading
                        ? 'Telefon irányába néz (koppints az északi irányhoz)'
                        : 'Északi irány (koppints a telefon irányához)',
                    onTap: _toggleMapOrientation,
                  ),
                ],
              ),
            ),

            // Right-hand floating zoom, satellite layer toggle, and settings buttons.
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
                    icon: _isSatelliteView ? Icons.map : Icons.layers,
                    tooltip: _isSatelliteView
                        ? 'Utcai térkép nézet'
                        : 'Műhold nézet',
                    onTap: () =>
                        setState(() => _isSatelliteView = !_isSatelliteView),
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

            // Compass calibration warning banner in standard mode when accuracy is poor.
            if (!_isAdvancedMode &&
                _isCompassRedFlashing &&
                !_compassCalibrationBannerDismissed)
              Positioned(
                top: 76,
                left: 12,
                right: 74,
                child: Material(
                  color: const Color(0xE6450A0A),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: const BorderSide(color: Colors.redAccent, width: 1.8),
                  ),
                  elevation: 6,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        FadeTransition(
                          opacity: _redFlashOpacityAnim,
                          child: const Icon(
                            Icons.screen_rotation_alt,
                            color: Colors.amberAccent,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Pontatlan az iránytű',
                                style: TextStyle(
                                  color: Colors.amberAccent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Mozgasd a telefont fekvő 8-as alakban a kalibráláshoz!',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          icon: const Icon(
                            Icons.close,
                            color: Colors.white70,
                            size: 18,
                          ),
                          tooltip: 'Elrejtés',
                          onPressed: () => setState(
                            () => _compassCalibrationBannerDismissed = true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Detailed GPS/compass telemetry bar shown only in advanced mode.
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

            // Bottom QR camera and NFC quick-scan action controls.
            ScannerControls(
              isNfcScanning: _isNfcScanning,
              nfcColorAnim: _nfcColorAnim,
              onCameraPressed: _startScanning,
              onNfcPressed: _startNfcScanning,
              onNfcStop: _stopNfcScanning,
            ),

            // Full-screen camera barcode scanner overlay when scanning is active.
            if (_isScanning && _cameraController != null)
              Positioned.fill(
                child: ScannerOverlay(
                  cameraController: _cameraController!,
                  onDetect: _handleScannedCode,
                  onClose: _stopScanning,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Computes the effective feeder badge status from explicit state and fill level.
  String _effectiveFeederMarkerStatus(HiveData h) {
    final st = h.feederStatus.trim().toLowerCase();
    if (st == 'blinking_red' || st == 'red') return st;
    if (h.feederLevelPercent <= 5.0) return 'red';
    if (st == 'orange' || h.feederLevelPercent < 20.0) return 'orange';
    if (st == 'yellow' || h.feederLevelPercent < 50.0) return 'yellow';
    return 'green';
  }

  /// Builds a hive map marker with status fill, badges, and entrance arrow.
  Widget _buildHiveMapMarker(
    HiveData h, {
    required String? taskUrgency,
    required bool shouldPulseRed,
    required String feederStatus,
  }) {
    final Color fill = _hiveCardColor(h);
    final double headingRad =
        (((h.entranceHeading ?? 180.0) + _mapRotationDeg) - 90.0) *
        math.pi /
        180.0;
    final String effStatus = h.worstStatus;
    final bool isCriticalHive =
        h.isQuarantined || effStatus == 'red' || effStatus == 'flashing_red';
    final bool isCriticalTask =
        taskUrgency == 'red' || taskUrgency == 'flashing_red';
    final bool showAlertBadge = isCriticalHive || taskUrgency != null;
    final bool showActiveFeeder = h.hasFeeder && h.feedingMode != 'off';
    final bool isFeederCritical =
        feederStatus == 'red' || feederStatus == 'blinking_red';

    Widget buildFeederBadge() {
      final Color borderColor = isFeederCritical
          ? Colors.redAccent
          : getSyrupStatusColor(feederStatus);
      final Widget badge = Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: isFeederCritical
              ? const Color(0xFF450A0A)
              : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: borderColor, width: 1.8),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 4,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Center(
          child: CandyIcon(size: 15, status: feederStatus),
        ),
      );

      if (feederStatus == 'blinking_red') {
        return FadeTransition(opacity: _redFlashOpacityAnim, child: badge);
      }
      return badge;
    }

    return SizedBox(
      width: 82,
      height: 86,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          () {

            Widget buildCardWithColor(Color cardColor, Color borderColor) {
              return Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: borderColor,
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
              );
            }

            if (effStatus == 'flashing_red' || h.isQuarantined) {
              const Color alarmFill = Color(0xFFEF4444);
              const Color alarmBorder = Color(0xFFFCA5A5);
              return AnimatedBuilder(
                animation: _redFlashOpacityAnim,
                builder: (context, _) {
                  final double t = _redFlashOpacityAnim.value;
                  final Color blendedFill =
                      Color.lerp(const Color(0xFF450A0A), alarmFill, t) ??
                      alarmFill;
                  final Color blendedBorder =
                      Color.lerp(const Color(0xFF7F1D1D), alarmBorder, t) ??
                      alarmBorder;
                  return buildCardWithColor(blendedFill, blendedBorder);
                },
              );
            }

            if (!shouldPulseRed) {
              return buildCardWithColor(
                fill,
                h.isLocked ? Colors.amberAccent : Colors.white,
              );
            }

            const Color pulseRedFill = Color(0xFFEF4444);
            const Color pulseRedBorder = Color(0xFFFCA5A5);

            return AnimatedBuilder(
              animation: _gentlePulseAnim,
              builder: (context, _) {
                final double t = _gentlePulseAnim.value;
                final Color blendedFill =
                    Color.lerp(fill, pulseRedFill, t) ?? fill;
                final Color blendedBorder = Color.lerp(
                      h.isLocked ? Colors.amberAccent : Colors.white,
                      pulseRedBorder,
                      t,
                    ) ??
                    pulseRedBorder;
                return buildCardWithColor(blendedFill, blendedBorder);
              },
            );
          }(),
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
          if (showAlertBadge)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (isCriticalHive || isCriticalTask)
                      ? const Color(0xFFB91C1C)
                      : const Color(0xFFEA580C),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white, width: 1.4),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black54,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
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
          if (_repository.hasActiveEscapement(h))
            Positioned(
              top: 6,
              left: 6,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: const Color(0xFF450A0A),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.redAccent,
                    width: 1.6,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black54,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.filter_alt,
                  size: 14,
                  color: Colors.redAccent,
                ),
              ),
            ),
          if (showActiveFeeder)
            Positioned(
              bottom: 14,
              left: 6,
              child: buildFeederBadge(),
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
          if (h.isSelectedForMigration)
            Positioned(
              top: 1,
              child: Container(
                width: 24,
                height: 22,
                decoration: BoxDecoration(
                  color: const Color(0xFF0284C7),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white, width: 1.8),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black54,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.local_shipping_rounded,
                  size: 14,
                  color: Colors.white,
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

  /// Builds a dark circular-rounded icon button for the top navigation bar.
  Widget _buildTopDarkIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color iconColor = Colors.white70,
    bool isActive = false,
  }) {
    return Material(
      color: const Color(0xFF1E293B).withAlpha(230),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: isActive
            ? const BorderSide(color: Color(0xFFFACC15), width: 1.8)
            : BorderSide.none,
      ),
      elevation: 4,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 50,
            height: 50,
            child: Icon(icon, color: iconColor, size: 24),
          ),
        ),
      ),
    );
  }

  /// Builds a floating dark action button for the right-side map controls.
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
