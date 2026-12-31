// Part of hive_config_dialog.dart containing auxiliary modal dialogs:
// - _HiveGpsRepositionDialog: 12-second accuracy-weighted GPS & compass averaging
//   to update hive coordinates and entrance heading.
// - _ContinuousElementNfcDialog: continuous NFC batch reader for tagging multiple
//   hive boxes or accessories before adding them to the tower.

part of 'hive_config_dialog.dart';

/// Single GPS sample with horizontal accuracy used for inverse-variance weighting.
class _GpsFixSample {
  final double lat;
  final double lng;
  final double accuracyMeters;

  const _GpsFixSample({
    required this.lat,
    required this.lng,
    required this.accuracyMeters,
  });
}

/// Dialog that collects ~12 seconds of GPS fixes and compass headings while the
/// phone rests on top of [hive], then computes an accuracy-weighted position and
/// circular-mean entrance heading.
class _HiveGpsRepositionDialog extends StatefulWidget {
  final HiveData hive;
  final HiveRepository repository;

  const _HiveGpsRepositionDialog({
    required this.hive,
    required this.repository,
  });

  @override
  State<_HiveGpsRepositionDialog> createState() =>
      _HiveGpsRepositionDialogState();
}

class _HiveGpsRepositionDialogState extends State<_HiveGpsRepositionDialog> {
  // Target GPS averaging window in seconds.
  static const int _targetDurationSec = 12;

  bool _isMeasuring = false;
  bool _measurementCompleted = false;
  bool _updateEntranceHeading = true;
  int _elapsedSec = 0;
  String? _errorText;

  final List<_GpsFixSample> _samples = [];
  final List<double> _headingSamplesDeg = [];
  double? _liveHeadingDeg;

  StreamSubscription<Position>? _posSub;
  StreamSubscription<CompassEvent>? _compassSub;
  Timer? _countdownTimer;
  bool _pollInFlight = false;

  // Throttle compass UI repaints to ~5 Hz and >= 1.5° delta to keep builds light.
  DateTime _lastCompassUiAt = DateTime.fromMillisecondsSinceEpoch(0);
  double? _lastPaintedHeadingDeg;

  @override
  void initState() {
    super.initState();
    _compassSub = FlutterCompass.events?.listen((event) {
      final h = event.heading;
      if (h == null || !h.isFinite) return;
      _liveHeadingDeg = h;
      if (_isMeasuring) {
        _headingSamplesDeg.add(h);
      }
      final now = DateTime.now();
      final double prev = _lastPaintedHeadingDeg ?? -999.0;
      double diff = (h - prev).abs() % 360.0;
      if (diff > 180.0) diff = 360.0 - diff;
      if (now.difference(_lastCompassUiAt).inMilliseconds >= 200 &&
          diff >= 1.5) {
        _lastCompassUiAt = now;
        _lastPaintedHeadingDeg = h;
        if (mounted) setState(() {});
      }
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _stopMeasurementStreams();
    _compassSub?.cancel();
    super.dispose();
  }

  /// Cancels active GPS position stream and countdown timer.
  void _stopMeasurementStreams() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _posSub?.cancel();
    _posSub = null;
  }

  /// Records a valid GPS fix and pairs it with the latest compass heading if available.
  void _recordPosition(Position pos) {
    if (!pos.latitude.isFinite || !pos.longitude.isFinite) return;
    final double acc = (pos.accuracy.isFinite && pos.accuracy > 0)
        ? pos.accuracy
        : 15.0;
    _samples.add(
      _GpsFixSample(
        lat: pos.latitude,
        lng: pos.longitude,
        accuracyMeters: acc,
      ),
    );
    if (_liveHeadingDeg != null) {
      _headingSamplesDeg.add(_liveHeadingDeg!);
    }
    if (mounted) setState(() {});
  }

  /// Checks location services/permissions, starts continuous high-accuracy GPS
  /// streaming plus periodic active polling, and runs the 12-second countdown.
  Future<void> _startGpsAveraging() async {
    HapticFeedback.heavyImpact();
    _stopMeasurementStreams();
    setState(() {
      _errorText = null;
      _samples.clear();
      _headingSamplesDeg.clear();
      _elapsedSec = 0;
      _measurementCompleted = false;
      _isMeasuring = true;
    });

    final bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      if (!mounted) return;
      setState(() {
        _isMeasuring = false;
        _errorText =
            'A GPS / Helymeghatározás ki van kapcsolva a telefonon! Kapcsold be, majd próbáld újra.';
      });
      return;
    }

    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      if (!mounted) return;
      setState(() {
        _isMeasuring = false;
        _errorText = 'Nincs engedélyezve a pontos GPS helymeghatározás!';
      });
      return;
    }

    _posSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 0,
      ),
    ).listen(_recordPosition, onError: (_) {});

    // Trigger an immediate fix and then poll every 2s alongside the 1s countdown.
    unawaited(_pollSingleHighAccuracyFix());

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _elapsedSec++;
      });
      if (_elapsedSec % 2 == 0) {
        unawaited(_pollSingleHighAccuracyFix());
      }
      // Stop at target duration once at least one fix arrived, or allow +6s grace period.
      if (_elapsedSec >= _targetDurationSec && _samples.isNotEmpty) {
        _finishAveraging();
      } else if (_elapsedSec >= _targetDurationSec + 6) {
        _finishAveraging();
      }
    });
  }

  /// Requests a single high-accuracy position fix while avoiding overlapping calls.
  Future<void> _pollSingleHighAccuracyFix() async {
    if (!_isMeasuring || _pollInFlight) return;
    _pollInFlight = true;
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          timeLimit: Duration(seconds: 4),
        ),
      );
      if (_isMeasuring) {
        _recordPosition(pos);
      }
    } catch (_) {
    } finally {
      _pollInFlight = false;
    }
  }

  /// Stops sampling and transitions UI to either results or an empty-fix error.
  void _finishAveraging() {
    _stopMeasurementStreams();
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    setState(() {
      _isMeasuring = false;
      if (_samples.isEmpty) {
        _errorText =
            'Nem érkezett érvényes GPS jel. Szabad ég alatt próbáld újra!';
      } else {
        _measurementCompleted = true;
      }
    });
  }

  /// Computes the accuracy-weighted (`1 / accuracy^2`) average position.
  /// Once at least one satellite fix <= 15 m is received, initial coarse
  /// (> 25 m cell/Wi-Fi) jumps are filtered out.
  LatLng? get _averagedLocation {
    if (_samples.isEmpty) return null;
    final bool hasFineFix = _samples.any((s) => s.accuracyMeters <= 15.0);
    final List<_GpsFixSample> usable = hasFineFix
        ? _samples.where((s) => s.accuracyMeters <= 25.0).toList()
        : _samples;
    final List<_GpsFixSample> pool = usable.isNotEmpty ? usable : _samples;

    double sumW = 0.0;
    double sumLat = 0.0;
    double sumLng = 0.0;
    for (final s in pool) {
      final double clampedAcc = math.max(s.accuracyMeters, 1.5);
      final double w = 1.0 / (clampedAcc * clampedAcc);
      sumW += w;
      sumLat += s.lat * w;
      sumLng += s.lng * w;
    }
    if (sumW <= 0) return LatLng(pool.last.lat, pool.last.lng);
    return LatLng(sumLat / sumW, sumLng / sumW);
  }

  /// Returns the lowest (most accurate) horizontal error reported across samples.
  double? get _bestAccuracyMeters {
    if (_samples.isEmpty) return null;
    double best = _samples.first.accuracyMeters;
    for (final s in _samples) {
      if (s.accuracyMeters < best) best = s.accuracyMeters;
    }
    return best;
  }

  /// Computes the circular mean of collected compass headings in `[0, 360)` degrees.
  double? get _averagedHeadingDeg {
    if (_headingSamplesDeg.isEmpty) return _liveHeadingDeg;
    double sumSin = 0.0;
    double sumCos = 0.0;
    for (final deg in _headingSamplesDeg) {
      final rad = deg * math.pi / 180.0;
      sumSin += math.sin(rad);
      sumCos += math.cos(rad);
    }
    final double meanRad = math.atan2(sumSin, sumCos);
    double deg = meanRad * 180.0 / math.pi;
    if (deg < 0) deg += 360.0;
    return deg;
  }

  @override
  Widget build(BuildContext context) {
    final LatLng? avgLoc = _averagedLocation;
    final double? bestAcc = _bestAccuracyMeters;
    final double? avgHead = _averagedHeadingDeg;
    final double progress =
        (_elapsedSec / _targetDurationSec).clamp(0.0, 1.0);

    return AlertDialog(
      backgroundColor: const Color(0xFF0F172A),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: const BorderSide(color: Colors.tealAccent, width: 1.8),
      ),
      title: Row(
        children: [
          const Icon(
            Icons.satellite_alt_rounded,
            color: Colors.tealAccent,
            size: 26,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Újrapozicionálás – ${widget.hive.name}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.amberAccent.withAlpha(110)),
              ),
              child: const Text(
                '1. Fektesd a telefont a kaptár tetejére (a telefon felső éle nézzen a kijáró irányába).\n'
                '2. Nyomd meg a Mérés indítása gombot, és hagyd rajta ~12 másodpercig, amíg az app kiátlagolja a GPS-koordinátákat!',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              value: _updateEntranceHeading,
              activeColor: Colors.tealAccent,
              checkColor: Colors.black,
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                'Kijáró tájolásának frissítése (${_HiveConfigDialogState._formatCompassHeading(avgHead ?? widget.hive.entranceHeading)})',
                style: const TextStyle(color: Colors.white, fontSize: 12.5),
              ),
              onChanged: _isMeasuring
                  ? null
                  : (v) => setState(() => _updateEntranceHeading = v ?? true),
            ),
            if (_isMeasuring || _measurementCompleted) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: _measurementCompleted ? 1.0 : progress,
                  minHeight: 10,
                  backgroundColor: Colors.white12,
                  color: _measurementCompleted
                      ? Colors.greenAccent
                      : Colors.tealAccent,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _measurementCompleted
                      ? Colors.green.withAlpha(30)
                      : const Color(0xFF162032),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _measurementCompleted
                        ? Colors.greenAccent
                        : Colors.tealAccent.withAlpha(140),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isMeasuring
                          ? '📡 GPS mintavétel folyamatban... ($_elapsedSec / $_targetDurationSec mp)'
                          : '✅ GPS átlagolás kész!',
                      style: TextStyle(
                        color: _measurementCompleted
                            ? Colors.greenAccent
                            : Colors.tealAccent,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Minták száma: ${_samples.length} db'
                      '${bestAcc != null ? " • Legjobb pontosság: ±${bestAcc.toStringAsFixed(1)} m" : ""}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    if (avgLoc != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Átlagolt GPS: ${avgLoc.latitude.toStringAsFixed(6)}, ${avgLoc.longitude.toStringAsFixed(6)}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withAlpha(35),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.redAccent),
                ),
                child: Text(
                  _errorText!,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            if (!_isMeasuring)
              SizedBox(
                height: 52,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _measurementCompleted
                        ? const Color(0xFF1E293B)
                        : Colors.amber,
                    foregroundColor: _measurementCompleted
                        ? Colors.amberAccent
                        : Colors.black,
                    side: _measurementCompleted
                        ? const BorderSide(color: Colors.amberAccent)
                        : null,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _startGpsAveraging,
                  icon: Icon(
                    _measurementCompleted ? Icons.refresh : Icons.play_arrow,
                    size: 24,
                  ),
                  label: Text(
                    _measurementCompleted
                        ? 'ÚJRAMÉRÉS (12 MP)'
                        : 'GPS MÉRÉS INDÍTÁSA (12 MP)',
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 14,
                    ),
                  ),
                ),
              )
            else if (_samples.length >= 2)
              SizedBox(
                height: 48,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.tealAccent,
                    side: const BorderSide(color: Colors.tealAccent),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _finishAveraging,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(
                    'Megállítás most (${_samples.length} minta alapján)',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _stopMeasurementStreams();
            Navigator.pop(context, false);
          },
          child: const Text(
            'MÉGSE',
            style: TextStyle(
              color: Colors.white60,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        if (avgLoc != null && !_isMeasuring)
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade600,
              foregroundColor: Colors.white,
              minimumSize: const Size(130, 46),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () {
              widget.repository.repositionHiveWithGps(
                widget.hive,
                newLocation: avgLoc,
                newEntranceHeading: _updateEntranceHeading ? avgHead : null,
                sampleCount: _samples.length,
                accuracyMeters: bestAcc,
              );
              Navigator.pop(context, true);
            },
            icon: const Icon(Icons.check_circle, size: 20),
            label: const Text(
              'POZÍCIÓ MENTÉSE',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
      ],
    );
  }
}

/// Non-dismissible dialog running a continuous NFC batch session to scan one
/// or more tags for a selected hive element type, returning scanned UIDs on OK.
class _ContinuousElementNfcDialog extends StatefulWidget {
  final String elementLabel;
  const _ContinuousElementNfcDialog({required this.elementLabel});

  /// Opens the continuous NFC scanner dialog and resolves to the list of scanned UIDs, or `null` if cancelled.
  static Future<List<String>?> show(
    BuildContext context, {
    required String elementLabel,
  }) {
    return showDialog<List<String>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ContinuousElementNfcDialog(elementLabel: elementLabel),
    );
  }

  @override
  State<_ContinuousElementNfcDialog> createState() =>
      _ContinuousElementNfcDialogState();
}

class _ContinuousElementNfcDialogState
    extends State<_ContinuousElementNfcDialog> {
  final NfcFrameService _nfcService = NfcFrameService.instance;
  StreamSubscription<NfcTagReadEvent>? _tagSub;
  final List<String> _uids = <String>[];
  bool _nfcAvailable = false;
  bool _isReaderActive = false;
  String _status = 'Folyamatos NFC olvasás indítása...';

  @override
  void initState() {
    super.initState();
    // Prepend unique tag UIDs as they arrive from the native NFC reader stream.
    _tagSub = _nfcService.tagStream.listen((event) {
      if (!mounted) return;
      setState(() {
        if (!_uids.contains(event.uid)) {
          _uids.insert(0, event.uid);
          _status = 'Beolvasva: ${event.uid} (${_uids.length} db)';
        } else {
          _status = 'Már beolvasva: ${event.uid}';
        }
      });
    });
    _startReader();
  }

  /// Starts the continuous NFC batch reading session on the device.
  Future<void> _startReader() async {
    final bool ok = await _nfcService.startBatchSession();
    if (!mounted) return;
    setState(() {
      _isReaderActive = true;
      _nfcAvailable = ok;
      _status = ok
          ? 'Folyamatos NFC olvasás aktív (OK / Mégse gombig)...'
          : 'Natív NFC nem elérhető ezen az eszközön.';
    });
  }

  /// Cancels tag subscriptions, stops the NFC batch session, and closes the dialog with [result].
  Future<void> _close(List<String>? result) async {
    await _tagSub?.cancel();
    _tagSub = null;
    await _nfcService.stopBatchSession();
    _isReaderActive = false;
    if (mounted) {
      Navigator.pop(context, result);
    }
  }

  @override
  void dispose() {
    _tagSub?.cancel();
    if (_isReaderActive) {
      unawaited(_nfcService.stopBatchSession());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: const Color(0xFF141428),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Colors.amberAccent, width: 1.8),
        ),
        title: Row(
          children: [
            const Icon(Icons.nfc, color: Colors.amberAccent, size: 24),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'NFC olvasás: ${widget.elementLabel}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.amberAccent,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Text(
              '${_uids.length} db',
              style: const TextStyle(
                color: Colors.tealAccent,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _status,
                style: const TextStyle(color: Colors.tealAccent, fontSize: 12),
              ),
              if (!_nfcAvailable) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      final uid = _nfcService.generateSimulatedSlixUid();
                      setState(() {
                        if (!_uids.contains(uid)) {
                          _uids.insert(0, uid);
                          _status = 'Teszt tag hozzáadva: $uid (${_uids.length} db)';
                        }
                      });
                    },
                    icon: const Icon(Icons.bug_report, size: 14),
                    label: const Text(
                      '+1 NFC teszt',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ),
              ],
              if (_uids.isNotEmpty) ...[
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 190),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _uids.length,
                    itemBuilder: (_, i) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        _uids[i],
                        style: const TextStyle(
                          color: Colors.white,
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                      trailing: IconButton(
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white54,
                          size: 16,
                        ),
                        onPressed: () => setState(() => _uids.removeAt(i)),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _close(null),
            child: const Text(
              'Mégse',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent,
              foregroundColor: Colors.black,
            ),
            onPressed: () => _close(List<String>.from(_uids)),
            icon: const Icon(Icons.check, size: 18),
            label: Text(
              'OK (${_uids.length} db)',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
