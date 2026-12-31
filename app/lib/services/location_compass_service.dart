// Location and compass telemetry service for apiary mapping and hive orientation.
// Combines Geolocator GPS fixes (with in-flight request deduplication) and
// throttled FlutterCompass heading/accuracy streams shared across multiple UI listeners.

import 'dart:async';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_compass/flutter_compass.dart';

/// Callback signature invoked when compass [heading] (degrees) or [accuracy] changes.
typedef CompassCallback = void Function(double? heading, double? accuracy);

/// Manages device GPS coordinates and magnetometer compass readings for map and hive setup views.
class LocationCompassService {
  // Default fallback coordinates (used prior to the first valid GPS fix).
  LatLng _currentPosition = const LatLng(
    37.422500,
    -122.084500,
  );
  String _statusMessage = 'GPS pozíció keresése...';
  double? _heading = 0.0;
  double? _accuracy;
  DateTime _lastCompassUpdate = DateTime.now();
  StreamSubscription<CompassEvent>? _compassSubscription;
  CompassCallback? _primaryCompassListener;
  final List<CompassCallback> _extraCompassListeners = [];
  Future<LatLng?>? _pendingPositionFuture;

  /// Most recently resolved or fallback geographic position.
  LatLng get currentPosition => _currentPosition;

  /// Human-readable GPS status or formatted coordinate string for UI display.
  String get statusMessage => _statusMessage;

  /// Latest smoothed compass heading in degrees, or `null` if unavailable.
  double? get heading => _heading;

  /// Latest sensor-reported compass accuracy metric (platform-dependent units/level).
  double? get accuracy => _accuracy;

  /// Indicates on both Android and iOS when compass calibration is poor or invalid.
  static bool isAccuracyPoor(double? accuracy) {
    if (accuracy == null || accuracy.isNaN) return false;
    // Negative accuracy (invalid/uncalibrated on iOS) or >= 35° error margin requires recalibration.
    return accuracy < 0.0 || accuracy >= 35.0;
  }

  /// Convenience getter reporting whether the current compass [_accuracy] requires calibration.
  bool get isCompassAccuracyPoor => isAccuracyPoor(_accuracy);

  /// Fetches the current GPS position while coalescing concurrent in-flight requests.
  ///
  /// Returns the existing pending [Future] if a lookup is already running; otherwise
  /// starts [_performUpdatePosition] and clears the reference upon completion.
  Future<LatLng?> updatePosition() {
    if (_pendingPositionFuture != null) {
      return _pendingPositionFuture!;
    }
    final fut = _performUpdatePosition();
    _pendingPositionFuture = fut;
    fut.whenComplete(() {
      // Only clear if no newer future has replaced this instance.
      if (identical(_pendingPositionFuture, fut)) {
        _pendingPositionFuture = null;
      }
    });
    return fut;
  }

  // Checks location service/permissions and queries last-known followed by live high-accuracy GPS.
  Future<LatLng?> _performUpdatePosition() async {
    // Guard: ensure OS-level location services are enabled before checking permissions.
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      _statusMessage = 'A helymeghatározás ki van kapcsolva.';
      return null;
    }

    // Request runtime location permission if not yet granted.
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        _statusMessage = 'Helymeghatározási engedély megtagadva.';
        return null;
      }
    }
    if (permission == LocationPermission.deniedForever) {
      _statusMessage = 'Helymeghatározási engedély véglegesen letiltva.';
      return null;
    }

    try {
      // Seed with cached last-known position immediately so UI can show an approximate fix.
      final Position? lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        _currentPosition = LatLng(lastKnown.latitude, lastKnown.longitude);
        _statusMessage =
            '${lastKnown.latitude.toStringAsFixed(5)}, ${lastKnown.longitude.toStringAsFixed(5)}';
      }
      // Request a fresh high-accuracy fix with a bounded timeout to avoid hanging indefinitely.
      final Position pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 6),
        ),
      );
      _currentPosition = LatLng(pos.latitude, pos.longitude);
      _statusMessage =
          '${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}';
      return _currentPosition;
    } catch (e) {
      // Preserve last-known coordinates/status if we already had a partial fix; otherwise surface error.
      if (_statusMessage == 'GPS pozíció keresése...') {
        _statusMessage = 'GPS hiba: $e';
      }
      return _currentPosition;
    }
  }

  /// Registers the primary compass listener (e.g., map screen) without clearing secondary listeners.
  void initCompass(CompassCallback onUpdate) {
    _primaryCompassListener = onUpdate;
    _ensureCompassStreamStarted();
  }

  /// Adds an auxiliary compass listener (e.g., New Hive Wizard step 3) without overwriting the primary one.
  void addCompassListener(CompassCallback listener) {
    if (!_extraCompassListeners.contains(listener)) {
      _extraCompassListeners.add(listener);
    }
    _ensureCompassStreamStarted();
  }

  /// Unregisters a previously added auxiliary compass [listener].
  void removeCompassListener(CompassCallback listener) {
    _extraCompassListeners.remove(listener);
  }

  // Lazily subscribes to the hardware compass stream with rate-limiting and angular-delta filtering.
  void _ensureCompassStreamStarted() {
    if (_compassSubscription != null) return;
    _compassSubscription = FlutterCompass.events?.listen(
      (CompassEvent event) {
        final double? rawHeading = event.heading;
        if (rawHeading == null || rawHeading.isNaN) return;

        // Throttle notifications to at most once every 300 ms to avoid excessive UI rebuilds.
        final now = DateTime.now();
        if (now.difference(_lastCompassUpdate).inMilliseconds < 300) {
          return;
        }
        // Compute shortest wrap-around angular distance across the 0°/360° boundary.
        double diff = _heading == null ? 360.0 : (rawHeading - _heading!).abs();
        if (diff > 180.0) diff = 360.0 - diff;

        // Dispatch only on meaningful heading change (>= 2°) or sensor accuracy change.
        final bool accuracyChanged = event.accuracy != _accuracy;
        if (diff >= 2.0 || accuracyChanged) {
          _lastCompassUpdate = now;
          _heading = rawHeading;
          _accuracy = event.accuracy;
          _primaryCompassListener?.call(_heading, _accuracy);
          if (_extraCompassListeners.isNotEmpty) {
            // Iterate over a snapshot copy so listeners can safely unregister during callbacks.
            for (final l in List<CompassCallback>.from(_extraCompassListeners)) {
              l(_heading, _accuracy);
            }
          }
        }
      },
      onError: (_) {},
      cancelOnError: false,
    );
  }

  /// Pauses the underlying compass stream subscription (e.g., when the app enters background).
  void pauseCompass() {
    if (_compassSubscription != null && !_compassSubscription!.isPaused) {
      _compassSubscription!.pause();
    }
  }

  /// Resumes a previously paused compass stream subscription.
  void resumeCompass() {
    if (_compassSubscription != null && _compassSubscription!.isPaused) {
      _compassSubscription!.resume();
    }
  }

  /// Cancels the compass stream and clears all registered primary and auxiliary listeners.
  void dispose() {
    _compassSubscription?.cancel();
    _compassSubscription = null;
    _primaryCompassListener = null;
    _extraCompassListeners.clear();
  }

  /// Converts a numeric [heading] in degrees into a localized 8-point cardinal label (e.g., `ÉK (45°)`).
  String getHeadingText(double? heading) {
    if (heading == null || heading.isNaN) return '---°';
    // Normalize negative or >= 360° headings into [0, 359].
    int h = ((heading.round() % 360) + 360) % 360;
    if (h >= 338 || h < 23) return 'É ($h°)';
    if (h >= 23 && h < 68) return 'ÉK ($h°)';
    if (h >= 68 && h < 113) return 'K ($h°)';
    if (h >= 113 && h < 158) return 'DK ($h°)';
    if (h >= 158 && h < 203) return 'D ($h°)';
    if (h >= 203 && h < 248) return 'DNY ($h°)';
    if (h >= 248 && h < 293) return 'NY ($h°)';
    return 'ÉNY ($h°)';
  }
}
