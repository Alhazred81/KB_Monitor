// Emergency alarm sound and vibration service that overrides device mute settings.
// On Android, it delegates to the native `AudioManager.STREAM_ALARM` channel so
// alarms play at full volume even in silent/vibrate mode until acknowledged.
// In desktop (Windows) environments or during Hot Reload, it automatically falls
// back to a periodic system alert sound and haptic vibration loop.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Singleton service that manages continuous emergency sirens and single alert
/// beeps across native Android alarm audio channels and cross-platform fallbacks.
class AlarmSoundService {
  AlarmSoundService._();

  /// Shared singleton instance of [AlarmSoundService].
  static final AlarmSoundService instance = AlarmSoundService._();

  /// Platform method channel bridging Dart to the native Android alarm audio handler.
  static const MethodChannel _channel = MethodChannel('hive_monitor/alarm');

  Timer? _fallbackBeepTimer;
  bool _isSirenActive = false;

  /// Whether a continuous emergency siren is currently active.
  bool get isSirenActive => _isSirenActive;

  /// Starts a continuous emergency siren until [stopSiren] is called.
  ///
  /// On Android, invokes the native `startAlarm` method (`STREAM_ALARM` at max
  /// volume). If native playback is unavailable or throws, falls back to a
  /// 700 ms periodic system alert sound and vibration pulse.
  Future<void> startContinuousSiren() async {
    _isSirenActive = true;
    // Cancel any existing fallback timer before starting a new siren session.
    _fallbackBeepTimer?.cancel();
    _fallbackBeepTimer = null;

    bool nativeHandled = false;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('startAlarm');
        nativeHandled = true;
      } catch (e) {
        debugPrint('Natív alarm csatorna fallback aktiválva: $e');
      }
    }

    // Use cross-platform system sound + haptics when native alarm audio is unavailable.
    if (!nativeHandled) {
      _pulseFallbackOnce();
      _fallbackBeepTimer = Timer.periodic(
        const Duration(milliseconds: 700),
        (_) {
          // Guard against delayed timer ticks arriving after stopSiren().
          if (!_isSirenActive) {
            _fallbackBeepTimer?.cancel();
            _fallbackBeepTimer = null;
            return;
          }
          _pulseFallbackOnce();
        },
      );
    }
  }

  // Emits one fallback alert beep accompanied by heavy haptic feedback/vibration.
  void _pulseFallbackOnce() {
    try {
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.heavyImpact();
      HapticFeedback.vibrate();
    } catch (_) {}
  }

  /// Stops any active continuous siren and cancels fallback alert timers.
  ///
  /// On Android, also invokes the native `stopAlarm` method to silence the
  /// hardware alarm stream.
  Future<void> stopSiren() async {
    _isSirenActive = false;
    _fallbackBeepTimer?.cancel();
    _fallbackBeepTimer = null;

    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('stopAlarm');
      } catch (_) {}
    }
  }

  /// Plays a single non-looping alert beep and medium haptic feedback.
  ///
  /// Uses the native `playOnce` channel on Android when available, falling back
  /// to [SystemSound.play] and [HapticFeedback.mediumImpact] on other platforms.
  Future<void> playSingleAlertBeep() async {
    bool nativeHandled = false;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('playOnce');
        nativeHandled = true;
      } catch (_) {}
    }
    if (!nativeHandled) {
      try {
        SystemSound.play(SystemSoundType.alert);
        HapticFeedback.mediumImpact();
      } catch (_) {}
    }
  }
}
